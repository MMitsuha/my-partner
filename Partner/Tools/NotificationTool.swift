import Foundation
import UserNotifications

/// Schedules a one-off local notification after the user confirms the card.
@MainActor
struct NotificationTool {
    nonisolated static let writeName = "propose_notification"

    private let add: ((String, Date) async throws -> Void)?

    init(add: ((String, Date) async throws -> Void)? = nil) {
        self.add = add
    }

    func save(_ draft: ActionDraft) async throws {
        guard draft.kind == .localNotification, let date = draft.date else {
            throw PartnerError("通知缺少时间。")
        }
        guard date > Date() else { throw PartnerError("通知时间已过，请重新提出。") }
        try Task.checkCancellation()

        if let add { try await add(draft.title, date); return }

        let center = UNUserNotificationCenter.current()
        let granted: Bool = try await withCheckedThrowingContinuation { continuation in
            center.requestAuthorization(options: [.alert, .sound, .badge]) { success, error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume(returning: success) }
            }
        }
        guard granted else { throw PartnerError("请在系统设置中允许 Partner 发送通知，然后重试。") }
        try Task.checkCancellation()

        let content = UNMutableNotificationContent()
        content.title = draft.title
        content.body = ""
        // The draft identifier keeps a double confirmation from scheduling the same notification twice.
        let trigger = UNCalendarNotificationTrigger(
            dateMatching: Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: date),
            repeats: false)
        let request = UNNotificationRequest(identifier: "partner-notification-" + draft.id.uuidString,
                                            content: content, trigger: trigger)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            center.add(request) { error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume(returning: ()) }
            }
        }
    }
}