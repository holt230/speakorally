import Foundation

enum ModelCatalogError: LocalizedError {
    case missingKey, invalidResponse, empty, tooLarge, http(Int)

    var errorDescription: String? {
        switch self {
        case .missingKey: return "请先填写当前服务地址的访问密钥。"
        case .invalidResponse: return "服务没有返回可识别的模型列表，可手动填写模型名称。"
        case .empty: return "当前服务没有返回可用模型，可检查账号权限或手动填写。"
        case .tooLarge: return "模型列表过大，请手动填写模型名称。"
        case .http(401), .http(403): return "获取模型时鉴权失败，请检查当前地址和访问密钥。"
        case .http(404), .http(405): return "该服务不支持模型列表接口，请手动填写模型名称。"
        case .http(429): return "模型列表请求过于频繁，请稍后重试。"
        case .http(let status): return "获取模型失败（HTTP \(status)），可手动填写模型名称。"
        }
    }
}

enum ModelCatalogProtocol {
    static func parse(_ data: Data) throws -> [String] {
        guard data.count <= 2_097_152 else { throw ModelCatalogError.tooLarge }
        guard let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = body["data"] as? [[String: Any]], rows.count <= 10_000 else {
            throw ModelCatalogError.invalidResponse
        }
        let identifiers = Set(rows.compactMap { row -> String? in
            guard let id = row["id"] as? String, !id.isEmpty, id.count <= 256,
                  !id.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.union(.controlCharacters).contains($0) }) else { return nil }
            return id
        }).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        guard !identifiers.isEmpty else { throw ModelCatalogError.empty }
        return identifiers
    }
}

private final class ModelCatalogNoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}

final class ModelCatalogClient {
    private let session: URLSession
    init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.httpCookieStorage = nil
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 20
        session = URLSession(configuration: configuration, delegate: ModelCatalogNoRedirect(), delegateQueue: nil)
    }

    func cancel() { session.invalidateAndCancel() }

    func fetch(endpoint: Endpoint, key: String) async throws -> [String] {
        defer { cancel() }
        guard !key.isEmpty, !key.unicodeScalars.contains(where: {
            CharacterSet.whitespacesAndNewlines.union(.controlCharacters).contains($0)
        }) else { throw ConfigurationError.invalidKey }
        var request = URLRequest(url: endpoint.baseURL.appendingPathComponent("models"))
        request.httpMethod = "GET"
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else { throw ModelCatalogError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else { throw ModelCatalogError.http(http.statusCode) }
        return try ModelCatalogProtocol.parse(data)
    }
}
