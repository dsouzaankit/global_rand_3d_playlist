#Requires -Version 5.1
<#
.SYNOPSIS
  Register the HKCU hybrid context menu: right-click common video types -> Run-HybridContextMenu.ps1
  (auto flat / fisheye / as-is, segments in ...\hybrid).

.NOTES
  Run once per user, no admin. Independent of Install-ContextMenu.ps1 (flat / fisheye entries).
  Uses PowerShell 7 (pwsh.exe) when installed, else powershell.exe.
  The registry command embeds the path of the folder this is run from; re-run after moving the scripts.
  Remove with Uninstall-HybridContextMenu.ps1.
#>
$ErrorActionPreference = 'Stop'

$launcher = Join-Path $PSScriptRoot 'Run-HybridContextMenu.ps1'
if (-not (Test-Path -LiteralPath $launcher -PathType Leaf)) {
    Write-Error "Hybrid launcher not found: $launcher"
    exit 1
}

$shellExe = & { . (Join-Path $PSScriptRoot 'Invoke-LeafFfmpegControl.ps1'); Get-PreferredPowerShellExe }
# %L = long path; Explorer expands it before PowerShell runs.
$command = "`"$shellExe`" -NoProfile -ExecutionPolicy Bypass -File `"$launcher`" -LiteralPath `"%L`""
$label = 'Hybrid (auto flat / fisheye / as-is) -> DLNA segments'

# Keep in sync with Install-ContextMenu.ps1 and Uninstall-HybridContextMenu.ps1.
$sourceMediaExtensions = @(
    '.mp4', '.mkv', '.mov', '.m4v', '.avi', '.wmv', '.ts', '.m2ts', '.webm'
)
foreach ($ext in $sourceMediaExtensions) {
    foreach ($base in @(
        "HKCU:\Software\Classes\$ext",
        "HKCU:\Software\Classes\SystemFileAssociations\$ext"
    )) {
        $shellKey = Join-Path $base 'shell\HybridWorkflowSegments'
        $commandKey = Join-Path $shellKey 'command'
        New-Item -Path $shellKey -Force | Out-Null
        New-Item -Path $commandKey -Force | Out-Null
        Set-ItemProperty -LiteralPath $shellKey -Name '(default)' -Value $label
        Set-ItemProperty -LiteralPath $shellKey -Name 'Position' -Type String -Value 'Top'
        Set-ItemProperty -LiteralPath $commandKey -Name '(default)' -Value $command
        Write-Host "Installed: $shellKey"
    }
}

Write-Host ""
Write-Host "Hybrid: $command"
Write-Host 'Windows 11: look under "Show more options". If the item is missing, restart Explorer:'
Write-Host '  Stop-Process -Name explorer -Force; Start-Process explorer'
