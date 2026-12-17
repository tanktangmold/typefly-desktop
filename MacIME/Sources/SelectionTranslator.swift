import AppKit
import ApplicationServices

/// 读别的 App 里选中的字（辅助功能）。
/// - 全局语言键、双击 Control（SelectionShortcut）用 axSelection / axSelectionRect 读选区、能不能改、在哪。
/// - 选中回复：用鼠标选中别人的话（拖一下、双击、三击），记成「对方的话」，之后打自己的意思时一起发给 AI。
///   读不到辅助功能（多数浏览器网页）且剪贴板设成「总是允许」时，替用户按一下 ⌘C，读完还原。
/// 原来的「划词翻译」（选中外文后鼠标旁出「译成中文」按钮）2026-12-14 删了：选中任何字按 ⌃数字 就在旁边弹出译文，代替它。
final class SelectionTranslator {
    static let shared = SelectionTranslator()

    private var monitors: [Any] = []
    private var downAt = NSPoint.zero
    private var pending: DispatchWorkItem?
    private var askedPermission = false

    /// 输入法进程一启动就开始（只看鼠标松开，不用权限；读选中的字才要辅助功能权限）
    func start() {
        guard monitors.isEmpty else { return }
        let add: (NSEvent.EventTypeMask, @escaping (NSEvent) -> Void) -> Void = { mask, handler in
            if let m = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: handler) { self.monitors.append(m) }
        }
        add(.leftMouseDown) { [weak self] _ in
            self?.downAt = NSEvent.mouseLocation
            TypeflyInputController.refreshPasswordField(after: 0.15)   // 点了别的输入框：在后台看看是不是账号、密码框
        }
        add(.leftMouseUp) { [weak self] e in self?.mouseUp(e) }
    }

    static var trusted: Bool { AXIsProcessTrusted() }

    /// 打开「辅助功能」设置（系统会先弹一个带「打开系统设置」按钮的提示，并把自由输入法加进列表）
    static func askForPermission() {
        guard !trusted else { return }
        Task.detached {
            // 开关开着却没权限：那条认的是旧版，删掉再按这一版申请
            PermissionFix.resetEntry("Accessibility")
            await MainActor.run {
                let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
                if !AXIsProcessTrustedWithOptions(opts),
                   let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                    NSWorkspace.shared.open(url)
                }
            }
        }
    }

    // MARK: - 选完字

    private func mouseUp(_ e: NSEvent) {
        guard Prefs.selectionReply, ClipboardWatcher.typeflyIsCurrent() else { return }
        let p = NSEvent.mouseLocation
        let dragged = hypot(p.x - downAt.x, p.y - downAt.y) > 6
        guard dragged || e.clickCount >= 2 else { return }
        guard let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != getpid(),
              !Self.skipped.contains(app.bundleIdentifier ?? "") else { return }
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.readSelection(at: p, app: app) }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
    }

    /// 拖动多半不是选字的地方：访达（拖文件）、程序坞、菜单栏
    private static let skipped: Set<String> = ["com.apple.finder", "com.apple.dock", "com.apple.systemuiserver",
                                               "com.apple.controlcenter", "com.apple.notificationcenterui"]

    private func readSelection(at p: NSPoint, app: NSRunningApplication) {
        guard Self.trusted else { askPermissionOnce(at: p); return }
        // 问辅助功能放在后台：前台 App 卡住时不连累打字
        TypeflyInputController.axQueue.async { [weak self] in
            let t = Self.axSelectedText(app)
            DispatchQueue.main.async {
                guard let self else { return }
                if let t { self.decide(t, at: p); return }
                // 读不到（网页）：替用户按一下 ⌘C。剪贴板没设成「总是允许」时读剪贴板系统会弹确认：不读
                guard NSPasteboard.general.accessBehavior == .alwaysAllow else { return }
                self.copySelection { [weak self] t in
                    guard let t else { return }
                    self?.decide(t, at: p)
                }
            }
        }
    }

    static func axSelectedText(_ app: NSRunningApplication, timeout: Float = 0.3) -> String? {
        let el = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(el, timeout)
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let f = focused, CFGetTypeID(f) == AXUIElementGetTypeID() else { return nil }
        AXUIElementSetMessagingTimeout(f as! AXUIElement, timeout)   // 不设的话 App 卡住时一等 6 秒
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(f as! AXUIElement, kAXSelectedTextAttribute as CFString, &value) == .success,
              let s = value as? String, !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return s
    }

    enum AXSelection {
        case text(String, editable: Bool)
        case none          // 读到了：没选中字
        case unsupported   // 这个 App 不回答（没有辅助功能接口、超时）
    }

    /// 选中的字和能不能改（全局语言键、双击 Control 用）。只读，不存
    static func axSelection(_ app: NSRunningApplication, timeout: Float) -> AXSelection {
        let el = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(el, timeout)
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let f = focused, CFGetTypeID(f) == AXUIElementGetTypeID() else { return .unsupported }
        let e = f as! AXUIElement
        AXUIElementSetMessagingTimeout(e, timeout)
        var value: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(e, kAXSelectedTextAttribute as CFString, &value)
        // 读不到选中的字：输入框里就是真没选；聊天记录、只读文字（微信等）多半是 App 不说，算「读不到」（再试 ⌘C）
        func empty() -> AXSelection {
            var role: CFTypeRef?
            AXUIElementCopyAttributeValue(e, kAXRoleAttribute as CFString, &role)
            let inputs: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"]
            return inputs.contains(role as? String ?? "") ? .none : .unsupported
        }
        guard err == .success else { return err == .noValue ? empty() : .unsupported }
        guard let s = value as? String, !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return empty() }
        var settable: DarwinBoolean = false
        AXUIElementIsAttributeSettable(e, kAXSelectedTextAttribute as CFString, &settable)
        return .text(s, editable: settable.boolValue)
    }

    /// 选中的字在屏幕上的位置（Cocoa 坐标，左下角为原点）：弹框放在它下面。App 不给就是 nil（用鼠标位置）
    static func axSelectionRect(_ app: NSRunningApplication, timeout: Float) -> NSRect? {
        let el = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(el, timeout)
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let f = focused, CFGetTypeID(f) == AXUIElementGetTypeID() else { return nil }
        let e = f as! AXUIElement
        AXUIElementSetMessagingTimeout(e, timeout)
        func rect(_ value: CFTypeRef?) -> CGRect? {
            guard let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
            var r = CGRect.zero
            guard AXValueGetValue(value as! AXValue, .cgRect, &r), r.width > 0, r.height > 0 else { return nil }
            return r
        }
        var found: CGRect?
        var range: CFTypeRef?
        if AXUIElementCopyAttributeValue(e, kAXSelectedTextRangeAttribute as CFString, &range) == .success, let range {
            var bounds: CFTypeRef?
            if AXUIElementCopyParameterizedAttributeValue(e, kAXBoundsForRangeParameterizedAttribute as CFString, range, &bounds) == .success {
                found = rect(bounds)
            }
        }
        // 浏览器网页（Chrome、Safari）：上面那个给的是 0×0，要用 text marker 问（12-14 测 Chrome：0,1080,0,0 → 62,227,900,28）
        if found == nil {
            var marker: CFTypeRef?
            if AXUIElementCopyAttributeValue(e, "AXSelectedTextMarkerRange" as CFString, &marker) == .success, let marker {
                var bounds: CFTypeRef?
                if AXUIElementCopyParameterizedAttributeValue(e, "AXBoundsForTextMarkerRange" as CFString, marker, &bounds) == .success {
                    found = rect(bounds)
                }
            }
        }
        guard let r = found else { return nil }
        // 辅助功能是左上角为原点（主屏），换成 Cocoa 的左下角
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        let rect = NSRect(x: r.minX, y: top - r.maxY, width: r.width, height: r.height)
        // 选区很长（跨几屏）、坐标明显不对：不用
        guard NSScreen.screens.contains(where: { $0.frame.intersects(rect) }), rect.height < 2000 else { return nil }
        return rect
    }

    /// 全局语言键：读不到辅助功能时替用户按一下 ⌘C（剪贴板设成「总是允许」才做，读完还原）
    /// 用户明明按了翻译键：替他按一下 ⌘C 读。剪贴板设成「问我」时系统会问一次（选「总是允许」以后就不问了）；设成「不允许」就不读
    func copyForShortcut(_ done: @escaping (String?) -> Void) {
        guard NSPasteboard.general.accessBehavior != .alwaysDeny else { done(nil); return }
        copySelection(done)
    }

    /// 替用户按一下 ⌘C，读到选中的字，再把原来的剪贴板放回去（连按两下 ⌘C 的监听这会儿不算）
    private func copySelection(_ done: @escaping (String?) -> Void) {
        let pb = NSPasteboard.general
        let saved: [[(NSPasteboard.PasteboardType, Data)]] = (pb.pasteboardItems ?? []).map { item in
            item.types.compactMap { t in item.data(forType: t).map { (t, $0) } }
        }
        let before = pb.changeCount
        ClipboardWatcher.shared.pause(1.2)
        let src = CGEventSource(stateID: .combinedSessionState)
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: src, virtualKey: 8, keyDown: down)   // C
            e?.flags = .maskCommand
            e?.setIntegerValueField(.eventSourceUserData, value: SelectionShortcut.marker)   // 全局语言键别当成「按了别的键」
            e?.post(tap: .cghidEventTap)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            var text: String?
            if pb.changeCount != before {
                text = pb.string(forType: .string)
                pb.clearContents()
                let items = saved.map { pairs -> NSPasteboardItem in
                    let it = NSPasteboardItem()
                    for (t, d) in pairs { it.setData(d, forType: t) }
                    return it
                }
                if !items.isEmpty { pb.writeObjects(items) }
                ClipboardWatcher.shared.pause(0.4)
                ClipboardWatcher.shared.ignoreCurrentChange()
            }
            done(text)
        }
    }

    /// 选中回复：选中的（任何语言）记成对方的话。在自己正在打字的框里选的不算（那是自己的字）
    private func decide(_ raw: String, at p: NSPoint) {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.count >= 2, t.count <= 4000, t.unicodeScalars.contains(where: { CharacterSet.letters.contains($0) }) else { return }
        if !TypeflyInputController.selectionInActiveField() { ClipboardWatcher.shared.rememberSelection(t) }
    }

    /// 没开辅助功能：第一次选字时说一次怎么开
    private func askPermissionOnce(at p: NSPoint) {
        guard !askedPermission else { return }
        askedPermission = true
        let anchor = NSRect(x: p.x - 8, y: p.y - 22, width: 1, height: 22)
        BubblePanel.shared.show(title: String(localized: "选中文字翻译要先开一个权限"),
                                text: String(localized: "在弹出的窗口里点「打开系统设置」，把「自由输入法 Typefly」打开，再选一次字就行。"),
                                near: anchor, seconds: 12)
        Self.askForPermission()
    }
}
