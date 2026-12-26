# Shared by this folder's Quest session scripts: Start-PlaylistLocalQuestSession.ps1 (workflow start),
# Invoke-PlaylistLocalQuestShutdown.ps1 (the control page's End session), Start-PlaylistLocalQuestXr.ps1,
# Close-PlaylistLocalQuestXrTabs.ps1. Everything playlist-specific lives here, in 3d_playlist_local;
# the generic headset layer (adb, sensor, keep-awake, Wi-Fi, Quest Browser, the shared control page
# host, the session cleanup) is the quest_tools repo: $env:QUEST_TOOLS_REPO, else
# <ALL_SCRIPTS_ROOT>\quest_tools, else a quest_tools folder next to this repo, else
# <scripts root>\quest_tools (Resolve-AllScriptsRoot.ps1, any drive).
# Dot-sourcing this loads it (Find-QuestAdbExe, Invoke-Adb, Write-QuestLog, Register-QuestControlTiles, ...).
#
# Settings: playlist-quest.json next to this file (per PC, git-ignored; playlist-quest.example.json
# lists the keys). A key missing there falls back to the older questPlaylist* / questControlPage keys
# in ios_3d_loop_segments\windows\loop-segments-windows.json, then to the default.

function Find-PlaylistQuestToolsRepo {
    $candidates = [System.Collections.Generic.List[string]]::new()
    if ($env:QUEST_TOOLS_REPO) { $candidates.Add($env:QUEST_TOOLS_REPO) }
    if ($env:ALL_SCRIPTS_ROOT) { $candidates.Add((Join-Path $env:ALL_SCRIPTS_ROOT 'quest_tools')) }
    $d = $PSScriptRoot
    while ($d) { $candidates.Add((Join-Path $d 'quest_tools')); $d = Split-Path -Parent $d }
    . (Join-Path (Split-Path -Parent $PSScriptRoot) 'Resolve-AllScriptsRoot.ps1')
    $root = Resolve-AllScriptsRoot -StartPath $PSScriptRoot -NoRegister
    if ($root) { $candidates.Add((Join-Path $root 'quest_tools')) }
    foreach ($c in $candidates) {
        if ($c -and (Test-Path -LiteralPath (Join-Path $c 'QuestTools.ps1') -PathType Leaf)) { return [System.IO.Path]::GetFullPath($c) }
    }
    return $null
}

$script:QuestToolsRepo = Find-PlaylistQuestToolsRepo
if (-not $script:QuestToolsRepo) { throw 'quest_tools not found (set QUEST_TOOLS_REPO).' }
# Child processes (helpers, the control page host) find the same checkout.
$env:QUEST_TOOLS_REPO = $script:QuestToolsRepo
. (Join-Path $script:QuestToolsRepo 'QuestTools.ps1')
try { Initialize-QuestToolsFromSettings } catch {}
$script:PlaylistQuestHeadset = Join-Path $script:QuestToolsRepo 'Invoke-QuestHeadset.ps1'
. (Join-Path (Split-Path -Parent $PSScriptRoot) 'PlaylistPcPace.ps1')

# ---- Settings ----

$script:PlaylistQuestSettingsPath = Join-Path $PSScriptRoot 'playlist-quest.json'
$script:PlaylistQuestDefaults = [ordered]@{
    session         = $true     # workflow start runs the Quest session at all
    controlPage     = $true     # serve the control page tiles and open the page on the headset
    openWaitMinutes = 0         # wait for an asleep / off-adb headset (0 = until the workflow ends)
    player          = 'xr'      # 'xr' (the XR page) or 'none'
    xrPort          = 18768
    xrHost          = 'auto'    # 'auto' | 'ip' | a host name
    historyOrigins  = @()       # extra origins the cleanup deletes ({pc} = this PC's address)
    enterExitSec    = 180       # End session: seconds a workflow window gets after Enter (0 = never kill)
    cleanupExitSec  = 600       # ... and one that is already in its own quit cleanup (a slow PC)
    hotspotScreen   = $false    # off: the workflow never turns the iPhone hotspot on. true: run the "Hotspot Screen On" shortcut at start
    hotspotScreenQuestWaitSec = 600 # its wait for the Quest on adb over the hotspot; the phone goes Home as soon as it (or this PC's Wi-Fi) joins
    pcWifiJoin      = $false    # off: the PC's Wi-Fi is left alone. true: at workflow start, join a saved Wi-Fi on quest_tools' wifiWhitelist when one is in range
    pcWifiConnectWaitSec = 25   # seconds for an IPv4 after connecting (else treated as not joined)
    pcWifiLeaveOther = $true    # no whitelisted AP joined: move the PC's Wi-Fi onto the iPhone hotspot (Quest uses it too)
    pcWifiIphoneHotspot = 'iPhone' # the iPhone hotspot's saved Wi-Fi profile when no iPhone is on USB: name contains this
    companionLanPage = $true    # workflow start: also open the Loop Segments phone LAN page when the phone answers
    companionLanPageProbeSec = 30 # after the control page open: how long to wait for the phone LAN page to answer
    companionLanPageWaitMinutes = 7 # that open's wait for an awake headset, counted after the control page open
}
$script:PlaylistQuestLegacyKeys = [ordered]@{
    session         = 'questPlaylistSession'
    controlPage     = 'questControlPage'
    openWaitMinutes = 'questPlaylistOpenWaitMinutes'
    player          = 'questPlaylistPlayer'
    xrPort          = 'questPlaylistXrPort'
    xrHost          = 'questPlaylistXrHost'
    historyOrigins  = 'questPlaylistHistoryOrigins'
    enterExitSec    = 'questPlaylistEnterExitSec'
    cleanupExitSec  = ''        # no older key
    hotspotScreen   = ''        # no older key
    hotspotScreenQuestWaitSec = ''
    pcWifiJoin      = ''
    pcWifiConnectWaitSec = ''
    pcWifiLeaveOther = ''
    pcWifiIphoneHotspot = ''
    companionLanPage = ''
    companionLanPageProbeSec = ''
    companionLanPageWaitMinutes = ''
}

function Get-PlaylistQuestSettings {
    $own = Read-QuestJsonFile -Path $script:PlaylistQuestSettingsPath
    $legacy = Read-QuestJsonFile -Path (Get-QuestLegacySettingsPath)
    $out = [ordered]@{}
    foreach ($k in $script:PlaylistQuestDefaults.Keys) {
        $v = $script:PlaylistQuestDefaults[$k]
        $old = $script:PlaylistQuestLegacyKeys[$k]
        if ($old -and $legacy -and $legacy.PSObject.Properties[$old] -and $null -ne $legacy.$old) { $v = $legacy.$old }
        if ($own -and $own.PSObject.Properties[$k] -and $null -ne $own.$k) { $v = $own.$k }
        $out[$k] = $v
    }
    return $out
}

# ---- State ----

# Workflow shells registered at workflow start: { sessions: [ { pid, name, started, registeredUtc, deadlineUtc, shutdownScript } ] }.
# deadlineUtc: the workflow's -BatchTimeoutSec deadline ('' = none); the XR page counts down to it.
$script:PlaylistSessionPath = Join-Path $env:TEMP 'loopsegments-playlist-session.json'
# End session progress, shown by the control page.
$script:PlaylistShutdownPath = Join-Path $env:TEMP 'loopsegments-playlist-shutdown.json'
# This repo's tiles on the shared control page.
$script:PlaylistControlTiles = Join-Path $PSScriptRoot 'PlaylistControlTiles.ps1'
$script:PlaylistControlOwner = 'playlist'

# pwsh.exe / powershell.exe processes whose command line is -like every one of $Like.
function Get-PlaylistShellProcesses {
    param([string[]] $Like = @('*'))
    return @(Get-CimInstance Win32_Process -Filter "Name = 'pwsh.exe' OR Name = 'powershell.exe'" -ErrorAction SilentlyContinue |
            Where-Object { $c = [string]$_.CommandLine; -not @($Like | Where-Object { $c -notlike $_ }).Count })
}

# quest_tools Invoke-QuestHeadset.ps1 helpers (and the Loop Segments watcher a pre-split run may have
# left) whose command line is -like $Pattern.
function Get-PlaylistQuestHelperProcesses {
    param([string] $Pattern = '*')
    return @(Get-PlaylistShellProcesses -Like $Pattern |
            Where-Object { $c = [string]$_.CommandLine; $c -like '*Invoke-QuestHeadset.ps1*' -or $c -like '*Watch-LoopSegmentsQuestLanTab.ps1*' })
}

# The natural-end cleanup helper (Start-PlaylistLocalQuestSession.ps1 -CleanupWhenGone): one for all workflows.
function Get-PlaylistQuestCleanupHelpers {
    return @(Get-PlaylistShellProcesses -Like '*Start-PlaylistLocalQuestSession.ps1*-CleanupWhenGone*')
}

# ---- Shared by the end-session run and the natural-end cleanup ----

# historyOrigins with {pc} replaced by this PC's address.
function Get-PlaylistQuestExtraOrigins {
    $raw = @(@((Get-PlaylistQuestSettings).historyOrigins) | ForEach-Object { ([string]$_).Trim().TrimEnd('/') } | Where-Object { $_ })
    if (-not $raw.Count) { return @() }
    $pc = $null
    try { $pc = Get-QuestPcAddress -DeviceSerial (Get-OnlineQuestSerial) -DefaultRoute } catch {}
    return @($raw | ForEach-Object { if ($_ -like '*{pc}*') { if ($pc) { $_.Replace('{pc}', $pc) } } else { $_ } } | Where-Object { $_ })
}

# quest_tools Invoke-QuestHeadset.ps1 -Cleanup arguments (tabs, history, sensor on; Wi-Fi off and the
# tab / history choices per quest-tools.json). It covers every page in quest_tools' shared origin
# list (the control page and the XR page register theirs when they open) plus historyOrigins. The
# after-quit helper stops if the Loop Segments companion starts (its own quit does the same cleanup).
function Get-PlaylistQuestCleanupArgs {
    Sync-PlaylistXrOriginsToShared
    $a = @('-Cleanup', '-StopIfCommandLine', 'Run-PCloudWebCompanion\.ps1|_run_chromium\.ps1')
    $extra = @(Get-PlaylistQuestExtraOrigins)
    if ($extra.Count) { $a += @('-ExtraOrigins', ($extra -join ',')) }
    return $a
}

# This PC's IPv4 addresses on an iPhone Personal Hotspot (172.20.10.0/28: USB tether or Wi-Fi).
function Get-PlaylistIphoneHotspotAddresses {
    return @(Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue |
            Where-Object { $_.IPAddress -like '172.20.10.*' -and [string]$_.AddressState -eq 'Preferred' } |
            ForEach-Object { '{0} ({1})' -f $_.IPAddress, $_.InterfaceAlias })
}

# iPhones Apple's USB service can talk to (pymobiledevice3 usbmux list): empty when none is plugged in,
# when the phone is locked (iOS blocks USB data until it is unlocked) or untrusted, or when the service
# is stuck. Device names; empty too when py -3.12 / pymobiledevice3 is missing or it takes over -TimeoutSec.
function Get-PlaylistIphoneUsbmuxDevices {
    param([int] $TimeoutSec = 15)
    try {
        $psi = [System.Diagnostics.ProcessStartInfo]::new('py', '-3.12 -m pymobiledevice3 usbmux list')
        $psi.UseShellExecute = $false
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true
        $psi.CreateNoWindow = $true
        $p = [System.Diagnostics.Process]::Start($psi)
        $outTask = $p.StandardOutput.ReadToEndAsync()
        [void]$p.StandardError.ReadToEndAsync()  # drained, or a chatty stderr fills its pipe and hangs py
        if (-not $p.WaitForExit($TimeoutSec * 1000)) { try { $p.Kill($true) } catch {}; return @() }
        $list = @($outTask.Result | ConvertFrom-Json -ErrorAction Stop)
        return @($list | Where-Object { $_ } | ForEach-Object { '{0} ({1})' -f $_.DeviceName, $_.ConnectionType })
    } catch { return @() }
}

# An iPhone on this PC's USB (Apple USB composite device, VID 05AC / PID 12xx, present), whether or not
# Personal Hotspot is on: names of the devices found.
function Get-PlaylistIphoneUsbDevices {
    return @(Get-PnpDevice -PresentOnly -ErrorAction SilentlyContinue |
            Where-Object { [string]$_.InstanceId -like 'USB\VID_05AC&PID_12*' -and [string]$_.InstanceId -notlike '*&MI_*' } |
            ForEach-Object { [string]$_.FriendlyName })
}

# SSIDs this PC's Wi-Fi is connected to (netsh wlan show interfaces).
function Get-PlaylistPcWifiConnectedSsids {
    $out = @()
    $state = ''
    foreach ($line in @(netsh wlan show interfaces 2>$null)) {
        if ($line -match '^\s+State\s*:\s*(.+)$') { $state = $Matches[1].Trim() }
        elseif ($line -match '^\s+SSID\s*:\s*(.+)$' -and $state -eq 'connected') { $out += $Matches[1].Trim() }
    }
    return @($out)
}

# The connected SSIDs on quest_tools' wifiWhitelist (less wifiIgnore).
function Get-PlaylistPcWifiConnectedMatch {
    return @(Get-PlaylistPcWifiConnectedSsids | Where-Object { Test-QuestWifiWhitelisted -Name $_ })
}

# This PC's usable IPv4 addresses on its Wi-Fi adapter (physical, 802.11, up; not link-local).
function Get-PlaylistPcWifiAddresses {
    $ifs = @(Get-NetAdapter -Physical -ErrorAction SilentlyContinue |
            Where-Object { $_.Status -eq 'Up' -and [string]$_.MediaType -like '*802.11*' } | ForEach-Object { $_.ifIndex })
    if (-not $ifs.Count) { return @() }
    return @(Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue |
            Where-Object { $ifs -contains $_.InterfaceIndex -and [string]$_.AddressState -eq 'Preferred' -and $_.IPAddress -notlike '169.254.*' } |
            ForEach-Object { '{0} ({1})' -f $_.IPAddress, $_.InterfaceAlias })
}

# The iPhone hotspot's saved Wi-Fi profiles. Its SSID is the iPhone's name, so first a profile named
# like an iPhone on USB (-DeviceNames: Get-PlaylistIphoneUsbmuxDevices; ' and ’ count as one), else
# the profiles whose name contains pcWifiIphoneHotspot ('iPhone'). Saved profiles only: no passwords.
function Get-PlaylistIphoneWifiProfiles {
    param([string[]] $Profiles = @(), [string[]] $DeviceNames = @())
    $norm = { param($s) ([string]$s -replace "[‘’]", "'").Trim() }
    $names = @($DeviceNames | Where-Object { $_ } | ForEach-Object { & $norm ($_ -replace '\s*\([^()]*\)$', '') })
    $byName = @($Profiles | Where-Object { $names -contains (& $norm $_) })
    if ($byName.Count) { return $byName }
    $pat = ([string](Get-PlaylistQuestSettings).pcWifiIphoneHotspot).Trim()
    if (-not $pat) { return @() }
    return @($Profiles | Where-Object { $_ -like "*$pat*" })
}

# Put this PC's Wi-Fi on the iPhone hotspot when its SSID is in range: one scan, then netsh connect and
# up to -WaitSec for an IPv4. Returns the profile it is on (already on it counts), else ''. In range
# means Personal Hotspot really is on (a carrier may block it), so this is safe to retry. Needs
# ios_3d_loop_segments' Wi-Fi lib dot-sourced (Get-PlaylistLoopSegmentsWifiLib). The Wi-Fi join, not
# the USB tether (Apple Mobile Device Ethernet): that link often stays down after the iPhone
# re-enumerates (a Trust prompt, a replug).
function Connect-PlaylistPcWifiToIphone {
    param([string[]] $DeviceNames = @(), [int] $WaitSec = 15)
    $w = Get-LoopSegmentsWifiState
    $mine = @(Get-PlaylistIphoneWifiProfiles -Profiles $w.Profiles -DeviceNames $DeviceNames)
    if (-not $mine.Count) { return '' }
    if ($w.Current -and $mine -contains $w.Current) { return [string]$w.Current }
    if (Request-LoopSegmentsWifiScan) { Start-Sleep -Seconds 3 }
    $vis = @((Get-LoopSegmentsWifiState).Visible)
    foreach ($p in @($mine | Where-Object { $vis -contains $_ })) {
        $out = (Invoke-LoopSegmentsNetsh wlan connect "name=$p") -join ' '
        if ($out -notmatch '(?i)completed successfully') { continue }
        $until = (Get-Date).AddSeconds($WaitSec)
        while ((Get-Date) -lt $until) {
            Start-Sleep -Seconds 2
            if ((Get-LoopSegmentsWifiState).Current -eq $p -and @(Get-PlaylistPcWifiAddresses).Count) { return [string]$p }
        }
    }
    return ''
}

# A file under ios_3d_loop_segments\windows (the folder of the older shared settings file), or $null.
function Get-PlaylistLoopSegmentsFile([string] $Relative) {
    $legacy = Get-QuestLegacySettingsPath
    if (-not $legacy) { return $null }
    $p = Join-Path (Split-Path -Parent $legacy) $Relative
    if (Test-Path -LiteralPath $p -PathType Leaf) { return $p }
    return $null
}

# lib\Get-LoopSegmentsWifi.ps1 (netsh + WlanScan helpers; self-contained).
function Get-PlaylistLoopSegmentsWifiLib { Get-PlaylistLoopSegmentsFile 'lib\Get-LoopSegmentsWifi.ps1' }

# usb\Open-IphoneHotspotScreen.ps1 (the "Hotspot Screen On" shortcut over USB).
function Get-PlaylistHotspotScreenScript { Get-PlaylistLoopSegmentsFile 'usb\Open-IphoneHotspotScreen.ps1' }

# ---- Loop Segments phone LAN page (opened at workflow start when the phone answers) ----

# Does the Loop Segments phone LAN page answer at -Url? Any HTTP reply counts (401 included: the page
# wants its login); no reply within -TimeoutSec (app not running / Keep Alive over, phone off this
# network) = $false.
function Test-PlaylistPhoneLanPage {
    param([string] $Url, [int] $TimeoutSec = 3)
    if ([string]::IsNullOrWhiteSpace($Url)) { return $false }
    $client = [System.Net.Http.HttpClient]::new()
    try {
        $client.Timeout = [TimeSpan]::FromSeconds($TimeoutSec)
        $r = $client.GetAsync($Url, [System.Net.Http.HttpCompletionOption]::ResponseHeadersRead).GetAwaiter().GetResult()
        $r.Dispose()
        return $true
    } catch { return $false } finally { $client.Dispose() }
}

# The phone does not answer this PC at -Url: is that likely the EDNA network fault (the PC loses the phone
# too), which the phone Wi-Fi reset clears? Only while the companion runs (the phone is in use for it), the
# phone's address is on one of this PC's networks (else it is an old address) and not the iPhone hotspot,
# and the phone does not refuse the connection (reached: Loop Segments is just not running).
function Test-PlaylistPhoneNetworkFault {
    param([string] $Url)
    $u = $null
    if (-not [Uri]::TryCreate($Url, [UriKind]::Absolute, [ref]$u)) { return $false }
    if ($u.Host -notmatch '^\d{1,3}(\.\d{1,3}){3}$' -or $u.Host -like '172.20.10.*') { return $false }
    if (-not @(Get-PlaylistQuestCompanionProcesses).Count) { return $false }
    $lib = Get-PlaylistLoopSegmentsWifiLib
    if (-not $lib) { return $false }
    . $lib
    if (-not (Get-LoopSegmentsPcIpv4OnSubnet -HostIp $u.Host)) { return $false }
    $tcp = [System.Net.Sockets.TcpClient]::new()
    try { [void]$tcp.ConnectAsync($u.Host, $u.Port).Wait(4000) }
    catch {
        $e = $_.Exception.GetBaseException()
        if ($e -is [System.Net.Sockets.SocketException] -and $e.SocketErrorCode -eq [System.Net.Sockets.SocketError]::ConnectionRefused) { return $false }
    } finally { $tcp.Dispose() }
    return $true
}

# The phone LAN page the companion uses: http://<phoneLanHost>:<lanPort>/ from its
# pcloud_web_companion\lan_config.json (the phone's current address), else from
# loop-segments-windows.json; '' when neither has an address.
function Get-PlaylistCompanionLanUrl {
    $legacyPath = Get-QuestLegacySettingsPath
    if (-not $legacyPath) { return '' }
    foreach ($p in @((Join-Path (Split-Path -Parent $legacyPath) 'pcloud_web_companion\lan_config.json'), $legacyPath)) {
        $c = Read-QuestJsonFile -Path $p
        if (-not $c -or -not $c.PSObject.Properties['phoneLanHost']) { continue }
        $h = ([string]$c.phoneLanHost).Trim()
        if (-not $h) { continue }
        $port = 8765
        try { if ($c.PSObject.Properties['lanPort'] -and [int]$c.lanPort -gt 0) { $port = [int]$c.lanPort } } catch {}
        return "http://${h}:${port}/"
    }
    return ''
}

# quest\Watch-LoopSegmentsQuestLanTab.ps1 (the companion's Open on Quest).
function Get-PlaylistCompanionQuestWatchScript { Get-PlaylistLoopSegmentsFile 'quest\Watch-LoopSegmentsQuestLanTab.ps1' }

# PC holds (RGB webcam, PC awake, iPhone hotspot): run ..\Invoke-PlaylistPcHolds.ps1 -Release and log its
# lines after -LogPrefix. Default: drop the holds of workflows that have ended (a killed window never ran
# its own quit release); a companion still running keeps its own. -ReleaseArgs: other arguments of that
# script, e.g. @{ HotspotOnly = $true; AllSessions = $true }. Never throws.
function Invoke-PlaylistPcHoldsRelease {
    param(
        [string] $LogPrefix = 'Playlist session:',
        [hashtable] $ReleaseArgs = @{ WorkflowPid = 0 }
    )
    Invoke-PlaylistPcHoldsLogged -LogPrefix $LogPrefix -HookArgs (@{ Release = $true } + $ReleaseArgs)
}

# Runs ..\Invoke-PlaylistPcHolds.ps1 @HookArgs and logs each line after -LogPrefix. Never throws.
function Invoke-PlaylistPcHoldsLogged {
    param([string] $LogPrefix, [hashtable] $HookArgs)
    try {
        & (Join-Path (Split-Path -Parent $PSScriptRoot) 'Invoke-PlaylistPcHolds.ps1') @HookArgs 6>&1 |
            ForEach-Object { Write-QuestLog "$LogPrefix $_" }
    } catch {}
}

# After a release: the ended hotspot hold sent to the phone once more (by Bluetooth, hidden, in the
# background) if it has not saved it yet, e.g. after a killed workflow or companion. Never throws.
function Update-PlaylistPhoneHotspotHold {
    param([string] $LogPrefix = 'Playlist session:')
    Invoke-PlaylistPcHoldsLogged -LogPrefix $LogPrefix -HookArgs @{ RefreshPhone = $true }
}

# Stop a pending phone LAN page open for -WorkflowPids (Start-PlaylistLocalQuestSession.ps1
# -CompanionLanPage and the Watch-LoopSegmentsQuestLanTab.ps1 -Once it started with -ParentPid
# <workflow>), so it cannot open the page after a quit cleanup has closed it and deleted its history.
# The companion's own Open on Quest (-ParentPid = its sink) is left alone. -Orphaned: also every one
# whose workflow is no longer running. Returns how many it stopped.
function Stop-PlaylistCompanionLanOpen {
    param([int[]] $WorkflowPids = @(), [switch] $Orphaned)
    # One process listing each (a CIM query apiece), filtered per workflow below.
    $openers = @(Get-PlaylistShellProcesses -Like '*Start-PlaylistLocalQuestSession.ps1*-CompanionLanPage*')
    $watchers = @(Get-PlaylistShellProcesses -Like '*Watch-LoopSegmentsQuestLanTab.ps1*-Once*')
    $ids = @($WorkflowPids)
    if ($Orphaned) {
        $ids += @($openers | ForEach-Object {
                if (([string]$_.CommandLine) -match '-WorkflowPid\s+(\d+)' -and -not (Get-Process -Id ([int]$Matches[1]) -ErrorAction SilentlyContinue)) { [int]$Matches[1] }
            })
    }
    $n = 0
    foreach ($id in @($ids | Where-Object { $_ -gt 0 } | Select-Object -Unique)) {
        $procs = @($openers | Where-Object { ([string]$_.CommandLine) -match "-WorkflowPid\s+$id\b" }) +
            @($watchers | Where-Object { ([string]$_.CommandLine) -match "-ParentPid\s+$id\b" })
        foreach ($p in $procs) { try { Stop-Process -Id $p.ProcessId -Force -ErrorAction Stop; $n++ } catch {} }
    }
    return $n
}

# The running Loop Segments companion: its launcher shell or its Chromium (profile
# ...\pcloud_web_companion\chromium-profile, main process). Not the REST log sink / exit watchdog,
# which can outlive it. End session quits it, so its own quit cleans up the Quest.
# (PlaylistControlTiles.ps1 has its own copy: the control page host loads that file without this one.)
function Get-PlaylistQuestCompanionProcesses {
    return @(Get-CimInstance Win32_Process -Filter "Name = 'pwsh.exe' OR Name = 'powershell.exe' OR Name = 'chrome.exe'" -ErrorAction SilentlyContinue |
            Where-Object {
                $c = [string]$_.CommandLine
                ($_.Name -ne 'chrome.exe' -and $c -match '(?i)pcloud_web_companion[\\/]+(Run-PCloudWebCompanion|_run_chromium)\.ps1') -or
                ($_.Name -eq 'chrome.exe' -and $c -notlike '*--type=*' -and $c -match '(?i)pcloud_web_companion[\\/]+chromium-profile')
            })
}

# Companion REST log sinks whose -CompanionPid is gone (left by a companion that died without its finish).
function Get-PlaylistQuestOrphanSinks {
    return @(Get-PlaylistShellProcesses -Like '*_rest_log_sink.ps1*' |
            Where-Object {
                if (([string]$_.CommandLine) -match '-CompanionPid\s+(\d+)') { return -not (Get-Process -Id ([int]$Matches[1]) -ErrorAction SilentlyContinue) }
                return $false
            })
}

# Registered workflow shells that are still running (same PID and start time).
function Get-PlaylistQuestSessions {
    if (-not (Test-Path -LiteralPath $script:PlaylistSessionPath)) { return @() }
    $list = @()
    try { $list = @((Get-Content -LiteralPath $script:PlaylistSessionPath -Raw | ConvertFrom-Json).sessions) } catch { return @() }
    return @($list | Where-Object { $_ -and [int]$_.pid -gt 0 -and (Get-QuestProcessStartStamp -ProcessId ([int]$_.pid)) -eq [string]$_.started })
}

function Register-PlaylistQuestSession {
    # -KeepRegisteredUtc: same run going on (the XR page takes segments older than registeredUtc for leftovers).
    param([int] $WorkflowPid, [string] $WorkflowName, [string] $DeadlineUtc = '', [switch] $KeepRegisteredUtc)
    $live = @(Get-PlaylistQuestSessions)
    $keep = @($live | Where-Object { [int]$_.pid -ne $WorkflowPid })
    $registered = [DateTime]::UtcNow.ToString('o')
    $mine = @($live | Where-Object { [int]$_.pid -eq $WorkflowPid }) | Select-Object -First 1
    if ($KeepRegisteredUtc -and $mine) {
        # ConvertFrom-Json turns ISO strings into DateTime.
        $registered = if ($mine.registeredUtc -is [DateTime]) { $mine.registeredUtc.ToUniversalTime().ToString('o') } else { [string]$mine.registeredUtc }
    }
    # shutdownScript: the control page's End session runs this workflow's copy (media folders keep
    # their own synced 3d_playlist_local).
    $entry = [pscustomobject]@{ pid = $WorkflowPid; name = $WorkflowName; started = (Get-QuestProcessStartStamp -ProcessId $WorkflowPid)
        registeredUtc = $registered; deadlineUtc = $DeadlineUtc; shutdownScript = (Join-Path $PSScriptRoot 'Invoke-PlaylistLocalQuestShutdown.ps1') }
    try { @{ sessions = @($keep + $entry) } | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $script:PlaylistSessionPath -Encoding utf8 } catch {}
}

# ---- Quest XR page (individual_transcode\xr, Start-PlaylistLocalQuestXr.ps1) ----

# What the workflow start opens on the headset: 'xr' (default: the XR page in Quest Browser, served
# from this PC) or 'none'. $env:PLAYLIST_QUEST_PLAYER, else the player setting. Anything else (e.g. a
# leftover 'skybox': SKYBOX VR Player as the player was removed 2026-11-23) = 'xr'.
function Get-PlaylistQuestPlayer {
    $raw = [string]$env:PLAYLIST_QUEST_PLAYER
    if ([string]::IsNullOrWhiteSpace($raw)) { $raw = [string](Get-PlaylistQuestSettings).player }
    if (([string]$raw).Trim().ToLowerInvariant() -eq 'none') { return 'none' }
    return 'xr'
}

# Port (xrPort, default 18768 = control page 18766 + 2) and host mode ($env:PLAYLIST_XR_HOST, else
# xrHost): 'auto' (default) = this PC's name when the headset resolves it to this PC, else its LAN
# IPv4; 'ip' = always the IPv4; anything else = that host name.
function Get-PlaylistXrSettings {
    $cfg = Get-PlaylistQuestSettings
    $port = $script:PlaylistQuestDefaults.xrPort
    try { if ([int]$cfg.xrPort -gt 0) { $port = [int]$cfg.xrPort } } catch {}
    $hostMode = [string]$env:PLAYLIST_XR_HOST
    if ([string]::IsNullOrWhiteSpace($hostMode)) { $hostMode = [string]$cfg.xrHost }
    if ([string]::IsNullOrWhiteSpace($hostMode)) { $hostMode = 'auto' }
    return [pscustomobject]@{ Port = $port; HostMode = $hostMode.Trim() }
}

# XR page origins opened on the headset go into quest_tools' shared origin list under this owner;
# every Quest cleanup (this repo's quit, End session, the Loop Segments companion's quit, the
# after-quit helper) closes their tabs and deletes their history.
$script:PlaylistXrOwner = '3d_playlist_local-xr'
# Older list (before the shared one; older 3d_playlist_local copies still write it): moved into the
# shared list by Sync-PlaylistXrOriginsToShared.
$script:PlaylistXrOriginsPath = Join-Path $env:TEMP 'playlist-xr-origins.json'

# XR origins an older copy saved in %TEMP%\playlist-xr-origins.json: register them, drop the file.
function Sync-PlaylistXrOriginsToShared {
    if (-not (Test-Path -LiteralPath $script:PlaylistXrOriginsPath)) { return }
    $old = @()
    try { $old = @((Get-Content -LiteralPath $script:PlaylistXrOriginsPath -Raw -ErrorAction Stop | ConvertFrom-Json).origins | Where-Object { $_ }) } catch {}
    foreach ($o in $old) { Register-QuestBrowserOrigin -Origin ([string]$o) -Owner $script:PlaylistXrOwner }
    Remove-Item -LiteralPath $script:PlaylistXrOriginsPath -Force -ErrorAction SilentlyContinue
}
