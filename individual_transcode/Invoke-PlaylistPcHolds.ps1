#Requires -Version 5.1
<#
.SYNOPSIS
  Workflow start / end hook: RGB webcam off and the laptop kept awake while a workflow runs.

.DESCRIPTION
  Finds the windows_tools repo and calls its Invoke-SessionHolds.ps1, which does the work and is shared
  with the Loop Segments PC companion (details, one-time webcam setup: windows_tools README.md):
    -Hold    at workflow start (Start-PlaylistQuestSession.ps1): this workflow window becomes a holder.
    -Release at workflow end (Invoke-DlnaWorkflowQuitCleanup in Invoke-LeafFfmpegControl.ps1), and as a
             fallback with -WorkflowPid 0 (only holders that have ended) after End session / once every
             workflow is gone, since a killed window never ran its own quit.
    -Release -HotspotOnly at the very start of the quit (Release-PlaylistHotspotHoldOnQuit, same file): only
             the iPhone hotspot hold, so iCloud has the rest of the cleanup to bring hotspot_hold.txt to the
             phone before it is unplugged. -AllSessions: every workflow's and the companion's (End session).
    -RefreshPhone at the very end: when hotspot_hold.txt changed, windows_tools opens Files on the USB iPhone
             for a few seconds, hidden in the background, so iOS fetches it. Other changes do this by themselves.
  Never fails or stops the workflow: any problem is one line.

  windows_tools: $env:WINDOWS_TOOLS_REPO, else <scripts root>\windows_tools (Resolve-AllScriptsRoot.ps1),
  else a windows_tools folder next to any parent folder, else P:\all_scripts\windows_tools.
  Off: $env:PLAYLIST_RGB_WEBCAM = '0' / $env:PLAYLIST_PC_AWAKE = '0', or "rgbWebcamOff": false /
  "pcAwake": false in quest\playlist-quest.json.
#>
[CmdletBinding()]
param(
    [Parameter(ParameterSetName = 'Hold', Mandatory)][switch] $Hold,
    [Parameter(ParameterSetName = 'Release', Mandatory)][switch] $Release,
    [Parameter(ParameterSetName = 'Release')][switch] $HotspotOnly,
    [Parameter(ParameterSetName = 'Release')][switch] $AllSessions,
    [Parameter(ParameterSetName = 'Refresh', Mandatory)][switch] $RefreshPhone,
    [int] $WorkflowPid = $PID,
    [string] $WorkflowName = ''
)

try {
    $candidates = @($env:WINDOWS_TOOLS_REPO)
    try {
        . (Join-Path $PSScriptRoot 'Resolve-AllScriptsRoot.ps1')
        $root = Resolve-AllScriptsRoot -StartPath $PSScriptRoot -NoRegister
        if ($root) { $candidates += Join-Path $root 'windows_tools' }
    } catch {}
    $d = $PSScriptRoot
    while ($d) { $candidates += Join-Path $d 'windows_tools'; $d = Split-Path -Parent $d }
    $candidates += 'P:\all_scripts\windows_tools'
    $tool = $candidates | Where-Object { $_ } | ForEach-Object { "$($_.TrimEnd('\'))\Invoke-SessionHolds.ps1" } |
        Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } | Select-Object -First 1
    if (-not $tool) {
        Write-Host 'PC holds: windows_tools\Invoke-SessionHolds.ps1 not found (set WINDOWS_TOOLS_REPO) - webcam and sleep left as they are.'
        return
    }

    if ($HotspotOnly -or $RefreshPhone) {
        $hotspot = Join-Path (Split-Path -Parent $tool) 'Set-HotspotHold.ps1'
        if (-not (Test-Path -LiteralPath $hotspot -PathType Leaf)) { return }
        if ($RefreshPhone) {
            $r = & $hotspot -RefreshPhone -Background -PassThru -Quiet | Select-Object -Last 1
            if ($r) { Write-Host "iPhone hotspot: $($r.Message)" }
            return
        }
        $which = if ($AllSessions) { @{ AllSessions = $true } } else { @{ HolderPid = $WorkflowPid } }
        $r = & $hotspot -Release @which -PassThru -Quiet | Select-Object -Last 1
        if ($r) { Write-Host "iPhone hotspot: $($r.Message)" }
        return
    }
    if ($Release) { & $tool -Release -HolderPid $WorkflowPid; return }

    $cfg = $null
    try { $cfg = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'quest\playlist-quest.json') -Raw -ErrorAction Stop | ConvertFrom-Json } catch {}
    $skip = @{}
    if ($env:PLAYLIST_RGB_WEBCAM -eq '0') { $skip.SkipRgbWebcam = 'PLAYLIST_RGB_WEBCAM=0' }
    elseif ($cfg.rgbWebcamOff -eq $false) { $skip.SkipRgbWebcam = 'rgbWebcamOff=false' }
    if ($env:PLAYLIST_PC_AWAKE -eq '0') { $skip.SkipPcAwake = 'PLAYLIST_PC_AWAKE=0' }
    elseif ($cfg.pcAwake -eq $false) { $skip.SkipPcAwake = 'pcAwake=false' }
    # Named after the project folder: 3d_playlist_local or global_rand_3d_playlist.
    $name = "$(Split-Path -Leaf (Split-Path -Parent $PSScriptRoot)) $WorkflowName".Trim()
    & $tool -Hold -HolderPid $WorkflowPid -HolderName $name @skip
} catch {
    Write-Host "PC holds: skipped ($($_.Exception.Message))." -ForegroundColor Yellow
}
