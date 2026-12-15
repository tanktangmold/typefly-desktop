// 生成 hant_map.txt：拼音词库里单字的繁体写法（只记和简体不一样的），和逐字转会转错的词，用 ICU 的 Hans-Hant（和 iPhone 键盘 Hant.swift 一样）。
// 用法：swift tools/make_hant.swift ../KeyboardUI/Resources/pinyin_dict.txt build/hant_map.txt
// 每行「简体\t繁体」，按 UTF-8 字节排好序（输入法里二分查找、最长匹配）
import Foundation
let args = CommandLine.arguments
let text = try! String(contentsOfFile: args[1], encoding: .utf8)
var words = Set<String>()
for line in text.split(separator: "\n") {
    if let w = line.split(separator: "\t").first { words.insert(String(w)) }
}
// 单字也都要有（拼起来的词、记住的词按字转）
for w in Array(words) { for c in w { words.insert(String(c)) } }
let fixes: [(String, String)] = [
    ("方便面", "方便麵"), ("泡面", "泡麵"), ("牛肉面", "牛肉麵"), ("意大利面", "義大利麵"), ("面館", "麵館"),
    ("吃面", "吃麵"), ("煮面", "煮麵"), ("乾嘛", "幹嘛"), ("乾啥", "幹啥"), ("乾活", "幹活"),
    ("系鞋帶", "繫鞋帶"), ("重復", "重複"), ("回復", "回覆"), ("惡心", "噁心"),
    // 人名：ICU 把「杰」都转成「傑」，台湾写「周杰倫」
    ("周傑倫", "周杰倫"),
]
func hant(_ w: String) -> String {
    var t = w.applyingTransform(StringTransform("Hans-Hant"), reverse: false) ?? w
    for (a, b) in fixes where t.contains(a) { t = t.replacingOccurrences(of: a, with: b) }
    return t
}
// 单字：和简体不一样的记下；词：和逐字转的结果不一样的才记（皇后 记成 皇后，免得逐字转成 皇後）
var single: [Character: String] = [:]
for w in words where w.count == 1 { single[w.first!] = hant(w) }
var lines: [String] = []
for w in words {
    let t = hant(w)
    if w.count == 1 {
        if t != w { lines.append(w + "\t" + t) }
    } else {
        let charwise = w.map { single[$0] ?? String($0) }.joined()
        if t != charwise { lines.append(w + "\t" + t) }
    }
}
lines.sort { Array($0.utf8).lexicographicallyPrecedes(Array($1.utf8)) }
try! (lines.joined(separator: "\n") + "\n").write(toFile: args[2], atomically: true, encoding: .utf8)
print("\(lines.count) entries")
