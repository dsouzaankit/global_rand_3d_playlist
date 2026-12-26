<#
.SYNOPSIS
  Make the StreamTo3D GUI find AviSynth+ again ("AviSynth+: not found" / "configured path is not usable").

.DESCRIPTION
  StreamTo3D 6.2.x has no AviSynth+ path box in Tools. Its installer records
  <StreamTo3D>\tools\AviSynth+ (docs + uninstaller only), but the AviSynth+ plugins live in the existing
  AviSynth+ folder (C:\Program Files (x86)\AviSynth+). The GUI checks <path>\plugins64+\DirectShowSource.dll.

  1. Junction <StreamTo3D>\tools\AviSynth+\plugins64+ -> <AviSynth+>\plugins64+ so the installer default
     ("managed") passes. Creating it in Program Files needs admin: a UAC prompt opens for that one command.
  2. Set the GUI's saved AviSynth+ path (HKCU\Software\IWAHDK\StreamTo3D, Unity PlayerPrefs) to
     override = <AviSynth+>. Skipped while StreamTo3D runs: it saves its settings on quit and would overwrite them.
  3. Report the result and the last "Supporting tools check complete" line from the StreamTo3D log.

  Batch runs don't need this: ffmpeg loads C:\Windows\System32\AviSynth.dll, which autoloads plugins from the
  AviSynth+ registry plugin folders. Safe to run again; anything already correct is left alone.

.EXAMPLE
  .\individual_transcode\Repair-StreamTo3DAviSynthPath.ps1
.EXAMPLE
  .\individual_transcode\Repair-StreamTo3DAviSynthPath.ps1 -CheckOnly
#>
[CmdletBinding()]
param(
    # Default: $env:STREAMTO3D_ROOT, else %ProgramFiles%\StreamTo3D.
    [string] $StreamTo3DRoot = $(if ($env:STREAMTO3D_ROOT) { $env:STREAMTO3D_ROOT } else { Join-Path $env:ProgramFiles 'StreamTo3D' }),
    # Default: parent of the AviSynth+ 64-bit plugin folder in HKLM\SOFTWARE\AviSynth (plugindir+).
    [string] $AviSynthRoot = '',
    [switch] $SkipJunction,
    [switch] $SkipOverride,
    # Report only; change nothing.
    [switch] $CheckOnly
)

$ErrorActionPreference = 'Stop'
$prefsKey = 'HKCU:\Software\IWAHDK\StreamTo3D'
$logPath = Join-Path $env:USERPROFILE 'AppData\LocalLow\IWAHDK\StreamTo3D\streamto3d.log'
$checkFile = 'plugins64+\DirectShowSource.dll'

function Get-UnityPrefName {
    <# Unity PlayerPrefs registry value name: key + '_h' + djb2-xor hash (uint32) of the key. #>
    param([string] $Key)
    [uint64] $h = 5381
    foreach ($c in $Key.ToCharArray()) { $h = (($h * 33) % 4294967296) -bxor [uint64][int]$c }
    return "${Key}_h$h"
}

function Get-UnityPrefString {
    param([string] $Key)
    $name = Get-UnityPrefName $Key
    $v = (Get-ItemProperty -Path $prefsKey -Name $name -ErrorAction SilentlyContinue).$name
    if ($null -eq $v) { return $null }
    if ($v -is [byte[]]) { return [Text.Encoding]::UTF8.GetString($v).TrimEnd([char]0) }
    return [string]$v
}

function Set-UnityPrefString {
    param([string] $Key, [string] $Value)
    $bytes = [Text.Encoding]::UTF8.GetBytes($Value + [char]0)
    Set-ItemProperty -Path $prefsKey -Name (Get-UnityPrefName $Key) -Value $bytes -Type Binary
}

function Test-IsAdmin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    return ([Security.Principal.WindowsPrincipal]$id).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

# --- AviSynth+ folder that really holds the plugins ---
if ([string]::IsNullOrWhiteSpace($AviSynthRoot)) {
    $pluginDir = (Get-ItemProperty -Path 'HKLM:\SOFTWARE\AviSynth' -Name 'plugindir+' -ErrorAction SilentlyContinue).'plugindir+'
    if (-not [string]::IsNullOrWhiteSpace($pluginDir)) { $AviSynthRoot = Split-Path -Parent $pluginDir }
    else { $AviSynthRoot = Join-Path ${env:ProgramFiles(x86)} 'AviSynth+' }
}
$AviSynthRoot = $AviSynthRoot.TrimEnd('\')
if (-not (Test-Path -LiteralPath (Join-Path $AviSynthRoot $checkFile) -PathType Leaf)) {
    throw "AviSynth+ plugins not found: $(Join-Path $AviSynthRoot $checkFile). Install AviSynth+ or pass -AviSynthRoot."
}
Write-Host "AviSynth+ plugins: $AviSynthRoot\plugins64+"

$running = @(Get-Process -Name StreamTo3D -ErrorAction SilentlyContinue).Count -gt 0

# --- 1. Junction at the installer default path ---
$defaultRoot = Join-Path $StreamTo3DRoot 'tools\AviSynth+'
$linkPath = Join-Path $defaultRoot 'plugins64+'
$linkTarget = Join-Path $AviSynthRoot 'plugins64+'
$link = Get-Item -LiteralPath $linkPath -Force -ErrorAction SilentlyContinue
if ($null -ne $link -and $link.LinkType -eq 'Junction' -and (@($link.Target)[0].TrimEnd('\') -ieq $linkTarget)) {
    Write-Host "Junction OK: $linkPath -> $linkTarget"
} elseif ($null -ne $link -and $link.LinkType -ne 'Junction' -and (Test-Path -LiteralPath (Join-Path $linkPath 'DirectShowSource.dll'))) {
    Write-Host "Default path has its own plugins64+ (not a junction); left as is: $linkPath"
} elseif ($null -ne $link) {
    Write-Warning "Leaving $linkPath alone: it exists but is not a junction to $linkTarget. Remove it and run again."
} elseif ($SkipJunction -or $CheckOnly) {
    Write-Host "Junction missing: $linkPath"
} elseif (-not (Test-Path -LiteralPath $defaultRoot)) {
    Write-Warning "No $defaultRoot (StreamTo3D not installed there?); junction skipped."
} else {
    $mk = "mklink /J `"$linkPath`" `"$linkTarget`""
    if (Test-IsAdmin) {
        cmd /c $mk | Out-Host
    } else {
        Write-Host 'Creating the junction needs admin: approve the UAC prompt.'
        try {
            Start-Process -FilePath cmd.exe -ArgumentList '/c', $mk -Verb RunAs -Wait -WindowStyle Hidden
        } catch {
            Write-Warning "Junction not created (UAC declined?): $($_.Exception.Message)"
        }
    }
    if (Test-Path -LiteralPath (Join-Path $linkPath 'DirectShowSource.dll')) { Write-Host "Junction created: $linkPath -> $linkTarget" }
    else { Write-Warning "Junction still missing: $linkPath" }
}

# --- 2. Saved GUI override ---
if (-not (Test-Path -LiteralPath $prefsKey)) {
    Write-Warning "No StreamTo3D settings yet ($prefsKey); start StreamTo3D once, close it, and run again for the override."
} else {
    # Per-install prefix, e.g. 'toolInstallation.<sha256>.'; the app records it in lastOwner.<tool>.
    $owner = Get-UnityPrefString 'toolInstallation.lastOwner.avisynth'
    if ([string]::IsNullOrWhiteSpace($owner)) { $owner = Get-UnityPrefString 'toolInstallation.lastOwner.libraryPath1' }
    if ([string]::IsNullOrWhiteSpace($owner)) {
        Write-Warning 'StreamTo3D install id not found in its settings; override skipped (the junction alone is enough).'
    } else {
        $mode = Get-UnityPrefString "${owner}avisynth.mode"
        $path = Get-UnityPrefString "${owner}avisynth.path"
        Write-Host "Saved AviSynth+ setting: mode=$mode path=$path"
        $want = ($mode -eq 'override' -and $path -ieq $AviSynthRoot)
        if ($want) {
            Write-Host 'Override OK.'
        } elseif ($SkipOverride -or $CheckOnly) {
            Write-Host "Override not set (want override = $AviSynthRoot)."
        } elseif ($running) {
            Write-Warning 'StreamTo3D is running: close it and run again to set the override (it saves settings on quit).'
        } else {
            Set-UnityPrefString "${owner}avisynth.mode" 'override'
            Set-UnityPrefString "${owner}avisynth.path" $AviSynthRoot
            Write-Host "Override set: AviSynth+ = $AviSynthRoot"
        }
    }
}

# --- 3. Last tools check in the StreamTo3D log (written at each GUI start / Tools change) ---
if (Test-Path -LiteralPath $logPath) {
    # StreamTo3D keeps the log open for writing while it runs: read with sharing.
    $fs = [IO.FileStream]::new($logPath, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
    try { $txt = [IO.StreamReader]::new($fs).ReadToEnd() } finally { $fs.Dispose() }
    $m = [regex]::Matches($txt, '\[([\d-]+ [\d:.]+)\]\tSupporting tools check complete\.\s*(Ready:.*?)(?=\s*(?:Needs attention:|Installation:))(\s*Needs attention:.*?(?=\s*Installation:))?')
    if ($m.Count -gt 0) {
        $last = $m[$m.Count - 1]
        Write-Host "Last StreamTo3D tools check ($($last.Groups[1].Value) UTC):"
        $ready = $last.Groups[2].Value
        Write-Host "  $ready"
        if ($last.Groups[3].Success) { Write-Host "  $($last.Groups[3].Value.Trim())" }
        if ($ready -notmatch 'AviSynth\+') { Write-Host '  (Restart StreamTo3D to re-check after a fix.)' }
    }
}
