import XCTest
@testable import Partner

@MainActor
final class ClipboardNotificationMailTests: XCTestCase {
    func testClipboardReadGatesTruncatesAndWriteNeedsConfirmation() async throws {
        let defaults = try makeDefaults()
        var written: [String] = []
        let tool = ClipboardTool(defaults: defaults,
                                 read: { "hello " + String(repeating: "x", count: 40) },
                                 write: { written.append($0) })
        do {
            _ = try await tool.run(arguments: "{}")
            XCTFail("A disabled clipboard read must fail")
        } catch { XCTAssertTrue(error is PartnerError) }

        tool.isReadEnabled = true
        let readResult = try await tool.run(arguments: "{}")
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(readResult.utf8)) as? Item)
        XCTAssertEqual(payload["text"] as? String, "hello " + String(repeating: "x", count: 40))
        XCTAssertEqual(payload["truncated"] as? Bool, false)

        let long = ClipboardTool(defaults: defaults,
                                 read: { String(repeating: "x", count: ClipboardTool.maxReadCharacters + 100) },
                                 write: { _ in })
        long.isReadEnabled = true
        let longResult = try await long.run(arguments: "{}")
        let cut = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(longResult.utf8)) as? Item)
        XCTAssertEqual(cut["truncated"] as? Bool, true)
        XCTAssertEqual((cut["text"] as? String)?.count, ClipboardTool.maxReadCharacters)

        let empty = ClipboardTool(defaults: defaults, read: { "" }, write: { _ in })
        empty.isReadEnabled = true
        do {
            _ = try await empty.run(arguments: "{}")
            XCTFail("An empty clipboard must report an error")
        } catch { XCTAssertTrue(error is PartnerError) }

        let draft = try ResponsesAgent.runTool(name: "propose_clipboard", arguments: #"{"text":"  paste me  "}"#)
        XCTAssertEqual(draft.kind, .clipboardWrite)
        XCTAssertEqual(draft.title, "paste me")
        do {
            try tool.save(draft)
            XCTFail("A disabled clipboard write must fail")
        } catch { XCTAssertTrue(error is PartnerError) }
        tool.isWriteEnabled = true
        try tool.save(draft)
        XCTAssertEqual(written, ["paste me"])

        XCTAssertThrowsError(try ResponsesAgent.runTool(name: "propose_clipboard", arguments: "{}"))
        XCTAssertThrowsError(try ResponsesAgent.runTool(name: "propose_clipboard", arguments: #"{"text":"  "}"#))
        XCTAssertThrowsError(try ResponsesAgent.runTool(name: "propose_clipboard",
                                                        arguments: #"{"text":"\#(String(repeating: "a", count: 4001))"}"#))
    }

    func testNotificationIsScheduledOnlyAfterConfirmationAndRejectsPastTimes() async throws {
        var scheduled: [(String, Date)] = []
        let tool = NotificationTool { title, date in scheduled.append((title, date)) }
        let future = Date().addingTimeInterval(3600)
        try await tool.save(ActionDraft(kind: .localNotification, title: "Bring keys", date: future))
        XCTAssertEqual(scheduled.map(\.0), ["Bring keys"])
        XCTAssertEqual(scheduled.first?.1, future)

        do {
            try await tool.save(ActionDraft(kind: .localNotification, title: "Old",
                                            date: Date().addingTimeInterval(-60)))
            XCTFail("A past notification time must fail")
        } catch { XCTAssertTrue(error is PartnerError) }
        do {
            try await tool.save(ActionDraft(kind: .reminder, title: "Wrong kind", date: future))
            XCTFail("A mismatched draft kind must fail")
        } catch { XCTAssertTrue(error is PartnerError) }
        do {
            try await tool.save(ActionDraft(kind: .localNotification, title: "No date"))
            XCTFail("A missing time must fail")
        } catch { XCTAssertTrue(error is PartnerError) }

        let formatter = ISO8601DateFormatter()
        let proposed = try ResponsesAgent.runTool(name: "propose_notification",
                                                  arguments: #"{"title":"Bring keys","date":"\#(formatter.string(from: future))"}"#)
        XCTAssertEqual(proposed.kind, .localNotification)
        XCTAssertEqual(proposed.title, "Bring keys")
        XCTAssertNotNil(proposed.date)
        XCTAssertThrowsError(try ResponsesAgent.runTool(name: "propose_notification",
                                                        arguments: #"{"title":"x","date":"tomorrow"}"#))
        XCTAssertThrowsError(try ResponsesAgent.runTool(name: "propose_notification", arguments: #"{"date":"\#(formatter.string(from: future))"}"#))
    }

    func testMailDraftOpensPrefilledMailtoAfterConfirmation() async throws {
        var opened: [URL] = []
        let tool = MailTool { opened.append($0) }
        let draft = try ResponsesAgent.runTool(name: "propose_mail",
                                               arguments: #"{"to":"taylor@example.com","subject":"Hi","body":"Line one\nLine two"}"#)
        XCTAssertEqual(draft.kind, .mailDraft)
        XCTAssertEqual(draft.title, "Hi")
        XCTAssertEqual(draft.mail?.to, "taylor@example.com")
        try tool.save(draft)
        let url = try XCTUnwrap(opened.first)
        XCTAssertEqual(url.scheme, "mailto")
        let absolute = url.absoluteString
        XCTAssertTrue(absolute.hasPrefix("mailto:taylor@example.com?"))
        let decoded = absolute.removingPercentEncoding ?? ""
        XCTAssertTrue(decoded.contains("subject=Hi"))
        XCTAssertTrue(decoded.contains("Line one\nLine two") || decoded.contains("Line one\r\nLine two"))

        let minimal = try ResponsesAgent.runTool(name: "propose_mail", arguments: #"{"to":"taylor@example.com"}"#)
        XCTAssertEqual(minimal.title, "taylor@example.com")
        let unnamed = try ResponsesAgent.runTool(name: "propose_mail", arguments: #"{"subject":"Only subject"}"#)
        XCTAssertEqual(unnamed.title, "Only subject")

        do {
            try tool.save(ActionDraft(kind: .reminder, title: "Wrong kind"))
            XCTFail("A mismatched draft kind must fail")
        } catch { XCTAssertTrue(error is PartnerError) }

        XCTAssertThrowsError(try ResponsesAgent.runTool(name: "propose_mail", arguments: "{}"))
        XCTAssertThrowsError(try ResponsesAgent.runTool(name: "propose_mail", arguments: #"{"to":"not-an-email"}"#))
        XCTAssertThrowsError(try ResponsesAgent.runTool(name: "propose_mail",
                                                        arguments: #"{"body":"\#(String(repeating: "a", count: 1501))"}"#))
    }

    private func makeDefaults() throws -> UserDefaults {
        let suite = "Partner.ClipboardNotificationMailTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return defaults
    }
}