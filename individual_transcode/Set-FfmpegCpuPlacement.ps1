<#
.SYNOPSIS
  Stop Windows from power-throttling a CPU-heavy ffmpeg (EcoQoS), on any Windows PC.

.DESCRIPTION
  Dot-sourced by Run-TranscodeFfmpeg.ps1 (flat DLNA + fisheye pass-2 segment exports) and
  Run-FisheyeV360.ps1 (pass-1 mezzanine). Call Set-FfmpegCpuPlacement -Process $p right after Start-Process.

  Why: StreamTo3D's AviSynth filters run inside the segment-export ffmpeg and are CPU-only. Under the
  "Balanced" power plan Windows treated that ffmpeg as throttleable background work and, on a hybrid
  Core Ultra 7 258V (4 P + 4 LP-E), kept it on the 4 E-cores at 100% with the P-cores idle: 0.50x.
  Opting the process out of execution-speed throttling lets the scheduler use every core; together with
  Prefetch = logical CPU count (StreamTo3DGuiTemplate.ps1) pass 2 ran 1.09x at 100% CPU.
  Pinning to the P-cores was tested and is slower (0.80x: it leaves the E-cores idle), so affinity is
  never changed.

  The call is per process (no system setting changes) and works on any CPU; on Windows without the API
  (pre-Windows 10 1709) it does nothing. Mode: -Mode, else $env:FFMPEG_CPU_PLACEMENT, else highqos.
    highqos = opt out of EcoQoS (default)
    off     = change nothing
  ('auto' is accepted as highqos.) Failures are warnings, never errors.
#>

function Initialize-FfmpegCpuPlacementNative {
    if (([System.Management.Automation.PSTypeName]'FfmpegCpuPlacementNative').Type) { return $true }
    try {
        Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class FfmpegCpuPlacementNative {
    [StructLayout(LayoutKind.Sequential)]
    struct PowerThrottlingState { public uint Version; public uint ControlMask; public uint StateMask; }
    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool SetProcessInformation(IntPtr process, int infoClass, ref PowerThrottlingState info, int size);

    // ProcessPowerThrottling = 4; PROCESS_POWER_THROTTLING_EXECUTION_SPEED = 1. Control 1 + State 0 = never throttle.
    public static bool OptOutOfEcoQos(IntPtr process) {
        var s = new PowerThrottlingState { Version = 1, ControlMask = 1, StateMask = 0 };
        return SetProcessInformation(process, 4, ref s, Marshal.SizeOf(typeof(PowerThrottlingState)));
    }
}
'@ -ErrorAction Stop
        return $true
    } catch {
        Write-Warning "CPU placement: native helper unavailable ($($_.Exception.Message)); leaving ffmpeg as started."
        return $false
    }
}

function Set-FfmpegCpuPlacement {
    param(
        [Parameter(Mandatory = $true)] [System.Diagnostics.Process] $Process,
        [string] $Mode = '',
        [string] $Label = 'ffmpeg'
    )
    $m = $Mode
    if ([string]::IsNullOrWhiteSpace($m)) { $m = $env:FFMPEG_CPU_PLACEMENT }
    if ([string]::IsNullOrWhiteSpace($m)) { $m = 'highqos' }
    $m = $m.Trim().ToLowerInvariant()
    if ($m -eq 'auto') { $m = 'highqos' }
    if ($m -notin @('highqos', 'off')) {
        Write-Warning "CPU placement: '$m' is not highqos/off - using highqos."
        $m = 'highqos'
    }
    if ($m -eq 'off') { return }
    try {
        if ($Process.HasExited) { return }
        if (-not (Initialize-FfmpegCpuPlacementNative)) { return }
        if ([FfmpegCpuPlacementNative]::OptOutOfEcoQos($Process.Handle)) {
            Write-Host ("CPU placement ({0}, pid {1}): EcoQoS off, all {2} logical CPUs available" -f $Label, $Process.Id, [Environment]::ProcessorCount)
        } else {
            Write-Warning ("CPU placement ({0}, pid {1}): EcoQoS opt-out failed (Win32 error {2}); running as started." -f `
                $Label, $Process.Id, [Runtime.InteropServices.Marshal]::GetLastWin32Error())
        }
    } catch {
        Write-Warning "CPU placement ($Label pid $($Process.Id)): $($_.Exception.Message)"
    }
}
