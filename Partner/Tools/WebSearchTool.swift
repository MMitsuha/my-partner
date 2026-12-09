import Foundation
import Observation
import Security

/// Searches the web through a user-configured search API. The key lives in the keychain.
@MainActor @Observable
final class WebSearchTool {
    enum Provider: String, Codable, CaseIterable, Identifiable, Sendable {
        case brave, tavily
        var id: String { rawValue }
        var label: String { self == .tavily ? "Tavily" : "Brave Search" }
    }

    struct Settings: Codable, Equatable, Sendable {
        var provider: Provider = .brave
        var key = ""
    }

    struct Result: Sendable {
        let title: String?
        let url: String
        let snippet: String?
    }

    nonisolated static let name = "search_web"
    nonisolated static let resultLimit = 10
    nonisolated static let defaultCount = 5
    nonisolated static let maxCount = 10

    @ObservationIgnored private let load: () throws -> Settings
    @ObservationIgnored private let persist: (Settings) throws -> Void
    @ObservationIgnored private let session: URLSession

    private(set) var settings: Settings

    var isConfigured: Bool { !settings.key.isEmpty }

    init(session: URLSession = .shared, load: (() throws -> Settings)? = nil,
         persist: ((Settings) throws -> Void)? = nil) {
        self.session = session
        self.load = load ?? { try Self.keychainLoad() }
        self.persist = persist ?? { try Self.keychainSave($0) }
        settings = (try? self.load()) ?? Settings()
    }

    static var unconfigured: PartnerError { PartnerError("请先在 Partner 的设置中配置网页搜索服务。") }

    func setSettings(_ settings: Settings) throws {
        let key = settings.key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard key.isEmpty || (!key.contains(where: \.isWhitespace) && key.count <= 200) else {
            throw PartnerError("API Key 无效。")
        }
        let next = Settings(provider: settings.provider, key: key)
        try persist(next)
        self.settings = next
    }

    func run(arguments: String) async throws -> String {
        guard isConfigured else { throw Self.unconfigured }
        try Task.checkCancellation()
        guard let json = (try? JSONSerialization.jsonObject(with: Data(arguments.utf8))) as? Item,
              Set(json.keys).isSubset(of: ["query", "count"]),
              let raw = json["query"] as? String else {
            throw PartnerError("请提供搜索关键词。")
        }
        let query = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty, query.count <= 200 else { throw PartnerError("请提供搜索关键词。") }
        let count = try Self.count(json["count"])
        guard isConfigured else { throw Self.unconfigured }

        let results = try await search(query: query, count: count)
        try Task.checkCancellation()
        guard isConfigured else { throw Self.unconfigured }
        let payload: Item = [
            "results": results.map {
                ["title": $0.title as Any? ?? NSNull(), "url": $0.url,
                 "snippet": $0.snippet as Any? ?? NSNull()] as Item
            }
        ]
        return String(decoding: try JSONSerialization.data(withJSONObject: payload), as: UTF8.self)
    }

    nonisolated static func count(_ value: Any?) throws -> Int {
        guard let value else { return defaultCount }
        let number: Int?
        if let typed = value as? Int { number = typed }
        else if let text = value as? String { number = Int(text) }
        else { number = nil }
        guard let number, (1...maxCount).contains(number) else {
            throw PartnerError("count 需要是 1 到 10 之间的数字。")
        }
        return number
    }

    private func search(query: String, count: Int) async throws -> [Result] {
        let settings = self.settings
        var request: URLRequest
        switch settings.provider {
        case .brave:
            guard var components = URLComponents(string: "https://api.search.brave.com/res/v1/web/search") else {
                throw PartnerError("搜索服务地址无效。")
            }
            components.queryItems = [URLQueryItem(name: "q", value: query),
                                     URLQueryItem(name: "count", value: String(count))]
            guard let url = components.url else { throw PartnerError("搜索服务地址无效。") }
            request = URLRequest(url: url)
            request.setValue(settings.key, forHTTPHeaderField: "X-Subscription-Key")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
        case .tavily:
            guard let url = URL(string: "https://api.tavily.com/search") else {
                throw PartnerError("搜索服务地址无效。")
            }
            request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.setValue("Bearer " + settings.key, forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: ["query": query, "max_results": count])
        }
        request.timeoutInterval = 20
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw PartnerError("无法连接搜索服务，请稍后重试。")
        }
        guard let http = response as? HTTPURLResponse else {
            throw PartnerError("无法连接搜索服务，请稍后重试。")
        }
        guard (200..<300).contains(http.statusCode) else {
            throw PartnerError("搜索服务返回 \(http.statusCode)，请检查 API Key。")
        }
        guard let payload = (try? JSONSerialization.jsonObject(with: data)) as? Item else {
            throw PartnerError("搜索服务返回的内容无法解析。")
        }
        return Self.parse(payload, provider: settings.provider)
    }

    private nonisolated static func parse(_ payload: Item, provider: Provider) -> [Result] {
        let results: [Item]
        switch provider {
        case .brave:
            results = (payload["web"] as? Item)?["results"] as? [Item] ?? []
            return results.prefix(resultLimit).compactMap { item in
                guard let url = item["url"] as? String, !url.isEmpty else { return nil }
                return Result(title: item["title"] as? String, url: url,
                              snippet: item["description"] as? String)
            }
        case .tavily:
            results = payload["results"] as? [Item] ?? []
            return results.prefix(resultLimit).compactMap { item in
                guard let url = item["url"] as? String, !url.isEmpty else { return nil }
                return Result(title: item["title"] as? String, url: url,
                              snippet: item["content"] as? String)
            }
        }
    }

    private nonisolated static var keychainRecord: [String: Any] { [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "app.mypartner.native.search",
        kSecAttrAccount as String: "settings"
    ] }

    private nonisolated static func keychainLoad() throws -> Settings {
        var query = keychainRecord
        query[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return Settings() }
        guard status == errSecSuccess, let data = result as? Data else {
            throw PartnerError("无法读取钥匙串（\(status)）。")
        }
        return try JSONDecoder().decode(Settings.self, from: data)
    }

    private nonisolated static func keychainSave(_ settings: Settings) throws {
        let data = try JSONEncoder().encode(settings)
        let update = [kSecValueData as String: data]
        var status = SecItemUpdate(keychainRecord as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var entry = keychainRecord.merging(update) { _, new in new }
            entry[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            status = SecItemAdd(entry as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw PartnerError("钥匙串保存失败（\(status)）。") }
    }
}