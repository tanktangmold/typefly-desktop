import AppKit
import SwiftUI

// MARK: - 翻译、润色快捷键（用户 2026-12-14：快捷键为主，界面干净；和 Windows 0.7.x 同一套规则）
//
// 默认 ⌃1 = 这段字所属语言的「常用」目标（打中文 → 日文…，设置里每种输入语言选一个），⌃2…⌃9 = 别的勾选语言
// （按设置里的列表顺序，跳过这段字本身的语言）；⌃`：润色。正在打的字、刚上屏还在光标前的那句、选中的字都行。
// 为什么是 ⌃数字：Mac 上浏览器切标签是 ⌘数字，⌥数字会打出 ¡ ™ £ 这些字，⌃数字平时没有 App 用
// （只有「调度中心 › 切换到桌面 N」会用，默认关着；开着的话系统先拿走，可以在设置里换别的键）。
// 只在有东西可译时才接这些键，别的时候原样交给 App。

struct Shortcut: Equatable {
    var keyCode: UInt16
    var mods: NSEvent.ModifierFlags

    static let relevant: NSEvent.ModifierFlags = [.control, .option, .command, .shift]

    init(keyCode: UInt16, mods: NSEvent.ModifierFlags) {
        self.keyCode = keyCode
        self.mods = mods.intersection(Self.relevant)
    }

    init?(_ event: NSEvent) {
        guard event.type == .keyDown else { return nil }
        self.init(keyCode: event.keyCode, mods: event.modifierFlags)
    }

    /// 存成「修饰键数字:键码」
    init?(stored: String) {
        let parts = stored.split(separator: ":")
        guard parts.count == 2, let m = UInt(parts[0]), let k = UInt16(parts[1]) else { return nil }
        self.init(keyCode: k, mods: NSEvent.ModifierFlags(rawValue: m))
    }
    var stored: String { "\(mods.rawValue):\(keyCode)" }

    static func == (a: Shortcut, b: Shortcut) -> Bool { a.keyCode == b.keyCode && a.mods == b.mods }

    /// 数字键 0…9 的键码
    static let digitCodes: [UInt16] = [29, 18, 19, 20, 21, 23, 22, 26, 28, 25]
    static func control(_ digit: Int) -> Shortcut { Shortcut(keyCode: digitCodes[digit], mods: .control) }

    /// 要带 ⌃ ⌥ ⌘ 之一（只按字母、数字会挡住打字）
    var usable: Bool { !mods.intersection([.control, .option, .command]).isEmpty }

    /// ⌃1、⌃⌥T 这样的写法（和苹果菜单里的一样）
    var label: String {
        var s = ""
        if mods.contains(.control) { s += "⌃" }
        if mods.contains(.option) { s += "⌥" }
        if mods.contains(.shift) { s += "⇧" }
        if mods.contains(.command) { s += "⌘" }
        return s + Self.keyName(keyCode)
    }

    private static let names: [UInt16: String] = [
        36: "↩", 48: "⇥", 49: String(localized: "空格"), 51: "⌫", 53: "Esc", 123: "←", 124: "→", 125: "↓", 126: "↑",
        122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8", 101: "F9", 109: "F10",
    ]
    private static func keyName(_ code: UInt16) -> String {
        if let i = digitCodes.firstIndex(of: code) { return "\(i)" }
        if let n = names[code] { return n }
        // 别的键：按美式键盘上印的字
        let letters: [UInt16: String] = [0: "A", 11: "B", 8: "C", 2: "D", 14: "E", 3: "F", 5: "G", 4: "H", 34: "I", 38: "J", 40: "K",
                                         37: "L", 46: "M", 45: "N", 31: "O", 35: "P", 12: "Q", 15: "R", 1: "S", 17: "T", 32: "U",
                                         9: "V", 13: "W", 7: "X", 16: "Y", 6: "Z", 27: "-", 24: "=", 33: "[", 30: "]", 42: "\\",
                                         41: ";", 39: "'", 43: ",", 47: ".", 44: "/", 50: "`"]
        return letters[code] ?? "#\(code)"
    }
}

enum Shortcuts {
    private static let d = UserDefaults.standard

    /// 每种语言一个键（key = 语言代码，"polish" = 润色）："mods:keyCode"，"" = 不用快捷键
    private static var custom: [String: String] {
        get { d.dictionary(forKey: "langShortcuts") as? [String: String] ?? [:] }
        set { d.set(newValue, forKey: "langShortcuts") }
    }

    /// 简体、繁体算一种
    static func family(_ code: String) -> String { code.hasPrefix("zh") ? "zh" : code }

    /// 打开的输入语言（列表顺序）= 能打字、也能译成的语言。用户 12-14：「需要增加使用的输入法语言」
    static var languages: [String] {
        var out: [String] = []
        for m in InputMode.enabled where !out.contains(m.language) { out.append(m.language) }
        return out
    }

    /// 键跟着语言走：打开的语言没有键就拿下一个空着的 ⌃n；关掉的语言把键让出来
    static func ensureKeys() {
        Prefs.mergeOldTargets()
        let on = languages
        var c = custom
        for k in c.keys where k != "polish" && k != ScreenshotHotKey.id && !on.contains(k) { c[k] = nil }
        for lang in on where c[lang] == nil {
            let used = Set(c.values)
            c[lang] = (1...9).map { Shortcut.control($0).stored }.first { !used.contains($0) } ?? ""
        }
        if c != custom { custom = c }
    }

    static func key(for id: String) -> Shortcut? {
        if id == "polish" {
            if let s = custom["polish"] { return s.isEmpty ? nil : Shortcut(stored: s) }
            return Shortcut(keyCode: 50, mods: .control)       // ⌃`（用户 12-14：⌃0 不顺手，润色常用）
        }
        if id == ScreenshotHotKey.id {
            if let s = custom[id] { return s.isEmpty ? nil : Shortcut(stored: s) }
            return ScreenshotHotKey.defaultKey                  // ⌃⌥A（用户 12-15：⌃⌘A 是微信的）
        }
        ensureKeys()
        guard let s = custom[id], !s.isEmpty else { return nil }
        return Shortcut(stored: s)
    }

    static func set(_ key: Shortcut?, for id: String) {
        var c = custom
        c[id] = key?.stored ?? ""
        custom = c
        if id == ScreenshotHotKey.id { ScreenshotHotKey.shared.register() }
    }

    /// 恢复默认：按列表顺序重新给 ⌃1、⌃2…，润色 ⌃`
    static func reset() {
        custom = [:]
        ensureKeys()
        ScreenshotHotKey.shared.register()
    }

    /// 打开的语言按键排：⌃1 在前，再是别的键，没有键的最后
    static var ordered: [String] {
        let on = languages
        func rank(_ code: String) -> Int {
            let i = on.firstIndex(of: code) ?? 0
            guard let k = key(for: code) else { return 200 + i }
            if k.mods == .control, let n = Shortcut.digitCodes.firstIndex(of: k.keyCode), n > 0 { return n }
            return 100 + i
        }
        return on.sorted { rank($0) < rank($1) }
    }

    /// 常用 = 键号最小、和这段字不是同一种语言的（选中字连按两下 Control、Tab 都译成它）。
    /// 用户的情况：打中文 → 日文，打日文 → 中文，打英文 → 中文
    static func favorite(for source: String) -> String? {
        ordered.first { family($0) != family(source) }
    }

    /// 打这种语言时能译成的：常用在最前，同一种不出
    static func targets(for source: String) -> [String] {
        ordered.filter { family($0) != family(source) }
    }

    enum Hit: Equatable { case polish, language(String) }

    /// 按下的是哪个快捷键
    static func match(_ event: NSEvent) -> Hit? {
        guard let k = Shortcut(event), k.usable else { return nil }
        if key(for: "polish") == k { return .polish }
        return languages.first { key(for: $0) == k }.map(Hit.language)
    }

    /// 别的语言（或润色）也用了这个键
    static func clash(_ key: Shortcut, except id: String) -> String? {
        (["polish", ScreenshotHotKey.id] + languages).first { $0 != id && Self.key(for: $0) == key }
    }

    /// 设置里提示重复时写的名字
    static func name(_ id: String) -> String {
        id == "polish" ? String(localized: "润色") : id == ScreenshotHotKey.id ? String(localized: "截图") : Prefs.targetLabel(id)
    }

}

// MARK: - 设置里改快捷键：点一下，按新的键（Esc 取消，⌫ 不用快捷键）

struct ShortcutField: View {
    let id: String
    /// 改了以后让设置面板重画（数字跟着勾选变）
    @Binding var version: Int
    @State private var recording = false
    @State private var monitor: Any?
    @State private var warning: String?

    var body: some View {
        HStack(spacing: 6) {
            if let warning { Text(warning).font(.caption).foregroundStyle(.orange) }
            Button(recording ? String(localized: "按新的键…") : (Shortcuts.key(for: id)?.label ?? String(localized: "无"))) {
                recording ? stop() : start()
            }
            .monospacedDigit()
            .frame(minWidth: 70)
            .id(version)
        }
    }

    private func start() {
        recording = true
        warning = nil
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            if e.keyCode == 53 { stop(); return nil }                         // Esc：不改
            if e.keyCode == 51 || e.keyCode == 117 {                          // ⌫：不用快捷键
                Shortcuts.set(nil, for: id); stop(); return nil
            }
            guard let k = Shortcut(e), k.usable else {
                warning = String(localized: "要带 ⌃ ⌥ ⌘ 之一")
                return nil
            }
            if let other = Shortcuts.clash(k, except: id) {
                warning = String(localized: "和「\(Shortcuts.name(other))」重复了")
                return nil
            }
            Shortcuts.set(k, for: id)
            stop()
            return nil
        }
    }

    private func stop() {
        recording = false
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        version += 1
    }
}

// MARK: - 设置里改按住说话的键：点一下，按一下想用的键（Esc 不改）。用户 12-16：「语音输入快捷键需要可自定义」
// 什么键都行（用户 12-16：「这里不可以限制」）。修饰键（⌥ ⌘ ⌃ ⇧、fn）单独按一下松开才算；
// 按着修饰键再按别的键，录到的是组合（⌥空格）；fn + F5（笔记本上按 F 键要带 fn）录到的是 F5

struct VoiceKeyField: View {
    @Binding var key: VoiceKey
    @State private var recording = false
    @State private var monitor: Any?
    @State private var warning: String?
    /// 正按着、还没松开的修饰键（中间按了别的键就不算它）
    @State private var pendingModifier: UInt16?

    var body: some View {
        HStack(spacing: 6) {
            if let warning { Text(warning).font(.caption).foregroundStyle(.orange) }
            Button(recording ? String(localized: "按一下要用的键…") : key.label) { recording ? stop() : start() }
                .frame(minWidth: 70)
        }
        .onDisappear { stop() }
    }

    static func modifierIsDown(_ e: NSEvent) -> Bool {
        switch e.keyCode {
        case 54, 55: return e.modifierFlags.contains(.command)
        case 58, 61: return e.modifierFlags.contains(.option)
        case 59, 62: return e.modifierFlags.contains(.control)
        case 56, 60: return e.modifierFlags.contains(.shift)
        case 63: return e.modifierFlags.contains(.function)
        case 57: return true
        default: return false
        }
    }

    private func start() {
        recording = true
        warning = nil
        pendingModifier = nil
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { e in
            if e.type == .keyDown {
                pendingModifier = nil
                if e.keyCode == 53 { stop(); return nil }                     // Esc：不改
                take(e.keyCode, mods: e.modifierFlags)
                return nil
            }
            if Self.modifierIsDown(e) {
                pendingModifier = e.keyCode
                if e.keyCode == 57 { take(57) }                               // 大写锁定没有松开
            } else if pendingModifier == e.keyCode {                          // 单独按了一下、松开了
                pendingModifier = nil
                take(e.keyCode)
            }
            return nil
        }
    }

    private func take(_ code: UInt16, mods: NSEvent.ModifierFlags = []) {
        if let why = VoiceKey.refuse(code) { warning = why; return }
        if let k = VoiceKey(stored: Int(code), mods: Int(mods.intersection(VoiceKey.comboMods).rawValue)) { key = k }
        warning = nil
        stop()
    }

    private func stop() {
        recording = false
        pendingModifier = nil
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}
