@echo off
title TVCA Setup
rem Double-click this file. It opens the TVCA setup window (setup\tvca-setup.ps1).
powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File "%~dp0setup\tvca-setup.ps1"
if errorlevel 1 pause
