import MarkdownUI
import SwiftUI

struct ReplyMarkdown: View, Equatable {
    let source: String
    var role = "assistant"

    var body: some View {
        Markdown(Self.content(for: source, role: role))
            .markdownSoftBreakMode(.lineBreak)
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
