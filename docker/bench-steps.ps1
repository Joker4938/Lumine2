# Measure the per-step latency of the Lumine 2 server running in Docker.
#
# Starts a temporary server container, waits for /health, sends a few warm-up requests and then
# $Requests measured requests with a 1280x720 frame (the resolution the Windows client sends),
# samples GPU utilization/clocks while doing so, and summarises the timings the server itself
# records for every request (prefill_ms, decode_ms, total_ms).
#
# Usage (from the docker/ directory):
#   pwsh -File .\bench-steps.ps1                 # 20 measured requests
#   pwsh -File .\bench-steps.ps1 -Requests 50 -KeepRunning
#   pwsh -File .\bench-steps.ps1 -Frame C:\capture.png
[CmdletBinding()]
param(
    [string]$Image = 'lumine2-server:local',
    [string]$Container = 'lumine2-bench',
    [int]$Requests = 20,
    [string]$Frame = '',
    [string]$MaxLen = '32768',
    [switch]$KeepRunning
)
$ErrorActionPreference = 'Continue'
$here = $PSScriptRoot
$repo = Split-Path $here -Parent
$logDir = Join-Path $here 'logs'
New-Item -ItemType Directory -Force $logDir | Out-Null
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$base = 'http://127.0.0.1:8000'

function Fail($msg) { Write-Host "FAILED: $msg" -ForegroundColor Red; exit 1 }
function Median($values) { $s = @($values | Sort-Object); if (-not $s.Count) { return 0 }; $m = [int][math]::Floor($s.Count / 2); if ($s.Count % 2) { return $s[$m] } else { return ($s[$m - 1] + $s[$m]) / 2 } }

# ---- 1. frame: letterbox the source image onto a 1280x720 canvas -------------------------------
$source = if ($Frame) { $Frame } else { Join-Path $repo 'docs\teaser.jpg' }
$framePath = Join-Path $logDir "bench-frame-1280x720.jpg"
Add-Type -AssemblyName System.Drawing
$src = [System.Drawing.Image]::FromFile($source)
try {
    $bmp = New-Object System.Drawing.Bitmap 1280, 720
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.Clear([System.Drawing.Color]::Black)
    $scale = [Math]::Min(1280 / $src.Width, 720 / $src.Height)
    $w = [int]($src.Width * $scale); $h = [int]($src.Height * $scale)
    $g.DrawImage($src, [int]((1280 - $w) / 2), [int]((720 - $h) / 2), $w, $h)
    $bmp.Save($framePath, [System.Drawing.Imaging.ImageFormat]::Jpeg)
    $g.Dispose(); $bmp.Dispose()
} finally { $src.Dispose() }
Write-Host "frame: $source -> $framePath (1280x720)"

# ---- 2. server container ----------------------------------------------------------------------
docker rm -f $Container 2>$null | Out-Null
$vramBefore = (nvidia-smi --query-gpu=memory.used --format=csv,noheader,nounits) | Select-Object -First 1
docker run -d --name $Container --gpus all --shm-size=4g `
    -p 127.0.0.1:8000:8000 `
    -e MAX_LEN=$MaxLen -e MODEL_PATH=/models `
    -v lumine2-cache:/cache -v lumine2-models:/models:ro `
    $Image | Out-Null
if ($LASTEXITCODE -ne 0) { Fail 'docker run failed (is port 8000 already in use?)' }
$sw = [Diagnostics.Stopwatch]::StartNew()
$healthy = $false
while ($sw.Elapsed.TotalMinutes -lt 30) {
    try { $null = Invoke-RestMethod "$base/health" -TimeoutSec 5; $healthy = $true; break } catch { }
    if (-not (docker ps -q -f "name=^/${Container}$")) { break }
    Start-Sleep 5
}
if (-not $healthy) { docker logs --tail 40 $Container 2>&1; docker rm -f $Container | Out-Null; Fail 'server did not become healthy' }
$vramAfter = (nvidia-smi --query-gpu=memory.used --format=csv,noheader,nounits) | Select-Object -First 1
Write-Host ("server healthy after {0:N0} s; VRAM {1:N0} MiB -> {2:N0} MiB (server uses ~{3:N0} MiB)" -f $sw.Elapsed.TotalSeconds, $vramBefore, $vramAfter, ($vramAfter - $vramBefore))

# ---- 3. requests -------------------------------------------------------------------------------
$promptFile = Join-Path $repo 'server\sash\assets\default_prompt.txt'
$system = (Get-Content $promptFile -Raw -Encoding UTF8).Replace('<thinking_mode>', 'Adaptive Thinking').Replace('<instruction>', 'Progress through the main storyline.')
$frameB64 = [Convert]::ToBase64String([IO.File]::ReadAllBytes($framePath))
$body = @{
    messages = @(
        @{ role = 'system'; content = $system },
        @{ role = 'user'; content = @( @{ type = 'image_url'; image_url = @{ url = 'data:image/jpeg;base64,' + $frameB64 } } ) }
    )
    max_tokens = 512
} | ConvertTo-Json -Depth 8 -Compress
$bytes = [Text.Encoding]::UTF8.GetBytes($body)

$sampler = Start-Job -ArgumentList (Join-Path $logDir "bench-gpu-$stamp.log") -ScriptBlock {
    param($log)
    1..4000 | ForEach-Object {
        $done = Test-Path "$log.stop"
        if ($done) { break }
        nvidia-smi --query-gpu=utilization.gpu,clocks.sm,power.draw --format=csv,noheader,nounits >> $log
        Start-Sleep -Milliseconds 500
    }
}
$gpuLog = Join-Path $logDir "bench-gpu-$stamp.log"
$clientMs = @()
$contents = @()
$warmup = 3
for ($i = 1; $i -le ($warmup + $Requests); $i++) {
    $t = [Diagnostics.Stopwatch]::StartNew()
    try {
        $resp = Invoke-RestMethod "$base/v1/chat/completions" -Method Post -ContentType 'application/json; charset=utf-8' -Body $bytes -TimeoutSec 300
    } catch {
        Write-Host "request #$i failed: $($_.Exception.Message)"
        break
    }
    $t.Stop()
    $content = $resp.choices[0].message.content
    if ($i -gt $warmup) { $clientMs += [int]$t.Elapsed.TotalMilliseconds; $contents += $content }
    if ($i -le 3 -or $i % 10 -eq 0) { Write-Host ("request #{0,-3} {1,5} ms  {2}" -f $i, [int]$t.Elapsed.TotalMilliseconds, $content.Substring(0, [Math]::Min(70, $content.Length))) }
}
New-Item -ItemType File -Force "$gpuLog.stop" | Out-Null
$gpu = @(); try { $gpu = @(Receive-Job $sampler -Wait -AutoRemoveJob -ErrorAction SilentlyContinue) } catch { }
Remove-Item "$gpuLog.stop" -ErrorAction SilentlyContinue
$gpuRows = @(Get-Content $gpuLog -ErrorAction SilentlyContinue | ForEach-Object { , ($_ -split ',\s*' | ForEach-Object { [double]$_ }) })

# ---- 4. server-side timings --------------------------------------------------------------------
$server = docker logs $Container 2>&1
$server | Set-Content (Join-Path $logDir "bench-server-$stamp.log")
$metrics = @($server | Where-Object { $_ -match "'event': 'request'" } | ForEach-Object {
    $line = $_
    $get = { param($k) if ($line -match "'$k':\s*([0-9.]+)") { [double]$Matches[1] } else { $null } }
    [pscustomobject]@{
        prefill = & $get 'prefill_ms'; decode = & $get 'decode_ms'; total = & $get 'total_ms'
        image = & $get 'image_predecode_ms'; parse = & $get 'parse_ms'; gpu = & $get 'gpu_wall_ms'
        thought = ($line -match "'reasoning_body':\s*([1-9][0-9]*)")
    }
})
$measured = @($metrics | Select-Object -Last $Requests)

# ---- 5. summary --------------------------------------------------------------------------------
Write-Host ''
Write-Host ("measured requests: {0}   (client-side, Windows -> Docker -> server)" -f $clientMs.Count)
if ($clientMs.Count) {
    Write-Host ("  client total   min {0,5} ms   median {1,5} ms   max {2,5} ms" -f ($clientMs | Measure-Object -Minimum).Minimum, (Median $clientMs), ($clientMs | Measure-Object -Maximum).Maximum)
}
if ($measured.Count) {
    foreach ($k in 'prefill', 'decode', 'total', 'image', 'parse', 'gpu') {
        $v = @($measured | ForEach-Object { $_.$k } | Where-Object { $null -ne $_ })
        if ($v.Count) { Write-Host ("  server {0,-8} min {1,7:N1} ms   median {2,7:N1} ms   max {3,7:N1} ms" -f $k, ($v | Measure-Object -Minimum).Minimum, (Median $v), ($v | Measure-Object -Maximum).Maximum) }
    }
    $thoughts = @($measured | Where-Object { $_.thought }).Count
    Write-Host ("  responses with a thought before the action: {0} / {1}" -f $thoughts, $measured.Count)
}
if ($gpuRows.Count) {
    $u = $gpuRows | ForEach-Object { $_[0] }; $c = $gpuRows | ForEach-Object { $_[1] }; $p = $gpuRows | ForEach-Object { $_[2] }
    Write-Host ("  GPU during the run: utilization median {0:N0}% max {1:N0}%; SM clock median {2:N0} MHz max {3:N0} MHz; power max {4:N0} W" -f (Median $u), ($u | Measure-Object -Maximum).Maximum, (Median $c), ($c | Measure-Object -Maximum).Maximum, ($p | Measure-Object -Maximum).Maximum)
}
Write-Host "sample response: $($contents | Select-Object -First 1)"
Write-Host "server log: $(Join-Path $logDir "bench-server-$stamp.log")"

if ($KeepRunning) { Write-Host "container $Container left running (stop with: docker rm -f $Container)" }
else { docker rm -f $Container | Out-Null; Write-Host "container $Container stopped and removed" }
