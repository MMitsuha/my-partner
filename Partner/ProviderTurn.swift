import Foundation

struct ToolCall {
    let id: String
    let name: String
    let arguments: String
}

struct ToolResult {
    let id: String
    let text: String
    var failed = false
}

struct ReplyProgress: Equatable {
    var text = ""
    var reasoning = ""

    func appending(_ next: Self) -> Self {
        Self(text: [text, next.text].filter { !$0.isEmpty }.joined(separator: "\n\n"),
             reasoning: [reasoning, next.reasoning].filter { !$0.isEmpty }.joined(separator: "\n\n"))
    }
}

struct ProviderTurn {
    let history: [Item]
    let calls: [ToolCall]
    let text: String
    let hasOutputText: Bool
    var reasoning = ""

    var progress: ReplyProgress { ReplyProgress(text: text, reasoning: reasoning) }

    func requireText() throws -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard hasOutputText, !trimmed.isEmpty else { throw PartnerError("服务未返回可用文本。") }
        return trimmed
    }

    static func responses(_ response: Item) throws -> Self {
        guard response["status"] as? String == "completed" || response["status"] == nil,
              let items = response["output"] as? [Item] else { throw PartnerError("服务未完成本轮回复，请重试。") }
        let calls = try items.filter { $0["type"] as? String == "function_call" }.map { item in
            guard let id = item["call_id"] as? String, !id.isEmpty else { throw PartnerError("工具调用缺少 call_id。") }
            return ToolCall(id: id, name: item["name"] as? String ?? "", arguments: item["arguments"] as? String ?? "")
        }
        let content = items.filter { $0["type"] as? String != "reasoning" }
            .flatMap { $0["content"] as? [Item] ?? [] }
        let text = content.compactMap { ($0["text"] ?? $0["refusal"]) as? String }.joined(separator: "\n")
        let reasoning = items.filter { $0["type"] as? String == "reasoning" }.flatMap { item -> [String] in
            let summary = reasoningText(in: item["summary"], type: "summary_text")
            return summary.isEmpty ? reasoningText(in: item["content"], type: "reasoning_text") : summary
        }.joined(separator: "\n\n")
        return Self(history: items, calls: calls, text: text,
                    hasOutputText: content.contains { $0["type"] as? String == "output_text" }, reasoning: reasoning)
    }

    private static func reasoningText(in value: Any?, type: String) -> [String] {
        (value as? [Item] ?? []).filter { $0["type"] as? String == type }
            .compactMap { $0["text"] as? String }
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }
}

extension ProviderAPI {
    func toolResults(_ results: [ToolResult]) -> [Item] {
        switch self {
        case .responses:
            return results.map { ["type": "function_call_output", "call_id": $0.id, "output": $0.text] }
        case .anthropic:
            let blocks: [Item] = results.map {
                ["type": "tool_result", "tool_use_id": $0.id, "content": $0.text, "is_error": $0.failed]
            }
            return [["role": "user", "content": blocks]]
        }
    }
}
