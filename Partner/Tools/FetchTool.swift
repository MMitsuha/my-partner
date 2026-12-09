import Darwin
import Foundation
import Observation

/// Reads public web pages over HTTP(S) when a request needs information from the internet.
@MainActor @Observable
final class FetchTool {
    struct Page: Encodable {
        let url: String
        let status: Int
        let contentType: String?
        let byteCount: Int
        let truncated: Bool
        let content: String?
    }

    nonisolated static let name = "fetch_url"
    nonisolated static let defaultMaxBytes = 1_000_000
    nonisolated static let maxCharacters = 30_000
    nonisolated static let maxRedirects = 5
    private static let preference = "fetchToolEnabled"

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let session: URLSession
    @ObservationIgnored let maxBytes: Int

    var isEnabled: Bool {
        didSet { defaults.set(isEnabled, forKey: Self.preference) }
    }

    convenience init(defaults: UserDefaults) {
        self.init(defaults: defaults, session: .shared)
    }

    init(defaults: UserDefaults, session: URLSession, maxBytes: Int = FetchTool.defaultMaxBytes) {
        self.defaults = defaults
        self.session = session
        self.maxBytes = maxBytes
        isEnabled = defaults.bool(forKey: Self.preference)
    }

    static var disabled: PartnerError { PartnerError("请先在 Partner 的设置中启用联网获取网页。") }

    func run(arguments: String) async throws -> String {
        guard isEnabled else { throw Self.disabled }
        try Task.checkCancellation()
        let url = try Self.targetURL(arguments)
        let page = try await load(url)
        try Task.checkCancellation()
        guard isEnabled else { throw Self.disabled }
        return String(decoding: try JSONEncoder().encode(page), as: UTF8.self)
    }

    static func targetURL(_ arguments: String) throws -> URL {
        guard let json = (try? JSONSerialization.jsonObject(with: Data(arguments.utf8))) as? Item,
              json.count == 1, let raw = json["url"] as? String, let url = publicURL(raw) else {
            throw PartnerError("请提供要读取的网页地址，仅支持 http 或 https 的公开地址。")
        }
        return url
    }

    /// Best effort against local addresses: a public name that resolves to a private address is not caught here.
    nonisolated static func publicURL(_ raw: String) -> URL? {
        guard let url = URL(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)), allows(url) else { return nil }
        return url
    }

    nonisolated static func allows(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              url.user == nil, url.password == nil, let host = url.host, !host.isEmpty,
              !isPrivateHost(host) else { return false }
        return true
    }

    private func load(_ url: URL) async throws -> Page {
        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        let bytes: URLSession.AsyncBytes
        let response: URLResponse
        do {
            (bytes, response) = try await session.bytes(for: request, delegate: RedirectGuard.shared)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw PartnerError("无法连接该网址，请检查网络后重试。")
        }
        guard let http = response as? HTTPURLResponse else {
            throw PartnerError("无法连接该网址，请检查网络后重试。")
        }
        defer { bytes.task.cancel() }
        var data = Data()
        do {
            for try await byte in bytes {
                try Task.checkCancellation()
                data.append(byte)
                guard data.count <= maxBytes else {
                    throw PartnerError("网页内容超过大小限制，无法读取完整页面。")
                }
            }
        } catch let error as PartnerError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw PartnerError("读取网页时连接中断，请重试。")
        }
        let contentType = http.value(forHTTPHeaderField: "Content-Type")?
            .split(separator: ";", maxSplits: 1).first?
            .trimmingCharacters(in: .whitespaces).lowercased()
        var content: String?
        var truncated = false
        if (200..<300).contains(http.statusCode), let contentType, Self.isTextContent(contentType) {
            let text = String(decoding: data, as: UTF8.self)
            truncated = text.count > Self.maxCharacters
            content = String(text.prefix(Self.maxCharacters))
        }
        return Page(url: http.url?.absoluteString ?? url.absoluteString, status: http.statusCode,
                    contentType: contentType, byteCount: data.count, truncated: truncated, content: content)
    }

    private nonisolated static func isTextContent(_ contentType: String) -> Bool {
        if contentType.hasPrefix("text/") { return true }
        return ["json", "xml", "html", "yaml", "csv", "markdown", "javascript"].contains { contentType.contains($0) }
    }

    private nonisolated static func isPrivateHost(_ host: String) -> Bool {
        let lowered = host.lowercased()
        if lowered == "localhost" || lowered.hasSuffix(".localhost") || lowered.hasSuffix(".local")
            || lowered.hasSuffix(".internal") {
            return true
        }
        var ipv4 = in_addr()
        if inet_pton(AF_INET, lowered, &ipv4) == 1 {
            let octets = withUnsafeBytes(of: ipv4) { buffer in
                (0..<MemoryLayout<in_addr>.size).map { buffer.load(fromByteOffset: $0, as: UInt8.self) }
            }
            return isPrivateIPv4(octets)
        }
        var ipv6 = in6_addr()
        if inet_pton(AF_INET6, lowered, &ipv6) == 1 {
            let bytes = withUnsafeBytes(of: ipv6) { buffer in
                (0..<MemoryLayout<in6_addr>.size).map { buffer.load(fromByteOffset: $0, as: UInt8.self) }
            }
            return isPrivateIPv6(bytes)
        }
        return false
    }

    private nonisolated static func isPrivateIPv4(_ octets: [UInt8]) -> Bool {
        guard octets.count == 4 else { return false }
        let first = Int(octets[0]), second = Int(octets[1])
        // Unspecified, loopback, private, link-local, CGNAT, protocol assignments, multicast and reserved.
        if first == 0 || first == 10 || first == 127 || first >= 224 { return true }
        if first == 100 && (64...127).contains(second) { return true }
        if first == 169 && second == 254 { return true }
        if first == 172 && (16...31).contains(second) { return true }
        if first == 192 && (second == 168 || second == 0) { return true }
        if first == 198 && (second == 18 || second == 19) { return true }
        return false
    }

    private nonisolated static func isPrivateIPv6(_ bytes: [UInt8]) -> Bool {
        guard bytes.count == 16 else { return false }
        if bytes.allSatisfy({ $0 == 0 }) { return true }
        if bytes[0...14].allSatisfy({ $0 == 0 }) && bytes[15] == 1 { return true }
        if bytes[0...9].allSatisfy({ $0 == 0 }) && bytes[10] == 0xff && bytes[11] == 0xff {
            return isPrivateIPv4(Array(bytes[12...]))
        }
        if bytes[0] == 0xfe && (bytes[1] & 0xc0) == 0x80 { return true }
        if (bytes[0] & 0xfe) == 0xfc { return true }
        if bytes[0] == 0xff { return true }
        return false
    }
}

// Only follow redirects between public http(s) addresses, and never more than a few times.
// A declined redirect delivers the redirect response itself, which surfaces as a non-2xx page.
private final class RedirectGuard: NSObject, URLSessionTaskDelegate {
    static let shared = RedirectGuard()
    private let lock = NSLock()
    private var counts: [Int: Int] = [:]

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        lock.lock()
        let count = (counts[task.taskIdentifier] ?? 0) + 1
        counts[task.taskIdentifier] = count
        lock.unlock()
        guard count <= FetchTool.maxRedirects, let url = request.url, FetchTool.allows(url) else {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        counts[task.taskIdentifier] = nil
        lock.unlock()
    }
}