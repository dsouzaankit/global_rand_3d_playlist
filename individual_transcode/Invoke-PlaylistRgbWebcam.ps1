#Requires -Version 5.1
<#
.SYNOPSIS
  Workflow start / end hook: the laptop's RGB webcam off while a 3d_playlist_local workflow runs,
  so Windows Hello face unlock uses the IR webcam alone and works in low light (PC locked by the
  Quest XR lock, dark room).

.DESCRIPTION
  Thin wrapper around windows_tools\Set-RgbWebcam.ps1 (shared with the Loop Segments PC companion):
    -Hold    at workflow start (Start-PlaylistQuestSession.ps1): this workflow window becomes a holder.
    -Release at workflow end (Invoke-DlnaWorkflowQuitCleanup in Invoke-LeafFfmpegControl.ps1), and as
             a fallback after End session / once every workflow is gone (a killed window never ran its
             own quit; Release without -WorkflowPid drops holders whose process has ended).
  The webcam comes back on only when no holder is left (another workflow or the companion still
  running keeps it off) and only if a hold turned it off, 30 min after that last release (a new
  hold before then keeps it off).

  Never fails or stops the workflow: windows_tools not found, no webcam / no RGB webcam, scheduled
  tasks not registered, any error = one line, and the workflow goes on. Runs in-process (5.1 or 7),
  ~1-3 s when it switches the webcam.

  windows_tools: $env:WINDOWS_TOOLS_REPO, else <scripts root>\windows_tools (Resolve-AllScriptsRoot.ps1),
  else a windows_tools folder next to any parent folder, else P:\all_scripts\windows_tools.
  One-time setup (one UAC prompt): <windows_tools>\Set-RgbWebcam.ps1 -Register
  Off: $env:PLAYLIST_RGB_WEBCAM = '0', or "rgbWebcamOff": false in quest\playlist-quest.json.
#>
[CmdletBinding()]
param(
    [Parameter(ParameterSetName = 'Hold', Mandatory)][switch] $Hold,
    [Parameter(ParameterSetName = 'Release', Mandatory)][switch] $Release,
    # Hold: the workflow window (default this process). Release: that holder; 0 = only ended holders.
    [int] $WorkflowPid = 0,
    [string] $WorkflowName = ''
)

try {
    $label = 'RGB webcam:'
    if ($Hold) {
        if ($env:PLAYLIST_RGB_WEBCAM -eq '0') { Write-Host "$label left as it is (PLAYLIST_RGB_WEBCAM=0)."; return }
        try {
            $cfg = Join-Path $PSScriptRoot 'quest\playlist-quest.json'
            if (Test-Path -LiteralPath $cfg -PathType Leaf) {
                $c = Get-Content -LiteralPath $cfg -Raw | ConvertFrom-Json
                if ($c.PSObject.Properties['rgbWebcamOff'] -and $c.rgbWebcamOff -eq $false) {
                    Write-Host "$label left as it is (rgbWebcamOff=false)."
                    return
                }
            }
        } catch {}
    }

    # Find windows_tools.
    $candidates = [System.Collections.Generic.List[string]]::new()
    if ($env:WINDOWS_TOOLS_REPO) { $candidates.Add($env:WINDOWS_TOOLS_REPO) }
    try {
        $resolver = Join-Path $PSScriptRoot 'Resolve-AllScriptsRoot.ps1'
        if (Test-Path -LiteralPath $resolver -PathType Leaf) {
            . $resolver
            $root = Resolve-AllScriptsRoot -StartPath $PSScriptRoot -NoRegister
            if ($root) { $candidates.Add((Join-Path $root 'windows_tools')) }
        }
    } catch {}
    $d = $PSScriptRoot
    while ($d) { $candidates.Add((Join-Path $d 'windows_tools')); $d = Split-Path -Parent $d }
    $candidates.Add('P:\all_scripts\windows_tools')
    $script = $null
    foreach ($c in $candidates) {
        if (-not $c) { continue }
        $p = Join-Path $c 'Set-RgbWebcam.ps1'
        if (Test-Path -LiteralPath $p -PathType Leaf) { $script = $p; break }
    }
    if (-not $script) {
        Write-Host "$label windows_tools\Set-RgbWebcam.ps1 not found (set WINDOWS_TOOLS_REPO) - left as it is."
        return
    }

    $r = $null
    if ($Hold) {
        $holder = if ($WorkflowPid) { $WorkflowPid } else { $PID }
        $name = if ($WorkflowName) { "3d_playlist_local $WorkflowName" } else { '3d_playlist_local' }
        $r = & $script -Hold -HolderPid $holder -HolderName $name -NoPrompt -PassThru -Quiet 3>$null 6>$null
    } else {
        $relArgs = @{ Release = $true; NoPrompt = $true; PassThru = $true; Quiet = $true }
        if ($WorkflowPid) { $relArgs.HolderPid = $WorkflowPid }
        $r = & $script @relArgs 3>$null 6>$null
    }
    $r = @($r | Where-Object { $_ -and $_.PSObject.Properties['Ok'] }) | Select-Object -Last 1
    if (-not $r) { Write-Host "$label no result from $script - left as it is."; return }
    if ($r.Ok) { Write-Host "$label $($r.Message)" } else { Write-Host "$label $($r.Message)" -ForegroundColor Yellow }
} catch {
    Write-Host "RGB webcam: skipped ($($_.Exception.Message))." -ForegroundColor Yellow
}
