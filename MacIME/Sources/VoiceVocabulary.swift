import Foundation
import Speech

/// 语音识别接上用户自己的词（用户 12-15 的想法：用词库补语音识别的错字）。
/// 苹果识别器有 contextualStrings：给一串词，识别时偏向这些写法（人名、店名、自造词）。
/// 只用用户打字时选过、记住的词（每种语言最多 100 个，次数多的在前），整本词库不放：放太多反而没用、还拖慢。
/// 词只在本机用，不进日志。
enum VoiceVocabulary {
    static let limit = 100

    /// 这种语言用户常用的词
    static func words(language: String) -> [String] {
        let d = AppGroup.defaults
        var counts: [String: Int] = [:]
        switch language {
        case "zh", "zh-Hant":
            // 拼音学过的词：「词\t编码」→ 次数；单字不放（偏向单字只会添乱）
            for (key, n) in d.dictionary(forKey: "learnedWords") as? [String: Int] ?? [:] {
                guard let word = key.split(separator: "\t").first.map(String.init), (2...10).contains(word.count) else { continue }
                counts[word, default: 0] += n
            }
        case "ja":
            // 读音 → 写法 → 次数：带汉字或片假名的写法才有用（平假名本来就认得出）
            for (_, forms) in d.dictionary(forKey: "memJapanese") as? [String: [String: Int]] ?? [:] {
                for (word, n) in forms where word.count >= 2 && word.unicodeScalars.contains(where: { !(0x3040...0x309F).contains($0.value) }) {
                    counts[word, default: 0] += n
                }
            }
        case "en":
            // 英文：专有名词（大写开头）和长词最容易认错
            for (word, n) in d.dictionary(forKey: "memEnglish") as? [String: Int] ?? [:]
            where word.count >= 3 && (word.first?.isUppercase == true || word.count >= 8) {
                counts[word, default: 0] += n
            }
        default:
            for (word, n) in (d.dictionary(forKey: "memWords") as? [String: [String: Int]] ?? [:])[language] ?? [:] where word.count >= 4 {
                counts[word, default: 0] += n
            }
        }
        return counts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.prefix(limit).map(\.key)
    }
}

// MARK: - 开发用评估：接用户词前后，错字少了多少、慢了多少

extension VoiceVocabulary {
    /// 测试句都是编的（不用用户真的词）：人名、店名、产品名、行话，都是识别器容易写错的
    private static let cases: [(lang: String, voice: String, text: String)] = [
        ("zh", "Eddy (中文（中国大陆）)", "下午三点我约了王紫涵在星巴克谈合同"),
        ("zh", "Eddy (中文（中国大陆）)", "请把报价单发给李昊然确认一下"),
        ("zh", "Eddy (中文（中国大陆）)", "这批货走义乌仓发到墨西哥"),
        ("zh", "Eddy (中文（中国大陆）)", "我们的新品叫自由输入法"),
        ("zh", "Eddy (中文（中国大陆）)", "明天和陈思彤开会讨论样品"),
        ("zh", "Eddy (中文（中国大陆）)", "麻烦帮我订一间汉庭酒店"),
        ("zh", "Flo (中文（中国大陆）)", "客户说欧阳靖下周来验厂"),
        ("zh", "Flo (中文（中国大陆）)", "今天天气很好，我们去公园散步"),          // 对照：没有生词，接了不能变差（文字以「今天」开头 = 对照句）
        ("ja", "Kyoko (日语（日本）)", "明日は佐々木さんと渋谷で会います"),
        ("ja", "Kyoko (日语（日本）)", "鈴木翔太さんに見積書を送ってください"),
        ("ja", "Kyoko (日语（日本）)", "タイプフライの新しい版を送ります"),
        ("ja", "Kyoko (日语（日本）)", "今日はいい天気ですね"),                   // 对照
    ]
    private static let testWords: [String: [String]] = [
        "zh": ["王紫涵", "星巴克", "报价单", "李昊然", "义乌仓", "自由输入法", "陈思彤", "汉庭酒店", "欧阳靖", "验厂", "样品"],
        "ja": ["佐々木", "渋谷", "鈴木翔太", "見積書", "タイプフライ"],
    ]

    @MainActor static func runEval() {
        Task {
            guard SFSpeechRecognizer.authorizationStatus() == .authorized else {
                print("语音识别权限还没给：先真按住右 ⌥ 用一次，点「允许」，再跑这个"); exit(2)
            }
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("typefly-vocab-eval")
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            var errs = [0, 0], chars = 0, secs = [0.0, 0.0], better = 0, worse = 0
            var plainWorse = 0   // 对照句（没有生词）变差几句
            for (i, c) in cases.enumerated() {
                let url = dir.appendingPathComponent("\(i).aiff")
                let say = Process()
                say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
                say.arguments = ["-v", c.voice, "-o", url.path, c.text]
                try? say.run(); say.waitUntilExit()
                var got = ["", ""]
                for (k, vocab) in [[], testWords[c.lang] ?? []].enumerated() {
                    let t = Date()
                    got[k] = (try? await VoiceInput.recognizeFile(url, language: c.lang, vocabulary: vocab)) ?? "（失败）"
                    secs[k] += Date().timeIntervalSince(t)
                }
                let e = got.map { distance(clean(c.text), clean($0)) }
                errs[0] += e[0]; errs[1] += e[1]; chars += clean(c.text).count
                if e[1] < e[0] { better += 1 } else if e[1] > e[0] { worse += 1 }
                if c.text.hasPrefix("今"), e[1] > e[0] { plainWorse += 1 }
                print("\(e[0] == e[1] ? "·" : e[1] < e[0] ? "↑" : "↓") \(c.text)\n    不接：\(got[0])（错 \(e[0])）\n    接上：\(got[1])（错 \(e[1])）")
            }
            func pct(_ n: Int) -> String { String(format: "%.1f%%", Double(n) * 100 / Double(max(chars, 1))) }
            print("错字：不接 \(errs[0])/\(chars)（\(pct(errs[0]))）→ 接上 \(errs[1])/\(chars)（\(pct(errs[1]))）；变好 \(better) 句，变差 \(worse) 句")
            print(String(format: "用时：不接 %.2f 秒/句 → 接上 %.2f 秒/句", secs[0] / Double(cases.count), secs[1] / Double(cases.count)))
            // 验收（协调会话 12-15 定的）：错字至少少三分之一、对照句不变差、每句多花不超过 0.3 秒
            let accurate = errs[0] > 0 && Double(errs[1]) <= Double(errs[0]) * 2 / 3
            let fast = (secs[1] - secs[0]) / Double(cases.count) <= 0.3
            print("验收：精准 \(accurate ? "✓" : "✗")；对照句没变差 \(plainWorse == 0 ? "✓" : "✗")；不拖慢 \(fast ? "✓" : "✗") → \(accurate && plainWorse == 0 && fast ? "打开（Prefs.voiceVocabulary 默认改成 true）" : "不接")")
            exit(0)
        }
    }

    /// 去掉标点和空格再比（标点不算错字）
    private static func clean(_ s: String) -> [Character] {
        s.filter { !$0.isPunctuation && !$0.isWhitespace && !"。、，！？「」".contains($0) }.map { $0 }
    }

    /// 编辑距离（字）
    private static func distance(_ a: [Character], _ b: [Character]) -> Int {
        guard !a.isEmpty else { return b.count }
        var prev = Array(0...b.count)
        for i in 1...a.count {
            var cur = [i] + Array(repeating: 0, count: b.count)
            for j in stride(from: 1, through: b.count, by: 1) {
                cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
            }
            prev = cur
        }
        return prev[b.count]
    }
}
