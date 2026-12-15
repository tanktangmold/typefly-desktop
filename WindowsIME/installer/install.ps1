# 自由输入法 Windows 版：安装。复制到 C:\Program Files\Typefly，注册 64 位和 32 位输入法，
# 后台程序 Typefly.exe（AI 翻译、润色、表情包、设置）开机自动运行，开始菜单加「自由输入法设置」。
# -Installer：安装程序 Typefly-Windows-<版本>-Setup.exe 调用（已经是管理员、没有窗口）：不问问题、不等回车，没装好时退出码 1
param([switch]$Installer)
$ErrorActionPreference = 'Stop'
$admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
  [Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $admin) {
  # 要管理员权限：用管理员身份重新运行自己（会弹出「是否允许」）
  Start-Process powershell -Verb RunAs -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$PSCommandPath`"")
  exit
}
try {
  $src = $PSScriptRoot
  $dest = Join-Path $env:ProgramFiles 'Typefly'
  New-Item -ItemType Directory -Force -Path $dest | Out-Null
  # 上次换下来、当时还被程序占着的旧文件
  Get-ChildItem $dest -Filter '*.old' -ErrorAction SilentlyContinue | ForEach-Object {
    Remove-Item $_.FullName -Force -ErrorAction SilentlyContinue
  }
  # 关掉旧版后台程序
  Get-Process -Name 'Typefly' -ErrorAction SilentlyContinue | Where-Object { $_.Path -like "$dest\*" } | Stop-Process -Force -ErrorAction SilentlyContinue
  Start-Sleep -Milliseconds 500
  # 0.5.3 起分两部分：外壳（TypeflyIME64/32.dll，注册给 Windows）放在这里；输入法和词库放在新的版本文件夹里。
  # 开着的程序里的外壳看到 current.txt 换了，下次切回那个程序时自己换成新版，不用关掉程序
  $firstShell = -not (Test-Path (Join-Path $dest 'current.txt'))
  $folder = '@VERSION@-' + (Get-Date -Format 'yyyyMMdd-HHmmss')
  $core = Join-Path $dest $folder
  New-Item -ItemType Directory -Force -Path $core | Out-Null
  Copy-Item -Path (Join-Path $src 'core\*') -Destination $core -Force
  # 正在用的旧外壳、后台程序删不掉，就先改名，新版照样能放进去
  foreach ($dll in 'TypeflyIME64.dll', 'TypeflyIME32.dll', 'Typefly.exe') {
    $p = Join-Path $dest $dll
    if (Test-Path $p) {
      try { Remove-Item $p -Force } catch { Rename-Item $p ($dll + '.' + [guid]::NewGuid().ToString('N') + '.old') }
    }
  }
  Get-ChildItem $src -File | Where-Object { $_.Extension -in '.dll', '.exe', '.ps1' } | Copy-Item -Destination $dest -Force
  Get-ChildItem $dest -File -Recurse | Unblock-File -ErrorAction SilentlyContinue
  # 0.5.2 及以前的词库直接放在这里：删掉（还被开着的旧版占着的，下次装时再删）
  Get-ChildItem $dest -File | Where-Object {
    ($_.Extension -in '.txt', '.bin') -and ($_.Name -notin 'installed-at.txt', 'current.txt')
  } | ForEach-Object { Remove-Item $_.FullName -Force -ErrorAction SilentlyContinue }
  # 装上的时间（后台程序用它找「装之前就开着、还在用旧版」的程序；DLL 的日期是打包时间，不能用）
  (Get-Date).ToString('o') | Set-Content -Path (Join-Path $dest 'installed-at.txt') -Encoding ascii
  # 新版生效：外壳读 current.txt 找输入法（先写好再换上，外壳不会读到写了一半的）
  $tmp = Join-Path $dest 'current.tmp'
  [IO.File]::WriteAllText($tmp, $folder)
  Move-Item -Force -LiteralPath $tmp -Destination (Join-Path $dest 'current.txt')
  $r = Start-Process "$env:SystemRoot\System32\regsvr32.exe" -ArgumentList '/s', "`"$dest\TypeflyIME64.dll`"" -Wait -PassThru
  if ($r.ExitCode -ne 0) { throw "注册 64 位输入法失败（代码 $($r.ExitCode)）" }
  if (Test-Path "$env:SystemRoot\SysWOW64\regsvr32.exe") {
    $r = Start-Process "$env:SystemRoot\SysWOW64\regsvr32.exe" -ArgumentList '/s', "`"$dest\TypeflyIME32.dll`"" -Wait -PassThru
    if ($r.ExitCode -ne 0) { Write-Host "32 位输入法注册失败（代码 $($r.ExitCode)），64 位程序里照常能用。" }
  }
  # 旧版本文件夹：已经没有程序在用（输入法 DLL 删得掉）就整个删掉；还在用的下次装时再删
  Get-ChildItem $dest -Directory | Where-Object { $_.Name -ne $folder -and $_.Name -match '^\d+\.\d+\.\d+-' } | ForEach-Object {
    $free = $true
    foreach ($dll in 'TypeflyCore64.dll', 'TypeflyCore32.dll') {
      $p = Join-Path $_.FullName $dll
      if (Test-Path $p) { try { Remove-Item $p -Force } catch { $free = $false } }
    }
    if ($free) { Remove-Item $_.FullName -Recurse -Force -ErrorAction SilentlyContinue }
  }
  # 开机（每个用户登录时）自动运行后台程序
  $exe = Join-Path $dest 'Typefly.exe'
  Set-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run' -Name 'Typefly' -Value "`"$exe`" --background"
  # 很早的独立托盘版（0.1.x）在当前用户的启动项里也写过一个 Typefly，指向桌面上的旧文件夹：不是装好的这份就删掉（只删这一项）
  try {
    $old = (Get-ItemProperty -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run' -Name 'Typefly' -ErrorAction Stop).Typefly
    if ($old -and $old -notlike "*$dest*") { Remove-ItemProperty -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run' -Name 'Typefly' -ErrorAction SilentlyContinue }
  } catch { }
  # 开始菜单：自由输入法设置。
  # WScript.Shell 存快捷方式时按系统代码页处理路径（比如日文系统没有「输」「设」，会变成 ? 存不了），
  # 所以先用英文名存，再用 PowerShell 改成中文名
  # 0.7.5（用户：名字要带 Typefly，不然找不到）：「自由输入法 Typefly 设置」，繁体系统「自由輸入法 Typefly 設定」，别的语言 Typefly Keyboard Settings；图标用 App 图标
  $programs = [Environment]::GetFolderPath('CommonPrograms')
  foreach ($n in @('自由输入法设置.lnk', 'Typefly-settings.lnk', '自由输入法 Typefly 设置.lnk', '自由輸入法 Typefly 設定.lnk', 'Typefly Keyboard Settings.lnk')) {
    Remove-Item -LiteralPath (Join-Path $programs $n) -Force -ErrorAction SilentlyContinue
  }
  $ui = (Get-UICulture).Name
  if ($ui -in @('zh-TW', 'zh-HK', 'zh-MO') -or $ui -like 'zh-Hant*') { $lnkName = '自由輸入法 Typefly 設定' }
  elseif ($ui -like 'zh*') { $lnkName = '自由输入法 Typefly 设置' }
  else { $lnkName = 'Typefly Keyboard Settings' }
  $lnk = Join-Path $programs ($lnkName + '.lnk')
  $tmpLnk = Join-Path $programs 'Typefly-settings.lnk'
  $shell = New-Object -ComObject WScript.Shell
  $sc = $shell.CreateShortcut($tmpLnk)
  $sc.TargetPath = $exe
  $sc.Arguments = '--settings'
  $sc.WorkingDirectory = $dest
  $sc.IconLocation = "$exe,0"
  $sc.Description = 'Typefly Keyboard Settings'
  $sc.Save()
  Move-Item -Force -LiteralPath $tmpLnk -Destination $lnk
  # 用普通身份（不是管理员）打开设置窗口：通过资源管理器启动
  Start-Process "$env:SystemRoot\explorer.exe" -ArgumentList "`"$exe`""
  Write-Host ''
  Write-Host '已装好 自由输入法 Typefly @VERSION@' -ForegroundColor Green
  Write-Host '（点任务栏上蓝色的「中」打开设置面板，顶上标题旁边也写着 @VERSION@）'
  Write-Host ''
  # 自由输入法是不是已经加到键盘里、是不是默认输入法（这台电脑可能还装着微信输入法、微软拼音，任务栏上也都显示「中」）
  $tip = '0804:{40334E93-6FFB-4AB6-B95A-A7584C1A14C1}{0D5DEE43-94B8-4925-A9ED-19D0E9D7BEED}'
  $added = @(Get-WinUserLanguageList | ForEach-Object { $_.InputMethodTips }) -contains $tip
  if (-not $added) {
    Write-Host '接下来把它加到键盘里（马上会打开设置）：'
    Write-Host '  语言和区域 › 中文(简体，中国) 右边的「…」› 语言选项 › 键盘 › 添加键盘 › 自由输入法 Typefly'
    if (-not $Installer) { Write-Host '加好后再双击一次「安装.cmd」，可以把它设成默认输入法。' }
    Start-Process 'ms-settings:regionlanguage'
  } else {
    $default = ''
    try { $default = (Get-ItemProperty 'HKCU:\Software\Microsoft\CTF\Assemblies\0x00000804\{34745C63-B2F0-4784-8B67-5E12C8701A31}' -ErrorAction Stop).Default } catch {}
    if ($default -and $default -ne '{40334E93-6FFB-4AB6-B95A-A7584C1A14C1}') {
      $name = (Get-ItemProperty "Registry::HKEY_CLASSES_ROOT\CLSID\$default" -ErrorAction SilentlyContinue).'(default)'
      if (-not $name) { $name = '别的输入法' }
      Write-Host "注意：现在打中文默认用的是「$name」，不是自由输入法 Typefly，所以打字时看不到「译成日文」按钮。" -ForegroundColor Yellow
      $answer = if ($Installer) { '' } else { Read-Host '要把自由输入法 Typefly设成默认输入法吗？输入 Y 回车设为默认，直接回车跳过' }
      if ($answer -match '^[yY是]') {
        try {
          Set-WinDefaultInputMethodOverride -InputTip $tip
          Write-Host '好了：以后新打开的程序都用自由输入法 Typefly。' -ForegroundColor Green
        } catch {
          Write-Host "没设成（$($_.Exception.Message)）。可以在 设置 › 时间和语言 › 输入 › 高级键盘设置 里自己选。"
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
      if ($changed) { Set-WinUserLanguageList $list -Force; Write-Host '已把以前单独的「日文 / 英文 / 繁体」自由输入法 Typefly合成一个。' }
    } catch {
    }
    Write-Host ''
    Write-Host '怎么看是不是在用自由输入法 Typefly：任务栏右下角是「蓝色方块里的白字 中」。'
    Write-Host '不是的话按 Win + 空格，选「自由输入法 Typefly」。'
    Write-Host '打字时候选条左边有「中 日 英」，点一下就换语言（单按 Shift 也能换）。' -ForegroundColor Green
    Write-Host '在任务栏这个「中」上点右键：换语言，或打开「设置…」。' -ForegroundColor Green
  }
  Write-Host '翻译、润色要用 AI：在刚打开的设置面板里选 AI 服务并打开「同意发送」。'
  Write-Host '已经开着的程序不用关：切到别的窗口再切回来（或点一下别的输入框），就换成新版了。'
  if ($firstShell) {
    Write-Host '只有这一次：装这版之前就开着的程序（比如 Chrome、微信）还要完全退出、重开一次，以后更新就不用了。' -ForegroundColor Yellow
  }
} catch {
  Write-Host ''
  Write-Host "安装没成功：$($_.Exception.Message)" -ForegroundColor Red
  if ($Installer) { exit 1 }
}
if ($Installer) { exit 0 }
Write-Host ''
Read-Host '按回车关闭这个窗口'
