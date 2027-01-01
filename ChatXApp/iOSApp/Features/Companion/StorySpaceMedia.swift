import AVFoundation
import ChatXCore
import Combine
import CoreMotion
import SwiftUI
import UIKit

struct StoryArtwork: Equatable {
    var avatar: URL?
    var seed: String?
    var photos: [String: String] = [:]

    func imageURL(_ reference: String?) -> URL? {
        guard let reference else { return nil }
        if reference == "avatar" { return avatar }
        if reference.hasPrefix("emotion:") {
            return StorySpaceAct.secureURL(photos[String(reference.dropFirst(8))])
        }
        return Self.url(reference)
    }

    static func url(_ reference: String?) -> URL? {
        guard let reference else { return nil }
        if reference.hasPrefix("bundle:") {
            let name = String(reference.dropFirst(7))
            guard !name.isEmpty, !name.contains("/"), !name.contains("..") else { return nil }
            return Bundle.main.url(forResource: name, withExtension: nil)
        }
        // Downloaded remote-episode assets live in the caches directory.
        if reference.hasPrefix("file://") { return URL(string: reference) }
        if reference.hasPrefix("/") { return URL(fileURLWithPath: reference) }
        return StorySpaceAct.secureURL(reference)
    }
}

@MainActor
final class StorySpaceMedia: ObservableObject {
    @Published private(set) var video: AVQueuePlayer?
    private var videoLoop: AVPlayerLooper?
    private var music: AVQueuePlayer?
    private var musicLoop: AVPlayerLooper?
    private var voice: AVPlayer?
    private var musicLoad: Task<Void, Never>?
    private var videoLoad: Task<Void, Never>?
    private var speaking: AnyCancellable?
    private var mix: StorySpaceAct.Mix?
    private var tapPlayer: AVAudioPlayer?
    private var choicePlayer: AVAudioPlayer?
    private var knockPlayer: AVAudioPlayer?
    private var enterPlayer: AVAudioPlayer?
    private var voiceDuck = false
    private var startGeneration = 0
    private var nodeGeneration = 0
    private var setupTask: Task<Void, Never>?

    func start(_ mix: StorySpaceAct.Mix?, soundtrack: String,
               sfxEnabled: Bool = true, sfxReferences: [String: String] = [:]) {
        stop()
        self.mix = mix
        startGeneration += 1
        let generation = startGeneration
        // Audio-session activation and player preparation can block; doing
        // them synchronously on entry froze/crashed the space sometimes
        // (owner 2026-12-25). Build off-main, adopt only if still current.
        setupTask = Task.detached(priority: .userInitiated) { [weak self] in
            // Playback category so BGM/voice ignore the silent switch and
            // coexist; ducking is handled by volume, not interruption.
            try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try? AVAudioSession.sharedInstance().setActive(true)
            // Package sound effects replace the bundled ones moment by
            // moment; a moment the package does not ship (or whose
            // download failed) keeps its bundled sound.
            let tap = Self.player(reference: sfxReferences["tap"]) ?? Self.player("space-tap")
            let choice = Self.player(reference: sfxReferences["choice"]) ?? Self.player("space-choice")
            let knock = Self.player(reference: sfxReferences["knock"]) ?? Self.player("space-knock")
            let enter = Self.player(reference: sfxReferences["enter"]) ?? Self.player("space-enter")
            await MainActor.run { [weak self] in
                guard let self, self.startGeneration == generation else { return }
                self.tapPlayer = tap
                self.choicePlayer = choice
                self.knockPlayer = knock
                self.enterPlayer = enter
                // The enter sound obeys the same sfx switch as tap and
                // choice; a package with sfx off enters silently.
                if sfxEnabled { self.replay(enter) }
            }
        }
        guard let url = StoryArtwork.url(soundtrack) else { return }
        musicLoad = Task { [weak self] in
            guard let item = await Self.loopItem(url), !Task.isCancelled, let self,
                  self.startGeneration == generation else { return }
            // Never swap the looper under a playing player: a stale load
            // landing after stop/start replaced musicLoop while the old
            // player was live, a crash/wedge path on re-entry.
            self.music?.pause()
            self.musicLoop?.disableLooping()
            let player = AVQueuePlayer()
            player.volume = self.bgmVolume(speaking: self.voiceDuck || self.voice?.timeControlStatus == .playing)
            self.musicLoop = AVPlayerLooper(player: player, templateItem: item)
            self.music = player
            player.play()
        }
    }

    // AVPlayerLooper needs a finite, playable duration. Never wait for remote
    // metadata in the button handler or start a loop for an empty file.
    private static func loopItem(_ url: URL) async -> AVPlayerItem? {
        let asset = AVURLAsset(url: url)
        guard let (playable, duration) = try? await asset.load(.isPlayable, .duration),
              playable, duration.isNumeric, duration.seconds > 0, !Task.isCancelled else { return nil }
        return AVPlayerItem(asset: asset)
    }

    func enter(_ node: StorySpaceAct.Node, playVoice: Bool) {
        stopNode()
        let generation = nodeGeneration
        if let url = StoryArtwork.url(node.video) {
            videoLoad = Task { [weak self] in
                guard let item = await Self.loopItem(url), !Task.isCancelled, let self,
                      self.nodeGeneration == generation else { return }
                self.video?.pause()
                self.videoLoop?.disableLooping()
                let player = AVQueuePlayer()
                player.isMuted = true
                self.videoLoop = AVPlayerLooper(player: player, templateItem: item)
                self.video = player
                player.play()
            }
        }
        guard playVoice, let url = StoryArtwork.url(node.voice) else { return }
        let player = AVPlayer(url: url)
        voice = player
        // Playback status covers end, stall, failure and interruption, even for streams.
        speaking = player.publisher(for: \.timeControlStatus).sink { [weak self, weak player] _ in
            Task { @MainActor [weak self, weak player] in
                guard let self, let player, self.voice === player else { return }
                self.music?.volume = self.bgmVolume(speaking: self.voiceDuck || player.timeControlStatus == .playing)
            }
        }
        player.play()
    }

    private func stopNode() {
        nodeGeneration += 1
        videoLoad?.cancel()
        videoLoad = nil
        speaking?.cancel()
        speaking = nil
        voice?.pause()
        voice = nil
        music?.volume = bgmVolume(speaking: voiceDuck)
        video?.pause()
        videoLoop?.disableLooping()
        videoLoop = nil
        video = nil
    }

    func stop() {
        startGeneration += 1
        setupTask?.cancel()
        setupTask = nil
        musicLoad?.cancel()
        musicLoad = nil
        stopNode()
        music?.pause()
        musicLoop?.disableLooping()
        musicLoop = nil
        music = nil
        tapPlayer = nil
        choicePlayer = nil
        knockPlayer = nil
        enterPlayer = nil
        voiceDuck = false
    }

    func playTap() { replay(tapPlayer) }
    func playChoice() { replay(choicePlayer) }
    func playKnock() { replay(knockPlayer) }

    /// Live TTS is not an AVPlayer, so the space ducks the bed for the spoken reply itself.
    func duckForVoice(_ speaking: Bool) {
        voiceDuck = speaking
        let fileSpeaking = voice?.timeControlStatus == .playing
        music?.volume = bgmVolume(speaking: speaking || fileSpeaking)
    }

    /// Config volume 0.16 was inaudible on device; floor the bed at 0.38,
    /// ducked to ~0.08 under her voice.
    private func bgmVolume(speaking: Bool) -> Float {
        let base = max(mix?.gain(speaking: false) ?? 0.16, 0.38)
        return speaking ? base * 0.22 : base
    }

    private func replay(_ player: AVAudioPlayer?) {
        guard let player else { return }
        player.currentTime = 0
        player.play()
    }

    private nonisolated static func player(_ name: String) -> AVAudioPlayer? {
        guard let url = Bundle.main.url(forResource: name, withExtension: "m4a") else { return nil }
        return player(contentsOf: url)
    }

    /// Downloaded package sound effect (local file path or file URL).
    private nonisolated static func player(reference: String?) -> AVAudioPlayer? {
        guard let reference, let url = StoryArtwork.url(reference), url.isFileURL else { return nil }
        return player(contentsOf: url)
    }

    private nonisolated static func player(contentsOf url: URL) -> AVAudioPlayer? {
        let player = try? AVAudioPlayer(contentsOf: url)
        player?.prepareToPlay()
        player?.volume = 0.9
        return player
    }
}

/// The main card acknowledges a scene only after its image has faded in.
struct StoryCardPortrait: View {
    let reference: String?
    let fallbackAsset: String?
    let art: StoryArtwork
    let ticket: UUID
    var onDisplay: (UUID, String?) -> Void = { _, _ in }
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.locale) private var locale
    @State private var image: UIImage?
    @State private var displayed: Request?
    @State private var fallback: Request?
    @State private var slow: Request?

    private struct Request: Equatable {
        let ticket: UUID
        let reference: String?
    }

    private var request: Request { Request(ticket: ticket, reference: reference) }

    var body: some View {
        let key = request
        GeometryReader { proxy in
            ZStack {
                // Let the entry portrait show until the first real frame arrives.
                Color.clear
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                        .frame(width: proxy.size.width, height: proxy.size.height)
                        .clipped()
                        .id(displayed?.reference)
                        .transition(.opacity)
                }
                if displayed != key {
                    if slow == key {
                        Button {
                            fallback = key
                            showPlaceholder(key)
                        } label: {
                            Text(verbatim: locale.language.languageCode?.identifier == "zh"
                                 ? "图片加载较慢，点此跳过图片" : "Picture still loading · Skip image")
                                .font(.footnote).padding(12).background(.black.opacity(0.7), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .task(id: key) {
            guard displayed != key else { return }
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            if displayed != key { slow = key }
        }
        .task(id: key) {
            guard displayed != key else { return }
            guard let url = art.imageURL(reference) else {
                showPlaceholder(key)
                return
            }
            if url.isFileURL {
                let deadline = ContinuousClock.now + .seconds(5)
                while !FileManager.default.fileExists(atPath: url.path) {
                    guard !Task.isCancelled, fallback != key else { return }
                    let delayed = ContinuousClock.now >= deadline
                    do { try await Task.sleep(for: .milliseconds(delayed ? 500 : 80)) }
                    catch { return }
                }
            }
            let picture = await Self.load(url)
            guard !Task.isCancelled, fallback != key else { return }
            if let picture, picture.size.width > 0, picture.size.height > 0 {
                show(picture, key, photo: key.reference)
            } else {
                showPlaceholder(key)
            }
        }
    }

    private func showPlaceholder(_ key: Request) {
        let named = fallbackAsset.flatMap { UIImage(named: $0) }
        let avatar = art.avatar.flatMap { PublicAvatarImageCache.shared.cached($0) }
        show(named ?? avatar, key)
    }

    private func show(_ picture: UIImage?, _ key: Request, photo: String? = nil) {
        guard !Task.isCancelled else { return }
        let animation: Animation? = reduced ? nil : .easeInOut(duration: StoryFrameGate.fadeSeconds)
        withAnimation(animation, completionCriteria: .removed) {
            image = picture
            displayed = key
        } completion: {
            if displayed == key { onDisplay(key.ticket, photo) }
        }
    }

    static func load(_ url: URL) async -> UIImage? {
        let cache = PublicAvatarImageCache.shared
        if let cached = cache.cachedPortrait(url) { return cached }
        if let portrait = await cache.portrait(for: url) { return portrait }
        return await cache.image(for: url)
    }
}

/// References only. Playback owns the actual files. A preview, prefetch or
/// skipped picture must never reveal an unseen scene in a conversation.
@MainActor
struct SpacePhotoAlbum {
    let account: String
    let role: FlagshipRole

    private struct Rotation: Codable {
        var seen: [String] = []
        var remaining: [String] = []
        var current: String?
        var day: String?
    }

    private var key: String { "velora.account.\(account).spacePhotos.\(role.rawValue)" }
    private var rotation: Rotation {
        guard let data = UserDefaults.standard.data(forKey: key),
              let value = try? JSONDecoder().decode(Rotation.self, from: data) else { return Rotation() }
        return value
    }

    private func save(_ value: Rotation) {
        guard AccountLocalCache.isStillCurrent(account),
              let data = try? JSONEncoder().encode(value) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }

    // Use calendar days across daylight-saving changes, not a 24-hour timer.
    private var today: String {
        let calendar = Calendar.current
        let now = Date.now
        let date = calendar.component(.hour, from: now) < 4
            ? calendar.date(byAdding: .day, value: -1, to: now) ?? now : now
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return "\(parts.year ?? 0)-\(parts.month ?? 0)-\(parts.day ?? 0)"
    }

    private var cacheRoot: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("velora-space-episodes/assets", isDirectory: true)
    }

    // An iOS container's absolute path can change after an app update.
    private func identifier(_ reference: String) -> String? {
        guard let url = StoryArtwork.url(reference) else { return nil }
        if reference.hasPrefix("bundle:") || url.scheme == "https" { return reference }
        let prefix = cacheRoot.standardizedFileURL.path + "/"
        guard url.isFileURL, url.standardizedFileURL.path.hasPrefix(prefix) else { return nil }
        return "cache:" + String(url.standardizedFileURL.path.dropFirst(prefix.count))
    }

    private func source(_ id: String) -> URL? {
        if id.hasPrefix("cache:") {
            let url = cacheRoot.appendingPathComponent(String(id.dropFirst(6))).standardizedFileURL
            guard url.path.hasPrefix(cacheRoot.standardizedFileURL.path + "/") else { return nil }
            return url
        }
        guard id.hasPrefix("bundle:") || id.hasPrefix("https://") else { return nil }
        return StoryArtwork.url(id)
    }

    func remember(_ reference: String?, preferToday: Bool = false) {
        guard let reference, let id = identifier(reference),
              AccountLocalCache.isStillCurrent(account) else { return }
        var state = rotation
        if !state.seen.contains(id) {
            state.seen.append(id)
            state.remaining.append(id)
        } else if !preferToday { return }
        if preferToday {
            state.current = id
            state.day = today
            state.remaining.removeAll { $0 == id }
        }
        save(state)
    }

    func picture() async -> UIImage? {
        guard AccountLocalCache.isStillCurrent(account) else { return nil }
        var state = rotation
        let day = today
        var candidates = state.remaining.shuffled()
        let remaining = Set(state.remaining)
        let rest = state.seen.filter { !remaining.contains($0) }.shuffled()
        candidates.append(contentsOf: rest)
        if let previous = state.current {
            candidates.removeAll { $0 == previous }
            if state.day == day { candidates.insert(previous, at: 0) }
            else { candidates.append(previous) }
        }
        for id in candidates {
            guard !Task.isCancelled, AccountLocalCache.isStillCurrent(account) else { return nil }
            guard let url = source(id) else { continue }
            if url.isFileURL, !FileManager.default.fileExists(atPath: url.path) {
                state.seen.removeAll { $0 == id }
                state.remaining.removeAll { $0 == id }
                continue
            }
            guard let image = await PublicAvatarImageCache.shared.portrait(for: url) else { continue }
            guard !Task.isCancelled, AccountLocalCache.isStillCurrent(account) else { return nil }
            if state.day != day || state.current != id {
                if !state.remaining.contains(id) { state.remaining = state.seen }
                state.remaining.removeAll { $0 == id }
                state.day = day
                state.current = id
                save(state)
            }
            return image
        }
        return nil
    }
}

struct SpaceChatBackdrop: View {
    let album: SpacePhotoAlbum
    let spaceOpen: Bool
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var picture: UIImage?

    var body: some View {
        GeometryReader { bounds in
            if let picture {
                Image(uiImage: picture).resizable().scaledToFill()
                    .frame(width: bounds.size.width, height: bounds.size.height)
                    .clipped()
                    .overlay {
                        LinearGradient(colors: [.black.opacity(0.32), .black.opacity(0.08), .black.opacity(0.42)],
                                       startPoint: .top, endPoint: .bottom)
                    }
                    .id(ObjectIdentifier(picture))
                    .transition(.opacity)
            }
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
        .task(id: spaceOpen) {
            guard !spaceOpen else { return }
            let image = await album.picture()
            guard !Task.isCancelled, AccountLocalCache.isStillCurrent(album.account) else { return }
            withAnimation(reduced ? nil : .easeInOut(duration: 0.45)) { picture = image }
        }
    }
}

private struct StoryVideo: UIViewRepresentable {
    final class Surface: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
        var readiness: AnyCancellable?
    }
    let player: AVPlayer
    func makeUIView(context: Context) -> Surface {
        let view = Surface()
        view.isUserInteractionEnabled = false
        view.playerLayer.videoGravity = .resizeAspectFill
        return view
    }
    func updateUIView(_ view: Surface, context: Context) {
        guard view.playerLayer.player !== player else { return }
        view.alpha = 0
        view.playerLayer.player = player
        view.readiness = view.playerLayer.publisher(for: \.isReadyForDisplay).sink { [weak view] _ in
            Task { @MainActor [weak view] in
                guard let view else { return }
                view.alpha = view.playerLayer.isReadyForDisplay ? 1 : 0
            }
        }
    }
    static func dismantleUIView(_ view: Surface, coordinator: ()) {
        view.readiness = nil
        view.playerLayer.player = nil
    }
}

/// Images reuse the app's catalog files, coalesced requests and downsampled portrait cache.
/// Keep the real avatar behind optional layers until *both* halves have decoded.
struct StorySpaceBackdrop: View {
    let node: StorySpaceAct.Node
    let art: StoryArtwork
    let video: AVPlayer?
    let moving: Bool
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var avatar: UIImage?
    @State private var shot: Shot?
    @State private var motion = CMMotionManager()

    private struct Shot {
        let id: String
        let background: UIImage?
        let person: UIImage?
        let zoom: CGFloat
    }

    private struct Request: Equatable {
        let nodeID: String
        let art: StoryArtwork
    }

    private var parallax: Bool { moving && !reduced && shot?.person != nil }

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                LinearGradient(colors: [Color(red: 0.22, green: 0.13, blue: 0.29), .black],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                if let shot {
                    frame(shot, size: proxy.size)
                        .id(shot.id)
                        .transition(.opacity)
                }
                if let video {
                    StoryVideo(player: video).id(ObjectIdentifier(video))
                }
                LinearGradient(stops: [.init(color: .black.opacity(0.35), location: 0),
                                       .init(color: .clear, location: 0.30),
                                       .init(color: .black.opacity(0.64), location: 1)],
                               startPoint: .top, endPoint: .bottom)
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .clipped()
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: art.avatar) {
            if let seed = art.seed { avatar = UIImage(named: seed) }
            if let image = await portrait(art.avatar), !Task.isCancelled {
                withAnimation(reduced ? nil : .easeInOut(duration: 0.35)) { avatar = image }
            }
        }
        .task(id: Request(nodeID: node.id, art: art)) {
            let zoom: CGFloat = switch node.stage {
            case .opening: 1
            case .signal: 1.08
            case .echo: 1.18
            case .moment: 1.07
            case .interlude: 1.14
            case .confession: 1.02
            case .ending: 1.12
            }
            // Reframe immediately even when no dedicated scene has arrived yet.
            let url = art.imageURL(node.background)
            let fallback = node.fallbackAsset.flatMap { UIImage(named: $0) }
            show(Shot(id: node.id, background: fallback, person: nil, zoom: zoom))
            if let url, url != art.avatar {
                if let image = await portrait(url), !Task.isCancelled {
                    show(Shot(id: node.id + ".still", background: image, person: nil, zoom: zoom))
                } else if url.isFileURL {
                    // Remote picture still downloading: keep waiting
                    // past any fixed deadline and swap it in the
                    // moment it lands, instead of leaving the avatar
                    // up for the whole scene.
                    let arrived = await LateAssetWait.waitUntilPresent(
                        exists: { FileManager.default.fileExists(atPath: url.path) },
                        sleep: { try? await Task.sleep(for: .milliseconds(500)) })
                    if arrived, let image = await portrait(url), !Task.isCancelled {
                        show(Shot(id: node.id + ".still", background: image, person: nil, zoom: zoom))
                    }
                }
            }
            if let layers = node.layers, let back = art.imageURL(layers.background),
               let front = art.imageURL(layers.person), !Task.isCancelled,
               let bg = await portrait(back), !Task.isCancelled,
               let person = await portrait(front), !Task.isCancelled {
                show(Shot(id: node.id + ".layers", background: bg, person: person, zoom: 1))
            }
        }
        .onChange(of: parallax, initial: true) { _, enabled in
            if enabled && motion.isDeviceMotionAvailable {
                motion.deviceMotionUpdateInterval = 1.0 / 30
                motion.startDeviceMotionUpdates()
            } else { motion.stopDeviceMotionUpdates() }
        }
        .onDisappear { motion.stopDeviceMotionUpdates() }
    }

    private func show(_ newShot: Shot) {
        withAnimation(reduced ? nil : .easeInOut(duration: 0.5)) { shot = newShot }
    }

    @MainActor
    private func portrait(_ url: URL?) async -> UIImage? {
        guard let url else { return nil }
        let cache = PublicAvatarImageCache.shared
        if let cached = cache.cachedPortrait(url) { return cached }
        if url.isFileURL { return await cache.portrait(for: url) }
        guard let fallback = await cache.image(for: url), !Task.isCancelled else { return nil }
        return await cache.portrait(for: url) ?? fallback
    }

    private func frame(_ shot: Shot, size: CGSize) -> some View {
        let animate = moving && !reduced && node.camera != false
        return TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !animate && !parallax)) { context in
            let phase = context.date.timeIntervalSinceReferenceDate / 7
            let pan = animate ? CGFloat(sin(phase)) * 6 : 0
            let push = animate ? CGFloat(1 - cos(phase)) * 0.02 : 0
            let gravity = parallax ? motion.deviceMotion?.gravity : nil
            let dx = CGFloat(gravity?.x ?? 0) * 11
            let dy = CGFloat(gravity?.z ?? 0) * 9
            ZStack {
                if let image = shot.background ?? avatar {
                    plane(image, size: size).offset(x: pan - dx, y: -dy)
                }
                if let person = shot.person {
                    plane(person, size: size).offset(x: pan + dx, y: dy)
                }
            }
            .scaleEffect(shot.zoom + push)
        }
    }

    private func plane(_ image: UIImage, size: CGSize) -> some View {
        Image(uiImage: image).resizable().scaledToFill()
            .frame(width: size.width + 42, height: size.height + 42)
            .clipped()
    }
}
