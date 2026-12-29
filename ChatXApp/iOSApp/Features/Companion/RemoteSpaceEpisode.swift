import AVFoundation
import CryptoKit
import SwiftData
import SwiftUI
import ChatXCore
import ChatXNetworking
import ChatXStorage

/// App-side support for published remote space episodes: progress,
/// asset preparation, pre-recorded voice playback, memory writing and
/// the episode list that sits beside the bundled space entry. The
/// player itself is the existing `SharedStoryView`, fed by
/// `SpaceEpisode.makeAct`.

// MARK: - Progress

enum RemoteSpaceEpisodeProgressStore {
    static func load(account: String, role: FlagshipRole,
                     episode: SpaceEpisode) -> SpaceEpisodeProgress? {
        let key = SpaceEpisodeProgress.storageKey(
            account: account, role: role, episodeId: episode.episodeId, version: episode.version)
        guard let data = UserDefaults.standard.data(forKey: key),
              let progress = try? JSONDecoder().decode(SpaceEpisodeProgress.self, from: data),
              progress.episodeId == episode.episodeId, progress.version == episode.version
        else { return nil }
        return progress
    }

    static func save(_ progress: SpaceEpisodeProgress, account: String, role: FlagshipRole) {
        // A late save from the previous account must never land in the
        // next account's namespace.
        guard AccountLocalCache.isStillCurrent(account),
              let data = try? JSONEncoder().encode(progress) else { return }
        let key = SpaceEpisodeProgress.storageKey(
            account: account, role: role, episodeId: progress.episodeId, version: progress.version)
        UserDefaults.standard.set(data, forKey: key)
    }

    static func reset(account: String, role: FlagshipRole, episode: SpaceEpisode) {
        guard AccountLocalCache.isStillCurrent(account) else { return }
        var progress = load(account: account, role: role, episode: episode)
            ?? SpaceEpisodeProgress(episode: episode)
        progress.restart(startNodeId: episode.startNode?.id)
        save(progress, account: account, role: role)
    }
}

// MARK: - Voice playback

/// Plays the package's pre-recorded English clips in order. A missing or
/// undecodable clip is skipped: the subtitle is already on screen.
@MainActor
final class RemoteVoicePlayer {
    private var current: AVAudioPlayer?

    func play(_ urls: [URL]) async -> Bool {
        var played = false
        for url in urls {
            if Task.isCancelled { stop(); return played }
            if await playOne(url) { played = true }
        }
        return played
    }

    func stop() {
        current?.stop()
        current = nil
    }

    private func playOne(_ url: URL) async -> Bool {
        guard let player = try? AVAudioPlayer(contentsOf: url) else { return false }
        current = player
        player.prepareToPlay()
        guard player.play() else { return false }
        try? await Task.sleep(for: .seconds(player.duration + 0.05))
        if Task.isCancelled {
            player.stop()
            return false
        }
        return true
    }
}

// MARK: - Prepared episode

/// An episode with its assets downloaded (SHA-256 verified by the
/// service) and mapped onto the existing player model. Anything that
/// failed to download falls back to its gateway URL for pictures/music
/// and to subtitle-only for voice; entry is never blocked by an asset.
@MainActor
final class PreparedRemoteEpisode {
    let episode: SpaceEpisode
    let act: StorySpaceAct
    let musicReference: String?
    private let voiceSequences: [String: [URL]]
    private let onDemandVoice: [String: SpaceEpisode.Asset]
    private let player = RemoteVoicePlayer()

    private init(episode: SpaceEpisode, act: StorySpaceAct, musicReference: String?,
                 voiceSequences: [String: [URL]],
                 onDemandVoice: [String: SpaceEpisode.Asset]) {
        self.episode = episode
        self.act = act
        self.musicReference = musicReference
        self.voiceSequences = voiceSequences
        self.onDemandVoice = onDemandVoice
    }

    static func prepare(_ episode: SpaceEpisode) async -> PreparedRemoteEpisode {
        let service = SpaceEpisodeService.shared
        var files: [String: URL] = [:]
        // Download every declared asset up front, four at a time, so the
        // space itself never waits on the network mid-scene. Oversized
        // assets stream from their gateway URL instead.
        let downloadable = episode.assets.filter { ($0.bytes ?? 0) <= 32 * 1024 * 1024 }
        for chunk in stride(from: 0, to: downloadable.count, by: 4) {
            let slice = Array(downloadable[chunk..<min(chunk + 4, downloadable.count)])
            await withTaskGroup(of: (String, URL?).self) { group in
                for asset in slice {
                    group.addTask {
                        (asset.id, try? await service.downloadAsset(episode: episode, asset: asset))
                    }
                }
                for await (id, url) in group {
                    if let url { files[id] = url }
                }
            }
        }

        func reference(_ assetId: String?) -> String? {
            guard let assetId, let asset = episode.asset(assetId) else { return nil }
            if let file = files[assetId] { return file.path }
            if let resolved = SpaceEpisode.resolvedAssetURL(asset.url, baseURL: GatewayBaseURL.current) {
                return resolved.absoluteString
            }
            return SpaceEpisode.assetEndpointURL(
                baseURL: GatewayBaseURL.current, episodeId: episode.episodeId,
                assetId: assetId, version: episode.version)?.absoluteString
        }

        // The player speaks one line per scene (the last) and each fixed
        // reply, keyed by the exact subtitle text. Map both language
        // variants of that text to the pre-recorded English audio; a
        // scene's lines play as one sequence.
        var sequences: [String: [URL]] = [:]
        var onDemand: [String: SpaceEpisode.Asset] = [:]
        func register(text: SpaceEpisode.LocalizedText, urls: [URL],
                      asset: SpaceEpisode.Asset?) {
            for variant in [text.en, text.zh].compactMap({ $0 }) {
                let key = variant.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !key.isEmpty else { continue }
                if !urls.isEmpty, sequences[key] == nil { sequences[key] = urls }
                if urls.isEmpty, let asset, onDemand[key] == nil { onDemand[key] = asset }
            }
        }
        for node in episode.nodes {
            let lineURLs = node.lines.compactMap { line in
                line.audioAssetId.flatMap { files[$0] }
            }
            if let last = node.lines.last {
                register(text: last.text, urls: lineURLs,
                         asset: episode.asset(last.audioAssetId))
            }
            for line in node.lines {
                register(text: line.text,
                         urls: line.audioAssetId.flatMap { files[$0] }.map { [$0] } ?? [],
                         asset: episode.asset(line.audioAssetId))
            }
            for option in node.options {
                guard let reply = option.reply else { continue }
                register(text: reply.text,
                         urls: reply.audioAssetId.flatMap { files[$0] }.map { [$0] } ?? [],
                         asset: episode.asset(reply.audioAssetId))
            }
        }

        return PreparedRemoteEpisode(
            episode: episode,
            act: episode.makeAct(assetReference: reference),
            musicReference: reference(episode.mix?.musicAssetId),
            voiceSequences: sequences,
            onDemandVoice: onDemand
        )
    }

    /// Fixed lines only. Returns false when no clip exists so the player
    /// can note the missing voice while keeping the subtitle up.
    func speak(_ text: String) async -> Bool {
        let key = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let urls = voiceSequences[key], !urls.isEmpty {
            return await player.play(urls)
        }
        if let asset = onDemandVoice[key],
           let file = try? await SpaceEpisodeService.shared.downloadAsset(
               episode: episode, asset: asset) {
            return await player.play([file])
        }
        return false
    }

    func prefetch(_ text: String) async {
        let key = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard voiceSequences[key] == nil, let asset = onDemandVoice[key] else { return }
        _ = try? await SpaceEpisodeService.shared.downloadAsset(episode: episode, asset: asset)
    }

    func stopVoice() { player.stop() }
}

// MARK: - Memory writing

/// Writes an episode's memory markers, choice subject and date into the
/// same memory store the bundled acts use, under deterministic ids so
/// replays and re-entries never duplicate a memory. The full record
/// also stays in the progress save, so nothing is lost if this fails.
@MainActor
enum RemoteSpaceEpisodeMemory {
    static func write(episode: SpaceEpisode, companion: CompanionProfile,
                      account: String, progress: SpaceEpisodeProgress, chinese: Bool) {
        guard AccountLocalCache.isStillCurrent(account),
              let role = episode.flagshipRole,
              let namespace = AccountLocalCache.memoryNamespace(for: companion) else { return }
        var entries: [(UUID, CompanionMemory)] = []
        for choice in progress.choices {
            guard let marker = choice.memory, !marker.isEmpty,
                  let memory = CompanionMemory(
                      kind: .choice,
                      subject: sanitized(choice.memorySubject
                          ?? progress.choiceSubjectText
                          ?? episode.choiceSubject.text(chinese: chinese)),
                      value: sanitizedValue(marker)) else { continue }
            entries.append((memoryID(account: account, role: role, episode: episode,
                                     purpose: "choice.\(choice.nodeId).\(choice.optionId)"), memory))
        }
        if progress.isCompleted {
            let subject = sanitized(progress.choiceSubjectText
                ?? episode.choiceSubject.text(chinese: chinese))
            let chosen = progress.choices.compactMap(\.text).joined(separator: "; ")
            if !chosen.isEmpty,
               let memory = CompanionMemory(kind: .choice, subject: subject,
                                            value: sanitizedValue(chosen)) {
                entries.append((memoryID(account: account, role: role, episode: episode,
                                         purpose: "choiceSubject"), memory))
            }
            if let completedAt = progress.completedAt,
               let memory = CompanionMemory(kind: .date,
                                            subject: sanitized(episode.title.text(chinese: chinese)),
                                            value: day(completedAt)) {
                entries.append((memoryID(account: account, role: role, episode: episode,
                                         purpose: "date"), memory))
            }
        }
        guard !entries.isEmpty else { return }
        let context = PersistenceController.shared.mainContext
        var items: [StoredMemoryItem] = []
        do {
            for (id, memory) in entries {
                guard !CompanionMemorySync.shared.wasDeleted(id, namespace: namespace) else { continue }
                let query = FetchDescriptor<StoredMemoryItem>(predicate: #Predicate { $0.id == id })
                if let existing = try context.fetch(query).first {
                    guard existing.namespace == namespace, !existing.pendingDeletion else { continue }
                    existing.text = memory.storedText
                    existing.updatedAt = .now
                    existing.source = "user"
                    items.append(existing)
                } else {
                    let item = StoredMemoryItem(id: id, text: memory.storedText,
                                                namespace: namespace, source: "user")
                    context.insert(item)
                    items.append(item)
                }
            }
            try CompanionMemorySync.shared.stage(items, for: companion.id)
        } catch {
            context.rollback()
        }
    }

    private static func sanitized(_ subject: String) -> String {
        let cleaned = subject
            .replacingOccurrences(of: " → ", with: " - ")
            .split(whereSeparator: \.isNewline).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return String((cleaned.isEmpty ? "Shared episode" : cleaned).prefix(80))
    }

    private static func sanitizedValue(_ value: String) -> String {
        String(value.split(whereSeparator: \.isNewline).joined(separator: " ").prefix(500))
    }

    private static func day(_ date: Date) -> String {
        let format = DateFormatter()
        format.calendar = Calendar(identifier: .gregorian)
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd"
        return format.string(from: date)
    }

    private static func memoryID(account: String, role: FlagshipRole,
                                 episode: SpaceEpisode, purpose: String) -> UUID {
        let digest = SHA256.hash(data: Data(
            "velora:space-episode:\(role.rawValue):\(episode.episodeId):v\(episode.version):\(purpose):\(account.lowercased())".utf8))
        let b = Array(digest.prefix(16))
        return UUID(uuid: (b[0], b[1], b[2], b[3], b[4], b[5], (b[6] & 0x0f) | 0x80, b[7],
                           (b[8] & 0x3f) | 0x80, b[9], b[10], b[11], b[12], b[13], b[14], b[15]))
    }
}

// MARK: - Episode list entry

/// Latest published episode first, then the back catalogue, beside the
/// bundled space entry. Renders nothing until episodes arrive, and
/// nothing at all when the network or the catalogue is empty — the
/// bundled space stays the only entry, with no blocking error.
struct RemoteSpaceEpisodeSection: View {
    let companion: CompanionProfile
    let account: String
    var bottomPadding: CGFloat = 0
    let makeHost: (SpaceEpisode, String) -> AnyView

    @State private var episodes: [SpaceEpisode] = []
    @State private var selected: SelectedEpisode?
    @State private var tick = 0

    private struct SelectedEpisode: Identifiable {
        let episode: SpaceEpisode
        var id: String { "\(episode.episodeId).v\(episode.version)" }
    }

    private var zh: Bool { Locale.current.language.languageCode?.identifier == "zh" }

    var body: some View {
        Group {
            if let role = companion.flagship, !episodes.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(episodes.indices, id: \.self) { index in
                        row(episodes[index], role: role, latest: index == 0)
                    }
                }
                .padding(.bottom, bottomPadding)
                .id(tick)
            }
        }
        .task(id: "\(account)-\(companion.id)") { await load() }
        .fullScreenCover(item: $selected, onDismiss: { tick += 1 }) { selection in
            makeHost(selection.episode, account)
        }
    }

    private func load() async {
        guard let role = companion.flagship else { return }
        let captured = account
        guard let list = try? await SpaceEpisodeService.shared.episodes(role: role, limit: 10),
              AccountLocalCache.isStillCurrent(captured) else { return }
        var fetched = list.episodes.filter { $0.flagshipRole == role }
        if fetched.allSatisfy({ $0.publishedAt != nil }) {
            fetched.sort { ($0.publishedAt ?? "") > ($1.publishedAt ?? "") }
        }
        episodes = fetched
    }

    @ViewBuilder
    private func row(_ episode: SpaceEpisode, role: FlagshipRole, latest: Bool) -> some View {
        let progress = RemoteSpaceEpisodeProgressStore.load(
            account: account, role: role, episode: episode)
        HStack(spacing: 8) {
            Button {
                selected = SelectedEpisode(episode: episode)
            } label: {
                VStack(alignment: .leading, spacing: 5) {
                    if latest {
                        Text(zh ? "新篇章" : "New episode")
                            .font(.caption.bold())
                    }
                    Text(episode.title.text(chinese: zh))
                        .font(latest ? .subheadline.bold() : .subheadline)
                    Text(episode.hook.text(chinese: zh))
                        .font(.footnote)
                        .lineLimit(2)
                    if let publishedAt = episode.publishedAt {
                        Text(String(publishedAt.prefix(10)))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier(role.screenID + ".remoteEpisode." + episode.episodeId)

            if let progress {
                VStack(spacing: 6) {
                    Image(systemName: progress.isCompleted
                          ? "checkmark.circle.fill" : "play.circle")
                        .accessibilityLabel(progress.isCompleted
                            ? (zh ? "已完成" : "Completed")
                            : (zh ? "进行中" : "In progress"))
                    Button {
                        RemoteSpaceEpisodeProgressStore.reset(
                            account: account, role: role, episode: episode)
                        tick += 1
                    } label: {
                        Image(systemName: "arrow.counterclockwise")
                    }
                    .accessibilityLabel(zh ? "重新开始" : "Restart episode")
                }
                .buttonStyle(.plain)
            }
        }
    }
}
