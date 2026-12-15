@echo off
chcp 65001 >nul
reg delete HKCU\Software\Typefly /v Diag /f >nul 2>nul
echo 已关闭诊断记录（重新打开程序后生效）。
pause
