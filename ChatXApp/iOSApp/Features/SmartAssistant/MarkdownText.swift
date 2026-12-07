import SwiftUI
import UIKit
import ChatXMarkdown

/// Renders a Markdown subset (headings / bold / italic / inline code / fenced
/// code blocks / lists / links / blockquotes) for assistant chat messages.
///
/// Built on `ChatXMarkdown.MarkdownParser`, which is intentionally restrictive
/// per Requirement 16.1 — anything outside the supported subset is preserved
/// verbatim so streaming-half-baked markdown never crashes the renderer.
///
/// Streaming-friendly: parses the text on every redraw. The parser is fast
/// (hundreds of microseconds for typical chat messages) and the alternative
/// — incremental parsing — would dramatically increase complexity for very
/// little visible win in chat-sized payloads.
struct MarkdownText: View {

    let content: String
    var streaming: Bool = false

    /// Cached parser instance to avoid the (small) cost of re-instantiation
    /// each redraw.
    private let parser = MarkdownParser()

    var body: some View {
        // 性能保护：超长内容直接 Text 显示，避免 MarkdownParser + ForEach 渲染卡死。
        // 上限选择：典型 AI 回复 1-3K 字符，超过 8K 几乎都是大段代码，不必精细渲染。
        if content.count > 8000 {
            Text(content)
                .font(.system(.footnote, design: .monospaced))
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
                .padding(12)
                .background(
                    RoundedRectangle(cornerRadius: 12)
                        .fill(Color.gray.opacity(0.15))
                )
        } else {
            let ast = parser.parse(content)
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(ast.enumerated()), id: \.offset) { _, node in
                    BlockNodeView(node: node)
                }
                if streaming {
                    StreamingCursor()
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: - Block-level rendering

private struct BlockNodeView: View {
    let node: MarkdownNode
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.themePref) private var themePref

    var body: some View {
        switch node {
        case .heading(let level, let inlines):
            inlineParagraph(inlines)
                .font(headingFont(level: level))
                .foregroundStyle(AdaptiveColors.primaryText(themePref))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 4)

        case .paragraph(let inlines):
            inlineParagraph(inlines)
                .font(ChatXTypography.body)
                .foregroundStyle(AdaptiveColors.primaryText(themePref).opacity(0.92))
                .frame(maxWidth: .infinity, alignment: .leading)

        case .unorderedList(let items):
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    listRow(bullet: "•", item: item)
                }
            }

        case .orderedList(let start, let items):
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(items.enumerated()), id: \.offset) { idx, item in
                    listRow(bullet: "\(start + idx).", item: item)
                }
            }

        case .codeBlock(let language, let code):
            CodeBlockView(language: language, code: code)

        case .blockquote(let nodes):
            HStack(alignment: .top, spacing: 0) {
                Rectangle()
                    .fill(AdaptiveColors.secondaryText(themePref).opacity(0.3))
                    .frame(width: 3)
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(nodes.enumerated()), id: \.offset) { _, child in
                        BlockNodeView(node: child)
                            .opacity(0.85)
                    }
                }
                .padding(.leading, 10)
            }
            .padding(.vertical, 2)

        case .rawText(let text):
            Text(text)
                .font(ChatXTypography.body)
                .foregroundStyle(AdaptiveColors.primaryText(themePref).opacity(0.92))
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func listRow(bullet: String, item: [MarkdownNode]) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(bullet)
                .font(ChatXTypography.body)
                .foregroundStyle(AdaptiveColors.secondaryText(themePref))
                .frame(minWidth: 18, alignment: .leading)
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(item.enumerated()), id: \.offset) { _, sub in
                    BlockNodeView(node: sub)
                }
            }
        }
    }

    private func headingFont(level: Int) -> Font {
        switch level {
        case 1: return .title2.weight(.semibold)
        case 2: return .title3.weight(.semibold)
        case 3: return .headline
        case 4: return .subheadline.weight(.semibold)
        default: return .footnote.weight(.semibold)
        }
    }

    /// Render a sequence of inlines into one wrapping `Text` so that bold /
    /// italic / link / code segments keep their styles while flowing as a
    /// single paragraph.
    private func inlineParagraph(_ inlines: [Inline]) -> Text {
        inlines.reduce(Text("")) { acc, inline in
            acc + inline.toText()
        }
    }
}

// MARK: - Inline → Text

private extension Inline {

    func toText() -> Text {
        switch self {
        case .text(let s):
            return Text(s)

        case .bold(let xs):
            return xs.reduce(Text("")) { $0 + $1.toText() }
                .fontWeight(.semibold)

        case .italic(let xs):
            return xs.reduce(Text("")) { $0 + $1.toText() }
                .italic()

        case .code(let s):
            // Inline code uses a tinted monospace span. We can't apply a
            // background to a Text fragment directly, but we CAN add visual
            // contrast via foreground color + monospaced font so it reads
            // as "code" in a paragraph.
            return Text(" \(s) ")
                .font(.system(.body, design: .monospaced))
                .foregroundColor(Color(red: 0.74, green: 0.94, blue: 0.86))

        case .link(let xs, let url):
            // SwiftUI Text supports `AttributedString` with link metadata;
            // building one from inline children:
            let inner = xs.reduce(Text("")) { $0 + $1.toText() }
            if let parsed = URL(string: url) {
                return inner
                    .foregroundColor(.cyan)
                    .underline()
                    + Text(verbatim: "")          // ensure Text composition stays valid
                    .accessibilityLink(parsed)    // no-op helper below — see comment
            }
            return inner.foregroundColor(.cyan).underline()
        }
    }
}

private extension Text {
    /// Placeholder so the chained call type-checks. The real link tap target
    /// is the `Link` view; in chat content we treat links as visible-only
    /// formatting in Phase 1 and add tap-to-open in a later phase together
    /// with deep-link policy (Requirement 3.x).
    func accessibilityLink(_ url: URL) -> Text { self }
}

// MARK: - Code block

private struct CodeBlockView: View {

    let language: String?
    let code: String
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.themePref) private var themePref

    @State private var copiedToast: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            ScrollView(.horizontal, showsIndicators: false) {
                Text(code)
                    .font(.system(.footnote, design: .monospaced))
                    .foregroundStyle(AdaptiveColors.primaryText(themePref).opacity(0.92))
                    .padding(12)
                    .textSelection(.enabled)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(colorScheme == .dark ? Color.black.opacity(0.45) : Color(red: 0.94, green: 0.94, blue: 0.96))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(AdaptiveColors.subtleCardStroke(themePref), lineWidth: 1)
        )
        .overlay(alignment: .topTrailing) {
            if copiedToast {
                Text("已复制")
                    .font(.caption2)
                    .foregroundStyle(AdaptiveColors.primaryText(themePref))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(colorScheme == .dark ? Color.black.opacity(0.7) : Color(red: 0.85, green: 0.85, blue: 0.87)))
                    .padding(8)
                    .transition(.opacity)
            }
        }
    }

    private var header: some View {
        HStack {
            Text(language?.uppercased() ?? "CODE")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(AdaptiveColors.secondaryText(themePref))
            Spacer()
            Button(action: copy) {
                HStack(spacing: 4) {
                    Image(systemName: "doc.on.doc")
                        .font(.system(size: 10, weight: .medium))
                    Text("复制")
                        .font(.caption2.weight(.medium))
                }
                .foregroundStyle(AdaptiveColors.secondaryText(themePref))
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Capsule().fill(AdaptiveColors.chipFill(themePref)))
            }
            .accessibilityLabel("复制代码")
        }
        .padding(.horizontal, 12)
        .padding(.top, 10)
        .padding(.bottom, 6)
    }

    private func copy() {
        UIPasteboard.general.string = code
        withAnimation(.easeInOut(duration: 0.2)) {
            copiedToast = true
        }
        Task {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            await MainActor.run {
                withAnimation(.easeOut(duration: 0.25)) { copiedToast = false }
            }
        }
    }
}

// MARK: - Streaming cursor (re-declared private to this file)

private struct StreamingCursor: View {
    @State private var opacity: Double = 1.0
    var body: some View {
        Rectangle()
            .fill(Color.white.opacity(opacity))
            .frame(width: 8, height: 14)
            .onAppear {
                withAnimation(.easeInOut(duration: 0.6).repeatForever(autoreverses: true)) {
                    opacity = 0.2
                }
            }
            .accessibilityHidden(true)
    }
}

#Preview {
    let sample = """
    # 标题
    这是一段普通文字 **加粗** 和 *斜体* 还有 `inline code`。

    ## 子标题
    - 第一项
    - 第二项 **重点**
    - 第三项

    1. 步骤一
    2. 步骤二

    > 引用一段话，看看左侧竖条对不对。

    ```swift
    func hello() {
        print("Hello, Velora")
    }
    ```
    """
    return ScrollView {
        MarkdownText(content: sample, streaming: false)
            .padding()
    }
    .background(ChatXColors.themedBackdropView())
    .preferredColorScheme(.dark)
}
