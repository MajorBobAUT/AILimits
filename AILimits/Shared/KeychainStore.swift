import Foundation
import Security

/// Stores API tokens in the iOS Keychain, shared with the widget via the App Group access group.
nonisolated enum KeychainStore {
    private static let service = "com.ailimits.tokens"

    static func token(for provider: ProviderID) -> String? {
        var query = baseQuery(for: provider)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var result: AnyObject?
        var status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecMissingEntitlement {
            // Fallback for environments without the App Group entitlement (e.g. Previews).
            query.removeValue(forKey: kSecAttrAccessGroup as String)
            status = SecItemCopyMatching(query as CFDictionary, &result)
        }
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    static func setToken(_ token: String?, for provider: ProviderID) -> Bool {
        guard let token, !token.isEmpty else {
            return deleteToken(for: provider)
        }
        let data = Data(token.utf8)
        var query = baseQuery(for: provider)
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            // The widget refreshes in the background, so the token must be readable after first unlock.
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock
        ]

        var status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecMissingEntitlement {
            query.removeValue(forKey: kSecAttrAccessGroup as String)
            status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        }
        if status == errSecItemNotFound {
            query.merge(attributes) { $1 }
            status = SecItemAdd(query as CFDictionary, nil)
        }
        return status == errSecSuccess
    }

    @discardableResult
    static func deleteToken(for provider: ProviderID) -> Bool {
        var query = baseQuery(for: provider)
        var status = SecItemDelete(query as CFDictionary)
        if status == errSecMissingEntitlement {
            query.removeValue(forKey: kSecAttrAccessGroup as String)
            status = SecItemDelete(query as CFDictionary)
        }
        return status == errSecSuccess || status == errSecItemNotFound
    }

    private static func baseQuery(for provider: ProviderID) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: provider.rawValue,
            kSecAttrAccessGroup as String: AppGroup.identifier,
            // Default on iOS; on macOS required so the access group is shared with the widget.
            kSecUseDataProtectionKeychain as String: true
        ]
    }
}
