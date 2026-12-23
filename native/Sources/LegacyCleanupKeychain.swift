import Foundation
import Security

/// Read compatibility for keys saved before configurable cleanup services were introduced.
enum LegacyCleanupSecretStore {
    private static let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "com.speakorally.desktop.deepseek",
        kSecAttrAccount as String: "api.deepseek.com"
    ]

    static func exists() throws -> Bool { try KeychainItemProbe.exists(query) }

    static func read() throws -> String? {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var value: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &value)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw ConfigurationError.keychain(status) }
        guard let data = value as? Data, let secret = String(data: data, encoding: .utf8) else {
            throw ConfigurationError.keychain(errSecDecode)
        }
        return secret
    }

    static func delete() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw ConfigurationError.keychain(status) }
    }
}
