@echo off
rem Launcher for the standalone Window Reader.
rem Double-click "WindowReader.lnk" instead if you do not want a console flash.
start "" "%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -STA -WindowStyle Hidden -ExecutionPolicy Bypass -File "%~dp0app.ps1"
exit
