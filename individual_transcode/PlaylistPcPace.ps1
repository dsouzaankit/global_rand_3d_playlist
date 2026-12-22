# Is this PC keeping up, and is a workflow in its quit cleanup? Dot-sourced by Run-TranscodeFfmpeg.ps1
# (reports the encode speed), Invoke-LeafFfmpegControl.ps1 (marks the quit), quest\PlaylistControlTiles.ps1
# (the control page's "PC is slow" warning) and quest\Invoke-PlaylistLocalQuestShutdown.ps1 (End session).
#
# Why: 2026-12-19, lid closed on battery: the whole PC dropped to about a sixth of its speed (encode 25 ->
# 4.5 fps, although opted out of EcoQoS and not asleep), nothing said so, and End session killed the
# workflow in the middle of its cleanup. No process can lift that; plugging in or opening the lid may.
#
# Files are in %TEMP%, never next to the media (that may be the slow phone mount). Nothing here throws.
# Windows PowerShell 5.1 and 7.

$script:PlaylistPacePath = Join-Path $env:TEMP 'playlist-encode-pace.json'
$script:PlaylistQuitMarkerPrefix = 'playlist-quitting-'
$script:PlaylistPaceMinSpeed = 0.7     # below this x real time = slow (exports are paced at 1x)
$script:PlaylistPaceSampleSec = 5
$script:PlaylistPaceMinSamples = 4     # 20 s of progress before a speed is reported
$script:PlaylistPaceMaxSamples = 7     # ... averaged over the last 30 s
$script:PlaylistPaceMaxAgeSec = 60
# Set here so strict mode never sees them missing.
$script:PlaylistPaceFor = 0
$script:PlaylistPaceSamples = $null
$script:PlaylistPaceLastUtc = [DateTime]::MinValue
$script:PlaylistQuitMarked = $false

# ---- Encode speed (written by the encode's own wait loop) ----

# Last "time=" ffmpeg printed, from the end of its stderr log; -1 when there is none.
function Get-PlaylistFfmpegLastTimeSec {
    param([string] $StdErrPath)
    $fs = $null
    try {
        $fs = [System.IO.File]::Open($StdErrPath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]'ReadWrite, Delete')
        $len = [int][Math]::Min($fs.Length, 4096)
        if ($len -le 0) { return -1.0 }
        [void]$fs.Seek(-$len, [System.IO.SeekOrigin]::End)
        $buf = New-Object byte[] $len
        $n = $fs.Read($buf, 0, $len)
        $ms = [regex]::Matches([System.Text.Encoding]::ASCII.GetString($buf, 0, $n), 'time=(\d+):(\d+):(\d+(?:\.\d+)?)\s')
        if (-not $ms.Count) { return -1.0 }
        $g = $ms[$ms.Count - 1].Groups
        return ([int]$g[1].Value * 3600) + ([int]$g[2].Value * 60) + [double]::Parse($g[3].Value, [Globalization.CultureInfo]::InvariantCulture)
    } catch { return -1.0 } finally { if ($fs) { $fs.Dispose() } }
}

# Adds one sample (media position at a moment) to -Samples and returns the speed over the last 30 s, or
# $null when there is too little. No progress since the last sample = paused (Space suspends ffmpeg) or
# between segments: the samples start over, so a pause never counts as slow.
function Add-PlaylistPaceSample {
    param([System.Collections.Generic.List[object]] $Samples, [DateTime] $AtUtc, [double] $MediaSec)
    if ($Samples.Count -and $MediaSec -le $Samples[$Samples.Count - 1].m) { $Samples.Clear() }
    $Samples.Add([pscustomobject]@{ t = $AtUtc; m = $MediaSec })
    while ($Samples.Count -gt $script:PlaylistPaceMaxSamples) { $Samples.RemoveAt(0) }
    if ($Samples.Count -le $script:PlaylistPaceMinSamples) { return $null }
    $wall = ($AtUtc - $Samples[0].t).TotalSeconds
    if ($wall -le 0) { return $null }
    return [Math]::Round(($MediaSec - $Samples[0].m) / $wall, 2)
}

# Call from the wait loop as often as it likes: samples every 5 s.
function Update-PlaylistEncodePace {
    param([int] $FfmpegPid, [string] $StdErrPath)
    try {
        $now = [DateTime]::UtcNow
        if ($script:PlaylistPaceFor -ne $FfmpegPid) {
            $script:PlaylistPaceFor = $FfmpegPid
            $script:PlaylistPaceSamples = New-Object 'System.Collections.Generic.List[object]'
            $script:PlaylistPaceLastUtc = [DateTime]::MinValue
        }
        if (($now - $script:PlaylistPaceLastUtc).TotalSeconds -lt $script:PlaylistPaceSampleSec) { return }
        $script:PlaylistPaceLastUtc = $now
        $pos = Get-PlaylistFfmpegLastTimeSec -StdErrPath $StdErrPath
        if ($pos -lt 0) { return }
        $speed = Add-PlaylistPaceSample -Samples $script:PlaylistPaceSamples -AtUtc $now -MediaSec $pos
        if ($null -eq $speed) { Remove-Item -LiteralPath $script:PlaylistPacePath -Force -ErrorAction SilentlyContinue; return }
        $json = [ordered]@{ pid = $FfmpegPid; speed = $speed; utcTicks = $now.Ticks } | ConvertTo-Json -Compress
        $tmp = "$($script:PlaylistPacePath).$PID.tmp"
        [System.IO.File]::WriteAllText($tmp, $json)
        Move-Item -LiteralPath $tmp -Destination $script:PlaylistPacePath -Force
    } catch {}
}

# The running export's speed (x real time), or $null: none reported, too old, or that ffmpeg has ended.
function Get-PlaylistEncodePace {
    try {
        if (-not (Test-Path -LiteralPath $script:PlaylistPacePath)) { return $null }
        $j = Get-Content -LiteralPath $script:PlaylistPacePath -Raw -ErrorAction Stop | ConvertFrom-Json
        if (([DateTime]::UtcNow.Ticks - [long]$j.utcTicks) / 1e7 -gt $script:PlaylistPaceMaxAgeSec) { return $null }
        if (-not (Get-Process -Id ([int]$j.pid) -ErrorAction SilentlyContinue)) { return $null }
        return [double]$j.speed
    } catch { return $null }
}

# ---- Lid and battery ----

function Initialize-PlaylistPowerNative {
    if (-not ([System.Management.Automation.PSTypeName]'PlaylistPowerNative').Type) {
        Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class PlaylistPowerNative {
    [StructLayout(LayoutKind.Sequential)]
    struct PowerStatus { public byte AC; public byte Flag; public byte Percent; public byte Saver; public int Life; public int Full; }
    [DllImport("kernel32.dll")] static extern bool GetSystemPowerStatus(out PowerStatus s);

    delegate uint PowerCallback(IntPtr context, uint type, IntPtr setting);
    [StructLayout(LayoutKind.Sequential)]
    struct SubscribeParams { public PowerCallback Callback; public IntPtr Context; }
    [DllImport("powrprof.dll")]
    static extern uint PowerSettingRegisterNotification(ref Guid setting, uint flags, ref SubscribeParams recipient, out IntPtr handle);

    static readonly PowerCallback callback = OnSetting;   // kept for the process: Windows calls it on every lid change
    static bool registered;
    static volatile int lid = -1;

    // POWERBROADCAST_SETTING: Guid (16), DataLength (4), Data.
    static uint OnSetting(IntPtr context, uint type, IntPtr setting) {
        if (setting != IntPtr.Zero) { lid = Marshal.ReadInt32(setting, 20); }
        return 0;
    }
    public static void Watch() {
        if (registered) { return; }
        var id = new Guid("ba3e0f4d-b817-4094-a2d1-d56379e6a0f3");   // GUID_LIDSWITCH_STATE_CHANGE
        var p = new SubscribeParams { Callback = callback, Context = IntPtr.Zero };
        IntPtr h;
        registered = PowerSettingRegisterNotification(ref id, 2, ref p, out h) == 0;   // DEVICE_NOTIFY_CALLBACK
    }
    public static int Lid { get { return lid; } }   // 1 open, 0 closed, -1 not known (no lid / not reported yet)
    public static bool OnBattery() { PowerStatus s; return GetSystemPowerStatus(out s) && s.AC == 0; }
}
'@ -ErrorAction Stop
    }
    [PlaylistPowerNative]::Watch()
}

function Get-PlaylistPcPower {
    try {
        Initialize-PlaylistPowerNative
        return [pscustomobject]@{ onBattery = [PlaylistPowerNative]::OnBattery(); lidClosed = ([PlaylistPowerNative]::Lid -eq 0) }
    } catch { return [pscustomobject]@{ onBattery = $false; lidClosed = $false } }
}

# The warning text, or '' when all is well. -Speed $null = no speed known.
function Get-PlaylistPcSlowText {
    param($Speed, [bool] $OnBattery, [bool] $LidClosed)
    $slow = $null -ne $Speed -and [double]$Speed -lt $script:PlaylistPaceMinSpeed
    $lidOnBattery = $OnBattery -and $LidClosed
    if (-not $slow -and -not $lidOnBattery) { return '' }
    $at = if ($null -ne $Speed) { ([double]$Speed).ToString('0.00', [Globalization.CultureInfo]::InvariantCulture) } else { '' }
    $what = if ($slow) { "PC is slow: the encode runs at ${at}x real time, so playback will stall and End session takes minutes." }
    else { 'The laptop is on battery with its lid closed: it may slow down a lot.' }
    $do = if ($lidOnBattery) { $(if ($slow) { 'It is on battery with its lid closed: plug' } else { 'Plug' }) + ' it in, or open the lid.' }
    elseif ($OnBattery) { 'It is on battery: plug it in.' }
    else { 'It is plugged in: look for other work running on it.' }
    return "$what $do"
}

# ---- Quit marker: "this workflow process is in its own quit cleanup" ----

function Get-PlaylistProcessStartTicks {
    param([int] $ProcessId)
    try { return [long](Get-Process -Id $ProcessId -ErrorAction Stop).StartTime.ToUniversalTime().Ticks } catch { return 0L }
}

# %TEMP%\playlist-quitting-<pid>.txt (the process's start time), for this process. Markers of processes
# that have ended are removed here.
function Set-PlaylistQuitMarker {
    try {
        if ($script:PlaylistQuitMarked) { return }
        $script:PlaylistQuitMarked = $true
        $mine = Join-Path $env:TEMP ('{0}{1}.txt' -f $script:PlaylistQuitMarkerPrefix, $PID)
        [System.IO.File]::WriteAllText($mine, [string](Get-PlaylistProcessStartTicks -ProcessId $PID))
        $live = @(Get-PlaylistQuitMarkerPids)
        foreach ($f in @(Get-ChildItem -LiteralPath $env:TEMP -Filter ($script:PlaylistQuitMarkerPrefix + '*.txt') -File -ErrorAction SilentlyContinue)) {
            if ($live -notcontains [int]($f.BaseName.Substring($script:PlaylistQuitMarkerPrefix.Length))) { Remove-Item -LiteralPath $f.FullName -Force -ErrorAction SilentlyContinue }
        }
    } catch {}
}

# Running processes with a marker (same PID and start time).
function Get-PlaylistQuitMarkerPids {
    $out = @()
    foreach ($f in @(Get-ChildItem -LiteralPath $env:TEMP -Filter ($script:PlaylistQuitMarkerPrefix + '*.txt') -File -ErrorAction SilentlyContinue)) {
        try {
            $id = [int]($f.BaseName.Substring($script:PlaylistQuitMarkerPrefix.Length))
            $ticks = Get-PlaylistProcessStartTicks -ProcessId $id
            if ($ticks -and [string]$ticks -eq ([System.IO.File]::ReadAllText($f.FullName)).Trim()) { $out += $id }
        } catch {}
    }
    return $out
}

# Which of -Pids are in their quit cleanup: marked themselves, or the parent of a marked process (a
# workflow window whose script runs in a child shell).
function Select-PlaylistQuittingPids {
    param([int[]] $Pids = @())
    $marked = @(Get-PlaylistQuitMarkerPids)
    if (-not $marked.Count) { return @() }
    $hit = @($marked)
    foreach ($id in $marked) {
        $p = Get-CimInstance Win32_Process -Filter "ProcessId = $id" -ErrorAction SilentlyContinue
        if ($p) { $hit += [int]$p.ParentProcessId }
    }
    return @($Pids | Where-Object { $hit -contains $_ })
}

# End session, once per check for workflows that still run: 'wait', or 'kill'. -LimitSec after Enter
# is the limit for one that does nothing, -CleanupLimitSec for one that is cleaning up.
function Get-PlaylistStopDecision {
    param([double] $ElapsedSec, [int] $LimitSec, [int] $CleanupLimitSec, [bool] $Quitting)
    if ($LimitSec -le 0) { return 'wait' }
    $max = if ($Quitting) { [Math]::Max($LimitSec, $CleanupLimitSec) } else { $LimitSec }
    if ($ElapsedSec -ge $max) { return 'kill' }
    return 'wait'
}
