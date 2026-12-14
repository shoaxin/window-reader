' Window Reader - silent launcher (no console flash).
' Double-click this file, or the "WindowReader.lnk" shortcut, or "start.bat".
Option Explicit
Dim shell, dir, cmd
Set shell = CreateObject("WScript.Shell")
dir = Left(WScript.ScriptFullName, InStrRev(WScript.ScriptFullName, "\"))
cmd = "powershell.exe -NoProfile -STA -WindowStyle Hidden -ExecutionPolicy Bypass -File """ & dir & "app.ps1"""
shell.Run cmd, 0, False
