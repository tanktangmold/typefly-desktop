import AppKit
import ApplicationServices

/// 升级清理、装完检查、一键修复。
/// 用户 12-15：「升级时……强制删除可能会有冲突、导致我没办法使用新版本的旧东西」。
///
/// - 升级清理：删掉的功能留下的设置，统一记在 `obsolete` 这一张表里。每次换了版本，第一次启动时全部删一遍（删过的再删也没事）。
///   以后删一个功能：把它存的设置名加一行，别的地方不用另写。
/// - 装完检查：`problems()` 只看几样会让新版用不了的事，有问题时设置面板最上面写出来，输入法菜单第一行提示；没问题什么都不显示。
/// - 一键修复：快捷键恢复默认、删旧设置、忘掉框的位置、重开按键监听；还在跑旧版就重启输入法。
///   不动：常用词、AI 服务和 Key、打开的输入语言、说话风格、用量。
enum Upgrade {
    struct Obsolete {
        let since: String
        let keys: [String]
        let why: String
    }

    /// 已经删掉的功能在这台 Mac（输入法自己的设置 com.tank.inputmethod.Typefly）里留下的设置
    static let obsolete: [Obsolete] = [
        Obsolete(since: "1.0.44", keys: ["targets", "favoriteTargets"],
                 why: "「译成」「常用」两个设置并进输入语言（勾过的语言先帮他打开，再删）"),
        Obsolete(since: "1.0.44", keys: ["shortcuts"], why: "旧的快捷键表，换成 langShortcuts"),
        Obsolete(since: "1.0.44", keys: ["inputModesSetUp", "inputModesSetUp2"], why: "旧的「输入方式第一次打开过」记号"),
        Obsolete(since: "1.0.44", keys: ["polishStyle"], why: "旧的「上次用的润色风格」，换成设置里的说话风格"),
        Obsolete(since: "1.0.55", keys: ["translateOnPick"], why: "选字就翻译的旧开关"),
        Obsolete(since: "1.0.65", keys: ["barHints"], why: "候选条下面那行快捷键提示删了"),
        Obsolete(since: "1.0.66", keys: ["translateAhead"], why: "提前翻译（Tab 翻译）删了"),
        Obsolete(since: "1.0.72", keys: ["shortcutTip", "shortcutTipCount"], why: "打完一句旁边弹的快捷键提示删了"),
    ]

    static var allObsoleteKeys: [String] { obsolete.flatMap(\.keys) }

    private static let d = UserDefaults.standard
    private static let doneKey = "upgradeCleanedFor"

    /// 启动时：换了版本就清一遍
    static func runIfNeeded() {
        guard d.string(forKey: doneKey) != AppInfo.version else { return }
        let removed = removeObsolete()
        d.set(AppInfo.version, forKey: doneKey)
        DebugLog.write("升级清理 \(AppInfo.version)：删掉旧设置 \(removed) 个")
    }

    /// 删旧设置，返回删了几个。「译成」里勾过的语言先并进输入语言，再删
    @discardableResult
    static func removeObsolete() -> Int {
        Prefs.mergeOldTargets()
        var removed = 0
        for key in allObsoleteKeys where d.object(forKey: key) != nil {
            d.removeObject(forKey: key)
            removed += 1
        }
        return removed
    }

    // MARK: - 装完检查

    enum Problem: Hashable {
        /// 装了新版，这个进程还是旧版（系统还没换）
        case oldVersionRunning(installed: String)
        /// 没给辅助功能权限：选中文字按 ⌃数字、选中回复、双击 Control 用不了
        case noAccessibility
        /// 有权限，按键监听却没开起来
        case keyListenerOff
        /// 输入法文件夹里还有另一份 Typefly，会和这份抢
        case duplicate(path: String)

        var text: String {
            switch self {
            case .oldVersionRunning(let v):
                return String(localized: "已经装了新版 \(v)，现在还在用旧版 \(AppInfo.version)。点「一键修复」换成新版。")
            case .noAccessibility:
                return String(localized: "选中文字按快捷键翻译、选中回复用不了：要在系统设置 › 隐私与安全性 › 辅助功能里打开「自由输入法 Typefly」。已经开着也不行时，先删掉它再加一次（装新版后系统有时还认旧的）。")
            case .keyListenerOff:
                return String(localized: "选中文字按快捷键翻译的按键监听没开起来。点「一键修复」重开。")
            case .duplicate(let path):
                return String(localized: "还装着另一份输入法：\(path)。两份会抢，请删掉它，留下这一份。")
            }
        }
    }

    @MainActor static func problems() -> [Problem] {
        // 开发用：TF_PROBLEMS=all 设置截图看四种问题的样子
        if ProcessInfo.processInfo.environment["TF_PROBLEMS"] == "all" {
            return [.oldVersionRunning(installed: "9.9.9"), .noAccessibility, .keyListenerOff,
                    .duplicate(path: "/Library/Input Methods/Typefly.app")]
        }
        var list: [Problem] = []
        if let v = installedVersion(), v != AppInfo.version { list.append(.oldVersionRunning(installed: v)) }
        if !SelectionTranslator.trusted {
            list.append(.noAccessibility)
        } else if isInputMethodProcess, !SelectionShortcut.shared.isRunning {
            list.append(.keyListenerOff)
        }
        list += duplicates().map { .duplicate(path: $0) }
        return list
    }

    /// 是装好的输入法进程（不是 --settings 这种只开设置面板的、也不是开发时从 build 里跑的）
    static var isInputMethodProcess: Bool {
        !CommandLine.arguments.contains("--settings") && Bundle.main.bundlePath.contains("/Input Methods/")
    }

    /// 磁盘上这份 App 的版本号（装了新版、进程还没换时和 AppInfo.version 不一样）
    static func installedVersion() -> String? {
        let plist = Bundle.main.bundleURL.appendingPathComponent("Contents/Info.plist")
        guard let info = NSDictionary(contentsOf: plist) else { return nil }
        return info["CFBundleShortVersionString"] as? String
    }

    /// 两个输入法文件夹里，和这份同一个 ID、但不是这份的
    static func duplicates() -> [String] {
        // 开发时从 build 里跑：装好的那份才是正主，不算「另一份」
        guard Bundle.main.bundlePath.contains("/Input Methods/"), let id = Bundle.main.bundleIdentifier else { return [] }
        let me = Bundle.main.bundleURL.resolvingSymlinksInPath().path
        let dirs = [FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Input Methods"),
                    URL(fileURLWithPath: "/Library/Input Methods")]
        var found: [String] = []
        for dir in dirs {
            let apps = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
            for app in apps where app.pathExtension == "app" {
                guard app.resolvingSymlinksInPath().path != me,
                      Bundle(url: app)?.bundleIdentifier == id else { continue }
                found.append(app.path)
            }
        }
        return found
    }

    // MARK: - 一键修复

    /// 修了什么（显示给用户）。needsRestart = 要重启输入法换成新版
    @MainActor static func repair() -> (done: [String], needsRestart: Bool) {
        var done: [String] = []
        Shortcuts.reset()
        done.append(String(localized: "翻译、润色快捷键恢复默认"))
        let removed = removeObsolete()
        done.append(String(localized: "删掉旧版留下的设置 \(removed) 个"))
        BubblePanel.forgetPosition()
        done.append(String(localized: "译文框回到默认位置"))
        if SelectionTranslator.trusted {
            if isInputMethodProcess { SelectionShortcut.shared.restart() }
            if isInputMethodProcess {
                done.append(SelectionShortcut.shared.isRunning ? String(localized: "按键监听已重开") : String(localized: "按键监听还是开不起来，请重启电脑"))
            }
        } else {
            SelectionTranslator.askForPermission()
            done.append(String(localized: "打开了辅助功能设置，请打开「自由输入法 Typefly」"))
        }
        let old = isInputMethodProcess && (installedVersion().map { $0 != AppInfo.version } ?? false)
        if old { done.append(String(localized: "输入法马上重启：点一下输入框就是新版")) }
        DebugLog.write("一键修复：删旧设置 \(removed) 个，重启 \(old)")
        return (done, old)
    }
}
