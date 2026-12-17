@echo off
rem Typefly uninstall: runs files\uninstall.ps1 (asks for administrator)
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0files\uninstall.ps1" -ConsoleMode
