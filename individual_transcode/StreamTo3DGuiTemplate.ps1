<#
.SYNOPSIS
  Use a StreamTo3D GUI output .avs as the per-clip AVS template.

.DESCRIPTION
  individual_transcode\StreamTo3D.gui.template.avs is a StreamTo3D GUI output with placeholders:
    __STREAMTO3D_SOURCE__    every DirectShowSource("...") path
    __STREAMTO3D_FPS_NUM__   the GUI's fps numerator variable (first AssumeFPS argument)
    __STREAMTO3D_FPS_DEN__   the GUI's fps denominator variable (second AssumeFPS argument)
  plus one added line before Prefetch that tags integer CFR for av1_qsv.
  Per clip, Export-StreamTo3DGuiAvs fills the placeholders: source path, and the clip's ffprobe
  rate (so the GUI's fps=/convertfps=true resample is a no-op, not a DirectShow FRC blend), and
  rewrites Prefetch(...) to this PC's logical CPU count ($env:STREAMTO3D_PREFETCH overrides).
  IPD frame stretch / detect scenes / stabilize eye views saved from the Quest XR page override the
  template's values in each clip AVS (StreamTo3DLiveSettings.ps1; Run-TranscodeFfmpeg re-applies them
  at the next minute segment). The template file itself never changes.

  To use new GUI settings, save a GUI output and run once:
    . .\StreamTo3DGuiTemplate.ps1
    ConvertTo-StreamTo3DGuiTemplate -GuiAvsPath '<GUI output>.avs'
  It reports whether the new template supports the XR page settings, and warns when saved XR overrides
  would still replace the new GUI values.

  One click: double-click Rebuild-StreamTo3DGuiTemplate.cmd (file picker), or drop the GUI output .avs
  onto it. Running this script directly (not dot-sourced) does the same:
    .\StreamTo3DGuiTemplate.ps1 ['<GUI output>.avs'] [-NoPause]
#>
param(
    # Distinct names: workflows dot-source this file, and these land in their scope.
    [string] $StreamTo3DGuiOutputAvs = '',
    [switch] $NoPause
)

$script:StreamTo3DGuiTemplateLeaf = 'StreamTo3D.gui.template.avs'
$script:StreamTo3DSourcePlaceholder = '__STREAMTO3D_SOURCE__'
$script:StreamTo3DFpsNumPlaceholder = '__STREAMTO3D_FPS_NUM__'
$script:StreamTo3DFpsDenPlaceholder = '__STREAMTO3D_FPS_DEN__'
$script:StreamTo3DCfrTag = 'Last = AssumeFPS(Last, Max(5, Min(120, Round(FrameRate(Last)))), 1) '
$script:StreamTo3DGuiSkipReason = ''  # set by Export-StreamTo3DGuiAvs, read by Get-StreamTo3DGuiSkipReason
. (Join-Path $PSScriptRoot 'StreamTo3DLiveSettings.ps1')

function Get-StreamTo3DPrefetchThreads {
    <# AviSynth Prefetch thread count: $env:STREAMTO3D_PREFETCH (1-256) if set, else this PC's logical CPU count. #>
    $n = 0
    if ([int]::TryParse([string]$env:STREAMTO3D_PREFETCH, [ref]$n) -and $n -ge 1 -and $n -le 256) { return $n }
    if (-not [string]::IsNullOrWhiteSpace($env:STREAMTO3D_PREFETCH)) {
        Write-Warning "STREAMTO3D_PREFETCH='$($env:STREAMTO3D_PREFETCH)' is not 1-256; using the logical CPU count."
    }
    return [Math]::Max(1, [Environment]::ProcessorCount)
}

function Resolve-StreamTo3DGuiTemplatePath {
    <# Returns the GUI template path when present, else $null. #>
    param([string] $ScriptDir = $PSScriptRoot)
    if ([string]::IsNullOrWhiteSpace($ScriptDir)) { return $null }
    $candidate = Join-Path $ScriptDir $script:StreamTo3DGuiTemplateLeaf
    if (Test-Path -LiteralPath $candidate -PathType Leaf) {
        return [System.IO.Path]::GetFullPath($candidate)
    }
    return $null
}

function Test-StreamTo3DSbsFrame {
    <# Same rule as the passthrough template: w >= 2h - 8 is already full SBS. #>
    param([int] $Width, [int] $Height)
    if ($Width -le 0 -or $Height -le 0) { return $false }
    return ($Width -ge ($Height * 2 - 8))
}

function ConvertTo-StreamTo3DGuiTemplate {
    <#
    .SYNOPSIS
      One-time: turn a raw StreamTo3D GUI output .avs into the placeholder template.
      Only the source paths and the fps values become placeholders, plus the CFR tag line.
    #>
    param(
        [Parameter(Mandatory = $true)] [string] $GuiAvsPath,
        [string] $TemplateOutPath = ''
    )
    if ([string]::IsNullOrWhiteSpace($TemplateOutPath)) {
        $TemplateOutPath = Join-Path $PSScriptRoot $script:StreamTo3DGuiTemplateLeaf
    }
    $text = [IO.File]::ReadAllText([System.IO.Path]::GetFullPath($GuiAvsPath))

    $srcRegex = [regex]'(DirectShowSource\s*\(\s*")[^"]+(")'
    $srcCount = $srcRegex.Matches($text).Count
    if ($srcCount -lt 1) { throw "No DirectShowSource(`"...`") in GUI output: $GuiAvsPath" }
    $out = $srcRegex.Replace($text, '${1}' + $script:StreamTo3DSourcePlaceholder + '${2}')

    $fpsMatch = [regex]::Match($out, 'AssumeFPS\(\s*([A-Za-z_]\w*)\s*,\s*([A-Za-z_]\w*)\s*\)')
    if (-not $fpsMatch.Success) { throw "No AssumeFPS(num,den) in GUI output: $GuiAvsPath" }
    foreach ($pair in @(
            @($fpsMatch.Groups[1].Value, $script:StreamTo3DFpsNumPlaceholder),
            @($fpsMatch.Groups[2].Value, $script:StreamTo3DFpsDenPlaceholder))) {
        $def = [regex]("(?<![\w.])$([regex]::Escape($pair[0]))\s*=\s*\d+")
        if (-not $def.IsMatch($out)) { throw "No numeric definition of fps variable $($pair[0]): $GuiAvsPath" }
        $out = $def.Replace($out, "$($pair[0])=$($pair[1])", 1)
    }

    $prefetch = [regex]::Match($out, '(?<![\w.])Prefetch\s*\(')
    if ($prefetch.Success) {
        $out = $out.Insert($prefetch.Index, $script:StreamTo3DCfrTag)
    } else {
        $out = $out.TrimEnd() + "`r`n" + $script:StreamTo3DCfrTag.TrimEnd() + "`r`nLast`r`n"
    }

    [IO.File]::WriteAllText([System.IO.Path]::GetFullPath($TemplateOutPath), $out, [Text.UTF8Encoding]::new($false))
    Write-Host ("Wrote StreamTo3D GUI template ({0}x source, fps {1}/{2} -> placeholders): {3}" -f `
        $srcCount, $fpsMatch.Groups[1].Value, $fpsMatch.Groups[2].Value, $TemplateOutPath)

    # XR page settings find their variables through this GUI output's diagnostic labels (6.0.8+).
    $guiVals = Get-StreamTo3DAvsKnobValues -Text $out
    if ($null -eq $guiVals) {
        Write-Warning 'This GUI output has no "Frame stretch: ..." diagnostic labels: the XR page 3D conversion settings will not apply (save from StreamTo3D 6.0.8+).'
        return
    }
    Write-Host ("XR page 3D conversion settings available; GUI values: {0}" -f (Format-StreamTo3DLiveValues -Values $guiVals))
    $ov = Read-StreamTo3DLiveSettings
    if ($ov.Count -gt 0) {
        Write-Warning ("XR page overrides still apply on top of these GUI values ({0}): {1}. Press Reset to template in the XR page's 3D conversion panel, or delete that file, to use the GUI values." -f `
            (($ov.Keys | ForEach-Object { '{0}={1}' -f $_, $ov[$_] }) -join ', '), (Get-StreamTo3DLiveSettingsPath))
    }
}

function ConvertTo-LocalStreamTo3DPaths {
    <#
    .SYNOPSIS
      Point the template's plugin paths (C:\Program Files\StreamTo3D\..., also with doubled backslashes) at
      this PC's StreamTo3D: $env:STREAMTO3D_ROOT, else %ProgramFiles%\StreamTo3D.
    #>
    param([Parameter(Mandatory = $true)] [string] $Text)
    $local = if ($env:STREAMTO3D_ROOT) { $env:STREAMTO3D_ROOT.Trim().Trim('"').TrimEnd('\') } else { Join-Path $env:ProgramFiles 'StreamTo3D' }
    $saved = 'C:\Program Files\StreamTo3D'
    if ($local -ieq $saved) { return $Text }
    return $Text.Replace("$saved\", "$local\").Replace($saved.Replace('\', '\\') + '\\', $local.Replace('\', '\\') + '\\')
}

function Export-StreamTo3DGuiAvs {
    <#
    .SYNOPSIS
      Write a per-clip AVS from the GUI template. Returns the AVS path, or $null when the
      GUI template is absent or the frame is already full SBS (caller uses the passthrough).
    #>
    param(
        [Parameter(Mandatory = $true)] [string] $MediaFullPath,
        [Parameter(Mandatory = $true)] [string] $AvsOutFullPath,
        [int64] $FpsNum = 0,
        [int64] $FpsDen = 0,
        [int] $Width = 0,
        [int] $Height = 0,
        [string] $GuiTemplatePath = ''
    )
    $script:StreamTo3DGuiSkipReason = ''
    if ([string]::IsNullOrWhiteSpace($GuiTemplatePath)) {
        $GuiTemplatePath = Resolve-StreamTo3DGuiTemplatePath
    }
    if ([string]::IsNullOrWhiteSpace($GuiTemplatePath)) {
        Write-Warning ("StreamTo3D GUI template missing ({0} in individual_transcode); using passthrough template." -f $script:StreamTo3DGuiTemplateLeaf)
        $script:StreamTo3DGuiSkipReason = "$($script:StreamTo3DGuiTemplateLeaf) missing"
        return $null
    }
    if (Test-StreamTo3DSbsFrame -Width $Width -Height $Height) {
        $script:StreamTo3DGuiSkipReason = "already full SBS ${Width}x${Height}"
        return $null
    }

    $text = ConvertTo-LocalStreamTo3DPaths -Text ([IO.File]::ReadAllText($GuiTemplatePath))
    foreach ($ph in @($script:StreamTo3DSourcePlaceholder, $script:StreamTo3DFpsNumPlaceholder, $script:StreamTo3DFpsDenPlaceholder)) {
        if (-not $text.Contains($ph)) {
            throw "GUI template missing placeholder $ph (rebuild with ConvertTo-StreamTo3DGuiTemplate): $GuiTemplatePath"
        }
    }
    $mediaFull = [System.IO.Path]::GetFullPath($MediaFullPath)
    if ($mediaFull.Contains('"')) {
        throw "Media path cannot contain a double quote for AviSynth: $mediaFull"
    }
    if ($FpsNum -le 0 -or $FpsDen -le 0) { $FpsNum = 30000; $FpsDen = 1001 }

    $out = $text.Replace($script:StreamTo3DSourcePlaceholder, $mediaFull)
    $out = $out.Replace($script:StreamTo3DFpsNumPlaceholder, [string]$FpsNum)
    $out = $out.Replace($script:StreamTo3DFpsDenPlaceholder, [string]$FpsDen)

    # The GUI writes a fixed thread count (Prefetch(4)). StreamTo3D's filters are CPU-only, so use every
    # logical CPU of this PC: 8-thread Core Ultra 7 258V went 0.76x (4) -> 1.09x (8); 12 was no better.
    $prefetchThreads = Get-StreamTo3DPrefetchThreads
    $prefetchRegex = [regex]'(?<![\w.])Prefetch\s*\(\s*[^)]*\)'
    $prefetchNote = 'none in template'
    if ($prefetchRegex.IsMatch($out)) {
        $out = $prefetchRegex.Replace($out, "Prefetch($prefetchThreads)")
        $prefetchNote = [string]$prefetchThreads
    }

    # XR page overrides (StreamTo3DLiveSettings.ps1) on top of this template's own values;
    # Run-TranscodeFfmpeg re-applies them before each ffmpeg start.
    if (Get-Command Set-StreamTo3DAvsLiveSettingsText -ErrorAction SilentlyContinue) {
        $live = Set-StreamTo3DAvsLiveSettingsText -Text $out -Desired (Read-StreamTo3DLiveSettings)
        if ($live.Changed) {
            $out = $live.Text
            Write-Host ("StreamTo3D XR page settings: {0}" -f (Format-StreamTo3DLiveValues -Values $live.Values))
        }
    }

    $avsOutFull = [System.IO.Path]::GetFullPath($AvsOutFullPath)
    $outDir = [System.IO.Path]::GetDirectoryName($avsOutFull)
    if (-not (Test-Path -LiteralPath $outDir)) {
        New-Item -ItemType Directory -Path $outDir -Force | Out-Null
    }
    [IO.File]::WriteAllText($avsOutFull, $out, [Text.UTF8Encoding]::new($false))
    Write-Host ("Exported StreamTo3D GUI AVS (source + fps {0}/{1}, Prefetch {2}): {3}" -f $FpsNum, $FpsDen, $prefetchNote, $avsOutFull)
    Write-AvsTemplateChoice -TemplatePath $GuiTemplatePath -Reason 'StreamTo3D GUI 2D->3D'
    return $avsOutFull
}

function Get-StreamTo3DGuiSkipReason {
    <# Why the last Export-StreamTo3DGuiAvs call returned $null ('' if it did not). #>
    return [string]$script:StreamTo3DGuiSkipReason
}

function Write-AvsTemplateChoice {
    <#
    .SYNOPSIS
      One console line per clip naming the AVS template used and why. The hybrid batch echoes this
      line from the fisheye prepare log (pattern '^AVS template: '), so keep the prefix.
    #>
    param(
        [Parameter(Mandatory = $true)] [string] $TemplatePath,
        [string] $Reason = ''
    )
    $leaf = [System.IO.Path]::GetFileName($TemplatePath)
    $note = if ([string]::IsNullOrWhiteSpace($Reason)) { '' } else { " ($Reason)" }
    Write-Host "AVS template: $leaf$note"
}

# Direct execution (-File / & / Rebuild-StreamTo3DGuiTemplate.cmd): rebuild the template from a GUI output.
# Dot-sourced (.) by the workflows: only the functions above are loaded.
if ($MyInvocation.InvocationName -ne '.') {
    $guiAvs = $StreamTo3DGuiOutputAvs
    if ([string]::IsNullOrWhiteSpace($guiAvs)) {
        Add-Type -AssemblyName System.Windows.Forms
        $owner = New-Object System.Windows.Forms.Form -Property @{ TopMost = $true }
        $dlg = New-Object System.Windows.Forms.OpenFileDialog -Property @{
            Title  = 'Pick the StreamTo3D GUI output .avs to use as the template'
            Filter = 'AviSynth script (*.avs)|*.avs|All files (*.*)|*.*'
        }
        $picked = $dlg.ShowDialog($owner) -eq [System.Windows.Forms.DialogResult]::OK
        $owner.Dispose()
        if (-not $picked) { Write-Host 'No file picked; template unchanged.'; exit 1 }
        $guiAvs = $dlg.FileName
    }
    $exitCode = 0
    try {
        ConvertTo-StreamTo3DGuiTemplate -GuiAvsPath $guiAvs
    } catch {
        Write-Host ("Template not rebuilt (current one kept): {0}" -f $_.Exception.Message) -ForegroundColor Red
        $exitCode = 1
    }
    if (-not $NoPause) { [void](Read-Host 'Press Enter to close') }
    exit $exitCode
}
