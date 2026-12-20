# Launcher: global_rand_3d_playlist hybrid batch (2d_media_paths.txt; flat|fisheye per clip).
# Started from Windows PowerShell 5.1: run in PowerShell 7 (same window) when it is installed.
if ($PSVersionTable.PSVersion.Major -lt 7) {
    $pwsh = (Get-Command pwsh.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1).Source
    if (-not $pwsh) { $pwsh = Join-Path $env:ProgramFiles 'PowerShell\7\pwsh.exe' }
    if (Test-Path -LiteralPath $pwsh -PathType Leaf) {
        & $pwsh -NoLogo -NoProfile -ExecutionPolicy Bypass -File $PSCommandPath @args
        exit $LASTEXITCODE
    }
}
& "$PSScriptRoot\fisheye_batch\run_batch_vr_hybrid_rand.ps1" @args
exit $LASTEXITCODE
