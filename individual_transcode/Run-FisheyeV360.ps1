#Requires -Version 5.1
<#
.SYNOPSIS
  Fisheye v360 mezzanine export (fragmented MP4, playable while encoding).
  Flat = one fisheye eye; SBS = L/R hstack. Defaults: native eye capped at 1920, GPU remap shader if available (else lanczos v360), av1_qsv 50M mezzanine (preset medium).

.EXAMPLE
  .\Run-FisheyeV360.ps1 -LiteralPath "D:\clip.mp4" -DryRun
.EXAMPLE
  .\Run-FisheyeV360.ps1 -LiteralPath "D:\clip.mp4" -DurationSec 120
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string] $LiteralPath,
    [string] $OutputDirectory = '',
    [string] $Ffmpeg = 'ffmpeg',
    [double] $SsSec = 0,
    [int] $DurationSec = 0,
    [int] $FisheyeEyeSize = 0,
    # Largest eye in px; 0 = no cap. 1920 keeps 4K sources near real time (a native 3840 eye ran ~0.37x).
    [int] $FisheyeMaxEyeSize = 1920,
    [double] $FisheyeInputHFov = 90,
    [double] $FisheyeInputVFov = -1,
    [double] $FisheyeOutputHFov = 180,
    [double] $FisheyeOutputVFov = 180,
    [ValidateSet('line', 'cube', 'lanczos')]
    [string] $FisheyeInterp = 'lanczos',
    [string] $FisheyeScaleFlags = 'bicubic',
    [ValidateSet('veryfast', 'faster', 'fast', 'medium', 'slow', 'slower', 'veryslow')]
    # medium: ~1.5x the encode speed of slow (36 -> 53 fps, 1920 eye); pass 2 re-encodes this anyway.
    [string] $FisheyeQsvPreset = 'medium',
    [int] $GlobalQuality = 18,
    [int] $VideoBitrateMbps = 50,
    [double] $FisheyeSharpen = 0,
    [string] $OutputFile = '',
    # Area around each fisheye circle: black (default) | green | red | blue. '' = $env:FISHEYE_BACKGROUND_COLOR, else black.
    # Green / red / blue let a chroma-key player (Quest XR page) show passthrough there.
    [string] $FisheyeBackgroundColor = '',
    # Where the flat->fisheye remap runs: auto | gpu | cpu. '' = $env:FISHEYE_V360_BACKEND, else auto.
    # auto: libplacebo/Vulkan GLSL shader when a capable ffmpeg is found (see -GpuFfmpeg), else CPU v360.
    # gpu: fail if none is found. cpu: always ffmpeg's v360 filter.
    [string] $FisheyeV360Backend = '',
    # ffmpeg with libplacebo + Vulkan (a "full" build) for the GPU remap. '' = $env:FISHEYE_GPU_FFMPEG,
    # else -Ffmpeg if it qualifies, else known installs (StreamFab, Virtual Desktop Streamer).
    [string] $GpuFfmpeg = '',
    [switch] $Background,
    [switch] $ClearOutputOnly,
    [switch] $DryRun
)

$ErrorActionPreference = 'Stop'
$leafFfmpegControlScript = Join-Path $PSScriptRoot 'Invoke-LeafFfmpegControl.ps1'
if (Test-Path -LiteralPath $leafFfmpegControlScript -PathType Leaf) {
    . $leafFfmpegControlScript
}
. (Join-Path $PSScriptRoot 'Resolve-FisheyeBackgroundColor.ps1')
. (Join-Path $PSScriptRoot 'Resolve-VideoEncoder.ps1')
$cpuPlacementScript = Join-Path $PSScriptRoot 'Set-FfmpegCpuPlacement.ps1'
if (Test-Path -LiteralPath $cpuPlacementScript -PathType Leaf) {
    . $cpuPlacementScript
}
$fisheyeBg = Resolve-FisheyeBackgroundColor -Name $FisheyeBackgroundColor

function Format-ProcessArgumentLine {
    param([string[]] $Arguments)
    return ($Arguments | ForEach-Object {
        if ($null -eq $_) { '""' }
        elseif ($_ -match '[\s":+]') { '"' + ($_ -replace '"', '\"') + '"' }
        else { $_ }
    }) -join ' '
}

function Get-DefaultFisheyeMezzanineFileName {
    param([string] $MediaBase)
    return ($MediaBase + '.fisheye.frag.mp4')
}

function Clear-ExistingFisheyeFragOutput {
    param([string] $OutputPath)
    $outFull = [System.IO.Path]::GetFullPath($OutputPath)
    $procs = @(Get-CimInstance Win32_Process -Filter "Name='ffmpeg.exe'" -ErrorAction SilentlyContinue)
    foreach ($proc in $procs) {
        $cmd = [string]$proc.CommandLine
        if ($cmd -and ($cmd -like "*$outFull*" -or $cmd -like "*$([System.IO.Path]::GetFileName($outFull))*")) {
            Write-Host "Stopping ffmpeg pid=$($proc.ProcessId) for overwrite: $outFull"
            Stop-Process -Id $proc.ProcessId -Force -ErrorAction SilentlyContinue
        }
    }
    Start-Sleep -Milliseconds 300
    if (Test-Path -LiteralPath $outFull -PathType Leaf) {
        try {
            Remove-Item -LiteralPath $outFull -Force
            Write-Host "Removed existing fragmented output (overwrite): $outFull"
        } catch {
            Write-Warning "Could not remove existing fragmented output (close players/transcode using it): $outFull ($_)"
            throw
        }
    }
}

function Get-FfprobeExePath {
    param([string] $FfmpegExe)
    $dir = [System.IO.Path]::GetDirectoryName($FfmpegExe)
    $candidate = Join-Path $dir 'ffprobe.exe'
    if (Test-Path -LiteralPath $candidate) { return $candidate }
    $cmd = Get-Command ffprobe -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    return $null
}

function Get-VideoStreamDimensions {
    param([string] $MediaPath, [string] $FfprobeExe)
    $raw = & $FfprobeExe -v error -select_streams v:0 -show_entries stream=width,height `
        -of csv=p=0:s=x -- $MediaPath 2>$null
    if ($null -eq $raw) { return $null }
    $s = ([string]$raw).Trim()
    if ($s -notmatch '^(\d+)x(\d+)$') { return $null }
    $w = [int]$Matches[1]; $h = [int]$Matches[2]
    if ($w -le 0 -or $h -le 0) { return $null }
    return @{ Width = $w; Height = $h }
}

function Get-VideoFrameRateArg {
    param([string] $MediaPath, [string] $FfprobeExe)
    if (-not $FfprobeExe -or [string]::IsNullOrWhiteSpace($MediaPath)) { return $null }
    $raw = & $FfprobeExe -v error -select_streams v:0 -show_entries stream=avg_frame_rate `
        -of default=noprint_wrappers=1:nokey=1 -- $MediaPath 2>$null
    $s = if ($null -eq $raw) { '' } else { ([string]$raw).Trim() }
    if ($s -eq '' -or $s -eq '0/0' -or $s -eq 'N/A') {
        $raw = & $FfprobeExe -v error -select_streams v:0 -show_entries stream=r_frame_rate `
            -of default=noprint_wrappers=1:nokey=1 -- $MediaPath 2>$null
        $s = if ($null -eq $raw) { '' } else { ([string]$raw).Trim() }
    }
    if ($s -eq '' -or $s -eq '0/0' -or $s -eq 'N/A') { return $null }
    if ($s -match '^(\d+)/(\d+)$') {
        $num = [int64]$Matches[1]; $den = [int64]$Matches[2]
        if ($num -le 0 -or $den -le 0) { return $null }
        $fps = [double]$num / [double]$den
        if ($fps -gt 0) {
            return $fps.ToString('0.######', [Globalization.CultureInfo]::InvariantCulture)
        }
        return $null
    }
    $fps = 0.0
    if ([double]::TryParse($s, [System.Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref]$fps) `
        -and $fps -gt 0) {
        return $fps.ToString('0.######', [Globalization.CultureInfo]::InvariantCulture)
    }
    return $null
}

function ConvertTo-QsvSupportedFrameRateArg {
    param([string] $FpsArg)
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
        [int] $EyeSize, [int] $PerEyeW, [int] $PerEyeH,
        [double] $SharpenAmount, [string] $V360Filter, [string] $ScaleFlags = 'bicubic'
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

function Get-FisheyeFilterComplex {
    param(
        [int] $EyeSize, [int] $PerEyeW, [int] $PerEyeH,
        [double] $InputHFov, [double] $InputVFov,
        [double] $OutputHFov, [double] $OutputVFov,
        [string] $Interp = 'lanczos', [double] $SharpenAmount = 0, [string] $ScaleFlags = 'bicubic',
        [string] $BackgroundColor = 'black',
        [switch] $FlatSource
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
    if ($FlatSource) {
        return "color=c=${BackgroundColor}:s=${EyeSize}x${EyeSize}[bg];" +
            "[0:v]${flatChain}[fg];[bg][fg]overlay=shortest=1,format=nv12[outv]"
    }
    return "color=c=${BackgroundColor}:s=${EyeSize}x${EyeSize}[bgl];color=c=${BackgroundColor}:s=${EyeSize}x${EyeSize}[bgr];" +
        "[0:v]crop=iw/2:ih:0:0[lflat];[0:v]crop=iw/2:ih:iw/2:0[rflat];" +
        "[lflat]${flatChain}[fgl];[bgl][fgl]overlay=shortest=1[lout];" +
        "[rflat]${flatChain}[fgr];[bgr][fgr]overlay=shortest=1[rout];" +
        "[lout][rout]hstack=inputs=2,format=nv12[outv]"
}

function Test-FfmpegGpuV360Capable {
    # libplacebo filter present, Vulkan device opens (run one frame), and AviSynth demuxer when the input is .avs.
    param([string] $Exe, [switch] $NeedAvisynth)
    if ([string]::IsNullOrWhiteSpace($Exe) -or -not (Test-Path -LiteralPath $Exe -PathType Leaf)) { return $false }
    try {
        $filters = (& $Exe -hide_banner -filters 2>$null) -join "`n"
        if ($filters -notmatch '\slibplacebo\s') { return $false }
        if ($NeedAvisynth) {
            $demuxers = (& $Exe -hide_banner -demuxers 2>$null) -join "`n"
            if ($demuxers -notmatch '\savisynth\s') { return $false }
        }
        $null = & $Exe -hide_banner -v error -nostdin -init_hw_device vulkan=vk -filter_hw_device vk `
            -f lavfi -i 'color=black:s=64x64:d=0.1' -frames:v 1 `
            -vf 'format=yuv420p,hwupload,libplacebo=w=64:h=64:format=nv12,hwdownload,format=nv12' -f null - 2>$null
        return ($LASTEXITCODE -eq 0)
    } catch {
        return $false
    }
}

function Resolve-GpuV360Ffmpeg {
    param([string] $Preferred, [string] $DefaultFfmpeg, [switch] $NeedAvisynth)
    $candidates = [System.Collections.Generic.List[string]]::new()
    foreach ($c in @($Preferred, $env:FISHEYE_GPU_FFMPEG, $DefaultFfmpeg,
            (Join-Path $env:ProgramFiles 'StreamFab\StreamFab\ffmpeg.exe'),
            (Join-Path $env:ProgramFiles 'Virtual Desktop Streamer\ffmpeg.exe'))) {
        if ([string]::IsNullOrWhiteSpace($c)) { continue }
        $full = [System.IO.Path]::GetFullPath($c)
        if (-not $candidates.Contains($full)) { $candidates.Add($full) }
    }
    foreach ($c in $candidates) {
        if (Test-FfmpegGpuV360Capable -Exe $c -NeedAvisynth:$NeedAvisynth) { return $c }
    }
    return $null
}

function New-FisheyeGpuShader {
    # mpv/libplacebo user shader: port of v360 input=flat output=fisheye (fisheye_to_xyz + xyz_to_flat).
    # Hooks SCALED (display-referred RGB, after libplacebo has resized the source to the output size), so
    # the remap is ~1:1 and plain bilinear sampling is enough. SBS: each output half samples its input half.
    param(
        [string] $Path, [switch] $Sbs,
        [double] $InputHFov, [double] $InputVFov,
        [double] $OutputHFov, [double] $OutputVFov,
        [string] $BackgroundHex = '000000'
    )
    $inv = [Globalization.CultureInfo]::InvariantCulture
    $f = { param([double] $v) $v.ToString('0.0#########', $inv) }
    $hex = $BackgroundHex.TrimStart('#')
    $bg = @(0, 2, 4 | ForEach-Object { & $f ([Convert]::ToInt32($hex.Substring($_, 2), 16) / 255.0) }) -join ', '
    $sbsDefine = if ($Sbs) { '1' } else { '0' }
    $tanH = [Math]::Tan([Math]::Min($InputHFov, 359.0) * [Math]::PI / 360.0)
    $tanV = [Math]::Tan([Math]::Min($InputVFov, 359.0) * [Math]::PI / 360.0)
    $glsl = @"
//!HOOK SCALED
//!BIND HOOKED
//!DESC flat to fisheye (v360 port, 3d_playlist_local)
#define SBS $sbsDefine
const vec2 OFOV = vec2($(& $f ($OutputHFov / 180.0)), $(& $f ($OutputVFov / 180.0)));
const vec2 ITAN = vec2($(& $f $tanH), $(& $f $tanV));
const vec4 BG = vec4($bg, 1.0);
vec4 hook() {
    vec2 pos = HOOKED_pos;
    float side = 0.0;
#if SBS
    side = step(0.5, pos.x);
    pos.x = pos.x * 2.0 - side;
#endif
    vec2 f = (pos * 2.0 - 1.0) * OFOV;
    float r = length(f);
    float th = 1.5707963 * (1.0 - r);
    float s = sin(th);
    if (s <= 0.0) return BG;
    vec2 dir = r > 1e-6 ? f / r : vec2(0.0);
    vec2 uv = dir * (cos(th) / s) / ITAN;
    if (any(greaterThan(abs(uv), vec2(1.0)))) return BG;
    uv = uv * 0.5 + 0.5;
#if SBS
    float hp = 0.5 * HOOKED_pt.x;
    uv.x = clamp((uv.x + side) * 0.5, side * 0.5 + hp, side * 0.5 + 0.5 - hp);
#endif
    return HOOKED_tex(uv);
}
"@
    [System.IO.File]::WriteAllText($Path, $glsl.Replace("`r`n", "`n"), [System.Text.UTF8Encoding]::new($false))
}

function Get-FisheyeGpuFilterComplex {
    param([int] $EyeSize, [switch] $Sbs, [string] $ShaderPath, [double] $SharpenAmount = 0)
    $inv = [Globalization.CultureInfo]::InvariantCulture
    $w = if ($Sbs) { 2 * $EyeSize } else { $EyeSize }
    $pre = ''
    if ($SharpenAmount -gt 0) { $pre = "unsharp=3:3:$($SharpenAmount.ToString('0.###', $inv)):3:3:0.0," }
    # Filtergraph path: forward slashes, ':' escaped, whole value single-quoted.
    $p = ([System.IO.Path]::GetFullPath($ShaderPath) -replace '\\', '/') -replace ':', '\:'
    # sigmoid / linear-light scaling off and no dithering: otherwise the shader's background and colors
    # land in a different light space and come out off (black -> Y=3, shifted saturated colors).
    # No hwupload: libplacebo takes Vulkan frames (GPU decode) as they are and uploads software frames
    # itself (CPU decode fallback, .avs input, unsharp prefilter).
    return "[0:v]${pre}" +
        "libplacebo=w=${w}:h=${EyeSize}:format=nv12:sigmoid=0:disable_linear=1:dithering=none:custom_shader_path='$p'," +
        "hwdownload,format=nv12,setsar=1[outv]"
}

function Resolve-FisheyeTranscodeSettings {
    param(
        [string] $AvsPath, [string] $FfprobeExe,
        [int] $RequestedEyeSize, [int] $MaxEyeSize,
        [double] $InputHFov, [double] $InputVFov,
        [double] $OutputHFov, [double] $OutputVFov
    )
    $maxEyeCap = 3840
    $perEyeW = 0; $perEyeH = 0; $dims = $null
    if ($FfprobeExe -and -not [string]::IsNullOrWhiteSpace($AvsPath)) {
        $dims = Get-VideoStreamDimensions -MediaPath $AvsPath -FfprobeExe $FfprobeExe
    }
    $isSbs = $false
    if ($null -ne $dims -and $dims.Height -gt 0) {
        $isSbs = ([double]$dims.Width / [double]$dims.Height) -ge 2.8
    }
    if ($null -ne $dims) {
        $perEyeW = if ($isSbs) { [int][Math]::Floor($dims.Width / 2.0) } else { [int]$dims.Width }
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
    $ih = $InputHFov; $iv = $InputVFov
    if ($iv -lt 0 -and $perEyeW -gt 0 -and $perEyeH -gt 0) {
        $iv = $ih * ([double]$perEyeH / [double]$perEyeW)
    } elseif ($iv -lt 0) { $iv = 56 }
    return @{
        EyeSize = [int]$eyeSize; InputHFov = [double]$ih; InputVFov = [double]$iv
        OutputHFov = [double]$OutputHFov; OutputVFov = [double]$OutputVFov
        SbsWidth = if ($null -ne $dims) { $dims.Width } else { 0 }
        SbsHeight = if ($null -ne $dims) { $dims.Height } else { 0 }
        PerEyeW = $perEyeW; PerEyeH = $perEyeH; NativeEye = $nativeEye; IsSbs = $isSbs
    }
}

$fullInput = [System.IO.Path]::GetFullPath($LiteralPath)
if (-not (Test-Path -LiteralPath $fullInput)) { throw "Input not found: $fullInput" }
if ([string]::IsNullOrWhiteSpace($OutputDirectory)) {
    $OutputDirectory = [System.IO.Path]::GetDirectoryName($fullInput)
}
$inputExt = [System.IO.Path]::GetExtension($fullInput).ToLowerInvariant()
# Keep in sync with Run-V360PrepareFisheye / Install-ContextMenu media extensions (+ .avs).
$allowedInputExt = @('.avs', '.mp4', '.mkv', '.mov', '.m4v', '.avi', '.wmv', '.ts', '.m2ts', '.webm')
if ($inputExt -notin $allowedInputExt) {
    throw "Input must be .avs (StreamTo3D SBS) or a video file ($(($allowedInputExt | Where-Object { $_ -ne '.avs' }) -join '/'))."
}

$ffmpegExe = $null
if (Get-Command Resolve-FfmpegExecutable -ErrorAction SilentlyContinue) {
    $ffmpegExe = Resolve-FfmpegExecutable -Ffmpeg $Ffmpeg
} elseif ([System.IO.Path]::IsPathRooted($Ffmpeg) -and (Test-Path -LiteralPath $Ffmpeg -PathType Leaf)) {
    $ffmpegExe = [System.IO.Path]::GetFullPath($Ffmpeg)
} else {
    $cmd = Get-Command $Ffmpeg -ErrorAction SilentlyContinue
    if ($cmd) { $ffmpegExe = $cmd.Source }
}
if (-not $ffmpegExe) { throw "ffmpeg not found: $Ffmpeg (Explorer PATH often omits user installs)" }
$ffprobeExe = Get-FfprobeExePath $ffmpegExe

$outDir = [System.IO.Path]::GetFullPath($OutputDirectory)
# Guard: New-Item -ItemType Directory on a drive root (e.g. L:\ for L:\clip.mp4) throws "path is not of a legal form".
if (-not (Test-Path -LiteralPath $outDir -PathType Container)) {
    New-Item -ItemType Directory -Path $outDir -Force | Out-Null
}
$base = [System.IO.Path]::GetFileNameWithoutExtension($fullInput)
if ($base.EndsWith('.mp4', [StringComparison]::OrdinalIgnoreCase)) {
    $base = [System.IO.Path]::GetFileNameWithoutExtension($base)
}
if ($base.EndsWith('.faststart', [StringComparison]::OrdinalIgnoreCase)) {
    $base = $base.Substring(0, $base.Length - '.faststart'.Length)
}
$outFile = if (-not [string]::IsNullOrWhiteSpace($OutputFile)) {
    [System.IO.Path]::GetFullPath($OutputFile)
} else {
    Join-Path $outDir (Get-DefaultFisheyeMezzanineFileName -MediaBase $base)
}
$outFileDir = [System.IO.Path]::GetDirectoryName($outFile)
if (-not (Test-Path -LiteralPath $outFileDir)) {
    New-Item -ItemType Directory -Path $outFileDir -Force | Out-Null
}

if ($ClearOutputOnly) {
    Clear-ExistingFisheyeFragOutput -OutputPath $outFile
    exit 0
}

$eyeCap = if ($FisheyeMaxEyeSize -ge 256) { $FisheyeMaxEyeSize } else { 0 }
$settings = Resolve-FisheyeTranscodeSettings -AvsPath $fullInput -FfprobeExe $ffprobeExe `
    -RequestedEyeSize $FisheyeEyeSize -MaxEyeSize $eyeCap `
    -InputHFov $FisheyeInputHFov -InputVFov $FisheyeInputVFov `
    -OutputHFov $FisheyeOutputHFov -OutputVFov $FisheyeOutputVFov
$filter = Get-FisheyeFilterComplex -EyeSize $settings.EyeSize `
    -PerEyeW $settings.PerEyeW -PerEyeH $settings.PerEyeH `
    -InputHFov $settings.InputHFov -InputVFov $settings.InputVFov `
    -OutputHFov $settings.OutputHFov -OutputVFov $settings.OutputVFov `
    -Interp $FisheyeInterp -SharpenAmount $FisheyeSharpen -ScaleFlags $FisheyeScaleFlags `
    -BackgroundColor $fisheyeBg.Ffmpeg -FlatSource:(-not $settings.IsSbs)

$backend = $FisheyeV360Backend
if ([string]::IsNullOrWhiteSpace($backend)) { $backend = $env:FISHEYE_V360_BACKEND }
if ([string]::IsNullOrWhiteSpace($backend)) { $backend = 'auto' }
$backend = $backend.Trim().ToLowerInvariant()
if ($backend -notin @('auto', 'gpu', 'cpu')) {
    Write-Warning "FisheyeV360Backend '$backend' is not auto/gpu/cpu - using auto."
    $backend = 'auto'
}
$encodeFfmpeg = $ffmpegExe
$hwInitArgs = @()
$v360Where = 'CPU v360'
if ($backend -ne 'cpu') {
    $gpuExe = Resolve-GpuV360Ffmpeg -Preferred $GpuFfmpeg -DefaultFfmpeg $ffmpegExe -NeedAvisynth:($inputExt -eq '.avs')
    if ($gpuExe) {
        # Shader name is a hash of the output path, so the clip name does not show up in %TEMP%.
        $shaderDir = Join-Path $env:TEMP '3d_playlist_local_fisheye_shaders'
        if (-not (Test-Path -LiteralPath $shaderDir)) { New-Item -ItemType Directory -Path $shaderDir -Force | Out-Null }
        Get-ChildItem -LiteralPath $shaderDir -Filter '*.glsl' -ErrorAction SilentlyContinue |
            Where-Object { $_.LastWriteTime -lt (Get-Date).AddDays(-2) } | Remove-Item -Force -ErrorAction SilentlyContinue
        $sha = [System.Security.Cryptography.SHA256]::Create()
        try {
            $hash = -join ($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($outFile.ToLowerInvariant()))[0..7] |
                ForEach-Object { $_.ToString('x2') })
        } finally { $sha.Dispose() }
        $shaderPath = Join-Path $shaderDir "$hash.glsl"
        New-FisheyeGpuShader -Path $shaderPath -Sbs:$settings.IsSbs `
            -InputHFov $settings.InputHFov -InputVFov $settings.InputVFov `
            -OutputHFov $settings.OutputHFov -OutputVFov $settings.OutputVFov `
            -BackgroundHex ($fisheyeBg.Ffmpeg -replace '^0x', '')
        $filter = Get-FisheyeGpuFilterComplex -EyeSize $settings.EyeSize -Sbs:$settings.IsSbs `
            -ShaderPath $shaderPath -SharpenAmount $FisheyeSharpen
        $encodeFfmpeg = $gpuExe
        $hwInitArgs = @('-init_hw_device', 'vulkan=vk', '-filter_hw_device', 'vk')
        # Optional GPU decode (Vulkan video) on the same device: FISHEYE_GPU_DECODE=1. Off by default.
        # Alone it cuts pass-1 CPU 4x (4K H.264: 0.60 -> 0.14 CPU-s per media-s), but beside pass 2 on a
        # Core Ultra 7 258V (CPU + iGPU share one power budget) it made pass 2 slower: 1.02x -> 0.90x
        # uncapped, 0.97x -> 0.85x with pass 1 capped at 1.5x. May help on a PC with a discrete GPU.
        # Codecs the GPU cannot decode (e.g. VP9 here) fall back to software decode inside ffmpeg.
        # Not for .avs (AviSynth hands over decoded frames).
        $decodeWhere = 'CPU decode'
        if ($inputExt -ne '.avs' -and $env:FISHEYE_GPU_DECODE -eq '1') {
            $hwInitArgs += @('-hwaccel', 'vulkan', '-hwaccel_device', 'vk')
            if ($FisheyeSharpen -gt 0) {
                $decodeWhere = 'GPU decode, frames copied back for unsharp'
            } else {
                $hwInitArgs += @('-hwaccel_output_format', 'vulkan')
                $decodeWhere = 'GPU decode, frames stay on GPU'
            }
        }
        $v360Where = "GPU shader (libplacebo/Vulkan via $gpuExe; $decodeWhere)"
    } elseif ($backend -eq 'gpu') {
        throw ("FisheyeV360Backend=gpu but no ffmpeg with libplacebo + a working Vulkan device" +
            $(if ($inputExt -eq '.avs') { ' + AviSynth' } else { '' }) + " was found. Pass -GpuFfmpeg or set FISHEYE_GPU_FFMPEG.")
    } else {
        $v360Where = 'CPU v360 (no ffmpeg with libplacebo/Vulkan found)'
    }
}
Write-Host "Fisheye remap: $v360Where"
$sourceFpsRaw = Get-VideoFrameRateArg -MediaPath $fullInput -FfprobeExe $ffprobeExe
$sourceFpsArg = ConvertTo-QsvSupportedFrameRateArg -FpsArg $sourceFpsRaw
if ([string]::IsNullOrWhiteSpace($sourceFpsArg)) {
    $sourceFpsArg = '30'
    Write-Warning 'QSV CFR: could not probe fps; using -r 30 (av1_qsv requires integer CFR).'
} elseif (-not [string]::IsNullOrWhiteSpace($sourceFpsRaw) -and $sourceFpsRaw -ne $sourceFpsArg) {
    Write-Host "QSV CFR: source $sourceFpsRaw fps -> -r $sourceFpsArg (av1_qsv rejects NTSC 23.976/29.97/59.94)."
}
$layout = if ($settings.IsSbs) { 'SBS L/R' } else { 'flat -> single fisheye eye' }
$mbps = $VideoBitrateMbps
if ($mbps -lt 1) { throw "VideoBitrateMbps must be >= 1 (got $VideoBitrateMbps)." }
$bufMbps = [Math]::Min(100, $mbps * 2)
$videoEncoder = Resolve-FfmpegVideoEncoder -Ffmpeg $encodeFfmpeg
$fpsNote = if ($sourceFpsArg) { " fps=$sourceFpsArg" } else { '' }
Write-Host ("Fisheye v360: {0} {1}x{2} -> eye {3}; mezzanine={9} preset={4} gq={5} VBR ~{6}M{7}; fragmented MP4; out {8}" -f `
    $layout, $settings.SbsWidth, $settings.SbsHeight, $settings.EyeSize, `
    $FisheyeQsvPreset, $GlobalQuality, $mbps, $fpsNote, $outFile, $videoEncoder)
Write-Host ("Fisheye background: {0} ({1}, from {2})" -f $fisheyeBg.Name, $fisheyeBg.Css, $fisheyeBg.Source)

$inv = [Globalization.CultureInfo]::InvariantCulture
$ssFmt = $SsSec.ToString('0.######', $inv)
$argList = @(
    '-hide_banner', '-y', '-nostdin',
    '-ss', $ssFmt,
    '-fflags', '+genpts+discardcorrupt',
    '-err_detect', 'ignore_err',
    '-filter_complex_threads', '0'
)
$argList += $hwInitArgs
$argList += @(
    '-i', $fullInput,
    '-filter_complex', $filter,
    '-map', '[outv]',
    '-map', '0:a?'
)
$argList += Get-FfmpegVideoEncodeArgs -Encoder $videoEncoder -RateControl vbr -Preset $FisheyeQsvPreset `
    -GlobalQuality $GlobalQuality -Gop 60 -BitrateMbps $mbps -BufsizeMbps $bufMbps
$argList += @(
    '-c:a', 'aac',
    '-b:a', '192k',
    '-ar', '48000',
    '-movflags', '+frag_keyframe+empty_moov+default_base_moof',
    '-flush_packets', '1'
)
if ($sourceFpsArg) {
    $argList += @('-r', $sourceFpsArg)
}
if ($DurationSec -gt 0) {
    $argList += @('-t', [string]$DurationSec)
}
$argList += $outFile

$commandLine = (@($encodeFfmpeg) + $argList | ForEach-Object {
    if ($_ -match '[\s"]') { '"' + ($_ -replace '"', '\"') + '"' } else { $_ }
}) -join ' '
Write-Host "FFmpeg command: $commandLine"

if ($DryRun) { return }

Clear-ExistingFisheyeFragOutput -OutputPath $outFile

$logDir = Join-Path ([System.IO.Path]::GetDirectoryName($outFile)) 'logs'
if (-not (Test-Path -LiteralPath $logDir)) {
    New-Item -ItemType Directory -Path $logDir -Force | Out-Null
}
$logStem = [System.IO.Path]::GetFileNameWithoutExtension($outFile) + '_v360'
$logOut = Join-Path $logDir ($logStem + '.stdout.log')
$logErr = Join-Path $logDir ($logStem + '.stderr.log')
$stdinEmpty = Join-Path $env:TEMP '3d_playlist_local_ffmpeg_stdin.empty'
if (-not (Test-Path -LiteralPath $stdinEmpty -PathType Leaf)) {
    [System.IO.File]::WriteAllBytes($stdinEmpty, [byte[]]@())
}

if ($Background) {
    $p = Start-Process -FilePath $encodeFfmpeg -ArgumentList (Format-ProcessArgumentLine $argList) -NoNewWindow -PassThru `
        -RedirectStandardInput $stdinEmpty `
        -RedirectStandardOutput $logOut -RedirectStandardError $logErr
    # EcoQoS off, same as pass 2 (Set-FfmpegCpuPlacement.ps1).
    if (Get-Command Set-FfmpegCpuPlacement -ErrorAction SilentlyContinue) {
        Set-FfmpegCpuPlacement -Process $p -Label 'pass-1 mezzanine'
    }
    Write-Host "V360 ffmpeg started pid=$($p.Id) -> $outFile"
    Write-Host "V360 ffmpeg logs: $logErr"
    exit 0
}
$p = Start-Process -FilePath $encodeFfmpeg -ArgumentList (Format-ProcessArgumentLine $argList) -NoNewWindow -PassThru `
    -RedirectStandardInput $stdinEmpty `
    -RedirectStandardOutput $logOut -RedirectStandardError $logErr
$null = $p.Handle  # open the handle now, or ExitCode can read empty after WaitForExit
if (Get-Command Set-FfmpegCpuPlacement -ErrorAction SilentlyContinue) {
    Set-FfmpegCpuPlacement -Process $p -Label 'pass-1 mezzanine'
}
$p.WaitForExit()
Write-Host "FFmpeg exit code: $($p.ExitCode)"
exit $p.ExitCode
