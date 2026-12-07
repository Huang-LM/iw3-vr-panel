@echo off
rem Installs nunif / iw3 into .\nunif-windows and creates the desktop shortcut. See install.ps1.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0install.ps1"
pause
