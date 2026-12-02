import EventKit
import Foundation

@MainActor
struct ReminderTool {
    private let reminders = EKEventStore()

    func save(_ draft: ActionDraft) async throws {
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
}
