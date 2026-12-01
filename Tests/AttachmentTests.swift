import XCTest
import Security
@testable import Partner

final class AttachmentTests: XCTestCase {
    func testOldConversationAndMessageWithoutAttachments() throws {
        let old = #"{"id":"5AF90A6D-C078-464C-91F4-82FD275B9E48","title":"旧话题","draft":"草稿","messages":[{"id":"63308198-D76C-43CF-86B4-7449B7091E98","role":"user","text":"你好","actions":[]}]}"#
        let chat = try JSONDecoder().decode(Conversation.self, from: Data(old.utf8))
        XCTAssertFalse(chat.isBlank)
        XCTAssertNil(chat.draftAttachments)
        XCTAssertNil(chat.messages.first?.attachments)
    }

    @MainActor
    func testImportFollowsDraftAcrossTopicsAndRetryReadsSavedCopy() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appending(path: "行程.txt")
        try Data("周末旅行".utf8).write(to: source)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [AttachmentEndpoint.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let account = CredentialStore(account: UUID().uuidString)
        defer {
            SecItemDelete([kSecClass as String: kSecClassGenericPassword,
                           kSecAttrService as String: "app.mypartner.native.connection",
                           kSecAttrAccount as String: account.account] as CFDictionary)
        }
        let library = folder.appending(path: "library.json")
        let store = PartnerStore(file: library, agent: ResponsesAgent(session: session), credentials: account)
        let id = store.current.id
        store.importAttachment(to: id) { try await $0.importFile(source) }
        store.newChat()
        XCTAssertNotEqual(store.current.id, id)
        let deadline = ContinuousClock.now + .seconds(5)
        while store.importingAttachments.contains(id), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertFalse(store.current.canSendDraft)
        store.select(id)
        try FileManager.default.removeItem(at: source)
        let restored = PartnerStore(file: library, agent: ResponsesAgent(session: session), credentials: account)
        XCTAssertTrue(restored.current.canSendDraft)
        XCTAssertEqual(restored.current.draftAttachments?.first?.name, "行程.txt")
        restored.send()
        XCTAssertTrue(restored.current.canSendDraft)
        try restored.updateProviders { try $0.save(ModelProvider(connection: Connection(base: "https://fixture.invalid/v1", model: "test", key: "fixture"))) }
        restored.send()
        while restored.runningID != nil, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(restored.current.title, "行程.txt")
        XCTAssertNil(restored.current.draftAttachments)
        XCTAssertEqual(restored.current.messages.count, 1)
        XCTAssertEqual(restored.current.messages.last?.attachments?.first?.name, "行程.txt")
        restored.send(retry: true)
        while restored.runningID != nil, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(restored.current.messages.count, 1)
        XCTAssertTrue(restored.notice?.contains("503") == true)
    }

    @MainActor
    func testRemovingMissingHistoricalAttachmentAllowsTextRetry() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let files = AttachmentFiles(directory: folder.appending(path: "Attachments"))
        let kept = try files.save(Data("notes".utf8), name: "keep.txt", type: .plainText)
        let missing = ChatAttachment(id: UUID(), name: "missing.pdf", mimeType: "application/pdf")
        let original = Message(role: "user", text: "first question", attachments: [missing, kept])
        let chat = Conversation(title: "recovered", messages: [
            original, Message(role: "assistant", text: "first answer"), Message(role: "user", text: "follow up")
        ])
        let libraryFile = folder.appending(path: "library.json")
        try JSONEncoder().encode(Library(conversations: [chat], selectedID: chat.id)).write(to: libraryFile)
        let credentials = CredentialStore(account: UUID().uuidString)
        defer {
            SecItemDelete([kSecClass as String: kSecClassGenericPassword,
                           kSecAttrService as String: "app.mypartner.native.connection",
                           kSecAttrAccount as String: credentials.account] as CFDictionary)
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RecoveredReplyEndpoint.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let store = PartnerStore(file: libraryFile, agent: ResponsesAgent(session: session), credentials: credentials)
        try store.updateProviders { try $0.save(ModelProvider(connection: Connection(base: "https://retry.invalid/v1", model: "test", key: "fixture"))) }
        func retryAndWait() async throws {
            store.send(retry: true)
            let deadline = ContinuousClock.now + .seconds(5)
            while store.runningID != nil, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertNil(store.runningID)
        }
        try await retryAndWait()
        XCTAssertTrue(store.notice?.contains("missing.pdf") == true)
        store.setDraft("unsent draft")
        store.send()
        XCTAssertNil(store.runningID)
        XCTAssertEqual(store.current.draft, "unsent draft")
        XCTAssertEqual(store.current.messages.count, 3)
        store.notice = nil
        store.removeAttachment(missing, from: chat.id, messageID: original.id)
        XCTAssertNil(store.notice)
        let saved = try JSONDecoder().decode(Library.self, from: Data(contentsOf: libraryFile))
        XCTAssertEqual(saved.conversations.first?.messages.first?.attachments?.map(\.id), [kept.id])
        try await retryAndWait()
        XCTAssertEqual(store.current.messages.map(\.text), ["first question", "first answer", "follow up", "recovered"])
        XCTAssertEqual(store.current.draft, "unsent draft")
    }

    @MainActor
    func testRemovingLastAttachmentFromTrailingFileOnlyMessageDeletesTheEmptyTurn() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let files = AttachmentFiles(directory: folder.appending(path: "Attachments"))
        let attachment = try files.save(Data("notes".utf8), name: "notes.txt", type: .plainText)
        let previous = Message(role: "assistant", text: "previous answer")
        let trailing = Message(role: "user", text: "", attachments: [attachment])
        let chat = Conversation(messages: [previous, trailing], draft: "next question")
        let libraryFile = folder.appending(path: "library.json")
        try JSONEncoder().encode(Library(conversations: [chat], selectedID: chat.id)).write(to: libraryFile)
        let credentials = CredentialStore(account: UUID().uuidString)
        let store = PartnerStore(file: libraryFile, credentials: credentials)
        store.removeAttachment(attachment, from: chat.id, messageID: trailing.id)
        let restored = PartnerStore(file: libraryFile, credentials: credentials)
        XCTAssertEqual(restored.current.messages.map(\.id), [previous.id])
        XCTAssertEqual(restored.current.draft, "next question")
        XCTAssertTrue(restored.current.canSendDraft)
        XCTAssertFalse(FileManager.default.fileExists(atPath: files.url(for: attachment).path))
    }

    func testPDFLimitCountsAllFilesForTheOfficialResponsesEndpoint() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let files = AttachmentFiles(directory: folder)
        let documents = try (1...3).map { number in
            let pdf = try files.save(Data("%PDF-1.7".utf8), name: "\(number).pdf", type: .pdf)
            let handle = try FileHandle(forWritingTo: files.url(for: pdf))
            defer { try? handle.close() }
            try handle.truncate(atOffset: 18 * 1024 * 1024)
            return pdf
        }
        let official = Connection(model: "test")
        XCTAssertNoThrow(try files.validateForSending(Array(documents.prefix(2)), using: official))
        XCTAssertThrowsError(try files.validateForSending(documents, using: official))
        let compatible = Connection(base: "https://fixture.invalid/v1", model: "test")
        XCTAssertNoThrow(try files.validateForSending(documents, using: compatible))
    }

    func testAttachmentContentForBothProtocols() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let files = AttachmentFiles(directory: folder)
        let pdf = Data("%PDF-1.7\nfixture".utf8)
        let document = try files.save(pdf, name: "计划.pdf", type: .pdf)
        let notes = try files.save(Data("周末旅行".utf8), name: "笔记.txt", type: .plainText)
        let png = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aM8kAAAAASUVORK5CYII="))
        let photo = try files.save(png, name: "照片.png", type: .png)
        let message = Message(role: "user", text: "", attachments: [photo, document, notes])

        let responses = try XCTUnwrap(files.input(for: message, api: .responses)["content"] as? [Item])
        XCTAssertEqual(responses.compactMap { $0["type"] as? String }, ["input_image", "input_file", "input_text"])
        XCTAssertEqual(responses[0]["image_url"] as? String, "data:image/png;base64," + png.base64EncodedString())
        XCTAssertEqual(responses[1]["filename"] as? String, "计划.pdf")
        XCTAssertEqual(responses[1]["file_data"] as? String, "data:application/pdf;base64," + pdf.base64EncodedString())
        XCTAssertTrue((responses[2]["text"] as? String)?.contains("周末旅行") == true)

        let anthropic = try XCTUnwrap(files.input(for: message, api: .anthropic)["content"] as? [Item])
        XCTAssertEqual(anthropic.compactMap { $0["type"] as? String }, ["image", "document", "text"])
        XCTAssertEqual((anthropic[0]["source"] as? Item)?["media_type"] as? String, "image/png")
        XCTAssertEqual((anthropic[1]["source"] as? Item)?["data"] as? String, pdf.base64EncodedString())

        try FileManager.default.removeItem(at: files.url(for: photo))
        XCTAssertThrowsError(try files.input(for: message, api: .responses))
    }
}

private final class RecoveredReplyEndpoint: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        do {
            let data = try request.httpBody ?? XCTUnwrap(request.httpBodyStream).readBody()
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? Item)
            if body["tools"] != nil {
                let input = try XCTUnwrap(body["input"] as? [Item])
                XCTAssertEqual(input.compactMap { $0["role"] as? String }, ["user", "assistant", "user"])
                let blocks = try XCTUnwrap(input.first?["content"] as? [Item])
                XCTAssertEqual(blocks.compactMap { $0["text"] as? String }, ["keep.txt\nnotes", "first question"])
                XCTAssertEqual(input.last?["content"] as? String, "follow up")
            }
            let response = try XCTUnwrap(HTTPURLResponse(url: XCTUnwrap(request.url), statusCode: 200, httpVersion: nil,
                                                         headerFields: ["Content-Type": "application/json"]))
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(#"{"output":[{"content":[{"type":"output_text","text":"recovered"}]}]}"#.utf8))
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
}

private final class AttachmentEndpoint: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        do {
            let data = try request.httpBody ?? XCTUnwrap(request.httpBodyStream).readBody()
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? Item)
            let input = try XCTUnwrap(body["input"] as? [Item])
            let blocks = try XCTUnwrap(input.first?["content"] as? [Item])
            XCTAssertEqual(blocks.first?["text"] as? String, "行程.txt\n周末旅行")
            let response = try XCTUnwrap(HTTPURLResponse(url: XCTUnwrap(request.url), statusCode: 503,
                                                        httpVersion: nil, headerFields: nil))
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
}
