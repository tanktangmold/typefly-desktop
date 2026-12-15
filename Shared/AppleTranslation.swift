import Foundation
import NaturalLanguage
import Translation

/// iPhone 自带翻译（Apple 的 Translation 框架）：免费，在手机上翻译，文字不发给任何服务商。
/// 键盘里弹不出下载语言包的窗口，所以要 iOS 26 的 `TranslationSession(installedSource:target:)`，
/// 语言包在 App 的「AI 服务 › iPhone 自带」里下载。iOS 26.4 起用 Apple 智能的模型，译文更通顺。
enum AppleTranslation {
    static var isAvailable: Bool {
        if #available(iOS 26.0, *) { return true }
        return false
    }

    enum PackStatus: Equatable { case installed, needsDownload, unsupported }

    /// 我们的语言代码 → Translation 框架的语言
    static func language(_ code: String) -> Locale.Language {
        Locale.Language(identifier: code == "zh" ? "zh-Hans" : code)
    }

    /// 两种语言之间能不能翻译、语言包下好了没有
    static func status(from source: String, to target: String) async -> PackStatus {
        guard #available(iOS 26.0, *) else { return .unsupported }
        switch await availability().status(from: language(source), to: language(target)) {
        case .installed: return .installed
        case .supported: return .needsDownload
        default: return .unsupported
        }
    }

    /// source 为空时自动认语言，认不出就当成用户的母语
    static func translate(_ text: String, from source: String?, to target: String) async throws -> String {
        guard #available(iOS 26.0, *) else { throw TranslateError.notConfigured }
        let src = source ?? detect(text) ?? TargetLanguage.native
        // 已经是目标语言：不用翻译
        if src == target { return text }
        let pair = pairLabel(src, target)
        switch await status(from: src, to: target) {
        case .installed: break
        case .needsDownload: throw TranslateError.languagePackMissing(pair)
        case .unsupported: throw TranslateError.appleUnsupported(pair)
        }
        let response = try await session(language(src), language(target)).translate(text)
        let result = response.targetText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !result.isEmpty else { throw TranslateError.badResponse }
        return result
    }

    /// 如「中文 ⇄ 日文」
    static func pairLabel(_ a: String, _ b: String) -> String {
        let name = { (c: String) in TargetLanguage.find(c)?.label ?? c }
        return "\(name(a)) ⇄ \(name(b))"
    }

    @available(iOS 26.0, *)
    private static func availability() -> LanguageAvailability {
        if #available(iOS 26.4, *) { return LanguageAvailability(preferredStrategy: .highFidelity) }
        return LanguageAvailability()
    }

    @available(iOS 26.0, *)
    private static func session(_ source: Locale.Language, _ target: Locale.Language) -> TranslationSession {
        if #available(iOS 26.4, *) {
            return TranslationSession(installedSource: source, target: target, preferredStrategy: .highFidelity)
        }
        return TranslationSession(installedSource: source, target: target)
    }

    // MARK: - 认语言

    private static let codes: [NLLanguage: String] = [
        .english: "en", .japanese: "ja", .korean: "ko", .simplifiedChinese: "zh", .traditionalChinese: "zh-Hant",
        .french: "fr", .german: "de", .spanish: "es", .russian: "ru", .thai: "th", .vietnamese: "vi",
        // 2026-12-13 起：iPhone 自带翻译支持的其他语言也认（TargetLanguage.appleCodes）
        .arabic: "ar", .danish: "da", .finnish: "fi", .hebrew: "he", .hindi: "hi", .indonesian: "id", .italian: "it",
        .malay: "ms", .norwegian: "nb", .dutch: "nl", .polish: "pl", .portuguese: "pt", .swedish: "sv", .turkish: "tr",
        .ukrainian: "uk",
    ]

    /// 只在 App 支持的语言里选；母语稍微优先（短句容易认错）。认不出返回 nil
    static func detect(_ text: String) -> String? {
        let r = NLLanguageRecognizer()
        r.languageConstraints = Array(codes.keys)
        let native = TargetLanguage.native
        r.languageHints = Dictionary(uniqueKeysWithValues: codes.map { ($0.key, $0.value == native ? 0.3 : 0.07) })
        r.processString(text)
        guard let lang = r.dominantLanguage else { return nil }
        return codes[lang]
    }
}
