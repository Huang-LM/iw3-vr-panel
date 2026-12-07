@echo off
rem Downloads the sharper (non-commercial licence) depth models. See download-models.ps1.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0download-models.ps1"
pause
