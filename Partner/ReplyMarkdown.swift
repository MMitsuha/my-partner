import MarkdownUI
import SwiftUI

struct ReplyContent {
    let text: String
    let reasoning: String

    init(text: String, reasoning: String? = nil, streaming: Bool = false) {
        let open = "<think>"
        let close = "</think>"
        var answer = text[...]
        var sections = reasoning.map { [$0] } ?? []

        // Some compatible providers put thinking at the start of the answer text.
        // Leave tags in ordinary prose and Markdown code alone.
        while true {
            let leading = answer.drop(while: \.isWhitespace)
            let indentation = answer[..<leading.startIndex].reversed().prefix { !$0.isNewline }
            guard indentation.count < 4, !indentation.contains("\t") else { break }
            if streaming, open.hasPrefix(leading) {
                answer = ""
                break
            }
            guard leading.hasPrefix(open) else { break }
            let thinking = leading.dropFirst(open.count)
            if let end = thinking.range(of: close) {
                sections.append(String(thinking[..<end.lowerBound]))
                answer = thinking[end.upperBound...].drop(while: \.isNewline)
            } else {
                // Keep a closing tag split across streaming chunks out of the transcript.
                let suffix = streaming ? (1..<close.count).reversed().first { thinking.hasSuffix(close.prefix($0)) } : nil
                sections.append(String(thinking.dropLast(suffix ?? 0)))
                answer = ""
                break
            }
        }

        self.text = String(answer)
        self.reasoning = sections.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }.joined(separator: "\n\n")
    }
}

struct AssistantReply: View {
    let message: Message
    let isStreaming: Bool
    @State private var isExpanded = false

    var body: some View {
        let content = ReplyContent(text: message.text, reasoning: message.reasoning, streaming: isStreaming)
        let isThinking = isStreaming && content.text.isEmpty
        if !content.reasoning.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Button { isExpanded.toggle() } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.forward")
                            .font(.caption2.weight(.semibold)).frame(width: 14)
                            .rotationEffect(.degrees(isExpanded ? 90 : 0))
                            .accessibilityHidden(true)
                        Text(isThinking ? "思考中…" : "思考过程")
                            .layoutPriority(1)
                        if isThinking, !isExpanded, let preview = preview(of: content.reasoning) {
                            Text(verbatim: preview).lineLimit(1).accessibilityHidden(true)
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityValue(isExpanded ? "已展开" : "已折叠")
                if isExpanded {
                    ReplyMarkdown(source: content.reasoning, isReasoning: true).equatable()
                        .padding(.leading, 20)
                }
            }
        }
        if !content.text.isEmpty {
            ReplyMarkdown(source: content.text).equatable()
        } else if content.reasoning.isEmpty, isStreaming {
            ProgressView().controlSize(.small).accessibilityLabel("正在回复")
        }
    }

    private func preview(of reasoning: String) -> String? {
        guard let end = reasoning.firstIndex(where: \.isNewline) else { return nil }
        let line = reasoning[..<end].replacingOccurrences(of: "**", with: "")
        return line.isEmpty ? nil : "· " + line
    }
}

struct ReplyMarkdown: View, Equatable {
    let source: String
    var role = "assistant"
    var isReasoning = false

    var body: some View {
        Markdown(Self.content(for: source, role: role))
            .markdownSoftBreakMode(.lineBreak)
            .markdownTextStyle(\.text) {
                if isReasoning {
                    FontSize(FontProperties.defaultSize * 0.85)
                    ForegroundColor(.secondary)
                }
            }
            .markdownTextStyle(\.strong) { FontWeight(.bold) }
            .markdownBlockStyle(\.codeBlock) { block in
                ScrollView(.horizontal) {
                    block.label
                        .markdownTextStyle { FontFamilyVariant(.monospaced) }
                        .padding(12)
                }
                .background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 8))
            }
            .markdownBlockStyle(\.table) { table in
                ScrollView(.horizontal) { table.label.fixedSize(horizontal: true, vertical: true) }
            }
            .markdownBlockStyle(\.blockquote) { quote in
                quote.label.padding(.leading, 10)
                    .overlay(alignment: .leading) { Rectangle().fill(.secondary.opacity(0.4)).frame(width: 3) }
            }
            .markdownImageProvider(.asset)
            .markdownInlineImageProvider(.asset)
            .frame(maxWidth: .infinity, alignment: .leading)
            .textSelection(.enabled)
    }

    static func content(for source: String, role: String = "assistant") -> MarkdownContent {
        guard role == "assistant", source.contains(#"\*\*"#),
              let spans = try? AttributedString(markdown: source, options: .init(appliesSourcePositionAttributes: true))
        else { return MarkdownContent(source) }

        // Some providers escape both strong delimiters. Repair pairs in prose only;
        // source positions keep code fences, code spans and link destinations intact.
        let result = NSMutableString(string: source)
        for run in spans.runs.reversed() {
            guard run.inlinePresentationIntent?.contains(.code) != true,
                  run.inlinePresentationIntent?.contains(.inlineHTML) != true,
                  run.inlinePresentationIntent?.contains(.blockHTML) != true,
                  run.presentationIntent?.components.contains(where: {
                      if case .codeBlock = $0.kind { return true }
                      return false
                  }) != true,
                  let position = run.markdownSourcePosition,
                  let range = Range<String.Index>(position, in: source) else { continue }
            let original = String(source[range])
            let repaired = original.replacingOccurrences(
                of: #"(?<!\\)\\\*\\\*(?=\S)(.+?)(?<=\S)(?<!\\)\\\*\\\*"#,
                with: "**$1**", options: .regularExpression)
            if repaired != original {
                result.replaceCharacters(in: NSRange(range, in: source), with: repaired)
            }
        }
        return MarkdownContent(result as String)
    }
}
