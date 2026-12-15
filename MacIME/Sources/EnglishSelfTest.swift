import AppKit
import InputMethodKit

/// 开发用：Typefly --english-selftest：用一个假的输入框按真的按键打英文（不用装、不用点输入框），
/// 看一个词一个词打、空格纠正、回车 / Tab / Esc / 标点 / 数字选词对不对。不记住词（WordMemory 关着），跑完把输入语言改回去
enum EnglishSelfTest {
    /// 假的输入框：上屏的字在 doc 里，下划线里的在 marked 里；输入法不要的键（返回 false）照 App 的样子打进 doc
    final class FakeClient: NSObject, IMKTextInput {
        var doc = ""
        var marked = ""
        /// 选中了输入框里的一段（快捷键自测用）；替换时换掉这段
        var selection: NSRange?
        private var len: Int { (doc as NSString).length }

        func insertText(_ string: Any!, replacementRange: NSRange) {
            marked = ""
            let text = (string as? String) ?? (string as? NSAttributedString)?.string ?? ""
            if replacementRange.location != NSNotFound, NSMaxRange(replacementRange) <= len {
                doc = (doc as NSString).replacingCharacters(in: replacementRange, with: text)
                selection = nil
            } else {
                doc += text
            }
        }
        func setMarkedText(_ string: Any!, selectionRange: NSRange, replacementRange: NSRange) {
            // 文档里的一段换成下划线（拿回刚上屏的、选中的字）：那段从 doc 里拿掉
            if replacementRange.location != NSNotFound, NSMaxRange(replacementRange) <= len {
                doc = (doc as NSString).replacingCharacters(in: replacementRange, with: "")
                selection = nil
            }
            marked = (string as? String) ?? (string as? NSAttributedString)?.string ?? ""
        }
        func selectedRange() -> NSRange { selection ?? NSRange(location: len + (marked as NSString).length, length: 0) }
        func markedRange() -> NSRange { marked.isEmpty ? NSRange(location: NSNotFound, length: 0) : NSRange(location: len, length: (marked as NSString).length) }
        func attributedSubstring(from range: NSRange) -> NSAttributedString! {
            let all = (doc + marked) as NSString
            guard range.location != NSNotFound, NSMaxRange(range) <= all.length else { return nil }
            return NSAttributedString(string: all.substring(with: range))
        }
        func length() -> Int { len }
        func characterIndex(for point: NSPoint, tracking mappingMode: IMKLocationToOffsetMappingMode, inMarkedRange: UnsafeMutablePointer<ObjCBool>!) -> Int { 0 }
        func attributes(forCharacterIndex index: Int, lineHeightRectangle lineRect: UnsafeMutablePointer<NSRect>!) -> [AnyHashable: Any]! {
            lineRect?.pointee = NSRect(x: 200, y: 400, width: 1, height: 18)
            return [:]
        }
        func validAttributesForMarkedText() -> [Any]! { [] }
        func overrideKeyboard(withKeyboardNamed keyboardUniqueName: String!) {}
        func selectMode(_ modeIdentifier: String!) {}
        func supportsUnicode() -> Bool { true }
        func bundleIdentifier() -> String! { "typefly.english-selftest" }
        func windowLevel() -> CGWindowLevel { 0 }
        func supportsProperty(_ property: TSMDocumentPropertyTag) -> Bool { false }
        func uniqueClientIdentifierString() -> String! { "english-selftest" }
        func string(from range: NSRange, actualRange: NSRangePointer!) -> String! { attributedSubstring(from: range)?.string }
        func firstRect(forCharacterRange aRange: NSRange, actualRange: NSRangePointer!) -> NSRect { NSRect(x: 200, y: 400, width: 1, height: 18) }
    }

    /// 打一串键：\n 回车、\t Tab、⎋ Esc、⌫ 退格，别的是字符（大写字母带 ⇧）
    static func type(_ keys: String, _ c: TypeflyInputController, _ client: FakeClient) {
        for k in keys {
            var code: UInt16 = 0
            var chars = String(k)
            switch k {
            case "\n": code = 36; chars = "\r"
            case "\t": code = 48
            case "⎋": code = 53; chars = "\u{1b}"
            case "⌫": code = 51; chars = "\u{7f}"
            case " ": code = 49
            case "`": code = 50
            case "1"..."9": code = 18
            default: code = k.isLetter ? 0 : 41
            }
            let flags: NSEvent.ModifierFlags = k.isUppercase ? [.shift] : []
            let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                     windowNumber: 0, context: nil, characters: chars, charactersIgnoringModifiers: chars.lowercased(),
                                     isARepeat: false, keyCode: code)!
            if !c.handle(e, client: client) {
                // App 自己处理的键
                switch k {
                case "⌫": if !client.doc.isEmpty { client.doc.removeLast() }
                case "⎋": break
                default: client.doc += String(k)
                }
            }
        }
    }

    @MainActor static func run() {
        NSApplication.shared.setActivationPolicy(.accessory)
        let savedMode = Prefs.inputMode
        let savedAuto = SettingsStore.shared.englishAutocorrect
        let savedLanguages = UserDefaults.standard.object(forKey: "inputLanguages")
        WordMemory.shared.isOn = false
        Prefs.inputMode = .english
        // (打的键, 自动纠错, 输入框里应该是, 下划线里应该是)
        let cases: [(String, Bool, String, String)] = [
            ("hello wor", true, "hello ", "wor"),
            ("hello world ", true, "hello world ", ""),
            ("helo ", true, "hello ", ""),
            ("helo ", false, "helo ", ""),
            ("helo1", true, "helo1", ""),                 // 数字不选候选：账号 tank123 照打的
            ("WhatsApp ", true, "WhatsApp ", ""),
            ("don't ", true, "don't ", ""),
            ("dont ", true, "don't ", ""),
            ("e-mail ", true, "e-mail ", ""),
            ("i am ", true, "I am ", ""),
            ("HELLO ", true, "HELLO ", ""),
            ("ok\n", true, "ok\n", ""),
            ("John\t", true, "John\t", ""),
            ("helo⎋", true, "helo", ""),
            ("gogle.com", true, "gogle.com", ""),          // 标点前的词原样上屏，不纠正；后面的字母直接上屏到空格
            ("tank123 ", true, "tank123 ", ""),
            ("helo@gmial.com ", true, "helo@gmial.com ", ""),
            ("https://gogle.com/helo ", true, "https://gogle.com/helo ", ""),
            ("my_acount ", true, "my_acount ", ""),
            ("a.b helo ", true, "a.b hello ", ""),         // 空格以后又出候选、纠正
            ("helo, ", true, "hello, ", ""),               // , ! ? ; 和空格一样纠正
            ("helo; ", true, "hello; ", ""),
            ("a`b ", true, "a`b ", ""),
            ("Hi! 123 ", true, "Hi! 123 ", ""),
            ("helx⌫o ", true, "hello ", ""),
            ("-x ", true, "-x ", ""),
        ]
        var ok = 0
        for (keys, auto, doc, marked) in cases {
            SettingsStore.shared.englishAutocorrect = auto
            let client = FakeClient()
            guard let c = TypeflyInputController(server: nil, delegate: nil, client: nil) else { print("没法建 controller"); exit(1) }
            type(keys, c, client)
            let pass = client.doc == doc && client.marked == marked
            if pass { ok += 1 }
            print("\(pass ? "✓" : "✗") \(keys.debugDescription)\(auto ? "" : "（纠错关）") → \(client.doc.debugDescription) 下划线 \(client.marked.debugDescription)"
                  + (pass ? "" : "  要 \(doc.debugDescription) / \(marked.debugDescription)"))
        }
        // 「英文单词联想和纠错」关掉：字母直接上屏，和系统英文键盘一样
        SettingsStore.shared.englishAutocorrect = true
        Prefs.englishWords = false
        var offOK = 0
        for (keys, doc) in [("helo wor", "helo wor"), ("tank123", "tank123")] {
            let client = FakeClient()
            guard let c = TypeflyInputController(server: nil, delegate: nil, client: nil) else { exit(1) }
            type(keys, c, client)
            let pass = client.doc == doc && client.marked.isEmpty
            if pass { offOK += 1 }
            print("\(pass ? "✓" : "✗") （联想关）\(keys.debugDescription) → \(client.doc.debugDescription) 下划线 \(client.marked.debugDescription)")
        }
        Prefs.englishWords = true
        ok += offOK == 2 ? 0 : -100
        // 别的一个词一个词打的语言照旧（键位、空格上屏）
        let others: [(InputMode, String, String)] = [(.russian, "ghbdtn ", "привет "), (.spanish, "gracias ", "gracias "), (.german, "danke\n", "danke"),
                                                    (.spanish, "hola123 ", "hola123 "), (.french, "jean@gmial.fr ", "jean@gmial.fr ")]
        Prefs.inputLanguages = Prefs.inputLanguages + others.map(\.0.rawValue)
        for (m, keys, doc) in others {
            Prefs.inputMode = m
            let client = FakeClient()
            guard let c = TypeflyInputController(server: nil, delegate: nil, client: nil) else { exit(1) }
            type(keys, c, client)
            let pass = client.doc == doc && client.marked.isEmpty
            if pass { ok += 1 }
            print("\(pass ? "✓" : "✗") \(m.rawValue) \(keys.debugDescription) → \(client.doc.debugDescription)" + (pass ? "" : "  要 \(doc.debugDescription)"))
        }
        print("英文打字 \(ok)/\(cases.count + others.count)")
        Prefs.inputMode = savedMode
        SettingsStore.shared.englishAutocorrect = savedAuto
        if let savedLanguages { UserDefaults.standard.set(savedLanguages, forKey: "inputLanguages") }
        else { UserDefaults.standard.removeObject(forKey: "inputLanguages") }
        exit(ok == cases.count + others.count ? 0 : 1)
    }
}
