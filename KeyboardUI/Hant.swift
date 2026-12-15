import Foundation

/// 繁体中文输入：词库、联想、记住的词都还是简体，出现在候选栏和上屏时转成繁体（iPhone 自带的 ICU 按词转换）
@MainActor
enum Hant {
    private static var cache: [String: String] = [:]
    private static var back: [String: String] = [:]

    /// ICU 转错或不是台湾、香港常用写法的词
    private static let fixes: [(String, String)] = [
        ("方便面", "方便麵"), ("泡面", "泡麵"), ("牛肉面", "牛肉麵"), ("意大利面", "義大利麵"), ("面館", "麵館"),
        ("吃面", "吃麵"), ("煮面", "煮麵"), ("乾嘛", "幹嘛"), ("乾啥", "幹啥"), ("乾活", "幹活"),
        ("系鞋帶", "繫鞋帶"), ("重復", "重複"), ("回復", "回覆"), ("惡心", "噁心"),
        // 人名：ICU 把「杰」都转成「傑」，台湾写「周杰倫」
        ("周傑倫", "周杰倫"),
    ]

    /// 简体 → 繁体
    static func convert(_ s: String) -> String {
        if let hit = cache[s] { return hit }
        var out = s.applyingTransform(StringTransform("Hans-Hant"), reverse: false) ?? s
        for (a, b) in fixes where out.contains(a) { out = out.replacingOccurrences(of: a, with: b) }
        if cache.count > 5000 { cache.removeAll(keepingCapacity: true) }
        cache[s] = out
        back[out] = s
        return out
    }

    /// 繁体 → 简体（点了联想里的繁体词，用简体去记、去查下一个词）
    static func simplified(_ s: String) -> String {
        if let hit = back[s] { return hit }
        return s.applyingTransform(StringTransform("Hant-Hans"), reverse: false) ?? s
    }
}
