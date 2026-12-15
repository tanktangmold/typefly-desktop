import AppKit

/// Mac 输入法正在打的一个词是哪种语言：俄 韩 越 泰 西 法 德 葡（WordLanguage，iPhone 共用）或英文。
/// 英文和 iPhone、Windows 一样一个词一个词地打（用户 2026-12-13：「英文不像手机那样一个词一个词打，只有字母」）
enum TypedLanguage: Equatable {
    case word(WordLanguage)
    case english

    var code: String {
        switch self {
        case .word(let wl): wl.code
        case .english: "en"
        }
    }

    /// 选了候选后面加空格（泰文没有）
    var spacesBetweenWords: Bool {
        if case .word(let wl) = self { return wl.spacesBetweenWords }
        return true
    }

    /// 数字键选候选（泰文数字键是字母）
    var digitsPick: Bool {
        if case .word(let wl) = self { return wl.digitsPick }
        return true
    }

    var wordLanguage: WordLanguage? {
        if case .word(let wl) = self { return wl }
        return nil
    }
}

/// 正在打的一个词：俄文等交给 WordComposer（韩文拼音节、越南文 Telex），英文就是打的字母原样
struct MacWord {
    let language: TypedLanguage
    private var composer: WordComposer?
    private var letters: [Character] = []

    init(_ language: TypedLanguage) {
        self.language = language
        if let wl = language.wordLanguage { composer = WordComposer(wl) }
    }

    var isEmpty: Bool { composer?.isEmpty ?? letters.isEmpty }
    var text: String { composer?.text ?? String(letters) }

    mutating func add(_ ch: Character) {
        if composer != nil { composer!.add(ch) } else { letters.append(ch) }
    }

    mutating func deleteBackward() {
        if composer != nil { composer!.deleteBackward() } else if !letters.isEmpty { letters.removeLast() }
    }
}

/// 英文候选（Mac）：系统词典 NSSpellChecker（补全、拼错时的猜测）+ 常用词表 words_en.txt（EnglishWords，常用的排前面，
/// 人名、公司名、新词）+ 自己打过的词。和 iPhone 键盘、Windows 版一样：
/// 第一个是打的原样；空格时自动纠正只在「英文自动纠错」开着、而且拼错了时（纠正的那个高亮）
enum EnglishSuggester {
    struct Result {
        var suggestions = WordSuggestions()
        /// 系统词典认为拼错了（回车、标点原样上屏时不记住它，免得以后不再纠正）
        var misspelled = false
    }

    nonisolated(unsafe) private static var tag = NSSpellChecker.uniqueSpellDocumentTag()

    /// 和 iPhone 键盘一样的常见打法（不打撇号、常见拼错）
    static let commonFixes: [String: String] = [
        "i": "I", "im": "I'm", "ive": "I've", "id've": "I'd've",
        "dont": "don't", "cant": "can't", "wont": "won't", "didnt": "didn't", "doesnt": "doesn't",
        "isnt": "isn't", "wasnt": "wasn't", "arent": "aren't", "werent": "weren't", "havent": "haven't",
        "hasnt": "hasn't", "hadnt": "hadn't", "couldnt": "couldn't", "shouldnt": "shouldn't", "wouldnt": "wouldn't",
        "youre": "you're", "theyre": "they're", "thats": "that's", "whats": "what's", "theres": "there's",
        "hows": "how's", "wheres": "where's", "whos": "who's", "youll": "you'll", "youve": "you've", "theyll": "they'll",
        "helo": "hello", "wat": "what", "wich": "which", "alot": "a lot", "thnk": "think", "yuo": "you",
        "sory": "sorry", "realy": "really", "cna": "can", "nad": "and", "samle": "sample", "metting": "meeting",
        "tahnks": "thanks", "thansk": "thanks", "pleae": "please", "plz": "please",
    ]

    /// word：正在打的词；learned：自己打过的、以它开头的更长的词（常用的在前）；userKnows：这个词自己打过（不纠正）
    static func suggest(_ word: String, learned: [String], userKnows: Bool, autocorrect: Bool, limit: Int = 18) -> Result {
        guard !word.isEmpty else { return Result() }
        let sc = NSSpellChecker.shared
        let range = NSRange(location: 0, length: (word as NSString).length)
        let capital = word.first?.isUppercase == true
        let allCaps = word.count > 1 && word == word.uppercased() && word != word.lowercased()
        func matchCase(_ w: String) -> String {
            if allCaps { return w.uppercased() }
            return capital && w == w.lowercased() ? w.prefix(1).uppercased() + w.dropFirst() : w
        }
        let en = EnglishWords.shared

        // 1. 自己打过的（专有名词保留自己的写法）
        let mine = learned.map { $0 == $0.lowercased() ? matchCase($0) : $0 }
        // 2. 常用词表 + 系统词典的补全，常用的在前
        let system = sc.completions(forPartialWordRange: range, in: word, language: "en", inSpellDocumentWithTag: tag) ?? []
        let comps = en.merged(word, system: Array(system.prefix(12)), limit: limit).map(matchCase)
        // 3. 拼错了：系统的纠正和猜测（照系统的顺序：helo → hello，不是更常用的 help）。
        // 词中间有大写的（WhatsApp、iPhone）是名字，带撇号的（don't）是缩写，词表里有的、自己打过的：都不算拼错
        let inner = word.dropFirst().contains(where: \.isUppercase)
        let known = userKnows || inner || word.contains("'") || en.contains(word)
        let unfinished = word.hasSuffix("-")
        func systemSaysMisspelled() -> Bool {
            sc.checkSpelling(of: word, startingAt: 0, language: "en", wrap: false, inSpellDocumentWithTag: tag, wordCount: nil).location != NSNotFound
        }
        let misspelled = !known && !unfinished && systemSaysMisspelled()
        // 打的就是词表里的专有名词、只差大小写（tokyo → Tokyo、iphone → iPhone、whatsapp → WhatsApp）
        let caseForm = allCaps ? nil : en.completions(prefix: word, limit: 8).first {
            $0.lowercased() == word.lowercased() && $0 != word && $0 != $0.lowercased()
        }
        var guesses: [String] = []
        if misspelled {
            if let c = sc.correction(forWordRange: range, in: word, language: "en", inSpellDocumentWithTag: tag) { guesses.append(c) }
            guesses += (sc.guesses(forWordRange: range, in: word, language: "en", inSpellDocumentWithTag: tag) ?? []).prefix(6)
            guesses = guesses.filter { !$0.contains(" ") }
        }

        // 空格自动换成的纠正：常见打法（dont → don't、i → I），或者系统最可能的那个（只差一两个字母）
        var correction: String?
        if autocorrect, !inner, !unfinished {
            if !userKnows, let common = commonFixes[word.lowercased()] {   // 自己点过原样的（选了 helo）不再换
                correction = word == word.lowercased() || common.first == "I" ? common : matchCase(common)
            } else if misspelled, word.count >= 2,
                      let g = WordSuggester.pickCorrection(word, guesses, maxCost: word.count >= 7 ? 2 : 1, fold: { $0.lowercased() },
                                                         rank: { en.rank($0) }) {
                // 照手误代价挑（lpan → plan、siick → sick，不是系统排第一的 loan、stick）；分不出来就不换
                correction = matchCase(g)
            } else if let caseForm, word == word.lowercased(), word.count >= 3, !userKnows, systemSaysMisspelled() {
                // 全小写打的专有名词，系统词典也不认小写的：空格换成正确的大小写（和 iPhone 系统键盘一样）
                correction = caseForm
            }
            if correction == word { correction = nil }
        }

        var ordered: [String] = []
        var seen: Set<String> = [word.lowercased()]
        func add(_ w: String) {
            guard seen.insert(w.lowercased()).inserted else { return }
            ordered.append(w)
        }
        // 空格换成的纠正排在原样后面（高亮的就在旁边）。打的还是常用词的开头（warran → warranty）时不挪：
        // 补全照常用程度排在前面，纠正的词在后面高亮（和 Windows 一样）
        let promote = correction != nil && en.completions(prefix: word, limit: 1).isEmpty
        if promote, let c = correction { ordered.append(c); seen.insert(c.lowercased()) }
        // 只差大小写的专有名词排在最前
        if let caseForm, !(promote && caseForm == correction) { ordered.append(caseForm) }
        mine.forEach(add)
        comps.forEach(add)
        guesses.map(matchCase).forEach(add)
        var items = [word] + ordered.prefix(limit)
        if let c = correction, !items.contains(c) { items.insert(c, at: 1) }
        return Result(suggestions: WordSuggestions(items: items, correction: correction, replacing: word), misspelled: misspelled)
    }
}
