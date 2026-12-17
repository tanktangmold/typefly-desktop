import AppKit
import Carbon.HIToolbox
import ScreenCaptureKit
import UniformTypeIdentifiers
import Vision

// MARK: - 截图（用户 2026-12-15：像微信那样的截图，⌃⌥A 出来）
//
// 按 ⌃⌥A（设置里能改）→ 先把每块屏幕拍下来定住 → 拖一块（或点一下窗口）→ 选区旁边一排工具：
// 矩形、椭圆、箭头、画笔、文字、马赛克、撤销、提取文字（Vision 本机识别）、翻译（译成「选中外文时译成」那种语言）、
// 钉在屏幕上、保存、取消、完成（拷贝到剪贴板）。
// 用户的选择（12-15）：默认 ⌃⌥A（⌃⌘A 是微信的，这台 Mac 装着微信）；放在输入法进程里；全部免费（翻译也不看体验期）。
// 要「屏幕与系统录音」权限，只在第一次按截图键时问。截下来的图、识别出的字、译文都不记日志、不存（除非用户点保存）。

// MARK: 快捷键：Carbon 的全局热键（不用辅助功能权限，任何 App 在前面都能按）

final class ScreenshotHotKey {
    static let shared = ScreenshotHotKey()
    static let id = "screenshot"
    /// 默认 ⌃⌥A
    static let defaultKey = Shortcut(keyCode: 0, mods: [.control, .option])

    private var ref: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private(set) var lastStatus: OSStatus = noErr

    static let changedNote = Notification.Name("com.typefly.screenshotKeyChanged")

    /// 按设置里的键注册（改了键后再调一次）。
    /// 只有输入法进程拿这个键；从「设置」App 打开的设置面板改了键，通知输入法进程重新注册
    @discardableResult func register() -> OSStatus {
        guard Upgrade.isInputMethodProcess || CommandLine.arguments.contains("--screenshot-selftest") else {
            DistributedNotificationCenter.default().postNotificationName(Self.changedNote, object: nil, userInfo: nil, deliverImmediately: true)
            return noErr
        }
        unregister()
        guard Prefs.screenshotOn, let k = Shortcuts.key(for: Self.id) else { lastStatus = noErr; return noErr }   // 设置里关了截图：不占这个键
        if handler == nil {
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
                DispatchQueue.main.async { MainActor.assumeIsolated { Screenshot.shared.start() } }
                return noErr
            }, 1, &spec, nil, &handler)
        }
        var mods: UInt32 = 0
        if k.mods.contains(.control) { mods |= UInt32(controlKey) }
        if k.mods.contains(.option) { mods |= UInt32(optionKey) }
        if k.mods.contains(.shift) { mods |= UInt32(shiftKey) }
        if k.mods.contains(.command) { mods |= UInt32(cmdKey) }
        let hid = EventHotKeyID(signature: OSType(0x5459_4653), id: 1)   // "TYFS"
        lastStatus = RegisterEventHotKey(UInt32(k.keyCode), mods, hid, GetApplicationEventTarget(), 0, &ref)
        if lastStatus != noErr { DebugLog.write("截图快捷键 \(k.label) 注册不了：\(lastStatus)") }
        return lastStatus
    }

    func unregister() {
        if let ref { UnregisterEventHotKey(ref) }
        ref = nil
    }
}

// MARK: - 一次截图

@MainActor
final class Screenshot {
    static let shared = Screenshot()

    /// 正在截图（每块屏幕一个全屏窗口）
    private(set) var windows: [ShotWindow] = []
    private var previousApp: NSRunningApplication?
    /// 钉在屏幕上的图
    var pins: [PinPanel] = []
    private var starting = false

    var isActive: Bool { !windows.isEmpty }

    /// ⌃⌥A
    func start() {
        guard !isActive, !starting else { return }
        guard CGPreflightScreenCaptureAccess() else { askPermission(); return }
        starting = true
        previousApp = NSWorkspace.shared.frontmostApplication
        // 窗口位置（悬停时框出鼠标下的窗口）要在盖上截图窗口之前读
        let windowRects = Self.onScreenWindows()
        Task { @MainActor in
            defer { starting = false }
            do {
                let shots = try await Self.captureScreens()
                guard !shots.isEmpty else { return }
                show(shots, windows: windowRects)
            } catch {
                DebugLog.write("截图：拍不下来 \(error.localizedDescription)")
                BubblePanel.shared.show(title: String(localized: "截图"), text: String(localized: "截不了屏幕：\(error.localizedDescription)"),
                                        near: NSRect(origin: NSEvent.mouseLocation, size: .zero), seconds: 6)
            }
        }
    }

    /// 每块屏幕一张图（点数 × 缩放 = 像素）
    struct ScreenShot {
        let screen: NSScreen
        let image: CGImage
        let scale: CGFloat
    }

    static func captureScreens() async throws -> [ScreenShot] {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        var out: [ScreenShot] = []
        for screen in NSScreen.screens {
            guard let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
                  let display = content.displays.first(where: { $0.displayID == num.uint32Value }) else { continue }
            let scale = screen.backingScaleFactor
            let config = SCStreamConfiguration()
            config.width = Int(screen.frame.width * scale)
            config.height = Int(screen.frame.height * scale)
            config.showsCursor = false
            config.captureResolution = .best
            let filter = SCContentFilter(display: display, excludingWindows: [])
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            out.append(ScreenShot(screen: screen, image: image, scale: scale))
        }
        return out
    }

    /// 屏幕上的窗口（最前面的在前），全局坐标（左上角原点，和 CGWindow 一样）
    static func onScreenWindows() -> [CGRect] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        else { return [] }
        let me = ProcessInfo.processInfo.processIdentifier
        return list.compactMap { info in
            guard (info[kCGWindowOwnerPID as String] as? Int32) != me,
                  (info[kCGWindowLayer as String] as? Int ?? 0) < 25,         // 普通窗口、浮动窗口；菜单栏、Dock 不算
                  (info[kCGWindowAlpha as String] as? Double ?? 1) > 0.05,
                  let b = info[kCGWindowBounds as String] as? [String: CGFloat],
                  let w = b["Width"], let h = b["Height"], w >= 40, h >= 40 else { return nil }
            return CGRect(x: b["X"] ?? 0, y: b["Y"] ?? 0, width: w, height: h)
        }
    }

    private func show(_ shots: [ScreenShot], windows rects: [CGRect]) {
        let mainHeight = NSScreen.screens.first?.frame.height ?? 0
        let mouse = NSEvent.mouseLocation
        for shot in shots {
            let f = shot.screen.frame
            // 窗口框换成这块屏幕上的坐标（左上角原点）
            let local = rects.map { r in
                CGRect(x: r.minX - f.minX, y: f.maxY - mainHeight + r.minY, width: r.width, height: r.height)
            }.filter { $0.intersects(CGRect(origin: .zero, size: f.size)) }
            let w = ShotWindow(shot: shot, windowRects: local)
            windows.append(w)
        }
        NSApp.activate(ignoringOtherApps: true)
        for w in windows { w.orderFrontRegardless() }
        let under = windows.first { $0.frame.contains(mouse) } ?? windows.first
        under?.makeKeyAndOrderFront(nil)
        if let v = under?.shotView { under?.makeFirstResponder(v) }
        DebugLog.write("截图：开始（\(windows.count) 块屏幕）")
    }

    /// 别的屏幕上开始选了：这块的选区清掉
    func didStartSelecting(in view: ShotView) {
        for w in windows where w.shotView !== view { w.shotView.reset() }
    }

    /// 关掉截图（取消、完成、保存、钉住之后）
    func finish() {
        for w in windows { w.orderOut(nil) }
        windows.removeAll()
        if NSApp.isActive, let previousApp, previousApp.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            previousApp.activate()
        }
        previousApp = nil
    }

    // MARK: 权限

    private func askPermission() {
        let d = UserDefaults.standard
        let asked = d.bool(forKey: "screenshotAskedPermission")
        d.set(true, forKey: "screenshotAskedPermission")
        starting = true
        Task.detached {
            // 开关已经打开、只是这个进程启动得早：重启一下接着截
            if PermissionFix.screenGrantedForNewProcess() {
                await MainActor.run { PermissionFix.restart(thenScreenshot: true) }
                return
            }
            // 问过还是没有：系统里那条可能认的是旧版，删掉再按这一版申请
            if asked { PermissionFix.resetEntry("ScreenCapture") }
            await MainActor.run { self.requestPermission(asked: asked) }
        }
    }

    private func requestPermission(asked: Bool) {
        starting = false
        DebugLog.write("截图：没有屏幕录制权限（问过 \(asked)），重新申请")
        CGRequestScreenCaptureAccess()
        if asked, let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
        BubblePanel.shared.show(title: String(localized: "截图要先打开屏幕录制权限"), text: String(localized: """
        在「系统设置 › 隐私与安全性 › 屏幕与系统录音」里打开「Typefly」。打开后输入法会自己重启，再按一次截图键就行。
        只在按截图键时拍一次屏幕，截下来的图不存、不上传；点「保存」才写进你选的文件夹。
        """), near: NSRect(origin: NSEvent.mouseLocation, size: .zero), seconds: 14)
        PermissionFix.restartWhenScreenGranted()
    }

    // MARK: 拷贝、保存、钉住

    static func pngData(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, nil)
        return CGImageDestinationFinalize(dest) ? data as Data : nil
    }

    static func copy(_ image: CGImage, to pb: NSPasteboard = .general) {
        guard let png = pngData(image) else { return }
        pb.clearContents()
        pb.declareTypes([.png, .tiff], owner: nil)
        pb.setData(png, forType: .png)
        if let tiff = NSBitmapImageRep(cgImage: image).tiffRepresentation { pb.setData(tiff, forType: .tiff) }
    }

    /// 存在设置里选的文件夹（默认桌面）：「截图 2026-12-15 10.20.33.png」
    static func save(_ image: CGImage, in folder: URL = Prefs.screenshotFolder) throws -> URL {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let base = String(localized: "截图") + " " + f.string(from: Date())
        var url = folder.appendingPathComponent(base + ".png")
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = folder.appendingPathComponent("\(base) \(n).png"); n += 1
        }
        guard let png = pngData(image) else { throw CocoaError(.fileWriteUnknown) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try png.write(to: url)
        return url
    }

    /// 钉在屏幕上（悬停）：原来的位置，能拖、滚轮缩放、双击或 Esc 关
    @discardableResult func pin(_ image: CGImage, scale: CGFloat, at screenRect: NSRect, show: Bool = true) -> PinPanel {
        let p = PinPanel(image: image, scale: scale, frame: screenRect)
        pins.append(p)
        if show { p.orderFrontRegardless(); p.makeKey() }
        return p
    }

    func unpin(_ p: PinPanel) { pins.removeAll { $0 === p } }

    // MARK: 文字识别（Vision，本机，不联网）

    /// 一行一行读出来（左右挨着的拼成一行），从上往下
    static func recognizeText(_ image: CGImage) async throws -> String {
        let languages = ocrLanguages()
        return try await withCheckedThrowingContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                do { cont.resume(returning: try recognizeSync(image, languages: languages)) } catch { cont.resume(throwing: error) }
            }
        }
    }

    nonisolated static func recognizeSync(_ image: CGImage, languages: [String]) throws -> String {
        func run(_ languages: [String]?) throws -> [VNRecognizedTextObservation] {
            let req = VNRecognizeTextRequest()
            req.recognitionLevel = .accurate
            req.usesLanguageCorrection = true
            req.automaticallyDetectsLanguage = true
            if let languages { req.recognitionLanguages = languages }
            try VNImageRequestHandler(cgImage: image, options: [:]).perform([req])
            return req.results ?? []
        }
        let obs: [VNRecognizedTextObservation]
        do { obs = try run(languages) } catch { obs = try run(nil) }
        // 归到行：中线差不多的算一行，行内从左到右
        struct Piece { let text: String; let box: CGRect }
        let pieces = obs.compactMap { o in o.topCandidates(1).first.map { Piece(text: $0.string, box: o.boundingBox) } }
        var lines: [[Piece]] = []
        for p in pieces.sorted(by: { $0.box.midY > $1.box.midY }) {
            if let i = lines.firstIndex(where: { l in abs(l[0].box.midY - p.box.midY) < min(l[0].box.height, p.box.height) * 0.5 }) {
                lines[i].append(p)
            } else { lines.append([p]) }
        }
        return lines.map { l in
            l.sorted { $0.box.minX < $1.box.minX }.map(\.text).joined(separator: " ")
        }.joined(separator: "\n")
    }

    /// 先认打开的输入语言和母语（Vision 支持的那些），别的交给自动认
    static func ocrLanguages() -> [String] {
        let map = ["zh": "zh-Hans", "zh-Hant": "zh-Hant", "ja": "ja-JP", "ko": "ko-KR", "en": "en-US", "fr": "fr-FR", "de": "de-DE",
                   "es": "es-ES", "pt": "pt-BR", "it": "it-IT", "ru": "ru-RU", "vi": "vi-VT", "th": "th-TH"]
        let codes = [Prefs.readLanguage] + Shortcuts.languages + ["en"]
        var out: [String] = []
        for c in codes { if let l = map[c], !out.contains(l) { out.append(l) } }
        return out
    }
}

// MARK: - 截图时盖在每块屏幕上的窗口

final class ShotWindow: NSWindow {
    let shotView: ShotView

    init(shot: Screenshot.ScreenShot, windowRects: [CGRect]) {
        shotView = ShotView(shot: shot, windowRects: windowRects)
        super.init(contentRect: shot.screen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        level = .screenSaver
        isOpaque = true
        backgroundColor = .black
        hasShadow = false
        isReleasedWhenClosed = false
        acceptsMouseMovedEvents = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        contentView = shotView
        setFrame(shot.screen.frame, display: false)
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

// MARK: - 钉在屏幕上的图

final class PinPanel: NSPanel {
    private let image: CGImage
    private let baseSize: NSSize
    private var zoom: CGFloat = 1
    private let imageView = NSImageView()

    init(image: CGImage, scale: CGFloat, frame: NSRect) {
        self.image = image
        baseSize = NSSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale)
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .floating
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        isMovableByWindowBackground = true
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        imageView.image = NSImage(cgImage: image, size: baseSize)
        imageView.imageScaling = .scaleAxesIndependently
        imageView.wantsLayer = true
        imageView.layer?.borderWidth = 1
        imageView.layer?.borderColor = NSColor.systemGreen.withAlphaComponent(0.8).cgColor
        contentView = imageView
        imageView.toolTip = String(localized: "拖动移动 · 滚轮缩放 · 双击或 Esc 关闭 · 右键拷贝、保存")
        setFrame(NSRect(origin: frame.origin, size: baseSize), display: false)
    }

    override var canBecomeKey: Bool { true }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { close(); return }
        super.mouseDown(with: event)
    }

    override func scrollWheel(with event: NSEvent) {
        let factor: CGFloat = event.scrollingDeltaY > 0 ? 1.08 : (event.scrollingDeltaY < 0 ? 1 / 1.08 : 1)
        zoom = min(max(zoom * factor, 0.2), 5)
        let size = NSSize(width: baseSize.width * zoom, height: baseSize.height * zoom)
        // 以左上角为准缩放
        let top = frame.maxY
        setFrame(NSRect(x: frame.minX, y: top - size.height, width: size.width, height: size.height), display: true)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { close(); return }
        if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers == "c" { copyImage(nil); return }
        super.keyDown(with: event)
    }

    override func rightMouseDown(with event: NSEvent) {
        let m = NSMenu()
        m.addItem(NSMenuItem(title: String(localized: "拷贝"), action: #selector(copyImage(_:)), keyEquivalent: ""))
        m.addItem(NSMenuItem(title: String(localized: "保存"), action: #selector(saveImage(_:)), keyEquivalent: ""))
        m.addItem(.separator())
        m.addItem(NSMenuItem(title: String(localized: "关闭"), action: #selector(closePin(_:)), keyEquivalent: ""))
        for i in m.items { i.target = self }
        NSMenu.popUpContextMenu(m, with: event, for: imageView)
    }

    @objc func copyImage(_ sender: Any?) { Screenshot.copy(image) }
    @objc func saveImage(_ sender: Any?) {
        do {
            let url = try Screenshot.save(image)
            BubblePanel.shared.show(title: String(localized: "已保存"), text: url.path, near: NSRect(x: frame.minX, y: frame.minY, width: 1, height: 1), seconds: 5)
        } catch {
            BubblePanel.shared.show(title: String(localized: "保存不了"), text: error.localizedDescription,
                                    near: NSRect(x: frame.minX, y: frame.minY, width: 1, height: 1), seconds: 6)
        }
    }
    @objc func closePin(_ sender: Any?) { close() }

    override func close() {
        super.close()
        MainActor.assumeIsolated { Screenshot.shared.unpin(self) }
    }
}
