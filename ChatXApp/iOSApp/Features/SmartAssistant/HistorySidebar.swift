import SwiftUI
import ChatXCore

/// The chat-history sidebar (Requirement 3.11). Slides in from the right when
/// the user taps the history icon or swipes from the right edge.
///
/// Visual style: glass-morphism panel over a darkened underlay, grouped list
/// with subtle dividers, swipe-left for archive/delete.
struct HistorySidebar: View {

    @Bindable var store: HistoryStore
    @Binding var isPresented: Bool
    var onSelect: (HistoryItem) -> Void
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.themePref) private var themePref

    var body: some View {
        ZStack(alignment: .leading) {
            // Underlay — dim the chat behind, tap to dismiss.
            if isPresented {
                Color.black.opacity(0.5)
                    .ignoresSafeArea()
                    .onTapGesture { dismiss() }
                    .transition(.opacity)
            }

            // Sidebar panel — slides in from the LEFT (Western convention,
            // matches ChatGPT / Claude / Cursor).
            if isPresented {
                panel
                    .frame(maxWidth: 340)
                    .frame(maxHeight: .infinity)
                    .background(.ultraThinMaterial)
                    .background(ChatXColors.themedBackdropView())
                    .overlay(alignment: .trailing) {
                        Rectangle()
                            .fill(Color.white.opacity(0.06))
                            .frame(width: 0.5)
                    }
                    .transition(.move(edge: .leading))
            }
        }
        .animation(.spring(response: 0.4, dampingFraction: 0.85), value: isPresented)
    }

    private var panel: some View {
        VStack(spacing: 0) {
            header
            searchBar
            list
        }
    }

    // MARK: Header

    private var header: some View {
        HStack {
            Text("最近的对话")
                .font(.title3.weight(.semibold))
                .foregroundStyle(AdaptiveColors.primaryText(themePref))
            Spacer()
            Button(action: dismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(AdaptiveColors.iconSecondary(themePref))
                    .frame(width: 32, height: 32)
            }
            .accessibilityLabel("关闭")
        }
        .padding(.horizontal, 16)
        .padding(.top, 26)
        .padding(.bottom, 12)
    }

    // MARK: Search

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 14))
                .foregroundStyle(AdaptiveColors.tertiaryText(themePref))
            TextField("搜索对话", text: $store.searchQuery)
                .font(ChatXTypography.body)
                .foregroundStyle(AdaptiveColors.primaryText(themePref))
                .submitLabel(.search)
                .accessibilityLabel("搜索聊天")
            if !store.searchQuery.isEmpty {
                Button(action: { store.searchQuery = "" }) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(AdaptiveColors.tertiaryText(themePref))
                }
                .accessibilityLabel("清除搜索")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            Capsule()
                .fill(AdaptiveColors.composerFill(themePref))
                .overlay(Capsule().stroke(AdaptiveColors.composerStroke(themePref), lineWidth: 1))
        )
        .padding(.horizontal, 16)
        .padding(.bottom, 12)
    }

    // MARK: List

    private var list: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                if store.orderedBuckets.isEmpty {
                    emptyState
                } else {
                    ForEach(store.orderedBuckets, id: \.self) { bucket in
                        Section(header: bucketHeader(bucket)) {
                            ForEach(store.groups[bucket] ?? []) { item in
                                HistoryRow(
                                    item: item,
                                    onTap: { onSelect(item) },
                                    onDelete: { store.delete(item) }
                                )
                                Divider().background(Color.white.opacity(0.04)).padding(.leading, 16)
                            }
                        }
                    }
                }
            }
            .padding(.bottom, 32)
        }
        .scrollIndicators(.hidden)
    }

    private func bucketHeader(_ bucket: HistoryBucket) -> some View {
        HStack {
            Text(bucket.displayLabel)
                .font(ChatXTypography.pill)
                .foregroundStyle(AdaptiveColors.tertiaryText(themePref))
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 6)
        .background(.ultraThinMaterial)
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "clock.arrow.circlepath")
                .font(.system(size: 36, weight: .light))
                .foregroundStyle(AdaptiveColors.tertiaryText(themePref))
            Text(store.searchQuery.isEmpty ? "还没有对话" : "没有匹配的结果")
                .font(ChatXTypography.body)
                .foregroundStyle(AdaptiveColors.secondaryText(themePref))
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 60)
    }

    private func dismiss() {
        isPresented = false
    }
}

private struct HistoryRow: View {
    let item: HistoryItem
    let onTap: () -> Void
    let onDelete: () -> Void

    @State private var showDeleteConfirm: Bool = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.themePref) private var themePref

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            Button(action: onTap) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(item.title)
                            .font(ChatXTypography.body)
                            .foregroundStyle(AdaptiveColors.primaryText(themePref))
                            .lineLimit(1)
                        Spacer()
                        Text(item.relativeTimestamp)
                            .font(.caption2)
                            .foregroundStyle(AdaptiveColors.tertiaryText(themePref))
                    }
                    Text(item.lastMessagePreview)
                        .font(.footnote)
                        .foregroundStyle(AdaptiveColors.secondaryText(themePref))
                        .lineLimit(1)
                }
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            // Visible affordance: tap the ellipsis to delete the conversation.
            // Also exposed via long-press on the row itself for reachability.
            Menu {
                Button(role: .destructive) {
                    showDeleteConfirm = true
                } label: {
                    Label("删除", systemImage: "trash")
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(AdaptiveColors.secondaryText(themePref))
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("更多操作")
        }
        .padding(.horizontal, 16)
        // Long-press also opens the same menu — handy on small screens or
        // when the ellipsis is hard to tap precisely.
        .contextMenu {
            Button(role: .destructive) {
                showDeleteConfirm = true
            } label: {
                Label("删除", systemImage: "trash")
            }
        }
        .alert("删除这个对话？", isPresented: $showDeleteConfirm) {
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive, action: onDelete)
        } message: {
            Text("\"\(item.title)\" 将被永久删除，无法恢复。")
        }
        .accessibilityElement(children: .combine)
    }
}

#Preview {
    @Previewable @State var presented = true
    HistorySidebar(
        store: HistoryStore.shared,
        isPresented: $presented,
        onSelect: { _ in }
    )
    .background(ChatXColors.themedBackdropView())
}
