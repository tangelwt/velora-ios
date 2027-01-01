// Isolated simulator entry point. No account, payments, analytics, or chat service.
import SwiftUI
import ChatXCore

@main
struct SpaceProbe: App {
    let episode: SpaceEpisode?
    let act: StorySpaceAct
    let role: FlagshipRole
    let initial: StorySpaceAct.Node
    let mode: String

    init() {
        let env = ProcessInfo.processInfo.environment
        let key = env["PROBE_EPISODE"] ?? "vivienne"
        let config = env["PROBE_MODE"] ?? "normal"
        mode = config
        let story: StorySpaceAct
        if let cast = FlagshipRole(rawValue: key) {
            role = cast
            episode = nil
            story = try! StorySpaceAct.load(for: cast)
        } else {
            let url = Bundle.main.url(forResource: "probe-" + key, withExtension: "json")!
            let detail = SpaceEpisode.decodePlayable(try! Data(contentsOf: url))!
            episode = detail
            role = detail.flagshipRole!
            // Distinct local image files stand in for downloaded files. Keep
            // the published node IDs, transitions, options and display flags.
            let colors: [UIColor] = [.systemIndigo, .systemGreen, .systemOrange, .systemPink, .systemBlue, .systemTeal]
            var files: [String:String] = [:]
            for (i, node) in detail.nodes.enumerated() {
                guard let id = node.backgroundAssetId else { continue }
                let copy = URL.documentsDirectory.appendingPathComponent(key + "-" + config + "-" + node.id + ".jpg")
                let data = UIGraphicsImageRenderer(size: CGSize(width: 240, height: 390)).jpegData(withCompressionQuality: 0.85) { ctx in
                    colors[i % colors.count].setFill()
                    ctx.fill(CGRect(x: 0, y: 0, width: 240, height: 390))
                    (node.id as NSString).draw(at: CGPoint(x: 44, y: 100), withAttributes: [.font: UIFont.boldSystemFont(ofSize: 22), .foregroundColor: UIColor.white])
                }
                if config == "late" && i > 0 {
                    Task.detached {
                        try? await Task.sleep(for: .seconds(7))
                        try? data.write(to: copy, options: .atomic)
                    }
                } else { try! data.write(to: copy, options: .atomic) }
                files[id] = copy.path
            }
            story = detail.makeAct(assetReference: { $0.flatMap { files[$0] } })
        }
        act = story
        initial = story.node(env["PROBE_START"] ?? story.start)!
    }

    static func audio(_ mode: String) async -> Bool {
        if mode == "silent" { return false }
        try? await Task.sleep(for: .milliseconds(450))
        return true
    }

    var body: some Scene {
        WindowGroup {
            SharedStoryView(role: role, act: act, initial: initial, artwork: StoryArtwork(),
                stayedInitially: false, commit: { _, _, _ in }, advanceScene: { _, _ in },
                reply: { _, _, _, _ in "Reply from the test fixture" },
                speak: { _, _ in await SpaceProbe.audio(mode) },
                showsOptions: episode?.layout.showsOptions ?? true,
                showsComposer: episode?.layout.composer ?? true,
                sfxEnabled: false, usesBundledStayEnding: episode == nil,
                optionTags: tags, respectActMusic: true, remoteEpisode: episode != nil,
                playFixed: { _, _ in await SpaceProbe.audio(mode) },
                seriesLink: SpaceSeriesLink(account: "fixture", current: episode?.episodeId, select: { _ in }),
                callPresented: .constant(false), close: {})
            .background(.black)
            .environment(\.locale, Locale(identifier: "en_US"))
        }
    }

    private var tags: [String:String] {
        var result: [String:String] = [:]
        for node in episode?.nodes ?? [] {
            for option in node.options { result[node.id + "/" + option.id] = option.tagText }
        }
        return result
    }
}
