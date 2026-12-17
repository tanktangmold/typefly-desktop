# 自由输入法 Windows 版：安装。复制到 C:\Program Files\Typefly，注册 64 位和 32 位输入法，
# 后台程序 Typefly.exe（AI 翻译、润色、表情包、设置）开机自动运行，开始菜单加「自由输入法设置」。
# -Installer：安装程序 Typefly-Windows-<版本>-Setup.exe 调用（已经是管理员、没有窗口）：不问问题、不等回车，没装好时退出码 1
[CmdletBinding()]
param([switch]$Installer, [switch]$ConsoleMode, [switch]$SilentSetup)
$ErrorActionPreference = 'Stop'
# The EXE path never needs console input. Require an explicit, usable console
# before enabling prompts, even if a launcher lost the -Installer switch.
$interactive = $ConsoleMode -and -not $Installer -and $Host.Name -eq 'ConsoleHost' -and -not [Console]::IsInputRedirected
$setupLog = Join-Path ([IO.Path]::GetTempPath()) ('Typefly-install-' + $PID + '.log')
function Write-SetupStatus {
  param([string]$Text = '', [ConsoleColor]$ForegroundColor = [ConsoleColor]::White)
  if ($interactive) { Write-Host $Text -ForegroundColor $ForegroundColor }
  else {
    try { [IO.File]::AppendAllText($setupLog, $Text + [Environment]::NewLine, [Text.Encoding]::UTF8) } catch { }
  }
}
if (-not $interactive) { [Console]::WriteLine('Typefly install starting. UTF-8 log: ' + $setupLog) }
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
$coreReady = $false
$core = $null
$stagedCore = $false
$pendingCurrent = $null
$previousCurrent = $null
$linkTemp = $null
$runChanged = $false
$hadRunEntry = $false
$oldRunValue = $null
$oldRunKind = $null
$runPath = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run'
$attempt = [guid]::NewGuid().ToString('N')
$replaced = [Collections.Generic.List[object]]::new()
$attemptedRegistrations = [Collections.Generic.List[object]]::new()
function Invoke-ImeRegistration($entry, [switch]$Unregister) {
  $argsForRegsvr = @('/s', ("`"" + $entry.Path + "`""))
  if ($Unregister) { $argsForRegsvr = @('/u') + $argsForRegsvr }
  $r = Start-Process $entry.Regsvr -ArgumentList $argsForRegsvr -Wait -PassThru
  if ($r.ExitCode -ne 0) {
    $op = if ($Unregister) { '注销' } else { '注册' }
    throw "$op $($entry.Label) 位输入法失败（代码 $($r.ExitCode)）"
  }
}
function Backup-SetupFile([string]$path) {
  $file = [pscustomobject]@{ Path = $path; Backup = $null; Restored = $false }
  if (Test-Path -LiteralPath $path) {
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw "目标不是文件：$path" }
    $backup = "$path.$attempt.old"
    Move-Item -LiteralPath $path -Destination $backup
    $file.Backup = $backup
  }
  $replaced.Add($file)
  return $file
}
function Undo-CoreUpgrade {
  if ($runChanged) {
    try {
      if ($hadRunEntry) {
        New-ItemProperty -LiteralPath $runPath -Name 'Typefly' -PropertyType $oldRunKind -Value $oldRunValue -Force | Out-Null
      } else {
        $key = Get-Item -LiteralPath $runPath
        if (@($key.GetValueNames()) -contains 'Typefly') {
          Remove-ItemProperty -LiteralPath $runPath -Name 'Typefly'
        }
      }
    } catch { Write-SetupStatus "启动项恢复失败：$($_.Exception.Message)" }
  }
  if ($linkTemp -and (Test-Path -LiteralPath $linkTemp -PathType Leaf)) {
    Remove-Item -LiteralPath $linkTemp -Force -ErrorAction SilentlyContinue
  }
  # On a clean install a failed DLL registration can be partial.
  # Undo attempted new registrations before removing their own files.
  foreach ($entry in $attemptedRegistrations) {
    if (-not $entry.File.Backup) {
      try { Invoke-ImeRegistration $entry -Unregister }
      catch { Write-SetupStatus "回滚时无法反注册 $($entry.Label) 位输入法：$($_.Exception.Message)" }
    }
  }
  for ($i = $replaced.Count - 1; $i -ge 0; $i--) {
    $file = $replaced[$i]
    try {
      if (Test-Path -LiteralPath $file.Path) {
        if (-not (Test-Path -LiteralPath $file.Path -PathType Leaf)) { throw '目标不再是文件。' }
        Remove-Item -LiteralPath $file.Path -Force
      }
      if ($file.Backup) {
        Move-Item -LiteralPath $file.Backup -Destination $file.Path
        $file.Restored = $true
      }
    } catch { Write-SetupStatus "回滚文件失败：$($file.Path)；备份：$($file.Backup)；$($_.Exception.Message)" }
  }
  foreach ($entry in $attemptedRegistrations) {
    if ($entry.File.Restored) {
      try { Invoke-ImeRegistration $entry }
      catch { Write-SetupStatus "旧版注册恢复失败：$($_.Exception.Message)" }
    }
  }
  $keepCore = $false
  if ($previousCurrent -and (Test-Path -LiteralPath $previousCurrent -PathType Leaf)) {
    try {
      if (Test-Path -LiteralPath $current -PathType Leaf) {
        $failedCurrent = "$current.$attempt.failed"
        [IO.File]::Replace($previousCurrent, $current, $failedCurrent)
        Remove-Item -LiteralPath $failedCurrent -Force -ErrorAction SilentlyContinue
      } else {
        [IO.File]::Move($previousCurrent, $current)
      }
    } catch {
      $keepCore = $true
      Write-SetupStatus "版本指针恢复失败；备份：$previousCurrent；$($_.Exception.Message)"
    }
  }
  if ($pendingCurrent -and (Test-Path -LiteralPath $pendingCurrent -PathType Leaf)) {
    Remove-Item -LiteralPath $pendingCurrent -Force -ErrorAction SilentlyContinue
  }
  if (-not $keepCore -and $stagedCore -and (Test-Path -LiteralPath $core -PathType Container)) {
    Remove-Item -LiteralPath $core -Recurse -Force -ErrorAction SilentlyContinue
  }
}
try {
  $src = $PSScriptRoot
  # Validate essentials before stopping or replacing the current installation.
  foreach ($required in @('Typefly.exe', 'TypeflyIME64.dll', 'TypeflyIME32.dll', 'core\TypeflyCore64.dll', 'core\TypeflyCore32.dll')) {
    if (-not (Test-Path -LiteralPath (Join-Path $src $required) -PathType Leaf)) {
      throw "安装包缺少文件：$required"
    }
  }
  $dest = Join-Path $env:ProgramFiles 'Typefly'
  New-Item -ItemType Directory -Force -Path $dest | Out-Null
  # Keep both the old core and all replaced files until registrations succeed.
  # A renamed DLL may still be loaded, so retain .old backups until commit.
  Get-Process -Name 'Typefly' -ErrorAction SilentlyContinue | Where-Object { $_.Path -like "$dest\*" } | Stop-Process -Force -ErrorAction SilentlyContinue
  if (Test-Path -LiteralPath (Join-Path $src 'TypeflyGuide.exe') -PathType Leaf) {
    Get-Process -Name 'TypeflyGuide' -ErrorAction SilentlyContinue |
      Where-Object { $_.Path -eq (Join-Path $dest 'TypeflyGuide.exe') } |
      Stop-Process -Force -ErrorAction SilentlyContinue
  }
  Start-Sleep -Milliseconds 500
  $current = Join-Path $dest 'current.txt'
  $firstShell = -not (Test-Path -LiteralPath $current -PathType Leaf)
  $folder = '@VERSION@-' + (Get-Date -Format 'yyyyMMdd-HHmmssfff') + '-' + $attempt.Substring(0, 8)
  $core = Join-Path $dest $folder
  New-Item -ItemType Directory -Path $core | Out-Null
  $stagedCore = $true
  Copy-Item -Path (Join-Path $src 'core\*') -Destination $core -Force

  Get-ChildItem -LiteralPath $core -File -Recurse | Unblock-File -ErrorAction SilentlyContinue

  foreach ($payload in (Get-ChildItem -LiteralPath $src -File | Where-Object { $_.Extension -in '.dll', '.exe', '.ps1' })) {
    $path = Join-Path $dest $payload.Name
    [void](Backup-SetupFile $path)
    Copy-Item -LiteralPath $payload.FullName -Destination $path -Force
    Unblock-File -LiteralPath $path -ErrorAction SilentlyContinue
  }
  $registrations = @(
    @{ Label = 64; Regsvr = "$env:SystemRoot\System32\regsvr32.exe"; Name = 'TypeflyIME64.dll' }
  )
  $reg32 = "$env:SystemRoot\SysWOW64\regsvr32.exe"
  if (Test-Path -LiteralPath $reg32 -PathType Leaf) {
    $registrations += @{ Label = 32; Regsvr = $reg32; Name = 'TypeflyIME32.dll' }
  }
  foreach ($reg in $registrations) {
    $path = Join-Path $dest $reg.Name
    $file = $replaced | Where-Object { $_.Path -eq $path } | Select-Object -First 1
    if (-not $file) { throw "缺少注册文件：$path" }
    $entry = [pscustomobject]@{ Path = $path; File = $file; Label = $reg.Label; Regsvr = $reg.Regsvr }
    $attemptedRegistrations.Add($entry)
    Invoke-ImeRegistration $entry
  }

  # Startup entry, canonical Settings shortcut and timestamp are essential:
  # preserve everything on a failed upgrade until all can be published.
  $exe = Join-Path $dest 'Typefly.exe'
  $programs = [Environment]::GetFolderPath('CommonPrograms')
  $ui = (Get-UICulture).Name
  if ($ui -in @('zh-TW', 'zh-HK', 'zh-MO') -or $ui -like 'zh-Hant*') { $lnkName = '自由輸入法 Typefly 設定' }
  elseif ($ui -like 'zh*') { $lnkName = '自由输入法 Typefly 设置' }
  else { $lnkName = 'Typefly Keyboard Settings' }
  $lnk = Join-Path $programs ($lnkName + '.lnk')
  $linkTemp = Join-Path $programs "Typefly-settings-$attempt.lnk"
  $shell = New-Object -ComObject WScript.Shell
  $sc = $shell.CreateShortcut($linkTemp)
  $sc.TargetPath = $exe
  $sc.Arguments = '--settings'
  $sc.WorkingDirectory = $dest
  $sc.IconLocation = "$exe,0"
  $sc.Description = 'Typefly Keyboard Settings'
  $sc.Save()
  [void](Backup-SetupFile $lnk)
  Move-Item -LiteralPath $linkTemp -Destination $lnk
  $installedAt = Join-Path $dest 'installed-at.txt'
  [void](Backup-SetupFile $installedAt)
  (Get-Date).ToString('o') | Set-Content -LiteralPath $installedAt -Encoding ascii
  $key = Get-Item -LiteralPath $runPath
  $hadRunEntry = @($key.GetValueNames()) -contains 'Typefly'
  if ($hadRunEntry) {
    $oldRunKind = $key.GetValueKind('Typefly').ToString()
    $oldRunValue = $key.GetValue('Typefly', $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
  }
  $runChanged = $true
  Set-ItemProperty -LiteralPath $runPath -Name 'Typefly' -Value "`"$exe`" --background"

  # Same-volume replacement with an explicit backup, supported in .NET Framework.
  $pendingCurrent = Join-Path $dest "current.$attempt.tmp"
  [IO.File]::WriteAllText($pendingCurrent, $folder)
  if (Test-Path -LiteralPath $current -PathType Leaf) {
    $previousCurrent = Join-Path $dest "current.$attempt.old"
    [IO.File]::Replace($pendingCurrent, $current, $previousCurrent)
  } else {
    [IO.File]::Move($pendingCurrent, $current)
  }
  $coreReady = $true

  # 只在新版已经生效后才清旧文件
  foreach ($file in $replaced) {
    if ($file.Backup) { Remove-Item -LiteralPath $file.Backup -Force -ErrorAction SilentlyContinue }
  }
  if ($previousCurrent) { Remove-Item -LiteralPath $previousCurrent -Force -ErrorAction SilentlyContinue }

  # 以前的安装留下的：换下来的旧文件、旧版本文件夹、0.5.2 以前的词库、旧名字的快捷方式。还被程序占着的下次装时再删
  try {
    Get-ChildItem -LiteralPath $dest -File | Where-Object {
      $_.Extension -eq '.old' -or (($_.Extension -in '.txt', '.bin') -and ($_.Name -notin 'installed-at.txt', 'current.txt'))
    } | Remove-Item -Force -ErrorAction SilentlyContinue
    Get-ChildItem -LiteralPath $dest -Directory | Where-Object { $_.Name -ne $folder -and $_.Name -match '^\d+\.\d+\.\d+-' } | ForEach-Object {
      $free = $true
      foreach ($dll in 'TypeflyCore64.dll', 'TypeflyCore32.dll') {
        $p = Join-Path $_.FullName $dll
        if (Test-Path -LiteralPath $p) { try { Remove-Item -LiteralPath $p -Force } catch { $free = $false } }
      }
      if ($free) { Remove-Item -LiteralPath $_.FullName -Recurse -Force -ErrorAction SilentlyContinue }
    }
    foreach ($n in @('自由输入法设置', 'Typefly-settings', '自由输入法 Typefly 设置', '自由輸入法 Typefly 設定', 'Typefly Keyboard Settings')) {
      if ($n -ne $lnkName) { Remove-Item -LiteralPath (Join-Path $programs ($n + '.lnk')) -Force -ErrorAction SilentlyContinue }
    }
  } catch { Write-SetupStatus "旧文件没清干净（不影响使用）：$($_.Exception.Message)" }

  # Legacy startup cleanup and UI notifications are nonessential after activation.
  try {
    $old = (Get-ItemProperty -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run' -Name 'Typefly' -ErrorAction Stop).Typefly
    if ($old -and $old -notlike "*$dest*") { Remove-ItemProperty -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run' -Name 'Typefly' -ErrorAction SilentlyContinue }
  } catch { }
  # 用普通身份（不是管理员）打开设置窗口：通过资源管理器启动
  if (-not $SilentSetup) {
    try { Start-Process "$env:SystemRoot\explorer.exe" -ArgumentList "`"$exe`"" }
    catch { Write-SetupStatus "设置未能自动打开，请从开始菜单打开 Typefly 设置。" }
  }
  Write-SetupStatus ''
  Write-SetupStatus '已装好 自由输入法 Typefly @VERSION@' -ForegroundColor Green
  Write-SetupStatus '（点任务栏上蓝色的「中」打开设置面板，顶上标题旁边也写着 @VERSION@）'
  Write-SetupStatus ''
  # 自由输入法是不是已经加到键盘里、是不是默认输入法（这台电脑可能还装着微信输入法、微软拼音，任务栏上也都显示「中」）
  $tip = '0804:{40334E93-6FFB-4AB6-B95A-A7584C1A14C1}{0D5DEE43-94B8-4925-A9ED-19D0E9D7BEED}'
  $added = @(Get-WinUserLanguageList | ForEach-Object { $_.InputMethodTips }) -contains $tip
  if (-not $added) {
    Write-SetupStatus '接下来把它加到键盘里（马上会打开设置）：'
    Write-SetupStatus '  语言和区域 › 中文(简体，中国) 右边的「…」› 语言选项 › 键盘 › 添加键盘 › 自由输入法 Typefly'
    if ($interactive) { Write-SetupStatus '加好后再双击一次「安装.cmd」，可以把它设成默认输入法。' }
    if (-not $SilentSetup) {
      try { Start-Process 'ms-settings:regionlanguage' }
      catch { Write-SetupStatus '请手动打开 Windows 的语言和区域设置。' }
    }
  } else {
    $default = ''
    try { $default = (Get-ItemProperty 'HKCU:\Software\Microsoft\CTF\Assemblies\0x00000804\{34745C63-B2F0-4784-8B67-5E12C8701A31}' -ErrorAction Stop).Default } catch {}
    if ($default -and $default -ne '{40334E93-6FFB-4AB6-B95A-A7584C1A14C1}') {
      $name = (Get-ItemProperty "Registry::HKEY_CLASSES_ROOT\CLSID\$default" -ErrorAction SilentlyContinue).'(default)'
      if (-not $name) { $name = '别的输入法' }
      Write-SetupStatus "注意：现在打中文默认用的是「$name」，不是自由输入法 Typefly，所以打字时看不到「译成日文」按钮。" -ForegroundColor Yellow
      $answer = ''
      if ($interactive) { $answer = Read-Host '要把自由输入法 Typefly设成默认输入法吗？输入 Y 回车设为默认，直接回车跳过' }
      if ($answer -match '^[yY是]') {
        try {
          Set-WinDefaultInputMethodOverride -InputTip $tip
          Write-SetupStatus '好了：以后新打开的程序都用自由输入法 Typefly。' -ForegroundColor Green
        } catch {
          Write-SetupStatus "没设成（$($_.Exception.Message)）。可以在 设置 › 时间和语言 › 输入 › 高级键盘设置 里自己选。"
        }
      }
    }
    # 0.4.4 起只有一个键盘（中 日 英 在输入法里换）：以前加到 Win + 空格 列表里的日文、英文、繁体自由输入法拿掉
    try {
      $old = @('{14D22059-F531-4C97-89C4-4AB4C6296447}', '{61C54333-6877-43B7-8E6B-AF68879344F7}', '{2C22F5D2-8A22-42A7-9C59-FFE946E95C66}')
      $list = Get-WinUserLanguageList
      $changed = $false
      foreach ($l in $list) {
        foreach ($t in @($l.InputMethodTips)) {
          if ($t -like '*{40334E93-6FFB-4AB6-B95A-A7584C1A14C1}*' -and ($old | Where-Object { $t -like "*$_" })) { [void]$l.InputMethodTips.Remove($t); $changed = $true }
        }
      }
      if ($changed) { Set-WinUserLanguageList $list -Force; Write-SetupStatus '已把以前单独的「日文 / 英文 / 繁体」自由输入法 Typefly合成一个。' }
    } catch {
    }
    Write-SetupStatus ''
    Write-SetupStatus '怎么看是不是在用自由输入法 Typefly：任务栏右下角是「蓝色方块里的白字 中」。'
    Write-SetupStatus '不是的话按 Win + 空格，选「自由输入法 Typefly」。'
    Write-SetupStatus '打字时候选条左边有「中 日 英」，点一下就换语言（单按 Shift 也能换）。' -ForegroundColor Green
    Write-SetupStatus '在任务栏这个「中」上点右键：换语言，或打开「设置…」。' -ForegroundColor Green
  }
  Write-SetupStatus '翻译、润色要用 AI：在刚打开的设置面板里选 AI 服务并打开「同意发送」。'
  Write-SetupStatus '已经开着的程序不用关：切到别的窗口再切回来（或点一下别的输入框），就换成新版了。'
  if ($firstShell) {
    Write-SetupStatus '只有这一次：装这版之前就开着的程序（比如 Chrome、微信）还要完全退出、重开一次，以后更新就不用了。' -ForegroundColor Yellow
  }
} catch {
  Write-SetupStatus ''
  if ($coreReady) {
    Write-SetupStatus "输入法已安装，但后续设置未全部完成：$($_.Exception.Message)" -ForegroundColor Yellow
    if (-not $interactive) {
      [Console]::Error.WriteLine('Typefly core installed, but optional setup steps were incomplete. See the UTF-8 setup log.')
    }
  } else {
    Write-SetupStatus "安装没成功：$($_.Exception.Message)" -ForegroundColor Red
    $exitCode = 1
    Undo-CoreUpgrade
  }
} finally {
  $setupMutex.ReleaseMutex()
  $setupMutex.Dispose()
}
if ($interactive) {
  Write-SetupStatus ''
  try { [void](Read-Host '按回车关闭这个窗口') } catch { }
} elseif ($exitCode -eq 0) {
  [Console]::WriteLine('Typefly install completed.')
} else {
  [Console]::Error.WriteLine('Typefly install failed. See the UTF-8 setup log above.')
}
exit $exitCode
