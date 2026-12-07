import XCTest
@testable import ChatXMarkdown

final class MarkdownExamplesTests: XCTestCase {

    func test_paragraph_round_trips_plain_text() {
        let src = "Hello world."
        let ast = MarkdownParser().parse(src)
        XCTAssertEqual(ast, [.paragraph([.text("Hello world.")])])
        let printed = MarkdownPrettyPrinter().prettyPrint(ast)
        XCTAssertEqual(printed, "Hello world.")
    }

    func test_heading_levels() {
        let cases: [(String, Int)] = [
            ("# Title", 1), ("## Title", 2), ("### Title", 3),
            ("#### Title", 4), ("##### Title", 5), ("###### Title", 6)
        ]
        for (src, level) in cases {
            let ast = MarkdownParser().parse(src)
            XCTAssertEqual(ast, [.heading(level: level, inlines: [.text("Title")])])
        }
    }

    func test_code_block_with_language() {
        let src = """
        ```swift
        let x = 1
        ```
        """
        let ast = MarkdownParser().parse(src)
        XCTAssertEqual(ast, [.codeBlock(language: "swift", content: "let x = 1")])
        let printed = MarkdownPrettyPrinter().prettyPrint(ast)
        XCTAssertTrue(printed.contains("```swift\n"))
        XCTAssertTrue(printed.contains("\nlet x = 1\n```"))
    }

    func test_unordered_list() {
        let src = """
        - apple
        - banana
        - cherry
        """
        let ast = MarkdownParser().parse(src)
        XCTAssertEqual(ast.count, 1)
        if case .unorderedList(let items) = ast[0] {
            XCTAssertEqual(items.count, 3)
        } else {
            XCTFail("expected unordered list")
        }
    }

    func test_ordered_list_preserves_start() {
        let src = """
        3. third
        4. fourth
        """
        let ast = MarkdownParser().parse(src)
        XCTAssertEqual(ast.count, 1)
        if case .orderedList(let start, let items) = ast[0] {
            XCTAssertEqual(start, 3)
            XCTAssertEqual(items.count, 2)
        } else {
            XCTFail("expected ordered list")
        }
    }

    func test_blockquote() {
        let src = """
        > one
        > two
        """
        let ast = MarkdownParser().parse(src)
        XCTAssertEqual(ast.count, 1)
        if case .blockquote(let nodes) = ast[0] {
            XCTAssertEqual(nodes.count, 1)
            XCTAssertEqual(nodes[0], .paragraph([.text("one\ntwo")]))
        } else {
            XCTFail("expected blockquote")
        }
    }

    func test_inline_bold_italic_code() {
        let src = "**bold** *italic* `code`"
        let ast = MarkdownParser().parse(src)
        XCTAssertEqual(ast.count, 1)
        guard case .paragraph(let inlines) = ast[0] else {
            XCTFail("expected paragraph"); return
        }
        XCTAssertEqual(inlines, [
            .bold([.text("bold")]),
            .text(" "),
            .italic([.text("italic")]),
            .text(" "),
            .code("code")
        ])
    }

    func test_inline_link() {
        let src = "see [docs](https://example.com)"
        let ast = MarkdownParser().parse(src)
        XCTAssertEqual(ast, [.paragraph([
            .text("see "),
            .link(text: [.text("docs")], url: "https://example.com")
        ])])
    }
}
