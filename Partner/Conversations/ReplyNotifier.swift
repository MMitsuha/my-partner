import Foundation
import Observation
import UserNotifications

/// Posts a local notification when a model reply arrives while the user is away from the
/// conversation. The preference is device-local, like the tool toggles, and is never synced.
@MainActor @Observable
final class ReplyNotifier {
    nonisolated static let preference = "replyNotificationEnabled"
    nonisolated static let previewLimit = 150

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let requestPermission: (() -> Void)?
    @ObservationIgnored private let schedule: ((String, String) async throws -> Void)?

    var isEnabled: Bool {
        didSet {
            defaults.set(isEnabled, forKey: Self.preference)
            if isEnabled { (requestPermission ?? Self.requestSystemAuthorization)() }
        }
    }

    init(defaults: UserDefaults, requestPermission: (() -> Void)? = nil,
         schedule: ((String, String) async throws -> Void)? = nil) {
        self.defaults = defaults
        self.requestPermission = requestPermission
        self.schedule = schedule
        isEnabled = defaults.bool(forKey: Self.preference)
    }

    /// Fire-and-forget delivery. A failed notification has no UI to report to.
    func post(title: String, body: String) {
        guard isEnabled else { return }
        Task { [weak self] in
            guard let self, self.isEnabled else { return }
            do { try await self.deliver(title, body) } catch { return }
        }
    }

    /// Flattens Markdown into a short single-line preview for the notification body.
    static func preview(of text: String) -> String {
        var plain = text
        // Keep link and image labels, drop the syntax around them.
        plain = plain.replacingOccurrences(of: #"!\[([^\]]*)\]\([^)]*\)"#, with: "$1", options: .regularExpression)
        plain = plain.replacingOccurrences(of: #"\[([^\]]*)\]\([^)]*\)"#, with: "$1", options: .regularExpression)
        // Emphasis, strikethrough and code ticks anywhere.
        plain = plain.replacingOccurrences(of: #"[*_`~]"#, with: "", options: .regularExpression)
        // Headings, quotes and list markers only at the start of a line.
        let markers = [#"^\s{0,3}#{1,6}\s+"#, #"^\s{0,3}>\s?"#, #"^\s*[-*+]\s+"#]
        let flat = plain.components(separatedBy: "\n")
            .map { line in
                markers.reduce(line) { $0.replacingOccurrences(of: $1, with: "", options: .regularExpression) }
            }
            .joined(separator: " ")
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        guard flat.count > previewLimit else { return flat }
        return String(flat.prefix(previewLimit)) + "…"
    }

    private nonisolated static func requestSystemAuthorization() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    private func deliver(_ title: String, _ body: String) async throws {
        if let schedule { try await schedule(title, body); return }
        let center = UNUserNotificationCenter.current()
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            center.add(request) { error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume(returning: ()) }
            }
        }
    }
}