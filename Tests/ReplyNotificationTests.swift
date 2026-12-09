import XCTest
import Security
@testable import Partner

private final class ReplyFixtureProtocol: URLProtocol {
    static let replyText = "**回复**内容。"

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        do {
            let output: [Item] = [["type": "message", "content": [["type": "output_text", "text": Self.replyText]]]]
            let event: Item = ["type": "response.completed", "response": ["status": "completed", "output": output] as Item]
            let payload = try JSONSerialization.data(withJSONObject: event)
            let http = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil,
                                       headerFields: ["Content-Type": "text/event-stream"])!
            client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data("data: ".utf8) + payload + Data("\n\n".utf8))
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }
}

@MainActor
final class ReplyNotificationTests: XCTestCase {
    func testPreviewFlattensMarkdownAndTruncates() {
        XCTAssertEqual(ReplyNotifier.preview(of: "**重要** 的[链接](https://example.com)"), "重要 的链接")
        XCTAssertEqual(ReplyNotifier.preview(of: "# 标题\n- 项目\n> 引用"), "标题 项目 引用")
        XCTAssertEqual(ReplyNotifier.preview(of: "![图片](https://example.com/a.png)"), "图片")
        XCTAssertEqual(ReplyNotifier.preview(of: ""), "")
        let long = ReplyNotifier.preview(of: String(repeating: "回", count: ReplyNotifier.previewLimit + 100))
        XCTAssertEqual(long.count, ReplyNotifier.previewLimit + 1)
        XCTAssertTrue(long.hasSuffix("…"))
    }

    func testNotifierStaysQuietUntilEnabledAndPersistsTheChoice() async throws {
        let defaults = try makeDefaults()
        var scheduled: [(String, String)] = []
        var permissions = 0
        let notifier = ReplyNotifier(defaults: defaults, requestPermission: { permissions += 1 },
                                     schedule: { scheduled.append(($0, $1)) })
        notifier.post(title: "话题", body: "摘要")
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(scheduled.isEmpty)
        XCTAssertEqual(permissions, 0)

        notifier.isEnabled = true
        XCTAssertEqual(permissions, 1)
        notifier.post(title: "话题", body: "摘要")
        try await waitUntil { !scheduled.isEmpty }
        XCTAssertEqual(scheduled.first?.0, "话题")
        XCTAssertEqual(scheduled.first?.1, "摘要")
        XCTAssertTrue(ReplyNotifier(defaults: defaults).isEnabled)
    }

    func testReplyNotifiesWhenTheAppIsAway() async throws {
        let fixture = try makeFixture()
        defer { fixture.tearDown() }
        fixture.store.setAppActive(false)
        fixture.store.setDraft("测试消息")
        fixture.store.send()
        try await waitUntil { fixture.store.runningID == nil && fixture.store.current.messages.count == 2 }
        try await waitUntil { !fixture.log.entries.isEmpty }
        XCTAssertEqual(fixture.log.entries.first?.0, "测试消息")
        XCTAssertEqual(fixture.log.entries.first?.1, "回复内容。")
    }

    func testReplyNotifiesWhenTheUserSwitchedToAnotherChat() async throws {
        let fixture = try makeFixture()
        defer { fixture.tearDown() }
        let chatID = fixture.store.current.id
        fixture.store.setDraft("切换消息")
        fixture.store.send()
        // The store keeps the MainActor until its first await, so the switch happens
        // while the reply is still in flight.
        fixture.store.newChat()
        try await waitUntil { fixture.store.runningID == nil &&
            fixture.store.library.conversations.first { $0.id == chatID }?.messages.count == 2 }
        try await waitUntil { !fixture.log.entries.isEmpty }
        XCTAssertEqual(fixture.log.entries.first?.0, "切换消息")
        XCTAssertEqual(fixture.log.entries.first?.1, "回复内容。")
    }

    func testSilentWhileTheUserWatchesTheSameChat() async throws {
        let fixture = try makeFixture()
        defer { fixture.tearDown() }
        fixture.store.setDraft("测试消息")
        fixture.store.send()
        try await waitUntil { fixture.store.runningID == nil && fixture.store.current.messages.count == 2 }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(fixture.log.entries.isEmpty)
    }

    func testSilentWhileDisabledEvenWhenAway() async throws {
        let fixture = try makeFixture(enabled: false)
        defer { fixture.tearDown() }
        fixture.store.setAppActive(false)
        fixture.store.setDraft("测试消息")
        fixture.store.send()
        try await waitUntil { fixture.store.runningID == nil && fixture.store.current.messages.count == 2 }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(fixture.log.entries.isEmpty)
    }

    private final class DeliveryLog {
        var entries: [(String, String)] = []
    }

    private struct Fixture {
        let store: PartnerStore
        let log: DeliveryLog
        let credentials: CredentialStore
        let session: URLSession
        let folder: URL

        func tearDown() {
            try? FileManager.default.removeItem(at: folder)
            session.invalidateAndCancel()
            SecItemDelete([kSecClass as String: kSecClassGenericPassword,
                           kSecAttrService as String: "app.mypartner.native.connection",
                           kSecAttrAccount as String: credentials.account] as CFDictionary)
        }
    }

    private func makeFixture(enabled: Bool = true) throws -> Fixture {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "library.json")
        let credentials = CredentialStore(account: UUID().uuidString)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ReplyFixtureProtocol.self]
        let session = URLSession(configuration: config)
        let log = DeliveryLog()
        let notifier = ReplyNotifier(defaults: try makeDefaults(), requestPermission: {},
                                     schedule: { log.entries.append(($0, $1)) })
        notifier.isEnabled = enabled
        let store = PartnerStore(file: file, agent: ResponsesAgent(session: session), credentials: credentials,
                                 replyNotifier: notifier)
        try store.updateProviders {
            try $0.save(ModelProvider(connection: Connection(base: "https://fixture.invalid/v1", model: "fixture",
                                                             key: "fixture")))
        }
        return Fixture(store: store, log: log, credentials: credentials, session: session, folder: folder)
    }

    private func waitUntil(_ condition: () -> Bool, timeout: TimeInterval = 3) async throws {
        let deadline = ContinuousClock.now + .seconds(timeout)
        while !condition(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private func makeDefaults() throws -> UserDefaults {
        let suite = "Partner.ReplyNotificationTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return defaults
    }
}