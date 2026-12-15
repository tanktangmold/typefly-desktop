import AppKit
import SwiftUI

/// 菜单栏输入法图标 › 设置…：从菜单栏下面弹出的面板，不是单独的窗口（不进 Dock、不会被误关在后面）。
/// 点别处、按 Esc 就收起；改了马上存（SettingsStore、钥匙串、Prefs），和 iPhone 版存在同样的地方，只是这台 Mac 自己的一份。
@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    static let shared = SettingsWindowController()
    let model = MacSettingsModel()
    private var panel: SettingsPanel?
    private var monitors: [Any] = []
    private var lastAnchor: NSPoint?

    /// anchor：点「设置」时鼠标的位置（就在菜单栏输入法图标下面）；nil = 上次的位置，没有就屏幕右上角
    func show(at anchor: NSPoint? = nil) {
        let p = panel ?? makePanel()
        panel = p
        model.reload()
        let point = anchor ?? lastAnchor ?? NSPoint(x: (NSScreen.main?.visibleFrame.maxX ?? 1440) - 280, y: NSScreen.main?.visibleFrame.maxY ?? 900)
        lastAnchor = point
        let wasVisible = p.isVisible
        place(p, near: point)
        if !wasVisible { p.alphaValue = 0 }
        p.orderFrontRegardless()
        p.makeKey()
        if !wasVisible {
            NSAnimationContext.runAnimationGroup { $0.duration = 0.16; p.animator().alphaValue = 1 }
        }
        startMonitors()
    }

    /// 「自由输入法 Typefly 设置」App 单独打开的设置进程（输入法没在跑时）：收起就退出
    var exitWhenHidden = false

    func hide() {
        stopMonitors()
        panel?.orderOut(nil)
        if exitWhenHidden { exit(0) }
    }

    var isShown: Bool { panel?.isVisible == true }

    private func makePanel() -> SettingsPanel {
        let p = SettingsPanel()
        p.delegate = self
        let host = FirstClickHostingView(rootView: MacSettingsView(m: model, close: { [weak self] in self?.hide() }))
        host.frame = p.contentView?.bounds ?? .zero
        host.autoresizingMask = [.width, .height]
        p.contentView?.addSubview(host)
        return p
    }

    /// 贴着菜单栏下面，水平对着点「设置」的地方，放不下就往屏幕里挪
    private func place(_ p: NSPanel, near point: NSPoint) {
        let screen = NSScreen.screens.first { $0.frame.contains(point) } ?? NSScreen.main
        let vf = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let size = NSSize(width: 760, height: min(680, vf.height - 16))
        let x = min(max(point.x - size.width / 2, vf.minX + 8), vf.maxX - size.width - 8)
        p.setFrame(NSRect(x: x, y: vf.maxY - 6 - size.height, width: size.width, height: size.height), display: true)
    }

    private func startMonitors() {
        stopMonitors()
        // 点到别的 App（或桌面、菜单栏）就收起
        if let g = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown], handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.hide() }
        }) { monitors.append(g) }
        // Esc 收起（正在选菜单时 Esc 由菜单自己处理）
        if let l = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] e in
            MainActor.assumeIsolated {
                guard let self, e.keyCode == 53, e.window === self.panel else { return e }
                self.hide()
                return nil
            }
        }) { monitors.append(l) }
    }

    private func stopMonitors() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
    }

    func windowDidResignKey(_ notification: Notification) { hide() }
}

/// 设置面板：无标题栏、圆角毛玻璃、阴影，不进 Dock 和 ⌘Tab，不用激活输入法进程也能打字
final class SettingsPanel: NSPanel {
    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 760, height: 680),
                   styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView], backing: .buffered, defer: false)
        isFloatingPanel = true
        level = .floating
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        let effect = NSVisualEffectView()
        effect.material = .popover
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.maskImage = Self.roundedMask(radius: 16)
        contentView = effect
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// 输入法进程没有菜单栏，⌘C / ⌘V / ⌘X / ⌘A / ⌘Z 自己转给输入框（粘贴 API Key 要用）
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if mods == .command || mods == [.command, .shift], let key = event.charactersIgnoringModifiers?.lowercased() {
            let action: Selector? = switch (key, mods.contains(.shift)) {
            case ("x", false): #selector(NSText.cut(_:))
            case ("c", false): #selector(NSText.copy(_:))
            case ("v", false): #selector(NSText.paste(_:))
            case ("a", false): #selector(NSText.selectAll(_:))
            case ("z", false): Selector(("undo:"))
            case ("z", true): Selector(("redo:"))
            default: nil
            }
            if let action, NSApp.sendAction(action, to: nil, from: self) { return true }
        }
        return super.performKeyEquivalent(with: event)
    }

    private static func roundedMask(radius: CGFloat) -> NSImage {
        let edge = radius * 2 + 1
        let img = NSImage(size: NSSize(width: edge, height: edge), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        img.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        img.resizingMode = .stretch
        return img
    }
}

/// 面板不在前台时，第一下点击也直接点到开关、按钮上
final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor
final class MacSettingsModel: ObservableObject {
    private let s = SettingsStore.shared

    @Published var provider: Provider { didSet { s.provider = provider; testResult = nil } }
    @Published var claudeKey: String { didSet { s.claudeKey = claudeKey } }
    @Published var claudeModel: String { didSet { s.claudeModel = claudeModel } }
    @Published var presetID: String {
        didSet {
            s.presetID = presetID
            presetKey = s.key(for: s.preset)
            presetModel = s.model(for: s.preset)
            presetModels = []
            modelError = nil
            loadPrice()
        }
    }
    @Published var presetKey: String { didSet { s.setKey(presetKey, for: s.preset) } }
    @Published var presetModel: String { didSet { s.setModel(presetModel, for: s.preset) } }
    @Published var customURL: String { didSet { s.customBaseURL = customURL } }
    @Published var presetModels: [String] = []
    @Published var chatgptModel: String { didSet { s.chatgptModel = chatgptModel } }
    @Published var chatgptModels: [ChatGPTClient.Model] = []
    @Published var chatgptEmail: String?
    @Published var chatgptConnected: Bool
    @Published var consent: Bool { didSet { s.aiConsent = consent } }
    @Published var tone: Tone { didSet { s.tone = tone } }
    /// 说话风格（翻译、润色都按它；以前的「语气」合进来了）
    @Published var writingStyle: WritingStyle = SettingsStore.shared.writingStyle {
        didSet { if s.writingStyle != writingStyle { s.writingStyle = writingStyle }; if tone != s.tone { tone = s.tone } }
    }
    /// 「我的风格」：贴的几段话，空一行隔开
    @Published var myStyleText = SettingsStore.shared.myStyleSamples.joined(separator: "\n\n") {
        didSet { s.myStyleSamples = myStyleText.components(separatedBy: "\n\n") }
    }
    @Published var showMyStyle = false
    @Published var clipboard: Bool { didSet { Prefs.clipboardMeaning = clipboard } }
    @Published var punctuation: Bool { didSet { Prefs.chinesePunctuation = punctuation } }
    @Published var readLanguage: String { didSet { Prefs.readLanguage = readLanguage } }
    @Published var selectionButtons: Bool { didSet { Prefs.selectionButtons = selectionButtons } }
    @Published var selectionReply = Prefs.selectionReply { didSet { Prefs.selectionReply = selectionReply } }
    // 候选条：显示哪些按钮、大小
    @Published var barTranslate = Prefs.barTranslate { didSet { Prefs.barTranslate = barTranslate } }
    @Published var barPolish = Prefs.barPolish { didSet { Prefs.barPolish = barPolish } }
    @Published var showMeaning = Prefs.showMeaning { didSet { Prefs.showMeaning = showMeaning } }
    @Published var holdToTalk = Prefs.holdToTalk { didSet { Prefs.holdToTalk = holdToTalk } }
    @Published var voiceKey = Prefs.voiceKey { didSet { Prefs.voiceKey = voiceKey } }
    @Published var screenshotOn = Prefs.screenshotOn { didSet { Prefs.screenshotOn = screenshotOn; ScreenshotHotKey.shared.register() } }
    /// 设置停在哪一页（下次打开还是这一页；TF_PAGE 给截图用）
    @Published var page = SettingsPage(rawValue: ProcessInfo.processInfo.environment["TF_PAGE"] ?? "") ?? Prefs.settingsPage {
        didSet { Prefs.settingsPage = page }
    }
    @Published var voicePolish = Prefs.voicePolish { didSet { Prefs.voicePolish = voicePolish } }
    @Published var screenshotFolder = Prefs.screenshotFolder
    func chooseScreenshotFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = screenshotFolder
        panel.prompt = String(localized: "存到这里")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Prefs.screenshotFolder = url
        screenshotFolder = url
    }
    /// 改了快捷键、勾选了语言：快捷键那几行重画
    @Published var shortcutVersion = 0
    /// 「显示翻译按钮」：「译」「润」一起开关
    var barButtons: Bool {
        get { barTranslate || barPolish }
        set { barTranslate = newValue; barPolish = newValue }
    }
    @Published var emojiCandidates = Prefs.emojiCandidates { didSet { Prefs.emojiCandidates = emojiCandidates } }
    @Published var englishWords = Prefs.englishWords { didSet { Prefs.englishWords = englishWords } }
    /// 英文拼错时空格自动纠正（和 iPhone 同一个设置）
    @Published var englishAutocorrect = SettingsStore.shared.englishAutocorrect { didSet { s.englishAutocorrect = englishAutocorrect } }
    @Published var barLanguage = Prefs.barLanguage { didSet { Prefs.barLanguage = barLanguage } }
    @Published var barSize = Prefs.barSize { didSet { Prefs.barSize = barSize } }
    @Published var axTrusted = SelectionTranslator.trusted
    /// 装完检查出的问题（没有就不显示那一节）
    @Published var problems: [Upgrade.Problem] = Upgrade.problems()
    /// 一键修复：先问一句；修完显示修了什么
    @Published var confirmRepair = false
    @Published var repairDone: [String] = []

    func refreshProblems() {
        let p = Upgrade.problems()
        if p != problems { problems = p }
    }

    func repair() {
        let r = Upgrade.repair()
        repairDone = r.done
        shortcutVersion += 1
        refreshProblems()
        // 还在跑旧版：重启输入法进程，系统下次要用时就开新版
        if r.needsRestart { DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { exit(0) } }
    }
    /// 「中 日 英」里出现哪几种
    @Published var modes: Set<String> = Set(InputMode.enabled.map(\.rawValue))

    // 用量和成本
    @Published var usagePeriod = 0 { didSet { refreshUsage() } }     // 0 今天、1 本月、2 全部
    @Published var usageRows: [AIUsage.Row] = []
    @Published var priceIn = "" { didSet { savePrice() } }
    @Published var priceOut = "" { didSet { savePrice() } }
    @Published var priceCurrency = "¥" { didSet { savePrice() } }
    private var loadingPrice = false

    @Published var working = false
    @Published var signInMessage: String?
    @Published var modelError: String?
    @Published var testResult: String?
    @Published var testFailed = false

    private var server: LoopbackServer?
    private var cancelled = false

    init() {
        provider = s.provider
        claudeKey = s.claudeKey
        claudeModel = s.claudeModel
        presetID = s.presetID
        presetKey = s.key(for: s.preset)
        presetModel = s.model(for: s.preset)
        customURL = s.customBaseURL
        chatgptModel = s.chatgptModel
        let tokens = ChatGPTAuth.load()
        chatgptConnected = tokens != nil
        chatgptEmail = tokens?.email
        consent = s.aiConsent
        tone = s.tone
        clipboard = Prefs.clipboardMeaning
        punctuation = Prefs.chinesePunctuation
        readLanguage = Prefs.readLanguage
        selectionButtons = Prefs.selectionButtons
        loadPrice()
        refreshUsage()
    }

    /// 打开面板时重新读一遍：输入法菜单里改过的开关、新的用量都对得上

    func reload() {
        if consent != s.aiConsent { consent = s.aiConsent }
        if tone != s.tone { tone = s.tone }
        if clipboard != Prefs.clipboardMeaning { clipboard = Prefs.clipboardMeaning }
        if punctuation != Prefs.chinesePunctuation { punctuation = Prefs.chinesePunctuation }
        refreshUsage()
        if readLanguage != Prefs.readLanguage { readLanguage = Prefs.readLanguage }
        if selectionButtons != Prefs.selectionButtons { selectionButtons = Prefs.selectionButtons }
        axTrusted = SelectionTranslator.trusted
        refreshProblems()
        Shortcuts.ensureKeys()           // 旧版「译成」里勾过的语言先打开，再给键
        modes = Set(InputMode.enabled.map(\.rawValue))
    }

    /// 至少留一种
    func setMode(_ mode: InputMode, _ on: Bool) {
        var list = Set(InputMode.enabled.map(\.rawValue))
        if on { list.insert(mode.rawValue) } else if list.count > 1 { list.remove(mode.rawValue) }
        Prefs.inputLanguages = InputMode.ordered.map(\.rawValue).filter { list.contains($0) }
        modes = Set(InputMode.enabled.map(\.rawValue))
        Shortcuts.ensureKeys()           // 新打开的语言拿下一个空着的 ⌃n，关掉的让出来
        shortcutVersion += 1
    }

    // MARK: 用量和成本

    func refreshUsage() {
        let cal = Calendar.current
        let since: Date? = switch usagePeriod {
        case 0: cal.startOfDay(for: Date())
        case 1: cal.date(from: cal.dateComponents([.year, .month], from: Date()))
        default: nil
        }
        usageRows = AIUsage.rows(since: since)
    }

    func resetUsage() {
        AIUsage.reset()
        refreshUsage()
    }

    private func loadPrice() {
        loadingPrice = true
        defer { loadingPrice = false }
        let p = AIUsage.customPrice(preset: presetID)
        priceIn = p.map { Self.number($0.input) } ?? ""
        priceOut = p.map { Self.number($0.output) } ?? ""
        priceCurrency = p?.currency ?? (presetID == "openai" || presetID == "xai" || presetID == "mistral"
            || presetID == "groq" || presetID == "openrouter" || presetID == "gemini" ? "$" : "¥")
    }

    private func savePrice() {
        guard !loadingPrice else { return }
        AIUsage.setCustomPrice(preset: presetID, input: Double(priceIn) ?? 0, output: Double(priceOut) ?? 0,
                               currency: priceCurrency)
        refreshUsage()
    }

    static func number(_ v: Double) -> String {
        v == v.rounded() ? String(Int(v)) : String(v)
    }

    /// 每种货币一个合计：「$0.0123 + ¥0.45」
    var totalCost: String {
        var sums: [String: Double] = [:]
        var unknown = false
        for r in usageRows {
            guard let p = AIUsage.price(for: r), let c = AIUsage.cost(of: r) else { unknown = true; continue }
            if r.service == "chatgpt" { continue }
            sums[p.currency, default: 0] += c
        }
        if !usageRows.isEmpty, usageRows.allSatisfy({ $0.service == "chatgpt" }) { return String(localized: "0（ChatGPT 订阅额度内）") }
        var parts = sums.keys.sorted().map { Self.money(sums[$0]!, $0) }
        if parts.isEmpty { parts = [usageRows.isEmpty ? "0" : ""] }
        let text = parts.filter { !$0.isEmpty }.joined(separator: " + ")
        return (text.isEmpty ? "—" : String(localized: "约 \(text)")) + (unknown ? String(localized: "（有的服务没填单价，没算进去）") : "")
    }

    static func money(_ v: Double, _ currency: String) -> String {
        if v == 0 { return currency + "0" }
        if v < 0.01 { return currency + String(format: "%.4f", v) }
        return currency + String(format: "%.2f", v)
    }

    static func tokens(_ n: Int) -> String {
        n >= 1_000_000 ? String(format: "%.2fM", Double(n) / 1_000_000)
            : n >= 10_000 ? String(format: "%.1fK", Double(n) / 1000)
            : NumberFormatter.localizedString(from: NSNumber(value: n), number: .decimal)
    }

    var preset: ProviderPreset { ProviderPreset.find(presetID) ?? ProviderPreset.all[2] }

    // MARK: ChatGPT 登录：本机开一个回调地址，用默认浏览器打开登录页

    func connectChatGPT() async {
        guard !working else { return }
        working = true
        signInMessage = String(localized: "已在浏览器打开 ChatGPT 登录页，登录并允许后回到这里…")
        defer { working = false; server?.stop(); server = nil }
        do {
            let server = LoopbackServer()
            self.server = server
            let port = try await server.start()
            let (url, pending) = ChatGPTAuth.makeAuthorization(redirectURI: "http://127.0.0.1:\(port)/auth/callback")
            let callback: URLComponents = try await withCheckedThrowingContinuation { cont in
                var resumed = false
                server.onCallback = { comps in
                    DispatchQueue.main.async {
                        guard !resumed else { return }
                        resumed = true
                        cont.resume(returning: comps)
                    }
                }
                NSWorkspace.shared.open(url)
            }
            if cancelled { cancelled = false; signInMessage = nil; return }
            SettingsWindowController.shared.show()
            signInMessage = String(localized: "正在完成连接…")
            let tokens = try await ChatGPTAuth.finish(callback: callback, pending: pending)
            chatgptConnected = true
            chatgptEmail = tokens.email
            signInMessage = nil
            await loadChatGPTModels()
        } catch {
            signInMessage = MacErrors.message(for: error)
        }
    }

    func cancelSignIn() {
        cancelled = true
        server?.onCallback?(URLComponents(string: "http://127.0.0.1/auth/callback?error=cancelled")!)
    }

    func disconnectChatGPT() async {
        await ChatGPTAuth.disconnect()
        chatgptConnected = false
        chatgptEmail = nil
        chatgptModels = []
    }

    func loadChatGPTModels() async {
        modelError = nil
        do {
            chatgptModels = try await ChatGPTClient.models()
            if !chatgptModels.contains(where: { $0.id == chatgptModel }), let first = chatgptModels.first {
                chatgptModel = first.id
            }
        } catch {
            modelError = MacErrors.message(for: error)
        }
    }

    func loadPresetModels() async {
        modelError = nil
        do {
            presetModels = try await ProviderModels.fetch(baseURL: s.openAIBaseURL, key: presetKey)
            if presetModel.isEmpty, let first = presetModels.first { presetModel = first }
        } catch {
            modelError = MacErrors.message(for: error)
        }
    }

    // MARK: 试一下

    func test() async {
        let sample = String(localized: "明天下午三点见，不见不散")
        testResult = String(localized: "正在翻译「\(sample)」…")
        testFailed = false
        let target = TargetLanguage.find(Prefs.tabOrder.first ?? "en") ?? TargetLanguage.all[0]
        do {
            let out = try await Translator().translate(sample, to: target)
            let who = s.usesAppleTranslation ? String(localized: "Mac 自带翻译") : s.modelTitle
            testResult = "\(who)：\(out)"
        } catch {
            testFailed = true
            testResult = MacErrors.message(for: error)
        }
    }


    var status: String {
        if s.usesAppleTranslation {
            return provider == .apple ? String(localized: "现在用 Mac 自带翻译") : String(localized: "这个 AI 服务还没填好，暂时用 Mac 自带翻译")
        }
        return String(localized: "现在用 \(s.modelTitle)")
    }
}

struct MacSettingsView: View {
    @ObservedObject var m: MacSettingsModel
    var close: () -> Void = {}

    var body: some View {
        VStack(spacing: 0) {
            header
            HStack(spacing: 0) {
                sidebar
                Divider()
                form
            }
        }
    }

    /// 左边一列固定的分类：点一下右边就换成那一页（记住上次停在哪一页）；最下面是 iPhone 版
    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(SettingsPage.allCases) { page in
                Button { m.page = page } label: {
                    HStack(spacing: 8) {
                        Image(systemName: page.symbol)
                            .frame(width: 18)
                            .foregroundStyle(m.page == page ? Color.white : Color.accentColor)
                        Text(page.title)
                            .foregroundStyle(m.page == page ? Color.white : Color.primary)
                        Spacer(minLength: 0)
                        if page == .help, !m.problems.isEmpty {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 7).fill(m.page == page ? Color.accentColor : Color.clear))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Spacer(minLength: 12)
            phoneCard
        }
        .padding(.horizontal, 10)
        .padding(.top, 10)
        .padding(.bottom, 12)
        .frame(width: 176)
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 26, height: 26)
            VStack(alignment: .leading, spacing: 1) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("自由输入法 Typefly · 设置").font(.headline)
                    Text("版本 \(AppInfo.version)").font(.caption).foregroundStyle(.secondary)
                }
                Text("改了马上生效 · 点别处或按 Esc 收起").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button(action: close) {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 17))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("收起"))
        }
        .padding(.horizontal, 20)
        .padding(.top, 16)
        .padding(.bottom, 4)
    }

    /// 右边：自检问题（哪一页都在最上面）+ 这一页的内容（用户 12-15：设置太长，要点一下就到）
    private var form: some View {
        Form {
            problemSection
            switch m.page {
            case .languages: languagesPage
            case .translate: translatePage
            case .voice: voicePage
            case .screenshot: screenshotPage
            case .ai: aiPage
            case .help: helpPage
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .alert("一键修复", isPresented: $m.confirmRepair) {
            Button("修复") { m.repair() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("会：翻译、润色快捷键恢复默认（你改过的键会改回去）；删掉旧版留下、已经不用的设置；译文框回到默认位置；重开按键监听；还在用旧版时重启输入法。\n不动：常用词、AI 服务和 Key、打开的输入语言、说话风格、用量记录。")
        }
    }

    @ViewBuilder private var languagesPage: some View {
            Section {
                // 开头一段讲清三件事（用户 12-14：找不到怎么添加其他语言、怎么切换；快捷键能改要写出来）
                Text("内置 \(InputMode.allCases.count) 种语言的输入法。打开右边的开关就添加这种输入法，打字时单按 Shift 轮流切换（只开一种时在它和英文字母之间换，也可以点候选条上的语言按钮）。中间的按键是「译成这种语言」的翻译快捷键，点一下再按新的键就能改。")
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                // 每行：语言、翻译快捷键、开关。打开 = 能用它打字，也能把字译成它（用户 12-14 的设计）
                ForEach(InputMode.ordered, id: \.self) { mode in
                    let on = m.modes.contains(mode.rawValue)
                    HStack {
                        Text(mode.label)
                        Spacer()
                        Group {
                            if on {
                                ShortcutField(id: mode.language, version: $m.shortcutVersion)
                            } else {
                                // 关着的：打开就能用，自动分到下一个空着的 ⌃数字
                                Text("打开后自动分键").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .frame(width: 80)
                        Toggle("", isOn: Binding(get: { on }, set: { m.setMode(mode, $0) }))
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .frame(width: 44, alignment: .trailing)
                    }
                }
                HStack {
                    Text("润色（按上面的说话风格）")
                    Spacer()
                    ShortcutField(id: "polish", version: $m.shortcutVersion).frame(width: 80)
                    Color.clear.frame(width: 44, height: 1)       // 和上面的键对齐
                }
                HStack {
                    Text("新的键要带 ⌃ ⌥ ⌘ 之一，改的时候按 ⌫ 就不用这个键；没有字可译时这些键照常给 App").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("恢复默认") { Shortcuts.reset(); m.shortcutVersion += 1 }
                }
                Toggle("英文单词联想和纠错", isOn: $m.englishWords)
                Toggle("英文自动纠错", isOn: $m.englishAutocorrect).disabled(!m.englishWords).padding(.leading, 16)
                Text("关掉联想：英文字母直接上屏，和系统英文键盘一样。开着也不会改账号、邮箱、网址：打到数字或 @ . / 这些符号时，前面的词照打的上屏，后面的字母也直接上屏到空格").font(.caption).foregroundStyle(.secondary)
            } header: {
                Text("输入语言和翻译快捷键")
            }
            .id(m.shortcutVersion)

            Section("候选条") {
                Picker("大小", selection: $m.barSize) {
                    Text("小").tag(0)
                    Text(String(localized: "barsize.medium", defaultValue: "中")).tag(1)
                    Text("大").tag(2)
                }
                .pickerStyle(.segmented)
                .fixedSize()
                Toggle("显示翻译按钮（「译」「润」）", isOn: $m.barButtons)
                Toggle("语言按钮（「中」）", isOn: $m.barLanguage)
                Toggle("候选里出表情（打「哈哈」有 😄）", isOn: $m.emojiCandidates)
                Toggle("中文标点", isOn: $m.punctuation)
                Text("按钮不显示时用快捷键翻译、润色（上面每种语言旁边写着键）；鼠标停在按钮上会显示它的快捷键").font(.caption).foregroundStyle(.secondary)
            }
    }

    @ViewBuilder private var translatePage: some View {
            Section {
                Text(String(localized: "原话：\(WritingStyle.exampleBefore)")).font(.caption).foregroundStyle(.secondary)
                ForEach(WritingStyle.builtIn + [.mine]) { style in
                    styleRow(style)
                }
                if m.showMyStyle || m.writingStyle == .mine {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("贴 3–5 段你自己写过的话（聊天、邮件都行），空一行隔开。只存在这台 Mac 上，润色、翻译时照着学口气，不学内容；输入法不会记你打过的字").font(.caption).foregroundStyle(.secondary)
                        TextEditor(text: $m.myStyleText)
                            .font(.body)
                            .frame(minHeight: 90)
                            .overlay(RoundedRectangle(cornerRadius: 6).stroke(.quaternary))
                        Button("用我的风格") { m.writingStyle = .mine }
                            .disabled(SettingsStore.shared.myStyleSamples.isEmpty)
                    }
                }
                HStack {
                    Button("试一下") { Task { await m.test() } }
                    if let r = m.testResult {
                        Text(r).foregroundStyle(m.testFailed ? .red : .primary).textSelection(.enabled)
                    }
                }
            } header: {
                Text("说话风格（翻译、润色都按它）")
            } footer: {
                Text("看例子挑一种口气。⌃` 润色时如果刚选中、拷贝过对方的话，会一起看，按场合写：闲聊就轻松，客户催货就先客气安抚、再把问的每一点答到，没有的信息用【】留给你填").font(.caption).foregroundStyle(.secondary)
            }

            Section("译完以后") {
                Toggle("译成外文后，在旁边显示它的母语意思", isOn: $m.showMeaning)
                Text("把 AI 写好的外文再翻回母语给你看（不上屏），发之前一眼看出它说了什么、语气对不对。每次多用一次 AI").font(.caption).foregroundStyle(.secondary)
            }

            Section("选中别人的字") {
                // 选中外文（日文、英文…）：译成中文；连按两下 ⌘C 看意思也用这个
                if TargetLanguage.nativeIsChinese {
                    Picker("选中外文时译成", selection: $m.readLanguage) {
                        Text("中文（简体）").tag("zh")
                        Text("中文（繁体）").tag("zh-Hant")
                    }
                    .pickerStyle(.segmented)
                    .fixedSize()
                } else {
                    LabeledContent("选中外文时译成", value: Prefs.label(TargetLanguage.native))
                }
                Toggle("选中外文连按两下 ⌘C，在鼠标旁显示中文意思", isOn: $m.clipboard)
                Toggle("在输入框里用鼠标选中文字后，旁边显示翻译、润色按钮", isOn: $m.selectionButtons)
                Toggle("选中回复：选中对方的话再打自己的意思，按对方的语言出商务 · 敬语回复", isOn: $m.selectionReply)
            }
    }

    @ViewBuilder private var voicePage: some View {
            Section {
                Toggle("语音输入", isOn: $m.holdToTalk)
                Group {
                    LabeledContent("按住哪个键说话") { VoiceKeyField(key: $m.voiceKey) }
                    if let note = m.voiceKey.note {
                        Text(note).font(.caption).foregroundStyle(.secondary)
                    }
                    if !SelectionTranslator.trusted {
                        Text("按住说话要先在「系统设置 › 隐私与安全性 › 辅助功能」里打开自由输入法 Typefly，才认得出按住和松开（没打开时只能用单个修饰键，有的 App 里没反应）。")
                            .font(.caption).foregroundStyle(.orange)
                    }
                    if m.voiceKey == .fn, VoiceKey.fnKeyBusy {
                        HStack {
                            Text("用 fn 说话前，先把「系统设置 › 键盘 › 按下 🌐 键时」改成「不执行任何操作」，不然松开时会换输入法或打开表情。")
                                .font(.caption).foregroundStyle(.orange)
                            Button("打开键盘设置") {
                                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension")!)
                            }
                        }
                    }
                    LabeledContent("识别方式") {
                        Text("Mac 自带的语音识别（在本机识别，不用下载）")
                    }
                    Text("人名、行话、同音字可能没那么准，打开下面的「AI 整理」能补上。").font(.caption).foregroundStyle(.secondary)
                    voiceLanguagesRow
                    Toggle("说完让 AI 整理一遍：去掉「嗯、呃」、停顿和重复，改掉听错的字（每次多用一次 AI）", isOn: $m.voicePolish)
                }
                .disabled(!m.holdToTalk)
            } header: {
                Text("语音输入")
            } footer: {
                Text("按住键说话，光标旁有波浪在跳，松开上屏；说完接着按 ⌃数字 就译成那种语言。声音不出这台 Mac、不存；识别的语言跟着现在打的语言（单按 Shift 换）。没有 AI 时原样上屏。第一次用会问麦克风和语音识别权限。").font(.caption).foregroundStyle(.secondary)
            }
    }

    /// 打开了的输入语言里，哪些现在就能说、哪些要先加听写语言（用户 12-15 问 11 种语言是否都支持）
    @ViewBuilder private var voiceLanguagesRow: some View {
        let on = InputMode.ordered.filter { m.modes.contains($0.rawValue) }
        let ready = on.filter { VoiceInput.onDevice($0.language) }
        let missing = on.filter { !VoiceInput.onDevice($0.language) }
        LabeledContent("能说的语言") {
            Text(ready.isEmpty ? String(localized: "还没有") : ready.map(\.shortName).joined(separator: "、"))
        }
        if !missing.isEmpty {
            HStack(alignment: .firstTextBaseline) {
                Text("\(missing.map(\.shortName).joined(separator: "、"))：要先在 系统设置 › 键盘 › 听写 › 语言 里加上，加好就能说（Mac 会下载这种语言，之后在本机识别）。")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("打开听写设置") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension")!)
                }
                .controlSize(.small)
            }
        }
    }

    @ViewBuilder private var screenshotPage: some View {
            Section {
                Toggle("截图快捷键", isOn: $m.screenshotOn)
                HStack {
                    Text("快捷键")
                    Spacer()
                    ShortcutField(id: ScreenshotHotKey.id, version: $m.shortcutVersion).frame(width: 80)
                }
                .disabled(!m.screenshotOn)
                HStack {
                    Text("保存到")
                    Spacer()
                    Text(FileManager.default.displayName(atPath: m.screenshotFolder.path)).foregroundStyle(.secondary)
                    Button("选择…") { m.chooseScreenshotFolder() }
                }
            } header: {
                Text("截图")
            } footer: {
                Text("按快捷键后拖一块（或点一下窗口），旁边的工具条能画框、箭头、画笔、写字、打马赛克、撤销，提取文字（本机识别）、翻译成「选中外文时译成」的语言，钉在屏幕上、保存或拷贝（回车 = 拷贝，Esc = 取消）。关掉快捷键后，输入法菜单里的「截图」照样能用。第一次用要在「系统设置 › 隐私与安全性 › 屏幕与系统录音」里打开自由输入法 Typefly；只在按快捷键时拍一次屏幕，截图不存、不上传。全部免费。").font(.caption).foregroundStyle(.secondary)
            }
            .id("screenshot-\(m.shortcutVersion)")      // 和上面语言那一节的 id 不能一样（一样时 Form 画错行）
    }

    @ViewBuilder private var aiPage: some View {
            Section {
                Picker("AI 服务", selection: $m.provider) {
                    Text("Mac 自带").tag(Provider.apple)
                    Text("Claude").tag(Provider.claude)
                    Text("ChatGPT 订阅").tag(Provider.chatgpt)
                    Text("其他服务商").tag(Provider.openAICompatible)
                }
                .pickerStyle(.segmented)
                providerFields
            } header: {
                Text("翻译、润色、表情包用哪个 AI")
            } footer: {
                Text(m.status).foregroundStyle(.secondary)
            }

            if m.provider != .apple {
                Section {
                    Toggle("同意把要翻译、润色的文字发给所选的 AI 服务", isOn: $m.consent)
                } footer: {
                    Text("只在你按回车翻译、选润色风格、做表情包时发送。Key 存在这台 Mac 的钥匙串里。")
                        .foregroundStyle(.secondary)
                }
            }

            usageSection
    }

    @ViewBuilder private var helpPage: some View {
            Section {
                HStack(alignment: .center) {
                    Text("新版用不了、快捷键不灵时点这里：快捷键恢复默认，删掉旧版留下的设置，重开按键监听。常用词、AI 服务和 Key、输入语言、说话风格都不动。")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("一键修复") { m.confirmRepair = true }
                }
                if !m.repairDone.isEmpty {
                    Text(m.repairDone.map { "✓ " + $0 }.joined(separator: "\n")).font(.caption)
                }
            } header: {
                Text("修复")
            }

            Section("快捷键") {
                Text("""
                选中外文连按两下 ⌘C：看中文意思
                ⌃⌥A（能改）：截图 · 画框、箭头、马赛克、提取文字、翻译、钉在屏幕上、保存
                ⌃1、⌃2…（每种语言旁边的键）：把打的这句（或刚上屏的、选中的字）译成它 · 选中字连按两下 Control：译成键号最小的另一种语言 · ⌃`：润色
                Tab / ⇧Tab：候选往后 / 往前选一个（日文就是选预测候选）· `：把这句做成表情包
                单按 Shift：轮流换打开的输入语言 · ⇧+字母：这个词打字母（iPhone）· 回车：字母原样上屏 · Esc：清掉正在打的字母
                日文：空格 分段转换 · ←→ 换一段 · ⇧←→ 这段长短 · 回车 上屏 · F6 平假名 · F7 F8 片假名 · F9 F10 字母
                """)
                .foregroundStyle(.secondary)
            }

            // 词库来源和许可（Shared/Credits.swift，和 iPhone 首页底部同一份）
            Section {
                ForEach(Credits.groups) { g in
                    Text(Credits.line(g)).font(.caption).textSelection(.enabled)
                }
                Text("来源和许可都可以点开。我们改过的词库文件和完整的许可说明在 App 包的 Resources 里。")
                    .font(.caption).foregroundStyle(.secondary)
            } header: {
                Text("词库来源")
            }
    }

    /// 一种说话风格：名字、说明、例子；点一下选中（「我的风格」点了展开贴例子的框）
    private func styleRow(_ style: WritingStyle) -> some View {
        Button {
            if style == .mine {
                m.showMyStyle = true
                if !SettingsStore.shared.myStyleSamples.isEmpty { m.writingStyle = .mine }
            } else {
                m.writingStyle = style
            }
        } label: {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: m.writingStyle == style ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(m.writingStyle == style ? Color.accentColor : .secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(style == .mine ? String(localized: "自定义：我的风格") : style.name)
                    Text(style.summary).font(.caption).foregroundStyle(.secondary)
                    if let after = style.exampleAfter {
                        Text("→ " + (style.exampleLanguage.map { String(localized: "译成\(Prefs.label($0))") + "：" } ?? "") + after)
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// iPhone 版（付费在手机上）：左栏最下面一张小卡片，扫码或点按钮去 App Store
    private var phoneCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("手机上也能这样聊").font(.callout.weight(.semibold))
            Image(nsImage: PhoneApp.qrCode)
                .interpolation(.none)
                .resizable()
                .frame(width: 92, height: 92)
                .clipShape(RoundedRectangle(cornerRadius: 6))
            Text("iPhone 版：在微信、WhatsApp、LINE 里用母语打字，直接发外文。相机扫码下载。")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("在 App Store 打开") { PhoneApp.open() }.controlSize(.small)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.05)))
    }

    /// 装完检查出的问题：只在有问题时显示，每条后面是能直接点的办法
    @ViewBuilder private var problemSection: some View {
        if !m.problems.isEmpty {
            Section {
                ForEach(m.problems, id: \.self) { p in
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        Text(p.text).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        switch p {
                        case .noAccessibility:
                            Button("去打开") { SelectionTranslator.askForPermission() }
                        case .duplicate(let path):
                            Button("在访达里显示") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
                        default:
                            EmptyView()
                        }
                    }
                }
                HStack {
                    Spacer()
                    Button("一键修复") { m.confirmRepair = true }.buttonStyle(.borderedProminent)
                }
            } header: {
                Text("要修一下")
            }
        }
    }


    private var usageSection: some View {
        Section {
            Picker("时间", selection: $m.usagePeriod) {
                Text("今天").tag(0)
                Text("本月").tag(1)
                Text("全部").tag(2)
            }
            .pickerStyle(.segmented)
            if m.usageRows.isEmpty {
                Text("还没有用过 AI 服务").foregroundStyle(.secondary)
            } else {
                ForEach(m.usageRows) { r in
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(AIUsage.serviceName(r.service)) · \(r.model)")
                            Text("\(r.requests) 次 · 输入 \(MacSettingsModel.tokens(r.input)) · 输出 \(MacSettingsModel.tokens(r.output)) tokens")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(costText(r)).monospacedDigit()
                    }
                }
                LabeledContent("估算费用合计", value: m.totalCost)
            }
            if m.provider == .openAICompatible {
                HStack {
                    Text("\(m.preset.shortName) 单价（每百万 tokens）")
                    Spacer()
                    Picker("", selection: $m.priceCurrency) {
                        Text("¥").tag("¥")
                        Text("$").tag("$")
                    }
                    .labelsHidden().pickerStyle(.segmented).frame(width: 70)
                    TextField("输入", text: $m.priceIn).frame(width: 64)
                    TextField("输出", text: $m.priceOut).frame(width: 64)
                }
            }
            Button("清空用量记录") { m.resetUsage() }
        } header: {
            Text("AI 用量和成本估算")
        } footer: {
            Text("按每次调用返回的 tokens 记账，Claude 按官方价估算，其他服务商按你填的单价。ChatGPT 订阅走套餐额度，不另外收费；Mac 自带翻译免费。实际以服务商账单为准。")
                .foregroundStyle(.secondary)
        }
        .onAppear { m.refreshUsage() }
    }

    private func costText(_ r: AIUsage.Row) -> String {
        if r.service == "chatgpt" { return String(localized: "订阅内") }
        guard let p = AIUsage.price(for: r), let c = AIUsage.cost(of: r) else { return String(localized: "未填单价") }
        return MacSettingsModel.money(c, p.currency)
    }

    @ViewBuilder private var providerFields: some View {
        switch m.provider {
        case .apple:
            Text("免费，在这台 Mac 上翻译，文字不发给任何服务商。润色、AI 画表情包要接上 AI 服务。")
                .foregroundStyle(.secondary)
        case .claude:
            SecureField("API Key", text: $m.claudeKey)
            Picker("模型", selection: $m.claudeModel) {
                ForEach(SettingsStore.claudeModels, id: \.id) { Text("\($0.name)（\($0.note)）").tag($0.id) }
            }
            Link("在 console.anthropic.com 获取 Key ›", destination: URL(string: "https://console.anthropic.com/settings/keys")!)
        case .chatgpt:
            if m.chatgptConnected {
                LabeledContent("已连接", value: m.chatgptEmail ?? String(localized: "ChatGPT 账号"))
                Picker("模型", selection: $m.chatgptModel) {
                    if m.chatgptModels.isEmpty { Text(m.chatgptModel.isEmpty ? String(localized: "正在读取…") : m.chatgptModel).tag(m.chatgptModel) }
                    ForEach(m.chatgptModels) { Text($0.name).tag($0.id) }
                }
                .task { if m.chatgptModels.isEmpty { await m.loadChatGPTModels() } }
                Button("断开 ChatGPT", role: .destructive) { Task { await m.disconnectChatGPT() } }
            } else {
                Text("用你的 ChatGPT Plus / Pro 订阅额度翻译，不用另外买 API。")
                    .foregroundStyle(.secondary)
                HStack {
                    Button(m.working ? LocalizedStringKey("等待登录…") : LocalizedStringKey("用 ChatGPT 账号登录")) { Task { await m.connectChatGPT() } }
                        .disabled(m.working)
                    if m.working { Button("取消") { m.cancelSignIn() } }
                }
            }
            if let msg = m.signInMessage { Text(msg).foregroundStyle(.secondary) }
        case .openAICompatible:
            Picker("服务商", selection: $m.presetID) {
                ForEach(ProviderPreset.all) { Text($0.displayName).tag($0.id) }
            }
            if m.preset.isCustom {
                TextField("Base URL（…/v1）", text: $m.customURL)
            }
            SecureField("API Key", text: $m.presetKey)
            HStack {
                TextField("模型", text: $m.presetModel)
                if !m.presetModels.isEmpty {
                    Picker("", selection: $m.presetModel) {
                        ForEach(m.presetModels, id: \.self) { Text($0).tag($0) }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 200)
                }
                Button("获取模型列表") { Task { await m.loadPresetModels() } }
                    .disabled(m.presetKey.isEmpty)
            }
            if let url = URL(string: m.preset.keyURL), !m.preset.keyURL.isEmpty {
                Link("获取 \(m.preset.shortName) 的 Key ›", destination: url)
            }
        }
        if let e = m.modelError { Text(e).foregroundStyle(.red) }
    }
}

/// 装好的版本号（build.sh 每次 --install 加一）：菜单最下面和设置面板标题旁都显示，用户拿来核对装没装上新版
enum AppInfo {
    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
}

/// 设置的分类（用户 12-15：设置太长，改成左边点一下就到；Windows 用同一套分类）
enum SettingsPage: String, CaseIterable, Identifiable {
    case languages, translate, voice, screenshot, ai, help
    var id: String { rawValue }
    var title: String {
        switch self {
        case .languages: String(localized: "输入语言")
        case .translate: String(localized: "翻译与润色")
        case .voice: String(localized: "语音输入")
        case .screenshot: String(localized: "截图")
        case .ai: String(localized: "AI 服务")
        case .help: String(localized: "帮助与修复")
        }
    }
    var symbol: String {
        switch self {
        case .languages: "keyboard"
        case .translate: "character.bubble"
        case .voice: "waveform"
        case .screenshot: "crop"
        case .ai: "sparkles"
        case .help: "questionmark.circle"
        }
    }
}
