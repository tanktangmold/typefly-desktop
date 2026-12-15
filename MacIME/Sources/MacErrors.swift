import Foundation

/// 共用代码里的错误文案写的是 iPhone App（「打开 App › AI 服务」）。Mac 输入法换成 Mac 上的做法。
enum MacErrors {
    static var settingsPath: String { String(localized: "菜单栏输入法图标 › 设置…") }

    static func message(for error: Error) -> String {
        switch error {
        case TranslateError.notConfigured:
            return String(localized: "还没接上 AI 服务：\(settingsPath)")
        case TranslateError.needsConsent:
            return String(localized: "要先同意把文字发给 AI 服务：\(settingsPath)")
        case TranslateError.languagePackMissing(let pair):
            return String(localized: "先下载「\(pair)」语言包：系统设置 › 通用 › 语言与地区 › 翻译语言")
        case TranslateError.appleUnsupported(let pair):
            return String(localized: "系统自带翻译不支持「\(pair)」：可以在\(settingsPath)里接上 AI 服务")
        case ChatGPTError.notConnected:
            return String(localized: "还没连接 ChatGPT：\(settingsPath)")
        case ChatGPTError.reconnect:
            return String(localized: "ChatGPT 连接已失效，请重新连接：\(settingsPath)")
        case let e as LocalizedError:
            return e.errorDescription ?? error.localizedDescription
        default:
            return error.localizedDescription
        }
    }
}
