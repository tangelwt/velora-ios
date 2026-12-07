import SwiftUI

/// Renders a single chat message. User messages get a soft-violet bubble on the right
/// (Requirement 3.4.6); assistant messages render document-style on the left — no avatar.
struct MessageBubble: View {

    let message: ChatMessage
    var onCopy: (() -> Void)? = nil
    var onShare: (() -> Void)? = nil
    var onRegenerate: (() -> Void)? = nil
    var onEdit: (() -> Void)? = nil
    var onDelete: (() -> Void)? = nil

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.themePref) private var themePref

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            if message.role == .user {
                Spacer(minLength: 40)
                userBubble
            } else {
                assistantText
                Spacer(minLength: 0)
            }
        }
    }

    // MARK: User

    private var userBubble: some View {
        Text(message.content)
            .font(ChatXTypography.body)
            .foregroundStyle(AdaptiveColors.userBubbleText(themePref))
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 18)
                    .fill(AdaptiveColors.userBubble(themePref))
            )
            .overlay(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 18)
                    .stroke(AdaptiveColors.cardStroke(themePref), lineWidth: 1)
            }
            .contextMenu {
                Button {
                    UIPasteboard.general.string = message.content
                    onCopy?()
                } label: { Label("复制", systemImage: "doc.on.doc") }
                Button {
                    onEdit?()
                } label: { Label("修改", systemImage: "pencil") }
                Button(role: .destructive) {
                    onDelete?()
                } label: { Label("删除", systemImage: "trash") }
            }
            .accessibilityLabel("用户消息：\(message.content)")
    }

    // MARK: Assistant

    private var assistantText: some View {
        VStack(alignment: .leading, spacing: 6) {
            // 流式时：内容含 ``` 直接整段灰色框显示；不含就普通文字
            // 结束后：MarkdownText 完整渲染
            if message.streaming {
                if message.content.contains("```") {
                    Text(message.content)
                        .font(.system(.footnote, design: .monospaced))
                        .foregroundStyle(AdaptiveColors.primaryText(themePref).opacity(0.92))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                        .padding(12)
                        .background(
                            RoundedRectangle(cornerRadius: 12)
                                .fill(colorScheme == .dark ? Color.black.opacity(0.45) : Color(red: 0.94, green: 0.94, blue: 0.96))
                        )
                } else {
                    Text(message.content)
                        .font(ChatXTypography.body)
                        .foregroundStyle(AdaptiveColors.primaryText(themePref).opacity(0.92))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
            } else {
                MarkdownText(content: message.content, streaming: false)
                    .accessibilityLabel("AI 消息：\(message.content)")
            }

            // Action buttons (only show when not streaming)
            if !message.streaming {
                HStack(spacing: 6) {
                    actionIcon("doc.on.doc") {
                        UIPasteboard.general.string = message.content
                        onCopy?()
                    }
                    actionIcon("square.and.arrow.up") {
                        onShare?()
                    }
                    actionIcon("arrow.clockwise") {
                        onRegenerate?()
                    }
                    if let onDelete {
                        actionIcon("trash") {
                            onDelete()
                        }
                    }
                }
                .padding(.top, 2)
            }
        }
    }

    private func actionIcon(_ systemName: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(AdaptiveColors.tertiaryText(themePref))
                .frame(width: 28, height: 28)
        }
        .buttonStyle(.plain)
    }
}

#Preview {
    VStack(spacing: 20) {
        MessageBubble(message: ChatMessage(role: .user, content: "你好，今天怎么样？"))
        MessageBubble(message: ChatMessage(role: .assistant, content: "嗯，我在听。说说看？", streaming: false))
        MessageBubble(message: ChatMessage(role: .assistant, content: "正在生成中…", streaming: true))
    }
    .padding()
    .background(ChatXColors.themedBackdropView())
}

