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
        load(account: account, role: role,
             episodeId: episode.episodeId, version: episode.version)
    }

    /// Progress lookup from a list summary, before the full package
    /// is fetched: the key needs only account + role + episode +
    /// version, all of which the summary carries.
    static func load(account: String, role: FlagshipRole,
                     summary: SpaceEpisodeSummary) -> SpaceEpisodeProgress? {
        load(account: account, role: role,
             episodeId: summary.episodeId, version: summary.version)
    }

    private static func load(account: String, role: FlagshipRole,
                             episodeId: String, version: Int) -> SpaceEpisodeProgress? {
        let key = SpaceEpisodeProgress.storageKey(
            account: account, role: role, episodeId: episodeId, version: version)
        guard let data = UserDefaults.standard.data(forKey: key),
              let progress = try? JSONDecoder().decode(SpaceEpisodeProgress.self, from: data),
              progress.episodeId == episodeId, progress.version == version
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

    static func reset(account: String, role: FlagshipRole, summary: SpaceEpisodeSummary) {
        guard AccountLocalCache.isStillCurrent(account),
              var progress = load(account: account, role: role, summary: summary)
        else { return }
        progress.restart(startNodeId: summary.entryNodeId)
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
    /// Downloaded package sound effects by moment ("enter"/"choice"/
    /// "tap"/"knock"), as local file paths. A moment whose download
    /// failed is absent and keeps the bundled sound.
    let sfxReferences: [String: String]
    private let voiceSequences: [String: [URL]]
    private let onDemandVoice: [String: SpaceEpisode.Asset]
    /// Every fixed line/reply subtitle in the package, both languages.
    /// A known line with no ready clip is pending audio: subtitle
    /// only, silently — not a missing-voice error.
    private let knownTexts: Set<String>
    private let player = RemoteVoicePlayer()

    private init(episode: SpaceEpisode, act: StorySpaceAct, musicReference: String?,
                 sfxReferences: [String: String],
                 voiceSequences: [String: [URL]],
                 onDemandVoice: [String: SpaceEpisode.Asset],
                 knownTexts: Set<String>) {
        self.episode = episode
        self.act = act
        self.musicReference = musicReference
        self.sfxReferences = sfxReferences
        self.voiceSequences = voiceSequences
        self.onDemandVoice = onDemandVoice
        self.knownTexts = knownTexts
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
            // Only intentionally streamed large files may bypass prefetch.
            // Never retry a failed integrity check as an unverified URL.
            guard (asset.bytes ?? 0) > 32 * 1024 * 1024 else { return nil }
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
        var known: Set<String> = []
        func register(text: SpaceEpisode.LocalizedText, urls: [URL],
                      asset: SpaceEpisode.Asset?) {
            for variant in [text.en, text.zh].compactMap({ $0 }) {
                let key = variant.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !key.isEmpty else { continue }
                known.insert(key)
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

        // Package sound effects, downloaded with every other asset
        // above (option images included). Only local files map: a
        // gateway URL cannot feed AVAudioPlayer, so a failed download
        // keeps the bundled sound for that moment.
        var sfx: [String: String] = [:]
        for (moment, assetId) in episode.mix?.sfx?.byMoment ?? [:] {
            if let file = files[assetId] { sfx[moment] = file.path }
        }

        return PreparedRemoteEpisode(
            episode: episode,
            act: episode.makeAct(assetReference: reference),
            musicReference: reference(episode.mix?.musicAssetId),
            sfxReferences: sfx,
            voiceSequences: sequences,
            onDemandVoice: onDemand,
            knownTexts: known
        )
    }

    /// Fixed lines only. A ready clip plays; a known line whose clip
    /// is still pending (audioAssetId null) reports success so the
    /// subtitle stands silently, per the contract. False only for a
    /// ready clip that could not be fetched or an unknown line.
    func speak(_ text: String) async -> Bool {
        let key = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let urls = voiceSequences[key], !urls.isEmpty {
            return await player.play(urls)
        }
        if let asset = onDemandVoice[key] {
            guard let file = try? await SpaceEpisodeService.shared.downloadAsset(
                episode: episode, asset: asset) else { return false }
            return await player.play([file])
        }
        return knownTexts.contains(key)
    }

    func prefetch(_ text: String) async {
        let key = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard voiceSequences[key] == nil, let asset = onDemandVoice[key] else { return }
        _ = try? await SpaceEpisodeService.shared.downloadAsset(episode: episode, asset: asset)
    }

    func stopVoice() { player.stop() }
}

// MARK: - Memory writing

/// Writes only marked choices and the completion date into the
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
        for choice in progress.rememberedChoices {
            guard let marker = choice.memory, !marker.isEmpty,
                  let memory = CompanionMemory(
                      kind: .choice,
                      subject: sanitized(choice.memorySubject
                          ?? progress.choiceSubjectText
                          ?? episode.choiceSubject.text(chinese: chinese)),
                      value: sanitizedValue(marker)) else { continue }
            entries.append((memoryID(account: account, role: role, episode: episode,
                                     purpose: choicePurpose(episode, choice)), memory))
        }
        if progress.isCompleted {
            // Each permitted choice already has its own durable record.
            // A second concatenated copy would outlive a user's deletion.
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

    private static func choicePurpose(_ episode: SpaceEpisode, _ choice: SpaceEpisodeProgress.Choice) -> String {
        // A replay changes this single fact instead of leaving three incompatible answers.
        if episode.flagshipRole == .vivienne, episode.episodeId == SpaceRelationship.Chapter.key.rawValue,
           choice.nodeId == "signal" { return "choice.signal.key" }
        return "choice.\(choice.nodeId).\(choice.optionId)"
    }

    static func keyReference(account: String, episode: SpaceEpisode, progress: SpaceEpisodeProgress) -> UUID? {
        guard episode.flagshipRole == .vivienne, episode.episodeId == SpaceRelationship.Chapter.key.rawValue,
              let choice = progress.rememberedChoices.last(where: { $0.nodeId == "signal" }),
              let value = choice.memory, SpaceRelationship.Place(value: value) != nil else { return nil }
        return memoryID(account: account, role: .vivienne, episode: episode, purpose: choicePurpose(episode, choice))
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
/// bundled space entry. The list endpoint returns summaries only;
/// selecting one hands the summary to the host, which fetches the
/// full package before playing. Renders nothing until summaries
/// arrive, and nothing at all when the network or the catalogue is
/// empty — the bundled space stays the only entry, no blocking error.
struct RemoteSpaceEpisodeSection: View {
    let companion: CompanionProfile
    let account: String
    var bottomPadding: CGFloat = 0
    var inChat = false
    @State private var pilot = SharedStoryPilot.shared
    let makeHost: (SpaceEpisodeSummary, String) -> AnyView

    @State private var summaries: [SpaceEpisodeSummary] = []
    @State private var selected: SpaceEpisodeSummary?
    @State private var tick = 0

    @Environment(\.locale) private var locale
    private var zh: Bool { locale.language.languageCode?.identifier == "zh" }

    var body: some View {
        VStack(spacing: 0) {
            if let role = companion.flagship, !summaries.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(summaries) { summary in
                        if let chapter = SpaceRelationship.Chapter(role: role, episodeID: summary.episodeId) {
                            if pilot.visible(chapter, account: account, chat: inChat) {
                                row(summary, role: role, latest: true, chapter: chapter)
                            }
                        } else {
                            row(summary, role: role, latest: summary.id == summaries.first?.id)
                        }
                    }
                }
                .padding(.bottom, bottomPadding)
                .id(tick)
            }
        }
        .task(id: "\(account)-\(companion.id)") {
            summaries = []
            selected = nil
            await load()
        }
        .fullScreenCover(item: $selected, onDismiss: { tick += 1 }) { summary in
            makeHost(summary, account)
        }
    }

    private func load() async {
        guard let role = companion.flagship else { return }
        let captured = account
        guard let list = try? await SpaceEpisodeService.shared.episodes(role: role, limit: 50),
              !Task.isCancelled, AccountLocalCache.isStillCurrent(captured) else { return }
        var fetched = list.summaries.filter { $0.flagshipRole == role }
        if fetched.allSatisfy({ $0.publishedAt != nil }) {
            fetched.sort { ($0.publishedAt ?? "") > ($1.publishedAt ?? "") }
        }
        summaries = fetched
    }

    @ViewBuilder
    private func row(_ summary: SpaceEpisodeSummary, role: FlagshipRole, latest: Bool, chapter: SpaceRelationship.Chapter? = nil) -> some View {
        let progress = RemoteSpaceEpisodeProgressStore.load(
            account: account, role: role, summary: summary)
        let invitation = chapter == .monday && inChat && progress == nil
            ? pilot.mondayInvitation(companion: companion, account: account, zh: zh) : nil
        HStack(spacing: 8) {
            Button {
                guard AccountLocalCache.isStillCurrent(account) else { return }
                selected = summary
            } label: {
                // Same shape as the existing space invitation button:
                // title over invitation copy, bordered, full width.
                VStack(alignment: .leading, spacing: 5) {
                    Text(summary.title.text(chinese: zh))
                        .font(latest ? .subheadline.bold() : .subheadline)
                    Text(invitation ?? summary.invitation.text(chinese: zh))
                        .font(.footnote)
                        .lineLimit(2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier(role.screenID + ".remoteEpisode." + summary.episodeId)

            if inChat, let chapter {
                Button(zh ? "以后再说" : "Maybe later") {
                    pilot.updateLine(account: account) { line in
                        line.decline(chapter)
                        return nil
                    }
                }
                .font(.footnote)
                .buttonStyle(.plain)
            }
            if let progress {
                VStack(spacing: 6) {
                    Image(systemName: progress.isCompleted
                          ? "checkmark.circle.fill" : "play.circle")
                        .accessibilityLabel(progress.isCompleted
                            ? (zh ? "已完成" : "Completed")
                            : (zh ? "进行中" : "In progress"))
                    Button {
                        RemoteSpaceEpisodeProgressStore.reset(
                            account: account, role: role, summary: summary)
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
