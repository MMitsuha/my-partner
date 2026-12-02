import XCTest
@testable import Partner

final class ConversationSyncTests: XCTestCase {
    func testOfflineRepliesAndLocalDraftSurviveMerge() throws {
        let first = Message(role: "user", text: "start")
        let chat = Conversation(title: "Topic", messages: [first], draft: "private draft")
        let base = CloudTopic(chat)
        var phone = base
        phone.messages.append(Message(role: "user", text: "phone"))
        var mac = base
        mac.messages.append(Message(role: "user", text: "mac"))
        mac.title = "Updated title"

        let merged = CloudTopic.merge(base: base, local: phone, remote: mac)
        XCTAssertEqual(merged.messages.map(\.text), ["start", "mac", "phone"])
        XCTAssertEqual(merged.title, mac.title)
        XCTAssertEqual(CloudTopic.merge(base: base, local: phone, remote: merged), merged)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(merged), as: UTF8.self).contains("private draft"))
    }

    func testRemovedMessageAndRemovedFileDoNotReturnAfterOfflineEdit() {
        let file = ChatAttachment(id: UUID(), name: "note", mimeType: "text/plain")
        let first = Message(role: "user", text: "hello", attachments: [file])
        let second = Message(role: "user", text: "", attachments: [file])
        let base = CloudTopic(Conversation(messages: [first, second]))
        var phone = base
        phone.messages.removeLast()
        phone.messages[0].attachments = []
        var mac = base
        mac.messages.append(Message(role: "assistant", text: "reply"))
        let merged = CloudTopic.merge(base: base, local: mac, remote: phone)
        XCTAssertEqual(merged.messages.map(\.text), ["hello", "reply"])
        XCTAssertEqual(merged.messages[0].attachments?.count, 0)
    }
}

private actor FixtureCloud: ConversationSyncing {
    private var topics: [UUID: CloudTopic] = [:]
    private var blobs: [UUID: Data] = [:]
    func account() -> String { "fixture" }

    func exchange(local: [UUID: CloudTopic], checkpoint: CloudCheckpoint, files: AttachmentFiles) throws -> CloudCheckpoint {
        for (id, topic) in local {
            topics[id] = topics[id].map { CloudTopic.merge(base: checkpoint.topics[id], local: topic, remote: $0) } ?? topic
        }
        for attachment in topics.values.flatMap(\.attachments) {
            let url = files.url(for: attachment)
            if let data = blobs[attachment.id] {
                try FileManager.default.createDirectory(at: files.directory, withIntermediateDirectories: true)
                try data.write(to: url)
            } else {
                blobs[attachment.id] = try Data(contentsOf: url)
            }
        }
        return CloudCheckpoint(account: checkpoint.account, topics: topics)
    }
}

extension ConversationSyncTests {
    @MainActor func testTwoStoresSyncSentHistoryAndFilesAndRetainLocalStateAfterRestart() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let cloud = FixtureCloud()
        func open(_ name: String) -> PartnerStore {
            PartnerStore(file: root.appending(path: "\(name)/library.json"),
                         credentials: CredentialStore(account: UUID().uuidString), makeSync: { cloud })
        }
        func waitForSync(_ store: PartnerStore) async throws {
            let deadline = ContinuousClock.now + .seconds(3)
            while store.isSyncing && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertFalse(store.isSyncing)
        }
        let phone = open("phone")
        let file = try phone.attachmentFiles.save(Data("sent".utf8), name: "note.txt", type: .plainText)
        let card = ActionDraft(kind: .memory, title: "remember", decision: .pending)
        let message = Message(role: "assistant", text: "history", actions: [card], attachments: [file])
        let chat = Conversation(title: "Synced", messages: [message], draft: "private")
        let phoneFile = root.appending(path: "phone/library.json")
        try JSONEncoder().encode(Library(conversations: [chat], selectedID: chat.id)).write(to: phoneFile)
        let sender = open("phone")
        XCTAssertFalse(sender.syncEnabled)
        sender.setSyncEnabled(true)
        try await waitForSync(sender)

        let mac = open("mac")
        mac.setDraft("mac draft")
        let selected = mac.current.id
        mac.setSyncEnabled(true)
        try await waitForSync(mac)
        XCTAssertEqual(mac.current.id, selected)
        XCTAssertEqual(mac.current.draft, "mac draft")
        mac.select(chat.id)
        XCTAssertEqual(mac.current.messages, [message])
        XCTAssertTrue(mac.current.draft.isEmpty)
        XCTAssertEqual(try Data(contentsOf: mac.attachmentFiles.url(for: file)), Data("sent".utf8))
        await mac.decide(card, messageID: message.id, save: true)
        XCTAssertTrue(mac.library.memories.isEmpty)
        XCTAssertEqual(mac.current.messages[0].actions[0].decision, .pending)

        let reopened = open("mac")
        XCTAssertTrue(reopened.syncEnabled)
        reopened.setSyncEnabled(false)
        XCTAssertEqual(reopened.current.messages, [message])
        XCTAssertFalse(open("mac").syncEnabled)
    }

    func testChangesDuringSyncKeepNewLocalMessagesAndDraft() {
        let chat = Conversation(messages: [Message(role: "user", text: "start")])
        var library = Library(conversations: [chat], selectedID: chat.id)
        let sent = library.syncTopics
        var remote = CloudTopic(chat)
        remote.messages.append(Message(role: "assistant", text: "remote"))
        library.conversations[0].messages.append(Message(role: "user", text: "during request"))
        library.conversations[0].draft = "typing"
        library.applyCloud(CloudCheckpoint(account: "test", topics: [chat.id: remote]), sent: sent)
        XCTAssertEqual(library.conversations[0].messages.map(\.text), ["start", "remote", "during request"])
        XCTAssertEqual(library.conversations[0].draft, "typing")
        XCTAssertEqual(library.cloud?.topics[chat.id], remote)
    }
}
