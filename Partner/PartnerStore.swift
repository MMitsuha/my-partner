import Foundation
import Observation
import EventKit

enum Panel: String, Identifiable { case topics, memory, connection; var id: String { rawValue } }

@MainActor @Observable
final class PartnerStore {
    private(set) var library: Library
    private(set) var providers = ProviderCatalog()
    @ObservationIgnored private let credentials: CredentialStore
    var panel: Panel?
    var notice: String?
    private(set) var runningID: UUID?
    private(set) var partial = ""
    private(set) var confirming = Set<UUID>()
    @ObservationIgnored private var run: Task<Void, Never>?
    @ObservationIgnored private var titleTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private let agent: ResponsesAgent
    @ObservationIgnored private let file: URL
    @ObservationIgnored private let reminders = EKEventStore()

    init(file: URL? = nil, agent: ResponsesAgent = ResponsesAgent(), credentials: CredentialStore = CredentialStore()) {
        self.agent = agent
        let appFolder = URL.applicationSupportDirectory.appending(path: "Partner")
        #if DEBUG && targetEnvironment(simulator)
        if let name = ProcessInfo.processInfo.environment["PARTNER_TEST_LIBRARY"], let id = UUID(uuidString: name) {
            self.file = appFolder.appending(path: "UITests/\(id.uuidString).json")
            self.credentials = CredentialStore(account: "uitest-\(id.uuidString)")
        } else {
            self.file = file ?? appFolder.appending(path: "library.json")
            self.credentials = credentials
        }
        #else
        self.file = file ?? appFolder.appending(path: "library.json")
        self.credentials = credentials
        #endif
        library = Library()
        do {
            if FileManager.default.fileExists(atPath: self.file.path) {
                library = try JSONDecoder().decode(Library.self, from: Data(contentsOf: self.file))
            }
        } catch { notice = error.localizedDescription }
        do { providers = try self.credentials.load() } catch { notice = error.localizedDescription }
        if library.conversations.isEmpty {
            let chat = Conversation()
            library.conversations = [chat]
            library.selectedID = chat.id
        }
    }

    var current: Conversation {
        library.conversations.first { $0.id == library.selectedID } ?? library.conversations[0]
    }
    private func changeChat(_ id: UUID, _ edit: (inout Conversation) -> Void) {
        guard let i = library.conversations.firstIndex(where: { $0.id == id }) else { return }
        edit(&library.conversations[i])
        persist()
    }

    private func persist() {
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(library).write(to: file, options: .atomic)
        } catch { notice = "本机保存失败：" + error.localizedDescription }
    }

    func select(_ id: UUID) { library.selectedID = id; panel = nil; persist() }
    func newChat() {
        if let blank = library.conversations.first(where: { $0.messages.isEmpty && $0.draft.isEmpty }) {
            select(blank.id)
        } else {
            let chat = Conversation()
            library.conversations.insert(chat, at: 0)
            select(chat.id)
        }
    }

    func setDraft(_ text: String) { changeChat(current.id) { $0.draft = text } }
    func updateProviders(_ edit: (inout ProviderCatalog) throws -> Void) throws {
        var next = try credentials.load()
        try edit(&next)
        try credentials.save(next)
        providers = next
    }

    func selectProvider(_ id: UUID) throws {
        try updateProviders { catalog in
            guard catalog.profiles.contains(where: { $0.id == id }) else {
                throw PartnerError("此提供商已删除。")
            }
            catalog.selectedID = id
        }
    }

    func send(retry: Bool = false) {
        guard runningID == nil else { return }
        let chat = current
        let text = chat.draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard retry ? chat.messages.last?.role == "user" : !text.isEmpty else { return }
        guard let connection = providers.active?.connection else { panel = .connection; return }
        if !retry {
            changeChat(chat.id) {
                if $0.messages.isEmpty { $0.title = String(text.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(22)) }
                $0.messages.append(Message(role: "user", text: text))
                $0.draft = ""
            }
        }
        let history = current.messages
        let memories = library.memories
        runningID = chat.id
        partial = ""
        run = Task {
            // Coalesce cumulative snapshots so a burst of tokens costs one Markdown layout.
            let (updates, writer) = AsyncStream<String>.makeStream(bufferingPolicy: .bufferingNewest(1))
            let display = Task {
                for await text in updates {
                    guard !Task.isCancelled else { return }
                    partial = text
                    try await Task.sleep(for: .milliseconds(65))
                }
            }
            defer {
                writer.finish()
                display.cancel()
                runningID = nil
                partial = ""
                run = nil
            }
            do {
                let message = try await agent.reply(to: history, memories: memories, using: connection) { writer.yield($0) }
                try Task.checkCancellation()
                changeChat(chat.id) { $0.messages.append(message) }
                updateTitle(for: chat.id, using: connection)
            } catch {
                if !Task.isCancelled { notice = error.localizedDescription }
            }
        }
    }

    func stop() { run?.cancel() }

    private func updateTitle(for id: UUID, using connection: Connection) {
        guard let chat = library.conversations.first(where: { $0.id == id }) else { return }
        titleTasks[id]?.cancel()
        titleTasks[id] = Task { [weak self, agent] in
            let title = try? await agent.conversationTitle(for: chat, using: connection)
            guard !Task.isCancelled, let self else { return }
            titleTasks[id] = nil
            guard let title, title != chat.title,
                  library.conversations.first(where: { $0.id == id })?.messages.last?.id == chat.messages.last?.id else { return }
            changeChat(id) {
                if $0.isPhotoExample { $0.example = .photo }
                $0.title = title
            }
        }
    }

    func forget(_ id: UUID) {
        library.memories.removeAll { $0.id == id }
        for c in library.conversations.indices {
            for m in library.conversations[c].messages.indices {
                if let a = library.conversations[c].messages[m].actions.firstIndex(where: { $0.id == id }) {
                    library.conversations[c].messages[m].actions[a].decision = .dismissed
                }
            }
        }
        persist()
    }

    func decide(_ action: ActionDraft, messageID: UUID, save: Bool) async {
        let chat = current
        guard let stored = chat.messages.first(where: { $0.id == messageID })?.actions.first(where: { $0.id == action.id }),
              stored.decision == .pending, confirming.insert(action.id).inserted else { return }
        defer { confirming.remove(action.id) }
        do {
            if save {
                switch action.kind {
                case .memory: library.memories.append(Memory(id: action.id, text: action.title))
                case .reminder: try await saveReminder(action)
                }
            }
            changeChat(chat.id) {
                guard let m = $0.messages.firstIndex(where: { $0.id == messageID }),
                      let a = $0.messages[m].actions.firstIndex(where: { $0.id == action.id }) else { return }
                $0.messages[m].actions[a].decision = save ? .saved : .dismissed
            }
        } catch { notice = error.localizedDescription }
    }

    private func saveReminder(_ draft: ActionDraft) async throws {
        guard let date = draft.date else { throw PartnerError("提醒缺少时间。") }
        guard try await reminders.requestFullAccessToReminders() else {
            throw PartnerError("请在系统设置中允许 Partner 访问提醒事项，然后再点添加。")
        }
        guard let calendar = reminders.defaultCalendarForNewReminders() else { throw PartnerError("请先在系统提醒事项中创建一个列表。") }
        let marker = URL(string: "partner://reminder/" + draft.id.uuidString)
        let existing: [EKReminder] = await withCheckedContinuation { continuation in
            reminders.fetchReminders(matching: reminders.predicateForReminders(in: [calendar])) {
                continuation.resume(returning: $0 ?? [])
            }
        }
        if existing.contains(where: { $0.url == marker }) { return }
        let item = EKReminder(eventStore: reminders)
        item.calendar = calendar
        item.title = draft.title
        item.url = marker
        item.dueDateComponents = Calendar.current.dateComponents([.calendar,.timeZone,.year,.month,.day,.hour,.minute], from: date)
        item.addAlarm(EKAlarm(absoluteDate: date))
        try reminders.save(item, commit: true)
    }

    func openExample() {
        if let existing = library.conversations.first(where: \.isPhotoExample) {
            select(existing.id)
            return
        }
        let demo = Conversation(title: Conversation.photoExampleTitle, messages: [
            Message(role: "user", text: Opening.photo.prompt),
            Message(role: "assistant", text: "要不要给这卷胶片起个题目？\n\n比如「楼下的光」。出门时看一眼楼梯间，回来时再看一眼，同一个地方就有了两张完全不同的照片。")
        ], example: .photo)
        library.conversations.insert(demo, at: 0)
        select(demo.id)
    }

    var exampleChoices: [String] {
        guard current.isPhotoExample else { return [] }
        switch current.messages.last?.text {
        case let s? where s.hasPrefix("要不要给这卷胶片"): return ["给我三道拍摄小题", "其实就想聊聊"]
        case let s? where s.hasPrefix("《楼下的光》"): return ["周六上午九点提醒我带相机"]
        default: return []
        }
    }

    func chooseExample(_ choice: String) {
        guard exampleChoices.contains(choice), runningID == nil else { return }
        var reply = Message(role: "assistant", text: "")
        let title: String
        switch choice {
        case "其实就想聊聊":
            title = "聊聊那卷胶片 · 示例"
            reply.text = "那卷胶片里已经拍了什么？隔几个月才洗出来，前半卷有时像以前的自己寄来的一封信。"
        case "给我三道拍摄小题":
            title = "楼下的光：三道拍摄小题 · 示例"
            reply.text = "《楼下的光》\n\n逆光 · 在楼梯间找一处透光的边缘。\n反光 · 让橱窗里的倒影和路人同框。\n余光 · 回来时，从早上站过的位置再拍一张。"
        default:
            title = "周六带相机的提醒 · 示例"
            guard let date = Calendar.current.nextDate(after: Date(), matching: DateComponents(hour: 9, minute: 0, weekday: 7), matchingPolicy: .nextTime) else { return }
            reply.text = "时间和内容在这里。点添加就能写入系统提醒事项。"
            reply.actions = [ActionDraft(kind: .reminder, title: "带上相机，出门找三种光", date: date)]
        }
        changeChat(current.id) {
            $0.example = .photo
            $0.title = title
            $0.messages += [Message(role: "user", text: choice), reply]
        }
    }
}
