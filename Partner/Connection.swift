import Foundation
import Security

enum ProviderAPI: String, Codable, CaseIterable {
    case responses, anthropic

    var label: String { self == .anthropic ? "Anthropic Messages" : "OpenAI Responses" }
    var path: String { self == .anthropic ? "messages" : "responses" }
    var defaultBase: String { self == .anthropic ? "https://api.anthropic.com/v1" : "https://api.openai.com/v1" }

    fileprivate func isDefaultService(_ url: URL?) -> Bool {
        guard let url, let official = URL(string: defaultBase), url.hasSameProviderOrigin(as: official) else { return false }
        var path = url.path(percentEncoded: true)
        while path.last == "/" { path.removeLast() }
        return path == official.path(percentEncoded: true)
    }
}

struct Connection: Codable, Equatable {
    var base: String
    var model: String
    var key: String
    var api: ProviderAPI

    init(base: String? = nil, model: String = "", key: String = "", api: ProviderAPI = .responses) {
        self.base = base ?? api.defaultBase
        self.model = model
        self.key = key
        self.api = api
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        base = try fields.decode(String.self, forKey: .base)
        model = try fields.decode(String.self, forKey: .model)
        key = try fields.decode(String.self, forKey: .key)
        api = try fields.decodeIfPresent(ProviderAPI.self, forKey: .api) ?? .responses
    }

    mutating func switchAPI(to next: ProviderAPI) {
        guard next != api else { return }
        let root = try? serviceURL()
        if base.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || api.isDefaultService(root) {
            base = next.defaultBase
            key = ""
        } else if let root { base = root.absoluteString }
        api = next
        model = ""
    }

    var trimmed: Connection {
        Connection(base: base.trimmingCharacters(in: .whitespacesAndNewlines),
                   model: model.trimmingCharacters(in: .whitespacesAndNewlines),
                   key: key.trimmingCharacters(in: .whitespacesAndNewlines), api: api)
    }

    func serviceURL() throws -> URL {
        guard let url = URL(string: base.trimmingCharacters(in: .whitespacesAndNewlines), encodingInvalidCharacters: false),
              ["http", "https"].contains(url.scheme?.lowercased()), let host = url.host, !host.isEmpty, url.user == nil,
              url.password == nil, url.query == nil, url.fragment == nil else {
            throw PartnerError("请输入完整的 HTTP 或 HTTPS 服务地址。")
        }
        if api == .anthropic, url.path.isEmpty || url.path == "/" { return url.appendingPathComponent("v1") }
        return url.lastPathComponent == api.path ? url.deletingLastPathComponent() : url
    }

    func endpoint() throws -> URL {
        let base = try serviceURL()
        guard !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw PartnerError("请填写服务支持的模型 ID。")
        }
        return base.appendingPathComponent(api.path)
    }
}

extension URL {
    fileprivate var providerPort: Int? { port ?? (scheme?.lowercased() == "https" ? 443 : 80) }

    func hasSameProviderOrigin(as other: URL) -> Bool {
        scheme?.lowercased() == other.scheme?.lowercased() &&
        host?.lowercased() == other.host?.lowercased() && providerPort == other.providerPort
    }
}

struct ModelProvider: Identifiable, Codable, Equatable {
    var id = UUID()
    var name = ""
    var connection = Connection()

    var displayName: String {
        if !name.isEmpty { return name }
        let host = URL(string: connection.base)?.host
        switch host?.lowercased() {
        case "api.openai.com": return "OpenAI"
        case "api.anthropic.com": return "Anthropic"
        default: return host ?? String(localized: "自定义服务")
        }
    }
}

struct ProviderCatalog: Codable {
    var profiles: [ModelProvider] = []
    var selectedID: UUID?

    var active: ModelProvider? {
        profiles.first { $0.id == selectedID } ?? profiles.first
    }

    mutating func save(_ profile: ModelProvider) throws {
        var profile = profile
        profile.connection = profile.connection.trimmed
        _ = try profile.connection.endpoint()
        profile.name = profile.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if let index = profiles.firstIndex(where: { $0.id == profile.id }) {
            profiles[index] = profile
        } else {
            profiles.append(profile)
        }
        selectedID = active?.id
    }

    mutating func remove(_ id: UUID) {
        profiles.removeAll { $0.id == id }
        selectedID = active?.id
    }
}

struct CredentialStore {
    var account = "provider"
    private var record: [String: Any] { [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "app.mypartner.native.connection",
        kSecAttrAccount as String: account
    ] }

    func load() throws -> ProviderCatalog {
        var query = record
        query[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return ProviderCatalog() }
        guard status == errSecSuccess, let data = result as? Data else {
            throw PartnerError("无法读取钥匙串（\(status)）。")
        }
        let decoder = JSONDecoder()
        // The previous version stored one Connection in this same Keychain item.
        if let legacy = try? decoder.decode(Connection.self, from: data) {
            var catalog = ProviderCatalog()
            try catalog.save(ModelProvider(connection: legacy))
            try save(catalog)
            return catalog
        }
        return try decoder.decode(ProviderCatalog.self, from: data)
    }

    func save(_ value: ProviderCatalog) throws {
        let data = try JSONEncoder().encode(value)
        let update = [kSecValueData as String: data]
        var status = SecItemUpdate(record as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var entry = record.merging(update) { _, new in new }
            entry[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            status = SecItemAdd(entry as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw PartnerError("钥匙串保存失败（\(status)）。") }
    }
}
