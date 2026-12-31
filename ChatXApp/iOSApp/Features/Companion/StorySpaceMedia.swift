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
    private var respectMixVolume = false
    private var startGeneration = 0
    private var nodeGeneration = 0
    private var setupTask: Task<Void, Never>?

    func start(_ mix: StorySpaceAct.Mix?, bgmOverride: String? = nil,
               allowBundledFallback: Bool = true, respectMixVolume: Bool = false,
               sfxEnabled: Bool = true, sfxReferences: [String: String] = [:]) {
        stop()
        self.mix = mix
        self.respectMixVolume = respectMixVolume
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
        let fallback = allowBundledFallback
            ? Bundle.main.url(forResource: "space-bar", withExtension: "m4a") : nil
        guard let url = StoryArtwork.url(bgmOverride ?? mix?.bgm) ?? fallback else { return }
        musicLoad = Task { [weak self] in
            // Remote music may land after the player appears. Never block the card.
            if url.isFileURL && !allowBundledFallback {
                let deadline = ContinuousClock.now + .seconds(60)
                while !FileManager.default.fileExists(atPath: url.path) {
                    guard ContinuousClock.now < deadline else { return }
                    do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
                }
            }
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
        // A published package mix is honoured as authored: its volume is
        // the bed level and its duck ratio applies under her voice.
        if respectMixVolume {
            return (mix ?? StorySpaceAct.Mix(bgm: nil, volume: nil, duckRatio: nil))
                .gain(speaking: speaking)
        }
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
/// A blurred backdrop never releases the dialogue gate.
struct StoryCardPortrait: View {
    let reference: String?
    let fallbackAsset: String?
    let art: StoryArtwork
    let ticket: UUID
    var detail = true
    var onDisplay: (UUID) -> Void = { _ in }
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
                if detail && displayed != key {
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
            guard detail, displayed != key else { return }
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
                    if delayed && !detail { showPlaceholder(key); return }
                    do { try await Task.sleep(for: .milliseconds(delayed ? 500 : 80)) }
                    catch { return }
                }
            }
            let picture = await Self.load(url, detail: detail)
            guard !Task.isCancelled, fallback != key else { return }
            if let picture, picture.size.width > 0, picture.size.height > 0 {
                show(picture, key)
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

    private func show(_ picture: UIImage?, _ key: Request) {
        guard !Task.isCancelled else { return }
        let animation: Animation? = reduced ? nil : .easeInOut(duration: StoryFrameGate.fadeSeconds)
        withAnimation(animation, completionCriteria: .removed) {
            image = picture
            displayed = key
        } completion: {
            if detail, displayed == key { onDisplay(key.ticket) }
        }
    }

    static func load(_ url: URL, detail: Bool) async -> UIImage? {
        let cache = PublicAvatarImageCache.shared
        if !detail { return await cache.image(for: url) }
        if let cached = cache.cachedPortrait(url) { return cached }
        if let portrait = await cache.portrait(for: url) { return portrait }
        return await cache.image(for: url)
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
