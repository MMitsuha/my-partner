import XCTest
@testable import Partner

@MainActor
final class FetchToolTests: XCTestCase {
    func testFetchReturnsPageMetadataAndTextContent() async throws {
        let tool = try makeTool()
        let page = try await fetchPage(tool, "/hello")
        XCTAssertEqual(page["status"] as? Int, 200)
        XCTAssertEqual(page["contentType"] as? String, "text/html")
        XCTAssertEqual(page["content"] as? String, "<html><body>Hello fetch</body></html>")
        XCTAssertEqual(page["truncated"] as? Bool, false)
        XCTAssertEqual(page["byteCount"] as? Int, 37)
        XCTAssertEqual(page["url"] as? String, "https://fetch-page-fixture.invalid/hello")
    }

    func testFetchTruncatesLongTextPages() async throws {
        let tool = try makeTool()
        let page = try await fetchPage(tool, "/long")
        XCTAssertEqual(page["truncated"] as? Bool, true)
        XCTAssertEqual((page["content"] as? String)?.count, FetchTool.maxCharacters)
    }

    func testFetchOmitsContentForBinaryAndErrorStatuses() async throws {
        let tool = try makeTool()
        let binary = try await fetchPage(tool, "/binary")
        XCTAssertEqual(binary["status"] as? Int, 200)
        XCTAssertEqual(binary["contentType"] as? String, "image/png")
        XCTAssertNil(binary["content"])
        let missing = try await fetchPage(tool, "/missing")
        XCTAssertEqual(missing["status"] as? Int, 404)
        XCTAssertNil(missing["content"])
    }

    func testFetchStopsWhenThePageExceedsTheSizeLimit() async throws {
        let tool = FetchTool(defaults: try makeDefaults(), session: makeSession(), maxBytes: 4096)
        tool.isEnabled = true
        do {
            _ = try await tool.run(arguments: #"{"url":"https://fetch-page-fixture.invalid/big"}"#)
            XCTFail("Expected an oversized page to fail")
        } catch { XCTAssertTrue(error is PartnerError) }
    }

    func testFetchRequiresTheSettingAndValidArguments() async throws {
        let disabled = try makeTool(enabled: false)
        for arguments in [#"{"url":"https://fetch-page-fixture.invalid/hello"}"#, "{}", "not json",
                          #"{"url":42}"#, #"{"url":"https://fetch-page-fixture.invalid/hello","extra":1}"#] {
            do {
                _ = try await disabled.run(arguments: arguments)
                XCTFail("Expected a disabled or invalid fetch to fail")
            } catch { XCTAssertTrue(error is PartnerError) }
        }

        let tool = try makeTool()
        for arguments in ["{}", "not json", #"{"url":42}"#,
                          #"{"url":"https://fetch-page-fixture.invalid/hello","extra":1}"#] {
            do {
                _ = try await tool.run(arguments: arguments)
                XCTFail("Expected invalid arguments to fail")
            } catch { XCTAssertTrue(error is PartnerError) }
        }
    }

    func testOnlyPublicHTTPAddressesAreAllowed() {
        for raw in ["https://example.com/page", "http://example.com", "https://example.com:8443/a?b=c#d",
                    "HTTP://EXAMPLE.COM/Upper"] {
            XCTAssertNotNil(FetchTool.publicURL(raw), raw)
        }
        for raw in ["file:///etc/hosts", "ftp://example.com/x", "javascript:alert(1)", "data:text/html,hi",
                    "http://localhost/x", "http://printer.local/y", "http://router.internal/",
                    "http://127.0.0.1/", "http://127.1.2.3/", "http://10.1.2.3/", "http://172.16.0.1/",
                    "http://172.31.255.1/", "http://192.168.0.1/", "http://169.254.1.1/", "http://100.64.0.1/",
                    "http://0.0.0.0/", "http://224.0.0.1/", "http://240.0.0.1/",
                    "http://[::1]/", "http://[fe80::1]/", "http://[fc00::1]/", "http://[ff02::1]/",
                    "http://[::ffff:127.0.0.1]/", "http://[::]/",
                    "https://user:pass@example.com/", "https:///nohost", "not a url", ""] {
            XCTAssertNil(FetchTool.publicURL(raw), raw)
        }
    }

    func testFetchBlocksRedirectsToLocalAddresses() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CatchAllFixture.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let tool = FetchTool(defaults: try makeDefaults(), session: session)
        tool.isEnabled = true
        // The redirect leaves for a loopback address. Either the redirect is declined and surfaces
        // as its 302 response, or the fetch fails; the loopback target must never be fetched.
        do {
            let result = try await tool.run(arguments: #"{"url":"https://any.example.invalid/sneaky"}"#)
            let page = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(result.utf8)) as? Item)
            XCTAssertEqual(page["status"] as? Int, 302)
            XCTAssertNil(page["content"])
        } catch {
            XCTAssertTrue(error is PartnerError)
        }
    }

    func testFetchToolIsAdvertisedOnlyWhenEnabledForBothProviders() async throws {
        for api in [ProviderAPI.responses, .anthropic] {
            let fetch = FetchTool(defaults: try makeDefaults(), session: makeSession())
            fetch.isEnabled = false
            let disabled = try await reply("fetch-disabled", api: api, fetch: fetch)
            XCTAssertTrue(disabled.text.contains("Done"))

            fetch.isEnabled = true
            let message = try await reply("fetch", api: api, fetch: fetch)
            XCTAssertTrue(message.text.contains("Done"))
            XCTAssertTrue(message.actions.isEmpty)
        }
    }

    private func fetchPage(_ tool: FetchTool, _ path: String) async throws -> Item {
        let result = try await tool.run(arguments: #"{"url":"https://fetch-page-fixture.invalid\#(path)"}"#)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(result.utf8)) as? Item)
    }

    private func makeDefaults() throws -> UserDefaults {
        let suite = "Partner.FetchToolTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return defaults
    }

    private func makeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FetchFixture.self]
        let session = URLSession(configuration: config)
        addTeardownBlock { session.invalidateAndCancel() }
        return session
    }

    private func makeTool(enabled: Bool = true) throws -> FetchTool {
        let tool = FetchTool(defaults: try makeDefaults(), session: makeSession())
        tool.isEnabled = enabled
        return tool
    }

    @MainActor private func reply(_ prompt: String, api: ProviderAPI, fetch: FetchTool?) async throws -> Message {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FetchFixture.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let connection = Connection(base: "https://fetch-tool-fixture.invalid/v1", model: "fixture", key: "test-key", api: api)
        return try await ResponsesAgent(session: session).reply(
            to: [Message(role: "user", text: prompt)], memories: [], using: connection,
            files: AttachmentFiles(directory: .temporaryDirectory), fetchTool: fetch
        ) { _ in }
    }
}

/// Serves the mocked model provider and the mocked web pages in one place.
private final class FetchFixture: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool {
        guard let host = request.url?.host else { return false }
        return host == "fetch-tool-fixture.invalid" || host == "fetch-page-fixture.invalid"
    }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        do {
            guard let url = request.url else { throw URLError(.badURL) }
            if url.host == "fetch-page-fixture.invalid" {
                try servePage(url)
            } else {
                try serveProvider(url)
            }
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    private func servePage(_ url: URL) throws {
        switch url.path {
        case "/hello":
            deliver(url, 200, ["Content-Type": "text/html; charset=utf-8"],
                    Data("<html><body>Hello fetch</body></html>".utf8))
        case "/long":
            deliver(url, 200, ["Content-Type": "text/plain"],
                    Data(String(repeating: "a", count: FetchTool.maxCharacters + 10).utf8))
        case "/binary":
            deliver(url, 200, ["Content-Type": "image/png"],
                    Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]))
        case "/missing":
            deliver(url, 404, ["Content-Type": "text/html"], Data("not found".utf8))
        case "/big":
            deliver(url, 200, ["Content-Type": "text/plain"], Data(repeating: 0x61, count: 8192))
        default:
            deliver(url, 404, ["Content-Type": "text/plain"], Data())
        }
    }

    private func serveProvider(_ url: URL) throws {
        let anthropic = url.path == "/v1/messages"
        let data = try request.httpBody ?? XCTUnwrap(request.httpBodyStream).readBody()
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? Item)
        let input = try XCTUnwrap(body[anthropic ? "messages" : "input"] as? [Item])
        let prompt = try XCTUnwrap(input.first?["content"] as? String)
        let definitions = try XCTUnwrap(body["tools"] as? [Item])
        let tools = definitions.compactMap { $0["name"] as? String }
        XCTAssertEqual(tools.contains("fetch_url"), prompt == "fetch")
        if prompt == "fetch", let definition = definitions.first(where: { $0["name"] as? String == "fetch_url" }) {
            let schema = try XCTUnwrap(definition[anthropic ? "input_schema" : "parameters"] as? Item)
            XCTAssertEqual(schema["required"] as? [String], ["url"])
        }

        let response: Item
        if input.count == 1 {
            response = try toolCall(anthropic: anthropic)
        } else {
            let result = anthropic ? (input.last?["content"] as? [Item])?.first : input.last
            let output = try XCTUnwrap(result?[anthropic ? "content" : "output"] as? String)
            if prompt == "fetch-disabled" {
                XCTAssertTrue(output.hasPrefix("Tool error:"))
            } else {
                let page = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(output.utf8)) as? Item)
                XCTAssertEqual(page["status"] as? Int, 200)
                XCTAssertEqual(page["content"] as? String, "<html><body>Hello fetch</body></html>")
            }
            response = anthropic
                ? ["type": "message", "content": [["type": "text", "text": "Done"]]]
                : ["output": [["type": "message", "content": [["type": "output_text", "text": "Done"]]]]]
        }
        let payload = try JSONSerialization.data(withJSONObject: response)
        deliver(url, 200, ["Content-Type": "application/json"], payload)
    }

    private func toolCall(anthropic: Bool) throws -> Item {
        let arguments: Item = ["url": "https://fetch-page-fixture.invalid/hello"]
        if anthropic {
            return ["type": "message", "content": [["type": "tool_use", "id": "fetch-tool", "name": "fetch_url",
                                                    "input": arguments] as Item]]
        }
        let json = try JSONSerialization.data(withJSONObject: arguments)
        return ["output": [["type": "function_call", "call_id": "fetch-tool", "name": "fetch_url",
                            "arguments": String(decoding: json, as: UTF8.self)]]]
    }

    private func deliver(_ url: URL, _ status: Int, _ headers: [String: String], _ body: Data) {
        guard let http = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers) else { return }
        client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
        if !body.isEmpty { client?.urlProtocol(self, didLoad: body) }
        client?.urlProtocolDidFinishLoading(self)
    }
}

/// Answers every request, so a redirect that escapes the guard becomes observable.
private final class CatchAllFixture: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool {
        guard let scheme = request.url?.scheme?.lowercased() else { return false }
        return scheme == "http" || scheme == "https"
    }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        do {
            guard let url = request.url else { throw URLError(.badURL) }
            if url.path == "/sneaky" {
                deliver(url, 302, ["Location": "http://127.0.0.1:1/leaked"], Data())
            } else {
                deliver(url, 200, ["Content-Type": "text/plain"], Data("SHOULD NOT BE REACHED".utf8))
            }
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    private func deliver(_ url: URL, _ status: Int, _ headers: [String: String], _ body: Data) {
        guard let http = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers) else { return }
        client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
        if !body.isEmpty { client?.urlProtocol(self, didLoad: body) }
        client?.urlProtocolDidFinishLoading(self)
    }
}