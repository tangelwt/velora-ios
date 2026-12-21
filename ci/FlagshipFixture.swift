
// Only appended to a disposable simulator build. No account or production SDK.
#if DEBUG && targetEnvironment(simulator)
@main
struct FlagshipFixture: App {
    let store: ModelContainer
    private let screen = ProcessInfo.processInfo.arguments.last ?? ""

    init() {
        let preview = PersistenceController.previewContainer()
        let entry = SharedStory.signal("I’m right here", role: .sua)!
        preview.mainContext.insert(StoredMemoryItem(text: entry.storedText, namespace: "fixture", source: "user"))
        try! preview.mainContext.save()
        store = preview
    }

    private var role: FlagshipRole {
        if screen.contains("Odette") { return .odette }
        if screen.contains("Sua") { return .sua }
        return .vivienne
    }

    private var story: SharedStory {
        var story = SharedStory()
        story.start(at: .now)
        if !screen.contains("Opening") {
            story.chooseSignal(at: .now)
            story.choose(screen.contains("Private") ? .afterClosing : .duringService)
            if screen.contains("End") { story.finish(at: .now) }
        }
        return story
    }

    var body: some Scene {
        WindowGroup {
            if screen == "-Consent" {
                PublicLicenseSheet(onAgree: {})
            } else if screen == "-Surfaces" {
                VStack(spacing: 40) {
                    FlagshipStoryCarousel(
                        cards: CompanionProfile.officialDiscover.filter { $0.flagship != nil }.map { DiscoverCardEntry(profile: $0) },
                        active: false, onChat: { _ in }, isSaved: { _ in false }, onToggleSaved: { _ in }
                    )
                    SharedMemoryBanner(namespace: "fixture", open: {})
                }
                .preferredColorScheme(.dark)
            } else {
                SharedStoryView(role: role, story: story, savedSignal: story.signalChosenAt == nil ? nil : role.script.first,
                                saveSignal: { _, _ in }, choose: { _ in }, finish: { _ in })
            }
        }
        .modelContainer(store)
    }
}
#endif
