import EventKit
import Foundation
import Observation

@MainActor @Observable
final class CalendarTool {
    struct Event {
        let title: String
        let start: Date
        let end: Date
        let isAllDay: Bool
        let calendarName: String?
    }

    nonisolated static let name = "list_calendar_events"
    nonisolated static let writeName = "propose_calendar_event"
    private static let preference = "calendarToolEnabled"
    private static let writePreference = "calendarWriteToolEnabled"
    private static let eventLimit = 50

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let authorize: () async throws -> Bool
    @ObservationIgnored private let fetch: (Date, Date) -> [Event]
    @ObservationIgnored private let authorizeWrite: () async throws -> Bool
    @ObservationIgnored private let saveEvent: (Event) throws -> Void

    var isEnabled: Bool {
        didSet { defaults.set(isEnabled, forKey: Self.preference) }
    }

    var isWriteEnabled: Bool {
        didSet { defaults.set(isWriteEnabled, forKey: Self.writePreference) }
    }

    convenience init(defaults: UserDefaults) {
        let store = EKEventStore()
        self.init(defaults: defaults, authorize: {
            switch EKEventStore.authorizationStatus(for: .event) {
            case .fullAccess: return true
            case .notDetermined, .writeOnly: return try await store.requestFullAccessToEvents()
            default: return false
            }
        }, fetch: { start, end in
            let predicate = store.predicateForEvents(withStart: start, end: end, calendars: nil)
            return store.events(matching: predicate).compactMap { event in
                guard let eventStart = event.startDate, let eventEnd = event.endDate,
                      eventStart < end, eventEnd > start || eventStart == start else { return nil }
                return Event(title: event.title ?? "", start: eventStart, end: eventEnd,
                             isAllDay: event.isAllDay, calendarName: event.calendar?.title)
            }
        }, authorizeWrite: {
            switch EKEventStore.authorizationStatus(for: .event) {
            case .fullAccess, .writeOnly: return true
            case .notDetermined: return try await store.requestWriteOnlyAccessToEvents()
            default: return false
            }
        }, saveEvent: { event in
            guard let calendar = store.defaultCalendarForNewEvents else {
                throw PartnerError("请先在系统日历中设置默认日历。")
            }
            let item = EKEvent(eventStore: store)
            item.calendar = calendar
            item.title = event.title
            item.startDate = event.start
            item.endDate = event.end
            item.isAllDay = event.isAllDay
            try store.save(item, span: .thisEvent, commit: true)
        })
    }

    init(defaults: UserDefaults, authorize: @escaping () async throws -> Bool, fetch: @escaping (Date, Date) -> [Event],
         authorizeWrite: @escaping () async throws -> Bool, saveEvent: @escaping (Event) throws -> Void) {
        self.defaults = defaults
        self.authorize = authorize
        self.fetch = fetch
        self.authorizeWrite = authorizeWrite
        self.saveEvent = saveEvent
        isEnabled = defaults.bool(forKey: Self.preference)
        isWriteEnabled = defaults.bool(forKey: Self.writePreference)
    }

    func run(arguments: String) async throws -> String {
        guard isEnabled else { throw PartnerError("请先在 Partner 的设置中启用日历工具。") }
        try Task.checkCancellation()
        let json = (try? JSONSerialization.jsonObject(with: Data(arguments.utf8))) as? Item
        guard let (start, end) = json.flatMap(Self.timeRange),
              let latestEnd = Calendar(identifier: .gregorian).date(byAdding: .day, value: 31, to: start),
              end <= latestEnd else {
            throw PartnerError("请提供带时区的开始和结束时间，查询范围最多 31 天。")
        }
        let authorized = try await authorize()
        try Task.checkCancellation()
        guard isEnabled else { throw PartnerError("请先在 Partner 的设置中启用日历工具。") }
        guard authorized else { throw PartnerError("请在系统设置中允许 Partner 完全访问日历，然后重试。") }

        let events = fetch(start, end).sorted { $0.start < $1.start }
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = .current
        let payload: Item = [
            "timeZone": TimeZone.current.identifier,
            "truncated": events.count > Self.eventLimit,
            "events": events.prefix(Self.eventLimit).map {
                ["title": $0.title, "start": formatter.string(from: $0.start),
                 "end": formatter.string(from: $0.end), "isAllDay": $0.isAllDay,
                 "calendarName": $0.calendarName as Any? ?? NSNull()] as Item
            }
        ]
        let data = try JSONSerialization.data(withJSONObject: payload)
        return String(decoding: data, as: UTF8.self)
    }

    func save(_ draft: ActionDraft) async throws {
        guard isWriteEnabled else { throw PartnerError("请先在 Partner 的设置中启用写入日历。") }
        guard draft.kind == .calendarEvent, let start = draft.date, let end = draft.endDate, start < end else {
            throw PartnerError("请提供带时区的日程开始和结束时间，结束时间须晚于开始时间。")
        }
        try Task.checkCancellation()
        let authorized = try await authorizeWrite()
        try Task.checkCancellation()
        guard isWriteEnabled else { throw PartnerError("请先在 Partner 的设置中启用写入日历。") }
        guard authorized else { throw PartnerError("请在系统设置中允许 Partner 写入日历，然后重试。") }
        try saveEvent(Event(title: draft.title, start: start, end: end, isAllDay: false, calendarName: nil))
    }

    nonisolated static func timeRange(_ fields: Item) -> (start: Date, end: Date)? {
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.calendar = Calendar(identifier: .gregorian)
        parser.timeZone = .gmt
        parser.dateFormat = "yyyy-MM-dd'T'HH:mm:ssXXXXX"
        guard let start = timestamp(fields["start"], using: parser),
              let end = timestamp(fields["end"], using: parser), start < end else { return nil }
        return (start, end)
    }

    nonisolated private static func timestamp(_ value: Any?, using formatter: DateFormatter) -> Date? {
        guard let value = value as? String,
              value.wholeMatch(of: #/[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(Z|[+-][0-9]{2}:[0-9]{2})/#) != nil else { return nil }
        // Round-trip the wall time in UTC to detect dates the formatter silently normalizes.
        let wallTime = value.prefix(19)
        guard let parsedWallTime = formatter.date(from: wallTime + "Z"),
              formatter.string(from: parsedWallTime).prefix(19) == wallTime else { return nil }
        return formatter.date(from: value)
    }
}
