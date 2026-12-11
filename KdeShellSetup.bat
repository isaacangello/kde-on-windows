@echo off
title KDE Shell Setup
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0KdeShellSetup.ps1" -Action Gui
pause
