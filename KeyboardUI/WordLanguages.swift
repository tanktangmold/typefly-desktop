import Foundation
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// 拼音、日文、英文以外的输入语言：俄文、韩文、越南文、泰文、西班牙文、法文、德文、葡萄牙文。
/// 一个词一个词地打：正在打的词（下划线 / 光标前）下面出候选，空格上屏。
/// 词库 = 系统词典（Mac NSSpellChecker、iPhone UITextChecker、Windows ISpellChecker：补全、纠错，完整）
///      + 常用词表（Resources/words_<语言>.txt，常用的排前面；系统没有这种语言的词典时也能补全）
///      + 用户自己打过的词（WordMemory，排最前面、不被纠正）。
/// iPhone、Mac 共用这个文件；Windows 版照这里的键位表和规则移植（WindowsIME）。
enum WordLanguage: String, CaseIterable {
    case russian, korean, vietnamese, thai, spanish, french, german, portuguese

    var code: String {
        switch self {
        case .russian: "ru"
        case .korean: "ko"
        case .vietnamese: "vi"
        case .thai: "th"
        case .spanish: "es"
        case .french: "fr"
        case .german: "de"
        case .portuguese: "pt"
        }
    }

    init?(code: String) {
        guard let l = Self.allCases.first(where: { $0.code == code }) else { return nil }
        self = l
    }

    /// iPhone：长按字母键弹出的重音字母（和 iPhone 自带的这种语言的键盘一样，第一个是字母本身）。nil = 这个键没有
    func accents(_ letter: String) -> [String]? {
        let m: [String: [String]]
        switch self {
        case .portuguese:
            m = ["a": ["á", "à", "â", "ã"], "e": ["é", "ê", "è"], "i": ["í"], "o": ["ó", "ô", "õ"],
                 "u": ["ú", "ü"], "c": ["ç"]]
        case .spanish:
            m = ["a": ["á"], "e": ["é"], "i": ["í"], "o": ["ó"], "u": ["ú", "ü"], "n": ["ñ"]]
        case .french:
            m = ["a": ["à", "â", "æ"], "e": ["é", "è", "ê", "ë"], "i": ["î", "ï"], "o": ["ô", "œ"],
                 "u": ["ù", "û", "ü"], "c": ["ç"], "y": ["ÿ"]]
        case .german:
            m = ["a": ["ä"], "o": ["ö"], "u": ["ü"], "s": ["ß"]]
        default:
            return nil
        }
        return m[letter].map { [letter] + $0 }
    }

    /// 拼错时空格自动换成纠正（越南文声调、韩文、泰文没法可靠地猜，只出候选不自动换）
    var autocorrects: Bool { self == .russian || self == .spanish || self == .french || self == .german || self == .portuguese }
    /// 词和词之间有空格（泰文没有：选了候选不加空格）
    var spacesBetweenWords: Bool { self != .thai }
    /// 数字键选候选（泰文键盘上数字键是泰文字母）
    var digitsPick: Bool { self != .thai }
    /// 有大小写
    var hasCase: Bool { self != .korean && self != .thai }

    /// iPhone：光标前连着的这些字算正在打的词（取出来查候选）
    func isWordChar(_ c: Character) -> Bool {
        let us = c.unicodeScalars
        switch self {
        case .russian: return c == "-" || us.allSatisfy { (0x400...0x4FF).contains($0.value) }
        case .korean: return us.allSatisfy { (0xAC00...0xD7A3).contains($0.value) || (0x3131...0x318E).contains($0.value) }
        case .thai: return us.allSatisfy { (0xE01...0xE4E).contains($0.value) } && c != "฿"
        case .vietnamese: return c.isLetter
        case .spanish, .french, .german, .portuguese: return c.isLetter || c == "'" || c == "-"
        }
    }

    // MARK: - 实体键盘（Mac、Windows）：美式键盘上按出的字符 → 这种语言的字

    /// 返回 nil：不是这种语言的字母键（标点、数字等照原来的处理）。
    /// 越南文返回按的字母本身（Telex 由 WordComposer 转），韩文返回字母（자모）
    func physicalKey(_ ch: Character, shift: Bool) -> Character? {
        switch self {
        case .russian: return Self.russianPC[ch]
        case .thai: return Self.kedmanee[ch]
        case .korean:
            guard ch.isASCII, ch.isLetter else { return nil }
            return Hangul.jamo(for: String(ch).lowercased(), shift: shift)
        case .vietnamese, .spanish, .french, .german, .portuguese:
            return ch.isASCII && ch.isLetter ? ch : nil
        }
    }

    /// 俄文 ЙЦУКЕН（Windows「俄语」键盘的位置，Mac「俄语 – PC」一样）：字母、ё、标点、上档数字
    static let russianPC: [Character: Character] = {
        var m: [Character: Character] = [:]
        let lower = Array("`qwertyuiop[]asdfghjkl;'zxcvbnm,.")
        let ru = Array("ёйцукенгшщзхъфывапролджэячсмитьбю")
        let upper = Array("~QWERTYUIOP{}ASDFGHJKL:\"ZXCVBNM<>")
        for (i, c) in lower.enumerated() { m[c] = ru[i] }
        for (i, c) in upper.enumerated() { m[c] = Character(String(ru[i]).uppercased()) }
        // 不是字母的键：/ 是句号，⇧/ 是逗号，上档数字是俄文键盘的符号
        let extra: [Character: Character] = ["/": ".", "?": ",", "@": "\"", "#": "№", "$": ";", "^": ":", "&": "?", "|": "/"]
        for (k, v) in extra { m[k] = v }
        return m
    }()

    /// 泰文 Kedmanee（泰国标准键盘）。` 键留给表情包
    static let kedmanee: [Character: Character] = {
        let base: [(String, String)] = [
            ("1234567890-=", "ๅ/-ภถุึคตจขช"),
            ("qwertyuiop[]\\", "ๆไำพะัีรนยบลฃ"),
            ("asdfghjkl;'", "ฟหกดเ้่าสวง"),
            ("zxcvbnm,./", "ผปแอิืทมใฝ"),
            ("!@#$%^&*()_+", "+๑๒๓๔ู฿๕๖๗๘๙"),
            ("QWERTYUIOP{}|", "๐\"ฎฑธํ๊ณฯญฐ,ฅ"),
            ("ASDFGHJKL:\"", "ฤฆฏโฌ็๋ษศซ."),
            ("ZXCVBNM<>?", "()ฉฮฺ์?ฒฬฦ"),
        ]
        var m: [Character: Character] = [:]
        for (keys, th) in base {
            for (k, t) in zip(Array(keys), Array(th.unicodeScalars).map { Character($0) }) { m[k] = t }
        }
        return m
    }()

    /// Mac 美式键盘的 ⌥ 死键（⌥e 再按 e = é）：西、法、德文用。返回 nil 不是死键
    static func deadKey(_ base: Character) -> String? {
        switch base {
        case "e": "\u{301}"   // ´
        case "`": "\u{300}"   // `
        case "i": "\u{302}"   // ˆ
        case "u": "\u{308}"   // ¨
        case "n": "\u{303}"   // ˜
        default: nil
        }
    }

    /// ⌥ 直接出的字母（美式键盘：⌥c = ç，⌥s = ß）
    static func optionLetter(_ base: Character, shift: Bool) -> Character? {
        switch base {
        case "c": shift ? "Ç" : "ç"
        case "s": shift ? nil : "ß"
        case "o": shift ? "Ø" : "ø"
        case "a": shift ? "Å" : "å"
        case "q": shift ? "Œ" : "œ"
        case "'": shift ? "Æ" : "æ"
        default: nil
        }
    }

    /// 死键 + 字母 → 带符号的字母（没有这个组合返回 nil）
    static func accented(_ letter: Character, _ mark: String) -> Character? {
        let s = (String(letter) + mark).precomposedStringWithCanonicalMapping
        return s.count == 1 && s.unicodeScalars.count == 1 ? s.first : nil
    }
}

// MARK: - 正在打的一个词

/// Mac、iPhone 共用：按一个键加一个字（韩文是字母，越南文是 Telex 按键），退格退一个键，text 是显示的样子
struct WordComposer {
    let language: WordLanguage
    private(set) var keys: [Character] = []

    init(_ language: WordLanguage) { self.language = language }

    var isEmpty: Bool { keys.isEmpty }

    var text: String {
        switch language {
        case .vietnamese: return Telex.apply(keys)
        case .korean:
            var c = Hangul.Composer()
            var done = ""
            for j in keys {
                if Hangul.isVowel(j) || Hangul.initials.contains(j) || Hangul.finals.contains(j) { done += c.feed(j) }
                else { done += c.text; c.reset(); done.append(j) }
            }
            return done + c.text
        case .thai: return Self.thaiOrder(String(keys))
        default: return String(keys)
        }
    }

    /// 泰文：声调符号（่ ้ ๊ ๋）先打、上下元音（ั ิ ี ึ ื ุ ู ฺ）后打时，换成标准顺序（辅音 + 元音 + 声调）。
    /// 反过来的顺序在泰文里从来不对，屏幕上看着一样，却查不到词、搜不到（和系统泰文键盘一样不让用户自己注意）
    static func thaiOrder(_ s: String) -> String {
        var u = Array(s.unicodeScalars)
        guard u.count > 1 else { return s }
        var i = 0
        while i < u.count - 1 {
            let a = u[i].value, b = u[i + 1].value
            if (0x0E48...0x0E4B).contains(a), b == 0x0E31 || (0x0E34...0x0E3A).contains(b) { u.swapAt(i, i + 1); i += 2 } else { i += 1 }
        }
        var out = String.UnicodeScalarView(); out.append(contentsOf: u)
        return String(out)
    }

    mutating func add(_ ch: Character) { keys.append(ch) }
    mutating func deleteBackward() { if !keys.isEmpty { keys.removeLast() } }
    mutating func reset() { keys = [] }
    /// 换成别的字（选了候选又接着改时用）：越南文、韩文按字重新记
    mutating func set(_ text: String) {
        switch language {
        case .korean: keys = Hangul.jamoSequence(text)
        default: keys = Array(text)
        }
    }
}

extension Hangul {
    /// 音节拆回两班式按的字母（각 → ㄱㅏㄱ，닭 → ㄷㅏㄹㄱ），退格、改字时用
    static func jamoSequence(_ s: String) -> [Character] {
        var out: [Character] = []
        for ch in s {
            guard let u = ch.unicodeScalars.first?.value, (0xAC00...0xD7A3).contains(u) else { out.append(ch); continue }
            let i = Int(u - 0xAC00)
            let l = i / (21 * 28), v = (i / 28) % 21, t = i % 28
            out.append(initials[l])
            let jung = medials[v]
            if let pair = vowelPairs.first(where: { $0.value == jung })?.key { out.append(contentsOf: pair) } else { out.append(jung) }
            if t > 0, let jong = finals[t] {
                if let (a, b) = finalSplit[jong] { out.append(a); out.append(b) } else { out.append(jong) }
            }
        }
        return out
    }
}

// MARK: - 越南文 Telex

/// aa→â aw→ă ee→ê oo→ô ow→ơ uw/w→ư uow→ươ dd→đ；s f r x j 是声调（´ ` ̉ ˜ ̣），z 去掉声调。
/// 同一个键连按两下就是这个字母本身（aaa → aa，ss → s）。声调放在哪个元音上按通行规则（hòa、người、quá、giá）
enum Telex {
    private static let tones: [Character: String] = ["s": "\u{301}", "f": "\u{300}", "r": "\u{309}", "x": "\u{303}", "j": "\u{323}"]
    private static let plainVowels = Set("aeiouyAEIOUY")

    static func isVowel(_ c: Character) -> Bool { plainVowels.contains(base(c)) }

    /// 去掉帽子、弯钩（â → a，ư → u），声调本来就不在这里
    private static func base(_ c: Character) -> Character {
        switch c {
        case "â", "ă": "a"
        case "Â", "Ă": "A"
        case "ê": "e"
        case "Ê": "E"
        case "ô", "ơ": "o"
        case "Ô", "Ơ": "O"
        case "ư": "u"
        case "Ư": "U"
        default: c
        }
    }

    private static func same(_ a: Character, _ b: Character) -> Bool { a.lowercased() == b.lowercased() }
    private static func keepCase(_ like: Character, _ c: Character) -> Character {
        like.isUppercase ? Character(String(c).uppercased()) : c
    }

    static func apply(_ keys: [Character]) -> String {
        var letters: [Character] = []
        var tone: String?
        var toneKey: Character?
        func lastVowelIndex() -> Int? { letters.lastIndex(where: isVowel) }
        for k in keys {
            let lk = Character(k.lowercased())
            // 声调
            if let mark = tones[lk], letters.contains(where: isVowel) {
                if toneKey == lk { tone = nil; toneKey = nil; letters.append(k); continue }   // ss → s
                tone = mark; toneKey = lk
                continue
            }
            if lk == "z", tone != nil, letters.contains(where: isVowel) { tone = nil; toneKey = nil; continue }
            // dd → đ
            if lk == "d", let i = letters.firstIndex(where: { same($0, "d") || same($0, "đ") }) {
                if letters[i] == "đ" || letters[i] == "Đ" { letters[i] = keepCase(letters[i], "d"); letters.append(k) }
                else if i == letters.count - 1 || !letters[(i + 1)...].contains(where: { !isVowel($0) }) {
                    letters[i] = keepCase(letters[i], "đ")
                } else { letters.append(k) }
                continue
            }
            // aa ee oo → â ê ô
            if "aeo".contains(lk), let i = lastVowelIndex() {
                let v = letters[i]
                let hat: [Character: Character] = ["a": "â", "e": "ê", "o": "ô"]
                if same(v, lk) { letters[i] = keepCase(v, hat[lk]!); continue }
                if let h = hat[lk], same(v, h) { letters[i] = keepCase(v, lk); letters.append(k); continue }
            }
            // w：ă ơ ư，uo → ươ，没有元音时就是 ư
            if lk == "w" {
                if let i = lastVowelIndex() {
                    let v = letters[i]
                    if same(v, "o"), i > 0, same(letters[i - 1], "u") {
                        letters[i - 1] = keepCase(letters[i - 1], "ư"); letters[i] = keepCase(v, "ơ"); continue
                    }
                    switch Character(v.lowercased()) {
                    case "a":
                        // ua + w = ưa（mưa、cửa）；qua + w 才是 quă（quăng）
                        if i == letters.count - 1, i > 0, same(letters[i - 1], "u"), !(i > 1 && same(letters[i - 2], "q")) {
                            letters[i - 1] = keepCase(letters[i - 1], "ư"); continue
                        }
                        letters[i] = keepCase(v, "ă"); continue
                    case "o": letters[i] = keepCase(v, "ơ"); continue
                    case "u": letters[i] = keepCase(v, "ư"); continue
                    case "ă": letters[i] = keepCase(v, "a"); letters.append(k); continue
                    case "ơ":
                        if i > 0, same(letters[i - 1], "ư") { letters[i - 1] = keepCase(letters[i - 1], "u") }
                        letters[i] = keepCase(v, "o"); letters.append(k); continue
                    case "ư": letters[i] = keepCase(v, "u"); letters.append(k); continue
                    default: break
                    }
                }
                if letters.last.map({ same($0, "ư") }) == true { letters[letters.count - 1] = keepCase(letters.last!, "w"); continue }
                letters.append(keepCase(k, "ư"))
                continue
            }
            letters.append(k)
        }
        guard let tone, let at = toneIndex(letters) else { return String(letters) }
        var out = letters.map(String.init)
        out[at] = (out[at] + tone).precomposedStringWithCanonicalMapping
        return out.joined()
    }

    /// 声调放在第几个字母上
    static func toneIndex(_ letters: [Character]) -> Int? {
        var vowels = letters.indices.filter { isVowel(letters[$0]) }
        guard !vowels.isEmpty else { return nil }
        // qu、gi 的 u、i 算声母的一部分（quá、giá；只有 gi 时是 gì）
        if vowels.count > 1, let f = vowels.first, f == 1 {
            let head = String(letters[0...1]).lowercased()
            if head == "qu" || head == "gi" { vowels.removeFirst() }
        }
        let lower = vowels.map { Character(letters[$0].lowercased()) }
        if let i = lower.firstIndex(of: "ơ") ?? lower.firstIndex(of: "ê") { return vowels[i] }
        if let i = lower.firstIndex(where: { "âăô".contains($0) }) { return vowels[i] }
        if vowels.count >= 3 { return vowels[1] }
        if vowels.count == 2 {
            let endsWithVowel = vowels[1] == letters.count - 1
            if lower[0] == "ư" { return vowels[0] }
            return endsWithVowel ? vowels[0] : vowels[1]
        }
        return vowels[0]
    }
}

// MARK: - 常用词表

/// Resources/words_<语言>.txt：一行一个词，最常用的在前（tools/make_word_lists.swift 生成）。
/// 读进来以后不再改，可以在后台线程读、主线程用
final class WordList: @unchecked Sendable {
    let language: WordLanguage
    private let words: [String]
    private let rankOf: [String: Int]            // 小写 → 名次（越小越常用）
    private let exact: Set<String>               // 词表里原样的写法（Ecole 在里面不等于 ecole 也对）
    /// 去掉声调符号等以后的写法，按 UTF-8 字节（= Unicode 字符）排好序，查开头用。
    /// 不能用 String 的 < 和 hasPrefix：它们按字形（grapheme）比较，泰文的 วันน 不是 วันนี้ 的开头（最后一个 น 带了元音、声调），
    /// 韩文拆开的 안녀 也不是 안녕 的开头；String 的 < 还会先合成 NFC，和拆开的韩文字母顺序对不上
    private let byFold: [(key: String, index: Int)]

    nonisolated(unsafe) private static var cache: [WordLanguage: WordList] = [:]
    private static let lock = NSLock()
    /// 测试时指定词表所在的文件夹
    nonisolated(unsafe) static var directory: URL?

    static func shared(_ lang: WordLanguage) -> WordList {
        lock.lock(); defer { lock.unlock() }
        if let l = cache[lang] { return l }
        let l = WordList(lang)
        cache[lang] = l
        return l
    }

    /// 键盘开着这种语言时先在后台读好（4 万词，iPhone 上约 0.1 秒）
    static func preload(_ lang: WordLanguage) {
        DispatchQueue.global(qos: .userInitiated).async { _ = shared(lang) }
    }

    /// iPhone 键盘内存紧：只留正在用的那种语言的词表
    /// 词表在自己的包里；iPhone App 的「试用键盘」从键盘扩展的包里读（App 不重复带）
    private static func resource(_ name: String) -> URL? {
        if let u = Bundle.main.url(forResource: name, withExtension: "txt") { return u }
        guard let plugins = Bundle.main.builtInPlugInsURL,
              let items = try? FileManager.default.contentsOfDirectory(at: plugins, includingPropertiesForKeys: nil) else { return nil }
        for appex in items where appex.pathExtension == "appex" {
            if let u = Bundle(url: appex)?.url(forResource: name, withExtension: "txt") { return u }
        }
        return nil
    }

    static func release(except lang: WordLanguage?) {
        lock.lock(); defer { lock.unlock() }
        cache = cache.filter { $0.key == lang }
    }

    private init(_ lang: WordLanguage) {
        language = lang
        let url = Self.directory?.appendingPathComponent("words_\(lang.code).txt")
            ?? Self.resource("words_\(lang.code)")
        let text = url.flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
        words = text.split(separator: "\n").map(String.init)
        var ranks: [String: Int] = [:]
        ranks.reserveCapacity(words.count)
        for (i, w) in words.enumerated() where ranks[w.lowercased()] == nil { ranks[w.lowercased()] = i }
        rankOf = ranks
        exact = Set(words)
        byFold = words.enumerated().map { (WordFold.fold($0.element, lang), $0.offset) }
            .sorted { $0.key.utf8.lexicographicallyPrecedes($1.key.utf8) }
    }

    var count: Int { words.count }

    func rank(_ w: String) -> Int? { rankOf[w.lowercased()] }

    /// 打的这个写法本身是词表里的词（句首大写也算）
    func contains(_ w: String) -> Bool {
        exact.contains(w) || exact.contains(w.lowercased()) || (w.first?.isUppercase == true && exact.contains(w.prefix(1).lowercased() + w.dropFirst()))
    }

    /// 去掉符号后以 prefix 开头的词，常用的在前
    func completions(foldedPrefix prefix: String, limit: Int) -> [String] {
        guard !prefix.isEmpty else { return [] }
        var lo = 0, hi = byFold.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if byFold[mid].key.utf8.lexicographicallyPrecedes(prefix.utf8) { lo = mid + 1 } else { hi = mid }
        }
        var best: [Int] = []
        var i = lo
        while i < byFold.count, byFold[i].key.utf8.starts(with: prefix.utf8) {
            let idx = byFold[i].index
            if best.count < limit {
                best.append(idx)
                if best.count == limit { best.sort() }
            } else if idx < best[limit - 1] {
                best[limit - 1] = idx
                best.sort()
            }
            i += 1
        }
        return best.sorted().map { words[$0] }
    }

    /// 拼错时：词表里和它只差一两个字母的词（第一个字母一样、长短差不多），差得少的、常用的在前
    func near(_ w: String, limit: Int = 4) -> [String] {
        let f = WordFold.fold(w, language)
        guard let first = f.first, f.count >= 2 else { return [] }
        let maxD = f.count >= 6 ? 2 : 1
        let start = String(first)
        var lo = 0, hi = byFold.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if byFold[mid].key.utf8.lexicographicallyPrecedes(start.utf8) { lo = mid + 1 } else { hi = mid }
        }
        var found: [(d: Int, i: Int)] = []
        var i = lo
        let n = f.count
        while i < byFold.count, byFold[i].key.utf8.starts(with: start.utf8) {
            let k = byFold[i].key
            if abs(k.count - n) <= maxD {
                let d = WordSuggester.editDistance(k, f)
                if d > 0, d <= maxD { found.append((d, byFold[i].index)) }
            }
            i += 1
        }
        found.sort { $0.d != $1.d ? $0.d < $1.d : $0.i < $1.i }
        return found.prefix(limit).map { words[$0.i] }
    }

    /// 和 w 去掉符号后一样的词（cafe → café，viet → việt / viết），常用的在前
    func sameLetters(_ w: String, limit: Int = 6) -> [String] {
        let f = WordFold.fold(w, language)
        return completions(foldedPrefix: f, limit: 40).filter { WordFold.fold($0, language) == f }.prefix(limit).map { $0 }
    }
}

/// 查词用的写法：小写，西法德越去掉重音、声调符号（cafe 找得到 café），俄文 ё 当 е，韩文拆成字母（打到一半的音节也能对上）
enum WordFold {
    static func fold(_ w: String, _ lang: WordLanguage) -> String {
        let low = w.lowercased()
        switch lang {
        case .russian:
            // iPhone 的俄文键盘没有 ё、ъ 键（和系统键盘一样）：打 е、ь 也能找到、纠正成 ещё、объявление
            return low.replacingOccurrences(of: "ё", with: "е").replacingOccurrences(of: "ъ", with: "ь")
        case .korean:
            return low.decomposedStringWithCanonicalMapping
        case .thai:
            return low
        case .vietnamese, .spanish, .french, .german, .portuguese:
            var out = String.UnicodeScalarView()
            for u in low.decomposedStringWithCanonicalMapping.unicodeScalars where !(0x300...0x36F).contains(u.value) {
                switch u {
                case "đ": out.append("d")
                case "ß": out.append("s"); out.append("s")
                case "æ": out.append("a"); out.append("e")
                case "œ": out.append("o"); out.append("e")
                default: out.append(u)
                }
            }
            return String(out)
        }
    }

    /// 韩文：最后一个字母是收音时，也可能是下一个音节的声母（안 → 아 + ㄴ…：아니）
    static func koreanAlternatives(_ folded: String) -> [String] {
        guard let last = folded.unicodeScalars.last, (0x11A8...0x11C2).contains(last.value) else { return [folded] }
        // 收音（종성）→ 声母（초성）
        let finalToInitial: [UInt32: [UInt32]] = [
            0x11A8: [0x1100], 0x11A9: [0x1101], 0x11AA: [0x11A8, 0x1109], 0x11AB: [0x1102], 0x11AC: [0x11AB, 0x110C],
            0x11AD: [0x11AB, 0x1112], 0x11AE: [0x1103], 0x11AF: [0x1105], 0x11B0: [0x11AF, 0x1100], 0x11B1: [0x11AF, 0x1106],
            0x11B2: [0x11AF, 0x1107], 0x11B3: [0x11AF, 0x1109], 0x11B4: [0x11AF, 0x1110], 0x11B5: [0x11AF, 0x1111],
            0x11B6: [0x11AF, 0x1112], 0x11B7: [0x1106], 0x11B8: [0x1107], 0x11B9: [0x11B8, 0x1109], 0x11BA: [0x1109],
            0x11BB: [0x110A], 0x11BC: [0x110B], 0x11BD: [0x110C], 0x11BE: [0x110E], 0x11BF: [0x110F], 0x11C0: [0x1110],
            0x11C1: [0x1111], 0x11C2: [0x1112],
        ]
        guard let repl = finalToInitial[last.value] else { return [folded] }
        var alt = String.UnicodeScalarView(folded.unicodeScalars.dropLast())
        for v in repl { alt.append(UnicodeScalar(v)!) }
        return [folded, String(alt)]
    }
}

// MARK: - 系统词典

/// Mac：NSSpellChecker；iPhone：UITextChecker。都只在主线程用
enum SystemSpelling {
    #if os(macOS)
    private static var tag: Int = NSSpellChecker.uniqueSpellDocumentTag()
    private static var resolved: [WordLanguage: String?] = [:]
    /// NSSpellChecker 的语言名：葡萄牙文只有 pt_BR、pt_PT，没有 pt（以前查不到，葡萄牙文一直没用上系统词典）
    private static func lang(_ l: WordLanguage) -> String {
        if let r = resolved[l] { return r ?? l.code }
        let all = NSSpellChecker.shared.availableLanguages
        let r = all.first { $0 == l.code } ?? all.first { $0.hasPrefix(l.code + "_") || $0.hasPrefix(l.code + "-") }
        resolved[l] = r
        return r ?? l.code
    }
    static func hasChecker(_ l: WordLanguage) -> Bool {
        _ = lang(l)
        return resolved[l].map { $0 != nil } ?? false
    }

    /// 系统认为最可能的那个纠正（guesses 的顺序不按常用程度，这个准一些）
    static func correction(_ w: String, _ l: WordLanguage) -> String? {
        guard hasChecker(l) else { return nil }
        let ns = w as NSString
        return NSSpellChecker.shared.correction(forWordRange: NSRange(location: 0, length: ns.length), in: w,
                                                language: lang(l), inSpellDocumentWithTag: tag)
    }

    static func completions(_ w: String, _ l: WordLanguage) -> [String] {
        let ns = w as NSString
        guard hasChecker(l) else { return [] }
        return NSSpellChecker.shared.completions(forPartialWordRange: NSRange(location: 0, length: ns.length), in: w,
                                                 language: lang(l), inSpellDocumentWithTag: tag) ?? []
    }

    static func isMisspelled(_ w: String, _ l: WordLanguage) -> Bool {
        guard hasChecker(l) else { return false }
        return NSSpellChecker.shared.checkSpelling(of: w, startingAt: 0, language: lang(l), wrap: false,
                                                   inSpellDocumentWithTag: tag, wordCount: nil).location != NSNotFound
    }

    static func guesses(_ w: String, _ l: WordLanguage) -> [String] {
        guard hasChecker(l) else { return [] }
        let ns = w as NSString
        return NSSpellChecker.shared.guesses(forWordRange: NSRange(location: 0, length: ns.length), in: w,
                                             language: lang(l), inSpellDocumentWithTag: tag) ?? []
    }
    #else
    private static let checker = UITextChecker()
    private static var resolved: [WordLanguage: String?] = [:]
    /// UITextChecker 的语言名（ru_RU、es_ES…），这台手机没有就是 nil
    private static func lang(_ l: WordLanguage) -> String? {
        if let r = resolved[l] { return r }
        let all = UITextChecker.availableLanguages
        let r = all.first { $0 == l.code } ?? all.first { $0.hasPrefix(l.code + "_") || $0.hasPrefix(l.code + "-") }
        resolved[l] = r
        return r
    }
    static func hasChecker(_ l: WordLanguage) -> Bool { lang(l) != nil }

    static func completions(_ w: String, _ l: WordLanguage) -> [String] {
        guard let code = lang(l) else { return [] }
        let ns = w as NSString
        return checker.completions(forPartialWordRange: NSRange(location: 0, length: ns.length), in: w, language: code) ?? []
    }

    static func isMisspelled(_ w: String, _ l: WordLanguage) -> Bool {
        guard let code = lang(l) else { return false }
        let ns = w as NSString
        return checker.rangeOfMisspelledWord(in: w, range: NSRange(location: 0, length: ns.length), startingAt: 0,
                                             wrap: false, language: code).location != NSNotFound
    }

    static func correction(_ w: String, _ l: WordLanguage) -> String? { nil }

    static func guesses(_ w: String, _ l: WordLanguage) -> [String] {
        guard let code = lang(l) else { return [] }
        let ns = w as NSString
        return checker.guesses(forWordRange: NSRange(location: 0, length: ns.length), in: w, language: code) ?? []
    }
    #endif
}

// MARK: - 候选

struct WordSuggestions: Equatable {
    /// 第一个是打的原样，后面是补全、纠正（常用的、自己打过的在前）
    var items: [String] = []
    /// 空格上屏时换成它（拼错了、而且很像这个词）；就在 items 里
    var correction: String?
    /// 候选换掉的是正在打的词的哪一段（泰文没有空格：只换最后一个词，前面的不动）
    var replacing: String = ""
}

enum WordSuggester {
    /// typed：正在打的词；remembered：自己打过的这种语言的词和次数
    static func suggest(_ typed: String, _ lang: WordLanguage, remembered: [String: Int], limit: Int = 18) -> WordSuggestions {
        guard !typed.isEmpty else { return WordSuggestions() }
        if lang == .thai { return thai(typed, remembered: remembered, limit: limit) }
        return suggestWord(typed, head: "", lang, remembered: remembered, limit: limit)
    }

    /// 泰文词之间不空格：在打的这串字里找最后一个还没打完的词（最长的、词库里有以它开头的词的那段）
    private static func thai(_ typed: String, remembered: [String: Int], limit: Int) -> WordSuggestions {
        let chars = Array(typed)
        let list = WordList.shared(.thai)
        for n in stride(from: min(chars.count, 16), through: 1, by: -1) {
            let tail = String(chars[(chars.count - n)...])
            // 开头是元音符号、声调符号的不算一个词的开头
            guard let f = tail.unicodeScalars.first, !Self.thaiDependent(f) else { continue }
            if !list.completions(foldedPrefix: tail, limit: 1).isEmpty || remembered.keys.contains(where: { $0.unicodeScalars.starts(with: tail.unicodeScalars) }) {
                return suggestWord(tail, head: String(chars[..<(chars.count - n)]), .thai, remembered: remembered, limit: limit)
            }
        }
        return WordSuggestions(items: [typed], replacing: typed)
    }

    private static func thaiDependent(_ u: Unicode.Scalar) -> Bool {
        (0x0E31...0x0E3A).contains(u.value) || (0x0E47...0x0E4E).contains(u.value) || u.value == 0x0E30 || u.value == 0x0E32 || u.value == 0x0E33 || u.value == 0x0E45
    }

    private static func suggestWord(_ word: String, head: String, _ lang: WordLanguage, remembered: [String: Int],
                                    limit: Int) -> WordSuggestions {
        let list = WordList.shared(lang)
        let folded = WordFold.fold(word, lang)
        var prefixes = lang == .korean ? WordFold.koreanAlternatives(folded) : [folded]
        // 德文没有变音键时写成 ae oe ue（schoen = schön）
        let umlautAlt = lang == .german ? folded.replacingOccurrences(of: "ae", with: "a").replacingOccurrences(of: "oe", with: "o")
            .replacingOccurrences(of: "ue", with: "u") : folded
        if umlautAlt != folded { prefixes.append(umlautAlt) }
        let capital = lang.hasCase && word.first?.isUppercase == true
        let allCaps = lang.hasCase && word.count > 1 && word == word.uppercased() && word != word.lowercased()
        func matchCase(_ w: String) -> String {
            if allCaps { return w.uppercased() }
            return capital ? w.prefix(1).uppercased() + w.dropFirst() : w
        }

        // 1. 自己打过的：次数多的在前
        let mine = remembered.filter { k, _ in prefixes.contains { WordFold.fold(k, lang).unicodeScalars.starts(with: $0.unicodeScalars) } }
            .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key.count < $1.key.count }.map(\.key)
        // 2. 常用词表：常用的在前
        var fromList: [String] = []
        for p in prefixes { fromList += list.completions(foldedPrefix: p, limit: 24) }
        if prefixes.count > 1 { fromList.sort { (list.rank($0) ?? .max) < (list.rank($1) ?? .max) } }
        // 3. 系统词典的补全（词表里没有的排在后面）
        let system = SystemSpelling.completions(word, lang).prefix(24)
        // 4. 拼错了：系统的纠正
        let known = remembered[word] != nil || remembered[word.lowercased()] != nil || list.contains(word)
        let misspelled = !known && SystemSpelling.isMisspelled(word, lang)
        var guesses: [String] = []
        if misspelled {
            // 词表里只差一两个字母的常用词 → 系统认为最可能的 → 系统的其他猜测（常用的在前）
            guesses = list.near(word)
            if let c = SystemSpelling.correction(word, lang) { guesses.append(c) }
            guesses += SystemSpelling.guesses(word, lang).prefix(6)
                .sorted { (list.rank($0) ?? 900_000) < (list.rank($1) ?? 900_000) }
            guesses = guesses.filter { !$0.contains(" ") }
        }

        // 和打的字母一样、只差重音的词（cafe → café）排在补全前面
        var same = fromList.filter { WordFold.fold($0, lang) == folded }
        if umlautAlt != folded {
            same = fromList.filter { WordFold.fold($0, lang) == umlautAlt && $0.contains(where: { "äöüÄÖÜ".contains($0) }) } + same
        }
        // 空格自动换成的纠正：只差重音的（senor → señor），或者只差一处常见手误的词（превет → привет、hbalar → hablar）
        var correction: String?
        if lang.autocorrects, misspelled, word.count >= 2 {
            // 只差大小写的（德文名词 anfang → Anfang）至少 4 个字母，免得 dan 被换成人名 Dan
            correction = same.first { $0.lowercased() != word.lowercased() || word.count >= 4 }.map(matchCase)
            if correction == nil, word.count >= 3 {
                correction = pickCorrection(word, guesses, maxCost: word.count >= 7 ? 2 : 1, fold: { WordFold.fold($0, lang) },
                                            rank: { list.rank($0) }).map(matchCase)
            }
        }
        var ordered: [String] = []
        var seen = Set<String>()
        func add(_ w: String) {
            let m = remembered[w] != nil && w != w.lowercased() ? w : matchCase(w)
            guard m != word, seen.insert(m.lowercased()).inserted else { return }
            ordered.append(m)
        }
        mine.forEach(add)
        correction.map(add)
        same.forEach(add)
        let rest = (fromList + system).sorted {
            (list.rank($0) ?? 500_000 + (system.firstIndex(of: $0) ?? 0)) < (list.rank($1) ?? 500_000 + (system.firstIndex(of: $1) ?? 0))
        }
        rest.forEach(add)
        guesses.forEach(add)

        var items = [head + word] + ordered.prefix(limit).map { head + $0 }
        if let c = correction, !items.contains(head + c) { items.insert(head + c, at: 1) }
        return WordSuggestions(items: items, correction: correction.map { head + $0 }, replacing: word)
    }

    // MARK: 纠错：挑哪个（iPhone、Mac 的西法德葡俄文，Mac 的英文；Windows WordLanguages.cpp 照抄）

    /// 打错的代价（打的 → 词，都已经去掉重音、小写）：按到旁边的键 0.7、两个相邻字母打反 0.6、
    /// 多打或漏打一个重复的字母（siick、slep）0.5，别的增删改 1。和中文拼音纠错一样：常见的手误便宜
    static func typoCost(_ typed: String, _ word: String) -> Double {
        let a = Array(typed), b = Array(word)
        let n = a.count, m = b.count
        if n == 0 { return Double(m) }
        if m == 0 { return Double(n) }
        var d = [[Double]](repeating: [Double](repeating: 0, count: m + 1), count: n + 1)
        for i in 0...n { d[i][0] = Double(i) }
        for j in 0...m { d[0][j] = Double(j) }
        for i in 1...n {
            for j in 1...m {
                // 多打一个字母（a 里多了 a[i-1]）：和旁边的字母一样就便宜
                let extra = (i >= 2 && a[i - 1] == a[i - 2]) || (j <= m - 1 && j < m && a[i - 1] == b[j]) || (j >= 1 && a[i - 1] == b[j - 1]) ? 0.5 : 1
                // 漏打一个字母（少了 b[j-1]）：它和前后字母一样就便宜（slep → sleep）
                let missing = (j >= 2 && b[j - 1] == b[j - 2]) || (j < m && b[j - 1] == b[j]) ? 0.5 : 1
                let sub = a[i - 1] == b[j - 1] ? 0 : (Self.adjacent(a[i - 1], b[j - 1]) ? 0.7 : 1)
                var v = min(d[i - 1][j] + extra, d[i][j - 1] + missing, d[i - 1][j - 1] + sub)
                if i >= 2, j >= 2, a[i - 1] == b[j - 2], a[i - 2] == b[j - 1], a[i - 1] != a[i - 2] { v = min(v, d[i - 2][j - 2] + 0.6) }
                d[i][j] = v
            }
        }
        return d[n][m]
    }

    /// 两个字母在键盘上挨着（美式 QWERTY；俄文按 ЙЦУКЕН 换回所在的键）
    static func adjacent(_ x: Character, _ y: Character) -> Bool {
        let kx = keyOf(x), ky = keyOf(y)
        guard let kx, let ky, let r = qwertyNeighbors[kx] else { return false }
        return r.contains(ky)
    }

    private static let ruToKey: [Character: Character] = {
        var m: [Character: Character] = [:]
        for (k, v) in WordLanguage.russianPC where k.isLowercase || !k.isLetter { if v.isLetter { m[Character(v.lowercased())] = k } }
        m["ё"] = "`"
        return m
    }()

    private static func keyOf(_ c: Character) -> Character? {
        let l = Character(c.lowercased())
        if l.isASCII { return l }
        return ruToKey[l]
    }

    private static let qwertyNeighbors: [Character: Set<Character>] = {
        let rows = [Array("qwertyuiop[]"), Array("asdfghjkl;'"), Array("zxcvbnm,./")]
        var m: [Character: Set<Character>] = [:]
        for (r, row) in rows.enumerated() {
            for (i, c) in row.enumerated() {
                var s = Set<Character>()
                if i > 0 { s.insert(row[i - 1]) }
                if i + 1 < row.count { s.insert(row[i + 1]) }
                // 上下两行：错开半个键，挨着的是同一列和左边一列（上一行）/ 同一列和右边一列（下一行）
                if r > 0 { let up = rows[r - 1]; for k in [i, i + 1] where k < up.count { s.insert(up[k]) } }
                if r + 1 < rows.count { let dn = rows[r + 1]; for k in [i - 1, i] where k >= 0 && k < dn.count { s.insert(dn[k]) } }
                m[c] = s
            }
        }
        return m
    }()

    /// 从系统和词表给的猜测里挑空格要换成的那个：只差重音的最先；别的按手误代价最小的（一样小时按原来的顺序）。
    /// 保守：首字母不一样的不换（除非是头两个字母打反），代价超过 maxCost 不换，
    /// 两个不同的词代价一样、分不出是哪个时也不换（只在候选里给），拿不准就保留用户打的
    nonisolated(unsafe) static var ambiguity = 0.5
    /// rank：词有多常用（名次越小越常用，不知道是 nil）
    static func pickCorrection(_ typed: String, _ candidates: [String], maxCost: Double, fold: (String) -> String,
                               rank: (String) -> Int?) -> String? {
        let f = Array(fold(typed))
        guard f.count >= 2 else { return nil }
        var all: [(cost: Double, word: String, key: String)] = []
        var seen = Set<String>()
        // 同一个写法（只差重音）有几个时，用和打的最像的那个（Maarie → Marie，不是 Marié）
        var byKey: [String: String] = [:]
        for c in candidates where !c.contains(" ") {
            let k = fold(c)
            if let old = byKey[k] {
                if marks(c, vs: typed) < marks(old, vs: typed) { byKey[k] = c }
            } else { byKey[k] = c }
        }
        for c0 in candidates where !c0.contains(" ") {
            let fc = fold(c0)
            guard seen.insert(fc).inserted, let c = byKey[fc], fc != String(f) || c.lowercased() != typed.lowercased() else { continue }
            let g = Array(fc)
            guard let g0 = g.first else { continue }
            let swappedHead = g.count >= 2 && f[0] == g[1] && f[1] == g[0]
            guard g0 == f[0] || swappedHead else { continue }
            let cost = fc == String(f) ? 0 : typoCost(String(f), fc)
            guard cost <= maxCost else { continue }
            all.append((cost, c, fc))
        }
        // 代价最小的；同样小的按原来的顺序（系统、词表认为更可能的在前）
        guard let best = all.enumerated().min(by: { $0.element.cost != $1.element.cost ? $0.element.cost < $1.element.cost : $0.offset < $1.offset })?.element
        else { return nil }
        // 另一个不同的词代价差不多（差不到 ambiguity），而且不比它少见：分不出用户想打哪个，不换（teh → the 照换，grup 不换）
        let r = rank(best.word) ?? Int.max
        if best.cost > 0, all.contains(where: { $0.key != best.key && $0.cost < best.cost + ambiguity && (rank($0.word) ?? Int.max) <= r }) {
            return nil
        }
        return best.word
    }

    /// 词里有几个打的没有的重音字母
    private static func marks(_ w: String, vs typed: String) -> Int {
        let t = Set(typed.lowercased())
        return w.lowercased().filter { !$0.isASCII && !t.contains($0) }.count
    }

    static func editDistance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        guard !a.isEmpty else { return b.count }
        guard !b.isEmpty else { return a.count }
        var prev = Array(0...b.count)
        for i in 1...a.count {
            var cur = [i] + [Int](repeating: 0, count: b.count)
            for j in 1...b.count {
                cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
            }
            prev = cur
        }
        return prev[b.count]
    }
}
