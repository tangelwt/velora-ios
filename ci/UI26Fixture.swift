
// Appended to a disposable simulator build only. Public catalog reads, no login,
// billing, messages or microphone. All history is local synthetic test data.
#if DEBUG && targetEnvironment(simulator)
@main
struct UI26Fixture: App {
    private let store = PersistenceController.previewContainer()

    var body: some Scene {
        WindowGroup {
            GlobalCompanionPrototypeRootView()
                .modifier(DarkKeyboard())
        }
        .modelContainer(store)
    }
}

@MainActor
private final class TabFrames: NSObject {
    private var previous: CFTimeInterval = 0
    private(set) var gaps: [Int] = []
    @objc func tick(_ link: CADisplayLink) {
        let now = CACurrentMediaTime()
        if previous > 0 { gaps.append(Int((now - previous) * 1000)) }
        previous = now
    }

    static func select(_ tab: VeloraTab) -> Bool {
        func find(_ view: UIView) -> UITabBar? {
            if let bar = view as? UITabBar { return bar }
            for subview in view.subviews {
                if let found = find(subview) { return found }
            }
            return nil
        }
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            for window in scene.windows where window.isKeyWindow {
                if let bar = find(window), let index = VeloraTab.allCases.firstIndex(of: tab),
                   let item = bar.items?.first(where: { $0.tag == index }) {
                    bar.selectedItem = item
                    bar.delegate?.tabBar?(bar, didSelect: item)
                    return true
                }
            }
        }
        return false
    }
}

extension GlobalCompanionPrototypeRootView {
    fileprivate func checkUI() async {
        let mode = ProcessInfo.processInfo.arguments.last ?? ""
        let folder = URL.documentsDirectory
        func report(_ line: String) {
            try? line.write(to: folder.appendingPathComponent("ui26.txt"), atomically: true, encoding: .utf8)
        }
        if mode == "-Clean" {
            guard runtime.catalogSnapshot == nil else { report("FAIL nonempty install"); return }
            _ = await runtime.refreshPublicCatalog()
        }
        guard let catalog = runtime.catalogSnapshot else { report("FAIL no catalog"); return }
        guard let her = companions.first(where: { $0.id == "vivienne" }) else {
            report("FAIL missing Vivienne, roles=\(catalog.roles.count)"); return
        }
        if mode == "-Clean" {
            for (i, person) in (companions.filter { ["aria", "dorian", "sua", "vivienne"].contains($0.id) } + [.liveHost]).enumerated() {
                let message = FigmaChatMessage(id: i + 1, fromUser: true, kind: .text("How was your evening?"), time: "9:12 PM")
                runtime.saveChatMessages([message], for: person)
            }
            runtime.reloadCatalogArchivedChats(known: companions + [.liveHost])
            guard runtime.lastChatMessage(for: .liveHost) != nil,
                  !chatCompanions.contains(where: { $0.id == "ivy" }) else { report("FAIL Ivy"); return }
            let files = Array(catalog.avatarFiles.values)
            let count = await Task.detached {
                files.filter { url in
                    guard let bytes = try? Data(contentsOf: url),
                          SHA256.hash(data: bytes).map({ String(format: "%02x", $0) }).joined() == url.lastPathComponent
                    else { return false }
                    return PublicAvatarFiles.decode(bytes, maxPixels: 64) != nil
                }.count
            }.value
            let expected = Set(catalog.entries.filter { !$0.deleted }.compactMap(\.avatarHash)).count
            report("catalog roles=\(catalog.roles.count) active=\(catalog.activeIDs.count) expected=\(expected) files=\(files.count) decoded=\(count) ivy=excluded")
            return
        }
        selectedCompanion = her
        if ["-Chats", "-Switches", "-Back"].contains(mode) { handleTabChange(.chatlist) }
        if ["-Chat", "-Keyboard", "-Multiline", "-Back"].contains(mode) {
            goTo(.chatconvo)
            if mode == "-Back" {
                try? await Task.sleep(for: .seconds(1))
                goBack()
            }
        }
        if mode == "-Ivy" { handleTabChange(.live) }
        if mode == "-Switches" {
            try? await Task.sleep(for: .seconds(2))
            for tab in [VeloraTab.discover, .chatlist] {
                guard TabFrames.select(tab) else { report("FAIL no tab bar"); return }
                try? await Task.sleep(for: .seconds(2))
            }
            let baseline = PublicAvatarImageCache.shared.decodeCount
            let monitor = TabFrames()
            let link = CADisplayLink(target: monitor, selector: #selector(TabFrames.tick(_:)))
            link.add(to: .main, forMode: .common)
            defer { link.invalidate() }
            for index in 0..<12 {
                let tab: VeloraTab = index.isMultiple(of: 2) ? .discover : .chatlist
                guard TabFrames.select(tab) else { report("FAIL missing tab"); return }
                try? await Task.sleep(for: .milliseconds(450))
                guard screen == tab.screen else { report("FAIL wrong tab"); return }
            }
            let samples = monitor.gaps.sorted()
            guard !samples.isEmpty else { report("FAIL no frame times"); return }
            report("switches=12 newDecodes=\(PublicAvatarImageCache.shared.decodeCount - baseline) frames=\(samples.count) p95ms=\(samples[samples.count * 95 / 100]) maxms=\(samples.last!)")
            return
        }
        report("cached roles=\(catalog.roles.count) files=\(catalog.avatarFiles.count)")
    }
}
#endif
