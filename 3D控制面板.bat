@echo off
rem Opens the 2D->3D control panel (model, monitor, 3D strength, start / switch / stop).
start "" powershell -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "%~dp0iw3-3d-panel.ps1"
