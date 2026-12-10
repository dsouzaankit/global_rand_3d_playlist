<#
.SYNOPSIS
  StreamTo3D conversion settings changed from the Quest XR page, applied to the per-clip GUI AVS.

.DESCRIPTION
  The XR page (xr\serve_xr_page.py, /xr_avs_settings.json) saves overrides to
  %LOCALAPPDATA%\3d_playlist_local\streamto3d-avs-settings.json (keys absent = template value):
    frameStretch        IPD frame stretch, %            (GUI frameStretchFactor)
    sceneDetect         0/1 detect scenes               (GUI sceneDetectionAsInt)
    sceneThreshold      scene change threshold, %       (GUI sceneDetectionThreshold)
    stabilize           0/1 stabilize eye views         (GUI stabilizeAsInt)
    stabilizeThreshold  0 = full, else value/2 %        (GUI motionStabilizationThreshold)
  The GUI renames its script variables on every save, so each one is found through the labels of the
  script's own diagnostic text ("Frame stretch: " + String(x) ...), in the template and in each clip's AVS.

  Run-TranscodeFfmpeg.ps1 rewrites the clip's AVS before each ffmpeg start. A flat export also watches
  the settings file and restarts at the next minute-segment boundary (-ss at the finished segment's end);
  a fisheye pass-2 chase round starts a new ffmpeg every minute anyway.
  Applied values go to %TEMP%\loopsegments-streamto3d-avs-status.json for the XR page.
#>

$script:StreamTo3DLiveKnobNames = @('frameStretch', 'sceneDetect', 'sceneThreshold', 'stabilize', 'stabilizeThreshold')
# Inclusive ranges; the XR server clamps to the same (serve_xr_page.py AVS_RANGES).
$script:StreamTo3DLiveKnobRanges = @{
    frameStretch       = @(0, 30)
    sceneDetect        = @(0, 1)
    sceneThreshold     = @(1, 100)
    stabilize          = @(0, 1)
    stabilizeThreshold = @(0, 40)
}

function Get-StreamTo3DLiveSettingsPath {
    $base = $env:LOCALAPPDATA
    if ([string]::IsNullOrWhiteSpace($base)) { $base = [Environment]::GetFolderPath('LocalApplicationData') }
    return (Join-Path (Join-Path $base '3d_playlist_local') 'streamto3d-avs-settings.json')
}

function Get-StreamTo3DLiveStatusPath {
    $t = $env:TEMP
    if ([string]::IsNullOrWhiteSpace($t)) { $t = [IO.Path]::GetTempPath() }
    return (Join-Path $t 'loopsegments-streamto3d-avs-status.json')
}

function Get-StreamTo3DLiveSettingsSignature {
    <# Cheap change check for the export loop: '' when the file is absent, else size|mtime. #>
    $p = Get-StreamTo3DLiveSettingsPath
    try {
        $fi = [IO.FileInfo]::new($p)
        if (-not $fi.Exists) { return '' }
        return ('{0}|{1}' -f $fi.Length, $fi.LastWriteTimeUtc.Ticks)
    } catch { return '' }
}

function Get-StreamTo3DAvsKnobVars {
    <#
    .SYNOPSIS
      Variable name per knob in a StreamTo3D GUI script, or $null when the text is not one
      (passthrough template, or a GUI build whose diagnostic labels changed).
    #>
    param([Parameter(Mandatory = $true)] [AllowEmptyString()] [string] $Text)
    $stretch = [regex]::Match($Text, '"Frame stretch: "\s*\+\s*String\(\s*([A-Za-z_]\w*)\s*\)')
    $scene = [regex]::Match($Text, '\(\s*([A-Za-z_]\w*)\s*\?\s*\(\s*"Protective 2D at detected changes; threshold "\s*\+\s*String\(\s*([A-Za-z_]\w*)\s*\)')
    $stab = [regex]::Match($Text, '\(\s*([A-Za-z_]\w*)\s*\?\s*\(\s*\(\s*([A-Za-z_]\w*)\s*==\s*0\s*\)\s*\?\s*"Full"')
    if (-not ($stretch.Success -and $scene.Success -and $stab.Success)) { return $null }
    # The ? conditions are booleans derived from the GUI flags: Q=(Flag==1).
    $flagOf = {
        param([string] $BoolVar)
        $m = [regex]::Match($Text, "(?<![\w.])$([regex]::Escape($BoolVar))\s*=\s*\(\s*([A-Za-z_]\w*)\s*==\s*1\s*\)")
        if ($m.Success) { return $m.Groups[1].Value }
        return $null
    }
    $sceneFlag = & $flagOf $scene.Groups[1].Value
    $stabFlag = & $flagOf $stab.Groups[1].Value
    if (-not $sceneFlag -or -not $stabFlag) { return $null }
    $vars = [ordered]@{
        frameStretch       = $stretch.Groups[1].Value
        sceneDetect        = $sceneFlag
        sceneThreshold     = $scene.Groups[2].Value
        stabilize          = $stabFlag
        stabilizeThreshold = $stab.Groups[2].Value
    }
    foreach ($k in @($vars.Keys)) {
        if ($null -eq (Get-StreamTo3DAvsVarNumber -Text $Text -Var $vars[$k])) { return $null }
    }
    return $vars
}

function Get-StreamTo3DAvsVarRegex {
    param([string] $Var)
    # The numeric definition (x=8). "x==1" / "x = x / 2.0" do not match: a number must follow the '='.
    return [regex]("(?<![\w.])$([regex]::Escape($Var))(\s*=\s*)(-?\d+(?:\.\d+)?)(?![\w.])")
}

function Get-StreamTo3DAvsVarNumber {
    param([string] $Text, [string] $Var)
    $m = (Get-StreamTo3DAvsVarRegex -Var $Var).Match($Text)
    if (-not $m.Success) { return $null }
    return [double]::Parse($m.Groups[2].Value, [Globalization.CultureInfo]::InvariantCulture)
}

function Get-StreamTo3DAvsKnobValues {
    <# Ordered knob -> number for a GUI script ($null when it is not one). #>
    param([Parameter(Mandatory = $true)] [AllowEmptyString()] [string] $Text)
    $vars = Get-StreamTo3DAvsKnobVars -Text $Text
    if ($null -eq $vars) { return $null }
    $vals = [ordered]@{}
    foreach ($k in $vars.Keys) { $vals[$k] = Get-StreamTo3DAvsVarNumber -Text $Text -Var $vars[$k] }
    return $vals
}

function Read-StreamTo3DLiveSettings {
    <# Overrides from the XR page: knob -> int, clamped. Empty when the file is absent or unreadable. #>
    $out = [ordered]@{}
    $p = Get-StreamTo3DLiveSettingsPath
    if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { return $out }
    try {
        $j = [IO.File]::ReadAllText($p) | ConvertFrom-Json -ErrorAction Stop
    } catch {
        Write-Warning "StreamTo3D live settings unreadable ($p): $($_.Exception.Message)"
        return $out
    }
    foreach ($k in $script:StreamTo3DLiveKnobNames) {
        $prop = $j.PSObject.Properties[$k]
        if ($null -eq $prop -or $null -eq $prop.Value) { continue }
        $v = $prop.Value
        if ($v -is [bool]) { $v = [int]$v }
        $n = 0.0
        if (-not [double]::TryParse([string]$v, [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref]$n)) { continue }
        $r = $script:StreamTo3DLiveKnobRanges[$k]
        $out[$k] = [int][Math]::Min($r[1], [Math]::Max($r[0], [Math]::Round($n)))
    }
    return $out
}

function Get-StreamTo3DLiveTemplateValues {
    <# Knob values of StreamTo3D.gui.template.avs (what a reset returns to), or $null. #>
    $t = Join-Path $PSScriptRoot 'StreamTo3D.gui.template.avs'
    if (-not (Test-Path -LiteralPath $t -PathType Leaf)) { return $null }
    return (Get-StreamTo3DAvsKnobValues -Text ([IO.File]::ReadAllText($t)))
}

function Get-StreamTo3DLiveDesiredValues {
    <# Template values with the XR page overrides on top ($null when the template is not a GUI script). #>
    $vals = Get-StreamTo3DLiveTemplateValues
    if ($null -eq $vals) { return $null }
    $ov = Read-StreamTo3DLiveSettings
    foreach ($k in $ov.Keys) { $vals[$k] = $ov[$k] }
    return $vals
}

function Format-StreamTo3DLiveValues {
    param($Values)
    if ($null -eq $Values) { return '' }
    $stab = if ([int]$Values.stabilize -ne 1) { 'off' } elseif ([int]$Values.stabilizeThreshold -eq 0) { 'full' } else { 'threshold {0}%' -f ([int]$Values.stabilizeThreshold / 2.0) }
    $scene = if ([int]$Values.sceneDetect -eq 1) { 'threshold {0}%' -f [int]$Values.sceneThreshold } else { 'off' }
    return ('frame stretch {0}%, detect scenes {1}, stabilize {2}' -f $Values.frameStretch, $scene, $stab)
}

function Set-StreamTo3DAvsLiveSettingsText {
    <#
    .SYNOPSIS
      Returns @{ Text; IsGui; Changed; Values } with the desired knob values written into a GUI script.
    #>
    param(
        [Parameter(Mandatory = $true)] [AllowEmptyString()] [string] $Text,
        $Desired = $null
    )
    $vars = Get-StreamTo3DAvsKnobVars -Text $Text
    if ($null -eq $vars) { return [pscustomobject]@{ Text = $Text; IsGui = $false; Changed = $false; Values = $null } }
    if ($null -eq $Desired) { $Desired = Get-StreamTo3DLiveDesiredValues }
    $out = $Text
    $changed = $false
    $vals = [ordered]@{}
    foreach ($k in $vars.Keys) {
        $cur = Get-StreamTo3DAvsVarNumber -Text $out -Var $vars[$k]
        $want = if ($null -ne $Desired -and $Desired.Contains($k)) { [double]$Desired[$k] } else { $cur }
        if ($want -ne $cur) {
            $wantText = $want.ToString('0.###', [Globalization.CultureInfo]::InvariantCulture)
            $out = (Get-StreamTo3DAvsVarRegex -Var $vars[$k]).Replace($out, ('{0}${{1}}{1}' -f $vars[$k], $wantText), 1)
            $changed = $true
        }
        $vals[$k] = $want
    }
    return [pscustomobject]@{ Text = $out; IsGui = $true; Changed = $changed; Values = $vals }
}

function Test-StreamTo3DGuiAvs {
    param([Parameter(Mandatory = $true)] [string] $AvsPath)
    try {
        return ($null -ne (Get-StreamTo3DAvsKnobVars -Text ([IO.File]::ReadAllText($AvsPath))))
    } catch { return $false }
}

function Sync-StreamTo3DAvsLiveSettings {
    <#
    .SYNOPSIS
      Write the XR page settings into a clip's GUI AVS. -CheckOnly reports Pending without writing.
      Returns @{ IsGui; Changed; Pending; Values; Summary }.
    #>
    param(
        [Parameter(Mandatory = $true)] [string] $AvsPath,
        [switch] $CheckOnly
    )
    $none = [pscustomobject]@{ IsGui = $false; Changed = $false; Pending = $false; Values = $null; Summary = '' }
    try { $text = [IO.File]::ReadAllText($AvsPath) } catch { return $none }
    $r = Set-StreamTo3DAvsLiveSettingsText -Text $text
    if (-not $r.IsGui) { return $none }
    if ($r.Changed -and -not $CheckOnly) {
        [IO.File]::WriteAllText($AvsPath, $r.Text, [Text.UTF8Encoding]::new($false))
    }
    return [pscustomobject]@{
        IsGui   = $true
        Changed = ($r.Changed -and -not $CheckOnly)
        Pending = ($r.Changed -and $CheckOnly)
        Values  = $r.Values
        Summary = (Format-StreamTo3DLiveValues -Values $r.Values)
    }
}

function Read-StreamTo3DLiveStatus {
    $p = Get-StreamTo3DLiveStatusPath
    try { return ([IO.File]::ReadAllText($p) | ConvertFrom-Json -ErrorAction Stop) } catch { return $null }
}

function Save-StreamTo3DLiveStatusRecord {
    param($Record)
    $p = Get-StreamTo3DLiveStatusPath
    try {
        $tmp = "$p.$PID.tmp"
        [IO.File]::WriteAllText($tmp, ($Record | ConvertTo-Json -Depth 4 -Compress), [Text.UTF8Encoding]::new($false))
        Move-Item -LiteralPath $tmp -Destination $p -Force
    } catch { }
}

function Test-StreamTo3DLiveValuesEqual {
    param($A, $B)
    if ($null -eq $A -or $null -eq $B) { return $false }
    foreach ($k in $script:StreamTo3DLiveKnobNames) {
        $av = if ($A -is [System.Collections.IDictionary]) { $A[$k] } else { $A.$k }
        $bv = if ($B -is [System.Collections.IDictionary]) { $B[$k] } else { $B.$k }
        if ($null -eq $av -or $null -eq $bv -or [double]$av -ne [double]$bv) { return $false }
    }
    return $true
}

function Write-StreamTo3DLiveStatus {
    <#
    .SYNOPSIS
      Status for the XR page: what the running export uses, from where in the clip, and whether a change
      waits for a boundary. -KeepIfSame (each ffmpeg start) keeps fromSec / updatedUtc / firstSegment when the
      same clip already uses these values, so a fisheye round each minute does not move "from".
    #>
    param(
        [string] $AvsPath = '',
        $Values = $null,
        [string] $State = 'applied',
        [double] $FromSec = -1,
        [int] $Slot = -1,
        [string] $Workflow = '',
        [switch] $KeepIfSame,
        [switch] $Change   # values changed mid-clip (XR page): the page waits for / tags the first segment
    )
    $leaf = [IO.Path]::GetFileName($AvsPath)
    $prev = Read-StreamTo3DLiveStatus
    if ($KeepIfSame -and $null -ne $prev -and $prev.state -eq 'applied' -and $prev.avs -eq $leaf -and
        $prev.workflow -eq $Workflow -and (Test-StreamTo3DLiveValuesEqual -A $prev.values -B $Values)) {
        $prev.pid = $PID
        Save-StreamTo3DLiveStatusRecord -Record $prev
        return
    }
    Save-StreamTo3DLiveStatusRecord -Record ([ordered]@{
        state        = $State
        avs          = $leaf
        workflow     = $Workflow
        values       = $Values
        fromSec      = [Math]::Round($FromSec, 3)
        slot         = $Slot
        change       = [bool]$Change
        updatedUtc   = [DateTime]::UtcNow.ToString('o')
        firstSegment = $null
        pid          = $PID
    })
}

function Set-StreamTo3DLiveFirstSegment {
    <#
    .SYNOPSIS
      Record the first finished segment made with the current values (file name + mtime ms, as
      serve_xr_page.py's xr_lists.json reports them), so the XR page can mark that playlist entry.
    #>
    param([Parameter(Mandatory = $true)] [string] $SegmentPath)
    $prev = Read-StreamTo3DLiveStatus
    if ($null -eq $prev -or $prev.state -ne 'applied') { return }
    try { $fi = [IO.FileInfo]::new($SegmentPath) } catch { return }
    if (-not $fi.Exists) { return }
    $mtimeMs = [DateTimeOffset]::new($fi.LastWriteTimeUtc).ToUnixTimeMilliseconds()
    $prev | Add-Member -NotePropertyName firstSegment -NotePropertyValue ([ordered]@{
            name       = $fi.Name
            modifiedMs = $mtimeMs
            bytes      = $fi.Length
        }) -Force
    $prev.pid = $PID
    Save-StreamTo3DLiveStatusRecord -Record $prev
    Write-Host ("[streamto3d] First segment with these settings: {0} (finished {1:HH:mm:ss})" -f $fi.Name, $fi.LastWriteTime)
}
