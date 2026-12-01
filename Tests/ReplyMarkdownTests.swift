import XCTest
@testable import Partner

final class ReplyMarkdownTests: XCTestCase {
    func testUserMarkdownPreservesEscapedStrongAlongsideRealEmphasis() {
        let source = #"Show \*\*literal\*\* and **bold**."#
        let html = ReplyMarkdown.content(for: source, role: "user").renderHTML()
        XCTAssertTrue(html.contains("Show **literal** and <strong>bold</strong>."), html)
    }

    func testNormalAndEscapedStrongAfterStreamingDelimitersClose() {
        for delimiter in ["**", #"\*\*"#] {
            let prefix = "普通 " + delimiter + "text"
            XCTAssertFalse(ReplyMarkdown.content(for: prefix).renderHTML().contains("<strong>"))
            let completed = prefix + delimiter + " 👋"
            let html = ReplyMarkdown.content(for: completed).renderHTML()
            XCTAssertTrue(html.contains("普通 <strong>text</strong> 👋"), html)
            XCTAssertEqual(ReplyMarkdown.content(for: completed, role: "assistant").renderHTML(), html)
        }
    }

    func testEscapedDelimitersInCodeRemainLiteral() {
        let sample = #"\*\*text\*\*"#
        let inline = ReplyMarkdown.content(for: "`" + sample + "` " + sample).renderHTML()
        XCTAssertTrue(inline.contains("<code>" + sample + "</code> <strong>text</strong>"), inline)
        let code = "~~~swift\n    let value = \"" + sample + "\""
        let partial = ReplyMarkdown.content(for: code).renderHTML()
        let finished = ReplyMarkdown.content(for: code + "\n~~~\n\n" + sample).renderHTML()
        XCTAssertTrue(partial.contains(sample))
        XCTAssertFalse(partial.contains("<strong>"))
        XCTAssertTrue(finished.contains(sample))
        XCTAssertTrue(finished.contains("<strong>text</strong>"))
    }

    func testListsQuoteLinkAndTable() {
        let source = "3. 外层\n   - 内层\n4. 下一项\n\n> [来源](https://example.org)\n> 第二行\n\n| A | B |\n|---|---|\n| a | b |"
        let html = ReplyMarkdown.content(for: source).renderHTML()
        for fragment in ["<ol start=\"3\">", "<ul>", "<blockquote>", "href=\"https://example.org\"", "<table>"] {
            XCTAssertTrue(html.contains(fragment), html)
        }
        let emptyRight = ReplyMarkdown.content(for: "| A | B |\n|---|---|\n| a | |")
        let emptyLeft = ReplyMarkdown.content(for: "| A | B |\n|---|---|\n| | a |")
        XCTAssertNotEqual(emptyRight, emptyLeft)
    }
}
