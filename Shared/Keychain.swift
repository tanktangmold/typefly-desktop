import Foundation
import Security

/// API Key 和 ChatGPT 登录凭证存在钥匙串里。
/// 访问组用 App Group，App、键盘、共享翻译三处都能读到（键盘需要「完全访问」）。
enum Keychain {
    private static let service = "com.tank.AITranslate"

    static func get(_ account: String) -> String? {
        var q = base(account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// value 为空时删除
    @discardableResult
    static func set(_ value: String?, for account: String) -> Bool {
        let q = base(account)
        guard let value, !value.isEmpty else {
            SecItemDelete(q as CFDictionary)
            return true
        }
        let data = Data(value.utf8)
        let status = SecItemUpdate(q as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var add = q
            add[kSecValueData as String] = data
            // 键盘可能在锁屏后被调起，用「首次解锁后可用」
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
        }
        return status == errSecSuccess
    }

    private static func base(_ account: String) -> [String: Any] {
        var q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        #if os(iOS)
        q[kSecAttrAccessGroup as String] = AppGroup.id
        #endif
        return q
    }
}
