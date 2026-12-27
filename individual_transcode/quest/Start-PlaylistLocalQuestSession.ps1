<#
.SYNOPSIS
  3d_playlist_local workflow start: hold the Quest proximity sensor off and push the Quest control
  page (with this repo's tiles) to the headset's browser.

.DESCRIPTION
  Lives in 3d_playlist_local\individual_transcode\quest; the generic headset helpers it starts are
  in the quest_tools repo (PlaylistLocalQuestCommon.ps1 finds it). Called (hidden, fire and forget)
  by 3d_playlist_local\individual_transcode\Start-PlaylistQuestSession.ps1 from
  run_batch_vr_hybrid.ps1, run_batch_fisheye_v360.ps1 and Run-TranscodeOrchestrator.ps1. It
  starts these in the background and exits:

    1. the shared Quest control page (quest_tools QuestControlHost.ps1) on this PC's LAN address,
       with this repo's tiles (PlaylistControlTiles.ps1: Space, End session, segment bitrate) for
       as long as -WorkflowPid runs; a host that already runs (e.g. for the Loop Segments companion)
       just gets the tiles added;
    2. keep-awake (quest_tools Invoke-QuestHeadset.ps1 -KeepAwakeSession -ParentPid <workflow>):
       finds the headset on adb and holds the proximity sensor off (prox_close) once it is awake,
       re-applied every ~20 s;
    3. Invoke-QuestHeadset.ps1 -OpenControlPage: waits for an awake headset (every 5 s, until the
       workflow ends; openWaitMinutes > 0 caps it) and opens the control page in its own signed-in
       Quest Browser tab, where it also measures PC -> Quest (the segment bitrate);
    3b. the Loop Segments phone LAN page (pcloud_web_companion\lan_config.json, else phoneLanHost),
       whatever drive the workflow runs from: once the control page open has finished, if the phone
       answers (checked for up to companionLanPageProbeSec), opened like the companion's Open on
       Quest (Watch-LoopSegmentsQuestLanTab.ps1 -Once -ResetPhoneWifi: a failed open resets the phone's
       Wi-Fi and tries once more); companionLanPage=false turns it off;
    4. the XR player page, unless player / $env:PLAYLIST_QUEST_PLAYER = none
       (Get-PlaylistQuestPlayer): Start-PlaylistLocalQuestXr.ps1 (this folder) serves it (..\xr, the
       DLNA segments with fisheye / VR180 / flat projection and chroma key over passthrough) from this
       PC and, once the control page open has finished and the headset is awake, opens it in Quest
       Browser in front of the control page;
    5. the natural-end cleanup: once no registered workflow runs any more (and no Loop Segments
       companion, whose own quit does it), Invoke-QuestHeadset.ps1 -Cleanup (tabs, history, sensor
       on, Wi-Fi off).

  Also, only when this PC is on an iPhone Personal Hotspot (172.20.10.x) or an iPhone is on USB, and
  the PC's Wi-Fi is not on a whitelisted AP (quest_tools' wifiWhitelist: 5pmY, 3pKe): the "Hotspot Screen On" shortcut
  (ios_3d_loop_segments usb\Open-IphoneHotspotScreen.ps1, over USB; Hotspot on, then its screen), so
  the Quest can find the hotspot; once the Quest shows on adb over it (or this PC's Wi-Fi joins it), the phone goes to the Home Screen (only with hotspotScreen=true; default off).

  Nothing opens on the PC; the workflow window prints a sign-in link to the page instead.

  The workflow PID goes into %TEMP%\loopsegments-playlist-session.json, so the control page's
  End session button (Invoke-PlaylistLocalQuestShutdown.ps1) knows which PowerShell window to stop.

  session=false in playlist-quest.json (or the older questPlaylistSession=false) turns it off.
  Log: %TEMP%\loopsegments-quest-lantab.log ("Playlist session:" lines).
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [int] $WorkflowPid,
    [string] $WorkflowName = '',
    # Workflow deadline (ISO 'o' UTC, empty = none): stored with the session for the XR page's countdown.
    [string] $DeadlineUtc = '',
    # Session already open for this PID: store the new -DeadlineUtc and exit.
    [switch] $UpdateDeadline,
    # Internal: wait until no registered workflow runs any more, then run the Quest cleanup (tabs,
    # history, sensor on, Wi-Fi off per wifiOffOnExit). The End session button stops this
    # helper and does that itself.
    [switch] $CleanupWhenGone,
    # Internal: run ios_3d_loop_segments' usb\Open-IphoneHotspotScreen.ps1 and log how it ended.
    [switch] $HotspotScreen,
    # Internal: once the control page open (-ControlPageStatusFile) has finished, open the phone LAN
    # page (-LanUrl) through Loop Segments' Watch-LoopSegmentsQuestLanTab.ps1 and write the result
    # word (opened / failed / unreachable / cancelled) to -StatusFile for the XR step.
    [switch] $CompanionLanPage,
    [string] $LanUrl = '',
    [string] $ControlPageStatusFile = '',
    [string] $StatusFile = ''
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'PlaylistLocalQuestCommon.ps1')

if ($UpdateDeadline) {
    Register-PlaylistQuestSession -WorkflowPid $WorkflowPid -WorkflowName $WorkflowName -DeadlineUtc $DeadlineUtc -KeepRegisteredUtc
    Write-QuestLog "Playlist session: $WorkflowName batch continues in the same window (PID $WorkflowPid) - session kept, deadline updated."
    exit 0
}

if ($CleanupWhenGone) {
    # One helper for all workflows: done when none of them runs any more.
    while ((Get-Process -Id $WorkflowPid -ErrorAction SilentlyContinue) -or @(Get-PlaylistQuestSessions).Count) { Start-Sleep -Seconds 3 }
    # A phone LAN page open still pending (its helper notices the workflow is gone only on its next
    # 3 s poll) could reopen the page after the cleanup below.
    $lanStopped = Stop-PlaylistCompanionLanOpen -WorkflowPids @($WorkflowPid) -Orphaned
    if ($lanStopped) { Write-QuestLog "Playlist session: stopped a pending phone LAN page open ($lanStopped process(es))." }
    # RGB webcam / PC awake: drop the ended workflows' holds. Before the companion check: a running
    # companion keeps its own.
    Invoke-PlaylistPcHoldsRelease -LogPrefix 'Playlist session:'
    Update-PlaylistPhoneHotspotHold -LogPrefix 'Playlist session:'
    # A running companion does the same Quest cleanup at its own quit (and still uses the headset).
    if (@(Get-PlaylistQuestCompanionProcesses).Count) {
        Write-QuestLog 'Playlist session: workflow gone - Quest cleanup left to the running companion.'
        exit 0
    }
    Write-QuestLog 'Playlist session: workflow gone - Quest cleanup (tabs, history, sensor on, Wi-Fi off).'
    $p = Start-QuestHiddenProcess -Pwsh (Get-QuestPwshExe) -Script $script:PlaylistQuestHeadset -Arguments (Get-PlaylistQuestCleanupArgs)
    if (-not $p.WaitForExit(180000)) { try { $p.Kill($true) } catch {} }
    $res = if (-not $p.HasExited) { 'timed out' } else { @{ 0 = 'done'; 1 = 'headset not on adb - the after-quit helper does it when it is back'; 3 = 'incomplete'; 4 = 'history delete postponed until the headset is worn' }[$p.ExitCode] }
    Write-QuestLog "Playlist session: Quest cleanup after the workflow - $res."
    exit 0
}

if ($HotspotScreen) {
    $ps1 = Get-PlaylistHotspotScreenScript
    $cfgHs = Get-PlaylistQuestSettings
    $wait = $script:PlaylistQuestDefaults.hotspotScreenQuestWaitSec
    try { $wait = [Math]::Max(0, [int]$cfgHs.hotspotScreenQuestWaitSec) } catch {}
    Write-QuestLog "Playlist session: hotspot screen - running $ps1 (Quest wait $wait s)."
    $p = Start-QuestHiddenProcess -Pwsh (Get-QuestPwshExe) -Script $ps1 -Arguments @('-NoWaitEnter', '-QuestWaitSec', "$wait")
    # Postponed from the Wi-Fi step (Connect-PlaylistPcWifi.ps1): move this PC's Wi-Fi onto the iPhone
    # hotspot (its saved profile; Connect-PlaylistPcWifiToIphone) once that SSID is in range. That proves
    # Personal Hotspot really is on, which the shortcut cannot (a carrier may block it): until then the PC
    # keeps the Wi-Fi it is on. Not on a whitelisted AP (step 1e skips this mode there).
    $joinWifi = $false
    $phoneWifi = ''
    $before = ''
    $iphoneNames = @()
    if ($cfgHs.pcWifiJoin -ne $false -and $cfgHs.pcWifiLeaveOther -ne $false) {
        $lib = Get-PlaylistLoopSegmentsWifiLib
        if (-not $lib) {
            Write-QuestLog 'Playlist session: ios_3d_loop_segments windows\lib\Get-LoopSegmentsWifi.ps1 not found - the PC Wi-Fi stays as it is.'
        } else {
            . $lib
            $iphoneNames = @(Get-PlaylistIphoneUsbmuxDevices)
            $w = Get-LoopSegmentsWifiState
            $before = [string]$w.Current
            if (@(Get-PlaylistIphoneWifiProfiles -Profiles $w.Profiles -DeviceNames $iphoneNames).Count) { $joinWifi = $true }
            else {
                $who = if ($iphoneNames.Count) { $iphoneNames -join ', ' } else { "name containing '$($cfgHs.pcWifiIphoneHotspot)'" }
                Write-QuestLog "Playlist session: no saved Wi-Fi profile for the iPhone hotspot ($who) - join it once by hand so the PC can switch to it; the PC Wi-Fi stays as it is."
            }
        }
    }
    $nextJoin = Get-Date
    $checkWifi = {
        if (-not $joinWifi -or $script:phoneWifi -or (Get-Date) -lt $script:nextJoin) { return }
        $script:nextJoin = (Get-Date).AddSeconds(6)
        $j = Connect-PlaylistPcWifiToIphone -DeviceNames $iphoneNames
        if (-not $j) { return }
        $script:phoneWifi = $j
        if ($j -eq $before) { return }
        $was = if ($before) { "was '$before'" } else { 'was not connected' }
        Write-QuestLog "Playlist session: PC Wi-Fi on the iPhone hotspot '$j' ($((@(Get-PlaylistPcWifiAddresses)) -join ', '); $was)."
    }
    # The script sends the phone Home as soon as the Quest shows on adb over the hotspot, or this PC's Wi-Fi joins it. Stopped when
    # the workflow ends first, or past shortcut step (60 s) + Quest wait + Home / old-build relaunch (180 s).
    $until = (Get-Date).AddSeconds($wait + 300)
    $gone = $false
    while (-not $p.WaitForExit(3000)) {
        . $checkWifi
        if (-not (Get-Process -Id $WorkflowPid -ErrorAction SilentlyContinue)) { $gone = $true }
        if ($gone -or (Get-Date) -gt $until) { try { $p.Kill($true) } catch {}; break }
    }
    $res = if ($gone) { 'stopped: the workflow ended before the Quest joined' } elseif (-not $p.HasExited) { 'timed out' } else {
        @{ 0 = 'Quest on the hotspot (or the screen opened)'; 1 = 'shortcut could not be run (phone locked? stuck USB?)'; 2 = 'no iPhone on USB'
           3 = 'screen opened, Quest not seen on adb over the hotspot'; 4 = 'skipped: old Loop Segments build with an export running'
           5 = 'Quest stayed on another Wi-Fi - pick the iPhone in its Wi-Fi list' }[$p.ExitCode] }
    if (-not $res) { $res = "exit $($p.ExitCode)" }
    if (-not $gone) {
        # The shortcut may have just ended with the hotspot coming up: one last try (Home is ~10 s).
        for ($i = 0; $i -lt 2 -and $joinWifi -and -not $phoneWifi; $i++) { $nextJoin = Get-Date; . $checkWifi }
    }
    if ($joinWifi -and -not $phoneWifi) {
        $stay = if ($before) { "staying on Wi-Fi '$before'" } else { 'Wi-Fi left disconnected' }
        $res += " - the iPhone hotspot's Wi-Fi never came into range (Hotspot blocked by the carrier, or off): $stay"
    }
    # 'No iPhone on USB' while Windows still lists the iPhone: Apple's USB service (usbmux) cannot reach
    # it. Seen: a locked phone (iOS blocks USB data until it is unlocked). The script's own hint went to
    # its hidden window, so say it here.
    if ($p.HasExited -and $p.ExitCode -eq 2 -and @(Get-PlaylistIphoneUsbDevices).Count) {
        $res += " - but Windows still lists the iPhone: unlock it (tap Trust, with the passcode, if it asks), then 'py -3.12 -m pymobiledevice3 usbmux list' should list it; still empty = restart 'Apple Mobile Device Service' (admin) and replug"
    }
    Write-QuestLog "Playlist session: hotspot screen - $res."
    exit 0
}

if ($CompanionLanPage) {
    $done = @('opened', 'failed', 'unreachable', 'cancelled')
    $setStatus = { param($v) if ($StatusFile) { try { Set-Content -LiteralPath $StatusFile -Value $v -Encoding ascii } catch {} } }
    # Waits for the control page open first: the two must not drive Quest Browser at the same time,
    # and the control page open is what waits for the headset to wake (until the workflow ends).
    while ($ControlPageStatusFile) {
        if (-not (Get-Process -Id $WorkflowPid -ErrorAction SilentlyContinue)) {
            Write-QuestLog 'Playlist session: phone LAN page - workflow gone before the control page opened; not opened.'
            & $setStatus 'cancelled'; exit 0
        }
        $s = ''
        try { $s = (Get-Content -LiteralPath $ControlPageStatusFile -Raw -ErrorAction Stop).Trim() } catch {}
        if ($s -in $done) { break }
        Start-Sleep -Seconds 3
    }
    $watch = Get-PlaylistCompanionQuestWatchScript
    $cfgLan = Get-PlaylistQuestSettings
    $wait = $script:PlaylistQuestDefaults.companionLanPageWaitMinutes
    try { $wait = [Math]::Max(1, [int]$cfgLan.companionLanPageWaitMinutes) } catch {}
    # Detect: is the Loop Segments LAN page up (app in front or within its Keep Alive, phone on this
    # network)? Checked now, after the control page open, when the PC's Wi-Fi / hotspot steps are done.
    $probeSec = $script:PlaylistQuestDefaults.companionLanPageProbeSec
    try { $probeSec = [Math]::Max(0, [int]$cfgLan.companionLanPageProbeSec) } catch {}
    $until = (Get-Date).AddSeconds($probeSec)
    while (-not (Test-PlaylistPhoneLanPage -Url $LanUrl)) {
        if (-not (Get-Process -Id $WorkflowPid -ErrorAction SilentlyContinue)) {
            Write-QuestLog 'Playlist session: phone LAN page - workflow ended first.'
            & $setStatus 'cancelled'; exit 0
        }
        if ((Get-Date) -ge $until) {
            if (Test-PlaylistPhoneNetworkFault -Url $LanUrl) {
                Write-QuestLog "Playlist session: phone LAN page - $LanUrl gives this PC no answer within $probeSec s, on the same network and with the companion running - trying it on the headset anyway (resets the phone's Wi-Fi if that fails too)."
                break
            }
            Write-QuestLog "Playlist session: phone LAN page - $LanUrl not answering within $probeSec s (Loop Segments not running / off this network) - not opened."
            & $setStatus 'failed'; exit 0
        }
        Start-Sleep -Seconds 5
    }
    $lanStatus = Join-Path $env:TEMP 'loopsegments-playlist-lanpage-open-status.txt'
    Remove-Item -LiteralPath $lanStatus -Force -ErrorAction SilentlyContinue
    Write-QuestLog "Playlist session: phone LAN page - opening $LanUrl on the headset (waits up to $wait min)."
    # Watch-LoopSegmentsQuestLanTab.ps1 -Once = the companion's Open on Quest: the control page tab
    # first, then the phone page signed in, then the control page in front again; flag fix and Keep
    # Alive +60 min as there.
    # No -HotspotScreenFirst: turning the hotspot on is left to the session's own hotspot step (off by default).
    # -ResetPhoneWifi: as the button, when the open fails and the Quest gets no answer from the phone, the
    # phone switches its Wi-Fi off and on and the page is opened once more (questPhoneWifiReset=false: off).
    $p = Start-QuestHiddenProcess -Pwsh (Get-QuestPwshExe) -Script $watch -Arguments @('-Url', $LanUrl, '-Once', '-ResetPhoneWifi',
        '-WaitMinutes', "$wait", '-StatusFile', $lanStatus, '-ParentPid', "$WorkflowPid")
    $gone = $false
    while (-not $p.WaitForExit(3000)) {
        # Kill(), not the process tree: a reset's Bluetooth off / on runs in a child, which has to finish
        # (else this PC's Bluetooth stays off).
        if (-not (Get-Process -Id $WorkflowPid -ErrorAction SilentlyContinue)) { $gone = $true; try { $p.Kill() } catch {}; break }
    }
    $code = if ($p.HasExited) { $p.ExitCode } else { -1 }
    $word = if ($gone) { 'cancelled' } else { @{ 0 = 'opened'; 1 = 'unreachable' }[$code] }
    if (-not $word) { $word = 'failed' }
    & $setStatus $word
    $res = @{ opened = 'opened'; unreachable = 'headset not awake / not on adb or Wi-Fi in time'; cancelled = 'workflow ended first' }[$word]
    if (-not $res) { $res = "failed (exit $code; see the Loop Segments lines above)" }
    Write-QuestLog "Playlist session: phone LAN page - $res."
    exit 0
}

$cfg = Get-PlaylistQuestSettings
if ($cfg.session -eq $false) {
    Write-QuestLog 'Playlist session: off (session=false).'
    exit 0
}
if (-not (Get-Process -Id $WorkflowPid -ErrorAction SilentlyContinue)) {
    Write-QuestLog "Playlist session: workflow PID $WorkflowPid is not running - nothing started."
    exit 2
}

Register-PlaylistQuestSession -WorkflowPid $WorkflowPid -WorkflowName $WorkflowName -DeadlineUtc $DeadlineUtc
# The last End session's progress belongs to an earlier workflow (unless one is still running).
try {
    $prev = Get-Content -LiteralPath $script:PlaylistShutdownPath -Raw -ErrorAction Stop | ConvertFrom-Json
    if (-not ($prev.state -eq 'running' -and (Get-Process -Id ([int]$prev.pid) -ErrorAction SilentlyContinue))) { Remove-Item -LiteralPath $script:PlaylistShutdownPath -Force }
} catch {}
Write-QuestLog "Playlist session: $WorkflowName workflow started (PID $WorkflowPid) - sensor off + control page to the headset."
# historyOrigins: into the shared origin list, so every cleanup (also the Loop Segments companion's
# quit) closes their tabs and deletes their history.
foreach ($o in @(Get-PlaylistQuestExtraOrigins)) { Register-QuestBrowserOrigin -Origin $o -Owner '3d_playlist_local-history' }

# 0. A previous quit's after-quit history helper (quest_tools' Invoke-QuestHistoryRetry.ps1) still
#    waiting for the headset would run that old quit's cleanup once the headset is worn - mid-run:
#    close this session's control page tab and Quest Browser, switch Wi-Fi off. Stop it first; this
#    session's quit deletes the same entries.
$stopped = Stop-QuestHistoryRetry
if ($stopped.Stopped -or $stopped.Pending) {
    # The Wi-Fi AP bounce that helper was holding: this session's quit probes again.
    Remove-Item -LiteralPath (Join-Path $env:TEMP 'loopsegments-wifi-bounce-pending.json') -Force -ErrorAction SilentlyContinue
    Write-QuestLog "Playlist session: stopped the last quit's history helper ($($stopped.Stopped) process(es)); this session's quit deletes those entries."
}

$pwsh = Get-QuestPwshExe
$controlOn = ($cfg.controlPage -ne $false)

# 1. This repo's tiles on the shared control page (the host starts with the first registration).
if ($controlOn) {
    $h = Register-QuestControlTiles -Owner $script:PlaylistControlOwner -OwnerPid $WorkflowPid -Module $script:PlaylistControlTiles
    if ($h.Pid) {
        $how = if ($h.Started) { 'host started' } else { 'added to the running host' }
        Write-QuestLog "Playlist session: control page tiles registered ($how, port $($h.Port), PID $($h.Pid); they go when the workflow exits)."
    } else {
        Write-QuestLog 'Playlist session: control page host did not start - the page is not served (see %TEMP%\quest-control-host.log).'
    }
} else {
    Write-QuestLog 'Playlist session: control page off (controlPage=false) - not served, not opened.'
}

# 1c. Cleanup when the workflow ends by itself: Quest tabs + history, sensor, Wi-Fi.
if (-not @(Get-PlaylistQuestCleanupHelpers).Count) {
    [void](Start-QuestHiddenProcess -Pwsh $pwsh -Script $PSCommandPath -Arguments @('-WorkflowPid', "$WorkflowPid", '-CleanupWhenGone'))
}

# 1d. Lock this PC when the XR page enters VR / AR (Enter VR / Enter AR), while the workflow runs.
#     quest_tools' Watch-QuestXrLock.ps1, one watcher shared with the Loop Segments companion: a running
#     one adds this PID to its parents and this start exits. On / off: quest_tools' lockPcOnXrEnter.
$p = Start-QuestHiddenProcess -Pwsh $pwsh -Script (Join-Path $script:QuestToolsRepo 'Watch-QuestXrLock.ps1') -Arguments @('-ParentPid', "$WorkflowPid")
Write-QuestLog "Playlist session: XR-lock watcher started (PID $($p.Id)): the PC locks when the XR page enters VR / AR."

# 1e. PC on the iPhone's Personal Hotspot (172.20.10.x), or an iPhone on USB with Hotspot still off:
#     run the "Hotspot Screen On" shortcut (ios_3d_loop_segments usb\Open-IphoneHotspotScreen.ps1, over
#     USB; it turns Hotspot on, then opens its Settings screen; nothing when the Quest is already on adb
#     over the hotspot), wait for the Quest, then Home. The screen is needed because, with no Wi-Fi
#     client joined, iOS stops advertising the hotspot's Wi-Fi name soon after Hotspot turns on.
#     Meanwhile this PC's Wi-Fi joins the hotspot (its saved profile) once its name is in range, not the
#     USB tether (pcWifiLeaveOther=false: the PC Wi-Fi stays as it is).
#     Skipped while this PC's Wi-Fi is connected to an AP on quest_tools' wifiWhitelist ("5pmY", "3pKe"; joined by the
#     Wi-Fi step before this): the Quest stays on that AP and reaches this PC there (internet may still go over the
#     tether; routing is left to Windows). Any other Wi-Fi / Ethernet does not count.
#     Off unless hotspotScreen=true in playlist-quest.json.
if ($cfg.hotspotScreen -ne $false) {
    $why = ''
    $hs = @(Get-PlaylistIphoneHotspotAddresses)
    if ($hs.Count) { $why = "PC on the iPhone hotspot ($($hs -join ', '))" }
    else {
        $usb = @(Get-PlaylistIphoneUsbDevices)
        if ($usb.Count) { $why = "iPhone on USB ($($usb[0])), Hotspot off" }
    }
    # @() around the whole if: an if expression unrolls an empty array to $null, and $null.Count
    # throws under StrictMode (seen: the session starter died here, iPhone on USB, PC on another Wi-Fi).
    $ap = @(if ($why) { Get-PlaylistPcWifiConnectedMatch })
    if (-not $why) {
        # Neither: nothing to do.
    } elseif ($ap.Count) {
        Write-QuestLog "Playlist session: $why, and on Wi-Fi $($ap -join ', ') - no hotspot screen; the Quest reaches this PC on that AP."
    } else {
        $ps1 = Get-PlaylistHotspotScreenScript
        $running = @(Get-PlaylistShellProcesses -Like '*Open-IphoneHotspotScreen.ps1*')
        if (-not $ps1) {
            Write-QuestLog "Playlist session: $why, but ios_3d_loop_segments usb\Open-IphoneHotspotScreen.ps1 not found - hotspot screen skipped."
        } elseif ($running.Count) {
            Write-QuestLog 'Playlist session: hotspot screen already running - not started again.'
        } else {
            $p = Start-QuestHiddenProcess -Pwsh $pwsh -Script $PSCommandPath -Arguments @('-WorkflowPid', "$WorkflowPid", '-HotspotScreen')
            Write-QuestLog "Playlist session: $why - Hotspot Screen On shortcut (PID $($p.Id); keep the phone unlocked)."
        }
    }
}

# 2. Keep-awake: sensor off while the workflow runs (once per workflow PID).
$have = @(Get-PlaylistQuestHelperProcesses -Pattern '*-KeepAwakeSession*' | Where-Object { ([string]$_.CommandLine) -match "-ParentPid\s+$WorkflowPid\b" })
if ($have.Count) {
    Write-QuestLog "Playlist session: keep-awake already running for PID $WorkflowPid."
} else {
    $p = Start-QuestHiddenProcess -Pwsh $pwsh -Script $script:PlaylistQuestHeadset -Arguments @('-KeepAwakeSession', '-ParentPid', "$WorkflowPid")
    Write-QuestLog "Playlist session: keep-awake started (PID $($p.Id)): proximity sensor held off while the workflow runs."
}

# 3. Push the control page to the headset browser (waits for an awake headset). Its -StatusFile
#    tells step 4 when the browser is done coming to the front.
$controlStatus = ''
if ($controlOn) {
    @(Get-PlaylistQuestHelperProcesses -Pattern '*-OpenControlPage*') | ForEach-Object { try { Stop-Process -Id $_.ProcessId -Force } catch {} }
    $controlStatus = Join-Path $env:TEMP 'loopsegments-playlist-controlpage-status.txt'
    Remove-Item -LiteralPath $controlStatus -Force -ErrorAction SilentlyContinue
    # 0 = until the workflow ends (the helper gets -ParentPid): the headset's Wi-Fi is usually off at a
    # workflow start, so it can take a while before it is on adb.
    $wait = 0
    try { $wait = [int]$cfg.openWaitMinutes } catch {}
    $args3 = @('-OpenControlPage', '-WaitMinutes', "$wait", '-ParentPid', "$WorkflowPid", '-StatusFile', $controlStatus)
    $p = Start-QuestHiddenProcess -Pwsh $pwsh -Script $script:PlaylistQuestHeadset -Arguments $args3
    Write-QuestLog ("Playlist session: opening the control page on the headset (PID {0}, waits {1} for it to be awake)." -f $p.Id, $(if ($wait -gt 0) { "up to $wait min" } else { 'until the workflow ends' }))
}

# 3b. The Loop Segments phone LAN page, whatever drive this copy runs from: queued when a phone address
#     is known (the companion's lan_config.json, else phoneLanHost); the helper checks that the phone
#     answers once the control page open has finished, then opens it like the companion's Open on
#     Quest, before the XR page (which waits for this one instead). companionLanPage=false turns it off.
$xrWaitStatus = $controlStatus
$lanUrl = Get-PlaylistCompanionLanUrl
$watch = Get-PlaylistCompanionQuestWatchScript
if ($cfg.companionLanPage -eq $false) {
    Write-QuestLog 'Playlist session: phone LAN page off (companionLanPage=false).'
} elseif (-not $lanUrl) {
    Write-QuestLog 'Playlist session: no Loop Segments phone address (pcloud_web_companion\lan_config.json / phoneLanHost) - phone LAN page not opened.'
} elseif (-not $watch) {
    Write-QuestLog 'Playlist session: ios_3d_loop_segments quest\Watch-LoopSegmentsQuestLanTab.ps1 not found - phone LAN page not opened.'
} else {
    $lanDone = Join-Path $env:TEMP 'loopsegments-playlist-lanpage-status.txt'
    Remove-Item -LiteralPath $lanDone -Force -ErrorAction SilentlyContinue
    $argsLan = @('-WorkflowPid', "$WorkflowPid", '-CompanionLanPage', '-LanUrl', $lanUrl, '-StatusFile', $lanDone)
    if ($controlStatus) { $argsLan += @('-ControlPageStatusFile', $controlStatus) }
    $p = Start-QuestHiddenProcess -Pwsh $pwsh -Script $PSCommandPath -Arguments $argsLan
    $xrWaitStatus = $lanDone
    Write-QuestLog "Playlist session: phone LAN page $lanUrl queued (PID $($p.Id)): opened if the phone answers, after the control page, before the XR page."
}

# 4. The XR page once the headset is awake (after the control page open), unless the player is 'none'.
$player = Get-PlaylistQuestPlayer
if ($player -eq 'xr') {
    $xrScript = Join-Path $PSScriptRoot 'Start-PlaylistLocalQuestXr.ps1'
    $haveXr = @(Get-PlaylistShellProcesses -Like '*Start-PlaylistLocalQuestXr.ps1*' |
        Where-Object { ([string]$_.CommandLine) -match "-WorkflowPid\s+$WorkflowPid\b" })
    if ($haveXr.Count) {
        Write-QuestLog "Playlist session: XR page already queued for PID $WorkflowPid."
    } else {
        $argsXr = @('-WorkflowPid', "$WorkflowPid", '-WorkflowName', $WorkflowName)
        if ($xrWaitStatus) { $argsXr += @('-ControlPageStatusFile', $xrWaitStatus) }
        $p = Start-QuestHiddenProcess -Pwsh $pwsh -Script $xrScript -Arguments $argsXr
        Write-QuestLog "Playlist session: XR page queued (PID $($p.Id)): served from this PC, opened in Quest Browser once the headset is awake."
    }
} else {
    Write-QuestLog 'Playlist session: no player opened (player=none).'
}
exit 0
