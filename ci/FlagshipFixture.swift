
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
            fixture
                .onAppear {
                    let ready = URL.documentsDirectory.appendingPathComponent("ready" + screen)
                    try? Data("ok".utf8).write(to: ready)
                }
        }
        .modelContainer(store)
    }

    @ViewBuilder private var fixture: some View {
        if screen == "-VivienneRefresh" {
            SpaceRefreshFixture()
                .environment(\.locale, Locale(identifier: "zh-Hans"))
        } else if screen == "-Consent" {
            PublicLicenseSheet(onAgree: {})
        } else if screen == "-Surfaces" {
            VStack(spacing: 40) {
                FlagshipStoryCarousel(
                    runtime: VeloraRuntimeState(),
                    cards: CompanionProfile.officialDiscover.filter { $0.flagship != nil }.map { DiscoverCardEntry(profile: $0) },
                    active: false, onChat: { _ in }, isSaved: { _ in false }, onToggleSaved: { _ in }
                )
                SharedMemoryBanner(namespace: "fixture", open: {})
            }
            .preferredColorScheme(.dark)
        } else if let act = try? StorySpaceAct.load(for: role),
                  let initial = act.resume(story, position: nil) {
            SharedStoryView(role: role, act: act, initial: initial,
                            artwork: StoryArtwork(seed: "velora_" + role.rawValue),
                            stayedInitially: screen.contains("Private"),
                            commit: { _, _, _ in }, advanceScene: { _, _ in }, reply: { _, _, _, _ in nil },
                            speak: { _, _ in true },
                            callPresented: .constant(false), close: {})
        }
    }
}

private extension FlagshipStoryCarousel {
    func openHeroForTest(_ card: DiscoverCardEntry) { enter(card) }
}

/// Keep the real presenter mounted while its source view is replaced.
private struct SpaceRefreshFixture: View {
    @State private var runtime = VeloraRuntimeState()
    @State private var replaced = false
    @State private var started = false

    private var lineup: [DiscoverCardEntry] {
        [FlagshipRole.vivienne, .sua, .odette].compactMap { role in
            guard let profile = CompanionProfile.officialDiscover.first(where: { $0.flagship == role }) else { return nil }
            return DiscoverCardEntry(profile: profile)
        }
    }

    var body: some View {
        let cards = lineup
        let carousel = FlagshipStoryCarousel(
            runtime: runtime, cards: cards, active: true,
            onChat: { _ in preconditionFailure("Unexpected fallback to chat") },
            isSaved: { _ in false }, onToggleSaved: { _ in }
        )
        ZStack {
            if replaced {
                Text("Refreshed catalog")
            } else {
                carousel
            }
        }
        .modifier(StorySpacePresenter(runtime: runtime))
        .onAppear {
            guard !started else { return }
            started = true
            Task { @MainActor in
                guard let card = cards.first, card.profile.flagship == .vivienne else { return }
                let profile = card.profile
                try? await Task.sleep(for: .milliseconds(300))
                carousel.openHeroForTest(card)
                for _ in 0..<60 {
                    if runtime.outOfEnergyAlertInSpace { break }
                    try? await Task.sleep(for: .milliseconds(100))
                }
                guard let id = runtime.presentedSpace?.id, runtime.outOfEnergyAlertInSpace else { return }
                replaced = true
                runtime.reconcileSpaceOwner()
                // Simulate same-namespace hydration and a second tap. Wait
                // longer than a full carousel rotation, not just one frame.
                NotificationCenter.default.post(name: .didEnterGuestLocal, object: nil)
                runtime.openSpace(profile, account: AccountLocalCache.localNamespaceID, entry: .chat)
                try? await Task.sleep(for: .seconds(6))
                guard runtime.presentedSpace?.id == id, runtime.outOfEnergyAlertInSpace else { return }
                runtime.closeSpace(id: id)
                try? await Task.sleep(for: .milliseconds(500))
                guard runtime.presentedSpace == nil, !runtime.outOfEnergyAlertInSpace else { return }
                runtime.openSpace(profile, account: AccountLocalCache.localNamespaceID, entry: .chat)
                runtime.closeSpace(id: id)
                try? await Task.sleep(for: .seconds(1))
                guard let second = runtime.presentedSpace, second.id != id,
                      second.companion.flagship == .vivienne, runtime.outOfEnergyAlertInSpace else { return }
                try? Data("ok".utf8).write(to: URL.documentsDirectory.appendingPathComponent("space-refresh-ok"))
            }
        }
    }
}
#endif
