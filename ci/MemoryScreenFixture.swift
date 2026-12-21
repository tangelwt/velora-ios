// Simulator-only entry point, appended to the private views in a disposable
// copy by memory-screens.sh. No session, SDK startup or production requests.
#if DEBUG && targetEnvironment(simulator)
@main
struct MemoryScreenFixture: App {
    let store: ModelContainer
    let companion = CompanionProfile.officialDiscover.first { $0.id == "vivienne" }!
    let choice = CompanionMemory(kind: .signal, subject: "A paper star", value: "Save me a seat")!
    @State private var showEditor = false

    init() {
        let preview = PersistenceController.previewContainer()
        let examples = [
            CompanionMemory(kind: .fact, value: "I take my coffee without sugar.")!,
            CompanionMemory(kind: .date, subject: "Our first concert", value: "2026-12-12")!,
            CompanionMemory(kind: .choice, subject: "Our playlist", value: "Acoustic jazz")!,
            CompanionMemory(kind: .signal, subject: "A paper star", value: "Save me a seat")!
        ]
        for (index, entry) in examples.enumerated() {
            let item = StoredMemoryItem(text: entry.storedText, namespace: "fixture",
                                        createdAt: Date.now.addingTimeInterval(-3600 * Double(5 - index)), source: "user")
            preview.mainContext.insert(item)
        }
        try! preview.mainContext.save()
        store = preview
    }

    var body: some Scene {
        WindowGroup {
            MemoryCenterScreen(companion: companion, namespace: "fixture", onBack: {})
                .preferredColorScheme(.dark)
                .onAppear { showEditor = CommandLine.arguments.contains("-ShowEditor") }
                .sheet(isPresented: $showEditor) {
                    MemoryEditor(draft: MemoryDraft(content: choice)) { _ in }
                }
        }
        .modelContainer(store)
    }
}
#endif
