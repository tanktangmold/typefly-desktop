import AppKit

/// 浮在光标旁边、不抢焦点的小窗
class FloatingPanel: NSPanel {
    let effect = NSVisualEffectView()

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 100, height: 40),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.cursorWindow)) - 1)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        effect.material = .popover
        effect.state = .active
        effect.blendingMode = .behindWindow
        effect.wantsLayer = true
        effect.layer?.cornerRadius = 10
        effect.layer?.masksToBounds = true
        contentView = effect
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// 放在光标下面；下面放不下就放上面
    func place(size: NSSize, below caret: NSRect) {
        let caret = caret.isEmpty && caret.origin == .zero ? NSRect(origin: NSEvent.mouseLocation, size: .zero) : caret
        let screen = NSScreen.screens.first { $0.frame.contains(caret.origin) } ?? NSScreen.main
        let vf = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        var origin = NSPoint(x: caret.minX, y: caret.minY - 6 - size.height)
        if origin.y < vf.minY { origin.y = caret.maxY + 6 }
        // 上下左右都不出这块屏幕（多块屏：放在光标所在的那块上）
        origin.y = min(max(origin.y, vf.minY + 4), vf.maxY - size.height - 4)
        origin.x = min(max(origin.x, vf.minX + 4), vf.maxX - size.width - 4)
        setFrame(NSRect(origin: origin, size: size), display: true)
        orderFrontRegardless()
    }
}

/// 候选条：上一行拼音（和翻译状态），下一行候选
final class CandidatePanel: FloatingPanel {
    static let shared = CandidatePanel()

    struct Model {
        var pinyin = ""
        var chip: String?          // 「译成英文」
        var items: [String] = []
        var highlight = 0
        var itemOffset = 0         // 第一项在整张候选列表里的序号（点候选用）
        /// 候选不止一页时：第几页 / 共几页，候选后面画可以点的「‹ 2/7 ›」（不会按翻页键也能看到后面的词）
        var page = 0
        var pages = 1
        var message: String?       // 翻译中、出错
        var isError = false
        /// 可以点的按钮：「译成日文 ⌃2」「润色」…（不会快捷键也能用）
        var actions: [Action] = []
        /// 按钮那排最左边的「中 日 英」：点一下换输入语言（和 iPhone 键盘左下角一样，只有一个键盘）
        var languages: [Language] = []
        /// 「abc nihao」：点一下打的字母原样上屏
        var rawChip: String?
        /// 语言按钮展开了：「中 日 英」都画出来，点哪个换哪个
        var languagesOpen = false
        /// 点「译成英文」标签做什么（翻译状态里是换下一种语言）、鼠标停上去的说明
        /// 日文分段转换：一段段的字（第一行，可以点；现在这段是实心的），后面「◀ ▶」把这段缩短、加长
        var segments: [String] = []
        var segmentFocus = 0
    }

    struct Language {
        let id: String
        let title: String
        var selected = false
    }

    struct Action {
        let id: String
        let title: String
        let shortcut: String
        var primary = false
        /// 候选条上显示的短字（「译」「润」）；完整的 title 和快捷键在鼠标停上去时显示
        var short: String? = nil
    }

    /// 点了按钮（id）或候选（"item:<序号>"）
    var onAction: ((String) -> Void)?

    private let view = CandidateView()

    override init() {
        super.init()
        effect.addSubview(view)
    }

    func show(_ model: Model, at caret: NSRect) {
        view.model = model
        let size = view.fittingSize()
        view.frame = NSRect(origin: .zero, size: size)
        view.needsDisplay = true
        place(size: size, below: caret)
    }

    func hide() { orderOut(nil); TipPanel.shared.orderOut(nil) }
}

/// 候选条：一行，和系统输入法差不多高（用户 2026-12-12「翻译和润色的界面…小一点…有时候会挡住」）。
/// 从左到右：译成… 标签、候选、「abc 字母原样」、翻页、语言「中」、小按钮「译」「润」。快捷键只在鼠标停在按钮上时显示。
/// 日文分段转换时上面多一行可以点的一段段；译文预览、出错在下面一行。大小、显示哪些按钮在设置 › 候选条里改
final class CandidateView: NSView {
    var model = CandidatePanel.Model()

    private struct Metrics { let word: CGFloat; let number: CGFloat; let button: CGFloat; let row: CGFloat; let pad: CGFloat; let gap: CGFloat }
    private var m: Metrics {
        [Metrics(word: 14, number: 10, button: 12, row: 24, pad: 6, gap: 10),
         Metrics(word: 17, number: 11, button: 13, row: 28, pad: 8, gap: 12),
         Metrics(word: 20, number: 12, button: 14, row: 32, pad: 10, gap: 14)][Prefs.barSize]
    }

    /// 一行里的一个东西：位置、点了发什么、鼠标停上去显示什么
    private struct Element {
        enum Kind { case chip(String), item(Int, String), raw(String), pagerLeft, pagerLabel(String), pagerRight, language(String), languageOption(String, Bool), action(CandidatePanel.Action), segment(Int, String), segShorter, segLonger }
        let kind: Kind
        var rect: NSRect
        var id: String?
        var tip: String?
    }
    private var elements: [Element] = []
    private var bodyRect = NSRect.zero         // 译文预览、出错

    // MARK: 文字

    private func itemString(_ i: Int, _ word: String) -> NSAttributedString {
        let selected = i == model.highlight
        let s = NSMutableAttributedString(string: "\(i + 1)", attributes: [
            .font: NSFont.systemFont(ofSize: m.number), .foregroundColor: selected ? NSColor.white.withAlphaComponent(0.8) : NSColor.secondaryLabelColor,
        ])
        s.append(NSAttributedString(string: " " + word, attributes: [
            .font: NSFont.systemFont(ofSize: m.word), .foregroundColor: selected ? NSColor.white : NSColor.labelColor,
        ]))
        return s
    }
    private func small(_ text: String, color: NSColor = .labelColor, weight: NSFont.Weight = .medium) -> NSAttributedString {
        NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: m.button, weight: weight), .foregroundColor: color])
    }
    private var messageString: NSAttributedString? {
        guard let msg = model.message else { return nil }
        let p = NSMutableParagraphStyle()
        p.lineBreakMode = .byWordWrapping
        return NSAttributedString(string: msg, attributes: [
            .font: NSFont.systemFont(ofSize: m.button + 1), .paragraphStyle: p,
            .foregroundColor: model.isError ? NSColor.systemRed : NSColor.labelColor,
        ])
    }
    private static let messageWidth: CGFloat = 360

    // MARK: 排版

    /// 排好每个东西的位置，返回整个条的大小（fittingSize 和 draw 用同一份）
    @discardableResult
    private func arrange() -> NSSize {
        elements = []
        let pad = m.pad, row = m.row
        var y = pad
        var width: CGFloat = 0

        // 日文分段：一段一块，后面「◀ ▶」
        if !model.segments.isEmpty {
            var x = pad
            for (i, seg) in model.segments.enumerated() {
                let w = NSAttributedString(string: seg, attributes: [.font: NSFont.systemFont(ofSize: m.word - 1)]).size().width + 12
                elements.append(Element(kind: .segment(i, seg), rect: NSRect(x: x, y: y, width: w, height: row - 4), id: "seg:\(i)"))
                x += w + 3
            }
            x += 4
            elements.append(Element(kind: .segShorter, rect: NSRect(x: x, y: y, width: row - 4, height: row - 4), id: "seg:shorter",
                                    tip: String(localized: "这段短一个假名  ⇧←")))
            x += row
            elements.append(Element(kind: .segLonger, rect: NSRect(x: x, y: y, width: row - 4, height: row - 4), id: "seg:longer",
                                    tip: String(localized: "这段长一个假名  ⇧→")))
            width = max(width, x + row - 4 - pad)
            y += row
        }

        // 一行：标签、候选、字母原样、翻页、语言、按钮
        var x = pad
        func add(_ kind: Element.Kind, _ w: CGFloat, id: String? = nil, tip: String? = nil, gap: CGFloat? = nil) {
            elements.append(Element(kind: kind, rect: NSRect(x: x, y: y, width: w, height: row), id: id, tip: tip))
            x += w + (gap ?? m.gap)
        }
        if let chip = model.chip {
            add(.chip(chip), small(chip, weight: .semibold).size().width + 12, gap: 8)
        }
        for (i, word) in model.items.enumerated() {
            add(.item(i, word), itemString(i, word).size().width + 10, id: "item:\(model.itemOffset + i)", gap: m.gap - 6)
        }
        if let raw = model.rawChip {
            let t = "abc " + raw
            add(.raw(t), small(t, color: .secondaryLabelColor, weight: .regular).size().width + 12, id: "raw",
                tip: String(localized: "字母原样上屏  回车"), gap: 6)
        }
        if model.pages > 1 {
            let label = "\(model.page + 1)/\(model.pages)"
            add(.pagerLeft, 18, id: model.page > 0 ? "page:-1" : nil, tip: String(localized: "上一页  -"), gap: 1)
            add(.pagerLabel(label), small(label, color: .secondaryLabelColor, weight: .regular).size().width, gap: 1)
            add(.pagerRight, 18, id: model.page < model.pages - 1 ? "page:1" : nil, tip: String(localized: "下一页  ="), gap: 6)
        }
        if model.languagesOpen, model.languages.count > 1 {
            if x > pad { x += 4 }
            for l in model.languages {
                add(.languageOption(l.title, l.selected), max(row - 2, small(l.title, weight: .semibold).size().width + 12), id: l.id, gap: 2)
            }
            x += 2
        } else if let lang = model.languages.first(where: \.selected), model.languages.count > 1 {
            if x > pad { x += 4 }
            add(.language(lang.title), max(row - 2, small(lang.title, weight: .semibold).size().width + 12), id: "langnext",
                tip: String(localized: "换输入语言  单按 Shift 轮流换"), gap: 4)
        }
        for a in model.actions {
            let title = a.short ?? a.title
            add(.action(a), max(row - 2, small(title, weight: .semibold).size().width + 12), id: a.id,
                tip: a.shortcut.isEmpty ? a.title : "\(a.title)  \(a.shortcut)", gap: 4)
        }
        let rowWidth = elements.filter { if case .segment = $0.kind { return false }; if case .segShorter = $0.kind { return false }; if case .segLonger = $0.kind { return false }; return true }
            .map(\.rect.maxX).max() ?? pad
        width = max(width, rowWidth - pad)
        if rowWidth > pad { y += row }

        if let msg = messageString {
            let r = msg.boundingRect(with: NSSize(width: Self.messageWidth, height: 400), options: [.usesLineFragmentOrigin])
            bodyRect = NSRect(x: pad + 2, y: y + 2, width: min(Self.messageWidth, ceil(r.width)), height: ceil(r.height))
            width = max(width, bodyRect.width + 4)
            y = bodyRect.maxY + 4
        } else { bodyRect = .zero }
        return NSSize(width: ceil(width) + pad * 2, height: ceil(y) + pad - 2)
    }

    func fittingSize() -> NSSize { arrange() }

    override var isFlipped: Bool { true }

    // MARK: 画

    private func capsule(_ r: NSRect, _ color: NSColor, radius: CGFloat = 6) {
        color.setFill()
        NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius).fill()
    }
    private func center(_ s: NSAttributedString, in r: NSRect) {
        let size = s.size()
        s.draw(at: NSPoint(x: r.midX - size.width / 2, y: r.midY - size.height / 2))
    }

    override func draw(_ dirtyRect: NSRect) {
        arrange()
        let faint = NSColor.labelColor.withAlphaComponent(0.08)
        for e in elements {
            let r = e.rect
            switch e.kind {
            case .chip(let t):
                let box = r.insetBy(dx: 0, dy: 3)
                capsule(box, .systemPurple)
                center(small(t, color: .white, weight: .semibold), in: box)
            case .item(let i, let word):
                if i == model.highlight { capsule(r.insetBy(dx: 0, dy: 1), .controlAccentColor) }
                let s = itemString(i, word)
                s.draw(at: NSPoint(x: r.minX + 5, y: r.midY - s.size().height / 2))
            case .raw(let t):
                let box = r.insetBy(dx: 0, dy: 3)
                capsule(box, faint)
                center(small(t, color: .secondaryLabelColor, weight: .regular), in: box)
            case .pagerLeft, .pagerRight:
                let left: Bool = { if case .pagerLeft = e.kind { return true }; return false }()
                let enabled = e.id != nil
                if enabled { capsule(r.insetBy(dx: 0, dy: 3), faint, radius: 4) }
                center(NSAttributedString(string: left ? "‹" : "›", attributes: [
                    .font: NSFont.systemFont(ofSize: m.button + 2, weight: .semibold),
                    .foregroundColor: enabled ? NSColor.labelColor : NSColor.tertiaryLabelColor,
                ]), in: r)
            case .pagerLabel(let t):
                center(small(t, color: .secondaryLabelColor, weight: .regular), in: r)
            case .language(let t):
                let box = r.insetBy(dx: 0, dy: 3)
                capsule(box, faint)
                center(small(t, weight: .semibold), in: box)
            case .languageOption(let t, let selected):
                let box = r.insetBy(dx: 0, dy: 3)
                capsule(box, selected ? NSColor.controlAccentColor : faint)
                center(small(t, color: selected ? .white : .labelColor, weight: .semibold), in: box)
            case .action(let a):
                let box = r.insetBy(dx: 0, dy: 3)
                capsule(box, a.primary ? .systemPurple : faint)
                center(small(a.short ?? a.title, color: a.primary ? .white : .labelColor, weight: .semibold), in: box)
            case .segment(let i, let t):
                let focus = i == model.segmentFocus
                capsule(r, focus ? .controlAccentColor : faint, radius: 5)
                center(NSAttributedString(string: t, attributes: [
                    .font: NSFont.systemFont(ofSize: m.word - 1, weight: focus ? .semibold : .regular),
                    .foregroundColor: focus ? NSColor.white : NSColor.labelColor,
                ]), in: r)
            case .segShorter, .segLonger:
                capsule(r, faint, radius: 5)
                let left: Bool = { if case .segShorter = e.kind { return true }; return false }()
                center(small(left ? "◀" : "▶", weight: .regular), in: r)
            }
        }
        if let msg = messageString, bodyRect != .zero {
            msg.draw(with: bodyRect, options: [.usesLineFragmentOrigin])
        }
    }

    // MARK: 点、鼠标停留

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        TipPanel.shared.orderOut(nil)
        if let id = elements.first(where: { $0.rect.contains(p) && $0.id != nil })?.id {
            (window as? CandidatePanel)?.onAction?(id)
        }
    }

    private var tracking: NSTrackingArea?
    private var tipTimer: Timer?
    private var tipFor: String?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let t = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(t)
        tracking = t
    }

    /// 鼠标停在按钮上 0.5 秒：上面出一行说明和快捷键（不常驻，不挡字）
    override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        guard let e = elements.first(where: { $0.rect.contains(p) && $0.tip != nil }), let tip = e.tip else {
            tipTimer?.invalidate(); tipFor = nil; TipPanel.shared.orderOut(nil); return
        }
        guard tip != tipFor else { return }
        tipFor = tip
        tipTimer?.invalidate()
        TipPanel.shared.orderOut(nil)
        let screenRect = window?.convertToScreen(convert(e.rect, to: nil)) ?? .zero
        tipTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: false) { _ in
            TipPanel.shared.show(tip, above: screenRect)
        }
    }

    override func mouseExited(with event: NSEvent) {
        tipTimer?.invalidate(); tipFor = nil
        TipPanel.shared.orderOut(nil)
    }
}

/// 按钮的说明（鼠标停在候选条按钮上时）
final class TipPanel: FloatingPanel {
    static let shared = TipPanel()
    private let label = NSTextField(labelWithString: "")

    override init() {
        super.init()
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.cursorWindow)))
        label.font = .systemFont(ofSize: 11)
        label.textColor = .labelColor
        effect.layer?.cornerRadius = 6
        effect.addSubview(label)
    }

    func show(_ text: String, above r: NSRect) {
        label.stringValue = text
        let size = label.sizeThatFits(NSSize(width: 400, height: 40))
        label.frame = NSRect(x: 8, y: 4, width: size.width, height: size.height)
        let w = size.width + 16, h = size.height + 8
        let screen = NSScreen.screens.first { $0.frame.contains(r.origin) } ?? NSScreen.main
        let vf = screen?.visibleFrame ?? .zero
        var origin = NSPoint(x: r.midX - w / 2, y: r.maxY + 4)
        if origin.y + h > vf.maxY { origin.y = r.minY - 4 - h }
        origin.x = min(max(origin.x, vf.minX + 4), vf.maxX - w - 4)
        setFrame(NSRect(origin: origin, size: NSSize(width: w, height: h)), display: true)
        orderFrontRegardless()
    }
}

/// 拷贝外文后在光标旁显示中文意思；中英切换时显示「中 / 英」
final class BubblePanel: FloatingPanel {
    static let shared = BubblePanel()
    /// 换输入语言时光标旁的一小下（不顶掉 shared 里的译文、母语意思）
    static let hint = BubblePanel()

    /// 弹框里的字：能选中一段（点进去时弹框才接键盘，⌘C 复制选中的、Esc 关），不能改
    private final class BodyView: NSTextView {
        override var needsPanelToBecomeKey: Bool { true }
        override var acceptsFirstResponder: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        // Esc：NSTextView 默认是「自动补全」（会弹出补全列表），这里改成关掉弹框
        override func keyDown(with event: NSEvent) {
            if event.keyCode == 53 { window?.orderOut(nil); return }
            super.keyDown(with: event)
        }
        override func complete(_ sender: Any?) { window?.orderOut(nil) }
        override func cancelOperation(_ sender: Any?) { window?.orderOut(nil) }
        // 输入法进程没有菜单栏：⌘C ⌘A 自己接
        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            guard event.modifierFlags.intersection([.command, .control, .option]) == .command else { return super.performKeyEquivalent(with: event) }
            switch event.charactersIgnoringModifiers {
            case "c": copy(nil); return true
            case "a": selectAll(nil); return true
            default: return super.performKeyEquivalent(with: event)
            }
        }
    }

    /// 自测用：字能选中、不能改；字多时在框里滚动
    var bodyIsSelectable: Bool { body.isSelectable && !body.isEditable }
    var bodyScrolls: Bool { body.frame.height > scroll.frame.height + 1 && scroll.hasVerticalScroller }
    /// 自测用：标题底和正文顶之间的空（点）、标题的字和正文的字左边差多少
    var titleBodyGap: CGFloat { titleLabel.frame.minY - scroll.frame.maxY }
    var titleBodyLeftOffset: CGFloat { (titleLabel.frame.minX + 2) - scroll.frame.minX }

    private let titleLabel = NSTextField(labelWithString: "")
    private let scroll = NSScrollView()
    private let body = BodyView()
    private let closeButton = NSButton()
    private let copyButton = NSButton(title: String(localized: "复制"), target: nil, action: nil)
    private var copyText: String?
    private var hideTimer: Timer?
    private var seconds: TimeInterval = 0
    private var hovering = false
    private var monitors: [Any] = []
    /// 字太多时最多这么高，再多就在框里滚动
    private static let maxBodyHeight: CGFloat = 320
    private static let maxWidth: CGFloat = 380

    override init() {
        super.init()
        becomesKeyOnlyIfNeeded = true
        titleLabel.font = .systemFont(ofSize: 11, weight: .semibold)
        titleLabel.textColor = .systemPurple
        body.isEditable = false
        body.isSelectable = true
        body.drawsBackground = false
        body.textContainerInset = .zero
        body.textContainer?.lineFragmentPadding = 0
        body.textColor = .labelColor
        body.isVerticallyResizable = true
        body.isHorizontallyResizable = false
        scroll.documentView = body
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        // 右上角的 ✕（用户 2026-12-11：弹出来要能关掉）
        closeButton.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: String(localized: "关闭"))
        closeButton.isBordered = false
        closeButton.imageScaling = .scaleProportionallyUpOrDown
        closeButton.contentTintColor = .tertiaryLabelColor
        closeButton.target = self
        closeButton.action = #selector(closeClicked)
        effect.addSubview(titleLabel)
        effect.addSubview(scroll)
        effect.addSubview(closeButton)
        // 译文：「复制」把整段放进剪贴板
        copyButton.bezelStyle = .inline
        copyButton.controlSize = .small
        copyButton.target = self
        copyButton.action = #selector(copyClicked)
        copyButton.isHidden = true
        effect.addSubview(copyButton)
        effect.addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    /// 弹框只有用户点进字里选一段时才接键盘（不抢原来窗口的焦点）
    override var canBecomeKey: Bool { true }


    /// 现在显示的是哪一种（"meaning" = 翻译后的母语意思：一打字就收起；"selection:ja" = 选中的字按 ⌃n 译成日文：再按一次关）
    private(set) var tag: String?

    /// title 为空：只显示一行短字（中 / 英），不带 ✕。
    /// 同一个框接着 show（边收边显示）时位置不跳：anchor 一样就只改大小
    func show(title t: String, text: String, near caret: NSRect, seconds: TimeInterval, copy: String? = nil, tag: String? = nil) {
        self.tag = tag
        lastAnchor = caret
        copyText = copy
        copyButton.isHidden = copy == nil
        titleLabel.stringValue = t
        titleLabel.isHidden = t.isEmpty
        closeButton.isHidden = t.isEmpty
        let pad: CGFloat = 12
        let font: NSFont = t.isEmpty ? .systemFont(ofSize: 15, weight: .semibold) : .systemFont(ofSize: 14)
        body.font = font
        body.string = text
        body.textColor = .labelColor
        let copySize = copy == nil ? .zero : copyButton.fittingSize
        let closeRoom: CGFloat = (t.isEmpty ? 0 : 22) + (copy == nil ? 0 : copySize.width + 6)
        let measured = (text as NSString).boundingRect(with: NSSize(width: Self.maxWidth, height: 100_000),
                                                       options: [.usesLineFragmentOrigin, .usesFontLeading],
                                                       attributes: [.font: font])
        let textW = min(Self.maxWidth, ceil(measured.width) + 2)
        let textH = ceil(measured.height) + 2
        let visibleH = min(textH, Self.maxBodyHeight)
        let titleSize = t.isEmpty ? .zero : titleLabel.sizeThatFits(NSSize(width: Self.maxWidth, height: 40))
        let w = max(textW, titleSize.width + closeRoom) + pad * 2
        // 有标题：标题和正文之间空 6，上下各留 pad（用户 12-14：标题和第一行挤在一起）；只有一行短字：紧一点
        let gap: CGFloat = 6
        let h = t.isEmpty ? visibleH + pad * 2 - 4 : pad + visibleH + gap + titleSize.height + pad - 2
        let bodyY = t.isEmpty ? pad - 2 : pad
        let titleY = bodyY + visibleH + gap
        // 标签自己左边有 2 点空：往左挪 2，和正文的字对齐
        titleLabel.frame = NSRect(x: pad - 2, y: titleY, width: w - pad * 2 - closeRoom + 2, height: titleSize.height)
        scroll.frame = NSRect(x: pad, y: bodyY, width: w - pad * 2, height: visibleH)
        body.frame = NSRect(x: 0, y: 0, width: w - pad * 2, height: textH)
        body.textContainer?.containerSize = NSSize(width: w - pad * 2, height: .greatestFiniteMagnitude)
        // 边收边显示（末尾是「 …」）时看最新的那几行，收完回到开头
        if text.hasSuffix(" …") { body.scrollToEndOfDocument(nil) } else { body.scroll(.zero) }
        // ✕ 和「复制」跟标题在同一条中线上
        let titleMid = titleY + titleSize.height / 2
        closeButton.frame = NSRect(x: w - 8 - 18, y: titleMid - 9, width: 18, height: 18)
        copyButton.frame = NSRect(x: w - 8 - 18 - 6 - copySize.width, y: titleMid - copySize.height / 2, width: copySize.width, height: copySize.height)
        let size = NSSize(width: ceil(w), height: ceil(h))
        // 用户拖过：放在他放的地方（同一块屏、没出界）；不然放在光标 / 选区下面
        if !t.isEmpty, let top = Self.savedTopLeft(for: size) {
            setFrame(NSRect(x: top.x, y: top.y - size.height, width: size.width, height: size.height), display: true)
            orderFrontRegardless()
        } else {
            place(size: size, below: caret)
        }
        self.seconds = seconds
        if !t.isEmpty { watchOutside() }
        restartTimer()
    }

    private func restartTimer() {
        hideTimer?.invalidate()
        hideTimer = nil
        guard !hovering, !isKeyWindow else { return }       // 鼠标在框上、在里面选字：不自动关
        hideTimer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in self?.orderOut(nil) }
    }

    /// 点别处、按 Esc 也关
    private func watchOutside() {
        guard monitors.isEmpty else { return }
        if let m = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] _ in
            guard let self, !self.frame.contains(NSEvent.mouseLocation) else { return }
            self.orderOut(nil)
        }) { monitors.append(m) }
        if let m = NSEvent.addGlobalMonitorForEvents(matching: [.keyDown], handler: { [weak self] e in
            if e.keyCode == 53 { self?.orderOut(nil) }
        }) { monitors.append(m) }
    }

    /// 鼠标在框上（用户点进来选字、拖动）
    var mouseIsInside: Bool { isVisible && frame.contains(NSEvent.mouseLocation) }

    /// 带标题的框（译文、母语意思）开着：Esc 关。全局按键监听里调（不管键送到哪个窗口都认得到）
    var closesOnEsc: Bool { isVisible && !titleLabel.isHidden }

    /// 只关 tag 这一种（别的气泡，比如拷贝外文看意思，留着）
    func hide(tag t: String) {
        guard tag == t, isVisible else { return }
        orderOut(nil)
    }

    override func orderOut(_ sender: Any?) {
        super.orderOut(sender)
        tag = nil
        hideTimer?.invalidate()
        hideTimer = nil
        hovering = false
        monitors.forEach { NSEvent.removeMonitor($0) }
        monitors = []
    }

    /// 点进字里以后键盘在弹框上：Esc 关，⌘C 复制选中的（NSTextView 自己处理），⌘A 全选
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { orderOut(nil) } else { super.keyDown(with: event) }
    }

    override func cancelOperation(_ sender: Any?) { orderOut(nil) }

    @objc private func closeClicked() { orderOut(nil) }

    @objc private func copyClicked() {
        guard let copyText else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(copyText, forType: .string)
        ClipboardWatcher.shared.ignoreCurrentChange()     // 自己放进去的，不当成要看意思的外文
        copyButton.title = String(localized: "已复制")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            self?.copyButton.title = String(localized: "复制")
            self?.orderOut(nil)
        }
    }

    override func mouseEntered(with event: NSEvent) { hovering = true; hideTimer?.invalidate(); hideTimer = nil }
    override func mouseExited(with event: NSEvent) { hovering = false; seconds = min(max(seconds, 6), 12); restartTimer() }
    /// 按住标题、空白处拖动（不抢输入框的焦点；正文里的字照样能选）。拖完记住位置，之后的框都出在这里；
    /// 双击标题、空白处：回到默认（光标 / 选区下面）
    override func mouseDown(with event: NSEvent) {
        guard !titleLabel.isHidden else { orderOut(nil); return }
        if event.clickCount >= 2 {
            Self.forgetPosition()
            if let anchor = lastAnchor { setFrameOrigin(.zero); place(size: frame.size, below: anchor) }
            return
        }
        // 自己跟着鼠标挪（系统的 performDrag 是异步的，拖完不知道停在哪）
        let start = NSEvent.mouseLocation
        let origin = frame.origin
        var moved = false
        while let e = nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            let now = NSEvent.mouseLocation
            if e.type == .leftMouseUp { break }
            moved = moved || hypot(now.x - start.x, now.y - start.y) > 2
            if moved { setFrameOrigin(NSPoint(x: origin.x + now.x - start.x, y: origin.y + now.y - start.y)) }
        }
        guard moved else { return }
        keepOnScreen()
        Self.savePosition(frame)
        hovering = frame.contains(NSEvent.mouseLocation)
        if !hovering { restartTimer() }
    }

    /// 拖到屏幕外一截：拉回来
    private func keepOnScreen() {
        let screen = NSScreen.screens.first { $0.frame.intersects(frame) } ?? NSScreen.main
        guard let vf = screen?.visibleFrame else { return }
        var o = frame.origin
        o.x = min(max(o.x, vf.minX + 4), vf.maxX - frame.width - 4)
        o.y = min(max(o.y, vf.minY + 4), vf.maxY - frame.height - 4)
        setFrameOrigin(o)
    }

    // MARK: 记住的位置（左上角，相对那块屏的可用区域；屏幕大小变了、找不到那块屏就不用）

    private var lastAnchor: NSRect?
    private static let positionKey = "bubbleTopLeft"

    static func savePosition(_ frame: NSRect) {
        guard let screen = NSScreen.screens.first(where: { $0.frame.intersects(frame) }) else { return }
        let vf = screen.visibleFrame
        UserDefaults.standard.set(["dx": frame.minX - vf.minX, "dy": vf.maxY - frame.maxY,
                                   "screen": NSStringFromRect(screen.frame)], forKey: positionKey)
    }

    static func forgetPosition() { UserDefaults.standard.removeObject(forKey: positionKey) }

    static var hasSavedPosition: Bool { UserDefaults.standard.dictionary(forKey: positionKey) != nil }

    /// 记住的左上角；这么大的框放在那里会出屏（或那块屏没了、分辨率变了）：忘掉，回默认
    static func savedTopLeft(for size: NSSize) -> NSPoint? {
        guard let d = UserDefaults.standard.dictionary(forKey: positionKey),
              let dx = d["dx"] as? CGFloat, let dy = d["dy"] as? CGFloat, let name = d["screen"] as? String else { return nil }
        guard let screen = NSScreen.screens.first(where: { NSStringFromRect($0.frame) == name }) else { forgetPosition(); return nil }
        let vf = screen.visibleFrame
        var top = NSPoint(x: vf.minX + dx, y: vf.maxY - dy)
        guard vf.insetBy(dx: -2, dy: -2).contains(NSPoint(x: top.x, y: top.y)) else { forgetPosition(); return nil }
        // 框比上次大（长文）：往里挪，不出屏
        top.x = min(top.x, vf.maxX - size.width - 4)
        top.y = max(top.y, vf.minY + size.height + 4)
        return top
    }
}
