import AppKit

/// Mac 输入法自己的设置（菜单栏输入法菜单里改）
enum Prefs {
    private static let d = UserDefaults.standard

    /// 译成哪几种语言（⌃1…⌃9、Tab 轮流）。母语也能勾（打日文、英文时译成中文）；跟这段字同一种语言的那个不出
    /// 能译成的语言 = 打开的输入语言（用户 12-14：「译成哪种语言」不要了，开关一种语言就是能打也能译成它）
    static var targets: [String] { Shortcuts.languages }

    /// 从旧版升上来：以前「译成」里勾过、但没打开为输入语言的，帮他打开（只做一次）
    static func mergeOldTargets() {
        guard !d.bool(forKey: "oldTargetsMerged") else { return }
        d.set(true, forKey: "oldTargetsMerged")
        guard let old = d.stringArray(forKey: "targets") else { return }
        var on = inputLanguages
        for code in old {
            guard let mode = InputMode.ordered.first(where: { $0.language == code }), !on.contains(mode.rawValue) else { continue }
            on.append(mode.rawValue)
        }
        if on != inputLanguages { inputLanguages = on }
    }

    /// 拷贝外文时在光标旁显示中文意思
    static var clipboardMeaning: Bool {
        get { d.object(forKey: "clipboardMeaning") as? Bool ?? true }
        set { d.set(newValue, forKey: "clipboardMeaning") }
    }


    /// 外文译成哪种语言（选中外文按 ⌃数字、连按两下 ⌘C 看意思）：母语是中文时可选简体 / 繁体，别的母语就是母语
    static var readLanguage: String {
        get {
            let v = d.string(forKey: "readLanguage")
            if TargetLanguage.nativeIsChinese, let v, v == "zh" || v == "zh-Hant" { return v }
            return TargetLanguage.native
        }
        set { d.set(newValue, forKey: "readLanguage") }
    }

    /// 用鼠标选中输入框里的字后，在鼠标旁显示「译成中文」/「译成日文」按钮
    /// 选中回复：选中对方的话（任何语言），再打自己的意思，按对方的语言出商务 · 敬语的回复
    static var selectionReply: Bool {
        get { d.object(forKey: "selectionReply") as? Bool ?? true }
        set { d.set(newValue, forKey: "selectionReply") }
    }
    static var selectionButtons: Bool {
        get { d.object(forKey: "selectionButtons") as? Bool ?? true }
        set { d.set(newValue, forKey: "selectionButtons") }
    }

    /// 中文状态下打中文标点（，。？！）
    static var chinesePunctuation: Bool {
        get { d.object(forKey: "chinesePunctuation") as? Bool ?? true }
        set { d.set(newValue, forKey: "chinesePunctuation") }
    }

    /// 最近拷贝的外文是哪种语言：回复对方时用对方的语言

    static var partnerLanguage: String? {
        get {
            guard let code = d.string(forKey: "partnerLanguage"),
                  Date().timeIntervalSince1970 - d.double(forKey: "partnerLanguageAt") < 3 * 3600 else { return nil }
            return code
        }
        set {
            d.set(newValue, forKey: "partnerLanguage")
            d.set(Date().timeIntervalSince1970, forKey: "partnerLanguageAt")
        }
    }

    /// 「译」按钮、表情包默认译成的语言顺序：对方的语言在最前
    static var tabOrder: [String] {
        var list = targets
        if let p = partnerLanguage, p != TargetLanguage.native || ClipboardWatcher.shared.selectionReplyLanguage == p,
           TargetLanguage.find(p) != nil {
            list.removeAll { $0 == p }
            list.insert(p, at: 0)
        }
        return list
    }

    /// 「中 日 英」里出现哪几种（InputMode.rawValue）
    static var inputLanguages: [String] {
        get { d.stringArray(forKey: "inputLanguages") ?? InputMode.allCases.filter(\.onByDefault).map(\.rawValue) }
        set { d.set(newValue, forKey: "inputLanguages") }
    }

    /// 现在打的语言（换 App、重启都记着，和 iPhone 一样）
    static var inputMode: InputMode {
        get {
            let m = d.string(forKey: "inputMode").flatMap(InputMode.init(rawValue:)) ?? InputMode.enabled[0]
            // 英文字母：只开了一种语言时单按 Shift 也能换过去（设置里没勾也行）
            return InputMode.enabled.contains(m) || m == .english ? m : InputMode.enabled[0]
        }
        set { d.set(newValue.rawValue, forKey: "inputMode") }
    }

    /// 上次用的不是英文的那种（切回自由输入法时、现在的语言被关掉时回到它）
    static var mainMode: InputMode {
        get {
            let m = d.string(forKey: "mainMode").flatMap(InputMode.init(rawValue:))
            if let m, m != .english, InputMode.enabled.contains(m) { return m }
            return InputMode.enabled.first { $0 != .english } ?? InputMode.enabled[0]
        }
        set { d.set(newValue.rawValue, forKey: "mainMode") }
    }

    // MARK: 候选条（设置 › 候选条）：用户 2026-12-12「小一点…不常用的可以隐藏」

    /// 候选后面的「译」按钮（不显示时 ⌃1…⌃9 照样能翻译）。用户 2026-12-14：快捷键为主，按钮默认不显示
    static var barTranslate: Bool {
        get { d.object(forKey: "barTranslate") as? Bool ?? false }
        set { d.set(newValue, forKey: "barTranslate") }
    }
    /// 「润」按钮
    static var barPolish: Bool {
        get { d.object(forKey: "barPolish") as? Bool ?? false }
        set { d.set(newValue, forKey: "barPolish") }
    }
    /// 翻译、润色成外文上屏后，在光标旁的小浮条里显示译文翻回母语的意思（用户 2026-12-14 要的，默认开）
    static var showMeaning: Bool {
        get { d.object(forKey: "showMeaning") as? Bool ?? true }
        set { d.set(newValue, forKey: "showMeaning") }
    }
    /// 按住右 ⌥ 说话（用户 12-15 要的，默认开）
    /// 按住哪个键说话（用户 12-15：快捷键要能自己改）。只给单独按住不会误触的右侧修饰键
    /// 截图快捷键开着（用户 12-15：截图要有开关）；关了就不占这个键，菜单里的「截图」照样能用
    static var screenshotOn: Bool {
        get { d.object(forKey: "screenshotOn") as? Bool ?? true }
        set { d.set(newValue, forKey: "screenshotOn") }
    }
    static var settingsPage: SettingsPage {
        get { SettingsPage(rawValue: d.string(forKey: "settingsPage") ?? "") ?? .languages }
        set { d.set(newValue.rawValue, forKey: "settingsPage") }
    }
    static var voiceKey: VoiceKey {
        // 没存过、或存的键用不了：右 ⌥（1.0.84 以前存的 61 / 54 照旧能读）。组合键的修饰键另存在 voiceKeyMods
        get {
            guard let code = d.object(forKey: "voiceKey") as? Int else { return .rightOption }
            return VoiceKey(stored: code, mods: d.integer(forKey: "voiceKeyMods")) ?? .rightOption
        }
        set {
            d.set(newValue.rawValue, forKey: "voiceKey")
            d.set(Int(newValue.mods.rawValue), forKey: "voiceKeyMods")
        }
    }
    static var holdToTalk: Bool {
        get { d.object(forKey: "holdToTalk") as? Bool ?? true }
        set { d.set(newValue, forKey: "holdToTalk") }
    }
    /// 截图点「保存」存到哪（默认桌面，和系统截图一样）
    static var screenshotFolder: URL {
        get {
            if let p = d.string(forKey: "screenshotFolder"), !p.isEmpty { return URL(fileURLWithPath: p, isDirectory: true) }
            return FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
                ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop")
        }
        set { d.set(newValue.path, forKey: "screenshotFolder") }
    }
    /// 说完自动整理口语（去掉嗯、呃、停顿、重复，改识别错的字），默认开
    static var voicePolish: Bool {
        get { d.object(forKey: "voicePolish") as? Bool ?? true }
        set { d.set(newValue, forKey: "voicePolish") }
    }
    /// 语音识别偏向用户常用的词（VoiceVocabulary）；没有设置开关
    static var voiceVocabulary: Bool {
        get { d.object(forKey: "voiceVocabulary") as? Bool ?? false }   // 先关着：评估（--voice-vocab-eval）证明有用再打开
        set { d.set(newValue, forKey: "voiceVocabulary") }
    }
    /// 「中」语言按钮（点一下换下一种）
    static var barLanguage: Bool {
        get { d.object(forKey: "barLanguage") as? Bool ?? true }
        set { d.set(newValue, forKey: "barLanguage") }
    }
    /// 候选里出表情（打「哈哈」有 😄，和苹果、搜狗一样）
    static var emojiCandidates: Bool {
        get { d.object(forKey: "emojiCandidates") as? Bool ?? true }
        set { d.set(newValue, forKey: "emojiCandidates") }
    }
    /// 英文单词联想和纠错（关掉：字母直接上屏，和系统英文键盘一样。用户 2026-12-13：打账号时不要联想，要有地方关）
    static var englishWords: Bool {
        get { d.object(forKey: "englishWords") as? Bool ?? true }
        set { d.set(newValue, forKey: "englishWords") }
    }
    /// 候选条大小：0 小（默认）、1 中、2 大
    static var barSize: Int {
        get { min(2, max(0, d.object(forKey: "barSize") as? Int ?? 0)) }
        set { d.set(newValue, forKey: "barSize") }
    }

    static func label(_ code: String) -> String { TargetLanguage.find(code)?.label ?? code }
    /// 设置、菜单里的语言名：中文分简体、繁体写清楚
    static func targetLabel(_ code: String) -> String {
        switch code {
        case "zh": return String(localized: "中文（简体）")
        case "zh-Hant": return String(localized: "中文（繁体）")
        default: return label(code)
        }
    }
}

/// 按住说话的键：值是 keyCode（存在 voiceKey 里），组合键另有修饰键（voiceKeyMods）。
/// 用户 12-16：「按住右 ⌥ 说没有反应……需要换成自定义快捷键」「这里不可以限制，我用的是简易键盘，没有右 option，左边的有」
/// → 什么键都能用：单个修饰键（左右 ⌥ ⌘ ⌃ ⇧、fn）、F 键、字母数字空格，或者带 ⌃ ⌥ ⌘ ⇧ 的组合（⌥空格）。
/// 只有两个用不了：Esc（说话时用来取消）、大写锁定（系统只告诉开关，不告诉按着没有）。
/// 按下、松开由全局按键监听认（SelectionShortcut，要辅助功能权限，和 Windows 的键盘钩子一样）；
/// 没给辅助功能权限时退回输入法自己收到的修饰键（只有单个修饰键能用）。
struct VoiceKey: Equatable, Hashable {
    let rawValue: Int
    /// 组合键的 ⌃ ⌥ ⌘ ⇧（单个修饰键时是空的）
    let mods: NSEvent.ModifierFlags

    static func == (a: VoiceKey, b: VoiceKey) -> Bool { a.rawValue == b.rawValue && a.mods == b.mods }
    func hash(into h: inout Hasher) { h.combine(rawValue); h.combine(mods.rawValue) }

    static let rightOption = VoiceKey(rawValue: 61)
    static let rightCommand = VoiceKey(rawValue: 54)
    static let rightControl = VoiceKey(rawValue: 62)
    static let fn = VoiceKey(rawValue: 63)
    /// 单个修饰键的键码：右 ⌘ 54、左 ⌘ 55、左 ⇧ 56、左 ⌥ 58、左 ⌃ 59、右 ⇧ 60、右 ⌥ 61、右 ⌃ 62、fn 63
    static let modifierCodes: Set<Int> = [54, 55, 56, 58, 59, 60, 61, 62, 63]
    static let comboMods: NSEvent.ModifierFlags = [.control, .option, .command, .shift]

    private init(rawValue: Int, mods: NSEvent.ModifierFlags = []) {
        self.rawValue = rawValue
        self.mods = Self.modifierCodes.contains(rawValue) ? [] : mods.intersection(Self.comboMods)
    }
    /// 存的值（或设置里刚按的键）：用不了的键回 nil
    init?(stored: Int, mods: Int = 0) {
        guard stored >= 0, stored < 128, Self.refuse(UInt16(stored)) == nil else { return nil }
        self.init(rawValue: stored, mods: NSEvent.ModifierFlags(rawValue: UInt(max(0, mods))))
    }

    var keyCode: UInt16 { UInt16(rawValue) }
    var isModifier: Bool { Self.modifierCodes.contains(rawValue) }
    var flag: NSEvent.ModifierFlags {
        switch rawValue {
        case 54, 55: return .command
        case 59, 62: return .control
        case 58, 61: return .option
        case 56, 60: return .shift
        case 63: return .function
        default: return []
        }
    }
    var cgFlag: CGEventFlags {
        switch rawValue {
        case 54, 55: return .maskCommand
        case 59, 62: return .maskControl
        case 58, 61: return .maskAlternate
        case 56, 60: return .maskShift
        case 63: return .maskSecondaryFn
        default: return []
        }
    }
    /// 组合键的修饰键（CGEvent 里的写法）
    var cgMods: CGEventFlags {
        var f: CGEventFlags = []
        if mods.contains(.control) { f.insert(.maskControl) }
        if mods.contains(.option) { f.insert(.maskAlternate) }
        if mods.contains(.command) { f.insert(.maskCommand) }
        if mods.contains(.shift) { f.insert(.maskShift) }
        return f
    }
    static let functionKeyNames: [Int: String] = [
        122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8", 101: "F9", 109: "F10",
        103: "F11", 111: "F12", 105: "F13", 107: "F14", 113: "F15", 106: "F16", 64: "F17", 79: "F18", 80: "F19", 90: "F20",
    ]
    var label: String {
        switch rawValue {
        case 54: return String(localized: "右 ⌘")
        case 55: return String(localized: "左 ⌘")
        case 56: return String(localized: "左 ⇧")
        case 58: return String(localized: "左 ⌥")
        case 59: return String(localized: "左 ⌃")
        case 60: return String(localized: "右 ⇧")
        case 61: return String(localized: "右 ⌥")
        case 62: return String(localized: "右 ⌃")
        case 63: return String(localized: "fn（🌐）")
        default:
            if let f = Self.functionKeyNames[rawValue] {
                return Shortcut(keyCode: keyCode, mods: mods).label.replacingOccurrences(of: "#\(rawValue)", with: f)
            }
            return Shortcut(keyCode: keyCode, mods: mods).label
        }
    }

    /// 看按说话键时算不算「只按着它」：这几种修饰键
    static let watched: NSEvent.ModifierFlags = [.shift, .command, .control, .option, .function]
    static let watchedCG: CGEventFlags = [.maskShift, .maskCommand, .maskControl, .maskAlternate, .maskSecondaryFn]

    /// 用不了的键说为什么（nil = 能用）。只拦真用不了的：Esc、大写锁定
    static func refuse(_ keyCode: UInt16) -> String? {
        switch keyCode {
        case 53: return String(localized: "Esc 说话时用来取消，不能拿来按住说话")
        case 57: return String(localized: "大写锁定键 Mac 只告诉开关、不告诉按着没有，不能拿来按住说话")
        default: return nil
        }
    }

    /// 能用、但要知道的：nil = 没什么要说的
    var note: String? {
        if rawValue == 56 || rawValue == 60 { return String(localized: "单按一下 Shift 还是换输入语言；按住超过 0.25 秒才开始说话") }
        if isModifier || !mods.isEmpty || Self.functionKeyNames[rawValue] != nil { return nil }
        return String(localized: "这个键平时打字也要用：短按照常打字，按住超过 0.25 秒才开始说话")
    }

    /// 选了 fn 但「按下 🌐 键时」不是「不执行任何操作」：松开 fn 时系统会换输入法、开表情或听写
    static var fnKeyBusy: Bool {
        let v = CFPreferencesCopyAppValue("AppleFnUsageType" as CFString, "com.apple.HIToolbox" as CFString) as? Int
        return (v ?? 1) != 0
    }
}
