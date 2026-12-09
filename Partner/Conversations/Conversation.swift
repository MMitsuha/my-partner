import Foundation

struct PartnerError: LocalizedError {
    let message: String
    init(_ message: LocalizedStringResource) { self.message = String(localized: message) }
    var errorDescription: String? { message }
}

enum Proposal: String, Codable {
    case memory, reminder
    case calendarEvent = "calendar_event"
    case newContact = "new_contact"
    case updateContact = "update_contact"
    case localNotification = "local_notification"
    case mailDraft = "mail_draft"
    case clipboardWrite = "clipboard_write"
    case calendarUpdate = "calendar_update"
    case calendarDelete = "calendar_delete"
    case reminderDone = "reminder_done"
    case reminderDelete = "reminder_delete"
    case geofence
}
enum Decision: String, Codable { case pending, saved, dismissed, contactCreationUnverified }

/// Changes proposed for an existing event. The target ID and original start are resolved
/// from this turn's listing so the save can find the event again.
struct CalendarChanges: Codable, Equatable, Sendable {
    let targetID: String
    let originalStart: Date
    let title: String?
    let start: Date?
    let end: Date?
}

struct MailChanges: Codable, Equatable, Sendable {
    let to: String?
    let subject: String?
    let body: String?
}

enum GeofenceEvent: String, Codable, CaseIterable, Sendable {
    case enter, exit
}

/// A confirmed place to watch. Persisted with the library so monitoring survives restarts.
struct Geofence: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var title: String
    var name: String
    var address: String?
    var latitude: Double
    var longitude: Double
    var radius: Double
    var event: GeofenceEvent
}

struct GeofenceChanges: Codable, Equatable, Sendable {
    let name: String
    let address: String?
    let latitude: Double
    let longitude: Double
    let radius: Double
    let event: GeofenceEvent
}

struct ActionDraft: Identifiable, Codable, Equatable {
    var id = UUID()
    var kind: Proposal
    var title: String
    var date: Date?
    var endDate: Date?
    var contact: ContactChanges?
    var targetContactDetail: String?
    var event: CalendarChanges?
    var mail: MailChanges?
    var reminderTargetID: String?
    var geofence: GeofenceChanges?
    var decision: Decision = .pending
}

struct Message: Identifiable, Codable, Equatable {
    var id = UUID()
    var role: String
    var text: String
    var actions: [ActionDraft] = []
    var photoExampleStep: PhotoExampleStep?

    var attachments: [ChatAttachment]?
    var reasoning: String?

    var context: String {
        let receipts = actions.map { action in
            let time = action.date.map { " " + $0.ISO8601Format() } ?? ""
            let end = action.endDate.map { " – " + $0.ISO8601Format() } ?? ""
            return "[\(action.kind.rawValue) \(action.decision.rawValue)] \(action.title)\(time)\(end)"
        }
        return ([text] + receipts).filter { !$0.isEmpty }.joined(separator: "\n")
    }
}

struct Conversation: Identifiable, Codable {
    var id = UUID()
    var title = String(localized: "新的话题")
    var messages: [Message] = []
    var draft = ""
    var example: Opening?

    var draftAttachments: [ChatAttachment]?

    var isBlank: Bool {
        messages.isEmpty && draft.isEmpty && (draftAttachments ?? []).isEmpty
    }

    var canSendDraft: Bool {
        !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !(draftAttachments ?? []).isEmpty
    }

    var isPhotoExample: Bool {
        // Early libraries identified the example by its original Chinese title and opening.
        example == .photo || (title == "周末，带相机出门 · 示例" &&
                              messages.first?.text == "好久没碰相机了。周末想出去走走，顺便把那卷胶片拍完。")
    }

    static var photoExampleTitle: String { String(localized: "周末，带相机出门 · 示例") }
}

struct Memory: Identifiable, Codable {
    var id: UUID
    var text: String
}

struct Library: Codable {
    var conversations: [Conversation] = []
    var memories: [Memory] = []
    var selectedID: UUID?
    var syncEnabled: Bool?
    var cloud: CloudCheckpoint?
    var importedActions: Set<UUID>?
    var customPrompt: String?
    var geofences: [Geofence]?
}

enum Opening: String, CaseIterable, Codable {
    case photo = "周末，带相机出门"
    case dinner = "冰箱里的晚饭"
    case postcard = "写给朋友的明信片"

    // The original raw values are part of the saved conversation format.
    var label: String {
        switch self {
        case .photo: String(localized: "周末，带相机出门")
        case .dinner: String(localized: "冰箱里的晚饭")
        case .postcard: String(localized: "写给朋友的明信片")
        }
    }

    var prompt: String {
        switch self {
        case .photo: String(localized: "好久没碰相机了。周末想出去走走，顺便把那卷胶片拍完。")
        case .dinner: String(localized: "还有鸡蛋、番茄和半碗米饭。今晚想少洗一个锅。")
        case .postcard: String(localized: "想给很久没见的朋友写张明信片。开头怎么写比较自然？")
        }
    }
    var symbol: String {
        switch self { case .photo: "camera"; case .dinner: "frying.pan"; case .postcard: "envelope" }
    }
}

enum PhotoExampleStep: String, Codable {
    case introduction, challenges
}

enum PhotoExampleChoice: Hashable {
    case challenges, chat, reminder

    var label: String {
        switch self {
        case .challenges: String(localized: "给我三道拍摄小题")
        case .chat: String(localized: "其实就想聊聊")
        case .reminder: String(localized: "周六上午九点提醒我带相机")
        }
    }
}
