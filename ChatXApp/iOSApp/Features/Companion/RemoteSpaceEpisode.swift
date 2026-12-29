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

/// An episode mapped onto the existing player model, with its assets
/// referenced by their verified local file paths.
///
/// Entry waits only for the first scene's assets (picture, lines,
/// music, enter sound, reply clips), and only up to a timeout: on a
/// weak network the space opens anyway and the rest downloads in a
/// cancellable background prefetch. Scene pictures are referenced by
/// the deterministic local path the verified file will land at, so a
/// picture that arrives mid-scene appears without rebuilding the
/// player. Nothing ever falls back to streaming the package's raw
/// URL — an asset that fails integrity verification is absent
/// (avatar / bundled sound / silent subtitle), never unverified.
@MainActor
final class PreparedRemoteEpisode {
    let episode: SpaceEpisode
    let act: StorySpaceAct
    let musicReference: String?
    /// Package sound effects by moment ("enter"/"choice"/"tap"/
    /// "knock"), as local file paths. A moment whose file has not
    /// landed yet keeps the bundled sound for that entry.
    let sfxReferences: [String: String]
    /// Fixed line/reply subtitles (both languages) mapped to their
    /// pre-recorded English clip assets, in play order.
    private let voiceAssets: [String: [SpaceEpisode.Asset]]
    /// Every fixed subtitle in the package. A known line with no
    /// clip asset is pending audio: silent subtitle with a readable
    /// dwell in the player, not a missing-voice error.
    private let knownTexts: Set<String>
    private let player = RemoteVoicePlayer()
    private var prefetchTask: Task<Void, Never>?

    /// Assets larger than this are not downloaded at all; their slot
    /// stays empty rather than streaming unverified bytes.
    private static let maxAssetBytes: Int64 = 32 * 1024 * 1024
    /// Entry never waits longer than this for first-scene assets.
    private static let entryTimeoutSeconds: Double = 15

    private init(episode: SpaceEpisode, act: StorySpaceAct, musicReference: String?,
                 sfxReferences: [String: String],
                 voiceAssets: [String: [SpaceEpisode.Asset]],
                 knownTexts: Set<String>) {
        self.episode = episode
        self.act = act
        self.musicReference = musicReference
        self.sfxReferences = sfxReferences
        self.voiceAssets = voiceAssets
        self.knownTexts = knownTexts
    }

    private static func downloadable(_ asset: SpaceEpisode.Asset) -> Bool {
        (asset.bytes ?? 0) <= maxAssetBytes
    }

    static func prepare(_ episode: SpaceEpisode,
                        initialNodeId: String?) async -> PreparedRemoteEpisode {
        let service = SpaceEpisodeService.shared
        // Deterministic verified-file paths for every downloadable
        // declared asset, whether or not it has landed yet.
        var paths: [String: String] = [:]
        for asset in episode.assets where downloadable(asset) {
            paths[asset.id] = await service.assetFileURL(episode: episode, asset: asset).path
        }
        func reference(_ assetId: String?) -> String? {
            guard let assetId else { return nil }
            return paths[assetId]
        }

        // First scene first. Failures and the timeout both let entry
        // proceed; the background prefetch keeps trying the rest.
        let entryIDs = episode.entryAssetIDs(nodeId: initialNodeId)
        let entryAssets = entryIDs.compactMap { episode.asset($0) }.filter(downloadable)
        await download(entryAssets, episode: episode,
                       timeoutSeconds: entryTimeoutSeconds)

        // The player speaks one line per scene (the last, as a
        // sequence of the scene's clips) and each fixed reply, keyed
        // by the exact subtitle text in either language.
        var voices: [String: [SpaceEpisode.Asset]] = [:]
        var known: Set<String> = []
        func register(text: SpaceEpisode.LocalizedText,
                      assets: [SpaceEpisode.Asset]) {
            for variant in [text.en, text.zh].compactMap({ $0 }) {
                let key = variant.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !key.isEmpty else { continue }
                known.insert(key)
                if !assets.isEmpty, voices[key] == nil { voices[key] = assets }
            }
        }
        for node in episode.nodes {
            let lineAssets = node.lines.compactMap { episode.asset($0.audioAssetId) }
                .filter(downloadable)
            if let last = node.lines.last {
                register(text: last.text, assets: lineAssets)
            }
            for line in node.lines {
                register(text: line.text,
                         assets: episode.asset(line.audioAssetId)
                             .flatMap { downloadable($0) ? [$0] : nil } ?? [])
            }
            for option in node.options {
                guard let reply = option.reply else { continue }
                register(text: reply.text,
                         assets: episode.asset(reply.audioAssetId)
                             .flatMap { downloadable($0) ? [$0] : nil } ?? [])
            }
        }

        var sfx: [String: String] = [:]
        for (moment, assetId) in episode.mix?.sfx?.byMoment ?? [:] {
            if let path = paths[assetId] { sfx[moment] = path }
        }

        let prepared = PreparedRemoteEpisode(
            episode: episode,
            act: episode.makeAct(assetReference: reference),
            musicReference: reference(episode.mix?.musicAssetId),
            sfxReferences: sfx,
            voiceAssets: voices,
            knownTexts: known
        )
        prepared.startBackgroundPrefetch(after: entryIDs)
        return prepared
    }

    /// Download a batch four at a time, giving up the wait (not the
    /// downloads' cache value) after `timeoutSeconds`.
    private static func download(_ assets: [SpaceEpisode.Asset],
                                 episode: SpaceEpisode,
                                 timeoutSeconds: Double) async {
        guard !assets.isEmpty else { return }
        let service = SpaceEpisodeService.shared
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                for chunk in stride(from: 0, to: assets.count, by: 4) {
                    if Task.isCancelled { return }
                    let slice = Array(assets[chunk..<min(chunk + 4, assets.count)])
                    await withTaskGroup(of: Void.self) { inner in
                        for asset in slice {
                            inner.addTask {
                                _ = try? await service.downloadAsset(
                                    episode: episode, asset: asset)
                            }
                        }
                    }
                }
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(timeoutSeconds))
            }
            _ = await group.next()
            group.cancelAll()
        }
    }

    /// Remaining package assets, scene order, four at a time.
    /// Cancelled when the space closes or the account changes; a
    /// cancelled prefetch simply leaves later scenes to download on
    /// demand (voice) or show the avatar until re-entry (pictures).
    func startBackgroundPrefetch(after entryIDs: [String]) {
        prefetchTask?.cancel()
        let rest = episode.prefetchAssetIDs(after: entryIDs)
            .compactMap { episode.asset($0) }
            .filter(Self.downloadable)
        guard !rest.isEmpty else { return }
        let episode = self.episode
        prefetchTask = Task(priority: .utility) {
            let service = SpaceEpisodeService.shared
            for chunk in stride(from: 0, to: rest.count, by: 4) {
                if Task.isCancelled { return }
                let slice = Array(rest[chunk..<min(chunk + 4, rest.count)])
                await withTaskGroup(of: Void.self) { group in
                    for asset in slice {
                        group.addTask {
                            _ = try? await service.downloadAsset(
                                episode: episode, asset: asset)
                        }
                    }
                }
            }
        }
    }

    func cancelPrefetch() {
        prefetchTask?.cancel()
        prefetchTask = nil
    }

    /// Fixed lines only. Ready clips download (or reuse the verified
    /// cache) and play; a known line whose clip is pending, failed
    /// verification or could not be fetched returns false so the
    /// player holds the subtitle for a readable dwell instead of
    /// flashing past it.
    func speak(_ text: String) async -> Bool {
        let key = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // Pending (known, no clip) and unknown lines alike: silent
        // subtitle, held by the player's dwell.
        guard knownTexts.contains(key),
              let assets = voiceAssets[key], !assets.isEmpty else { return false }
        var urls: [URL] = []
        for asset in assets {
            if Task.isCancelled { return false }
            guard let file = try? await SpaceEpisodeService.shared.downloadAsset(
                episode: episode, asset: asset) else { return false }
            urls.append(file)
        }
        return await player.play(urls)
    }

    func prefetch(_ text: String) async {
        let key = text.trimmingCharacters(in: .whitespacesAndNewlines)
        for asset in voiceAssets[key] ?? [] {
            if Task.isCancelled { return }
            _ = try? await SpaceEpisodeService.shared.downloadAsset(
                episode: episode, asset: asset)
        }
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
        let isKey = SpaceRelationship.Chapter(role: role, episodeID: episode.episodeId) == .key
        var entries: [(UUID, CompanionMemory)] = []
        for choice in progress.choices {
            guard let marker = choice.memory, !marker.isEmpty,
                  let memory = CompanionMemory(
                      kind: .choice,
                      subject: sanitized(choice.memorySubject
                          ?? progress.choiceSubjectText
                          ?? episode.choiceSubject.text(chinese: chinese)),
                      value: sanitizedValue(marker)) else { continue }
            if isKey && choice.nodeId == "signal" {
                // Only change the shared fact on completion, not during an unfinished replay.
                if progress.isCompleted {
                    entries.append((SharedStoryPilot.shared.keyID(account), memory))
                }
            } else {
                entries.append((memoryID(account: account, role: role, episode: episode,
                                         purpose: "choice.\(choice.nodeId).\(choice.optionId)"), memory))
            }
        }
        if progress.isCompleted {
            let subject = sanitized(progress.choiceSubjectText
                ?? episode.choiceSubject.text(chinese: chinese))
            // Summary carries only values the package allowed saving
            // (memory marker / authored value), each once. Choices
            // marked do-not-save never leak in via their selected
            // text, and an all-do-not-save run writes no summary.
            // The old key must have one deletable record, not a second copy in a summary.
            if !isKey, let summary = progress.completionSummary,
               let memory = CompanionMemory(kind: .choice, subject: subject,
                                            value: sanitizedValue(summary)) {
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

    static func keyReference(account: String, episode: SpaceEpisode, progress: SpaceEpisodeProgress) -> UUID? {
        guard episode.flagshipRole == .vivienne, episode.episodeId == SpaceRelationship.Chapter.key.rawValue,
              progress.isCompleted, let choice = progress.choices.last(where: { $0.nodeId == "signal" }),
              let value = choice.memory, SpaceRelationship.Place(value: value) != nil else { return nil }
        return SharedStoryPilot.shared.keyID(account)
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
                        } else if !inChat || role != .vivienne {
                            // Keep the rest of her catalogue on the profile.
                            row(summary, role: role, latest: summary.id == summaries.first?.id)
                        }
                    }
                }
                .padding(.bottom, bottomPadding)
                .id(tick)
            }
        }
        // tick in the id: returning from an episode (including one
        // just unpublished, whose caches the service purged) reloads
        // the list instead of showing the stale row.
        .task(id: "\(account)-\(companion.id)-\(tick)") { await load() }
        .fullScreenCover(item: $selected, onDismiss: { tick += 1 }) { summary in
            makeHost(summary, account)
        }
    }

    private func load() async {
        guard let role = companion.flagship else { return }
        let captured = account
        // Follow nextCursor past the first page: the eleventh
        // episode is reachable, not cut off at ten.
        guard let all = try? await SpaceEpisodeService.shared.allEpisodes(role: role),
              AccountLocalCache.isStillCurrent(captured) else {
            // The service already served any fresh offline cache it
            // could; a throw here means unpublished or unreachable
            // with nothing valid cached, so stale rows go away.
            if AccountLocalCache.isStillCurrent(captured) { summaries = [] }
            return
        }
        var fetched = all.filter { $0.flagshipRole == role }
        if fetched.allSatisfy({ $0.publishedAt != nil }) {
            fetched.sort { ($0.publishedAt ?? "") > ($1.publishedAt ?? "") }
        }
        summaries = fetched
    }

    @ViewBuilder
    private func row(_ summary: SpaceEpisodeSummary, role: FlagshipRole, latest: Bool, chapter: SpaceRelationship.Chapter? = nil) -> some View {
        let progress = RemoteSpaceEpisodeProgressStore.load(
            account: account, role: role, summary: summary)
        let invitation = progress == nil
            ? pilot.invitation(chapter, companion: companion, account: account, zh: zh) : nil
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
                        .lineLimit(chapter == nil ? 2 : 4)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier(role.screenID + ".remoteEpisode." + summary.episodeId)

            if inChat, let chapter {
                Button(zh ? "以后再说" : "Maybe later") {
                    pilot.updateLine(account: account) { $0.decline(chapter) }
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
