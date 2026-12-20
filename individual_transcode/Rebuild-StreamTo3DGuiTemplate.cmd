@echo off
rem One click: rebuild StreamTo3D.gui.template.avs from a StreamTo3D GUI output .avs.
rem Double-click to pick the file, or drop the .avs onto this file.
rem PowerShell 7 when installed, else Windows PowerShell 5.1.
set "PS_EXE=powershell.exe"
if exist "%ProgramFiles%\PowerShell\7\pwsh.exe" set "PS_EXE=%ProgramFiles%\PowerShell\7\pwsh.exe"
where pwsh.exe >nul 2>nul && set "PS_EXE=pwsh.exe"
"%PS_EXE%" -NoProfile -ExecutionPolicy Bypass -File "%~dp0StreamTo3DGuiTemplate.ps1" %1
