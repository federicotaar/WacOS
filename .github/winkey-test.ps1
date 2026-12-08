# Win key test helper: injects a lone Windows key press via SendInput on the runner's
# interactive desktop, for the before-fix and after-fix shell builds.
#   A (control): Notepad in front, then Win.
#   B (bug case): click empty shell desktop (SequoiaMesa) first, then Win.
# Evidence per variant: screenshots, full window dumps, shell.log, a summary.
# Read-only: installs nothing, touches only its own folders and the shell's own windows.
param(
  [Parameter(Mandatory=$true)][string]$AfterExe,
  [Parameter(Mandatory=$true)][string]$BeforeExe,
  [Parameter(Mandatory=$true)][string]$Out
)
$ErrorActionPreference = 'Continue'
$ErrorActionPreference = "Stop"
$AfterExe = (Resolve-Path $AfterExe).Path
$BeforeExe = (Resolve-Path $BeforeExe).Path
New-Item -ItemType Directory -Force $Out | Out-Null
$Out = (Resolve-Path $Out).Path

$cs = @'
using System;
using System.Text;
using System.Drawing;
using System.Drawing.Imaging;
using System.Collections.Generic;
using System.Runtime.InteropServices;

public class WinTest {
    [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc cb, IntPtr l);
    delegate bool EnumProc(IntPtr h, IntPtr l);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern int GetClassName(IntPtr h, StringBuilder s, int n);
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern int GetWindowText(IntPtr h, StringBuilder s, int n);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
    [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern IntPtr FindWindow(string cls, string title);
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
    [DllImport("user32.dll")] static extern bool SetCursorPos(int x, int y);
    [DllImport("user32.dll")] static extern void mouse_event(uint f, uint dx, uint dy, uint d, IntPtr e);
    [DllImport("user32.dll")] static extern uint SendInput(uint n, INPUT[] i, int sz);
    [DllImport("user32.dll")] static extern int GetSystemMetrics(int n);

    [StructLayout(LayoutKind.Sequential)] struct INPUT { public uint type; public UNION u; }
    [StructLayout(LayoutKind.Explicit)] struct UNION { [FieldOffset(0)] public KBD ki; [FieldOffset(0)] public MSE mi; }
    [StructLayout(LayoutKind.Sequential)] struct KBD { public ushort vk; public ushort scan; public uint flags; public uint time; public IntPtr extra; }
    [StructLayout(LayoutKind.Sequential)] struct MSE { public int dx; public int dy; public uint data; public uint flags; public uint time; public IntPtr extra; }

    public static void SendWin() {
        INPUT[] a = new INPUT[2];
        a[0].type = 1; a[0].u.ki.vk = 0x5B; a[0].u.ki.flags = 0;
        a[1].type = 1; a[1].u.ki.vk = 0x5B; a[1].u.ki.flags = 2;
        SendInput(2, a, Marshal.SizeOf(typeof(INPUT)));
    }
    public static void Click(int x, int y) {
        SetCursorPos(x, y);
        mouse_event(0x0002, 0, 0, 0, IntPtr.Zero);
        mouse_event(0x0004, 0, 0, 0, IntPtr.Zero);
    }
    public static IntPtr Find(string cls) { return FindWindow(cls, null); }
    public static bool Vis(IntPtr h) { return h != IntPtr.Zero && IsWindowVisible(h); }
    public static string Info(IntPtr h) {
        if (h == IntPtr.Zero) return "(none)";
        StringBuilder c = new StringBuilder(256), t = new StringBuilder(256);
        GetClassName(h, c, 256); GetWindowText(h, t, 256);
        uint pid; GetWindowThreadProcessId(h, out pid);
        return c + " | " + t + " | pid=" + pid + " | vis=" + IsWindowVisible(h);
    }
    public static string Foreground() { return Info(GetForegroundWindow()); }
    public static void Dump(string path) {
        List<string> lines = new List<string>();
        EnumWindows(delegate(IntPtr h, IntPtr l) {
            StringBuilder c = new StringBuilder(256), t = new StringBuilder(256);
            GetClassName(h, c, 256); GetWindowText(h, t, 256);
            uint pid; GetWindowThreadProcessId(h, out pid);
            lines.Add((IsWindowVisible(h) ? "VIS" : "hid") + " | " + c + " | " + t + " | pid=" + pid);
            return true;
        }, IntPtr.Zero);
        System.IO.File.WriteAllLines(path, lines.ToArray());
    }
    public static int SW() { return GetSystemMetrics(0); }
    public static int SH() { return GetSystemMetrics(1); }
    public static void Shot(string path) {
        int w = GetSystemMetrics(0), h = GetSystemMetrics(1);
        using (Bitmap b = new Bitmap(w, h)) {
            using (Graphics g = Graphics.FromImage(b)) {
                g.CopyFromScreen(0, 0, 0, 0, new Size(w, h));
            }
            b.Save(path, ImageFormat.Png);
        }
    }
}
'@
Add-Type -TypeDefinition $cs -ReferencedAssemblies System.Drawing

function Wait-Class($cls, $sec) {
  for ($i = 0; $i -lt $sec * 2; $i++) {
    $h = [WinTest]::Find($cls)
    if ($h -ne [IntPtr]::Zero) { return $h }
    Start-Sleep -Milliseconds 500
  }
  return [IntPtr]::Zero
}

function Run-Variant($name, $exe) {
  $dir = "C:\wtest-$name"
  New-Item -ItemType Directory -Force $dir | Out-Null
  Copy-Item $exe "$dir\WacOSShell.exe"
  $sum = @()
  $sum += "screen: $([WinTest]::SW())x$([WinTest]::SH())"
  $p = Start-Process "$dir\WacOSShell.exe" -WorkingDirectory $dir -PassThru
  Start-Sleep 8
  $sum += "shell process exited = $($p.HasExited)"
  if ($p.HasExited) { $sum += "shell exit code = $($p.ExitCode)" }
  $sum += "dir listing: " + ((Get-ChildItem $dir -Force | ForEach-Object { $_.Name }) -join ', ')
  $sum += "wacos processes: " + ((Get-Process | Where-Object { $_.ProcessName -like 'wacos*' -or $_.ProcessName -like 'Wac*' } | ForEach-Object { "$($_.ProcessName)#$($_.Id)" }) -join ', ')
  $evt = Get-WinEvent -FilterHashtable @{LogName='Application'; Level=2; StartTime=(Get-Date).AddMinutes(-3)} -MaxEvents 5 -ErrorAction SilentlyContinue | ForEach-Object { $_.Message.Split("`n")[0] }
  if ($evt) { $sum += "app errors: " + ($evt -join ' || ') }
  $lp = Wait-Class 'ShellLaunchpad' 20
  $sum += "startup: ShellLaunchpad window present = $($lp -ne [IntPtr]::Zero)"
  Start-Sleep 6
  [WinTest]::Dump("$Out\$name-windows-0-initial.txt")
  [WinTest]::Shot("$Out\$name-0-initial.png")
  $sum += "initial foreground: $([WinTest]::Foreground())"

  # A: control - Notepad in front
  $np = Start-Process notepad -PassThru
  $nw = Wait-Class 'Notepad' 10
  if ($nw -ne [IntPtr]::Zero) { [void][WinTest]::SetForegroundWindow($nw) }
  Start-Sleep -Milliseconds 800
  $sum += "A foreground before Win: $([WinTest]::Foreground())"
  [WinTest]::SendWin()
  Start-Sleep -Milliseconds 400
  [WinTest]::Shot("$Out\$name-A-early.png")
  Start-Sleep -Milliseconds 1600
  [WinTest]::Shot("$Out\$name-A-late.png")
  [WinTest]::Dump("$Out\$name-A-windows.txt")
  $sum += "A: ShellLaunchpad visible = $([WinTest]::Vis([WinTest]::Find('ShellLaunchpad')))"
  [WinTest]::SendWin()
  Start-Sleep -Milliseconds 1200
  if ($np -and -not $np.HasExited) { Stop-Process -Id $np.Id -Force -ErrorAction SilentlyContinue }

  # B: bug case - click empty shell desktop, then Win
  $x = [int]([WinTest]::SW() * 0.15); $y = [int]([WinTest]::SH() * 0.5)
  [WinTest]::Click($x, $y)
  Start-Sleep -Milliseconds 900
  $sum += "B foreground after desktop click at ($x,$y): $([WinTest]::Foreground())"
  [WinTest]::SendWin()
  Start-Sleep -Milliseconds 400
  [WinTest]::Shot("$Out\$name-B-early.png")
  Start-Sleep -Milliseconds 1600
  [WinTest]::Shot("$Out\$name-B-late.png")
  [WinTest]::Dump("$Out\$name-B-windows.txt")
  $sum += "B: ShellLaunchpad visible = $([WinTest]::Vis([WinTest]::Find('ShellLaunchpad')))"
  [WinTest]::SendWin()
  Start-Sleep -Milliseconds 1200
  [WinTest]::Shot("$Out\$name-B-second.png")
  [WinTest]::Dump("$Out\$name-B2-windows.txt")
  $sum += "B second press: ShellLaunchpad visible = $([WinTest]::Vis([WinTest]::Find('ShellLaunchpad')))"

  Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue
  Get-Process WacOSShell -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
  Start-Sleep 2
  if (Test-Path "$dir\shell.log") { Copy-Item "$dir\shell.log" "$Out\$name-shell.log" }
  $sum | Set-Content "$Out\$name-summary.txt"
}

$ErrorActionPreference = "Continue"
Run-Variant "before" $BeforeExe
Run-Variant 'after' $AfterExe
