import SwiftUI
import SwiftData
import ChatXCore
import ChatXNetworking
import ChatXStorage

struct MemoryListView: View {

    @Query(sort: \StoredMemoryItem.updatedAt, order: .reverse)
    private var stored: [StoredMemoryItem]
    private let namespace: String
    private let companionId: String

    @Environment(\.modelContext) private var context
    @Environment(\.themePref) private var themePref

    @State private var editingItemId: UUID?
    @State private var showAddSheet: Bool = false

    init(companionId: String, namespace: String = StoredMemoryItem.defaultNamespace) {
        self.companionId = companionId
        self.namespace = namespace
        _stored = Query(
            filter: #Predicate<StoredMemoryItem> { $0.namespace == namespace && !$0.pendingDeletion },
            sort: \.updatedAt,
            order: .reverse
        )
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                header
                if stored.isEmpty {
                    emptyState
                } else {
                    memoryCards
                }
                Button {
                    showAddSheet = true
                } label: {
                    HStack {
                        Image(systemName: "plus")
                        Text("Add a memory")
                    }
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(ChatXColors.coolAccent)
                    .frame(maxWidth: .infinity)
                    .frame(height: 48)
                    .background(
                        RoundedRectangle(cornerRadius: 12)
                            .stroke(ChatXColors.coolAccent.opacity(0.4),
                                    style: StrokeStyle(lineWidth: 1, dash: [4]))
                    )
                }
                .padding(.horizontal, 16)

                Spacer(minLength: 32)
            }
            .padding(.top, 8)
        }
        .scrollIndicators(.hidden)
        .themedBackground()
        .navigationTitle("Memory Log")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showAddSheet) {
            AddMemorySheet { newText in addMemory(text: newText) }
                .presentationDetents([.medium])
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Your companion remembers things about you, so conversations stay continuous.")
                .font(.subheadline)
                .foregroundStyle(AdaptiveColors.secondaryText(themePref))
            Text("You can edit or delete any memory at any time.")
                .font(.caption2)
                .foregroundStyle(AdaptiveColors.tertiaryText(themePref))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
    }

    private var memoryCards: some View {
        VStack(alignment: .leading, spacing: 16) {
            ForEach(groupedMemories, id: \.title) { group in
                VStack(alignment: .leading, spacing: 8) {
                    if groupedMemories.count > 1 {
                        Text(group.title)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(AdaptiveColors.secondaryText(themePref))
                    }
                    ForEach(group.items, id: \.id) { item in
                        MemoryCard(
                            item: item.toValue(),
                            displayText: MemoryLayer.parse(item.text)?.text ?? item.text,
                            isEditing: editingItemId == item.id,
                            onTap: { editingItemId = item.id },
                            onSave: { newText in update(item, to: newText); editingItemId = nil },
                            onCancel: { editingItemId = nil },
                            onDelete: { delete(item) }
                        )
                    }
                }
            }
        }
        .padding(.horizontal, 16)
    }

    private var groupedMemories: [(title: String, items: [StoredMemoryItem])] {
        let zh = Locale.current.language.languageCode?.identifier == "zh"
        let order: [(MemoryLayer.Kind, String)] = [
            (.fact, zh ? "固定事实" : "Facts"),
            (.preference, zh ? "偏好" : "Preferences"),
            (.sharedEvent, zh ? "共同事件" : "Shared events"),
            (.story, zh ? "剧情" : "Story")
        ]
        return order.compactMap { kind, title in
            let items = stored.filter { (MemoryLayer.parse($0.text)?.kind ?? .fact) == kind }
            return items.isEmpty ? nil : (title, items)
        }
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "brain")
                .font(.system(size: 40, weight: .light))
                .foregroundStyle(AdaptiveColors.tertiaryText(themePref))
            Text("No memories yet")
                .font(.body)
                .foregroundStyle(AdaptiveColors.secondaryText(themePref))
            Text("Chat with your companion and Velora will automatically remember what matters.")
                .font(.footnote)
                .foregroundStyle(AdaptiveColors.tertiaryText(themePref))
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 60)
    }

    // MARK: Persistence + Sync

    private func addMemory(text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        MemoryLayer.clearForgotten(text: trimmed, namespace: namespace)
        let item = StoredMemoryItem(text: trimmed, namespace: namespace, source: "user")
        context.insert(item)
        try? context.save()
        syncSingleMemory(item)
    }

    private func update(_ item: StoredMemoryItem, to newText: String) {
        let trimmed = newText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let parsed = MemoryLayer.parse(item.text)
        if parsed?.kind == .story {
            item.text = trimmed
        } else {
            item.text = MemoryLayer.encode(kind: parsed?.kind ?? .fact, subject: parsed?.subject ?? "", text: trimmed)
        }
        item.updatedAt = .now
        item.source = "user"
        try? context.save()
        syncSingleMemory(item)
    }

    private func delete(_ item: StoredMemoryItem) {
        let memoryId = item.id.uuidString
        MemoryLayer.rememberForgotten(text: item.text, namespace: namespace)
        context.delete(item)
        try? context.save()
        let cid = companionId
        let account = BackendAuth.sessionUserID
        Task {
            await PushNotificationManager.shared.deleteMemory(companionId: cid, memoryId: memoryId, expectedAccount: account)
        }
    }

    private func syncSingleMemory(_ item: StoredMemoryItem) {
        let payload: [[String: String]] = [[
            "id": item.id.uuidString,
            "text": item.text,
            "source": item.source,
            "created_at": ISO8601DateFormatter().string(from: item.createdAt),
            "updated_at": ISO8601DateFormatter().string(from: item.updatedAt)
        ]]
        let cid = companionId
        let account = BackendAuth.sessionUserID
        Task {
            await PushNotificationManager.shared.syncMemories(companionId: cid, memories: payload, expectedAccount: account)
        }
    }
}

// MARK: - Memory card

private struct MemoryCard: View {
    let item: MemoryItem
    let displayText: String
    let isEditing: Bool
    let onTap: () -> Void
    let onSave: (String) -> Void
    let onCancel: () -> Void
    let onDelete: () -> Void

    @State private var draft: String = ""
    @Environment(\.themePref) private var themePref

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if isEditing { editingMode } else { viewMode }
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 14)
                .fill(AdaptiveColors.subtleCardFill(themePref))
                .overlay(
                    RoundedRectangle(cornerRadius: 14)
                        .stroke(isEditing ? ChatXColors.coolAccent.opacity(0.6)
                                          : AdaptiveColors.subtleCardStroke(themePref),
                                lineWidth: 1)
                )
        )
        .onChange(of: isEditing) { _, newValue in if newValue { draft = displayText } }
    }

    private var viewMode: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(displayText)
                .font(.body)
                .foregroundStyle(AdaptiveColors.primaryText(themePref))
                .frame(maxWidth: .infinity, alignment: .leading)
                .onTapGesture(perform: onTap)
                .accessibilityHint("Tap to edit")
            HStack {
                SourcePill(source: item.source)
                Spacer()
                Text(relativeTime(item.updatedAt))
                    .font(.caption2)
                    .foregroundStyle(AdaptiveColors.tertiaryText(themePref))
                Button(action: onDelete) {
                    Image(systemName: "trash")
                        .font(.system(size: 12))
                        .foregroundStyle(.red.opacity(0.6))
                }
                .accessibilityLabel("Delete this memory")
            }
        }
    }

    private var editingMode: some View {
        VStack(spacing: 12) {
            TextEditor(text: $draft)
                .font(.body)
                .foregroundStyle(AdaptiveColors.primaryText(themePref))
                .scrollContentBackground(.hidden)
                .frame(minHeight: 60)
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 8)
                    .fill(AdaptiveColors.cardFill(themePref)))
            HStack {
                Button("Cancel", action: onCancel)
                    .foregroundStyle(AdaptiveColors.secondaryText(themePref))
                Spacer()
                Button("Save") { onSave(draft) }
                    .foregroundStyle(ChatXColors.coolAccent)
                    .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }

    private func relativeTime(_ d: Date) -> String {
        let f = RelativeDateTimeFormatter()
        f.locale = Locale(identifier: "en_US")
        f.unitsStyle = .abbreviated
        return f.localizedString(for: d, relativeTo: .now)
    }
}

private struct SourcePill: View {
    let source: MemoryItem.Source
    @Environment(\.themePref) private var themePref
    var body: some View {
        Text(source == .auto ? "Auto-remembered" : "Added by you")
            .font(.caption2)
            .foregroundStyle(AdaptiveColors.tertiaryText(themePref))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(AdaptiveColors.chipFill(themePref)))
    }
}

private struct AddMemorySheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.themePref) private var themePref
    @State private var text: String = ""
    let onAdd: (String) -> Void

    var body: some View {
        VStack(spacing: 16) {
            HStack {
                Button("Cancel") { dismiss() }
                    .foregroundStyle(AdaptiveColors.secondaryText(themePref))
                Spacer()
                Text("Add Memory")
                    .font(.headline)
                    .foregroundStyle(AdaptiveColors.primaryText(themePref))
                Spacer()
                Button("Add") {
                    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return }
                    onAdd(trimmed); dismiss()
                }
                .foregroundStyle(ChatXColors.coolAccent)
                .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(.horizontal, 16)
            .padding(.top, 16)

            ZStack(alignment: .topLeading) {
                if text.isEmpty {
                    Text("Write something you want them to remember…")
                        .font(.body)
                        .foregroundStyle(AdaptiveColors.tertiaryText(themePref))
                        .padding(.horizontal, 20)
                        .padding(.top, 20)
                        .allowsHitTesting(false)
                }
                TextEditor(text: $text)
                    .font(.body)
                    .foregroundStyle(AdaptiveColors.primaryText(themePref))
                    .scrollContentBackground(.hidden)
                    .padding(12)
                    .frame(minHeight: 120)
            }
            .background(RoundedRectangle(cornerRadius: 12)
                .fill(AdaptiveColors.cardFill(themePref)))
            .padding(.horizontal, 16)

            Spacer()
        }
        .themedBackground()
    }
}

#Preview {
    NavigationStack { MemoryListView(companionId: "preview") }
        .preferredColorScheme(.dark)
        .modelContainer(PersistenceController.previewContainer())
}
