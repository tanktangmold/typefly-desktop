import AppKit
import UIKit

/// 表情包：打一句心情，按 ` 键 → 光标旁出一排表情包（4 张静态 + 6 张动图），
/// 按数字或点一下就拷贝，按 ⌘V 发出去。用 iPhone 版同一套画法（Shared/Stickers.swift）。
final class StickerController {
    static let shared = StickerController()

    struct Item {
        let preview: NSImage
        let png: Data?
        let gif: Data?
        var byAI = false
    }

    private let panel = StickerPanel()
    private(set) var isOpen = false
    private var items: [Item] = []
    private var highlight = 0
    private var mood = ""
    private var target = TargetLanguage.all[0]
    private var set: StickerSet?
    private var round = 0
    private var sketches = 0
    private var caret = NSRect.zero
    private var task: Task<Void, Never>?
    private var motionTask: Task<Void, Never>?
    private var status: String?
    private var isError = false
    private var drawing = false

    // MARK: - 打开、关闭

    func open(mood: String, targetCode: String, caret: NSRect) {
        self.mood = mood
        self.target = TargetLanguage.find(targetCode) ?? TargetLanguage.all[0]
        self.caret = caret
        isOpen = true
        make(again: false)
    }

    private var closeWork: DispatchWorkItem?

    /// 输入框失去焦点时：有的 App 会一下失去又马上拿回焦点（比如改窗口标题），等一下再关
    func closeSoon() {
        guard isOpen else { return }
        let work = DispatchWorkItem { [weak self] in self?.close() }
        closeWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: work)
    }

    func cancelClose() {
        closeWork?.cancel()
        closeWork = nil
    }

    func close() {
        cancelClose()
        task?.cancel()
        motionTask?.cancel()
        isOpen = false
        items = []
        set = nil
        panel.orderOut(nil)
    }

    private func make(again: Bool) {
        task?.cancel()
        motionTask?.cancel()
        items = []
        highlight = 0
        status = String(localized: "正在做\(target.label)表情包：「\(mood)」…")
        isError = false
        refresh()
        let mood = mood, target = target
        task = Task { @MainActor [weak self] in
            do {
                let set = try await Translator().stickerIdeas(for: mood, in: target)
                guard !Task.isCancelled, let self, self.isOpen else { return }
                self.set = set
                self.round += 1
                self.items = self.renderTemplates(set)
                self.status = nil
                self.refresh()
                self.renderMotions(set)
            } catch is CancellationError {
            } catch {
                guard let self, self.isOpen else { return }
                self.status = MacErrors.message(for: error)
                self.isError = true
                self.refresh()
            }
        }
    }

    private func renderTemplates(_ set: StickerSet) -> [Item] {
        let styles = StickerStyle.allCases
        let shift = round
        return set.ideas.enumerated().map { i, idea in
            let img = StickerRenderer.render(idea, style: idea.style ?? styles[(i + shift) % styles.count],
                                             colorIndex: idea.color ?? (i + shift), photo: MyPhotos.selected.flatMap { MyPhotos.image($0) })
            return Item(preview: img.nsImage, png: img.pngData(), gif: nil)
        }
    }

    /// 静态的出来以后，后台一张张画 6 张动图，画好一张加一张
    private func renderMotions(_ set: StickerSet) {
        let ideas = set.ideas
        guard !ideas.isEmpty else { return }
        let round = round
        let photo = MyPhotos.selected.flatMap { MyPhotos.image($0) }
        motionTask = Task { @MainActor [weak self] in
            for (i, motion) in StickerMotion.allCases.enumerated() {
                let idea = ideas[(i + round) % ideas.count]
                let color = (idea.color ?? 0) + i + 1
                let made = await Task.detached(priority: .userInitiated) {
                    StickerRenderer.animated(idea, motion: motion, colorIndex: color, photo: photo)
                }.value
                guard !Task.isCancelled, let self, self.isOpen, self.set == set else { return }
                if let made, let preview = NSImage(data: made.gif) {
                    self.items.append(Item(preview: preview, png: nil, gif: made.gif))
                    self.refresh()
                }
            }
        }
    }

    /// AI 画一张：有 OpenAI Key 用画图接口，没有就让文字模型写 SVG 代码在本机画
    private func drawWithAI() {
        guard let set, !drawing else { return }
        let settings = SettingsStore.shared
        guard settings.aiConfigured || StickerAI.canDraw else {
            status = String(localized: "AI 画图要先接上 AI 服务：菜单栏输入法图标 › 设置…")
            isError = true
            refresh()
            return
        }
        drawing = true
        status = String(localized: "AI 正在画…")
        isError = false
        refresh()
        let idea = set.ideas.isEmpty ? nil : set.ideas[sketches % set.ideas.count]
        let pick = sketches
        sketches += 1
        let mood = mood
        Task { @MainActor [weak self] in
            do {
                let image: UIImage
                if StickerAI.canDraw {
                    try Translator.checkAccess()
                    image = try await StickerAI.draw(scene: set.scene, caption: idea?.caption ?? mood)
                } else {
                    let svg = try await Translator().stickerSVG(scene: set.scene, mood: mood)
                    guard let drawing = SVGDrawing(svg: svg) else { throw TranslateError.badResponse }
                    image = StickerRenderer.render(sketch: drawing, caption: idea?.caption ?? "", colorIndex: idea?.color ?? pick)
                }
                guard let self, self.isOpen else { return }
                self.items.insert(Item(preview: image.nsImage, png: image.pngData(), gif: nil, byAI: true), at: 0)
                self.highlight = 0
                self.status = nil
            } catch {
                guard let self else { return }
                self.status = MacErrors.message(for: error)
                self.isError = true
            }
            self?.drawing = false
            self?.refresh()
        }
    }

    // MARK: - 按键（表情包开着时，输入法先问这里）

    /// 返回 false：不是给表情包的键，关掉表情包、照常打字
    func handle(_ event: NSEvent) -> Bool {
        let shift = event.modifierFlags.contains(.shift)
        switch event.keyCode {
        case 53: close(); return true                                  // Esc
        case 123: move(-1); return true
        case 124: move(1); return true
        case 125: move(5); return true
        case 126: move(-5); return true
        case 36, 76, 49: copy(highlight); return true                  // 回车、空格
        case 48: if shift { drawWithAI() } else { make(again: true) }; return true   // Tab 换一批，⇧Tab AI 画一张
        default: break
        }
        if let ch = event.characters?.first, let d = ch.wholeNumberValue, ch.isASCII {
            copy(d == 0 ? 9 : d - 1)
            return true
        }
        close()
        return false
    }

    private func move(_ step: Int) {
        guard !items.isEmpty else { return }
        highlight = min(max(highlight + step, 0), items.count - 1)
        refresh()
    }

    func copy(_ index: Int) {
        guard index >= 0, index < items.count else { return }
        let item = items[index]
        let pb = NSPasteboard.general
        pb.clearContents()
        if let gif = item.gif {
            // 动图只放 GIF：放了 PNG 的话，有的 App 会拿 PNG（就不动了）
            pb.setData(gif, forType: NSPasteboard.PasteboardType("com.compuserve.gif"))
            StickerStore.save(gif, gif: true)
        } else if let png = item.png {
            let pi = NSPasteboardItem()
            pi.setData(png, forType: .png)
            if let gif = StickerGIF.data(fromPNG: png) { pi.setData(gif, forType: NSPasteboard.PasteboardType("com.compuserve.gif")) }
            pb.writeObjects([pi])
            StickerStore.save(png)
        }
        ClipboardWatcher.shared.ignoreCurrentChange()
        let at = caret
        close()
        BubblePanel.shared.show(title: String(localized: "表情已拷贝"), text: String(localized: "按 ⌘V 粘贴，再按回车发出去"), near: at, seconds: 3)
    }

    private func refresh() {
        guard isOpen else { return }
        let hint = items.isEmpty ? String(localized: "Esc 关闭")
            : String(localized: "1–9、0 或点一下拷贝 · ←→ 选 · Tab 换一批 · ⇧Tab AI 画一张 · Esc 关闭")
        panel.show(items: items.map(\.preview), highlight: highlight, title: String(localized: "「\(mood)」→ \(target.label)表情包"),
                   status: status, isError: isError, hint: hint, caret: caret) { [weak self] i in self?.copy(i) }
    }
}

/// 表情包面板：两排，每排 5 张
final class StickerPanel: FloatingPanel {
    private let cell: CGFloat = 92
    private let gap: CGFloat = 8
    private let pad: CGFloat = 12
    private var onPick: ((Int) -> Void)?

    func show(items: [NSImage], highlight: Int, title: String, status: String?, isError: Bool, hint: String,
              caret: NSRect, onPick: @escaping (Int) -> Void) {
        self.onPick = onPick
        effect.subviews.forEach { $0.removeFromSuperview() }
        let cols = 5
        let rows = items.isEmpty ? 0 : (items.count + cols - 1) / cols
        let width = pad * 2 + CGFloat(cols) * cell + CGFloat(cols - 1) * gap
        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        titleLabel.textColor = .systemPurple
        titleLabel.lineBreakMode = .byTruncatingTail
        let statusLabel = NSTextField(wrappingLabelWithString: status ?? "")
        statusLabel.font = .systemFont(ofSize: 13)
        statusLabel.textColor = isError ? .systemRed : .labelColor
        statusLabel.preferredMaxLayoutWidth = width - pad * 2
        let hintLabel = NSTextField(labelWithString: hint)
        hintLabel.font = .systemFont(ofSize: 11)
        hintLabel.textColor = .secondaryLabelColor

        let statusH = status == nil ? 0 : statusLabel.sizeThatFits(NSSize(width: width - pad * 2, height: 200)).height + 6
        let gridH = rows == 0 ? 0 : CGFloat(rows) * (cell + 16) + CGFloat(rows - 1) * gap
        let height = pad + 18 + statusH + gridH + (rows == 0 ? 0 : 8) + 16 + pad

        var y = height - pad - 16
        titleLabel.frame = NSRect(x: pad, y: y, width: width - pad * 2, height: 16)
        effect.addSubview(titleLabel)
        y -= 4
        if status != nil {
            y -= statusH
            statusLabel.frame = NSRect(x: pad, y: y, width: width - pad * 2, height: statusH - 4)
            effect.addSubview(statusLabel)
        }
        for (i, image) in items.enumerated() {
            let r = i / cols, c = i % cols
            let x = pad + CGFloat(c) * (cell + gap)
            let top = y - 4 - CGFloat(r) * (cell + 16 + gap)
            let v = StickerCell(frame: NSRect(x: x, y: top - cell - 16, width: cell, height: cell + 16))
            v.configure(image: image, number: i < 10 ? (i == 9 ? "0" : "\(i + 1)") : "", selected: i == highlight)
            v.onClick = { [weak self] in self?.onPick?(i) }
            effect.addSubview(v)
        }
        hintLabel.frame = NSRect(x: pad, y: pad - 2, width: width - pad * 2, height: 14)
        effect.addSubview(hintLabel)
        place(size: NSSize(width: width, height: height), below: caret)
    }
}

final class StickerCell: NSView {
    var onClick: (() -> Void)?
    private let imageView = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private var selected = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 10
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.animates = true
        imageView.frame = NSRect(x: 4, y: 18, width: frame.width - 8, height: frame.height - 22)
        label.font = .systemFont(ofSize: 11, weight: .semibold)
        label.textColor = .secondaryLabelColor
        label.alignment = .center
        label.frame = NSRect(x: 0, y: 2, width: frame.width, height: 14)
        addSubview(imageView)
        addSubview(label)
    }

    required init?(coder: NSCoder) { fatalError() }

    func configure(image: NSImage, number: String, selected: Bool) {
        imageView.image = image
        label.stringValue = number
        layer?.backgroundColor = selected ? NSColor.controlAccentColor.withAlphaComponent(0.25).cgColor : NSColor.clear.cgColor
        label.textColor = selected ? .controlAccentColor : .secondaryLabelColor
    }

    override func mouseDown(with event: NSEvent) { onClick?() }
}
