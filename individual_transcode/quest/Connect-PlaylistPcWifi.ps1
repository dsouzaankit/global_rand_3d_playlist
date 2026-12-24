<#
.SYNOPSIS
  Workflow start: put this PC's Wi-Fi on a whitelisted router AP (quest_tools' wifiWhitelist: "5pmY",
  "3pKe"; less wifiIgnore, e.g. "ATT-WIFI-3pKe_2.4GHz").

  An entry matches a saved profile name / SSID that contains it (case ignored). Earlier entries are
  preferred, and within one entry the 5 GHz profile comes first.

.DESCRIPTION
  Run by ..\Start-PlaylistQuestSession.ps1 in the workflow window, before the Quest session starts,
  so the session's network checks (the iPhone hotspot step) see the Wi-Fi the PC ends up on.

   1. Already connected to a whitelisted AP: nothing to do.
   2. Scan (wlanapi WlanScan, through ios_3d_loop_segments' lib\Get-LoopSegmentsWifi.ps1), up to
      -ScanTries times a few seconds apart, until a saved matching profile is in range (5 GHz first).
   3. netsh wlan connect, rescanning when netsh refuses (not in the scan cache), and wait up to
      pcWifiConnectWaitSec for a usable IPv4 on the Wi-Fi adapter.
   4. Not joined (none in range, no saved profile, or no IPv4 in time): the PC's Wi-Fi moves onto the
      iPhone hotspot (pcWifiLeaveOther, default true): an unknown router may block mDNS / client-to-
      client traffic, so the Quest uses the iPhone hotspot instead (the session's hotspot step runs
      next). The PC joins the hotspot's Wi-Fi (its saved profile: named like the iPhone, else containing
      pcWifiIphoneHotspot, 'iPhone'), not the USB tether. Ethernet is not touched.
      pcWifiLeaveOther=false: back to / stay on the Wi-Fi the PC was on, as before.
      Hotspot already in range: joined here. Else, when the iPhone answers over USB (pymobiledevice3
      usbmux list, or this PC already has a 172.20.10.x address), not here: the session's hotspot step
      turns Hotspot on and joins its Wi-Fi once it is in range, so a carrier that blocks Personal
      Hotspot leaves the PC on the Wi-Fi it is on. Otherwise (no iPhone, locked, untrusted, stuck USB
      service) the window waits: Enter disconnects now; unlocking / plugging in the iPhone (rechecked
      every few seconds) hands over to the hotspot step, and the hotspot coming into range (Hotspot
      turned on by hand) is joined. No keyboard: stays on it.

  Never fails the workflow (always exit 0). Only switches between saved profiles: no passwords.
  Settings (playlist-quest.json): pcWifiJoin (false = off, the default: the Wi-Fi is left alone), pcWifiConnectWaitSec (25),
  pcWifiLeaveOther (true), pcWifiIphoneHotspot ('iPhone'). -DryRun: scans and logs the decision, connects / disconnects nothing.
  Log: %TEMP%\loopsegments-quest-lantab.log ("Playlist Wi-Fi:" lines).
#>
[CmdletBinding()]
param(
    [int] $ScanTries = 3,
    [switch] $DryRun
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'PlaylistLocalQuestCommon.ps1')

function Write-PcWifi([string] $Message) { Write-QuestLog "Playlist Wi-Fi: $Message" }

# No whitelisted AP joined: onto the iPhone hotspot's Wi-Fi when it is in range, else leave any other
# Wi-Fi once the iPhone can bring the hotspot up (pcWifiLeaveOther); pcWifiLeaveOther=false: stay on / back to $Before.
function Exit-NotJoined([string] $Why, [string] $Before) {
    $dry = if ($DryRun) { ' (dry run: nothing changed)' } else { '' }
    if ($Before -and $cfg.pcWifiLeaveOther -eq $false) {
        Write-PcWifi "$Why - staying on '$Before' (pcWifiLeaveOther=false).$dry"
        if (-not $DryRun -and (Get-LoopSegmentsWifiState).Current -ne $Before) { [void](Invoke-LoopSegmentsNetsh wlan connect "name=$Before") }
        exit 0
    }
    # The hotspot's Wi-Fi already in range (Hotspot on): join it now.
    if ($DryRun) {
        Write-PcWifi "dry run: would join the iPhone hotspot's Wi-Fi if in range (profiles: $((@(Get-PlaylistIphoneWifiProfiles -Profiles (Get-LoopSegmentsWifiState).Profiles)) -join ', '))."
    } else {
        $j = Connect-PlaylistPcWifiToIphone
        if ($j) {
            $was = if ($Before -and $Before -ne $j) { " (was '$Before')" } else { '' }
            Write-PcWifi "$Why - PC on the iPhone hotspot '$j' ($((@(Get-PlaylistPcWifiAddresses)) -join ', '))$was."
            exit 0
        }
    }
    if (-not $Before) { Write-PcWifi "$Why - Wi-Fi not connected; left so (the session's hotspot step joins the iPhone hotspot once it is on).$dry"; exit 0 }
    # Leaving the Wi-Fi is only safe when the iPhone can bring the hotspot up: else ask first.
    $phone = @(Get-PlaylistIphoneHotspotAddresses)
    if (-not $phone.Count) { $phone = @(Get-PlaylistIphoneUsbmuxDevices) }
    if (-not $phone.Count) {
        Write-PcWifi "$Why, and no iPhone answers over USB (not plugged in, locked, untrusted or USB service stuck) - waiting for Enter before disconnecting from '$Before'.$dry"
        if ($DryRun) { exit 0 }
        $noKeys = $true
        try { $noKeys = [Console]::IsInputRedirected } catch {}
        if ($noKeys) { Write-PcWifi "no keyboard in this window - staying on '$Before'."; exit 0 }
        try { while ([Console]::KeyAvailable) { [void][Console]::ReadKey($true) } } catch {}
        Write-Host ''
        Write-Host "No whitelisted Wi-Fi ($($allow -join ', ')) joined and no iPhone answers over USB: leaving '$Before' would leave this PC and the Quest with no shared network." -ForegroundColor Yellow
        Write-Host "Unlock / plug in the iPhone (tap Trust if it asks) or turn its Hotspot on to carry on by itself, or press Enter to disconnect from '$Before' anyway." -ForegroundColor Yellow
        $next = (Get-Date).AddSeconds(5)
        $nextWifi = (Get-Date).AddSeconds(15)
        while ($true) {
            $enter = $false
            try {
                while ([Console]::KeyAvailable) { if ([Console]::ReadKey($true).Key -eq [ConsoleKey]::Enter) { $enter = $true } }
            } catch {}
            if ($enter) { Write-PcWifi "Enter pressed - disconnecting from '$Before'."; break }
            if ((Get-Date) -ge $next) {
                $phone = @(Get-PlaylistIphoneUsbmuxDevices)
                if ($phone.Count) {
                    Write-PcWifi "iPhone now answers over USB ($($phone -join ', ')) - staying on '$Before' until the hotspot step has the iPhone hotspot's Wi-Fi in range."
                    exit 0
                }
                $next = (Get-Date).AddSeconds(5)
            }
            if ((Get-Date) -ge $nextWifi) {
                $j = Connect-PlaylistPcWifiToIphone
                if ($j) { Write-PcWifi "iPhone hotspot in range - PC on '$j' ($((@(Get-PlaylistPcWifiAddresses)) -join ', '); was '$Before')."; exit 0 }
                $nextWifi = (Get-Date).AddSeconds(15)
            }
            Start-Sleep -Milliseconds 200
        }
    } else {
        Write-PcWifi "$Why; iPhone answers ($($phone -join ', ')) - staying on '$Before' until the hotspot step has the iPhone hotspot's Wi-Fi in range (then the PC joins it; a carrier that blocks Hotspot leaves it on '$Before').$dry"
        exit 0
    }
    $out = (Invoke-LoopSegmentsNetsh wlan disconnect) -join ' '
    Start-Sleep -Seconds 6
    $now = (Get-LoopSegmentsWifiState).Current
    if ($now) { Write-PcWifi "Wi-Fi still on '$now' after disconnect ($($out.Trim()))." }
    else { Write-PcWifi 'Wi-Fi disconnected.' }
    exit 0
}

try {
    $cfg = Get-PlaylistQuestSettings
    if ($cfg.pcWifiJoin -eq $false) { Write-PcWifi 'off (pcWifiJoin=false).'; exit 0 }
    $allow = @(Get-QuestWifiWhitelist)
    if (-not $allow.Count) { Write-PcWifi 'wifiWhitelist (quest_tools) is empty - skipped.'; exit 0 }
    $match = $allow -join ' / '
    $waitSec = $script:PlaylistQuestDefaults.pcWifiConnectWaitSec
    try { $waitSec = [Math]::Max(5, [int]$cfg.pcWifiConnectWaitSec) } catch {}

    $lib = Get-PlaylistLoopSegmentsWifiLib
    if (-not $lib) { Write-PcWifi 'ios_3d_loop_segments windows\lib\Get-LoopSegmentsWifi.ps1 not found - skipped.'; exit 0 }
    . $lib

    $wifi = Get-LoopSegmentsWifiState
    if (Test-QuestWifiWhitelisted -Name $wifi.Current -Whitelist $allow) {
        Write-PcWifi "already on '$($wifi.Current)' ($((@(Get-PlaylistPcWifiAddresses)) -join ', '))."
        exit 0
    }
    $saved = @($wifi.Profiles | Where-Object { Test-QuestWifiWhitelisted -Name $_ -Whitelist $allow })
    # 5 GHz first: the 2.4 GHz twin is slower for the Quest's segment streams.
    # Whitelist order first (earlier entry = preferred), then 5 GHz first within one entry.
    $saved = @($saved | Sort-Object -Stable { $n = $_; @(0..($allow.Count - 1) | Where-Object { $n -like "*$($allow[$_])*" })[0] }, { $_ -notmatch '(?i)5\s*g' })
    if (-not $saved.Count) { Exit-NotJoined "no saved Wi-Fi profile on the whitelist ($match)" $wifi.Current }

    # Hunt: the scan cache often misses a 5 GHz AP while connected elsewhere.
    $inRange = @()
    for ($i = 1; $i -le [Math]::Max(1, $ScanTries); $i++) {
        if (Request-LoopSegmentsWifiScan) { Start-Sleep -Seconds 4 }
        $visible = @((Get-LoopSegmentsWifiState).Visible)
        # A profile is in range when its name or its SSID is listed (profile names usually are the SSID).
        $inRange = @($saved | Where-Object { $visible -contains $_ })
        if ($inRange.Count) { break }
    }
    if (-not $inRange.Count) {
        Exit-NotJoined "no whitelisted AP ($match) in range after $ScanTries scan(s) (saved: $($saved -join ', '))" $wifi.Current
    }
    if ($DryRun) { Write-PcWifi "dry run: would connect to '$($inRange[0])' (was '$($wifi.Current)')."; exit 0 }

    $before = $wifi.Current
    foreach ($p in $inRange) {
        Write-PcWifi "connecting to '$p' (was '$before'; up to $waitSec s for an IPv4)..."
        $until = (Get-Date).AddSeconds($waitSec)
        $accepted = $false
        $refusal = ''
        while ((Get-Date) -lt $until) {
            if (-not $accepted) {
                $out = (Invoke-LoopSegmentsNetsh wlan connect "name=$p") -join ' '
                if ($out -match '(?i)completed successfully') { $accepted = $true }
                else {
                    $refusal = $out.Trim()
                    [void](Request-LoopSegmentsWifiScan)
                    Start-Sleep -Seconds 3
                    continue
                }
            }
            Start-Sleep -Seconds 2
            $now = Get-LoopSegmentsWifiState
            $ips = @(Get-PlaylistPcWifiAddresses)
            if ($now.Current -eq $p -and $ips.Count) {
                Write-PcWifi "PC on '$p' ($($ips -join ', '))."
                exit 0
            }
        }
        if ($accepted) { Write-PcWifi "'$p' connected but gave no IPv4 in $waitSec s." }
        elseif ($refusal) { Write-PcWifi "'$p' refused: $refusal" }
    }
    Exit-NotJoined "could not join a whitelisted AP ($match)" $before
} catch {
    Write-PcWifi "skipped ($($_.Exception.Message))."
}
exit 0
