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
        let identifier: String
    }

    nonisolated static let name = "list_calendar_events"
    nonisolated static let writeName = "propose_calendar_event"
    nonisolated static let updateName = "propose_calendar_update"
    nonisolated static let deleteName = "propose_calendar_delete"
    private static let preference = "calendarToolEnabled"
    private static let writePreference = "calendarWriteToolEnabled"
    private static let eventLimit = 50

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let authorize: () async throws -> Bool
    @ObservationIgnored private let fetch: (Date, Date) -> [Event]
    @ObservationIgnored private let authorizeWrite: () async throws -> Bool
    @ObservationIgnored private let saveEvent: (Event) throws -> Void
    @ObservationIgnored private let updateEvent: ((CalendarChanges) throws -> Void)?
    @ObservationIgnored private let removeEvent: ((CalendarChanges) throws -> Void)?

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
                             isAllDay: event.isAllDay, calendarName: event.calendar?.title,
                             identifier: event.eventIdentifier ?? UUID().uuidString)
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
        }, updateEvent: { changes in
            guard let event = Self.find(store, id: changes.targetID, around: changes.originalStart) else {
                throw PartnerError("找不到这个日程，它可能已被删除或修改。")
            }
            if let title = changes.title, !title.isEmpty { event.title = title }
            if let start = changes.start {
                guard let end = changes.end ?? event.endDate, end > start else {
                    throw PartnerError("结束时间须晚于开始时间。")
                }
                event.startDate = start
                event.endDate = end
            } else if let end = changes.end {
                guard let currentStart = event.startDate, currentStart < end else {
                    throw PartnerError("结束时间须晚于开始时间。")
                }
                event.endDate = end
            }
            try store.save(event, span: .thisEvent, commit: true)
        }, removeEvent: { changes in
            guard let event = Self.find(store, id: changes.targetID, around: changes.originalStart) else {
                throw PartnerError("找不到这个日程，它可能已被删除或修改。")
            }
            try store.remove(event, span: .thisEvent, commit: true)
        })
    }

    init(defaults: UserDefaults, authorize: @escaping () async throws -> Bool, fetch: @escaping (Date, Date) -> [Event],
         authorizeWrite: @escaping () async throws -> Bool, saveEvent: @escaping (Event) throws -> Void,
         updateEvent: ((CalendarChanges) throws -> Void)? = nil, removeEvent: ((CalendarChanges) throws -> Void)? = nil) {
        self.defaults = defaults
        self.authorize = authorize
        self.fetch = fetch
        self.authorizeWrite = authorizeWrite
        self.saveEvent = saveEvent
        self.updateEvent = updateEvent
        self.removeEvent = removeEvent
        isEnabled = defaults.bool(forKey: Self.preference)
        isWriteEnabled = defaults.bool(forKey: Self.writePreference)
    }

    func list(arguments: String) async throws -> (events: [Event], truncated: Bool) {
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
        return (Array(events.prefix(Self.eventLimit)), events.count > Self.eventLimit)
    }

    func run(arguments: String) async throws -> String {
        let (events, truncated) = try await list(arguments: arguments)
        return try Self.listingJSON(events, truncated: truncated) { $0.identifier }
    }

    /// Builds the listing JSON. The token closure maps each event to an id shown to the model;
    /// the agent uses per-turn tokens so system identifiers never leave the device.
    nonisolated static func listingJSON(_ events: [Event], truncated: Bool, token: (Event) -> String) throws -> String {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = .current
        let payload: Item = [
            "timeZone": TimeZone.current.identifier,
            "truncated": truncated,
            "events": events.map {
                ["id": token($0), "title": $0.title, "start": formatter.string(from: $0.start),
                 "end": formatter.string(from: $0.end), "isAllDay": $0.isAllDay,
                 "calendarName": $0.calendarName as Any? ?? NSNull()] as Item
            }
        ]
        return String(decoding: try JSONSerialization.data(withJSONObject: payload), as: UTF8.self)
    }

    nonisolated static func updateChanges(_ fields: Item, event: Event) throws -> CalendarChanges {
        guard Set(fields.keys).isSubset(of: ["event_id", "title", "start", "end"]) else { throw PartnerError("工具参数无效。") }
        var title: String?
        if let raw = fields["title"] {
            guard let value = raw as? String else { throw PartnerError("工具参数无效。") }
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed.count <= 500 else { throw PartnerError("日程标题无效。") }
            title = trimmed
        }
        let start = try optionalTimestamp(fields["start"])
        let end = try optionalTimestamp(fields["end"])
        guard title != nil || start != nil || end != nil else {
            throw PartnerError("请提供要修改的标题、开始或结束时间。")
        }
        if let start, let end { guard end > start else { throw PartnerError("结束时间须晚于开始时间。") } }
        return CalendarChanges(targetID: event.identifier, originalStart: event.start,
                               title: title, start: start, end: end)
    }

    nonisolated static func optionalTimestamp(_ value: Any?) throws -> Date? {
        guard let value else { return nil }
        guard let parsed = parseTimestamp(value) else { throw PartnerError("时间需要包含日期、时间和时区。") }
        return parsed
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
        try saveEvent(Event(title: draft.title, start: start, end: end, isAllDay: false, calendarName: nil,
                            identifier: draft.id.uuidString))
    }

    /// Applies a confirmed update or delete proposal for an existing event.
    func apply(_ draft: ActionDraft) async throws {
        guard isWriteEnabled else { throw PartnerError("请先在 Partner 的设置中启用写入日历。") }
        guard let changes = draft.event else { throw PartnerError("日程信息无效。") }
        let updating = draft.kind == .calendarUpdate
        guard updating || draft.kind == .calendarDelete else { throw PartnerError("日程操作无效。") }
        guard let apply = updating ? updateEvent : removeEvent else {
            throw PartnerError(updating ? "此设备暂不支持修改日程。" : "此设备暂不支持删除日程。")
        }
        try Task.checkCancellation()
        let authorized = try await authorizeWrite()
        try Task.checkCancellation()
        guard isWriteEnabled else { throw PartnerError("请先在 Partner 的设置中启用写入日历。") }
        guard authorized else { throw PartnerError("请在系统设置中允许 Partner 写入日历，然后重试。") }
        try apply(changes)
    }

    private static func find(_ store: EKEventStore, id: String, around date: Date) -> EKEvent? {
        let calendar = Calendar(identifier: .gregorian)
        guard let start = calendar.date(byAdding: .day, value: -2, to: date),
              let end = calendar.date(byAdding: .day, value: 90, to: date) else { return nil }
        return store.events(matching: store.predicateForEvents(withStart: start, end: end, calendars: nil))
            .first { $0.eventIdentifier == id }
    }

    nonisolated static func timeRange(_ fields: Item) -> (start: Date, end: Date)? {
        guard let start = parseTimestamp(fields["start"]),
              let end = parseTimestamp(fields["end"]), start < end else { return nil }
        return (start, end)
    }

    nonisolated static func parseTimestamp(_ value: Any?) -> Date? {
        guard let value = value as? String,
              value.wholeMatch(of: #/[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(Z|[+-][0-9]{2}:[0-9]{2})/#) != nil else { return nil }
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.calendar = Calendar(identifier: .gregorian)
        parser.timeZone = .gmt
        parser.dateFormat = "yyyy-MM-dd'T'HH:mm:ssXXXXX"
        // Round-trip the wall time in UTC to detect dates the formatter silently normalizes.
        let wallTime = value.prefix(19)
        guard let parsedWallTime = parser.date(from: wallTime + "Z"),
              parser.string(from: parsedWallTime).prefix(19) == wallTime else { return nil }
        return parser.date(from: value)
    }
}