import Foundation

extension ResponsesAgent {
    func listModels(using connection: Connection) async throws -> [String] {
        let connection = connection.trimmed
        let url = try connection.serviceURL().appendingPathComponent("models")
        struct ModelList: Decodable {
            struct Model: Decodable { let id: String? }
            let data: [Model]
            let has_more: Bool?
            let last_id: String?
        }

        var page = url
        var ids: [String] = []
        var seen = Set<String>()
        var cursors = Set<String>()
        while true {
            try Task.checkCancellation()
            var request = Self.authorizedRequest(to: page, connection: connection)
            request.cachePolicy = .reloadIgnoringLocalCacheData
            request.timeoutInterval = 15
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            let (data, response) = try await session.data(for: request, delegate: ProviderRedirects.shared)
            try Self.validate(response)
            guard let list = try? JSONDecoder().decode(ModelList.self, from: data) else {
                throw PartnerError("服务返回的模型列表格式无法识别。")
            }
            for model in list.data {
                if let id = model.id?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty, seen.insert(id).inserted {
                    ids.append(id)
                }
            }
            guard connection.api == .anthropic, list.has_more == true else { return ids }
            guard let cursor = list.last_id, !cursor.isEmpty, cursors.insert(cursor).inserted else {
                throw PartnerError("模型列表的分页信息无效。")
            }
            page = url.appending(queryItems: [URLQueryItem(name: "after_id", value: cursor)])
        }
    }

    private static func authorizedRequest(to url: URL, connection: Connection) -> URLRequest {
        var request = URLRequest(url: url)
        switch connection.api {
        case .responses:
            if !connection.key.isEmpty { request.setValue("Bearer " + connection.key, forHTTPHeaderField: "Authorization") }
        case .anthropic:
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            if !connection.key.isEmpty { request.setValue(connection.key, forHTTPHeaderField: "x-api-key") }
        }
        return request
    }

    func request(_ connection: Connection, input: [Item], instructions: String? = nil,
                         tools: [Item] = [], maxTokens: Int? = nil,
                         onProgress: @escaping @MainActor (ReplyProgress) -> Void) async throws -> ProviderTurn {
        let url = try connection.endpoint()
        var body: Item
        switch connection.api {
        case .anthropic:
            body = AnthropicMessages.body(model: connection.model, messages: input, system: instructions,
                                          tools: tools, maxTokens: maxTokens)
        case .responses:
            body = ["model": connection.model, "input": input, "stream": true, "store": false]
            body["instructions"] = instructions
            body["max_output_tokens"] = maxTokens
            if !tools.isEmpty {
                body["tools"] = tools
                if url.host?.lowercased() == "api.openai.com" { body["include"] = ["reasoning.encrypted_content"] }
            }
        }
        var request = Self.authorizedRequest(to: url, connection: connection)
        request.httpMethod = "POST"
        request.timeoutInterval = 120
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (bytes, response) = try await session.bytes(for: request, delegate: ProviderRedirects.shared)
        try Self.validate(response)
        if response.mimeType != "text/event-stream" {
            var data = Data()
            for try await byte in bytes { data.append(byte) }
            let item = try Self.decode(data)
            return try connection.api == .anthropic ? AnthropicMessages.turn(item) : ProviderTurn.responses(item)
        }
        var anthropic = AnthropicMessageStream()
        var partial = ReplyProgress()
        var reasoning = ResponsesReasoningStream()
        for try await line in bytes.lines where line.hasPrefix("data:") {
            try Task.checkCancellation()
            let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            if payload == "[DONE]" { break }
            let event = try Self.decode(Data(payload.utf8))
            if connection.api == .anthropic {
                if let turn = try anthropic.receive(event) { return turn }
                let progress = anthropic.progress
                if progress != partial {
                    partial = progress
                    await onProgress(partial)
                }
                continue
            }
            switch event["type"] as? String {
            case "response.output_text.delta", "response.refusal.delta":
                partial.text += event["delta"] as? String ?? ""
                await onProgress(partial)
            case "response.reasoning_summary_text.delta", "response.reasoning_summary_text.done",
                 "response.reasoning_text.delta", "response.reasoning_text.done":
                reasoning.receive(event)
                let text = reasoning.text
                if text != partial.reasoning {
                    partial.reasoning = text
                    await onProgress(partial)
                }
            case "response.completed":
                if let result = event["response"] as? Item {
                    var turn = try ProviderTurn.responses(result)
                    if turn.reasoning.isEmpty { turn.reasoning = partial.reasoning }
                    return turn
                }
            case "response.failed", "response.incomplete", "error":
                throw PartnerError("服务未完成回复，请检查模型设置或重试。")
            default: break
            }
        }
        throw PartnerError("连接中途断开，可重试这条消息。")
    }

    private static func decode(_ data: Data) throws -> Item {
        guard let value = try JSONSerialization.jsonObject(with: data) as? Item else {
            throw PartnerError("服务返回的内容不符合 Responses 格式。")
        }
        return value
    }

    private static func validate(_ response: URLResponse) throws {
        switch (response as? HTTPURLResponse)?.statusCode ?? 0 {
        case 200..<300: return
        case let code where code == 401 || code == 403:
            throw PartnerError("服务拒绝了连接（\(code)），请检查 API Key 和模型权限。")
        case 429: throw PartnerError("服务已限流或余额不足（429）。")
        case let code: throw PartnerError("模型服务返回 \(code)，请检查服务地址。")
        }
    }
}

private struct ResponsesReasoningStream {
    private struct Parts {
        var summary: [Int: String] = [:]
        var content: [Int: String] = [:]

        var text: [String] {
            let parts = summary.isEmpty ? content : summary
            return parts.keys.sorted().compactMap { parts[$0] }.filter { !$0.isEmpty }
        }
    }

    private var items: [Int: Parts] = [:]

    var text: String {
        items.keys.sorted().flatMap { items[$0]?.text ?? [] }.joined(separator: "\n\n")
    }

    mutating func receive(_ event: Item) {
        let output = event["output_index"] as? Int ?? 0
        let isSummary = (event["type"] as? String)?.hasPrefix("response.reasoning_summary_text.") == true
        let index = event[isSummary ? "summary_index" : "content_index"] as? Int ?? 0
        let keyPath = isSummary ? \Parts.summary : \Parts.content
        if let delta = event["delta"] as? String {
            items[output, default: Parts()][keyPath: keyPath][index, default: ""] += delta
        } else if let text = event["text"] as? String {
            items[output, default: Parts()][keyPath: keyPath][index] = text
        }
    }
}

// Keep credentials and conversation bodies on the configured provider origin.
private final class ProviderRedirects: NSObject, URLSessionTaskDelegate {
    static let shared = ProviderRedirects()

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard let source = response.url, let target = request.url else { completionHandler(nil); return }
        let upgrade = source.scheme?.lowercased() == "http" && target.scheme?.lowercased() == "https"
            && source.host?.lowercased() == target.host?.lowercased()
            && (source.port ?? 80) == 80 && (target.port ?? 443) == 443
        completionHandler(source.hasSameProviderOrigin(as: target) || upgrade ? request : nil)
    }
}
