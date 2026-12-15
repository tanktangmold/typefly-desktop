import AppKit

/// 开发用：Typefly --bubble-selftest：选中只读文字按 ⌃数字 弹出的译文框（和翻译后的母语意思同一个框），不用 AI、不读别的 App。
/// 看：边收边显示时框的上沿不跳、字能选中不能改、长文在框里滚动、每块屏四个角都不出屏、不抢焦点、再按同一个键能认出来、同语言给提示
enum BubbleSelfTest {
    @MainActor static func run() {
        NSApplication.shared.setActivationPolicy(.accessory)
        var ok = 0, total = 0
        func check(_ pass: Bool, _ what: String) {
            total += 1
            if pass { ok += 1 }
            print("\(pass ? "✓" : "✗") \(what)")
        }
        let b = BubblePanel.shared
        let main = NSScreen.screens[0].visibleFrame
        let sel = NSRect(x: main.midX - 100, y: main.midY, width: 200, height: 18)
        let anchor = SelectionShortcut.anchor(sel)
        let tag = "selection:zh"
        // 用户拖过的位置先放一边（测完放回去），框都按默认位置放
        let savedDefaults = UserDefaults.standard.dictionary(forKey: "bubbleTopLeft")
        BubblePanel.forgetPosition()

        // 1. 边收边显示：上沿不跳，tag 一直在
        b.show(title: "译成中文", text: "正在翻译…", near: anchor, seconds: 30, tag: tag)
        let top0 = b.frame.maxY
        var tops: [CGFloat] = []
        var partial = ""
        for w in ["这是", "一段", "从英文", "译过来的", "中文，", "边收边显示。"] {
            partial += w
            b.show(title: "译成中文", text: partial + " …", near: anchor, seconds: 30, tag: tag)
            tops.append(b.frame.maxY)
        }
        b.show(title: "译成中文", text: partial, near: anchor, seconds: 8, copy: partial, tag: tag)
        check(tops.allSatisfy { abs($0 - top0) < 1 } && abs(b.frame.maxY - top0) < 1, "边收边显示时框的上沿不跳（\(Int(top0))）")
        check(b.frame.maxY <= anchor.minY, "框在选区下面（框顶 \(Int(b.frame.maxY)) ≤ 选区底 \(Int(anchor.minY))）")
        check(b.tag == tag && b.isVisible, "收完还是同一个框（tag \(b.tag ?? "nil")）")
        check(b.bodyIsSelectable, "字能选中、不能改")
        check(!b.isKeyWindow && b.isVisible, "弹出来不抢键盘（不是 key window）")

        // 2. 长文：框最高 320 + 标题，在框里滚动
        let long = String(repeating: "这一段很长的译文用来看框里能不能滚动，不会把框撑出屏幕。", count: 80)
        b.show(title: "译成中文", text: long, near: anchor, seconds: 8, copy: long, tag: tag)
        check(b.bodyScrolls && b.frame.height < 400, "长文 \(long.count) 字：框高 \(Int(b.frame.height))，在框里滚动")

        // 3. 每块屏四个角、选区贴边：框都在这块屏里
        var edgeOK = true, n = 0
        for screen in NSScreen.screens {
            let vf = screen.visibleFrame
            for p in [NSPoint(x: vf.minX + 2, y: vf.minY + 2), NSPoint(x: vf.maxX - 2, y: vf.minY + 2),
                      NSPoint(x: vf.minX + 2, y: vf.maxY - 2), NSPoint(x: vf.maxX - 2, y: vf.maxY - 2)] {
                for text in ["短", long] {
                    let r = NSRect(x: p.x, y: p.y - 18, width: 40, height: 18)
                    b.show(title: "译成日文", text: text, near: SelectionShortcut.anchor(r), seconds: 8, copy: text, tag: "selection:ja")
                    n += 1
                    if !vf.insetBy(dx: -1, dy: -1).contains(b.frame) { edgeOK = false; print("  出屏：\(NSStringFromRect(b.frame)) 屏 \(NSStringFromRect(vf))") }
                }
            }
        }
        check(edgeOK, "\(NSScreen.screens.count) 块屏 × 4 个角 × 长短两种：\(n) 次都在屏内")

        // 4. 再按同一个键：认得出是这个键弹的（SelectionShortcut 收到同一个键就关）；别的键不算
        b.show(title: "译成日文", text: "テスト", near: anchor, seconds: 8, copy: "テスト", tag: "selection:ja")
        check(b.tag == "selection:ja" && b.tag != "selection:en", "再按 ⌃日文 的键能关，按别的语言键不当成关")
        b.orderOut(nil)
        check(!b.isVisible && b.tag == nil, "关掉以后 tag 清空（之后按键照常翻译）")

        // 5. 母语意思也用这个框：只关自己那种
        b.show(title: "这句日文的意思", text: "我明天发货。", near: anchor, seconds: 8, tag: "meaning")
        b.hide(tag: "selection:ja")
        let stillMeaning = b.isVisible
        b.hide(tag: "meaning")
        check(stillMeaning && !b.isVisible, "翻译后的母语意思和选中译文共用一个框，各关各的")

        // 6. 同语言：给提示，不原样返回
        check(SelectionShortcut.sameLanguage("zh", "zh") && SelectionShortcut.sameLanguage("zh-Hant", "zh")
              && !SelectionShortcut.sameLanguage("en", "zh"), "选中的已经是目标语言：认得出（中文简繁算一种）")
        check(String(localized: "已经是\(Prefs.label("zh"))").contains(Prefs.label("zh")), "提示文字：\(String(localized: "已经是\(Prefs.label("zh"))"))")

        // 7. 换语言的小提示用另一个框，不顶掉译文
        b.show(title: "译成中文", text: "译文", near: anchor, seconds: 8, copy: "译文", tag: tag)
        BubblePanel.hint.show(title: "", text: "日文", near: anchor, seconds: 0.9)
        check(b.isVisible && b.tag == tag && BubblePanel.hint.isVisible, "单按 Shift 的语言提示不顶掉译文框")

        // 8. 标题和正文：中间留空、左边对齐（用户 12-14 截图：挤在一起）
        b.show(title: "这句日文的意思", text: "非常感谢您的垂询。", near: anchor, seconds: 8, tag: "meaning")
        check(b.titleBodyGap >= 5 && abs(b.titleBodyLeftOffset) < 0.5, "标题和正文空 \(b.titleBodyGap) 点，左边差 \(b.titleBodyLeftOffset) 点")

        // 9. 拖过的位置：记住，之后的框出在同一处；出界、换了屏就回默认；双击（忘掉）回默认
        b.show(title: "这句日文的意思", text: "第一张", near: anchor, seconds: 8, tag: "meaning")
        let defaultTop = NSPoint(x: b.frame.minX, y: b.frame.maxY)
        let moved = NSRect(x: main.minX + 40, y: main.maxY - 40 - b.frame.height, width: b.frame.width, height: b.frame.height)
        BubblePanel.savePosition(moved)
        b.show(title: "译成中文", text: "第二张，长一点的字，换了一个框", near: anchor, seconds: 8, copy: "x", tag: tag)
        check(abs(b.frame.minX - moved.minX) < 1 && abs(b.frame.maxY - moved.maxY) < 1, "拖过以后：下一张出在拖到的地方（左上角 \(Int(b.frame.minX)),\(Int(b.frame.maxY))）")
        BubblePanel.hint.show(title: "", text: "日文", near: anchor, seconds: 0.9)
        check(abs(BubblePanel.hint.frame.maxY - moved.maxY) > 5 || abs(BubblePanel.hint.frame.minX - moved.minX) > 5, "换语言的小提示不跟着拖的位置，还在光标旁")
        BubblePanel.hint.orderOut(nil)
        UserDefaults.standard.set(["dx": CGFloat(-5000), "dy": CGFloat(40), "screen": NSStringFromRect(NSScreen.screens[0].frame)], forKey: "bubbleTopLeft")
        b.show(title: "这句日文的意思", text: "出界", near: anchor, seconds: 8, tag: "meaning")
        check(main.insetBy(dx: -1, dy: -1).contains(b.frame) && !BubblePanel.hasSavedPosition, "记住的位置出界：回默认，并忘掉")
        UserDefaults.standard.set(["dx": CGFloat(40), "dy": CGFloat(40), "screen": "{{0, 0}, {1, 1}}"], forKey: "bubbleTopLeft")
        b.show(title: "这句日文的意思", text: "换屏", near: anchor, seconds: 8, tag: "meaning")
        check(!BubblePanel.hasSavedPosition, "记住的那块屏没了（分辨率变了）：回默认")
        BubblePanel.savePosition(moved)
        BubblePanel.forgetPosition()
        b.show(title: "这句日文的意思", text: "第一张", near: anchor, seconds: 8, tag: "meaning")
        check(abs(b.frame.minX - defaultTop.x) < 1 && abs(b.frame.maxY - defaultTop.y) < 1, "双击回默认：又出在光标下面")
        if let savedDefaults { UserDefaults.standard.set(savedDefaults, forKey: "bubbleTopLeft") } else { BubblePanel.forgetPosition() }

        // 截一张收完的样子（不带字的隐私问题：这里是测试字）
        let sample = "Thank you for your order. We will ship it tomorrow afternoon and send you the tracking number."
        b.show(title: "译成中文", text: "感谢您的订单。我们将于明天下午发货，并把物流单号发给您。", near: anchor, seconds: 8, copy: sample, tag: tag)
        if let path = ProcessInfo.processInfo.environment["TF_SHOT"] {
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
            let task = Process()
            task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            task.arguments = ["-x", "-o", "-l", String(b.windowNumber), path]
            try? task.run(); task.waitUntilExit()
        }
        b.orderOut(nil)
        BubblePanel.hint.orderOut(nil)
        print("译文框 \(ok)/\(total)")
        exit(ok == total ? 0 : 1)
    }
}
