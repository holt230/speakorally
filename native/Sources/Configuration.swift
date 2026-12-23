import Foundation
import LocalAuthentication
import Security

enum ConfigurationError: LocalizedError {
    case invalidURL
    case insecureURL
    case invalidModel
    case invalidKey
    case keychain(OSStatus)

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "请填写有效的服务地址；不要包含用户名、密码、查询参数或片段。"
        case .insecureURL:
            return "远程服务必须使用 HTTPS；仅本机地址可以使用 HTTP。"
        case .invalidModel:
            return "请填写模型名称。"
        case .invalidKey:
            return "中转访问密钥不能包含空白或控制字符。"
        case .keychain(let status):
            let reason = SecCopyErrorMessageString(status, nil) as String? ?? "错误 \(status)"
            return "钥匙串操作失败：\(reason)"
        }
    }
}

struct Endpoint: Equatable {
    let baseURL: URL

    init(_ raw: String) throws {
        let input = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var parts = URLComponents(string: input),
              let scheme = parts.scheme?.lowercased(),
              let host = parts.host?.lowercased(), !host.isEmpty,
              parts.user == nil, parts.password == nil,
              parts.query == nil, parts.fragment == nil,
              scheme == "https" || scheme == "http" else {
            throw ConfigurationError.invalidURL
        }
        if scheme == "http" && !["localhost", "127.0.0.1", "::1", "[::1]"].contains(host) {
            throw ConfigurationError.insecureURL
        }
        let pathParts = parts.path.split(separator: "/")
        guard !pathParts.contains("."), !pathParts.contains("..") else {
            throw ConfigurationError.invalidURL
        }
        parts.scheme = scheme
        parts.host = host
        while parts.path.hasSuffix("/") { parts.path.removeLast() }
        if parts.path.isEmpty { parts.path = "/v1" }
        guard let url = parts.url else { throw ConfigurationError.invalidURL }
        baseURL = url
    }

    var account: String { baseURL.absoluteString }

    var clientSecretURL: URL {
        baseURL.appendingPathComponent("realtime").appendingPathComponent("client_secrets")
    }

    func websocketURL(model: String) throws -> URL {
        guard var parts = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
            throw ConfigurationError.invalidURL
        }
        parts.scheme = parts.scheme == "https" ? "wss" : "ws"
        parts.path += "/realtime"
        parts.queryItems = [URLQueryItem(name: "model", value: model)]
        guard let url = parts.url else { throw ConfigurationError.invalidURL }
        return url
    }
}

enum SecretStore {
    private static let service = "com.speakorally.desktop.cpa"

    private static func query(_ endpoint: Endpoint) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: endpoint.account]
    }

    static func exists(_ endpoint: Endpoint) throws -> Bool {
        try KeychainItemProbe.exists(query(endpoint))
    }

    static func read(_ endpoint: Endpoint) throws -> String? {
        var request = query(endpoint)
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

    static func save(_ secret: String, for endpoint: Endpoint) throws {
        let data = Data(secret.utf8)
        let attributes: [String: Any] = [kSecValueData as String: data]
        let status = SecItemUpdate(query(endpoint) as CFDictionary, attributes as CFDictionary)
        if status == errSecSuccess { return }
        guard status == errSecItemNotFound else { throw ConfigurationError.keychain(status) }
        var item = query(endpoint)
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let addStatus = SecItemAdd(item as CFDictionary, nil)
        guard addStatus == errSecSuccess else { throw ConfigurationError.keychain(addStatus) }
    }

    static func delete(_ endpoint: Endpoint) throws {
        let status = SecItemDelete(query(endpoint) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw ConfigurationError.keychain(status)
        }
    }
}

enum KeychainItemProbe {
    /// Status checks request only non-secret attributes with a noninteractive context.
    static func request(_ query: [String: Any]) -> [String: Any] {
        var request = query
        request[kSecReturnAttributes as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        let context = LAContext()
        context.interactionNotAllowed = true
        request[kSecUseAuthenticationContext as String] = context
        return request
    }

    static func exists(_ query: [String: Any]) throws -> Bool {
        var value: CFTypeRef?
        let status = SecItemCopyMatching(request(query) as CFDictionary, &value)
        if status == errSecItemNotFound { return false }
        guard status == errSecSuccess else { throw ConfigurationError.keychain(status) }
        return true
    }
}
