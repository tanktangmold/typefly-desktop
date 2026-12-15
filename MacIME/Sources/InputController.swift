import AppKit
import Carbon
import InputMethodKit

/// 每个输入框一个 controller。
/// 平常像搜狗：打拼音，空格 / 数字上屏，Shift 切中英。
/// 翻译：按 ⌃数字（或点「译」）整句译成那种语言马上上屏（12-14 删了 Tab 先预览再回车的旧路）。
@objc(TypeflyInputController)
final class TypeflyInputController: IMKInputController {
    private let engine = PinyinEngine.shared
    private static let pageSize = 9
    private static let notFound = NSRange(location: NSNotFound, length: NSNotFound)


    private var pinyin = "" {
        didSet { if pinyin.isEmpty { lettersOnly = false } }
    }
    /// 打着拼音、假名时按了 ⇧+字母（iPhone、Mac 这种词）：这个词剩下的都是字母，不转汉字（和微软拼音、苹果拼音一样）。
    /// 字母放在 pinyin 里，候选只有它原样一个
    private var lettersOnly = false
    private var groupInput = ""                       // 这段拼音开始选词前的原样，退格时恢复
    private var picked: [PinyinEngine.Candidate] = []
    private var tokens: [PinyinEngine.Token] = []
    private var display = ""
    private var candidates: [PinyinEngine.Candidate] = []
    private var page = 0
    private var highlight = 0                         // 当前页里的第几个

    /// 日文：罗马字边打边转假名（下划线里），候选是整句、单词、平假名、片假名（JapaneseEngine）
    private var ja = Romaji.State() {
        didSet { if ja.isEmpty { jaConv = []; jaConvEdited = false; jaConvLetters = false } }
    }
    private var jaCands: [JapaneseEngine.Candidate] = []
    /// 日文分段转换（和微软、谷歌日语输入法一样）：空格把读音分成几段（文节），←→ 换段，⇧←→ 调这段长短，
    /// 候选是现在这段的，每段各自选字，回车整句上屏、接着打字也上屏。空 = 没在转换
    private struct JaSegment { var reading: String; var word: String; var picked = false }
    private var jaConv: [JaSegment] = []
    private var jaFocus = 0
    private var jaConvEdited = false
    /// F9 / F10 换成了字母：上屏时不记（下次打 きょう 不该先出 kyou）
    private var jaConvLetters = false
    /// 现在打的语言（「中 日 英」按钮、单按 Shift 换；所有输入框共用，记在设置里）
    private static var mode: InputMode {
        get { Prefs.inputMode }
        set {
            Prefs.inputMode = newValue
            if newValue != .english { Prefs.mainMode = newValue }
        }
    }
    /// 日文这次打的字母原样（换成「中」「英」时按字母重新打）；退格删了假名、选了一段以后就不知道了（nil）
    private var jaRaw: String?
    /// 俄 韩 越 泰 西 法 德 葡和英文：正在打的词（下划线里），候选是补全、纠正（WordLanguages.swift、EnglishTyping.swift）
    private var word: MacWord?
    private var wordSugs = WordSuggestions()
    /// 英文：正在打的词系统词典认为拼错了（原样上屏时不记住它）
    private var wordMisspelled = false
    /// 打到数字或 @ . / 这类符号以后：字母直接上屏，到空格为止（账号、邮箱、网址不出候选、不纠正）
    private var rawUntilSpace = false
    /// 西英法德葡：打到这些符号、数字，前面的词照打的上屏，后面的字母直接上屏到空格（和 Windows 0.7.0 一样）
    private static let rawBreak = Set("._@-/:#+=&%~")
    /// 西法德：按了 ⌥e 这类死键，等下一个字母（é）
    private var deadMark: String?
    private var wordActive: Bool { word.map { !$0.isEmpty || deadMark != nil } ?? false }
    /// 这次要译的原文是什么语言（「译成…」里不出现它）；nil = 现在的输入方式的语言
    private var source: String?
    /// English 输入：停一下才出按钮（每打一个字母就闪不好看）
    private var idleGen = 0
    /// 记住常用词（和 iPhone 一样）：刚上屏的上一个词，打下一个词时参考它、记住「它后面常接什么」
    private var lastWord: String?
    /// 日文分几段选的一句（今日は + いい天気）：选完整句也记住
    private var jaSegments: [(reading: String, word: String)] = []
    private let memory = MainMemory()

    private var target: String?                       // ⌃数字 正在译成（或译失败等回车重试）的语言；nil = 不在翻译
    private var sentence = ""                         // 翻译状态：打好的中文，还没上屏
    private var translateTask: Task<Void, Never>?        // 翻译或润色进行中
    private var busyText: String?                          // 「正在润色…」
    private var errorMessage: String?

    /// 润色：打好的字先留在下划线里（不翻译也不上屏）
    private var holding = false
    private var polishedStyle: String?               // 润好了：说话风格的名字
    private var beforePolish: String?

    /// 刚才一个词一个词上屏的这句（到上次回车为止）。按 ⌃数字 / 润色键 / ` 时拿回下划线里，整句一起翻译、润色、做表情包
    private var run = ""
    private var runEnd = NSNotFound                   // 这句结尾在文档里的位置
    private var pendingReplace: NSRange?              // 下一次显示下划线时替换掉文档里的这一段
    /// 上次按键、上屏、点鼠标后光标在哪、全文多长。听写（连按两下 Fn）打进来的字不经过输入法，
    /// 按 ⌃数字 / 润色键时一比：光标往后挪了、全文正好多了这么多，中间这段就是说进来的（Windows 的 Win+H 同一个意思）
    private var caretMark: (caret: Int, length: Int, at: Date)?

    /// 最近一次用 AI 翻译、润色的时间：5 分钟内用过，开始打下一句时就先连上 AI 服务（Translator.warmUp）
    private static var lastAIUse = Date.distantPast

    private var shiftAlone = false
    private var keyGen = 0
    // 双击 Control（选中了字 = 译成常用；和屏幕向导的 DoubleControl 同一套数：一下 ≤0.3 秒，间隔 ≤0.35 秒）
    private static var ctrlDownAt: TimeInterval = 0
    private static var ctrlFirstUpAt: TimeInterval = 0
    private static var ctrlIsDown = false
    private static var ctrlClean = false
    private static var ctrlSecond = false
    /// 屏幕向导送测试按键前发 com.typefly.guide.syntheticKeys：之后 1.5 秒里的双击 Control 不算
    static var guideSyntheticAt = Date.distantPast
    /// 「已接手」通知名（自测换成 .selftest，免得真的向导收到）
    static var claimedName = "com.typefly.doubleControl.claimed"
    private var lastCommitted: Character?
    private var openQuote = true, openSingle = true
    private weak var lastClient: AnyObject?
    /// 正在用自由输入法打字的那个（点按钮、选字时找它）
    private static weak var active: TypeflyInputController?
    /// 现在显示的是「选中文字」的按钮（鼠标选字后弹出）
    private var selectionBar = false
    /// 单按 Shift 按下的时间（Shift 当说话键时，按久了不算换语言）
    private var shiftDownAt: TimeInterval = 0

    private var composing: Bool { !pinyin.isEmpty || !picked.isEmpty || !ja.isEmpty || wordActive || target != nil || holding || !sentence.isEmpty }
    /// 打好的字放进整句（翻译、润色状态），而不是直接上屏
    private var buffering: Bool { target != nil || holding }

    // MARK: - 生命周期

    override func recognizedEvents(_ sender: Any!) -> Int {
        Int(NSEvent.EventTypeMask([.keyDown, .flagsChanged]).rawValue)
    }

    override func activateServer(_ sender: Any!) {
        super.activateServer(sender)
        lastClient = sender as AnyObject
        rawUntilSpace = false
        run = ""; runEnd = NSNotFound; pendingReplace = nil
        lastWord = nil
        if let client = sender as? IMKTextInput { noteCaret(client) }
        selectionBar = false
        StickerController.shared.cancelClose()
        Self.active = self
        Self.refreshPasswordField()                          // 换了输入框：在后台看看是不是账号、密码框
        CandidatePanel.shared.onAction = { [weak self] id in self?.perform(id) }
        Self.startSelectionWatch()
        if Self.mode == .japanese { loadJapanese() }
        if let wl = Self.mode.word { WordList.preload(wl) }
        if Self.mode == .english { EnglishWords.shared.preload() }
    }

    /// 日文词库第一次用时在后台读（约 17 MB，内存映射）；读好前候选只有平假名、片假名
    private func loadJapanese() {
        JapaneseEngine.shared.load { [weak self] in
            guard let self, !self.ja.isEmpty, let client = self.lastClient as? IMKTextInput else { return }
            self.updateJa(client)
        }
    }

    override func deactivateServer(_ sender: Any!) {
        if composing, let client = sender as? IMKTextInput { commitEverything(client) }
        CandidatePanel.shared.hide()
        // 切走窗口：意思收起。点进意思框里选字（框接过键盘）不算切走
        if !BubblePanel.shared.mouseIsInside { hideMeaning() }
        selectionBar = false
        memory.flush()
        if Self.active === self { Self.active = nil }
        StickerController.shared.closeSoon()
        super.deactivateServer(sender)
    }

    /// 鼠标点到别处等：把正在打的字上屏
    override func commitComposition(_ sender: Any!) {
        guard let client = sender as? IMKTextInput else { return }
        commitEverything(client)
    }

    // MARK: - 按键

    override func handle(_ event: NSEvent!, client sender: Any!) -> Bool {
        // 账号、密码框：所有按键原样交给 App（和系统键盘一样：不出拼音、假名，没有翻译、润色、Shift 换语言）
        if !composing, !buffering, inPasswordField() {
            CandidatePanel.shared.hide()
            return false
        }
        if event?.type == .keyDown, !composing { source = nil }
        if event?.type == .keyDown { hideMeaning() }       // 接着打字、回车发送：母语意思收起
        let handled = handleKey(event, client: sender)
        // 记下按完这个键光标在哪（交给 App 的字 App 过一会儿才打进去：再记一次）
        if event?.type == .keyDown, let client = sender as? IMKTextInput {
            noteCaret(client)
            keyGen += 1
            let gen = keyGen
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                guard let self, self.keyGen == gen else { return }
                self.noteCaret(client)
            }
        }
        // Tab、回车交给 App 后光标可能换了框（比如从账号框跳到密码框）：过一会儿在后台再看一次
        if event?.type == .keyDown, !handled, [48, 36, 76].contains(event.keyCode) { Self.refreshPasswordField(after: 0.15) }
        // 没在打拼音时按了键：选字的按钮收起；刚打的那句还在光标前就留着「译成日文」按钮，光标挪走了就收起
        if event?.type == .keyDown, let client = sender as? IMKTextInput {
            selectionBar = false
            if !composing, !handled || event.modifierFlags.contains(.command) {
                if Self.mode == .english {
                    // 英文一个字母一个字母交给 App：停 0.8 秒再出按钮
                    idleGen += 1
                    let gen = idleGen
                    if Self.active === self, errorMessage == nil { CandidatePanel.shared.hide() }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                        guard let self, self.idleGen == gen else { return }
                        self.refreshIdleBar(client)
                    }
                } else {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in self?.refreshIdleBar(client) }
                }
            }
        }
        return handled
    }

    private func handleKey(_ event: NSEvent!, client sender: Any!) -> Bool {
        guard let event, let client = sender as? IMKTextInput else { return false }
        lastClient = sender as AnyObject

        // 输入法自己的设置窗口：不打拼音（里面填的是 Key 和模型名）
        if client.bundleIdentifier() == Bundle.main.bundleIdentifier { return false }

        if event.type == .flagsChanged { return flagsChanged(event, client) }
        guard event.type == .keyDown else { return false }
        if [49, 36, 76, 48, 53].contains(event.keyCode) { rawUntilSpace = false }
        Self.ctrlClean = false                            // 按了别的键：不算双击 Control
        Self.ctrlFirstUpAt = 0
        languagesOpen = false
        shiftAlone = false

        // 表情包开着：数字、方向键、Tab 等给表情包；别的键关掉表情包，照常打字
        let sticker = StickerController.shared
        if sticker.isOpen {
            if !event.modifierFlags.intersection([.command, .control, .option]).isEmpty {
                sticker.close()
                return false
            }
            if sticker.handle(event) { return true }
        }

        // 按住右 ⌥ 说话时按了键：Esc 取消；别的键是 ⌥ 组合键，不说了、照常交给 App
        if Self.voiceState != .idle {
            let esc = event.keyCode == 53
            cancelVoice()
            if esc { return true }
        }

        // 正在翻译、润色：只认 Esc（取消）
        if translateTask != nil {
            if event.keyCode == 53 { cancelTranslation(client) }
            return true
        }

        let mods = event.modifierFlags.intersection([.command, .control, .option])
        // ⌃1…⌃9 译成第 1…9 种语言、⌃` 润色（设置里能改）：只在有东西可译时接，别的时候交给 App
        if !mods.isEmpty, let hit = Shortcuts.match(event) {
            switch hit {
            case .polish: if shortcutPolish(client) { return true }
            case .language(let code): if shortcutTranslate(to: code, client) { return true }
            }
        }
        if let wl = Self.mode.word, mods == .option, let handled = optionKey(event, wl, client) { return handled }
        // 苹果日文输入法的 ⌃J 平假名、⌃K 片假名、⌃; 半角片假名、⌃L 全角字母、⌃: 半角字母（和 F6–F10 一样）
        if mods == .control, Self.mode == .japanese, !ja.isEmpty,
           let f = ["j": 6, "k": 7, ";": 8, "l": 9, ":": 10][event.charactersIgnoringModifiers?.lowercased() ?? ""] {
            japaneseFunctionKey(f, client)
            return true
        }
        // ⌃. 中文标点 ↔ 英文标点（微软拼音、搜狗一样）
        if mods == .control, event.keyCode == 47, Self.mode == .pinyin || Self.mode == .hant {
            Prefs.chinesePunctuation.toggle()
            flash(Prefs.chinesePunctuation ? String(localized: "中文标点 。，") : String(localized: "英文标点 .,"), client)
            return true
        }
        if !mods.isEmpty {
            // 英文正在打一个词时按 ⌘V、⌘Z 这类：先把打的原样上屏，再交给 App
            if Self.mode == .english, wordActive, !buffering { finishWord(0, then: "", client) }
            return false
        }
        // 英文：字母打进正在打的词（有候选，和 iPhone、Windows 一样）；网址框（和密码、账号框一样）、别的键照原来交给 App
        if Self.mode == .english, !composing, !englishStartsWord(event) { return englishKey(event, client) }
        if Self.mode == .english, wordActive, !buffering, let handled = englishWordKey(event, client) { return handled }

        errorMessage = nil
        let chars = event.characters ?? ""
        let shift = event.modifierFlags.contains(.shift)


        // 日文 F6–F10：平假名、全角片假名、半角片假名、全角字母、半角字母（微软、谷歌、苹果日文输入法都一样）
        if Self.mode == .japanese, !ja.isEmpty, let f = [97: 6, 98: 7, 100: 8, 101: 9, 109: 10][Int(event.keyCode)] {
            japaneseFunctionKey(f, client)
            return true
        }

        // 日文分段转换中：空格换字、←→ 换段、⇧←→ 调长短；别的键先把整句上屏再照常处理
        if !jaConv.isEmpty, let handled = conversionKey(event, shift: shift, client) { return handled }

        // 俄 韩 越 泰 西 法 德 葡、英文：字母键打进正在打的词（俄文 ` 是 ё，所以要在表情包键之前）
        if let tl = Self.mode.typed, let handled = wordKey(event, tl, client) { return handled }

        // ` 键：把正在打的这句做成表情包
        if event.keyCode == 50, !shift, composing || canReclaim(client) { return makeStickers(client) }

        switch event.keyCode {
        case 36, 76:
            if enter(client) { return true }
            run = ""                                      // 回车发出去了：下一句重新算
            lastWord = nil
            return false
        case 48:
            // Tab 照原生输入法（12-14 用户删了 Tab 翻译，翻译只用 ⌃数字）：
            // 拼音、日文有候选时 Tab / ⇧Tab 在候选里往后 / 往前选（日文 = 选预测候选）；
            // 俄文等一个词一个词打的：打的原样上屏，Tab 照常给 App；没在打字：交给 App（表单里跳下一格）
            guard composing else { return false }
            if wordActive, !buffering {
                finishWord(0, then: "", client)
                return false
            }
            if !pinyin.isEmpty || !ja.isEmpty { return moveHighlight(shift ? -1 : 1, client) }
            return true
        case 49:
            // 日文没在打字时：全角空格，⇧空格 半角（和日文输入法默认一样）
            if Self.mode == .japanese, !shift, ja.isEmpty, pinyin.isEmpty, !wordActive {
                if buffering { sentence += "　"; render(client) } else { commit("　", client) }
                return true
            }
            if space(client) { return true }
            passThrough(" ", client)
            return false
        case 51:
            if backspace(client) { return true }
            if !run.isEmpty, runEnd != NSNotFound {
                runEnd -= (String(run.removeLast()) as NSString).length
            }
            return false
        case 53: return escape(client)
        case 123: return moveHighlight(-1, client)
        case 124: return moveHighlight(1, client)
        case 125, 121: return turnPage(1, client)
        case 126, 116: return turnPage(-1, client)
        default: break
        }

        guard let ch = chars.first, chars.count == 1 else { return composing }

        // 字母：拼音
        if ch.isASCII, ch.isLetter {
            if lettersOnly {                              // 这个词已经是字母了：照打的大小写接着打
                pinyin.append(ch)
                update(client)
                return true
            }
            // Caps Lock 开着、没在打字：大写字母直接给 App（和系统输入法一样）
            if !composing, event.modifierFlags.contains(.capsLock) { return false }
            if shift && !composing { return false }       // 大写字母直接打出来
            if shift, Self.mode != .english, startLetters(ch, client) { return true }
            if Self.mode == .english {                    // 英文的这句正在等翻译、润色：接着打进这句
                addWord(String(ch), client)
                return true
            }
            if Self.mode == .japanese {
                if ja.isEmpty, buffering || Date().timeIntervalSince(Self.lastAIUse) < 300 { Translator.warmUp() }
                feedJa(ch)
                updateJa(client)
                return true
            }
            if pinyin.isEmpty { groupInput = "" }
            if pinyin.isEmpty, buffering || Date().timeIntervalSince(Self.lastAIUse) < 300 { Translator.warmUp() }
            pinyin.append(Character(ch.lowercased()))
            update(client)
            return true
        }
        if Self.mode == .japanese, !ja.isEmpty, ch == "'" {      // n' = ん
            feedJa(ch)
            updateJa(client)
            return true
        }
        if Self.mode == .japanese, ch == "-" {                    // 长音
            if ja.isEmpty { jaRaw = "" }
            jaRaw?.append("-")
            ja.appendKana("ー")
            updateJa(client)
            return true
        }
        if ch == "'" && !pinyin.isEmpty {
            pinyin.append("'")
            update(client)
            return true
        }
        // 数字选词
        if let d = ch.wholeNumberValue, ch.isASCII, d >= 1, d <= 9, !pinyin.isEmpty || !ja.isEmpty {
            pickCandidate(page * Self.pageSize + d - 1, client)
            return true
        }
        // 翻页
        if !pinyin.isEmpty, "-=[]".contains(ch) {
            return turnPage(ch == "-" || ch == "[" ? -1 : 1, client)
        }
        // 日文：、。「」等跟在读音后面，一起转换（和日文输入法一样）
        if Self.mode == .japanese, !ja.isEmpty, let mark = Self.japaneseMarks[ch] {
            ja.appendKana(mark)
            jaRaw = nil
            updateJa(client)
            return true
        }
        // 标点和其他字符：先把拼音按第一个候选选完
        flushPinyin(client)
        let out = punctuation(ch, client)
        if buffering {
            beforePolish = nil; polishedStyle = nil
            sentence += out
            render(client)
            return true
        }
        if out != String(ch) {
            commit(out, client)
            return true
        }
        lastCommitted = ch
        passThrough(String(ch), client)
        return false
    }

    /// 字符交给 App 自己打（数字、英文标点）：也算在这句里
    private func passThrough(_ text: String, _ client: IMKTextInput) {
        if !run.isEmpty, runEnd != NSNotFound, client.selectedRange().location != runEnd { run = ""; runEnd = NSNotFound }
        guard !buffering, runEnd != NSNotFound || run.isEmpty else { return }
        if run.isEmpty { runEnd = client.selectedRange().location }
        guard runEnd != NSNotFound else { return }
        run += text
        runEnd += (text as NSString).length
    }

    // MARK: - 按住右 ⌥ 说话

    private enum VoiceState { case idle, pending, starting, listening, finishing }
    private static var voiceState = VoiceState.idle
    /// 自测用：按下说话键后是不是进了「等 0.25 秒」
    static var voicePending: Bool { voiceState == .pending }
    private static var voiceGen = 0
    private static var voiceTask: Task<Void, Never>?

    /// 说话键（默认右 ⌥，设置里能换右 ⌘、右 ⌃、fn）按下：按住 0.25 秒、中间没按别的才开始听；松开结束（短按什么也不做）
    private func voiceFlags(_ event: NSEvent, _ client: IMKTextInput) {
        let key = Prefs.voiceKey
        let flags = event.modifierFlags.intersection(VoiceKey.watched)
        let voiceKeyDown = event.keyCode == key.keyCode
        switch Self.voiceState {
        case .idle:
            guard key.isModifier, voiceKeyDown, flags == key.flag, Prefs.holdToTalk, translateTask == nil, !inPasswordField() else { return }
            Self.voiceState = .pending
            Self.voiceGen += 1
            let gen = Self.voiceGen
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                guard let self, Self.voiceGen == gen, Self.voiceState == .pending else { return }
                self.beginVoice(client, gen: gen)
            }
        case .pending:
            Self.voiceState = .idle                          // 松开了（短按），或者又按了别的修饰键
        case .starting:
            if !flags.contains(key.flag) { Self.voiceState = .idle; VoicePanel.shared.hide() }   // 还没开始听就松开了
        case .listening:
            if voiceKeyDown, !flags.contains(key.flag) { endVoice(client) }
        case .finishing:
            break
        }
    }

    private func beginVoice(_ client: IMKTextInput, gen: Int) {
        Self.voiceState = .starting
        if composing { commitEverything(client) }
        let language = Self.mode.language
        let caret = caretRect(client)
        Task { @MainActor [weak self] in
            if let f = await VoiceInput.ensurePermissions() {
                DebugLog.write("按住说话：没开始（权限 \(f)）")
                Self.voiceState = .idle
                VoicePanel.shared.message(VoiceInput.message(f), near: caret, seconds: 8)
                return
            }
            guard let self, Self.voiceGen == gen, Self.voiceState == .starting else { return }
            let voice = VoiceInput.shared
            do {
                try voice.start(language: language)
            } catch {
                DebugLog.write("按住说话：没开始（\(language) \(error)）")
                Self.voiceState = .idle
                VoicePanel.shared.message(VoiceInput.message(error as? VoiceInput.Failure ?? .audio), near: caret, seconds: 8)
                return
            }
            Self.voiceState = .listening
            DebugLog.write("按住说话：开始听（\(language)）")
            voice.onLevel = { VoicePanel.shared.level($0) }
            voice.onPartial = { VoicePanel.shared.partial($0) }
            VoicePanel.shared.listening(language: language, near: caret)
            _ = self
        }
    }

    /// 松开：等识别收尾 → 说完自动整理（有 AI 时）→ 上屏到原来的输入框，算「刚上屏的这句」（接着按 ⌃数字 就译）
    private func endVoice(_ client: IMKTextInput) {
        Self.voiceState = .finishing
        let gen = Self.voiceGen
        VoicePanel.shared.working(String(localized: "正在识别…"))
        MainActor.assumeIsolated { VoiceInput.shared.finish { [weak self] text in
            guard Self.voiceGen == gen, Self.voiceState == .finishing else { return }
            guard !text.isEmpty else {
                Self.voiceState = .idle
                VoicePanel.shared.message(String(localized: "没听到说话"), seconds: 1.5)
                return
            }
            guard Prefs.voicePolish else { self?.insertVoice(text, client, gen: gen); return }
            VoicePanel.shared.working(String(localized: "正在整理…"))
            Self.voiceTask = Task { @MainActor [weak self] in
                var out = text
                do { out = try await Translator().polish(text, writing: .smooth) }
                catch { DebugLog.write("说完整理没成（原样上屏）：\(error)") }
                self?.insertVoice(out, client, gen: gen)
            }
        } }
    }

    private func insertVoice(_ text: String, _ client: IMKTextInput, gen: Int) {
        guard Self.voiceGen == gen, Self.voiceState == .finishing else { return }
        Self.voiceState = .idle
        Self.voiceTask = nil
        VoicePanel.shared.hide()
        if composing { commitEverything(client) }
        commit(text, client)
    }

    private func cancelVoice() {
        Self.voiceGen += 1
        Self.voiceTask?.cancel()
        Self.voiceTask = nil
        if Self.voiceState == .listening || Self.voiceState == .finishing { MainActor.assumeIsolated { VoiceInput.shared.cancel() } }
        if Self.voiceState != .pending { VoicePanel.shared.hide() }
        Self.voiceState = .idle
    }

    // MARK: - 拿回刚上屏的这句

    private func noteCaret(_ client: IMKTextInput) {
        let sel = client.selectedRange()
        guard sel.location != NSNotFound else { caretMark = nil; return }
        caretMark = (sel.location + sel.length, client.length(), Date())
    }

    /// 听写说进来的一段（光标前、上次记下的位置之后，没有按过键）。10 分钟内、2…4000 个字、光标后面没变才算
    private func dictated(_ client: IMKTextInput) -> (range: NSRange, text: String)? {
        guard !composing, sentence.isEmpty, !buffering, let m = caretMark,
              Date().timeIntervalSince(m.at) < 600 else { return nil }
        let marked = client.markedRange()
        guard marked.location == NSNotFound || marked.length == 0 else { return nil }
        let sel = client.selectedRange()
        guard sel.location != NSNotFound, sel.length == 0 else { return nil }
        let added = sel.location - m.caret
        guard added >= 2, added <= 4000, client.length() - m.length == added else { return nil }
        let range = NSRange(location: m.caret, length: added)
        guard let text = client.attributedSubstring(from: range)?.string ?? client.string(from: range, actualRange: nil),
              (text as NSString).length == added,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return (range, text)
    }

    /// 按翻译键、润色键时：没在打字、没选中、没有刚上屏的这句，就把说进来的那段当成刚上屏的这句
    @discardableResult
    private func adoptDictation(_ client: IMKTextInput) -> String? {
        guard runRange(client) == nil, let d = dictated(client) else { return nil }
        // 开头的空格、换行不拿（只换掉说的那几句）
        let lead = d.text.prefix { $0.isWhitespace }
        let text = String(d.text.dropFirst(lead.count))
        guard !text.isEmpty else { return nil }
        run = text
        runEnd = d.range.location + d.range.length
        DebugLog.write("听写进来的 \((text as NSString).length) 个字：按快捷键拿来处理")
        return text
    }

    private func runRange(_ client: IMKTextInput) -> NSRange? {
        guard !run.isEmpty, runEnd != NSNotFound, sentence.isEmpty, !buffering else { return nil }
        let marked = client.markedRange()
        let sel = client.selectedRange()
        let caret = marked.location != NSNotFound && marked.length > 0 ? marked.location : sel.location
        let len = (run as NSString).length
        guard caret == runEnd, caret >= len, marked.length > 0 || sel.length == 0 else { return nil }
        let range = NSRange(location: caret - len, length: len)
        guard client.attributedSubstring(from: range)?.string == run else { return nil }
        return range
    }

    /// 选字就翻译：没在打字时选中了一段自己打的那种字，点「译成…」「润色」（或按 ⌃数字）就拿来翻译、润色、做表情包
    /// （和 iPhone 上选中文字再点语言一样）。打中文时有汉字就算；日文、英文输入时按语言识别：是这种语言或母语才算。
    /// 读不全选中的字就不动（不然替换时会丢字）
    private func selectedOwn(_ client: IMKTextInput) -> (range: NSRange, text: String)? {
        guard !composing else { return nil }
        let sel = client.selectedRange()
        guard sel.location != NSNotFound, sel.length > 0, sel.length <= 4000 else { return nil }
        let marked = client.markedRange()
        guard marked.location == NSNotFound || marked.length == 0 else { return nil }
        guard let text = client.attributedSubstring(from: sel)?.string ?? client.string(from: sel, actualRange: nil),
              (text as NSString).length == sel.length,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        if Self.mode == .pinyin || Self.mode == .hant {
            return text.unicodeScalars.contains(where: { $0.properties.isIdeographic }) ? (sel, text) : nil
        }
        guard let lang = AppleTranslation.detect(text), Self.isOwn(lang) else { return nil }
        return (sel, text)
    }

    /// 是自己的语言：母语，或现在打的这种（简体、繁体算一种）
    private static func isOwn(_ lang: String) -> Bool {
        let f = family(lang)
        return f == family(TargetLanguage.native) || f == family(mode.language)
    }

    private static func family(_ code: String) -> String { code.hasPrefix("zh") ? "zh" : code }

    private func canReclaim(_ client: IMKTextInput) -> Bool { selectedOwn(client) != nil || runRange(client) != nil }

    /// 现在打字的框里有选中的字（选的是自己的字，不当成对方的话）
    static func selectionInActiveField() -> Bool {
        guard let c = active, let client = c.lastClient as? IMKTextInput else { return false }
        let sel = client.selectedRange()
        return sel.location != NSNotFound && sel.length > 0
    }

    /// 选中的是外文（日文、英文…，不是母语）（选中时不出「译」按钮，看意思用 ⌃数字）。用和连按两下 ⌘C 一样的语言识别
    private func selectedForeign(_ client: IMKTextInput) -> (range: NSRange, text: String)? {
        guard !composing else { return nil }
        let sel = client.selectedRange()
        guard sel.location != NSNotFound, sel.length > 0, sel.length <= 4000 else { return nil }
        let marked = client.markedRange()
        guard marked.location == NSNotFound || marked.length == 0 else { return nil }
        guard let text = client.attributedSubstring(from: sel)?.string ?? client.string(from: sel, actualRange: nil),
              (text as NSString).length == sel.length,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let lang = AppleTranslation.detect(text) else { return nil }
        // 中文夹着片假名（「明天给您发2件ターコイズ」）常被认成日文：有汉字、没有平假名就是自己打的中文，按 ⌃数字 写成回复，不去读
        if lang == "ja", Self.mode == .pinyin || Self.mode == .hant,
           text.unicodeScalars.contains(where: { $0.properties.isIdeographic }),
           !text.unicodeScalars.contains(where: { (0x3041...0x309F).contains($0.value) }) { return nil }
        return Self.isOwn(lang) ? nil : (sel, text)
    }

    /// 把选中的中文、或刚上屏的这句放回下划线（文档里那段换成下划线），没法确认就不动
    private func reclaimRun(_ client: IMKTextInput) {
        if let s = selectedOwn(client) {
            source = Self.mode == .pinyin || Self.mode == .hant ? nil : AppleTranslation.detect(s.text)
            sentence = s.text
            pendingReplace = s.range
            run = ""
            runEnd = NSNotFound
            return
        }
        guard let range = runRange(client) else { run = ""; return }
        if client.markedRange().length > 0, client.markedRange().location != NSNotFound {
            client.setMarkedText("", selectionRange: NSRange(location: 0, length: 0), replacementRange: Self.notFound)
        }
        sentence = run
        pendingReplace = range
        run = ""
        runEnd = NSNotFound
    }

    /// 单按一下 Shift：轮流换到下一种打开的输入语言（用户 12-14 选的「Shift 轮流全部」）。
    private func flagsChanged(_ event: NSEvent, _ client: IMKTextInput) -> Bool {
        let flags = event.modifierFlags.intersection([.shift, .command, .control, .option])
        // 全局按键监听开着时由它认说话键（输入法自己收到的修饰键有的 App 不送，F 键也收不到松开）
        if !SelectionShortcut.shared.isRunning { voiceFlags(event, client) }
        if !SelectionShortcut.shared.isRunning { doubleControl(event, flags, client) }   // 全局监听开着时由它认双击
        let isShiftKey = event.keyCode == 56 || event.keyCode == 60
        if isShiftKey && flags == .shift {
            shiftAlone = true
            shiftDownAt = event.timestamp
        } else if isShiftKey && flags.isEmpty && shiftAlone {
            shiftAlone = false
            guard Date().timeIntervalSince(Self.switchedInAt) > 0.4 else { return false }
            // Shift 是说话键、按住超过 0.25 秒：是在说话，不换语言（用户 12-16 可以拿任何键当说话键）
            if Prefs.voiceKey.keyCode == event.keyCode, event.timestamp - shiftDownAt >= 0.25 { return false }
            // 单按 Shift：按「输入语言」列表的顺序换到下一种打开的，最后一种之后回到第一种。连按每一下都算。
            // 正在打的字母按新语言重新读（switchMode）。Shift+字母、Shift+方向键不是单按（中间按了别的键，shiftAlone 已经是 false）
            switchMode(to: Self.nextMode(after: Self.mode, in: InputMode.enabled), client, hint: true)
        } else {
            shiftAlone = false
        }
        return false
    }

    /// 双击 Control：选中了字（输入法自己的选区，不读 AX）就马上告诉向导「已接手」，再把选中的译成常用语言替换掉；
    /// 没选中、正在打字：什么也不做，向导照旧打开（用户 2026-12-14 定的：选中文字才翻译）
    private func doubleControl(_ event: NSEvent, _ flags: NSEvent.ModifierFlags, _ client: IMKTextInput) {
        guard event.keyCode == 59 || event.keyCode == 62 else {
            Self.ctrlClean = false; Self.ctrlFirstUpAt = 0
            return
        }
        // 屏幕向导自己送的按键（测试）不算
        // IMK 转来的 NSEvent 是重建的，读不到记号（向导 12-14 端到端测试）：再看向导刚发的「我要送按键了」通知
        if event.cgEvent?.getIntegerValueField(.eventSourceUserData) == 0x54594744 { return }
        if Date().timeIntervalSince(Self.guideSyntheticAt) < 1.5 { return }
        let t = event.timestamp
        let others = !flags.intersection([.shift, .option, .command]).isEmpty
        if flags.contains(.control) {
            guard !Self.ctrlIsDown else { return }
            Self.ctrlIsDown = true
            if !others, Self.ctrlFirstUpAt > 0, Self.ctrlClean, t - Self.ctrlFirstUpAt <= 0.35 {
                Self.ctrlFirstUpAt = 0
                Self.ctrlSecond = true
                secondControl(client)
                return
            }
            Self.ctrlDownAt = t
            Self.ctrlFirstUpAt = 0
            Self.ctrlClean = !others
        } else {
            guard Self.ctrlIsDown else { return }
            Self.ctrlIsDown = false
            if Self.ctrlSecond {
                Self.ctrlSecond = false
                Self.ctrlClean = false
                return
            }
            Self.ctrlFirstUpAt = Self.ctrlClean && t - Self.ctrlDownAt <= 0.3 ? t : 0
        }
    }

    private func secondControl(_ client: IMKTextInput) {
        // 只记长度和 App，不记字（查 Chrome 里选区读不到的问题）
        let sel = client.selectedRange(), marked = client.markedRange()
        DebugLog.write("双击 Control：\(client.bundleIdentifier() ?? "?") 选区 \(sel.location == NSNotFound ? -1 : sel.location)+\(sel.length) 下划线 \(marked.location == NSNotFound ? -1 : marked.length) 打字中 \(composing)")
        guard translateTask == nil, !composing else { return }
        guard let s = selectedAny(client) else {
            // Chrome 等网页：IMK 报的选区是空的，可辅助功能读得到（向导 12-14 测：AX 0+11，IMK 0+0）。
            // 只在这一刻、在后台读一次（不卡打字），150 ms 内读到才接手，晚了就让向导照常打开
            if sel.length == 0, marked.location == NSNotFound || marked.length == 0, SelectionTranslator.trusted,
               let app = NSWorkspace.shared.frontmostApplication {
                let start = Date()
                DispatchQueue.global(qos: .userInteractive).async { [weak self] in
                    let text = SelectionTranslator.axSelectedText(app, timeout: 0.1)
                    DispatchQueue.main.async {
                        guard let self, let text, Date().timeIntervalSince(start) < 0.14, text.count <= 4000,
                              self.translateTask == nil, !self.composing else { return }
                        DebugLog.write("双击 Control：输入法读不到选区，用辅助功能读到 \(text.count) 个字")
                        // 选区还在网页里：下划线、译文直接替换选中的（不给替换范围）
                        self.claimAndTranslate((NSRange(location: NSNotFound, length: 0), text), client)
                    }
                }
            }
            return
        }
        claimAndTranslate(s, client)
    }

    private func claimAndTranslate(_ s: (range: NSRange, text: String), _ client: IMKTextInput) {
        let src = language(of: s.text)
        guard let code = Shortcuts.favorite(for: src) else { return }
        Self.postClaimed()
        translateNow(to: code, selection: s, source: src, client)
    }

    /// 打字、选中自己的字时译成的语言：不出现原文的语言（打日文时没有「译成日文」）；
    /// 原文不是母语时（比如中文用户打日文）最后也能译成母语
    private func writeOrder() -> [String] {
        let src = Self.family(source ?? Self.mode.language)
        // 常用在最前（和 ⌃1 一样）；刚选中对方的话、对方的语言不一样：对方的语言在最前（写成回复）
        var list = Shortcuts.targets(for: src)
        if let p = ClipboardWatcher.shared.selectionReplyLanguage, TargetLanguage.find(p) != nil {
            list.removeAll { $0 == p }
            list.insert(p, at: 0)
        }
        if !list.contains(TargetLanguage.native) { list.append(TargetLanguage.native) }
        // 译成的语言不会和这段字同一种（用户 2026-12-14：打日文时出「回复对方（日文）」不对）；同一种语言想改写用润色
        return list.filter { Self.family($0) != src }
    }

    // MARK: - 可以点的按钮（不会快捷键也能用；按钮上的灰字是快捷键，用多了自然记住）

    private var polishKeyName: String { Shortcuts.key(for: "polish")?.label ?? "" }

    private func translateAction(primary: Bool) -> CandidatePanel.Action? {
        guard let code = writeOrder().first else { return nil }
        let title = targetTitle(code)
        return .init(id: "translate", title: title, shortcut: Shortcuts.key(for: code)?.label ?? "", primary: primary,
                     short: isCustomerReply(code) ? String(localized: "回复") : String(localized: "译"))
    }

    private var polishAction: CandidatePanel.Action {
        .init(id: "polish", title: String(localized: "润色"), shortcut: polishKeyName, short: String(localized: "润"))
    }

    /// 候选条上的小按钮。设置里关掉的「译」「润」不出（快捷键照样能用）
    private func actions() -> [CandidatePanel.Action] {
        actionList().filter { a in
            !(a.id == "translate" && !Prefs.barTranslate) && !(a.id == "polish" && !Prefs.barPolish)
        }
    }

    private func actionList() -> [CandidatePanel.Action] {
        let undo = beforePolish != nil ? String(localized: "改回原文") : nil
        let enter = CandidatePanel.Action(id: "enter", title: target.map(isCustomerReply) == true ? String(localized: "写成回复上屏") : String(localized: "上屏"),
                                          shortcut: String(localized: "回车"), primary: true)
        if target != nil {
            // 译失败等回车重试：回车 = 再译一次，Esc = 原文上屏
            return [enter, polishAction,
                    .init(id: "escape", title: undo ?? String(localized: "发中文"), shortcut: "Esc", short: undo == nil ? nil : String(localized: "原文"))]
        }
        if holding {
            return [enter, translateAction(primary: false),
                    .init(id: "polish", title: String(localized: "换风格"), shortcut: polishKeyName, short: String(localized: "润")),
                    undo.map { .init(id: "escape", title: $0, shortcut: "Esc", short: String(localized: "原文")) }].compactMap { $0 }
        }
        return [translateAction(primary: true), polishAction].compactMap { $0 }
    }

    /// 打完以后、选中文字时的按钮：Tab 这时交给 App（表单里跳下一格），提示里不写快捷键
    private static func clickOnly(_ list: [CandidatePanel.Action]) -> [CandidatePanel.Action] {
        list.map { .init(id: $0.id, title: $0.title, shortcut: "", primary: $0.primary, short: $0.short) }
    }

    /// 刚打完、还在光标前的这句：下面留一排按钮（点了就拿回来翻译、润色）
    private var hasRun: Bool { !run.isEmpty && runEnd != NSNotFound && !buffering && sentence.isEmpty }

    private func showIdleBar(_ client: IMKTextInput) {
        var model = CandidatePanel.Model()
        model.actions = Self.clickOnly(actions())          // 空闲时只留「译」「润」两个小按钮（这时 Tab 交给 App，只能点）
        guard !model.actions.isEmpty else {
            CandidatePanel.shared.hide()
            return
        }
        CandidatePanel.shared.show(model, at: caretRect(client))
    }

    /// 按键交给 App 以后：光标还在刚打的那句后面就留着按钮，挪走了就收起
    private func refreshIdleBar(_ client: IMKTextInput) {
        guard Self.active === self, !composing, errorMessage == nil, translateTask == nil,
              !selectionBar, !StickerController.shared.isOpen else { return }
        if hasRun, runRange(client) != nil { showIdleBar(client) } else { run = ""; CandidatePanel.shared.hide() }
    }

    /// 点了按钮或候选
    private func perform(_ id: String) {
        guard let client = lastClient as? IMKTextInput else { return }
        if translateTask != nil {
            if id == "escape" { cancelTranslation(client) }
            return
        }
        if id.hasPrefix("page:"), let step = Int(id.dropFirst(5)) {
            _ = turnPage(step, client)
            return
        }
        if id.hasPrefix("seg:"), !jaConv.isEmpty {
            switch id {
            case "seg:shorter": resizeSegment(-1, client)
            case "seg:longer": resizeSegment(1, client)
            default: if let i = Int(id.dropFirst(4)) { moveSegment(to: i, client) }
            }
            return
        }
        if id == "langnext" {                             // 候选条上的「中」：展开「中 日 英」，点一个换过去
            languagesOpen.toggle()
            if composing { renderPanel(client) } else { mouseUpElsewhere() }
            return
        }
        if id.hasPrefix("lang:"), let m = InputMode(rawValue: String(id.dropFirst(5))) {
            languagesOpen = false
            let wasSelectionBar = selectionBar
            switchMode(to: m, client)
            if wasSelectionBar { mouseUpElsewhere() }
            return
        }
        selectionBar = false
        var ok = true
        switch id {
        case "translate": ok = writeOrder().first.map { shortcutTranslate(to: $0, client) } ?? false
        case "polish": ok = shortcutPolish(client)
        case "enter": ok = enter(client)
        case "raw": commitRawLetters(client)
        case "escape": ok = escape(client)
        default:
            guard id.hasPrefix("item:"), let i = Int(id.dropFirst(5)) else { return }
            pickCandidate(i, client)
        }
        if !ok { CandidatePanel.shared.hide() }
    }

    // MARK: - 选中文字：鼠标松开后，在鼠标旁显示「译成中文」/「译成日文」按钮

    private static var mouseMonitor: Any?

    /// 刚从别的输入法切回自由输入法的时刻：这一小会儿的 Shift 多半是切换快捷键里的，不算中英切换
    private static var switchedInAt = Date.distantPast

    /// 单按 Shift 换到哪一种：打开的语言里的下一种，到头回到第一种。只开了一种：在它和英文字母之间换（和以前一样）
    static func nextMode(after current: InputMode, in enabled: [InputMode]) -> InputMode {
        var list = enabled
        if list.count < 2, !list.contains(.english) { list.append(.english) }
        guard list.count > 1 else { return current }
        guard let i = list.firstIndex(of: current) else {
            // 现在的不在列表里（比如设置里刚关掉）：回到上次用的那种
            let back = Prefs.mainMode
            return list.contains(back) && back != current ? back : list[0]
        }
        return list[(i + 1) % list.count]
    }

    private static func startSelectionWatch() {
        guard mouseMonitor == nil else { return }
        // 从别的输入法切回自由输入法：一律从中文开始（用户 2026-12-11：切回来变成一个字母一个字母的英文）
        DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String), object: nil, queue: .main
        ) { _ in
            guard ClipboardWatcher.typeflyIsCurrent() else { return }
            switchedInAt = Date()
            // 切回来时是单按 Shift 切的英文：回到上次用的（选了日文、繁体就还是它）
            if mode == .english, InputMode.enabled.contains(Prefs.mainMode), Prefs.mainMode != .english {
                mode = Prefs.mainMode
                DebugLog.write("切回自由输入法：英文改回\(mode.rawValue)")
            }
        }
        // 只看鼠标在别的 App 里松开（不用另外给权限），再问当前输入框选中了什么
        mouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseUp]) { _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { active?.mouseUpElsewhere() }
        }
    }

    private func mouseUpElsewhere() {
        guard let client = lastClient as? IMKTextInput, !composing, translateTask == nil,
              !StickerController.shared.isOpen else { return }
        noteCaret(client)                                    // 点到别处：从这里开始算说进来的字
        let mouse = NSEvent.mouseLocation
        let at = NSRect(x: mouse.x - 8, y: mouse.y - 22, width: 1, height: 22)
        var model = CandidatePanel.Model()
        // 输入框里选中自己的字：出「译成…」「润色」按钮（选中外文看意思用 ⌃数字）
        if Prefs.selectionButtons, selectedForeign(client) == nil, let own = selectedOwn(client) {
            source = Self.mode == .pinyin || Self.mode == .hant ? nil : AppleTranslation.detect(own.text)
            model.actions = Self.clickOnly(actions())
        }
        if model.actions.isEmpty {
            selectionBar = false
            refreshIdleBar(client)
        } else {
            model.languages = languageButtons()
            model.languagesOpen = languagesOpen
            selectionBar = true
            CandidatePanel.shared.show(model, at: at)
        }
    }

    private func enter(_ client: IMKTextInput) -> Bool {
        if target != nil {
            flushPinyin(client)
            startTranslation(client)
            return true
        }
        if holding {
            flushPinyin(client)
            let s = sentence
            let polished = polishedStyle != nil
            endHolding()
            if s.isEmpty { render(client) } else {
                commit(s, client)
                // 润色成的是外文（选中日文按 ⌃` 等）：也显示母语意思
                if polished, let lang = AppleTranslation.detect(s) { showMeaning(of: s, language: lang, client) }
            }
            return true
        }
        if !ja.isEmpty {                                  // 日文回车：假名原样上屏（和日文输入法一样）
            commit(ja.committed, client)
            return true
        }
        if wordActive {                                   // 俄文等回车：打的原样上屏（不纠正）
            let text = word?.text ?? ""
            word = nil; wordSugs = WordSuggestions(); deadMark = nil
            if text.isEmpty { render(client) } else { learnTyped(text); commit(text, client) }
            return true
        }
        guard !pinyin.isEmpty || !picked.isEmpty else { return false }
        // 回车：打的字母原样上屏（和搜狗一样）
        commit(out(picked.map(\.word).joined()) + pinyin.replacingOccurrences(of: "'", with: ""), client)
        return true
    }

    private func space(_ client: IMKTextInput) -> Bool {
        if wordActive {
            finishWord(nil, then: " ", client)
            return true
        }
        if !ja.isEmpty {
            if jaCands.isEmpty { commitEverything(client, raw: true) }
            else if page == 0, highlight == 0, JapaneseEngine.shared.isLoaded { startConversion(client) }
            else { pickJa(page * Self.pageSize + highlight, client) }
            return true
        }
        if !pinyin.isEmpty {
            if candidates.isEmpty { commitEverything(client, raw: true) } else { pick(page * Self.pageSize + highlight, client) }
            return true
        }
        if buffering { sentence += " "; render(client); return true }
        return false
    }

    private func backspace(_ client: IMKTextInput) -> Bool {
        if wordActive {
            if deadMark != nil { deadMark = nil } else { word?.deleteBackward() }
            if word?.isEmpty ?? true, deadMark == nil { word = nil }
            updateWord(client)
            return true
        }
        if !ja.isEmpty {
            if ja.tail.isEmpty { jaRaw = nil } else { _ = jaRaw?.popLast() }
            ja.deleteBackward()
            updateJa(client)
            return true
        }
        if !pinyin.isEmpty || !picked.isEmpty {
            if !picked.isEmpty {
                // 已经选了前半段：退回到选词之前
                pinyin = groupInput
                picked = []
                groupInput = ""
            } else {
                pinyin.removeLast()
            }
            update(client)
            return true
        }
        if buffering {
            if sentence.isEmpty { target = nil; endHolding() } else { sentence.removeLast() }
            render(client)
            return true
        }
        return false
    }

    private func escape(_ client: IMKTextInput) -> Bool {
        if wordActive {
            word = nil; deadMark = nil
            updateWord(client)
            return true
        }
        if !ja.isEmpty {
            ja = Romaji.State()
            updateJa(client)
            return true
        }
        if !pinyin.isEmpty || !picked.isEmpty {
            pinyin = ""; picked = []; groupInput = ""
            update(client)
            return true
        }
        if let original = beforePolish {
            // 润色得不满意：改回原来打的
            sentence = original
            beforePolish = nil
            polishedStyle = nil
            render(client)
            return true
        }
        if buffering {
            // 不翻译了：已经打好的中文照常上屏
            target = nil
            endHolding()
            let s = sentence
            sentence = ""
            if s.isEmpty { render(client) } else { commit(s, client) }
            return true
        }
        return false
    }

    private func endHolding() {
        holding = false
        polishedStyle = nil
        beforePolish = nil
    }

    // MARK: - 快捷键：⌃1…⌃9 翻译、⌃` 润色

    /// 输入框里选中的字（什么语言都行；读不全就不算）。快捷键、双击 Control 用
    private func selectedAny(_ client: IMKTextInput) -> (range: NSRange, text: String)? {
        guard !composing else { return nil }
        let sel = client.selectedRange()
        guard sel.location != NSNotFound, sel.length > 0, sel.length <= 4000 else { return nil }
        let marked = client.markedRange()
        guard marked.location == NSNotFound || marked.length == 0 else { return nil }
        guard let text = client.attributedSubstring(from: sel)?.string ?? client.string(from: sel, actualRange: nil),
              (text as NSString).length == sel.length,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return (sel, text)
    }

    /// 选中的字是哪种语言：打中文时有汉字、没有假名就是中文（「明天给您发2件ターコイズ」常被认成日文）
    /// spoken：听写说进来的（不管现在打哪种语言：有汉字、没有假名就是中文）
    private func language(of text: String, spoken: Bool = false) -> String {
        let hasHan = text.unicodeScalars.contains { $0.properties.isIdeographic }
        let hasKana = text.unicodeScalars.contains { (0x3041...0x30FF).contains($0.value) }
        if hasHan, !hasKana, Self.mode == .pinyin || Self.mode == .hant { return Self.mode.language }
        if spoken, hasHan, !hasKana { return Prefs.readLanguage.hasPrefix("zh-Hant") ? "zh-Hant" : "zh" }
        return AppleTranslation.detect(text) ?? Self.mode.language
    }

    /// 选中的字：放进下划线，等着译成 code（译好替换选中的）
    private func takeSelection(_ s: (range: NSRange, text: String), source lang: String) {
        source = lang
        sentence = s.text
        pendingReplace = s.range
        run = ""
        runEnd = NSNotFound
    }

    /// 语言旁边的键（⌃1 中文、⌃2 日文…）：这段字（正在打的、刚上屏的、选中的）一按就译成那种语言上屏。
    /// 按到和这段字同一种语言的键：不译（没在打字就原样交给 App；正在打字闪一下「已经是X」）
    private func shortcutTranslate(to code: String, _ client: IMKTextInput) -> Bool {
        let selection = composing || target != nil || holding ? nil : selectedAny(client)
        let spoken = !composing && selection == nil ? adoptDictation(client) : nil
        guard composing || selection != nil || runRange(client) != nil else { return false }
        // 说进来的话看字本身是哪种语言（打英文时也可能说的是中文）
        let src = selection.map { language(of: $0.text) } ?? spoken.map { language(of: $0, spoken: true) }
            ?? (composing ? source ?? Self.mode.language : Self.mode.language)
        if Shortcuts.family(code) == Shortcuts.family(src) {
            guard composing else { return false }
            flash(String(localized: "已经是\(Prefs.label(code))"), client)
            return true
        }
        translateNow(to: code, selection: selection, source: src, client)
        return true
    }

    /// 译成 code 马上上屏
    private func translateNow(to code: String, selection: (range: NSRange, text: String)?, source src: String, _ client: IMKTextInput) {
        if let selection { takeSelection(selection, source: src) }
        else if target == nil && !holding && !composing { reclaimRun(client) }
        if sentence.isEmpty && pinyin.isEmpty && picked.isEmpty && ja.isEmpty && jaConv.isEmpty && !wordActive {
            render(client)
            return
        }
        target = code
        Translator.warmUp()
        flushPinyin(client)
        startTranslation(client)
    }

    /// 按设置里选的说话风格直接润色；有对方刚说的话就一起带上，按场合写。
    /// 润好的留在下划线里，回车上屏、Esc 改回原文
    private func shortcutPolish(_ client: IMKTextInput) -> Bool {
        let selection = composing || target != nil || holding ? nil : selectedAny(client)
        if !composing, selection == nil { adoptDictation(client) }
        guard composing || selection != nil || runRange(client) != nil else { return false }
        if let selection { takeSelection(selection, source: language(of: selection.text)) }
        else if !buffering { reclaimRun(client) }
        if target == nil { holding = true }
        flushPinyin(client)
        guard !sentence.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            if target == nil { endHolding() }
            render(client)
            return true
        }
        startPolish(writing: SettingsStore.shared.writingStyle, client)
        return true
    }

    /// 设置里选的说话风格（⌃`）
    private func startPolish(writing style: WritingStyle, _ client: IMKTextInput) {
        startPolish(label: style.name, client) { text, partner, progress in
            try await Translator().polish(text, writing: style, replyingTo: partner, progress: progress)
        }
    }

    private func startPolish(label: String, _ client: IMKTextInput,
                             run: @escaping @MainActor (String, String?, ChatGPTClient.Progress?) async throws -> String) {
        let original = beforePolish ?? sentence
        let text = original.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { render(client); return }
        busyText = String(localized: "正在润色成「\(label)」…")
        render(client)
        Self.lastAIUse = Date()
        // 对方刚说的话（选中过、拷贝过的）：只在这一刻读，一起发给 AI，按场合写
        let partner = ClipboardWatcher.shared.recentPartnerText
        translateTask = Task { @MainActor [weak self] in
            do {
                // 边收边显示在候选条里；下划线里的原文等润色完再换
                let out = try await run(text, partner) { [weak self] soFar in
                    guard let self, self.translateTask != nil else { return }
                    self.busyText = soFar + " …"
                    self.renderPanel(client)
                }
                guard let self, self.translateTask != nil else { return }
                self.translateTask = nil
                self.busyText = nil
                self.beforePolish = original
                self.polishedStyle = label
                self.sentence = out
                self.render(client)
            } catch {
                guard let self, self.translateTask != nil else { return }
                self.translateTask = nil
                self.busyText = nil
                self.errorMessage = MacErrors.message(for: error)
                self.render(client)
            }
        }
    }

    // MARK: - ` 表情包

    private func makeStickers(_ client: IMKTextInput) -> Bool {
        let fromSelection = !buffering && selectedOwn(client) != nil
        if !buffering { reclaimRun(client) }
        if target == nil { holding = true }
        flushPinyin(client)
        let mood = sentence.trimmingCharacters(in: .whitespacesAndNewlines)
        let lang = target ?? Prefs.tabOrder.first ?? "en"
        let caret = caretRect(client)
        sentence = ""
        pendingReplace = nil      // 选中的、刚上屏的那段还留在文档里：别让下次打的字把它换掉
        target = nil
        endHolding()
        // 用选中的字做表情包：文档一点不动（空的下划线在有的 App 里会把选中的字换成空）
        if fromSelection { renderPanel(client) } else { render(client) }
        if !mood.isEmpty {
            StickerController.shared.open(mood: mood, targetCode: lang, caret: caret)
        }
        return true
    }

    private func moveHighlight(_ step: Int, _ client: IMKTextInput) -> Bool {
        guard !pinyin.isEmpty || !ja.isEmpty || wordActive else { return composing }
        let index = page * Self.pageSize + highlight + step
        guard index >= 0, index < candidateCount else { return true }
        page = index / Self.pageSize
        highlight = index % Self.pageSize
        render(client)
        return true
    }

    private func turnPage(_ step: Int, _ client: IMKTextInput) -> Bool {
        guard !pinyin.isEmpty || !ja.isEmpty || wordActive else { return composing }
        let pages = max(1, (candidateCount + Self.pageSize - 1) / Self.pageSize)
        let p = page + step
        guard p >= 0, p < pages else { return true }
        page = p
        highlight = 0
        render(client)
        return true
    }

    // MARK: - 选词

    private func update(_ client: IMKTextInput) {
        page = 0
        highlight = 0
        if pinyin.isEmpty {
            candidates = []; tokens = []; display = ""
            if !picked.isEmpty { finishGroup(client); return }
        } else if lettersOnly {
            candidates = [PinyinEngine.Candidate(word: pinyin, consumed: 0, key: 0, count: 0, consumesAll: true)]
            tokens = []
            display = pinyin
        } else {
            // 前面刚上屏的词（同一次输入里先选的一段，或上一次打的词）也参考，整句更准
            let context = picked.last?.word ?? lastWord
            let s = engine.suggest(pinyin, after: context)
            tokens = s.tokens
            display = s.display
            candidates = s.candidates
            if Self.mode == .hant {                       // 繁体：简体不同、转成繁体一样的只留一个
                var seen = Set<String>()
                candidates = candidates.filter { seen.insert(MainMemory.hant($0.word)).inserted }
            }
            // 第一个候选有表情：排在它后面（打「哈哈」→ 哈哈 😄 😂，和苹果、搜狗一样；空格还是上屏词）
            if Prefs.emojiCandidates, let top = candidates.first {
                let extra = EmojiWords.emojis(for: top.word).map {
                    PinyinEngine.Candidate(word: $0, consumed: top.consumed, key: 0, count: 0, consumesAll: top.consumesAll, rest: top.rest)
                }
                candidates.insert(contentsOf: extra, at: 1)
            }
        }
        render(client)
    }

    private var candidateCount: Int { wordActive ? wordSugs.items.count : ja.isEmpty ? candidates.count : jaCands.count }

    private func pickCandidate(_ index: Int, _ client: IMKTextInput) {
        if wordActive {
            finishWord(index, then: word?.language.spacesBetweenWords == true ? " " : "", keep: true, client)
        } else if !jaConv.isEmpty { pickSegment(index, client) } else if !ja.isEmpty { pickJa(index, client) } else if !pinyin.isEmpty { pick(index, client) }
    }

    /// 繁体输入：词库、记住的词都是简体，显示和上屏时转成繁体（和 iPhone 一样）
    private func out(_ w: String) -> String { Self.mode == .hant ? MainMemory.hant(w) : w }

    /// 选好的一段：翻译、润色状态加进整句，平常直接上屏
    private func addWord(_ word: String, _ client: IMKTextInput) {
        if buffering {
            sentence += word
            beforePolish = nil; polishedStyle = nil
            render(client)
        } else {
            commit(word, client)
        }
    }

    // MARK: - 日文

    private func updateJa(_ client: IMKTextInput) {
        page = 0
        highlight = 0
        let reading = ja.reading
        if ja.isEmpty { jaSegments = [] }
        jaCands = reading.isEmpty ? [] : rankJapanese(JapaneseEngine.shared.candidates(for: reading, learned: memory.japaneseLookup()), reading: reading)
        // 第一个候选有表情：排在它后面（谷歌、微软日文输入法也这样：わらい → 笑い 😄）
        if Prefs.emojiCandidates, let top = jaCands.first {
            let extra = (EmojiWords.emojis(for: top.word) + (top.word == reading ? [] : EmojiWords.emojis(for: reading)))
            var seen = Set<String>()
            jaCands.insert(contentsOf: extra.filter { seen.insert($0).inserted }.prefix(2).map {
                JapaneseEngine.Candidate(word: $0, consumed: top.consumed, fullReading: top.fullReading)
            }, at: 1)
        }
        display = ja.display
        render(client)
    }

    /// 记住的写法排前面（和 iPhone 一样）：读音完全一样时选过的排第一；选过的更长的词（あり → ありがとうございます）排在后面。
    /// 再往后是常用说法的预测（打「あり」就有「ありがとうございます」），然后才是词库的其他候选。
    /// 第一个一定是读音对得上的（空格上屏的是它）
    private func rankJapanese(_ cands: [JapaneseEngine.Candidate], reading: String) -> [JapaneseEngine.Candidate] {
        let n = reading.count
        let exact = memory.japanese(exactly: reading).map { JapaneseEngine.Candidate(word: $0, consumed: n) }
        let longer = memory.japanese(startingWith: reading).map {
            JapaneseEngine.Candidate(word: $0.word, consumed: n, fullReading: $0.reading)
        }
        let phrases = JapanesePhrases.matches(reading).map {
            $0.reading == reading ? JapaneseEngine.Candidate(word: $0.word, consumed: n)
                : JapaneseEngine.Candidate(word: $0.word, consumed: n, fullReading: $0.reading)
        }
        guard !exact.isEmpty || !longer.isEmpty || !phrases.isEmpty else { return cands }
        // 读音整个对上了常用说法（こんにちわ → こんにちは、よろしくおねがいします → よろしくお願いします）：它排第一
        let exactPhrase = phrases.filter { $0.fullReading == nil }
        let head = !exact.isEmpty ? exact : !exactPhrase.isEmpty ? exactPhrase : Array(cands.prefix(1))
        var out: [JapaneseEngine.Candidate] = []
        var seen = Set<String>()
        // 同一个写法只出一次（预测的「ありがとう」和读音对上的「ありがとう」是一个）
        for c in head + longer + phrases + cands {
            let key = c.consumed == n ? c.word : "\(c.word)#\(c.consumed)"
            if seen.insert(key).inserted { out.append(c) }
        }
        return out
    }

    /// 选了一个候选：只覆盖前一段读音时，剩下的接着选
    private func pickJa(_ index: Int, _ client: IMKTextInput) {
        guard index >= 0, index < jaCands.count else { return }
        let c = jaCands[index]
        let reading = c.fullReading ?? String(ja.reading.prefix(c.consumed))
        let emoji = EmojiWords.isEmoji(c.word)            // 表情不记进词库，也不算进整句
        if !emoji {
            memory.learnJapanese(reading: reading, word: c.word)
            memory.learnNext(after: lastWord, c.word)
            lastWord = c.word
        }
        let segments = emoji ? jaSegments : jaSegments + [(reading, c.word)]
        var rest = ja
        rest.consume(c.consumed)
        jaRaw = nil
        addWord(c.word, client)
        ja = rest
        jaSegments = segments
        if ja.isEmpty {
            // 分几段转换的一句：整句也记住
            if segments.count >= 2 {
                memory.learnJapanese(reading: segments.map(\.reading).joined(), word: segments.map(\.word).joined())
            }
            jaSegments = []
            jaCands = []; display = ""
            if buffering { render(client) }
        } else {
            updateJa(client)
        }
    }

    // MARK: - 日文分段转换

    /// 空格：整句按文节分好（くこのみ → 区 / 好み），从第一段开始改
    private func startConversion(_ client: IMKTextInput) {
        let reading = ja.committed
        var segs = JapaneseEngine.shared.segments(for: reading, learned: memory.japaneseLookup())
        // 第一个候选是选过的写法、常用说法（こんにちわ → こんにちは），和分段转换的不一样：整个一段就用它
        if reading == ja.reading, let top = jaCands.first, top.fullReading == nil, top.consumed >= reading.count,
           top.word != segs.map(\.word).joined() {
            segs = [(reading, top.word)]
        }
        guard !segs.isEmpty else { return }
        jaConv = segs.map { JaSegment(reading: $0.reading, word: $0.word) }
        jaFocus = 0
        jaConvEdited = false
        loadSegment(client)
    }

    /// 现在这段的候选（只要读音对得上这段的、或这段前一部分的词，不要预测的更长的词），选中现在的写法
    private func loadSegment(_ client: IMKTextInput) {
        let seg = jaConv[jaFocus]
        let n = seg.reading.count
        var list = rankJapanese(JapaneseEngine.shared.candidates(for: seg.reading, learned: memory.japaneseLookup()), reading: seg.reading)
            .filter { $0.fullReading == nil }
        // 文节后面接着的假名（私は 的「は」、学生です 的「です」）：前面的词换别的写法、假名照旧（渡しは、和多志は）
        let kanaTail = String(zip(seg.word.reversed(), seg.reading.reversed()).prefix { $0 == $1 }.map(\.0).reversed())
        if !kanaTail.isEmpty, kanaTail.count < n {
            let head = String(seg.reading.dropLast(kanaTail.count))
            let full = list.prefix { $0.consumed >= n }.count
            let extra = JapaneseEngine.shared.candidates(for: head, learned: memory.japaneseLookup())
                .filter { $0.consumed >= head.count && $0.fullReading == nil }
                .prefix(20)
                .map { JapaneseEngine.Candidate(word: $0.word + kanaTail, consumed: n) }
                .filter { e in !list.contains { $0.word == e.word && $0.consumed >= n } }
            list.insert(contentsOf: extra, at: full)
        }
        if !list.contains(where: { $0.word == seg.word && $0.consumed >= n }) {
            list.insert(JapaneseEngine.Candidate(word: seg.word, consumed: n), at: 0)
        }
        jaCands = list
        let i = list.firstIndex { $0.word == seg.word && $0.consumed >= n } ?? 0
        page = i / Self.pageSize
        highlight = i % Self.pageSize
        display = jaConv.map(\.word).joined()
        render(client)
    }

    /// 转换中的按键。返回 nil：不是转换用的键，整句已经上屏，照常处理这个键（和日文输入法一样，接着打字就确定）
    private func conversionKey(_ event: NSEvent, shift: Bool, _ client: IMKTextInput) -> Bool? {
        switch event.keyCode {
        case 36, 76: confirmConversion(client); return true
        case 49: stepCandidate(shift ? -1 : 1, client); return true
        case 125: stepCandidate(1, client); return true
        case 126: stepCandidate(-1, client); return true
        case 121: return turnPage(1, client)
        case 116: return turnPage(-1, client)
        case 123: if shift { resizeSegment(-1, client) } else { moveSegment(to: jaFocus - 1, client) }; return true
        case 124: if shift { resizeSegment(1, client) } else { moveSegment(to: jaFocus + 1, client) }; return true
        case 51, 53: cancelConversion(client); return true
        case 48: stepCandidate(shift ? -1 : 1, client); return true   // Tab / ⇧Tab：下一个 / 上一个候选（和日文输入法一样）
        default: break
        }
        if let chars = event.characters, chars.count == 1, let ch = chars.first,
           let d = ch.wholeNumberValue, ch.isASCII, d >= 1, d <= 9 {
            pickSegment(page * Self.pageSize + d - 1, client)
            return true
        }
        if event.keyCode == 50 { return nil }               // ` 表情包：用转换好的这句
        confirmConversion(client)
        return nil
    }

    /// 空格 / ↓：这段换成下一个写法（只在读音整段对得上的候选里转）
    private func stepCandidate(_ step: Int, _ client: IMKTextInput) {
        let n = jaConv[jaFocus].reading.count
        let full = jaCands.indices.filter { jaCands[$0].consumed >= n }
        guard !full.isEmpty else { return }
        let cur = page * Self.pageSize + highlight
        let pos = full.firstIndex(of: cur) ?? (step > 0 ? -1 : 0)
        let next = full[((pos + step) % full.count + full.count) % full.count]
        page = next / Self.pageSize
        highlight = next % Self.pageSize
        jaConv[jaFocus].word = jaCands[next].word
        jaConv[jaFocus].picked = true
        jaConvEdited = true
        display = jaConv.map(\.word).joined()
        render(client)
    }

    /// 数字、点候选：这段用它，跳到下一段；最后一段选好了整句上屏。
    /// 选的词只对得上这段前一部分（このみ 里选「この」）：这段缩短成它，剩下的读音成新的一段
    private func pickSegment(_ index: Int, _ client: IMKTextInput) {
        guard index >= 0, index < jaCands.count else { return }
        let c = jaCands[index]
        let seg = jaConv[jaFocus]
        jaConvEdited = true
        if c.consumed >= seg.reading.count {
            jaConv[jaFocus].word = c.word
            jaConv[jaFocus].picked = true
            if jaFocus == jaConv.count - 1 { confirmConversion(client); return }
        } else {
            let rest = String(seg.reading.dropFirst(c.consumed))
            jaConv[jaFocus] = JaSegment(reading: String(seg.reading.prefix(c.consumed)), word: c.word, picked: true)
            let more = JapaneseEngine.shared.segments(for: rest, learned: memory.japaneseLookup())
            jaConv.insert(contentsOf: more.map { JaSegment(reading: $0.reading, word: $0.word) }, at: jaFocus + 1)
        }
        jaFocus += 1
        loadSegment(client)
    }

    /// ←→、点某一段：换到那一段改字
    private func moveSegment(to i: Int, _ client: IMKTextInput) {
        guard i >= 0, i < jaConv.count, i != jaFocus else { return }
        jaFocus = i
        loadSegment(client)
    }

    /// ⇧←→、「◀ ▶」：这段短一个、长一个假名，后面的读音重新分段
    private func resizeSegment(_ delta: Int, _ client: IMKTextInput) {
        let rest = jaConv[jaFocus...].map(\.reading).joined()
        let len = jaConv[jaFocus].reading.count + delta
        guard len >= 1, len <= rest.count else { return }
        let head = String(rest.prefix(len))
        let tail = String(rest.dropFirst(len))
        let best = rankJapanese(JapaneseEngine.shared.candidates(for: head, learned: memory.japaneseLookup()), reading: head)
            .first { $0.consumed >= len && $0.fullReading == nil }?.word ?? head
        jaConv.removeSubrange(jaFocus...)
        jaConv.append(JaSegment(reading: head, word: best))
        if !tail.isEmpty {
            jaConv += JapaneseEngine.shared.segments(for: tail, learned: memory.japaneseLookup()).map { JaSegment(reading: $0.reading, word: $0.word) }
        }
        jaConvEdited = true
        loadSegment(client)
    }

    /// 回车、接着打字：整句上屏。记住整句，也记住自己挑过字的那几段（下次直接是它）
    private func confirmConversion(_ client: IMKTextInput) {
        let segs = jaConv
        guard !segs.isEmpty else { return }
        let text = segs.map(\.word).joined()
        if !jaConvLetters {
            for s in segs where s.picked { memory.learnJapanese(reading: s.reading, word: s.word) }
            memory.learnJapanese(reading: segs.map(\.reading).joined(), word: text)
        }
        memory.learnNext(after: lastWord, text)
        lastWord = text
        jaRaw = nil
        ja = Romaji.State()
        jaSegments = []
        jaCands = []; display = ""
        addWord(text, client)
    }

    /// 退格、Esc：不转了，回到假名接着改
    private func cancelConversion(_ client: IMKTextInput) {
        jaConv = []
        jaConvEdited = false
        updateJa(client)
    }

    /// 转换中的下划线：每段一个文节，现在这段用粗线（系统的「选中的已转换文字」样式）
    private func conversionMarkedText(prefix: String) -> (NSAttributedString, NSRange) {
        let m = NSMutableAttributedString(string: prefix, attributes: [.underlineStyle: NSUnderlineStyle.single.rawValue])
        var loc = (prefix as NSString).length
        var selected = NSRange(location: loc, length: 0)
        for (i, s) in jaConv.enumerated() {
            let r = NSRange(location: loc, length: (s.word as NSString).length)
            let style = i == jaFocus ? kTSMHiliteSelectedConvertedText : kTSMHiliteConvertedText
            var attrs: [NSAttributedString.Key: Any] = [:]
            for (k, v) in mark(forStyle: Int(style), at: r) ?? [:] {
                if let key = k as? NSAttributedString.Key { attrs[key] = v } else if let key = k as? String { attrs[NSAttributedString.Key(key)] = v }
            }
            if attrs[.underlineStyle] == nil {
                attrs[.underlineStyle] = (i == jaFocus ? NSUnderlineStyle.thick : NSUnderlineStyle.single).rawValue
            }
            attrs[.markedClauseSegment] = i + (prefix.isEmpty ? 0 : 1)
            m.append(NSAttributedString(string: s.word, attributes: attrs))
            if i == jaFocus { selected = r }
            loc += r.length
        }
        return (m, selected)
    }

    private static let japaneseMarks: [Character: String] = [
        ",": "、", ".": "。", "[": "「", "]": "」", "?": "？", "!": "！", "/": "・", "~": "〜",
        "(": "（", ")": "）", ":": "：", ";": "；",
    ]

    /// 日文正在打的字母原样（换成「中」「英」、F9 F10、点「abc …」用）：记得打的字母就用它，不然按假名拼回罗马字
    private func rawJapaneseLetters() -> String {
        if let raw = jaRaw, !raw.isEmpty { return raw }
        return ja.committed.applyingTransform(.latinToHiragana, reverse: true) ?? ja.committed
    }

    /// F6 平假名、F7 全角片假名、F8 半角片假名（转换中只换现在这段）；F9 全角字母、F10 半角字母（整句，再按换大小写）
    private func japaneseFunctionKey(_ f: Int, _ client: IMKTextInput) {
        let whole = jaConv.isEmpty || f >= 9
        let reading = whole ? ja.committed : jaConv[jaFocus].reading
        var word: String
        switch f {
        case 6: word = reading
        case 7: word = Romaji.katakana(reading)
        case 8: word = Romaji.katakana(reading).applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? Romaji.katakana(reading)
        default:
            let letters = rawJapaneseLetters().lowercased()
            let width: (String) -> String = { f == 9 ? ($0.applyingTransform(.fullwidthToHalfwidth, reverse: true) ?? $0) : $0 }
            let forms = [letters, letters.uppercased(), letters.prefix(1).uppercased() + letters.dropFirst()].map(width)
            word = forms[0]
            if jaConv.count == 1, let i = forms.firstIndex(of: jaConv[0].word) { word = forms[(i + 1) % forms.count] }
            jaConvLetters = true
        }
        if whole {
            jaConv = [JaSegment(reading: ja.committed, word: word, picked: f <= 8)]
            jaFocus = 0
        } else {
            jaConv[jaFocus].word = word
            jaConv[jaFocus].picked = true
        }
        jaConvEdited = true
        loadSegment(client)
    }

    /// ⇧+字母：这个词剩下的都打字母（打着拼音、假名，或翻译状态里接着打 iPhone 这种词）
    private func startLetters(_ ch: Character, _ client: IMKTextInput) -> Bool {
        guard Self.mode.word == nil, jaConv.isEmpty else { return false }
        var start = ""
        if !ja.isEmpty {
            start = rawJapaneseLetters()
            ja = Romaji.State(); jaCands = []; jaRaw = nil
        } else if !picked.isEmpty {
            flushPinyin(client)
        } else {
            start = pinyin.replacingOccurrences(of: "'", with: "")
        }
        pinyin = start + String(ch)
        lettersOnly = true
        update(client)
        return true
    }

    /// 「abc nihao」：打的字母原样上屏（和回车一样，日文是罗马字）
    private var rawLettersChip: String? {
        if lettersOnly || !jaConv.isEmpty { return nil }
        if !ja.isEmpty { return rawJapaneseLetters() }
        let raw = (picked.isEmpty ? pinyin : groupInput).replacingOccurrences(of: "'", with: "")
        return raw.isEmpty ? nil : raw
    }

    private func commitRawLetters(_ client: IMKTextInput) {
        guard let raw = rawLettersChip else { return }
        if !ja.isEmpty { ja = Romaji.State(); jaCands = []; jaRaw = nil }
        pinyin = ""; picked = []; groupInput = ""; candidates = []; tokens = []; display = ""
        addWord(raw, client)
    }

    private func feedJa(_ ch: Character) {
        if ja.isEmpty { jaRaw = "" }
        jaRaw?.append(Character(ch.lowercased()))
        ja.feed(ch)
    }

    // MARK: - 俄 韩 越 泰 西 法 德（一个词一个词地打）

    /// 这种语言的字母键（俄文 ЙЦУКЕН、泰文 Kedmanee、韩文两班式、越南文 Telex、西法德字母）打进正在打的词。
    /// 返回 nil：不是这里管的键（回车、空格、退格、方向键、标点等照原来的处理，标点前会先把这个词上屏）
    private func wordKey(_ event: NSEvent, _ tl: TypedLanguage, _ client: IMKTextInput) -> Bool? {
        if [36, 76, 48, 49, 51, 53, 123, 124, 125, 126, 116, 121].contains(event.keyCode) { return nil }
        guard let chars = event.characters, chars.count == 1, let ch = chars.first else { return nil }
        guard let wl = tl.wordLanguage else { return englishWordChar(ch, client) }
        let shift = event.modifierFlags.contains(.shift)
        if [.spanish, .french, .german, .portuguese].contains(wl) {
            if let handled = rawBreakKey(ch, client) { return handled }
            if rawUntilSpace, !buffering, ch.isASCII, ch.isLetter { passThrough(String(ch), client); return false }
        }
        if let out = wl.physicalKey(ch, shift: shift) {
            let isLetter = out.unicodeScalars.allSatisfy { $0.properties.isAlphabetic || $0.properties.generalCategory == .nonspacingMark }
            guard isLetter else {
                // 键位表里的标点（俄文 / 是句号，泰文 ⇧ 数字是泰文数字）：先把词上屏，再打这个符号
                flushPinyin(client)
                if buffering { sentence += String(out); beforePolish = nil; polishedStyle = nil; render(client) }
                else { commit(String(out), client) }
                return true
            }
            startWord(tl)
            var c = out
            if let mark = deadMark {
                deadMark = nil
                c = WordLanguage.accented(out, mark) ?? out
            }
            word?.add(c)
            updateWord(client)
            return true
        }
        // 数字选候选（泰文数字键是字母，上面已经处理了）
        if wordActive, wl.digitsPick, ch.isASCII, let d = ch.wholeNumberValue, d >= 1, d <= 9 {
            pickCandidate(page * Self.pageSize + d - 1, client)
            return true
        }
        // 词中间的连字符、撇号（кто-то、peut-être、aujourd'hui）
        if wordActive, deadMark == nil,
           (ch == "-" && [.russian, .spanish, .french, .german, .portuguese].contains(wl)) || (ch == "'" && [.spanish, .french, .german, .portuguese].contains(wl)) {
            word?.add(ch)
            updateWord(client)
            return true
        }
        return nil
    }

    /// 西法德葡：⌥ 死键（⌥e 再按 e = é、⌥n 再按 a = ã、⌥i 再按 o = ô，和 Mac 美式键盘一样）、⌥c = ç、⌥s = ß。不是这些就交给 App
    private func optionKey(_ event: NSEvent, _ wl: WordLanguage, _ client: IMKTextInput) -> Bool? {
        guard wl == .spanish || wl == .french || wl == .german || wl == .portuguese, translateTask == nil,
              let base = event.charactersIgnoringModifiers?.lowercased().first else { return nil }
        let shift = event.modifierFlags.contains(.shift)
        if !shift, let mark = WordLanguage.deadKey(base) {
            startWord(.word(wl))
            deadMark = mark
            updateWord(client)
            return true
        }
        if let c = WordLanguage.optionLetter(base, shift: shift) {
            startWord(.word(wl))
            deadMark = nil
            word?.add(c)
            updateWord(client)
            return true
        }
        return nil
    }

    private func startWord(_ tl: TypedLanguage) {
        if word == nil || word?.language != tl {
            word = MacWord(tl)
            if buffering || Date().timeIntervalSince(Self.lastAIUse) < 300 { Translator.warmUp() }
        }
    }

    /// 正在打的词变了：重新出候选。会自动纠正时，纠正的那个是高亮的（空格上屏它）
    private func updateWord(_ client: IMKTextInput) {
        page = 0
        highlight = 0
        let text = word?.text ?? ""
        wordMisspelled = false
        if let w = word, !text.isEmpty {
            if let wl = w.language.wordLanguage {
                wordSugs = WordSuggester.suggest(text, wl, remembered: memory.words(wl.code))
            } else {
                let r = EnglishSuggester.suggest(text, learned: memory.englishCompletions(prefix: text),
                                                 userKnows: memory.englishCount(text) > 0,
                                                 autocorrect: SettingsStore.shared.englishAutocorrect)
                wordSugs = r.suggestions
                wordMisspelled = r.misspelled
            }
            if let c = wordSugs.correction, let i = wordSugs.items.firstIndex(of: c) {
                page = i / Self.pageSize
                highlight = i % Self.pageSize
            }
        } else {
            wordSugs = WordSuggestions()
        }
        let glyph: [String: String] = ["\u{301}": "´", "\u{300}": "`", "\u{302}": "ˆ", "\u{308}": "¨", "\u{303}": "˜"]
        display = text + (deadMark.flatMap { glyph[$0] } ?? "")
        render(client)
    }

    /// 正在打的词上屏：index 是选的候选（nil = 高亮的那个，会纠正时就是纠正；0 = 打的原样），then 是后面接的（空格）。
    /// keep：是自己点、按数字选的（英文选了拼错的原样也记住，以后不再纠正它）
    private func finishWord(_ index: Int?, then: String, keep: Bool = false, learn: Bool = true, _ client: IMKTextInput) {
        guard let w = word else { return }
        let text = w.text
        let items = wordSugs.items
        let i = index ?? (page * Self.pageSize + highlight)
        let chosen = text.isEmpty ? "" : (i >= 0 && i < items.count ? items[i] : text)
        let replacing = wordSugs.replacing
        // 英文拼错的词原样上屏（回车、标点、Tab）：不记住，下次照样纠正
        let skipLearning = w.language == .english && wordMisspelled && chosen == text && !keep
        word = nil; wordSugs = WordSuggestions(); deadMark = nil; display = ""; wordMisspelled = false
        // 泰文候选只换最后一个词：记住换上去的那个词
        // 按 Unicode 字符算（泰文按字形算会把元音、声调和前一个字母算在一起）
        let hs = text.unicodeScalars.count >= replacing.unicodeScalars.count
            ? Array(text.unicodeScalars.dropLast(replacing.unicodeScalars.count)) : []
        if !chosen.isEmpty, !skipLearning, learn {
            let learned = chosen.unicodeScalars.starts(with: hs) ? String(chosen.unicodeScalars.dropFirst(hs.count)) : chosen
            learnTyped(learned, language: w.language)
        }
        let out = chosen + then
        if out.isEmpty { render(client) } else { addWord(out, client) }
    }

    /// 记住打的词（下次排在前面、不再被纠正）
    private func learnTyped(_ w: String, language: TypedLanguage? = nil) {
        guard let tl = language ?? Self.mode.typed else { return }
        let last = (buffering ? sentence : run).trimmingCharacters(in: .whitespaces).last
        let atStart = last == nil || ".!?…\n".contains(last!)
        for part in w.split(separator: " ") where !part.isEmpty {
            if tl == .english {
                memory.learnEnglish(String(part), atSentenceStart: atStart)
            } else {
                memory.learnWord(String(part), language: tl.code, atSentenceStart: atStart)
            }
        }
    }

    /// 「中 日 英」按钮：设置里打开了两种以上才出现
    /// 点了候选条上的「中」：展开成「中 日 英」（按键、选好一种就收起）
    private var languagesOpen = false

    private func languageButtons() -> [CandidatePanel.Language] {
        var list = InputMode.enabled
        if Self.mode == .english, !list.contains(.english) { list.append(.english) }
        guard list.count > 1, Prefs.barLanguage else { return [] }
        return list.map { .init(id: "lang:\($0.rawValue)", title: $0.short, selected: $0 == Self.mode) }
    }

    /// 换输入语言（点「中 日 英」、单按 Shift、菜单）。正在打的字母按新的语言重新打：
    /// 拼音字母 → 罗马字转假名；→ 英文就是字母原样；日文退格、选过一段后不知道原来的字母，就把假名先上屏
    private func switchMode(to m: InputMode, _ client: IMKTextInput, hint: Bool = false) {
        guard m != Self.mode else { return }
        if !jaConv.isEmpty { confirmConversion(client) }
        var letters: String?
        var leftover: String?
        if !pinyin.isEmpty || !picked.isEmpty {
            letters = picked.isEmpty ? pinyin : groupInput
            letters = letters?.replacingOccurrences(of: "'", with: "")
            pinyin = ""; picked = []; groupInput = ""; candidates = []; tokens = []; display = ""
        } else if !ja.isEmpty {
            if let raw = jaRaw, !raw.isEmpty { letters = raw } else { leftover = ja.committed }
            ja = Romaji.State(); jaCands = []; jaSegments = []; jaRaw = nil; display = ""
        } else if wordActive {
            // 俄文等正在打的词：照打的样子上屏
            leftover = word?.text
            word = nil; wordSugs = WordSuggestions(); deadMark = nil; display = ""
        }
        Self.mode = m
        rawUntilSpace = false
        if m == .japanese { loadJapanese() }
        if let wl = m.word { WordList.preload(wl) }
        if m == .english { EnglishWords.shared.preload() }
        DebugLog.write("输入语言 → \(m.rawValue)")
        if let leftover { addWord(leftover, client) }
        if let letters, !letters.isEmpty {
            switch m {
            case .english:
                // 拼音字母接着当英文单词打（有候选）
                var w = MacWord(.english)
                for ch in letters { w.add(ch) }
                word = w
                updateWord(client)
            case .japanese:
                for ch in letters { feedJa(ch) }
                updateJa(client)
            case .pinyin, .hant:
                pinyin = letters
                update(client)
            default:
                // 拼音字母按新语言的键位重新打（ghbdtn → привет）
                guard let wl = m.word else { break }
                var w = MacWord(.word(wl))
                for ch in letters { if let o = wl.physicalKey(ch, shift: false) { w.add(o) } }
                word = w
                updateWord(client)
            }
        } else if composing {
            render(client)
        } else if CandidatePanel.shared.isVisible, !selectionBar {
            if hasRun { showIdleBar(client) } else { CandidatePanel.shared.hide() }
        }
        // 光标旁短暂显示换到了哪种（单按 Shift 每一下都显示，连按只更新这一个）。用单独的小框，不顶掉翻译后的母语意思
        if hint || (!composing && !CandidatePanel.shared.isVisible) {
            var at = caretRect(client)
            // 候选条开着（打到一半换）：放到光标上面，不挡候选
            if CandidatePanel.shared.isVisible { at = NSRect(x: at.minX, y: at.maxY + 46, width: at.width, height: 0) }
            BubblePanel.hint.show(title: "", text: hint ? m.name : m.short, near: at, seconds: hint ? 0.9 : 0.7)
        }
    }

    /// 英文：这个键开始打一个新词（字母）。网址框里字母照原来直接交给 App（不出候选、不纠正）
    private func englishStartsWord(_ event: NSEvent) -> Bool {
        guard Prefs.englishWords, !rawUntilSpace,
              let chars = event.characters, chars.count == 1, let ch = chars.first, ch.isASCII, ch.isLetter else { return false }
        return !inPlainField()
    }

    /// 英文正在打的词里的键：字母（大小写照打的）、词中间的撇号和连字符（don't、e-mail），数字 1–9 选候选。
    /// 返回 nil：不是这里管的键（空格上屏、标点先把词原样上屏，照原来处理）
    private func englishWordChar(_ ch: Character, _ client: IMKTextInput) -> Bool? {
        if let handled = rawBreakKey(ch, client) { return handled }
        // , ! ? ; 前面拼错的词照「英文自动纠错」纠正（和空格一样），再打这个标点
        if !buffering, wordActive, ",!?;".contains(ch) { finishWord(nil, then: "", client) }
        if ch.isASCII, ch.isLetter {
            startWord(.english)
            word?.add(ch)
            updateWord(client)
            return true
        }
        guard wordActive else { return nil }
        if ch == "'", let last = word?.text.last, last.isLetter {
            word?.add(ch)
            updateWord(client)
            return true
        }
        return nil
    }

    /// 账号、邮箱、网址（西英法德葡）：打到数字或 @ . / 这类符号，正在打的词照打的上屏（不纠正、不记住），
    /// 这个符号交给 App，后面的字母也直接上屏到空格。数字不再选候选（tank123 不会变成 tank 23）。nil：不是这里管的键
    private func rawBreakKey(_ ch: Character, _ client: IMKTextInput) -> Bool? {
        guard !buffering, ch.isASCII, ch.isNumber || Self.rawBreak.contains(ch) else { return nil }
        if wordActive { finishWord(0, then: "", learn: false, client) }
        rawUntilSpace = true
        lastCommitted = ch
        passThrough(String(ch), client)
        return false
    }

    /// 英文正在打一个词（不在翻译、润色里）：回车、Tab、Esc、` 先把打的原样上屏，再照原来的交给 App
    /// （回车发出去、换行，Tab 跳到下一格，` 照打出来）；Esc 只收起候选。返回 nil：不是这几个键
    private func englishWordKey(_ event: NSEvent, _ client: IMKTextInput) -> Bool? {
        let shift = event.modifierFlags.contains(.shift)
        switch event.keyCode {
        case 36, 76:
            finishWord(0, then: "", client)
            run = ""; lastWord = nil
            return false
        case 48:
            finishWord(0, then: "", client)
            return false
        case 53:
            finishWord(0, then: "", client)
            return true
        case 50 where !shift:
            finishWord(0, then: "", client)
            let ch = event.characters ?? "`"
            lastCommitted = ch.last
            passThrough(ch, client)
            return false
        default:
            return nil
        }
    }

    /// English 输入：字母原样交给 App，但记下打的这句（停一下就出「译成中文」「润色」按钮）
    private func englishKey(_ event: NSEvent, _ client: IMKTextInput) -> Bool {
        switch event.keyCode {
        case 36, 76: run = ""; lastWord = nil; return false
        case 51:
            if !run.isEmpty, runEnd != NSNotFound { runEnd -= (String(run.removeLast()) as NSString).length }
            return false
        case 48, 53: return false
        default: break
        }
        if let chars = event.characters, chars.count == 1, let ch = chars.first, !ch.isNewline,
           ch.unicodeScalars.allSatisfy({ $0.value >= 0x20 && $0.value != 0x7F && !(0xF700...0xF8FF).contains($0.value) }) {
            if ch.isASCII, ch.isNumber || Self.rawBreak.contains(ch) { rawUntilSpace = true }
            passThrough(String(ch), client)
        }
        return false
    }

    private func pick(_ index: Int, _ client: IMKTextInput) {
        guard index >= 0, index < candidates.count else { return }
        let c = candidates[index]
        if lettersOnly {                                  // 字母原样：不记进拼音词库
            picked.append(c)
            pinyin = ""
            finishGroup(client)
            return
        }
        if picked.isEmpty { groupInput = pinyin }
        if !EmojiWords.isEmoji(c.word) {                 // 表情不记进词库
            engine.learn(c)
            memory.learnNext(after: lastWord, c.word)
            lastWord = c.word
        }
        picked.append(c)
        pinyin = c.consumesAll ? "" : (c.rest ?? engine.remaining(pinyin, afterTokens: c.consumed, tokens: tokens))
        update(client)
    }

    /// 一段拼音选完：平常直接上屏，翻译状态加进整句
    private func finishGroup(_ client: IMKTextInput) {
        let word = out(picked.map(\.word).joined())
        if picked.count > 1, !picked.contains(where: { EmojiWords.isEmoji($0.word) }) { engine.learnPhrase(picked) }
        picked = []
        groupInput = ""
        candidates = []; tokens = []; display = ""
        if buffering {
            sentence += word
            beforePolish = nil; polishedStyle = nil      // 润色完又接着打：就用润色后的
            render(client)
        } else {
            commit(word, client)
        }
    }

    /// 拼音还没选完时按第一个候选选完（打标点、回车翻译时）
    private func flushPinyin(_ client: IMKTextInput) {
        // 英文：标点前的词原样上屏（网址、邮箱里的 gogle.com 不会被改）；别的语言上屏高亮的
        if wordActive { finishWord(word?.language == .english ? 0 : nil, then: "", client) }
        if !jaConv.isEmpty { confirmConversion(client) }
        var jaCount = 0
        while !ja.isEmpty, !jaCands.isEmpty, jaCount < 12 {
            pickJa(0, client)
            jaCount += 1
        }
        if !ja.isEmpty {
            let kana = ja.committed
            ja = Romaji.State(); jaCands = []; display = ""
            addWord(kana, client)
        }
        var guardCount = 0
        while !pinyin.isEmpty, !candidates.isEmpty, guardCount < 12 {
            pick(0, client)
            guardCount += 1
        }
        if !pinyin.isEmpty {
            // 没有候选：字母原样
            let raw = pinyin.replacingOccurrences(of: "'", with: "")
            pinyin = ""
            picked.append(PinyinEngine.Candidate(word: raw, consumed: 0, key: 0, count: 0, consumesAll: true))
            finishGroup(client)
        } else if !picked.isEmpty {
            finishGroup(client)
        }
    }

    private func commitEverything(_ client: IMKTextInput, raw: Bool = false) {
        cancelTranslation(client, rerender: false)
        var text = sentence + out(picked.map(\.word).joined())
        if wordActive {
            text += word?.text ?? ""
            word = nil; wordSugs = WordSuggestions(); deadMark = nil
        } else if !jaConv.isEmpty {
            text += jaConv.map(\.word).joined()
            ja = Romaji.State(); jaCands = []
        } else if !ja.isEmpty {
            let first = jaCands.first
            text += !raw && first != nil && first!.consumed >= ja.reading.count ? first!.word : ja.committed
            ja = Romaji.State(); jaCands = []
        } else if raw || candidates.isEmpty {
            text += pinyin.replacingOccurrences(of: "'", with: "")
        } else if let first = candidates.first, !pinyin.isEmpty {
            text += first.consumesAll || first.consumed >= tokens.count ? out(first.word) : pinyin.replacingOccurrences(of: "'", with: "")
        }
        sentence = ""; target = nil
        endHolding()
        if text.isEmpty { reset(client) } else { commit(text, client) }
    }

    private func commit(_ text: String, _ client: IMKTextInput, partOfRun: Bool = true) {
        let replace = pendingReplace ?? Self.notFound
        pendingReplace = nil
        client.insertText(text, replacementRange: replace)
        if partOfRun && !buffering {
            if !run.isEmpty && client.selectedRange().location != runEnd + (text as NSString).length { run = "" }
            run += text
            runEnd = client.selectedRange().location
            if run.count > 600 { run = "" }
        } else {
            run = ""
            runEnd = NSNotFound
        }
        lastCommitted = text.last
        noteCaret(client)
        pinyin = ""; picked = []; groupInput = ""; candidates = []; tokens = []; display = ""
        ja = Romaji.State(); jaCands = []; jaSegments = []
        word = nil; wordSugs = WordSuggestions(); deadMark = nil
        if !buffering { source = nil }
        if !buffering { sentence = "" }
        render(client)
    }

    private func reset(_ client: IMKTextInput) {
        pinyin = ""; picked = []; groupInput = ""; candidates = []; tokens = []; display = ""
        ja = Romaji.State(); jaCands = []
        word = nil; wordSugs = WordSuggestions(); deadMark = nil
        render(client)
    }

    // MARK: - 翻译

    private func startTranslation(_ client: IMKTextInput) {
        guard let target else { return }
        let text = sentence.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let label = Prefs.label(target)
        guard let lang = TargetLanguage.find(target) else { return }
        Self.lastAIUse = Date()
        // 回复对方：带上对方刚说的话，AI 译得更贴切
        let partner = partnerText(for: target)
        let reply = isCustomerReply(target)
        let busyChip = reply ? String(localized: "回复对方 · \(label) · 商务敬语") : String(localized: "译成\(label)")
        CandidatePanel.shared.show(.init(chip: busyChip, message: reply ? String(localized: "正在写回复…") : String(localized: "正在译成\(label)…")),
                                   at: caretRect(client))
        translateTask = Task { @MainActor [weak self] in
            do {
                // 边收边显示在候选条里，收完再上屏
                let out = try await Self.replyOrTranslate(text, lang, partner) { [weak self] soFar in
                    guard let self, self.translateTask != nil else { return }
                    CandidatePanel.shared.show(.init(chip: busyChip, message: soFar + " …"),
                                               at: self.caretRect(client))
                }
                guard let self, self.translateTask != nil else { return }
                self.translateTask = nil
                self.finishTranslation(out, client)
            } catch {
                guard let self, self.translateTask != nil else { return }
                self.translationFailed(error, client)
            }
        }
    }

    /// 译文上屏，回到打中文（下次要翻译再按 ⌃数字）
    private func finishTranslation(_ out: String, _ client: IMKTextInput) {
        let code = target
        sentence = ""
        target = nil
        endHolding()
        commit(out, client, partOfRun: false)
        if let code { showMeaning(of: out, language: code, client) }
    }

    // MARK: - 翻译后显示母语意思（回译）

    /// 每按一个键加一：回译慢回来时用户已经接着打字了，就不再弹出来
    private static var meaningGen = 0
    private static var meaningTask: Task<Void, Never>?

    /// 外文上屏以后：在光标旁的小浮条里显示 AI 把它翻回母语的意思（不上屏、不进剪贴板、不记日志）。
    /// 译成的就是母语时不显示；设置里能关
    private func showMeaning(of text: String, language code: String, _ client: IMKTextInput) {
        guard let native = Self.meaningLanguage(for: code),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        Self.meaningGen += 1
        let gen = Self.meaningGen
        let caret = insertedRect(of: text, client)
        let title = String(localized: "这句\(Prefs.label(code))的意思")
        BubblePanel.shared.show(title: title, text: String(localized: "正在核对意思…"), near: caret, seconds: 20, tag: "meaning")
        Self.meaningTask?.cancel()
        Self.meaningTask = Task { @MainActor in
            do {
                let back = try await Translator().backTranslate(text, to: native, from: code)
                guard !Task.isCancelled, Self.meaningGen == gen else { return }
                let seconds = min(20, 8 + Double(back.count) / 10)
                BubblePanel.shared.show(title: title, text: back, near: caret, seconds: seconds, tag: "meaning")
            } catch {
                guard !Task.isCancelled, Self.meaningGen == gen else { return }
                BubblePanel.shared.show(title: title, text: String(localized: "没能核对意思"), near: caret, seconds: 3, tag: "meaning")
            }
        }
    }

    /// 译成 code 以后要不要显示意思、翻回哪种语言：开关关着、译成的就是母语（简繁算一种）时是 nil
    static func meaningLanguage(for code: String) -> TargetLanguage? {
        guard Prefs.showMeaning, let native = TargetLanguage.find(Prefs.readLanguage),
              !TargetLanguage.sameLanguage(code, native.code) else { return nil }
        return native
    }

    private func hideMeaning() {
        guard Self.meaningTask != nil else { return }
        Self.meaningGen += 1
        Self.meaningTask?.cancel()
        Self.meaningTask = nil
        BubblePanel.shared.hide(tag: "meaning")
    }

    private func translationFailed(_ error: Error, _ client: IMKTextInput) {
        translateTask = nil
        errorMessage = String(localized: "\(MacErrors.message(for: error))。按 Esc 发中文原文")
        render(client)
    }

    private func cancelTranslation(_ client: IMKTextInput, rerender: Bool = true) {
        translateTask?.cancel()
        translateTask = nil
        busyText = nil
        if rerender { render(client) }
    }

    // MARK: - 回复对方（并在 ⌃数字 里）

    /// 「译成日文」「回复 · 译成日文」；刚选中 / 拷贝了对方的话时是「回复对方（日文）」
    private func targetTitle(_ code: String) -> String {
        if isCustomerReply(code) { return String(localized: "回复对方（\(Prefs.label(code))）") }
        return partnerText(for: code) != nil ? String(localized: "回复 · 译成\(Prefs.label(code))") : String(localized: "译成\(Prefs.label(code))")
    }

    /// 回复对方：刚选中 / 拷贝了对方的话（15 分钟内）→ 照对话写一封完整的客服回复（商务 · 敬语）；
    /// 更早拷贝的（3 小时内）→ 照常翻译，参考对方原话
    private static func replyOrTranslate(_ text: String, _ lang: TargetLanguage, _ partner: String?,
                                         progress: ChatGPTClient.Progress? = nil) async throws -> String {
        if let partner, let fresh = ClipboardWatcher.shared.freshContext, fresh == partner {
            return try await Translator().customerReply(text, to: lang, conversation: fresh, progress: progress)
        }
        return try await Translator().translate(text, to: lang, replyingTo: partner, style: SettingsStore.shared.writingStyle, progress: progress)
    }

    /// 现在是「写成客服回复」：15 分钟内刚选中 / 拷贝了对方的话。不管按的是哪种语言的键都写成回复，
    /// 语言照按的键（12-14 协调会话定的规则：Tab 回复对方并进 ⌃数字）
    private func isCustomerReply(_ code: String) -> Bool {
        ClipboardWatcher.shared.freshContext != nil
    }

    /// 对方的话：15 分钟内的不管译成哪种都带上（写成回复）；更早的（3 小时内）只在译成对方的语言时当参考
    private func partnerText(for target: String) -> String? {
        if let fresh = ClipboardWatcher.shared.freshContext { return fresh }
        return Prefs.partnerLanguage == target ? ClipboardWatcher.shared.recentPartnerText : nil
    }

    // MARK: - 显示

    private func render(_ client: IMKTextInput) {
        let marked = sentence + out(picked.map(\.word).joined()) + display
        if !jaConv.isEmpty {
            let (text, selected) = conversionMarkedText(prefix: sentence + out(picked.map(\.word).joined()))
            let replace = pendingReplace ?? Self.notFound
            pendingReplace = nil
            client.setMarkedText(text, selectionRange: selected, replacementRange: replace)
        } else if marked.isEmpty {
            client.setMarkedText("", selectionRange: NSRange(location: 0, length: 0), replacementRange: Self.notFound)
        } else {
            let attrs: [NSAttributedString.Key: Any] = [.underlineStyle: NSUnderlineStyle.single.rawValue]
            let replace = pendingReplace ?? Self.notFound
            pendingReplace = nil
            client.setMarkedText(NSAttributedString(string: marked, attributes: attrs),
                                 selectionRange: NSRange(location: (marked as NSString).length, length: 0),
                                 replacementRange: replace)
        }
        renderPanel(client)
    }

    /// 只更新候选条，下划线里的字不动（润色时边收边显示用）
    private func renderPanel(_ client: IMKTextInput) {
        guard composing || errorMessage != nil else {
            if selectionBar { return }
            if hasRun { showIdleBar(client) } else { CandidatePanel.shared.hide() }
            return
        }
        selectionBar = false

        var model = CandidatePanel.Model()
        model.pinyin = wordActive ? "" : display
        if let target {
            model.chip = isCustomerReply(target) ? String(localized: "回复对方 · \(Prefs.label(target)) · 商务敬语") : targetTitle(target)
        }
        else if let polishedStyle { model.chip = String(localized: "已润色 · \(polishedStyle)") }
        else if holding { model.chip = String(localized: "润色") }
        let start = page * Self.pageSize
        if wordActive {
            let items = wordSugs.items
            if start < items.count { model.items = Array(items[start..<min(start + Self.pageSize, items.count)]) }
            model.itemOffset = start
            model.highlight = highlight
        } else if !ja.isEmpty {
            if !jaConv.isEmpty {
                model.segments = jaConv.map(\.word)
                model.segmentFocus = jaFocus
                model.pinyin = ""
            }
            if start < jaCands.count { model.items = jaCands[start..<min(start + Self.pageSize, jaCands.count)].map(\.word) }
            model.itemOffset = start
            model.highlight = highlight
        } else if start < candidates.count {
            model.items = candidates[start..<min(start + Self.pageSize, candidates.count)].map { out($0.word) }
            model.itemOffset = start
            model.highlight = highlight
        }
        if !wordActive { model.rawChip = rawLettersChip }
        if !model.items.isEmpty {
            model.page = page
            model.pages = max(1, (candidateCount + Self.pageSize - 1) / Self.pageSize)
        }
        if let busyText { model.message = busyText }
        if let errorMessage {
            model.message = errorMessage
            model.isError = true
        }
        model.actions = errorMessage == nil && busyText == nil ? actions() : []
        // 英文打着一个词：Tab 交给 App（表单里跳下一格），按钮只能点（翻译键是 ⌃数字）
        let englishWord = Self.mode == .english && wordActive && !buffering
        if englishWord { model.actions = Self.clickOnly(model.actions) }
        if errorMessage == nil, busyText == nil {
            model.languages = languageButtons()
            model.languagesOpen = languagesOpen
        }
        // 候选下面那行快捷键提示已删（12-14：旧路线的引导，多占一行；键的说明在设置和按钮的悬停提示里）
        CandidatePanel.shared.show(model, at: caretRect(client))
    }

    /// 刚上屏的这段占的地方（第一行到光标这一行）：意思的框放在它下面（放不下就放它上面），不盖住刚上屏的字。
    /// App 说不出第一行在哪：就用光标这一行
    private func insertedRect(of text: String, _ client: IMKTextInput) -> NSRect {
        let caret = caretRect(client)
        let len = (text as NSString).length
        let sel = client.selectedRange()
        guard len > 0, sel.location != NSNotFound, sel.location >= len else { return caret }
        let first = client.firstRect(forCharacterRange: NSRange(location: sel.location - len, length: 1), actualRange: nil)
        guard first.height > 0, first.height < 200, caret.height > 0,
              first.maxY >= caret.maxY - 1, first.maxY - caret.minY < 1500 else { return caret }
        // 横向：从刚上屏的第一个字起（框就在译文正下方，方便对照）
        let minX = min(first.minX, caret.minX)
        return NSRect(x: minX, y: caret.minY, width: max(1, caret.maxX - minX), height: first.maxY - caret.minY)
    }

    private func caretRect(_ client: IMKTextInput? = nil) -> NSRect {
        guard let c = client ?? (lastClient as? IMKTextInput) else { return .zero }
        var rect = NSRect.zero
        _ = c.attributes(forCharacterIndex: 0, lineHeightRectangle: &rect)
        return rect
    }

    // MARK: - 密码框

    /// 问「辅助功能」都在这个后台队列里：前台 App 卡住时只是结果晚到，打字不会跟着卡
    static let axQueue = DispatchQueue(label: "typefly.ax", qos: .userInitiated)
    private static var passwordCheck = (at: Date.distantPast, secure: false, plain: false)
    private static var passwordChecking = false

    /// 账号框的提示字、名字里常有的词（邮箱、用户名、手机号…）
    private static let accountWords = ["email", "e-mail", "mail", "user", "login", "account", "username", "phone", "tel",
                                       "账号", "帐号", "账户", "帐户", "用户名", "邮箱", "手机号", "電話", "郵箱", "帳號",
                                       "メール", "ユーザー", "アカウント", "ログイン", "電話番号", "パスワード", "password", "密码", "密碼"]

    /// 光标在不在账号、密码框里：打字时只看上次在后台问到的结果（不等），旧了就在后台再问一次。
    /// 换输入框、点鼠标、按 Tab 后也会在后台问
    private func inPasswordField() -> Bool {
        if Date().timeIntervalSince(Self.passwordCheck.at) > 0.5 { Self.refreshPasswordField() }
        return Self.passwordCheck.secure
    }

    /// 英文打字时：光标在网址框（浏览器地址栏）里，字母直接交给 App，不出候选、不纠正（账号、密码框见上面）
    private func inPlainField() -> Bool {
        if Date().timeIntervalSince(Self.passwordCheck.at) > 0.5 { Self.refreshPasswordField() }
        return Self.passwordCheck.secure || Self.passwordCheck.plain
    }

    /// 在后台问现在的输入框是不是账号、密码框。问到「是」时正在打的字母原样上屏（不留拼音在密码里）
    static func refreshPasswordField(after delay: TimeInterval = 0) {
        guard !passwordChecking else { return }
        passwordChecking = true
        axQueue.asyncAfter(deadline: .now() + delay) {
            let (secure, plain) = focusedFieldKind()
            DispatchQueue.main.async {
                passwordCheck = (Date(), secure, plain)
                passwordChecking = false
                if secure, let c = active, c.composing, !c.buffering, let client = c.lastClient as? IMKTextInput {
                    if c.wordActive { c.finishWord(0, then: "", client) } else { c.commitRawLetters(client) }
                    CandidatePanel.shared.hide()
                } else if plain, mode == .english, let c = active, c.wordActive, !c.buffering, let client = c.lastClient as? IMKTextInput {
                    // 英文打着词进了网址框：打的字母原样上屏
                    c.finishWord(0, then: "", client)
                }
            }
        }
    }

    /// 网址框（浏览器地址栏）的提示字、说明、名字里常有的词：英文在这里不出候选、不纠正
    private static let urlWords = ["url", "address and search", "address_and_search", "enter address", "website name", "web address",
                                   "网址", "網址", "网站名称", "網站名稱", "地址和搜索", "地址栏", "アドレス検索", "アドレスバー", "web サイト名"]

    /// secure：密码框是 AXSecureTextField（网页的也是）；账号框看提示字、标题、说明、名字里有没有「邮箱」「用户名」「email」这类词。
    /// plain：网址框（只对英文打字有用：字母直接打出去）。
    /// 每次最多等 0.1 秒；没给辅助功能权限就当不是
    private static func focusedFieldKind() -> (secure: Bool, plain: Bool) {
        guard AXIsProcessTrusted() else { return (false, false) }
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.1)
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let f = focused, CFGetTypeID(f) == AXUIElementGetTypeID() else { return (false, false) }
        let el = f as! AXUIElement
        AXUIElementSetMessagingTimeout(el, 0.1)
        var sub: CFTypeRef?
        if AXUIElementCopyAttributeValue(el, kAXSubroleAttribute as CFString, &sub) == .success,
           let subrole = sub as? String, subrole == kAXSecureTextFieldSubrole as String { return (true, false) }
        var role: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXRoleAttribute as CFString, &role) == .success,
              (role as? String) == kAXTextFieldRole as String else { return (false, false) }   // 只看单行输入框（聊天框、文档不算）
        let names = ["AXPlaceholderValue", kAXTitleAttribute, kAXDescriptionAttribute, kAXIdentifierAttribute, "AXDOMIdentifier"].compactMap { key -> String? in
            var v: CFTypeRef?
            return AXUIElementCopyAttributeValue(el, key as CFString, &v) == .success ? (v as? String)?.lowercased() : nil
        }.joined(separator: " ")
        return (accountWords.contains { names.contains($0) }, urlWords.contains { names.contains($0) })
    }

    /// 光标前一个字（看点要不要半角）：读不到就用上次上屏的
    private func charBeforeCaret(_ client: IMKTextInput?) -> Character? {
        guard let c = client else { return nil }
        let sel = c.selectedRange()
        guard sel.location != NSNotFound, sel.location > 0 else { return nil }
        let r = NSRange(location: sel.location - 1, length: 1)
        return (c.attributedSubstring(from: r)?.string ?? c.string(from: r, actualRange: nil))?.last
    }

    /// 光标旁闪一下的小字（⌃. 换标点时）
    private func flash(_ text: String, _ client: IMKTextInput) {
        let r = caretRect(client)
        TipPanel.shared.show(text, above: r)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { TipPanel.shared.orderOut(nil) }
    }

    // MARK: - 标点

    private func punctuation(_ ch: Character, _ client: IMKTextInput? = nil) -> String {
        if Self.mode == .english || Self.mode.word != nil { return String(ch) }
        // 紧跟在数字、英文字母后面的点、数字后面的逗号保持半角：3.14、1,000、example.com、v1.2（搜狗、微软拼音、谷歌日文都这样）
        if ch == "." || ch == ",", let last = buffering ? sentence.last : (charBeforeCaret(client) ?? lastCommitted), last.isASCII,
           last.isNumber || (ch == "." && last.isLetter) {
            return String(ch)
        }
        if Self.mode == .japanese { return Self.japaneseMarks[ch] ?? String(ch) }
        guard Prefs.chinesePunctuation else { return String(ch) }
        switch ch {
        case ",": return "，"
        case ".": return "。"
        case "?": return "？"
        case "!": return "！"
        case ":": return "："
        case ";": return "；"
        case "\\": return "、"
        case "(": return "（"
        case ")": return "）"
        case "[": return "【"
        case "]": return "】"
        case "<": return "《"
        case ">": return "》"
        case "^": return "……"
        case "_": return "——"
        case "$": return "￥"
        case "~": return "～"
        case "\"": openQuote.toggle(); return openQuote ? "”" : "“"
        case "'": openSingle.toggle(); return openSingle ? "’" : "‘"
        default: return String(ch)
        }
    }

    // MARK: - 菜单（菜单栏输入法图标里）

    override func menu() -> NSMenu! {
        let m = NSMenu()
        // 装完检查出问题（还在用旧版、没给辅助功能权限、装了两份…）：第一行提示，点开设置面板最上面有说明和「一键修复」
        if !MainActor.assumeIsolated({ Upgrade.problems() }).isEmpty {
            m.addItem(NSMenuItem(title: String(localized: "⚠︎ 有地方要修一下：打开设置…"), action: #selector(showSettings(_:)), keyEquivalent: ""))
            m.addItem(.separator())
        }
        // 设置放最上面（用户 2026-12-14：找不到打开设置的地方）；也能从启动台的「自由输入法 Typefly 设置」打开
        m.addItem(NSMenuItem(title: String(localized: "设置（AI 服务、说话风格、快捷键）…"), action: #selector(showSettings(_:)), keyEquivalent: ""))
        m.addItem(.separator())
        // 打的语言（和字下面的「中 日 英」一样）
        if InputMode.enabled.count > 1 {
            let lh = NSMenuItem(title: String(localized: "输入语言："), action: nil, keyEquivalent: "")
            lh.isEnabled = false
            m.addItem(lh)
            for mode in InputMode.enabled {
                // 语言后面写它的翻译快捷键（和设置里一样）
                let key = Shortcuts.key(for: mode.language).map { "    " + $0.label } ?? ""
                let item = NSMenuItem(title: "  " + mode.label + key, action: #selector(selectLanguage(_:)), keyEquivalent: "")
                item.representedObject = mode.rawValue
                item.state = mode == Self.mode ? .on : .off
                m.addItem(item)
            }
            m.addItem(.separator())
        }
        let clip = NSMenuItem(title: String(localized: "选中外文按两下 ⌘C 看意思"), action: #selector(toggleClipboard(_:)), keyEquivalent: "")
        clip.state = Prefs.clipboardMeaning ? .on : .off
        m.addItem(clip)
        let punct = NSMenuItem(title: String(localized: "中文标点"), action: #selector(togglePunctuation(_:)), keyEquivalent: "")
        punct.state = Prefs.chinesePunctuation ? .on : .off
        m.addItem(punct)
        // 截图（用户 12-15）：菜单里点也行，等菜单收起再拍
        let shotKey = Shortcuts.key(for: ScreenshotHotKey.id).map { "  " + $0.label } ?? ""
        m.addItem(NSMenuItem(title: String(localized: "截图") + shotKey, action: #selector(takeScreenshot(_:)), keyEquivalent: ""))
        m.addItem(.separator())
        // 扩展「屏幕向导」：装了是入口，没装点了看说明
        let guide = Extensions.guideApp != nil ? String(localized: "找不到在哪？问屏幕…（双击 Control）") : String(localized: "找不到在哪？问屏幕…（扩展，没装）")
        m.addItem(NSMenuItem(title: guide, action: #selector(showGuide(_:)), keyEquivalent: ""))
        m.addItem(NSMenuItem(title: String(localized: "使用方法"), action: #selector(showHelp(_:)), keyEquivalent: ""))
        m.addItem(NSMenuItem(title: String(localized: "iPhone 版（App Store）…"), action: #selector(openPhoneApp(_:)), keyEquivalent: ""))
        // 版本号：每次更新都加一，用户装好后在这里核对
        m.addItem(.separator())
        let version = NSMenuItem(title: String(localized: "版本 \(AppInfo.version)"), action: nil, keyEquivalent: "")
        version.isEnabled = false
        m.addItem(version)
        return m
    }

    private func menuItem(_ sender: Any?) -> NSMenuItem? {
        (sender as? [String: Any])?[kIMKCommandMenuItemName] as? NSMenuItem ?? sender as? NSMenuItem
    }

    @objc func selectLanguage(_ sender: Any?) {
        guard let code = menuItem(sender)?.representedObject as? String, let m = InputMode(rawValue: code) else { return }
        if let client = lastClient as? IMKTextInput { switchMode(to: m, client) } else { Self.mode = m }
    }
    @objc func toggleClipboard(_ sender: Any?) { Prefs.clipboardMeaning.toggle() }
    @objc func takeScreenshot(_ sender: Any?) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { MainActor.assumeIsolated { Screenshot.shared.start() } }
    }
    @objc func togglePunctuation(_ sender: Any?) { Prefs.chinesePunctuation.toggle() }
    @objc func openPhoneApp(_ sender: Any?) { PhoneApp.open() }

    /// 「屏幕向导」是单独安装的扩展（录屏权限只给它，输入法本身看不到屏幕）：装了就打开提问框，没装就说明一下
    @objc func showGuide(_ sender: Any?) {
        if Extensions.openGuide() { return }
        BubblePanel.shared.show(title: String(localized: "扩展 · 屏幕向导"), text: String(localized: """
        找不到某个设置在哪时：双击 Control，用中文问一句（比如「怎么关掉通知预览」），屏幕上就圈出要点的地方，一步步带你找到。
        这是 Typefly 的扩展，要单独安装：把「Typefly 屏幕向导」放进「应用程序」文件夹，输入法会自动加载它。
        录屏权限只给扩展，输入法本身看不到屏幕。
        """), near: caretRect(), seconds: 12)
    }

    @objc func showSettings(_ sender: Any?) {
        // 面板从菜单栏下面、对着刚才点的地方弹出来（就在输入法图标下面）
        let anchor = NSEvent.mouseLocation
        DispatchQueue.main.async { SettingsWindowController.shared.show(at: anchor) }
    }

    @objc func showHelp(_ sender: Any?) {
        BubblePanel.shared.show(title: String(localized: "自由输入法 Typefly · Mac"), text: String(localized: """
        打拼音，空格或数字选词，单按 Shift 轮流换设置里打开的输入语言。
        看外文：在网页、聊天、PDF 里选中外文，按中文那一行的键（比如 ⌃1），旁边弹出中文意思（也可以连按两下 ⌘C）。
        要发外文：打完一句按那种语言旁边的键（设置里每种语言后面写着，比如 ⌃2 日文），马上译好上屏；选中一段字连按两下 Control，译成键号最小的另一种语言。
        回复客人：先选中客人的话，再用中文打要点，按要回的那种语言的键（比如 ⌃2），会照客人的上下文写成商务敬语回复上屏。
        说话：按住右 ⌥ 说，光标旁有波浪在跳；松开后自动去掉「嗯、呃」、停顿和重复，整理好上屏，接着按 ⌃数字 就译成那种语言。用 Mac 听写（连按两下 Fn）说完，也能按 ⌃数字 译、按 ⌃` 整理。
        选字就翻译：在输入框里选中一段中文，旁边会出「译」按钮，点一下就换成外文。
        润色：打完一句按 ⌃`，按设置里选的说话风格（通顺、礼貌、高情商…）改好，回车上屏。
        快捷键能在设置里改；想要「译」「润」按钮，在设置 › 候选条里打开。
        表情包：打一句心情按 ` 键，按数字拷贝，再 ⌘V 发出去。
        截图：按 ⌃⌥A 拖一块，能画框、箭头、马赛克、写字，提取文字、翻译，钉在屏幕上、保存；回车拷贝，Esc 取消。
        AI 服务（Claude、ChatGPT 订阅等）：菜单栏输入法图标 › 设置。
        找不到某个设置在哪：装上扩展「屏幕向导」，双击 Control 问一句。
        手机上也能用：App Store 搜「自由输入法」，或者点菜单里的「iPhone 版」。
        """), near: caretRect(), seconds: 12)
    }
}


// MARK: - 给全局语言键、双击 Control（SelectionShortcut）用

extension TypeflyInputController {
    /// 输入法自己的客户端就是最前面这个 App（Typefly 是当前输入法）
    private static func imeClient(for bundle: String?) -> (TypeflyInputController, IMKTextInput)? {
        guard ClipboardWatcher.typeflyIsCurrent(), let c = active, let client = c.lastClient as? IMKTextInput,
              let bundle, client.bundleIdentifier() == bundle else { return nil }
        return (c, client)
    }

    /// 语言键交给输入法自己处理吗：正在打字、输入框里选中了字（输入法读得到）、刚上屏的一段
    static func imeTakesShortcut(frontmost bundle: String?) -> Bool {
        guard let (c, client) = imeClient(for: bundle) else { return false }
        return c.composing || c.selectedAny(client) != nil || c.runRange(client) != nil || c.dictated(client) != nil
    }

    /// 双击 Control：输入法读得到选区就自己接手（发「已接手」、译成常用、替换）
    static func imeClaimDoubleControl(frontmost bundle: String?) -> Bool {
        guard let (c, client) = imeClient(for: bundle), c.translateTask == nil, !c.composing,
              let s = c.selectedAny(client) else { return false }
        c.claimAndTranslate(s, client)
        return true
    }

    /// 能改的地方、但输入法读不到选区（Chrome）：用辅助功能读到的字，由输入法打下划线、译好替换选中的
    static func imeReplaceSelection(_ text: String, to code: String, frontmost bundle: String?) -> Bool {
        guard let (c, client) = imeClient(for: bundle), c.translateTask == nil, !c.composing else { return false }
        c.translateNow(to: code, selection: (NSRange(location: NSNotFound, length: 0), text), source: c.language(of: text), client)
        return true
    }

    // MARK: 按住说话（全局按键监听认说话键的按下、松开；用户 12-16：按住右 ⌥ 没有反应）

    private static var voiceTarget: (TypeflyInputController, IMKTextInput)?
    /// 正在等、在听、在识别或整理
    static var voiceBusy: Bool { voiceState != .idle }

    /// 说话键按下：输入法接得住（Typefly 是当前输入法、找得到最前面 App 的输入框）就开始等 0.25 秒。回 false = 接不住
    static func voiceKeyDown(frontmost bundle: String?) -> Bool {
        guard voiceState == .idle else { return true }
        // 输入框的 App 和最前面的 App 对不上（有的 App 的输入框在别的进程里）：输入法正连着输入框（active）就照样用它
        guard Prefs.holdToTalk, ClipboardWatcher.typeflyIsCurrent(),
              let (c, client) = imeClient(for: bundle) ?? active.flatMap({ c in (c.lastClient as? IMKTextInput).map { (c, $0) } }),
              c.translateTask == nil, !c.inPasswordField() else { return false }
        voiceTarget = (c, client)
        voiceState = .pending
        voiceGen += 1
        let gen = voiceGen
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            guard voiceGen == gen, voiceState == .pending, let (c, client) = voiceTarget else { return }
            c.beginVoice(client, gen: gen)
        }
        return true
    }

    /// 说话键松开。回 true = 是短按（还没开始听）
    @discardableResult static func voiceKeyUp() -> Bool {
        switch voiceState {
        case .pending: voiceState = .idle; return true
        case .starting: voiceState = .idle; VoicePanel.shared.hide()
        case .listening: if let (c, client) = voiceTarget { c.endVoice(client) } else { voiceState = .idle }
        default: break
        }
        return false
    }

    /// 按着说话键时按了别的键：不说了
    static func voiceCancel() {
        guard voiceState != .idle else { return }
        (voiceTarget?.0 ?? active)?.cancelVoice()
        voiceState = .idle
    }

    /// 输入法接不住时为什么（按住说话键 0.25 秒后提示一句；nil = 不用提示，比如用户关了语音输入）
    static func voiceUnavailableReason(frontmost bundle: String?) -> String? {
        guard Prefs.holdToTalk else { return nil }
        if !ClipboardWatcher.typeflyIsCurrent() { return String(localized: "语音输入要在用自由输入法 Typefly 打字时才能用：先在菜单栏切换到自由输入法") }
        if let c = active, c.translateTask != nil || c.inPasswordField() { return nil }   // 正在翻译、在密码框：不说话也不提示
        return String(localized: "先点一下要打字的地方，再按住说话")
    }

    /// 在后台发：分布式通知有时会让发送方等上一秒多，不能卡住气泡、替换
    static func postClaimed() {
        let name = claimedName
        DispatchQueue.global(qos: .userInteractive).async {
            let t = Date()
            DistributedNotificationCenter.default().postNotificationName(.init(name), object: nil, userInfo: nil, deliverImmediately: true)
            let ms = Int(Date().timeIntervalSince(t) * 1000)
            if ms > 50 { DebugLog.write("双击 Control：发「已接手」用了 \(ms) ms") }
        }
    }

    /// 选中的字是哪种语言（打中文时有汉字没假名就是中文）
    static func languageOfSelection(_ text: String) -> String {
        let hasHan = text.unicodeScalars.contains { $0.properties.isIdeographic }
        let hasKana = text.unicodeScalars.contains { (0x3041...0x30FF).contains($0.value) }
        if hasHan, !hasKana, mode == .pinyin || mode == .hant { return mode.language }
        return AppleTranslation.detect(text) ?? mode.language
    }
}
