import XCTest
@testable import Partner

final class DeviceToolTests: XCTestCase {
    @MainActor func testReadToolsAreAdvertisedIndependentlyAndReturnDataToBothProviders() async throws {
        for api in [ProviderAPI.responses, .anthropic] {
            let defaults = try makeDefaults()
            let location = LocationTool(defaults: defaults) {
                .init(latitude: 31.23, longitude: 121.47, horizontalAccuracy: 250)
            }
            let contacts = ContactsTool(defaults: defaults, authorize: { true }, find: { name in
                XCTAssertEqual(name, "Taylor")
                return [.init(id: "fixture-system-id", name: "Taylor Example", phones: ["555-0100"], emails: [])]
            }, write: { _ in XCTFail("A read must never write a contact") })

            _ = try await reply("disabled", api: api, location: location, contacts: contacts)
            location.isEnabled = true
            _ = try await reply("location", api: api, location: location, contacts: contacts)
            location.isEnabled = false
            contacts.isReadEnabled = true
            _ = try await reply("search", api: api, location: location, contacts: contacts)
        }
    }

    @MainActor func testListContactsReturnsTheEntireAccessibleBookToBothProviders() async throws {
        for api in [ProviderAPI.responses, .anthropic] {
            let contacts = ContactsTool(defaults: try makeDefaults(), authorize: { true }, find: { name in
                XCTAssertNil(name)
                return (1...12).map { index in
                    .init(id: "fixture-system-id-\(index)", name: "Example \(index)",
                          phones: ["555-0100"], emails: ["example\(index)@example.com"])
                }
            }, write: { _ in XCTFail("Listing contacts must never write") })
            contacts.isReadEnabled = true
            let message = try await reply("list", api: api, contacts: contacts)
            XCTAssertTrue(message.actions.isEmpty)
        }
    }

    @MainActor func testReadToolsReturnNoDataAfterRevocationOrPermissionDenial() async throws {
        let defaults = try makeDefaults()
        var location: LocationTool?
        let tool = LocationTool(defaults: defaults) {
            location?.isEnabled = false
            return .init(latitude: 31.23, longitude: 121.47, horizontalAccuracy: 250)
        }
        location = tool
        defer { location = nil }
        tool.isEnabled = true
        do {
            _ = try await tool.run(arguments: "{}")
            XCTFail("Expected the read to stop after disabling the tool")
        } catch { XCTAssertTrue(error is PartnerError) }

        let contacts = ContactsTool(defaults: defaults, authorize: { false }, find: { _ in
            XCTFail("A denied read must not query the address book")
            return []
        }, write: { _ in XCTFail("A denied read must never write a contact") })
        contacts.isReadEnabled = true
        do {
            _ = try await contacts.search(arguments: #"{"name":"Taylor"}"#)
            XCTFail("Expected the denied contact read to fail")
        } catch { XCTAssertTrue(error is PartnerError) }
    }

    @MainActor func testContactWritesRequireConfirmationForBothProviders() async throws {
        for api in [ProviderAPI.responses, .anthropic] {
            let defaults = try makeDefaults()
            var authorizations = 0
            var writes: [ContactChanges] = []
            let contacts = ContactsTool(defaults: defaults, authorize: {
                authorizations += 1
                return true
            }, find: { _ in
                XCTFail("Adding a contact must work with reading disabled")
                return []
            }, write: { writes.append($0) })

            contacts.isWriteEnabled = true
            let message = try await reply("create", api: api, contacts: contacts)
            let draft = try XCTUnwrap(message.actions.first)
            XCTAssertEqual(draft.kind, .newContact)
            XCTAssertEqual(draft.title, "Taylor")
            XCTAssertEqual(draft.contact?.phone, "555-0100")
            XCTAssertEqual(draft.contact?.email, "taylor@example.com")
            XCTAssertTrue(writes.isEmpty)
            XCTAssertEqual(authorizations, 0)

            let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: directory) }
            let file = directory.appending(path: "library.json")
            let chat = Conversation(messages: [message])
            try JSONEncoder().encode(Library(conversations: [chat], selectedID: chat.id)).write(to: file)
            let store = PartnerStore(file: file, credentials: CredentialStore(account: UUID().uuidString), contactsTool: contacts)

            contacts.isWriteEnabled = false
            await store.decide(draft, messageID: message.id, save: true)
            XCTAssertEqual(store.current.messages.first?.actions.first?.decision, .pending)
            XCTAssertEqual(authorizations, 0)

            contacts.isWriteEnabled = true
            await store.decide(draft, messageID: message.id, save: true)
            await store.decide(draft, messageID: message.id, save: true)
            XCTAssertEqual(writes.map(\.givenName), ["Taylor"])
            XCTAssertEqual(authorizations, 1)
            let persisted = try JSONDecoder().decode(Library.self, from: Data(contentsOf: file))
            XCTAssertEqual(persisted.conversations.first?.messages.first?.actions.first?.decision, .saved)
        }
    }

    @MainActor func testContactUpdateUsesOnlyTheContactFoundInTheCurrentTurn() async throws {
        let contacts = ContactsTool(defaults: try makeDefaults(), authorize: { true }, find: { _ in
            [.init(id: "fixture-system-id", name: "Taylor Example", phones: [], emails: [])]
        }, write: { _ in XCTFail("Preparing an update must not write the contact") })
        contacts.isReadEnabled = true
        contacts.isWriteEnabled = true
        let accepted = try await reply("update", api: .responses, contacts: contacts)
        let draft = try XCTUnwrap(accepted.actions.first)
        XCTAssertEqual(draft.kind, .updateContact)
        XCTAssertEqual(draft.title, "Taylor Example")
        XCTAssertEqual(draft.contact?.targetID, "fixture-system-id")
        XCTAssertEqual(draft.contact?.email, "taylor@example.com")
        let rejected = try await reply("unknown", api: .responses, contacts: contacts)
        XCTAssertTrue(rejected.actions.isEmpty)
    }

    private func makeDefaults() throws -> UserDefaults {
        let suite = "Partner.DeviceToolTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return defaults
    }

    @MainActor func testLaterNamesakesRevalidateEarlierContactDrafts() async throws {
        for duplicatePhone in [false, true] {
            let contacts = ContactsTool(defaults: try makeDefaults(), authorize: { true }, find: { name in
                let first = name == "Taylor"
                return [.init(id: first ? "first" : "second", name: "Taylor Example",
                              phones: [first || duplicatePhone ? "555-0100" : "555-0101"], emails: [])]
            }, write: { _ in XCTFail("Drafts must wait for confirmation") })
            contacts.isReadEnabled = true
            contacts.isWriteEnabled = true
            let message = try await reply("late-namesake", api: .responses, contacts: contacts)
            XCTAssertTrue(message.text.contains("Done"))
            XCTAssertTrue(message.actions.contains { $0.kind == .memory })
            let updates = message.actions.filter { $0.kind == .updateContact }
            if duplicatePhone {
                XCTAssertTrue(updates.isEmpty)
                XCTAssertTrue(message.text.contains("Taylor Example"))
                XCTAssertTrue(message.text.contains(String(localized: "这些同名联系人无法通过现有的电话或邮箱区分。")))
            } else {
                XCTAssertEqual(updates.map(\.targetContactDetail), ["555-0100"])
            }
        }
    }

    @MainActor private func reply(_ prompt: String, api: ProviderAPI, location: LocationTool? = nil,
                                  contacts: ContactsTool? = nil) async throws -> Message {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [DeviceToolEndpoint.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let connection = Connection(base: "https://device-tool-fixture.invalid/v1", model: "fixture", key: "test-key", api: api)
        return try await ResponsesAgent(session: session).reply(
            to: [Message(role: "user", text: prompt)], memories: [], using: connection,
            files: AttachmentFiles(directory: .temporaryDirectory), locationTool: location, contactsTool: contacts
        ) { _ in }
    }
}

private final class DeviceToolEndpoint: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "device-tool-fixture.invalid" }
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
            let updating = prompt == "update" || prompt == "late-namesake"
            XCTAssertEqual(tools.contains("get_current_location"), prompt == "location")
            let canReadContacts = updating || ["search", "list", "unknown"].contains(prompt)
            XCTAssertEqual(tools.contains("search_contacts"), canReadContacts)
            XCTAssertEqual(tools.contains("list_contacts"), canReadContacts)
            XCTAssertEqual(tools.contains("propose_contact"), updating || ["create", "unknown"].contains(prompt))
            if prompt == "create" && input.count == 1 {
                let definition = try XCTUnwrap(definitions.first { $0["name"] as? String == "propose_contact" })
                let schema = try XCTUnwrap(definition[anthropic ? "input_schema" : "parameters"] as? Item)
                XCTAssertEqual(schema["required"] as? [String], [])
                if anthropic {
                    XCTAssertNil(definition["strict"])
                } else {
                    XCTAssertEqual(definition["strict"] as? Bool, false)
                }
            }

            let response: Item
            if input.count > 1 {
                let result = anthropic ? (input.last?["content"] as? [Item])?.first : input.last
                let output = try XCTUnwrap(result?[anthropic ? "content" : "output"] as? String)
                if prompt == "disabled" || prompt == "unknown" {
                    XCTAssertTrue(output.hasPrefix("Tool error:"))
                } else if prompt == "list" {
                    let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(output.utf8)) as? Item)
                    let contacts = try XCTUnwrap(payload["contacts"] as? [Item])
                    XCTAssertEqual(contacts.compactMap { $0["name"] as? String }, (1...12).map { "Example \($0)" })
                    XCTAssertEqual(contacts.last?["phones"] as? [String], ["555-0100"])
                    XCTAssertEqual(contacts.last?["emails"] as? [String], ["example12@example.com"])
                    XCTAssertEqual(Set(contacts.compactMap { $0["id"] as? String }).count, 12)
                    XCTAssertFalse(output.contains("fixture-system-id"))
                    XCTAssertEqual(payload["truncated"] as? Bool, false)
                } else if prompt == "location" {
                    let location = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(output.utf8)) as? Item)
                    XCTAssertEqual(location["latitude"] as? Double, 31.23)
                    XCTAssertEqual(location["longitude"] as? Double, 121.47)
                    XCTAssertEqual(location["horizontalAccuracy"] as? Double, 250)
                } else if prompt == "late-namesake" && input.count == 5 {
                    try send(toolCall("search_contacts", with: ["name": "Example"], id: "second-search", anthropic: anthropic), to: url)
                    return
                } else if prompt == "late-namesake" && input.count == 7 {
                    try send(toolCall("propose_memory", with: ["title": "Use short replies"], id: "memory", anthropic: anthropic), to: url)
                    return
                } else if prompt == "search" || (updating && input.count == 3) {
                    let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(output.utf8)) as? Item)
                    let matches = try XCTUnwrap(payload["contacts"] as? [Item])
                    let contact = try XCTUnwrap(matches.first)
                    XCTAssertEqual(contact["name"] as? String, "Taylor Example")
                    if prompt == "search" {
                        XCTAssertEqual(contact["phones"] as? [String], ["555-0100"])
                    }
                    XCTAssertFalse(output.contains("fixture-system-id"))
                    if updating {
                        let id = try XCTUnwrap(contact["id"] as? String)
                        try send(toolCall("propose_contact", with: ["contact_id": id, "email": "taylor@example.com"],
                                          id: "update", anthropic: anthropic), to: url)
                        return
                    }
                } else {
                    XCTAssertTrue(output.contains("Awaiting user confirmation"))
                }
                response = anthropic
                    ? ["type": "message", "content": [["type": "text", "text": "Done"]]]
                    : ["output": [["type": "message", "content": [["type": "output_text", "text": "Done"]]]]]
            } else {
                switch prompt {
                case "list":
                    response = try toolCall("list_contacts", with: [:], anthropic: anthropic)
                case "search", "update", "late-namesake":
                    response = try toolCall("search_contacts", with: ["name": " Taylor "], anthropic: anthropic)
                case "create":
                    response = try toolCall("propose_contact", with: [
                        "given_name": " Taylor ", "phone": "555-0100", "email": "taylor@example.com"
                    ], anthropic: anthropic)
                case "unknown":
                    response = try toolCall("propose_contact", with: ["contact_id": "fixture-system-id", "given_name": "Changed"],
                                            anthropic: anthropic)
                default:
                    response = try toolCall("get_current_location", with: [:], anthropic: anthropic)
                }
            }
            try send(response, to: url)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    private func toolCall(_ name: String, with arguments: Item, id: String = "device-tool", anthropic: Bool) throws -> Item {
        if anthropic {
            return ["type": "message", "content": [["type": "tool_use", "id": id, "name": name, "input": arguments] as Item]]
        }
        let json = try JSONSerialization.data(withJSONObject: arguments)
        return ["output": [["type": "function_call", "call_id": id, "name": name,
                            "arguments": String(decoding: json, as: UTF8.self)]]]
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
