import EventKit
import Foundation
import Observation

enum ReminderEdit: Sendable {
    case complete
    case delete
}

@MainActor @Observable
final class ReminderTool {
    struct Entry: Sendable {
        let identifier: String
        let title: String
        let dueDate: Date?
        let listName: String?
    }

    nonisolated static let listName = "list_reminders"
    nonisolated static let doneName = "propose_reminder_done"
    nonisolated static let deleteName = "propose_reminder_delete"
    nonisolated static let resultLimit = 50
    private static let readPreference = "reminderReadToolEnabled"

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let store = EKEventStore()
    @ObservationIgnored private let listEntries: (() async throws -> [Entry])?
    @ObservationIgnored private let applyChange: ((String, ReminderEdit) async throws -> Void)?

    var isReadEnabled: Bool {
        didSet { defaults.set(isReadEnabled, forKey: Self.readPreference) }
    }

    init(defaults: UserDefaults, list: (() async throws -> [Entry])? = nil,
         applyChange: ((String, ReminderEdit) async throws -> Void)? = nil) {
        self.defaults = defaults
        self.listEntries = list
        self.applyChange = applyChange
        isReadEnabled = defaults.bool(forKey: Self.readPreference)
    }

    static var readDisabled: PartnerError { PartnerError("请先在 Partner 的设置中启用读取提醒事项。") }

    func save(_ draft: ActionDraft) async throws {
        guard let date = draft.date else { throw PartnerError("提醒缺少时间。") }
        guard try await store.requestFullAccessToReminders() else {
            throw PartnerError("请在系统设置中允许 Partner 访问提醒事项，然后再点添加。")
        }
        guard let calendar = store.defaultCalendarForNewReminders() else { throw PartnerError("请先在系统提醒事项中创建一个列表。") }
        let marker = URL(string: "partner://reminder/" + draft.id.uuidString)
        let existing: [EKReminder] = await withCheckedContinuation { continuation in
            store.fetchReminders(matching: store.predicateForReminders(in: store.calendars(for: .reminder))) {
                continuation.resume(returning: $0 ?? [])
            }
        }
        if existing.contains(where: { $0.url == marker }) { return }
        let item = EKReminder(eventStore: store)
        item.calendar = calendar
        item.title = draft.title
        item.url = marker
        item.dueDateComponents = Calendar.current.dateComponents([.calendar,.timeZone,.year,.month,.day,.hour,.minute], from: date)
        item.addAlarm(EKAlarm(absoluteDate: date))
        try store.save(item, commit: true)
    }

    func list(arguments: String) async throws -> (entries: [Entry], truncated: Bool) {
        guard isReadEnabled else { throw Self.readDisabled }
        guard let fields = (try? JSONSerialization.jsonObject(with: Data(arguments.utf8))) as? Item,
              fields.isEmpty else { throw PartnerError("工具参数无效。") }
        try Task.checkCancellation()
        guard isReadEnabled else { throw Self.readDisabled }

        let entries: [Entry]
        if let listEntries { entries = try await listEntries() }
        else {
            guard try await store.requestFullAccessToReminders() else {
                throw PartnerError("请在系统设置中允许 Partner 访问提醒事项，然后重试。")
            }
            let calendars = store.calendars(for: .reminder)
            let fetched: [EKReminder] = await withCheckedContinuation { continuation in
                store.fetchReminders(matching: store.predicateForReminders(in: calendars)) {
                    continuation.resume(returning: $0 ?? [])
                }
            }
            entries = fetched.filter { !$0.isCompleted }.sorted { first, second in
                Self.dueDate(of: first) ?? .distantFuture < Self.dueDate(of: second) ?? .distantFuture
            }.compactMap { reminder in
                Entry(identifier: reminder.calendarItemIdentifier, title: reminder.title ?? "",
                      dueDate: Self.dueDate(of: reminder), listName: reminder.calendar?.title)
            }
        }
        return (Array(entries.prefix(Self.resultLimit)), entries.count > Self.resultLimit)
    }

    nonisolated static func listingJSON(_ entries: [Entry], truncated: Bool, token: (Entry) -> String) throws -> String {
        let formatter = ISO8601DateFormatter()
        let payload: Item = [
            "truncated": truncated,
            "reminders": entries.map {
                ["id": token($0), "title": $0.title,
                 "dueDate": $0.dueDate.map { formatter.string(from: $0) } as Any? ?? NSNull(),
                 "listName": $0.listName as Any? ?? NSNull()] as Item
            }
        ]
        return String(decoding: try JSONSerialization.data(withJSONObject: payload), as: UTF8.self)
    }

    func complete(_ draft: ActionDraft) async throws {
        try await apply(draft, edit: .complete, kind: .reminderDone)
    }

    func remove(_ draft: ActionDraft) async throws {
        try await apply(draft, edit: .delete, kind: .reminderDelete)
    }

    private func apply(_ draft: ActionDraft, edit: ReminderEdit, kind: Proposal) async throws {
        guard let identifier = draft.reminderTargetID else { throw PartnerError("提醒信息无效。") }
        guard draft.kind == kind else { throw PartnerError("提醒操作无效。") }
        try Task.checkCancellation()
        if let applyChange { try await applyChange(identifier, edit); return }
        guard try await store.requestFullAccessToReminders() else {
            throw PartnerError("请在系统设置中允许 Partner 访问提醒事项，然后重试。")
        }
        let calendars = store.calendars(for: .reminder)
        let all: [EKReminder] = await withCheckedContinuation { continuation in
            store.fetchReminders(matching: store.predicateForReminders(in: calendars)) {
                continuation.resume(returning: $0 ?? [])
            }
        }
        guard let reminder = all.first(where: { $0.calendarItemIdentifier == identifier }) else {
            throw PartnerError("找不到这条提醒，它可能已被修改或删除。")
        }
        if edit == .complete {
            reminder.isCompleted = true
            try store.save(reminder, commit: true)
        } else {
            try store.remove(reminder, commit: true)
        }
    }

    private nonisolated static func dueDate(of reminder: EKReminder) -> Date? {
        reminder.dueDateComponents.flatMap { Calendar.current.date(from: $0) }
    }
}