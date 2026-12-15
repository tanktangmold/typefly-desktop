@echo off
chcp 65001 >nul
reg add HKCU\Software\Typefly /v Diag /t REG_DWORD /d 1 /f >nul
del "C:\Users\Public\Typefly-diag.log" 2>nul
echo 已打开诊断记录。
echo 1. 把要测试的程序（比如 Claude）完全退出再打开。
echo 2. 切到自由输入法 Typefly，打几个字母。
echo 3. 把 C:\Users\Public\Typefly-diag.log 发给开发者。
echo 记录里只有「哪一步被调用、有没有处理」，没有你按了什么键、打了什么字。
echo 测完请双击「诊断-关.cmd」。
pause
