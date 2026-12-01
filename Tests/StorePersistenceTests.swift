import XCTest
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

    @MainActor private func openStore() -> PartnerStore {
        PartnerStore(file: file, credentials: CredentialStore(account: UUID().uuidString))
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
