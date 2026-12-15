import AppKit
import AVFoundation
import Speech

/// 开发用：Typefly --voice-selftest：按住右 ⌥ 说话（不用麦克风）。
/// - 音量算法、短按右 ⌥ 不开始、按着时按别的键取消
/// - 用 say 合成的声音文件测本机识别（中文、日文）
/// - TF_AI=1：真 AI 整理一次口语（用额度，少跑）
/// - TF_SHOT=路径：把正在听的小条截一张
enum VoiceSelfTest {
    @MainActor static func run() {
        NSApplication.shared.setActivationPolicy(.accessory)
        var ok = 0, total = 0
        func check(_ pass: Bool, _ what: String, _ got: String = "") {
            total += 1
            if pass { ok += 1 }
            print("\(pass ? "✓" : "✗") \(what)\(pass || got.isEmpty ? "" : "（得到 \(got)）")")
        }

        // 1. 音量：安静 ≈ 0，大声接近 1
        let format = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
        let quiet = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1600)!
        quiet.frameLength = 1600
        let loud = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1600)!
        loud.frameLength = 1600
        for i in 0..<1600 {
            quiet.floatChannelData![0][i] = 0.0005 * Float(sin(Double(i)))
            loud.floatChannelData![0][i] = 0.5 * Float(sin(Double(i) * 0.3))
        }
        check(VoiceInput.level(quiet) < 0.05, "安静时波浪不跳", "\(VoiceInput.level(quiet))")
        check(VoiceInput.level(loud) > 0.8, "大声时波浪跳得高", "\(VoiceInput.level(loud))")

        // 2. 按键：短按右 ⌥ 不开始；按住时按了别的键 = 取消
        let c = TypeflyInputController()
        let client = EnglishSelfTest.FakeClient()
        func flags(_ down: Bool) -> NSEvent {
            NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: down ? [.option] : [],
                             timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil,
                             characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 61)!
        }
        _ = c.handle(flags(true), client: client)
        _ = c.handle(flags(false), client: client)
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        check(!VoicePanel.shared.isVisible && client.doc.isEmpty, "短按右 ⌥：不开始听")
        _ = c.handle(flags(true), client: client)
        let a = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.option], timestamp: ProcessInfo.processInfo.systemUptime,
                                 windowNumber: 0, context: nil, characters: "å", charactersIgnoringModifiers: "a", isARepeat: false, keyCode: 0)!
        _ = c.handle(a, client: client)
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        _ = c.handle(flags(false), client: client)
        check(!VoicePanel.shared.isVisible, "按住右 ⌥ 又按了 A（⌥ 组合键）：不开始听")

        // 2b. 说话键能改（用户 12-15）：改成右 ⌘ 后，右 ⌥ 不再触发、右 ⌘ 触发（只看进没进等待，不真开麦克风）
        let savedKey = Prefs.voiceKey
        func key(_ code: UInt16, _ flag: NSEvent.ModifierFlags, _ down: Bool) -> NSEvent {
            NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: down ? [flag] : [],
                             timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil,
                             characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code)!
        }
        Prefs.voiceKey = .rightCommand
        _ = c.handle(key(61, .option, true), client: client)
        let optionIgnored = !TypeflyInputController.voicePending
        _ = c.handle(key(61, .option, false), client: client)
        _ = c.handle(key(54, .command, true), client: client)
        let commandStarts = TypeflyInputController.voicePending
        _ = c.handle(key(54, .command, false), client: client)          // 0.25 秒内松开 = 短按，不真开始
        // 2c. 自己定的键（用户 12-16）：右 ⌃、fn 也能用；按着别的修饰键时不算
        Prefs.voiceKey = .rightControl
        _ = c.handle(key(62, .control, true), client: client)
        let controlStarts = TypeflyInputController.voicePending
        _ = c.handle(key(62, .control, false), client: client)
        Prefs.voiceKey = .fn
        _ = c.handle(key(54, .command, true), client: client)
        let commandIgnoredForFn = !TypeflyInputController.voicePending
        _ = c.handle(key(54, .command, false), client: client)
        _ = c.handle(key(63, .function, true), client: client)
        let fnStarts = TypeflyInputController.voicePending
        _ = c.handle(key(63, .function, false), client: client)
        let fnShortPress = !TypeflyInputController.voicePending
        Prefs.voiceKey = savedKey
        check(optionIgnored && commandStarts && !TypeflyInputController.voicePending, "说话键改成右 ⌘：右 ⌥ 不触发、右 ⌘ 触发")
        check(controlStarts, "说话键改成右 ⌃：右 ⌃ 触发")
        check(commandIgnoredForFn && fnStarts && fnShortPress, "说话键改成 fn：右 ⌘ 不触发、fn 触发、短按不开始")
        // 存的值：老版本的 61 / 54 照旧；什么键都能存（左 ⌥、A、⌥空格、F5），只有 Esc、大写锁定不行（用户 12-16：「这里不可以限制」）
        check(VoiceKey(stored: 61) == .rightOption && VoiceKey(stored: 54) == .rightCommand && VoiceKey(stored: 62) == .rightControl
              && VoiceKey(stored: 63) == .fn && VoiceKey(stored: 96)?.label == "F5" && VoiceKey(stored: 58)?.label == "左 ⌥"
              && VoiceKey(stored: 0) != nil && VoiceKey(stored: 55) != nil && VoiceKey(stored: 98) != nil
              && VoiceKey(stored: 49, mods: Int(NSEvent.ModifierFlags.option.rawValue))?.label == "⌥空格"
              && VoiceKey(stored: 53) == nil && VoiceKey(stored: 57) == nil && VoiceKey(stored: 300) == nil,
              "存的说话键：老值照读；左 ⌥、A、F5、F7、⌥空格都能存；Esc、大写锁定不能")
        check(VoiceKey(stored: 58, mods: Int(NSEvent.ModifierFlags.command.rawValue))?.mods == [], "单个修饰键不带组合")
        check(VoiceKey(stored: 0)?.note != nil && VoiceKey(stored: 60)?.note != nil && VoiceKey.rightOption.note == nil
              && VoiceKey(stored: 96)?.note == nil, "打字键、Shift 有提示；修饰键、F 键没有")
        // 简易键盘只有左 ⌥（用户 12-16）：输入法自己收到的左 ⌥ 也认
        Prefs.voiceKey = VoiceKey(stored: 58)!
        _ = c.handle(key(61, .option, true), client: client)
        let rightIgnored = !TypeflyInputController.voicePending
        _ = c.handle(key(61, .option, false), client: client)
        _ = c.handle(key(58, .option, true), client: client)
        let leftStarts = TypeflyInputController.voicePending
        _ = c.handle(key(58, .option, false), client: client)
        Prefs.voiceKey = savedKey
        check(rightIgnored && leftStarts && !TypeflyInputController.voicePending, "说话键改成左 ⌥：右 ⌥ 不触发、左 ⌥ 触发")

        // 2d. 全局按键监听（真按键走这里）：输入法接不住时 F 键原样放给 App、修饰键照常放行，按住 0.25 秒说一声为什么
        let tapSaved = Prefs.voiceKey
        func cg(_ code: CGKeyCode, down: Bool, flags: CGEventFlags = [], type: CGEventType? = nil) -> CGEvent {
            let e = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)!
            if let type { e.type = type }
            e.flags = flags
            return e
        }
        Prefs.voiceKey = VoiceKey(stored: 96)!
        let f5Down = SelectionShortcut.shared.voiceEvent(.keyDown, cg(96, down: true))
        let f5Up = SelectionShortcut.shared.voiceEvent(.keyUp, cg(96, down: false))
        let otherKey = SelectionShortcut.shared.voiceEvent(.keyDown, cg(0, down: true))
        check(f5Down == nil && f5Up == nil && otherKey == nil, "F5 当说话键、输入法接不住：F5 原样给 App，A 不受影响")
        Prefs.voiceKey = .rightOption
        VoicePanel.shared.hide()
        let optDown = SelectionShortcut.shared.voiceEvent(.flagsChanged, cg(61, down: true, flags: .maskAlternate, type: .flagsChanged))
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        let hinted = VoicePanel.shared.isVisible
        let optUp = SelectionShortcut.shared.voiceEvent(.flagsChanged, cg(61, down: false, flags: [], type: .flagsChanged))
        VoicePanel.shared.hide()
        _ = SelectionShortcut.shared.voiceEvent(.flagsChanged, cg(61, down: true, flags: .maskAlternate, type: .flagsChanged))
        _ = SelectionShortcut.shared.voiceEvent(.flagsChanged, cg(61, down: false, flags: [], type: .flagsChanged))
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        let shortQuiet = !VoicePanel.shared.isVisible
        Prefs.voiceKey = tapSaved
        check(optDown == nil && optUp == nil && hinted && shortQuiet, "右 ⌥ 按住、输入法接不住：键照常放行，0.25 秒后提示原因；短按不提示")

        // 3. 小条截图
        if let shot = ProcessInfo.processInfo.environment["TF_SHOT"] {
            let p = VoicePanel.shared
            p.listening(language: "zh", near: NSRect(x: 400, y: 500, width: 1, height: 18))
            p.partial("嗯那个我明天呃给你发货，")
            for i in 0..<40 { p.level(Float(abs(sin(Double(i) * 0.5)))); RunLoop.main.run(until: Date().addingTimeInterval(0.035)) }
            capture(p, to: shot)
            p.working(String(localized: "正在整理…"))
            RunLoop.main.run(until: Date().addingTimeInterval(0.5))
            capture(p, to: shot.replacingOccurrences(of: ".png", with: "-working.png"))
            p.hide()
        }

        // 4. 本机识别：say 合成的中文、日文
        Task { @MainActor in
            // 不在这里要权限（会在用户屏幕上弹框）：没给过就跳过识别这一项
            let auth = SFSpeechRecognizer.authorizationStatus()
            print("  语音识别权限：\(auth == .authorized ? "有" : "还没给（跳过本机识别）")")
            for (lang, voice, words, want) in auth != .authorized ? [] :  [("zh", "Eddy (中文（中国大陆）)", "嗯，那个，我明天呃给你发货", ["明天", "发货"]),
                                               ("ja", "Eddy (日语（日本）)", "明日、商品を発送します", ["明日", "発送"])] {
                let url = URL(fileURLWithPath: NSTemporaryDirectory() + "typefly-voice-\(lang).aiff")
                let say = Process()
                say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
                say.arguments = ["-v", voice, "-o", url.path, words]
                try? say.run(); say.waitUntilExit()
                let t0 = Date()
                do {
                    let text = try await VoiceInput.recognizeFile(url, language: lang)
                    let ms = Int(Date().timeIntervalSince(t0) * 1000)
                    check(want.allSatisfy(text.contains), "本机识别\(Prefs.label(lang))（\(ms) ms）", text)
                    if want.allSatisfy(text.contains) { print("  识别到：\(text)") }
                } catch {
                    check(false, "本机识别\(Prefs.label(lang))", "\(error)")
                }
                try? FileManager.default.removeItem(at: url)
            }
            // 5. 真 AI 整理一次（TF_AI=1）
            if ProcessInfo.processInfo.environment["TF_AI"] == "1" {
                let raw = "嗯那个，我明天呃，我明天给你发货，就是那个，下午吧"
                do {
                    let out = try await Translator().polish(raw, writing: .smooth)
                    check(!out.contains("嗯") && !out.contains("呃") && out.contains("明天") && out.contains("发货"), "说完整理：去掉嗯、呃和重复", out)
                    print("  整理后：\(out)")
                } catch {
                    check(false, "说完整理", "\(error)")
                }
            }
            print("按住说话 \(ok)/\(total)")
            exit(ok == total ? 0 : 1)
        }
    }

    @MainActor private static func capture(_ w: NSWindow, to path: String) {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        task.arguments = ["-x", "-o", "-l", String(w.windowNumber), path]
        try? task.run()
        task.waitUntilExit()
    }
}
