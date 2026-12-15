import Foundation

/// 记住用户常打的词，下次打一样的读音 / 开头时排到前面，打完一个词按习惯联想下一个。
/// 中文选过的词由 PinyinEngine 自己记（learnedWords），这里管：
///   - 日文：读音 → 选过的写法（今日、田中、ありがとうございます……）
///   - 英文：打过的单词（补全时排前面，打过的词不再被自动纠错）
///   - 三种输入共用：上一个词 → 接着打的词（联想）
/// 只存在这台手机的 App Group 里，不上传。App 的「打字设置」可以关掉或清除。
@MainActor
final class WordMemory {
    static let shared = WordMemory()

    /// 「记住常用词」开关（KeyboardModel.refresh 时从设置同步）
    var isOn = true

    private var ja: [String: [String: Int]] = [:]      // 读音 → 写法 → 次数
    private var jaByFirst: [Character: Set<String>] = [:]   // 读音首字 → 读音（查词格用）
    private var en: [String: Int] = [:]                // 单词（专有名词保留大写）→ 次数
    private var otherWords: [String: [String: Int]] = [:]   // 俄 韩 越 泰 西 法 德：语言代码 → 单词 → 次数（WordLanguages.swift）
    private var next: [String: [String: Int]] = [:]    // 上一个词 → 下一个词 → 次数
    private var nextPairs = 0
    private var stamp: Double = 0
    private var saveWork: DispatchWorkItem?

    private static let jaKey = "memJapanese"
    private static let enKey = "memEnglish"
    private static let wordsKey = "memWords"
    private static let nextKey = "memNext"
    private static let resetKey = "memResetAt"

    private init() { load() }

    private func load() {
        let d = AppGroup.defaults
        ja = d.dictionary(forKey: Self.jaKey) as? [String: [String: Int]] ?? [:]
        en = d.dictionary(forKey: Self.enKey) as? [String: Int] ?? [:]
        otherWords = d.dictionary(forKey: Self.wordsKey) as? [String: [String: Int]] ?? [:]
        next = d.dictionary(forKey: Self.nextKey) as? [String: [String: Int]] ?? [:]
        stamp = d.double(forKey: Self.resetKey)
        nextPairs = next.values.reduce(0) { $0 + $1.count }
        rebuildJaIndex()
    }

    private func rebuildJaIndex() {
        jaByFirst = [:]
        for r in ja.keys { if let c = r.first { jaByFirst[c, default: []].insert(r) } }
    }

    /// App 里点了「清除」：键盘下次出现时重新读（返回 true 表示清过）
    func reloadIfCleared() -> Bool {
        guard AppGroup.defaults.double(forKey: Self.resetKey) != stamp else { return false }
        saveWork?.cancel()
        load()
        return true
    }

    /// App 的「清除记住的词」：连中文选过的词一起清掉
    static func clearAll() {
        let d = AppGroup.defaults
        for k in [jaKey, enKey, wordsKey, nextKey, PinyinEngine.learnedKey, PinyinEngine.learnedAtKey] { d.removeObject(forKey: k) }
        d.set(Date().timeIntervalSince1970, forKey: resetKey)
    }

    /// 记了多少个词（设置页显示）
    static var savedCount: Int {
        let d = AppGroup.defaults
        let j = (d.dictionary(forKey: jaKey) as? [String: [String: Int]])?.values.reduce(0) { $0 + $1.count } ?? 0
        let e = d.dictionary(forKey: enKey)?.count ?? 0
        let p = d.dictionary(forKey: PinyinEngine.learnedKey)?.count ?? 0
        let w = (d.dictionary(forKey: wordsKey) as? [String: [String: Int]])?.values.reduce(0) { $0 + $1.count } ?? 0
        return j + e + p + w
    }

    // MARK: - 保存（打字时不每个词都写盘：停下 1.5 秒后写一次）

    private func scheduleSave() {
        saveWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.save() }
        saveWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: w)
    }

    /// 键盘收起时立刻写
    func flush() {
        guard let w = saveWork, !w.isCancelled else { return }
        w.cancel()
        save()
    }

    private func save() {
        saveWork = nil
        let d = AppGroup.defaults
        // 保存前确认 App 没有在这期间清除过（否则会把清掉的又写回去）
        guard d.double(forKey: Self.resetKey) == stamp else { load(); return }
        d.set(ja, forKey: Self.jaKey)
        d.set(en, forKey: Self.enKey)
        d.set(otherWords, forKey: Self.wordsKey)
        d.set(next, forKey: Self.nextKey)
    }

    // MARK: - 日文

    func learnJapanese(reading: String, word: String) {
        guard isOn, !reading.isEmpty, !word.isEmpty, reading.count <= 32 else { return }
        ja[reading, default: [:]][word, default: 0] += 1
        if let c = reading.first { jaByFirst[c, default: []].insert(reading) }
        let total = ja.values.reduce(0) { $0 + $1.count }
        if total > 3000 {
            var all: [(String, String, Int)] = []
            for (r, m) in ja { for (w, n) in m { all.append((r, w, n)) } }
            ja = [:]
            for (r, w, n) in all.sorted(by: { $0.2 > $1.2 }).prefix(2000) { ja[r, default: [:]][w] = n }
            rebuildJaIndex()
        }
        scheduleSave()
    }

    /// 读音完全一样时选过的写法，常用的在前
    func japanese(exactly reading: String) -> [String] {
        guard isOn, let m = ja[reading] else { return [] }
        return m.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.map(\.key)
    }

    /// 以这个读音开头、更长的读音选过的写法（あり → ありがとうございます）
    func japanese(startingWith reading: String, limit: Int = 3) -> [(reading: String, word: String)] {
        guard isOn, reading.count >= 2, let first = reading.first, let readings = jaByFirst[first] else { return [] }
        var found: [(String, String, Int)] = []
        for r in readings where r.count > reading.count && r.hasPrefix(reading) {
            for (w, n) in ja[r] ?? [:] { found.append((r, w, n)) }
        }
        found.sort { $0.2 != $1.2 ? $0.2 > $1.2 : $0.0.count < $1.0.count }
        var out: [(reading: String, word: String)] = []
        for (r, w, _) in found where !out.contains(where: { $0.word == w }) {
            out.append((r, w))
            if out.count >= limit { break }
        }
        return out
    }

    /// 词格用（JapaneseEngine 在这里查选过的词）：拷一份当前的记忆，不碰主线程上的状态
    func japaneseLookup() -> JapaneseEngine.LearnedLookup? {
        guard isOn, !ja.isEmpty else { return nil }
        let ja = self.ja, byFirst = jaByFirst
        return { chars, i in
            guard i < chars.count, let readings = byFirst[chars[i]] else { return [] }
            var out: [(length: Int, word: String, count: Int)] = []
            for r in readings {
                let rc = Array(r)
                guard rc.count <= chars.count - i, Array(chars[i..<(i + rc.count)]) == rc else { continue }
                for (w, n) in ja[r] ?? [:] { out.append((rc.count, w, n)) }
            }
            return out
        }
    }

    // MARK: - 英文

    /// 记住打完的单词。句首的大写不算（Thanks 记成 thanks），句中的大写当专有名词保留（Tokyo）
    func learnEnglish(_ word: String, atSentenceStart: Bool) {
        guard isOn, !word.isEmpty, word.count <= 30 else { return }
        let form = Self.englishForm(word, atSentenceStart: atSentenceStart)
        en[form, default: 0] += 1
        if en.count > 3000 {
            en = Dictionary(uniqueKeysWithValues: en.sorted { $0.value > $1.value }.prefix(2000).map { ($0.key, $0.value) })
        }
        scheduleSave()
    }

    static func englishForm(_ word: String, atSentenceStart: Bool) -> String {
        let rest = word.dropFirst()
        if rest.contains(where: \.isUppercase) || word == "I" || word.hasPrefix("I'") { return word }   // iPhone、I'm
        if word.first?.isUppercase == true && !atSentenceStart { return word }                       // Tokyo
        return word.lowercased()
    }

    /// 打过几次（大小写不同的都算）
    func englishCount(_ word: String) -> Int {
        guard isOn else { return 0 }
        return (en[word.lowercased()] ?? 0) + (word.lowercased() == word ? 0 : en[word] ?? 0)
    }

    /// 以这几个字母开头、打过的更长的词，常用的在前
    func englishCompletions(prefix: String, limit: Int = 3) -> [String] {
        guard isOn, !prefix.isEmpty else { return [] }
        let p = prefix.lowercased()
        return en.filter { $0.key.count > p.count && $0.key.lowercased().hasPrefix(p) }
            .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .prefix(limit).map(\.key)
    }

    // MARK: - 俄 韩 越 泰 西 法 德

    /// 记住打完的词（和英文一样：句首的大写不算，句中的大写当专有名词保留）。每种语言最多记 2000 个常用的
    func learnWord(_ word: String, language: String, atSentenceStart: Bool) {
        guard isOn, !word.isEmpty, word.count <= 30 else { return }
        let form = Self.englishForm(word, atSentenceStart: atSentenceStart)
        otherWords[language, default: [:]][form, default: 0] += 1
        if let m = otherWords[language], m.count > 3000 {
            otherWords[language] = Dictionary(uniqueKeysWithValues: m.sorted { $0.value > $1.value }.prefix(2000).map { ($0.key, $0.value) })
        }
        scheduleSave()
    }

    /// 这种语言打过的词和次数（WordSuggester 排序用）
    func words(_ language: String) -> [String: Int] {
        guard isOn else { return [:] }
        return otherWords[language] ?? [:]
    }

    // MARK: - 下一个词

    private static func contextKey(_ w: String) -> String { w.lowercased() }

    func learnNext(after prev: String?, _ word: String) {
        guard isOn, let prev, !prev.isEmpty, !word.isEmpty, prev.count <= 30, word.count <= 30 else { return }
        let k = Self.contextKey(prev)
        if next[k]?[word] == nil { nextPairs += 1 }
        next[k, default: [:]][word, default: 0] += 1
        if nextPairs > 4000 {
            var all: [(String, String, Int)] = []
            for (p, m) in next { for (w, n) in m { all.append((p, w, n)) } }
            next = [:]
            for (p, w, n) in all.sorted(by: { $0.2 > $1.2 }).prefix(3000) { next[p, default: [:]][w] = n }
            nextPairs = min(all.count, 3000)
        }
        scheduleSave()
    }

    /// 打完 prev 后常接着打的词
    func followers(of prev: String?, limit: Int = 8) -> [String] {
        guard isOn, let prev, let m = next[Self.contextKey(prev)] else { return [] }
        return m.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.prefix(limit).map(\.key)
    }
}
