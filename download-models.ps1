# Downloads the sharper depth models that iw3 does not fetch by itself.
# Their weights are licensed CC BY-NC 4.0 (non-commercial use only), so the user has to agree first.
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $MyInvocation.MyCommand.Path
$pkg = if (Test-Path (Join-Path $root 'nunif-windows\setenv.bat')) { Join-Path $root 'nunif-windows' } else { $root }
if (-not (Test-Path (Join-Path $pkg 'nunif\iw3'))) {
    Write-Host '还没安装 iw3，请先运行 install.bat。' -ForegroundColor Red
    exit 1
}
$dir = Join-Path $pkg 'nunif\iw3\pretrained_models\hub\checkpoints'

$files = @(
    @{ Name = '推荐  Distill_Any_B'; File = 'distill_any_depth_vitb.safetensors'; Size = '0.4 GB'
       Url = 'https://huggingface.co/xingyang1/Distill-Any-Depth/resolve/main/base/model.safetensors?download=true' },
    @{ Name = '清晰  Any_V2_B';      File = 'depth_anything_v2_vitb.pth';         Size = '0.4 GB'
       Url = 'https://huggingface.co/depth-anything/Depth-Anything-V2-Base/resolve/main/depth_anything_v2_vitb.pth' },
    @{ Name = '超清  Any_V2_L';      File = 'depth_anything_v2_vitl.pth';         Size = '1.3 GB'
       Url = 'https://huggingface.co/depth-anything/Depth-Anything-V2-Large/resolve/main/depth_anything_v2_vitl.pth' },
    @{ Name = '超清·锐 Distill_Any_L'; File = 'distill_any_depth_vitl.safetensors'; Size = '1.3 GB'
       Url = 'https://huggingface.co/xingyang1/Distill-Any-Depth/resolve/main/large/model.safetensors?download=true' }
)

Write-Host ''
Write-Host '==== 下载高清深度模型 ====' -ForegroundColor Cyan
Write-Host '这些模型权重的许可证是 CC BY-NC 4.0：只能用于非商业用途（个人观看没问题）。'
Write-Host '  Depth Anything V2 (Base/Large): https://github.com/DepthAnything/Depth-Anything-V2'
Write-Host '  Distill Any Depth (Base/Large): https://github.com/Westlake-AGI-Lab/Distill-Any-Depth'
Write-Host ''
$todo = @($files | Where-Object { -not (Test-Path (Join-Path $dir $_.File)) })
if ($todo.Count -eq 0) { Write-Host '全部模型都已下载。' -ForegroundColor Green; exit 0 }
foreach ($f in $todo) { Write-Host ("  - {0}  ({1})" -f $f.Name, $f.Size) }
Write-Host ''
$ans = Read-Host '同意仅用于非商业用途并开始下载？(Y/N)'
if ($ans -notmatch '^[Yy]') { Write-Host '已取消。'; exit 0 }

New-Item -ItemType Directory -Force -Path $dir | Out-Null
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$curl = Join-Path $env:SystemRoot 'System32\curl.exe'
$failed = 0
foreach ($f in $todo) {
    $dest = Join-Path $dir $f.File
    $part = "$dest.part"
    Write-Host ''
    Write-Host "下载 $($f.Name) ($($f.Size)) ……"
    try {
        if (Test-Path $curl) {
            # curl shows progress and can resume a broken download (-C -)
            & $curl -L --fail --retry 3 -C - -o $part $f.Url
            if ($LASTEXITCODE -ne 0) { throw "curl 错误码 $LASTEXITCODE" }
        } else {
            $ProgressPreference = 'SilentlyContinue'
            Invoke-WebRequest -Uri $f.Url -OutFile $part -UseBasicParsing
        }
        Move-Item -Force $part $dest
        Write-Host '  完成' -ForegroundColor Green
    } catch {
        $failed++
        Write-Host "  失败：$($_.Exception.Message)（再次运行会断点续传）" -ForegroundColor Red
    }
}
Write-Host ''
if ($failed -eq 0) { Write-Host '全部下载完成，面板里对应的模型会自动变成可选。' -ForegroundColor Green }
else { Write-Host "$failed 个模型下载失败，请检查网络后重新运行。" -ForegroundColor Yellow; exit 1 }
