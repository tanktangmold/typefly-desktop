import AppKit

// MARK: - 截图的画面：定住的屏幕、选区、标注、工具条、识别 / 翻译结果
//
// 坐标：左上角原点（isFlipped），单位是点；图的像素 = 点 × scale。
// 标注记在屏幕坐标上（不跟选区走）：移动、拉大选区时已经画好的留在原地。

enum ShotTool: String, CaseIterable {
    case rect, oval, arrow, pen, text, mosaic

    var symbol: String {
        switch self {
        case .rect: "rectangle"
        case .oval: "circle"
        case .arrow: "arrow.up.right"
        case .pen: "scribble"
        case .text: ""            // 画一个「A」：textformat 这类符号在中文系统里会变成「格式」
        case .mosaic: "checkerboard.rectangle"
        }
    }
    var name: String {
        switch self {
        case .rect: String(localized: "矩形")
        case .oval: String(localized: "椭圆")
        case .arrow: String(localized: "箭头")
        case .pen: String(localized: "画笔")
        case .text: String(localized: "文字")
        case .mosaic: String(localized: "马赛克")
        }
    }
    /// 粗细三档：线宽 / 字号 / 马赛克笔宽
    var sizes: [CGFloat] {
        switch self {
        case .text: [16, 22, 32]
        case .mosaic: [14, 26, 44]
        default: [2, 4, 7]
        }
    }
}

enum ShotMark {
    case rect(NSRect, NSColor, CGFloat)
    case oval(NSRect, NSColor, CGFloat)
    case arrow(NSPoint, NSPoint, NSColor, CGFloat)
    case pen([NSPoint], NSColor, CGFloat)
    case text(String, NSPoint, NSColor, CGFloat)
    case mosaic([NSPoint], CGFloat)

    var isMosaic: Bool { if case .mosaic = self { return true }; return false }
}

final class ShotView: NSView, NSTextFieldDelegate {
    let shot: Screenshot.ScreenShot
    let image: NSImage
    /// 马赛克用：整块屏幕缩小后的图（画的时候不插值放大 = 一格一格）
    private let pixelated: NSImage?
    let windowRects: [CGRect]

    enum Phase { case choosing, selecting, selected }
    private(set) var phase = Phase.choosing
    var selection: NSRect = .zero
    private var hoverRect: NSRect?
    private(set) var marks: [ShotMark] = []
    private var current: ShotMark?
    var tool: ShotTool? { didSet { toolbar.needsDisplay = true; layoutBars() } }
    var color: NSColor = .systemRed { didSet { optionsBar.needsDisplay = true } }
    var sizeIndex = 1 { didSet { optionsBar.needsDisplay = true } }

    private enum Drag { case none, create(NSPoint), move(NSPoint, NSRect), resize(Int, NSRect), draw }
    private var drag = Drag.none
    private var downPoint: NSPoint = .zero

    let toolbar = ShotToolbar()
    let optionsBar = ShotOptionsBar()
    let resultPanel = ShotResultPanel()
    private var textField: NSTextField?
    private var textOrigin: NSPoint = .zero
    /// 识别出的字（翻译接着用）
    private var recognized: String?
    private var task: Task<Void, Never>?

    init(shot: Screenshot.ScreenShot, windowRects: [CGRect]) {
        self.shot = shot
        let size = shot.screen.frame.size
        image = NSImage(cgImage: shot.image, size: size)
        pixelated = Self.makePixelated(shot.image, block: 10 * shot.scale).map { NSImage(cgImage: $0, size: size) }
        self.windowRects = windowRects
        super.init(frame: NSRect(origin: .zero, size: size))
        toolbar.owner = self
        optionsBar.owner = self
        // 工具条是浅色的：深色模式下也用浅色外观（不然图标是白的，看不见）
        for v in [toolbar, optionsBar, resultPanel] as [NSView] { v.appearance = NSAppearance(named: .aqua) }
        resultPanel.isHidden = true
        for v in [toolbar, optionsBar, resultPanel] as [NSView] { v.isHidden = true; addSubview(v) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeAlways, .inVisibleRect, .cursorUpdate], owner: self))
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    static func makePixelated(_ img: CGImage, block: CGFloat) -> CGImage? {
        let w = max(1, Int(CGFloat(img.width) / block)), h = max(1, Int(CGFloat(img.height) / block))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        ctx.interpolationQuality = .medium
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()
    }

    // MARK: 状态

    func reset() {
        phase = .choosing
        selection = .zero
        marks.removeAll()
        current = nil
        tool = nil
        endText(commit: false)
        task?.cancel()
        recognized = nil
        for v in [toolbar, optionsBar, resultPanel] as [NSView] { v.isHidden = true }
        needsDisplay = true
    }

    var hasMarks: Bool { !marks.isEmpty }

    func setSelection(_ r: NSRect) {
        selection = r.intersection(bounds).integral
        phase = .selected
        layoutBars()
        needsDisplay = true
    }

    func add(_ m: ShotMark) { marks.append(m); needsDisplay = true; toolbar.needsDisplay = true }

    func undo() {
        if textField != nil { endText(commit: false); return }
        guard !marks.isEmpty else { return }
        marks.removeLast()
        needsDisplay = true
        toolbar.needsDisplay = true
    }

    // MARK: 画

    override func draw(_ dirtyRect: NSRect) {
        image.draw(in: bounds, from: .zero, operation: .copy, fraction: 1, respectFlipped: true, hints: nil)
        let dim = NSColor.black.withAlphaComponent(0.42)
        if phase == .choosing {
            dim.setFill()
            if let h = hoverRect {
                let p = NSBezierPath(rect: bounds); p.append(NSBezierPath(rect: h)); p.windingRule = .evenOdd; p.fill()
                NSColor.systemGreen.setStroke()
                let b = NSBezierPath(rect: h.insetBy(dx: 1.5, dy: 1.5)); b.lineWidth = 3; b.stroke()
            } else { bounds.fill() }
            return
        }
        // 选区外面暗下去，里面画标注
        dim.setFill()
        let p = NSBezierPath(rect: bounds); p.append(NSBezierPath(rect: selection)); p.windingRule = .evenOdd; p.fill()
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: selection).addClip()
        drawMarks(marks + (current.map { [$0] } ?? []))
        NSGraphicsContext.restoreGraphicsState()
        // 边框、八个拉手、尺寸
        NSColor.systemGreen.setStroke()
        let border = NSBezierPath(rect: selection.insetBy(dx: -0.5, dy: -0.5)); border.lineWidth = 1; border.stroke()
        NSColor.systemGreen.setFill()
        for h in handleRects() { NSBezierPath(ovalIn: h).fill() }
        drawSizeLabel()
    }

    /// 标注：马赛克先画（盖住原图），别的画在上面
    func drawMarks(_ list: [ShotMark]) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        for m in list where m.isMosaic {
            guard case .mosaic(let pts, let w) = m, let pixelated else { continue }
            let path = CGMutablePath()
            if let first = pts.first {
                path.move(to: first)
                for q in pts.dropFirst() { path.addLine(to: q) }
                if pts.count == 1 { path.addLine(to: NSPoint(x: first.x + 0.1, y: first.y)) }
            }
            ctx.saveGState()
            ctx.addPath(path.copy(strokingWithWidth: w, lineCap: .round, lineJoin: .round, miterLimit: 10))
            ctx.clip()
            ctx.interpolationQuality = .none
            NSGraphicsContext.current?.imageInterpolation = .none
            pixelated.draw(in: bounds, from: .zero, operation: .copy, fraction: 1, respectFlipped: true, hints: [.interpolation: NSImageInterpolation.none.rawValue])
            ctx.restoreGState()
        }
        for m in list {
            switch m {
            case .rect(let r, let c, let w):
                c.setStroke(); let p = NSBezierPath(rect: r.standardized); p.lineWidth = w; p.lineJoinStyle = .round; p.stroke()
            case .oval(let r, let c, let w):
                c.setStroke(); let p = NSBezierPath(ovalIn: r.standardized); p.lineWidth = w; p.stroke()
            case .arrow(let a, let b, let c, let w):
                Self.arrowPath(from: a, to: b, width: w).fill(with: c)
            case .pen(let pts, let c, let w):
                guard let first = pts.first else { continue }
                c.setStroke()
                let p = NSBezierPath(); p.move(to: first)
                for q in pts.dropFirst() { p.line(to: q) }
                p.lineWidth = w; p.lineCapStyle = .round; p.lineJoinStyle = .round; p.stroke()
            case .text(let s, let o, let c, let size):
                NSAttributedString(string: s, attributes: Self.textAttributes(c, size)).draw(at: o)
            case .mosaic: break
            }
        }
    }

    static func textAttributes(_ c: NSColor, _ size: CGFloat) -> [NSAttributedString.Key: Any] {
        [.font: NSFont.systemFont(ofSize: size, weight: .medium), .foregroundColor: c]
    }

    /// 实心箭头：杆从细到粗，头是三角
    static func arrowPath(from a: NSPoint, to b: NSPoint, width w: CGFloat) -> NSBezierPath {
        let dx = b.x - a.x, dy = b.y - a.y
        let len = max(hypot(dx, dy), 0.01)
        let ux = dx / len, uy = dy / len, nx = -uy, ny = ux
        let head = min(len, max(14, w * 5)), headW = head * 0.42, shaft = max(1.5, w * 0.9)
        let base = NSPoint(x: b.x - ux * head, y: b.y - uy * head)
        let p = NSBezierPath()
        p.move(to: NSPoint(x: a.x + nx * 0.5, y: a.y + ny * 0.5))
        p.line(to: NSPoint(x: base.x + nx * shaft, y: base.y + ny * shaft))
        p.line(to: NSPoint(x: base.x + nx * headW, y: base.y + ny * headW))
        p.line(to: b)
        p.line(to: NSPoint(x: base.x - nx * headW, y: base.y - ny * headW))
        p.line(to: NSPoint(x: base.x - nx * shaft, y: base.y - ny * shaft))
        p.line(to: NSPoint(x: a.x - nx * 0.5, y: a.y - ny * 0.5))
        p.close()
        return p
    }

    private func drawSizeLabel() {
        let px = "\(Int(selection.width * shot.scale)) × \(Int(selection.height * shot.scale))"
        let s = NSAttributedString(string: px, attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium), .foregroundColor: NSColor.white])
        let size = s.size()
        var r = NSRect(x: selection.minX, y: selection.minY - size.height - 8, width: size.width + 10, height: size.height + 4)
        if r.minY < 2 { r.origin.y = selection.minY + 4; r.origin.x = selection.minX + 4 }
        NSColor.black.withAlphaComponent(0.7).setFill()
        NSBezierPath(roundedRect: r, xRadius: 4, yRadius: 4).fill()
        s.draw(at: NSPoint(x: r.minX + 5, y: r.minY + 2))
    }

    private func handleRects() -> [NSRect] {
        let r = selection, s: CGFloat = 7
        let pts = [NSPoint(x: r.minX, y: r.minY), NSPoint(x: r.midX, y: r.minY), NSPoint(x: r.maxX, y: r.minY),
                   NSPoint(x: r.maxX, y: r.midY), NSPoint(x: r.maxX, y: r.maxY), NSPoint(x: r.midX, y: r.maxY),
                   NSPoint(x: r.minX, y: r.maxY), NSPoint(x: r.minX, y: r.midY)]
        return pts.map { NSRect(x: $0.x - s / 2, y: $0.y - s / 2, width: s, height: s) }
    }

    private func handle(at p: NSPoint) -> Int? {
        handleRects().firstIndex { $0.insetBy(dx: -5, dy: -5).contains(p) }
    }

    // MARK: 合成：选区里的图 + 标注，原分辨率

    func composed() -> CGImage? {
        let r = selection.integral
        let s = shot.scale
        let w = Int(r.width * s), h = Int(r.height * s)
        guard w > 0, h > 0, let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                                space: shot.image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!,
                                                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: s, y: -s)
        ctx.translateBy(x: -r.minX, y: -r.minY)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        image.draw(in: bounds, from: .zero, operation: .copy, fraction: 1, respectFlipped: true, hints: nil)
        drawMarks(marks)
        NSGraphicsContext.restoreGraphicsState()
        return ctx.makeImage()
    }

    /// 选区里的原图（不带标注，识别文字用）
    func plainCrop() -> CGImage? {
        let s = shot.scale
        let r = selection.integral
        return shot.image.cropping(to: CGRect(x: r.minX * s, y: r.minY * s, width: r.width * s, height: r.height * s))
    }

    // MARK: 鼠标

    override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if phase == .choosing {
            let h = windowRects.first { $0.contains(p) }?.intersection(bounds) ?? bounds
            if h != hoverRect { hoverRect = h; needsDisplay = true }
        }
        updateCursor(at: p)
    }

    override func cursorUpdate(with event: NSEvent) { updateCursor(at: convert(event.locationInWindow, from: nil)) }

    private func updateCursor(at p: NSPoint) {
        guard phase == .selected else { NSCursor.crosshair.set(); return }
        if let h = handle(at: p) {
            (h % 4 == 1 ? NSCursor.resizeUpDown : (h % 4 == 3 ? NSCursor.resizeLeftRight : NSCursor.crosshair)).set()
        } else if selection.contains(p) {
            (tool == nil ? NSCursor.openHand : (tool == .text ? NSCursor.iBeam : NSCursor.crosshair)).set()
        } else { NSCursor.arrow.set() }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeKey()
        let p = convert(event.locationInWindow, from: nil)
        downPoint = p
        if phase == .selected, event.clickCount == 2, selection.contains(p), tool == nil {
            done(); return
        }
        switch phase {
        case .choosing, .selecting:
            Screenshot.shared.didStartSelecting(in: self)
            drag = .create(p)
        case .selected:
            if textField != nil { endText(commit: true) }
            if let h = handle(at: p) { drag = .resize(h, selection); hideBars(); return }
            if selection.contains(p) {
                if let tool {
                    if tool == .text { beginText(at: p); drag = .none; return }
                    drag = .draw
                    current = start(tool, at: p)
                } else { drag = .move(p, selection); hideBars() }
            } else if !hasMarks {
                // 选区外面重新拖一块
                drag = .create(p)
            } else { drag = .none }
        }
    }

    override func mouseDragged(with event: NSEvent) {
        apply(convert(event.locationInWindow, from: nil).clamped(to: bounds))
    }

    /// 拖动中、松开时：按鼠标现在的位置改选区或正在画的那笔
    private func apply(_ p: NSPoint) {
        switch drag {
        case .create(let a):
            guard hypot(p.x - a.x, p.y - a.y) > 3 else { return }
            phase = .selecting
            hideBars()
            selection = NSRect(x: min(a.x, p.x), y: min(a.y, p.y), width: abs(p.x - a.x), height: abs(p.y - a.y))
        case .move(let a, let start):
            var r = start.offsetBy(dx: p.x - a.x, dy: p.y - a.y)
            r.origin.x = min(max(r.minX, 0), bounds.width - r.width)
            r.origin.y = min(max(r.minY, 0), bounds.height - r.height)
            selection = r
        case .resize(let h, let start):
            var minX = start.minX, maxX = start.maxX, minY = start.minY, maxY = start.maxY
            if [0, 6, 7].contains(h) { minX = p.x }
            if [2, 3, 4].contains(h) { maxX = p.x }
            if [0, 1, 2].contains(h) { minY = p.y }
            if [4, 5, 6].contains(h) { maxY = p.y }
            selection = NSRect(x: min(minX, maxX), y: min(minY, maxY), width: abs(maxX - minX), height: abs(maxY - minY))
        case .draw:
            current = extend(current, to: p)
        case .none: return
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil).clamped(to: bounds)
        if case .draw = drag {} else { apply(p) }
        switch drag {
        case .create(let a):
            if phase == .selecting, selection.width >= 4, selection.height >= 4 {
                setSelection(selection)
            } else if hypot(p.x - a.x, p.y - a.y) <= 3 {
                // 点一下：选鼠标下的窗口（没有就整块屏幕）
                setSelection(windowRects.first { $0.contains(p) }?.intersection(bounds) ?? bounds)
            } else { phase = selection.isEmpty ? .choosing : .selected }
        case .move, .resize:
            setSelection(selection)
        case .draw:
            if let c = extend(current, to: p), isMeaningful(c) { add(c) }
            current = nil
        case .none: break
        }
        drag = .none
        needsDisplay = true
    }

    override func rightMouseDown(with event: NSEvent) {
        // 右键：还没画就回到重新选，画过或还没选就退出（和微信一样）
        if phase == .selected, !hasMarks { reset(); return }
        Screenshot.shared.finish()
    }

    private func start(_ t: ShotTool, at p: NSPoint) -> ShotMark {
        let w = t.sizes[sizeIndex]
        switch t {
        case .rect: return .rect(NSRect(origin: p, size: .zero), color, w)
        case .oval: return .oval(NSRect(origin: p, size: .zero), color, w)
        case .arrow: return .arrow(p, p, color, w)
        case .pen: return .pen([p], color, w)
        case .mosaic: return .mosaic([p], w)
        case .text: return .text("", p, color, w)
        }
    }

    private func extend(_ m: ShotMark?, to p: NSPoint) -> ShotMark? {
        guard let m else { return nil }
        func rect(_ o: NSPoint) -> NSRect { NSRect(x: min(o.x, p.x), y: min(o.y, p.y), width: abs(p.x - o.x), height: abs(p.y - o.y)) }
        switch m {
        case .rect(_, let c, let w): return .rect(rect(downPoint), c, w)
        case .oval(_, let c, let w): return .oval(rect(downPoint), c, w)
        case .arrow(let a, _, let c, let w): return .arrow(a, p, c, w)
        case .pen(let pts, let c, let w): return .pen(pts + [p], c, w)
        case .mosaic(let pts, let w): return .mosaic(pts + [p], w)
        case .text: return m
        }
    }

    private func isMeaningful(_ m: ShotMark) -> Bool {
        switch m {
        case .rect(let r, _, _), .oval(let r, _, _): return r.width > 2 && r.height > 2
        case .arrow(let a, let b, _, _): return hypot(b.x - a.x, b.y - a.y) > 4
        case .pen(let pts, _, _): return pts.count > 1
        case .mosaic: return true
        case .text(let s, _, _, _): return !s.isEmpty
        }
    }

    // MARK: 文字

    private func beginText(at p: NSPoint) {
        let size = ShotTool.text.sizes[sizeIndex]
        let f = NSTextField(frame: NSRect(x: p.x - 2, y: p.y - 2, width: max(120, selection.maxX - p.x), height: size + 10))
        f.isBordered = true
        f.drawsBackground = false
        f.focusRingType = .none
        f.font = .systemFont(ofSize: size, weight: .medium)
        f.textColor = color
        f.placeholderString = String(localized: "输入文字，回车完成")
        f.delegate = self
        f.cell?.isScrollable = true
        addSubview(f)
        window?.makeFirstResponder(f)
        textField = f
        textOrigin = NSPoint(x: p.x, y: p.y)
    }

    func endText(commit: Bool) {
        guard let f = textField else { return }
        textField = nil
        let s = f.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        f.delegate = nil
        f.removeFromSuperview()
        if commit, !s.isEmpty {
            // 字画在输入框里字的位置上
            add(.text(s, NSPoint(x: textOrigin.x, y: textOrigin.y - 1), color, ShotTool.text.sizes[sizeIndex]))
        }
        window?.makeFirstResponder(self)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        if sel == #selector(NSResponder.insertNewline(_:)) { endText(commit: true); return true }
        if sel == #selector(NSResponder.cancelOperation(_:)) { endText(commit: false); return true }
        return false
    }

    /// 测试用：直接放一段字
    func addText(_ s: String, at p: NSPoint) { add(.text(s, p, color, ShotTool.text.sizes[sizeIndex])) }

    // MARK: 键盘

    override func keyDown(with event: NSEvent) {
        let cmd = event.modifierFlags.contains(.command)
        switch (event.keyCode, cmd, event.charactersIgnoringModifiers?.lowercased()) {
        case (53, _, _): Screenshot.shared.finish()                       // Esc
        case (36, _, _), (76, _, _): if phase == .selected { done() }    // 回车：完成
        case (_, true, "z"): undo()
        case (_, true, "c"): if phase == .selected { done() }
        case (_, true, "s"): if phase == .selected { save() }
        default: super.keyDown(with: event)
        }
    }

    // MARK: 工具条的动作

    func choose(_ t: ShotTool) {
        endText(commit: true)
        tool = tool == t ? nil : t
    }

    /// 完成：拷贝到剪贴板，关掉
    func done() {
        endText(commit: true)
        guard let img = composed() else { return }
        Screenshot.copy(img)
        DebugLog.write("截图：拷贝 \(img.width)×\(img.height)")
        Screenshot.shared.finish()
    }

    func save() {
        endText(commit: true)
        guard let img = composed() else { return }
        let anchor = screenRect(of: selection)
        Screenshot.shared.finish()
        do {
            let url = try Screenshot.save(img)
            DebugLog.write("截图：保存 \(img.width)×\(img.height)")
            BubblePanel.shared.show(title: String(localized: "已保存"), text: url.path,
                                    near: NSRect(x: anchor.minX, y: anchor.minY, width: 1, height: 1), seconds: 5)
        } catch {
            BubblePanel.shared.show(title: String(localized: "保存不了"), text: error.localizedDescription,
                                    near: NSRect(x: anchor.minX, y: anchor.minY, width: 1, height: 1), seconds: 6)
        }
    }

    func pin() {
        endText(commit: true)
        guard let img = composed() else { return }
        let r = screenRect(of: selection)
        Screenshot.shared.finish()
        Screenshot.shared.pin(img, scale: shot.scale, at: r)
        DebugLog.write("截图：钉住 \(img.width)×\(img.height)")
    }

    /// 选区在全局（Cocoa，左下角原点）坐标里
    func screenRect(of r: NSRect) -> NSRect {
        let f = shot.screen.frame
        return NSRect(x: f.minX + r.minX, y: f.maxY - r.maxY, width: r.width, height: r.height)
    }

    /// 提取文字：Vision 本机识别，结果放在选区旁边
    func extractText() {
        endText(commit: true)
        resultPanel.show(title: String(localized: "提取文字"), text: String(localized: "正在识别…"), canTranslate: false)
        layoutBars()
        task?.cancel()
        task = Task { @MainActor [weak self] in
            guard let self else { return }
            let text = await self.ocr()
            guard !Task.isCancelled else { return }
            if let text, !text.isEmpty {
                self.resultPanel.show(title: String(localized: "提取文字"), text: text, canTranslate: true)
            } else {
                self.resultPanel.show(title: String(localized: "提取文字"), text: String(localized: "没认出文字"), canTranslate: false)
            }
            self.layoutBars()
        }
    }

    private func ocr() async -> String? {
        if let recognized { return recognized }
        guard let img = plainCrop() else { return nil }
        let text = try? await Screenshot.recognizeText(img)
        recognized = text
        DebugLog.write("截图：识别 \(text?.count ?? 0) 字")
        return text
    }

    /// 翻译：先识别，再译成「选中外文时译成」那种语言（全部免费：不看体验期）
    func translate() {
        endText(commit: true)
        let native = TargetLanguage.find(Prefs.readLanguage) ?? TargetLanguage.all[0]
        let title = String(localized: "译成\(native.label)")
        resultPanel.show(title: title, text: String(localized: "正在识别…"), canTranslate: false)
        layoutBars()
        task?.cancel()
        task = Task { @MainActor [weak self] in
            guard let self else { return }
            guard let text = await self.ocr(), !text.isEmpty else {
                self.resultPanel.show(title: title, text: String(localized: "没认出文字"), canTranslate: false); return
            }
            guard !Task.isCancelled else { return }
            self.resultPanel.show(title: title, text: String(localized: "正在翻译…"), canTranslate: false, original: text)
            let lang = AppleTranslation.detect(text)
            do {
                let out = try await Translator().translate(text, to: native, from: lang, ignoresTrial: true,
                                                           progress: { [weak self] partial in
                    guard let self, !partial.isEmpty, !(self.task?.isCancelled ?? true) else { return }
                    self.resultPanel.show(title: title, text: partial + " …", canTranslate: false, original: text)
                })
                guard !Task.isCancelled else { return }
                self.resultPanel.show(title: title, text: out, canTranslate: false, original: text)
                DebugLog.write("截图：翻译 \(text.count) → \(out.count) 字")
            } catch {
                guard !Task.isCancelled else { return }
                self.resultPanel.show(title: String(localized: "翻译不了"), text: MacErrors.message(for: error), canTranslate: false, original: text)
            }
            self.layoutBars()
        }
    }

    // MARK: 工具条位置：选区下面靠右，放不下就放上面，再不行放在选区里面

    private func hideBars() { toolbar.isHidden = true; optionsBar.isHidden = true; resultPanel.isHidden = true }

    func layoutBars() {
        guard phase == .selected else { hideBars(); return }
        let tb = toolbar.barSize
        var y = selection.maxY + 8
        let below = y + tb.height + (tool != nil ? 44 : 0) <= bounds.height - 4
        if !below {
            y = selection.minY - 8 - tb.height
            if y < 4 { y = selection.maxY - tb.height - 8 }
        }
        let x = min(max(selection.maxX - tb.width, 4), bounds.width - tb.width - 4)
        toolbar.frame = NSRect(x: x, y: y, width: tb.width, height: tb.height)
        toolbar.isHidden = false
        if let tool {
            optionsBar.tool = tool
            let ob = optionsBar.barSize
            let oy = below ? toolbar.frame.maxY + 6 : toolbar.frame.minY - 6 - ob.height
            optionsBar.frame = NSRect(x: x, y: oy, width: ob.width, height: ob.height)
            optionsBar.isHidden = false
            optionsBar.needsDisplay = true
        } else { optionsBar.isHidden = true }
        if resultPanel.hasContent {
            let w: CGFloat = 340
            let h = min(max(selection.height, 180), 440, bounds.height - 16)
            var rx = selection.maxX + 10
            if rx + w > bounds.width - 4 { rx = selection.minX - 10 - w }
            if rx < 4 { rx = max(4, selection.maxX - w - 8) }
            let ry = min(max(selection.minY, 8), bounds.height - h - 8)
            resultPanel.frame = NSRect(x: rx, y: ry, width: w, height: h)
            resultPanel.isHidden = false
        }
        toolbar.needsDisplay = true
    }
}

private extension NSPoint {
    func clamped(to r: NSRect) -> NSPoint { NSPoint(x: min(max(x, r.minX), r.maxX), y: min(max(y, r.minY), r.maxY)) }
}

private extension NSBezierPath {
    func fill(with c: NSColor) { c.setFill(); fill() }
}

// MARK: - 工具条

final class ShotToolbar: NSView {
    weak var owner: ShotView?

    enum Item: Equatable {
        case tool(ShotTool), undo, ocr, translate, pin, save, cancel, done, gap
        var symbol: String {
            switch self {
            case .tool(let t): t.symbol
            case .undo: "arrow.uturn.backward"
            case .ocr: "text.viewfinder"
            case .translate: "translate"
            case .pin: "pin"
            case .save: "square.and.arrow.down"
            case .cancel: "xmark"
            case .done: "checkmark"
            case .gap: ""
            }
        }
        var tip: String {
            switch self {
            case .tool(let t): t.name
            case .undo: String(localized: "撤销 ⌘Z")
            case .ocr: String(localized: "提取文字")
            case .translate: String(localized: "翻译")
            case .pin: String(localized: "钉在屏幕上")
            case .save: String(localized: "保存 ⌘S")
            case .cancel: String(localized: "取消 Esc")
            case .done: String(localized: "完成：拷贝到剪贴板 ↩")
            case .gap: ""
            }
        }
    }

    static let items: [Item] = ShotTool.allCases.map(Item.tool) + [.gap, .undo, .gap, .ocr, .translate, .gap, .pin, .save, .cancel, .done]
    private let button: CGFloat = 32, gapW: CGFloat = 9, pad: CGFloat = 5
    private var hover: Int?

    var barSize: NSSize {
        let w = Self.items.reduce(pad * 2) { $0 + ($1 == .gap ? gapW : button) }
        return NSSize(width: w, height: button + pad * 2)
    }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func rects() -> [(Item, NSRect)] {
        var x = pad
        return Self.items.map { it in
            let w = it == .gap ? gapW : button
            defer { x += w }
            return (it, NSRect(x: x, y: pad, width: w, height: button))
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor(white: 0.98, alpha: 0.97).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill()
        NSColor(white: 0, alpha: 0.12).setStroke()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 8, yRadius: 8).stroke()
        removeAllToolTips()
        for (i, (it, r)) in rects().enumerated() {
            if it == .gap {
                NSColor(white: 0, alpha: 0.15).setFill()
                NSRect(x: r.midX - 0.5, y: r.minY + 7, width: 1, height: r.height - 14).fill()
                continue
            }
            addToolTip(r, owner: it.tip as NSString, userData: nil)
            let selected: Bool = { if case .tool(let t) = it { return owner?.tool == t }; return false }()
            if selected || hover == i {
                (selected ? NSColor.systemGreen.withAlphaComponent(0.2) : NSColor(white: 0, alpha: 0.06)).setFill()
                NSBezierPath(roundedRect: r.insetBy(dx: 1, dy: 1), xRadius: 6, yRadius: 6).fill()
            }
            var tint = NSColor(white: 0.16, alpha: 1)
            if selected || it == .done { tint = .systemGreen }
            if it == .cancel { tint = .systemRed }
            if it == .undo, owner?.hasMarks == false { tint = NSColor(white: 0.16, alpha: 0.3) }
            let cfg = NSImage.SymbolConfiguration(pointSize: 15, weight: it == .done ? .bold : .regular)
                .applying(.init(paletteColors: [tint]))
            if it.symbol.isEmpty {
                let a = NSAttributedString(string: "A", attributes: [.font: NSFont.systemFont(ofSize: 17, weight: .semibold), .foregroundColor: tint])
                let s = a.size()
                a.draw(at: NSPoint(x: r.midX - s.width / 2, y: r.midY - s.height / 2))
            } else if let img = NSImage(systemSymbolName: it.symbol, accessibilityDescription: it.tip)?.withSymbolConfiguration(cfg) {
                let s = img.size
                img.draw(in: NSRect(x: r.midX - s.width / 2, y: r.midY - s.height / 2, width: s.width, height: s.height),
                         from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            }
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for t in trackingAreas { removeTrackingArea(t) }
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways], owner: self))
    }
    override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let h = rects().firstIndex { $0.0 != .gap && $0.1.contains(p) }
        if h != hover { hover = h; needsDisplay = true }
        NSCursor.arrow.set()
    }
    override func mouseExited(with event: NSEvent) { hover = nil; needsDisplay = true }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        guard let it = rects().first(where: { $0.0 != .gap && $0.1.contains(p) })?.0 else { return }
        perform(it)
    }

    func perform(_ it: Item) {
        guard let o = owner else { return }
        switch it {
        case .tool(let t): o.choose(t)
        case .undo: o.undo()
        case .ocr: o.extractText()
        case .translate: o.translate()
        case .pin: o.pin()
        case .save: o.save()
        case .cancel: Screenshot.shared.finish()
        case .done: o.done()
        case .gap: break
        }
        needsDisplay = true
    }
}

// MARK: - 粗细、颜色

final class ShotOptionsBar: NSView {
    weak var owner: ShotView?
    var tool: ShotTool = .rect
    static let colors: [NSColor] = [.systemRed, .systemYellow, .systemGreen, .systemBlue, .white, .black]
    private let cell: CGFloat = 26, pad: CGFloat = 6

    var barSize: NSSize {
        let n = 3 + (tool == .mosaic ? 0 : Self.colors.count)
        return NSSize(width: pad * 2 + CGFloat(n) * cell + (tool == .mosaic ? 0 : 9), height: cell + pad * 2)
    }
    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func rects() -> [(kind: Int, index: Int, rect: NSRect)] {
        var out: [(Int, Int, NSRect)] = []
        var x = pad
        for i in 0..<3 { out.append((0, i, NSRect(x: x, y: pad, width: cell, height: cell))); x += cell }
        if tool != .mosaic {
            x += 9
            for i in Self.colors.indices { out.append((1, i, NSRect(x: x, y: pad, width: cell, height: cell))); x += cell }
        }
        return out
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor(white: 0.98, alpha: 0.97).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill()
        NSColor(white: 0, alpha: 0.12).setStroke()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 8, yRadius: 8).stroke()
        guard let o = owner else { return }
        for (kind, i, r) in rects() {
            if kind == 0 {
                let d: CGFloat = [6, 10, 15][i]
                let sel = o.sizeIndex == i
                (sel ? NSColor.systemGreen : NSColor(white: 0.45, alpha: 1)).setFill()
                NSBezierPath(ovalIn: NSRect(x: r.midX - d / 2, y: r.midY - d / 2, width: d, height: d)).fill()
            } else {
                let c = Self.colors[i]
                let sw = r.insetBy(dx: 5, dy: 5)
                c.setFill(); NSBezierPath(roundedRect: sw, xRadius: 3, yRadius: 3).fill()
                NSColor(white: 0, alpha: 0.25).setStroke(); NSBezierPath(roundedRect: sw, xRadius: 3, yRadius: 3).stroke()
                if o.color == c {
                    NSColor.systemGreen.setStroke()
                    let b = NSBezierPath(roundedRect: r.insetBy(dx: 2, dy: 2), xRadius: 4, yRadius: 4); b.lineWidth = 2; b.stroke()
                }
            }
        }
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        guard let o = owner, let hit = rects().first(where: { $0.rect.contains(p) }) else { return }
        if hit.kind == 0 { o.sizeIndex = hit.index } else { o.color = Self.colors[hit.index] }
    }
}

// MARK: - 识别、翻译的结果（在选区旁边）

final class ShotResultPanel: NSView {
    private let title = NSTextField(labelWithString: "")
    private let scroll = NSScrollView()
    private let textView = NSTextView()
    private let copyButton = NSButton(title: String(localized: "拷贝"), target: nil, action: nil)
    private let translateButton = NSButton(title: String(localized: "翻译"), target: nil, action: nil)
    private let originalButton = NSButton(title: String(localized: "原文"), target: nil, action: nil)
    private let closeButton = NSButton()
    private(set) var hasContent = false
    private var shown = ""
    private var original: String?
    private var showingOriginal = false
    private var translated = ""

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.backgroundColor = NSColor(white: 0.99, alpha: 0.97).cgColor
        layer?.borderWidth = 1
        layer?.borderColor = NSColor(white: 0, alpha: 0.12).cgColor
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        title.textColor = .black
        textView.isEditable = false
        textView.isSelectable = true
        textView.drawsBackground = false
        textView.font = .systemFont(ofSize: 14)
        textView.textColor = .black
        textView.textContainerInset = NSSize(width: 2, height: 4)
        textView.isVerticallyResizable = true
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        scroll.documentView = textView
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        for b in [copyButton, translateButton, originalButton] { b.bezelStyle = .rounded; b.controlSize = .small; b.target = self }
        copyButton.action = #selector(copyText)
        translateButton.action = #selector(translateText)
        originalButton.action = #selector(toggleOriginal)
        closeButton.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: String(localized: "关闭"))
        closeButton.isBordered = false
        closeButton.contentTintColor = .secondaryLabelColor
        closeButton.target = self
        closeButton.action = #selector(closePanel)
        for v in [title, scroll, copyButton, translateButton, originalButton, closeButton] as [NSView] { addSubview(v) }
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }

    var text: String { textView.string }

    func show(title t: String, text s: String, canTranslate: Bool, original o: String? = nil) {
        hasContent = true
        title.stringValue = t
        translated = s
        original = o
        showingOriginal = false
        textView.string = s
        translateButton.isHidden = !canTranslate
        originalButton.isHidden = o == nil
        originalButton.title = String(localized: "原文")
        copyButton.title = String(localized: "拷贝")
        needsLayout = true
        isHidden = false
    }

    override func layout() {
        super.layout()
        let w = bounds.width
        title.frame = NSRect(x: 12, y: 10, width: w - 44, height: 18)
        closeButton.frame = NSRect(x: w - 28, y: 8, width: 20, height: 20)
        scroll.frame = NSRect(x: 8, y: 34, width: w - 16, height: bounds.height - 34 - 40)
        textView.frame.size.width = scroll.contentSize.width
        var x = w - 10
        for b in [copyButton, translateButton, originalButton] where !b.isHidden {
            b.sizeToFit()
            x -= b.frame.width
            b.frame.origin = NSPoint(x: x, y: bounds.height - 32)
            x -= 6
        }
    }

    @objc func copyText() {
        let s = textView.selectedRange().length > 0 ? (textView.string as NSString).substring(with: textView.selectedRange()) : textView.string
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
        copyButton.title = String(localized: "已拷贝")
        needsLayout = true
    }
    @objc func translateText() { (superview as? ShotView)?.translate() }
    @objc func toggleOriginal() {
        guard let original else { return }
        showingOriginal.toggle()
        textView.string = showingOriginal ? original : translated
        originalButton.title = showingOriginal ? String(localized: "译文") : String(localized: "原文")
        needsLayout = true
    }
    @objc func closePanel() { hasContent = false; isHidden = true }
}
