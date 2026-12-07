# Control panel for 2D->3D (iw3-desktop Local Viewer, for Virtual Desktop) - WPF, dark theme.
# Start it with "3D控制面板.bat". Closing the window hides it to the notification area (tray);
# global hotkeys work while wearing the headset (the first free combination of each is used):
#   on/off 3D: Ctrl+Alt+3     next model: Ctrl+Alt+M / Ctrl+Alt+4     show panel: Ctrl+Alt+P / Ctrl+Alt+5
# Start / switch goes through iw3-3d-launch.ps1, stop sends WM_CLOSE to the viewer.
# iw3 output goes to iw3-3d.log; FPS and errors are read from there.
# Choices are saved in iw3-3d-panel.json (the video monitor is remembered by its device id,
# because monitor numbers change when Virtual Desktop connects / disconnects).
# The previous WinForms version is kept as iw3-3d-panel-classic.ps1.

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $MyInvocation.MyCommand.Path
$settingsPath = Join-Path $root 'iw3-3d-panel.json'
$logPath = Join-Path $root 'iw3-3d.log'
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
  [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr h, uint m, IntPtr w, IntPtr l);
  [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
  [DllImport("dwmapi.dll")] public static extern int DwmSetWindowAttribute(IntPtr h, int attr, ref int val, int size);
  [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr h);
  [DllImport("user32.dll")] public static extern bool IsWindow(IntPtr h);
  [StructLayout(LayoutKind.Sequential)] public struct RECT { public int L, T, R, B; }
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
  public static string WindowSize(IntPtr h) {
    RECT r;
    if (!GetWindowRect(h, out r)) return "";
    return (r.R - r.L) + "x" + (r.B - r.T);
  }
  [DllImport("dwmapi.dll")] static extern int DwmGetWindowAttribute(IntPtr h, int attr, out RECT r, int size);
  [DllImport("user32.dll")] static extern bool GetClientRect(IntPtr h, out RECT r);
  public struct POINT { public int X, Y; }
  [DllImport("user32.dll")] static extern bool ClientToScreen(IntPtr h, ref POINT p);
  // pixels between the captured frame (the visible window bounds) and the content area:
  // title bar and borders, as "top left right bottom"
  public static int[] ClientCrop(IntPtr h) {
    RECT f, c;
    if (DwmGetWindowAttribute(h, 9, out f, Marshal.SizeOf(typeof(RECT))) != 0) {   // DWMWA_EXTENDED_FRAME_BOUNDS
      if (!GetWindowRect(h, out f)) return new int[] { 0, 0, 0, 0 };
    }
    if (!GetClientRect(h, out c)) return new int[] { 0, 0, 0, 0 };
    POINT p = new POINT();
    if (!ClientToScreen(h, ref p)) return new int[] { 0, 0, 0, 0 };
    int top = p.Y - f.T, left = p.X - f.L;
    int right = f.R - (p.X + c.R), bottom = f.B - (p.Y + c.B);
    return new int[] { Math.Max(0, top), Math.Max(0, left), Math.Max(0, right), Math.Max(0, bottom) };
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
# capture backend: wc_cuda keeps frames on an NVIDIA GPU; wc_mp works with any GPU
$capture = 'wc_mp'
try {
    if (@(Get-CimInstance Win32_VideoController -ErrorAction Stop | Where-Object { $_.Name -match 'NVIDIA' }).Count -gt 0) { $capture = 'wc_cuda' }
} catch { }

# ---- models (fps measured on an RTX 5090 at 1440p Full SBS - only a rough guide) ----
# File: weights under a non-commercial licence (CC BY-NC 4.0) that iw3 does not download itself;
# "下载高清模型.bat" fetches them. Models without File are downloaded by iw3 on first use.
$models = @(
    @{ Id = 'Any_V2_S';      Name = '流畅';    Stars = 2; Fps = '约 48 帧'; Tag = '最快';     File = '' },
    @{ Id = 'Distill_Any_B'; Name = '推荐';    Stars = 4; Fps = '约 45 帧'; Tag = '推荐';     File = 'distill_any_depth_vitb.safetensors' },
    @{ Id = 'Any_V2_B';      Name = '清晰';    Stars = 4; Fps = '约 44 帧'; Tag = '';         File = 'depth_anything_v2_vitb.pth' },
    @{ Id = 'Any_V2_L';      Name = '超清';    Stars = 5; Fps = '约 26 帧'; Tag = '适合电影'; File = 'depth_anything_v2_vitl.pth' },
    @{ Id = 'Distill_Any_L'; Name = '超清·锐'; Stars = 5; Fps = '约 26 帧'; Tag = '边缘更锐'; File = 'distill_any_depth_vitl.safetensors' },
    @{ Id = 'VDA_Stream_S';  Name = '防闪烁';  Stars = 3; Fps = '约 20 帧'; Tag = '视频专用'; File = '' }
)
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
$settings = @{ Model = (Get-DefaultModel); MonitorId = ''; Divergence = 1.0; Fps = 60
               Source = 'monitor'; WindowTitle = ''; WindowProc = '' }
if (Test-Path $settingsPath) {
    try {
        $s = Get-Content $settingsPath -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($s.Model) { $settings.Model = [string]$s.Model }
        if ($s.MonitorId) { $settings.MonitorId = [string]$s.MonitorId }
        if ($s.Divergence) { $settings.Divergence = [double]$s.Divergence }
        if ($s.Fps) { $settings.Fps = [int]$s.Fps }
        if ($s.Source -eq 'window') { $settings.Source = 'window' }
        if ($s.WindowTitle) { $settings.WindowTitle = [string]$s.WindowTitle }
        if ($s.WindowProc) { $settings.WindowProc = [string]$s.WindowProc }
    } catch { }
}
if (-not (Test-ModelAvailable $settings.Model)) { $settings.Model = Get-DefaultModel }
$settings.Divergence = [Math]::Max(0.3, [Math]::Min(2.0, [Math]::Round($settings.Divergence, 1)))
if ($fpsChoices -notcontains $settings.Fps) { $settings.Fps = 60 }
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

# ---- viewer state ----
function Get-ViewerWindows {
    @(Get-Process python -ErrorAction SilentlyContinue |
        Where-Object { $_.MainWindowTitle -eq $viewerTitle } |
        ForEach-Object { [IntPtr]$_.MainWindowHandle })
}
function Get-ViewerCommandLines {
    @(Get-CimInstance Win32_Process -Filter "Name='python.exe'" -ErrorAction SilentlyContinue |
        Where-Object { $_.CommandLine -like '*iw3.desktop*--local-viewer*' } |
        ForEach-Object { $_.CommandLine })
}
function Get-Arg($cmdLine, $name) {
    if ($cmdLine -match "--$name\s+(\S+)") { return $Matches[1] }
    return $null
}
function Get-WindowArg($cmdLine) {
    if ($cmdLine -match '--window-name\s+"([^"]*)"') { return $Matches[1] }
    return $null
}
# tail of the iw3 log: latest FPS numbers and the last error line
function Read-LogTail {
    $result = @{ Fps = $null; Capacity = $null; Error = $null }
    if (-not (Test-Path $logPath)) { return $result }
    try {
        $fs = [System.IO.File]::Open($logPath, 'Open', 'Read', 'ReadWrite, Delete')
        try {
            $len = $fs.Length
            $start = [Math]::Max(0, $len - 16384)
            [void]$fs.Seek($start, 'Begin')
            $buf = New-Object byte[] ($len - $start)
            $read = $fs.Read($buf, 0, $buf.Length)
        } finally { $fs.Dispose() }
        # python writes UTF-8 (PYTHONUTF8=1 in the bat); cmd's own messages are in the ANSI
        # code page (GBK here) - fall back to that when the bytes are not valid UTF-8
        try {
            $text = (New-Object System.Text.UTF8Encoding($false, $true)).GetString($buf, 0, $read)
        } catch {
            $text = [System.Text.Encoding]::Default.GetString($buf, 0, $read)
        }
    } catch { return $result }
    # @(): with a single line the pipeline would hand back a bare string and $lines[0] a char
    $lines = @($text -split "[\r\n]+" | Where-Object { $_.Trim() })
    for ($i = $lines.Count - 1; $i -ge 0; $i--) {
        if ($lines[$i] -match 'Estimated FPS = ([\d.]+).*?Streaming FPS = ([\d.]+)') {
            $result.Capacity = [double]$Matches[1]; $result.Fps = [double]$Matches[2]; break
        }
    }
    for ($i = $lines.Count - 1; $i -ge 0; $i--) {
        if ($lines[$i] -match '(Error|Exception|Traceback|failed)') { $result.Error = $lines[$i].Trim(); break }
    }
    return $result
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

    <Style x:Key="Secondary" TargetType="Button">
      <Setter Property="Foreground" Value="#E9EAEE"/>
      <Setter Property="FontSize" Value="14"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="bd" CornerRadius="12" Background="#2A2C31" BorderBrush="{StaticResource Accent}"
                    BorderThickness="1.5" Padding="18,12">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="bd" Property="Background" Value="#33363D"/>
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

    <!-- main actions -->
    <Grid Margin="0,16,0,0">
      <Grid.ColumnDefinitions>
        <ColumnDefinition Width="*"/>
        <ColumnDefinition Width="Auto"/>
      </Grid.ColumnDefinitions>
      <Button x:Name="ToggleBtn" Style="{StaticResource Primary}">
        <StackPanel Orientation="Horizontal">
          <TextBlock x:Name="ToggleIcon" Text="&#xE768;" FontFamily="Segoe Fluent Icons, Segoe MDL2 Assets"
                     FontSize="16" VerticalAlignment="Center" Margin="0,1,10,0"/>
          <TextBlock x:Name="ToggleText" Text="开启 3D" VerticalAlignment="Center"/>
        </StackPanel>
      </Button>
      <Button x:Name="ApplyBtn" Grid.Column="1" Style="{StaticResource Secondary}" Margin="10,0,0,0" Visibility="Collapsed">
        <StackPanel Orientation="Horizontal">
          <TextBlock Text="&#xE72C;" FontFamily="Segoe Fluent Icons, Segoe MDL2 Assets" FontSize="14"
                     VerticalAlignment="Center" Margin="0,1,8,0"/>
          <TextBlock Text="应用更改" VerticalAlignment="Center"/>
        </StackPanel>
      </Button>
    </Grid>

    <!-- model -->
    <Grid Margin="0,22,0,0">
      <TextBlock Text="画质" Style="{StaticResource SectionTitle}"/>
      <TextBlock Text="越清晰越吃显卡 · 帧数为 RTX 5090 实测，仅供参考" HorizontalAlignment="Right" FontSize="11"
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
                   Text="只有一块屏也能用 · 播放器最好全屏或最大化，别最小化 · 开始后改了窗口大小要点「应用更改」"/>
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

    <!-- frame-rate cap -->
    <Grid Margin="0,18,0,0">
      <TextBlock Text="帧率上限" Style="{StaticResource SectionTitle}"/>
      <TextBlock Text="锁低一点显卡就不会一直跑满 · 看电影 24/30 帧就够" HorizontalAlignment="Right" FontSize="11"
                 Foreground="{StaticResource Faint}" Margin="0,2,4,0"/>
    </Grid>
    <WrapPanel x:Name="FpsPanel" Margin="-4,0,-4,0"/>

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
</Window>
'@
$window = [System.Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $xaml))
$ui = @{}
foreach ($n in 'StatusDot', 'StatusText', 'FpsBox', 'FpsText', 'CapText', 'WarnBar', 'WarnText', 'ErrorBar',
               'ErrorText', 'ErrorClose', 'ToggleBtn', 'ToggleIcon', 'ToggleText', 'ApplyBtn', 'ModelGrid',
               'MonitorPanel', 'MonitorBox', 'WindowBox', 'WindowPanel', 'WinRefresh', 'WinMore', 'SrcMonitor', 'SrcWindow', 'DivText', 'DivSlider', 'FpsPanel', 'HotkeyPanel', 'HintText', 'LogBtn', 'DownloadBtn') {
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
    $fps = New-Text $m.Fps 12 '#B5B7BF'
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
function Get-SelectedFps {
    foreach ($rb in $fpsChips.Values) { if ($rb.IsChecked) { return [int]$rb.Tag } }
    return 60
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
    $mi = New-Object System.Windows.Forms.ToolStripMenuItem("$($m.Name)　$($m.Fps)")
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
$script:launcher = $null          # launcher process while starting / switching
$script:launchModel = $null
$script:viewerCount = 0
$script:viewerInfo = $null        # @{ Model; Divergence; Monitor } of the running viewer
$script:userStopping = $false     # a viewer disappearing now is expected, not a crash
$script:stopping = $false         # WM_CLOSE sent, waiting for the viewer to go away
$script:stopAt = 0
$script:pendingApply = $false     # model changed while launching: apply when the launch ends
$script:exiting = $false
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
function Test-Starting { return ($script:launcher -and -not $script:launcher.HasExited) }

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
            Save-Settings
            Update-Status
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
            Save-Settings
            Update-Status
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
    if (Test-Starting) { Show-Balloon '正在启动，请稍等……'; return }
    if (-not $nunifInstalled) {
        Set-Error '还没安装 iw3：请先双击 install.bat，装好后重新打开面板。'
        return
    }
    $settings.Model = Get-SelectedModel
    $settings.Divergence = Get-Divergence
    $settings.Fps = Get-SelectedFps
    Update-MonitorList                                    # monitors may have changed since
    $cap = Resolve-CaptureMonitor $script:monitors $settings.MonitorId
    $win = $null
    if ($settings.Source -eq 'window') {
        Update-WindowList
        $win = Resolve-CaptureWindow $script:windowList
        if (-not $win) { Set-Error '没找到要抓的窗口：先打开播放器，在「单个窗口」里选中它。'; return }
        if ($win.Minimized) { Set-Error "「$($win.Proc)」最小化了，抓不到画面：先把它还原。"; return }
        if ($win.Title.Contains('"')) { Set-Error '这个窗口的标题里有英文双引号，没法传给 iw3，换个窗口或改用整块屏幕。'; return }
        $settings.WindowTitle = $win.Title
        $settings.WindowProc = $win.Proc
    }
    Save-Settings
    $div = ('{0:0.0}' -f $settings.Divergence)
    $psArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden',
                '-File', "`"$root\iw3-3d-launch.ps1`"", '-Quiet',
                '-Model', $settings.Model, '-Monitor', "$($cap.Index)", '-Divergence', $div,
                '-LogFile', "`"$logPath`"", '-Capture', $capture, '-Fps', "$($settings.Fps)")
    Set-Error $null
    $script:userStopping = ($script:viewerCount -gt 0)   # the launcher closes the old viewer itself
    $script:launchModel = $settings.Model
    # the window title goes through the environment (inherited by the launcher and the bat):
    # no quoting problems with titles that contain & % ^ or spaces
    $env:IW3_WINDOW_NAME = if ($win) { $win.Title } else { $null }
    # cut the title bar and borders off: only the content of the window is captured
    $env:IW3_WINDOW_CROP = $null
    if ($win) {
        $c = [P32]::ClientCrop($win.Handle)
        $env:IW3_WINDOW_CROP = "--crop-top $($c[0]) --crop-left $($c[1]) --crop-right $($c[2]) --crop-bottom $($c[3])"
    }
    try {
        $script:launcher = Start-Process -FilePath 'powershell.exe' -ArgumentList $psArgs -WindowStyle Hidden -PassThru
    } finally { $env:IW3_WINDOW_NAME = $null; $env:IW3_WINDOW_CROP = $null }
    $script:launchWindow = if ($win) { @{ Handle = $win.Handle; Size = $win.Size } } else { $null }
    if ($win) {
        Show-Balloon "正在启动：$(Get-ModelName $settings.Model) · 抓取 $($win.Proc)"
    } elseif ($script:monitors.Count -le 1) {
        Show-Balloon '只有一块屏，3D 窗口会把自己也抓进去。' 'Warning'
    } else {
        Show-Balloon "正在启动：$(Get-ModelName $settings.Model)"
    }
    Update-Status
}
function Stop-Viewer {
    $wins = @(Get-ViewerWindows)
    if ($wins.Count -eq 0) { return }
    $script:userStopping = $true
    $script:stopping = $true
    $script:stopAt = [Environment]::TickCount
    foreach ($w in $wins) {
        [P32]::PostMessage($w, 0x0010, [IntPtr]::Zero, [IntPtr]::Zero) | Out-Null   # WM_CLOSE
    }
    Show-Balloon '正在关闭 3D……'
}
function Switch-ToggleViewer {
    if (Test-Starting) { Show-Balloon '正在启动，请稍等……'; return }
    if ($script:stopping) { Show-Balloon '正在关闭，请稍等……'; return }
    if ($script:viewerCount -gt 0) { Stop-Viewer }
    else { Start-Viewer }
}
function Select-Model($id, [bool]$apply) {
    if (-not (Test-ModelAvailable $id)) {
        Show-Balloon "$(Get-ModelName $id) 还没下载，请先运行「下载高清模型」。" 'Warning'
        return
    }
    $cards[$id].IsChecked = $true
    $settings.Model = $id
    Save-Settings
    if (-not $apply) { return }
    if (Test-Starting) {
        # cannot switch in the middle of a launch: do it as soon as the launch ends
        $script:pendingApply = $true
        Show-Balloon "启动完成后切换到：$(Get-ModelName $id)"
    } else {
        Start-Viewer
    }
}
function Select-NextModel {
    $ids = @($models | Where-Object { Test-ModelAvailable $_.Id } | ForEach-Object { $_.Id })
    $cur = [Array]::IndexOf($ids, (Get-SelectedModel))
    $next = $ids[($cur + 1) % $ids.Count]
    $running = ($script:viewerCount -gt 0) -or (Test-Starting)
    Select-Model $next $running
    if (-not $running) { Show-Balloon "已选：$(Get-ModelName $next)（按 $($script:hk[1]) 开启）" }
}
function Show-Panel {
    $window.Show()
    if ($window.WindowState -eq 'Minimized') { $window.WindowState = 'Normal' }
    [void]$window.Activate()
    $h = (New-Object System.Windows.Interop.WindowInteropHelper $window).Handle
    [P32]::SetForegroundWindow($h) | Out-Null
}
# do the settings on screen differ from what the running viewer uses?
function Test-SettingsChanged {
    $info = $script:viewerInfo
    if (-not $info) { return $false }
    if ($info.Model -ne (Get-SelectedModel)) { return $true }
    if ($info.Divergence -and [Math]::Abs([double]$info.Divergence - (Get-Divergence)) -gt 0.01) { return $true }
    if ($info.Fps -and [int]$info.Fps -ne (Get-SelectedFps)) { return $true }
    if ($settings.Source -eq 'window') {
        if (-not $info.Window) { return $true }
        if (Test-WindowResized) { return $true }
        $w = Resolve-CaptureWindow $script:windowList
        if (-not $w) { return $false }
        # same window = same handle (its title may have changed since, e.g. the next video)
        if ($script:launchWindow) { return ($w.Handle -ne $script:launchWindow.Handle) }
        return ($w.Title -ne $info.Window)
    }
    if ($info.Window) { return $true }
    $cap = Resolve-CaptureMonitor $script:monitors $settings.MonitorId
    if ($null -ne $info.Monitor -and $cap -and [int]$info.Monitor -ne $cap.Index) { return $true }
    return $false
}

# iw3 fixes the capture size at start: a resized window would be cropped or padded
$script:launchWindow = $null
$script:resizeWarn = $false
function Test-WindowResized {
    $lw = $script:launchWindow
    if (-not $lw -or -not $script:viewerInfo -or -not $script:viewerInfo.Window) { return $false }
    if (-not [P32]::IsWindow($lw.Handle) -or [P32]::IsIconic($lw.Handle)) { return $false }
    return ([P32]::WindowSize($lw.Handle) -ne $lw.Size)
}

function Update-Status {
    Update-ModelAvailability
    # monitors changed (e.g. VD connected)? rebuild the list, keeping the remembered monitor
    if ((Get-MonitorSignature (Get-Monitors)) -ne $script:monSignature) { Update-MonitorList }

    $starting = Test-Starting
    $applyNow = $false
    # launcher just finished: report the result
    if ($script:launcher -and -not $starting) {
        $code = $script:launcher.ExitCode
        $script:launcher = $null
        $script:userStopping = $false
        if ($code -eq 0 -and @(Get-ViewerWindows).Count -eq 0) { $code = 4 }   # died right after starting
        if ($code -ne 0) {
            $msg = switch ($code) {
                2 { '旧的 3D 窗口没能关掉。' }
                3 { '5 分钟内没等到 3D 窗口，已经停掉这次启动。' }
                4 { 'iw3 启动时就退出了。' }
                default { "启动器出错（代码 $code）。" }
            }
            # code 2 never started iw3, so the log belongs to the old viewer: do not quote it
            if ($code -ne 2) {
                $log = Read-LogTail
                if ($log.Error) { $msg += " $($log.Error)" }
            }
            Set-Error "启动失败：$msg"
            Show-Balloon "启动失败：$msg" 'Error'
            $script:pendingApply = $false
        } else {
            if ($script:pendingApply -and (Get-SelectedModel) -ne $script:launchModel) { $applyNow = $true }
            else { Show-Balloon "3D 已开启：$(Get-ModelName $script:launchModel)" }
            $script:pendingApply = $false
        }
    }

    $count = @(Get-ViewerWindows).Count
    if ($script:stopping -and ($count -eq 0 -or ([Environment]::TickCount - $script:stopAt) -gt 15000)) {
        $script:stopping = $false
    }
    if ($count -ne $script:viewerCount) {
        if ($count -gt 0) {
            $cl = @(Get-ViewerCommandLines) | Select-Object -First 1
            $script:viewerInfo = @{
                Model = (Get-Arg $cl 'depth-model'); Divergence = (Get-Arg $cl 'divergence'); Monitor = (Get-Arg $cl 'monitor-index')
                Fps = (Get-Arg $cl 'stream-fps')
                Window = (Get-WindowArg $cl)
            }
        } else {
            # viewer gone without us stopping it -> it crashed or was closed by hand
            if ($script:viewerCount -gt 0 -and -not $script:userStopping -and -not $starting) {
                $log = Read-LogTail
                if ($log.Error) { Set-Error "3D 画面意外退出：$($log.Error)"; Show-Balloon '3D 画面意外退出了' 'Error' }
            }
            $script:viewerInfo = $null
            if (-not $starting) { $script:userStopping = $false }
        }
        $script:viewerCount = $count
    }

    $running = $count -gt 0
    $busy = $starting -or $script:stopping
    if ($starting) {
        $ui.StatusDot.Fill = Brush '#F5B84A'
        $ui.StatusText.Text = "正在启动 · $(Get-ModelName $script:launchModel)"
        $trayText = '正在启动……'
    } elseif ($script:stopping) {
        $ui.StatusDot.Fill = Brush '#F5B84A'
        $ui.StatusText.Text = '正在关闭……'
        $trayText = '正在关闭……'
    } elseif ($running) {
        $info = $script:viewerInfo
        $ui.StatusDot.Fill = Brush '#3DD68C'
        $text = "运行中 · $(Get-ModelName $info.Model)"
        if ($info.Divergence) { $text += " · 强度 $($info.Divergence)" }
        if ($info.Fps) { $text += " · 上限 $(Get-FpsLabel $info.Fps)" }
        if ($info.Window) { $text += ' · 抓窗口' }
        if ($count -gt 1) { $text += " · $count 个实例" }
        $ui.StatusText.Text = $text
        $trayText = "运行中：$(Get-ModelName $info.Model)"
    } else {
        $ui.StatusDot.Fill = Brush '#6B6E78'
        $ui.StatusText.Text = '未运行'
        $trayText = '未运行'
    }

    # FPS from the log while running
    if ($running -and -not $busy) {
        $log = Read-LogTail
        if ($null -ne $log.Fps) {
            $ui.FpsText.Text = ('{0:0}' -f $log.Fps)
            $ui.FpsText.Foreground = Brush $(if ($log.Fps -ge 40) { '#3DD68C' } elseif ($log.Fps -ge 24) { '#F5C26B' } else { '#FF8A8A' })
            $ui.CapText.Text = ('处理能力约 {0:0} 帧 · 画面不动时会变低' -f $log.Capacity)
            $trayText += (' · {0:0} 帧' -f $log.Fps)
        } else {
            $ui.FpsText.Text = '—'
            $ui.CapText.Text = '等待数据……'
        }
        $ui.FpsBox.Visibility = 'Visible'
    } else {
        $ui.FpsBox.Visibility = 'Collapsed'
    }

    # main button
    $ui.ToggleBtn.IsEnabled = -not $busy
    if ($starting) {
        $ui.ToggleIcon.Text = [string][char]0xE895; $ui.ToggleText.Text = '启动中……'
    } elseif ($script:stopping) {
        $ui.ToggleIcon.Text = [string][char]0xE895; $ui.ToggleText.Text = '关闭中……'
    } elseif ($running) {
        $ui.ToggleIcon.Text = [string][char]0xE71A; $ui.ToggleText.Text = '关闭 3D'
    } else {
        $ui.ToggleIcon.Text = [string][char]0xE768; $ui.ToggleText.Text = '开启 3D'
    }
    $ui.ToggleBtn.Background = Brush $(if ($running -and -not $busy) { '#3A3D45' } else { '#5B8CFF' })
    $ui.ApplyBtn.Visibility = if ($running -and -not $busy -and (Test-SettingsChanged)) { 'Visible' } else { 'Collapsed' }
    if ($running -and (Test-WindowResized)) {
        $ui.WarnText.Text = '播放器窗口的大小变了：点「应用更改」重新开始，不然画面会被裁掉或留黑边。'
        $ui.WarnBar.Visibility = 'Visible'
        $script:resizeWarn = $true
    } elseif ($script:resizeWarn) {
        $script:resizeWarn = $false
        Update-SourceWarning
    }

    # tray
    $miToggle.Text = if ($running -or $starting) { "关闭 3D　$($script:hk[1])" } else { "开启 3D　$($script:hk[1])" }
    $miToggle.Enabled = -not $busy
    $miStatus.Text = $trayText
    $sel = Get-SelectedModel
    foreach ($k in $miModels.Keys) { $miModels[$k].Checked = ($k -eq $sel) }
    $tip = '2D→3D · ' + $trayText
    $tray.Text = $tip.Substring(0, [Math]::Min(63, $tip.Length))

    if ($applyNow) { Start-Viewer }   # a model was picked during the launch that just ended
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
$ui.ApplyBtn.Add_Click({ Invoke-Safe { Start-Viewer } })
$ui.ErrorClose.Add_Click({ Set-Error $null })
$ui.DownloadBtn.Add_Click({
    if (Test-Path $downloadBat) { Start-Process -FilePath $downloadBat -WorkingDirectory $root }
})
$ui.LogBtn.Add_Click({
    if (Test-Path $logPath) { Start-Process notepad.exe -ArgumentList "`"$logPath`"" }
    else { Show-Balloon '还没有日志，启动一次 3D 后就会有。' }
})
foreach ($rb in $cards.Values) {
    $rb.Add_Checked({
        param($sender, $e)
        $settings.Model = [string]$sender.Tag
        Save-Settings
        try { Update-Status } catch { }
    })
}
foreach ($rb in $fpsChips.Values) {
    $rb.Add_Checked({
        param($sender, $e)
        $settings.Fps = [int]$sender.Tag
        Save-Settings
        try { Update-Status } catch { }
    })
}
$ui.SrcMonitor.IsChecked = ($settings.Source -ne 'window')
$ui.SrcWindow.IsChecked = ($settings.Source -eq 'window')
Set-Source $settings.Source
$ui.SrcMonitor.Add_Checked({ Invoke-Safe { Set-Source 'monitor'; Save-Settings; Update-Status } })
$ui.SrcWindow.Add_Checked({ Invoke-Safe { Set-Source 'window'; Save-Settings; Update-Status } })
$ui.WinRefresh.Add_Click({ Invoke-Safe { Update-WindowList; Update-Status } })
$ui.WinMore.Add_Click({ Invoke-Safe { $script:showAllWindows = -not $script:showAllWindows; Update-WindowList } })
$ui.DivSlider.Add_ValueChanged({
    Update-DivText
    $settings.Divergence = Get-Divergence
    Save-Settings
    try { Update-Status } catch { }
})
foreach ($k in @($miModels.Keys)) {
    # no GetNewClosure: it would hide the script-scope functions; the item comes in as $sender
    $miModels[$k].Add_Click({ param($sender, $e) Invoke-Safe { Select-Model ([string]$sender.Tag) $true } })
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
$timer.Interval = [TimeSpan]::FromMilliseconds(1500)
$timer.Add_Tick({
    try {
        if ($showEvent.WaitOne(0)) { Show-Panel }   # a second start asked us to show up
        Update-Status
    } catch { }
})

Update-MonitorList
Update-Status
if (-not $nunifInstalled) { Set-Error '还没安装 iw3：请先双击 install.bat，装好后重新打开面板。' }
$timer.Start()
$window.Show()
[void]$app.Run()

# cleanup after the message loop ends
try { $hotkeys.Dispose() } catch { }
try { $tray.Dispose() } catch { }
$mutex.ReleaseMutex()
