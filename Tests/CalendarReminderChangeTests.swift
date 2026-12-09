import XCTest
@testable import Partner

@MainActor
final class CalendarReminderChangeTests: XCTestCase {
    func testCalendarApplyRoutesConfirmedChangesAndValidates() async throws {
        let defaults = try makeDefaults()
        var updated: [CalendarChanges] = []
        var removed: [CalendarChanges] = []
        let tool = CalendarTool(defaults: defaults, authorize: { true }, fetch: { _, _ in [] },
                                authorizeWrite: { true }, saveEvent: { _ in XCTFail("Apply must not create") },
                                updateEvent: { updated.append($0) }, removeEvent: { removed.append($0) })
        let start = try date("2026-12-02T14:00:00+08:00")
        let updateDraft = ActionDraft(kind: .calendarUpdate, title: "Renamed",
                                      date: start.addingTimeInterval(7200), endDate: start.addingTimeInterval(10800),
                                      event: CalendarChanges(targetID: "fixture-event-1", originalStart: start,
                                                             title: "Renamed", start: start.addingTimeInterval(7200),
                                                             end: start.addingTimeInterval(10800)))
        let deleteDraft = ActionDraft(kind: .calendarDelete, title: "Fixture meeting", date: start,
                                      endDate: start.addingTimeInterval(3600),
                                      event: CalendarChanges(targetID: "fixture-event-1", originalStart: start,
                                                             title: nil, start: nil, end: nil))

        do {
            try await tool.apply(updateDraft)
            XCTFail("A disabled calendar write must fail")
        } catch { XCTAssertTrue(error is PartnerError) }
        tool.isWriteEnabled = true
        try await tool.apply(updateDraft)
        try await tool.apply(deleteDraft)
        XCTAssertEqual(updated.first?.targetID, "fixture-event-1")
        XCTAssertEqual(updated.first?.title, "Renamed")
        XCTAssertEqual(updated.first?.start, start.addingTimeInterval(7200))
        XCTAssertEqual(removed.first?.targetID, "fixture-event-1")

        do {
            try await tool.apply(ActionDraft(kind: .reminder, title: "Wrong kind"))
            XCTFail("A mismatched draft kind must fail")
        } catch { XCTAssertTrue(error is PartnerError) }
        do {
            try await tool.apply(ActionDraft(kind: .calendarUpdate, title: "No changes"))
            XCTFail("A draft without event changes must fail")
        } catch { XCTAssertTrue(error is PartnerError) }

        let bare = CalendarTool(defaults: defaults, authorize: { true }, fetch: { _, _ in [] },
                                authorizeWrite: { true }, saveEvent: { _ in })
        bare.isWriteEnabled = true
        do {
            try await bare.apply(updateDraft)
            XCTFail("Missing apply support must fail")
        } catch { XCTAssertTrue(error is PartnerError) }
    }

    func testCalendarUpdateChangesValidation() throws {
        let event = CalendarTool.Event(title: "Fixture meeting", start: try date("2026-12-02T14:00:00+08:00"),
                                       end: try date("2026-12-02T15:00:00+08:00"), isAllDay: false,
                                       calendarName: nil, identifier: "fixture-event-1")
        let changes = try CalendarTool.updateChanges(["event_id": "token", "title": "  Renamed  "], event: event)
        XCTAssertEqual(changes.title, "Renamed")
        XCTAssertNil(changes.start)
        XCTAssertNil(changes.end)
        XCTAssertEqual(changes.targetID, "fixture-event-1")
        XCTAssertEqual(changes.originalStart, event.start)

        let moved = try CalendarTool.updateChanges(
            ["event_id": "token",
             "start": "2026-12-02T16:00:00+08:00", "end": "2026-12-02T17:00:00+08:00"], event: event)
        XCTAssertEqual(moved.start, try date("2026-12-02T16:00:00+08:00"))

        XCTAssertThrowsError(try CalendarTool.updateChanges(["event_id": "token"], event: event))
        XCTAssertThrowsError(try CalendarTool.updateChanges(
            ["event_id": "token", "start": "2026-12-02T17:00:00+08:00", "end": "2026-12-02T16:00:00+08:00"],
            event: event))
        XCTAssertThrowsError(try CalendarTool.updateChanges(["event_id": "token", "start": "tomorrow"], event: event))
        XCTAssertThrowsError(try CalendarTool.updateChanges(["event_id": "token", "extra": 1], event: event))
    }

    func testReminderListingGatesShapesAndTruncates() async throws {
        var applied: [(String, ReminderEdit)] = []
        let tool = ReminderTool(defaults: try makeDefaults(), list: {
            (1...60).map { .init(identifier: "fixture-reminder-\($0)", title: "Reminder \($0)",
                                 dueDate: nil, listName: "工作") }
        }, applyChange: { id, edit in applied.append((id, edit)) })

        do {
            _ = try await tool.list(arguments: "{}")
            XCTFail("A disabled reminder read must fail")
        } catch { XCTAssertTrue(error is PartnerError) }
        tool.isReadEnabled = true
        let (entries, truncated) = try await tool.list(arguments: "{}")
        XCTAssertEqual(entries.count, ReminderTool.resultLimit)
        XCTAssertTrue(truncated)
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(
            try ReminderTool.listingJSON(entries, truncated: truncated) { $0.identifier }.utf8)) as? Item)
        let reminders = try XCTUnwrap(payload["reminders"] as? [Item])
        XCTAssertEqual(reminders.first?["title"] as? String, "Reminder 1")
        XCTAssertEqual(reminders.first?["listName"] as? String, "工作")
        XCTAssertEqual(payload["truncated"] as? Bool, true)

        do {
            _ = try await tool.list(arguments: #"{"extra":1}"#)
            XCTFail("Reminder listing takes no arguments")
        } catch { XCTAssertTrue(error is PartnerError) }

        try await tool.complete(ActionDraft(kind: .reminderDone, title: "x", reminderTargetID: "fixture-reminder-1"))
        try await tool.remove(ActionDraft(kind: .reminderDelete, title: "y", reminderTargetID: "fixture-reminder-2"))
        XCTAssertEqual(applied.map(\.0), ["fixture-reminder-1", "fixture-reminder-2"])
        do {
            try await tool.complete(ActionDraft(kind: .reminder, title: "x", reminderTargetID: "id"))
            XCTFail("A mismatched draft kind must fail")
        } catch { XCTAssertTrue(error is PartnerError) }
        do {
            try await tool.remove(ActionDraft(kind: .reminderDelete, title: "x"))
            XCTFail("A draft without a target must fail")
        } catch { XCTAssertTrue(error is PartnerError) }
    }

    func testCalendarChangesUsePerTurnTokensForBothProviders() async throws {
        for api in [ProviderAPI.responses, .anthropic] {
            let tool = CalendarTool(defaults: try makeDefaults(), authorize: { true }, fetch: { start, _ in
                [CalendarTool.Event(title: "Fixture meeting", start: start, end: start.addingTimeInterval(3600),
                                    isAllDay: false, calendarName: nil, identifier: "fixture-event-1")]
            }, authorizeWrite: { true }, saveEvent: { _ in XCTFail("Proposing must not save") },
               updateEvent: { _ in }, removeEvent: { _ in })
            tool.isEnabled = true
            tool.isWriteEnabled = true
            let message = try await reply("calendar-flow", api: api, calendar: tool)
            let draft = try XCTUnwrap(message.actions.first)
            XCTAssertEqual(message.text, "Done")
            XCTAssertEqual(draft.kind, .calendarUpdate)
            XCTAssertEqual(draft.title, "Renamed")
            XCTAssertEqual(draft.event?.targetID, "fixture-event-1")
            XCTAssertEqual(draft.event?.title, "Renamed")
            XCTAssertNotNil(draft.date)
        }
    }

    func testReminderChangesUsePerTurnTokensForBothProviders() async throws {
        for api in [ProviderAPI.responses, .anthropic] {
            let tool = ReminderTool(defaults: try makeDefaults(), list: {
                [.init(identifier: "fixture-reminder-1", title: "Fixture reminder", dueDate: nil, listName: nil)]
            }, applyChange: { _, _ in XCTFail("Proposing must not change reminders") })
            tool.isReadEnabled = true
            let message = try await reply("reminder-flow", api: api, reminders: tool)
            let draft = try XCTUnwrap(message.actions.first)
            XCTAssertEqual(message.text, "Done")
            XCTAssertEqual(draft.kind, .reminderDone)
            XCTAssertEqual(draft.title, "Fixture reminder")
            XCTAssertEqual(draft.reminderTargetID, "fixture-reminder-1")
        }
    }

    private func date(_ string: String) throws -> Date {
        try XCTUnwrap(ISO8601DateFormatter().date(from: string))
    }

    private func makeDefaults() throws -> UserDefaults {
        let suite = "Partner.CalendarReminderChangeTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return defaults
    }

    @MainActor private func reply(_ prompt: String, api: ProviderAPI, calendar: CalendarTool? = nil,
                                  reminders: ReminderTool? = nil) async throws -> Message {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ChangeFixture.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let connection = Connection(base: "https://change-fixture.invalid/v1", model: "fixture", key: "test-key", api: api)
        return try await ResponsesAgent(session: session).reply(
            to: [Message(role: "user", text: prompt)], memories: [], using: connection,
            files: AttachmentFiles(directory: .temporaryDirectory),
            calendarTool: calendar, reminderTool: reminders
        ) { _ in }
    }
}

private final class ChangeFixture: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "change-fixture.invalid" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        do {
            let url = try XCTUnwrap(request.url)
            let anthropic = url.path == "/v1/messages"
            let data = try request.httpBody ?? XCTUnwrap(request.httpBodyStream).readBody()
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? Item)
            let input = try XCTUnwrap(body[anthropic ? "messages" : "input"] as? [Item])
            let prompt = try XCTUnwrap(input.first?["content"] as? String)
            let definitions = try XCTUnwrap(body["tools"] as? [Item])
            let tools = definitions.compactMap { $0["name"] as? String }

            let response: Item
            switch prompt {
            case "calendar-flow":
                XCTAssertTrue(tools.contains("list_calendar_events"))
                XCTAssertTrue(tools.contains("propose_calendar_update"))
                XCTAssertTrue(tools.contains("propose_calendar_delete"))
                XCTAssertTrue(tools.contains("propose_notification"))
                XCTAssertTrue(tools.contains("propose_mail"))
                if input.count == 1 {
                    response = try call("list_calendar_events", with: [
                        "start": "2026-12-02T00:00:00+08:00", "end": "2026-12-03T00:00:00+08:00"
                    ], id: "calendar-list", anthropic: anthropic)
                } else if input.count == 3 {
                    let output = try resultOutput(input, anthropic: anthropic)
                    XCTAssertFalse(output.contains("fixture-event-1"))
                    let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(output.utf8)) as? Item)
                    let events = try XCTUnwrap(payload["events"] as? [Item])
                    let token = try XCTUnwrap(events.first?["id"] as? String)
                    XCTAssertFalse(token.isEmpty)
                    response = try call("propose_calendar_update", with: ["event_id": token, "title": "Renamed"],
                                        id: "calendar-update", anthropic: anthropic)
                } else {
                    XCTAssertTrue(try resultOutput(input, anthropic: anthropic).contains("Awaiting user confirmation"))
                    response = finalText("Done", anthropic: anthropic)
                }
            case "reminder-flow":
                XCTAssertTrue(tools.contains("list_reminders"))
                XCTAssertTrue(tools.contains("propose_reminder_done"))
                XCTAssertTrue(tools.contains("propose_reminder_delete"))
                if input.count == 1 {
                    response = try call("list_reminders", with: [:], id: "reminder-list", anthropic: anthropic)
                } else if input.count == 3 {
                    let output = try resultOutput(input, anthropic: anthropic)
                    XCTAssertFalse(output.contains("fixture-reminder-1"))
                    let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(output.utf8)) as? Item)
                    let reminders = try XCTUnwrap(payload["reminders"] as? [Item])
                    let token = try XCTUnwrap(reminders.first?["id"] as? String)
                    XCTAssertFalse(token.isEmpty)
                    response = try call("propose_reminder_done", with: ["reminder_id": token],
                                        id: "reminder-done", anthropic: anthropic)
                } else {
                    XCTAssertTrue(try resultOutput(input, anthropic: anthropic).contains("Awaiting user confirmation"))
                    response = finalText("Done", anthropic: anthropic)
                }
            default:
                throw PartnerError("未预期的测试提示。")
            }
            try send(response, to: url)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    private func resultOutput(_ input: [Item], anthropic: Bool) throws -> String {
        let result = anthropic ? (input.last?["content"] as? [Item])?.first : input.last
        return try XCTUnwrap(result?[anthropic ? "content" : "output"] as? String)
    }

    private func call(_ name: String, with arguments: Item, id: String, anthropic: Bool) throws -> Item {
        if anthropic {
            return ["type": "message", "content": [["type": "tool_use", "id": id, "name": name,
                                                    "input": arguments] as Item]]
        }
        let json = try JSONSerialization.data(withJSONObject: arguments)
        return ["output": [["type": "function_call", "call_id": id, "name": name,
                            "arguments": String(decoding: json, as: UTF8.self)]]]
    }

    private func finalText(_ text: String, anthropic: Bool) -> Item {
        anthropic
            ? ["type": "message", "content": [["type": "text", "text": text]]]
            : ["output": [["type": "message", "content": [["type": "output_text", "text": text]]]]]
    }

    private func send(_ response: Item, to url: URL) throws {
        let payload = try JSONSerialization.data(withJSONObject: response)
        let http = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                                 headerFields: ["Content-Type": "application/json"]))
        client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: payload)
        client?.urlProtocolDidFinishLoading(self)
    }
}