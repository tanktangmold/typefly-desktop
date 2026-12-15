import AppKit

/// 开发用：Typefly --reply-test：用真的 AI（会用掉额度）跑用户的两个例子：对方的话 + 我打的字 → ⌃` 润色 → ⌃1 译成日文
enum ReplyTest {
    @MainActor static func run() {
        let cases = [
            // ("你好，你今天吃了什么？跟我分享一下。", "吃了拉面"),   // 12-14 已测，口气对
            ("你明天几点钟可以发货？能够快点给我发吗？说清楚，然后告诉我快递单号。", "明天下午发"),
        ]
        Access.unlocked = true
        let style = SettingsStore.shared.writingStyle
        print("说话风格：\(style.name)")
        Task { @MainActor in
            for (partner, text) in cases {
                print("\n对方：\(partner)\n我打：\(text)")
                do {
                    let polished = try await Translator().polish(text, writing: style, replyingTo: partner)
                    print("⌃` 润色：\(polished)")
                    let ja = try await Translator().translate(polished, to: TargetLanguage.find("ja")!, replyingTo: partner, style: style)
                    print("⌃1 日文：\(ja)")
                } catch {
                    print("出错：\(error.localizedDescription)")
                }
            }
            exit(0)
        }
        NSApplication.shared.run()
    }
}

/// 开发用：Typefly --meaning-test [--no-ai]：翻译后显示母语意思（回译）。
/// 先测开关、同一种语言不显示（不用 AI）；不带 --no-ai 时再用真的 AI 跑 5 次（中→日 商务、中→英、长英文回译），
/// 打印每次多花的时间，最后把长的那条显示在气泡里截图到 $TMPDIR/meaning-bubble.png
enum MeaningTest {
    @MainActor static func run() {
        Access.unlocked = true
        let saved = Prefs.showMeaning
        var ok = 0, total = 0
        func check(_ name: String, _ cond: Bool) { total += 1; if cond { ok += 1 } else { print("✗ \(name)") } }
        Prefs.showMeaning = true
        check("开着、译成日文：显示", TypeflyInputController.meaningLanguage(for: "ja") != nil)
        check("开着、译成英文：显示", TypeflyInputController.meaningLanguage(for: "en") != nil)
        let native = Prefs.readLanguage
        check("译成母语 \(native)：不显示", TypeflyInputController.meaningLanguage(for: native) == nil)
        if native.hasPrefix("zh") {
            check("简繁算一种：不显示", TypeflyInputController.meaningLanguage(for: native == "zh" ? "zh-Hant" : "zh") == nil)
        }
        Prefs.showMeaning = false
        check("开关关了：不显示", TypeflyInputController.meaningLanguage(for: "ja") == nil)
        Prefs.showMeaning = saved
        print("开关、语言判断 \(ok)/\(total)")
        guard !CommandLine.arguments.contains("--no-ai") else { exit(ok == total ? 0 : 1) }

        let zh = TargetLanguage.find(native) ?? TargetLanguage.all[0]
        let long = """
        Thank you for your order. We have checked with our warehouse, and the 200 units of the blue model will be shipped \
        tomorrow afternoon by sea freight. The remaining 300 units are still in production and should be ready by the end \
        of next week. We will send you the tracking number and the packing list as soon as the container is loaded. \
        If you would like us to split the shipment differently, please let us know before Wednesday.
        """
        Task { @MainActor in
            func timed(_ label: String, _ f: () async throws -> String) async -> String {
                let t = Date()
                do {
                    let r = try await f()
                    print("\(label)（\(String(format: "%.1f", Date().timeIntervalSince(t))) 秒）：\(r)")
                    return r
                } catch { print("\(label) 出错：\(error.localizedDescription)"); return "" }
            }
            let ja = await timed("⌃ 日文 商务") {
                try await Translator().translate("明天下午发货，单号发了再告诉你，谢谢", to: TargetLanguage.find("ja")!, tone: .formal)
            }
            if !ja.isEmpty { _ = await timed("  回译") { try await Translator().backTranslate(ja, to: zh, from: "ja") } }
            let en = await timed("⌃ 英文") {
                try await Translator().translate("这个价格能再便宜一点吗？我们要500个", to: TargetLanguage.find("en")!)
            }
            if !en.isEmpty { _ = await timed("  回译") { try await Translator().backTranslate(en, to: zh, from: "en") } }
            let back = await timed("长英文回译") { try await Translator().backTranslate(long, to: zh, from: "en") }
            // 气泡里显示长的那条，截图看排版
            let caret = NSRect(x: 300, y: (NSScreen.main?.frame.height ?? 900) - 300, width: 1, height: 18)
            BubblePanel.shared.show(title: String(localized: "这句\(Prefs.label("en"))的意思"), text: back.isEmpty ? long : back,
                                    near: caret, seconds: 20, tag: "meaning")
            try? await Task.sleep(nanoseconds: 600_000_000)
            let out = (ProcessInfo.processInfo.environment["TMPDIR"] ?? "/tmp/") + "meaning-bubble.png"
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            p.arguments = ["-x", "-o", "-l", String(BubblePanel.shared.windowNumber), out]
            try? p.run(); p.waitUntilExit()
            print("气泡截图：\(out)  大小 \(Int(BubblePanel.shared.frame.width))×\(Int(BubblePanel.shared.frame.height))")
            exit(0)
        }
        NSApplication.shared.run()
    }
}
