import XCTest
import SwiftData
@testable import ChatXStorage

/// Smoke tests for the SwiftData stack: in-memory ModelContainer round-trip
/// for `Conversation` + `ChatMessage` + the cascade-delete relationship and
/// the archived-conversation predicate.
final class PersistenceTests: XCTestCase {

    @MainActor
    private func makeContainer() throws -> ModelContainer {
        let schema = Schema(ChatXSchema.allModels)
        let cfg = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        return try ModelContainer(for: schema, configurations: [cfg])
    }

    @MainActor
    func testPendingDeletionErasesTextAndSurvivesAContextReload() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let item = StoredMemoryItem(text: "Private", namespace: "account.one.companion.a")
        let other = StoredMemoryItem(text: "Unrelated", namespace: "account.two.companion.a")
        context.insert(item)
        context.insert(other)
        item.stageSync(for: "a")
        try context.save()
        let edit = try XCTUnwrap(item.pendingRevision)
        item.stageSync(for: "a", deleting: true)
        try context.save()
        let reload = ModelContext(container)
        XCTAssertTrue(try reload.fetch(StoredMemoryItem.recentDescriptor(namespace: item.namespace)).isEmpty)
        XCTAssertEqual(try reload.fetch(StoredMemoryItem.recentDescriptor(namespace: other.namespace)).first?.text, "Unrelated")
        let pending = try reload.fetch(FetchDescriptor<StoredMemoryItem>(predicate: #Predicate { $0.pendingRevision != nil }))
        XCTAssertEqual(pending.count, 1)
        XCTAssertEqual(pending.first?.text, "")
        XCTAssertEqual(pending.first?.syncCompanionID, "a")
        XCTAssertNotEqual(pending.first?.pendingRevision, edit)
    }

    @MainActor
    func test_conversation_with_messages_round_trips() throws {
        let container = try makeContainer()
        let context = container.mainContext

        let conv = Conversation(
            id: UUID(),
            title: "请假申请邮件",
            modelTierLabel: "fast",
            createdAt: .now
        )
        let user = ChatMessage(role: "user", content: "帮我写一封请假信")
        let assistant1 = ChatMessage(role: "assistant", content: "好的，请告诉我请假的理由")
        let assistant2 = ChatMessage(role: "assistant", content: "尊敬的领导，您好…")
        user.conversation = conv
        assistant1.conversation = conv
        assistant2.conversation = conv
        conv.messages = [user, assistant1, assistant2]
        context.insert(conv)
        try context.save()

        let descriptor = FetchDescriptor<Conversation>()
        let fetched = try context.fetch(descriptor)
        XCTAssertEqual(fetched.count, 1)
        XCTAssertEqual(fetched[0].messages.count, 3)
        XCTAssertEqual(fetched[0].title, "请假申请邮件")
    }

    @MainActor
    func test_archived_predicate_filters_out_archived() throws {
        let container = try makeContainer()
        let context = container.mainContext

        let active = Conversation(id: UUID(), title: "活动中", archived: false)
        let archived = Conversation(id: UUID(), title: "已归档", archived: true)
        context.insert(active)
        context.insert(archived)
        try context.save()

        let descriptor = FetchDescriptor<Conversation>(
            predicate: #Predicate { $0.archived == false }
        )
        let nonArchived = try context.fetch(descriptor)
        XCTAssertEqual(nonArchived.count, 1)
        XCTAssertEqual(nonArchived[0].title, "活动中")
    }

    @MainActor
    func test_cascade_delete_removes_messages() throws {
        let container = try makeContainer()
        let context = container.mainContext

        let conv = Conversation(id: UUID(), title: "to-delete")
        let m1 = ChatMessage(role: "user", content: "a", conversation: conv)
        let m2 = ChatMessage(role: "assistant", content: "b", conversation: conv)
        conv.messages = [m1, m2]
        context.insert(conv)
        try context.save()

        XCTAssertEqual(try context.fetch(FetchDescriptor<ChatMessage>()).count, 2)

        context.delete(conv)
        try context.save()

        XCTAssertEqual(try context.fetch(FetchDescriptor<Conversation>()).count, 0)
        XCTAssertEqual(try context.fetch(FetchDescriptor<ChatMessage>()).count, 0,
                       "cascade rule should remove orphan messages")
    }

    @MainActor
    func test_image_generation_record_round_trips() throws {
        let container = try makeContainer()
        let context = container.mainContext

        let id = UUID()
        let record = ImageGenerationRecord(
            id: id,
            prompt: "黎明时分薄雾笼罩的高山湖泊",
            style: "写实",
            aspectRatio: "16:9",
            quality: "std",
            remoteURL: "mock://chatx/img/\(id.uuidString.lowercased())",
            createdAt: .now,
            watermarked: true
        )
        context.insert(record)
        try context.save()

        let fetched = try context.fetch(FetchDescriptor<ImageGenerationRecord>())
        XCTAssertEqual(fetched.count, 1)
        XCTAssertEqual(fetched[0].prompt, "黎明时分薄雾笼罩的高山湖泊")
        XCTAssertEqual(fetched[0].aspectRatio, "16:9")
        XCTAssertTrue(fetched[0].watermarked)
    }

    @MainActor
    func test_video_generation_record_round_trips_deferred_coin_debit_fields() throws {
        let container = try makeContainer()
        let context = container.mainContext

        let id = UUID()
        let debitedAt = Date(timeIntervalSince1970: 10)
        let record = VideoGenerationRecord(
            id: id,
            jobId: "",
            prompt: "quiet cinematic companion video",
            mode: "t2v",
            duration: 5,
            quality: "std",
            status: "pending",
            pendingCoinCost: 300,
            coinsDebitedAt: debitedAt
        )
        context.insert(record)
        try context.save()

        let fetched = try context.fetch(FetchDescriptor<VideoGenerationRecord>())

        XCTAssertEqual(fetched.count, 1)
        XCTAssertEqual(fetched[0].pendingCoinCost, 300)
        XCTAssertEqual(fetched[0].coinsDebitedAt, debitedAt)
    }

    @MainActor
    func test_memory_items_filter_by_companion_namespace() throws {
        let container = try makeContainer()
        let context = container.mainContext

        context.insert(StoredMemoryItem(text: "likes jazz", namespace: "velora.companion.dorian"))
        context.insert(StoredMemoryItem(text: "likes candlelight", namespace: "velora.companion.seraphine"))
        try context.save()

        let descriptor = StoredMemoryItem.recentDescriptor(namespace: "velora.companion.seraphine")
        let fetched = try context.fetch(descriptor)

        XCTAssertEqual(fetched.map(\.text), ["likes candlelight"])
    }

    @MainActor
    func test_recent_descriptor_sorts_by_updated_at_descending_within_namespace() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let namespace = "velora.companion.celeste"

        context.insert(StoredMemoryItem(
            text: "older",
            namespace: namespace,
            createdAt: Date(timeIntervalSince1970: 1),
            updatedAt: Date(timeIntervalSince1970: 1)
        ))
        context.insert(StoredMemoryItem(
            text: "newer",
            namespace: namespace,
            createdAt: Date(timeIntervalSince1970: 2),
            updatedAt: Date(timeIntervalSince1970: 2)
        ))
        context.insert(StoredMemoryItem(
            text: "other companion",
            namespace: "velora.companion.nyx",
            createdAt: Date(timeIntervalSince1970: 3),
            updatedAt: Date(timeIntervalSince1970: 3)
        ))
        try context.save()

        let fetched = try context.fetch(StoredMemoryItem.recentDescriptor(namespace: namespace, limit: 1))

        XCTAssertEqual(fetched.map(\.text), ["newer"])
    }
}
