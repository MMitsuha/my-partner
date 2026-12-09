import XCTest
@testable import Partner

final class CustomPromptTests: XCTestCase {
    private let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    private var file: URL { folder.appending(path: "library.json") }

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: folder)
        PromptEndpoint.expectedMarker = nil
    }

    @MainActor func testCustomPromptRoundTripsThroughTheLibraryFile() throws {
        let store = openStore()
        store.setCustomPrompt("Be concise.")
        store.flushDraft()
        XCTAssertEqual(try saved().customPrompt, "Be concise.")
        XCTAssertEqual(openStore().library.customPrompt, "Be concise.")

        store.setCustomPrompt("")
        store.flushDraft()
        XCTAssertNil(try saved().customPrompt)
        XCTAssertNil(openStore().library.customPrompt)
    }

    @MainActor func testCustomPromptSavesAfterAShortPauseWithoutFlush() async throws {
        let store = openStore()
        store.setCustomPrompt("Delayed.")
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        try await Task.sleep(for: .milliseconds(900))
        XCTAssertEqual(store.library.customPrompt, "Delayed.")
        XCTAssertEqual(try Self.decode(Library.self, from: file).customPrompt, "Delayed.")
    }

    @MainActor func testLibrariesSavedBeforeCustomPromptsStillOpen() throws {
        let legacy = #"{"conversations":[{"id":"\#(UUID())","title":"旧话题","messages":[],"draft":""}],"memories":[]}"#
        try Data(legacy.utf8).write(to: file)
        let store = openStore()
        XCTAssertNil(store.libraryLoadError)
        XCTAssertNil(store.library.customPrompt)
        XCTAssertEqual(store.current.title, "旧话题")
    }

    @MainActor func testReplyIncludesTheCustomPromptOnlyWhenItHasContent() async throws {
        PromptEndpoint.expectedMarker = nil
        _ = try await reply(api: .responses, customPrompt: nil)
        _ = try await reply(api: .anthropic, customPrompt: "   \n  ")

        PromptEndpoint.expectedMarker = "ZEBRA-42"
        let message = try await reply(api: .responses, customPrompt: "Follow ZEBRA-42.")
        XCTAssertTrue(message.text.contains("Done"))
        _ = try await reply(api: .anthropic, customPrompt: "Follow ZEBRA-42.")
    }

    @MainActor private func openStore() -> PartnerStore {
        PartnerStore(file: file, credentials: CredentialStore(account: UUID().uuidString))
    }

    @MainActor private func saved() throws -> Library {
        try Self.decode(Library.self, from: file)
    }

    private static func decode<T: Decodable>(_ type: T.Type, from url: URL) throws -> T {
        try JSONDecoder().decode(type, from: Data(contentsOf: url))
    }

    @MainActor private func reply(api: ProviderAPI, customPrompt: String?) async throws -> Message {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [PromptEndpoint.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let connection = Connection(base: "https://prompt-fixture.invalid/v1", model: "fixture", key: "test-key", api: api)
        return try await ResponsesAgent(session: session).reply(
            to: [Message(role: "user", text: "Hi")], memories: [], using: connection,
            files: AttachmentFiles(directory: .temporaryDirectory), customPrompt: customPrompt
        ) { _ in }
    }
}

private final class PromptEndpoint: URLProtocol {
    static var expectedMarker: String?

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "prompt-fixture.invalid" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        do {
            let url = try XCTUnwrap(request.url)
            let anthropic = url.path == "/v1/messages"
            let data = try request.httpBody ?? XCTUnwrap(request.httpBodyStream).readBody()
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? Item)
            let instructions = try XCTUnwrap(body[anthropic ? "system" : "instructions"] as? String)
            XCTAssertTrue(instructions.contains("你叫 Partner"))
            if let marker = Self.expectedMarker {
                XCTAssertTrue(instructions.contains(marker))
                XCTAssertTrue(instructions.contains("用户自定义提示："))
            } else {
                XCTAssertFalse(instructions.contains("ZEBRA-42"))
                XCTAssertFalse(instructions.contains("用户自定义提示："))
            }
            let response: Item = anthropic
                ? ["type": "message", "content": [["type": "text", "text": "Done"]]]
                : ["output": [["type": "message", "content": [["type": "output_text", "text": "Done"]]]]]
            let payload = try JSONSerialization.data(withJSONObject: response)
            let http = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                                     headerFields: ["Content-Type": "application/json"]))
            client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: payload)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }
}