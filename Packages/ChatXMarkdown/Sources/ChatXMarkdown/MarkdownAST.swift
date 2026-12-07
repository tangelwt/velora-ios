import Foundation

/// The supported subset of GitHub-Flavored Markdown for ChatX (Requirement 16.1.1).
///
/// Subset: headings, ordered/unordered lists, fenced code blocks with optional language tag,
/// inline code, bold, italic, links, blockquotes. Anything outside the subset is preserved
/// as plain text per Requirement 16.1.4.
public enum MarkdownNode: Sendable, Equatable, Hashable {

    // Block-level
    case heading(level: Int, inlines: [Inline])
    case paragraph([Inline])
    case unorderedList(items: [[MarkdownNode]])
    case orderedList(start: Int, items: [[MarkdownNode]])
    case codeBlock(language: String?, content: String)
    case blockquote([MarkdownNode])
    case rawText(String)               // unsupported segment preserved verbatim
}

/// Inline (within a paragraph or heading).
public enum Inline: Sendable, Equatable, Hashable {
    case text(String)
    case bold([Inline])
    case italic([Inline])
    case code(String)                  // inline code
    case link(text: [Inline], url: String)
}

/// A document is a list of block-level nodes.
public typealias MarkdownAST = [MarkdownNode]

// MARK: AST equivalence under the documented relation (Property 32)

extension Array where Element == MarkdownNode {

    /// Per design §15 / Requirement 16.1.3, "AST equivalence" is field-by-field equality
    /// after normalizing whitespace at the boundaries of inline runs (consecutive `text`
    /// inlines are merged). The pretty-printer can produce extra paragraph splits or
    /// runs that the parser merges; this normalization lets us compare equality.
    public func normalized() -> MarkdownAST {
        map { $0.normalized() }
    }

    public func equivalent(to other: MarkdownAST) -> Bool {
        normalized() == other.normalized()
    }
}

extension MarkdownNode {
    public func normalized() -> MarkdownNode {
        switch self {
        case .heading(let l, let inlines):
            return .heading(level: l, inlines: Self.mergeAdjacentText(inlines.map { $0.normalized() }))
        case .paragraph(let inlines):
            return .paragraph(Self.mergeAdjacentText(inlines.map { $0.normalized() }))
        case .unorderedList(let items):
            return .unorderedList(items: items.map { $0.normalized() })
        case .orderedList(let start, let items):
            return .orderedList(start: start, items: items.map { $0.normalized() })
        case .codeBlock, .rawText:
            return self
        case .blockquote(let nodes):
            return .blockquote(nodes.normalized())
        }
    }

    private static func mergeAdjacentText(_ inlines: [Inline]) -> [Inline] {
        var out: [Inline] = []
        for i in inlines {
            if case .text(let s) = i, case .text(let prev) = out.last {
                out[out.count - 1] = .text(prev + s)
            } else {
                out.append(i)
            }
        }
        return out
    }
}

extension Inline {
    func normalized() -> Inline {
        switch self {
        case .text:                       return self
        case .bold(let xs):               return .bold(xs.map { $0.normalized() })
        case .italic(let xs):             return .italic(xs.map { $0.normalized() })
        case .code:                       return self
        case .link(let xs, let url):      return .link(text: xs.map { $0.normalized() }, url: url)
        }
    }
}
