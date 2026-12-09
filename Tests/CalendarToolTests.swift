import XCTest
@testable import Partner

final class CalendarToolTests: XCTestCase {
    @MainActor func testCalendarToolAdvertisesAndReturnsEventsInBothProtocols() async throws {
        for api in [ProviderAPI.responses, .anthropic] {
            var queried = false
            let tool = try makeTool {
                queried = true
                XCTAssertEqual($0, ISO8601DateFormatter().date(from: "2026-12-02T00:00:00+08:00"))
                XCTAssertEqual($1, ISO8601DateFormatter().date(from: "2026-12-03T00:00:00+08:00"))
                return [
                    .init(title: "Fixture appointment", start: $0, end: $0.addingTimeInterval(3600),
                          isAllDay: false, calendarName: "工作", identifier: "fixture-event-1"),
                    .init(title: "Fixture appointment", start: $0.addingTimeInterval(3600),
                          end: $0.addingTimeInterval(7200), isAllDay: false, calendarName: "个人",
                          identifier: "fixture-event-2")
                ]
            }
            XCTAssertFalse(tool.isEnabled)
            tool.isEnabled = true
            let reply = try await requestReply("enabled", api: api, tool: tool)
            XCTAssertTrue(queried)
            XCTAssertEqual(reply.text, "Calendar response")
            XCTAssertTrue(reply.actions.isEmpty)
        }
    }

    @MainActor func testDisabledOrRevokedCalendarToolRejectsProviderCalls() async throws {
        for (prompt, enabled) in [("disabled", false), ("revoked", true)] {
            let tool = try makeTool(authorize: {
                XCTFail("A disabled tool must never request permission")
                return true
            }) { _, _ in
                XCTFail("A disabled tool must never query the calendar")
                return []
            }
            tool.isEnabled = enabled
            _ = try await requestReply(prompt, api: .responses, tool: tool) { tool.isEnabled = false }
        }
    }

    @MainActor func testInvalidInputAndPermissionLossPreventEventFetch() async throws {
        let invalidRanges = [
            #"{"start":"2026-12-02T00:00:00","end":"2026-12-03T00:00:00Z"}"#,
            #"{"start":"2026-02-30T00:00:00Z","end":"2026-03-03T00:00:00Z"}"#,
            #"{"start":"2026-12-03T00:00:00Z","end":"2026-12-02T00:00:00Z"}"#,
            #"{"start":"2026-12-02T00:00:00Z","end":"2027-02-01T00:00:00Z"}"#
        ]
        var authorizationRequests = 0
        let tool = try makeTool(authorize: {
            authorizationRequests += 1
            return false
        }) { _, _ in
            XCTFail("Invalid or unauthorized queries must never fetch calendar events")
            return []
        }
        tool.isEnabled = true
        for arguments in invalidRanges {
            do {
                _ = try await tool.run(arguments: arguments)
                XCTFail("Expected an invalid date range")
            } catch { XCTAssertTrue(error is PartnerError) }
        }
        XCTAssertEqual(authorizationRequests, 0)
        do {
            _ = try await tool.run(arguments: CalendarEndpoint.arguments)
            XCTFail("Expected loss of calendar access")
        } catch { XCTAssertTrue(error is PartnerError) }
        XCTAssertEqual(authorizationRequests, 1)
    }

    @MainActor func testCalendarWriteIsIndependentAndSavesOnlyAfterConfirmation() async throws {
        for api in [ProviderAPI.responses, .anthropic] {
            var authorizationRequests = 0
            var saved: [CalendarTool.Event] = []
            let tool = try makeTool(authorizeWrite: {
                authorizationRequests += 1
                return true
            }, saveEvent: { saved.append($0) }) { _, _ in
                XCTFail("Creating an event must never read the calendar")
                return []
            }
            XCTAssertFalse(tool.isWriteEnabled)
            let rejected = try await requestReply("write-disabled", api: api, tool: tool)
            XCTAssertTrue(rejected.actions.isEmpty)
            tool.isWriteEnabled = true
            let message = try await requestReply("write-enabled", api: api, tool: tool)
            let draft = try XCTUnwrap(message.actions.first)
            XCTAssertEqual(message.actions.count, 1)
            XCTAssertEqual(draft.kind, .calendarEvent)
            XCTAssertEqual(draft.decision, .pending)
            XCTAssertEqual(draft.date, ISO8601DateFormatter().date(from: "2026-12-02T14:00:00+08:00"))
            XCTAssertEqual(draft.endDate, ISO8601DateFormatter().date(from: "2026-12-02T15:00:00+08:00"))
            XCTAssertEqual(authorizationRequests, 0)
            XCTAssertTrue(saved.isEmpty)

            let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: directory) }
            let file = directory.appending(path: "library.json")
            let chat = Conversation(messages: [message])
            try JSONEncoder().encode(Library(conversations: [chat], selectedID: chat.id)).write(to: file)
            let store = PartnerStore(file: file, credentials: CredentialStore(account: UUID().uuidString), calendarTool: tool)

            tool.isWriteEnabled = false
            await store.decide(draft, messageID: message.id, save: true)
            XCTAssertEqual(store.current.messages.first?.actions.first?.decision, .pending)
            XCTAssertEqual(authorizationRequests, 0)

            tool.isWriteEnabled = true
            await store.decide(draft, messageID: message.id, save: true)
            await store.decide(draft, messageID: message.id, save: true)
            XCTAssertEqual(authorizationRequests, 1)
            XCTAssertEqual(saved.map(\.title), ["Fixture appointment"])
            XCTAssertEqual(saved.first?.start, draft.date)
            XCTAssertEqual(saved.first?.end, draft.endDate)
            let persisted = try JSONDecoder().decode(Library.self, from: Data(contentsOf: file))
            XCTAssertEqual(persisted.conversations.first?.messages.first?.actions.first?.decision, .saved)
        }
    }

    @MainActor func testWritePermissionDeniedOrDisabledDuringAuthorizationKeepsEventUnsaved() async throws {
        for grant in [false, true] {
            var tool: CalendarTool?
            tool = try makeTool(authorizeWrite: {
                if grant { tool?.isWriteEnabled = false }
                return grant
            }, saveEvent: { _ in XCTFail("Calendar write must stop before saving") }) { _, _ in [] }
            let calendar = try XCTUnwrap(tool)
            defer { tool = nil }
            calendar.isWriteEnabled = true
            let draft = try ResponsesAgent.runTool(name: "propose_calendar_event", arguments: CalendarEndpoint.writeArguments)
            do {
                try await calendar.save(draft)
                XCTFail("Expected rejected write")
            } catch { XCTAssertTrue(error is PartnerError) }
        }
    }

    func testCalendarEventDraftRejectsInvalidOrReversedTimes() {
        for arguments in [
            #"{"title":"Appointment","start":"2026-12-02T14:00:00","end":"2026-12-02T15:00:00+08:00"}"#,
            #"{"title":"Appointment","start":"2026-02-30T14:00:00Z","end":"2026-03-03T15:00:00Z"}"#,
            #"{"title":"Appointment","start":"2026-12-02T16:00:00+08:00","end":"2026-12-02T15:00:00+08:00"}"#
        ] {
            XCTAssertThrowsError(try ResponsesAgent.runTool(name: "propose_calendar_event", arguments: arguments))
        }
    }

    @MainActor private func makeTool(authorize: @escaping () async throws -> Bool = { true },
                                     authorizeWrite: @escaping () async throws -> Bool = { false },
                                     saveEvent: @escaping (CalendarTool.Event) throws -> Void = { _ in },
                                     fetch: @escaping (Date, Date) -> [CalendarTool.Event]) throws -> CalendarTool {
        let suite = "Partner.CalendarToolTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return CalendarTool(defaults: defaults, authorize: authorize, fetch: fetch,
                            authorizeWrite: authorizeWrite, saveEvent: saveEvent)
    }

    @MainActor private func requestReply(_ prompt: String, api: ProviderAPI, tool: CalendarTool,
                                         onProgress: @escaping @MainActor () -> Void = {}) async throws -> Message {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CalendarEndpoint.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let connection = Connection(base: "https://calendar-fixture.invalid/v1", model: "fixture", key: "test-key", api: api)
        return try await ResponsesAgent(session: session).reply(
            to: [Message(role: "user", text: prompt)], memories: [], using: connection,
            files: AttachmentFiles(directory: .temporaryDirectory), calendarTool: tool
        ) { _ in onProgress() }
    }
}

private final class CalendarEndpoint: URLProtocol {
    static let arguments = #"{"start":"2026-12-02T00:00:00+08:00","end":"2026-12-03T00:00:00+08:00"}"#
    static let writeArguments = #"{"title":"Fixture appointment","start":"2026-12-02T14:00:00+08:00","end":"2026-12-02T15:00:00+08:00"}"#

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "calendar-fixture.invalid" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        do {
            let url = try XCTUnwrap(request.url)
            let anthropic = url.path == "/v1/messages"
            let body = try request.httpBody ?? XCTUnwrap(request.httpBodyStream).readBody()
            let request = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? Item)
            let input = try XCTUnwrap(request[anthropic ? "messages" : "input"] as? [Item])
            let prompt = try XCTUnwrap(input.first?["content"] as? String)
            let followUp = input.count > 1
            let tools = try XCTUnwrap(request["tools"] as? [Item])
            let calendar = tools.first { $0["name"] as? String == "list_calendar_events" }
            let writer = tools.first { $0["name"] as? String == "propose_calendar_event" }
            XCTAssertEqual(calendar != nil, prompt == "enabled" || (prompt == "revoked" && !followUp))
            XCTAssertEqual(writer != nil, prompt == "write-enabled")
            let writes = prompt.hasPrefix("write-")
            let name = writes ? "propose_calendar_event" : "list_calendar_events"
            let arguments = writes ? Self.writeArguments : Self.arguments
            if let calendar {
                let schema = try XCTUnwrap(calendar[anthropic ? "input_schema" : "parameters"] as? Item)
                XCTAssertEqual(schema["required"] as? [String], ["end", "start"])
            }
            if let writer {
                let schema = try XCTUnwrap(writer[anthropic ? "input_schema" : "parameters"] as? Item)
                XCTAssertEqual(schema["required"] as? [String], ["end", "start", "title"])
            }

            let response: Item
            if followUp {
                let result = anthropic ? (input.last?["content"] as? [Item])?.first : input.last
                XCTAssertEqual(result?[anthropic ? "tool_use_id" : "call_id"] as? String, "calendar-query")
                let text = try XCTUnwrap(result?[anthropic ? "content" : "output"] as? String)
                if prompt == "enabled" {
                    let result = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? Item)
                    let events = try XCTUnwrap(result["events"] as? [Item])
                    XCTAssertEqual(events.first?["title"] as? String, "Fixture appointment")
                    XCTAssertEqual(events.compactMap { $0["calendarName"] as? String }, ["工作", "个人"])
                    XCTAssertEqual(events.first?["isAllDay"] as? Bool, false)
                    XCTAssertEqual(result["truncated"] as? Bool, false)
                } else if prompt == "write-enabled" {
                    XCTAssertTrue(text.contains("Awaiting user confirmation"))
                } else {
                    XCTAssertTrue(text.hasPrefix("Tool error:"))
                }
                response = anthropic
                    ? ["type": "message", "content": [["type": "text", "text": "Calendar response"]]]
                    : ["output": [["type": "message", "content": [["type": "output_text", "text": "Calendar response"]]]]]
            } else if anthropic {
                response = ["type": "message", "content": [["type": "tool_use", "id": "calendar-query", "name": name,
                                         "input": try JSONSerialization.jsonObject(with: Data(arguments.utf8))] as Item]]
            } else {
                var output: [Item] = []
                if prompt == "revoked" {
                    output.append(["type": "message", "content": [["type": "output_text", "text": "Checking calendar"]]])
                }
                output.append(["type": "function_call", "call_id": "calendar-query", "name": name, "arguments": arguments])
                response = ["output": output]
            }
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
