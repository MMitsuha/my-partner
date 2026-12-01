import Foundation

struct PartnerError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

enum Proposal: String, Codable { case memory, reminder }
enum Decision: String, Codable { case pending, saved, dismissed }

struct ActionDraft: Identifiable, Codable {
    var id = UUID()
    var kind: Proposal
    var title: String
    var date: Date?
    var decision: Decision = .pending
}

struct Message: Identifiable, Codable {
    var id = UUID()
    var role: String
    var text: String
    var actions: [ActionDraft] = []

    var context: String {
        let receipts = actions.map { action in
            let time = action.date.map { " " + $0.ISO8601Format() } ?? ""
            return "[\(action.kind.rawValue) \(action.decision.rawValue)] \(action.title)\(time)"
        }
        return ([text] + receipts).filter { !$0.isEmpty }.joined(separator: "\n")
    }
}

struct Conversation: Identifiable, Codable {
    var id = UUID()
    var title = "新的话题"
    var messages: [Message] = []
    var draft = ""
    var example: Opening?

    var isPhotoExample: Bool {
        example == .photo || (title == Self.photoExampleTitle && messages.first?.text == Opening.photo.prompt)
    }

    static let photoExampleTitle = "周末，带相机出门 · 示例"
}

struct Memory: Identifiable, Codable {
    var id: UUID
    var text: String
}

struct Library: Codable {
    var conversations: [Conversation] = []
    var memories: [Memory] = []
    var selectedID: UUID?
}

enum Opening: String, CaseIterable, Codable {
    case photo = "周末，带相机出门"
    case dinner = "冰箱里的晚饭"
    case postcard = "写给朋友的明信片"

    var prompt: String {
        switch self {
        case .photo: "好久没碰相机了。周末想出去走走，顺便把那卷胶片拍完。"
        case .dinner: "还有鸡蛋、番茄和半碗米饭。今晚想少洗一个锅。"
        case .postcard: "想给很久没见的朋友写张明信片。开头怎么写比较自然？"
        }
    }
    var symbol: String {
        switch self { case .photo: "camera"; case .dinner: "frying.pan"; case .postcard: "envelope" }
    }
}
