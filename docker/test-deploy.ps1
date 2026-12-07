# End-to-end Docker deployment test for the Lumine 2 server.
#
# Steps: docker environment -> model download (background) -> image build -> GPU smoke test
#        -> start container -> wait for /health -> inference requests from the Windows host
#        -> collect logs -> stop the container (volumes are kept).
# Every step writes its full output to docker/logs/<step>-<timestamp>.log.
#
# Usage (from the docker/ directory):
#   pwsh -File .\test-deploy.ps1                      # full run
#   pwsh -File .\test-deploy.ps1 -KeepRunning         # leave the server container running at the end
#   pwsh -File .\test-deploy.ps1 -SkipBuild -SkipModelDownload   # reuse an existing image and model volume
[CmdletBinding()]
param(
    [switch]$SkipBuild,
    [switch]$SkipModelDownload,
    [switch]$KeepRunning,
    [string]$Image = 'lumine2-server:local',
    [string]$Container = 'lumine2-server-test',
    [string]$HfEndpoint = 'https://hf-mirror.com',
    [int]$HealthTimeoutMin = 40,
    [int]$ModelTimeoutMin = 120
)
$ErrorActionPreference = 'Continue'
$here = $PSScriptRoot
$repo = Split-Path $here -Parent
$logDir = Join-Path $here 'logs'
New-Item -ItemType Directory -Force $logDir | Out-Null
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'

function Step($msg) { Write-Host ''; Write-Host "===== [$(Get-Date -Format HH:mm:ss)] $msg =====" -ForegroundColor Cyan }
function Fail($msg) { Write-Host "FAILED: $msg" -ForegroundColor Red; exit 1 }

# ---------------------------------------------------------------- 0/7 environment
Step '0/7 Docker environment'
docker version --format 'client={{.Client.Version}} server={{.Server.Version}}'
if ($LASTEXITCODE -ne 0) { Fail 'Docker daemon is not reachable. Is Docker Desktop running?' }
$memBytes = [int64](docker info --format '{{.MemTotal}}')
$ncpu = docker info --format '{{.NCPU}}'
Write-Host ("docker VM: cpus={0}  memory={1:N1} GB" -f $ncpu, ($memBytes / 1GB))
docker info --format 'runtimes={{range $k, $v := .Runtimes}}{{$k}} {{end}} registry mirrors={{.RegistryConfig.Mirrors}}'
nvidia-smi --query-gpu=name,memory.used,memory.total --format=csv,noheader

# ---------------------------------------------------------------- 1/7 model download (background)
Step '1/7 Model download'
$modelProc = $null
if ($SkipModelDownload) {
    Write-Host 'skipped (-SkipModelDownload); expecting volume lumine2-models to exist'
} else {
    $modelLog = Join-Path $logDir "model-$stamp.log"
    $hostExe = if ($PSVersionTable.PSVersion.Major -ge 6) { Join-Path $PSHOME 'pwsh.exe' } else { 'powershell.exe' }
    $modelProc = Start-Process -FilePath $hostExe -ArgumentList @(
        '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $here 'download-model.ps1'), '-HfEndpoint', $HfEndpoint
    ) -RedirectStandardOutput $modelLog -RedirectStandardError "$modelLog.err" -PassThru -WindowStyle Hidden
    Write-Host "started in background (pid $($modelProc.Id)); log: $modelLog"
}

# ---------------------------------------------------------------- 2/7 image build
Step '2/7 Image build'
$buildLog = Join-Path $logDir "build-$stamp.log"
if ($SkipBuild) {
    Write-Host 'skipped (-SkipBuild)'
} else {
    # Each nvcc job peaks at roughly 4-5 GB with NVCC_THREADS=2; size the parallelism to the VM memory.
    $jobs = if ($memBytes -ge 28GB) { 6 } elseif ($memBytes -ge 18GB) { 4 } else { 2 }
    Write-Host "building $Image with source compilation (flash-attn / causal-conv1d), MAX_JOBS=$jobs NVCC_THREADS=2 (log: $buildLog)"
    $sw = [Diagnostics.Stopwatch]::StartNew()
    docker build --progress=plain --build-arg MAX_JOBS=$jobs --build-arg NVCC_THREADS=2 `
        -f (Join-Path $here 'Dockerfile') -t $Image $repo *> $buildLog
    if ($LASTEXITCODE -ne 0) {
        Get-Content $buildLog -Tail 80
        Fail "image build failed, see $buildLog"
    }
    Write-Host ("build finished in {0:N0} min" -f $sw.Elapsed.TotalMinutes)
}
docker image ls $Image --format 'image={{.Repository}}:{{.Tag}}  size={{.Size}}'
if ($LASTEXITCODE -ne 0) { Fail "image $Image not found" }

# The base image was pulled through registry mirrors, so compare its digest with the value Docker Hub
# publishes for this tag (recorded from the Docker Hub API: index digest and amd64 manifest digest).
$baseRef = 'nvidia/cuda:13.0.2-devel-ubuntu24.04'
$baseDigest = 'sha256:5dc1bca23d05bd37b011be68ec470c03b403a5da07ec3a86e41af9470e9d0cc6'
# BuildKit keeps the base image in its own store, so read the digest it resolved from the build log
# (BuildKit truncates long lines there, hence the prefix comparison) and fall back to the image store.
$resolved = $null
$newestBuildLog = Get-ChildItem (Join-Path $logDir 'build-*.log') -ErrorAction SilentlyContinue | Sort-Object LastWriteTime | Select-Object -Last 1
if ($newestBuildLog) {
    $match = Select-String -Path $newestBuildLog.FullName -Pattern 'FROM docker\.io/nvidia/cuda:[^ ]+@(sha256:[0-9a-f]{32,})' | Select-Object -First 1
    if ($match) { $resolved = $match.Matches[0].Groups[1].Value }
}
if ($resolved) {
    $prefixLen = [Math]::Min($resolved.Length - 7, $baseDigest.Length - 7)
    if (-not $resolved.StartsWith($baseDigest.Substring(0, 7 + $prefixLen))) { Fail "base image digest mismatch: build used $resolved, Docker Hub publishes $baseDigest" }
    Write-Host "base image digest matches Docker Hub: $baseRef -> $resolved"
} else {
    $repoDigests = docker image inspect --format '{{json .RepoDigests}}' $baseRef 2>$null
    if ($repoDigests) {
        $digestList = @(($repoDigests | ConvertFrom-Json) | ForEach-Object { ($_ -split '@')[1] })
        if (-not @($digestList | Where-Object { $_ -eq $baseDigest }).Count) { Fail "base image digest mismatch for ${baseRef}: $($digestList -join ', ')" }
        Write-Host "base image digest matches Docker Hub: $baseRef -> $($digestList -join ', ')"
    } else {
        Write-Host "WARNING: could not determine the digest of $baseRef (no build log, not in the image store)"
    }
}

# ---------------------------------------------------------------- 3/7 GPU smoke test
Step '3/7 GPU smoke test inside the container (no model needed)'
$smokeLog = Join-Path $logDir "smoke-$stamp.log"
# The image's entrypoint is start.sh; override it so that check_install itself runs.
docker run --rm --gpus all --entrypoint python $Image -m sash.check_install --smoke *> $smokeLog
$smokeExit = $LASTEXITCODE
Get-Content $smokeLog -Tail 40
if ($smokeExit -ne 0) { Fail "GPU smoke test failed (exit $smokeExit), see $smokeLog" }

# ---------------------------------------------------------------- 4/7 model volume
Step '4/7 Wait for the model download'
if ($modelProc) {
    $deadline = (Get-Date).AddMinutes($ModelTimeoutMin)
    while (-not $modelProc.HasExited -and (Get-Date) -lt $deadline) { Start-Sleep 15 }
    if (-not $modelProc.HasExited) { Fail "model download still running after $ModelTimeoutMin min (log: $modelLog)" }
    Get-Content $modelLog -Tail 25
    if (Test-Path "$modelLog.err") { Get-Content "$modelLog.err" -Tail 10 }
    if ($modelProc.ExitCode -ne 0) { Fail "model download failed (exit $($modelProc.ExitCode)), see $modelLog" }
}
if ($SkipModelDownload) {
    # Re-verify an existing volume against the official Hugging Face manifest before using it.
    try {
        & (Join-Path $here 'download-model.ps1') -VerifyOnly
    } catch {
        Fail "model volume verification failed: $_"
    }
} else {
    docker run --rm --entrypoint bash -v lumine2-models:/models:ro $Image -c 'du -sh /models && ls /models'
    if ($LASTEXITCODE -ne 0) { Fail 'cannot read volume lumine2-models' }
}

# ---------------------------------------------------------------- 5/7 start + health
Step '5/7 Start the server container and wait for /health'
docker rm -f $Container 2>$null | Out-Null
docker run -d --name $Container --gpus all --shm-size=4g `
    -p 127.0.0.1:8000:8000 `
    -e MAX_LEN=32768 -e MODEL_PATH=/models `
    -v lumine2-cache:/cache -v lumine2-models:/models:ro `
    $Image
if ($LASTEXITCODE -ne 0) { Fail 'docker run failed (is port 8000 already in use?)' }

$healthy = $false
$sw = [Diagnostics.Stopwatch]::StartNew()
while ($sw.Elapsed.TotalMinutes -lt $HealthTimeoutMin) {
    try { $health = Invoke-RestMethod 'http://127.0.0.1:8000/health' -TimeoutSec 5; $healthy = $true; break } catch { }
    if (-not (docker ps -q -f "name=^/${Container}$")) { break }
    Start-Sleep 10
}
if (-not $healthy) {
    docker logs --tail 100 $Container 2>&1 | Set-Content (Join-Path $logDir "server-$stamp.log")
    docker logs --tail 60 $Container 2>&1
    Fail "server did not become healthy within $HealthTimeoutMin min"
}
Write-Host ("healthy after {0:N0} s" -f $sw.Elapsed.TotalSeconds)
$healthJson = $health | ConvertTo-Json -Depth 5
$healthJson | Set-Content (Join-Path $logDir "health-$stamp.json")
Write-Host $healthJson
nvidia-smi --query-gpu=memory.used,memory.total --format=csv,noheader

# ---------------------------------------------------------------- 6/7 inference
Step '6/7 Inference requests from the Windows host (through the published port)'
$promptFile = Join-Path $repo 'server\sash\assets\default_prompt.txt'
$system = (Get-Content $promptFile -Raw -Encoding UTF8).Replace('<thinking_mode>', 'Adaptive Thinking').Replace('<instruction>', 'Progress through the main storyline.')
$frameB64 = [Convert]::ToBase64String([IO.File]::ReadAllBytes((Join-Path $repo 'docs\teaser.jpg')))
$body = @{
    messages = @(
        @{ role = 'system'; content = $system },
        @{ role = 'user'; content = @( @{ type = 'image_url'; image_url = @{ url = 'data:image/jpeg;base64,' + $frameB64 } } ) }
    )
    max_tokens = 512
} | ConvertTo-Json -Depth 8 -Compress
$inferLog = Join-Path $logDir "inference-$stamp.log"
foreach ($i in 1..3) {
    $sw.Restart()
    try {
        $resp = Invoke-RestMethod 'http://127.0.0.1:8000/v1/chat/completions' -Method Post `
            -ContentType 'application/json; charset=utf-8' -Body ([Text.Encoding]::UTF8.GetBytes($body)) -TimeoutSec 600
        $ms = [int]$sw.Elapsed.TotalMilliseconds
        $content = $resp.choices[0].message.content
        Write-Host "request #$i : $ms ms"
        Write-Host $content
        "request #$i : $ms ms`n$content`n" | Add-Content $inferLog
    } catch {
        Write-Host "request #$i failed: $($_.Exception.Message)"
        if ($_.ErrorDetails.Message) { Write-Host $_.ErrorDetails.Message }
        docker logs --tail 60 $Container 2>&1
        Fail 'inference request failed'
    }
}

# ---------------------------------------------------------------- 7/7 wrap up
Step '7/7 Collect logs and stop the test container'
docker logs $Container 2>&1 | Set-Content (Join-Path $logDir "server-$stamp.log")
docker exec $Container nvidia-smi --query-gpu=memory.used,memory.total --format=csv,noheader
if ($KeepRunning) {
    Write-Host "container $Container is still running (stop with: docker rm -f $Container)"
} else {
    docker rm -f $Container | Out-Null
    Write-Host "container $Container stopped and removed; volumes lumine2-cache and lumine2-models are kept"
}
Write-Host ''
Write-Host "ALL STEPS PASSED. Logs: $logDir"
