#Requires -Version 5.1
<#
.SYNOPSIS
  Transcode media with ffmpeg; default -ss from HKCU DAUM RememberFiles last-played position.
  Quick seek override: press 0/1/2/3/4 within 5s for 0/10/15/30/45 min (or wait for registry resume).

.NOTES
  Mutex behavior: this script enforces a global transcode mutex named Local\FfmpegAvsTranscodeLock so only one transcode
  run executes at a time across orchestrator child launches, context-menu launches, and manual invocations.
  If multiple orchestrators are used, orchestrator-level per-playlist mutexes prevent duplicate queue runners while this
  mutex remains the process-wide final gate for ffmpeg execution.

  Prefer wifi 6E (6Ghz) network if available!
  Wait for ffmpeg to output the first segment file!
  Output folder contains '_fullsbs_' for Skybox 3D auto-detection (restart playback to fix full SBS match glitch)!
  For .avs: ffprobe/resume rules use DirectShowSource path embedded in the AVS when present (fisheye_temp template AVS);
  otherwise finds source two folders up (..\\..\\); basename drops StreamTo3D., optional embedded media ext
  (e.g. .mp4 in name.mp4.avs), then .avs; flat DLNA segment mux always uses -readrate 1 (segment_wrap 2 viewing pace);
  av1_qsv segment encode uses integer CFR (-r 24/25/30/50/60; NTSC 29.97 tagged 30 via AVS AssumeFPS — no fps filter);
  height/bitrate probes are logged only (legacy -re gates removed for flat path). Seek (-ss) is checked against ffprobe format=duration on the same probe path
  unless -NoClampSeek: if resume is past the usable end (duration minus 0.25s tail), ffmpeg is skipped (exit 0) so the
  orchestrator can treat the clip as done and continue the playlist. Pass -NoClampSeek to send the raw seek to ffmpeg instead.
  By default a transcript is appended under .\transcode_logs\ next to
  before starting so the same path can be reused (wrap / rotate).
  Log and failure-summary paths are rooted at this script's folder (directory of the .ps1 file that PowerShell loaded),
  not at Get-Location / Explorer's working directory - so logs always sit beside the copy of Run-TranscodeFfmpeg.ps1 that
  actually ran. If you duplicate scripts to another drive or tree but Explorer still launches an older path, logs stay
  under that older path: re-run Install-ContextMenu.ps1 from the folder whose launcher you want, or pass an explicit
  -TranscodeScript to the orchestrator. After a successful context-menu .avs transcode, the follow-up orchestrator is
  started with -TranscodeScript set to this same script file's full path, so queued child transcodes keep using that
  same transcode_logs\ root until the registered launcher or -TranscodeScript changes.
  Explorer context menu (-ContextMenu or parent explorer.exe): after a successful .avs transcode, runs
  Run-TranscodeOrchestrator.ps1 (playlist.m3u beside orchestrator in the parent folder, or found walking up from .avs)
  with -SkipPotPlayer and -SkipCompanionBinaries so the orchestrator does not spawn PotPlayer for the DPL preview gate or
  relaunch AutoHotkey companions on that handover.
  Direct media (.mp4 etc., not .avs): prefers 3d_playlist_local\standardized\{filename} when present
  (Resolve-StandardizedMediaPath.ps1; same rule as batch listings / fisheye prepare).
  Queue order uses M3U
  plus playlist.m3u.transcode_queue_last / optional # transcode-queue-last: lines; per-clip ffmpeg -ss still uses RememberFiles registry lookup.
  This script reads PotPlayer/DAUM RememberFiles for resume seek but does not write/update PotPlayer registry entries.
  New seek positions are only updated by PotPlayer itself when media is played there.
  If this process ends with exit code -1073741510 (0xC000013A, STATUS_CONTROL_C_EXIT), Windows aborted the session
  (e.g. you closed this console or Ctrl+C); the orchestrator documents the same code when a child transcode window is closed.
  Safety timeout: this script is capped at 1.5 hours (5400s) by default, including mutex wait and ffmpeg runtime.
  Override with -TranscodeTimeoutSec (default 5400s). Pass -1 to disable per-invocation timeout
  (fisheye chase uses -1; parent workflow deadline still applies). On timeout it
  stops ffmpeg process tree if running and exits with code 124.
  With -NoLogFile, any non-zero exit still appends a short block to transcode_logs\transcode_failures.log (timestamp,
  input path, exit code, ffmpeg command when built) for later review without a full transcript. That file does not
  capture ffmpeg stderr or host output - only the echoed command line. For full ffmpeg and console traces, run the same
  clip once without -NoLogFile so Start-Transcript records everything under transcode_logs\.

.PARAMETER LiteralPath
  Input file path (context menu passes this). If omitted, script tries clipboard text.

.PARAMETER SsMsOverride
  Seek in milliseconds when >= 0. Default -1 reads RememberFiles registry position (else 0 ms).

.PARAMETER OutputDirectory
  Output folder. Default: M:\m1_media\3d_fullsbs_trans\flat (minute segments). Fisheye pass-2 /
  prepare pass -SegmentOutputDirectory / -OutputDirectory for ...\fisheye. The file name pattern is fixed
  (see $HardcodedOutputFilePattern below).

.PARAMETER NoPause
  Do not wait 5 seconds before exiting (default: wait once at the end). Orchestrator passes this on child runs.

.PARAMETER ContextMenu
  Set when launched from Explorer context menu (Install-ContextMenu.ps1). After a successful .avs transcode,
  runs Run-TranscodeOrchestrator.ps1 (if found with playlist.m3u in the same folder as the orchestrator) after releasing
  the transcode mutex, passing -SkipPotPlayer and -SkipCompanionBinaries on that handover.

.PARAMETER SkipOrchestrator
  Suppress post-transcode orchestrator (used when this script is spawned by the orchestrator).

.PARAMETER NoClampSeek
  Do not compare resume seek to ffprobe duration (default: if seek is past usable end, skip ffmpeg with exit 0; otherwise transcode).
  With this switch, the raw seek is passed to ffmpeg even past EOF (may error or behave oddly).

.PARAMETER LogFile
  Transcript path (Start-Transcript -Append). Relative paths resolve from this script's directory (not the process
  current directory). Default when omitted: transcode_logs\transcode_yyyyMMdd_HHmmss_pid.log under this script's folder.
  If the log file already exists and is over 2 MB, it is removed so the next transcript starts fresh at the same path.

.PARAMETER NoLogFile
  Disable transcript logging (overrides default log under transcode_logs). On any non-zero exit, a short summary
  (timestamp, input, exit code, ffmpeg command line when reached) is still appended to transcode_logs\transcode_failures.log.
  That summary does not include ffmpeg stderr; omit -NoLogFile (or pass -LogFile) when you need a full diagnostic transcript.

  Optional -Fisheye on StreamTo3D .avs: after AviSynth renders SBS, ffmpeg applies per-eye v360 fisheye with black
  padding (skips a separate pre-StreamTo3D fisheye encode). Use flat source in StreamTo3D; pass -Fisheye here.

.PARAMETER Fisheye
  With .avs input only: split SBS halves, v360 flat->fisheye each eye on black, hstack back to SBS before av1_qsv encode.

.PARAMETER FisheyeEyeSize
  Square output pixels per eye for -Fisheye. Default 0 = auto from probed SBS (per-eye native, no upscaling).

.PARAMETER FisheyeMaxEyeSize
  Speed cap on auto eye size (default 1280 for ~1x v360). 1080p SBS native is 1920 and often runs ~0.5x; use 0 for no cap (3840 max) or 1920 for full native.

.PARAMETER FisheyeInputHFov
  v360 input horizontal FOV (degrees) for each flat eye half. Default 90.

.PARAMETER FisheyeInputVFov
  v360 input vertical FOV (degrees). Default -1 = derive from probed per-eye aspect and FisheyeInputHFov.

.PARAMETER FisheyeOutputHFov
  v360 output fisheye horizontal FOV. Default 180.

.PARAMETER FisheyeOutputVFov
  v360 output fisheye vertical FOV. Default 180.

.PARAMETER FisheyeInterp
  v360 interpolation for -Fisheye: line (fastest, can band), cube (default), lanczos (sharpest).

.PARAMETER FisheyeScaleFlags
  ffmpeg scale flags when downsampling flat halves before v360. Default bicubic (reduces thin bands vs fast_bilinear).

.PARAMETER FisheyeQsvPreset
  Intel av1_qsv preset when -Fisheye is active. Default fast (fewer encode bands than veryfast).

.PARAMETER FisheyeSharpen
  Optional luma unsharp on each flat half before v360 (0 = off). Default off for speed; try 0.35 on soft sources.

.PARAMETER FisheyeBackgroundColor
  -Fisheye: area around each eye's fisheye circle. black (default) | green | red | blue (pure key colors for a
  chroma-key player over passthrough, e.g. the Quest XR page). '' = $env:FISHEYE_BACKGROUND_COLOR, else black.
  See Resolve-FisheyeBackgroundColor.ps1.

.PARAMETER SegmentVideoBitrateMbps
  Flat / fisheye pass-2 segment encode CBR (encoder: Resolve-VideoEncoder.ps1). Default 0 = auto:
  LOOP_SEGMENTS_SEGMENT_VIDEO_BITRATE_MBPS env, then the PC -> Quest LAN test the Quest control page
  runs at workflow start (%TEMP%\loopsegments-quest-lan-throughput.json, 80% of measured, 5-80, under
  12 h old; Get-QuestLanSegmentBitrate.ps1), then -SegmentVideoBitrateFallbackMbps (the hybrid batch's
  own sidecar result), then lan_throughput / lan_recommended_segment_bitrate.json sidecars
  under $env:PLAYLIST_MEDIA_ROOTS, else L:\pcld_ios_media (from Measure-LoopSegmentsLanThroughput.ps1),
  else 30M. Resolved on every run, so a fisheye chase round (~1 min) picks up a PC -> Quest test made after the clip started.

.PARAMETER SegmentVideoBitrateFallbackMbps
  Used only when there is no explicit value, no LOOP_SEGMENTS_SEGMENT_VIDEO_BITRATE_MBPS and no recent
  PC -> Quest result (run_batch_vr_hybrid.ps1 passes its media-folder / phone sidecar result here).

.PARAMETER OrchestratorPid
  Optional parent orchestrator PID. When provided (with OrchestratorStartTimeUtc), this script monitors parent liveness
  and cancels ffmpeg if that exact orchestrator process disappears (e.g. window closed).

.PARAMETER OrchestratorStartTimeUtc
  ISO-8601 UTC start timestamp for the parent orchestrator process. Used with OrchestratorPid to avoid PID reuse mismatch.

.PARAMETER WorkflowDeadlineUtc
  Optional ISO-8601 UTC deadline from parent batch/orchestrator/prepare (-WorkflowDeadlineUtc). When set with
  TranscodeTimeoutSec -1, the ffmpeg wait loop still stops leaf export at this wall-clock time (exit 124).

.PARAMETER SegmentNameSuffix
  Optional Skybox token(s) inserted before .mkv in the minute-segment pattern
  (e.g. LR_180_FISHEYE -> 3d_op_%02d_LR_180_FISHEYE.mkv, Full_SBS -> 3d_op_%02d_Full_SBS.mkv).
  Empty keeps legacy 3d_op_%02d.mkv. See https://skybox.xyz/support/How-to-Adjust-2D&3D&VR-Video-Formats
  -ContextMenu with an empty suffix defaults to Full_SBS. Non-.avs context-menu inputs are wrapped through
  passthrough_sbs.template.avs (StackHorizontal SBS) before ffmpeg.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $false)]
    [string] $LiteralPath,
    [string] $OutputDirectory = 'M:\m1_media\3d_fullsbs_trans\flat',
    [int] $SsMsOverride = -1,
    [string] $Ffmpeg = 'ffmpeg',
    [string] $LogFile = '',
    [switch] $NoLogFile,
    [switch] $DryRun,
    [switch] $NoPause,
    [switch] $ContextMenu,
    [switch] $SkipOrchestrator,
    [switch] $NoClampSeek,
    [switch] $Fisheye,
    [int] $FisheyeEyeSize = 0,
    [int] $FisheyeMaxEyeSize = 1280,
    [double] $FisheyeInputHFov = 90,
    [double] $FisheyeInputVFov = -1,
    [double] $FisheyeOutputHFov = 180,
    [double] $FisheyeOutputVFov = 180,
    [ValidateSet('line', 'cube', 'lanczos')]
    [string] $FisheyeInterp = 'cube',
    [string] $FisheyeScaleFlags = 'bicubic',
    [ValidateSet('veryfast', 'faster', 'fast', 'medium', 'slow', 'slower', 'veryslow')]
    [string] $FisheyeQsvPreset = 'fast',
    [double] $FisheyeSharpen = 0,
    [string] $FisheyeBackgroundColor = '',
    [int] $SegmentVideoBitrateMbps = 0,
    [int] $SegmentVideoBitrateFallbackMbps = 0,
    [int] $OrchestratorPid = 0,
    [string] $OrchestratorStartTimeUtc = '',

    [string] $WorkflowDeadlineUtc = '',

    [string] $ChaseResumeStateFile = '',

    # Fisheye pass-2 DLNA segment mux: first 60s file index (0 -> 3d_op_00, 1 -> 3d_op_01). Chase alternates so short rounds still refresh both slots.
    [int] $DlnaSegmentStartNumber = 0,

    [string] $SegmentNameSuffix = '',
    [switch] $AllowEnterCancel,

    [int] $TranscodeTimeoutSec = 0
)

$ErrorActionPreference = 'Stop'
$script:ExitCodeTimeout = 124
# & from prepare chase shares this runspace — never Environment.Exit there (kills prepare after round 1).
# Call depth, not $MyInvocation.CommandOrigin: that reads 'Internal' under powershell -File too, and the process then
# ended with 0 whatever the exit code was.
$script:TranscodeNestedInProcess = @(Get-PSCallStack).Count -gt 1
function Exit-RunTranscodeFfmpeg {
    param([Parameter(Mandatory = $true)][int] $Code)
    if ($script:TranscodeNestedInProcess) {
        return [int]$Code
    }
    try {
        [Environment]::Exit([int]$Code)
    } catch {
        exit $Code
    }
}
if ($TranscodeTimeoutSec -gt 0) {
    $script:TranscodeTimeoutSeconds = $TranscodeTimeoutSec
} elseif ($TranscodeTimeoutSec -lt 0) {
    $script:TranscodeTimeoutSeconds = 0
} else {
    $script:TranscodeTimeoutSeconds = 5400
}
$thisScriptPath = if (-not [string]::IsNullOrWhiteSpace($PSCommandPath)) {
    [System.IO.Path]::GetFullPath($PSCommandPath)
} else {
    [System.IO.Path]::GetFullPath($MyInvocation.MyCommand.Path)
}
$thisScriptDir = [System.IO.Path]::GetDirectoryName($thisScriptPath)
$potPlayerRegistrySeekScript = Join-Path $thisScriptDir 'Get-PotPlayerRegistrySeek.ps1'
if (-not (Test-Path -LiteralPath $potPlayerRegistrySeekScript)) {
    throw "Get-PotPlayerRegistrySeek.ps1 not found beside transcode script: $potPlayerRegistrySeekScript"
}
. $potPlayerRegistrySeekScript
$resolveStdMediaScript = Join-Path $thisScriptDir 'Resolve-StandardizedMediaPath.ps1'
if (Test-Path -LiteralPath $resolveStdMediaScript -PathType Leaf) {
    . $resolveStdMediaScript
}
$leafFfmpegControlScript = Join-Path $thisScriptDir 'Invoke-LeafFfmpegControl.ps1'
if (Test-Path -LiteralPath $leafFfmpegControlScript -PathType Leaf) {
    . $leafFfmpegControlScript
}
. (Join-Path $thisScriptDir 'Resolve-FisheyeBackgroundColor.ps1')
. (Join-Path $thisScriptDir 'Resolve-VideoEncoder.ps1')
$cpuPlacementScript = Join-Path $thisScriptDir 'Set-FfmpegCpuPlacement.ps1'
if (Test-Path -LiteralPath $cpuPlacementScript -PathType Leaf) {
    . $cpuPlacementScript
}
$pcPaceScript = Join-Path $thisScriptDir 'PlaylistPcPace.ps1'
if (Test-Path -LiteralPath $pcPaceScript -PathType Leaf) {
    . $pcPaceScript
}
$hybridRouteScript = Join-Path $thisScriptDir 'Resolve-HybridWorkflowRoute.ps1'
if (Test-Path -LiteralPath $hybridRouteScript -PathType Leaf) {
    . $hybridRouteScript
}
$streamTo3DLiveScript = Join-Path $thisScriptDir 'StreamTo3DLiveSettings.ps1'
if (Test-Path -LiteralPath $streamTo3DLiveScript -PathType Leaf) {
    . $streamTo3DLiveScript
}
$script:TranscodeAllowEnterCancel = $AllowEnterCancel.IsPresent -or $ContextMenu.IsPresent
$script:TranscodeEnterCancelled = $false
# Right-click run: start paused like the batches (this process polls the keys, so it arms the pause).
if ($ContextMenu.IsPresent -and -not $DryRun.IsPresent -and (Get-Command Enable-WorkflowStartPause -ErrorAction SilentlyContinue)) {
    [void](Enable-WorkflowStartPause -Label 'Clip')
}
if ($ContextMenu.IsPresent -and [string]::IsNullOrWhiteSpace($SegmentNameSuffix)) {
    $SegmentNameSuffix = if (Get-Command Get-DlnaSegmentNameSuffix -ErrorAction SilentlyContinue) {
        Get-DlnaSegmentNameSuffix -Kind flat
    } else {
        'Full_SBS'
    }
}
# Recreate dummy M:\m1_media\3d_fullsbs_trans (DLNA path) via %AppData% junction+subst.
if (Get-Command Ensure-DlnaSegmentRoot -ErrorAction SilentlyContinue) {
    [void](Ensure-DlnaSegmentRoot -Force)
}
if (Get-Command Convert-DlnaPlaceholderSharePath -ErrorAction SilentlyContinue) {
    $OutputDirectory = Convert-DlnaPlaceholderSharePath -Path $OutputDirectory
}

# Segmented output pattern; ffmpeg rotates 2 segment files (wrap 2). Skybox suffixes: LR_180_FISHEYE / Full_SBS.
$HardcodedOutputFilePattern = if (Get-Command Get-DlnaSegmentOutputPattern -ErrorAction SilentlyContinue) {
    Get-DlnaSegmentOutputPattern -Suffix $SegmentNameSuffix
} elseif ([string]::IsNullOrWhiteSpace($SegmentNameSuffix)) {
    '3d_op_%02d.mkv'
} else {
    ("3d_op_%02d_{0}.mkv" -f ($SegmentNameSuffix.Trim() -replace '[\\/:*?"<>|]', '_'))
}
$DlnaSegmentLeafNames = if (Get-Command Get-DlnaSegmentOutputLeaves -ErrorAction SilentlyContinue) {
    @(Get-DlnaSegmentOutputLeaves -Suffix $SegmentNameSuffix)
} else {
    @('3d_op_00.mkv', '3d_op_01.mkv', '3d_op_%02d.mkv')
}
$InstanceMutexName = 'Local\FfmpegAvsTranscodeLock'
$TranscodeLogMaxBytes = 2L * 1024L * 1024L

# Strip trailing media token from .avs basename before ..\..\ match; longest first (.m2ts before .ts)
$AvsLinkedSourceMediaExtensions = @(
    '.mp4', '.mkv', '.avi', '.m2ts', '.ts', '.mov', '.wmv', '.m4v', '.webm',
    '.mpeg', '.mpg', '.divx'
)
$AvsLinkedSourceMediaExtensionsLongFirst = @($AvsLinkedSourceMediaExtensions | Sort-Object { $_.Length } -Descending)

function Get-RemainingTimeoutMs {
    param([datetime] $TimeoutAtUtc)
    $remaining = [int64][Math]::Floor(($TimeoutAtUtc - [DateTime]::UtcNow).TotalMilliseconds)
    if ($remaining -lt 0) { return 0 }
    if ($remaining -gt [int64][int]::MaxValue) { return [int]::MaxValue }
    return [int]$remaining
}

function Invoke-SafeFfprobeOutput {
    param(
        [string] $FfprobeExe,
        [string[]] $ArgumentList
    )
    if ([string]::IsNullOrWhiteSpace($FfprobeExe) -or -not (Test-Path -LiteralPath $FfprobeExe)) {
        return $null
    }
    $prevEap = $ErrorActionPreference
    $prevNative = $null
    try { $prevNative = $PSNativeCommandUseErrorActionPreference } catch { }
    try {
        $ErrorActionPreference = 'SilentlyContinue'
        try { $PSNativeCommandUseErrorActionPreference = $false } catch { }
        return & $FfprobeExe @ArgumentList 2>$null
    } finally {
        $ErrorActionPreference = $prevEap
        if ($null -ne $prevNative) {
            try { $PSNativeCommandUseErrorActionPreference = $prevNative } catch { }
        }
    }
}

function Get-VideoFrameRateArg {
    param(
        [string] $MediaPath,
        [string] $FfprobeExe
    )
    if ([string]::IsNullOrWhiteSpace($MediaPath) -or -not (Test-Path -LiteralPath $MediaPath)) {
        return $null
    }
    $raw = Invoke-SafeFfprobeOutput -FfprobeExe $FfprobeExe -ArgumentList @(
        '-v', 'error', '-select_streams', 'v:0', '-show_entries', 'stream=avg_frame_rate',
        '-of', 'default=noprint_wrappers=1:nokey=1', '--', $MediaPath
    )
    $s = if ($null -eq $raw) { '' } else { ([string]$raw).Trim() }
    if ($s -eq '' -or $s -eq '0/0' -or $s -eq 'N/A') {
        $raw = Invoke-SafeFfprobeOutput -FfprobeExe $FfprobeExe -ArgumentList @(
            '-v', 'error', '-select_streams', 'v:0', '-show_entries', 'stream=r_frame_rate',
            '-of', 'default=noprint_wrappers=1:nokey=1', '--', $MediaPath
        )
        $s = if ($null -eq $raw) { '' } else { ([string]$raw).Trim() }
    }
    if ($s -eq '' -or $s -eq '0/0' -or $s -eq 'N/A') { return $null }
    $fps = 0.0
    if ($s -match '^(\d+)/(\d+)$') {
        $num = [int64]$Matches[1]; $den = [int64]$Matches[2]
        if ($num -le 0 -or $den -le 0) { return $null }
        $fps = [double]$num / [double]$den
    } elseif (-not [double]::TryParse($s, [System.Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref]$fps)) {
        return $null
    }
    if ($fps -lt 5 -or $fps -gt 120) { return $null }
    return $fps.ToString('0.######', [Globalization.CultureInfo]::InvariantCulture)
}

function ConvertTo-QsvSupportedFrameRateArg {
    param([string] $FpsArg)
    # Intel av1_qsv rejects NTSC 23.976/29.97/59.94 ("Current frame rate is unsupported").
    # Snap to the nearest integer rate the QSV runtime actually accepts.
    if ([string]::IsNullOrWhiteSpace($FpsArg)) { return $null }
    $s = $FpsArg.Trim()
    $fps = 0.0
    if ($s -match '^(\d+)/(\d+)$') {
        $den = [double]$Matches[2]
        if ($den -le 0) { return $null }
        $fps = [double]$Matches[1] / $den
    } elseif (-not [double]::TryParse($s, [System.Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref]$fps)) {
        return $null
    }
    if ($fps -lt 5 -or $fps -gt 120) { return $null }
    foreach ($t in @(24.0, 25.0, 30.0, 50.0, 60.0, 120.0)) {
        if ([Math]::Abs($fps - $t) -lt 0.08) {
            return ([int]$t).ToString([Globalization.CultureInfo]::InvariantCulture)
        }
    }
    $rounded = [int][Math]::Round($fps)
    if ($rounded -lt 5) { $rounded = 5 }
    if ($rounded -gt 120) { $rounded = 120 }
    return $rounded.ToString([Globalization.CultureInfo]::InvariantCulture)
}

function Get-FisheyeFlatPreV360Chain {
    param(
        [int] $EyeSize,
        [int] $PerEyeW,
        [int] $PerEyeH,
        [double] $SharpenAmount,
        [string] $V360Filter,
        [string] $ScaleFlags = 'bicubic'
    )
    $inv = [Globalization.CultureInfo]::InvariantCulture
    $parts = [System.Collections.Generic.List[string]]::new()
    if ($SharpenAmount -gt 0) {
        $sa = $SharpenAmount.ToString('0.###', $inv)
        $parts.Add("unsharp=3:3:${sa}:3:3:0.0")
    }
    if ($PerEyeW -gt $EyeSize -and $PerEyeH -gt 0) {
        $sh = [int][Math]::Round($EyeSize * ([double]$PerEyeH / [double]$PerEyeW))
        if ($sh -lt 2) { $sh = 2 }
        if ($sh % 2 -ne 0) { $sh++ }
        $sf = if ([string]::IsNullOrWhiteSpace($ScaleFlags)) { 'bicubic' } else { $ScaleFlags.Trim() }
        $parts.Add("scale=${EyeSize}:${sh}:flags=${sf}")
    }
    $parts.Add($V360Filter)
    return ($parts -join ',')
}

function Get-FisheyeSbsFilterComplex {
    param(
        [int] $EyeSize,
        [int] $PerEyeW,
        [int] $PerEyeH,
        [double] $InputHFov,
        [double] $InputVFov,
        [double] $OutputHFov,
        [double] $OutputVFov,
        [string] $Interp = 'cube',
        [double] $SharpenAmount = 0,
        [string] $ScaleFlags = 'bicubic',
        [string] $BackgroundColor = 'black'
    )
    if ($EyeSize -lt 256 -or ($EyeSize % 2) -ne 0) {
        throw "FisheyeEyeSize must be an even integer >= 256 (got $EyeSize)."
    }
    $inv = [Globalization.CultureInfo]::InvariantCulture
    $ih = $InputHFov.ToString('0.######', $inv)
    $iv = $InputVFov.ToString('0.######', $inv)
    $oh = $OutputHFov.ToString('0.######', $inv)
    $ov = $OutputVFov.ToString('0.######', $inv)
    $v360 = "v360=input=flat:output=fisheye:ih_fov=${ih}:iv_fov=${iv}:h_fov=${oh}:v_fov=${ov}:w=${EyeSize}:h=${EyeSize}:interp=${Interp}:alpha_mask=1,format=yuva420p"
    $flatChain = Get-FisheyeFlatPreV360Chain -EyeSize $EyeSize -PerEyeW $PerEyeW -PerEyeH $PerEyeH `
        -SharpenAmount $SharpenAmount -V360Filter $v360 -ScaleFlags $ScaleFlags
    return "color=c=${BackgroundColor}:s=${EyeSize}x${EyeSize}[bgl];color=c=${BackgroundColor}:s=${EyeSize}x${EyeSize}[bgr];" +
        "[0:v]crop=iw/2:ih:0:0[lflat];[0:v]crop=iw/2:ih:iw/2:0[rflat];" +
        "[lflat]${flatChain}[fgl];[bgl][fgl]overlay=shortest=1[lout];" +
        "[rflat]${flatChain}[fgr];[bgr][fgr]overlay=shortest=1[rout];" +
        "[lout][rout]hstack=inputs=2,format=nv12[outv]"
}

function Get-VideoStreamDimensions {
    param(
        [string] $MediaPath,
        [string] $FfprobeExe
    )
    $raw = Invoke-SafeFfprobeOutput -FfprobeExe $FfprobeExe -ArgumentList @(
        '-v', 'error', '-select_streams', 'v:0', '-show_entries', 'stream=width,height',
        '-of', 'csv=p=0:s=x', '--', $MediaPath
    )
    if ($null -eq $raw) { return $null }
    $s = ([string]$raw).Trim()
    if ($s -notmatch '^(\d+)x(\d+)$') { return $null }
    $w = [int]$Matches[1]
    $h = [int]$Matches[2]
    if ($w -le 0 -or $h -le 0) { return $null }
    return @{ Width = $w; Height = $h }
}

function Resolve-FisheyeTranscodeSettings {
    param(
        [string] $AvsPath,
        [string] $FfprobeExe,
        [int] $RequestedEyeSize,
        [int] $MaxEyeSize,
        [double] $InputHFov,
        [double] $InputVFov,
        [double] $OutputHFov,
        [double] $OutputVFov
    )
    $maxEyeCap = 3840
    $perEyeW = 0
    $perEyeH = 0
    $dims = $null
    if ($FfprobeExe -and -not [string]::IsNullOrWhiteSpace($AvsPath)) {
        $dims = Get-VideoStreamDimensions -MediaPath $AvsPath -FfprobeExe $FfprobeExe
    }
    if ($null -ne $dims) {
        $perEyeW = [int][Math]::Floor($dims.Width / 2.0)
        $perEyeH = [int]$dims.Height
        if ($perEyeW -lt 2) { $perEyeW = 2 }
        if ($perEyeH -lt 2) { $perEyeH = 2 }
        if ($perEyeW % 2 -ne 0) { $perEyeW-- }
        if ($perEyeH % 2 -ne 0) { $perEyeH-- }
    }
    $nativeEye = 0
    if ($perEyeW -gt 0 -and $perEyeH -gt 0) {
        $nativeEye = [Math]::Max($perEyeW, $perEyeH)
        $nativeEye = [int][Math]::Floor($nativeEye / 2.0) * 2
    }
    $eyeSize = if ($RequestedEyeSize -le 0) {
        if ($nativeEye -ge 256) { [Math]::Min($maxEyeCap, $nativeEye) } else { 1920 }
    } else {
        if ($nativeEye -ge 256) { [Math]::Min($RequestedEyeSize, $nativeEye) } else { $RequestedEyeSize }
    }
    if ($eyeSize -lt 256) { $eyeSize = 256 }
    if ($eyeSize % 2 -ne 0) { $eyeSize-- }
    if ($MaxEyeSize -ge 256 -and $eyeSize -gt $MaxEyeSize) { $eyeSize = $MaxEyeSize }
    $ih = $InputHFov
    $iv = $InputVFov
    if ($iv -lt 0 -and $perEyeW -gt 0 -and $perEyeH -gt 0) {
        $iv = $ih * ([double]$perEyeH / [double]$perEyeW)
    } elseif ($iv -lt 0) {
        $iv = 56
    }
    return @{
        EyeSize    = [int]$eyeSize
        InputHFov  = [double]$ih
        InputVFov  = [double]$iv
        OutputHFov = [double]$OutputHFov
        OutputVFov = [double]$OutputVFov
        SbsWidth   = if ($null -ne $dims) { $dims.Width } else { 0 }
        SbsHeight  = if ($null -ne $dims) { $dims.Height } else { 0 }
        PerEyeW    = $perEyeW
        PerEyeH    = $perEyeH
        NativeEye  = $nativeEye
    }
}

function Get-FisheyeVideoBitrateMbps {
    param([int] $EyeSize)
    $baseEye = 1920
    $baseMbps = 100
    $mbps = [int][Math]::Round($baseMbps * ([double]$EyeSize / [double]$baseEye), 0)
    if ($mbps -lt 50) { $mbps = 50 }
    if ($mbps -gt 100) { $mbps = 100 }
    return $mbps
}

function Resolve-SegmentVideoBitrateMbps {
    param([int] $ExplicitMbps = 0, [int] $FallbackMbps = 0)
    if ($ExplicitMbps -gt 0) { return $ExplicitMbps }

    $envRaw = [string]$env:LOOP_SEGMENTS_SEGMENT_VIDEO_BITRATE_MBPS
    if ($envRaw -match '^\s*(\d+)\s*$') {
        $fromEnv = [int]$Matches[1]
        if ($fromEnv -gt 0) {
            Write-Host ("DLNA segment bitrate: {0}M from LOOP_SEGMENTS_SEGMENT_VIDEO_BITRATE_MBPS" -f $fromEnv)
            return $fromEnv
        }
    }

    # PC -> Quest (the link DLNA segments travel), measured by the Quest control page.
    $questHelper = Join-Path $PSScriptRoot 'Get-QuestLanSegmentBitrate.ps1'
    if (Test-Path -LiteralPath $questHelper -PathType Leaf) {
        . $questHelper
        $q = Get-QuestLanSegmentBitrateMbps
        if ($q) {
            Write-Host ("DLNA segment bitrate: {0}M from {1}" -f $q.Mbps, $q.Source)
            return $q.Mbps
        }
    }

    if ($FallbackMbps -gt 0) {
        Write-Host ("DLNA segment bitrate: {0}M (batch fallback: no recent PC -> Quest test)" -f $FallbackMbps)
        return $FallbackMbps
    }

    . (Join-Path $PSScriptRoot 'Resolve-AllScriptsRoot.ps1')
    $sidecarCandidates = @(Get-LanBitrateSidecarPaths)
    foreach ($sidecar in $sidecarCandidates) {
        if (-not (Test-Path -LiteralPath $sidecar -PathType Leaf)) { continue }
        try {
            $doc = Get-Content -LiteralPath $sidecar -Raw -ErrorAction Stop | ConvertFrom-Json
            $rec = 0
            if ($null -ne $doc.recommendedMaxMediaBitrateMbps) {
                $rec = [int]$doc.recommendedMaxMediaBitrateMbps
            }
            if ($rec -gt 0) {
                Write-Host ("DLNA segment bitrate: {0}M from LAN sidecar {1} (measured {2} Mbps)" -f `
                    $rec, $sidecar, $doc.measuredMbps)
                return $rec
            }
        } catch {
            Write-Warning ("Could not read LAN bitrate sidecar {0}: {1}" -f $sidecar, $_.Exception.Message)
        }
    }

    return 30
}

function Get-AvsRemainderBaseName {
    param([string] $AvsFullPath)
    $base = [System.IO.Path]::GetFileNameWithoutExtension($AvsFullPath)
    $prefix = 'StreamTo3D.'
    if ($base.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)) {
        $base = $base.Substring($prefix.Length)
    }
    foreach ($ext in $AvsLinkedSourceMediaExtensionsLongFirst) {
        if ($base.EndsWith($ext, [StringComparison]::OrdinalIgnoreCase)) {
            return $base.Substring(0, $base.Length - $ext.Length)
        }
    }
    return $base
}

function Get-AvsDirectShowSourcePath {
    param([string] $AvsFullPath)
    if (-not (Test-Path -LiteralPath $AvsFullPath -PathType Leaf)) {
        return $null
    }
    try {
        $text = [IO.File]::ReadAllText($AvsFullPath)
        $match = [regex]::Match($text, 'DirectShowSource\s*\(\s*"([^"]+)"')
        if ($match.Success) {
            $path = $match.Groups[1].Value
            if (-not [string]::IsNullOrWhiteSpace($path)) {
                return [System.IO.Path]::GetFullPath($path)
            }
        }
    } catch {
        Write-Warning "Could not read DirectShowSource from AVS: $AvsFullPath ($_)"
    }
    return $null
}

function Get-AvsEmbeddedFrameRateArg {
    param([string] $AvsFullPath)
    if ([string]::IsNullOrWhiteSpace($AvsFullPath) -or -not (Test-Path -LiteralPath $AvsFullPath -PathType Leaf)) {
        return $null
    }
    try {
        $text = [IO.File]::ReadAllText($AvsFullPath)
        $num = 0L
        $den = 0L
        if ($text -match '(?m)^\s*StreamTo3D_fps_num\s*=\s*(\d+)') {
            $num = [int64]$Matches[1]
        }
        if ($text -match '(?m)^\s*StreamTo3D_fps_den\s*=\s*(\d+)') {
            $den = [int64]$Matches[1]
        }
        if ($num -gt 0 -and $den -gt 0) {
            $fps = [double]$num / [double]$den
            if ($fps -ge 5 -and $fps -le 120) {
                return $fps.ToString('0.######', [Globalization.CultureInfo]::InvariantCulture)
            }
        }
    } catch { }
    return $null
}

function Resolve-QsvCfrFrameRateArg {
    param(
        [string] $AvsFullPath,
        [string] $SourceMedia,
        [string] $FfprobeExe,
        [switch] $AsObject
    )
    $raw = $null
    foreach ($fpsPath in @($AvsFullPath, $SourceMedia)) {
        if ([string]::IsNullOrWhiteSpace($fpsPath) -or [string]::IsNullOrWhiteSpace($FfprobeExe)) { continue }
        $raw = Get-VideoFrameRateArg -MediaPath $fpsPath -FfprobeExe $FfprobeExe
        if (-not [string]::IsNullOrWhiteSpace($raw)) { break }
    }
    if ([string]::IsNullOrWhiteSpace($raw) -and -not [string]::IsNullOrWhiteSpace($AvsFullPath)) {
        $raw = Get-AvsEmbeddedFrameRateArg -AvsFullPath $AvsFullPath
    }
    $snapped = ConvertTo-QsvSupportedFrameRateArg -FpsArg $raw
    $resample = $false
    if ([string]::IsNullOrWhiteSpace($snapped)) {
        Write-Warning 'QSV CFR: could not probe fps; using -r 30 (av1_qsv requires integer CFR).'
        $snapped = '30'
        $resample = $true
    } elseif (-not [string]::IsNullOrWhiteSpace($raw) -and $raw -ne $snapped) {
        Write-Host "QSV CFR: source $raw fps -> -r $snapped (drop/dup only; av1_qsv rejects NTSC 23.976/29.97/59.94)."
        $resample = $true
    } else {
        Write-Host "QSV CFR: -r $snapped"
    }
    if ($AsObject) {
        return [pscustomobject]@{ Arg = $snapped; Source = $raw; Resample = $resample }
    }
    return $snapped
}

function Get-QsvCfrOutputArgs {
    param(
        [string] $FpsArg,
        [bool] $Resample,
        [switch] $AllowVideoFilter
    )
    # Tag output CFR only. Do not insert -vf fps= — that plus -r makes QSV VPP interpolate (soft/ghosted).
    # Hybrid/fisheye AVS AssumeFPS already reports an integer rate so input matches -r.
    return @('-r', $FpsArg, '-fps_mode', 'cfr')
}

function Test-FisheyeTempTranscodeInput {
    param(
        [string] $AvsFullPath,
        [string] $DirectShowSourcePath
    )
    if (-not [string]::IsNullOrWhiteSpace($AvsFullPath)) {
        if ($AvsFullPath -match '(?i)\\fisheye_temp\\avs\\') { return $true }
        if ($AvsFullPath -match '(?i)StreamTo3D\.fisheye_temp\.') { return $true }
    }
    if (-not [string]::IsNullOrWhiteSpace($DirectShowSourcePath)) {
        if ($DirectShowSourcePath -match '(?i)\.fisheye\.frag\.mp4$') { return $true }
        if ($DirectShowSourcePath -match '(?i)\\fisheye_temp\\') { return $true }
    }
    return $false
}

function Get-FisheyePass2SegmentMuxerArgs {
    param(
        [int] $SegmentStartNumber = 0,
        [switch] $ChaseRound
    )
    $args = @('-f', 'segment', '-segment_time', '60', '-segment_wrap', '2', '-reset_timestamps', '1')
    if ($SegmentStartNumber -ge 1) {
        $args += @('-segment_start_number', "$SegmentStartNumber")
    }
    if ($ChaseRound.IsPresent) {
        $args = @('-t', '60') + $args
    }
    return $args
}

function Stop-FfmpegUsingOutputLeaf {
    param([string[]] $LeafNames)
    $needles = @($LeafNames | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    if ($needles.Count -lt 1) { return }
    $procs = @(Get-CimInstance Win32_Process -Filter "Name='ffmpeg.exe'" -ErrorAction SilentlyContinue)
    foreach ($proc in $procs) {
        $cmd = [string]$proc.CommandLine
        if (-not $cmd) { continue }
        foreach ($leaf in $needles) {
            if ($cmd -like "*$leaf*") {
                Write-Host "Stopping ffmpeg pid=$($proc.ProcessId) using output leaf '$leaf'"
                Stop-Process -Id $proc.ProcessId -Force -ErrorAction SilentlyContinue
                break
            }
        }
    }
    Start-Sleep -Milliseconds 300
}

function Find-SourceMediaInAvsGrandparent {
    param(
        [string] $AvsFullPath,
        [string] $Remainder
    )
    if ([string]::IsNullOrWhiteSpace($Remainder)) {
        return $null
    }
    $avsDir = [System.IO.Path]::GetDirectoryName($AvsFullPath)
    $searchRoot = [System.IO.Path]::GetFullPath([System.IO.Path]::Combine($avsDir, '..\..'))
    if (-not (Test-Path -LiteralPath $searchRoot -PathType Container)) {
        Write-Warning "Source search folder not found: $searchRoot"
        return $null
    }

    $allowed = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($e in $AvsLinkedSourceMediaExtensions) { [void]$allowed.Add($e) }

    $files = @(Get-ChildItem -LiteralPath $searchRoot -File -ErrorAction Stop | Where-Object { $allowed.Contains($_.Extension) })
    $exact = @($files | Where-Object { $_.BaseName -eq $Remainder })
    if ($exact.Count -ge 1) {
        if ($exact.Count -gt 1) {
            Write-Warning "Multiple files with basename '$Remainder' in $searchRoot; using: $($exact[0].FullName)"
        }
        return $exact[0].FullName
    }

    $partial = $files | Where-Object {
        $_.BaseName.IndexOf($Remainder, [StringComparison]::OrdinalIgnoreCase) -ge 0
    } | Select-Object -First 1

    if ($partial) {
        Write-Host "Matched source by substring: $($partial.FullName)"
        return $partial.FullName
    }

    Write-Warning "No source media found for remainder '$Remainder' under $searchRoot"
    return $null
}

function Get-FfprobeExePath {
    param([string] $FfmpegExe)
    $dir = [System.IO.Path]::GetDirectoryName($FfmpegExe)
    $candidate = Join-Path $dir 'ffprobe.exe'
    if (Test-Path -LiteralPath $candidate) {
        return $candidate
    }
    $cmd = Get-Command ffprobe -ErrorAction SilentlyContinue
    if ($cmd) {
        return $cmd.Source
    }
    return $null
}

function Get-FormatBitrateBps {
    param(
        [string] $MediaPath,
        [string] $FfprobeExe
    )
    $raw = Invoke-SafeFfprobeOutput -FfprobeExe $FfprobeExe -ArgumentList @(
        '-v', 'error', '-show_entries', 'format=bit_rate',
        '-of', 'default=noprint_wrappers=1:nokey=1', '--', $MediaPath
    )
    $s = if ($null -eq $raw) { '' } else { ([string]$raw).Trim() }
    if ($s -eq '' -or $s -eq 'N/A') {
        return $null
    }
    $n = 0L
    if (-not [int64]::TryParse($s, [ref]$n)) {
        return $null
    }
    if ($n -le 0) {
        return $null
    }
    return $n
}

function Get-VideoStreamHeight {
    param(
        [string] $MediaPath,
        [string] $FfprobeExe
    )
    $raw = Invoke-SafeFfprobeOutput -FfprobeExe $FfprobeExe -ArgumentList @(
        '-v', 'error', '-select_streams', 'v:0', '-show_entries', 'stream=height',
        '-of', 'default=noprint_wrappers=1:nokey=1', '--', $MediaPath
    )
    if ($null -eq $raw) { return $null }
    foreach ($line in @($raw)) {
        $s = ([string]$line).Trim()
        if ($s -eq '' -or $s -eq 'N/A') { continue }
        $n = 0
        if ([int32]::TryParse($s, [ref]$n) -and $n -gt 0) {
            return $n
        }
    }
    return $null
}

function Get-FormatDurationSeconds {
    param(
        [string] $MediaPath,
        [string] $FfprobeExe
    )
    $raw = Invoke-SafeFfprobeOutput -FfprobeExe $FfprobeExe -ArgumentList @(
        '-v', 'error', '-show_entries', 'format=duration',
        '-of', 'default=noprint_wrappers=1:nokey=1', '--', $MediaPath
    )
    $s = if ($null -eq $raw) { '' } else { ([string]$raw).Trim() }
    if ($s -eq '' -or $s -eq 'N/A') {
        return $null
    }
    $n = 0.0
    if (-not [double]::TryParse($s, [System.Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref]$n)) {
        return $null
    }
    if ([double]::IsNaN($n) -or [double]::IsInfinity($n) -or $n -le 0) {
        return $null
    }
    return $n
}

function Test-InvokedFromExplorerShell {
    try {
        $me = Get-CimInstance Win32_Process -Filter "ProcessId=$PID" -ErrorAction Stop
        $ppid = [int]$me.ParentProcessId
        if ($ppid -le 0) { return $false }
        $parent = Get-CimInstance Win32_Process -Filter "ProcessId=$ppid" -ErrorAction Stop
        return ($null -ne $parent.Name -and $parent.Name.Equals('explorer.exe', [StringComparison]::OrdinalIgnoreCase))
    } catch {
        return $false
    }
}

function Find-OrchestratorPlaylistBundle {
    param(
        [string] $AvsFullPath,
        [string] $TranscodeScriptFullPath,
        [string] $SourceMediaFullPath = '',
        [string] $ClickedInputFullPath = ''
    )
    $starts = New-Object System.Collections.Generic.List[string]
    foreach ($p in @($SourceMediaFullPath, $ClickedInputFullPath, $AvsFullPath)) {
        if ([string]::IsNullOrWhiteSpace($p)) { continue }
        try {
            $full = [System.IO.Path]::GetFullPath($p)
        } catch {
            continue
        }
        $dir = if (Test-Path -LiteralPath $full -PathType Leaf) {
            [System.IO.Path]::GetDirectoryName($full)
        } else {
            $full
        }
        if ([string]::IsNullOrWhiteSpace($dir)) { continue }
        if ($starts -notcontains $dir) { [void]$starts.Add($dir) }
    }
    foreach ($start in $starts) {
        $cur = $start
        for ($depth = 0; $depth -lt 16; $depth++) {
            $orch = Join-Path $cur 'Run-TranscodeOrchestrator.ps1'
            $pl = Join-Path $cur 'playlist.m3u'
            if ((Test-Path -LiteralPath $orch -PathType Leaf) -and (Test-Path -LiteralPath $pl -PathType Leaf)) {
                $avsFolder = Join-Path $cur 'avs'
                if (-not (Test-Path -LiteralPath $avsFolder -PathType Container)) {
                    $avsFolder = $start
                }
                return @{
                    OrchestratorScript = [System.IO.Path]::GetFullPath($orch)
                    PlaylistFile       = [System.IO.Path]::GetFullPath($pl)
                    AvsFolder          = [System.IO.Path]::GetFullPath($avsFolder)
                }
            }
            $parent = [System.IO.Path]::GetDirectoryName($cur)
            if ([string]::IsNullOrEmpty($parent) -or $parent -eq $cur) { break }
            $cur = $parent
        }
    }
    return $null
}

function Get-HostPowerShellExeForOrchestrator {
    if (Get-Command Get-PreferredPowerShellExe -ErrorAction SilentlyContinue) { return (Get-PreferredPowerShellExe) }
    if ($PSVersionTable.PSEdition -eq 'Core') {
        return (Get-Command pwsh -ErrorAction Stop).Source
    }
    return (Get-Command powershell -ErrorAction Stop).Source
}

function Stop-ProcessTreeByPid {
    param([int] $PidToKill)
    if ($PidToKill -le 0) { return }
    try {
        & taskkill.exe /PID $PidToKill /T /F 2>$null | Out-Null
    } catch {
        try { Stop-Process -Id $PidToKill -Force -ErrorAction Stop } catch { }
    }
}

function Test-OrchestratorStillAlive {
    param(
        [int] $OrchProcessId,
        [string] $ExpectedStartUtc
    )
    if ($OrchProcessId -le 0) { return $true }
    try {
        $p = Get-Process -Id $OrchProcessId -ErrorAction Stop
    } catch {
        return $false
    }
    if ([string]::IsNullOrWhiteSpace($ExpectedStartUtc)) { return $true }
    try {
        $expected = [datetime]::Parse($ExpectedStartUtc, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind).ToUniversalTime()
        $actual = $p.StartTime.ToUniversalTime()
        if ([Math]::Abs(($actual - $expected).TotalSeconds) -gt 2.0) {
            Write-Warning "Orchestrator pid=$OrchProcessId start-time mismatch; using PID-only watch."
            return $true
        }
    } catch {
        # If parse fails, fall back to PID-only check.
    }
    return $true
}

function Write-TranscodeFailureAppendLog {
    # Appends a small text block only (no ffmpeg stderr); full traces require transcript (omit -NoLogFile).
    param(
        [string] $ScriptDir,
        [string] $InputPath,
        [int] $Code,
        [string] $FfmpegCommandLine
    )
    try {
        if ([string]::IsNullOrWhiteSpace($ScriptDir)) { return }
        $logsRoot = Join-Path $ScriptDir 'transcode_logs'
        [void][System.IO.Directory]::CreateDirectory($logsRoot)
        $path = Join-Path $logsRoot 'transcode_failures.log'
        $when = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
        $sep = ('=' * 72)
        $lines = @(
            $sep,
            "$when | exit=$Code",
            "input: $InputPath"
        )
        if (-not [string]::IsNullOrWhiteSpace($FfmpegCommandLine)) {
            $lines += "ffmpeg: $FfmpegCommandLine"
        }
        $lines += $sep
        Add-Content -LiteralPath $path -Value ($lines -join [Environment]::NewLine) -Encoding utf8
        Write-Host "Failure summary appended to: $path"
    } catch {
        Write-Warning "Could not write transcode_failures.log: $_"
    }
}

function New-FfmpegProcessLogPaths {
    param(
        [string] $ScriptPath,
        [string] $InputPath
    )
    $scriptDir = [System.IO.Path]::GetDirectoryName($ScriptPath)
    $logsRoot = Join-Path $scriptDir 'transcode_logs'
    [void][System.IO.Directory]::CreateDirectory($logsRoot)
    $ffmpegRoot = Join-Path $logsRoot 'ffmpeg_process'
    [void][System.IO.Directory]::CreateDirectory($ffmpegRoot)

    $stamp = Get-Date -Format 'yyyyMMdd_HHmmss'
    $safeStem = [System.IO.Path]::GetFileNameWithoutExtension($InputPath)
    if ([string]::IsNullOrWhiteSpace($safeStem)) { $safeStem = 'input' }
    $safeStem = [regex]::Replace($safeStem, '[^\w\.\-]+', '_')
    if ($safeStem.Length -gt 80) { $safeStem = $safeStem.Substring(0, 80) }
    $base = "${stamp}_${PID}_${safeStem}"
    return @{
        StdOut = Join-Path $ffmpegRoot ($base + '.stdout.log')
        StdErr = Join-Path $ffmpegRoot ($base + '.stderr.log')
    }
}

function Get-RobustProcessExitCode {
    param([System.Diagnostics.Process] $Process)
    if ($null -eq $Process) { return $null }
    for ($i = 0; $i -lt 8; $i++) {
        try {
            $Process.Refresh()
            $raw = $Process.ExitCode
            if ($null -ne $raw) { return [int]$raw }
        } catch { }
        Start-Sleep -Milliseconds 150
    }
    return $null
}

function Test-FfmpegAppearsSuccessfulFromStderr {
    param([string] $StdErrPath)
    if ([string]::IsNullOrWhiteSpace($StdErrPath)) { return $false }
    if (-not (Test-Path -LiteralPath $StdErrPath -PathType Leaf)) { return $false }
    try {
        $tail = Get-Content -LiteralPath $StdErrPath -Tail 120 -ErrorAction Stop
        if (-not $tail) { return $false }
        $joined = ($tail -join "`n")
        if ($joined -match '(?im)^\s*frame=.*\bLsize=' -or $joined -match '(?im)^\s*\[out#0/.+\]\s+video:') {
            if ($joined -notmatch '(?im)\berror\b|\bfailed\b|\binvalid\b|\bcannot\b') {
                return $true
            }
        }
        if ($joined -match '(?im)Exiting normally, received signal 15' -and $joined -match '(?im)\bframe=') {
            return $true
        }
    } catch { }
    return $false
}

function Get-FfmpegStderrMaxOutputTimeSec {
    param([string] $StdErrPath)
    if ([string]::IsNullOrWhiteSpace($StdErrPath)) { return 0.0 }
    if (-not (Test-Path -LiteralPath $StdErrPath -PathType Leaf)) { return 0.0 }
    $maxSec = 0.0
    try {
        $lines = Get-Content -LiteralPath $StdErrPath -ErrorAction Stop
        foreach ($line in @($lines)) {
            $s = [string]$line
            if ($s -notmatch 'time=') { continue }
            foreach ($m in [regex]::Matches($s, 'time=(\d+):(\d+):(\d+(?:\.\d+)?)')) {
                $sec = ([int]$m.Groups[1].Value * 3600) + ([int]$m.Groups[2].Value * 60) + [double]$m.Groups[3].Value
                if ($sec -gt $maxSec) { $maxSec = $sec }
            }
            foreach ($m in [regex]::Matches($s, 'time=(\d+):(\d+(?:\.\d+)?)(?:\s|bitrate)')) {
                if ($m.Groups[1].Value.Length -gt 2) { continue }
                $sec = ([int]$m.Groups[1].Value * 60) + [double]$m.Groups[2].Value
                if ($sec -gt $maxSec) { $maxSec = $sec }
            }
        }
    } catch { }
    return $maxSec
}

# Input length ffmpeg printed ("Duration: hh:mm:ss.xx"; an .avs input reports the whole clip even with -ss); 0 if none.
function Get-FfmpegStderrInputDurationSec {
    param([string] $StdErrPath)
    if ([string]::IsNullOrWhiteSpace($StdErrPath) -or -not (Test-Path -LiteralPath $StdErrPath -PathType Leaf)) { return 0.0 }
    try {
        $m = Select-String -LiteralPath $StdErrPath -Pattern 'Duration:\s*(\d+):(\d+):(\d+(?:\.\d+)?)' -List -ErrorAction Stop
        if ($m) {
            $g = $m.Matches[0].Groups
            return ([int]$g[1].Value * 3600) + ([int]$g[2].Value * 60) + [double]::Parse($g[3].Value, [Globalization.CultureInfo]::InvariantCulture)
        }
    } catch { }
    return 0.0
}

function Write-FisheyeChaseResumeState {
    param(
        [string] $StateFilePath,
        [double] $SeekStartSec,
        [double] $LastEncodedSec,
        [int] $ExitCode
    )
    if ([string]::IsNullOrWhiteSpace($StateFilePath)) { return }
    try {
        $dir = [System.IO.Path]::GetDirectoryName($StateFilePath)
        if (-not (Test-Path -LiteralPath $dir)) {
            New-Item -ItemType Directory -Path $dir -Force | Out-Null
        }
        $payload = @{
            seekStartSec   = [Math]::Round($SeekStartSec, 3)
            lastEncodedSec = [Math]::Round($LastEncodedSec, 3)
            exitCode       = $ExitCode
            utc            = (Get-Date).ToUniversalTime().ToString('o')
        }
        Set-Content -LiteralPath $StateFilePath -Value ($payload | ConvertTo-Json -Compress) -Encoding utf8
        Write-Host ("Chase resume state: seek {0}s -> encoded to {1}s ({2})" -f `
            $payload.seekStartSec, $payload.lastEncodedSec, $StateFilePath)
    } catch {
        Write-Warning "Could not write chase resume state: $_"
    }
}

$exitCode = 0
$instanceMutex = $null
$ownsMutex = $false
$orchestratorFollowUp = $null
$contextMenuHandedOffQuit = $false
$transcriptActive = $false
$failureLogCommandLine = $null
$lockOwnerPath = $null
$ffmpegStdOutLogPath = $null
$ffmpegStdErrLogPath = $null
$transcodeTimeoutAtUtc = if ($script:TranscodeTimeoutSeconds -gt 0) {
    [DateTime]::UtcNow.AddSeconds($script:TranscodeTimeoutSeconds)
} else {
    [datetime]::MaxValue
}
if ($script:TranscodeTimeoutSeconds -gt 0) {
    Write-Host "Transcode timeout: $($script:TranscodeTimeoutSeconds)s"
} else {
    Write-Host 'Transcode timeout: disabled (parent workflow/orchestrator controls stop)'
}
try {
    $instanceMutex = New-Object System.Threading.Mutex($false, $InstanceMutexName)
    $scriptDirForLock = [System.IO.Path]::GetDirectoryName($thisScriptPath)
    $lockOwnerPath = [System.IO.Path]::Combine($scriptDirForLock, 'transcode_logs', 'transcode_lock_owner.txt')
    $alreadyRunning = $false
    try {
        $alreadyRunning = -not $instanceMutex.WaitOne(0, $false)
    } catch [System.Threading.AbandonedMutexException] {
        # Previous owner crashed; we still gain ownership.
        $ownsMutex = $true
    }

    if (-not $ownsMutex) {
        if ($alreadyRunning) {
            Write-Host 'Another transcode run is active. Waiting for turn...'
            try {
                if (Test-Path -LiteralPath $lockOwnerPath) {
                    $who = Get-Content -LiteralPath $lockOwnerPath -ErrorAction SilentlyContinue
                    if ($who) {
                        Write-Host "Lock owner file: $lockOwnerPath"
                        Write-Host ($who -join [Environment]::NewLine)
                    }
                }
            } catch { }
        }
        try {
            $remainingMs = Get-RemainingTimeoutMs -TimeoutAtUtc $transcodeTimeoutAtUtc
            if ($remainingMs -le 0) {
                Write-Warning "Transcode timeout reached while waiting for mutex: $InstanceMutexName"
                $exitCode = $script:ExitCodeTimeout
                return (Exit-RunTranscodeFfmpeg -Code $exitCode)
            }
            $acquired = $instanceMutex.WaitOne($remainingMs, $false)
            if (-not $acquired) {
                Write-Warning "Timed out waiting for mutex after $($script:TranscodeTimeoutSeconds)s: $InstanceMutexName"
                $exitCode = $script:ExitCodeTimeout
                return (Exit-RunTranscodeFfmpeg -Code $exitCode)
            }
            $ownsMutex = $true
            if ($alreadyRunning) {
                Write-Host 'Lock acquired. Starting queued transcode now.'
            }
        } catch [System.Threading.AbandonedMutexException] {
            # Previous owner crashed; we still gain ownership.
            $ownsMutex = $true
            if ($alreadyRunning) {
                Write-Host 'Recovered abandoned lock. Starting queued transcode now.'
            }
        }
    }
    if ($ownsMutex) {
        try {
            $lockDir = [System.IO.Path]::GetDirectoryName($lockOwnerPath)
            [void][System.IO.Directory]::CreateDirectory($lockDir)
            $selfStartUtc = (Get-Date).ToUniversalTime().ToString('o')
            try {
                $selfProc = Get-Process -Id $PID -ErrorAction SilentlyContinue
                if ($null -ne $selfProc) {
                    $selfStartUtc = $selfProc.StartTime.ToUniversalTime().ToString('o')
                }
            } catch { }
            $lines = @(
                "mutex=$InstanceMutexName",
                "pid=$PID",
                "startUtc=$selfStartUtc",
                "script=$thisScriptPath",
                "input=$LiteralPath"
            )
            Set-Content -LiteralPath $lockOwnerPath -Value $lines -Encoding utf8
        } catch { }
    }

    if (-not $NoLogFile) {
        try {
            $scriptDir = [System.IO.Path]::GetDirectoryName($thisScriptPath)
            if (-not [string]::IsNullOrWhiteSpace($LogFile)) {
                $logFull = if ([System.IO.Path]::IsPathRooted($LogFile)) {
                    [System.IO.Path]::GetFullPath($LogFile)
                } else {
                    [System.IO.Path]::GetFullPath([System.IO.Path]::Combine($scriptDir, $LogFile))
                }
            } else {
                $logsRoot = Join-Path $scriptDir 'transcode_logs'
                $stamp = Get-Date -Format 'yyyyMMdd_HHmmss'
                $logFull = Join-Path $logsRoot "transcode_${stamp}_$PID.log"
            }
            $logDir = [System.IO.Path]::GetDirectoryName($logFull)
            if (-not (Test-Path -LiteralPath $logDir -PathType Container)) {
                [void][System.IO.Directory]::CreateDirectory($logDir)
            }
            if ((Test-Path -LiteralPath $logFull) -and ((Get-Item -LiteralPath $logFull).Length -gt $TranscodeLogMaxBytes)) {
                Remove-Item -LiteralPath $logFull -Force -ErrorAction Stop
                Write-Host "Log file exceeded 2 MB; rotated (fresh file at same path)."
            }
            Start-Transcript -Path $logFull -Append -ErrorAction Stop
            $transcriptActive = $true
            Write-Host "Transcript logging appended to: $logFull"
        } catch {
            Write-Warning "Transcript logging failed; continuing without file log: $_"
        }
    }

    if ([string]::IsNullOrWhiteSpace($LiteralPath)) {
        try {
            $clip = Get-Clipboard -Raw -ErrorAction Stop
            if ($null -ne $clip) {
                $LiteralPath = ([string]$clip).Trim()
            }
        } catch {
            # Clipboard unavailable in this host/session; keep fallback error below.
        }
    }

    if ([string]::IsNullOrWhiteSpace($LiteralPath)) {
        Write-Error 'Input path not provided and clipboard is empty.'
        $exitCode = 2
        if ($NoLogFile) {
            Write-TranscodeFailureAppendLog -ScriptDir ([System.IO.Path]::GetDirectoryName($thisScriptPath)) `
                -InputPath '(no input path)' -Code $exitCode -FfmpegCommandLine $null
        }
        return (Exit-RunTranscodeFfmpeg -Code $exitCode)
    }

    if (-not (Test-Path -LiteralPath $LiteralPath -PathType Leaf)) {
        Write-Error "Input not found: $LiteralPath"
        $exitCode = 2
        if ($NoLogFile) {
            Write-TranscodeFailureAppendLog -ScriptDir ([System.IO.Path]::GetDirectoryName($thisScriptPath)) `
                -InputPath $LiteralPath -Code $exitCode -FfmpegCommandLine $null
        }
        return (Exit-RunTranscodeFfmpeg -Code $exitCode)
    }

    $fullInput = [System.IO.Path]::GetFullPath($LiteralPath)
    $clickedInputFull = $fullInput
    if (-not $fullInput.EndsWith('.avs', [StringComparison]::OrdinalIgnoreCase)) {
        if (Get-Command Resolve-StandardizedMediaPath -ErrorAction SilentlyContinue) {
            $resolvedInput = Resolve-StandardizedMediaPath -MediaFullPath $fullInput
            if ($resolvedInput -ne $fullInput) {
                Write-Host "Standardized variant found; using: $resolvedInput (clicked: $fullInput)"
                $fullInput = $resolvedInput
            }
        }
    }
    $script:TranscodeEnterCancelled = $false

    if ($SsMsOverride -ge 0) {
        $ssMs = [int64]$SsMsOverride
    } else {
        $ssMs = Get-SeekMsForRememberedPath -TargetPath $fullInput -AlternatePaths @($clickedInputFull)
        if (-not $SkipOrchestrator) {
            $quickSeekOverrideMs = Get-QuickSeekOverrideMs
            if ($null -ne $quickSeekOverrideMs) {
                $ssMs = [int64]$quickSeekOverrideMs
            }
        }
    }
    if ($ContextMenu.IsPresent -and
        -not $fullInput.EndsWith('.avs', [StringComparison]::OrdinalIgnoreCase) -and
        (Get-Command Export-FlatPassthroughAvsFromTemplate -ErrorAction SilentlyContinue)) {
        $avsRoot = if (Get-Command Get-DlnaSegmentRoot -ErrorAction SilentlyContinue) {
            Get-DlnaSegmentRoot
        } else {
            $OutputDirectory
        }
        $avsDir = Join-Path $avsRoot 'flat_temp_avs'
        $safeStem = ([System.IO.Path]::GetFileNameWithoutExtension($fullInput) -replace '[\\/:*?"<>|]', '_')
        $avsOut = Join-Path $avsDir ("StreamTo3D.flat_ctx.{0}.avs" -f $safeStem)
        Write-Host "Context-menu Full-SBS wrap (template AVS): $avsOut"
        $fullInput = Export-FlatPassthroughAvsFromTemplate -MediaFullPath $fullInput -AvsOutFullPath $avsOut
    }
    $root = [System.IO.Path]::GetFullPath($OutputDirectory)
    if (-not (Test-Path -LiteralPath $root)) {
        New-Item -ItemType Directory -Path $root -Force | Out-Null
    }

    $ffmpegExe = Resolve-FfmpegExecutable -Ffmpeg $Ffmpeg
    if (-not $ffmpegExe) {
        Write-Error "ffmpeg not found: $Ffmpeg (add ffmpeg to User or Machine PATH so Explorer-launched scripts can see it)"
        $exitCode = 1
        if ($NoLogFile) {
            Write-TranscodeFailureAppendLog -ScriptDir ([System.IO.Path]::GetDirectoryName($thisScriptPath)) `
                -InputPath $LiteralPath -Code $exitCode -FfmpegCommandLine $null
        }
        return (Exit-RunTranscodeFfmpeg -Code $exitCode)
    }

    # Flat DLNA: always -readrate 1 (wrap-2 viewing pace). Fisheye pass-2: same. Height/bitrate logged only.
    $useReInput = $false
    $ffprobeExe = Get-FfprobeExePath $ffmpegExe
    $sourceMedia = $null
    if ($fullInput.EndsWith('.avs', [StringComparison]::OrdinalIgnoreCase)) {
        $directShowSource = Get-AvsDirectShowSourcePath -AvsFullPath $fullInput
        if ($directShowSource) {
            $sourceMedia = $directShowSource
            if (Test-Path -LiteralPath $directShowSource -PathType Leaf) {
                Write-Host "Using DirectShowSource from AVS for probe/resume rules: $sourceMedia"
            } else {
                Write-Host "Using DirectShowSource from AVS (file may still be growing): $sourceMedia"
            }
        } else {
            $remainder = Get-AvsRemainderBaseName $fullInput
            $sourceMedia = Find-SourceMediaInAvsGrandparent -AvsFullPath $fullInput -Remainder $remainder
        }
    }
    $probePath = if ($sourceMedia) { $sourceMedia } else { $fullInput }
    $isFisheyeTempPass2 = Test-FisheyeTempTranscodeInput -AvsFullPath $fullInput -DirectShowSourcePath $sourceMedia
    $outPath = Join-Path $root $HardcodedOutputFilePattern
    $fisheyePass2ChaseRound = $isFisheyeTempPass2 -and (-not [string]::IsNullOrWhiteSpace($ChaseResumeStateFile))
    $fisheyeSegmentMuxerArgs = if ($isFisheyeTempPass2) {
        Get-FisheyePass2SegmentMuxerArgs -SegmentStartNumber $DlnaSegmentStartNumber -ChaseRound:($fisheyePass2ChaseRound)
    } else {
        @()
    }
    $segmentMuxerOutArgs = if ($fisheyeSegmentMuxerArgs.Count -gt 0) {
        $fisheyeSegmentMuxerArgs
    } else {
        @('-f', 'segment', '-segment_time', '60', '-segment_wrap', '2', '-reset_timestamps', '1')
    }

    if (-not $ffprobeExe) {
        Write-Warning 'ffprobe not found (install with ffmpeg or on PATH); skipping height/bitrate -re rules.'
    } elseif ($isFisheyeTempPass2) {
        # readrate 1 for DLNA viewing pace. No readrate_initial_burst (burst + slow caused ~15s lag stalls).
        $useReInput = $true
        Write-Host 'Fisheye pass-2 DLNA: readrate 1 (viewing pace; av1_qsv preset slow).'
    } else {
        # Flat DLNA path always uses segment_wrap 2 (3d_op_00/01). Pace to ~1x so slots rotate on
        # wall-clock minutes during viewing. Height/bitrate probes only log; do not gate pacing.
        # Hybrid flat band is <4 Mbps non-hevc (and often 1080p + >=2.5 Mbps), which previously
        # skipped readrate and thrashed wrap-2 leaves at encode speed (~6x).
        $vidHeight = Get-VideoStreamHeight -MediaPath $probePath -FfprobeExe $ffprobeExe
        if ($null -ne $vidHeight) {
            Write-Host ("Video height {0} px (probe; flat DLNA always paces with readrate)" -f $vidHeight)
        } else {
            Write-Warning "Could not read video stream height for: $probePath"
        }

        if ($fullInput.EndsWith('.avs', [StringComparison]::OrdinalIgnoreCase) -and $sourceMedia) {
            $bps = Get-FormatBitrateBps -MediaPath $sourceMedia -FfprobeExe $ffprobeExe
            if ($null -eq $bps) {
                if (Test-FisheyeTempTranscodeInput -AvsFullPath $fullInput -DirectShowSourcePath $sourceMedia) {
                    Write-Host "Growing fisheye mezzanine: ffprobe bit_rate unavailable during chase (expected)."
                } else {
                    Write-Warning "Could not read format bit_rate for: $sourceMedia"
                }
            } else {
                $kbps = [double]$bps / 1000.0
                Write-Host ("Source total bitrate ~ {0} kbps (probe; flat DLNA always paces with readrate)" -f [math]::Round($kbps))
            }
        }

        $useReInput = $true
        Write-Host 'Flat DLNA segment encode: readrate 1 (viewing pace; segment_wrap 2).'
    }

    $transcodeSkippedSeekPastEnd = $false
    if (-not $NoClampSeek -and $ffprobeExe -and -not [string]::IsNullOrWhiteSpace($probePath)) {
        $durSec = Get-FormatDurationSeconds -MediaPath $probePath -FfprobeExe $ffprobeExe
        if ($null -ne $durSec) {
            $tailSec = 0.25
            $maxStartSec = [Math]::Max(0.0, $durSec - $tailSec)
            $reqSec = [double]$ssMs / 1000.0
            if ($reqSec -gt $maxStartSec) {
                Write-Host "Resume seek $([math]::Round($reqSec, 3)) s ($ssMs ms) is at or past usable end (duration $([math]::Round($durSec, 3)) s; last $($tailSec)s not transcoded). Skipping ffmpeg (exit 0) so the queue can advance."
                $transcodeSkippedSeekPastEnd = $true
            }
        }
    }

    if (-not $transcodeSkippedSeekPastEnd) {
    if ($isFisheyeTempPass2) {
        if ($DryRun) {
            Write-Host ("[DryRun] Fisheye pass-2: would stop prior {0} segment ffmpeg; overwrite each 60s file in turn (-y segment_wrap 2)." -f $HardcodedOutputFilePattern)
        } else {
            Stop-FfmpegUsingOutputLeaf -LeafNames $DlnaSegmentLeafNames
            if ($fisheyePass2ChaseRound) {
                $slotLeaf = if (Get-Command Get-DlnaSegmentOutputPattern -ErrorAction SilentlyContinue) {
                    (Get-DlnaSegmentOutputPattern -Suffix $SegmentNameSuffix) -replace '%02d', ('{0:D2}' -f $DlnaSegmentStartNumber)
                } else {
                    ('3d_op_{0:D2}.mkv' -f $DlnaSegmentStartNumber)
                }
                Write-Host ("Fisheye pass-2 DLNA: 60s segment mux starting at {0} (max 60s this chase round; other slot stays playable)." -f $slotLeaf)
            } else {
                Write-Host ("Fisheye pass-2 DLNA: overwrite {0} one 60s segment at a time (other file stays playable until its turn)." -f ($DlnaSegmentLeafNames -join ' / '))
            }
        }
    }

    $ssSec = [double]$ssMs / 1000.0
    $ssMin = $ssSec / 60.0
    $fmtSec = $ssSec.ToString('0.######', [Globalization.CultureInfo]::InvariantCulture)

    $useFisheyeSbs = $false
    if ($Fisheye.IsPresent) {
        if ($fullInput.EndsWith('.avs', [StringComparison]::OrdinalIgnoreCase)) {
            $useFisheyeSbs = $true
        } else {
            Write-Warning '-Fisheye ignored: input is not .avs (StreamTo3D AviSynth script required).'
        }
    }

    if ($useFisheyeSbs -and $useReInput) {
        Write-Host 'Fisheye: not using -re (full-speed encode; preset/bitrate tuned for ~1x).'
        $useReInput = $false
    }

    $argList = @(
        '-hide_banner', '-y', '-nostdin',
        '-ss', $fmtSec
    )
    if ($useReInput) {
        if ($isFisheyeTempPass2) {
            $argList += @('-readrate', '1', '-readrate_catchup', '1.05')
            Write-Host 'Fisheye pass-2 DLNA: -readrate 1 + catchup 1.05x (no burst; segments track playback, not full-speed fill).'
        } else {
            $readrateBurstSec = 20
            $readrateCatchup = '1.2'
            $argList += @('-readrate', '1', '-readrate_initial_burst', "$readrateBurstSec", '-readrate_catchup', $readrateCatchup)
            Write-Host "DLNA segment encode (flat): readrate 1 + initial_burst ${readrateBurstSec}s + catchup ${readrateCatchup}x."
        }
    }
    if ($useFisheyeSbs) {
        $fisheyeBg = Resolve-FisheyeBackgroundColor -Name $FisheyeBackgroundColor
        $speedEyeCap = if ($FisheyeMaxEyeSize -ge 256) { $FisheyeMaxEyeSize } else { 0 }
        $fisheyeSettings = Resolve-FisheyeTranscodeSettings -AvsPath $fullInput -FfprobeExe $ffprobeExe `
            -RequestedEyeSize $FisheyeEyeSize -MaxEyeSize $speedEyeCap `
            -InputHFov $FisheyeInputHFov -InputVFov $FisheyeInputVFov `
            -OutputHFov $FisheyeOutputHFov -OutputVFov $FisheyeOutputVFov
        $fisheyeFilter = Get-FisheyeSbsFilterComplex -EyeSize $fisheyeSettings.EyeSize `
            -PerEyeW $fisheyeSettings.PerEyeW -PerEyeH $fisheyeSettings.PerEyeH `
            -InputHFov $fisheyeSettings.InputHFov -InputVFov $fisheyeSettings.InputVFov `
            -OutputHFov $fisheyeSettings.OutputHFov -OutputVFov $fisheyeSettings.OutputVFov `
            -Interp $FisheyeInterp -SharpenAmount $FisheyeSharpen -ScaleFlags $FisheyeScaleFlags `
            -BackgroundColor $fisheyeBg.Ffmpeg
        Write-Host ("Fisheye background: {0} ({1}, from {2})" -f $fisheyeBg.Name, $fisheyeBg.Css, $fisheyeBg.Source)
        if ($fisheyeSettings.SbsWidth -gt 0) {
            $preScaleNote = if ($fisheyeSettings.PerEyeW -gt $fisheyeSettings.EyeSize) {
                "; pre-scale flat $($fisheyeSettings.PerEyeW)x$($fisheyeSettings.PerEyeH) before v360"
            } else { '' }
            $eyeNote = if ($speedEyeCap -ge 256 -and $fisheyeSettings.NativeEye -gt $fisheyeSettings.EyeSize) {
                " (eye capped $($fisheyeSettings.NativeEye)->$($fisheyeSettings.EyeSize)$preScaleNote)"
            } elseif ($preScaleNote) {
                $preScaleNote
            } else { '' }
            Write-Host ("Fisheye SBS probe: {0}x{1} -> per-eye {2}x{3}; native eye {4}; output eye {5}x{5}{6}" -f `
                $fisheyeSettings.SbsWidth, $fisheyeSettings.SbsHeight, `
                $fisheyeSettings.PerEyeW, $fisheyeSettings.PerEyeH, `
                $fisheyeSettings.NativeEye, $fisheyeSettings.EyeSize, $eyeNote)
        } else {
            Write-Host "Fisheye SBS: could not probe .avs dimensions; using eye $($fisheyeSettings.EyeSize)"
        }
        $fisheyeMbps = Get-FisheyeVideoBitrateMbps -EyeSize $fisheyeSettings.EyeSize
        $sharpenLog = if ($FisheyeSharpen -gt 0) { "pre-v360=$FisheyeSharpen" } else { 'off' }
        Write-Host ("Fisheye v360 ih/v={0}/{1} out h/v={2}/{3} interp={4} scale={5} {6} qsv={7} VBR ~{8}M max 100M" -f `
            $fisheyeSettings.InputHFov, $fisheyeSettings.InputVFov, `
            $fisheyeSettings.OutputHFov, $fisheyeSettings.OutputVFov, $FisheyeInterp, $FisheyeScaleFlags, `
            $sharpenLog, $FisheyeQsvPreset, $fisheyeMbps)
        $bufMbps = [Math]::Min(100, $fisheyeMbps * 2)
        $videoEncoder = Resolve-FfmpegVideoEncoder -Ffmpeg $ffmpegExe
        $qsvFps = Resolve-QsvCfrFrameRateArg -AvsFullPath $fullInput -SourceMedia $sourceMedia -FfprobeExe $ffprobeExe -AsObject
        $argList += @(
            '-filter_complex_threads', '0',
            '-i', $fullInput,
            '-filter_complex', $fisheyeFilter,
            '-map', '[outv]',
            '-map', '0:a?'
        ) + (Get-FfmpegVideoEncodeArgs -Encoder $videoEncoder -RateControl vbr -Preset $FisheyeQsvPreset `
                -BitrateMbps $fisheyeMbps -MaxrateMbps 100 -BufsizeMbps $bufMbps) + @(
            '-r', $qsvFps.Arg,
            '-fps_mode', 'cfr',
            '-c:a', 'copy'
        ) + $segmentMuxerOutArgs + @($outPath)
    } else {
    $segmentMbps = Resolve-SegmentVideoBitrateMbps -ExplicitMbps $SegmentVideoBitrateMbps -FallbackMbps $SegmentVideoBitrateFallbackMbps
    # av1_qsv CBR at ~100M pads frames to the budget but codes them at a much worse QP (blocky /
    # "hazy" output); <=95M is fine. Cap every source (explicit, env, LAN test, sidecars) at 80M.
    if ($segmentMbps -gt 80) {
        Write-Host "DLNA segment bitrate: ${segmentMbps}M capped to 80M (av1_qsv CBR degrades near 100M)"
        $segmentMbps = 80
    }
    $videoEncoder = Resolve-FfmpegVideoEncoder -Ffmpeg $ffmpegExe
    Write-Host "DLNA segment encode: ${segmentMbps}M CBR $videoEncoder (flat / fisheye pass-2 path)"
    # Flat clips are one long ffmpeg run (fisheye pass-2 restarts every ~1 min anyway). The bitrate is read
    # once per clip: a new PC -> Quest result applies from the next clip. No mid-clip restart for it:
    # StreamTo3D's ordered source often fails to open a clip mid-way (0 frames), which cut clips short.
    $flatSegList = ''
    if (-not $isFisheyeTempPass2 -and $SegmentVideoBitrateMbps -le 0 -and
        -not ([string]$env:LOOP_SEGMENTS_SEGMENT_VIDEO_BITRATE_MBPS -match '^\s*\d+\s*$' -and [int]$env:LOOP_SEGMENTS_SEGMENT_VIDEO_BITRATE_MBPS -gt 0)) {
        Write-Host 'DLNA segment bitrate: read from the PC -> Quest test at clip start; a new result applies from the next clip.'
    }
    # StreamTo3D settings from the XR page (StreamTo3DLiveSettings.ps1): a change restarts the export at the
    # next segment boundary with the rewritten AVS: the segment list gives each finished segment's end time,
    # the restart resumes there (-ss) with the next wrap slot (-segment_start_number), so playback continues.
    $flatAvsLive = (-not $isFisheyeTempPass2) -and
        $fullInput.EndsWith('.avs', [StringComparison]::OrdinalIgnoreCase) -and
        [bool](Get-Command Test-StreamTo3DGuiAvs -ErrorAction SilentlyContinue) -and
        (Test-StreamTo3DGuiAvs -AvsPath $fullInput)
    if ($flatAvsLive) {
        $flatSegList = Join-Path $env:TEMP ('loopsegments-flat-seglist-{0}.csv' -f [guid]::NewGuid().ToString('N').Substring(0, 10))
        $segmentMuxerOutArgs = @($segmentMuxerOutArgs) + @('-segment_list', $flatSegList, '-segment_list_type', 'csv')
    }
    if ($flatAvsLive) {
        Write-Host 'StreamTo3D settings follow the XR page: a change restarts the export at the next segment boundary.'
    }
    $segmentAudioArgs = if ($isFisheyeTempPass2) {
        @('-c:a', 'aac', '-b:a', '192k', '-ar', '48000')
    } else {
        @('-c:a', 'copy')
    }
    # Prefer AVS fps over a growing mezzanine (ffprobe can return huge fractions like 11988/1).
    # Integer CFR for QSV: AVS AssumeFPS tags 24/25/30/50/60; ffmpeg -r matches (no fps filter / VPP blend).
    $segmentFps = Resolve-QsvCfrFrameRateArg -AvsFullPath $fullInput -SourceMedia $sourceMedia -FfprobeExe $ffprobeExe -AsObject
    $segmentFpsArgs = Get-QsvCfrOutputArgs -FpsArg $segmentFps.Arg -Resample:([bool]$segmentFps.Resample)
    $argList += @(
        '-i', $fullInput,
        '-map', '0:v',
        '-map', '0:a?'
    ) + (Get-FfmpegVideoEncodeArgs -Encoder $videoEncoder -RateControl cbr -Preset 'slow' -BitrateMbps $segmentMbps) + @(
        '-pix_fmt', 'nv12'
    ) + $segmentFpsArgs + $segmentAudioArgs + $segmentMuxerOutArgs + @($outPath)
    }
    $all = @($ffmpegExe) + $argList
    $commandLine = ($all | ForEach-Object {
        if ($_ -match '[\s"]') { '"' + ($_ -replace '"', '\"') + '"' } else { $_ }
    }) -join ' '

    Write-Host "Resume (-ss): $([math]::Round($ssMin, 4)) min | $([math]::Round($ssSec, 3)) s ($ssMs ms) -> $outPath"
    Write-Host "FFmpeg command: $commandLine"

    if ($DryRun) {
        Write-Host $commandLine
        $exitCode = 0
        return (Exit-RunTranscodeFfmpeg -Code $exitCode)
    }

    $failureLogCommandLine = $commandLine
    # XR page StreamTo3D settings into this clip's GUI AVS (a fisheye chase round starts here every minute).
    $avsLiveWorkflow = [System.IO.Path]::GetFileName($root.TrimEnd('\', '/'))
    $avsLiveSig = ''
    $avsLiveOn = $false
    $avsFirstSegFile = ''   # fisheye round: the segment this ffmpeg writes, when it starts new values
    if ($fullInput.EndsWith('.avs', [StringComparison]::OrdinalIgnoreCase) -and (Get-Command Sync-StreamTo3DAvsLiveSettings -ErrorAction SilentlyContinue)) {
        $avsLiveSig = Get-StreamTo3DLiveSettingsSignature
        $avsLive = Sync-StreamTo3DAvsLiveSettings -AvsPath $fullInput
        if ($avsLive.IsGui) {
            $avsLiveOn = $true
            Write-Host ("StreamTo3D settings{0}: {1}" -f $(if ($avsLive.Changed) { ' (XR page, rewritten into AVS)' } else { '' }), $avsLive.Summary)
            Write-StreamTo3DLiveStatus -AvsPath $fullInput -Values $avsLive.Values -FromSec $ssSec -Slot $DlnaSegmentStartNumber -Workflow $avsLiveWorkflow -KeepIfSame -Change:([bool]$avsLive.Changed)
            # New values start with this ffmpeg: a fisheye round writes one segment ($slotLeaf); record it when done.
            if ($avsLive.Changed -and $fisheyePass2ChaseRound -and $slotLeaf) {
                $avsFirstSegFile = Join-Path $root $slotLeaf
            }
        }
    }
    $avsFirstSegList = ''
    if (-not (Get-Variable -Name flatAvsLive -Scope 0 -ErrorAction SilentlyContinue)) { $flatAvsLive = $false }
    $flatAvsLive = $flatAvsLive -and $avsLiveOn
    $parentLost = $false
    if ($OrchestratorPid -gt 0) {
        Write-Host "Watching orchestrator: pid=$OrchestratorPid startUtc='$OrchestratorStartTimeUtc'"
    }
    $ffmpegChildLogs = New-FfmpegProcessLogPaths -ScriptPath $thisScriptPath -InputPath $fullInput
    $ffmpegStdOutLogPath = $ffmpegChildLogs.StdOut
    $ffmpegStdErrLogPath = $ffmpegChildLogs.StdErr
    Write-Host "FFmpeg stdout log: $ffmpegStdOutLogPath"
    Write-Host "FFmpeg stderr log: $ffmpegStdErrLogPath"
    # IMPORTANT: Start-Process joins string[] without proper quoting; build one quoted argument line.
    $ffArgLine = ($argList | ForEach-Object {
        if ($null -eq $_) { '""' }
        elseif ($_ -match '[\s"]') { '"' + ($_ -replace '"', '\"') + '"' }
        else { $_ }
    }) -join ' '
    $ffmpegStdInPath = Get-LeafFfmpegEmptyStdinPath
    $ffProc = Start-Process -FilePath $ffmpegExe -ArgumentList $ffArgLine -NoNewWindow -PassThru `
        -RedirectStandardInput $ffmpegStdInPath `
        -RedirectStandardOutput $ffmpegStdOutLogPath -RedirectStandardError $ffmpegStdErrLogPath
    # AviSynth/StreamTo3D runs inside this ffmpeg: opt out of EcoQoS so it may use every core (Set-FfmpegCpuPlacement.ps1).
    if (Get-Command Set-FfmpegCpuPlacement -ErrorAction SilentlyContinue) {
        Set-FfmpegCpuPlacement -Process $ffProc -Label 'segment export'
    }
    $workflowDeadlineAtUtc = [datetime]::MaxValue
    if (Get-Command Convert-TranscodeWorkflowDeadlineUtc -ErrorAction SilentlyContinue) {
        $parsedDeadline = Convert-TranscodeWorkflowDeadlineUtc -UtcIso $WorkflowDeadlineUtc
        if ($null -ne $parsedDeadline) {
            $workflowDeadlineAtUtc = $parsedDeadline
        }
    }
    $flatPendingRows = 0
    $flatRestarts = 0
    $flatEarlierSec = 0.0
    $flatPendingAvs = $false
    $flatAvsLastCheck = [DateTime]::UtcNow
    # Finished segments so far (-segment_list csv rows): a new row = a segment boundary to restart at.
    function Get-FlatSegListRows([string] $Path) { @(Get-Content -LiteralPath $Path -ErrorAction SilentlyContinue | Where-Object { $_.Trim() }) }
    while ($true) {
        if ([DateTime]::UtcNow -ge $transcodeTimeoutAtUtc) {
            Write-Warning "Transcode timeout reached ($($script:TranscodeTimeoutSeconds)s). Stopping ffmpeg process tree..."
            Stop-ProcessTreeByPid -PidToKill $ffProc.Id
            $exitCode = $script:ExitCodeTimeout
            break
        }
        if (Get-Command Test-TranscodeWorkflowDeadlineExpired -ErrorAction SilentlyContinue) {
            if (Test-TranscodeWorkflowDeadlineExpired -DeadlineUtc $workflowDeadlineAtUtc) {
                Write-Warning 'Workflow/batch deadline reached during leaf DLNA export. Stopping ffmpeg...'
                Stop-ProcessTreeByPid -PidToKill $ffProc.Id
                $exitCode = $script:ExitCodeTimeout
                break
            }
        }
        $exited = $false
        try {
            $ffProc.Refresh()
            $exited = $ffProc.HasExited
        } catch {
            # If we can't query, assume it exited.
            $exited = $true
        }
        if ($exited) { break }
        # Encode speed for the control page's "PC is slow" warning (PlaylistPcPace.ps1).
        if (Get-Command Update-PlaylistEncodePace -ErrorAction SilentlyContinue) {
            Update-PlaylistEncodePace -FfmpegPid $ffProc.Id -StdErrPath $ffmpegStdErrLogPath
        }
        if (Get-Command Invoke-TranscodeConsoleKeyPoll -ErrorAction SilentlyContinue) {
            $enterCancel = $false
            if ($script:TranscodeAllowEnterCancel) {
                [void](Invoke-TranscodeConsoleKeyPoll -AllowEnterCancel -EnterCancel ([ref]$enterCancel))
            } else {
                [void](Invoke-TranscodeConsoleKeyPoll)
            }
            if ($enterCancel) {
                Write-Warning 'Enter pressed; stopping ffmpeg process tree...'
                Stop-ProcessTreeByPid -PidToKill $ffProc.Id
                $script:TranscodeEnterCancelled = $true
                $exitCode = 130
                break
            }
        }
        if (-not (Test-OrchestratorStillAlive -OrchProcessId $OrchestratorPid -ExpectedStartUtc $OrchestratorStartTimeUtc)) {
            $parentLost = $true
            Write-Warning "Parent orchestrator no longer alive (pid=$OrchestratorPid); stopping ffmpeg child pid=$($ffProc.Id)..."
            Stop-ProcessTreeByPid -PidToKill $ffProc.Id
            break
        }
        if ($flatAvsLive) {
            if (([DateTime]::UtcNow - $flatAvsLastCheck).TotalSeconds -ge 2) {
                $flatAvsLastCheck = [DateTime]::UtcNow
                $sigNow = Get-StreamTo3DLiveSettingsSignature
                if ($sigNow -ne $avsLiveSig) {
                    $avsLiveSig = $sigNow
                    $chk = Sync-StreamTo3DAvsLiveSettings -AvsPath $fullInput -CheckOnly
                    if ($chk.Pending) {
                        if (-not $flatPendingAvs) {
                            $flatPendingRows = @(Get-FlatSegListRows $flatSegList).Count
                        }
                        $flatPendingAvs = $true
                        Write-Host ("[streamto3d] XR page settings changed ({0}): restarting the export at the next segment boundary..." -f $chk.Summary)
                        Write-StreamTo3DLiveStatus -AvsPath $fullInput -Values $chk.Values -State 'pending' -Workflow $avsLiveWorkflow
                    }
                }
            }
            if ($flatPendingAvs) {
                $rows = @(Get-FlatSegListRows $flatSegList)
                if ($rows.Count -gt $flatPendingRows) {
                    # A segment just finished: resume exactly at its end, in the other wrap slot.
                    $cols = @($rows[$rows.Count - 1] -split ',')
                    $endSec = 0.0
                    [void][double]::TryParse([string]$cols[$cols.Count - 1], [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref]$endSec)
                    $lastIdx = if ([string]$cols[0] -match '3d_op_(\d+)') { [int]$Matches[1] } else { -1 }
                    Stop-ProcessTreeByPid -PidToKill $ffProc.Id
                    try { [void]$ffProc.WaitForExit(10000) } catch {}
                    if ($endSec -gt 0 -and $lastIdx -ge 0) {
                        $flatEarlierSec += $endSec
                        $ssSec += $endSec
                        $fmtSec = $ssSec.ToString('0.######', [Globalization.CultureInfo]::InvariantCulture)
                        $nextIdx = ($lastIdx + 1) % 2
                        # ffmpeg is stopped: AviSynth reads the rewritten script when the restart opens it.
                        $avsLive = Sync-StreamTo3DAvsLiveSettings -AvsPath $fullInput
                        Write-StreamTo3DLiveStatus -AvsPath $fullInput -Values $avsLive.Values -FromSec $ssSec -Slot $nextIdx -Workflow $avsLiveWorkflow -Change
                        Remove-Item -LiteralPath $flatSegList -Force -ErrorAction SilentlyContinue
                        $flatSegList = Join-Path $env:TEMP ('loopsegments-flat-seglist-{0}.csv' -f [guid]::NewGuid().ToString('N').Substring(0, 10))
                        # The restarted export's first finished segment is the first one with the new values.
                        $avsFirstSegList = $flatSegList
                        $newArgs = [System.Collections.Generic.List[string]]::new()
                        for ($ai = 0; $ai -lt $argList.Count; $ai++) {
                            $a = [string]$argList[$ai]
                            if ($a -eq '-ss') { $newArgs.Add($a); $newArgs.Add($fmtSec); $ai++; continue }
                            if ($a -eq '-segment_list') { $newArgs.Add($a); $newArgs.Add($flatSegList); $ai++; continue }
                            if ($a -eq '-segment_start_number') { $ai++; continue }
                            if ($a -eq '-segment_wrap') { $newArgs.Add($a); $newArgs.Add([string]$argList[$ai + 1]); $newArgs.Add('-segment_start_number'); $newArgs.Add("$nextIdx"); $ai++; continue }
                            $newArgs.Add($a)
                        }
                        $argList = @($newArgs)
                        $ffArgLine = ($argList | ForEach-Object {
                            if ($null -eq $_) { '""' }
                            elseif ($_ -match '[\s"]') { '"' + ($_ -replace '"', '\"') + '"' }
                            else { $_ }
                        }) -join ' '
                        $failureLogCommandLine = (@($ffmpegExe) + $argList | ForEach-Object { if ($_ -match '[\s"]') { '"' + ($_ -replace '"', '\"') + '"' } else { $_ } }) -join ' '
                        $ffmpegChildLogs = New-FfmpegProcessLogPaths -ScriptPath $thisScriptPath -InputPath $fullInput
                        $ffmpegStdOutLogPath = $ffmpegChildLogs.StdOut
                        $ffmpegStdErrLogPath = $ffmpegChildLogs.StdErr
                        $ffProc = Start-Process -FilePath $ffmpegExe -ArgumentList $ffArgLine -NoNewWindow -PassThru `
                            -RedirectStandardInput $ffmpegStdInPath `
                            -RedirectStandardOutput $ffmpegStdOutLogPath -RedirectStandardError $ffmpegStdErrLogPath
                        if (Get-Command Set-FfmpegCpuPlacement -ErrorAction SilentlyContinue) {
                            Set-FfmpegCpuPlacement -Process $ffProc -Label 'segment export (restart)'
                        }
                        $flatRestarts++
                        Write-Host ("[restart] Export restarted at {0:0.###} s (slot {1:D2}) with {2}M CBR (restart {3}: StreamTo3D {4}); stderr log: {5}" -f $ssSec, $nextIdx, $segmentMbps, $flatRestarts, $avsLive.Summary, $ffmpegStdErrLogPath)
                    } else {
                        Write-Warning "[restart] Could not read the finished segment from $($flatSegList) - export stopped, not restarted."
                        $flatAvsLive = $false
                    }
                    $flatPendingAvs = $false
                    continue
                }
            }
        }
        if ($avsFirstSegList) {
            $firstRow = Get-FlatSegListRows $avsFirstSegList | Select-Object -First 1
            if ($firstRow) {
                Set-StreamTo3DLiveFirstSegment -SegmentPath (Join-Path $root ([System.IO.Path]::GetFileName((@($firstRow -split ',')[0]).Trim('"'))))
                $avsFirstSegList = ''
            }
        }
        Start-Sleep -Milliseconds 500
    }
    if ($flatSegList) { Remove-Item -LiteralPath $flatSegList -Force -ErrorAction SilentlyContinue }
    try { $ffProc.WaitForExit() } catch { }
    if ($exitCode -eq $script:ExitCodeTimeout) {
        # timeout already assigned
    } elseif ($parentLost -or $script:TranscodeEnterCancelled) {
        $exitCode = 130
    } else {
        $robustEc = Get-RobustProcessExitCode -Process $ffProc
        if ($null -ne $robustEc) {
            $exitCode = $robustEc
        } else {
            if (Test-FfmpegAppearsSuccessfulFromStderr -StdErrPath $ffmpegStdErrLogPath) {
                Write-Warning 'FFmpeg process ExitCode unavailable; stderr indicates normal completion. Treating as exit code 0.'
                $exitCode = 0
            } else {
                # Last resort: treat as generic failure if ExitCode is unavailable.
                $exitCode = 1
            }
        }
        if ($exitCode -ne 0 -and $isFisheyeTempPass2 -and (Test-FfmpegAppearsSuccessfulFromStderr -StdErrPath $ffmpegStdErrLogPath)) {
            Write-Warning "Fisheye pass-2 ffmpeg exit $exitCode after usable progress (signal/stop); continuing chase from resume state."
            $exitCode = 0
        }
        if ($exitCode -eq 0 -and -not $isFisheyeTempPass2) {
            # ffmpeg exits 0 even when its input stops early (StreamTo3D's source can fail to open mid-clip on a
            # restart: 0 frames, "Output file is empty"): check the export reached the clip's end, so the batch
            # does not count a cut-short clip as completed.
            $clipSec = Get-FfmpegStderrInputDurationSec -StdErrPath $ffmpegStdErrLogPath
            $reachedSec = $ssSec + (Get-FfmpegStderrMaxOutputTimeSec -StdErrPath $ffmpegStdErrLogPath)
            if ($clipSec -gt 0 -and $reachedSec -lt $clipSec - 5) {
                $fmtClock = { param([double] $s) '{0}:{1:00}' -f [int][Math]::Floor($s / 60), [int][Math]::Floor($s % 60) }
                $why = (Select-String -LiteralPath $ffmpegStdErrLogPath -Pattern 'faulted|Error during demuxing|Output file is empty' -ErrorAction SilentlyContinue | Select-Object -First 1).Line
                Write-Warning ("Export ended early at {0} of {1}{2}: treating the clip as failed." -f (& $fmtClock $reachedSec), (& $fmtClock $clipSec), $(if ($why) { ' (' + $why.Trim() + ')' } else { '' }))
                $exitCode = 1
            }
        }
    }
    Write-Host "FFmpeg exit code: $exitCode"
    if ($avsFirstSegFile -and $exitCode -eq 0 -and (Get-Command Set-StreamTo3DLiveFirstSegment -ErrorAction SilentlyContinue)) {
        Set-StreamTo3DLiveFirstSegment -SegmentPath $avsFirstSegFile
    }
    # A fisheye chase round is one chunk of the clip: the other slot holds the chunk before it, so
    # copying over it would drop that chunk (the chase loop copies only when the whole clip was one round).
    if ($exitCode -eq 0 -and -not $fisheyePass2ChaseRound -and (Get-Command Copy-DlnaWrapSlotIfShortClip -ErrorAction SilentlyContinue)) {
        $writtenSec = 0.0
        if (-not [string]::IsNullOrWhiteSpace($ffmpegStdErrLogPath)) {
            $writtenSec = Get-FfmpegStderrMaxOutputTimeSec -StdErrPath $ffmpegStdErrLogPath
        }
        $writtenSec += $flatEarlierSec
        $wrapStart = 0
        if ($isFisheyeTempPass2) { $wrapStart = [Math]::Max(0, [int]$DlnaSegmentStartNumber) }
        [void](Copy-DlnaWrapSlotIfShortClip -Directory $root -Suffix $SegmentNameSuffix `
            -OutputDurationSec $writtenSec -StartNumber $wrapStart)
    }
    if ($exitCode -ne 0) {
        if (-not [string]::IsNullOrWhiteSpace($ffmpegStdOutLogPath)) { Write-Host "FFmpeg stdout log: $ffmpegStdOutLogPath" }
        if (-not [string]::IsNullOrWhiteSpace($ffmpegStdErrLogPath)) { Write-Host "FFmpeg stderr log: $ffmpegStdErrLogPath" }
        if (-not [string]::IsNullOrWhiteSpace($ffmpegStdErrLogPath) -and (Test-Path -LiteralPath $ffmpegStdErrLogPath)) {
            Write-Host 'FFmpeg stderr tail (last 60 lines):'
            try {
                $tail = Get-Content -LiteralPath $ffmpegStdErrLogPath -Tail 60 -ErrorAction Stop
                if ($tail) { Write-Host ($tail -join [Environment]::NewLine) }
            } catch {
                Write-Warning "Could not read FFmpeg stderr tail: $_"
            }
        }
    }

    if (-not [string]::IsNullOrWhiteSpace($ChaseResumeStateFile)) {
        $outputDurationSec = 0.0
        if (-not [string]::IsNullOrWhiteSpace($ffmpegStdErrLogPath)) {
            $outputDurationSec = Get-FfmpegStderrMaxOutputTimeSec -StdErrPath $ffmpegStdErrLogPath
        }
        if ($isFisheyeTempPass2) {
            # segment mux uses -reset_timestamps 1; stderr time= is output-relative, not source timeline
            $encodedSec = $ssSec + $outputDurationSec
        } else {
            $encodedSec = $outputDurationSec
            if ($encodedSec -lt $ssSec) { $encodedSec = $ssSec }
        }
        Write-FisheyeChaseResumeState -StateFilePath $ChaseResumeStateFile `
            -SeekStartSec $ssSec -LastEncodedSec $encodedSec -ExitCode $exitCode
    }

    }

    if ($exitCode -eq 0 -and -not $SkipOrchestrator -and -not $DryRun) {
        $fromCtx = ($ContextMenu -or (Test-InvokedFromExplorerShell))
        if ($fromCtx -and $fullInput.EndsWith('.avs', [StringComparison]::OrdinalIgnoreCase)) {
            $bundle = Find-OrchestratorPlaylistBundle -AvsFullPath $fullInput -TranscodeScriptFullPath $thisScriptPath `
                -SourceMediaFullPath $sourceMedia -ClickedInputFullPath $clickedInputFull
            if ($null -ne $bundle -and -not [string]::IsNullOrWhiteSpace($bundle['PlaylistFile'])) {
                $resumeAfter = $fullInput
                if (-not [string]::IsNullOrWhiteSpace($sourceMedia)) {
                    $resumeAfter = $sourceMedia
                } elseif (-not [string]::IsNullOrWhiteSpace($clickedInputFull)) {
                    $resumeAfter = $clickedInputFull
                }
                $orchestratorFollowUp = @{
                    OrchestratorScript = $bundle['OrchestratorScript']
                    PlaylistFile       = $bundle['PlaylistFile']
                    AvsFolder          = $bundle['AvsFolder']
                    ResumeAfter        = $resumeAfter
                }
            } else {
                Write-Warning "Run-TranscodeOrchestrator.ps1 + playlist.m3u not found (walked up from source media / .avs); skipping orchestrator. Avs: $fullInput"
            }
        }
    }
} catch {
    Write-Warning "Transcode script error: $_"
    if ($exitCode -eq 0) { $exitCode = 1 }
} finally {
    if ($transcriptActive) {
        try {
            Stop-Transcript
        } catch {
            # Ignore if transcript was not running.
        }
        $transcriptActive = $false
    }
    if ($instanceMutex) {
        try {
            if ($ownsMutex) {
                [void]$instanceMutex.ReleaseMutex()
            }
        } catch { }
        try { $instanceMutex.Dispose() } catch { }
        $instanceMutex = $null
    }
    if ($ownsMutex -and $lockOwnerPath) {
        try { Remove-Item -LiteralPath $lockOwnerPath -Force -ErrorAction SilentlyContinue } catch { }
    }
}

if ($null -ne $orchestratorFollowUp) {
    Write-Host ''
    Write-Host 'Starting orchestrator (mutex released)...'
    $contextMenuHandedOffQuit = $true
    $env:PLAYLIST_START_PAUSED = '0'  # the run already started; no second start pause
    try {
        $sh = Get-HostPowerShellExeForOrchestrator
        $argList = @(
            '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $orchestratorFollowUp['OrchestratorScript'],
            '-AvsFolder', $orchestratorFollowUp['AvsFolder'],
            '-TranscodeScript', $thisScriptPath,
            '-SkipPotPlayer',
            '-SkipCompanionBinaries',
            '-ResumePlaylistAfter', $orchestratorFollowUp['ResumeAfter']
        )
        if (-not [string]::IsNullOrWhiteSpace($orchestratorFollowUp['PlaylistFile'])) {
            $argList += @('-PlaylistFile', $orchestratorFollowUp['PlaylistFile'])
        }
        if ($Fisheye.IsPresent) {
            $argList += '-Fisheye'
        }
        if (-not [string]::IsNullOrWhiteSpace($FisheyeBackgroundColor)) {
            $argList += @('-FisheyeBackgroundColor', $FisheyeBackgroundColor)
        }
        & $sh @argList
        $orchEc = $LASTEXITCODE
        if ($orchEc -ne 0) {
            Write-Warning "Orchestrator exit code: $orchEc"
            $exitCode = $orchEc
        }
    } catch {
        Write-Warning "Orchestrator failed: $_"
    }
}

if ($exitCode -ne 0 -and $NoLogFile) {
    $sd = [System.IO.Path]::GetDirectoryName($thisScriptPath)
    $inp = if ((Test-Path Variable:fullInput) -and -not [string]::IsNullOrWhiteSpace($fullInput)) {
        $fullInput
    } elseif (-not [string]::IsNullOrWhiteSpace($LiteralPath)) {
        $LiteralPath
    } else {
        '(unknown)'
    }
    Write-TranscodeFailureAppendLog -ScriptDir $sd -InputPath $inp -Code $exitCode -FfmpegCommandLine $failureLogCommandLine
}

try {
    if ($ContextMenu.IsPresent -and -not $DryRun.IsPresent -and -not $contextMenuHandedOffQuit -and $OrchestratorPid -le 0) {
        Write-Host 'Context-menu quit: obfuscating AppData store...'
        [void](Invoke-ContextMenuDlnaQuitCleanup -ExitCode $exitCode)
    }
} catch {
    Write-Warning ("Context-menu DLNA quit cleanup failed: {0}" -f $_.Exception.Message)
}

if (-not $NoPause -and -not $script:TranscodeEnterCancelled) {
    Write-Host ''
    if ($script:TranscodeAllowEnterCancel -and (Get-Command Wait-SleepOrEnter -ErrorAction SilentlyContinue)) {
        Write-Host 'Press Enter to close, or wait 5 seconds...'
        [void](Wait-SleepOrEnter -Seconds 5)
    } else {
        Write-Host 'Exiting in 5 seconds...'
        Start-Sleep -Seconds 5
    }
}
# Nested call (& from prepare/chase): return [int] — Environment.Exit would kill the prepare shell after round 1.
# Entry point (powershell -File / context-menu / orchestrator child): hard-exit so the host code is reliable.
return (Exit-RunTranscodeFfmpeg -Code $exitCode)
