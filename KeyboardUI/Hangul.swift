import Foundation

/// 韩文两班式（두벌식）：字母键 → 字母（자모），拼成一个个音节
enum Hangul {
    /// 键盘上每个字母键对应的字母（和 iPhone 自带韩文键盘一样）
    static let keys: [String: Character] = [
        "q": "ㅂ", "w": "ㅈ", "e": "ㄷ", "r": "ㄱ", "t": "ㅅ", "y": "ㅛ", "u": "ㅕ", "i": "ㅑ", "o": "ㅐ", "p": "ㅔ",
        "a": "ㅁ", "s": "ㄴ", "d": "ㅇ", "f": "ㄹ", "g": "ㅎ", "h": "ㅗ", "j": "ㅓ", "k": "ㅏ", "l": "ㅣ",
        "z": "ㅋ", "x": "ㅌ", "c": "ㅊ", "v": "ㅍ", "b": "ㅠ", "n": "ㅜ", "m": "ㅡ",
    ]
    /// 按住上档键时的双辅音、复合元音
    static let shifted: [String: Character] = [
        "q": "ㅃ", "w": "ㅉ", "e": "ㄸ", "r": "ㄲ", "t": "ㅆ", "o": "ㅒ", "p": "ㅖ",
    ]

    static func jamo(for key: String, shift: Bool) -> Character? {
        let k = key.lowercased()
        if shift, let s = shifted[k] { return s }
        return keys[k]
    }

    /// 键帽上显示的字
    static func label(for key: String, shift: Bool) -> String {
        jamo(for: key, shift: shift).map(String.init) ?? key
    }

    static let initials: [Character] = Array("ㄱㄲㄴㄷㄸㄹㅁㅂㅃㅅㅆㅇㅈㅉㅊㅋㅌㅍㅎ")
    static let medials: [Character] = Array("ㅏㅐㅑㅒㅓㅔㅕㅖㅗㅘㅙㅚㅛㅜㅝㅞㅟㅠㅡㅢㅣ")
    /// 收音（받침），第 0 个是没有收音
    static let finals: [Character?] = [nil] + Array("ㄱㄲㄳㄴㄵㄶㄷㄹㄺㄻㄼㄽㄾㄿㅀㅁㅂㅄㅅㅆㅇㅈㅊㅋㅌㅍㅎ").map { Optional($0) }

    static let vowelPairs: [String: Character] = [
        "ㅗㅏ": "ㅘ", "ㅗㅐ": "ㅙ", "ㅗㅣ": "ㅚ", "ㅜㅓ": "ㅝ", "ㅜㅔ": "ㅞ", "ㅜㅣ": "ㅟ", "ㅡㅣ": "ㅢ",
    ]
    static let finalPairs: [String: Character] = [
        "ㄱㅅ": "ㄳ", "ㄴㅈ": "ㄵ", "ㄴㅎ": "ㄶ", "ㄹㄱ": "ㄺ", "ㄹㅁ": "ㄻ", "ㄹㅂ": "ㄼ", "ㄹㅅ": "ㄽ",
        "ㄹㅌ": "ㄾ", "ㄹㅍ": "ㄿ", "ㄹㅎ": "ㅀ", "ㅂㅅ": "ㅄ",
    ]
    /// 复合收音拆成两个（后一个接下一个音节的元音）
    static let finalSplit: [Character: (Character, Character)] = {
        var m: [Character: (Character, Character)] = [:]
        for (k, v) in finalPairs { m[v] = (k.first!, k.last!) }
        return m
    }()

    static func isVowel(_ c: Character) -> Bool { medials.contains(c) }

    static func compose(_ cho: Character, _ jung: Character, _ jong: Character?) -> Character? {
        guard let l = initials.firstIndex(of: cho), let v = medials.firstIndex(of: jung),
              let t = finals.firstIndex(of: jong) else { return nil }
        return Character(UnicodeScalar(0xAC00 + (l * 21 + v) * 28 + t)!)
    }

    /// 正在拼的一个音节
    struct Syllable: Equatable {
        var cho: Character?
        var jung: Character?
        var jong: Character?

        var isEmpty: Bool { cho == nil && jung == nil }

        var text: String {
            if let cho, let jung { return compose(cho, jung, jong).map(String.init) ?? "" }
            if let cho { return String(cho) }
            if let jung { return String(jung) }
            return ""
        }
    }

    /// 两班式组字：输入一个个字母，已经拼完的音节交出去，正在拼的那个留着
    struct Composer {
        private(set) var current = Syllable()
        /// 正在拼的音节每一步的样子（退格一步一步退回去）
        private var history: [Syllable] = []

        var isEmpty: Bool { current.isEmpty }
        var text: String { current.text }

        /// 输入一个字母，返回拼完、不会再变的部分
        mutating func feed(_ j: Character) -> String {
            isVowel(j) ? feedVowel(j) : feedConsonant(j)
        }

        private mutating func start(_ s: Syllable, committing done: String) -> String {
            current = s
            history = []
            return done
        }

        private mutating func update(_ s: Syllable) {
            history.append(current)
            current = s
        }

        private mutating func feedConsonant(_ c: Character) -> String {
            var s = current
            if s.isEmpty { update(Syllable(cho: c)); return "" }
            guard s.cho != nil, s.jung != nil else {
                return start(Syllable(cho: c), committing: current.text)
            }
            if let jong = s.jong {
                if let pair = finalPairs[String([jong, c])] {
                    s.jong = pair
                    update(s)
                    return ""
                }
                return start(Syllable(cho: c), committing: current.text)
            }
            // ㄸ ㅃ ㅉ 不能当收音
            if finals.contains(c) {
                s.jong = c
                update(s)
                return ""
            }
            return start(Syllable(cho: c), committing: current.text)
        }

        private mutating func feedVowel(_ v: Character) -> String {
            var s = current
            if s.isEmpty { update(Syllable(jung: v)); return "" }
            if let jong = s.jong {
                // 收音挪到下一个音节：각 + ㅏ → 가가；닭 + ㅏ → 달가
                var next = Syllable(jung: v)
                if let (a, b) = finalSplit[jong] {
                    s.jong = a
                    next.cho = b
                } else {
                    s.jong = nil
                    next.cho = jong
                }
                let done = s.text
                current = next
                history = [Syllable(cho: next.cho)]
                return done
            }
            if let jung = s.jung {
                if let pair = vowelPairs[String([jung, v])] {
                    s.jung = pair
                    update(s)
                    return ""
                }
                return start(Syllable(jung: v), committing: current.text)
            }
            // 只有初声：加上元音
            s.jung = v
            update(s)
            return ""
        }

        /// 退一个字母；没在拼时返回 false
        mutating func deleteBackward() -> Bool {
            guard !current.isEmpty else { return false }
            current = history.popLast() ?? Syllable()
            return true
        }

        mutating func reset() {
            current = Syllable()
            history = []
        }
    }
}
