import Foundation

enum AnthropicMessages {
    static func body(model: String, messages: [Item], system: String?, tools: [Item], maxTokens: Int?) -> Item {
        var body: Item = ["model": model, "messages": messages, "stream": true, "max_tokens": maxTokens ?? 4096]
        body["system"] = system
        if !tools.isEmpty {
            body["tools"] = tools.map { tool -> Item in
                var schema = tool
                schema.removeValue(forKey: "type")
                schema.removeValue(forKey: "strict")
                schema["input_schema"] = schema.removeValue(forKey: "parameters")
                return schema
            }
        }
        return body
    }

    static func turn(_ message: Item) throws -> ProviderTurn {
        guard message["type"] as? String == "message", let content = message["content"] as? [Item] else {
            throw PartnerError("服务未返回有效的 Anthropic 消息。")
        }
        guard message["stop_reason"] as? String != "max_tokens" else {
            throw PartnerError("模型达到输出长度上限，请缩短本次请求。")
        }
        let calls = try content.filter { $0["type"] as? String == "tool_use" }.map { block in
            guard let id = block["id"] as? String, !id.isEmpty, let name = block["name"] as? String,
                  let args = block["input"] as? Item else { throw PartnerError("工具调用数据不完整。") }
            let data = try JSONSerialization.data(withJSONObject: args)
            return ToolCall(id: id, name: name, arguments: String(decoding: data, as: UTF8.self))
        }
        let texts = content.filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }
        let reasoning = AnthropicMessages.reasoning(in: content)
        return ProviderTurn(history: [["role": "assistant", "content": content]], calls: calls,
                            text: texts.joined(separator: "\n"), hasOutputText: !texts.isEmpty, reasoning: reasoning)
    }

    fileprivate static func reasoning(in blocks: [Item]) -> String {
        blocks.filter { $0["type"] as? String == "thinking" }.compactMap { $0["thinking"] as? String }
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.joined(separator: "\n\n")
    }
}

/// Reassemble native content blocks so the next tool round can replay the assistant message verbatim.
struct AnthropicMessageStream {
    private var message: Item?
    private var blocks: [Int: Item] = [:]
    private var openBlocks = Set<Int>()
    private var arguments: [Int: String] = [:]
    private(set) var text = ""

    var progress: ReplyProgress { ReplyProgress(text: text, reasoning: AnthropicMessages.reasoning(in: orderedBlocks)) }
    private var orderedBlocks: [Item] { blocks.sorted { $0.key < $1.key }.map(\.value) }

    mutating func receive(_ event: Item) throws -> ProviderTurn? {
        let index = event["index"] as? Int ?? -1
        switch event["type"] as? String {
        case "message_start":
            message = event["message"] as? Item
        case "content_block_start":
            guard let block = event["content_block"] as? Item, index >= 0, blocks[index] == nil else {
                throw PartnerError("服务返回了无效的内容块。")
            }
            blocks[index] = block
            openBlocks.insert(index)
            if block["type"] as? String == "text" {
                if !text.isEmpty { text += "\n" }
                text += block["text"] as? String ?? ""
            }
        case "content_block_delta":
            guard openBlocks.contains(index), let delta = event["delta"] as? Item else {
                throw PartnerError("流式内容缺少起始块。")
            }
            switch delta["type"] as? String {
            case "text_delta":
                let part = delta["text"] as? String ?? ""
                append(part, to: "text", at: index)
                text += part
            case "input_json_delta": arguments[index, default: ""] += delta["partial_json"] as? String ?? ""
            case "thinking_delta": append(delta["thinking"] as? String ?? "", to: "thinking", at: index)
            case "signature_delta": append(delta["signature"] as? String ?? "", to: "signature", at: index)
            default: break
            }
        case "content_block_stop":
            guard openBlocks.remove(index) != nil else { throw PartnerError("流式内容块顺序错误。") }
            if let json = arguments.removeValue(forKey: index), !json.isEmpty {
                blocks[index]?["input"] = try JSONSerialization.jsonObject(with: Data(json.utf8))
            }
        case "message_delta":
            if let delta = event["delta"] as? Item { message?["stop_reason"] = delta["stop_reason"] }
        case "message_stop":
            guard var message, openBlocks.isEmpty else { throw PartnerError("流式回复不完整。") }
            message["content"] = orderedBlocks
            return try AnthropicMessages.turn(message)
        case "error": throw PartnerError("Anthropic 服务中断了本次回复，请重试。")
        default: break
        }
        return nil
    }

    private mutating func append(_ delta: String, to field: String, at index: Int) {
        let current = blocks[index]?[field] as? String ?? ""
        blocks[index]?[field] = current + delta
    }
}
