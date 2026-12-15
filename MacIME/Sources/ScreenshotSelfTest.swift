import AppKit
import Carbon.HIToolbox

/// 开发用：Typefly --screenshot-selftest：截图（不用录屏权限：用画好的假屏幕，窗口不放到屏幕上）。
/// - 快捷键：默认 ⌃⌥A、和语言键查重、一键修复 / 换语言不会删掉它、热键注册得上
/// - 用鼠标事件走一遍：拖出选区、移动、拉大，每种标注画一笔，撤销
/// - 合成图的像素大小、马赛克真的盖住了字（盖住后认不出）、保存成 PNG、拷贝、钉住
/// - 提取文字（Vision 本机识别中文、英文）
/// - TF_SHOT=文件夹：每个工具一张截图；TF_AI=1：真翻译一次（用现在选的翻译服务）
enum ScreenshotSelfTest {
    @MainActor static func run() {
        NSApplication.shared.setActivationPolicy(.accessory)
        var ok = 0, total = 0
        func check(_ pass: Bool, _ what: String, _ got: String = "") {
            total += 1
            if pass { ok += 1 }
            print("\(pass ? "✓" : "✗") \(what)\(pass || got.isEmpty ? "" : "（得到 \(got)）")")
        }
        let shotDir = ProcessInfo.processInfo.environment["TF_SHOT"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        if let shotDir { try? FileManager.default.createDirectory(at: shotDir, withIntermediateDirectories: true) }

        // 1. 快捷键（测完放回这台 Mac 原来的设置）
        let saved = UserDefaults.standard.dictionary(forKey: "langShortcuts")
        defer { UserDefaults.standard.set(saved, forKey: "langShortcuts") }
        var c = saved as? [String: String] ?? [:]
        c[ScreenshotHotKey.id] = nil
        UserDefaults.standard.set(c, forKey: "langShortcuts")
        let def = Shortcuts.key(for: ScreenshotHotKey.id)
        check(def == ScreenshotHotKey.defaultKey && def?.label == "⌃⌥A", "截图默认键 ⌃⌥A", def?.label ?? "无")
        if let lang = Shortcuts.languages.first {
            check(Shortcuts.clash(ScreenshotHotKey.defaultKey, except: lang) == ScreenshotHotKey.id, "给语言设 ⌃⌥A 时提示和「截图」重复")
        }
        let custom = Shortcut(keyCode: 7, mods: [.control, .option])        // ⌃⌥X
        Shortcuts.set(custom, for: ScreenshotHotKey.id)
        Shortcuts.ensureKeys()
        check(Shortcuts.key(for: ScreenshotHotKey.id) == custom, "改成 ⌃⌥X 后，换输入语言（ensureKeys）不会删掉截图键")
        Shortcuts.set(nil, for: ScreenshotHotKey.id)
        check(Shortcuts.key(for: ScreenshotHotKey.id) == nil, "按 ⌫ 不用截图快捷键")
        UserDefaults.standard.set(c, forKey: "langShortcuts")
        let status = ScreenshotHotKey.shared.register()
        // 装着的输入法已经拿着 ⌃⌥A 时，别的进程注册会得到 eventHotKeyExistsErr
        check(status == noErr || status == OSStatus(eventHotKeyExistsErr), "全局热键 ⌃⌥A 注册得上", "\(status)")
        ScreenshotHotKey.shared.unregister()

        // 2. 假屏幕：1440×900 点，2 倍
        let size = NSSize(width: 1440, height: 900), scale: CGFloat = 2
        guard let fake = fakeScreen(size: size, scale: scale), let screen = NSScreen.main else { print("✗ 画不了假屏幕"); exit(1) }
        let win = ShotWindow(shot: .init(screen: screen, image: fake, scale: scale),
                             windowRects: [CGRect(x: 200, y: 140, width: 900, height: 520)])
        win.setFrame(NSRect(origin: .zero, size: size), display: false)
        let v = win.shotView
        v.frame = NSRect(origin: .zero, size: size)

        func ev(_ type: NSEvent.EventType, _ p: NSPoint, clicks: Int = 1) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: NSPoint(x: p.x, y: size.height - p.y), modifierFlags: [],
                               timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: win.windowNumber, context: nil,
                               eventNumber: 0, clickCount: clicks, pressure: 1)!
        }
        func drag(_ a: NSPoint, _ b: NSPoint) {
            v.mouseDown(with: ev(.leftMouseDown, a))
            for i in 1...6 {
                let t = CGFloat(i) / 6
                v.mouseDragged(with: ev(.leftMouseDragged, NSPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t + sin(t * .pi) * 12)))
            }
            v.mouseUp(with: ev(.leftMouseUp, b))
        }
        func shoot(_ name: String) {
            guard let shotDir else { return }
            v.layoutSubtreeIfNeeded()
            var r = v.selection
            for sub in [v.toolbar, v.optionsBar, v.resultPanel] as [NSView] where !sub.isHidden { r = r.union(sub.frame) }
            r = r.insetBy(dx: -24, dy: -30).intersection(v.bounds)
            guard let rep = v.bitmapImageRepForCachingDisplay(in: r) else { return }
            v.cacheDisplay(in: r, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: shotDir.appendingPathComponent(name + ".png"))
        }

        // 3. 点一下 = 选鼠标下的窗口
        v.mouseDown(with: ev(.leftMouseDown, NSPoint(x: 600, y: 300)))
        v.mouseUp(with: ev(.leftMouseUp, NSPoint(x: 600, y: 300)))
        check(v.selection == NSRect(x: 200, y: 140, width: 900, height: 520), "点一下选中鼠标下的窗口", "\(v.selection)")
        // 右键（还没画）= 重新选
        v.rightMouseDown(with: ev(.rightMouseDown, NSPoint(x: 600, y: 300)))
        check(v.selection == .zero, "右键：回到重新选")

        // 4. 拖出选区、移动、拉大
        drag(NSPoint(x: 240, y: 180), NSPoint(x: 1000, y: 560))
        check(v.selection == NSRect(x: 240, y: 180, width: 760, height: 380), "拖出选区", "\(v.selection)")
        check(!v.toolbar.isHidden && v.bounds.contains(v.toolbar.frame), "选好后工具条出现在屏幕里")
        check(v.toolbar.frame.minY >= v.selection.maxY, "下面放得下：工具条在选区下面")
        shoot("1-toolbar")
        drag(NSPoint(x: 500, y: 300), NSPoint(x: 520, y: 330))
        check(v.selection.origin == NSPoint(x: 260, y: 210), "没选工具时拖选区里面 = 移动", "\(v.selection.origin)")
        drag(NSPoint(x: v.selection.maxX, y: v.selection.maxY), NSPoint(x: v.selection.maxX + 20, y: v.selection.maxY + 10))
        check(v.selection.size == NSSize(width: 780, height: 390), "拖右下角拉手 = 拉大", "\(v.selection.size)")

        // 5. 每种工具画一笔
        let s0 = v.selection
        v.toolbar.perform(.tool(.mosaic))
        v.sizeIndex = 2
        // 盖住第一行英文（假屏幕上 y≈260）
        drag(NSPoint(x: s0.minX + 20, y: 262), NSPoint(x: s0.minX + 700, y: 262))
        check(v.marks.count == 1, "马赛克")
        shoot("2-mosaic")
        v.sizeIndex = 1
        v.toolbar.perform(.tool(.rect))
        drag(NSPoint(x: s0.minX + 40, y: s0.minY + 140), NSPoint(x: s0.minX + 360, y: s0.minY + 220))
        check(v.marks.count == 2, "矩形")
        shoot("3-rect")
        v.toolbar.perform(.tool(.oval))
        v.color = ShotOptionsBar.colors[3]
        drag(NSPoint(x: s0.minX + 420, y: s0.minY + 150), NSPoint(x: s0.minX + 700, y: s0.minY + 250))
        check(v.marks.count == 3, "椭圆（换成蓝色）")
        shoot("4-oval")
        v.toolbar.perform(.tool(.arrow))
        v.color = ShotOptionsBar.colors[0]
        drag(NSPoint(x: s0.minX + 120, y: s0.maxY - 40), NSPoint(x: s0.minX + 330, y: s0.maxY - 130))
        check(v.marks.count == 4, "箭头")
        shoot("5-arrow")
        v.toolbar.perform(.tool(.pen))
        v.color = ShotOptionsBar.colors[2]
        drag(NSPoint(x: s0.minX + 400, y: s0.maxY - 60), NSPoint(x: s0.minX + 620, y: s0.maxY - 90))
        check(v.marks.count == 5, "画笔")
        shoot("6-pen")
        v.toolbar.perform(.tool(.text))
        v.color = ShotOptionsBar.colors[0]
        v.mouseDown(with: ev(.leftMouseDown, NSPoint(x: s0.minX + 470, y: s0.maxY - 150)))
        v.mouseUp(with: ev(.leftMouseUp, NSPoint(x: s0.minX + 470, y: s0.maxY - 150)))
        let field = v.subviews.compactMap { $0 as? NSTextField }.first { $0.isEditable }
        check(field != nil, "文字：点一下出输入框")
        field?.stringValue = "这里要改"
        shoot("7-text-editing")
        v.endText(commit: true)
        check(v.marks.count == 6, "文字：回车后画上去")
        shoot("7-text")
        v.undo()
        check(v.marks.count == 5, "撤销：少一笔")
        v.addText("这里要改", at: NSPoint(x: s0.minX + 470, y: s0.maxY - 150))
        v.toolbar.perform(.tool(.text))     // 再点一次 = 不选工具
        check(v.tool == nil, "再点一次同一个工具 = 放下工具")

        // 6. 合成、马赛克盖住字、保存、拷贝、钉住
        guard let img = v.composed(), let plain = v.plainCrop() else { print("✗ 合成不了"); exit(1) }
        check(img.width == Int(s0.width * scale) && img.height == Int(s0.height * scale), "合成图是原分辨率（\(img.width)×\(img.height)）")
        let plainText = (try? Screenshot.recognizeSync(plain, languages: Screenshot.ocrLanguages())) ?? ""
        let markedText = (try? Screenshot.recognizeSync(img, languages: Screenshot.ocrLanguages())) ?? ""
        check(plainText.contains("Hello"), "提取文字：认出英文", plainText)
        check(plainText.contains("你好"), "提取文字：认出中文", plainText)
        check(plainText.contains("こんにちは") || plainText.contains("テスト"), "提取文字：认出日文", plainText)
        check(!markedText.contains("Hello"), "马赛克盖住的那行认不出来了", markedText)
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("typefly-shot-test-\(getpid())", isDirectory: true)
        do {
            let url = try Screenshot.save(img, in: tmp)
            let back = NSImage(contentsOf: url)?.representations.first
            check(url.pathExtension == "png" && back?.pixelsWide == img.width, "保存成 PNG（\(url.lastPathComponent)）")
            let url2 = try Screenshot.save(img, in: tmp)
            check(url2 != url, "同一秒保存两次不会覆盖")
        } catch { check(false, "保存", error.localizedDescription) }
        try? FileManager.default.removeItem(at: tmp)
        let pb = NSPasteboard(name: .init("typefly-shot-test-\(getpid())"))
        Screenshot.copy(img, to: pb)
        check(pb.data(forType: .png) != nil && pb.data(forType: .tiff) != nil, "拷贝：剪贴板里有 PNG 和 TIFF")
        pb.releaseGlobally()
        let pin = Screenshot.shared.pin(img, scale: scale, at: NSRect(x: 100, y: 100, width: s0.width, height: s0.height), show: false)
        check(pin.frame.size == s0.size && Screenshot.shared.pins.count == 1, "钉住：和选区一样大")
        pin.scrollWheel(with: NSEvent(cgEvent: CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: 5, wheel2: 0, wheel3: 0)!)!)
        check(pin.frame.width > s0.width, "钉住：滚轮放大", "\(pin.frame.width)")
        pin.close()
        check(Screenshot.shared.pins.isEmpty, "钉住：关掉")

        // 7. 选区靠下：工具条放到上面
        let saveSel = v.selection
        v.setSelection(NSRect(x: 900, y: 600, width: 500, height: 290))
        check(v.toolbar.frame.maxY <= v.selection.minY && v.bounds.contains(v.toolbar.frame), "选区贴着屏幕下边：工具条放到选区上面")
        v.setSelection(saveSel)

        // 8. 提取文字的面板
        v.extractText()
        wait { !v.resultPanel.text.contains("正在") }
        check(v.resultPanel.text.contains("你好"), "提取文字面板里有识别出的字", v.resultPanel.text)
        shoot("8-ocr")

        // 9. 真翻译（TF_AI=1）
        if ProcessInfo.processInfo.environment["TF_AI"] == "1" {
            v.translate()
            wait(30) { !v.resultPanel.text.contains("正在") && !v.resultPanel.text.hasSuffix("…") }
            print("  翻译结果：\(v.resultPanel.text.prefix(120))")
            check(!v.resultPanel.text.isEmpty && !v.resultPanel.text.contains("Hello Typefly"), "翻译：译成了「选中外文时译成」的语言")
            shoot("9-translate")
        }

        // 10. 真拍屏幕（TF_CAPTURE=1）：只看拍到的大小，不显示、不存（要这个进程有录屏权限）
        if ProcessInfo.processInfo.environment["TF_CAPTURE"] == "1" {
            if CGPreflightScreenCaptureAccess() {
                var shots: [Screenshot.ScreenShot]?
                var err: Error?
                Task { @MainActor in
                    do { shots = try await Screenshot.captureScreens() } catch { err = error }
                }
                wait(15) { shots != nil || err != nil }
                let expect = NSScreen.screens.count
                let sizesOK = shots?.allSatisfy { $0.image.width == Int($0.screen.frame.width * $0.scale) } ?? false
                check(shots?.count == expect && sizesOK, "真拍屏幕：\(expect) 块屏幕，原分辨率",
                      err.map { "\($0)" } ?? shots.map { $0.map { "\($0.image.width)×\($0.image.height)" }.joined(separator: ", ") } ?? "")
                check(!Screenshot.onScreenWindows().isEmpty, "读得到屏幕上的窗口框（点一下选窗口用）")
            } else { print("- 真拍屏幕：跳过（这个进程没有录屏权限）") }
        }

        print("截图自测：\(ok)/\(total)")
        exit(ok == total ? 0 : 1)
    }

    @MainActor private static func wait(_ seconds: TimeInterval = 10, until done: () -> Bool) {
        let end = Date().addingTimeInterval(seconds)
        while !done(), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
    }

    /// 假屏幕：浅灰桌面上一个白窗口，三行字（英文、中文、日文）和几个色块
    static func fakeScreen(size: NSSize, scale: CGFloat) -> CGImage? {
        let w = Int(size.width * scale), h = Int(size.height * scale)
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        ctx.translateBy(x: 0, y: CGFloat(h)); ctx.scaleBy(x: scale, y: -scale)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        NSColor(calibratedRed: 0.55, green: 0.66, blue: 0.78, alpha: 1).setFill()
        NSRect(origin: .zero, size: size).fill()
        NSColor.white.setFill()
        NSBezierPath(roundedRect: NSRect(x: 200, y: 140, width: 900, height: 520), xRadius: 12, yRadius: 12).fill()
        NSColor(white: 0.93, alpha: 1).setFill()
        NSRect(x: 200, y: 140, width: 900, height: 44).fill()
        let lines: [(String, CGFloat, CGFloat)] = [("Hello Typefly screenshot test", 36, 240), ("你好，世界。这是截图测试", 34, 330),
                                                   ("こんにちは、テストです", 34, 410)]
        for (s, size, y) in lines {
            NSAttributedString(string: s, attributes: [.font: NSFont.systemFont(ofSize: size, weight: .regular),
                                                       .foregroundColor: NSColor.black]).draw(at: NSPoint(x: 260, y: y))
        }
        for (i, c) in [NSColor.systemOrange, .systemTeal, .systemPurple].enumerated() {
            c.setFill(); NSRect(x: 260 + CGFloat(i) * 130, y: 500, width: 110, height: 110).fill()
        }
        NSGraphicsContext.restoreGraphicsState()
        return ctx.makeImage()
    }
}
