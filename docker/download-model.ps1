# Download Lumine 2 model weights (18 GB) into the Docker named volume used by compose.yaml / test-deploy.ps1.
# The download runs inside a throwaway container, so the files land directly in Docker's storage
# (ext4 inside the Docker Desktop VM) instead of a slow Windows bind mount.
#
# Two sources are supported:
#   -Source modelscope   (default) ModelScope (modelscope.cn), a domestic CDN. The repository
#                                   LumineResearch/Lumine2 is a community mirror of the Hugging Face repo
#                                   with identical file names and sizes.
#   -Source huggingface            Hugging Face, by default through the HF_ENDPOINT mirror.
[CmdletBinding()]
param(
    [string]$Model = 'LumineResearch/Lumine2',
    [string]$Volume = 'lumine2-models',
    [ValidateSet('modelscope', 'huggingface')]
    [string]$Source = 'modelscope',
    # Mirror for users in mainland China; pass -HfEndpoint '' to use huggingface.co directly.
    [string]$HfEndpoint = 'https://hf-mirror.com',
    [string]$PipIndexUrl = 'https://pypi.tuna.tsinghua.edu.cn/simple',
    # Only verify an already downloaded volume against the official Hugging Face manifest.
    [switch]$VerifyOnly
)
$ErrorActionPreference = 'Stop'

# List instead of inspect: "docker volume inspect" writes to stderr when the volume does not exist yet,
# which PowerShell treats as a terminating error while ErrorActionPreference is Stop.
$existing = docker volume ls --quiet --filter "name=^${Volume}$"
if (-not $existing) {
    if ($VerifyOnly) { throw "Volume '$Volume' does not exist." }
    docker volume create $Volume | Out-Null
}

if (-not $VerifyOnly) {
    $download = if ($Source -eq 'modelscope') {
        'set -e; pip install -q modelscope && modelscope download --model $MODEL --local_dir /models && echo DOWNLOAD_DONE'
    } else {
        'set -e; pip install -q huggingface_hub[cli] && hf download $MODEL --local_dir /models && echo DOWNLOAD_DONE'
    }

    $dockerArgs = @('run', '--rm', '-v', "${Volume}:/models", '-e', "PIP_INDEX_URL=$PipIndexUrl")
    if ($Source -eq 'huggingface' -and $HfEndpoint) { $dockerArgs += @('-e', "HF_ENDPOINT=$HfEndpoint") }
    $dockerArgs += @('-e', "MODEL=$Model", 'python:3.13-slim', 'bash', '-c', $download)

    Write-Host "Downloading $Model from $Source into volume '$Volume' ..."
    $sw = [Diagnostics.Stopwatch]::StartNew()
    & docker @dockerArgs
    if ($LASTEXITCODE -ne 0) { throw "Model download failed (exit $LASTEXITCODE)." }
}

# Integrity check: every file must match the manifest of the official Hugging Face repository
# (path, size and hash), independent of the mirror the bytes came from.
Write-Host "Verifying the volume against the official Hugging Face manifest ..."
& docker run --rm -v "${Volume}:/models:ro" -v "${PSScriptRoot}/verify_model.py:/verify_model.py:ro" `
    python:3.13-slim python /verify_model.py $Model /models
if ($LASTEXITCODE -ne 0) { throw "Model verification FAILED; do not use volume '$Volume'." }
if (-not $VerifyOnly) { Write-Host ("Model ready in volume '{0}' after {1:N0} s." -f $Volume, $sw.Elapsed.TotalSeconds) }
