#Requires -Version 5.1
<#
.SYNOPSIS
  Remove the hybrid context menu entries added by Install-HybridContextMenu.ps1 (flat / fisheye entries stay).
#>
$ErrorActionPreference = 'Stop'

$sourceMediaExtensions = @(
    '.mp4', '.mkv', '.mov', '.m4v', '.avi', '.wmv', '.ts', '.m2ts', '.webm'
)
foreach ($ext in $sourceMediaExtensions) {
    foreach ($base in @(
        "HKCU:\Software\Classes\$ext",
        "HKCU:\Software\Classes\SystemFileAssociations\$ext"
    )) {
        $shellKey = Join-Path $base 'shell\HybridWorkflowSegments'
        if (Test-Path -LiteralPath $shellKey) {
            Remove-Item -LiteralPath $shellKey -Recurse -Force
            Write-Host "Removed: $shellKey"
        } else {
            Write-Host "Not present (skipped): $shellKey"
        }
    }
}

Write-Host ""
Write-Host 'Done. If Explorer still shows the entry, restart it:'
Write-Host '  Stop-Process -Name explorer -Force; Start-Process explorer'
