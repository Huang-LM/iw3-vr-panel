@echo off
rem Runs the 3D host (iw3-3d-host.py) with nunif's Python. Normally started hidden by the control
rem panel, which tells the host what to do through iw3-3d-control.json and reads
rem iw3-3d-status.json; nothing is passed on the command line (window titles may contain
rem & %% ^ " and other characters cmd would mangle).
rem
rem nunif can live in .\nunif-windows (layout created by install.bat) or next to this file
rem (when these scripts are copied into an existing nunif-windows folder).
rem The host's output goes to iw3-3d.log, a new one on every start.

set "LOG_FILE=%~dp0iw3-3d.log"
set "NUNIF_PKG=%~dp0nunif-windows"
if not exist "%NUNIF_PKG%\setenv.bat" set "NUNIF_PKG=%~dp0."
if not exist "%NUNIF_PKG%\setenv.bat" (
  echo Error: nunif is not installed. Run install.bat first. > "%LOG_FILE%"
  exit /b 9
)

call "%NUNIF_PKG%\setenv.bat"
pushd "%NUNIF_DIR%"
rem PYTHONUTF8: write the log as UTF-8 (the console default may be a legacy code page)
set PYTHONUTF8=1
python -u "%~dp0iw3-3d-host.py" %* > "%LOG_FILE%" 2>&1
set RC=%ERRORLEVEL%
popd
exit /b %RC%
