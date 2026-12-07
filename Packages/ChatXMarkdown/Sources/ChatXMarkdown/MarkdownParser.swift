import Foundation

/// A small, deterministic Markdown subset parser.
///
/// Round-trip target (Requirement 16.1.3 / Property 32): for any AST `a` produced by this
/// parser, `parse(prettyPrint(a))` is equivalent to `a` under the relation in
/// `MarkdownAST.equivalent(to:)`. The parser is intentionally restrictive — anything
/// it does not recognize is preserved as `.rawText` (Requirement 16.1.4).
///
/// **Supported block patterns**:
/// - ATX headings: `# `, `## `, `### `, ... up to `######`
/// - Fenced code blocks: ``` ```lang ```
/// - Blockquote: lines beginning with `> `
/// - Unordered list: lines beginning with `- ` or `* `
/// - Ordered list: lines beginning with `<digits>. `
/// - Paragraph: any other consecutive non-blank lines
///
/// **Supported inline patterns**:
/// - `**bold**`, `*italic*`
/// - `` `inline code` ``
/// - `[link text](url)`
/// - everything else is `.text`
public struct MarkdownParser: Sendable {

    public init() {}

    public func parse(_ source: String) -> MarkdownAST {
        var lines = source.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        return parseBlocks(&lines)
    }

    // MARK: Block parsing

    private func parseBlocks(_ lines: inout [String]) -> [MarkdownNode] {
        var out: [MarkdownNode] = []
        while !lines.isEmpty {
            // Skip blank separators
            while let first = lines.first, first.trimmingCharacters(in: .whitespaces).isEmpty {
                lines.removeFirst()
            }
            guard !lines.isEmpty else { break }

            if let node = tryParseHeading(&lines) {
                out.append(node); continue
            }
            if let node = tryParseFencedCodeBlock(&lines) {
                out.append(node); continue
            }
            if let node = tryParseBlockquote(&lines) {
                out.append(node); continue
            }
            if let node = tryParseList(&lines) {
                out.append(node); continue
            }

            // Default: paragraph.
            out.append(parseParagraph(&lines))
        }
        return out
    }

    private func tryParseHeading(_ lines: inout [String]) -> MarkdownNode? {
        guard let first = lines.first else { return nil }
        let trimmed = first.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("#") else { return nil }

        var hashCount = 0
        for ch in trimmed {
            if ch == "#" { hashCount += 1 } else { break }
        }
        guard (1...6).contains(hashCount) else { return nil }
        let after = trimmed.index(trimmed.startIndex, offsetBy: hashCount)
        guard after < trimmed.endIndex, trimmed[after] == " " else { return nil }
        let content = String(trimmed[trimmed.index(after: after)...])
        lines.removeFirst()
        return .heading(level: hashCount, inlines: parseInlines(content))
    }

    private func tryParseFencedCodeBlock(_ lines: inout [String]) -> MarkdownNode? {
        guard let first = lines.first else { return nil }
        guard first.hasPrefix("```") else { return nil }
        let lang = String(first.dropFirst(3)).trimmingCharacters(in: .whitespaces)
        var i = 1
        var collected: [String] = []
        while i < lines.count {
            if lines[i].hasPrefix("```") {
                lines.removeFirst(i + 1)
                return .codeBlock(language: lang.isEmpty ? nil : lang, content: collected.joined(separator: "\n"))
            }
            collected.append(lines[i])
            i += 1
        }
        // Unclosed fence — streaming 场景：把已收集的内容当作进行中的代码块渲染，
        // 不消费 ``` 开头行，让下次 parse 重新尝试。
        if !collected.isEmpty {
            lines.removeFirst(i)   // 消费已收集的行（不含开头的 ``` 行）
            return .codeBlock(language: lang.isEmpty ? nil : lang, content: collected.joined(separator: "\n"))
        }
        return nil
    }

    private func tryParseBlockquote(_ lines: inout [String]) -> MarkdownNode? {
        guard let first = lines.first else { return nil }
        guard first.hasPrefix("> ") || first == ">" else { return nil }

        var inner: [String] = []
        while let line = lines.first, line.hasPrefix("> ") || line == ">" {
            let stripped: String
            if line == ">" { stripped = "" }
            else { stripped = String(line.dropFirst(2)) }
            inner.append(stripped)
            lines.removeFirst()
        }

        var innerLines = inner
        let nodes = parseBlocks(&innerLines)
        return .blockquote(nodes)
    }

    private func tryParseList(_ lines: inout [String]) -> MarkdownNode? {
        guard let first = lines.first else { return nil }

        // Unordered
        if first.hasPrefix("- ") || first.hasPrefix("* ") {
            var items: [[MarkdownNode]] = []
            while let line = lines.first, line.hasPrefix("- ") || line.hasPrefix("* ") {
                let content = String(line.dropFirst(2))
                items.append([.paragraph(parseInlines(content))])
                lines.removeFirst()
            }
            return .unorderedList(items: items)
        }

        // Ordered: starts with digits followed by ". "
        if let dotRange = first.range(of: ". "),
           first[..<dotRange.lowerBound].allSatisfy(\.isNumber),
           let start = Int(first[..<dotRange.lowerBound]) {
            var items: [[MarkdownNode]] = []
            var expectedNext = start
            while let line = lines.first,
                  let dot = line.range(of: ". "),
                  line[..<dot.lowerBound].allSatisfy(\.isNumber),
                  Int(line[..<dot.lowerBound]) != nil {
                let content = String(line[dot.upperBound...])
                items.append([.paragraph(parseInlines(content))])
                lines.removeFirst()
                expectedNext += 1
            }
            return .orderedList(start: start, items: items)
        }
        return nil
    }

    private func parseParagraph(_ lines: inout [String]) -> MarkdownNode {
        var collected: [String] = []
        while let first = lines.first {
            let trimmed = first.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { break }
            // Stop on any block-starting prefix
            if trimmed.hasPrefix("#") || first.hasPrefix("```") ||
               first.hasPrefix("> ") || first.hasPrefix("- ") || first.hasPrefix("* ") {
                break
            }
            // Stop on ordered list start
            if let dot = first.range(of: ". "),
               first[..<dot.lowerBound].allSatisfy(\.isNumber) {
                break
            }
            collected.append(first)
            lines.removeFirst()
        }
        return .paragraph(parseInlines(collected.joined(separator: "\n")))
    }

    // MARK: Inline parsing

    /// Parse inline content. Supports **bold**, *italic*, `code`, [text](url), and plain text.
    /// Anything else falls into `.text`.
    func parseInlines(_ source: String) -> [Inline] {
        var result: [Inline] = []
        var i = source.startIndex
        var pendingText = ""

        func flushText() {
            if !pendingText.isEmpty {
                result.append(.text(pendingText))
                pendingText = ""
            }
        }

        while i < source.endIndex {
            let c = source[i]

            // **bold**
            if c == "*", let end = scanDelimiter(source, from: i, delim: "**") {
                let inner = String(source[source.index(i, offsetBy: 2)..<end])
                flushText()
                result.append(.bold(parseInlines(inner)))
                i = source.index(end, offsetBy: 2)
                continue
            }
            // *italic*
            if c == "*", let end = scanSingle(source, from: i, delim: "*") {
                let inner = String(source[source.index(after: i)..<end])
                flushText()
                result.append(.italic(parseInlines(inner)))
                i = source.index(after: end)
                continue
            }
            // `inline code`
            if c == "`", let end = scanSingle(source, from: i, delim: "`") {
                let inner = String(source[source.index(after: i)..<end])
                flushText()
                result.append(.code(inner))
                i = source.index(after: end)
                continue
            }
            // [text](url)
            if c == "[", let link = scanLink(source, from: i) {
                flushText()
                result.append(.link(text: parseInlines(link.text), url: link.url))
                i = link.end
                continue
            }

            pendingText.append(c)
            i = source.index(after: i)
        }
        flushText()
        return result
    }

    private func scanDelimiter(_ s: String, from start: String.Index, delim: String) -> String.Index? {
        let openEnd = s.index(start, offsetBy: delim.count, limitedBy: s.endIndex) ?? s.endIndex
        guard openEnd <= s.endIndex,
              s.distance(from: start, to: openEnd) == delim.count,
              s[start..<openEnd] == delim
        else { return nil }
        // Find a non-overlapping close
        return s.range(of: delim, range: openEnd..<s.endIndex)?.lowerBound
    }

    private func scanSingle(_ s: String, from start: String.Index, delim: Character) -> String.Index? {
        var j = s.index(after: start)
        while j < s.endIndex {
            if s[j] == delim { return j }
            j = s.index(after: j)
        }
        return nil
    }

    private func scanLink(_ s: String, from start: String.Index)
        -> (text: String, url: String, end: String.Index)? {
        // [text](url)
        guard s[start] == "[",
              let textEnd = s.range(of: "]", range: s.index(after: start)..<s.endIndex)?.lowerBound,
              let parenStart = s.index(textEnd, offsetBy: 1, limitedBy: s.endIndex),
              parenStart < s.endIndex,
              s[parenStart] == "(",
              let urlEnd = s.range(of: ")", range: s.index(after: parenStart)..<s.endIndex)?.lowerBound
        else { return nil }
        let text = String(s[s.index(after: start)..<textEnd])
        let url  = String(s[s.index(after: parenStart)..<urlEnd])
        return (text, url, s.index(after: urlEnd))
    }
}
