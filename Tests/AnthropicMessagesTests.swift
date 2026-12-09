import XCTest
@testable import Partner

private final class AnthropicFixture: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        do {
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(request.value(forHTTPHeaderField: "x-api-key"), "test-key")
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            XCTAssertEqual(request.value(forHTTPHeaderField: "anthropic-version"), "2023-06-01")
            if request.httpMethod == "GET" {
                XCTAssertEqual(url.path, "/v1/models")
                let secondPage = url.query() == "after_id=model-a"
                try send(["data": [["id": secondPage ? "model-b" : "model-a"]], "has_more": !secondPage, "last_id": "model-a"])
                return
            }
            XCTAssertEqual(url.path, "/v1/messages")
            let data = try request.httpBody ?? XCTUnwrap(request.httpBodyStream).readBody()
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? Item)
            XCTAssertNil(body["store"])
            XCTAssertNil(body["input"])
            XCTAssertNotNil(body["max_tokens"] as? Int)
            let messages = try XCTUnwrap(body["messages"] as? [Item])
            if let results = messages.last?["content"] as? [Item] {
                let previous = try XCTUnwrap(messages.dropLast().last)
                XCTAssertEqual(previous["role"] as? String, "assistant")
                let calls = try XCTUnwrap(previous["content"] as? [Item])
                XCTAssertEqual(results.compactMap { $0["tool_use_id"] as? String }, calls.compactMap { $0["id"] as? String })
                XCTAssertEqual(messages.last?["role"] as? String, "user")
                XCTAssertTrue(results.allSatisfy { $0["type"] as? String == "tool_result" })
                if let thinking = calls.first(where: { $0["type"] as? String == "thinking" }) {
                    XCTAssertEqual(thinking["thinking"] as? String, "先核对工具。")
                    XCTAssertEqual(thinking["signature"] as? String, "fixture-signature")
                }
                let text = calls.first?["name"] as? String == "connection_probe"
                    ? try XCTUnwrap(results.first?["content"] as? String)
                    : "操作待确认"
                try send(["type": "message", "stop_reason": "end_turn", "content": [["type": "text", "text": text]]])
            } else if let tools = body["tools"] as? [Item] {
                let probe = tools.first?["name"] as? String == "connection_probe"
                if !probe { XCTAssertNotNil(body["system"]) }
                var events: [Item] = probe ? [] : [
                    ["type": "content_block_start", "index": 0, "content_block": ["type": "thinking", "thinking": ""]],
                    ["type": "content_block_delta", "index": 0, "delta": ["type": "thinking_delta", "thinking": "先核对工具。"]],
                    ["type": "content_block_delta", "index": 0, "delta": ["type": "signature_delta", "signature": "fixture-signature"]],
                    ["type": "content_block_stop", "index": 0]
                ]
                for (index, tool) in tools.enumerated() {
                    let index = probe ? index : index + 1
                    XCTAssertNotNil(tool["input_schema"] as? Item)
                    XCTAssertNil(tool["parameters"])
                    let name = try XCTUnwrap(tool["name"] as? String)
                    let block: Item = ["type": "tool_use", "id": "tool-\(index)", "name": name, "input": Item()]
                    events.append(["type": "content_block_start", "index": index, "content_block": block])
                    let fragments = probe ? ["{}"] : [#"{"title":"#, #""偏好","date":"2027-01-01T09:00:00+08:00"}"#]
                    for part in fragments {
                        events.append(["type": "content_block_delta", "index": index, "delta": ["type": "input_json_delta", "partial_json": part]])
                    }
                    events.append(["type": "content_block_stop", "index": index])
                }
                try stream(events, stop: "tool_use")
            } else {
                let title = body["system"] != nil
                if title { XCTAssertEqual(body["max_tokens"] as? Int, 256) }
                try stream([
                    ["type": "content_block_start", "index": 0, "content_block": ["type": "text", "text": ""]],
                    ["type": "content_block_delta", "index": 0, "delta": ["type": "text_delta", "text": title ? "旅行" : "O"]],
                    ["type": "content_block_delta", "index": 0, "delta": ["type": "text_delta", "text": title ? "随记" : "K"]],
                    ["type": "content_block_stop", "index": 0]
                ], stop: "end_turn")
            }
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }

    private func send(_ item: Item) throws {
        respond(try JSONSerialization.data(withJSONObject: item), mime: "application/json")
    }

    private func stream(_ blocks: [Item], stop: String) throws {
        let events: [Item] = [["type": "message_start", "message": ["type": "message", "content": []] as Item]]
            + blocks + [["type": "message_delta", "delta": ["stop_reason": stop]], ["type": "message_stop"]]
        var data = Data()
        for event in events {
            data += Data("data: ".utf8)
            data += try JSONSerialization.data(withJSONObject: event)
            data += Data("\n\n".utf8)
        }
        respond(data, mime: "text/event-stream")
    }

    private func respond(_ data: Data, mime: String) {
        let http = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": mime])!
        client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
}

final class AnthropicMessagesTests: XCTestCase {
    @MainActor func testDiscoveryProbeChatAndTitle() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [AnthropicFixture.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let agent = ResponsesAgent(session: session)
        let connection = Connection(base: "https://fixture.invalid/v1/messages", model: "model-a", key: "test-key", api: .anthropic)
        let ids = try await agent.listModels(using: connection)
        XCTAssertEqual(ids, ["model-a", "model-b"])
        var check = ConnectionCheck()
        try await agent.testConnection(connection) { check = $0 }
        XCTAssertTrue(check.receivedText && check.receivedStream && check.toolsCompleted)
        let chat = Conversation(messages: [Message(role: "user", text: "旅行计划")])
        var partials: [ReplyProgress] = []
        let reply = try await agent.reply(to: chat.messages, memories: [], using: connection,
                                        files: AttachmentFiles(directory: .temporaryDirectory)) { partials.append($0) }
        XCTAssertEqual(partials.first, ReplyProgress(reasoning: "先核对工具。"))
        XCTAssertEqual(reply.text, "操作待确认")
        XCTAssertEqual(reply.reasoning, "先核对工具。")
        XCTAssertEqual(reply.actions.map(\.kind), [.memory, .reminder, .localNotification])
        let title = try await agent.conversationTitle(for: chat, using: connection)
        XCTAssertEqual(title, "旅行随记")
    }

    func testDecodingExistingProvidersAndChangingProtocol() throws {
        let legacy = Data(#"{"base":"https://api.openai.com/v1","key":"old","model":"model-a"}"#.utf8)
        var connection = try JSONDecoder().decode(Connection.self, from: legacy)
        XCTAssertEqual(connection.api, .responses)
        connection.switchAPI(to: .anthropic)
        XCTAssertEqual(connection.base, "https://api.anthropic.com/v1")
        XCTAssertTrue(connection.key.isEmpty)
        XCTAssertTrue(connection.model.isEmpty)
        connection.base = "http://localhost:9000/gateway/v1/messages"
        connection.key = "gateway-key"
        connection.switchAPI(to: .responses)
        connection.model = "model-b"
        XCTAssertEqual(try connection.endpoint().path, "/gateway/v1/responses")
        XCTAssertEqual(connection.key, "gateway-key")
        connection.switchAPI(to: .anthropic)
        XCTAssertEqual(try JSONDecoder().decode(Connection.self, from: JSONEncoder().encode(connection)), connection)
    }
}
