import Foundation

/// The last acknowledged server versions and cursor are committed with the local library.
struct CloudCheckpoint: Codable, Equatable {
    var account: String
    var token: Data?
    var topics: [UUID: CloudTopic] = [:]
}

/// Explicit wire format. Drafts, selection, memories and credentials are device-local.
struct CloudTopic: Codable, Equatable {
    let id: UUID
    var title: String
    var messages: [Message]
    var example: Opening?

    init(_ chat: Conversation) {
        id = chat.id
        title = chat.title
        messages = chat.messages
        example = chat.example
    }

    var attachments: Set<ChatAttachment> {
        Set(messages.flatMap { $0.attachments ?? [] })
    }

    // Start with server order. Append new messages from an offline branch in their
    // original order. IDs missing from either side of a common ancestor are deletions.
    static func merge(base: Self?, local: Self, remote: Self) -> Self {
        if local == base || local == remote { return remote }
        if remote == base { return local }
        var result = remote
        if let base, local.title != base.title { result.title = local.title }
        result.example = remote.example ?? local.example
        let original = Dictionary((base?.messages ?? []).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let edits = Dictionary(local.messages.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let serverIDs = Set(remote.messages.map(\.id))
        result.messages = remote.messages.compactMap { server in
            guard let edit = edits[server.id] else { return original[server.id] == nil ? server : nil }
            guard let before = original[server.id], edit != before else { return server }
            if server == before { return edit }
            // Existing messages can lose attachments and individual cards can change state.
            var combined = server
            if edit.text != before.text { combined.text = edit.text }
            let retained = Set(edit.attachments ?? [])
            combined.attachments = server.attachments?.filter { retained.contains($0) }
            for index in combined.actions.indices {
                let id = combined.actions[index].id
                if let action = edit.actions.first(where: { $0.id == id }),
                   action.decision != before.actions.first(where: { $0.id == id })?.decision {
                    combined.actions[index].decision = action.decision
                }
            }
            return combined
        }
        result.messages += local.messages.filter { !serverIDs.contains($0.id) && original[$0.id] == nil }
        return result
    }
}

extension Library {
    var syncTopics: [UUID: CloudTopic] {
        let topics = conversations.filter { !$0.messages.isEmpty || cloud?.topics[$0.id] != nil }
        return Dictionary(topics.map { ($0.id, CloudTopic($0)) }, uniquingKeysWith: { first, _ in first })
    }

    mutating func applyCloud(_ checkpoint: CloudCheckpoint, sent: [UUID: CloudTopic]) {
        for (id, remote) in checkpoint.topics where remote != sent[id] {
            let index = conversations.firstIndex { $0.id == id }
            var chat = index.map { conversations[$0] } ?? Conversation(id: id)
            let existing = CloudTopic(chat)
            let merged = CloudTopic.merge(base: sent[id], local: existing, remote: remote)
            let known = Set(chat.messages.flatMap { $0.actions.map(\.id) })
            let imported = Set(merged.messages.flatMap { $0.actions.map(\.id) }).subtracting(known)
            if !imported.isEmpty { importedActions = (importedActions ?? []).union(imported) }
            chat.title = merged.title
            chat.messages = merged.messages
            chat.example = merged.example
            if let index { conversations[index] = chat }
            else { conversations.insert(chat, at: 0) }
        }
        cloud = checkpoint
    }
}
