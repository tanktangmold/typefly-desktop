# 自由输入法 Windows 版：卸载
# -Installer：「设置 › 应用」里卸载（安装程序的卸载器调用，已经是管理员、没有窗口）：不等回车，没卸好时退出码 1
[CmdletBinding()]
param([switch]$Installer, [switch]$ConsoleMode)
$ErrorActionPreference = 'Stop'
# The EXE path never needs console input. Require an explicit, usable console
# before enabling prompts, even if a launcher lost the -Installer switch.
$interactive = $ConsoleMode -and -not $Installer -and $Host.Name -eq 'ConsoleHost' -and -not [Console]::IsInputRedirected
$setupLog = Join-Path ([IO.Path]::GetTempPath()) ('Typefly-uninstall-' + $PID + '.log')
function Write-SetupStatus {
  param([string]$Text = '', [ConsoleColor]$ForegroundColor = [ConsoleColor]::White)
  if ($interactive) { Write-Host $Text -ForegroundColor $ForegroundColor }
  else {
    try { [IO.File]::AppendAllText($setupLog, $Text + [Environment]::NewLine, [Text.Encoding]::UTF8) } catch { }
  }
}
if (-not $interactive) { [Console]::WriteLine('Typefly uninstall starting. UTF-8 log: ' + $setupLog) }
$admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
  [Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $admin) {
  if (-not $interactive) {
    [Console]::Error.WriteLine('Typefly setup requires administrator rights.')
    exit 1
  }
  try {
    $child = Start-Process powershell -Verb RunAs -ArgumentList @(
      '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$PSCommandPath`"", '-ConsoleMode'
    ) -Wait -PassThru
    exit $child.ExitCode
  } catch {
    [Console]::Error.WriteLine('Could not start elevated Typefly setup.')
    exit 1
  }
}

$setupMutex = $null
$ownsSetupMutex = $false
try {
  $setupMutex = [Threading.Mutex]::new($false, 'Global\Typefly.Desktop.Setup.Script')
  # 上一次安装被强行关掉：锁已经归我们，接着装（重装一遍正好修好它）
  try { $ownsSetupMutex = $setupMutex.WaitOne(0) } catch [Threading.AbandonedMutexException] { $ownsSetupMutex = $true }
  if (-not $ownsSetupMutex) { throw '另一个 Typefly 安装或卸载程序正在运行。' }
} catch {
  Write-SetupStatus $_.Exception.Message -ForegroundColor Red
  [Console]::Error.WriteLine('Typefly setup could not obtain its exclusive setup lock. See the UTF-8 setup log.')
  if ($ownsSetupMutex) { $setupMutex.ReleaseMutex() }
  if ($setupMutex) { $setupMutex.Dispose() }
  exit 1
}
$exitCode = 0
$registrationsRemoved = $false
$attemptedUnregistrations = [Collections.Generic.List[object]]::new()
try {
  $dest = Join-Path $env:ProgramFiles 'Typefly'
  # Leave files and uninstall entry in place when COM/TSF unregistration fails.
  $targets = @(
    @{ Regsvr = "$env:SystemRoot\System32\regsvr32.exe"; Path = (Join-Path $dest 'TypeflyIME64.dll'); Label = 64 }
  )
  $reg32 = "$env:SystemRoot\SysWOW64\regsvr32.exe"
  if (Test-Path -LiteralPath $reg32 -PathType Leaf) {
    $targets += @{ Regsvr = $reg32; Path = (Join-Path $dest 'TypeflyIME32.dll'); Label = 32 }
  }
  foreach ($entry in $targets) {
    if (-not (Test-Path -LiteralPath $entry.Path -PathType Leaf)) { continue }
    $attemptedUnregistrations.Add($entry)
    $r = Start-Process $entry.Regsvr -ArgumentList '/u', '/s', "`"$($entry.Path)`"" -Wait -PassThru
    if ($r.ExitCode -ne 0) { throw "注销 $($entry.Label) 位输入法失败（代码 $($r.ExitCode)）" }
  }
  $runPath = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run'
  $key = Get-Item -LiteralPath $runPath
  if (@($key.GetValueNames()) -contains 'Typefly') {
    Remove-ItemProperty -LiteralPath $runPath -Name 'Typefly'
  }
  $registrationsRemoved = $true
  Get-Process -Name 'Typefly','TypeflyGuide' -ErrorAction SilentlyContinue |
    Where-Object { $_.Path -in @((Join-Path $dest 'Typefly.exe'), (Join-Path $dest 'TypeflyGuide.exe')) } |
    Stop-Process -Force -ErrorAction SilentlyContinue
  foreach ($n in @('自由输入法设置.lnk', 'Typefly-settings.lnk', '自由输入法 Typefly 设置.lnk', '自由輸入法 Typefly 設定.lnk', 'Typefly Keyboard Settings.lnk')) {
    Remove-Item -LiteralPath (Join-Path ([Environment]::GetFolderPath('CommonPrograms')) $n) -Force -ErrorAction SilentlyContinue
  }
  $left = $false
  Remove-Item (Join-Path $dest 'current.txt') -Force -ErrorAction SilentlyContinue
  Get-ChildItem $dest -Directory -ErrorAction SilentlyContinue | ForEach-Object {
    try { Remove-Item $_.FullName -Recurse -Force } catch { $left = $true }
  }
  Get-ChildItem $dest -File -ErrorAction SilentlyContinue | Where-Object {
    # The NSIS wrapper still needs both for retry if removal of its registry entry fails.
    -not $Installer -or $_.Name -notin 'uninstall.ps1', 'Uninstall Typefly.exe'
  } | ForEach-Object {
    try { Remove-Item $_.FullName -Force } catch {
      $left = $true
      if ($_.TargetObject -and $_.Extension -ne '.old') { }
    }
  }
  Write-SetupStatus '自由输入法 Typefly已经卸载。' -ForegroundColor Green
  if ($left) { Write-SetupStatus '有几个文件还被开着的程序占用，重启电脑后可以手动删掉 C:\Program Files\Typefly。' }
  Write-SetupStatus "记住的常用词、AI 设置（Key 已加密）和用量记录在 $env:APPDATA\Typefly，不要了可以直接删掉这个文件夹。"
  Write-SetupStatus "其他设置在注册表 HKEY_CURRENT_USER\Software\Typefly。"
  Write-SetupStatus "下载过的语音模型（约 490 MB）在 $env:LOCALAPPDATA\Typefly\models，不要了可以删掉。"
} catch {
  Write-SetupStatus "卸载没成功：$($_.Exception.Message)" -ForegroundColor Red
  $exitCode = 1
  if (-not $registrationsRemoved) {
    # A DLL can remove some of its registrations and still return failure.
    # Restore the attempted registrations while their original files exist.
    foreach ($entry in $attemptedUnregistrations) {
      try {
        $r = Start-Process $entry.Regsvr -ArgumentList '/s', "`"$($entry.Path)`"" -Wait -PassThru
        if ($r.ExitCode -ne 0) { throw "代码 $($r.ExitCode)" }
      } catch { Write-SetupStatus "恢复 $($entry.Label) 位输入法注册失败：$($_.Exception.Message)" }
    }
  }
} finally {
  $setupMutex.ReleaseMutex()
  $setupMutex.Dispose()
}
if ($interactive) {
  Write-SetupStatus ''
  try { [void](Read-Host '按回车关闭这个窗口') } catch { }
} elseif ($exitCode -eq 0) {
  [Console]::WriteLine('Typefly uninstall completed.')
} else {
  [Console]::Error.WriteLine('Typefly uninstall failed. See the UTF-8 setup log above.')
}
exit $exitCode
