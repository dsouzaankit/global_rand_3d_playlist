<#
.SYNOPSIS
  Pick a video encoder that works on this PC, and its ffmpeg arguments.

.DESCRIPTION
  Dot-sourced by Run-TranscodeFfmpeg.ps1, Run-FisheyeV360.ps1 and selective_stdize.ps1.
  An encoder listed by "ffmpeg -encoders" may still have no hardware behind it, so each candidate is
  tested with a 2-frame encode. Order (first that works):
    av1 : av1_qsv (Intel), av1_nvenc (NVIDIA), av1_amf (AMD), then hevc_qsv, hevc_nvenc, hevc_amf, libx264
    hevc: hevc_qsv, hevc_nvenc, hevc_amf, libx264
  The av1_qsv arguments are the ones the workflows were tuned with; the others are the nearest equivalents.
  Pin one with $env:FFMPEG_VIDEO_ENCODER (any name above). The choice is remembered for child processes
  in $env:PLAYLIST_VIDEO_ENCODER_CACHE (this process tree only).
#>

$script:VideoEncoderOrder = @{
    av1  = @('av1_qsv', 'av1_nvenc', 'av1_amf', 'hevc_qsv', 'hevc_nvenc', 'hevc_amf', 'libx264')
    hevc = @('hevc_qsv', 'hevc_nvenc', 'hevc_amf', 'libx264')
}

function Test-FfmpegVideoEncoder {
    param([Parameter(Mandatory = $true)][string] $Ffmpeg, [Parameter(Mandatory = $true)][string] $Encoder)
    $ErrorActionPreference = 'Continue'
    try {
        $null = & $Ffmpeg -hide_banner -v error -nostdin -f lavfi -i 'color=black:s=640x360:r=30' `
            -frames:v 2 -pix_fmt nv12 -c:v $Encoder -f null - 2>$null
        return ($LASTEXITCODE -eq 0)
    } catch {
        return $false
    }
}

function Resolve-FfmpegVideoEncoder {
    param(
        [Parameter(Mandatory = $true)][string] $Ffmpeg,
        [ValidateSet('av1', 'hevc')][string] $Family = 'av1'
    )
    $order = $script:VideoEncoderOrder[$Family]
    $pinned = ([string]$env:FFMPEG_VIDEO_ENCODER).Trim().ToLowerInvariant()
    if ($pinned) {
        if ($order -contains $pinned) { return $pinned }
        # An AV1 pin does not apply to the HEVC-only standardize step; say so only for unknown names.
        if ($script:VideoEncoderOrder.av1 -notcontains $pinned) {
            Write-Warning "FFMPEG_VIDEO_ENCODER '$pinned' is not one of: $($order -join ', ') - choosing automatically."
        }
    }

    $key = "$Family|$Ffmpeg|"
    foreach ($entry in ([string]$env:PLAYLIST_VIDEO_ENCODER_CACHE -split ';')) {
        if ($entry.StartsWith($key, [StringComparison]::OrdinalIgnoreCase)) { return $entry.Substring($key.Length) }
    }

    foreach ($enc in $order) {
        if (-not (Test-FfmpegVideoEncoder -Ffmpeg $Ffmpeg -Encoder $enc)) { continue }
        if ($enc -ne $order[0]) {
            Write-Warning "Video encoder: $($order[0]) does not work on this PC; using $enc."
        }
        if ($enc -eq 'libx264') {
            Write-Warning 'No hardware encoder found: libx264 runs on the CPU and may be slower than realtime.'
        }
        $env:PLAYLIST_VIDEO_ENCODER_CACHE = (@($env:PLAYLIST_VIDEO_ENCODER_CACHE, "$key$enc") | Where-Object { $_ }) -join ';'
        return $enc
    }
    # Nothing passed the test: keep the first choice so ffmpeg reports the real error in the log.
    Write-Warning "No working video encoder found with $Ffmpeg; trying $($order[0])."
    return $order[0]
}

function Get-FfmpegVideoEncodeArgs {
    <#
    .SYNOPSIS
      '-c:v ...' arguments for one encoder. -Preset takes the QSV names (veryfast .. veryslow).
    #>
    param(
        [Parameter(Mandatory = $true)][string] $Encoder,
        [ValidateSet('cbr', 'vbr')][string] $RateControl = 'vbr',
        [string] $Preset = 'medium',
        [Parameter(Mandatory = $true)][int] $BitrateMbps,
        [int] $MaxrateMbps = 0,
        [int] $BufsizeMbps = 0,
        [int] $GlobalQuality = 0,
        [int] $Gop = 0
    )
    if ($MaxrateMbps -le 0) { $MaxrateMbps = $BitrateMbps }
    $rate = @('-b:v', "${BitrateMbps}M", '-maxrate', "${MaxrateMbps}M")
    if ($BufsizeMbps -gt 0) { $rate += @('-bufsize', "${BufsizeMbps}M") }
    $gopArgs = if ($Gop -gt 0) { @('-g', [string]$Gop) } else { @() }

    if ($Encoder -like '*_qsv') {
        $quality = if ($GlobalQuality -gt 0) { @('-global_quality', [string]$GlobalQuality) } else { @() }
        # '-rc' is only what the av1_qsv command lines always carried; QSV picks CBR/VBR from the bitrates.
        $rc = if ($Encoder -eq 'av1_qsv') { @('-rc', $RateControl) } else { @() }
        return @('-c:v', $Encoder, '-preset', $Preset) + $quality + $gopArgs + $rc + $rate
    }
    if ($Encoder -like '*_nvenc') {
        $p = switch ($Preset) {
            'veryfast' { 'p2' } 'faster' { 'p3' } 'fast' { 'p4' } 'medium' { 'p4' }
            'slow' { 'p5' } 'slower' { 'p6' } 'veryslow' { 'p7' } default { 'p4' }
        }
        return @('-c:v', $Encoder, '-preset', $p) + $gopArgs + @('-rc', $RateControl) + $rate
    }
    if ($Encoder -like '*_amf') {
        $q = switch -Regex ($Preset) { 'fast' { 'speed' } '^medium$' { 'balanced' } default { 'quality' } }
        $rc = if ($RateControl -eq 'cbr') { 'cbr' } else { 'vbr_peak' }
        return @('-c:v', $Encoder, '-quality', $q) + $gopArgs + @('-rc', $rc) + $rate
    }
    # libx264: speed first, the segments are written at viewing pace. A VBV buffer is needed for maxrate.
    if ($BufsizeMbps -le 0) { $rate += @('-bufsize', "$($MaxrateMbps * 2)M") }
    return @('-c:v', $Encoder, '-preset', 'veryfast') + $gopArgs + $rate
}
