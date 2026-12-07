import XCTest
@testable import ChatXMarkdown

/// Property 32: Markdown round-trip
/// "FOR ALL valid Markdown ASTs `a` in the supported subset, parse(prettyPrint(a)) ≅ a
/// under the documented AST-equivalence relation."
final class MarkdownRoundTripPropertyTests: XCTestCase {

    private static let iterations = 100

    func test_property_32_round_trip_random_asts() {
        var rng = SeededRNG(seed: 0xCAFE_F00D)
        for i in 0..<Self.iterations {
            let ast = randomDocument(rng: &rng, maxBlocks: 5)
            let printed = MarkdownPrettyPrinter().prettyPrint(ast)
            let reparsed = MarkdownParser().parse(printed)
            XCTAssertTrue(
                ast.equivalent(to: reparsed),
                """
                Round-trip failed at iteration \(i).
                Original AST: \(ast)
                Printed:
                \(printed)
                Re-parsed: \(reparsed)
                """
            )
        }
    }

    // MARK: Pinned corpus — known-tricky edge cases

    func test_corpus_round_trip() {
        let corpus: [MarkdownAST] = [
            [.heading(level: 1, inlines: [.text("Title")])],
            [.paragraph([.bold([.text("hello")])])],
            [.codeBlock(language: "python", content: "print('x')")],
            [.unorderedList(items: [
                [.paragraph([.text("a")])],
                [.paragraph([.text("b")])]
            ])],
            [.orderedList(start: 1, items: [
                [.paragraph([.text("first")])],
                [.paragraph([.text("second")])]
            ])],
            [.blockquote([.paragraph([.text("quoted")])])],
            [
                .heading(level: 2, inlines: [.text("Demo")]),
                .paragraph([.text("see "), .link(text: [.text("here")], url: "https://x.com")]),
                .codeBlock(language: nil, content: "no lang")
            ]
        ]
        for ast in corpus {
            let printed = MarkdownPrettyPrinter().prettyPrint(ast)
            let reparsed = MarkdownParser().parse(printed)
            XCTAssertTrue(ast.equivalent(to: reparsed),
                "Corpus round-trip failed.\nAST=\(ast)\nPrinted=\n\(printed)\nReparsed=\(reparsed)")
        }
    }

    // MARK: Generators

    private func randomDocument(rng: inout SeededRNG, maxBlocks: Int) -> MarkdownAST {
        let count = Int.random(in: 1...maxBlocks, using: &rng)
        return (0..<count).map { _ in randomBlock(rng: &rng) }
    }

    private func randomBlock(rng: inout SeededRNG) -> MarkdownNode {
        // Weights: paragraph 40%, heading 15%, code 10%, ul 15%, ol 10%, blockquote 10%
        let r = Int.random(in: 0..<100, using: &rng)
        switch r {
        case 0..<40:
            return .paragraph(randomInlines(rng: &rng, depth: 0))
        case 40..<55:
            return .heading(level: Int.random(in: 1...6, using: &rng),
                            inlines: randomInlines(rng: &rng, depth: 0))
        case 55..<65:
            let langs: [String?] = [nil, "swift", "python", "json", "bash"]
            let content = randomCodeContent(rng: &rng)
            return .codeBlock(language: langs.randomElement(using: &rng)!, content: content)
        case 65..<80:
            let n = Int.random(in: 1...3, using: &rng)
            let items: [[MarkdownNode]] = (0..<n).map { _ in
                [.paragraph(randomInlines(rng: &rng, depth: 0))]
            }
            return .unorderedList(items: items)
        case 80..<90:
            let n = Int.random(in: 1...3, using: &rng)
            let start = Int.random(in: 1...10, using: &rng)
            let items: [[MarkdownNode]] = (0..<n).map { _ in
                [.paragraph(randomInlines(rng: &rng, depth: 0))]
            }
            return .orderedList(start: start, items: items)
        default:
            // Blockquote (no nesting to keep it tractable)
            return .blockquote([.paragraph(randomInlines(rng: &rng, depth: 0))])
        }
    }

    private func randomInlines(rng: inout SeededRNG, depth: Int) -> [Inline] {
        let count = Int.random(in: 1...4, using: &rng)
        return (0..<count).map { _ in randomInline(rng: &rng, depth: depth) }
    }

    private func randomInline(rng: inout SeededRNG, depth: Int) -> Inline {
        // Limit recursion
        if depth >= 1 {
            return .text(randomPlainText(rng: &rng))
        }
        let r = Int.random(in: 0..<100, using: &rng)
        switch r {
        case 0..<55:  return .text(randomPlainText(rng: &rng))
        case 55..<70: return .bold([.text(randomPlainText(rng: &rng))])
        case 70..<82: return .italic([.text(randomPlainText(rng: &rng))])
        case 82..<92: return .code(randomCodeText(rng: &rng))
        default:      return .link(text: [.text(randomPlainText(rng: &rng))],
                                   url: randomURL(rng: &rng))
        }
    }

    private func randomPlainText(rng: inout SeededRNG) -> String {
        // Plain words with no Markdown delimiters and no newlines, separated by single spaces.
        let words = ["hello", "world", "Velora", "你好", "聊天", "smart", "fast"]
        let n = Int.random(in: 1...5, using: &rng)
        return (0..<n).map { _ in words.randomElement(using: &rng)! }.joined(separator: " ")
    }

    private func randomCodeText(rng: inout SeededRNG) -> String {
        let snippets = ["x", "let y = 1", "a+b", "f()", "true"]
        return snippets.randomElement(using: &rng)!
    }

    private func randomCodeContent(rng: inout SeededRNG) -> String {
        let bodies = [
            "let x = 1",
            "print('hi')",
            "{ \"ok\": true }",
            "echo done"
        ]
        return bodies.randomElement(using: &rng)!
    }

    private func randomURL(rng: inout SeededRNG) -> String {
        let urls = ["https://example.com", "https://chatx.app", "https://docs.swift.org"]
        return urls.randomElement(using: &rng)!
    }
}

// Reuse splitmix64 RNG (independent copy from ChatXSSE tests)
struct SeededRNG: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { self.state = seed == 0 ? 0xDEADBEEF : seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}
