# Installs nunif (which contains iw3) into .\nunif-windows, adds the Python headers the compile speed-up
# (torch.compile) needs, and puts a "3D 控制面板" shortcut on the desktop.
# Started by install.bat. Running it again updates an existing install.
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $MyInvocation.MyCommand.Path
$pkg = Join-Path $root 'nunif-windows'
$zipUrl = 'https://github.com/nagadomi/nunif/releases/download/0.0.0/nunif-windows.zip'

Write-Host ''
Write-Host '==== iw3 VR 2D→3D 面板 安装 ====' -ForegroundColor Cyan
Write-Host "安装位置：$pkg"
Write-Host '需要下载约 4~6 GB（Python、PyTorch、模型），请保持网络畅通。'
Write-Host ''

try {
    if (-not (Test-Path (Join-Path $pkg 'install.bat'))) {
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        $zip = Join-Path $env:TEMP 'nunif-windows.zip'
        Write-Host "[1/4] 下载 nunif 安装包：$zipUrl"
        $ProgressPreference = 'SilentlyContinue'   # the progress bar makes Invoke-WebRequest very slow
        Invoke-WebRequest -Uri $zipUrl -OutFile $zip -UseBasicParsing
        Write-Host '      解压……'
        New-Item -ItemType Directory -Force -Path $pkg | Out-Null
        Expand-Archive -Path $zip -DestinationPath $pkg -Force
        # the zip may or may not contain a top-level nunif-windows folder
        $inner = Join-Path $pkg 'nunif-windows'
        if (-not (Test-Path (Join-Path $pkg 'install.bat')) -and (Test-Path (Join-Path $inner 'install.bat'))) {
            Get-ChildItem -Force $inner | Move-Item -Destination $pkg
            Remove-Item $inner -Recurse -Force
        }
        Remove-Item $zip -Force -ErrorAction SilentlyContinue
        if (-not (Test-Path (Join-Path $pkg 'install.bat'))) { throw '解压后没找到 install.bat，安装包结构可能变了。' }
    } else {
        Write-Host '[1/4] 已有 nunif-windows，跳过下载，直接更新。'
    }

    Write-Host '[2/4] 运行 nunif 安装程序（下载 Python / PyTorch，时间较长；结束时按任意键继续）'
    Push-Location $pkg
    & cmd.exe /c install.bat
    $rc = $LASTEXITCODE
    Pop-Location
    if ($rc -ne 0) { throw "nunif 安装程序返回错误码 $rc，请查看上面的输出。" }

    Write-Host '[3/4] 安装编译加速要用的 Python 开发文件（装不上也不影响正常使用）'
    $pyHeader = Join-Path $pkg 'python\include\Python.h'
    $devBat = Join-Path $pkg 'torch_compile\install_python_dev.bat'
    if (Test-Path $pyHeader) {
        Write-Host '      已经装过，跳过。'
    } elseif (Test-Path $devBat) {
        # < nul: the script ends with "pause"
        & cmd.exe /c "`"$devBat`" < nul" | Out-Host
        if (-not (Test-Path $pyHeader)) {
            Write-Host '      没装上，编译加速暂时用不了；以后可以在面板里点「安装」再试。' -ForegroundColor Yellow
        }
    } else {
        Write-Host '      这个版本的 nunif 没带安装脚本，跳过（编译加速用不了）。' -ForegroundColor Yellow
    }

    Write-Host '[4/4] 创建桌面快捷方式'
    $desktop = [Environment]::GetFolderPath('Desktop')
    $ws = New-Object -ComObject WScript.Shell
    $lnk = $ws.CreateShortcut((Join-Path $desktop '3D 控制面板.lnk'))
    $lnk.TargetPath = Join-Path $root '3D控制面板.bat'
    $lnk.WorkingDirectory = $root
    $lnk.WindowStyle = 7   # minimized: the bat only starts the panel
    $ico = Join-Path $pkg 'nunif\iw3\desktop\icon.ico'
    if (Test-Path $ico) { $lnk.IconLocation = $ico }
    $lnk.Save()

    Write-Host ''
    Write-Host '安装完成！' -ForegroundColor Green
    Write-Host '· 双击桌面上的「3D 控制面板」打开面板。'
    Write-Host '· 想要更清晰的模型：运行「下载高清模型.bat」（仅限非商业用途）。'
} catch {
    Write-Host ''
    Write-Host "安装失败：$($_.Exception.Message)" -ForegroundColor Red
    exit 1
}
