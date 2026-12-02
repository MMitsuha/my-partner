import XCTest
import Security
@testable import Partner

private final class FixtureProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        do {
            let body: Data
            if let data = request.httpBody { body = data }
            else { body = try XCTUnwrap(request.httpBodyStream).readBody() }
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? Item)
            let input = try XCTUnwrap(json["input"] as? [Item])
            XCTAssertEqual(request.url?.path, "/v1/responses")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture")
            if json["tools"] == nil {
                XCTAssertEqual(json["store"] as? Bool, false)
                let excerpt = try XCTUnwrap(input.first?["content"] as? String)
                XCTAssertTrue(excerpt.contains("喜欢一锅做饭"))
                XCTAssertTrue(excerpt.contains("点一下"))
                XCTAssertFalse(excerpt.contains("只在记忆里"))
                let title = excerpt.contains("改聊午餐") ? "一锅午餐" : "一锅做饭的偏好"
                let output: [Item] = [["type": "message", "content": [["type": "output_text", "text": "“\(title)”"]]]]
                let http = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil,
                                           headerFields: ["Content-Type": "application/json"])!
                client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: try JSONSerialization.data(withJSONObject: ["output": output]))
                client?.urlProtocolDidFinishLoading(self)
                return
            }
            let isSecond = input.last?["type"] as? String == "function_call_output"
            let output: [Item]
            if isSecond {
                XCTAssertEqual(input.last?["call_id"] as? String, "tool-9")
                XCTAssertTrue(input.contains { $0["type"] as? String == "function_call" })
                output = [["type": "reasoning", "summary": [["type": "summary_text", "text": "说明如何确认。"]]],
                          ["type": "message", "content": [["type": "output_text", "text": "**点一下**就能记住。"]]]]
            } else {
                output = [["type": "reasoning", "summary": [["type": "summary_text", "text": "先准备偏好。"]]],
                          ["type": "message", "content": [["type": "output_text", "text": "一锅饭可以这样做。"]]],
                          ["type": "function_call", "name": "propose_memory", "call_id": "tool-9",
                           "arguments": #"{"title":"喜欢一锅做饭"}"#]]
            }
            let event: Item = ["type": "response.completed", "response": ["status": "completed", "output": output] as Item]
            let payload = try JSONSerialization.data(withJSONObject: event)
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil,
                                           headerFields: ["Content-Type": "text/event-stream"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            if isSecond {
                let reasoning = try JSONSerialization.data(withJSONObject: [
                    "type": "response.reasoning_summary_text.delta", "output_index": 0, "summary_index": 0,
                    "delta": "说明如何确认。"
                ] as Item)
                client?.urlProtocol(self, didLoad: Data("data: ".utf8) + reasoning + Data("\n\n".utf8))
                for delta in ["**点一下", "**就能记住。"] {
                    let event = try JSONSerialization.data(withJSONObject: ["type": "response.output_text.delta", "delta": delta])
                    client?.urlProtocol(self, didLoad: Data("data: ".utf8) + event + Data("\n\n".utf8))
                }
            }
            client?.urlProtocol(self, didLoad: Data("data: ".utf8) + payload + Data("\n\n".utf8))
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
}

extension InputStream {
    func readBody() throws -> Data {
        open()
        defer { close() }
        var result = Data()
        var buffer = [UInt8](repeating: 0, count: 2048)
        while true {
            let count = read(&buffer, maxLength: buffer.count)
            guard count >= 0 else { throw PartnerError("测试请求体读取失败") }
            if count == 0 { return result }
            result.append(contentsOf: buffer.prefix(count))
        }
    }
}

private final class ConnectionProbeProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        do {
            let url = try XCTUnwrap(request.url)
            let data = try request.httpBody ?? XCTUnwrap(request.httpBodyStream).readBody()
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? Item)
            let input = try XCTUnwrap(body["input"] as? [Item])
            let mode = body["model"] as? String
            let streaming = mode == "stream"
            XCTAssertEqual(url.absoluteString, "https://example.invalid/v1/responses")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test-key")
            XCTAssertEqual(body["store"] as? Bool, false)
            XCTAssertEqual(body["stream"] as? Bool, true)
            var output: [Item] = [["type": "message", "content": [["type": "output_text", "text": "OK"]]]]
            if body["tools"] == nil {
                XCTAssertEqual(input.count, 1)
                XCTAssertNil(body["instructions"])
            } else if input.last?["type"] as? String == "function_call_output" {
                XCTAssertEqual(input.last?["call_id"] as? String, "probe-id")
                let result = try XCTUnwrap(input.last?["output"] as? String)
                if mode != "ignores-result" {
                    output = [["type": "message", "content": [["type": "output_text", "text": result]]]]
                }
                if mode == "calls-again" {
                    output.append(["type": "function_call", "name": "connection_probe", "call_id": "second-probe", "arguments": "{}"])
                }
            } else if mode != "no-tools" {
                let tools = try XCTUnwrap(body["tools"] as? [Item])
                XCTAssertEqual(tools.compactMap { $0["name"] as? String }, ["connection_probe"])
                output = [["type": "function_call", "name": "connection_probe", "call_id": "probe-id", "arguments": "{}"]]
            }
            let response: Item = ["status": "completed", "output": output]
            let http = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: mode == "denied" ? 401 : 200,
                httpVersion: nil, headerFields: ["Content-Type": streaming ? "text/event-stream" : "application/json"]))
            client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
            if streaming {
                let event: Item = ["type": "response.completed", "response": response]
                let payload = try JSONSerialization.data(withJSONObject: event)
                client?.urlProtocol(self, didLoad: Data("data: {\"type\":\"response.output_text.delta\",\"delta\":\"OK\"}\n\ndata: ".utf8) + payload + Data("\n\n".utf8))
            } else {
                client?.urlProtocol(self, didLoad: try JSONSerialization.data(withJSONObject: response))
            }
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
}

final class PartnerTests: XCTestCase {
    @MainActor
    func testTitlesFollowTheirConversationAfterRetryAndTopicChange() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "library.json")
        let chat = Conversation(title: "临时标题", messages: [Message(role: "user", text: "记住我喜欢一锅做饭")])
        let library = Library(conversations: [chat], memories: [Memory(id: UUID(), text: "只在记忆里")], selectedID: chat.id)
        try JSONEncoder().encode(library).write(to: file)

        let credentials = CredentialStore(account: UUID().uuidString)
        defer {
            SecItemDelete([kSecClass as String: kSecClassGenericPassword,
                           kSecAttrService as String: "app.mypartner.native.connection",
                           kSecAttrAccount as String: credentials.account] as CFDictionary)
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FixtureProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let store = PartnerStore(file: file, agent: ResponsesAgent(session: session), credentials: credentials)
        try store.updateProviders { try $0.save(ModelProvider(connection: Connection(base: "https://fixture.invalid/v1", model: "fixture", key: "fixture"))) }

        func waitForTitle(_ title: String) async throws {
            let deadline = ContinuousClock.now + .seconds(3)
            while store.library.conversations.first(where: { $0.id == chat.id })?.title != title, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertEqual(store.library.conversations.first(where: { $0.id == chat.id })?.title, title)
        }
        store.send(retry: true)
        store.newChat()
        try await waitForTitle("一锅做饭的偏好")
        XCTAssertEqual(store.current.title, String(localized: "新的话题"))
        store.select(chat.id)
        store.setDraft("改聊午餐吧")
        store.send()
        try await waitForTitle("一锅午餐")
        let restored = PartnerStore(file: file, credentials: credentials)
        XCTAssertEqual(restored.current.title, "一锅午餐")
        XCTAssertEqual(restored.current.messages.map(\.role), ["user", "assistant", "user", "assistant"])
    }
    func testLegacyConnectionAndProviderSelectionSurviveKeychainReloads() throws {
        let account = UUID().uuidString
        let credentials = CredentialStore(account: account)
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: "app.mypartner.native.connection",
                                    kSecAttrAccount as String: account]
        defer { SecItemDelete(query as CFDictionary) }
        let legacy = Connection(model: "first-model", key: "first-fixture")
        var entry = query
        entry[kSecValueData as String] = try JSONEncoder().encode(legacy)
        XCTAssertEqual(SecItemAdd(entry as CFDictionary, nil), errSecSuccess)
        var catalog = try credentials.load()
        let first = try XCTUnwrap(catalog.active)
        XCTAssertEqual(first.connection, legacy)
        XCTAssertEqual(try credentials.load().active?.id, first.id)

        var second = ModelProvider(name: "Personal", connection: .init(base: "https://example.invalid/v1",
                                                                        model: "second-model", key: "second-fixture"))
        try catalog.save(second)
        XCTAssertEqual(catalog.active?.id, first.id)
        catalog.selectedID = second.id
        second.name = "Studio"
        try catalog.save(second)
        try credentials.save(catalog)
        catalog = try credentials.load()
        XCTAssertEqual(catalog.profiles.count, 2)
        XCTAssertEqual(catalog.active, second)
        catalog.remove(second.id)
        XCTAssertEqual(catalog.active, first)
        catalog.remove(first.id)
        try credentials.save(catalog)
        XCTAssertNil(try credentials.load().active)
    }
    @MainActor
    func testUnsavedConnectionReportsProviderCapabilities() async {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ConnectionProbeProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        for model in ["stream", "json", "no-tools", "ignores-result", "calls-again", "denied"] {
            let connection = Connection(base: " https://example.invalid/v1 ", model: " \(model) ", key: " test-key ")
            var result = ConnectionCheck()
            do {
                try await ResponsesAgent(session: session).testConnection(connection) { result = $0 }
                XCTAssertTrue(["stream", "json"].contains(model))
                XCTAssertTrue(result.toolsCompleted)
            } catch {
                switch model {
                case "denied": XCTAssertTrue(error.localizedDescription.contains("401"))
                case "no-tools": XCTAssertEqual(error.localizedDescription, String(localized: "模型未返回预期的测试工具调用。"))
                case "ignores-result", "calls-again": XCTAssertEqual(error.localizedDescription, String(localized: "模型未在最终回复中确认测试工具的结果。"))
                default: XCTFail(error.localizedDescription)
                }
                XCTAssertFalse(result.toolsCompleted)
            }
            XCTAssertEqual(result.receivedText, model != "denied")
            XCTAssertEqual(result.receivedStream, model == "stream")
        }
    }
    @MainActor
    func testResponsesToolRoundTripAndMemoryPersistence() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FixtureProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        var partials: [ReplyProgress] = []
        let reply = try await ResponsesAgent(session: session).reply(to: [.init(role: "user", text: "记住我喜欢一锅做饭")],
            memories: [], using: Connection(base: "https://fixture.invalid/v1", model: "fixture", key: "fixture"),
            files: AttachmentFiles(directory: .temporaryDirectory)) { partials.append($0) }
        XCTAssertEqual(partials.map(\.text), ["一锅饭可以这样做。", "一锅饭可以这样做。", "一锅饭可以这样做。\n\n**点一下", "一锅饭可以这样做。\n\n**点一下**就能记住。"])
        XCTAssertEqual(partials.map(\.reasoning), ["先准备偏好。", "先准备偏好。\n\n说明如何确认。", "先准备偏好。\n\n说明如何确认。", "先准备偏好。\n\n说明如何确认。"])
        XCTAssertEqual(reply.text, partials.last?.text)
        XCTAssertEqual(reply.reasoning, "先准备偏好。\n\n说明如何确认。")
        let restoredMessage = try JSONDecoder().decode(Message.self, from: JSONEncoder().encode(reply))
        XCTAssertEqual(restoredMessage.reasoning, reply.reasoning)
        XCTAssertEqual(restoredMessage.context, reply.text + "\n[memory pending] 喜欢一锅做饭")
        XCTAssertTrue(ReplyMarkdown.content(for: reply.text).renderHTML().contains("<strong>点一下</strong>"))
        let action = try XCTUnwrap(reply.actions.first)
        XCTAssertEqual(action.decision, .pending)
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "library.json")
        let chat = Conversation(messages: [reply])
        try JSONEncoder().encode(Library(conversations: [chat], selectedID: chat.id)).write(to: file)
        let store = PartnerStore(file: file)
        await store.decide(action, messageID: reply.id, save: true)
        await store.decide(action, messageID: reply.id, save: true)
        let restored = PartnerStore(file: file)
        XCTAssertEqual(restored.library.memories.map(\.text), ["喜欢一锅做饭"])
        restored.forget(action.id)
        XCTAssertTrue(PartnerStore(file: file).library.memories.isEmpty)
    }

    @MainActor
    func testExampleProducesPendingReminderAndDismissalSurvivesRestart() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let store = PartnerStore(file: file)
        store.openExample()
        store.chooseExample(.challenges)
        store.chooseExample(.reminder)
        XCTAssertEqual(store.current.title, String(localized: "周六带相机的提醒 · 示例"))
        let exampleID = store.current.id
        store.newChat()
        store.openExample()
        XCTAssertEqual(store.current.id, exampleID)
        let reply = try XCTUnwrap(store.current.messages.last)
        let action = try XCTUnwrap(reply.actions.first)
        XCTAssertEqual(action.kind, .reminder)
        XCTAssertGreaterThan(try XCTUnwrap(action.date), .now)
        await store.decide(action, messageID: reply.id, save: false)
        XCTAssertEqual(PartnerStore(file: file).current.messages.last?.actions.first?.decision, .dismissed)
    }

    @MainActor
    func testLegacyChineseExampleCanContinueInCurrentLanguage() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let first = Message(role: "user", text: "好久没碰相机了。周末想出去走走，顺便把那卷胶片拍完。")
        let introduction = Message(role: "assistant", text: "要不要给这卷胶片起个题目？")
        let chat = Conversation(title: "周末，带相机出门 · 示例", messages: [first, introduction])
        try JSONEncoder().encode(Library(conversations: [chat], selectedID: chat.id)).write(to: file)

        let store = PartnerStore(file: file)
        store.openExample()
        XCTAssertEqual(store.current.id, chat.id)
        XCTAssertEqual(store.exampleChoices, [.challenges, .chat])
        store.chooseExample(.challenges)
        XCTAssertEqual(store.exampleChoices, [.reminder])
        XCTAssertEqual(store.current.messages.first?.text, first.text)
    }

    func testInvalidToolArgumentsAndProviderAddress() {
        XCTAssertThrowsError(try ResponsesAgent.runTool(name: "propose_reminder", arguments: #"{"title":"带相机","date":"周六"}"#))
        XCTAssertThrowsError(try Connection(base: "ftp://example.com", model: "model").endpoint())
    }
}
