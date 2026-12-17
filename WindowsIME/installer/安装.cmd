@echo off
rem Typefly install: runs files\install.ps1 (asks for administrator)
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0files\install.ps1" -ConsoleMode
