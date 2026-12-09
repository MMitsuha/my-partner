import Foundation
import Observation
import CloudKit
#if os(iOS)
import UIKit
#endif

enum Panel: String, Identifiable {
    case topics, memory, connection
    #if os(iOS)
    case settings
    #endif
    var id: String { rawValue }
}

@MainActor @Observable
final class PartnerStore {
    private(set) var library: Library
    private(set) var providers = ProviderCatalog()
    let calendarTool: CalendarTool
    let locationTool: LocationTool
    let contactsTool: ContactsTool
    let fetchTool: FetchTool
    let placeSearchTool: PlaceSearchTool
    let weatherTool: WeatherTool
    let healthTool: HealthTool
    let clipboardTool: ClipboardTool
    let reminderTool: ReminderTool
    let geofenceTool: GeofenceTool
    let webSearchTool: WebSearchTool
    let replyNotifier: ReplyNotifier
    @ObservationIgnored private let credentials: CredentialStore
    var panel: Panel?
    var notice: String?
    private(set) var runningID: UUID?
    private(set) var partial: Message?
    private(set) var confirming = Set<UUID>()
    @ObservationIgnored private var appIsActive = true
    #if os(iOS)
    @ObservationIgnored private var backgroundReservation = UIBackgroundTaskIdentifier.invalid
    #endif
    @ObservationIgnored private var run: Task<Void, Never>?
    @ObservationIgnored private var titleTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private let makeSync: () throws -> any ConversationSyncing
    @ObservationIgnored private let agent: ResponsesAgent
    @ObservationIgnored private let file: URL
    private let notificationTool = NotificationTool()
    private let mailTool = MailTool()
    @ObservationIgnored private let saveQueue = DispatchQueue(label: "Partner.library.save")
    @ObservationIgnored private var draftSave: Task<Void, Never>?
    @ObservationIgnored private var promptSave: Task<Void, Never>?
    @ObservationIgnored private var hasUnsavedDraft = false
    @ObservationIgnored private var hasUnsavedPrompt = false
    private(set) var libraryLoadError: Error?

    init(file: URL? = nil, agent: ResponsesAgent = ResponsesAgent(), credentials: CredentialStore = CredentialStore(),
         calendarTool: CalendarTool? = nil, contactsTool: ContactsTool? = nil, fetchTool: FetchTool? = nil,
         placeSearchTool: PlaceSearchTool? = nil, weatherTool: WeatherTool? = nil, healthTool: HealthTool? = nil,
         clipboardTool: ClipboardTool? = nil, reminderTool: ReminderTool? = nil,
         geofenceTool: GeofenceTool? = nil, webSearchTool: WebSearchTool? = nil, replyNotifier: ReplyNotifier? = nil,
         makeSync: @escaping () throws -> any ConversationSyncing = { try CloudConversationSync() }) {
        self.makeSync = makeSync
        self.agent = agent
        let appFolder = URL.applicationSupportDirectory.appending(path: "Partner")
        var defaults = UserDefaults.standard
        #if DEBUG && targetEnvironment(simulator)
        if let name = ProcessInfo.processInfo.environment["PARTNER_TEST_LIBRARY"], let id = UUID(uuidString: name) {
            self.file = appFolder.appending(path: "UITests/\(id.uuidString).json")
            self.credentials = CredentialStore(account: "uitest-\(id.uuidString)")
            defaults = UserDefaults(suiteName: "Partner.UITests.\(id.uuidString)") ?? .standard
        } else {
            self.file = file ?? appFolder.appending(path: "library.json")
            self.credentials = credentials
        }
        #else
        self.file = file ?? appFolder.appending(path: "library.json")
        self.credentials = credentials
        #endif
        self.calendarTool = calendarTool ?? CalendarTool(defaults: defaults)
        locationTool = LocationTool(defaults: defaults)
        self.contactsTool = contactsTool ?? ContactsTool(defaults: defaults)
        self.fetchTool = fetchTool ?? FetchTool(defaults: defaults)
        self.placeSearchTool = placeSearchTool ?? PlaceSearchTool(defaults: defaults)
        self.weatherTool = weatherTool ?? WeatherTool(defaults: defaults)
        self.healthTool = healthTool ?? HealthTool(defaults: defaults)
        self.clipboardTool = clipboardTool ?? ClipboardTool(defaults: defaults)
        self.reminderTool = reminderTool ?? ReminderTool(defaults: defaults)
        self.geofenceTool = geofenceTool ?? GeofenceTool(defaults: defaults)
        self.webSearchTool = webSearchTool ?? WebSearchTool()
        self.replyNotifier = replyNotifier ?? ReplyNotifier(defaults: defaults)
        let chat = Conversation()
        library = Library(conversations: [chat], selectedID: chat.id)
        loadLibrary()
        self.geofenceTool.sync(library.geofences ?? [])
        do { providers = try self.credentials.load() } catch { notice = error.localizedDescription }
    }

    private func loadLibrary() {
        do {
            var saved = try JSONDecoder().decode(Library.self, from: Data(contentsOf: file))
            if saved.conversations.isEmpty {
                let chat = Conversation()
                saved.conversations = [chat]
                saved.selectedID = chat.id
            }
            library = saved
            libraryLoadError = nil
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            libraryLoadError = nil
        } catch {
            libraryLoadError = error
        }
    }

    func retryLibraryLoad() {
        guard libraryLoadError != nil else { return }
        loadLibrary()
    }

    func archiveUnreadableLibrary() {
        // The file may have become accessible since the recovery screen appeared.
        retryLibraryLoad()
        guard libraryLoadError is DecodingError else { return }
        let backup = file.deletingPathExtension().appendingPathExtension("unreadable-\(UUID().uuidString).json")
        do {
            try FileManager.default.moveItem(at: file, to: backup)
            libraryLoadError = nil
        } catch {
            notice = error.localizedDescription
        }
    }

    var attachmentFiles: AttachmentFiles {
        AttachmentFiles(directory: file.deletingLastPathComponent().appending(path: "Attachments"))
    }
    private(set) var importingAttachments = Set<UUID>()

    private var currentIndex: Int {
        library.conversations.firstIndex { $0.id == library.selectedID } ?? 0
    }
    var current: Conversation { library.conversations[currentIndex] }
    private func changeChat(_ id: UUID, _ edit: (inout Conversation) -> Void) {
        guard let i = library.conversations.firstIndex(where: { $0.id == id }) else { return }
        edit(&library.conversations[i])
        if persist() { syncNow() }
    }

    private func saveChat(_ updated: Conversation, at index: Int) -> Bool {
        let original = library.conversations[index]
        library.conversations[index] = updated
        guard persist() else {
            library.conversations[index] = original
            return false
        }
        syncNow()
        return true
    }

    @discardableResult private func persist() -> Bool {
        guard libraryLoadError == nil else { return false }
        draftSave?.cancel()
        draftSave = nil
        promptSave?.cancel()
        promptSave = nil
        do {
            // Any earlier background draft write must finish before this newer snapshot.
            let snapshot = library
            try saveQueue.sync { [file] in try Self.write(snapshot, to: file) }
            hasUnsavedDraft = false
            hasUnsavedPrompt = false
            return true
        } catch {
            notice = String(localized: "本机保存失败：\(error.localizedDescription)")
            return false
        }
    }

    private nonisolated static func write(_ library: Library, to file: URL) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(library).write(to: file, options: .atomic)
    }

    func flushDraft() {
        if hasUnsavedDraft || hasUnsavedPrompt { persist() }
    }

    var syncEnabled: Bool { library.syncEnabled == true }
    private(set) var isSyncing = false
    private(set) var syncStatus: String?
    @ObservationIgnored private var syncTask: Task<Void, Never>?
    @ObservationIgnored private var canBindNewAccount = false
    @ObservationIgnored private var retryAfter: Date?

    func setSyncEnabled(_ enabled: Bool) {
        guard libraryLoadError == nil, syncEnabled != enabled else { return }
        let original = library.syncEnabled
        library.syncEnabled = enabled
        guard persist() else { library.syncEnabled = original; return }
        syncTask?.cancel()
        syncTask = nil
        isSyncing = false
        syncStatus = nil
        retryAfter = nil
        canBindNewAccount = enabled
        if enabled { syncNow() }
    }

    func cloudAccountChanged() {
        syncTask?.cancel()
        syncTask = nil
        isSyncing = false
        canBindNewAccount = false
        retryAfter = nil
        syncNow()
    }

    func syncNow() {
        guard syncEnabled, libraryLoadError == nil, !isSyncing,
              retryAfter.map({ $0 <= Date() }) ?? true else { return }
        isSyncing = true
        syncTask = Task {
            defer {
                if !Task.isCancelled {
                    isSyncing = false
                    syncTask = nil
                }
            }
            do {
                let sync = try makeSync()
                let account = try await sync.account()
                try Task.checkCancellation()
                if library.cloud?.account != account {
                    guard library.cloud == nil || canBindNewAccount else {
                        throw PartnerError("iCloud 账户已更换。要将本机对话同步到当前账户，请关闭后重新开启同步。")
                    }
                    let previous = library.cloud
                    library.cloud = CloudCheckpoint(account: account)
                    guard persist() else { library.cloud = previous; syncStatus = notice; return }
                }
                canBindNewAccount = false
                guard let checkpoint = library.cloud else { return }
                let sent = library.syncTopics
                let next = try await sync.exchange(local: sent, checkpoint: checkpoint, files: attachmentFiles)
                try Task.checkCancellation()
                if next != checkpoint {
                    let previous = library
                    library.applyCloud(next, sent: sent)
                    guard persist() else { library = previous; syncStatus = notice; return }
                    let oldFiles = Set(previous.conversations.flatMap { CloudTopic($0).attachments })
                    let newFiles = Set(library.conversations.flatMap { CloudTopic($0).attachments })
                    for file in oldFiles.subtracting(newFiles) { deleteAttachmentFile(file) }
                }
                syncStatus = String(localized: "上次同步：\(Date().formatted(date: .omitted, time: .standard))")
            } catch {
                guard !Task.isCancelled else { return }
                if let cloudError = error as? CKError,
                   [.zoneNotFound, .userDeletedZone].contains(cloudError.code) {
                    // Respect deletion in iCloud storage settings. Re-seeding requires
                    // the user to turn sync on again, while local history stays available.
                    let previous = library
                    library.syncEnabled = false
                    library.cloud = nil
                    guard persist() else { library = previous; syncStatus = notice; return }
                    notice = String(localized: "iCloud 中的对话存储已删除。已关闭同步，本机对话已保留。")
                } else {
                    syncStatus = error.localizedDescription
                    if let delay = (error as? CKError)?.retryAfterSeconds { retryAfter = Date().addingTimeInterval(delay) }
                }
            }
        }
    }

    func select(_ id: UUID) { library.selectedID = id; panel = nil; persist() }
    func newChat() {
        guard libraryLoadError == nil else { return }
        if let blank = library.conversations.first(where: { $0.isBlank && !importingAttachments.contains($0.id) }) {
            select(blank.id)
        } else {
            let chat = Conversation()
            library.conversations.insert(chat, at: 0)
            select(chat.id)
        }
    }

    func setDraft(_ text: String) {
        let id = current.id
        guard libraryLoadError == nil, let index = library.conversations.firstIndex(where: { $0.id == id }),
              library.conversations[index].draft != text else { return }
        library.conversations[index].draft = text
        hasUnsavedDraft = true
        draftSave?.cancel()
        draftSave = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            guard let self else { return }
            let snapshot = library
            let result = await withCheckedContinuation { continuation in
                self.saveQueue.async { [file = self.file] in
                    continuation.resume(returning: Result { try Self.write(snapshot, to: file) })
                }
            }
            guard !Task.isCancelled else { return }
            draftSave = nil
            switch result {
            case .success: hasUnsavedDraft = false
            case .failure(let error): notice = String(localized: "本机保存失败：\(error.localizedDescription)")
            }
        }
    }

    func setSearchSettings(_ provider: WebSearchTool.Provider, key: String) {
        do {
            try webSearchTool.setSettings(WebSearchTool.Settings(provider: provider, key: key))
        } catch { notice = error.localizedDescription }
    }

    // The prompt is stored as typed; replies trim it before attaching it to the instructions.
    func setCustomPrompt(_ text: String) {
        library.customPrompt = text.isEmpty ? nil : text
        hasUnsavedPrompt = true
        promptSave?.cancel()
        promptSave = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            guard let self, !Task.isCancelled else { return }
            promptSave = nil
            persist()
        }
    }

    func importAttachment(to chatID: UUID, load: @escaping (AttachmentFiles) async throws -> ChatAttachment) {
        guard importingAttachments.insert(chatID).inserted else { return }
        Task {
            defer { importingAttachments.remove(chatID) }
            do {
                let attachment = try await load(attachmentFiles)
                changeChat(chatID) {
                    $0.draftAttachments = ($0.draftAttachments ?? []) + [attachment]
                }
            } catch { notice = error.localizedDescription }
        }
    }

    func removeAttachment(_ attachment: ChatAttachment, from chatID: UUID, messageID: UUID? = nil) {
        guard let index = library.conversations.firstIndex(where: { $0.id == chatID }) else { return }
        var updated = library.conversations[index]
        if let messageID {
            guard runningID != chatID,
                  let position = updated.messages.firstIndex(where: { $0.id == messageID && $0.role == "user" }),
                  updated.messages[position].attachments?.contains(where: { $0.id == attachment.id }) == true else { return }
            updated.messages[position].attachments?.removeAll { $0.id == attachment.id }
            if updated.messages[position].attachments?.isEmpty == true && updated.messages[position].context.isEmpty {
                if position == updated.messages.count - 1 {
                    updated.messages.removeLast()
                } else {
                    updated.messages[position].text = String(localized: "（附件已移除）")
                }
            }
        } else {
            guard updated.draftAttachments?.contains(where: { $0.id == attachment.id }) == true else { return }
            updated.draftAttachments?.removeAll { $0.id == attachment.id }
        }
        guard saveChat(updated, at: index) else { return }
        deleteAttachmentFile(attachment)
    }

    private func deleteAttachmentFile(_ attachment: ChatAttachment) {
        let isReferenced = library.conversations.contains { chat in
            chat.draftAttachments?.contains { $0.id == attachment.id } == true ||
            chat.messages.contains { message in message.attachments?.contains { $0.id == attachment.id } == true }
        }
        guard !isReferenced else { return }
        do { try FileManager.default.removeItem(at: attachmentFiles.url(for: attachment)) }
        catch let error as CocoaError where error.code == .fileNoSuchFile { return }
        catch { notice = error.localizedDescription }
    }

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
        let index = currentIndex
        var chat = library.conversations[index]
        let text = chat.draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard retry ? chat.messages.last?.role == "user" : (chat.canSendDraft && !importingAttachments.contains(chat.id)) else { return }
        guard let connection = providers.active?.connection else { panel = .connection; return }
        var attachments = chat.messages.flatMap { $0.attachments ?? [] }
        if !retry { attachments += chat.draftAttachments ?? [] }
        do {
            try attachmentFiles.validateForSending(attachments, using: connection)
        } catch {
            notice = error.localizedDescription
            return
        }
        if !retry {
            if chat.messages.isEmpty {
                let title = text.isEmpty ? (chat.draftAttachments?.first?.name ?? chat.title) : text
                chat.title = String(title.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(22))
            }
            chat.messages.append(Message(role: "user", text: text, attachments: chat.draftAttachments))
            chat.draftAttachments = nil
            chat.draft = ""
            guard saveChat(chat, at: index) else { return }
        }
        let history = chat.messages
        let memories = library.memories
        let customPrompt = library.customPrompt
        let pending = Message(role: "assistant", text: "")
        runningID = chat.id
        partial = pending
        run = Task {
            // Coalesce cumulative snapshots so a burst of tokens costs one Markdown layout.
            let (updates, writer) = AsyncStream<ReplyProgress>.makeStream(bufferingPolicy: .bufferingNewest(1))
            let display = Task {
                for await progress in updates {
                    guard !Task.isCancelled else { return }
                    var message = pending
                    message.text = progress.text
                    message.reasoning = progress.reasoning
                    partial = message
                    try await Task.sleep(for: .milliseconds(65))
                }
            }
            defer {
                writer.finish()
                display.cancel()
                runningID = nil
                partial = nil
                run = nil
                endBackgroundReservation()
            }
            do {
                var message = try await agent.reply(to: history, memories: memories, using: connection,
                                                    files: attachmentFiles, calendarTool: calendarTool,
                                                    locationTool: locationTool, contactsTool: contactsTool,
                                                    fetchTool: fetchTool, placeSearchTool: placeSearchTool,
                                                    weatherTool: weatherTool, healthTool: healthTool,
                                                    clipboardTool: clipboardTool, reminderTool: reminderTool,
                                                    geofenceTool: geofenceTool, webSearchTool: webSearchTool,
                                                    customPrompt: customPrompt) { writer.yield($0) }
                try Task.checkCancellation()
                message.id = pending.id
                changeChat(chat.id) { $0.messages.append(message) }
                updateTitle(for: chat.id, using: connection)
                notifyReply(for: chat, text: message.text)
            } catch {
                if !Task.isCancelled { notice = error.localizedDescription }
            }
        }
    }

    func stop() { run?.cancel() }

    /// PartnerApp reports scene transitions. A reply finishing while the user is away from
    /// its conversation earns a notification instead of an update nobody saw.
    func setAppActive(_ active: Bool) { appIsActive = active }

    /// iOS suspends the app shortly after it leaves the foreground. A reply still in flight
    /// gets a short reserved window so it can finish and notify.
    func appDidEnterBackground() {
        #if os(iOS)
        guard runningID != nil, backgroundReservation == .invalid else { return }
        backgroundReservation = UIApplication.shared.beginBackgroundTask(withName: "Partner.reply") { [weak self] in
            Task { @MainActor in self?.endBackgroundReservation() }
        }
        #endif
    }

    private func endBackgroundReservation() {
        #if os(iOS)
        guard backgroundReservation != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundReservation)
        backgroundReservation = .invalid
        #endif
    }

    private func notifyReply(for chat: Conversation, text: String) {
        guard replyNotifier.isEnabled, !appIsActive || library.selectedID != chat.id else { return }
        let body = ReplyNotifier.preview(of: text)
        replyNotifier.post(title: chat.title,
                           body: body.isEmpty ? String(localized: "回复已到达，打开 Partner 查看。") : body)
    }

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
        if persist() { syncNow() }
    }

    func decide(_ action: ActionDraft, messageID: UUID, save: Bool) async {
        let chat = current
        guard library.importedActions?.contains(action.id) != true,
              let stored = chat.messages.first(where: { $0.id == messageID })?.actions.first(where: { $0.id == action.id }),
              stored.decision == .pending, confirming.insert(action.id).inserted else { return }
        defer { confirming.remove(action.id) }
        do {
            if save {
                switch stored.kind {
                case .memory: library.memories.append(Memory(id: stored.id, text: stored.title))
                case .reminder: try await reminderTool.save(stored)
                case .calendarEvent: try await calendarTool.save(stored)
                case .newContact:
                    await createContact(stored, messageID: messageID, chatID: chat.id)
                    return
                case .updateContact: try await contactsTool.save(stored)
                case .localNotification: try await notificationTool.save(stored)
                case .mailDraft: try mailTool.save(stored)
                case .clipboardWrite: try clipboardTool.save(stored)
                case .calendarUpdate, .calendarDelete: try await calendarTool.apply(stored)
                case .reminderDone: try await reminderTool.complete(stored)
                case .reminderDelete: try await reminderTool.remove(stored)
                case .geofence:
                    guard let fence = stored.geofence else { throw PartnerError("围栏信息无效。") }
                    let region = Geofence(id: stored.id, title: stored.title, name: fence.name,
                                          address: fence.address, latitude: fence.latitude,
                                          longitude: fence.longitude, radius: fence.radius, event: fence.event)
                    library.geofences = (library.geofences ?? []).filter { $0.id != region.id } + [region]
                    geofenceTool.add(region)
                }
            }
            changeChat(chat.id) {
                guard let m = $0.messages.firstIndex(where: { $0.id == messageID }),
                      let a = $0.messages[m].actions.firstIndex(where: { $0.id == action.id }) else { return }
                $0.messages[m].actions[a].decision = save ? .saved : .dismissed
            }
        } catch { notice = error.localizedDescription }
    }

    private func createContact(_ draft: ActionDraft, messageID: UUID, chatID: UUID) async {
        // A crash between the Contacts write and the library write leaves the result unknown.
        guard recordContactCreation(.contactCreationUnverified, for: draft.id, messageID: messageID, chatID: chatID) else { return }
        do {
            try await contactsTool.save(draft)
            recordContactCreation(.saved, for: draft.id, messageID: messageID, chatID: chatID)
        } catch {
            if recordContactCreation(.pending, for: draft.id, messageID: messageID, chatID: chatID) {
                notice = error.localizedDescription
            }
        }
    }

    func resolveContactCreation(_ action: ActionDraft, messageID: UUID, wasCreated: Bool) {
        let chat = current
        guard library.importedActions?.contains(action.id) != true, !confirming.contains(action.id),
              let stored = chat.messages.first(where: { $0.id == messageID })?.actions.first(where: { $0.id == action.id }),
              stored.kind == .newContact, stored.decision == .contactCreationUnverified else { return }
        recordContactCreation(wasCreated ? .saved : .pending, for: stored.id, messageID: messageID, chatID: chat.id)
    }

    @discardableResult
    private func recordContactCreation(_ decision: Decision, for actionID: UUID, messageID: UUID, chatID: UUID) -> Bool {
        guard let index = library.conversations.firstIndex(where: { $0.id == chatID }) else { return false }
        var chat = library.conversations[index]
        guard let message = chat.messages.firstIndex(where: { $0.id == messageID }),
              let action = chat.messages[message].actions.firstIndex(where: { $0.id == actionID }) else { return false }
        chat.messages[message].actions[action].decision = decision
        return saveChat(chat, at: index)
    }

    func openExample() {
        if let existing = library.conversations.first(where: \.isPhotoExample) {
            select(existing.id)
            return
        }
        let demo = Conversation(title: Conversation.photoExampleTitle, messages: [
            Message(role: "user", text: Opening.photo.prompt),
            Message(role: "assistant", text: String(localized: "要不要给这卷胶片起个题目？\n\n比如「楼下的光」。出门时看一眼楼梯间，回来时再看一眼，同一个地方就有了两张完全不同的照片。"), photoExampleStep: .introduction)
        ], example: .photo)
        library.conversations.insert(demo, at: 0)
        select(demo.id)
        syncNow()
    }

    var exampleChoices: [PhotoExampleChoice] {
        guard current.isPhotoExample, let last = current.messages.last, last.role == "assistant" else { return [] }
        switch last.photoExampleStep {
        case .introduction: return [.challenges, .chat]
        case .challenges: return [.reminder]
        case nil:
            // Examples saved before localization have no step marker.
            if last.text.hasPrefix("要不要给这卷胶片") { return [.challenges, .chat] }
            if last.text.hasPrefix("《楼下的光》") { return [.reminder] }
            return []
        }
    }

    func chooseExample(_ choice: PhotoExampleChoice) {
        guard exampleChoices.contains(choice), runningID == nil else { return }
        var reply = Message(role: "assistant", text: "")
        let title: String
        switch choice {
        case .chat:
            title = String(localized: "聊聊那卷胶片 · 示例")
            reply.text = String(localized: "那卷胶片里已经拍了什么？隔几个月才洗出来，前半卷有时像以前的自己寄来的一封信。")
        case .challenges:
            reply.photoExampleStep = .challenges
            title = String(localized: "楼下的光：三道拍摄小题 · 示例")
            reply.text = String(localized: "《楼下的光》\n\n逆光 · 在楼梯间找一处透光的边缘。\n反光 · 让橱窗里的倒影和路人同框。\n余光 · 回来时，从早上站过的位置再拍一张。")
        case .reminder:
            title = String(localized: "周六带相机的提醒 · 示例")
            guard let date = Calendar.current.nextDate(after: Date(), matching: DateComponents(hour: 9, minute: 0, weekday: 7), matchingPolicy: .nextTime) else { return }
            reply.text = String(localized: "时间和内容在这里。点添加就能写入系统提醒事项。")
            reply.actions = [ActionDraft(kind: .reminder, title: String(localized: "带上相机，出门找三种光"), date: date)]
        }
        changeChat(current.id) {
            $0.example = .photo
            $0.title = title
            $0.messages += [Message(role: "user", text: choice.label), reply]
        }
    }
}
