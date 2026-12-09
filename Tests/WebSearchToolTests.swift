import XCTest
@testable import Partner

@MainActor
final class WebSearchToolTests: XCTestCase {
    func testWebSearchParsesBothProvidersAndValidatesInput() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SearchFixture.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        var stored: [WebSearchTool.Settings] = []
        let tool = WebSearchTool(session: session, load: { WebSearchTool.Settings() }, persist: { stored.append($0) })

        XCTAssertFalse(tool.isConfigured)
        do {
            _ = try await tool.run(arguments: #"{"query":"上海"}"#)
            XCTFail("An unconfigured search must fail")
        } catch { XCTAssertTrue(error is PartnerError) }

        try tool.setSettings(.init(provider: .brave, key: " test-key "))
        XCTAssertEqual(stored.last?.key, "test-key")
        XCTAssertTrue(tool.isConfigured)
        do { try tool.setSettings(.init(key: "has space")); XCTFail("A key with spaces must fail") }
        catch { XCTAssertTrue(error is PartnerError) }
        XCTAssertEqual(stored.count, 1)

        let braveResult = try await tool.run(arguments: #"{"query":"上海天气"}"#)
        let brave = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(braveResult.utf8)) as? Item)
        let results = try XCTUnwrap(brave["results"] as? [Item])
        XCTAssertEqual(results.count, 2)
        XCTAssertEqual(results.first?["title"] as? String, "Brave One")
        XCTAssertEqual(results.first?["url"] as? String, "https://one.example")
        XCTAssertEqual(results.first?["snippet"] as? String, "first hit")
        XCTAssertTrue(results.last?["snippet"] is NSNull)
        XCTAssertEqual(SearchFixture.lastQuery, "上海天气")
        XCTAssertEqual(SearchFixture.lastCount, "5")

        do { _ = try await tool.run(arguments: #"{"query":"x","count":99}"#); XCTFail() }
        catch { XCTAssertTrue(error is PartnerError) }
        do { _ = try await tool.run(arguments: #"{"query":"  "}"#); XCTFail() }
        catch { XCTAssertTrue(error is PartnerError) }
        do { _ = try await tool.run(arguments: #"{"query":"x","extra":1}"#); XCTFail() }
        catch { XCTAssertTrue(error is PartnerError) }

        for query in ["unauthorized", "garbage"] {
            do {
                _ = try await tool.run(arguments: #"{"query":"\#(query)"}"#)
                XCTFail("Expected \(query) to fail")
            } catch { XCTAssertTrue(error is PartnerError) }
        }

        try tool.setSettings(.init(provider: .tavily, key: "tvly-key"))
        let tavilyResult = try await tool.run(arguments: #"{"query":"上海天气","count":3}"#)
        let tavily = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(tavilyResult.utf8)) as? Item)
        let tavilyResults = try XCTUnwrap(tavily["results"] as? [Item])
        XCTAssertEqual(tavilyResults.count, 1)
        XCTAssertEqual(tavilyResults.first?["title"] as? String, "Tavily One")
        XCTAssertEqual(tavilyResults.first?["snippet"] as? String, "tavily snippet")
        XCTAssertEqual(SearchFixture.lastAuthorization, "Bearer tvly-key")
        XCTAssertEqual(SearchFixture.lastMaxResults, 3)

        try tool.setSettings(.init(provider: .tavily, key: ""))
        XCTAssertFalse(tool.isConfigured)
    }
}

private final class SearchFixture: URLProtocol {
    static var lastQuery: String?
    static var lastCount: String?
    static var lastAuthorization: String?
    static var lastMaxResults: Int?

    override class func canInit(with request: URLRequest) -> Bool {
        guard let host = request.url?.host else { return false }
        return host == "api.search.brave.com" || host == "api.tavily.com"
    }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        do {
            guard let url = request.url else { throw URLError(.badURL) }
            let body: Data
            let status: Int
            switch url.host {
            case "api.search.brave.com":
                XCTAssertEqual(url.path, "/res/v1/web/search")
                let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
                let items = components.queryItems ?? []
                Self.lastQuery = items.first { $0.name == "q" }?.value
                Self.lastCount = items.first { $0.name == "count" }?.value
                Self.lastAuthorization = nil
                XCTAssertEqual(request.value(forHTTPHeaderField: "X-Subscription-Key"), "test-key")
                switch Self.lastQuery {
                case "unauthorized": (status, body) = (401, Data())
                case "garbage": (status, body) = (200, Data("not json".utf8))
                default:
                    (status, body) = (200, Data(#"{"web":{"results":[{"title":"Brave One","url":"https://one.example","description":"first hit"},{"title":"Brave Two","url":"https://two.example"}]}}"#.utf8))
                }
            case "api.tavily.com":
                XCTAssertEqual(request.httpMethod, "POST")
                let authorization = try XCTUnwrap(request.value(forHTTPHeaderField: "Authorization"))
                Self.lastAuthorization = authorization
                let payload = try XCTUnwrap(JSONSerialization.jsonObject(with:
                    request.httpBody ?? XCTUnwrap(request.httpBodyStream).readBody()) as? Item)
                Self.lastQuery = payload["query"] as? String
                Self.lastMaxResults = payload["max_results"] as? Int
                (status, body) = (200, Data(#"{"results":[{"title":"Tavily One","url":"https://t.example","content":"tavily snippet"}]}"#.utf8))
            default:
                throw URLError(.badURL)
            }
            guard let http = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil,
                                             headerFields: ["Content-Type": "application/json"]) else {
                throw URLError(.badServerResponse)
            }
            client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
            if !body.isEmpty { client?.urlProtocol(self, didLoad: body) }
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }
}