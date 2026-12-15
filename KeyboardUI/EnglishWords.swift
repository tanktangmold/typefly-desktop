import Foundation

/// 英文常用词表（Resources/words_en.txt，tools/make_english_words.swift 生成，再并进 tools/words_extra/en.txt）。
/// iPhone 的系统词典（UITextChecker）补全里没有人名、地名、公司名（California、Michael、Microsoft）和一些新词（selfie），
/// 这份表补上这些词，并让常用的排前面；系统词典照样补全其他词、负责纠错。
final class EnglishWords: @unchecked Sendable {
    static let shared = EnglishWords()
    /// 测试时指定文件
    var fileURL: URL?

    /// 小写 → (名次, 原来的写法)，按小写排好序：查开头、查名次都用二分
    private var keys: [String] = []
    private var ranks: [Int32] = []
    private var forms: [String] = []
    private var loaded = false
    private let lock = NSLock()

    /// 打英文时先在后台读好（3 万词）
    func preload() { DispatchQueue.global(qos: .userInitiated).async { self.ensureLoaded() } }

    private func ensureLoaded() {
        lock.lock(); defer { lock.unlock() }
        guard !loaded else { return }
        loaded = true
        guard let url = fileURL ?? Self.resource(), let text = try? String(contentsOf: url, encoding: .utf8) else { return }
        var rows: [(String, Int32, String)] = []
        var seen = Set<String>()
        for (i, line) in text.split(separator: "\n").enumerated() {
            let w = String(line)
            let k = w.lowercased()
            if seen.insert(k).inserted { rows.append((k, Int32(i), w)) }
        }
        rows.sort { $0.0 < $1.0 }
        keys = rows.map(\.0); ranks = rows.map(\.1); forms = rows.map(\.2)
    }

    /// 词表在键盘扩展的包里；App 的「试用键盘」从内嵌的键盘扩展包里读
    private static func resource() -> URL? {
        if let u = Bundle(for: EnglishWords.self).url(forResource: "words_en", withExtension: "txt") { return u }
        guard let plugins = Bundle.main.builtInPlugInsURL,
              let items = try? FileManager.default.contentsOfDirectory(at: plugins, includingPropertiesForKeys: nil) else { return nil }
        for appex in items where appex.pathExtension == "appex" {
            if let u = Bundle(url: appex)?.url(forResource: "words_en", withExtension: "txt") { return u }
        }
        return nil
    }

    private func lowerBound(_ k: String) -> Int {
        var lo = 0, hi = keys.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if keys[mid] < k { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    /// 名次（越小越常用），不在表里是 nil
    func rank(_ w: String) -> Int? {
        ensureLoaded()
        let k = w.lowercased()
        let i = lowerBound(k)
        return i < keys.count && keys[i] == k ? Int(ranks[i]) : nil
    }

    /// 打的这个词在表里（人名、新词）：不要自动纠正它
    func contains(_ w: String) -> Bool { rank(w) != nil }

    /// 以 prefix 开头的词（原来的写法），常用的在前
    func completions(prefix: String, limit: Int) -> [String] {
        ensureLoaded()
        let p = prefix.lowercased()
        guard !p.isEmpty else { return [] }
        var hits: [(Int32, String)] = []
        var i = lowerBound(p)
        while i < keys.count, keys[i].hasPrefix(p) {
            hits.append((ranks[i], forms[i]))
            i += 1
        }
        return hits.sorted { $0.0 < $1.0 }.prefix(limit).map(\.1)
    }

    /// 候选：词表的补全和系统的补全合在一起，常用的在前；系统有、表里没有的排在后面（按系统的顺序）。
    /// 打的是大写开头，小写的词也换成大写开头；专有名词保留自己的写法（iPhone、Michael）
    func merged(_ word: String, system: [String], limit: Int) -> [String] {
        let capital = word.first?.isUppercase == true
        func matchCase(_ w: String) -> String {
            capital && w == w.lowercased() ? w.prefix(1).uppercased() + w.dropFirst() : w
        }
        let fromList = completions(prefix: word, limit: limit * 2)
        var scored: [(Int, String)] = fromList.map { (rank($0) ?? 0, $0) }
        for (i, w) in system.enumerated() { scored.append((rank(w) ?? 500_000 + i, w)) }
        scored.sort { $0.0 < $1.0 }
        var out: [String] = []
        var seen = Set<String>()
        for (_, w) in scored where w.lowercased() != word.lowercased() && seen.insert(w.lowercased()).inserted {
            out.append(matchCase(w))
            if out.count == limit { break }
        }
        return out
    }
}
