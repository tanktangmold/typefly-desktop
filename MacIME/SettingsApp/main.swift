import AppKit
import Carbon

// 「自由输入法 Typefly 设置」：放在 ~/Applications 里、带图标，启动台和 Spotlight 搜「Typefly」「自由输入法」「设置」都能找到。
// 输入法本身是后台程序（不进启动台、程序坞），设置原来只能从菜单栏的输入法菜单里打开（用户 2026-12-14：「没看到」）。
// 点开：
// - 输入法已经加进系统：叫输入法打开设置面板（输入法在跑就发通知，没在跑就单独开一个只显示设置的进程），这个 App 随即退出
// - 还没加：显示 3 步添加说明，带一个按钮直接打开「系统设置 › 键盘」
// 发给别人的安装包（用户 12-16：「封装成安装包，避免被强行修改」）：这个 App 里带着签好名的输入法
// （Contents/Library/InputMethods/Typefly.app），整个 App 用 Developer ID 签名、苹果公证过，改动任何文件系统都不让打开。
// 点开时：输入法没装、或者装的不是这一版 → 装到 ~/Library/Input Methods；App 不在「应用程序」里 → 把自己放进 ~/Applications。

let imeID = "com.tank.inputmethod.Typefly"
let imeURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Input Methods/Typefly.app")

/// 界面文字（就这几句，按系统语言挑）
func t(_ zh: String, hant: String, en: String, ja: String) -> String {
    let lang = Locale.preferredLanguages.first ?? "en"
    if lang.hasPrefix("zh-Hant") || lang.hasPrefix("zh-TW") || lang.hasPrefix("zh-HK") { return hant }
    if lang.hasPrefix("zh") { return zh }
    if lang.hasPrefix("ja") { return ja }
    return en
}

/// 输入法加进系统了没有（系统设置 › 键盘 › 输入法 里有它）
func imeEnabled() -> Bool {
    let filter = [kTISPropertyBundleID as String: imeID] as CFDictionary
    guard let list = TISCreateInputSourceList(filter, false)?.takeRetainedValue() as? [TISInputSource] else { return false }
    return !list.isEmpty
}

func openIMESettings() {
    let running = NSRunningApplication.runningApplications(withBundleIdentifier: imeID)
    if !running.isEmpty {
        DistributedNotificationCenter.default().postNotificationName(.init("com.typefly.openSettings"), object: nil,
                                                                     userInfo: nil, deliverImmediately: true)
    } else {
        // 输入法程序不让 LaunchServices 另开一份：直接跑它的程序文件（只显示设置面板，收起就退出）
        let p = Process()
        p.executableURL = imeURL.appendingPathComponent("Contents/MacOS/Typefly")
        p.arguments = ["--settings", "--from-settings-app"]
        try? p.run()
    }
}

// MARK: - 安装（安装包里带着输入法时）

let bundledIME = Bundle.main.bundleURL.appendingPathComponent("Contents/Library/InputMethods/Typefly.app")
let userApps = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications")

func version(_ app: URL) -> String? {
    (NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))?["CFBundleShortVersionString"] as? String)
}

/// 复制完：去掉「从网上下载的」记号（整个 App 已经过了系统的签名和公证检查）
func clearQuarantine(_ url: URL) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/xattr")
    p.arguments = ["-dr", "com.apple.quarantine", url.path]
    try? p.run()
    p.waitUntilExit()
}

/// 用 ditto 复制（保留签名、扩展属性）；
func replace(_ dest: URL, with src: URL) throws {
    let fm = FileManager.default
    try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
    // 先在旁边的临时文件夹里复制完整，再换上：复制到一半出错（磁盘满）时旧版还在
    let tmp = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: dest, create: true)
    defer { try? fm.removeItem(at: tmp) }
    let staged = tmp.appendingPathComponent(dest.lastPathComponent)
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
    p.arguments = [src.path, staged.path]
    try p.run()
    p.waitUntilExit()
    guard p.terminationStatus == 0 else { throw CocoaError(.fileWriteUnknown) }
    clearQuarantine(staged)
    if fm.fileExists(atPath: dest.path) { _ = try fm.replaceItemAt(dest, withItemAt: staged) } else { try fm.moveItem(at: staged, to: dest) }
}

/// 装着的比 new 新或一样新：不用装。旧的设置 App 留在「应用程序」里时，点开它不能把新版输入法换回旧版
func upToDate(_ installed: URL, _ new: String) -> Bool {
    guard let old = version(installed) else { return false }
    return old.compare(new, options: .numeric) != .orderedAscending
}

/// 安装包带的输入法装进系统（没装或装的是旧版才装）。回装了哪一版；没带输入法（开发时的设置 App）回 nil
func installBundledIME() throws -> String? {
    guard FileManager.default.fileExists(atPath: bundledIME.path), let new = version(bundledIME) else { return nil }
    if FileManager.default.fileExists(atPath: imeURL.appendingPathComponent("Contents/MacOS/Typefly").path), upToDate(imeURL, new) { return nil }
    // 旧版在跑：先停掉（系统下次要用时会开新版）
    for app in NSRunningApplication.runningApplications(withBundleIdentifier: imeID) { app.forceTerminate() }
    Thread.sleep(forTimeInterval: 0.5)
    try replace(imeURL, with: bundledIME)
    TISRegisterInputSource(imeURL as CFURL)
    return new
}

/// 不在「应用程序」里跑（在安装盘、下载文件夹里）：把自己放进 ~/Applications，启动台、Spotlight 找得到
func installSelfIfNeeded() {
    let path = Bundle.main.bundleURL.resolvingSymlinksInPath().path
    let inApps = path.hasPrefix("/Applications/") || path.hasPrefix(userApps.path + "/")
    guard !inApps else { return }
    let dest = userApps.appendingPathComponent(Bundle.main.bundleURL.lastPathComponent)
    if let mine = version(Bundle.main.bundleURL), upToDate(dest, mine) { return }
    try? replace(dest, with: Bundle.main.bundleURL)
}

final class Delegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    var window: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        if FileManager.default.fileExists(atPath: bundledIME.path) {
            do {
                if let v = try installBundledIME() {
                    installSelfIfNeeded()
                    showSteps(installed: true, justInstalled: v)
                    return
                }
                installSelfIfNeeded()
            } catch {
                showSteps(installed: false, failed: error.localizedDescription)
                return
            }
        }
        guard FileManager.default.fileExists(atPath: imeURL.path) else {
            showSteps(installed: false)
            return
        }
        if imeEnabled() && !CommandLine.arguments.contains("--show-steps") {
            openIMESettings()
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { NSApp.terminate(nil) }
        } else {
            showSteps(installed: true)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func showSteps(installed: Bool, justInstalled: String? = nil, failed: String? = nil) {
        NSApp.setActivationPolicy(.regular)
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 300),
                         styleMask: [.titled, .closable], backing: .buffered, defer: false)
        w.title = t("自由输入法 Typefly 设置", hant: "自由輸入法 Typefly 設定", en: "Typefly Keyboard Settings", ja: "Typefly キーボード設定")
        w.delegate = self

        let icon = NSImageView(image: NSApp.applicationIconImage)
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.widthAnchor.constraint(equalToConstant: 64).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 64).isActive = true

        // 升级（系统里已经加过）：装好就能用，不用再看添加步骤
        let upgraded = justInstalled != nil && imeEnabled()
        let title = NSTextField(labelWithString: failed != nil
            ? t("没装好：\(failed!)", hant: "沒裝好：\(failed!)", en: "Install failed: \(failed!)", ja: "インストールできませんでした：\(failed!)")
            : upgraded
            ? t("已更新到 自由输入法 Typefly \(justInstalled!)，可以直接用了。", hant: "已更新到 自由輸入法 Typefly \(justInstalled!)，可以直接用了。",
                en: "Typefly is updated to \(justInstalled!) and ready to use.", ja: "Typefly を \(justInstalled!) に更新しました。そのまま使えます。")
            : justInstalled != nil
            ? t("已装好 自由输入法 Typefly \(justInstalled!)。还要把它加进系统一次：", hant: "已裝好 自由輸入法 Typefly \(justInstalled!)。還要把它加進系統一次：",
                en: "Typefly \(justInstalled!) is installed. Add it to your input sources once:", ja: "Typefly \(justInstalled!) をインストールしました。入力ソースに一度追加してください：")
            : installed
            ? t("还没把「自由输入法 Typefly」加进系统，加一次就行：", hant: "還沒把「自由輸入法 Typefly」加進系統，加一次就行：",
                en: "Typefly isn’t added to your input sources yet. Add it once:", ja: "Typefly がまだ入力ソースに追加されていません。一度追加すれば OK です：")
            : t("没找到自由输入法 Typefly，请重新安装。", hant: "沒找到自由輸入法 Typefly，請重新安裝。",
                en: "Typefly isn’t installed. Please install it again.", ja: "Typefly が見つかりません。もう一度インストールしてください。"))
        title.font = .boldSystemFont(ofSize: 14)
        title.lineBreakMode = .byWordWrapping
        title.preferredMaxLayoutWidth = 380

        let steps = NSTextField(wrappingLabelWithString: t(
            """
            1. 点下面「打开键盘设置」，在「文字输入」里点「输入法」旁边的「编辑…」
            2. 点左下角「+」，在「简体中文」里选「自由输入法 Typefly」，点「添加」
            3. 在任意输入框里，从菜单栏的输入法图标选它。以后从这个 App，或者输入法菜单里的「设置…」打开设置
            """,
            hant: """
            1. 點下面「打開鍵盤設定」，在「文字輸入」裡點「輸入法」旁邊的「編輯…」
            2. 點左下角「+」，在「簡體中文」裡選「自由輸入法 Typefly」，點「加入」
            3. 在任意輸入框裡，從選單列的輸入法圖像選它。以後從這個 App，或輸入法選單裡的「設定…」打開設定
            """,
            en: """
            1. Click “Open Keyboard Settings” below. Under Text Input, click “Edit…” next to Input Sources.
            2. Click “+” at the bottom left, choose Typefly under Chinese, Simplified, and click Add.
            3. In any text field, pick it from the input menu in the menu bar. Open settings from this app or from “Settings…” in that menu.
            """,
            ja: """
            1. 下の「キーボード設定を開く」をクリックし、「テキスト入力」の「入力ソース」の横にある「編集…」をクリックします。
            2. 左下の「+」をクリックし、「簡体字中国語」から Typefly を選んで「追加」をクリックします。
            3. 入力欄でメニューバーの入力メニューから選びます。設定はこの App か、そのメニューの「設定…」から開けます。
            """))
        steps.preferredMaxLayoutWidth = 380
        steps.isHidden = !installed || upgraded

        let open = NSButton(title: t("打开键盘设置", hant: "打開鍵盤設定", en: "Open Keyboard Settings", ja: "キーボード設定を開く"),
                            target: self, action: #selector(openKeyboard))
        open.keyEquivalent = "\r"
        open.isHidden = !installed || upgraded
        let later = NSButton(title: upgraded ? t("打开设置", hant: "打開設定", en: "Open Settings", ja: "設定を開く")
                                             : t("先看设置", hant: "先看設定", en: "Show Settings Anyway", ja: "設定だけ見る"),
                             target: self, action: #selector(showSettings))
        later.isHidden = !installed
        let buttons = NSStackView(views: [later, open])
        buttons.spacing = 10

        let text = NSStackView(views: [title, steps, buttons])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 14
        let row = NSStackView(views: [icon, text])
        row.alignment = .top
        row.spacing = 16
        row.edgeInsets = NSEdgeInsets(top: 22, left: 22, bottom: 22, right: 22)
        w.contentView = row
        w.setContentSize(row.fittingSize)
        w.center()
        w.makeKeyAndOrderFront(nil)
        NSApp.activate()
        window = w
    }

    @objc func openKeyboard() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension")!)
    }

    @objc func showSettings() {
        openIMESettings()
        window?.close()
    }
}

let app = NSApplication.shared
let delegate = Delegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
