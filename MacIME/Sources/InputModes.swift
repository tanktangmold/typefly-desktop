import Carbon
import Foundation

/// 自由输入法的几种输入语言（和 iPhone 键盘左下角「中 / 英 / 日」一样，始终是一个键盘）：
/// 简体拼音、繁體拼音、日本語（罗马字）、English，以及俄 韩 越 泰 西 法 德 葡（一个词一个词地打，见 WordLanguages.swift）。
/// 打字时字下面那排按钮最左边的「中 日 英」点一下就换；设置面板「输入语言」里选出现哪几个。
/// 用户 2026-12-11：不要去系统里切输入法；每种语言都要有完整的词库。
enum InputMode: String, CaseIterable {
    case pinyin, hant, japanese, english
    case korean, russian, vietnamese, thai, spanish, french, german, portuguese

    /// 一个词一个词打的语言（俄 韩 越 泰 西 法 德）；拼音、日文、英文是 nil
    var word: WordLanguage? {
        switch self {
        case .korean: .korean
        case .russian: .russian
        case .vietnamese: .vietnamese
        case .thai: .thai
        case .spanish: .spanish
        case .french: .french
        case .german: .german
        case .portuguese: .portuguese
        default: nil
        }
    }

    /// 一个词一个词打的语言：俄 韩 越 泰 西 法 德 葡和英文（英文 1.0.29 起也有候选）；拼音、日文是 nil
    var typed: TypedLanguage? {
        if self == .english { return .english }
        return word.map { .word($0) }
    }

    /// 打出来的是哪种语言（译成的语言里不出现它）
    var language: String {
        switch self {
        case .pinyin: "zh"
        case .hant: "zh-Hant"
        case .japanese: "ja"
        case .english: "en"
        default: word!.code
        }
    }

    /// 不带键盘布局的语言名：「日文（罗马字）」→「日文」
    var shortName: String { label.components(separatedBy: "（").first ?? label }

    var label: String {
        switch self {
        case .pinyin: String(localized: "中文简体（拼音）")
        case .hant: String(localized: "中文繁体（拼音）")
        case .japanese: String(localized: "日文（罗马字）")
        case .english: String(localized: "英文")
        case .korean: String(localized: "韩文（两班式）")
        case .russian: String(localized: "俄文（ЙЦУКЕН）")
        case .vietnamese: String(localized: "越南文（Telex）")
        case .thai: String(localized: "泰文（Kedmanee）")
        case .spanish: String(localized: "西班牙文")
        case .french: String(localized: "法文")
        case .german: String(localized: "德文")
        case .portuguese: String(localized: "葡萄牙文")
        }
    }

    /// 单按 Shift 换过去时光标旁显示的名字（不带键盘布局）
    var name: String {
        switch self {
        case .pinyin: String(localized: "中文简体")
        case .hant: String(localized: "中文繁体")
        case .japanese: String(localized: "日文")
        case .english: String(localized: "英文")
        case .korean: String(localized: "韩文")
        case .russian: String(localized: "俄文")
        case .vietnamese: String(localized: "越南文")
        case .thai: String(localized: "泰文")
        case .spanish: String(localized: "西班牙文")
        case .french: String(localized: "法文")
        case .german: String(localized: "德文")
        case .portuguese: String(localized: "葡萄牙文")
        }
    }

    /// 「中 日 英」按钮上的一个字
    var short: String {
        switch self {
        case .pinyin: String(localized: "中", comment: "输入语言按钮：简体中文")
        case .hant: String(localized: "繁", comment: "输入语言按钮：繁体中文")
        case .japanese: String(localized: "日", comment: "输入语言按钮：日文")
        case .english: String(localized: "英", comment: "输入语言按钮：英文")
        case .korean: String(localized: "韩", comment: "输入语言按钮：韩文")
        case .russian: String(localized: "俄", comment: "输入语言按钮：俄文")
        case .vietnamese: String(localized: "越", comment: "输入语言按钮：越南文")
        case .thai: String(localized: "泰", comment: "输入语言按钮：泰文")
        case .spanish: String(localized: "西", comment: "输入语言按钮：西班牙文")
        case .french: String(localized: "法", comment: "输入语言按钮：法文")
        case .german: String(localized: "德", comment: "输入语言按钮：德文")
        case .portuguese: String(localized: "葡", comment: "输入语言按钮：葡萄牙文")
        }
    }

    /// 和 iPhone 一样的默认：母语那种 + 英文；中文、日文母语也带上日文。俄 韩 越 泰 西 法 德只有母语是它时默认打开
    var onByDefault: Bool {
        let native = TargetLanguage.native
        switch self {
        case .pinyin: return native == "zh"
        case .hant: return native == "zh-Hant"
        case .english: return true
        case .japanese: return TargetLanguage.nativeIsChinese || native == "ja"
        default: return native == language
        }
    }

    /// 按钮的顺序：中 繁 日 英，再接 韩 俄 越 泰 西 法 德（母语那种排第一）
    static var ordered: [InputMode] {
        let words: [InputMode] = [.korean, .russian, .vietnamese, .thai, .spanish, .french, .german, .portuguese]
        switch TargetLanguage.native {
        case "zh": return [.pinyin, .hant, .japanese, .english] + words
        case "zh-Hant": return [.hant, .pinyin, .japanese, .english] + words
        case "ja": return [.japanese, .english, .pinyin, .hant] + words
        default:
            let base: [InputMode] = [.english, .japanese, .pinyin, .hant] + words
            guard let mine = words.first(where: { $0.language == TargetLanguage.native }) else { return base }
            return [mine] + base.filter { $0 != mine }
        }
    }

    /// 设置里打开的（都关了就留母语那种）
    static var enabled: [InputMode] {
        let on = Set(Prefs.inputLanguages)
        let list = ordered.filter { on.contains($0.rawValue) }
        return list.isEmpty ? [ordered[0]] : list
    }

    /// 输入法进程启动时：系统里只留一个「自由输入法」（1.0.6–1.0.8 加过的几种输入方式从系统列表里去掉）
    static func setUp() {
        TISRegisterInputSource(Bundle.main.bundleURL as CFURL)
    }
}

/// WordMemory、Hant 在 iPhone 键盘里是 @MainActor。输入法的按键本来就在主线程上（IMK），这里直接借用
struct MainMemory {
    func flush() { MainActor.assumeIsolated { WordMemory.shared.flush() } }
    func learnNext(after prev: String?, _ word: String) { MainActor.assumeIsolated { WordMemory.shared.learnNext(after: prev, word) } }
    func learnJapanese(reading: String, word: String) {
        MainActor.assumeIsolated { WordMemory.shared.learnJapanese(reading: reading, word: word) }
    }
    func japanese(exactly reading: String) -> [String] { MainActor.assumeIsolated { WordMemory.shared.japanese(exactly: reading) } }
    func japanese(startingWith reading: String) -> [(reading: String, word: String)] {
        MainActor.assumeIsolated { WordMemory.shared.japanese(startingWith: reading) }
    }
    func japaneseLookup() -> JapaneseEngine.LearnedLookup? { MainActor.assumeIsolated { WordMemory.shared.japaneseLookup() } }
    func learnWord(_ w: String, language: String, atSentenceStart: Bool) {
        MainActor.assumeIsolated { WordMemory.shared.learnWord(w, language: language, atSentenceStart: atSentenceStart) }
    }
    func words(_ language: String) -> [String: Int] { MainActor.assumeIsolated { WordMemory.shared.words(language) } }
    /// 英文（和 iPhone 记在同一种格式里）：打过的词、以它开头打过的更长的词
    func learnEnglish(_ w: String, atSentenceStart: Bool) {
        MainActor.assumeIsolated { WordMemory.shared.learnEnglish(w, atSentenceStart: atSentenceStart) }
    }
    func englishCount(_ w: String) -> Int { MainActor.assumeIsolated { WordMemory.shared.englishCount(w) } }
    func englishCompletions(prefix: String) -> [String] {
        MainActor.assumeIsolated { WordMemory.shared.englishCompletions(prefix: prefix) }
    }
    static func hant(_ s: String) -> String { MainActor.assumeIsolated { Hant.convert(s) } }
}

/// 日文常用说法（Resources/ja_phrases.txt）：打出读音开头两个假名以上，整句就排在前面几个，
/// 不用一个假名一个假名地打完（あり → ありがとうございます）。和 iPhone 系统键盘的预测一样。
enum JapanesePhrases {
    /// 测试时可以指定文件
    nonisolated(unsafe) static var fileURL: URL? = Bundle.main.url(forResource: "ja_phrases", withExtension: "txt")
    nonisolated(unsafe) private static var cache: [(reading: String, word: String)]?

    static var all: [(reading: String, word: String)] {
        if let cache { return cache }
        var list: [(reading: String, word: String)] = []
        if let url = fileURL, let text = try? String(contentsOf: url, encoding: .utf8) {
            for line in text.split(separator: "\n") where !line.hasPrefix("#") {
                let p = line.split(separator: "\t")
                if p.count == 2 { list.append((String(p[0]), String(p[1]))) }
            }
        }
        cache = list
        return list
    }

    /// 读音以 reading 开头的说法，常用的在前
    static func matches(_ reading: String, limit: Int = 3) -> [(reading: String, word: String)] {
        guard reading.count >= 2 else { return [] }
        var out: [(reading: String, word: String)] = []
        var seen = Set<String>()
        for p in all where p.reading.hasPrefix(reading) && seen.insert(p.word).inserted {
            out.append(p)
            if out.count == limit { break }
        }
        return out
    }
}
