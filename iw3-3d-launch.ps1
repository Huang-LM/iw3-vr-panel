# Launcher: starts iw3-desktop-vd.bat minimized, waits for the 3D viewer window,
# makes it borderless and covers the primary monitor with it.
# Close the 3D window to stop everything.
# -Model <name>       depth model         } passed to iw3-desktop-vd.bat;
# -Monitor <index>    capture monitor     } empty = the defaults set there
# -Divergence <num>   3D strength         }
# -LogFile <path>     iw3 output goes to this file (the control panel reads FPS / errors from it)
# -Capture <name>     capture backend: wc_cuda (NVIDIA, default) or wc_mp (other GPUs)
# -Fps <n>            frame-rate cap; lower = less GPU load (default 60)
# -Window <title>     capture this window instead of a monitor (exact title). The panel passes
#                     it in the IW3_WINDOW_NAME environment variable instead, which is the same.
# -Quiet              no message boxes; the result is only the exit code (used by the panel):
#                     0 ok, 2 old viewer would not close, 3 timed out, 4 iw3 exited during startup
# If a 3D viewer is already running it is closed first, so launching again switches settings.
# -Force starts another instance alongside a running one (used for testing).

param([string]$Model = '', [string]$Monitor = '', [string]$Divergence = '', [string]$LogFile = '',
      [string]$Capture = '', [string]$Fps = '', [string]$Window = '', [switch]$Quiet, [switch]$Force)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $MyInvocation.MyCommand.Path
$title = 'iw3-desktop: Local Viewer'
# same default as iw3-desktop-vd.bat, resolved here so the self-capture check below always runs
if (-not $Monitor) { $Monitor = '1' }

Add-Type -AssemblyName System.Windows.Forms
Add-Type @'
using System;
using System.Runtime.InteropServices;
public static class W32 {
  [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int cx, int cy, uint flags);
  [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int cmd);
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
  [DllImport("user32.dll")] public static extern int GetWindowLong(IntPtr h, int idx);
  [DllImport("user32.dll")] public static extern int SetWindowLong(IntPtr h, int idx, int val);
  [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
  [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr h, uint m, IntPtr w, IntPtr l);
  [DllImport("user32.dll")] public static extern bool IsWindow(IntPtr h);
}
'@
[W32]::SetProcessDPIAware() | Out-Null   # work in physical pixels on scaled (e.g. 150%) monitors

function Fail([int]$code, [string]$message) {
    if (-not $Quiet) { [System.Windows.Forms.MessageBox]::Show($message, 'iw3 3D') | Out-Null }
    exit $code
}

# find viewer windows by process (FindWindow with a $null class does not work from PowerShell)
function Get-ViewerWindows {
    @(Get-Process python -ErrorAction SilentlyContinue |
        Where-Object { $_.MainWindowTitle -eq $title } |
        ForEach-Object { [IntPtr]$_.MainWindowHandle })
}

$before = @(Get-ViewerWindows)
if ($before.Count -gt 0 -and -not $Force) {
    # switch: close the running viewer(s) gracefully and wait until they are gone
    foreach ($w in $before) { [W32]::PostMessage($w, 0x0010, [IntPtr]::Zero, [IntPtr]::Zero) | Out-Null }  # WM_CLOSE
    for ($i = 0; $i -lt 40 -and @(Get-ViewerWindows).Count -gt 0; $i++) { Start-Sleep -Milliseconds 250 }
    if (@(Get-ViewerWindows).Count -gt 0) {
        Fail 2 '旧的 3D 窗口没能关掉，请先运行「停止3D投屏.bat」。'
    }
    Start-Sleep -Milliseconds 1500   # let the old process release the GPU and capture
    $before = @()
}

# empty arguments are passed as "" so the bat keeps its defaults for them
if ($Window) { $env:IW3_WINDOW_NAME = $Window }
$windowMode = [bool]$env:IW3_WINDOW_NAME
$batArgs = "`"$root\iw3-desktop-vd.bat`" `"$Model`" `"$Monitor`" `"$Divergence`" `"$LogFile`" `"$Capture`" `"$Fps`""
# outer quotes: cmd /c strips the first and last quote and keeps the rest intact
$cmd = Start-Process -FilePath "$env:ComSpec" -ArgumentList '/c', "`"$batArgs`"" -WindowStyle Minimized -PassThru

$where = if ($LogFile) { "日志：$LogFile" } else { '最小化的命令行窗口' }

# wait for a viewer window that was not there before (first use of a model downloads and
# loads it, which can take a while); give up after 5 minutes
$h = [IntPtr]::Zero
for ($i = 0; $i -lt 600 -and $h -eq [IntPtr]::Zero; $i++) {
    Start-Sleep -Milliseconds 500
    $new = @(Get-ViewerWindows) | Where-Object { $before -notcontains $_ }
    if ($new) { $h = @($new)[0]; break }
    if ($cmd.HasExited) { Fail 4 "iw3 启动时退出了，请查看$where。" }
}
if ($h -eq [IntPtr]::Zero) {
    # do not leave iw3 running: its window would show up later, unmanaged
    & taskkill.exe /T /F /PID $cmd.Id 2>&1 | Out-Null
    Fail 3 "5 分钟内没等到 3D 窗口，已经停掉这次启动，请查看$where。"
}
Start-Sleep -Milliseconds 800
if (-not [W32]::IsWindow($h) -or $cmd.HasExited) { Fail 4 "3D 窗口刚出现就退出了，请查看$where。" }

# Make it borderless and cover a whole monitor. This does not depend on keyboard
# focus (sending F11 fails when Windows refuses to bring the window to the foreground).
# Target: the primary monitor, unless the video (capture) monitor is the primary and another
# monitor exists - then the first other one, so the viewer never captures itself.
# With window capture always the primary: a covered window is still captured.
# Screen.AllScreens has the same order as the capture monitor index.
# Stop from the control panel, with "停止3D投屏.bat" or Alt+F4 on the 3D window.
$screens = [System.Windows.Forms.Screen]::AllScreens
$target = [System.Windows.Forms.Screen]::PrimaryScreen
$capIdx = -1
if (-not $windowMode -and [int]::TryParse($Monitor, [ref]$capIdx) -and $capIdx -ge 0 -and $capIdx -lt $screens.Count -and
    $screens[$capIdx].Primary -and $screens.Count -gt 1) {
    $target = @($screens | Where-Object { -not $_.Primary })[0]
}
$b = $target.Bounds                                                  # physical pixels (DPI aware)
[W32]::ShowWindow($h, 9) | Out-Null                                  # SW_RESTORE
$style = [W32]::GetWindowLong($h, -16)                               # GWL_STYLE
$style = $style -band (-bnot 0x00CF0000)                             # drop WS_OVERLAPPEDWINDOW (caption, borders)
[W32]::SetWindowLong($h, -16, $style) | Out-Null
# SWP_FRAMECHANGED | SWP_SHOWWINDOW
[W32]::SetWindowPos($h, [IntPtr]::Zero, $b.X, $b.Y, $b.Width, $b.Height, 0x0020 -bor 0x0040) | Out-Null
[W32]::SetForegroundWindow($h) | Out-Null

# make sure it survived the first frames before reporting success
Start-Sleep -Milliseconds 1500
if (-not [W32]::IsWindow($h) -or $cmd.HasExited) { Fail 4 "3D 窗口刚出现就退出了，请查看$where。" }
exit 0
