import AppKit
import InputMethodKit

/// 开发用：Typefly --shift-selftest：单按 Shift 轮流换打开的输入语言（用户 12-14 选的「Shift 轮流全部」）。
/// 用假的输入框按真的按键：2 种 / 5 种 / 12 种的顺序、打到一半换不丢字母、Shift+字母和 Shift+方向键不换、连按每一下都算。
/// 不出界面、不记词，跑完把设置改回去
enum ShiftSelfTest {
    typealias Client = EnglishSelfTest.FakeClient

    static func flags(_ down: Bool, _ c: TypeflyInputController, _ client: Client) {
        let e = NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: down ? [.shift] : [],
                                 timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil,
                                 characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 56)!
        _ = c.handle(e, client: client)
    }

    static func tapShift(_ c: TypeflyInputController, _ client: Client) {
        flags(true, c, client)
        flags(false, c, client)
    }

    static func key(_ chars: String, code: UInt16, shift: Bool, _ c: TypeflyInputController, _ client: Client) {
        let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: shift ? [.shift] : [],
                                 timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil,
                                 characters: chars, charactersIgnoringModifiers: chars.lowercased(), isARepeat: false, keyCode: code)!
        if !c.handle(e, client: client), code != 123, code != 124 { client.doc += chars }
    }

    @MainActor static func run() {
        NSApplication.shared.setActivationPolicy(.accessory)
        let savedMode = Prefs.inputMode
        let savedLanguages = UserDefaults.standard.object(forKey: "inputLanguages")
        WordMemory.shared.isOn = false
        var ok = 0, total = 0
        func check(_ pass: Bool, _ what: String) {
            total += 1
            if pass { ok += 1 }
            print("\(pass ? "✓" : "✗") \(what)")
        }
        func newController() -> TypeflyInputController {
            guard let c = TypeflyInputController(server: nil, delegate: nil, client: nil) else { print("没法建 controller"); exit(1) }
            return c
        }

        // 1. 轮流的顺序：按「输入语言」列表，最后一种之后回到第一种
        let all = InputMode.ordered
        for n in [2, 5, 12] {
            Prefs.inputLanguages = all.prefix(n).map(\.rawValue)
            let list = InputMode.enabled
            Prefs.inputMode = list[0]
            let c = newController(), client = Client()
            var seen: [InputMode] = []
            for _ in 0..<(n + 1) {
                tapShift(c, client)
                seen.append(Prefs.inputMode)
            }
            let want = (1...(n + 1)).map { list[$0 % n] }
            check(seen == want, "开 \(n) 种：\(seen.map(\.short).joined(separator: "→"))" + (seen == want ? "" : "  要 \(want.map(\.short).joined(separator: "→"))"))
        }

        // 2. 只开一种：在它和英文字母之间换（和以前一样）
        Prefs.inputLanguages = [all[0].rawValue]
        Prefs.inputMode = all[0]
        do {
            let c = newController(), client = Client()
            tapShift(c, client); let a = Prefs.inputMode
            tapShift(c, client); let b = Prefs.inputMode
            check(a == .english && b == all[0], "只开一种：\(a.short)→\(b.short)")
        }

        // 3. 打到一半换：字母按新语言重新读，不丢
        Prefs.inputLanguages = [InputMode.pinyin, .japanese, .english, .russian].map(\.rawValue)
        Prefs.inputMode = .pinyin
        do {
            let c = newController(), client = Client()
            EnglishSelfTest.type("nihao", c, client)
            let zh = client.marked
            tapShift(c, client); let ja = client.marked, m1 = Prefs.inputMode
            tapShift(c, client); let en = client.marked, m2 = Prefs.inputMode
            tapShift(c, client); let ru = client.marked, m3 = Prefs.inputMode
            check(m1 == .japanese && ja == "にはお", "打到一半 中→日：\(zh.debugDescription) → \(ja.debugDescription)")
            check(m2 == .english && en == "nihao", "打到一半 日→英：\(en.debugDescription)")
            // 英文、俄文这类一个词一个词打的：照打的样子先上屏（现有规则），不丢
            check(m3 == .russian && client.doc + ru == "nihao", "打到一半 英→俄：上屏 \(client.doc.debugDescription) 下划线 \(ru.debugDescription)")
        }

        // 4. Shift 当组合键用：不换
        Prefs.inputLanguages = [InputMode.pinyin, .japanese, .english].map(\.rawValue)
        Prefs.inputMode = .english
        do {
            let c = newController(), client = Client()
            flags(true, c, client)
            key("A", code: 0, shift: true, c, client)
            flags(false, c, client)
            check(Prefs.inputMode == .english, "⇧+A 打大写：不换（还是 \(Prefs.inputMode.short)）")
            flags(true, c, client)
            key("\u{F702}", code: 123, shift: true, c, client)
            flags(false, c, client)
            check(Prefs.inputMode == .english, "⇧+← 选字：不换")
        }

        // 5. 快速连按：每一下都算（以前 0.3 秒内的第二下不算）
        Prefs.inputLanguages = all.prefix(5).map(\.rawValue)
        Prefs.inputMode = InputMode.enabled[0]
        do {
            let c = newController(), client = Client()
            let start = Date()
            for _ in 0..<7 { tapShift(c, client) }
            let ms = Int(Date().timeIntervalSince(start) * 1000)
            let want = InputMode.enabled[7 % 5]
            check(Prefs.inputMode == want, "\(ms) ms 内连按 7 下：到了 \(Prefs.inputMode.short)（要 \(want.short)）")
        }

        // 6. 现在的语言在设置里被关掉：按 Shift 回到上次用的那种或第一种
        Prefs.inputLanguages = [InputMode.pinyin, .english].map(\.rawValue)
        check(TypeflyInputController.nextMode(after: .german, in: InputMode.enabled) != .german, "现在的语言被关掉：换到打开的那几种里")

        print("Shift 轮流 \(ok)/\(total)")
        Prefs.inputMode = savedMode
        if let savedLanguages { UserDefaults.standard.set(savedLanguages, forKey: "inputLanguages") }
        else { UserDefaults.standard.removeObject(forKey: "inputLanguages") }
        exit(ok == total ? 0 : 1)
    }
}
