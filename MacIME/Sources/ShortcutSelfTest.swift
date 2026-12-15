import AppKit
import InputMethodKit

/// 开发用：Typefly --shortcut-selftest：⌃1 常用、⌃2…⌃9 别的语言、⌃` 润色、双击 Control（不真的去翻译：按下后马上 Esc 取消）
enum ShortcutSelfTest {
    static func key(_ code: UInt16, _ mods: NSEvent.ModifierFlags, _ chars: String) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mods, timestamp: ProcessInfo.processInfo.systemUptime,
                         windowNumber: 0, context: nil, characters: chars, charactersIgnoringModifiers: chars,
                         isARepeat: false, keyCode: code)!
    }
    static func ctrl(_ d: Int) -> NSEvent { key(Shortcut.digitCodes[d], .control, "\(d)") }
    static let esc = key(53, [], "\u{1b}")
    static func control(_ down: Bool, at t: TimeInterval) -> NSEvent {
        NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: down ? .control : [], timestamp: t,
                         windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
                         isARepeat: false, keyCode: 59)!
    }

    @MainActor static func run() {
        NSApplication.shared.setActivationPolicy(.accessory)
        let d = UserDefaults.standard
        let saved = ["targets", "langShortcuts", "oldTargetsMerged", "inputMode", "inputLanguages"].map { ($0, d.object(forKey: $0)) }
        WordMemory.shared.isOn = false
        var ok = 0, total = 0
        func check(_ name: String, _ pass: Bool, _ detail: String = "") {
            total += 1
            if pass { ok += 1 }
            print("\(pass ? "✓" : "✗") \(name)\(detail.isEmpty ? "" : "  \(detail)")")
        }
        func controller() -> TypeflyInputController { TypeflyInputController(server: nil, delegate: nil, client: nil)! }

        // 打开中文简体、日文、英文：⌃1 中文、⌃2 日文、⌃3 英文（键跟着语言走）
        d.removeObject(forKey: "targets")
        d.set(true, forKey: "oldTargetsMerged")
        Prefs.inputLanguages = ["pinyin", "japanese", "english"]
        Prefs.inputMode = .pinyin
        Shortcuts.reset()
        check("默认 ⌃1 中 ⌃2 日 ⌃3 英 ⌃` 润色", Shortcuts.key(for: "zh") == .control(1) && Shortcuts.key(for: "ja") == .control(2)
              && Shortcuts.key(for: "en") == .control(3) && Shortcuts.key(for: "polish") == Shortcut(keyCode: 50, mods: .control))
        check("常用：打中文 → 日文，打日文 → 中文，打英文 → 中文", Shortcuts.favorite(for: "zh") == "ja"
              && Shortcuts.favorite(for: "ja") == "zh" && Shortcuts.favorite(for: "en") == "zh" && Shortcuts.favorite(for: "zh-Hant") == "ja")
        check("Tab 顺序：打中文 日、英", Shortcuts.targets(for: "zh") == ["ja", "en"], "\(Shortcuts.targets(for: "zh"))")
        Prefs.inputLanguages = ["pinyin", "japanese", "english", "korean"]
        check("新打开韩文：拿 ⌃4，别的不变", Shortcuts.key(for: "ko") == .control(4) && Shortcuts.key(for: "en") == .control(3))
        Prefs.inputLanguages = ["pinyin", "english", "korean"]
        check("关掉日文：键让出来，别的不变", Shortcuts.key(for: "ja") == nil && Shortcuts.key(for: "en") == .control(3)
              && Shortcuts.key(for: "ko") == .control(4) && Shortcuts.favorite(for: "zh") == "en")
        Prefs.inputLanguages = ["pinyin", "japanese", "english", "korean"]
        check("再打开日文：拿空着的 ⌃2", Shortcuts.key(for: "ja") == .control(2))
        Prefs.inputLanguages = ["pinyin", "japanese", "english"]
        check("⌃2 = 日文", Shortcuts.match(ctrl(2)) == .language("ja"))
        check("⌃` = 润色", Shortcuts.match(key(50, .control, "`")) == .polish)
        check("只按 2 不算", Shortcuts.match(key(19, [], "2")) == nil)
        check("⌘2（浏览器切标签）不算", Shortcuts.match(key(19, .command, "2")) == nil)
        Shortcuts.set(Shortcut(keyCode: 14, mods: [.control, .option]), for: "ja")
        check("日文改成 ⌃⌥E", Shortcuts.match(key(14, [.control, .option], "e")) == .language("ja") && Shortcuts.match(ctrl(2)) == nil
              && Shortcuts.favorite(for: "zh") == "en", Shortcuts.favorite(for: "zh") ?? "-")
        check("重复的键会提示", Shortcuts.clash(.control(3), except: "ja") == "en")
        Shortcuts.set(nil, for: "en")
        check("⌫ 不用快捷键", Shortcuts.key(for: "en") == nil && Shortcuts.match(ctrl(3)) == nil)
        Shortcuts.reset()
        check("恢复默认", Shortcuts.key(for: "ja") == .control(2) && Shortcuts.key(for: "en") == .control(3))
        // 旧版「译成」里勾过韩文：升级后韩文自动打开
        d.set(false, forKey: "oldTargetsMerged")
        d.set(["ja", "ko"], forKey: "targets")
        Shortcuts.ensureKeys()
        check("旧版勾过的韩文自动打开", Prefs.inputLanguages.contains("korean") && Shortcuts.key(for: "ko") == .control(4), "\(Prefs.inputLanguages)")
        Prefs.inputLanguages = ["pinyin", "japanese", "english"]
        Shortcuts.reset()

        do {
            let client = EnglishSelfTest.FakeClient()
            check("没在打字：⌃2 交给 App", !controller().handle(ctrl(2), client: client))
        }
        do {
            let client = EnglishSelfTest.FakeClient()
            let c = controller()
            EnglishSelfTest.type("nihao", c, client)
            let same = c.handle(ctrl(1), client: client)
            check("打中文按 ⌃1（中文）：吃掉、不译", same && client.doc.isEmpty
                  && client.marked.replacingOccurrences(of: "'", with: "").contains("nihao"))
            let started = c.handle(ctrl(2), client: client)
            _ = c.handle(esc, client: client)
            check("打中文按 ⌃2：开始译成日文", started && !client.doc.contains("2"),
                  "doc \(client.doc.debugDescription) marked \(client.marked.debugDescription)")
        }
        // 听写（连按两下 Fn）打进来的字不经过输入法：说完直接按 ⌃数字 / ⌃` 就处理这一段（和 Windows 的 Win+H 一样）
        do {
            let client = EnglishSelfTest.FakeClient()
            client.doc = "Hi "
            let c = controller()
            c.activateServer(client)
            client.doc += "我明天给你发货"                     // 说进来的
            let started = c.handle(ctrl(2), client: client)
            // 译好前原文留在输入框里，译好整段换掉（用 Mac 自带翻译，最多等 10 秒）
            let deadline = Date().addingTimeInterval(10)
            while client.doc.contains("明天"), Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.2)) }
            check("听写说完按 ⌃2：这一段换成日文（前面的 Hi 不动）", started && client.doc.hasPrefix("Hi ") && !client.doc.contains("明天")
                  && client.doc.unicodeScalars.contains { (0x3041...0x30FF).contains($0.value) || $0.properties.isIdeographic },
                  "started \(started) doc \(client.doc.debugDescription)")
            if client.doc.contains("明天") { _ = c.handle(esc, client: client) }
        }
        do {
            let client = EnglishSelfTest.FakeClient()
            let c = controller()
            c.activateServer(client)
            client.doc += "嗯那个我明天呃给你发货"
            let started = c.handle(key(50, .control, "`"), client: client)
            check("听写说完按 ⌃`：拿这一段去润色", started && client.doc.isEmpty && client.marked.contains("明天"),
                  "doc \(client.doc.debugDescription) marked \(client.marked.debugDescription)")
            _ = c.handle(esc, client: client)
        }
        do {
            let client = EnglishSelfTest.FakeClient()
            let c = controller()
            c.activateServer(client)
            client.doc += "我明天给你发货"
            _ = c.handle(key(124, [], ""), client: client)    // 说完又按了键（→）：不算刚说的
            check("听写后又按过键：⌃2 交给 App", !c.handle(ctrl(2), client: client) && client.doc == "我明天给你发货")
            let c2 = controller()
            let client2 = EnglishSelfTest.FakeClient()
            c2.activateServer(client2)
            client2.doc += "嗯"
            check("只多了 1 个字：⌃2 交给 App", !c2.handle(ctrl(2), client: client2))
        }
        // ⇧Tab 不再打开润色风格列表：打字时只在候选里往回选，不发给 AI、不交给 App
        do {
            let client = EnglishSelfTest.FakeClient()
            let c = controller()
            EnglishSelfTest.type("nihao", c, client)
            let handled = c.handle(key(48, .shift, "\t"), client: client)
            check("打字时 ⇧Tab：留在候选里，不润色", handled && client.doc.isEmpty
                  && client.marked.replacingOccurrences(of: "'", with: "").contains("nihao"),
                  "doc \(client.doc.debugDescription) marked \(client.marked.debugDescription)")
            _ = c.handle(esc, client: client)
            check("没在打字时 ⇧Tab：交给 App", !controller().handle(key(48, .shift, "\t"), client: EnglishSelfTest.FakeClient()))
        }
        // Tab 照原生输入法（12-14 删了 Tab 翻译）：拼音、日文 Tab 在候选里往后选，不翻译；俄文等打的原样上屏、Tab 给 App
        do {
            let client = EnglishSelfTest.FakeClient()
            let c = controller()
            EnglishSelfTest.type("nihao", c, client)
            let handled = c.handle(key(48, [], "\t"), client: client)
            check("打拼音按 Tab：在候选里往后选，不翻译、不上屏", handled && client.doc.isEmpty
                  && client.marked.replacingOccurrences(of: "'", with: "").contains("nihao"),
                  "doc \(client.doc.debugDescription) marked \(client.marked.debugDescription)")
            _ = c.handle(esc, client: client)
            check("没在打字时 Tab：交给 App", !controller().handle(key(48, [], "\t"), client: EnglishSelfTest.FakeClient()))
            Prefs.inputLanguages = ["pinyin", "japanese", "english", "russian"]
            Prefs.inputMode = .japanese
            let jc = EnglishSelfTest.FakeClient(), j = controller()
            EnglishSelfTest.type("nihon", j, jc)
            let jHandled = j.handle(key(48, [], "\t"), client: jc)
            check("打日文按 Tab：选预测候选，不翻译、不上屏", jHandled && jc.doc.isEmpty && !jc.marked.isEmpty,
                  "doc \(jc.doc.debugDescription) marked \(jc.marked.debugDescription)")
            _ = j.handle(esc, client: jc)
            Prefs.inputMode = .russian
            let rc = EnglishSelfTest.FakeClient(), r = controller()
            EnglishSelfTest.type("privet", r, rc)
            let rHandled = r.handle(key(48, [], "\t"), client: rc)
            check("打俄文按 Tab：打的原样上屏，Tab 给 App", !rHandled && !rc.doc.isEmpty && rc.marked.isEmpty,
                  "doc \(rc.doc.debugDescription) marked \(rc.marked.debugDescription)")
            Prefs.inputLanguages = ["pinyin", "japanese", "english"]
            Prefs.inputMode = .pinyin
        }
        // 选中的字也能用；按到同一种语言的键原样交给 App
        do {
            let client = EnglishSelfTest.FakeClient()
            client.doc = "hello world"
            client.selection = NSRange(location: 0, length: 11)
            let c = controller()
            check("选中英文按 ⌃3（英文）：交给 App", !c.handle(ctrl(3), client: client))
            let started = c.handle(ctrl(2), client: client)
            _ = c.handle(esc, client: client)
            check("选中英文按 ⌃2：接住", started && !client.doc.contains("2"), "doc \(client.doc.debugDescription)")
        }
        // 双击 Control：选中了字 → 发「已接手」；没选中 → 不发
        var claimed = 0
        TypeflyInputController.claimedName = "com.typefly.doubleControl.claimed.selftest"   // 别让装着的向导收到
        let obs = DistributedNotificationCenter.default().addObserver(forName: .init(TypeflyInputController.claimedName), object: nil,
                                                                      queue: .main) { _ in claimed += 1 }
        func doubleTap(_ c: TypeflyInputController, _ client: EnglishSelfTest.FakeClient, gap: TimeInterval = 0.1) {
            let t = ProcessInfo.processInfo.systemUptime
            for (down, dt) in [(true, 0.0), (false, 0.08), (true, 0.08 + gap), (false, 0.16 + gap)] {
                _ = c.handle(control(down, at: t + dt), client: client)
            }
        }
        func spin() { RunLoop.main.run(until: Date().addingTimeInterval(0.4)) }
        do {
            let client = EnglishSelfTest.FakeClient()
            client.doc = "明天发货"
            client.selection = NSRange(location: 0, length: 4)
            let c = controller()
            doubleTap(c, client)
            _ = c.handle(esc, client: client)
            spin()
            check("选中了字双击 Control：发「已接手」", claimed == 1, "claimed \(claimed)")
        }
        do {
            let client = EnglishSelfTest.FakeClient()
            client.doc = "明天发货"
            let c = controller()
            doubleTap(c, client)
            spin()
            check("没选中双击 Control：不发（交给向导）", claimed == 1, "claimed \(claimed)")
            client.selection = NSRange(location: 0, length: 4)
            doubleTap(c, client, gap: 0.6)
            spin()
            check("两下隔太久：不算", claimed == 1, "claimed \(claimed)")
        }
        DistributedNotificationCenter.default().removeObserver(obs)

        for (k, v) in saved { if let v { d.set(v, forKey: k) } else { d.removeObject(forKey: k) } }
        print("快捷键 \(ok)/\(total)")
        exit(ok == total ? 0 : 1)
    }
}
