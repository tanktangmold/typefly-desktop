import AppKit
import Carbon

/// 看外文：在任何 App 里（网页、PDF、聊天）选中外文，连按两下 ⌘C，鼠标旁就弹出中文意思。
/// 只看剪贴板，不用另外给权限；只按一下 ⌘C 还是普通拷贝，不弹，
/// 但会记下对方的语言和原话：回复时 ⌃数字 带上这段话写回复（像 iPhone 键盘上方的「对方」气泡）。
/// 只在自由输入法是当前输入法的时候工作。
final class ClipboardWatcher {
    static let shared = ClipboardWatcher()

    private var timer: Timer?
    private var lastChange = NSPasteboard.general.changeCount
    private var lastCopy: (text: String, at: Date)?
    private var task: Task<Void, Never>?
    private var pendingSince: Date?
    private var lastChangeAt: Date?

    /// 对方刚发来的那段外文（翻译回复、润色时当上下文），3 小时后不用
    private(set) var partnerText: String?
    private var partnerAt = Date.distantPast
    /// 选中回复：在别处用鼠标选中的一段（任何语言，中文也算）当成对方的话，15 分钟内有效，只在内存里
    private(set) var partnerFromSelection = false
    var recentPartnerText: String? {
        Date().timeIntervalSince(partnerAt) < (partnerFromSelection ? 15 * 60 : 3 * 3600) ? partnerText : nil
    }
    /// 刚选中 / 拷贝的对方的话（15 分钟内）：回复时照它写一封完整的客服回复（Translator.customerReply）
    var freshContext: String? { Date().timeIntervalSince(partnerAt) < 15 * 60 ? partnerText : nil }
    /// 上下文还新鲜时对方的语言：就算和正在打的一样（选中中文、打中文），也按这种语言回复
    var selectionReplyLanguage: String? { freshContext != nil ? Prefs.partnerLanguage : nil }

    /// 新选中、拷贝的太短（不到 15 个字，多半是拷一个词贴进回复里，比如「ターコイズ」）：不顶掉刚选中的一整段对话
    private func keepsFreshContext(_ text: String) -> Bool {
        text.count < 15 && (freshContext?.count ?? 0) >= 15
    }

    /// 用鼠标选中的一段记成对方的话（Prefs.selectionReply 开着时）
    func rememberSelection(_ text: String) {
        guard text.count >= 2, !keepsFreshContext(text), let lang = AppleTranslation.detect(text), TargetLanguage.find(lang) != nil else { return }
        Prefs.partnerLanguage = lang
        partnerText = text
        partnerAt = Date()
        partnerFromSelection = true
    }

    /// 两下 ⌘C 之间最多隔多久
    static let doubleCopyWindow: TimeInterval = 0.8

    /// 输入法自己拷贝的（表情包）：不当成对方发来的
    func ignoreCurrentChange() {
        lastChange = NSPasteboard.general.changeCount
        lastCopy = nil
    }

    /// 读选区时自己拷贝、还原剪贴板的这一小会儿：不算用户拷贝（不然像连按了两下 ⌘C）
    private var pausedUntil = Date.distantPast
    func pause(_ seconds: TimeInterval) { pausedUntil = Date().addingTimeInterval(seconds) }

    /// 输入法进程一启动就一直看（只比较剪贴板的计数，很省）；不管光标在不在输入框里
    func start() {
        guard timer == nil else { return }
        lastChange = NSPasteboard.general.changeCount
        let t = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func tick() {
        let pb = NSPasteboard.general
        let change = pb.changeCount
        guard change != lastChange else { return }
        if Date() < pausedUntil { lastChange = change; lastCopy = nil; lastChangeAt = nil; pendingSince = nil; return }
        let types = pb.types ?? []
        // 密码管理器拷贝的密码、临时内容：不读
        let concealed = types.contains(NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
            || types.contains(NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
        // 新系统读别的 App 拷贝的内容要用户允许：没设成「总是允许」时每读一次都会弹确认，
        // 所以平时只看「拷贝了几次」，连按两下 ⌘C 才去读内容
        let canPeek = pb.accessBehavior == .alwaysAllow
        let now = Date()
        if !canPeek {
            let jumpedNow = change - lastChange >= 2
            let doubleNow = jumpedNow || (lastChangeAt.map { now.timeIntervalSince($0) < Self.doubleCopyWindow } ?? false)
            lastChange = change
            lastChangeAt = doubleNow ? nil : now
            guard doubleNow, !concealed, Self.typeflyIsCurrent(), Prefs.clipboardMeaning else { return }
            // 稍等一下再读：第二下拷贝可能还没写完
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                guard let text = pb.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !text.isEmpty, text.count <= 1500 else { return }
                self?.handleDouble(text)
            }
            return
        }
        let raw = concealed ? nil : pb.string(forType: .string)
        // 拷贝时剪贴板先清空再写字：刚好在中间看到的是空的，下一次再看（最多等半秒；拷的是图片等就不等了）
        if raw == nil, !concealed {
            let since = pendingSince ?? Date()
            pendingSince = since
            if Date().timeIntervalSince(since) < 0.5 { return }
        }
        pendingSince = nil
        // 两下 ⌘C 落在同一次检查里：计数一下跳了 2
        let jumped = change - lastChange >= 2
        lastChange = change
        guard Self.typeflyIsCurrent() else { lastCopy = nil; return }
        guard let text = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty, text.count <= 1500
        else { lastCopy = nil; return }

        let double = jumped || (lastCopy.map { $0.text == text && now.timeIntervalSince($0.at) < Self.doubleCopyWindow } ?? false)
        lastCopy = double ? nil : (text, now)

        if double, Prefs.clipboardMeaning { handleDouble(text) } else { remember(text) }
    }

    /// 拷贝的是外文：记下对方的语言和原话（回复时 ⌃数字 接着这段话回）。
    @discardableResult func remember(_ text: String) -> (lang: String?, isNative: Bool) {
        let lang = AppleTranslation.detect(text)
        let isNative = lang == TargetLanguage.native || (lang?.hasPrefix("zh") == true && TargetLanguage.nativeIsChinese)
        if let lang, !isNative, text.count >= 2, !keepsFreshContext(text) {
            Prefs.partnerLanguage = lang
            partnerText = text
            partnerAt = Date()
            partnerFromSelection = false
        }
        return (lang, isNative)
    }

    private func handleDouble(_ text: String) {
        let r = remember(text)
        guard !r.isNative else { return }
        showMeaning(of: text, from: r.lang)
    }

    /// 鼠标正下方弹气泡（选字时鼠标就在那段字旁边）；翻译中先显示「正在翻译…」，边收边显示。
    func showMeaning(of text: String, from lang: String?, at point: NSPoint? = nil) {
        let mouse = point ?? NSEvent.mouseLocation
        let anchor = NSRect(x: mouse.x - 8, y: mouse.y - 22, width: 1, height: 22)
        let label = lang.map { Prefs.label($0) } ?? String(localized: "外文")
        let title = String(localized: "\(label)的意思")
        let native = TargetLanguage.find(Prefs.readLanguage) ?? TargetLanguage.all[0]
        BubblePanel.shared.show(title: title, text: String(localized: "正在翻译…"), near: anchor, seconds: 30)
        task?.cancel()
        task = Task { @MainActor [weak self] in
            do {
                let meaning = try await Translator().translate(text, to: native, from: lang, progress: { partial in
                    guard self?.task?.isCancelled == false, !partial.isEmpty else { return }
                    BubblePanel.shared.show(title: title, text: partial + " …", near: anchor, seconds: 30)
                })
                guard !Task.isCancelled else { return }
                // 字多就多停一会儿；点一下气泡就收起
                let seconds = min(45, max(8, Double(meaning.count) / 6))
                BubblePanel.shared.show(title: title, text: meaning, near: anchor, seconds: seconds)
            } catch {
                guard !Task.isCancelled else { return }
                BubblePanel.shared.show(title: String(localized: "看不懂这段\(label)"),
                                        text: MacErrors.message(for: error), near: anchor, seconds: 8)
            }
        }
    }

    /// 当前输入法是不是自由输入法（切到 ABC 等别的输入法时不弹）
    static func typeflyIsCurrent() -> Bool {
        guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
              let ptr = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) else { return false }
        let id = Unmanaged<CFString>.fromOpaque(ptr).takeUnretainedValue() as String
        return id.hasPrefix("com.tank.inputmethod.Typefly")
    }
}
