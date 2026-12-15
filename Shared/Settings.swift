import Foundation

/// 设置保存在 App Group 里，设置 App 和键盘扩展共用。
enum AppGroup {
    static let id = "group.com.tank.AITranslate"
    static var defaults: UserDefaults { UserDefaults(suiteName: id) ?? .standard }
}

enum Provider: String, CaseIterable, Identifiable, Codable {
    /// iPhone 自带翻译（iOS 26 起）：免费、在手机上翻译，新用户的默认
    case apple
    case claude
    case chatgpt
    case openAICompatible
    var id: String { rawValue }
    /// 这台手机上能选的（iOS 26 以下没有「iPhone 自带」）
    static var available: [Provider] { allCases.filter { $0 != .apple || AppleTranslation.isAvailable } }
    var title: String {
        switch self {
        case .apple: return String(localized: "iPhone 自带", comment: "AI 服务的分段选择（要短）：iPhone 自带的翻译")
        case .claude: return "Claude"
        case .chatgpt: return String(localized: "ChatGPT 订阅", comment: "AI 服务的分段选择（要短）")
        case .openAICompatible: return String(localized: "其他服务商", comment: "AI 服务的分段选择（要短）")
        }
    }
}

/// 「其他服务商」里的预设：都是 OpenAI 兼容接口（/chat/completions），换的只是地址和 Key
struct ProviderPreset: Identifiable, Hashable {
    let id: String
    let name: String
    let baseURL: String
    /// 空字符串 = 先点「获取模型列表」选一个
    let defaultModel: String
    let keyURL: String

    static let all: [ProviderPreset] = [
        .init(id: "openai", name: "OpenAI（API Key）", baseURL: "https://api.openai.com/v1", defaultModel: "",
              keyURL: "https://platform.openai.com/api-keys"),
        .init(id: "gemini", name: "Google Gemini", baseURL: "https://generativelanguage.googleapis.com/v1beta/openai",
              defaultModel: "", keyURL: "https://aistudio.google.com/apikey"),
        .init(id: "deepseek", name: "DeepSeek 深度求索", baseURL: "https://api.deepseek.com/v1", defaultModel: "deepseek-chat",
              keyURL: "https://platform.deepseek.com/api_keys"),
        .init(id: "qwen", name: "通义千问（阿里云百炼）", baseURL: "https://dashscope.aliyuncs.com/compatible-mode/v1",
              defaultModel: "qwen-plus", keyURL: "https://bailian.console.aliyun.com/"),
        .init(id: "kimi", name: "Kimi（月之暗面）", baseURL: "https://api.moonshot.cn/v1", defaultModel: "",
              keyURL: "https://platform.moonshot.cn/console/api-keys"),
        .init(id: "glm", name: "智谱 GLM", baseURL: "https://open.bigmodel.cn/api/paas/v4", defaultModel: "",
              keyURL: "https://open.bigmodel.cn/"),
        .init(id: "doubao", name: "豆包（火山方舟）", baseURL: "https://ark.cn-beijing.volces.com/api/v3", defaultModel: "",
              keyURL: "https://console.volcengine.com/ark"),
        .init(id: "qianfan", name: "文心（百度千帆）", baseURL: "https://qianfan.baidubce.com/v2", defaultModel: "",
              keyURL: "https://console.bce.baidu.com/qianfan/"),
        .init(id: "siliconflow", name: "硅基流动 SiliconFlow", baseURL: "https://api.siliconflow.cn/v1", defaultModel: "",
              keyURL: "https://cloud.siliconflow.cn/"),
        .init(id: "xai", name: "xAI Grok", baseURL: "https://api.x.ai/v1", defaultModel: "", keyURL: "https://console.x.ai/"),
        .init(id: "mistral", name: "Mistral", baseURL: "https://api.mistral.ai/v1", defaultModel: "mistral-large-latest",
              keyURL: "https://console.mistral.ai/api-keys"),
        .init(id: "groq", name: "Groq", baseURL: "https://api.groq.com/openai/v1", defaultModel: "",
              keyURL: "https://console.groq.com/keys"),
        .init(id: "openrouter", name: "OpenRouter（多家模型）", baseURL: "https://openrouter.ai/api/v1", defaultModel: "",
              keyURL: "https://openrouter.ai/keys"),
        .init(id: "custom", name: "自定义（OpenAI 兼容接口）", baseURL: "", defaultModel: "", keyURL: ""),
    ]

    static func find(_ id: String) -> ProviderPreset? { all.first { $0.id == id } }
    var isCustom: Bool { id == "custom" }

    /// 列表里显示的名字（按界面语言）
    var displayName: String {
        switch id {
        case "openai": return String(localized: "OpenAI（API Key）")
        case "deepseek": return String(localized: "DeepSeek 深度求索")
        case "qwen": return String(localized: "通义千问（阿里云百炼）")
        case "kimi": return String(localized: "Kimi（月之暗面）")
        case "glm": return String(localized: "智谱 GLM")
        case "doubao": return String(localized: "豆包（火山方舟）")
        case "qianfan": return String(localized: "文心（百度千帆）")
        case "siliconflow": return String(localized: "硅基流动 SiliconFlow")
        case "openrouter": return String(localized: "OpenRouter（多家模型）")
        case "custom": return String(localized: "自定义（OpenAI 兼容接口）")
        default: return name
        }
    }

    /// 不带括号说明的短名，如「通义千问」
    var shortName: String {
        let n = displayName
        for sep in ["（", " ("] where n.contains(sep) {
            return n.components(separatedBy: sep).first ?? n
        }
        return n
    }
}

/// 润色风格：用母语打完字（尤其语音输入后），让 AI 改通顺、换个说法，不翻译
enum PolishStyle: String, CaseIterable, Identifiable {
    case smooth, polite, warm, eq, concise, formal, playful
    var id: String { rawValue }
    var label: String {
        switch self {
        case .smooth: return String(localized: "通顺", comment: "润色风格：改错字、加标点、去口头禅")
        case .polite: return String(localized: "礼貌", comment: "润色风格")
        case .warm: return String(localized: "亲切", comment: "润色风格")
        case .eq: return String(localized: "高情商", comment: "润色风格：说得体贴、会说话")
        case .concise: return String(localized: "简洁", comment: "润色风格")
        case .formal: return String(localized: "正式", comment: "润色风格：商务、工作")
        case .playful: return String(localized: "幽默", comment: "润色风格")
        }
    }
    var instruction: String {
        switch self {
        case .smooth:
            return "Style: just make it clean and natural. Keep the user's own wording and tone as much as possible; only fix errors, punctuation and awkward phrasing."
        case .polite:
            return "Style: polite and respectful, but still natural for a chat message (not stiff)."
        case .warm:
            return "Style: warm, friendly and caring, like talking to a close friend or family member. Emoji are fine if they fit, at most one or two."
        case .eq:
            return "Style: emotionally intelligent and tactful. Consider the other person's feelings, soften anything that could sound blunt, rude or demanding, and phrase requests and refusals gracefully, while keeping the user's real intent."
        case .concise:
            return "Style: short and clear. Remove redundancy and keep only what matters, without losing any key information."
        case .formal:
            return "Style: formal and professional, suitable for work or business communication."
        case .playful:
            return "Style: light, playful and a little humorous, while keeping the meaning. Do not make jokes at anyone's expense."
        }
    }
}

enum Tone: String, CaseIterable, Identifiable, Codable {
    case casual, formal
    var id: String { rawValue }
    var title: String {
        self == .casual
            ? String(localized: "日常 · 礼貌", comment: "翻译语气（分段选择）")
            : String(localized: "商务 · 敬语", comment: "翻译语气（分段选择）")
    }

    /// 语气要求。日文、韩文的礼貌程度单独写清楚：只说 casual 时模型常用简体（だ / 반말），对外国人不礼貌
    func instruction(for target: TargetLanguage) -> String {
        switch (self, target.code) {
        case (.casual, "ja"):
            return "Use a natural, friendly tone, like a native speaker chatting. Write in the polite です/ます form (丁寧語): "
                + "never plain form (だ/である), slang or rough speech. Never use あなた, 君 or お前: leave the pronoun out, "
                + "or use the person's name with さん."
        case (.formal, "ja"):
            return "Use polite, professional business Japanese with proper keigo: 尊敬語 for the other person's actions "
                + "(いらっしゃる, ご覧になる, お〜になる, 〜てくださる), 謙譲語 for the user's own actions (いたします, "
                + "させていただきます, 伺います, お送りいたします, ご連絡いたします), and polite set phrases where they fit the "
                + "meaning (恐れ入りますが, かしこまりました, よろしくお願いいたします). Never use あなた: leave the pronoun out, "
                + "or use the person's name with 様 or さん. Get the keigo right: for the user's own actions use real 謙譲語 forms "
                + "(ご連絡いたします, ご返信いたします, お送りいたします, 発送いたします), never a bare ご〜し or お〜して; put お/ご only on "
                + "words that take them; prefer 〜につきまして and 〜でございます where they sound natural. Use the standard Japanese "
                + "business and shipping terms instead of word-for-word translations (お問い合わせ伝票番号 or 追跡番号 for a tracking "
                + "number, 発送, 出荷, 手配, お届け予定日, 定期購入). Do not add greetings, sign-offs or sentences that are not in the text."
        case (.casual, "ko"):
            return "Use a natural, friendly tone, like a native speaker chatting, in the polite 해요체 (-요 endings), never 반말."
        case (.formal, "ko"):
            return "Use polite, professional business Korean: 합쇼체 (-습니다, -십시오) with the honorific -시- for the other "
                + "person's actions, and 저/저희 for the user."
        case (.casual, _):
            return "Use a natural, friendly tone, like a native speaker chatting with a friend."
        case (.formal, let code) where code.hasPrefix("zh"):
            return "Use polite, professional business Chinese: address the other person as 您, and use 请, 麻烦您 and "
                + "感谢您的… where they fit. Keep it concise and natural. Do not add any content the user did not write."
        case (.formal, _):
            return "Use a polite, professional tone suitable for business communication, with the polite form of address "
                + "where the language has one (vous, Sie, usted, вы)."
        }
    }

    /// 回复时对方消息的语气优先；商务语气下不能比设置的更随便
    var contextPriority: String {
        self == .casual
            ? "This takes priority over the tone above."
            : "Never be less polite than the tone above asks, even if their message is casual."
    }
}

struct TargetLanguage: Identifiable, Hashable, Codable {
    let code: String      // 唯一标识
    let zhLabel: String   // 中文短名（下面按界面语言换成 label）
    let promptName: String // 给 AI 的语言名
    var id: String { code }

    init(code: String, label: String, promptName: String) {
        self.code = code
        self.zhLabel = label
        self.promptName = promptName
    }

    /// 键盘、设置里显示的短名（按界面语言）
    var label: String {
        switch code {
        case "en": return String(localized: "英文", comment: "语言名（键盘顶部的短名）")
        case "ja": return String(localized: "日文", comment: "语言名（键盘顶部的短名）")
        case "ko": return String(localized: "韩文", comment: "语言名（键盘顶部的短名）")
        case "zh": return String(localized: "中文", comment: "语言名（键盘顶部的短名）")
        case "zh-Hant": return String(localized: "繁体", comment: "语言名：繁体中文（键盘顶部的短名）")
        case "fr": return String(localized: "法文", comment: "语言名（键盘顶部的短名）")
        case "de": return String(localized: "德文", comment: "语言名（键盘顶部的短名）")
        case "es": return String(localized: "西班牙文", comment: "语言名（键盘顶部的短名）")
        case "ru": return String(localized: "俄文", comment: "语言名（键盘顶部的短名）")
        case "th": return String(localized: "泰文", comment: "语言名（键盘顶部的短名）")
        case "vi": return String(localized: "越南文", comment: "语言名（键盘顶部的短名）")
        case "pt": return String(localized: "葡萄牙文", comment: "语言名（键盘顶部的短名）")
        default: return Self.localizedName(code)
        }
    }

    static let all: [TargetLanguage] = [
        .init(code: "en", label: "英文", promptName: "English"),
        .init(code: "ja", label: "日文", promptName: "Japanese"),
        .init(code: "ko", label: "韩文", promptName: "Korean"),
        .init(code: "zh", label: "中文", promptName: "Simplified Chinese"),
        .init(code: "zh-Hant", label: "繁体", promptName: "Traditional Chinese"),
        .init(code: "fr", label: "法文", promptName: "French"),
        .init(code: "de", label: "德文", promptName: "German"),
        .init(code: "es", label: "西班牙文", promptName: "Spanish"),
        .init(code: "ru", label: "俄文", promptName: "Russian"),
        .init(code: "th", label: "泰文", promptName: "Thai"),
        .init(code: "vi", label: "越南文", promptName: "Vietnamese"),
        .init(code: "pt", label: "葡萄牙文", promptName: "Portuguese"),
    ]

    static func find(_ code: String) -> TargetLanguage? {
        all.first { $0.code == code } ?? (code.isEmpty ? nil : everyLanguage.first { $0.code == code })
    }

    // MARK: 全部语言（2026-12-13）：翻译可以选 200 多种语言，键盘默认还是上面常用的几种（12-13 加了葡萄牙文，共 12 个）。
    // iPhone 自带翻译只支持其中约 25 种，其余的要连 AI 服务。

    /// iPhone 自带翻译（Translation 框架）支持的语言，和 LanguageAvailability().supportedLanguages 对过（2026-12-13）
    static let appleCodes: Set<String> = [
        "en", "ja", "ko", "zh", "zh-Hant", "fr", "de", "es", "ru", "th", "vi",
        "ar", "da", "fi", "he", "hi", "id", "it", "ms", "nb", "nl", "pl", "pt", "sv", "tr", "uk",
    ]
    /// 这种语言要连 AI 服务才能翻译
    var needsAI: Bool { !Self.appleCodes.contains(code) }

    /// ISO 639-1 两个字母的语言，加上一些没有两字母代码、但用的人很多的语言（粤语、菲律宾语、宿务语……）
    private static let extraCodes = ["yue", "fil", "ceb", "haw", "hmn", "ckb", "ilo", "war", "pam", "bho", "mai", "mni",
                                     "sat", "doi", "kok", "awa", "mag", "nso", "tet", "ace", "ban", "min", "chr", "ast",
                                     "nds", "gsw", "frr", "lij", "szl", "scn"]
    /// 很少有人用、或者不是现代口语的语言（古教会斯拉夫语、沃拉普克语……），不放进列表
    private static let skipCodes: Set<String> = ["cu", "vo", "ie", "io", "ia", "pi", "ae", "sh", "mo", "in", "iw", "ji", "jw"]

    /// 常用的几种 + 其余所有语言
    static let everyLanguage: [TargetLanguage] = {
        let en = Locale(identifier: "en"), zh = Locale(identifier: "zh-Hans")
        let commonCodes = Set(all.map(\.code))
        var seen = Set<String>()
        let codes = Locale.LanguageCode.isoLanguageCodes.map(\.identifier).filter { $0.count == 2 } + extraCodes
        var more: [TargetLanguage] = []
        for c in codes where !commonCodes.contains(c) && !skipCodes.contains(c) && seen.insert(c).inserted {
            guard let english = en.localizedString(forLanguageCode: c), english != c,
                  let chinese = zh.localizedString(forLanguageCode: c), chinese != c else { continue }
            more.append(.init(code: c, label: chinese, promptName: english))
        }
        // iPhone 自带翻译也能翻的排前面（葡萄牙语、意大利语、阿拉伯语…），其余按名字排
        more.sort { a, b in
            if a.needsAI != b.needsAI { return !a.needsAI }
            return a.label.localizedStandardCompare(b.label) == .orderedAscending
        }
        return all + more
    }()

    /// 界面语言里的语言名（英文界面 Swahili、日文界面 スワヒリ語、中文界面 斯瓦希里语）
    static func localizedName(_ code: String) -> String {
        let ui = Locale(identifier: Bundle.main.preferredLocalizations.first ?? "en")
        guard let name = ui.localizedString(forLanguageCode: code), name != code else { return code }
        return name.prefix(1).uppercased() + name.dropFirst()
    }

    /// 用户的母语，按 iPhone 的语言（取第一个支持的）。决定新用户的默认设置：
    /// 输入方式（拼音 / 日文 / 英文）、键盘顶部的目标语言、对方的消息译成什么
    static let native: String = {
        for pref in Locale.preferredLanguages {
            let l = pref.lowercased()
            if l.hasPrefix("zh-hant") || l.hasPrefix("zh-tw") || l.hasPrefix("zh-hk") || l.hasPrefix("zh-mo") { return "zh-Hant" }
            if l.hasPrefix("zh") { return "zh" }
            let base = String(l.prefix { $0 != "-" && $0 != "_" })
            // 母语决定「对方的消息译成什么」，要选 iPhone 自带翻译也能翻的语言
            if find(base) != nil, all.contains(where: { $0.code == base }) || appleCodes.contains(base) { return base }
        }
        return "en"
    }()

    static var nativeIsChinese: Bool { native.hasPrefix("zh") }

    /// App 界面是不是中文（中文界面保留原来更紧凑的写法）
    static var uiIsChinese: Bool { Bundle.main.preferredLocalizations.first?.hasPrefix("zh") ?? false }

    /// 同一种语言（简体、繁体中文算同一种）
    static func sameLanguage(_ a: String?, _ b: String?) -> Bool {
        guard let a, let b else { return false }
        return a == b || (a.hasPrefix("zh") && b.hasPrefix("zh"))
    }

    /// 新用户键盘顶部默认的目标语言
    static var defaultTargets: [String] {
        switch native {
        case "zh", "zh-Hant": return ["en", "ja", "ko"]
        case "ja": return ["en", "zh", "ko"]
        case "ko": return ["en", "zh", "ja"]
        case "en": return ["ja", "zh", "ko"]
        default: return ["en", "zh", "ja"].filter { $0 != native }
        }
    }
}

final class SettingsStore {
    static let shared = SettingsStore()
    private let d = AppGroup.defaults

    static var claudeModels: [(id: String, name: String, note: String)] {
        [
            ("claude-opus-5-5", "Claude Opus 5.5", String(localized: "质量最好", comment: "Claude 模型说明")),
            ("claude-sonnet-5-5", "Claude Sonnet 5.5", String(localized: "均衡", comment: "Claude 模型说明")),
            ("claude-haiku-5-5", "Claude Haiku 5.5", String(localized: "最快最便宜", comment: "Claude 模型说明")),
        ]
    }

    /// 没选过：iOS 26 起默认 iPhone 自带翻译，装好就能用，不用先去申请 Key
    var provider: Provider {
        get {
            let p = Provider(rawValue: d.string(forKey: "provider") ?? "") ?? (AppleTranslation.isAvailable ? .apple : .claude)
            return p == .apple && !AppleTranslation.isAvailable ? .claude : p
        }
        set { d.set(newValue.rawValue, forKey: "provider") }
    }
    // MARK: Claude

    var claudeKey: String {
        get { Keychain.get("key.claude") ?? "" }
        set { Keychain.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), for: "key.claude") }
    }
    var claudeModel: String {
        get { d.string(forKey: "claudeModel") ?? "claude-opus-5-5" }
        set { d.set(newValue, forKey: "claudeModel") }
    }

    // MARK: 其他服务商（每家各存一份 Key 和模型）

    var presetID: String {
        get { d.string(forKey: "presetID") ?? "deepseek" }
        set { d.set(newValue, forKey: "presetID") }
    }
    var preset: ProviderPreset { ProviderPreset.find(presetID) ?? ProviderPreset.all[2] }

    func key(for preset: ProviderPreset) -> String { Keychain.get("key.\(preset.id)") ?? "" }
    func setKey(_ key: String, for preset: ProviderPreset) {
        Keychain.set(key.trimmingCharacters(in: .whitespacesAndNewlines), for: "key.\(preset.id)")
    }
    func model(for preset: ProviderPreset) -> String { d.string(forKey: "model.\(preset.id)") ?? preset.defaultModel }
    func setModel(_ model: String, for preset: ProviderPreset) {
        d.set(model.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "model.\(preset.id)")
    }
    /// 「自定义」的地址
    var customBaseURL: String {
        get { d.string(forKey: "customBaseURL") ?? "" }
        set { d.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "customBaseURL") }
    }

    /// 当前服务商的地址 / Key / 模型（翻译时用）
    var openAIBaseURL: String { preset.isCustom ? customBaseURL : preset.baseURL }
    var openAIKey: String { key(for: preset) }
    var openAIModel: String { model(for: preset) }

    // MARK: ChatGPT 订阅

    var chatgptModel: String {
        get { d.string(forKey: "chatgptModel") ?? "" }
        set { d.set(newValue, forKey: "chatgptModel") }
    }

    /// 用户同意把要翻译的文字发给所选的 AI 服务商（App Store 审核指南 5.1.2(i)）
    var aiConsent: Bool {
        get { d.bool(forKey: "aiConsent") }
        set { d.set(newValue, forKey: "aiConsent") }
    }

    // MARK: 旧版设置迁移：Key 从普通设置搬进钥匙串，「OpenAI 兼容接口」对上预设

    private func migrateIfNeeded() {
        guard !d.bool(forKey: "migratedV2") else { return }
        if let old = d.string(forKey: "claudeKey"), !old.isEmpty, Keychain.set(old, for: "key.claude") {
            d.removeObject(forKey: "claudeKey")
        }
        let oldBase = (d.string(forKey: "openAIBaseURL") ?? "").trimmingCharacters(in: .whitespaces)
        if !oldBase.isEmpty || d.string(forKey: "openAIKey") != nil {
            let normalized = oldBase.hasSuffix("/") ? String(oldBase.dropLast()) : oldBase
            let match = ProviderPreset.all.first { !$0.isCustom && $0.baseURL == normalized }
                ?? (oldBase.isEmpty ? ProviderPreset.find("deepseek")! : ProviderPreset.find("custom")!)
            presetID = match.id
            if match.isCustom { customBaseURL = oldBase }
            if let m = d.string(forKey: "openAIModel"), !m.isEmpty { setModel(m, for: match) }
            if let k = d.string(forKey: "openAIKey"), !k.isEmpty, Keychain.set(k, for: "key.\(match.id)") {
                d.removeObject(forKey: "openAIKey")
            }
        }
        d.set(true, forKey: "migratedV2")
    }

    /// 1.1：默认服务从 Claude 改成 iPhone 自带。以前没动过选择、但填了 Claude Key 的用户，继续用 Claude
    private func migrateDefaultProvider() {
        guard !d.bool(forKey: "migratedV3") else { return }
        if d.string(forKey: "provider") == nil, !claudeKey.isEmpty { provider = .claude }
        d.set(true, forKey: "migratedV3")
    }

    init() {
        migrateIfNeeded()
        migrateDefaultProvider()
    }

    var tone: Tone {
        get { Tone(rawValue: d.string(forKey: "tone") ?? "") ?? .casual }
        set { d.set(newValue.rawValue, forKey: "tone") }
    }
    /// 键盘上显示的目标语言（按顺序）
    var languageCodes: [String] {
        get { d.stringArray(forKey: "languageCodes") ?? TargetLanguage.defaultTargets }
        set { d.set(newValue, forKey: "languageCodes") }
    }
    var lastLanguageCode: String {
        get { d.string(forKey: "lastLanguageCode") ?? languageCodes.first ?? "en" }
        set { d.set(newValue, forKey: "lastLanguageCode") }
    }
    /// 读剪贴板时翻译成哪种语言
    var readLanguageCode: String {
        get { d.string(forKey: "readLanguageCode") ?? TargetLanguage.native }
        set { d.set(newValue, forKey: "readLanguageCode") }
    }
    // 拼音输入：模糊音、拼错纠正、联想
    private func flag(_ key: String, _ def: Bool) -> Bool { d.object(forKey: key) as? Bool ?? def }
    var fuzzyPingQiao: Bool { get { flag("fuzzyPingQiao", true) } set { d.set(newValue, forKey: "fuzzyPingQiao") } }
    var fuzzyNasal: Bool { get { flag("fuzzyNasal", true) } set { d.set(newValue, forKey: "fuzzyNasal") } }
    var fuzzyNL: Bool { get { flag("fuzzyNL", true) } set { d.set(newValue, forKey: "fuzzyNL") } }
    var fuzzyHF: Bool { get { flag("fuzzyHF", false) } set { d.set(newValue, forKey: "fuzzyHF") } }
    var fuzzyRL: Bool { get { flag("fuzzyRL", false) } set { d.set(newValue, forKey: "fuzzyRL") } }
    /// 日文用 12 键假名键盘（false = 罗马字全键盘）。日文用户默认假名键盘（和 iPhone 自带的一样）
    var japaneseKana: Bool {
        get { flag("japaneseKana", TargetLanguage.native == "ja") } set { d.set(newValue, forKey: "japaneseKana") }
    }
    /// 拼音用九宫格（false = 全键盘）
    var pinyinT9: Bool { get { flag("pinyinT9", false) } set { d.set(newValue, forKey: "pinyinT9") } }
    var typoCorrection: Bool { get { flag("typoCorrection", true) } set { d.set(newValue, forKey: "typoCorrection") } }
    var predictions: Bool { get { flag("predictions", true) } set { d.set(newValue, forKey: "predictions") } }
    /// 候选里出表情（打「哈哈」有 😄，和 Mac 版一样默认开）
    var emojiCandidates: Bool { get { flag("emojiCandidates", true) } set { d.set(newValue, forKey: "emojiCandidates") } }
    /// 记住常用词：选过 / 打过的词排前面，按习惯联想下一个词（只存在手机上）
    var learnWords: Bool { get { flag("learnWords", true) } set { d.set(newValue, forKey: "learnWords") } }
    /// 打字时按键轻震
    var keyHaptics: Bool { get { flag("keyHaptics", true) } set { d.set(newValue, forKey: "keyHaptics") } }
    /// 键盘皮肤：system / typewriter / mahjong / jelly（KeyboardSkin 的 rawValue）
    var keyboardSkin: String { get { d.string(forKey: "keyboardSkin") ?? "system" } set { d.set(newValue, forKey: "keyboardSkin") } }
    /// 键盘背景：skin（跟皮肤）/ color / photo / transparent
    var keyboardBackdrop: String { get { d.string(forKey: "keyboardBackdrop") ?? "skin" } set { d.set(newValue, forKey: "keyboardBackdrop") } }
    /// 背景颜色 0xRRGGBB
    var keyboardBackdropColor: Int { get { d.object(forKey: "keyboardBackdropColor") as? Int ?? 0xF8C8D4 } set { d.set(newValue, forKey: "keyboardBackdropColor") } }
    /// 照片上盖的黑色 0～0.6
    var keyboardBackdropDim: Double { get { d.object(forKey: "keyboardBackdropDim") as? Double ?? 0.15 } set { d.set(newValue, forKey: "keyboardBackdropDim") } }
    /// 照片的整体颜色 0xRRGGBB
    var keyboardBackdropTone: Int { get { d.object(forKey: "keyboardBackdropTone") as? Int ?? 0x808080 } set { d.set(newValue, forKey: "keyboardBackdropTone") } }
    /// 换照片的时间：键盘看到它变了才重新读照片
    var keyboardBackdropStamp: Double { get { d.double(forKey: "keyboardBackdropStamp") } set { d.set(newValue, forKey: "keyboardBackdropStamp") } }
    /// 左下角「中 / 英 / 日」里要哪几种输入语言。默认：母语 + 英文；中文、日文用户也带上日文
    var inputPinyin: Bool {
        get { flag("inputPinyin", TargetLanguage.native == "zh") } set { d.set(newValue, forKey: "inputPinyin") }
    }
    /// 繁体中文（拼音打出繁体字）：台湾、香港、澳门用户默认打开
    var inputHant: Bool {
        get { flag("inputHant", TargetLanguage.native == "zh-Hant") } set { d.set(newValue, forKey: "inputHant") }
    }
    /// 韩文（两班式）
    var inputKorean: Bool {
        get { flag("inputKorean", TargetLanguage.native == "ko") } set { d.set(newValue, forKey: "inputKorean") }
    }
    var inputEnglish: Bool { get { flag("inputEnglish", true) } set { d.set(newValue, forKey: "inputEnglish") } }
    /// 俄文（ЙЦУКЕН）、越南文（Telex）、泰文（Kedmanee）、西班牙文、法文、德文：母语是这种语言时默认打开
    var inputRussian: Bool { get { flag("inputRussian", TargetLanguage.native == "ru") } set { d.set(newValue, forKey: "inputRussian") } }
    var inputVietnamese: Bool { get { flag("inputVietnamese", TargetLanguage.native == "vi") } set { d.set(newValue, forKey: "inputVietnamese") } }
    var inputThai: Bool { get { flag("inputThai", TargetLanguage.native == "th") } set { d.set(newValue, forKey: "inputThai") } }
    var inputSpanish: Bool { get { flag("inputSpanish", TargetLanguage.native == "es") } set { d.set(newValue, forKey: "inputSpanish") } }
    var inputFrench: Bool { get { flag("inputFrench", TargetLanguage.native == "fr") } set { d.set(newValue, forKey: "inputFrench") } }
    var inputGerman: Bool { get { flag("inputGerman", TargetLanguage.native == "de") } set { d.set(newValue, forKey: "inputGerman") } }
    var inputPortuguese: Bool { get { flag("inputPortuguese", TargetLanguage.native == "pt") } set { d.set(newValue, forKey: "inputPortuguese") } }
    /// 五笔 86（默认不开，会五笔的人自己打开）
    var inputWubi: Bool { get { flag("inputWubi", false) } set { d.set(newValue, forKey: "inputWubi") } }
    var inputJapanese: Bool {
        get { flag("inputJapanese", TargetLanguage.nativeIsChinese || TargetLanguage.native == "ja") }
        set { d.set(newValue, forKey: "inputJapanese") }
    }
    /// 左下角轮流切换的顺序：母语的输入方式排第一。都关掉时至少留母语的
    var inputModeOrder: [String] {
        let base: [String]
        switch TargetLanguage.native {
        case "zh": base = ["pinyin", "hant", "wubi", "english", "japanese", "korean"]
        case "zh-Hant": base = ["hant", "pinyin", "wubi", "english", "japanese", "korean"]
        case "ja": base = ["japanese", "english", "pinyin", "hant", "wubi", "korean"]
        case "ko": base = ["korean", "english", "japanese", "pinyin", "hant", "wubi"]
        default: base = ["english", "japanese", "korean", "pinyin", "hant", "wubi"]
        }
        // 新加的语言接在后面；母语是其中一种时排第一
        let more = ["russian", "vietnamese", "thai", "spanish", "french", "german", "portuguese"]
        let codes = ["russian": "ru", "vietnamese": "vi", "thai": "th", "spanish": "es", "french": "fr", "german": "de", "portuguese": "pt"]
        if let mine = more.first(where: { codes[$0] == TargetLanguage.native }) {
            return [mine] + base + more.filter { $0 != mine }
        }
        return base + more
    }
    var inputModes: [String] {
        let order = inputModeOrder
        let on = order.filter {
            switch $0 {
            case "pinyin": return inputPinyin
            case "english": return inputEnglish
            case "wubi": return inputWubi
            case "hant": return inputHant
            case "korean": return inputKorean
            case "russian": return inputRussian
            case "vietnamese": return inputVietnamese
            case "thai": return inputThai
            case "spanish": return inputSpanish
            case "french": return inputFrench
            case "german": return inputGerman
            case "portuguese": return inputPortuguese
            default: return inputJapanese
            }
        }
        return on.isEmpty ? [order[0]] : on
    }
    /// 英文拼错时空格自动纠正
    var englishAutocorrect: Bool { get { flag("englishAutocorrect", true) } set { d.set(newValue, forKey: "englishAutocorrect") } }
    /// 上次用的输入语言（pinyin / hant / english / japanese / korean…）
    var lastInputMode: String {
        get { d.string(forKey: "lastInputMode") ?? inputModes[0] }
        set { d.set(newValue, forKey: "lastInputMode") }
    }

    /// 拷贝外文后，键盘自动显示译文
    var autoReadClipboard: Bool {
        get { d.object(forKey: "autoReadClipboard") as? Bool ?? true }
        set { d.set(newValue, forKey: "autoReadClipboard") }
    }

    /// 第一次打开的引导（选语言、下载语言包、免费体验）走完了
    var onboardingDone: Bool {
        get { d.bool(forKey: "onboardingDone") }
        set { d.set(newValue, forKey: "onboardingDone") }
    }

    /// 键盘出现过并且有完全访问（由键盘扩展写入，App 的「开始使用」用来打勾）
    var keyboardReady: Bool {
        get { d.bool(forKey: "keyboardReady") }
        set { d.set(newValue, forKey: "keyboardReady") }
    }

    var languages: [TargetLanguage] { languageCodes.compactMap(TargetLanguage.find) }

    /// 设置页里显示的模型名
    var modelTitle: String {
        if usesAppleTranslation { return DeviceWording.adapt(String(localized: "iPhone 自带翻译")) }
        switch provider {
        case .apple: return DeviceWording.adapt(String(localized: "iPhone 自带翻译"))
        case .claude:
            return Self.claudeModels.first { $0.id == claudeModel }?.name ?? claudeModel
        case .chatgpt:
            return chatgptModel.isEmpty ? "ChatGPT" : "ChatGPT · \(chatgptModel)"
        case .openAICompatible:
            let name = preset.shortName
            return openAIModel.isEmpty ? name : "\(name) · \(openAIModel)"
        }
    }

    /// 选的 AI 服务填好了（Key、模型都有）
    var aiConfigured: Bool {
        switch provider {
        case .apple: return false
        case .claude: return !claudeKey.isEmpty
        case .chatgpt: return ChatGPTAuth.isConnected && !chatgptModel.isEmpty
        case .openAICompatible: return !openAIKey.isEmpty && !openAIBaseURL.isEmpty && !openAIModel.isEmpty
        }
    }

    /// 用 iPhone 自带翻译：选了它，或者选的 AI 服务还没填好（填好 Key 就自动换成 AI）
    var usesAppleTranslation: Bool { AppleTranslation.isAvailable && !aiConfigured }

    /// 能翻译（iPhone 自带翻译的语言包可能还要下载，翻译时再提示）
    var isConfigured: Bool { AppleTranslation.isAvailable || aiConfigured }

    /// 用 AI 服务时要用户同意把文字发出去；iPhone 自带翻译不发给任何人，不用同意
    var consentOK: Bool { aiConsent || usesAppleTranslation }
}
