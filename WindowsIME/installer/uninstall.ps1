# 自由输入法 Windows 版：卸载
# -Installer：「设置 › 应用」里卸载（安装程序的卸载器调用，已经是管理员、没有窗口）：不等回车，没卸好时退出码 1
param([switch]$Installer)
$ErrorActionPreference = 'Stop'
$admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
  [Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $admin) {
  Start-Process powershell -Verb RunAs -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$PSCommandPath`"")
  exit
}
try {
  $dest = Join-Path $env:ProgramFiles 'Typefly'
  Get-Process -Name 'Typefly' -ErrorAction SilentlyContinue | Where-Object { $_.Path -like "$dest\*" } | Stop-Process -Force -ErrorAction SilentlyContinue
  Remove-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run' -Name 'Typefly' -ErrorAction SilentlyContinue
  foreach ($n in @('自由输入法设置.lnk', 'Typefly-settings.lnk', '自由输入法 Typefly 设置.lnk', '自由輸入法 Typefly 設定.lnk', 'Typefly Keyboard Settings.lnk')) {
    Remove-Item -LiteralPath (Join-Path ([Environment]::GetFolderPath('CommonPrograms')) $n) -Force -ErrorAction SilentlyContinue
  }
  if (Test-Path "$dest\TypeflyIME64.dll") {
    Start-Process "$env:SystemRoot\System32\regsvr32.exe" -ArgumentList '/u', '/s', "`"$dest\TypeflyIME64.dll`"" -Wait
  }
  if ((Test-Path "$dest\TypeflyIME32.dll") -and (Test-Path "$env:SystemRoot\SysWOW64\regsvr32.exe")) {
    Start-Process "$env:SystemRoot\SysWOW64\regsvr32.exe" -ArgumentList '/u', '/s', "`"$dest\TypeflyIME32.dll`"" -Wait
  }
  $left = $false
  Remove-Item (Join-Path $dest 'current.txt') -Force -ErrorAction SilentlyContinue
  Get-ChildItem $dest -Directory -ErrorAction SilentlyContinue | ForEach-Object {
    try { Remove-Item $_.FullName -Recurse -Force } catch { $left = $true }
  }
  Get-ChildItem $dest -File -ErrorAction SilentlyContinue | ForEach-Object {
    try { Remove-Item $_.FullName -Force } catch {
      $left = $true
      if ($_.TargetObject -and $_.Extension -ne '.old') { }
    }
  }
  Write-Host '自由输入法 Typefly已经卸载。' -ForegroundColor Green
  if ($left) { Write-Host '有几个文件还被开着的程序占用，重启电脑后可以手动删掉 C:\Program Files\Typefly。' }
  Write-Host "记住的常用词、AI 设置（Key 已加密）和用量记录在 $env:APPDATA\Typefly，不要了可以直接删掉这个文件夹。"
  Write-Host "其他设置在注册表 HKEY_CURRENT_USER\Software\Typefly。"
  Write-Host "下载过的语音模型（约 490 MB）在 $env:LOCALAPPDATA\Typefly\models，不要了可以删掉。"
} catch {
  Write-Host "卸载没成功：$($_.Exception.Message)" -ForegroundColor Red
  if ($Installer) { exit 1 }
}
if ($Installer) { exit 0 }
Write-Host ''
Read-Host '按回车关闭这个窗口'
