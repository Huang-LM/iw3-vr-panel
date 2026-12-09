# Control panel for 2D->3D (iw3-desktop Local Viewer) - WPF, dark theme.
# Start it with "3D控制面板.bat". Closing the window hides it to the notification area (tray);
# global hotkeys work while wearing the headset (the first free combination of each is used):
#   on/off 3D: Ctrl+Alt+3     next model: Ctrl+Alt+M / Ctrl+Alt+4     show panel: Ctrl+Alt+P / Ctrl+Alt+5
# The 3D picture comes from iw3-3d-host.py (started through iw3-3d-host.bat), a process that stays
# around and follows iw3-3d-control.json, written here (what should run), and reports in
# iw3-3d-status.json (state, FPS, errors). Changes apply to the running picture right away.
# The host's output goes to iw3-3d.log.
# Choices are saved in iw3-3d-panel.json (the video monitor is remembered by its device id,
# because monitor numbers change when Virtual Desktop connects / disconnects).

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $MyInvocation.MyCommand.Path
$settingsPath = Join-Path $root 'iw3-3d-panel.json'
$logPath = Join-Path $root 'iw3-3d.log'
$controlPath = Join-Path $root 'iw3-3d-control.json'
$statusPath = Join-Path $root 'iw3-3d-status.json'
$hostBat = Join-Path $root 'iw3-3d-host.bat'
$viewerTitle = 'iw3-desktop: Local Viewer'

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

# ---- single instance: a second start just brings the running panel to the front ----
$createdNew = $false
$mutex = New-Object System.Threading.Mutex($true, 'Local\iw3-3d-panel', [ref]$createdNew)
$showEvent = New-Object System.Threading.EventWaitHandle($false, 'AutoReset', 'Local\iw3-3d-panel-show')
if (-not $createdNew) {
    [void]$showEvent.Set()
    exit 0
}

Add-Type -ReferencedAssemblies System.Windows.Forms @'
using System;
using System.Runtime.InteropServices;
using System.Windows.Forms;

public static class P32 {
  [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
  [DllImport("dwmapi.dll")] public static extern int DwmSetWindowAttribute(IntPtr h, int attr, ref int val, int size);
  [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr h);
  [StructLayout(LayoutKind.Sequential)] public struct RECT { public int L, T, R, B; }
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
  public static string WindowSize(IntPtr h) {
    RECT r;
    if (!GetWindowRect(h, out r)) return "";
    return (r.R - r.L) + "x" + (r.B - r.T);
  }
  // dark title bar (Windows 10 2004+ / 11)
  public static void DarkTitleBar(IntPtr h) {
    int on = 1;
    if (DwmSetWindowAttribute(h, 20, ref on, 4) != 0) DwmSetWindowAttribute(h, 19, ref on, 4);
    // Windows 11: paint the caption in the panel colour (overrides "accent colour on title bars")
    int caption = 0x001B1817;   // COLORREF 0x00BBGGRR = #17181B
    DwmSetWindowAttribute(h, 35, ref caption, 4);          // DWMWA_CAPTION_COLOR
    int text = 0x00EEEAE9;      // #E9EAEE
    DwmSetWindowAttribute(h, 36, ref text, 4);             // DWMWA_TEXT_COLOR
  }

  [StructLayout(LayoutKind.Sequential, CharSet=CharSet.Unicode)]
  public struct DISPLAY_DEVICE {
    public int cb;
    [MarshalAs(UnmanagedType.ByValTStr, SizeConst=32)] public string DeviceName;
    [MarshalAs(UnmanagedType.ByValTStr, SizeConst=128)] public string DeviceString;
    public int StateFlags;
    [MarshalAs(UnmanagedType.ByValTStr, SizeConst=128)] public string DeviceID;
    [MarshalAs(UnmanagedType.ByValTStr, SizeConst=128)] public string DeviceKey;
  }
  [DllImport("user32.dll", CharSet=CharSet.Unicode)]
  static extern bool EnumDisplayDevices(string dev, int i, ref DISPLAY_DEVICE dd, int flags);

  // stable id of the monitor shown on a screen like \\.\DISPLAY1, e.g. DISPLAY#GSM5BD3#5&...&UID4353
  public static string MonitorId(string screenDeviceName) {
    DISPLAY_DEVICE dd = new DISPLAY_DEVICE();
    dd.cb = Marshal.SizeOf(dd);
    if (!EnumDisplayDevices(screenDeviceName, 0, ref dd, 1)) return screenDeviceName;  // EDD_GET_DEVICE_INTERFACE_NAME
    string id = dd.DeviceID ?? "";
    if (id.StartsWith(@"\\?\")) id = id.Substring(4);
    int g = id.LastIndexOf("#{");
    if (g > 0) id = id.Substring(0, g);
    return id.Length > 0 ? id : screenDeviceName;
  }
}

// receives WM_HOTKEY for RegisterHotKey on its own window (runs on the UI thread)
public class HotkeyWindow : NativeWindow, IDisposable {
  [DllImport("user32.dll")] static extern bool RegisterHotKey(IntPtr h, int id, uint mods, uint vk);
  [DllImport("user32.dll")] static extern bool UnregisterHotKey(IntPtr h, int id);
  public event Action<int> HotkeyPressed;
  private System.Collections.Generic.List<int> ids = new System.Collections.Generic.List<int>();
  public HotkeyWindow() { CreateHandle(new CreateParams()); }
  public bool Register(int id, uint mods, uint vk) {
    bool ok = RegisterHotKey(Handle, id, mods | 0x4000, vk);   // MOD_NOREPEAT
    if (ok) ids.Add(id);
    return ok;
  }
  protected override void WndProc(ref Message m) {
    if (m.Msg == 0x0312 && HotkeyPressed != null) HotkeyPressed(m.WParam.ToInt32());   // WM_HOTKEY
    base.WndProc(ref m);
  }
  public void Dispose() {
    foreach (int id in ids) UnregisterHotKey(Handle, id);
    ids.Clear();
    DestroyHandle();
  }
}
'@
[P32]::SetProcessDPIAware() | Out-Null
Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase

# ---- where nunif lives: .\nunif-windows (install.bat layout) or this folder ----
$nunifPkg = if (Test-Path (Join-Path $root 'nunif-windows\setenv.bat')) { Join-Path $root 'nunif-windows' } else { $root }
$nunifInstalled = Test-Path (Join-Path $nunifPkg 'nunif\iw3\desktop')
$checkpointDir = Join-Path $nunifPkg 'nunif\iw3\pretrained_models\hub\checkpoints'
$downloadBat = Join-Path $root '下载高清模型.bat'
# compile speed-up (torch.compile): an NVIDIA GPU and the Python headers, which nunif's
# torch_compile\install_python_dev.bat adds to its embedded Python
$compileInstaller = Join-Path $nunifPkg 'torch_compile\install_python_dev.bat'
function Test-CompileReady { return (Test-Path (Join-Path $nunifPkg 'python\include\Python.h')) }
# capture backend: wc_cuda keeps frames on an NVIDIA GPU; wc_mp works with any GPU
$capture = 'wc_mp'
try {
    if (@(Get-CimInstance Win32_VideoController -ErrorAction Stop | Where-Object { $_.Name -match 'NVIDIA' }).Count -gt 0) { $capture = 'wc_cuda' }
} catch { }

# ---- models ----
# Fps: measured on an RTX 5090 with a 1440p 164 Hz screen, Full SBS (only a rough guide);
# FpsFast: with the compile speed-up. About 55 is the most Windows screen capture delivers there.
# File: weights under a non-commercial licence (CC BY-NC 4.0) that iw3 does not download itself;
# "下载高清模型.bat" fetches them. Models without File are downloaded by iw3 on first use.
$models = @(
    @{ Id = 'Any_V2_S';      Name = '流畅';    Stars = 2; Fps = 55; FpsFast = 55; Tag = '最省显卡'; File = '' },
    @{ Id = 'Distill_Any_B'; Name = '推荐';    Stars = 4; Fps = 55; FpsFast = 55; Tag = '推荐';     File = 'distill_any_depth_vitb.safetensors' },
    @{ Id = 'Any_V2_B';      Name = '清晰';    Stars = 4; Fps = 55; FpsFast = 55; Tag = '';         File = 'depth_anything_v2_vitb.pth' },
    @{ Id = 'Any_V2_L';      Name = '超清';    Stars = 5; Fps = 38; FpsFast = 45; Tag = '适合电影'; File = 'depth_anything_v2_vitl.pth' },
    @{ Id = 'Distill_Any_L'; Name = '超清·锐'; Stars = 5; Fps = 38; FpsFast = 45; Tag = '边缘更锐'; File = 'distill_any_depth_vitl.safetensors' },
    @{ Id = 'VDA_Stream_S';  Name = '防闪烁';  Stars = 3; Fps = 43; FpsFast = 55; Tag = '视频专用'; File = '' }
)
function Get-FpsText($m) {
    if ($m.FpsFast -ne $m.Fps) { return "约 $($m.Fps) 帧 · 加速 $($m.FpsFast)" }
    return "约 $($m.Fps) 帧"
}
function Test-ModelAvailable($id) {
    $m = $models | Where-Object { $_.Id -eq $id } | Select-Object -First 1
    if (-not $m) { return $false }
    if (-not $m.File) { return $true }
    return (Test-Path (Join-Path $checkpointDir $m.File))
}
function Get-DefaultModel {
    if (Test-ModelAvailable 'Distill_Any_B') { return 'Distill_Any_B' }
    return 'Any_V2_S'
}
function Get-ModelName($id) {
    $m = $models | Where-Object { $_.Id -eq $id } | Select-Object -First 1
    if ($m) { return $m.Name }
    return $id
}

# ---- saved settings ----
# Fps: frame-rate cap passed to iw3 as --stream-fps; 240 = effectively no cap
$fpsChoices = @(24, 30, 45, 60, 240)
# Source: 'monitor' or 'window'; WindowTitle / WindowProc: the window last picked (the title can
# change, e.g. a browser tab, so the process name is kept to find it again)
# Detail: input size of the depth model (low / standard / high); Compile: torch.compile speed-up
$detailChoices = @('low', 'standard', 'high')
# Convergence: iw3's --convergence, where the screen plane lies (1 = at the nearest object, so the
# whole picture is behind the screen; 0 = at the farthest, all of it comes out); ForegroundScale:
# iw3's --foreground-scale (> 0 people / foreground deeper, < 0 background deeper, 0 = off)
$settings = @{ Model = (Get-DefaultModel); MonitorId = ''; Divergence = 1.0; Fps = 60
               Convergence = 1.0; ForegroundScale = 0.0
               Source = 'monitor'; WindowTitle = ''; WindowProc = ''; Detail = 'standard'; Compile = $false }
if (Test-Path $settingsPath) {
    try {
        $s = Get-Content $settingsPath -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($s.Model) { $settings.Model = [string]$s.Model }
        if ($s.MonitorId) { $settings.MonitorId = [string]$s.MonitorId }
        if ($s.Divergence) { $settings.Divergence = [double]$s.Divergence }
        if ($null -ne $s.Convergence) { $settings.Convergence = [double]$s.Convergence }
        if ($null -ne $s.ForegroundScale) { $settings.ForegroundScale = [double]$s.ForegroundScale }
        if ($s.Fps) { $settings.Fps = [int]$s.Fps }
        if ($s.Source -eq 'window') { $settings.Source = 'window' }
        if ($s.WindowTitle) { $settings.WindowTitle = [string]$s.WindowTitle }
        if ($s.WindowProc) { $settings.WindowProc = [string]$s.WindowProc }
        if ($s.Detail) { $settings.Detail = [string]$s.Detail }
        if ($null -ne $s.Compile) { $settings.Compile = [bool]$s.Compile }
    } catch { }
}
if (-not (Test-ModelAvailable $settings.Model)) { $settings.Model = Get-DefaultModel }
$settings.Divergence = [Math]::Max(0.3, [Math]::Min(2.0, [Math]::Round($settings.Divergence, 1)))
$settings.Convergence = [Math]::Max(0.0, [Math]::Min(1.0, [Math]::Round($settings.Convergence, 1)))
$settings.ForegroundScale = [Math]::Max(-3.0, [Math]::Min(3.0, [Math]::Round($settings.ForegroundScale * 2) / 2))
if ($fpsChoices -notcontains $settings.Fps) { $settings.Fps = 60 }
if ($detailChoices -notcontains $settings.Detail) { $settings.Detail = 'standard' }
function Get-FpsLabel($v) { if ([int]$v -ge 240) { '不限' } else { "$v 帧" } }
function Save-Settings {
    try { $settings | ConvertTo-Json | Set-Content -Path $settingsPath -Encoding UTF8 } catch { }
}

# ---- monitors ----
$script:friendlyNames = @{}
function Update-FriendlyNames {
    # model names from the monitors' EDID, keyed by the PnP code (e.g. GSM5BD3)
    $script:friendlyNames = @{}
    try {
        foreach ($w in @(Get-CimInstance -Namespace root\wmi -ClassName WmiMonitorID -ErrorAction Stop)) {
            $pnp = ($w.InstanceName -split '\\')[1]
            $name = -join ($w.UserFriendlyName | Where-Object { $_ } | ForEach-Object { [char]$_ })
            if ($pnp -and $name) { $script:friendlyNames[$pnp] = $name.Trim() }
        }
    } catch { }
}
function Get-Monitors {
    # same order as the capture monitor index
    $list = @()
    $screens = [System.Windows.Forms.Screen]::AllScreens
    for ($i = 0; $i -lt $screens.Count; $i++) {
        $sc = $screens[$i]
        $id = [P32]::MonitorId($sc.DeviceName)
        $pnp = ($id -split '#')[1]
        $name = if ($pnp -and $script:friendlyNames.ContainsKey($pnp)) { $script:friendlyNames[$pnp] } else { "显示器 $($i + 1)" }
        $list += [pscustomobject]@{
            Index = $i; Id = $id; Name = $name; Primary = $sc.Primary
            Width = $sc.Bounds.Width; Height = $sc.Bounds.Height
        }
    }
    return ,$list
}
function Get-MonitorSignature($mons) {
    ($mons | ForEach-Object { "$($_.Id)|$($_.Primary)|$($_.Width)x$($_.Height)" }) -join ';'
}
# which monitor to capture: the remembered one if present, else the first non-primary, else 0
function Resolve-CaptureMonitor($mons, $wantedId) {
    if ($wantedId) {
        $m = $mons | Where-Object { $_.Id -eq $wantedId } | Select-Object -First 1
        if ($m) { return $m }
    }
    $m = $mons | Where-Object { -not $_.Primary } | Select-Object -First 1
    if ($m) { return $m }
    return $mons[0]
}

# ---- windows (capture a single window) ----
$skipProcs = @('TextInputHost', 'NVIDIA Overlay', 'ShellExperienceHost', 'SearchHost', 'StartMenuExperienceHost',
               'wetype_update', 'SystemSettings', 'LockApp', 'Widgets', 'GameBar', 'VirtualDesktop.Streamer')
$skipTitles = @('2D → 3D 投屏', 'iw3.desktop')   # this panel and the console of the 3D viewer
function Get-CaptureWindows {
    $list = @()
    foreach ($p in @(Get-Process -ErrorAction SilentlyContinue | Where-Object { $_.MainWindowHandle -ne [IntPtr]::Zero -and $_.MainWindowTitle })) {
        if ($p.Id -eq $PID -or $skipProcs -contains $p.ProcessName) { continue }
        if ($p.MainWindowTitle -eq $viewerTitle -or $skipTitles -contains $p.MainWindowTitle) { continue }
        $h = $p.MainWindowHandle
        $list += [pscustomobject]@{
            Handle = $h; Title = $p.MainWindowTitle; Proc = $p.ProcessName
            Size = [P32]::WindowSize($h); Minimized = [P32]::IsIconic($h)
        }
    }
    return ,@($list | Sort-Object Proc, Title)
}
# the picked window: same title if it still exists, else the same program (its title changed)
function Resolve-CaptureWindow($wins) {
    if (-not $settings.WindowTitle -and -not $settings.WindowProc) { return $null }
    $w = $wins | Where-Object { $_.Title -eq $settings.WindowTitle } | Select-Object -First 1
    if (-not $w -and $settings.WindowProc) { $w = $wins | Where-Object { $_.Proc -eq $settings.WindowProc } | Select-Object -First 1 }
    return $w
}

# ---- the 3D host (iw3-3d-host.py): control file out, status file in ----
# rev counts the writes of the control file; the host echoes the last one it has seen
$script:rev = 0
try {
    $c = Get-Content $controlPath -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($c.rev) { $script:rev = [int]$c.rev }
} catch { }
$script:wantOn = $false        # 3D should be on
$script:hostProc = $null       # host process (the cmd.exe around iw3-3d-host.bat, or python)
$script:status = $null         # last status of the host
$script:stopAt = 0             # when 3D was turned off (a host that does not react gets ended)
$script:relaunched = $false

function Read-HostStatus {
    if (-not (Test-Path $statusPath)) { return $null }
    for ($i = 0; $i -lt 3; $i++) {
        try { return (Get-Content $statusPath -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json) }
        catch { Start-Sleep -Milliseconds 20 }   # being replaced just now
    }
    return $null
}
function Test-HostAlive {
    if ($script:hostProc) {
        if (-not $script:hostProc.HasExited) { return $true }
        $script:hostProc = $null
    }
    # also one started before this panel (closed with "退出面板" while 3D was on)
    $st = $script:status
    if ($st -and $st.pid -and $st.state -ne 'exited') {
        $p = Get-Process -Id ([int]$st.pid) -ErrorAction SilentlyContinue
        if ($p -and $p.ProcessName -eq 'python') { $script:hostProc = $p; return $true }
    }
    return $false
}
function Start-Host {
    Remove-Item $statusPath -Force -ErrorAction SilentlyContinue
    $script:status = $null
    # outer quotes: cmd /c strips the first and last quote and keeps the rest intact
    $script:hostProc = Start-Process -FilePath $env:ComSpec -ArgumentList '/c', "`"`"$hostBat`"`"" -WindowStyle Hidden -PassThru
}
function Stop-HostProcess {
    # last resort for a host that does not react: end it, and the cmd.exe around it
    $st = Read-HostStatus
    if ($st -and $st.pid) { Stop-Process -Id ([int]$st.pid) -Force -ErrorAction SilentlyContinue }
    if ($script:hostProc -and -not $script:hostProc.HasExited) { & taskkill.exe /T /F /PID $script:hostProc.Id 2>&1 | Out-Null }
    $script:hostProc = $null
}
# the monitor the 3D picture covers: the primary one, unless the video is on the primary and there
# is another monitor (the viewer must not capture itself); with window capture always the primary
function Get-ViewerScreen($capIndex) {
    $screens = [System.Windows.Forms.Screen]::AllScreens
    $target = [System.Windows.Forms.Screen]::PrimaryScreen
    if ($settings.Source -ne 'window' -and $capIndex -ge 0 -and $capIndex -lt $screens.Count -and
        $screens[$capIndex].Primary -and $screens.Count -gt 1) {
        $target = @($screens | Where-Object { -not $_.Primary })[0]
    }
    return $target.DeviceName
}
function Write-Control {
    $script:rev++
    $cap = Resolve-CaptureMonitor $script:monitors $settings.MonitorId
    $capIndex = if ($cap) { [int]$cap.Index } else { 0 }
    $win = $null
    if ($settings.Source -eq 'window') {
        # the picked window; when it is gone the host says so (rather than capture a monitor)
        $w = Resolve-CaptureWindow $script:windowList
        $win = if ($w) { [ordered]@{ hwnd = [int64]$w.Handle; title = [string]$w.Title } }
               else { [ordered]@{ hwnd = 0; title = [string]$settings.WindowTitle } }
    }
    $data = [ordered]@{
        rev = $script:rev; on = $script:wantOn
        model = $settings.Model; divergence = [double]$settings.Divergence; fps = [int]$settings.Fps
        convergence = [double]$settings.Convergence; foreground_scale = [double]$settings.ForegroundScale
        detail = $settings.Detail; compile = [bool]($settings.Compile -and $capture -eq 'wc_cuda' -and (Test-CompileReady))
        capture = $capture; monitor = $capIndex; window = $win
        viewer = [ordered]@{ screen = (Get-ViewerScreen $capIndex) }
        idle_exit_sec = 300
    }
    $json = $data | ConvertTo-Json -Depth 4 -Compress
    $tmp = "$controlPath.tmp"
    [System.IO.File]::WriteAllText($tmp, $json, (New-Object System.Text.UTF8Encoding($false)))
    for ($i = 0; $i -lt 10; $i++) {
        try {
            # [NullString]: a plain $null would reach .NET as "" (an invalid backup path)
            if (Test-Path $controlPath) { [System.IO.File]::Replace($tmp, $controlPath, [NullString]::Value) }
            else { [System.IO.File]::Move($tmp, $controlPath) }
            return
        } catch { Start-Sleep -Milliseconds 20 }   # the host is reading it just now
    }
    throw '没能写入 iw3-3d-control.json'
}
# a setting changed: save it, and hand it to a running 3D picture (applied there right away)
function Push-Settings {
    Save-Settings
    if ($script:wantOn) { Write-Control }
}
# last error-looking line of the host log (for a host that ended without a word)
function Read-LogError {
    if (-not (Test-Path $logPath)) { return $null }
    try {
        $fs = [System.IO.File]::Open($logPath, 'Open', 'Read', 'ReadWrite, Delete')
        try {
            $len = $fs.Length
            $start = [Math]::Max(0, $len - 16384)
            [void]$fs.Seek($start, 'Begin')
            $buf = New-Object byte[] ($len - $start)
            $read = $fs.Read($buf, 0, $buf.Length)
        } finally { $fs.Dispose() }
        $text = [System.Text.Encoding]::UTF8.GetString($buf, 0, $read)   # python writes UTF-8 (PYTHONUTF8=1)
    } catch { return $null }
    # @(): with a single line the pipeline would hand back a bare string and $lines[0] a char
    $lines = @($text -split "[\r\n]+" | Where-Object { $_.Trim() })
    for ($i = $lines.Count - 1; $i -ge 0; $i--) {
        if ($lines[$i] -match '(Error|Exception|failed)') { return $lines[$i].Trim() }
    }
    return $null
}
function Get-HostErrorText($st) {
    switch ([string]$st.error_code) {
        'window_not_found' { return '没找到要抓的窗口：先打开播放器，在「单个窗口」里重新选中它。' }
        'window_minimized' { return '要抓的窗口最小化了，抓不到画面：先把它还原。' }
        'stuck' { return 'iw3 切换时卡住了，已经退出，再开一次试试。' }
        'bad_args' { return "iw3 不接受这些参数（详见日志）：$($st.error)" }
    }
    return "iw3 出错了：$($st.error)"
}

# ---- window (XAML) ----
[xml]$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="2D → 3D 投屏" Width="600" SizeToContent="Height" ResizeMode="CanMinimize"
        WindowStartupLocation="CenterScreen" Background="#17181B" Foreground="#E9EAEE"
        FontFamily="Microsoft YaHei UI" FontSize="13" UseLayoutRounding="True"
        TextOptions.TextFormattingMode="Display">
  <Window.Resources>
    <SolidColorBrush x:Key="CardBg" Color="#222327"/>
    <SolidColorBrush x:Key="CardHover" Color="#2A2C31"/>
    <SolidColorBrush x:Key="Line" Color="#33353B"/>
    <SolidColorBrush x:Key="Accent" Color="#5B8CFF"/>
    <SolidColorBrush x:Key="AccentHover" Color="#7AA2FF"/>
    <SolidColorBrush x:Key="AccentSoft" Color="#1F2B45"/>
    <SolidColorBrush x:Key="Muted" Color="#9A9CA5"/>
    <SolidColorBrush x:Key="Faint" Color="#6B6E78"/>

    <Style x:Key="SectionTitle" TargetType="TextBlock">
      <Setter Property="FontSize" Value="13"/>
      <Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="Foreground" Value="#C9CBD2"/>
      <Setter Property="Margin" Value="2,0,0,8"/>
    </Style>

    <!-- selectable card (model) -->
    <Style x:Key="Card" TargetType="RadioButton">
      <Setter Property="Foreground" Value="#E9EAEE"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Margin" Value="4"/>
      <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="RadioButton">
            <Border x:Name="bd" CornerRadius="12" Background="{StaticResource CardBg}"
                    BorderBrush="{StaticResource Line}" BorderThickness="1.5" Padding="14,11">
              <ContentPresenter/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="bd" Property="Background" Value="{StaticResource CardHover}"/>
              </Trigger>
              <Trigger Property="IsChecked" Value="True">
                <Setter TargetName="bd" Property="BorderBrush" Value="{StaticResource Accent}"/>
                <Setter TargetName="bd" Property="Background" Value="{StaticResource AccentSoft}"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <!-- selectable chip (monitor) -->
    <Style x:Key="Chip" TargetType="RadioButton">
      <Setter Property="Foreground" Value="#E9EAEE"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Margin" Value="4"/>
      <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="RadioButton">
            <Border x:Name="bd" CornerRadius="10" Background="{StaticResource CardBg}"
                    BorderBrush="{StaticResource Line}" BorderThickness="1.5" Padding="14,8">
              <ContentPresenter/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="bd" Property="Background" Value="{StaticResource CardHover}"/>
              </Trigger>
              <Trigger Property="IsChecked" Value="True">
                <Setter TargetName="bd" Property="BorderBrush" Value="{StaticResource Accent}"/>
                <Setter TargetName="bd" Property="Background" Value="{StaticResource AccentSoft}"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style x:Key="Primary" TargetType="Button">
      <Setter Property="Foreground" Value="White"/>
      <Setter Property="FontSize" Value="16"/>
      <Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
      <Setter Property="Background" Value="{StaticResource Accent}"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="bd" CornerRadius="12" Background="{TemplateBinding Background}" Padding="20,13">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="bd" Property="Opacity" Value="0.88"/>
              </Trigger>
              <Trigger Property="IsPressed" Value="True">
                <Setter TargetName="bd" Property="Opacity" Value="0.75"/>
              </Trigger>
              <Trigger Property="IsEnabled" Value="False">
                <Setter TargetName="bd" Property="Opacity" Value="0.45"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style x:Key="Link" TargetType="Button">
      <Setter Property="Foreground" Value="{StaticResource Accent}"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <TextBlock x:Name="t" Text="{TemplateBinding Content}" Foreground="{TemplateBinding Foreground}"/>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="t" Property="TextDecorations" Value="Underline"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <!-- slider -->
    <Style x:Key="SliderRepeat" TargetType="RepeatButton">
      <Setter Property="Focusable" Value="False"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="RepeatButton">
            <Border Background="{TemplateBinding Background}" Height="5" CornerRadius="2.5"/>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style x:Key="Modern" TargetType="Slider">
      <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Slider">
            <Grid Height="26" Background="Transparent">
              <Track x:Name="PART_Track" VerticalAlignment="Center">
                <Track.DecreaseRepeatButton>
                  <RepeatButton Style="{StaticResource SliderRepeat}" Background="{StaticResource Accent}" Command="Slider.DecreaseLarge"/>
                </Track.DecreaseRepeatButton>
                <Track.IncreaseRepeatButton>
                  <RepeatButton Style="{StaticResource SliderRepeat}" Background="#3A3C43" Command="Slider.IncreaseLarge"/>
                </Track.IncreaseRepeatButton>
                <Track.Thumb>
                  <Thumb Cursor="Hand">
                    <Thumb.Template>
                      <ControlTemplate TargetType="Thumb">
                        <Ellipse Width="20" Height="20" Fill="White" Stroke="{StaticResource Accent}" StrokeThickness="5"/>
                      </ControlTemplate>
                    </Thumb.Template>
                  </Thumb>
                </Track.Thumb>
              </Track>
            </Grid>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
  </Window.Resources>

  <ScrollViewer VerticalScrollBarVisibility="Auto">
  <StackPanel Margin="24,20,24,20">

    <!-- header -->
    <Grid>
      <Grid.ColumnDefinitions>
        <ColumnDefinition Width="*"/>
        <ColumnDefinition Width="Auto"/>
      </Grid.ColumnDefinitions>
      <StackPanel>
        <TextBlock Text="2D → 3D 投屏" FontSize="24" FontWeight="SemiBold"/>
        <StackPanel Orientation="Horizontal" Margin="1,6,0,0">
          <Ellipse x:Name="StatusDot" Width="9" Height="9" Fill="#6B6E78" VerticalAlignment="Center"/>
          <TextBlock x:Name="StatusText" Text="未运行" Margin="8,0,0,0" Foreground="{StaticResource Muted}" FontSize="14"/>
        </StackPanel>
      </StackPanel>
      <StackPanel x:Name="FpsBox" Grid.Column="1" VerticalAlignment="Center" HorizontalAlignment="Right" Visibility="Collapsed">
        <StackPanel Orientation="Horizontal" HorizontalAlignment="Right">
          <TextBlock x:Name="FpsText" Text="0" FontSize="34" FontWeight="Bold" Foreground="#3DD68C"/>
          <TextBlock Text=" 帧/秒" FontSize="13" Foreground="{StaticResource Muted}" VerticalAlignment="Bottom" Margin="0,0,0,7"/>
        </StackPanel>
        <TextBlock x:Name="CapText" Text="" FontSize="11" Foreground="{StaticResource Faint}" HorizontalAlignment="Right"/>
      </StackPanel>
    </Grid>

    <!-- warning / error bars -->
    <Border x:Name="WarnBar" Margin="0,14,0,0" CornerRadius="10" Background="#33291A" BorderBrush="#6B5223"
            BorderThickness="1" Padding="12,9" Visibility="Collapsed">
      <TextBlock x:Name="WarnText" TextWrapping="Wrap" Foreground="#F5C26B"/>
    </Border>
    <Border x:Name="ErrorBar" Margin="0,10,0,0" CornerRadius="10" Background="#3A1E21" BorderBrush="#7A3239"
            BorderThickness="1" Padding="12,9" Visibility="Collapsed">
      <Grid>
        <Grid.ColumnDefinitions>
          <ColumnDefinition Width="*"/>
          <ColumnDefinition Width="Auto"/>
        </Grid.ColumnDefinitions>
        <TextBlock x:Name="ErrorText" TextWrapping="Wrap" Foreground="#FF8A8A"/>
        <Button x:Name="ErrorClose" Grid.Column="1" Style="{StaticResource Link}" Content="✕" Foreground="#FF8A8A" Margin="10,0,0,0"/>
      </Grid>
    </Border>

    <!-- main action (changes below apply to a running 3D picture right away) -->
    <Button x:Name="ToggleBtn" Style="{StaticResource Primary}" Margin="0,16,0,0">
      <StackPanel Orientation="Horizontal">
        <TextBlock x:Name="ToggleIcon" Text="&#xE768;" FontFamily="Segoe Fluent Icons, Segoe MDL2 Assets"
                   FontSize="16" VerticalAlignment="Center" Margin="0,1,10,0"/>
        <TextBlock x:Name="ToggleText" Text="开启 3D" VerticalAlignment="Center"/>
      </StackPanel>
    </Button>

    <!-- model -->
    <Grid Margin="0,22,0,0">
      <TextBlock Text="画质" Style="{StaticResource SectionTitle}"/>
      <TextBlock Text="越清晰越吃显卡 · 帧数为 RTX 5090 + 164 Hz 屏实测，仅供参考" HorizontalAlignment="Right" FontSize="11"
                 Foreground="{StaticResource Faint}" Margin="0,2,4,0"/>
    </Grid>
    <UniformGrid x:Name="ModelGrid" Columns="3" Margin="-4,0,-4,0"/>

    <!-- monitor -->
    <Grid Margin="0,18,0,0">
      <TextBlock Text="抓哪里的画面" Style="{StaticResource SectionTitle}"/>
      <StackPanel Orientation="Horizontal" HorizontalAlignment="Right" Margin="0,0,0,8">
        <RadioButton x:Name="SrcMonitor" Style="{StaticResource Chip}" GroupName="src" Margin="2,0" Padding="0">
          <TextBlock Text="整块屏幕" FontSize="12"/>
        </RadioButton>
        <RadioButton x:Name="SrcWindow" Style="{StaticResource Chip}" GroupName="src" Margin="2,0">
          <TextBlock Text="单个窗口" FontSize="12"/>
        </RadioButton>
      </StackPanel>
    </Grid>
    <StackPanel x:Name="MonitorBox">
      <WrapPanel x:Name="MonitorPanel" Margin="-4,0,-4,0"/>
      <TextBlock Text="选正在放视频的那块屏 · 3D 画面会铺满另一块屏（优先主屏）" FontSize="11"
                 Foreground="{StaticResource Faint}" Margin="0,4,0,0"/>
    </StackPanel>
    <StackPanel x:Name="WindowBox" Visibility="Collapsed">
      <WrapPanel x:Name="WindowPanel" Margin="-4,0,-4,0"/>
      <Grid Margin="0,4,0,0">
        <TextBlock TextWrapping="Wrap" FontSize="11" Foreground="{StaticResource Faint}" Margin="0,0,150,0"
                   Text="只有一块屏也能用 · 播放器最好全屏或最大化，别最小化 · 改了窗口大小会自动跟上"/>
        <StackPanel Orientation="Horizontal" HorizontalAlignment="Right" VerticalAlignment="Top">
          <Button x:Name="WinMore" Style="{StaticResource Link}" Content="显示全部" FontSize="12" Margin="0,0,14,0"/>
          <Button x:Name="WinRefresh" Style="{StaticResource Link}" Content="刷新列表" FontSize="12"/>
        </StackPanel>
      </Grid>
    </StackPanel>

    <!-- strength -->
    <Grid Margin="0,18,0,0">
      <TextBlock Text="3D 强度" Style="{StaticResource SectionTitle}"/>
      <TextBlock x:Name="DivText" HorizontalAlignment="Right" FontSize="13" FontWeight="SemiBold"
                 Foreground="{StaticResource Accent}" Margin="0,0,4,0"/>
    </Grid>
    <Grid>
      <Grid.ColumnDefinitions>
        <ColumnDefinition Width="Auto"/>
        <ColumnDefinition Width="*"/>
        <ColumnDefinition Width="Auto"/>
      </Grid.ColumnDefinitions>
      <TextBlock Text="弱" Foreground="{StaticResource Faint}" VerticalAlignment="Center" Margin="2,0,10,0"/>
      <Slider x:Name="DivSlider" Grid.Column="1" Style="{StaticResource Modern}" Minimum="0.3" Maximum="2.0"
              TickFrequency="0.1" IsSnapToTickEnabled="True" SmallChange="0.1" LargeChange="0.2"/>
      <TextBlock Grid.Column="2" Text="强" Foreground="{StaticResource Faint}" VerticalAlignment="Center" Margin="10,0,2,0"/>
    </Grid>

    <!-- convergence + foreground scale -->
    <Grid Margin="0,14,0,0">
      <Grid.ColumnDefinitions>
        <ColumnDefinition Width="*"/>
        <ColumnDefinition Width="28"/>
        <ColumnDefinition Width="*"/>
      </Grid.ColumnDefinitions>
      <StackPanel ToolTip="屏幕平面放在多深的地方：往左整个画面都在屏幕后面，看着最舒服；往右画面凸出屏幕，更有冲击力，但画面边缘容易看着别扭">
        <Grid>
          <TextBlock Text="汇聚面" Style="{StaticResource SectionTitle}"/>
          <TextBlock x:Name="ConvText" HorizontalAlignment="Right" FontSize="13" FontWeight="SemiBold"
                     Foreground="{StaticResource Accent}" Margin="0,0,4,0"/>
        </Grid>
        <Grid>
          <Grid.ColumnDefinitions>
            <ColumnDefinition Width="Auto"/>
            <ColumnDefinition Width="*"/>
            <ColumnDefinition Width="Auto"/>
          </Grid.ColumnDefinitions>
          <TextBlock Text="入屏" Foreground="{StaticResource Faint}" VerticalAlignment="Center" Margin="2,0,10,0"/>
          <!-- reversed: iw3's 1.0 (all behind the screen) on the left -->
          <Slider x:Name="ConvSlider" Grid.Column="1" Style="{StaticResource Modern}" Minimum="0" Maximum="1"
                  IsDirectionReversed="True" TickFrequency="0.1" IsSnapToTickEnabled="True" SmallChange="0.1" LargeChange="0.2"/>
          <TextBlock Grid.Column="2" Text="出屏" Foreground="{StaticResource Faint}" VerticalAlignment="Center" Margin="10,0,2,0"/>
        </Grid>
      </StackPanel>
      <StackPanel Grid.Column="2" ToolTip="往右：人物、前景更立体，背景更平（适合人物显得扁平的画面）；往左：背景更有纵深，前景更平。看视频一般用 0">
        <Grid>
          <TextBlock Text="前景缩放" Style="{StaticResource SectionTitle}"/>
          <TextBlock x:Name="FgText" HorizontalAlignment="Right" FontSize="13" FontWeight="SemiBold"
                     Foreground="{StaticResource Accent}" Margin="0,0,4,0"/>
        </Grid>
        <Grid>
          <Grid.ColumnDefinitions>
            <ColumnDefinition Width="Auto"/>
            <ColumnDefinition Width="*"/>
            <ColumnDefinition Width="Auto"/>
          </Grid.ColumnDefinitions>
          <TextBlock Text="背景" Foreground="{StaticResource Faint}" VerticalAlignment="Center" Margin="2,0,10,0"/>
          <Slider x:Name="FgSlider" Grid.Column="1" Style="{StaticResource Modern}" Minimum="-3" Maximum="3"
                  TickFrequency="0.5" IsSnapToTickEnabled="True" SmallChange="0.5" LargeChange="1"/>
          <TextBlock Grid.Column="2" Text="人物" Foreground="{StaticResource Faint}" VerticalAlignment="Center" Margin="10,0,2,0"/>
        </Grid>
      </StackPanel>
    </Grid>

    <!-- frame-rate cap -->
    <Grid Margin="0,18,0,0">
      <TextBlock Text="帧率上限" Style="{StaticResource SectionTitle}"/>
      <TextBlock Text="锁低一点显卡就不会一直跑满 · 看电影 24/30 帧就够" HorizontalAlignment="Right" FontSize="11"
                 Foreground="{StaticResource Faint}" Margin="0,2,4,0"/>
    </Grid>
    <WrapPanel x:Name="FpsPanel" Margin="-4,0,-4,0"/>

    <!-- depth detail + compile speed-up -->
    <Grid Margin="0,18,0,0">
      <Grid.ColumnDefinitions>
        <ColumnDefinition Width="*"/>
        <ColumnDefinition Width="Auto"/>
      </Grid.ColumnDefinitions>
      <StackPanel>
        <TextBlock Text="深度精度" Style="{StaticResource SectionTitle}"/>
        <UniformGrid x:Name="DetailPanel" Columns="3" Margin="-4,0,-4,0"/>
      </StackPanel>
      <StackPanel Grid.Column="1" Margin="18,0,0,0">
        <TextBlock Text="编译加速" Style="{StaticResource SectionTitle}"/>
        <WrapPanel x:Name="CompilePanel" Margin="-4,0,-4,0"/>
      </StackPanel>
    </Grid>
    <Grid Margin="0,4,0,0">
      <TextBlock x:Name="PerfHint" FontSize="11" Foreground="{StaticResource Faint}" TextWrapping="Wrap" Margin="0,0,40,0"/>
      <Button x:Name="CompileInstall" Style="{StaticResource Link}" Content="安装" FontSize="11"
              HorizontalAlignment="Right" VerticalAlignment="Top" Visibility="Collapsed"/>
    </Grid>

    <!-- footer -->
    <Border Height="1" Background="{StaticResource Line}" Margin="0,20,0,14"/>
    <WrapPanel x:Name="HotkeyPanel"/>
    <Grid Margin="0,10,0,0">
      <TextBlock x:Name="HintText" TextWrapping="Wrap" FontSize="12" Foreground="{StaticResource Faint}" Margin="0,0,190,0"
                 Text="关闭窗口会缩到右下角托盘 · 在头显/眼镜/3D 电视上把 3D 画面那块屏设为左右 3D（Half SBS）"/>
      <StackPanel Orientation="Horizontal" HorizontalAlignment="Right" VerticalAlignment="Top">
        <Button x:Name="DownloadBtn" Style="{StaticResource Link}" Content="下载高清模型" FontSize="12"
                Margin="0,0,14,0" Visibility="Collapsed"/>
        <Button x:Name="LogBtn" Style="{StaticResource Link}" Content="打开日志" FontSize="12"/>
      </StackPanel>
    </Grid>
  </StackPanel>
  </ScrollViewer>
</Window>
'@
$window = [System.Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $xaml))
$window.MaxHeight = [System.Windows.SystemParameters]::WorkArea.Height   # scrolls on a low screen
$ui = @{}
foreach ($n in 'StatusDot', 'StatusText', 'FpsBox', 'FpsText', 'CapText', 'WarnBar', 'WarnText', 'ErrorBar',
               'ErrorText', 'ErrorClose', 'ToggleBtn', 'ToggleIcon', 'ToggleText', 'ModelGrid',
               'MonitorPanel', 'MonitorBox', 'WindowBox', 'WindowPanel', 'WinRefresh', 'WinMore', 'SrcMonitor', 'SrcWindow',
               'DivText', 'DivSlider', 'ConvText', 'ConvSlider', 'FgText', 'FgSlider', 'FpsPanel', 'DetailPanel', 'CompilePanel', 'PerfHint', 'CompileInstall',
               'HotkeyPanel', 'HintText', 'LogBtn', 'DownloadBtn') {
    $ui[$n] = $window.FindName($n)
}
$iconPath = Join-Path $nunifPkg 'nunif\iw3\desktop\icon.ico'
if (Test-Path $iconPath) {
    try { $window.Icon = [System.Windows.Media.Imaging.BitmapFrame]::Create((New-Object System.Uri $iconPath)) } catch { }
}

$bc = New-Object System.Windows.Media.BrushConverter
function Brush($hex) { return $bc.ConvertFromString($hex) }
function New-Text($text, $size = 13, $color = '#E9EAEE', $weight = 'Normal') {
    $t = New-Object System.Windows.Controls.TextBlock
    $t.Text = $text
    $t.FontSize = $size
    $t.Foreground = Brush $color
    $t.FontWeight = [System.Windows.FontWeights]::$weight
    return $t
}

# model cards
$cards = [ordered]@{}
$needLabels = @{}
foreach ($m in $models) {
    $rb = New-Object System.Windows.Controls.RadioButton
    $rb.Style = $window.FindResource('Card')
    $rb.GroupName = 'model'
    $rb.Tag = $m.Id
    $sp = New-Object System.Windows.Controls.StackPanel
    $head = New-Object System.Windows.Controls.DockPanel
    $title = New-Text $m.Name 16 '#F2F3F5' 'SemiBold'
    [void]$head.Children.Add($title)
    if ($m.Tag) {
        $tagBd = New-Object System.Windows.Controls.Border
        $tagBd.CornerRadius = 6
        $tagBd.Background = Brush '#2E3B5C'
        $tagBd.Padding = '6,1,6,1'
        $tagBd.Margin = '8,2,0,0'
        $tagBd.HorizontalAlignment = 'Right'
        $tagBd.VerticalAlignment = 'Center'
        $tagBd.Child = New-Text $m.Tag 10 '#AFC6FF'
        [void]$head.Children.Add($tagBd)
    }
    [void]$sp.Children.Add($head)
    $stars = ('★' * $m.Stars) + ('☆' * (5 - $m.Stars))
    $st = New-Text $stars 13 '#FFC857'
    $st.Margin = '0,5,0,0'
    [void]$sp.Children.Add($st)
    $fps = New-Text (Get-FpsText $m) 12 '#B5B7BF'
    $fps.Margin = '0,3,0,0'
    [void]$sp.Children.Add($fps)
    $idt = New-Text $m.Id 10 '#6B6E78'
    $idt.Margin = '0,3,0,0'
    [void]$sp.Children.Add($idt)
    if ($m.File) {
        $need = New-Text '需先下载' 10 '#F5C26B'
        $need.Margin = '0,4,0,0'
        $need.TextWrapping = 'Wrap'
        $need.Visibility = 'Collapsed'
        [void]$sp.Children.Add($need)
        $needLabels[$m.Id] = $need
    }
    $rb.Content = $sp
    $rb.IsChecked = ($m.Id -eq $settings.Model)
    [void]$ui.ModelGrid.Children.Add($rb)
    $cards[$m.Id] = $rb
}
function Get-SelectedModel {
    foreach ($rb in $cards.Values) { if ($rb.IsChecked) { return [string]$rb.Tag } }
    return (Get-DefaultModel)
}
# grey out models whose weights are not downloaded yet (re-checked on every status update,
# so cards light up as soon as the download finishes)
$script:availSignature = ''
function Update-ModelAvailability {
    $sig = ($models | ForEach-Object { "$($_.Id)=$(Test-ModelAvailable $_.Id)" }) -join ';'
    if ($sig -eq $script:availSignature) { return }
    $script:availSignature = $sig
    $missing = 0
    foreach ($m in $models) {
        $ok = Test-ModelAvailable $m.Id
        $cards[$m.Id].IsEnabled = $ok
        $cards[$m.Id].Opacity = if ($ok) { 1.0 } else { 0.55 }
        if ($needLabels.ContainsKey($m.Id)) { $needLabels[$m.Id].Visibility = if ($ok) { 'Collapsed' } else { 'Visible' } }
        if (-not $ok) { $missing++ }
    }
    $ui.DownloadBtn.Visibility = if ($missing -gt 0 -and (Test-Path $downloadBat)) { 'Visible' } else { 'Collapsed' }
    if (-not (Test-ModelAvailable (Get-SelectedModel))) { $cards[(Get-DefaultModel)].IsChecked = $true }
}

$ui.DivSlider.Value = $settings.Divergence
function Get-Divergence { return [Math]::Round($ui.DivSlider.Value, 1) }
function Update-DivText {
    $v = Get-Divergence
    $word = if ($v -lt 0.8) { '柔和' } elseif ($v -le 1.2) { '标准' } elseif ($v -le 1.6) { '较强' } else { '很强' }
    $ui.DivText.Text = ('{0:0.0} · {1}' -f $v, $word)
}
Update-DivText

$ui.ConvSlider.Value = $settings.Convergence
$ui.FgSlider.Value = $settings.ForegroundScale
function Update-ConvText {
    $v = [Math]::Round($ui.ConvSlider.Value, 1)
    $word = if ($v -ge 0.95) { '全在屏幕后' } elseif ($v -ge 0.6) { '少量出屏' } elseif ($v -ge 0.3) { '一半出屏' } else { '大量出屏' }
    $ui.ConvText.Text = ('{0:0.0} · {1}' -f $v, $word)
}
function Update-FgText {
    $v = [Math]::Round($ui.FgSlider.Value * 2) / 2
    $ui.FgText.Text = if ($v -eq 0) { '0 · 关闭' } elseif ($v -gt 0) { ('+{0:0.0} · 人物更立体' -f $v) } else { ('{0:0.0} · 背景更深' -f $v) }
}
Update-ConvText
Update-FgText

# frame-rate cap chips
$fpsChips = [ordered]@{}
foreach ($v in $fpsChoices) {
    $rb = New-Object System.Windows.Controls.RadioButton
    $rb.Style = $window.FindResource('Chip')
    $rb.GroupName = 'fps'
    $rb.Tag = $v
    $rb.MinWidth = 86
    $t = New-Text (Get-FpsLabel $v) 13 '#F2F3F5' 'SemiBold'
    $t.HorizontalAlignment = 'Center'
    $rb.Content = $t
    $rb.IsChecked = ($v -eq $settings.Fps)
    [void]$ui.FpsPanel.Children.Add($rb)
    $fpsChips[[string]$v] = $rb
}

# depth detail chips: input size of the depth model (iw3's default is "standard")
$detailInfo = [ordered]@{
    low      = @('省电', '细节少一些，显卡少用约 1/4')
    standard = @('标准', 'iw3 的默认值')
    high     = @('精细', '物体边缘的 3D 更干净，显卡多用约 2/3')
}
$detailChips = [ordered]@{}
foreach ($k in $detailInfo.Keys) {
    $rb = New-Object System.Windows.Controls.RadioButton
    $rb.Style = $window.FindResource('Chip')
    $rb.GroupName = 'detail'
    $rb.Tag = $k
    $t = New-Text $detailInfo[$k][0] 13 '#F2F3F5' 'SemiBold'
    $t.HorizontalAlignment = 'Center'
    $rb.Content = $t
    $rb.ToolTip = $detailInfo[$k][1]
    $rb.IsChecked = ($k -eq $settings.Detail)
    [void]$ui.DetailPanel.Children.Add($rb)
    $detailChips[$k] = $rb
}

# compile speed-up chips (off / on)
$compileChips = [ordered]@{}
foreach ($v in @($false, $true)) {
    $rb = New-Object System.Windows.Controls.RadioButton
    $rb.Style = $window.FindResource('Chip')
    $rb.GroupName = 'compile'
    $rb.Tag = $v
    $rb.MinWidth = 76
    $t = New-Text $(if ($v) { '开启' } else { '关闭' }) 13 '#F2F3F5' 'SemiBold'
    $t.HorizontalAlignment = 'Center'
    $rb.Content = $t
    $rb.IsChecked = ($v -eq [bool]$settings.Compile)
    [void]$ui.CompilePanel.Children.Add($rb)
    $compileChips[[string]$v] = $rb
}
$script:compileReady = $null
function Update-CompileAvailability {
    $ready = ($capture -eq 'wc_cuda') -and (Test-CompileReady)
    if ($ready -eq $script:compileReady) { return }
    $script:compileReady = $ready
    foreach ($rb in $compileChips.Values) {
        $rb.IsEnabled = $ready
        $rb.Opacity = if ($ready) { 1.0 } else { 0.55 }
    }
    $ui.CompileInstall.Visibility = if (-not $ready -and $capture -eq 'wc_cuda' -and (Test-Path $compileInstaller)) { 'Visible' } else { 'Collapsed' }
    if (-not $ready -and $settings.Compile) { $compileChips['False'].IsChecked = $true }
    Update-PerfHint
}
# the line under depth detail / compile speed-up explains the current choice
function Update-PerfHint {
    $text = "$($detailInfo[$settings.Detail][0])：$($detailInfo[$settings.Detail][1])"
    if ($capture -ne 'wc_cuda') { $text += ' · 编译加速需要 NVIDIA 显卡' }
    elseif (-not $script:compileReady) { $text += ' · 编译加速要先装编译组件' }
    elseif ($settings.Compile) { $text += ' · 加速已开：每帧省 2~4 成时间，第一次启动要多等 20~50 秒编译' }
    else { $text += ' · 编译加速：每帧省 2~4 成时间，第一次启动要多等 20~50 秒编译' }
    $ui.PerfHint.Text = $text
}

# ---- tray icon (WinForms NotifyIcon works under the WPF dispatcher) ----
$trayIcon = if (Test-Path $iconPath) { New-Object System.Drawing.Icon($iconPath) } else { [System.Drawing.SystemIcons]::Application }
$tray = New-Object System.Windows.Forms.NotifyIcon
$tray.Icon = $trayIcon
$tray.Text = '2D → 3D 投屏'
$tray.Visible = $true
$menu = New-Object System.Windows.Forms.ContextMenuStrip
$menu.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 10)
$miStatus = $menu.Items.Add('未运行')
$miStatus.Enabled = $false
[void]$menu.Items.Add('-')
$miModels = @{}
foreach ($m in $models) {
    $mi = New-Object System.Windows.Forms.ToolStripMenuItem("$($m.Name)　$(Get-FpsText $m)")
    $mi.Tag = $m.Id
    [void]$menu.Items.Add($mi)
    $miModels[$m.Id] = $mi
}
[void]$menu.Items.Add('-')
$miToggle = $menu.Items.Add('开启 3D')
$miPanel = $menu.Items.Add('打开面板')
$miExit = $menu.Items.Add('退出面板（3D 画面保持运行）')
$tray.ContextMenuStrip = $menu

# ---- state ----
$script:exiting = $false
$script:tick = 0
$script:runningModel = $null      # model of the running picture (a balloon when it changes)
$script:slowKey = ''
$script:slowTicks = 0
$script:hotkeyProblems = @()
$script:hk = @{ 1 = 'Ctrl+Alt+3'; 2 = 'Ctrl+Alt+M'; 3 = 'Ctrl+Alt+P' }
$script:monitors = @()
$script:monSignature = ''
$script:filling = $false
$script:trayHintShown = $false

function Show-Balloon($text, $icon = 'Info') {
    try { $tray.ShowBalloonTip(3000, '2D → 3D 投屏', $text, $icon) } catch { }
}
function Set-Error($text) {
    if ($text) {
        $ui.ErrorText.Text = $text
        $ui.ErrorBar.Visibility = 'Visible'
    } else {
        $ui.ErrorBar.Visibility = 'Collapsed'
    }
}

# monitor chips
function Update-MonitorList {
    Update-FriendlyNames
    $script:monitors = Get-Monitors
    $script:monSignature = Get-MonitorSignature $script:monitors
    $sel = Resolve-CaptureMonitor $script:monitors $settings.MonitorId
    $script:filling = $true
    $ui.MonitorPanel.Children.Clear()
    foreach ($m in $script:monitors) {
        $rb = New-Object System.Windows.Controls.RadioButton
        $rb.Style = $window.FindResource('Chip')
        $rb.GroupName = 'monitor'
        $rb.Tag = $m.Id
        $sp = New-Object System.Windows.Controls.StackPanel
        [void]$sp.Children.Add((New-Text $m.Name 13 '#F2F3F5' 'SemiBold'))
        $kind = if ($m.Primary) { '主屏' } else { '副屏' }
        [void]$sp.Children.Add((New-Text ('{0}×{1} · {2}' -f $m.Width, $m.Height, $kind) 11 '#9A9CA5'))
        $rb.Content = $sp
        $rb.IsChecked = ($sel -and $m.Id -eq $sel.Id)
        $rb.Add_Checked({
            param($sender, $e)
            if ($script:filling) { return }
            $settings.MonitorId = [string]$sender.Tag
            Invoke-Safe { Push-Settings }
        })
        [void]$ui.MonitorPanel.Children.Add($rb)
    }
    $script:filling = $false
    Update-SourceWarning
}
function Update-SourceWarning {
    if ($settings.Source -eq 'monitor' -and $script:monitors.Count -le 1) {
        $ui.WarnText.Text = '现在只有一块屏：抓整块屏幕的话 3D 窗口会把自己也抓进去。请改用「单个窗口」，或接上第二块屏。'
        $ui.WarnBar.Visibility = 'Visible'
    } else {
        $ui.WarnBar.Visibility = 'Collapsed'
    }
}

# window chips
$script:windowList = @()
$script:showAllWindows = $false
$maxWindows = 6
$playerPattern = 'PotPlayer|vlc|mpv|mpc|MPC|chrome|msedge|firefox|opera|brave|bilibili|哔哩|Netflix|YouTube|QQPlayer|QyClient|iQIYI|爱奇艺|Tencent|腾讯|youku|优酷|Kodi|Plex|Jellyfin|Emby|SPlayer|zoomplayer|PowerDVD|Video|Player|player'
function Update-WindowList {
    $script:windowList = Get-CaptureWindows
    $sel = Resolve-CaptureWindow $script:windowList
    $script:filling = $true
    $ui.WindowPanel.Children.Clear()
    # the picked window first, then likely video players / browsers, then the rest
    $shown = @($script:windowList | Sort-Object @{ Expression = {
        if ($sel -and $_.Handle -eq $sel.Handle) { 0 } elseif ($_.Proc -match $playerPattern) { 1 } else { 2 } } }, Proc, Title)
    $more = $shown.Count - $maxWindows
    if (-not $script:showAllWindows -and $more -gt 0) { $shown = $shown[0..($maxWindows - 1)] }
    $ui.WinMore.Visibility = if ($more -gt 0) { 'Visible' } else { 'Collapsed' }
    $ui.WinMore.Content = if ($script:showAllWindows) { '收起' } else { "显示全部（$($script:windowList.Count)）" }
    if ($script:windowList.Count -eq 0) {
        [void]$ui.WindowPanel.Children.Add((New-Text '  没有找到可以抓的窗口，先打开播放器再点「刷新列表」' 12 '#9A9CA5'))
    }
    foreach ($w in $shown) {
        $rb = New-Object System.Windows.Controls.RadioButton
        $rb.Style = $window.FindResource('Chip')
        $rb.GroupName = 'window'
        $rb.Tag = $w
        $rb.Width = 262
        $sp = New-Object System.Windows.Controls.StackPanel
        [void]$sp.Children.Add((New-Text $w.Proc 13 '#F2F3F5' 'SemiBold'))
        $t = New-Text $w.Title 11 '#9A9CA5'
        $t.TextTrimming = 'CharacterEllipsis'
        $t.ToolTip = $w.Title
        [void]$sp.Children.Add($t)
        $extra = if ($w.Minimized) { '已最小化 · 抓不到画面' } else { $w.Size -replace 'x', '×' }
        [void]$sp.Children.Add((New-Text $extra 10 $(if ($w.Minimized) { '#F5C26B' } else { '#6B6E78' })))
        $rb.Content = $sp
        $rb.IsChecked = ($sel -and $w.Handle -eq $sel.Handle)
        $rb.Add_Checked({
            param($sender, $e)
            if ($script:filling) { return }
            $settings.WindowTitle = [string]$sender.Tag.Title
            $settings.WindowProc = [string]$sender.Tag.Proc
            Invoke-Safe { Push-Settings }
        })
        [void]$ui.WindowPanel.Children.Add($rb)
    }
    $script:filling = $false
}
function Set-Source($src) {
    $settings.Source = $src
    $ui.MonitorBox.Visibility = if ($src -eq 'window') { 'Collapsed' } else { 'Visible' }
    $ui.WindowBox.Visibility = if ($src -eq 'window') { 'Visible' } else { 'Collapsed' }
    if ($src -eq 'window') { Update-WindowList }
    Update-SourceWarning
}

function Start-Viewer {
    if (-not $nunifInstalled) {
        Set-Error '还没安装 iw3：请先双击 install.bat，装好后重新打开面板。'
        return
    }
    Update-MonitorList                                    # monitors may have changed since
    $win = $null
    if ($settings.Source -eq 'window') {
        Update-WindowList
        $win = Resolve-CaptureWindow $script:windowList
        if (-not $win) { Set-Error '没找到要抓的窗口：先打开播放器，在「单个窗口」里选中它。'; return }
        if ($win.Minimized) { Set-Error "「$($win.Proc)」最小化了，抓不到画面：先把它还原。"; return }
        $settings.WindowTitle = $win.Title
        $settings.WindowProc = $win.Proc
    }
    Save-Settings
    Set-Error $null
    $script:wantOn = $true
    $script:relaunched = $false
    Write-Control
    if (-not (Test-HostAlive)) { Start-Host }
    if ($win) {
        Show-Balloon "正在启动：$(Get-ModelName $settings.Model) · 抓取 $($win.Proc)"
    } elseif ($script:monitors.Count -le 1) {
        Show-Balloon '只有一块屏，3D 窗口会把自己也抓进去。' 'Warning'
    } else {
        Show-Balloon "正在启动：$(Get-ModelName $settings.Model)"
    }
}
function Stop-Viewer {
    $script:wantOn = $false
    $script:stopAt = [Environment]::TickCount
    Write-Control
}
function Switch-ToggleViewer {
    if ($script:wantOn) { Stop-Viewer } else { Start-Viewer }
}
function Select-Model($id) {
    if (-not (Test-ModelAvailable $id)) {
        Show-Balloon "$(Get-ModelName $id) 还没下载，请先运行「下载高清模型」。" 'Warning'
        return
    }
    $cards[$id].IsChecked = $true   # its Checked handler saves it and hands it to a running picture
}
function Select-NextModel {
    $ids = @($models | Where-Object { Test-ModelAvailable $_.Id } | ForEach-Object { $_.Id })
    $cur = [Array]::IndexOf($ids, (Get-SelectedModel))
    $next = $ids[($cur + 1) % $ids.Count]
    Select-Model $next
    if (-not $script:wantOn) { Show-Balloon "已选：$(Get-ModelName $next)（按 $($script:hk[1]) 开启）" }
}
function Show-Panel {
    $window.Show()
    if ($window.WindowState -eq 'Minimized') { $window.WindowState = 'Normal' }
    [void]$window.Activate()
    $h = (New-Object System.Windows.Interop.WindowInteropHelper $window).Handle
    [P32]::SetForegroundWindow($h) | Out-Null
}

function Update-Status {
    $script:tick++
    if ($script:tick % 3 -eq 1) {
        Update-ModelAvailability
        Update-CompileAvailability
        # monitors changed (e.g. VD connected)? rebuild the list, keeping the remembered monitor
        if ((Get-MonitorSignature (Get-Monitors)) -ne $script:monSignature) { Update-MonitorList }
    }

    $st = Read-HostStatus
    $script:status = $st
    $alive = Test-HostAlive
    $state = if ($st) { [string]$st.state } else { '' }
    $acked = $st -and ([int]$st.rev -eq $script:rev)     # the host has seen our latest word

    # the host ended the 3D picture itself (closed by hand, window gone, error) or went away
    if ($script:wantOn) {
        $msg = $null
        if ($state -eq 'error' -or ($acked -and $state -eq 'idle')) {
            $script:wantOn = $false
            if ($st.error) { $msg = Get-HostErrorText $st }
            elseif ($st.notice -eq 'window_gone') { Show-Balloon '播放器窗口关掉了，3D 已经停止。' }
            Write-Control                                   # the control file says "off" again
        } elseif (-not $alive) {
            if ($state -eq 'exited' -and -not $acked -and -not $script:relaunched) {
                # it was just closing down after being idle for a while: start it again
                $script:relaunched = $true
                Start-Host
                $alive = $true
            } else {
                $script:wantOn = $false
                $msg = if ($st) { '3D 进程意外退出了。' } else { '3D 进程没能启动。' }
                $err = Read-LogError
                if ($err) { $msg += " $err" }
                Write-Control
            }
        }
        if ($msg) { Set-Error $msg; Show-Balloon $msg 'Error' }
    }

    $running = $script:wantOn -and $alive -and $state -eq 'running'
    $starting = $script:wantOn -and -not $running
    $stopping = -not $script:wantOn -and $alive -and @('starting', 'loading', 'switching', 'running') -contains $state
    if ($stopping -and $script:stopAt -ne 0 -and ([Environment]::TickCount - $script:stopAt) -gt 20000) {
        Stop-HostProcess                                    # it does not react: end it
        $stopping = $false
    }

    if ($running) {
        $ui.StatusDot.Fill = Brush '#3DD68C'
        $text = "运行中 · $(Get-ModelName $st.model) · 强度 $('{0:0.0}' -f [double]$st.divergence) · 上限 $(Get-FpsLabel $st.fps_cap)"
        if ($st.source -eq 'window') { $text += ' · 抓窗口' }
        if ($st.compile) { $text += ' · 加速' }
        $trayText = "运行中：$(Get-ModelName $st.model)"
        if ($script:runningModel -ne $st.model) {
            Show-Balloon $(if ($script:runningModel) { "已切换：$(Get-ModelName $st.model)" } else { "3D 已开启：$(Get-ModelName $st.model)" })
            $script:runningModel = $st.model
        }
    } else {
        if (-not $starting) { $script:runningModel = $null }
        $ui.StatusDot.Fill = Brush $(if ($starting -or $stopping) { '#F5B84A' } else { '#6B6E78' })
        if ($starting) {
            $name = Get-ModelName $settings.Model
            $text = '正在启动……'
            if ($acked -and $st.download) {
                $pct = if ([double]$st.download.total -gt 0) { [int](100 * [double]$st.download.done / [double]$st.download.total) } else { 0 }
                $text = "正在下载模型 · $name · $pct%"
            } elseif ($acked -and $st.phase -eq 'compiling') {
                $text = "正在编译加速 · $name（第一次要 20~50 秒）"
            } elseif ($acked -and $state -eq 'switching') {
                $text = "正在切换 · $name（画面先保持不变）"
            } elseif ($acked -and $state -eq 'loading') {
                $text = "正在加载 · $name"
            }
        } elseif ($stopping) {
            $text = '正在关闭……'
        } else {
            $text = '未运行'
        }
        $trayText = $text
    }
    $ui.StatusText.Text = $text

    # FPS of the running picture
    if ($running -and $null -ne $st.fps_out) {
        $out = [double]$st.fps_out
        $src = [double]$st.fps_src
        if ($out -lt 1 -and $src -lt 1) {
            $ui.FpsText.Text = '—'
            $ui.FpsText.Foreground = Brush '#9A9CA5'
            $ui.CapText.Text = '画面没变化 · 有变化才处理'
        } else {
            $ui.FpsText.Text = ('{0:0}' -f $out)
            $ui.FpsText.Foreground = Brush $(if ($out -ge 40) { '#3DD68C' } elseif ($out -ge 24) { '#F5C26B' } else { '#FF8A8A' })
            $cap = "画面源 $('{0:0}' -f $src) 帧"
            if ($null -ne $st.proc_ms) { $cap += " · 每帧处理 $('{0:0.0}' -f [double]$st.proc_ms) ms" }
            # fewer frames out than come in, and not because of the cap: the GPU cannot keep up
            # (for 3 s in a row: the numbers are averages and lag behind a change)
            $key = "$($st.pipelines)|$($st.fps_cap)|$($st.model)"
            if ($key -ne $script:slowKey) { $script:slowKey = $key; $script:slowTicks = 0 }
            if ($src - $out -gt 5 -and $out -lt [double]$st.fps_cap - 3) { $script:slowTicks++ } else { $script:slowTicks = 0 }
            if ($script:slowTicks -ge 6) { $cap += ' · 显卡跟不上' }
            $ui.CapText.Text = $cap
            $trayText += (' · {0:0} 帧' -f $out)
        }
        $ui.FpsBox.Visibility = 'Visible'
    } else {
        $ui.FpsBox.Visibility = 'Collapsed'
    }

    # main button: while starting it cancels
    $ui.ToggleBtn.IsEnabled = -not $stopping
    if ($starting) {
        $ui.ToggleIcon.Text = [string][char]0xE711; $ui.ToggleText.Text = '取消'
    } elseif ($stopping) {
        $ui.ToggleIcon.Text = [string][char]0xE895; $ui.ToggleText.Text = '关闭中……'
    } elseif ($running) {
        $ui.ToggleIcon.Text = [string][char]0xE71A; $ui.ToggleText.Text = '关闭 3D'
    } else {
        $ui.ToggleIcon.Text = [string][char]0xE768; $ui.ToggleText.Text = '开启 3D'
    }
    $ui.ToggleBtn.Background = Brush $(if ($running -or $starting) { '#3A3D45' } else { '#5B8CFF' })

    # tray
    $miToggle.Text = if ($script:wantOn) { "关闭 3D　$($script:hk[1])" } else { "开启 3D　$($script:hk[1])" }
    $miToggle.Enabled = -not $stopping
    $miStatus.Text = $trayText
    $sel = Get-SelectedModel
    foreach ($k in $miModels.Keys) { $miModels[$k].Checked = ($k -eq $sel) }
    $tip = '2D→3D · ' + $trayText
    $tray.Text = $tip.Substring(0, [Math]::Min(63, $tip.Length))
}

# ---- hotkeys ----
$hotkeys = New-Object HotkeyWindow
$MOD_ALT = 0x1; $MOD_CTRL = 0x2; $MOD_SHIFT = 0x4
$CA = $MOD_CTRL -bor $MOD_ALT; $CSA = $CA -bor $MOD_SHIFT
# per action: candidates in order of preference; the first one not taken by another program wins
$hkDefs = @(
    @{ Id = 1; What = '开/关 3D'; Keys = @(@($CA, 0x33, 'Ctrl+Alt+3'), @($CSA, 0x33, 'Ctrl+Shift+Alt+3')) },
    @{ Id = 2; What = '换模型';   Keys = @(@($CA, 0x4D, 'Ctrl+Alt+M'), @($CA, 0x34, 'Ctrl+Alt+4'), @($CSA, 0x34, 'Ctrl+Shift+Alt+4')) },
    @{ Id = 3; What = '打开面板'; Keys = @(@($CA, 0x50, 'Ctrl+Alt+P'), @($CA, 0x35, 'Ctrl+Alt+5'), @($CSA, 0x35, 'Ctrl+Shift+Alt+5')) }
)
foreach ($d in $hkDefs) {
    $script:hk[$d.Id] = $null
    foreach ($k in $d.Keys) {
        if ($hotkeys.Register($d.Id, $k[0], $k[1])) { $script:hk[$d.Id] = $k[2]; break }
    }
    if (-not $script:hk[$d.Id]) { $script:hotkeyProblems += $d.What; $script:hk[$d.Id] = '（无）' }
}
$hotkeys.add_HotkeyPressed([Action[int]]{
    param($id)
    try {
        switch ($id) {
            1 { Switch-ToggleViewer }
            2 { Select-NextModel }
            3 { Show-Panel }
        }
        Update-Status
    } catch { Set-Error "快捷键处理出错：$($_.Exception.Message)" }
})

# hotkeys shown as key caps in the footer
foreach ($d in $hkDefs) {
    $item = New-Object System.Windows.Controls.StackPanel
    $item.Orientation = 'Horizontal'
    $item.Margin = '0,0,18,4'
    foreach ($part in ($script:hk[$d.Id] -split '\+')) {
        $cap = New-Object System.Windows.Controls.Border
        $cap.CornerRadius = 5
        $cap.Background = Brush '#2A2C31'
        $cap.BorderBrush = Brush '#43464E'
        $cap.BorderThickness = '1,1,1,2'
        $cap.Padding = '6,0,6,1'
        $cap.Margin = '0,0,3,0'
        $cap.Child = New-Text $part 11 '#D5D7DD'
        [void]$item.Children.Add($cap)
    }
    $label = New-Text $d.What 12 '#9A9CA5'
    $label.Margin = '5,0,0,0'
    $label.VerticalAlignment = 'Center'
    [void]$item.Children.Add($label)
    [void]$ui.HotkeyPanel.Children.Add($item)
}
if ($script:hotkeyProblems.Count -gt 0) {
    $ui.HintText.Text += "`n「$($script:hotkeyProblems -join '、')」的快捷键都被其他程序占用了，只能用面板或托盘菜单。"
}

# ---- events ----
function Invoke-Safe([scriptblock]$block) {
    try { & $block; Update-Status } catch { Set-Error $_.Exception.Message }
}
$ui.ToggleBtn.Add_Click({ Invoke-Safe { Switch-ToggleViewer } })
$ui.ErrorClose.Add_Click({ Set-Error $null })
$ui.CompileInstall.Add_Click({
    if (Test-Path $compileInstaller) { Start-Process -FilePath $compileInstaller -WorkingDirectory (Split-Path $compileInstaller) }
})
$ui.DownloadBtn.Add_Click({
    if (Test-Path $downloadBat) { Start-Process -FilePath $downloadBat -WorkingDirectory $root }
})
$ui.LogBtn.Add_Click({
    if (Test-Path $logPath) { Start-Process notepad.exe -ArgumentList "`"$logPath`"" }
    else { Show-Balloon '还没有日志，启动一次 3D 后就会有。' }
})
# every change goes to a running 3D picture at once (Push-Settings)
foreach ($rb in $cards.Values) {
    $rb.Add_Checked({
        param($sender, $e)
        $settings.Model = [string]$sender.Tag
        Invoke-Safe { Push-Settings }
    })
}
foreach ($rb in $fpsChips.Values) {
    $rb.Add_Checked({
        param($sender, $e)
        $settings.Fps = [int]$sender.Tag
        Invoke-Safe { Push-Settings }
    })
}
foreach ($rb in $detailChips.Values) {
    $rb.Add_Checked({
        param($sender, $e)
        $settings.Detail = [string]$sender.Tag
        Update-PerfHint
        Invoke-Safe { Push-Settings }
    })
}
foreach ($rb in $compileChips.Values) {
    $rb.Add_Checked({
        param($sender, $e)
        $settings.Compile = [bool]$sender.Tag
        Update-PerfHint
        Invoke-Safe { Push-Settings }
    })
}
$ui.SrcMonitor.IsChecked = ($settings.Source -ne 'window')
$ui.SrcWindow.IsChecked = ($settings.Source -eq 'window')
Set-Source $settings.Source
$ui.SrcMonitor.Add_Checked({ Invoke-Safe { Set-Source 'monitor'; Push-Settings } })
$ui.SrcWindow.Add_Checked({ Invoke-Safe { Set-Source 'window'; Push-Settings } })
$ui.WinRefresh.Add_Click({ Invoke-Safe { Update-WindowList; Update-Status } })
$ui.WinMore.Add_Click({ Invoke-Safe { $script:showAllWindows = -not $script:showAllWindows; Update-WindowList } })
$ui.DivSlider.Add_ValueChanged({
    Update-DivText
    $settings.Divergence = Get-Divergence
    Invoke-Safe { Push-Settings }
})
$ui.ConvSlider.Add_ValueChanged({
    Update-ConvText
    $settings.Convergence = [Math]::Round($ui.ConvSlider.Value, 1)
    Invoke-Safe { Push-Settings }
})
$ui.FgSlider.Add_ValueChanged({
    Update-FgText
    $settings.ForegroundScale = [Math]::Round($ui.FgSlider.Value * 2) / 2
    Invoke-Safe { Push-Settings }
})
foreach ($k in @($miModels.Keys)) {
    # no GetNewClosure: it would hide the script-scope functions; the item comes in as $sender
    $miModels[$k].Add_Click({ param($sender, $e) Invoke-Safe { Select-Model ([string]$sender.Tag) } })
}
$miToggle.Add_Click({ Invoke-Safe { Switch-ToggleViewer } })
$miPanel.Add_Click({ Show-Panel })
$tray.Add_MouseDoubleClick({ Show-Panel })

$window.Add_SourceInitialized({
    try { [P32]::DarkTitleBar((New-Object System.Windows.Interop.WindowInteropHelper $window).Handle) } catch { }
})
$window.Add_Closing({
    param($sender, $e)
    # closing the window only hides it; "退出面板" in the tray menu really exits
    if (-not $script:exiting) {
        $e.Cancel = $true
        $window.Hide()
        if (-not $script:trayHintShown) {
            Show-Balloon "面板缩到托盘了，双击图标打开；$($script:hk[1]) 开/关 3D。"
            $script:trayHintShown = $true
        }
    }
})

$app = New-Object System.Windows.Application
$app.ShutdownMode = 'OnExplicitShutdown'
$app.Add_DispatcherUnhandledException({
    param($sender, $e)
    $e.Handled = $true
    try { Set-Error "出错了：$($e.Exception.Message)" } catch { }
})
$miExit.Add_Click({
    $script:exiting = $true
    $timer.Stop()
    $hotkeys.Dispose()
    $tray.Visible = $false
    $tray.Dispose()
    $window.Close()
    $app.Shutdown()
})

$timer = New-Object System.Windows.Threading.DispatcherTimer
$timer.Interval = [TimeSpan]::FromMilliseconds(500)
$timer.Add_Tick({
    try {
        if ($showEvent.WaitOne(0)) { Show-Panel }   # a second start asked us to show up
        Update-Status
    } catch { }
})

Update-MonitorList
# a 3D picture still running from before (the panel was closed with "退出面板"): take it over
$script:status = Read-HostStatus
if ($script:status -and (Test-HostAlive) -and @('starting', 'loading', 'switching', 'running') -contains [string]$script:status.state) {
    $script:wantOn = $true
    $script:rev = [Math]::Max($script:rev, [int]$script:status.rev)
    Write-Control   # the settings shown here, should they differ from what runs
}
Update-CompileAvailability
Update-Status
if (-not $nunifInstalled) { Set-Error '还没安装 iw3：请先双击 install.bat，装好后重新打开面板。' }
$timer.Start()
$window.Show()
[void]$app.Run()

# cleanup after the message loop ends
try { $hotkeys.Dispose() } catch { }
try { $tray.Dispose() } catch { }
$mutex.ReleaseMutex()
