import AppKit

/// 按住说话时光标旁的小条：Typefly 图标、跟着声音跳的波浪、「正在听 · 中文」、边说边出的字。
/// 用户 12-15：「正在听的那种波浪声的效果……让用户知道我现在正在使用 Typefly 这个语音输入功能」
final class VoicePanel: FloatingPanel {
    static let shared = VoicePanel()

    private let icon = NSImageView()
    private let wave = WaveView()
    private let heading = NSTextField(labelWithString: "")
    private let hint = NSTextField(labelWithString: "")
    private let text = NSTextField(wrappingLabelWithString: "")
    private var hideWork: DispatchWorkItem?
    private var caret = NSRect.zero

    static let width: CGFloat = 340

    override init() {
        super.init()
        effect.layer?.cornerRadius = 14
        icon.image = NSApp.applicationIconImage
        icon.imageScaling = .scaleProportionallyUpOrDown
        heading.font = .systemFont(ofSize: 13, weight: .semibold)
        hint.font = .systemFont(ofSize: 11)
        hint.textColor = .secondaryLabelColor
        text.font = .systemFont(ofSize: 13)
        text.textColor = .labelColor
        text.maximumNumberOfLines = 3
        text.lineBreakMode = .byTruncatingHead
        for v in [icon, wave, heading, hint, text] as [NSView] { effect.addSubview(v) }
    }

    /// 开始听：波浪动起来
    func listening(language: String, near caret: NSRect) {
        hideWork?.cancel()
        self.caret = caret
        heading.stringValue = String(localized: "正在听 · \(Prefs.label(language))")
        hint.stringValue = String(localized: "松开结束 · Esc 取消")
        text.stringValue = ""
        wave.start()
        layoutAndShow()
    }

    func level(_ v: Float) { wave.push(v) }

    func partial(_ s: String) {
        text.stringValue = s
        layoutAndShow()
    }

    /// 松开后：识别收尾、AI 整理
    func working(_ what: String) {
        wave.thinking()
        heading.stringValue = what
        hint.stringValue = String(localized: "Esc 取消")
        layoutAndShow()
    }

    /// 出错、没权限：说一句，几秒后收起
    func message(_ s: String, near caret: NSRect? = nil, seconds: Double = 5) {
        if let caret { self.caret = caret }
        wave.stop()
        heading.stringValue = String(localized: "说话")
        hint.stringValue = ""
        text.stringValue = s
        layoutAndShow()
        hideLater(seconds)
    }

    func hide() {
        hideWork?.cancel()
        wave.stop()
        orderOut(nil)
    }

    private func hideLater(_ seconds: Double) {
        hideWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.hide() }
        hideWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: w)
    }

    private func layoutAndShow() {
        let pad: CGFloat = 12, w = Self.width
        let textW = w - pad * 2
        let textH = text.stringValue.isEmpty ? 0 : min(text.sizeThatFits(NSSize(width: textW, height: 200)).height, 54)
        let top: CGFloat = 40                               // 图标、标题、波浪那一行
        let h = pad + top + (textH > 0 ? 6 + textH : 0) + pad - 4
        // 从下往上排（AppKit 原点在左下）
        let rowY = h - pad - top + 4
        icon.frame = NSRect(x: pad, y: rowY + 4, width: 28, height: 28)
        heading.frame = NSRect(x: pad + 36, y: rowY + 17, width: 150, height: 17)
        hint.frame = NSRect(x: pad + 36, y: rowY + 2, width: 150, height: 15)
        wave.frame = NSRect(x: w - pad - 120, y: rowY + 4, width: 120, height: 28)
        text.frame = NSRect(x: pad, y: pad - 4, width: textW, height: textH)
        place(size: NSSize(width: w, height: h), below: caret)
    }
}

/// 波浪：一排圆头竖条，跟着最近的音量高低跳；整理时变成一道慢慢流过的光
final class WaveView: NSView {
    private var levels = [CGFloat](repeating: 0, count: 22)
    private var target: CGFloat = 0
    private var timer: Timer?
    private var phase: CGFloat = 0
    private var mode = 0                                     // 0 不动、1 听、2 整理

    func start() {
        mode = 1
        levels = levels.map { _ in 0 }
        startTimer()
    }

    func thinking() {
        mode = 2
        startTimer()
    }

    func stop() {
        mode = 0
        timer?.invalidate()
        timer = nil
        needsDisplay = true
    }

    func push(_ v: Float) { target = CGFloat(v) }

    private func startTimer() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer!, forMode: .common)
    }

    private func tick() {
        phase += 0.25
        if mode == 1 {
            // 新的一格从右边进来，带一点起伏，安静时也有很低的呼吸
            let wobble = 0.6 + 0.4 * abs(sin(phase * 1.7))
            levels.removeFirst()
            levels.append(max(0.06 + 0.03 * sin(phase), target * wobble))
            target *= 0.85
        }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let n = levels.count
        let gap: CGFloat = 2.5
        let barW = (bounds.width - gap * CGFloat(n - 1)) / CGFloat(n)
        for i in 0..<n {
            var v = levels[i]
            if mode == 2 { v = 0.18 + 0.22 * max(0, sin(phase * 0.8 - CGFloat(i) * 0.45)) }
            if mode == 0 { v = 0.08 }
            let h = max(barW, bounds.height * min(v, 1))
            let r = NSRect(x: CGFloat(i) * (barW + gap), y: (bounds.height - h) / 2, width: barW, height: h)
            let alpha = mode == 1 ? 0.45 + 0.55 * CGFloat(i) / CGFloat(n) : 0.7
            NSColor.controlAccentColor.withAlphaComponent(alpha).setFill()
            NSBezierPath(roundedRect: r, xRadius: barW / 2, yRadius: barW / 2).fill()
        }
    }
}
