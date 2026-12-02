import XCTest
import Security
@testable import Partner

final class StorePersistenceTests: XCTestCase {
    private let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    private var file: URL { folder.appending(path: "library.json") }

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: folder)
    }

    @MainActor private func openStore(contacts: ContactsTool? = nil) -> PartnerStore {
        PartnerStore(file: file, credentials: CredentialStore(account: UUID().uuidString), contactsTool: contacts)
    }

    @MainActor private func contactTool(authorize: @escaping () async throws -> Bool = { true },
                                        write: @escaping (ContactChanges) async throws -> Void) throws -> ContactsTool {
        let suite = "Partner.StorePersistenceTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        let tool = ContactsTool(defaults: defaults, authorize: authorize, find: { _ in [] }, write: write)
        tool.isWriteEnabled = true
        return tool
    }

    @MainActor private func seedContactDraft(decision: Decision = .pending) throws -> (ActionDraft, UUID) {
        let changes = ContactChanges(targetID: nil, givenName: "Taylor", familyName: nil, phone: nil, email: nil)
        let draft = ActionDraft(kind: .newContact, title: "Taylor", contact: changes, decision: decision)
        let message = Message(role: "assistant", text: "", actions: [draft])
        let chat = Conversation(messages: [message])
        try JSONEncoder().encode(Library(conversations: [chat], selectedID: chat.id)).write(to: file)
        return (draft, message.id)
    }

    @MainActor func testContactCreationWaitsForSuccessfulLocalSave() async throws {
        let (draft, messageID) = try seedContactDraft()
        var writes = 0
        let tool = try contactTool { _ in writes += 1 }
        let store = openStore(contacts: tool)
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)

        await store.decide(draft, messageID: messageID, save: true)
        XCTAssertEqual(writes, 0)
        XCTAssertEqual(store.current.messages.first?.actions.first?.decision, .pending)
        XCTAssertNotNil(store.notice)
    }

    @MainActor func testContactCreatedBeforeFinalSaveCanBeReconciledAfterRestart() async throws {
        let (draft, messageID) = try seedContactDraft()
        let file = self.file
        let backup = folder.appending(path: "before-creation.json")
        var writes = 0
        let tool = try contactTool { _ in
            writes += 1
            try FileManager.default.moveItem(at: file, to: backup)
            try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        }
        let store = openStore(contacts: tool)
        await store.decide(draft, messageID: messageID, save: true)
        XCTAssertNotNil(store.notice)
        XCTAssertEqual(writes, 1)

        try FileManager.default.removeItem(at: file)
        try FileManager.default.moveItem(at: backup, to: file)
        let restored = openStore(contacts: tool)
        XCTAssertEqual(restored.current.messages.first?.actions.first?.decision, .contactCreationUnverified)
        await restored.decide(draft, messageID: messageID, save: true)
        XCTAssertEqual(writes, 1)
        restored.resolveContactCreation(draft, messageID: messageID, wasCreated: true)
        XCTAssertEqual(openStore().current.messages.first?.actions.first?.decision, .saved)
        XCTAssertEqual(writes, 1)
    }

    @MainActor func testContactReportedMissingReturnsToPendingWithoutWriting() async throws {
        let (draft, messageID) = try seedContactDraft(decision: .contactCreationUnverified)
        var writes = 0
        let tool = try contactTool { _ in writes += 1 }
        let store = openStore(contacts: tool)
        store.resolveContactCreation(draft, messageID: messageID, wasCreated: false)
        XCTAssertEqual(writes, 0)
        let restored = openStore(contacts: tool)
        XCTAssertEqual(restored.current.messages.first?.actions.first?.decision, .pending)

        await restored.decide(draft, messageID: messageID, save: true)
        XCTAssertEqual(writes, 1)
        XCTAssertEqual(openStore().current.messages.first?.actions.first?.decision, .saved)
    }

    @MainActor func testContactCreationCanRetryAfterAccessIsGranted() async throws {
        // Read a pending card in the on-disk format used before contact creation recovery.
        let archive = #"""
        {"conversations":[{"id":"951BB8DE-447B-4DF0-B45C-E4F23F2AA985","title":"Contacts","draft":"",
          "messages":[{"id":"0EDF2140-0852-482E-8379-9C30B9725E09","role":"assistant","text":"",
            "actions":[{"id":"3BEBEDA3-4A82-4742-AEC8-4A0C620495D8","kind":"new_contact",
              "title":"Taylor","decision":"pending","contact":{"givenName":"Taylor"}}]}]}],"memories":[]}
        """#
        try Data(archive.utf8).write(to: file)
        var granted = false
        var writes = 0
        let tool = try contactTool(authorize: { granted }) { _ in writes += 1 }
        let store = openStore(contacts: tool)
        let message = try XCTUnwrap(store.current.messages.first)
        let draft = try XCTUnwrap(message.actions.first)
        let messageID = message.id
        await store.decide(draft, messageID: messageID, save: true)
        XCTAssertEqual(writes, 0)
        XCTAssertNotNil(store.notice)
        let restored = openStore(contacts: tool)
        XCTAssertEqual(restored.current.messages.first?.actions.first?.decision, .pending)

        granted = true
        await restored.decide(draft, messageID: messageID, save: true)
        XCTAssertEqual(writes, 1)
        XCTAssertEqual(openStore().current.messages.first?.actions.first?.decision, .saved)
    }

    @MainActor func testUnreadableLibrarySurvivesEditingAndTopicCreation() throws {
        let original = Data("{broken".utf8)
        try original.write(to: file)
        let store = openStore()
        store.setDraft("new draft")
        store.newChat()
        XCTAssertEqual(try Data(contentsOf: file), original)
    }

    @MainActor func testTypingCoalescesWritesAndEventuallyPersistsLatestDraft() async throws {
        let store = openStore()
        store.setDraft("a")
        store.setDraft("abc")
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        let deadline = ContinuousClock.now + .seconds(3)
        while !FileManager.default.fileExists(atPath: file.path), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(openStore().current.draft, "abc")
    }

    @MainActor func testRetryRestoresTemporarilyUnreadableLibrary() throws {
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        let store = openStore()
        XCTAssertNotNil(store.libraryLoadError)
        store.archiveUnreadableLibrary()
        XCTAssertNotNil(store.libraryLoadError)
        try FileManager.default.removeItem(at: file)
        let chat = Conversation(draft: "recovered")
        try JSONEncoder().encode(Library(conversations: [chat], selectedID: chat.id)).write(to: file)
        store.retryLibraryLoad()
        XCTAssertNil(store.libraryLoadError)
        XCTAssertEqual(store.current.id, chat.id)
        XCTAssertEqual(store.current.draft, "recovered")
    }

    @MainActor func testArchiveKeepsOriginalBytesWhenStartingOver() throws {
        let bytes = Data("{incompatible".utf8)
        try bytes.write(to: file)
        let store = openStore()
        store.archiveUnreadableLibrary()
        XCTAssertNil(store.libraryLoadError)
        store.setDraft("fresh")
        store.flushDraft()
        let backups = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent != "library.json" }
        XCTAssertEqual(backups.count, 1)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(backups.first)), bytes)
        XCTAssertEqual(openStore().current.draft, "fresh")
    }

    @MainActor func testFlushWritesLatestDraftAndTopicChangeCannotBeOverwritten() async throws {
        let store = openStore()
        let id = store.current.id
        store.setDraft("leaving now")
        store.flushDraft()
        XCTAssertEqual(openStore().current.draft, "leaving now")
        store.setDraft("latest")
        store.newChat()
        let newID = store.current.id
        try await Task.sleep(for: .milliseconds(450))
        let restored = openStore()
        XCTAssertEqual(restored.current.id, newID)
        XCTAssertEqual(restored.library.conversations.first { $0.id == id }?.draft, "latest")
    }

    @MainActor func testFailedSendKeepsDraftAndAttachmentsForRetry() throws {
        let files = AttachmentFiles(directory: folder.appending(path: "Attachments"))
        let attachment = try files.save(Data("notes".utf8), name: "notes.txt", type: .plainText)
        let chat = Conversation(title: "Original", draftAttachments: [attachment])
        try JSONEncoder().encode(Library(conversations: [chat], selectedID: chat.id)).write(to: file)
        let credentials = CredentialStore(account: UUID().uuidString)
        defer {
            SecItemDelete([kSecClass as String: kSecClassGenericPassword,
                           kSecAttrService as String: "app.mypartner.native.connection",
                           kSecAttrAccount as String: credentials.account] as CFDictionary)
        }
        let store = PartnerStore(file: file, credentials: credentials)
        try store.updateProviders {
            try $0.save(ModelProvider(connection: Connection(base: "https://fixture.invalid/v1", model: "test", key: "fixture")))
        }
        store.setDraft("unsent message")
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)

        store.send()
        defer { store.stop() }
        XCTAssertNil(store.runningID)
        XCTAssertNotNil(store.notice)
        XCTAssertTrue(store.current.messages.isEmpty)
        XCTAssertEqual(store.current.title, "Original")
        XCTAssertEqual(store.current.draft, "unsent message")
        XCTAssertEqual(store.current.draftAttachments?.map(\.id), [attachment.id])

        try FileManager.default.removeItem(at: file)
        store.flushDraft()
        XCTAssertEqual(openStore().current.draft, "unsent message")
        XCTAssertEqual(openStore().current.draftAttachments?.map(\.id), [attachment.id])
    }

    @MainActor func testFailedAttachmentRemovalKeepsChipAndFileForRetry() throws {
        let files = AttachmentFiles(directory: folder.appending(path: "Attachments"))
        let attachment = try files.save(Data("notes".utf8), name: "notes.txt", type: .plainText)
        let chat = Conversation(draftAttachments: [attachment])
        let archive = try JSONEncoder().encode(Library(conversations: [chat], selectedID: chat.id))
        try archive.write(to: file)
        let store = openStore()

        try FileManager.default.removeItem(at: file)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        store.removeAttachment(attachment, from: chat.id)
        XCTAssertEqual(store.current.draftAttachments?.first?.id, attachment.id)
        XCTAssertTrue(FileManager.default.fileExists(atPath: files.url(for: attachment).path))

        try FileManager.default.removeItem(at: file)
        try archive.write(to: file)
        store.removeAttachment(attachment, from: chat.id)
        XCTAssertTrue(openStore().current.draftAttachments?.isEmpty == true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: files.url(for: attachment).path))
    }
}
