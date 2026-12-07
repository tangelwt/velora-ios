import Foundation

/// Serialize a `MarkdownAST` back to a Markdown string.
///
/// Round-trip property (Property 32): `parse(prettyPrint(a)).equivalent(to: a)` for every
/// AST `a` in the supported subset.
public struct MarkdownPrettyPrinter: Sendable {

    public init() {}

    public func prettyPrint(_ ast: MarkdownAST) -> String {
        var blocks: [String] = []
        for node in ast {
            blocks.append(printNode(node))
        }
        // Block separator: a single blank line.
        return blocks.joined(separator: "\n\n")
    }

    // MARK: Node printing

    private func printNode(_ node: MarkdownNode) -> String {
        switch node {
        case .heading(let level, let inlines):
            return String(repeating: "#", count: level) + " " + printInlines(inlines)
        case .paragraph(let inlines):
            return printInlines(inlines)
        case .unorderedList(let items):
            return items.map { itemBlocks in
                "- " + indentContinuation(printItemBody(itemBlocks))
            }.joined(separator: "\n")
        case .orderedList(let start, let items):
            return items.enumerated().map { (idx, itemBlocks) in
                "\(start + idx). " + indentContinuation(printItemBody(itemBlocks))
            }.joined(separator: "\n")
        case .codeBlock(let lang, let content):
            return "```" + (lang ?? "") + "\n" + content + "\n```"
        case .blockquote(let nodes):
            let inner = prettyPrint(nodes)
            return inner
                .split(separator: "\n", omittingEmptySubsequences: false)
                .map { $0.isEmpty ? ">" : "> " + $0 }
                .joined(separator: "\n")
        case .rawText(let s):
            return s
        }
    }

    private func printItemBody(_ blocks: [MarkdownNode]) -> String {
        // For our subset, list items are typically a single paragraph.
        // We render the first block on the same line and the rest as continuation lines.
        guard let first = blocks.first else { return "" }
        return printNode(first) + (
            blocks.count > 1
                ? "\n" + blocks.dropFirst().map { printNode($0) }.joined(separator: "\n\n")
                : ""
        )
    }

    private func indentContinuation(_ text: String) -> String {
        // No-op for now; reserved for nested continuation indentation.
        return text
    }

    // MARK: Inline printing

    private func printInlines(_ inlines: [Inline]) -> String {
        inlines.map { printInline($0) }.joined()
    }

    private func printInline(_ inline: Inline) -> String {
        switch inline {
        case .text(let s):                  return s
        case .bold(let xs):                 return "**" + printInlines(xs) + "**"
        case .italic(let xs):               return "*"  + printInlines(xs) + "*"
        case .code(let s):                  return "`"  + s + "`"
        case .link(let xs, let url):        return "["  + printInlines(xs) + "](" + url + ")"
        }
    }
}
