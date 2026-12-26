#Requires -Version 5.1
# Shared path helpers. The scripts root (folder with 3d_playlist_local\, AutoHotkey\, setup_venv.bat) can be on
# any drive: found by 3d_playlist_local's Resolve-AllScriptsRoot.ps1 (lookup order: 3d_playlist_local\Readme.txt).

$script:RandProjectRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
# Sibling 3d_playlist_local first, else this project's synced copy.
foreach ($resolver in @(
    (Join-Path (Split-Path -Parent $script:RandProjectRoot) '3d_playlist_local\individual_transcode\Resolve-AllScriptsRoot.ps1'),
    (Join-Path $script:RandProjectRoot 'individual_transcode\Resolve-AllScriptsRoot.ps1')
)) {
    if (Test-Path -LiteralPath $resolver -PathType Leaf) { . $resolver; break }
}

function Get-RandAllScriptsRoot {
    # Scripts root, or $null when none is found. The synced Quest / XR helpers read it as ALL_SCRIPTS_ROOT.
    param([string] $ProjectRoot = '')
    if ([string]::IsNullOrWhiteSpace($ProjectRoot)) { $ProjectRoot = $script:RandProjectRoot }
    if (Get-Command Resolve-AllScriptsRoot -ErrorAction SilentlyContinue) {
        return (Resolve-AllScriptsRoot -StartPath $ProjectRoot)
    }
    return $null
}

function Get-RandSharedPath {
    # Path under the scripts root; this project's parent folder when no root is found (callers test that
    # it exists). Never a fixed drive letter: Join-Path throws when the drive is missing on this PC.
    param([Parameter(Mandatory = $true)][string] $RelativePath)
    $root = Get-RandAllScriptsRoot
    if ([string]::IsNullOrWhiteSpace($root)) { $root = Split-Path -Parent $script:RandProjectRoot }
    return [System.IO.Path]::Combine($root, $RelativePath)
}

function Get-RandTranscodeSyncSource {
    # Canonical transcode scripts (edit copy)
    return (Get-RandSharedPath '3d_playlist_local')
}

function Get-RandSharedAutoHotkeySource {
    foreach ($path in @(
        (Get-RandSharedPath 'AutoHotkey'),
        (Get-RandSharedPath '3d_playlist_local\AutoHotkey')
    )) {
        if (Test-Path -LiteralPath $path -PathType Container) {
            return [System.IO.Path]::GetFullPath($path)
        }
    }
    return $null
}

function Resolve-RandCompanionFolder {
    param(
        [string] $ProjectRoot,
        [string] $Preferred = ''
    )
    if (-not [string]::IsNullOrWhiteSpace($Preferred) -and (Test-Path -LiteralPath $Preferred -PathType Container)) {
        return [System.IO.Path]::GetFullPath($Preferred)
    }
    $local = Join-Path $ProjectRoot 'AutoHotkey'
    if (Test-Path -LiteralPath $local -PathType Container) {
        return [System.IO.Path]::GetFullPath($local)
    }
    return Get-RandSharedAutoHotkeySource
}
