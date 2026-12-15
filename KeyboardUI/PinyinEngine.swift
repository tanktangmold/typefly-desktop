import Foundation

/// 本地拼音引擎：拼音切分、模糊音、拼错纠正、整句 / 词语候选、联想。词库见 Resources/pinyin_dict.txt。
final class PinyinEngine {
    static let shared = PinyinEngine()

    struct Candidate: Hashable {
        let word: String
        let consumed: Int      // 用掉了几个拼音音节（token）
        let key: UInt64        // 音节编码，用于记住用户的选择
        let count: Int
        var consumesAll = false   // 纠错候选：选中后整串拼音都用掉
        var isCorrection = false
        var rest: String? = nil   // 九宫格：选中后剩下的输入（各候选的切分不一样，不能按音节数算）
    }

    /// 一次输入的结果
    struct Suggestion {
        var tokens: [Token]
        var candidates: [Candidate]
        var display: String          // 显示在拼音栏，如 ming'tian；纠错时为「mingtain → ming'tian」
    }

    /// 模糊音 / 纠错开关（在 App 设置里改）
    struct Options: Equatable {
        var pingQiao = true   // z=zh c=ch s=sh
        var nasal = true      // an=ang en=eng in=ing
        var nl = true         // n=l
        var hf = false        // h=f
        var rl = false        // r=l
        var typo = true       // 拼错自动纠正
        var learn = true      // 记住常用词（关掉后不记、也不按记住的排序）
    }

    struct Token {
        let text: String
        let isFull: Bool
        let allowed: SylSet   // 精确匹配的音节
        let fuzzy: SylSet     // 模糊音匹配的音节（打分时扣分）
    }

    /// 512 位的音节集合（音节总数约 416）
    struct SylSet {
        var bits = [UInt64](repeating: 0, count: 8)
        mutating func insert(_ id: UInt16) { bits[Int(id >> 6)] |= 1 << UInt64(id & 63) }
        mutating func formUnion(_ o: SylSet) { for i in 0..<8 { bits[i] |= o.bits[i] } }
        func contains(_ id: UInt16) -> Bool { bits[Int(id >> 6)] & (1 << UInt64(id & 63)) != 0 }
        var isEmpty: Bool { bits.allSatisfy { $0 == 0 } }
    }

    /// 每个词条 16 字节（几十万词，键盘扩展的内存有限）
    private struct Entry {
        /// 低 54 位：音节编码（每个音节 9 bit，最多 6 个）；54–56 位：音节数；57–63 位：词在词库文件里的字节数
        private let bits: UInt64
        var score: Float      // ln(词频 / 总词频)
        /// 词在词库文件里的位置：词库按内存映射读入，词不另外复制一份进内存。
        /// 最高位是 1 时是 Entry.added 里的下标（学成的新词、通讯录名字）
        private let ref: UInt32

        var key: UInt64 { bits & 0x3F_FFFF_FFFF_FFFF }
        var count: UInt8 { UInt8(truncatingIfNeeded: (bits >> 54) & 7) }

        var word: String {
            if ref & 0x8000_0000 != 0 { return Entry.added[Int(ref & 0x7FFF_FFFF)] }
            return String(decoding: UnsafeBufferPointer(start: Entry.base! + Int(ref), count: Int(bits >> 57)), as: UTF8.self)
        }

        /// 词库文件（加载一次，一直保留，词都指向它）
        static var file: NSData?
        static var base: UnsafePointer<UInt8>?
        static var added: [String] = []

        init(word: String, key: UInt64, count: UInt8, score: Float) {
            ref = 0x8000_0000 | UInt32(Entry.added.count)
            Entry.added.append(word)
            bits = key | UInt64(count & 7) << 54
            self.score = score
        }

        /// length < 128（词库里的词最多 6 个字）
        init(offset: Int, length: Int, key: UInt64, count: UInt8, score: Float) {
            ref = UInt32(offset)
            bits = key | UInt64(count & 7) << 54 | UInt64(length) << 57
            self.score = score
        }
    }

    private static let bitsPerSyl: UInt64 = 9
    /// 这几个是「呒、嗯、哼」的读音，但打字时几乎都是简拼（m = ming/men…），按前缀处理
    private static let abbrevOnly: Set<String> = ["m", "n", "ng", "hm", "hng"]
    private static let maxSyllables = 6
    /// 模糊音每个音节扣的分（ln 词频），保证打对的字排在前面
    private static let fuzzyPenalty: Float = 6.0
    /// 纠错一处扣的分，以及纠错结果至少要好多少才显示 / 排第一
    private static let editPenalty: Float = 3.0
    private static let showMargin: Float = 2.0
    private static let firstMargin: Float = 5.0
    /// 多打一个重复的字母（jii、haoo）只算小错
    private static let repeatPenalty: Float = 1.0
    /// 另一种切法要好这么多才换（打分差不多时照原来的切法）
    var segmentMargin: Float = 1.0

    var options = Options()
    var isLoaded = false
    private var loading = false
    private var waiters: [() -> Void] = []
    fileprivate var mappedIndex: MappedIndex?           // 大表映射的缓存文件（一直留着）
    private var syllables: [String] = []
    private var sylID: [String: UInt16] = [:]
    private var prefixSets: [String: SylSet] = [:]     // 拼音前缀 → 以它开头的音节
    // 拼错纠正时快速判断一种写法能不能切成音节：字母打包成整数（每个 5 bit），不用生成字符串
    private var fullPacked = Set<UInt32>()             // 完整音节（不含 m / n 这类只当简拼用的）
    private var prefixPacked = Set<UInt32>()           // 所有音节前缀
    // 下面这几份大表（几十万词条）第二次起从缓存文件内存映射读入，不算进键盘的内存（见 MappedIndex）
    private var entries = MappedArray<Entry>()
    private var byFirst = IndexLists()                 // 首音节 → 词条下标
    private var byChar = CharLists()                   // 首字 → 词条下标（联想用）
    private var learned: [String: Int] = [:]           // "词\t编码" → 选择次数
    private var learnedSylKeys = Set<UInt64>()         // 学过的词的音节编码：打分时先查它，命中才拼字符串查次数
    static let learnedKey = "learnedWords"
    private var learnedAt: [String: Double] = [:]      // "词\t编码" → 最后一次选的时间（最近选的排最前）
    static let learnedAtKey = "learnedWordsAt"
    private struct LearnedWord { let word: String; let key: UInt64; let count: Int; let tag: String }
    private var learnedList: [LearnedWord] = []        // 拆好的学过的词：打了开头就提示整个词时逐个对
    private var learnedPhrases: [Int32] = []           // 学成新词加进词库的下标（清除时作废）
    // 上下文（Resources/pinyin_bigram.txt）：两个词常连着用时整句加分，分清「说得对 / 说的话」「再聊 / 在家」
    private var bigramIDs = WordIDs()                  // 上下文表里出现的词 → 编号
    private var entryWordID = MappedArray<Int32>()     // 每个词条的词在上下文表里的编号（-1 = 没有）
    private var bigramKeys = MappedArray<UInt64>()     // 编号1 << 32 | 编号2，排好序（二分查找，比字典省内存）
    private var bigramValues = MappedArray<Float16>()  // 对应的 PMI
    // 九宫格（第一次用时才建）
    private var t9Full: [String: SylSet] = [:]         // 数字串 → 按键正好是它的音节（94 → xi、yi、zi…）
    private var t9Prefix: [String: SylSet] = [:]       // 数字串 → 按键以它开头的音节
    private var t9FullList: [String: [UInt16]] = [:]
    private var t9PrefixList: [String: [UInt16]] = [:]
    private var sylDigits: [[UInt8]] = []              // 每个音节的按键（ASCII 数字）
    private var t9Singles: [UInt8: [Int32]] = [:]      // 声母在这个键上的常用单字（只按了声母时用）
    private var sylPopularity: [Float] = []            // 每个音节最常用的单字的分数（选拼音栏排序用）
    /// 上下文加分的权重（整句 = 词频分 + 权重 × PMI）
    var contextWeight: Float = 0.8
    /// 整句时每个位置保留几种「最后一个词」
    private static let beam = 12
    // iPhone 通讯录里的名字（SystemLexicon）：拼音打全时排第一
    // 整句里语气词单字（吗呢吧…）后面还有字时扣分：词库里没有的词只能一个个字拼，「喷 ma ji」不该拼出「吗」
    private var particleEntries = Set<Int32>()         // 语气词单字的词条下标
    private static let particles = Set("吗呢吧啊呀嘛哦啦呗咯哈")
    // 介词、连词单字（把被与及…）后面总要接东西：在整句最后时扣分（「翻译我 ba」→ 吧，「多少 yu」→ 鱼，不是「把」「与」）
    private var linkerEntries = Set<Int32>()
    private static let linkers = Set("把被与及而并且于从向以其之")
    private static let particlePenalty: Float = 3.0
    private var systemSet = Set<String>()              // "词\t编码"
    private var systemAdded: [Int32] = []              // 为名字新加进词库的下标（换一批时作废）
    private var pendingSystem: [(word: String, syllables: [String])]?
    private static let systemScore: Float = -10.5

    // MARK: - 加载

    /// 后台加载词库，完成后在主线程回调
    func load(_ done: @escaping () -> Void = {}) {
        if isLoaded { done(); return }
        waiters.append(done)
        if loading { return }
        loading = true
        DispatchQueue.global(qos: .userInitiated).async {
            self.loadSync()
            DispatchQueue.main.async {
                self.isLoaded = true
                self.restoreLearnedPhrases()
                if let p = self.pendingSystem { self.pendingSystem = nil; self.setSystemWords(p) }
                self.loading = false
                let w = self.waiters
                self.waiters = []
                w.forEach { $0() }
            }
        }
    }

    /// 测试时可以指定词库文件
    var dictionaryURL: URL?

    /// 索引缓存文件。nil = 不用缓存（测试用指定词库时默认不用）
    var indexURL: URL?

    func loadSync() {
        guard let url = dictionaryURL ?? Self.resource("pinyin_dict", "txt"),
              let file = try? NSData(contentsOf: url, options: .alwaysMapped), file.length < 0x7FFF_FFFF else { return }
        // 词条直接指向文件里的词（Entry.word），文件要一直留着
        Entry.file = file
        Entry.base = file.bytes.assumingMemoryBound(to: UInt8.self)

        // 大表第二次起从缓存文件映射：键盘内存只有几十 MB，自己建一份要多占约 20 MB，系统会把键盘关掉
        let cache = indexURL ?? (dictionaryURL == nil ? Self.defaultIndexURL : nil)
        let stamp = indexStamp(dictSize: file.length)
        let sylList: [String]
        if let cache, let mapped = MappedIndex(url: cache, stamp: stamp) {
            sylList = adopt(mapped)
        } else {
            sylList = buildTables(file)
            // 存好缓存后马上换成映射的那份，刚建的数组随即释放
            if let cache, writeIndex(to: cache, stamp: stamp, syllables: sylList),
               let mapped = MappedIndex(url: cache, stamp: stamp) {
                _ = adopt(mapped)
            }
        }

        var sylStrMap: [String: UInt16] = [:]
        for (id, s) in sylList.enumerated() { sylStrMap[s] = UInt16(id) }

        // 所有音节的前缀集合（用于简拼、未打完的音节）
        var prefixes: [String: SylSet] = [:]
        for (id, s) in sylList.enumerated() {
            var p = ""
            for ch in s {
                p.append(ch)
                prefixes[p, default: SylSet()].insert(UInt16(id))
            }
        }

        let saved = AppGroup.defaults.dictionary(forKey: Self.learnedKey) as? [String: Int] ?? [:]

        var full = Set<UInt32>()
        for s in sylList where !Self.abbrevOnly.contains(s) {
            if let k = Self.pack(Array(s.utf8)[...]) { full.insert(k) }
        }
        var pre = Set<UInt32>()
        for p in prefixes.keys { if let k = Self.pack(Array(p.utf8)[...]) { pre.insert(k) } }

        syllables = sylList
        sylID = sylStrMap
        prefixSets = prefixes
        fullPacked = full
        prefixPacked = pre
        learned = saved
        learnedAt = AppGroup.defaults.dictionary(forKey: Self.learnedAtKey) as? [String: Double] ?? [:]
        rebuildLearnedKeys()
        buildParticles()
    }

    /// 找出语气词、介词连词单字的词条
    private func buildParticles() {
        var p = Set<Int32>(), l = Set<Int32>()
        for list in byFirst {
            for idx in list where entries[Int(idx)].count == 1 {
                guard let c = entries[Int(idx)].word.first else { continue }
                if Self.particles.contains(c) { p.insert(idx) }
                if Self.linkers.contains(c) { l.insert(idx) }
            }
        }
        particleEntries = p
        linkerEntries = l
    }

    /// 逐字节解析词库和上下文表，在内存里建好大表；返回音节表
    private func buildTables(_ file: NSData) -> [String] {

        // 直接逐字节解析（文件按内存映射读入），避免生成整份大字符串，键盘扩展内存很紧
        var sylList: [String] = []
        var sylMap: [UInt64: UInt16] = [:]   // 音节字母打包成整数 → 编号
        var list: [Entry] = []
        var total: Double = 0

        do {
            let b = UnsafeBufferPointer(start: Entry.base!, count: file.length)
            let n = b.count
            var lines = 0
            for c in b where c == 10 { lines += 1 }
            list.reserveCapacity(lines + 1)     // 按行数一次留够，不让数组翻倍扩容浪费内存
            var i = 0
            while i < n {
                // 词
                let ws = i
                while i < n && b[i] != 9 && b[i] != 10 { i += 1 }
                let we = i
                guard i < n, b[i] == 9 else { i += 1; continue }
                i += 1
                // 词频
                var freq: Double = 0
                while i < n && b[i] >= 48 && b[i] <= 57 { freq = freq * 10 + Double(b[i] - 48); i += 1 }
                guard i < n, b[i] == 9 else { while i < n && b[i] != 10 { i += 1 }; i += 1; continue }
                i += 1
                // 音节
                var key: UInt64 = 0
                var count = 0
                var ok = true
                while i < n && b[i] != 10 {
                    var packed: UInt64 = 0
                    let ss = i
                    while i < n && b[i] != 32 && b[i] != 10 { packed = (packed << 8) | UInt64(b[i]); i += 1 }
                    if i > ss {
                        let id: UInt16
                        if let existing = sylMap[packed] {
                            id = existing
                        } else if sylList.count < 512 {
                            id = UInt16(sylList.count)
                            sylList.append(String(decoding: UnsafeBufferPointer(rebasing: b[ss..<i]), as: UTF8.self))
                            sylMap[packed] = id
                        } else { ok = false; id = 0 }
                        if count < Self.maxSyllables {
                            key |= UInt64(id) << (Self.bitsPerSyl * UInt64(count))
                        } else { ok = false }
                        count += 1
                    }
                    if i < n && b[i] == 32 { i += 1 }
                }
                i += 1 // 换行
                guard ok, count > 0, we > ws, we - ws < 128 else { continue }
                list.append(Entry(offset: ws, length: we - ws, key: key, count: UInt8(count), score: Float(log(max(freq, 1)))))
                total += freq
            }
        }

        let lnTotal = Float(log(max(total, 1)))
        var first = [[Int32]](repeating: [], count: sylList.count)
        var chars: [Character: [Int32]] = [:]
        for i in list.indices {
            list[i].score -= lnTotal
            first[Int(list[i].key & 0x1FF)].append(Int32(i))
            if list[i].count >= 2, let c = list[i].word.first { chars[c, default: []].append(Int32(i)) }
        }
        loadBigram(&list)   // 在交给 entries 之前改分数，免得整份词条被复制一遍
        entries = MappedArray(list)
        byFirst = IndexLists(first)
        byChar = CharLists(chars)
        return sylList
    }

    /// 词库文件：键盘扩展里直接有；App 的「试用键盘」从内嵌的键盘扩展包里读（App 不再另带一份）
    private static func resource(_ name: String, _ ext: String) -> URL? {
        if let u = Bundle(for: PinyinEngine.self).url(forResource: name, withExtension: ext) { return u }
        guard let plugins = Bundle.main.builtInPlugInsURL,
              let items = try? FileManager.default.contentsOfDirectory(at: plugins, includingPropertiesForKeys: nil) else { return nil }
        for appex in items where appex.pathExtension == "appex" {
            if let u = Bundle(url: appex)?.url(forResource: name, withExtension: ext) { return u }
        }
        return nil
    }

    var bigramURL: URL?

    private func loadBigram(_ entries: inout [Entry]) {
        guard let url = bigramURL ?? Self.resource("pinyin_bigram", "txt"),
              let data = try? Data(contentsOf: url, options: .alwaysMapped) else { return }
        var ids: [String: Int32] = [:]
        var table: [(UInt64, Float16)] = []
        table.reserveCapacity(50_000)
        var spoken: [String: Float] = [:]             // 口语例句里的词频（ln）
        // 逐字节解析（和词库一样，不生成整份大字符串）：每行 词1<TAB>词2<TAB>数字，或 @<TAB>词<TAB>数字
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            let b = raw.bindMemory(to: UInt8.self)
            let n = b.count
            var i = 0
            func field() -> Range<Int>? {
                let st = i
                while i < n && b[i] != 9 && b[i] != 10 { i += 1 }
                guard i < n, b[i] == 9 else { return nil }
                i += 1
                return st..<(i - 1)
            }
            func str(_ r: Range<Int>) -> String { String(decoding: UnsafeBufferPointer(rebasing: b[r]), as: UTF8.self) }
            func id(_ r: Range<Int>) -> Int32 {
                let k = str(r)
                if let v = ids[k] { return v }
                let v = Int32(ids.count)
                ids[k] = v
                return v
            }
            while i < n {
                if b[i] == 35 { while i < n && b[i] != 10 { i += 1 }; i += 1; continue }   // # 注释
                guard let f1 = field(), let f2 = field() else { while i < n && b[i] != 10 { i += 1 }; i += 1; continue }
                var neg = false, v = 0
                if i < n && b[i] == 45 { neg = true; i += 1 }
                while i < n && b[i] >= 48 && b[i] <= 57 { v = v * 10 + Int(b[i] - 48); i += 1 }
                while i < n && b[i] != 10 { i += 1 }
                i += 1
                let value = Float(neg ? -v : v) / 10
                if f1.count == 1 && b[f1.lowerBound] == 64 {        // @
                    spoken[str(f2)] = value
                } else {
                    table.append((UInt64(UInt32(id(f1))) << 32 | UInt64(UInt32(id(f2))), Float16(value)))
                }
            }
        }
        table.sort { $0.0 < $1.0 }
        bigramIDs = WordIDs(ids)
        bigramKeys = MappedArray(table.map(\.0))
        bigramValues = MappedArray(table.map(\.1))
        entryWordID = MappedArray(entries.map { ids[$0.word] ?? -1 })
        // 词频 = 词库词频和口语词频各占一部分（词库是书面语为主，「履行」会排在「旅行」前面）
        // 口语词频按各个读音在词库里的比例分（「说」的口语词频不能加到冷门读音 yue 上）
        let a = spokenWeight
        if a > 0 {
            var wordTotal: [String: Float] = [:]
            for e in entries where spoken[e.word] != nil { wordTotal[e.word, default: 0] += exp(e.score) }
            for i in entries.indices {
                let p = exp(entries[i].score)
                var mixed = (1 - a) * p
                if let sp = spoken[entries[i].word], let t = wordTotal[entries[i].word], t > 0 { mixed += a * exp(sp) * p / t }
                entries[i].score = log(mixed)
            }
        }
    }

    /// 整句里每多一个词扣的分（单字词频高，不扣的话容易拆成一个个单字）
    var wordPenalty: Float = 0

    /// 口语词频占的比例
    var spokenWeight: Float = 0.3

    @inline(__always) private func context(_ a: Int32, _ b: Int32) -> Float {
        guard a >= 0, b >= 0 else { return 0 }
        let k = UInt64(UInt32(a)) << 32 | UInt64(UInt32(b))
        var lo = 0, hi = bigramKeys.count
        while lo < hi {
            let mid = (lo + hi) >> 1
            if bigramKeys[mid] < k { lo = mid + 1 } else { hi = mid }
        }
        return lo < bigramKeys.count && bigramKeys[lo] == k ? Float(bigramValues[lo]) : 0
    }

    /// 词在上下文表里的编号（刚上屏的词，用来给接下来的整句加分）
    func contextID(_ word: String?) -> Int32 { word.flatMap { bigramIDs[$0] } ?? -1 }

    private func rebuildLearnedKeys() {
        learnedList = learned.keys.compactMap { Self.parseLearned($0) }
        learnedSylKeys = Set(learnedList.map(\.key))
    }

    private static func parseLearned(_ tag: String) -> LearnedWord? {
        let parts = tag.split(separator: "\t")
        guard parts.count == 2, let key = UInt64(parts[1]) else { return nil }
        return LearnedWord(word: String(parts[0]), key: key, count: parts[0].count, tag: tag)
    }

    // MARK: - 模糊音

    /// 一个拼音（完整音节或前缀）按模糊音规则能变成哪些写法
    private func fuzzyForms(_ s: String) -> [String] {
        var initials = [""]
        var rest = s
        func split(_ p: String) -> Bool {
            if s.hasPrefix(p) { rest = String(s.dropFirst(p.count)); return true }
            return false
        }
        if options.pingQiao, split("zh") { initials = ["zh", "z"] }
        else if options.pingQiao, split("ch") { initials = ["ch", "c"] }
        else if options.pingQiao, split("sh") { initials = ["sh", "s"] }
        else if options.pingQiao, split("z") { initials = ["z", "zh"] }
        else if options.pingQiao, split("c") { initials = ["c", "ch"] }
        else if options.pingQiao, split("s") { initials = ["s", "sh"] }
        else if (options.nl || options.rl), split("l") {
            initials = ["l"] + (options.nl ? ["n"] : []) + (options.rl ? ["r"] : [])
        }
        else if options.nl, split("n") { initials = ["n", "l"] }
        else if options.hf, split("h") { initials = ["h", "f"] }
        else if options.hf, split("f") { initials = ["f", "h"] }
        else if options.rl, split("r") { initials = ["r", "l"] }
        else { initials = [""] }

        var finals = [rest]
        if options.nasal {
            if rest.hasSuffix("ang") { finals.append(String(rest.dropLast())) }
            else if rest.hasSuffix("eng") { finals.append(String(rest.dropLast())) }
            else if rest.hasSuffix("ing") { finals.append(String(rest.dropLast())) }
            else if rest.hasSuffix("an") || rest.hasSuffix("en") || rest.hasSuffix("in") { finals.append(rest + "g") }
        }
        var out: [String] = []
        for i in initials { for f in finals { let v = i + f; if v != s { out.append(v) } } }
        return out
    }

    private func makeToken(_ piece: String) -> Token {
        let isFull = sylID[piece] != nil && !Self.abbrevOnly.contains(piece)
        var allowed = SylSet()
        if isFull, let id = sylID[piece] { allowed.insert(id) } else if let p = prefixSets[piece] { allowed = p }
        var fuzzy = SylSet()
        for v in fuzzyForms(piece) {
            if isFull {
                if let id = sylID[v] { fuzzy.insert(id) }
            } else if let p = prefixSets[v] {
                fuzzy.formUnion(p)
            }
        }
        return Token(text: piece, isFull: isFull, allowed: allowed, fuzzy: fuzzy)
    }

    // MARK: - 拼音切分

    /// 把输入（a-z 和 '）切成音节。' 是强制分隔符。
    func tokenize(_ input: String) -> [Token] {
        var tokens: [Token] = []
        for chunk in input.split(separator: "'", omittingEmptySubsequences: true) {
            tokens += segment(Array(chunk.utf8))
        }
        return tokens
    }

    private func segment(_ s: [UInt8]) -> [Token] {
        var tokens: [Token] = []
        var i = 0
        for len in segmentLengths(s) {
            tokens.append(makeToken(String(decoding: s[i..<(i + len)], as: UTF8.self)))
            i += len
        }
        return tokens
    }

    /// 切分：从后往前动态规划，完整音节代价 1，简拼 / 未打完的音节代价 1.6；同代价时优先让前面的音节更长。
    /// 返回每段的字母数。字母打包成整数查表，不生成字符串（拼错纠正时每次按键要切几百种写法）
    private func segmentLengths(_ s: [UInt8]) -> [Int] {
        let n = s.count
        guard n > 0 else { return [] }
        var cost = [Double](repeating: .infinity, count: n + 1)
        var next = [Int](repeating: -1, count: n + 1)
        var keys = [UInt32](repeating: 0, count: 7)
        cost[n] = 0
        for i in stride(from: n - 1, through: 0, by: -1) {
            var valid = 0
            var k: UInt32 = 0
            for len in 1...min(6, n - i) {
                let c = s[i + len - 1]
                guard c >= 97, c <= 122 else { break }
                k = k << 5 | UInt32(c - 96)
                keys[len] = k
                valid = len
            }
            for len in stride(from: valid, through: 1, by: -1) {
                let c: Double
                if fullPacked.contains(keys[len]) { c = 1 }
                else if prefixPacked.contains(keys[len]) { c = 1.6 }
                else { continue }
                if c + cost[i + len] < cost[i] - 1e-9 {
                    cost[i] = c + cost[i + len]
                    next[i] = i + len
                }
            }
            if next[i] == -1 {
                // 无法识别的字母，单独成一个 token（不会匹配任何词）
                cost[i] = 5 + cost[i + 1]
                next[i] = i + 1
            }
        }
        var lengths: [Int] = []
        var i = 0
        while i < n {
            lengths.append(next[i] - i)
            i = next[i]
        }
        return lengths
    }

    /// 输入去掉前 k 个音节后剩下的部分
    func remaining(_ input: String, afterTokens k: Int, tokens: [Token]) -> String {
        var letters = tokens.prefix(k).reduce(0) { $0 + $1.text.count }
        var idx = input.startIndex
        while idx < input.endIndex {
            if input[idx] == "'" { idx = input.index(after: idx); continue }
            if letters == 0 { break }
            letters -= 1
            idx = input.index(after: idx)
        }
        while idx < input.endIndex, input[idx] == "'" { idx = input.index(after: idx) }
        return String(input[idx...])
    }

    func display(_ tokens: [Token]) -> String {
        tokens.map(\.text).joined(separator: "'")
    }

    // MARK: - 匹配和打分

    private func syl(_ key: UInt64, _ i: Int) -> UInt16 {
        UInt16((key >> (Self.bitsPerSyl * UInt64(i))) & 0x1FF)
    }

    /// 词条能否接在第 start 个音节处；能的话返回扣分（模糊音每个扣 fuzzyPenalty）
    private func matchPenalty(_ e: Entry, _ tokens: [Token], at start: Int) -> Float? {
        let c = Int(e.count)
        guard start + c <= tokens.count else { return nil }
        var penalty: Float = 0
        for j in 0..<c {
            let id = syl(e.key, j)
            let t = tokens[start + j]
            if t.allowed.contains(id) { continue }
            if t.fuzzy.contains(id) { penalty += Self.fuzzyPenalty; continue }
            return nil
        }
        return penalty
    }

    private func learnKey(_ word: String, _ key: UInt64) -> String { "\(word)\t\(key)" }

    private func score(_ e: Entry) -> Float {
        var s = e.score
        if options.learn, learnedSylKeys.contains(e.key), let n = learned[learnKey(e.word, e.key)] { s += 1.5 * log(Float(1 + n)) }
        return s
    }

    /// 每个起点能匹配的词（下标, 得分）
    private func matchTable(_ tokens: [Token]) -> [[(Int32, Float)]] {
        let n = tokens.count
        var at = [[(Int32, Float)]](repeating: [], count: n)
        for i in 0..<n {
            var firstSet = tokens[i].allowed
            firstSet.formUnion(tokens[i].fuzzy)
            for (id, list) in byFirst.enumerated() where firstSet.contains(UInt16(id)) {
                for idx in list {
                    let e = entries[Int(idx)]
                    guard e.score > -.infinity else { continue }   // 清除后作废的学成词
                    if let p = matchPenalty(e, tokens, at: i) { at[i].append((idx, score(e) - p)) }
                }
            }
        }
        return at
    }

    /// Viterbi：覆盖全部音节、总分最高的词序列。分数 = 各词词频分 + 相邻两个词的上下文加分；
    /// 每个位置按「最后一个词」保留前几种（beam），before 是这次输入前刚上屏的词
    private func bestPath(_ at: [[(Int32, Float)]], _ n: Int, before: Int32 = -1,
                          ends: [[Int]]? = nil) -> (score: Float, words: [Entry])? {
        guard n > 0 else { return nil }
        struct State { var score: Float; var idx: Int32; var wid: Int32; var from: Int; var fromState: Int }
        var states = [[State]](repeating: [], count: n + 1)
        states[0] = [State(score: 0, idx: -1, wid: before, from: -1, fromState: -1)]
        let w = contextWeight
        for i in 0..<n {
            guard !states[i].isEmpty else { continue }
            if states[i].count > Self.beam {
                states[i].sort { $0.score > $1.score }
                states[i].removeLast(states[i].count - Self.beam)
            }
            let cur = states[i]
            var bestK = 0
            for k in cur.indices where cur[k].score > cur[bestK].score { bestK = k }
            for (m, (idx, raw)) in at[i].enumerated() {
                let j = ends?[i][m] ?? i + Int(entries[Int(idx)].count)
                var sc = raw
                if j == i + 1, j < n, particleEntries.contains(idx) { sc -= Self.particlePenalty }
                if j == i + 1, j == n, i > 0, linkerEntries.contains(idx) { sc -= Self.particlePenalty }
                let wid = Int(idx) < entryWordID.count ? entryWordID[Int(idx)] : -1
                var best = cur[bestK].score + w * context(cur[bestK].wid, wid)
                var from = bestK
                if wid >= 0 {
                    for k in cur.indices where k != bestK && cur[k].wid >= 0 {
                        let t = cur[k].score + w * context(cur[k].wid, wid)
                        if t > best { best = t; from = k }
                    }
                }
                states[j].append(State(score: best + sc - wordPenalty, idx: idx, wid: wid, from: i, fromState: from))
            }
        }
        guard let end = states[n].indices.max(by: { states[n][$0].score < states[n][$1].score }) else { return nil }
        var words: [Entry] = []
        var pos = n, k = end
        while pos > 0 {
            let st = states[pos][k]
            words.append(entries[Int(st.idx)])
            pos = st.from
            k = st.fromState
        }
        return (states[n][end].score, words.reversed())
    }

    private func sentenceKey(_ words: [Entry], syllables n: Int) -> UInt64 {
        guard n <= Self.maxSyllables else { return 0 }
        var key: UInt64 = 0
        var pos = 0
        for w in words {
            for k in 0..<Int(w.count) {
                key |= UInt64(syl(w.key, k)) << (Self.bitsPerSyl * UInt64(pos))
                pos += 1
            }
        }
        return key
    }

    // MARK: - 候选

    /// 输入一串拼音，返回切分、候选（含拼错纠正）和拼音栏显示
    func suggest(_ input: String, limit: Int = 80, after previous: String? = nil) -> Suggestion {
        var tokens = tokenize(input)
        guard isLoaded, !tokens.isEmpty else { return Suggestion(tokens: tokens, candidates: [], display: display(tokens)) }
        let n = tokens.count
        var at = matchTable(tokens)
        let before = contextID(previous)
        var path = bestPath(at, n, before: before)
        // 切法有两种时（ge'nan / gen'an、fang'an / fan'gan）两种都算，整句更通顺的那种算数（原生输入法的做法）
        if !input.contains("'") {
            for alt in boundaryAlternatives(tokens).prefix(4) {
                let a = matchTable(alt)
                if let p = bestPath(a, alt.count, before: before), p.score > (path?.score ?? -.infinity) + segmentMargin {
                    tokens = alt; at = a; path = p
                }
            }
        }

        var result: [Candidate] = []
        var seen = Set<String>()
        func add(_ c: Candidate) {
            let tag = "\(c.word)#\(c.consumed)"
            guard !seen.contains(tag) else { return }
            seen.insert(tag)
            result.append(c)
        }

        // 1. 整句
        if let path, path.words.count >= 2 {
            add(Candidate(word: path.words.map(\.word).joined(), consumed: n,
                          key: sentenceKey(path.words, syllables: n), count: n))
        }

        // 2. 从第一个音节开始的词：先长后短，同长按得分
        let fromStart = at[0].sorted { $0.1 > $1.1 }
        for len in stride(from: min(n, Self.maxSyllables), through: 1, by: -1) {
            let cap = len == 1 ? 50 : 20
            var taken = 0
            for (idx, _) in fromStart where Int(entries[Int(idx)].count) == len {
                let e = entries[Int(idx)]
                add(Candidate(word: e.word, consumed: len, key: e.key, count: len))
                taken += 1
                if taken >= cap || result.count >= limit { break }
            }
            if result.count >= limit { break }
        }

        // iPhone 通讯录里的名字：拼音打全（不是简拼、不靠模糊音）时排第一
        if !systemSet.isEmpty, tokens.allSatisfy(\.isFull) {
            for (idx, _) in fromStart.reversed() {
                let e = entries[Int(idx)]
                guard Int(e.count) == n, systemSet.contains(learnKey(e.word, e.key)),
                      matchPenalty(e, tokens, at: 0) == 0 else { continue }
                let c = Candidate(word: e.word, consumed: n, key: e.key, count: n)
                result.removeAll { $0.word == c.word && $0.consumed == n }
                result.insert(c, at: 0)
                seen.insert("\(c.word)#\(n)")
            }
        }

        // 3. 全是简拼时，zh / ch / sh 也可能是两个字的首字母（smsh = 什么时候，qrsh = 确认收货）
        if let alt = splitInitials(tokens), let altPath = bestPath(matchTable(alt), alt.count),
           altPath.score > (path?.score ?? -.infinity) - Self.showMargin {
            let c = Candidate(word: altPath.words.map(\.word).joined(), consumed: n,
                              key: sentenceKey(altPath.words, syllables: alt.count),
                              count: alt.count, consumesAll: true)
            if !seen.contains("\(c.word)#\(n)") {
                seen.insert("\(c.word)#\(n)")
                result.insert(c, at: altPath.score > (path?.score ?? -.infinity) ? 0 : min(1, result.count))
            }
        }

        // 4. 拼错纠正
        var shown = display(tokens)
        if options.typo, !input.contains("'"),
           let fix = correction(input, originalScore: path?.score) {
            let c = Candidate(word: fix.words.map(\.word).joined(), consumed: n,
                              key: sentenceKey(fix.words, syllables: fix.tokens.count),
                              count: fix.tokens.count, consumesAll: true, isCorrection: true)
            if !seen.contains("\(c.word)#\(n)") {
                // 多打了重复的字母：改了更通顺就排第一；其他错法要明显更通顺才排第一
                let margin = fix.penalty < Self.editPenalty ? Self.showMargin : Self.firstMargin
                let first = path == nil || fix.score > (path?.score ?? -.infinity) + margin
                if first { result.removeAll { $0.word == c.word } }   // 同一个词不重复出现（jii：喷码机* 和只用掉前三个音节的喷码机）
                result.insert(c, at: first ? 0 : min(1, result.count))
                if first { shown = "\(input) → \(display(fix.tokens))" }   // 不排第一时拼音栏照打的显示
            }
        }

        // 5. 选过的词排最前
        let mine = remembered(tokens, from: at[0])
        if !mine.isEmpty {
            let words = Set(mine.map(\.word))
            result.removeAll { words.contains($0.word) && ($0.consumed == n || $0.consumesAll) }
            result.insert(contentsOf: mine, at: 0)
        }
        return Suggestion(tokens: tokens, candidates: result, display: shown)
    }

    /// 另一种切法：相邻两个音节，前一个末尾的 n / g 挪给后一个，两边仍是完整音节（gen'an → ge'nan）
    private func boundaryAlternatives(_ t: [Token]) -> [[Token]] {
        guard t.count >= 2 else { return [] }
        var out: [[Token]] = []
        func full(_ s: String) -> Bool { sylID[s] != nil && !Self.abbrevOnly.contains(s) }
        for i in 0..<(t.count - 1) where t[i].isFull {
            let a = t[i].text, b = t[i + 1].text
            guard let last = a.last, last == "n" || last == "g" else { continue }
            let a2 = String(a.dropLast()), b2 = String(last) + b
            let lastToken = i + 1 == t.count - 1
            guard full(a2), full(b2) || (lastToken && !t[i + 1].isFull && prefixSets[b2] != nil) else { continue }
            var alt = t
            alt[i] = makeToken(a2)
            alt[i + 1] = makeToken(b2)
            out.append(alt)
        }
        return out
    }

    /// 输入全是声母简拼、其中有 zh / ch / sh 时，把它们拆成两个声母的另一种切分；否则返回 nil
    private func splitInitials(_ tokens: [Token]) -> [Token]? {
        guard tokens.count >= 2, tokens.allSatisfy({ !$0.isFull && $0.text.count <= 2 }),
              tokens.contains(where: { ["zh", "ch", "sh"].contains($0.text) }) else { return nil }
        var out: [Token] = []
        for t in tokens {
            if ["zh", "ch", "sh"].contains(t.text) {
                out.append(makeToken(String(t.text.first!)))
                out.append(makeToken("h"))
            } else {
                out.append(t)
            }
        }
        return out
    }

    func candidates(for tokens: [Token], limit: Int = 80) -> [Candidate] {
        suggest(tokens.map(\.text).joined(separator: "'"), limit: limit).candidates
    }

    /// a-z 字母（最多 6 个）打包成整数
    private static func pack(_ s: ArraySlice<UInt8>) -> UInt32? {
        guard s.count <= 6 else { return nil }
        var k: UInt32 = 0
        for c in s {
            guard c >= 97, c <= 122 else { return nil }
            k = k << 5 | UInt32(c - 96)
        }
        return k
    }

    private static let neighbors: [Character: String] = [
        "q": "wa", "w": "qes", "e": "wrd", "r": "etf", "t": "ryg", "y": "tuh", "u": "yij", "i": "uok", "o": "ipl", "p": "ol",
        "a": "qsz", "s": "awdz", "d": "sefx", "f": "drgc", "g": "fthv", "h": "gyjb", "j": "hukn", "k": "jilm", "l": "kop",
        "z": "asx", "x": "zsdc", "c": "xdfv", "v": "cfgb", "b": "vghn", "n": "bhjm", "m": "njk",
    ]
    private static let neighborBytes: [UInt8: [UInt8]] = Dictionary(uniqueKeysWithValues: neighbors.map {
        ($0.key.asciiValue!, Array($0.value.utf8))
    })
    private static let insertable: [UInt8] = Array("aeiouhgn".utf8)

    /// 改一处（调换相邻字母、少打、多打、按到旁边的键）能得到的所有写法 → 扣的分
    /// 多打一个重复的字母（jii → ji）最常见，只扣 repeatPenalty；其他扣 editPenalty
    private func editVariants(_ s: [UInt8]) -> [[UInt8]: Float] {
        var out: [[UInt8]: Float] = [:]
        func consider(_ v: [UInt8], _ p: Float = PinyinEngine.editPenalty) {
            if v != s, p < out[v] ?? .infinity { out[v] = p }
        }
        let n = s.count
        for i in 0..<n {
            var d = s; d.remove(at: i)                                    // 多打了一个字母
            consider(d, i > 0 && s[i - 1] == s[i] ? Self.repeatPenalty : Self.editPenalty)
            if i + 1 < n { var t = s; t.swapAt(i, i + 1); consider(t) } // 两个字母打反
            for c in Self.neighborBytes[s[i]] ?? [] { var r = s; r[i] = c; consider(r) }  // 按到旁边的键
        }
        for i in 0...n {
            for c in Self.insertable { var a = s; a.insert(c, at: i); consider(a) } // 少打一个字母
        }
        return out
    }

    /// 找改一处之后明显更通顺的整句。只在有把握时改（原生输入法的做法）：
    ///   - 改出来的音节不能比打的多（jii 不能改成 ji'ni，凭空多出一个字）
    ///   - 改出来的要有词库里的词（两个字以上），不能只是几个单字
    private func correction(_ input: String, originalScore: Float?) -> (tokens: [Token], words: [Entry], score: Float, penalty: Float)? {
        let bytes = Array(input.utf8)
        guard bytes.count >= 3, bytes.count <= 32, bytes.allSatisfy({ $0 >= 97 && $0 <= 122 }) else { return nil }
        let typedTokens = tokenize(input)
        let typed = typedTokens.filter { !$0.allowed.isEmpty }.count
        // 打的拼音本来就能切成完整音节（nin'nian）：重复的字母是用户要的，不当成多打
        let clean = typedTokens.allSatisfy { !$0.allowed.isEmpty } && typedTokens.dropLast().allSatisfy(\.isFull)
        // 先只看切分：全部是完整音节（最后一个可以没打完）、音节最少的写法
        var pool: [([UInt8], [Int], Float)] = []
        for (v, p) in editVariants(bytes) {
            let penalty = clean ? max(p, Self.editPenalty) : p
            let lens = segmentLengths(v)
            guard !lens.isEmpty else { continue }
            var i = 0
            var ok = true
            for (t, len) in lens.enumerated() {
                guard let k = Self.pack(v[i..<(i + len)]),
                      t == lens.count - 1 ? prefixPacked.contains(k) : fullPacked.contains(k) else { ok = false; break }
                i += len
            }
            if ok, lens.count <= typed { pool.append((v, lens, penalty)) }
        }
        pool.sort { a, b in
            a.1.count != b.1.count ? a.1.count < b.1.count
                : a.2 != b.2 ? a.2 < b.2 : a.0.lexicographicallyPrecedes(b.0)
        }
        var best: (tokens: [Token], words: [Entry], score: Float, penalty: Float)?
        for (v, _, penalty) in pool.prefix(24) {
            let toks = segment(v)
            guard let p = bestPath(matchTable(toks), toks.count), p.words.contains(where: { $0.count >= 2 }) else { continue }
            let s = p.score - penalty
            if best == nil || s > best!.score { best = (toks, p.words, s, penalty) }
        }
        guard let best else { return nil }
        if let originalScore, best.score < originalScore + Self.showMargin { return nil }
        return best
    }

    // MARK: - 联想

    /// 联想不够时补上的常用接续字
    private static let commonFollowers = ["的", "了", "吗", "吧", "啊", "呢", "是", "在", "和", "也"]

    /// 上屏后接下来可能要打的字：词库里以刚上屏的词开头的更长的词，取后半部分
    /// （只用整个词去联想，不拆成单字，避免「明天」联想出「天安门」）
    func associations(after word: String, limit: Int = 16) -> [String] {
        let w = word.filter { !$0.isWhitespace && !$0.isPunctuation }
        guard isLoaded, let first = w.first, w.count <= Self.maxSyllables else { return [] }
        var scored: [(String, Float)] = []
        for idx in byChar[first] {
            let e = entries[Int(idx)]
            guard e.word.count > w.count, e.score > -.infinity, e.word.hasPrefix(w) else { continue }
            scored.append((String(e.word.dropFirst(w.count)), score(e)))
        }
        scored.sort { $0.1 > $1.1 }
        var out: [String] = []
        var seen = Set<String>()
        for (s, _) in scored where !seen.contains(s) {
            seen.insert(s)
            out.append(s)
            if out.count >= limit { return out }
        }
        if out.count < 6 {
            for f in Self.commonFollowers where !seen.contains(f) && !w.hasSuffix(f) {
                out.append(f)
                if out.count >= limit { break }
            }
        }
        return out
    }

    // MARK: - iPhone 的词

    /// 换上 iPhone 通讯录里的中文名（每次整批替换；词库没载入完就先存着）
    func setSystemWords(_ words: [(word: String, syllables: [String])]) {
        guard isLoaded else { pendingSystem = words; return }
        for idx in systemAdded where Int(idx) < entries.count { entries[Int(idx)].score = -.infinity }
        var added: [Int32] = []
        var set = Set<String>()
        for (word, syls) in words {
            guard syls.count == word.count, (2...Self.maxSyllables).contains(syls.count) else { continue }
            var key: UInt64 = 0
            var ok = true
            for (i, s) in syls.enumerated() {
                guard let id = sylID[s] else { ok = false; break }
                key |= UInt64(id) << (Self.bitsPerSyl * UInt64(i))
            }
            guard ok else { continue }
            set.insert(learnKey(word, key))
            if let existing = byFirst[Int(key & 0x1FF)].first(where: { entries[Int($0)].key == key && entries[Int($0)].word == word }) {
                // 词库里已经有（或上一批加过）：上一批加的恢复分数，词库本来的不动
                if entries[Int(existing)].score == -.infinity || systemAdded.contains(existing) {
                    entries[Int(existing)].score = Self.systemScore
                    added.append(existing)
                }
            } else {
                addEntry(Entry(word: word, key: key, count: UInt8(syls.count), score: Self.systemScore))
                added.append(Int32(entries.count - 1))
            }
        }
        systemAdded = added
        systemSet = set
    }

    // MARK: - 学习

    /// 记住用户选的词：常用的排到前面；整句（≤6 个音节）会学成新词
    func learn(_ c: Candidate) {
        guard options.learn, c.key != 0 else { return }
        let k = learnKey(c.word, c.key)
        let existing = byFirst[Int(c.key & 0x1FF)].first {
            entries[Int($0)].key == c.key && entries[Int($0)].word == c.word
        }
        // 清除后作废的学成词，再选到时恢复
        if let existing, entries[Int(existing)].score == -.infinity {
            entries[Int(existing)].score = -12
            learnedPhrases.append(existing)
        }
        let isNew = learned[k] == nil && existing == nil
        if learned[k] == nil, let w = Self.parseLearned(k) { learnedList.append(w) }
        learned[k, default: 0] += 1
        learnedAt[k] = Date().timeIntervalSince1970
        learnedSylKeys.insert(c.key)
        if isNew, c.count >= 2, c.word.count == c.count {
            addEntry(Entry(word: c.word, key: c.key, count: UInt8(c.count), score: -12))
            learnedPhrases.append(Int32(entries.count - 1))
        }
        if learned.count > 3000 {
            // 只保留最常用的
            learned = Dictionary(uniqueKeysWithValues: learned.sorted { $0.value > $1.value }.prefix(2000).map { ($0.key, $0.value) })
            learnedAt = learnedAt.filter { learned[$0.key] != nil }
            rebuildLearnedKeys()
        }
        AppGroup.defaults.set(learned, forKey: Self.learnedKey)
        AppGroup.defaults.set(learnedAt, forKey: Self.learnedAtKey)
    }

    /// 选过的词排第一（用户：「我已经选择过的，下次再打这个词的时候，自动排在第一个」）：
    ///   - 打的拼音和这个词完全对得上（全拼、简拼都算，靠模糊音对上的不算）
    ///   - 打完一个完整音节、词还没打完时，以它开头、选过的更长的词也提到前面（shui → 税务），最多 3 个
    /// 多个都选过时，最近一次选的在最前，同样新的按选的次数
    private func remembered(_ tokens: [Token], from start: [(Int32, Float)]) -> [Candidate] {
        let n = tokens.count
        guard options.learn, !learnedList.isEmpty, n > 0 else { return [] }
        // 只打了一个声母（s、w）还没定：不提前，免得每按一个字母第一个候选都在变
        guard n >= 2 || tokens[0].isFull else { return [] }
        var found: [(c: Candidate, at: Double, times: Int)] = []
        var seen = Set<String>()
        for (idx, _) in start {
            let e = entries[Int(idx)]
            guard Int(e.count) == n, learnedSylKeys.contains(e.key) else { continue }
            let tag = learnKey(e.word, e.key)
            guard let times = learned[tag], matchPenalty(e, tokens, at: 0) == 0, seen.insert(tag).inserted else { continue }
            found.append((Candidate(word: e.word, consumed: n, key: e.key, count: n), learnedAt[tag] ?? 0, times))
        }
        let letters = tokens.reduce(0) { $0 + $1.text.count }
        if tokens[0].isFull, letters >= 2, n < Self.maxSyllables {
            var longer: [(c: Candidate, at: Double, times: Int)] = []
            for w in learnedList where w.count > n && w.count <= Self.maxSyllables && !seen.contains(w.tag) {
                var ok = true
                for j in 0..<n where !tokens[j].allowed.contains(syl(w.key, j)) { ok = false; break }
                guard ok, let times = learned[w.tag] else { continue }
                longer.append((Candidate(word: w.word, consumed: n, key: w.key, count: w.count, consumesAll: true),
                               learnedAt[w.tag] ?? 0, times))
            }
            longer.sort { $0.at != $1.at ? $0.at > $1.at : $0.times > $1.times }
            found += longer.prefix(3)
        }
        found.sort { $0.at != $1.at ? $0.at > $1.at : $0.times > $1.times }
        return found.map(\.c)
    }

    private func addEntry(_ e: Entry) {
        entries.append(e)
        if entryWordID.count == entries.count - 1 { entryWordID.append(bigramIDs[e.word] ?? -1) }
        let idx = Int32(entries.count - 1)
        byFirst.append(idx, to: Int(e.key & 0x1FF))
        if let c = e.word.first { byChar.append(idx, to: c) }
    }

    /// 启动时把学过的整句加回词库
    func restoreLearnedPhrases() {
        guard isLoaded else { return }
        for (k, _) in learned {
            let parts = k.split(separator: "\t")
            guard parts.count == 2, let key = UInt64(parts[1]) else { continue }
            let word = String(parts[0])
            let list = byFirst[Int(key & 0x1FF)]
            if list.contains(where: { entries[Int($0)].key == key && entries[Int($0)].word == word }) { continue }
            let count = UInt8(word.count)
            guard count >= 2, count <= UInt8(Self.maxSyllables) else { continue }
            addEntry(Entry(word: word, key: key, count: count, score: -12))
            learnedPhrases.append(Int32(entries.count - 1))
        }
    }

    /// 一次输入里分几段选的字（ming'tian + jian → 明天 + 见）：整段也学成一个词，下次打一样的拼音整段排第一
    func learnPhrase(_ parts: [Candidate]) {
        guard parts.count >= 2, !parts.contains(where: { $0.isCorrection || $0.key == 0 }) else { return }
        let total = parts.reduce(0) { $0 + $1.count }
        guard total <= Self.maxSyllables else { return }
        var key: UInt64 = 0
        var pos: UInt64 = 0
        for p in parts {
            key |= p.key << (Self.bitsPerSyl * pos)
            pos += UInt64(p.count)
        }
        learn(Candidate(word: parts.map(\.word).joined(), consumed: total, key: key, count: total))
    }

    /// App 里清除了记住的词：忘掉选择次数，学成的新词作废
    func forgetLearned() {
        learned = AppGroup.defaults.dictionary(forKey: Self.learnedKey) as? [String: Int] ?? [:]
        learnedAt = AppGroup.defaults.dictionary(forKey: Self.learnedAtKey) as? [String: Double] ?? [:]
        rebuildLearnedKeys()
        for idx in learnedPhrases where Int(idx) < entries.count { entries[Int(idx)].score = -.infinity }
        learnedPhrases = []
    }
}

// MARK: - 九宫格拼音

extension PinyinEngine {
    static let t9Letters: [Character: String] = [
        "2": "abc", "3": "def", "4": "ghi", "5": "jkl", "6": "mno", "7": "pqrs", "8": "tuv", "9": "wxyz",
    ]
    static let t9Digit: [Character: Character] = {
        var m: [Character: Character] = [:]
        for (d, ls) in t9Letters { for l in ls { m[l] = d } }
        return m
    }()

    /// 字母 → 九宫格数字（xian → 9426）
    static func t9Digits(_ letters: String) -> String { String(letters.compactMap { t9Digit[$0] }) }

    private func buildT9() {
        guard t9Full.isEmpty, isLoaded else { return }
        var full: [String: SylSet] = [:]
        var pre: [String: SylSet] = [:]
        for (id, syl) in syllables.enumerated() {
            let d = Self.t9Digits(syl)
            guard d.count == syl.count else { continue }
            if !Self.abbrevOnly.contains(syl) { full[d, default: SylSet()].insert(UInt16(id)) }
            var p = ""
            for c in d { p.append(c); pre[p, default: SylSet()].insert(UInt16(id)) }
        }
        var pop = [Float](repeating: -.infinity, count: syllables.count)
        for list in byFirst {
            for idx in list {
                let e = entries[Int(idx)]
                if e.count == 1 { let id = Int(e.key & 0x1FF); pop[id] = max(pop[id], e.score) }
            }
        }
        t9Full = full
        t9Prefix = pre
        sylPopularity = pop
        func list(_ set: SylSet) -> [UInt16] { (0..<syllables.count).map(UInt16.init).filter { set.contains($0) } }
        t9FullList = full.mapValues(list)
        t9PrefixList = pre.mapValues(list)
        sylDigits = syllables.map { Array(Self.t9Digits($0).utf8) }
        var singles: [UInt8: [(Int32, Float)]] = [:]
        for list in byFirst {
            for idx in list where entries[Int(idx)].count == 1 {
                if let d = sylDigits[Int(entries[Int(idx)].key & 0x1FF)].first { singles[d, default: []].append((idx, entries[Int(idx)].score)) }
            }
        }
        t9Singles = singles.mapValues { Array($0.sorted { $0.1 > $1.1 }.prefix(30).map(\.0)) }
    }

    /// 输入里的一段：选好的拼音（字母）或还没选的数字
    private enum T9Part { case letters(String), digits(String) }

    private func t9Parts(_ input: String) -> [T9Part] {
        input.split(separator: "'", omittingEmptySubsequences: true).flatMap { chunk -> [T9Part] in
            // 一段里可能是「字母 + 数字」（选了拼音后紧接着的数字）
            var out: [T9Part] = []
            var cur = ""
            var curIsDigit = false
            for c in chunk {
                let d = c.isNumber
                if !cur.isEmpty && d != curIsDigit { out.append(curIsDigit ? .digits(cur) : .letters(cur)); cur = "" }
                cur.append(c)
                curIsDigit = d
            }
            if !cur.isEmpty { out.append(curIsDigit ? .digits(cur) : .letters(cur)) }
            return out
        }
    }

    /// 一串数字的几种切法（每段是一个音节的按键，或没打完 / 简拼的开头），代价低的在前
    private func t9Splits(_ d: [Character], keep: Int = 6) -> [(tokens: [Token], penalty: Float)] {
        let m = d.count
        // 从后往前：每个位置保留代价最低的几种
        var best = [[(cost: Float, penalty: Float, tokens: [Token])]](repeating: [], count: m + 1)
        best[m] = [(0, 0, [])]
        for i in stride(from: m - 1, through: 0, by: -1) {
            var opts: [(cost: Float, penalty: Float, tokens: [Token])] = []
            var sub = ""
            for len in 1...min(6, m - i) {
                sub.append(d[i + len - 1])
                let isEnd = i + len == m
                let tok: Token
                let cost: Float
                let pen: Float
                if let f = t9Full[sub] {
                    tok = Token(text: sub, isFull: true, allowed: f, fuzzy: SylSet())
                    cost = 1; pen = 0
                } else if let p = t9Prefix[sub], isEnd || len <= 2 {
                    // 末尾没打完的音节不扣分；中间的简拼（首字母）扣分
                    tok = Token(text: sub, isFull: false, allowed: p, fuzzy: SylSet())
                    cost = isEnd ? 1.2 : 2.2
                    pen = isEnd ? 0 : 3
                } else { continue }
                for r in best[i + len] {
                    opts.append((cost + r.cost, pen + r.penalty, [tok] + r.tokens))
                }
            }
            opts.sort { $0.cost < $1.cost }
            best[i] = Array(opts.prefix(keep))
        }
        return best[0].map { ($0.tokens, $0.penalty) }
    }

    /// 整个输入的几种切法（选好的拼音固定不变）
    private func t9Segmentations(_ input: String) -> [(tokens: [Token], penalty: Float)] {
        var combos: [(tokens: [Token], penalty: Float)] = [([], 0)]
        for part in t9Parts(input) {
            switch part {
            case .letters(let l):
                let t = makeToken(l)
                combos = combos.map { ($0.tokens + [Token(text: t.text, isFull: t.isFull, allowed: t.allowed, fuzzy: SylSet())], $0.penalty) }
            case .digits(let d):
                let splits = t9Splits(Array(d))
                guard !splits.isEmpty else { return [] }
                var next: [(tokens: [Token], penalty: Float)] = []
                for c in combos { for s in splits { next.append((c.tokens + s.tokens, c.penalty + s.penalty)) } }
                next.sort { $0.tokens.count + Int($0.penalty) < $1.tokens.count + Int($1.penalty) }
                combos = Array(next.prefix(8))
            }
        }
        return combos
    }

    /// 输入拆成一格一格：每个数字一格，选好的拼音一格；记下每格在输入里结束的位置和后面是不是分隔
    private struct T9Unit { var digit: UInt8 = 0; var fixed: [UInt16]? = nil; var end: String.Index; var breakAfter = false }

    private func t9Units(_ input: String) -> [T9Unit] {
        var units: [T9Unit] = []
        var i = input.startIndex
        while i < input.endIndex {
            let c = input[i]
            if c == "'" {
                if !units.isEmpty { units[units.count - 1].breakAfter = true }
                i = input.index(after: i)
            } else if c.isNumber {
                i = input.index(after: i)
                units.append(T9Unit(digit: c.asciiValue ?? 0, end: i))
            } else {
                var j = i
                while j < input.endIndex, input[j].isLetter { j = input.index(after: j) }
                let t = makeToken(String(input[i..<j]))
                let ids = (0..<syllables.count).map(UInt16.init).filter { t.allowed.contains($0) }
                units.append(T9Unit(fixed: ids, end: j, breakAfter: true))
                i = j
            }
        }
        return units
    }

    /// 词条从第 i 格开始能不能对上；能的话返回结束的格和扣分。
    /// 最后一个音节可以没打完（只到输入末尾，扣一点分）；单字还可以只按了声母那一个键（扣得多，保证总有候选）
    private func t9Match(_ e: Entry, _ units: [T9Unit], at i: Int) -> (end: Int, penalty: Float)? {
        t9MatchFull(e, units, at: i)
    }

    private func t9MatchFull(_ e: Entry, _ units: [T9Unit], at i: Int) -> (end: Int, penalty: Float)? {
        var u = i
        let c = Int(e.count)
        for j in 0..<c {
            guard u < units.count else { return nil }
            let sid = syl(e.key, j)
            if let fixed = units[u].fixed {
                guard fixed.contains(sid) else { return nil }
                u += 1
                continue
            }
            let sd = sylDigits[Int(sid)]
            var k = 0
            while k < sd.count, u + k < units.count, units[u + k].fixed == nil, units[u + k].digit == sd[k] {
                if units[u + k].breakAfter && k < sd.count - 1 { k += 1; break }
                k += 1
            }
            if k == sd.count, k > 0, !(0..<(k - 1)).contains(where: { units[u + $0].breakAfter }) {
                u += k
            } else if j == c - 1, k > 0, u + k == units.count,
                      !(0..<k).contains(where: { units[u + $0].breakAfter && $0 < k - 1 }) {
                return (units.count, 1.5)      // 最后一个音节没打完
            } else {
                return nil
            }
        }
        return (u, 0)
    }

    /// 九宫格的候选：在数字上直接找能对上的词（不先猜切分），整句 + 从开头起的词
    func suggestT9(_ input: String, limit: Int = 80, after previous: String? = nil) -> Suggestion {
        buildT9()
        let units = isLoaded ? t9Units(input) : []
        let n = units.count
        guard n > 0 else { return Suggestion(tokens: [], candidates: [], display: input) }
        // 每格开始能对上的词
        var at = [[(Int32, Float)]](repeating: [], count: n)
        var ends = [[Int]](repeating: [], count: n)
        for i in 0..<n {
            var firstSyls: [UInt16] = []
            if let f = units[i].fixed {
                firstSyls = f
            } else {
                var key = ""
                var k = i
                while k < n, units[k].fixed == nil, key.count < 6 {
                    key.append(Character(UnicodeScalar(units[k].digit)))
                    firstSyls += t9FullList[key] ?? []
                    if units[k].breakAfter { break }
                    k += 1
                }
                if k >= n - 1 || (k < n && units[k].breakAfter) {
                    // 到末尾了：第一个音节也可以没打完
                    firstSyls += (t9PrefixList[key] ?? []).filter { !firstSyls.contains($0) }
                }
            }
            // 只按了声母那一个键的单字（扣分多，保证数字串中间对不上时也有候选）
            if units[i].fixed == nil, i + 1 < n {
                for idx in t9Singles[units[i].digit] ?? [] {
                    at[i].append((idx, score(entries[Int(idx)]) - 6))
                    ends[i].append(i + 1)
                }
            }
            for sid in Set(firstSyls) {
                for idx in byFirst[Int(sid)] {
                    let e = entries[Int(idx)]
                    guard e.score > -.infinity, let m = t9Match(e, units, at: i) else { continue }
                    at[i].append((idx, score(e) - m.penalty))
                    ends[i].append(m.end)
                }
            }
        }
        let path = bestPath(at, n, before: contextID(previous), ends: ends)
        var result: [Candidate] = []
        var seen = Set<String>()
        func rest(after u: Int) -> String {
            guard u > 0 else { return input }
            var r = String(input[units[u - 1].end...])
            while r.hasPrefix("'") { r.removeFirst() }
            return r
        }
        if let path, path.words.count >= 2 {
            let c = path.words.reduce(0) { $0 + Int($1.count) }
            result.append(Candidate(word: path.words.map(\.word).joined(), consumed: c,
                                    key: sentenceKey(path.words, syllables: c), count: c, consumesAll: true))
            seen.insert(result[0].word + "#")
        }
        // 从开头起的词：用掉的格多的在前，同样多的按分数
        let starts = zip(at[0], ends[0]).map { (idx: $0.0, score: $0.1, end: $1) }
            .sorted { $0.end != $1.end ? $0.end > $1.end : $0.score > $1.score }
        let top = starts.map(\.score).max() ?? 0
        var perEnd: [Int: Int] = [:]
        for s in starts {
            let e = entries[Int(s.idx)]
            if e.count >= 2 && s.score < top - 12 { continue }   // 一串数字能拼出很多冷门词，只留说得过去的
            let r = rest(after: s.end)
            let tag = e.word + "#" + r
            guard !seen.contains(tag), perEnd[s.end, default: 0] < (e.count == 1 ? 60 : 16) else { continue }
            perEnd[s.end, default: 0] += 1
            seen.insert(tag)
            var c = Candidate(word: e.word, consumed: Int(e.count), key: e.key, count: Int(e.count), consumesAll: r.isEmpty)
            c.rest = r
            result.append(c)
            if result.count >= limit { break }
        }
        // 选过的词排最前：数字正好拼出这个词（用掉全部数字、不靠模糊音），最近选的在最前。只按了一个键时不提前
        if options.learn, n >= 2, !learnedList.isEmpty {
            var mine: [(c: Candidate, at: Double, times: Int)] = []
            var tags = Set<String>()
            for (k, (idx, _)) in at[0].enumerated() where ends[0][k] == n {
                let e = entries[Int(idx)]
                guard learnedSylKeys.contains(e.key) else { continue }
                let tag = learnKey(e.word, e.key)
                guard let times = learned[tag], t9Match(e, units, at: 0)?.penalty == 0,
                      tags.insert(tag).inserted else { continue }
                var c = Candidate(word: e.word, consumed: Int(e.count), key: e.key, count: Int(e.count), consumesAll: true)
                c.rest = ""
                mine.append((c, learnedAt[tag] ?? 0, times))
            }
            if !mine.isEmpty {
                mine.sort { $0.at != $1.at ? $0.at > $1.at : $0.times > $1.times }
                let words = Set(mine.map(\.c.word))
                result.removeAll { words.contains($0.word) && $0.consumesAll }
                result.insert(contentsOf: mine.map(\.c), at: 0)
            }
        }
        let shown = path.map { p in
            p.words.flatMap { e in (0..<Int(e.count)).map { syllables[Int(syl(e.key, $0))] } }.joined(separator: "'")
        } ?? input
        return Suggestion(tokens: [], candidates: result, display: shown)
    }

    /// 左边的选拼音栏：第一段还没选的数字能拼成的音节（长的、常用的在前），再加这个键上的字母
    func t9Syllables(_ input: String) -> [String] {
        buildT9()
        guard let first = t9Parts(input).first(where: { if case .digits = $0 { return true }; return false }),
              case .digits(let d) = first else { return [] }
        var out: [(String, Int, Float)] = []
        for (id, syl) in syllables.enumerated() where !Self.abbrevOnly.contains(syl) {
            let sd = Self.t9Digits(syl)
            guard sd.count == syl.count, d.hasPrefix(sd) else { continue }
            out.append((syl, sd.count, id < sylPopularity.count ? sylPopularity[id] : -.infinity))
        }
        out.sort { $0.1 != $1.1 ? $0.1 > $1.1 : $0.2 > $1.2 }
        let letters = (Self.t9Letters[d.first!] ?? "").map(String.init).filter { l in !out.contains { $0.0 == l } }
        return out.map(\.0) + letters
    }

    /// 在选拼音栏点了一个音节：把第一段数字的开头换成这个拼音
    func t9Pick(_ input: String, syllable: String) -> String {
        let digits = Self.t9Digits(syllable)
        let need = digits.count
        // 只能选按键对得上的拼音
        guard let run = input.split(separator: "'").lazy.compactMap({ part -> Substring? in
            let d = part.drop { !$0.isNumber }
            return d.isEmpty ? nil : d
        }).first, run.hasPrefix(digits) else { return input }
        var out = ""
        var replaced = false
        var skip = 0
        for c in input {
            if !replaced && c.isNumber {
                out += syllable + "'"
                replaced = true
                skip = need - 1
                continue
            }
            if skip > 0 && c.isNumber { skip -= 1; continue }
            out.append(c)
        }
        return out
    }

    /// 删除键：最后是选好的拼音时，退回成数字（xi' → 94）
    func t9Unpick(_ input: String) -> String? {
        guard input.hasSuffix("'") else { return nil }
        var body = String(input.dropLast())
        var letters = ""
        while let c = body.last, c.isLetter { letters.insert(c, at: letters.startIndex); body.removeLast() }
        return body + Self.t9Digits(letters)
    }
}

// MARK: - 大表的缓存文件（内存映射）

/// 键盘扩展的内存只有几十 MB，几十万词条在内存里建一份要约 20 MB，加上界面、翻译、表情很容易超限，
/// 系统就把键盘关掉、换回 iPhone 自带键盘。所以第一次建好后存成缓存文件，以后直接内存映射：
/// 映射的文件只读的部分不算进键盘的内存；改分数时系统只复制改到的那一页；后加的词放在 extra 里。
/// 缓存跟着词库大小、App 版本变，换了词库或升级会自己重建。
extension PinyinEngine {
    static var defaultIndexURL: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?.appendingPathComponent("pinyin-index.bin")
    }

    fileprivate func indexStamp(dictSize: Int) -> UInt64 {
        let bigram = bigramURL ?? Self.resourceURL("pinyin_bigram", "txt")
        let bigramSize = bigram.flatMap { (try? FileManager.default.attributesOfItem(atPath: $0.path))?[.size] as? Int } ?? 0
        let info = Bundle.main.infoDictionary
        let text = "\(MappedIndex.version)|\(dictSize)|\(bigramSize)|\(spokenWeight)|\(MemoryLayout<Entry>.stride)|"
            + "\(info?["CFBundleShortVersionString"] ?? "")|\(info?["CFBundleVersion"] ?? "")"
        var h: UInt64 = 0xcbf29ce484222325   // FNV-1a
        for b in text.utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
        return h
    }

    /// 换成映射的那份大表；返回音节表
    fileprivate func adopt(_ m: MappedIndex) -> [String] {
        mappedIndex = m
        entries = MappedArray(base: m.pointer(0, as: Entry.self), count: m.count(0))
        byFirst = IndexLists(offsets: m.pointer(1, as: UInt32.self), data: m.pointer(2, as: Int32.self), count: m.count(1) - 1)
        byChar = CharLists(keys: m.pointer(3, as: UInt32.self), offsets: m.pointer(4, as: UInt32.self),
                           data: m.pointer(5, as: Int32.self), count: m.count(3))
        entryWordID = MappedArray(base: m.pointer(6, as: Int32.self), count: m.count(6))
        bigramKeys = MappedArray(base: m.pointer(7, as: UInt64.self), count: m.count(7))
        bigramValues = MappedArray(base: m.pointer(8, as: Float16.self), count: m.count(8))
        bigramIDs = WordIDs(offsets: m.pointer(9, as: UInt32.self), blob: m.pointer(10, as: UInt8.self),
                            ids: m.pointer(11, as: Int32.self), count: m.count(11))
        let syl = UnsafeBufferPointer(start: m.pointer(12, as: UInt8.self), count: m.count(12))
        return String(decoding: syl, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    }

    /// 把刚在内存里建好的大表写成缓存文件（逐段直接写，不另外拼一整份）
    fileprivate func writeIndex(to url: URL, stamp: UInt64, syllables: [String]) -> Bool {
        let w = MappedIndex.Writer()
        w.add(entries.extra)
        var firstOffsets: [UInt32] = [0]
        for l in byFirst.lists { firstOffsets.append(firstOffsets.last! + UInt32(l.count)) }
        w.add(firstOffsets)
        w.add(byFirst.lists)
        // 联想用的首字表：按字的编码排好序（多个码位组成的字不进缓存，词库里没有这种首字）
        let chars = byChar.extra.compactMap { (c, l) -> (UInt32, [Int32])? in
            c.unicodeScalars.count == 1 ? (c.unicodeScalars.first!.value, l) : nil
        }.sorted { $0.0 < $1.0 }
        w.add(chars.map(\.0))
        var charOffsets: [UInt32] = [0]
        for (_, l) in chars { charOffsets.append(charOffsets.last! + UInt32(l.count)) }
        w.add(charOffsets)
        w.add(chars.map(\.1))
        w.add(entryWordID.extra)
        w.add(bigramKeys.extra)
        w.add(bigramValues.extra)
        let words = bigramIDs.dict.map { (Array($0.key.utf8), $0.value) }.sorted { $0.0.lexicographicallyPrecedes($1.0) }
        var wordOffsets: [UInt32] = [0]
        for (b, _) in words { wordOffsets.append(wordOffsets.last! + UInt32(b.count)) }
        w.add(wordOffsets)
        w.add(words.map(\.0))
        w.add(words.map(\.1))
        w.add(Array(syllables.joined(separator: "\n").utf8))
        return w.write(to: url, stamp: stamp)
    }

    fileprivate static func resourceURL(_ name: String, _ ext: String) -> URL? { resource(name, ext) }
}

/// 缓存文件：256 字节文件头（标记、版本、stamp、各段的位置和个数），后面是 13 段定长数据，每段 16 字节对齐
final class MappedIndex {
    static let version: UInt32 = 1
    private static let magic: UInt32 = 0x3158_5950   // "PYX1"
    private static let sections = 13
    private static let headerSize = 256

    private let base: UnsafeMutableRawPointer
    private let size: Int
    private var table: [(offset: Int, count: Int)] = []

    init?(url: URL, stamp: UInt64) {
        let fd = open(url.path, O_RDONLY)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_size > Self.headerSize else { return nil }
        size = Int(st.st_size)
        // MAP_PRIVATE：改分数时只复制改到的页，不写回文件
        guard let p = mmap(nil, size, PROT_READ | PROT_WRITE, MAP_PRIVATE, fd, 0), p != MAP_FAILED else { return nil }
        base = p
        let h = UnsafeRawPointer(p)
        guard h.load(as: UInt32.self) == Self.magic, h.load(fromByteOffset: 4, as: UInt32.self) == Self.version,
              h.load(fromByteOffset: 8, as: UInt64.self) == stamp,
              Int(h.load(fromByteOffset: 16, as: UInt32.self)) == Self.sections else { munmap(p, size); return nil }
        for i in 0..<Self.sections {
            let off = Int(h.load(fromByteOffset: 32 + i * 16, as: UInt64.self))
            let count = Int(h.load(fromByteOffset: 40 + i * 16, as: UInt64.self))
            table.append((off, count))
        }
        // 每段都在文件里面（各段的元素大小）
        let sizes = [MemoryLayout<UInt64>.stride * 2, 4, 4, 4, 4, 4, 4, 8, 2, 4, 1, 4, 1]
        for (i, t) in table.enumerated() where t.offset < Self.headerSize || t.offset % 16 != 0 || t.offset + t.count * sizes[i] > size {
            munmap(p, size); return nil
        }
    }

    deinit { munmap(base, size) }

    func count(_ i: Int) -> Int { table[i].count }
    func pointer<T>(_ i: Int, as: T.Type) -> UnsafeMutablePointer<T> {
        (base + table[i].offset).bindMemory(to: T.self, capacity: max(table[i].count, 1))
    }

    /// 逐段写：先写到临时文件，写完再换上
    final class Writer {
        private var parts: [(count: Int, write: (Int32) -> Bool)] = []
        private var sizes: [Int] = []

        func add<T>(_ a: [T]) {
            sizes.append(a.count * MemoryLayout<T>.stride)
            parts.append((a.count, { fd in a.withUnsafeBytes { Writer.writeAll(fd, $0) } }))
        }
        /// 一串数组首尾相接写成一段
        func add<T>(_ lists: [[T]]) {
            let n = lists.reduce(0) { $0 + $1.count }
            sizes.append(n * MemoryLayout<T>.stride)
            parts.append((n, { fd in lists.allSatisfy { l in l.withUnsafeBytes { Writer.writeAll(fd, $0) } } }))
        }

        private static func writeAll(_ fd: Int32, _ buf: UnsafeRawBufferPointer) -> Bool {
            var p = buf.baseAddress, left = buf.count
            while left > 0 {
                let n = Darwin.write(fd, p!, left)
                if n <= 0 { return false }
                p! += n; left -= n
            }
            return true
        }

        func write(to url: URL, stamp: UInt64) -> Bool {
            let tmp = url.appendingPathExtension("tmp")
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let fd = open(tmp.path, O_WRONLY | O_CREAT | O_TRUNC, 0o644)
            guard fd >= 0 else { return false }
            var ok = true
            var header = [UInt8](repeating: 0, count: MappedIndex.headerSize)
            var offsets: [Int] = []
            var at = MappedIndex.headerSize
            for s in sizes { offsets.append(at); at += (s + 15) / 16 * 16 }
            header.withUnsafeMutableBytes { h in
                h.storeBytes(of: MappedIndex.magic, as: UInt32.self)
                h.storeBytes(of: MappedIndex.version, toByteOffset: 4, as: UInt32.self)
                h.storeBytes(of: stamp, toByteOffset: 8, as: UInt64.self)
                h.storeBytes(of: UInt32(parts.count), toByteOffset: 16, as: UInt32.self)
                for (i, part) in parts.enumerated() {
                    h.storeBytes(of: UInt64(offsets[i]), toByteOffset: 32 + i * 16, as: UInt64.self)
                    h.storeBytes(of: UInt64(part.count), toByteOffset: 40 + i * 16, as: UInt64.self)
                }
            }
            ok = header.withUnsafeBytes { Writer.writeAll(fd, $0) }
            let zeros = [UInt8](repeating: 0, count: 16)
            for (i, part) in parts.enumerated() where ok {
                ok = part.write(fd)
                let pad = (16 - sizes[i] % 16) % 16
                if ok && pad > 0 { ok = zeros.withUnsafeBytes { Writer.writeAll(fd, UnsafeRawBufferPointer(rebasing: $0[0..<pad])) } }
            }
            close(fd)
            guard ok, parts.count == MappedIndex.sections else { try? FileManager.default.removeItem(at: tmp); return false }
            try? FileManager.default.removeItem(at: url)
            return (try? FileManager.default.moveItem(at: tmp, to: url)) != nil
        }
    }
}

/// 定长数组：前面一段指向映射的文件，后加的放在 extra 里（没映射时整份都在 extra）
struct MappedArray<T>: RandomAccessCollection, MutableCollection {
    private var base: UnsafeMutablePointer<T>?
    private var baseCount = 0
    fileprivate private(set) var extra: [T] = []

    init() {}
    init(_ array: [T]) { extra = array }
    init(base: UnsafeMutablePointer<T>, count: Int) { self.base = base; baseCount = count }

    var startIndex: Int { 0 }
    var endIndex: Int { baseCount + extra.count }
    subscript(i: Int) -> T {
        get { i < baseCount ? base![i] : extra[i - baseCount] }
        set { if i < baseCount { base![i] = newValue } else { extra[i - baseCount] = newValue } }
    }
    mutating func append(_ x: T) { extra.append(x) }
}

/// 一组下标：映射的那段 + 后加的
struct IndexList: Sequence {
    let base: UnsafeBufferPointer<Int32>
    let extra: [Int32]
    var underestimatedCount: Int { base.count + extra.count }
    func makeIterator() -> Iterator { Iterator(base: base, extra: extra) }
    struct Iterator: IteratorProtocol {
        let base: UnsafeBufferPointer<Int32>
        let extra: [Int32]
        var i = 0, j = 0
        mutating func next() -> Int32? {
            if i < base.count { defer { i += 1 }; return base[i] }
            if j < extra.count { defer { j += 1 }; return extra[j] }
            return nil
        }
    }
}

/// 首音节 → 词条下标
struct IndexLists: RandomAccessCollection {
    private var offsets: UnsafePointer<UInt32>?
    private var data: UnsafePointer<Int32>?
    private var baseCount = 0
    /// 没映射时是整份；映射时是后加的
    fileprivate private(set) var lists: [[Int32]] = []

    init() {}
    init(_ lists: [[Int32]]) { self.lists = lists }
    init(offsets: UnsafeMutablePointer<UInt32>, data: UnsafeMutablePointer<Int32>, count: Int) {
        self.offsets = UnsafePointer(offsets); self.data = UnsafePointer(data); baseCount = count
        lists = Array(repeating: [], count: count)
    }

    var startIndex: Int { 0 }
    var endIndex: Int { lists.count }
    subscript(i: Int) -> IndexList {
        guard i < baseCount, let offsets, let data else { return IndexList(base: UnsafeBufferPointer(start: nil, count: 0), extra: lists[i]) }
        let a = Int(offsets[i]), b = Int(offsets[i + 1])
        return IndexList(base: UnsafeBufferPointer(start: data + a, count: b - a), extra: lists[i])
    }
    mutating func append(_ idx: Int32, to i: Int) { lists[i].append(idx) }
}

/// 首字 → 词条下标（联想用）
struct CharLists {
    private var keys = UnsafeBufferPointer<UInt32>(start: nil, count: 0)
    private var offsets: UnsafePointer<UInt32>?
    private var data: UnsafePointer<Int32>?
    /// 没映射时是整份；映射时是后加的
    fileprivate private(set) var extra: [Character: [Int32]] = [:]

    init() {}
    init(_ d: [Character: [Int32]]) { extra = d }
    init(keys: UnsafeMutablePointer<UInt32>, offsets: UnsafeMutablePointer<UInt32>, data: UnsafeMutablePointer<Int32>, count: Int) {
        self.keys = UnsafeBufferPointer(start: keys, count: count)
        self.offsets = UnsafePointer(offsets); self.data = UnsafePointer(data)
    }

    subscript(c: Character) -> IndexList {
        var base = UnsafeBufferPointer<Int32>(start: nil, count: 0)
        if let offsets, let data, c.unicodeScalars.count == 1, let v = c.unicodeScalars.first?.value {
            var lo = 0, hi = keys.count
            while lo < hi { let mid = (lo + hi) / 2; if keys[mid] < v { lo = mid + 1 } else { hi = mid } }
            if lo < keys.count, keys[lo] == v {
                let a = Int(offsets[lo]), b = Int(offsets[lo + 1])
                base = UnsafeBufferPointer(start: data + a, count: b - a)
            }
        }
        return IndexList(base: base, extra: extra[c] ?? [])
    }
    mutating func append(_ idx: Int32, to c: Character) { extra[c, default: []].append(idx) }
}

/// 上下文表里的词 → 编号：映射时按 UTF-8 排好序二分查找
struct WordIDs {
    fileprivate private(set) var dict: [String: Int32] = [:]
    private var offsets: UnsafePointer<UInt32>?
    private var blob: UnsafePointer<UInt8>?
    private var ids: UnsafePointer<Int32>?
    private var count = 0

    init() {}
    init(_ d: [String: Int32]) { dict = d }
    init(offsets: UnsafeMutablePointer<UInt32>, blob: UnsafeMutablePointer<UInt8>, ids: UnsafeMutablePointer<Int32>, count: Int) {
        self.offsets = UnsafePointer(offsets); self.blob = UnsafePointer(blob); self.ids = UnsafePointer(ids); self.count = count
    }

    subscript(w: String) -> Int32? {
        if let v = dict[w] { return v }
        guard let offsets, let blob, let ids, count > 0 else { return nil }
        var key = w
        return key.withUTF8 { k -> Int32? in
            var lo = 0, hi = count
            while lo < hi {
                let mid = (lo + hi) / 2
                let a = Int(offsets[mid]), b = Int(offsets[mid + 1])
                let s = UnsafeBufferPointer(start: blob + a, count: b - a)
                if s.lexicographicallyPrecedes(k) { lo = mid + 1 } else { hi = mid }
            }
            guard lo < count else { return nil }
            let a = Int(offsets[lo]), b = Int(offsets[lo + 1])
            return UnsafeBufferPointer(start: blob + a, count: b - a).elementsEqual(k) ? ids[lo] : nil
        }
    }
}
