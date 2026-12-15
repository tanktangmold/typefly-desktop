import AppKit
import ApplicationServices

/// 任何 App、任何界面里选中字，按语言键（⌃1 中文、⌃2 日文…）就译成那种语言；选中字连按两下 Control 译成常用语言。
/// 用户 12-14：「我平时在任何一个应用上面……只要我框选出来的文字……按快捷键，就可以翻译成快捷键上面的语言。」
///
/// - 一个全局按键监听（CGEventTap，要辅助功能权限），不在输入法按键处理的路上。
/// - 输入法自己接得住（正在打字、输入框里选中的读得到、刚上屏的）：放给输入法处理，和以前一样。
/// - 否则先把键拦住，在后台用辅助功能读选中的字（最多约 80 ms）：
///   读到了 → 能改的地方替换成译文，只读的（网页正文、PDF、聊天记录）在旁边弹气泡，带「复制」；
///   没选中 → 把这个键原样补发回去（带记号，自己不再拦），比如 Chrome 的 ⌃1 照常切标签。
///   App 不回答辅助功能时，剪贴板设成「总是允许」才替用户按一下 ⌘C 读，读完还原。
/// - 选中的字不记、不存；日志只写哪个 App、多少字、走哪条路。
final class SelectionShortcut {
    static let shared = SelectionShortcut()
    /// 自己补发的键带这个记号（"TYFK"）
    static let marker: Int64 = 0x5459_464B
    static let guideMarker: Int64 = 0x5459_4744

    private var tap: CFMachPort?
    var isRunning: Bool { tap != nil }

    /// 拦住、正在查选区的那个键
    private var heldDown: CGEvent?
    private var heldKeyCode: Int64 = -1
    private var heldUp: CGEvent?
    private var heldSerial = 0

    // 双击 Control（和屏幕向导 DoubleControl 同一套数：一下 ≤0.3 秒，间隔 ≤0.35 秒，中间没按别的、没点鼠标、没按着 ⇧⌥⌘）
    private var ctrlDownAt: TimeInterval = 0
    private var ctrlFirstUpAt: TimeInterval = 0
    private var ctrlIsDown = false
    private var ctrlClean = false
    private var ctrlSecond = false

    func start() {
        guard tap == nil, AXIsProcessTrusted() else { return }
        let types: [CGEventType] = [.keyDown, .keyUp, .flagsChanged, .leftMouseDown, .rightMouseDown]
        let mask = types.reduce(CGEventMask(0)) { $0 | (1 << CGEventMask($1.rawValue)) }
        guard let t = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                        eventsOfInterest: mask, callback: { _, type, event, _ in
            MainActor.assumeIsolated { SelectionShortcut.shared.handle(type, event) }
        }, userInfo: nil) else {
            DebugLog.write("全局语言键：开不了按键监听")
            return
        }
        tap = t
        let src = CFMachPortCreateRunLoopSource(nil, t, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
        CGEvent.tapEnable(tap: t, enable: true)
        DebugLog.write("全局语言键：开始")
    }

    /// 一键修复：关掉再开（权限换过、监听被系统停掉时）
    func restart() {
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
            self.tap = nil
        }
        start()
    }

    /// 权限后来才给：隔一会儿再试
    func startWhenTrusted() {
        start()
        guard tap == nil else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in self?.startWhenTrusted() }
    }

    private func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return Unmanaged.passUnretained(event)
        }
        let mark = event.getIntegerValueField(.eventSourceUserData)
        if mark == Self.marker { return Unmanaged.passUnretained(event) }
        if mark != Self.guideMarker, let decided = voiceEvent(type, event) { return decided.event }
        switch type {
        case .flagsChanged:
            if mark != Self.guideMarker, Date().timeIntervalSince(TypeflyInputController.guideSyntheticAt) >= 1.5 {
                doubleControl(event)
            }
        case .leftMouseDown, .rightMouseDown:
            ctrlClean = false; ctrlFirstUpAt = 0
        case .keyDown:
            ctrlClean = false; ctrlFirstUpAt = 0
            return keyDown(event)
        case .keyUp:
            if heldDown != nil, event.getIntegerValueField(.keyboardEventKeycode) == heldKeyCode {
                heldUp = event.copy()
                return nil
            }
        default: break
        }
        return Unmanaged.passUnretained(event)
    }

    // MARK: - 语言键

    private func keyDown(_ event: CGEvent) -> Unmanaged<CGEvent>? {
        let pass = Unmanaged.passUnretained(event)
        let code = event.getIntegerValueField(.keyboardEventKeycode)
        if heldDown != nil {
            // 拦着的键在自动重复：一起吞掉；按了别的键：先把拦着的补发回去
            if code == heldKeyCode { return nil }
            release(log: "按了别的键")
            return pass
        }
        // Esc：译文框开着就关（键照常给 App）。点进框里选过字、⌘C 以后键有时不送到框里（12-14 实测）
        if code == 53, BubblePanel.shared.closesOnEsc { BubblePanel.shared.orderOut(nil) }
        guard let ns = NSEvent(cgEvent: event), let hit = Shortcuts.match(ns), case .language(let lang) = hit else { return pass }
        // 同一个键再按一次：关掉刚弹出的译文
        if BubblePanel.shared.isVisible, BubblePanel.shared.tag == "selection:\(lang)" {
            BubblePanel.shared.orderOut(nil)
            return nil
        }
        let app = NSWorkspace.shared.frontmostApplication
        guard let app, app.processIdentifier != getpid() else { return pass }
        // 输入法自己接得住：照旧交给输入法（正在打字、输入框里选中的、刚上屏的）
        if TypeflyInputController.imeTakesShortcut(frontmost: app.bundleIdentifier) { return pass }
        heldDown = event.copy()
        heldKeyCode = code
        heldUp = nil
        heldSerial += 1
        let serial = heldSerial
        let bundle = app.bundleIdentifier ?? "?"
        TypeflyInputController.axQueue.async { [weak self] in
            let sel = SelectionTranslator.axSelection(app, timeout: 0.08)
            var rect: NSRect?
            if case .text(_, let editable) = sel, !editable { rect = SelectionTranslator.axSelectionRect(app, timeout: 0.05) }
            DispatchQueue.main.async {
                guard let self, self.heldSerial == serial, self.heldDown != nil else { return }
                switch sel {
                case .text(let text, let editable):
                    self.translate(text, to: lang, editable: editable, app: bundle, via: "辅助功能", near: rect)
                case .none:
                    self.release(log: "\(bundle) 没选中字")
                case .unsupported:
                    // 读不到辅助功能（微信聊天记录、网页里的某些地方）：按一下 ⌘C 试试，没复制到东西就把键还给 App
                    SelectionTranslator.shared.copyForShortcut { [weak self] t in
                        // 系统第一次问「允许读剪贴板」时会过了 0.6 秒保险（键已还给 App）：读到了照样弹
                        guard let self, self.heldSerial == serial else { return }
                        if let t = t?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty {
                            self.translate(t, to: lang, editable: false, app: bundle, via: "复制")
                        } else {
                            self.release(log: "\(bundle) 读不到选区")
                        }
                    }
                }
            }
        }
        // 保险：无论如何 0.6 秒后不再拦着
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            guard let self, self.heldSerial == serial, self.heldDown != nil else { return }
            self.release(log: "\(bundle) 超时")
        }
        return nil
    }

    /// 没选中：把拦住的键原样补发回去（带记号）
    private func release(log: String) {
        guard let down = heldDown else { return }
        let up = heldUp
        heldDown = nil
        heldUp = nil
        heldKeyCode = -1
        down.setIntegerValueField(.eventSourceUserData, value: Self.marker)
        down.post(tap: .cgSessionEventTap)
        if let up {
            up.setIntegerValueField(.eventSourceUserData, value: Self.marker)
            up.post(tap: .cgSessionEventTap)
        }
        DebugLog.write("全局语言键：放行（\(log)）")
    }

    /// 读到选中的字：键就不放了
    private func translate(_ raw: String, to lang: String, editable: Bool, app: String, via: String, near rect: NSRect? = nil) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let src = TypeflyInputController.languageOfSelection(text)
        guard text.count <= 4000 else { release(log: "\(app) 选中的太长"); return }
        heldDown = nil
        heldUp = nil
        heldKeyCode = -1
        // 选中的已经是这种语言：不译，旁边说一声（不原样返回）
        if Self.sameLanguage(src, lang) {
            DebugLog.write("全局语言键：\(app) 选中的已经是这种语言")
            BubblePanel.shared.show(title: "", text: String(localized: "已经是\(Prefs.label(lang))"), near: Self.anchor(rect), seconds: 1.2)
            return
        }
        show(text, from: src, to: lang, editable: editable, app: app, via: via, near: rect)
    }

    private func show(_ text: String, from src: String, to lang: String, editable: Bool, app: String, via: String,
                      who: String = "全局语言键", near rect: NSRect? = nil) {
        if editable, TypeflyInputController.imeReplaceSelection(text, to: lang, frontmost: app) {
            DebugLog.write("\(who)：\(app) \(text.count) 个字 走\(via) 替换")
            return
        }
        // 能不能改说不准、替换不成：都弹框（不往只读的地方硬贴）
        DebugLog.write("\(who)：\(app) \(text.count) 个字 走\(via) 气泡")
        Self.bubble(text, from: src, to: lang, near: rect)
    }

    static func sameLanguage(_ src: String, _ lang: String) -> Bool { Shortcuts.family(src) == Shortcuts.family(lang) }

    /// 弹框放在哪：选区下面（App 告诉了位置），不然鼠标旁
    static func anchor(_ rect: NSRect?) -> NSRect {
        if let rect { return NSRect(x: rect.minX, y: rect.minY, width: 1, height: rect.height) }
        let mouse = NSEvent.mouseLocation
        return NSRect(x: mouse.x - 8, y: mouse.y - 22, width: 1, height: 22)
    }

    /// 只读的字：在选区旁弹框显示译文（边收边显示，能选中、能滚动，带「复制」）。
    /// 点别处、Esc、再按一次同一个键都关；和翻译后的母语意思是同一个框
    static func bubble(_ text: String, from src: String, to lang: String, near rect: NSRect? = nil) {
        let anchor = anchor(rect)
        let title = String(localized: "译成\(Prefs.label(lang))")
        let tag = "selection:\(lang)"
        guard let target = TargetLanguage.find(lang) else { return }
        BubblePanel.shared.show(title: title, text: String(localized: "正在翻译…"), near: anchor, seconds: 30, tag: tag)
        Task { @MainActor in
            do {
                let out = try await Translator().translate(text, to: target, from: src, progress: { partial in
                    guard !partial.isEmpty, BubblePanel.shared.tag == tag else { return }
                    BubblePanel.shared.show(title: title, text: partial + " …", near: anchor, seconds: 30, tag: tag)
                })
                guard BubblePanel.shared.tag == tag else { return }       // 用户已经关了
                let seconds = min(45, max(8, Double(out.count) / 6))
                BubblePanel.shared.show(title: title, text: out, near: anchor, seconds: seconds, copy: out, tag: tag)
            } catch {
                guard BubblePanel.shared.tag == tag else { return }
                BubblePanel.shared.show(title: String(localized: "翻译没成功"), text: MacErrors.message(for: error), near: anchor, seconds: 8)
            }
        }
    }

    // MARK: - 按住说话的键（用户 12-16：「按住右 ⌥ 说没有反应……需要换成自定义快捷键」）
    //
    // 这里认说话键的按下和松开（任何 App、键盘焦点在哪都收得到，普通键也有松开），开始、结束交给输入法
    // （输入法往原来的输入框上屏）。修饰键照常放给 App；普通键（F5、空格、⌥空格…）按下、自动重复、松开都拦下，
    // 短按（0.25 秒内松开，或者接着按了别的键）时原样补发，打字不受影响。

    struct Decision { let event: Unmanaged<CGEvent>? }
    private var voiceDown = false
    private var voiceHeldDown: CGEvent?
    private var voiceHint: DispatchWorkItem?

    /// nil = 不是说话键的事，照常往下走
    func voiceEvent(_ type: CGEventType, _ event: CGEvent) -> Decision? {
        let key = Prefs.voiceKey
        let code = UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
        let mods = event.flags.intersection(VoiceKey.watchedCG)
        switch type {
        case .flagsChanged:
            if voiceDown {
                // 普通键当说话键：修饰键先松开没关系，看这个键自己的松开
                guard key.isModifier else { return nil }
                if code == key.keyCode {
                    if !mods.contains(key.cgFlag) { voiceReleased() }
                } else {
                    voiceAbort(log: "又按了别的修饰键")     // 按着说话键又按了 ⌘ ⌥ ⌃ ⇧：是组合键
                }
                return nil
            }
            guard key.isModifier, code == key.keyCode, mods == key.cgFlag else { return nil }
            voicePressed(key)
            return nil                                       // 修饰键照常给 App（双击 Control 也照常认）
        case .keyDown:
            let repeated = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
            if voiceDown {
                if !key.isModifier, code == key.keyCode { return Decision(event: nil) }   // 说话键自动重复：吞掉
                let esc = code == 53
                // 普通键还在等 0.25 秒时接着按了别的键（打字快）：先把说话键补发，再发这个键，顺序不乱
                if !key.isModifier, TypeflyInputController.voicePending, let held = voiceHeldDown, !esc, let this = event.copy() {
                    voiceAbort(log: "接着打字")
                    for e in [held, this] {
                        e.setIntegerValueField(.eventSourceUserData, value: Self.marker)
                        e.post(tap: .cgSessionEventTap)
                    }
                    return Decision(event: nil)
                }
                voiceAbort(log: "按了别的键")
                return esc ? Decision(event: nil) : nil
            }
            // 松开后还在识别、整理时按 Esc：不要了
            if code == 53, TypeflyInputController.voiceBusy {
                TypeflyInputController.voiceCancel()
                return Decision(event: nil)
            }
            guard !key.isModifier, code == key.keyCode, !repeated,
                  mods.intersection([.maskShift, .maskControl, .maskAlternate, .maskCommand]) == key.cgMods else { return nil }
            let bundle = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
            guard TypeflyInputController.voiceKeyDown(frontmost: bundle) else {
                if TypeflyInputController.voiceUnavailableReason(frontmost: bundle) != nil {
                    DebugLog.write("说话键：\(key.label) 输入法接不住（\(bundle ?? "?")，Typefly 是当前输入法 \(ClipboardWatcher.typeflyIsCurrent())）")
                }
                return nil                                   // 这个键原样给 App
            }
            voiceDown = true
            voiceHeldDown = event.copy()
            DebugLog.write("说话键：\(key.label) 按下（\(bundle ?? "?")）")
            return Decision(event: nil)
        case .keyUp:
            guard voiceDown, !key.isModifier, code == key.keyCode else { return nil }
            let down = voiceHeldDown
            let short = voiceReleased()
            if short, let down, let up = event.copy() {          // 短按：把这个键原样补发给 App
                down.setIntegerValueField(.eventSourceUserData, value: Self.marker)
                up.setIntegerValueField(.eventSourceUserData, value: Self.marker)
                down.post(tap: .cgSessionEventTap)
                up.post(tap: .cgSessionEventTap)
            }
            return Decision(event: nil)
        default:
            return nil
        }
    }

    private func voicePressed(_ key: VoiceKey) {
        voiceDown = true
        voiceHeldDown = nil
        let bundle = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        if TypeflyInputController.voiceKeyDown(frontmost: bundle) {
            DebugLog.write("说话键：\(key.label) 按下（\(bundle ?? "?")）")
            return
        }
        // 输入法接不住：按住 0.25 秒还没松开，说一声为什么（短按右 ⌥ 什么也不说）
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.voiceDown, let why = TypeflyInputController.voiceUnavailableReason(frontmost: bundle) else { return }
            DebugLog.write("说话键：\(key.label) 输入法接不住（\(bundle ?? "?")，Typefly 是当前输入法 \(ClipboardWatcher.typeflyIsCurrent())）")
            VoicePanel.shared.message(why, near: Self.anchor(nil), seconds: 4)
        }
        voiceHint = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    /// 回 true = 短按（还没开始听）
    @discardableResult private func voiceReleased() -> Bool {
        voiceDown = false
        voiceHeldDown = nil
        voiceHint?.cancel()
        voiceHint = nil
        return TypeflyInputController.voiceKeyUp()
    }

    private func voiceAbort(log: String) {
        voiceDown = false
        voiceHeldDown = nil
        voiceHint?.cancel()
        voiceHint = nil
        if TypeflyInputController.voiceBusy { DebugLog.write("说话键：不说了（\(log)）") }
        TypeflyInputController.voiceCancel()
    }

    // MARK: - 双击 Control

    private func doubleControl(_ event: CGEvent) {
        let code = event.getIntegerValueField(.keyboardEventKeycode)
        guard code == 59 || code == 62 else { ctrlClean = false; ctrlFirstUpAt = 0; return }
        let flags = event.flags
        let t = ProcessInfo.processInfo.systemUptime
        let others = !flags.intersection([.maskShift, .maskAlternate, .maskCommand]).isEmpty
        if flags.contains(.maskControl) {
            guard !ctrlIsDown else { return }
            ctrlIsDown = true
            if !others, ctrlFirstUpAt > 0, ctrlClean, t - ctrlFirstUpAt <= 0.35 {
                ctrlFirstUpAt = 0
                ctrlSecond = true
                secondControl()
                return
            }
            ctrlDownAt = t
            ctrlFirstUpAt = 0
            ctrlClean = !others
        } else {
            guard ctrlIsDown else { return }
            ctrlIsDown = false
            if ctrlSecond { ctrlSecond = false; ctrlClean = false; return }
            ctrlFirstUpAt = ctrlClean && t - ctrlDownAt <= 0.3 ? t : 0
        }
    }

    /// 第二下按下：选中了字就马上告诉向导「已接手」（150 ms 内），能改就替换、只读就弹气泡；没选中什么也不做，向导照常打开
    private func secondControl() {
        guard let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != getpid() else { return }
        let bundle = app.bundleIdentifier
        if TypeflyInputController.imeClaimDoubleControl(frontmost: bundle) {
            DebugLog.write("双击 Control：\(bundle ?? "?") 输入法读到选区")
            return
        }
        let start = Date()
        TypeflyInputController.axQueue.async {
            let sel = SelectionTranslator.axSelection(app, timeout: 0.1)
            DispatchQueue.main.async {
                guard case .text(let raw, let editable) = sel, Date().timeIntervalSince(start) < 0.14 else {
                    DebugLog.write("双击 Control：\(bundle ?? "?") 没读到选区")
                    return
                }
                let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                let src = TypeflyInputController.languageOfSelection(text)
                guard text.count <= 4000, let lang = Shortcuts.favorite(for: src) else { return }
                // 先出气泡，再发「已接手」（发通知可能卡住主线程一会儿，12-14 测到气泡晚 1.3 秒）
                DebugLog.write("双击 Control：读到选区用了 \(Int(Date().timeIntervalSince(start) * 1000)) ms")
                TypeflyInputController.postClaimed()
                SelectionShortcut.shared.show(text, from: src, to: lang, editable: editable, app: bundle ?? "?", via: "辅助功能",
                                               who: "双击 Control")
            }
        }
    }
}
