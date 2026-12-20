#Requires -Version 5.1
<#
.SYNOPSIS
  Explorer context menu: run one clip through the hybrid workflow (auto flat / fisheye / as-is).

.DESCRIPTION
  Same per-clip routing as run_batch_vr_hybrid.ps1 (already-3D name -> as-is, else
  Resolve-HybridWorkflowRoute.ps1 with hybrid_workflow.json); segments go to ...\3d_fullsbs_trans\hybrid.
    fisheye -> Run-V360PrepareFisheye.ps1 -ContextMenu
    flat    -> Run-TranscodeFfmpeg.ps1 -ContextMenu (template AVS, Full_SBS)
    asis    -> Run-SegmentCopyAsIs.ps1 (-c copy)
  Resume: PotPlayer RememberFiles + 5s key override. The export starts paused (Space resumes;
  PLAYLIST_START_PAUSED=0 skips). Space=pause export, Enter=cancel.

  Starts the Quest session like the batch does (control page + XR page on the headset, sensor off, webcam
  off, PC awake; PLAYLIST_QUEST_SESSION=0 skips the Quest part). On success with 2+ clips in
  media_files.txt, run_batch_vr_hybrid.ps1 -ResumeAfter continues the queue in this same process: the
  session is tied to this PID, so its pages stay open across the handoff.

.EXAMPLE
  .\Run-HybridContextMenu.ps1 -LiteralPath "E:\media\clip.mp4" -DryRun
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string] $LiteralPath,
    [int] $WorkflowTimeoutSec = 5400,
    [switch] $NoPause,
    # Print the route and the command only.
    [switch] $DryRun
)

$ErrorActionPreference = 'Stop'
try { $PSNativeCommandUseErrorActionPreference = $false } catch { }

$exitCode = 0
$ownsQuit = $false
$batchRan = $false
$cancelled = $false
try {
    . (Join-Path $PSScriptRoot 'Invoke-LeafFfmpegControl.ps1')
    . (Join-Path $PSScriptRoot 'Resolve-FisheyePlaylistMedia.ps1')
    . (Join-Path $PSScriptRoot 'Resolve-HybridWorkflowRoute.ps1')
    . (Join-Path $PSScriptRoot 'Get-PotPlayerRegistrySeek.ps1')

    $clicked = [System.IO.Path]::GetFullPath($LiteralPath)
    if (-not (Test-Path -LiteralPath $clicked -PathType Leaf)) { throw "Input not found: $clicked" }
    $media = Resolve-StandardizedMediaPath -MediaFullPath $clicked
    if ($media -ne $clicked) { Write-Host "Standardized variant found; using: $media (clicked: $clicked)" }

    if (Test-Skip3dFormattedMediaName -FullPath $media) {
        $suffix = [string](Get-HybridWorkflowConfig -MediaFullPath $media).AsisSegmentSuffix
        if ([string]::IsNullOrWhiteSpace($suffix)) { $suffix = Get-AsIsDlnaSegmentSuffix -FullPath $media }
        $route = @{ Kind = 'asis'; Suffix = $suffix; Reason = 'already-3D name -> stream copy' }
    } else {
        $route = Resolve-HybridWorkflowRoute -MediaFullPath $media
    }
    Write-Host ("Hybrid route: {0} (suffix {1}): {2}" -f $route.Kind, $route.Suffix, $route.Reason)

    $outDir = 'M:\m1_media\3d_fullsbs_trans\hybrid'
    $deadlineUtc = [DateTime]::UtcNow.AddSeconds($WorkflowTimeoutSec).ToString('o')
    if (-not $DryRun) {
        $ownsQuit = $true
        $outDir = Get-DlnaSegmentOutputDirectory -Kind hybrid
        & (Join-Path $PSScriptRoot 'Start-PlaylistQuestSession.ps1') -WorkflowPid $PID -WorkflowName 'hybrid' -DeadlineUtc $deadlineUtc
    }

    # -OrchestratorPid: the child leaves queue follow-up and DLNA quit cleanup to this script.
    $common = @('-NoPause', '-OrchestratorPid', "$PID", '-WorkflowDeadlineUtc', $deadlineUtc, '-SegmentNameSuffix', $route.Suffix)
    if ($route.Kind -eq 'fisheye') {
        $childArgs = @('-File', (Join-Path $PSScriptRoot 'Run-V360PrepareFisheye.ps1'), '-LiteralPath', $clicked,
            '-ContextMenu', '-SegmentOutputDirectory', $outDir) + $common
    } else {
        $ssMs = [int64](Get-SeekMsForRememberedPath -TargetPath $media -AlternatePaths @($clicked))
        if (-not $DryRun) {
            $quick = Get-QuickSeekOverrideMs
            if ($null -ne $quick) { $ssMs = [int64]$quick }
        }
        $common += @('-SsMsOverride', "$ssMs", '-TranscodeTimeoutSec', '-1', '-OutputDirectory', $outDir)
        $childArgs = if ($route.Kind -eq 'flat') {
            @('-File', (Join-Path $PSScriptRoot 'Run-TranscodeFfmpeg.ps1'), '-LiteralPath', $clicked, '-ContextMenu', '-SkipOrchestrator') + $common
        } else {
            @('-File', (Join-Path $PSScriptRoot 'Run-SegmentCopyAsIs.ps1'), '-LiteralPath', $media, '-AllowEnterCancel') + $common
        }
    }

    if ($DryRun) {
        Write-Host "[DryRun] $(Get-PreferredPowerShellExe) $(Format-FisheyeHandoffArgumentLine $childArgs)"
    } else {
        & (Get-PreferredPowerShellExe) -NoProfile -ExecutionPolicy Bypass @childArgs
        $exitCode = [int]$LASTEXITCODE
        $cancelled = $exitCode -eq 130
        Write-Host ("Hybrid {0} finished (exit {1}): {2}" -f $route.Kind, $exitCode, $media)

        $bundle = $null
        if ($exitCode -eq 0) {
            $bundle = Start-FisheyeBatchQueueFollowUp -CompletedMediaFullPath $media -ScriptDir $PSScriptRoot -Workflow hybrid -NoLaunch
        }
        if ($bundle) {
            # Same process on purpose (see .DESCRIPTION). No second start pause: the clicked clip had it.
            $env:PLAYLIST_QUEST_SESSION_CONTINUE = '1'
            $env:PLAYLIST_START_PAUSED = '0'
            $batchRan = $true
            Set-Location -LiteralPath $bundle.MediaRoot
            & $bundle.BatchScript -ResumeAfter $media -SkipPotPlayer -SkipCompanionBinaries -SkipPotPlayerSeek
        }
    }
} catch {
    Write-Warning "Hybrid context menu failed: $_"
    $exitCode = 1
} finally {
    if ($ownsQuit) {
        try {
            # After the batch this only covers a batch that stopped before its own cleanup; 1 = keep the
            # logs it decided to keep.
            [void](Invoke-ContextMenuDlnaQuitCleanup -ExitCode $(if ($batchRan) { 1 } else { $exitCode }))
        } catch {
            Write-Warning "Context-menu DLNA quit cleanup failed: $_"
        }
    }
    if (-not $DryRun -and -not $NoPause -and -not $cancelled -and -not ($batchRan -and $exitCode -eq 0)) {
        Write-Host 'Closing in 8 seconds...'
        Start-Sleep -Seconds 8
    }
}
exit $exitCode
