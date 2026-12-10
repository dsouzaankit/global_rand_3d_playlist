@echo off
rem One click: rebuild StreamTo3D.gui.template.avs from a StreamTo3D GUI output .avs.
rem Double-click to pick the file, or drop the .avs onto this file.
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0StreamTo3DGuiTemplate.ps1" %1
