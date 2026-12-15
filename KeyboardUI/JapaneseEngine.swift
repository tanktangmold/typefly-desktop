import Foundation

/// 日文输入：罗马字 → 假名（Romaji），假名 → 汉字候选（JapaneseEngine）。
/// 词库来自 Mozc 开源词库（IPAdic 等，见 Resources/JA_DICT_LICENSE.txt），精简到常用词。
/// iOS 不向第三方键盘开放系统的假名汉字转换，所以自带词库；词库按内存映射读取，不占键盘扩展的内存额度。

// MARK: - 罗马字 → 假名

enum Romaji {
    /// 输入法常用的罗马字表（训令式 / 黑本式都认）
    static let table: [String: String] = {
        var t: [String: String] = [
            "a": "あ", "i": "い", "u": "う", "e": "え", "o": "お",
            "ka": "か", "ki": "き", "ku": "く", "ke": "け", "ko": "こ",
            "ga": "が", "gi": "ぎ", "gu": "ぐ", "ge": "げ", "go": "ご",
            "sa": "さ", "si": "し", "shi": "し", "su": "す", "se": "せ", "so": "そ",
            "za": "ざ", "zi": "じ", "ji": "じ", "zu": "ず", "ze": "ぜ", "zo": "ぞ",
            "ta": "た", "ti": "ち", "chi": "ち", "tu": "つ", "tsu": "つ", "te": "て", "to": "と",
            "da": "だ", "di": "ぢ", "du": "づ", "de": "で", "do": "ど",
            "na": "な", "ni": "に", "nu": "ぬ", "ne": "ね", "no": "の",
            "ha": "は", "hi": "ひ", "hu": "ふ", "fu": "ふ", "he": "へ", "ho": "ほ",
            "ba": "ば", "bi": "び", "bu": "ぶ", "be": "べ", "bo": "ぼ",
            "pa": "ぱ", "pi": "ぴ", "pu": "ぷ", "pe": "ぺ", "po": "ぽ",
            "ma": "ま", "mi": "み", "mu": "む", "me": "め", "mo": "も",
            "ya": "や", "yu": "ゆ", "yo": "よ", "ye": "いぇ",
            "ra": "ら", "ri": "り", "ru": "る", "re": "れ", "ro": "ろ",
            "la": "ぁ", "li": "ぃ", "lu": "ぅ", "le": "ぇ", "lo": "ぉ",
            "xa": "ぁ", "xi": "ぃ", "xu": "ぅ", "xe": "ぇ", "xo": "ぉ",
            "wa": "わ", "wi": "うぃ", "we": "うぇ", "wo": "を", "nn": "ん", "n'": "ん", "xn": "ん",
            "va": "ゔぁ", "vi": "ゔぃ", "vu": "ゔ", "ve": "ゔぇ", "vo": "ゔぉ",
            "fa": "ふぁ", "fi": "ふぃ", "fe": "ふぇ", "fo": "ふぉ", "fyu": "ふゅ",
            "ltu": "っ", "xtu": "っ", "ltsu": "っ", "lya": "ゃ", "lyu": "ゅ", "lyo": "ょ",
            "xya": "ゃ", "xyu": "ゅ", "xyo": "ょ", "lwa": "ゎ", "xwa": "ゎ", "lka": "ゕ", "lke": "ゖ",
            "sha": "しゃ", "shu": "しゅ", "she": "しぇ", "sho": "しょ",
            "cha": "ちゃ", "chu": "ちゅ", "che": "ちぇ", "cho": "ちょ",
            "ja": "じゃ", "ju": "じゅ", "je": "じぇ", "jo": "じょ",
            "tsa": "つぁ", "tsi": "つぃ", "tse": "つぇ", "tso": "つぉ",
            "thi": "てぃ", "thu": "てゅ", "dhi": "でぃ", "dhu": "でゅ", "twu": "とぅ", "dwu": "どぅ",
            "wha": "うぁ", "whi": "うぃ", "whe": "うぇ", "who": "うぉ",
            "kwa": "くぁ", "gwa": "ぐぁ", "qa": "くぁ", "qi": "くぃ", "qe": "くぇ", "qo": "くぉ",
            "-": "ー",
        ]
        // 拗音：kya kyu kyo ……
        let yoon: [(String, String)] = [
            ("k", "き"), ("g", "ぎ"), ("s", "し"), ("z", "じ"), ("t", "ち"), ("c", "ち"), ("d", "ぢ"), ("n", "に"),
            ("h", "ひ"), ("b", "び"), ("p", "ぴ"), ("m", "み"), ("r", "り"), ("j", "じ"), ("f", "ふ"), ("v", "ゔ"),
        ]
        for (c, k) in yoon {
            t[c + "ya"] = k + "ゃ"; t[c + "yu"] = k + "ゅ"; t[c + "yo"] = k + "ょ"
            t[c + "yi"] = k + "ぃ"; t[c + "ye"] = k + "ぇ"
        }
        return t
    }()

    /// 所有表项的前缀（还没打完、要继续等字母的）
    static let prefixes: Set<String> = {
        var s = Set<String>()
        for k in table.keys {
            for i in 1..<k.count { s.insert(String(k.prefix(i))) }
        }
        return s
    }()

    private static let vowels: Set<Character> = ["a", "i", "u", "e", "o"]

    /// 输入状态：已经转成的假名 + 还没凑成假名的字母
    struct State: Equatable {
        var kana = ""
        var tail = ""
        /// tail 里的 n 是「nn」的第二个 n：后面接元音 / y 时当成 な行，否则丢掉（konnichiha、honn 都对）
        var tailFromNN = false

        var isEmpty: Bool { kana.isEmpty && tail.isEmpty }

        /// 用来查词的读音：末尾单独的 n 当成 ん
        var reading: String { kana + (tail == "n" && !tailFromNN ? "ん" : "") }

        /// 显示在候选栏上方
        var display: String { kana + (tailFromNN && tail == "n" ? "" : tail) }

        /// 「确认」原样上屏的文字
        var committed: String {
            if tail == "n" { return kana + (tailFromNN ? "" : "ん") }
            return kana + tail
        }

        mutating func feed(_ c: Character) {
            let ch = Character(c.lowercased())
            if tailFromNN && tail == "n" && !(Romaji.vowels.contains(ch) || ch == "y") {
                // nn 后面不是元音：第二个 n 只是 ん 的一部分
                tail = ""
                tailFromNN = false
            }
            tail.append(ch)
            resolve()
        }

        /// 把 tail 里能确定的部分转成假名
        private mutating func resolve() {
            while !tail.isEmpty {
                if tail == "nn" {
                    kana += "ん"
                    tail = "n"
                    tailFromNN = true
                    return
                }
                if let k = Romaji.table[tail] {
                    kana += k
                    tail = ""
                    tailFromNN = false
                    return
                }
                if Romaji.prefixes.contains(tail) { return }
                let chars = Array(tail)
                if chars.count >= 2, chars[0] == "n", !Romaji.vowels.contains(chars[1]), chars[1] != "y" {
                    kana += "ん"                       // n + 辅音：ん
                } else if chars.count >= 2, chars[0] == chars[1], !Romaji.vowels.contains(chars[0]) {
                    kana += "っ"                       // 双辅音：っ
                } else {
                    kana.append(chars[0])              // 拼不成假名的字母原样保留
                }
                tail = String(chars.dropFirst())
                tailFromNN = false
            }
        }

        /// 删除：先删还没转的字母，再删假名
        mutating func deleteBackward() {
            if !tail.isEmpty {
                tail.removeLast()
                if tail.isEmpty { tailFromNN = false }
            } else if !kana.isEmpty {
                kana.removeLast()
            }
        }

        /// 去掉读音的前 k 个字（选了只覆盖前面一段的候选）
        mutating func consume(_ k: Int) {
            let kc = kana.count
            if k > kc { tail = ""; tailFromNN = false }   // 连末尾的 n（当 ん 用）也用掉了
            kana = k >= kc ? "" : String(kana.dropFirst(k))
        }

        mutating func appendKana(_ s: String) {
            if tailFromNN && tail == "n" { tail = ""; tailFromNN = false }
            kana += tail + s
            tail = ""
        }
    }

    static func katakana(_ s: String) -> String {
        String(String.UnicodeScalarView(s.unicodeScalars.map { u in
            (0x3041...0x3096).contains(u.value) ? Unicode.Scalar(u.value + 0x60)! : u
        }))
    }
}

// MARK: - 假名 → 汉字

final class JapaneseEngine {
    static let shared = JapaneseEngine()

    struct Candidate: Hashable {
        let word: String
        let consumed: Int     // 用掉了读音的前几个字
        /// 预测的更长的词（ありがと → ありがとう）的完整读音；记住用户选择时用它，不用打了的那几个字
        var fullReading: String? = nil
    }

    /// 用户选过的词（WordMemory）：从读音第 i 个字起的（读音长度, 写法, 次数）
    typealias LearnedLookup = (_ chars: [Character], _ i: Int) -> [(length: Int, word: String, count: Int)]

    private struct Node {
        let start: Int
        let end: Int
        let surface: String
        let cost: Int32
        let lid: UInt16
        let rid: UInt16
    }

    private(set) var isLoaded = false
    private var loading = false
    private var waiters: [() -> Void] = []
    /// 词库文件（内存映射）。行用它在文件里的字节位置表示，按读音排好序，直接在文件上二分查找，
    /// 不另建「每行从哪开始」的表（一百多万词条，键盘扩展的内存有限）
    private var dict = Data()
    private var conn = Data()
    private var idCount = 0
    /// 一般名词的词性：查不到的假名当未知词用
    private let unknownID: UInt16 = 1851
    private static let maxWordLength = 16
    /// 每段读音最多保留几个词条进整句计算（同词性只留最便宜的）
    private static let nodesPerSpan = 10

    /// 测试时可以指定文件
    var dictionaryURL: URL?
    var connectionURL: URL?

    /// 后台加载（第一次切到日文时），完成后在主线程回调
    func load(_ done: @escaping () -> Void = {}) {
        if isLoaded { done(); return }
        waiters.append(done)
        if loading { return }
        loading = true
        DispatchQueue.global(qos: .userInitiated).async {
            self.loadSync()
            DispatchQueue.main.async {
                self.isLoaded = !self.dict.isEmpty
                self.loading = false
                let w = self.waiters
                self.waiters = []
                w.forEach { $0() }
            }
        }
    }

    func loadSync() {
        guard let du = dictionaryURL ?? Self.resource("ja_dict", "txt"),
              let cu = connectionURL ?? Self.resource("ja_conn", "bin"),
              let d = try? Data(contentsOf: du, options: .alwaysMapped),
              let c = try? Data(contentsOf: cu, options: .alwaysMapped), c.count > 2 else { return }
        let n = c.withUnsafeBytes { Int($0.loadUnaligned(as: UInt16.self).littleEndian) }
        guard c.count >= 2 + n * n else { return }
        dict = d
        conn = c
        idCount = n
        if isLoadedForTests { isLoaded = true }
    }

    /// 词库文件：键盘扩展里直接有；App 的「试用键盘」从内嵌的键盘扩展包里读
    private static func resource(_ name: String, _ ext: String) -> URL? {
        if let u = Bundle(for: JapaneseEngine.self).url(forResource: name, withExtension: ext) { return u }
        guard let plugins = Bundle.main.builtInPlugInsURL,
              let items = try? FileManager.default.contentsOfDirectory(at: plugins, includingPropertiesForKeys: nil) else { return nil }
        for appex in items where appex.pathExtension == "appex" {
            if let u = Bundle(url: appex)?.url(forResource: name, withExtension: ext) { return u }
        }
        return nil
    }

    // MARK: 常用说法

    /// 常用说法（ja_phrases.txt：读音<TAB>写法，越靠前越常用）。测试时可以指定文件
    var phrasesURL: URL?
    private var phraseList: [(reading: String, word: String)]?

    /// 读音以 reading 开头的常用说法（打了两个假名以上才给），同一个写法只出一次。
    /// 打 あり 就给 ありがとうございます，打 こんにちわ 给 こんにちは
    func phrases(startingWith reading: String, limit: Int = 3) -> [(reading: String, word: String)] {
        guard reading.count >= 2 else { return [] }
        if phraseList == nil {
            var list: [(reading: String, word: String)] = []
            if let url = phrasesURL ?? Self.resource("ja_phrases", "txt"), let text = try? String(contentsOf: url, encoding: .utf8) {
                for line in text.split(separator: "\n") where !line.hasPrefix("#") {
                    let p = line.split(separator: "\t")
                    if p.count == 2 { list.append((String(p[0]), String(p[1]))) }
                }
            }
            phraseList = list
        }
        var out: [(reading: String, word: String)] = []
        var seen = Set<String>()
        for p in phraseList ?? [] where p.reading.hasPrefix(reading) && seen.insert(p.word).inserted {
            out.append(p)
            if out.count == limit { break }
        }
        return out
    }

    /// 候选的最终顺序（iPhone 和 Mac 一样）：
    /// 1. 第一个：用户的（文本替换、选过的写法）> 读音整个对上的常用说法（こんにちわ → こんにちは）> 引擎的第一个
    /// 2. 记住的更长的词  3. 常用说法的预测（打了两个假名以上，最多 3 个：あり → ありがとうございます）  4. 引擎其余的候选
    func ranked(_ cands: [Candidate], reading: String, userExact: [String] = [],
                userLonger: [(reading: String, word: String)] = []) -> [Candidate] {
        let n = reading.count
        let exact = userExact.map { Candidate(word: $0, consumed: n) }
        let longer = userLonger.map { Candidate(word: $0.word, consumed: n, fullReading: $0.reading) }
        let phrases = phrases(startingWith: reading).map {
            $0.reading == reading ? Candidate(word: $0.word, consumed: n) : Candidate(word: $0.word, consumed: n, fullReading: $0.reading)
        }
        guard !exact.isEmpty || !longer.isEmpty || !phrases.isEmpty else { return cands }
        let exactPhrase = phrases.filter { $0.fullReading == nil }
        let head = !exact.isEmpty ? exact : !exactPhrase.isEmpty ? exactPhrase : Array(cands.prefix(1))
        var out: [Candidate] = []
        var seen = Set<String>()
        // 同一个写法只出一次（预测的「ありがとう」和读音对上的「ありがとう」是一个）
        for c in head + longer + phrases + cands {
            let key = c.consumed == n ? c.word : "\(c.word)#\(c.consumed)"
            if seen.insert(key).inserted { out.append(c) }
        }
        return out
    }

    /// 命令行测试用：loadSync 后直接可用
    var isLoadedForTests = false

    // MARK: 查词

    /// 和读音比较：返回 <0 / 0 / >0；prefixOnly 时只要行以 key 开头就算 0
    private func compare(_ b: UnsafeBufferPointer<UInt8>, line: Int, _ key: [UInt8], prefixOnly: Bool) -> Int {
        var p = line
        var k = 0
        while true {
            let c: UInt8 = p < b.count ? b[p] : 10
            let atEnd = c == 9 || c == 10
            if k == key.count {
                if prefixOnly { return 0 }
                return atEnd ? 0 : 1
            }
            if atEnd { return -1 }
            if c != key[k] { return c < key[k] ? -1 : 1 }
            p += 1; k += 1
        }
    }

    /// 下一行的开头（最后一行之后是 b.count）
    private func nextLine(_ b: UnsafeBufferPointer<UInt8>, _ line: Int) -> Int {
        var p = line
        while p < b.count && b[p] != 10 { p += 1 }
        return min(p + 1, b.count)
    }

    /// 第一个 ≥ key 的行（没有就是 b.count）。lo、hi 都是行首
    private func lowerBound(_ b: UnsafeBufferPointer<UInt8>, _ key: [UInt8]) -> Int {
        var lo = 0, hi = b.count
        while lo < hi {
            var mid = (lo + hi) / 2
            while mid > lo && b[mid - 1] != 10 { mid -= 1 }      // 退到这一行的开头
            if compare(b, line: mid, key, prefixOnly: false) < 0 { lo = nextLine(b, mid) } else { hi = mid }
        }
        return lo
    }

    /// 读音以 key 开头、比打的长 1～6 个假名的词，每个读音取最便宜的写法，按代价取前 4 个。
    /// 只扫读音这一段（最多 4000 行），不为每行生成字符串，排进前 4 的才生成
    private func predictions(_ b: UnsafeBufferPointer<UInt8>, _ key: [UInt8], typed n: Int) -> [(word: String, cost: Int32, reading: String)] {
        var top: [(line: Int, cost: Int32)] = []
        var line = lowerBound(b, key)
        var scanned = 0
        while line < b.count, scanned < 4000, compare(b, line: line, key, prefixOnly: true) == 0 {
            // 读音的字数（UTF-8 里不是 10xxxxxx 的字节数）
            var p = line, chars = 0
            while p < b.count, b[p] != 9, b[p] != 10 { if b[p] & 0xC0 != 0x80 { chars += 1 }; p += 1 }
            if chars > n, chars <= n + 6, p < b.count, b[p] == 9 {
                p += 1
                while p < b.count, b[p] != 9, b[p] != 10 { p += 1 }       // 第一个写法
                var cost: Int32 = 0
                if p < b.count, b[p] == 9 {
                    p += 1
                    while p < b.count, b[p] >= 48, b[p] <= 57 { cost = cost * 10 + Int32(b[p] - 48); p += 1 }
                    cost += Int32(800 * (chars - n))
                    if top.count < 4 || cost < top[top.count - 1].cost {
                        top.append((line, cost))
                        top.sort { $0.cost < $1.cost }
                        if top.count > 4 { top.removeLast() }
                    }
                }
            }
            line = nextLine(b, line)
            scanned += 1
        }
        return top.compactMap { t in
            let (r, items) = entries(b, line: t.line)
            guard let first = items.first else { return nil }
            return (first.0, t.cost, r)
        }
    }

    /// 解析一行：读音后面每三（或带 /）项一个词条
    private func entries(_ b: UnsafeBufferPointer<UInt8>, line: Int) -> (reading: String, items: [(String, Int32, UInt16, UInt16)]) {
        var p = line
        var fields: [String] = []
        var start = p
        while p <= b.count {
            let c: UInt8 = p < b.count ? b[p] : 10
            if c == 9 || c == 10 {
                fields.append(String(decoding: UnsafeBufferPointer(rebasing: b[start..<p]), as: UTF8.self))
                start = p + 1
                if c == 10 { break }
            }
            p += 1
        }
        var items: [(String, Int32, UInt16, UInt16)] = []
        var i = 1
        while i + 2 < fields.count {
            let surface = fields[i]
            let cost = Int32(fields[i + 1]) ?? 10000
            let ids = fields[i + 2].split(separator: "/")
            let l = UInt16(ids.first ?? "") ?? unknownID
            let r = ids.count > 1 ? (UInt16(ids[1]) ?? l) : l
            items.append((surface, cost, l, r))
            i += 3
        }
        return (fields.first ?? "", items)
    }

    private func connection(_ c: UnsafeBufferPointer<UInt8>, _ rid: UInt16, _ lid: UInt16) -> Int32 {
        let r = Int(rid), l = Int(lid)
        guard r < idCount, l < idCount else { return 3000 }
        return Int32(c[2 + r * idCount + l]) << 6
    }

    /// 词格 + 整句最好的分法（Viterbi）：从开头起的词（排候选用）和整句的一个个词
    private func lattice(_ b: UnsafeBufferPointer<UInt8>, _ cb: UnsafeBufferPointer<UInt8>, chars: [Character],
                         pieceBytes: [[UInt8]], learned: LearnedLookup?) -> (firstWords: [(Node, Int)], path: [Node]) {
        let n = chars.count
        // 1. 词格：每个起点能查到的词
        var starting = [[Node]](repeating: [], count: n)
        var firstWords: [(Node, Int)] = []   // 从开头起的词（不限条数，排序用）
        for i in 0..<n {
            var key: [UInt8] = []
            for j in i..<min(n, i + Self.maxWordLength) {
                key += pieceBytes[j]
                let lb = lowerBound(b, key)
                guard lb < b.count, compare(b, line: lb, key, prefixOnly: true) == 0 else { break }
                guard compare(b, line: lb, key, prefixOnly: false) == 0 else { continue }
                let items = entries(b, line: lb).items
                var perID: [UInt32: Node] = [:]
                for (s, c, l, r) in items {
                    let node = Node(start: i, end: j + 1, surface: s, cost: c, lid: l, rid: r)
                    if i == 0 { firstWords.append((node, Int(c))) }
                    let k = UInt32(l) << 16 | UInt32(r)
                    if let old = perID[k], old.cost <= c { continue }
                    perID[k] = node
                }
                starting[i] += perID.values.sorted { $0.cost < $1.cost }.prefix(Self.nodesPerSpan)
            }
            // 用户选过的词：代价调低，整句转换时也优先用（田中さん、いつもの言い方）。
            // 只用两个字以上的读音，免得选过一次「葉」以后句子里的「は」都变成葉
            for (len, w, cnt) in learned?(chars, i) ?? [] where len >= 2 {
                let end = i + len
                let bonus = Int32(1500 + 400 * min(cnt, 5))
                if let k = starting[i].firstIndex(where: { $0.end == end && $0.surface == w }) {
                    let old = starting[i][k]
                    starting[i][k] = Node(start: i, end: end, surface: w, cost: max(0, old.cost - bonus),
                                          lid: old.lid, rid: old.rid)
                } else {
                    let node = Node(start: i, end: end, surface: w, cost: max(0, 6000 - bonus),
                                    lid: unknownID, rid: unknownID)
                    starting[i].append(node)
                    if i == 0 { firstWords.append((node, Int(node.cost))) }
                }
            }
            // 查不到的字：当成未知的一般名词，保证整句总能拼出来
            starting[i].append(Node(start: i, end: i + 1, surface: String(chars[i]), cost: 12000,
                                    lid: unknownID, rid: unknownID))
        }

        // 2. 整句：Viterbi（词本身的代价 + 前后词性的连接代价）
        var bestCost = [[Int32]](repeating: [], count: n)
        var back = [[Int]](repeating: [], count: n)        // 前一个节点在 ending 里的位置
        var ending = [[(start: Int, idx: Int)]](repeating: [], count: n + 1)
        for i in 0..<n {
            bestCost[i] = [Int32](repeating: .max, count: starting[i].count)
            back[i] = [Int](repeating: -1, count: starting[i].count)
            for (k, node) in starting[i].enumerated() {
                var best: Int32 = .max
                var from = -1
                if i == 0 {
                    best = connection(cb, 0, node.lid) + node.cost
                } else {
                    for (e, prev) in ending[i].enumerated() {
                        let pc = bestCost[prev.start][prev.idx]
                        guard pc != .max else { continue }
                        let pn = starting[prev.start][prev.idx]
                        let c = pc + connection(cb, pn.rid, node.lid) + node.cost
                        if c < best { best = c; from = e }
                    }
                }
                bestCost[i][k] = best
                back[i][k] = from
                ending[node.end].append((i, k))
            }
        }
        var path: [Node] = []
        var endBest: Int32 = .max
        var endAt = -1
        for (e, prev) in ending[n].enumerated() {
            let pc = bestCost[prev.start][prev.idx]
            guard pc != .max else { continue }
            let c = pc + connection(cb, starting[prev.start][prev.idx].rid, 0)
            if c < endBest { endBest = c; endAt = e }
        }
        var pos = n
        var e = endAt
        while e >= 0, pos > 0 {
            let ref = ending[pos][e]
            let node = starting[ref.start][ref.idx]
            path.append(node)
            e = back[ref.start][ref.idx]
            pos = ref.start
        }
        path.reverse()
        return (firstWords, path)
    }

    /// 整句转换分成的一段段（文节：わたしはがくせいです → 私は / 学生です，每段的读音和写法）：日文输入法按空格后一段一段改字用。
    /// 词库没加载好时整句一段、原样假名
    func segments(for reading: String, learned: LearnedLookup? = nil) -> [(reading: String, word: String)] {
        let chars = Array(reading)
        guard !chars.isEmpty else { return [] }
        guard isLoaded else { return [(reading, reading)] }
        let pieceBytes = chars.map { Array(String($0).utf8) }
        let path = dict.withUnsafeBytes { (draw: UnsafeRawBufferPointer) -> [Node] in
            conn.withUnsafeBytes { (craw: UnsafeRawBufferPointer) -> [Node] in
                lattice(draw.bindMemory(to: UInt8.self), craw.bindMemory(to: UInt8.self), chars: chars,
                        pieceBytes: pieceBytes, learned: learned).path
            }
        }
        guard !path.isEmpty else { return [(reading, reading)] }
        // 拼成文节（像微软、谷歌日语输入法）：没转汉字的短假名（は を です ます て た）接在前一段后面：
        // 私 | は → 私は，勉強 | し | て | い | ます → 勉強しています
        var out: [(reading: String, word: String)] = []
        for node in path {
            let r = String(chars[node.start..<node.end])
            let isHiragana = node.surface.unicodeScalars.allSatisfy { (0x3041...0x309F).contains($0.value) || $0.value == 0x30FC }
            if !out.isEmpty, node.surface == r, isHiragana, r.count <= 2 {
                out[out.count - 1].reading += r
                out[out.count - 1].word += node.surface
            } else {
                out.append((r, node.surface))
            }
        }
        return out
    }

    // MARK: 候选

    /// 读音的候选：整句、预测、从开头起的各个词、平假名、片假名
    func candidates(for reading: String, limit: Int = 80, learned: LearnedLookup? = nil) -> [Candidate] {
        let chars = Array(reading)
        let n = chars.count
        guard n > 0 else { return [] }
        let hira = reading
        let kata = Romaji.katakana(reading)
        guard isLoaded else {
            return [Candidate(word: hira, consumed: n), Candidate(word: kata, consumed: n)]
        }
        let pieceBytes = chars.map { Array(String($0).utf8) }

        return dict.withUnsafeBytes { (draw: UnsafeRawBufferPointer) -> [Candidate] in
            conn.withUnsafeBytes { (craw: UnsafeRawBufferPointer) -> [Candidate] in
                let b = draw.bindMemory(to: UInt8.self)
                let cb = craw.bindMemory(to: UInt8.self)
                let lat = lattice(b, cb, chars: chars, pieceBytes: pieceBytes, learned: learned)
                var firstWords = lat.firstWords
                let sentence = lat.path.map(\.surface)

                var result: [Candidate] = []
                var seen = Set<String>()
                func add(_ c: Candidate) {
                    let tag = "\(c.word)#\(c.consumed)"
                    guard !seen.contains(tag) else { return }
                    seen.insert(tag)
                    result.append(c)
                }
                if !sentence.isEmpty { add(Candidate(word: sentence.joined(), consumed: n)) }

                // 3. 预测：以这个读音开头的更长的词（ありがと → ありがとう），多 1 个假名代价加 800
                var pred: [(word: String, cost: Int32, reading: String)] = []
                if n >= 2 { pred = predictions(b, pieceBytes.flatMap { $0 }, typed: n) }

                // 读音完全对上的词先排（最多 5 个），预测的更长的词排在它们后面；
                // 但前两个之后，比最好的预测冷门得多的同音词（罕见的姓、地名，代价高出 2000 以上）让预测先出
                firstWords.sort { a, c in
                    a.0.end != c.0.end ? a.0.end > c.0.end : a.1 < c.1
                }
                var exactCount = 0
                for (node, cost) in firstWords where node.end == n && result.count < 6 {
                    if exactCount >= 2, let best = pred.first, cost > Int(best.cost) + 2000 { break }
                    add(Candidate(word: node.surface, consumed: n))
                    exactCount += 1
                }
                for p in pred { add(Candidate(word: p.word, consumed: n, fullReading: p.reading)) }

                // 4. 从开头起的词：先长后短，同长按代价
                var perLength: [Int: Int] = [:]
                for (node, _) in firstWords where result.count < limit {
                    let taken = perLength[node.end, default: 0]
                    guard taken < (node.end == 1 ? 40 : 20) else { continue }
                    let before = result.count
                    add(Candidate(word: node.surface, consumed: node.end))
                    if result.count > before { perLength[node.end] = taken + 1 }
                }

                // 5. 平假名、片假名原样（排在前面几个之后）
                for w in [hira, kata] where !seen.contains("\(w)#\(n)") {
                    seen.insert("\(w)#\(n)")
                    result.insert(Candidate(word: w, consumed: n), at: min(result.count, w == hira ? 3 : 4))
                }
                return result
            }
        }
    }
}
