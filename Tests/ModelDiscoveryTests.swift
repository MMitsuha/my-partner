import XCTest
@testable import Partner

private final class ModelListFixture: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertNil(request.httpBody)
        XCTAssertEqual(url.path, "/gateway/v1/models")
        let denied = request.value(forHTTPHeaderField: "Authorization") != "Bearer fixture"
        let response = HTTPURLResponse(url: url, statusCode: denied ? 401 : 200, httpVersion: nil,
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(#"{"data":[{"id":"z-chat"},{"id":" "},{"id":"z-chat"},{"id":" a-chat "}]}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

final class ModelDiscoveryTests: XCTestCase {
    func testDiscoveryBeforeChoosingAModel() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ModelListFixture.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let agent = ResponsesAgent(session: session)
        var form = Connection(base: " http://127.0.0.1:8080/gateway/v1/responses/ ", key: " fixture ")
        let models = try await agent.listModels(using: form)
        XCTAssertEqual(models, ["z-chat", "a-chat"])
        form.model = models[0]
        XCTAssertEqual(try form.endpoint().absoluteString, "http://127.0.0.1:8080/gateway/v1/responses")
        form.key = ""
        do {
            _ = try await agent.listModels(using: form)
            XCTFail("Expected the fixture to reject the missing key")
        } catch { XCTAssertTrue(error.localizedDescription.contains("401")) }
    }

    func testProviderOriginAndAddressValidation() throws {
        let secure = try Connection(base: "https://example.org/v1").serviceURL()
        XCTAssertTrue(try Connection(base: "https://EXAMPLE.org:443/path").serviceURL().hasSameProviderOrigin(as: secure))
        XCTAssertFalse(try Connection(base: "http://example.org/v1").serviceURL().hasSameProviderOrigin(as: secure))
        XCTAssertFalse(try Connection(base: "https://example.org:9443").serviceURL().hasSameProviderOrigin(as: secure))
        for base in ["http:///v1", "file:///test", "https://user:password@example.org", "http://host/v1?key=value"] {
            XCTAssertThrowsError(try Connection(base: base).serviceURL())
        }
    }

    func testSwitchingProtocolFromEquivalentOfficialURLsClearsTheOldKey() {
        let cases: [(ProviderAPI, String, ProviderAPI)] = [
            (.responses, "https://api.openai.com:443/v1", .anthropic),
            (.responses, "https://API.OPENAI.COM/v1/responses/", .anthropic),
            (.anthropic, "https://API.ANTHROPIC.COM:443/v1/messages", .responses)
        ]
        for (api, base, next) in cases {
            var connection = Connection(base: base, model: "old", key: "fixture", api: api)
            connection.switchAPI(to: next)
            XCTAssertEqual(connection.base, next.defaultBase, base)
            XCTAssertTrue(connection.key.isEmpty, base)
            XCTAssertTrue(connection.model.isEmpty, base)
        }
    }

    func testSwitchingProtocolKeepsCustomServiceAndKey() throws {
        for base in ["https://api.openai.com/custom/v1", "https://api.openai.com:8443/v1"] {
            var connection = Connection(base: base, model: "old", key: "gateway-key")
            connection.switchAPI(to: .anthropic)
            connection.model = "new"
            XCTAssertEqual(try connection.endpoint().absoluteString, base + "/messages")
            XCTAssertEqual(connection.key, "gateway-key")
        }
    }
}
