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
    @{ Id = 'Distill_Any_B'; Name = '推荐';    Note = '约 45 帧，边缘锐利，大多数人选这个就够'; GB = 0.4
       File = 'distill_any_depth_vitb.safetensors'
       Url = 'https://huggingface.co/xingyang1/Distill-Any-Depth/resolve/main/base/model.safetensors?download=true' },
    @{ Id = 'Any_V2_B';      Name = '清晰';    Note = '约 44 帧';                               GB = 0.4
       File = 'depth_anything_v2_vitb.pth'
       Url = 'https://huggingface.co/depth-anything/Depth-Anything-V2-Base/resolve/main/depth_anything_v2_vitb.pth' },
    @{ Id = 'Any_V2_L';      Name = '超清';    Note = '约 26 帧，细节最多，需要高端显卡';       GB = 1.3
       File = 'depth_anything_v2_vitl.pth'
       Url = 'https://huggingface.co/depth-anything/Depth-Anything-V2-Large/resolve/main/depth_anything_v2_vitl.pth' },
    @{ Id = 'Distill_Any_L'; Name = '超清·锐'; Note = '约 26 帧，需要高端显卡';                 GB = 1.3
       File = 'distill_any_depth_vitl.safetensors'
       Url = 'https://huggingface.co/xingyang1/Distill-Any-Depth/resolve/main/large/model.safetensors?download=true' }
)
foreach ($f in $files) { $f.Have = Test-Path (Join-Path $dir $f.File) }

Write-Host ''
Write-Host '==== 下载高清深度模型 ====' -ForegroundColor Cyan
Write-Host '这些模型权重的许可证是 CC BY-NC 4.0：只能用于非商业用途（个人观看没问题）。'
Write-Host '  Depth Anything V2 (Base/Large): https://github.com/DepthAnything/Depth-Anything-V2'
Write-Host '  Distill Any Depth (Base/Large): https://github.com/Westlake-AGI-Lab/Distill-Any-Depth'
Write-Host '帧数为 RTX 5090 实测，显卡越弱越慢；不确定就只下「推荐」。'
Write-Host ''
if (@($files | Where-Object { -not $_.Have }).Count -eq 0) { Write-Host '全部模型都已下载。' -ForegroundColor Green; exit 0 }
for ($i = 0; $i -lt $files.Count; $i++) {
    $f = $files[$i]
    if ($f.Have) {
        Write-Host ("  [{0}] {1,-6} {2,-14} 已下载" -f ($i + 1), $f.Name, $f.Id) -ForegroundColor DarkGray
    } else {
        Write-Host ("  [{0}] {1,-6} {2,-14} {3} GB  {4}" -f ($i + 1), $f.Name, $f.Id, $f.GB, $f.Note)
    }
}
Write-Host ''

# pick models: numbers like "1" or "1 3", A = everything not downloaded yet, empty = cancel
$todo = @()
while ($true) {
    $ans = (Read-Host '要下载哪几个？输入编号（如 1 或 1 3），A = 全部未下载的，直接回车 = 取消').Trim()
    if (-not $ans) { Write-Host '已取消。'; exit 0 }
    if ($ans -match '^[Aa]$') { $todo = @($files | Where-Object { -not $_.Have }); break }
    $nums = @($ans -split '[\s,，、]+' | Where-Object { $_ })
    $bad = @($nums | Where-Object { $_ -notmatch '^\d+$' -or [int]$_ -lt 1 -or [int]$_ -gt $files.Count })
    if ($bad.Count -gt 0) { Write-Host "  看不懂：$($bad -join ' ')，请输入 1~$($files.Count) 的编号。" -ForegroundColor Yellow; continue }
    $todo = @($nums | ForEach-Object { [int]$_ } | Sort-Object -Unique | ForEach-Object { $files[$_ - 1] } | Where-Object { -not $_.Have })
    if ($todo.Count -eq 0) { Write-Host '  选中的都已经下载过了。' -ForegroundColor Yellow; continue }
    break
}
$total = 0.0; foreach ($f in $todo) { $total += $f.GB }   # Measure-Object cannot read hashtable keys in PS 5
Write-Host ''
Write-Host ("将下载：{0}，共约 {1} GB" -f (($todo | ForEach-Object { $_.Name }) -join '、'), $total)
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
    Write-Host "下载 $($f.Name) $($f.Id)（$($f.GB) GB）……"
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
if ($failed -eq 0) { Write-Host '下载完成，面板里对应的模型会自动变成可选。' -ForegroundColor Green }
else { Write-Host "$failed 个模型下载失败，请检查网络后重新运行。" -ForegroundColor Yellow; exit 1 }
