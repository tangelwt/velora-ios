import AVFoundation
import CryptoKit
import SwiftData
import Observation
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
    private var prefetchGate = PrefetchGate()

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

    /// Only assets that declare both a SHA-256 and a size within
    /// the cap are fetched; anything else stays an empty slot
    /// rather than unverified or unbounded bytes.
    private static func downloadable(_ asset: SpaceEpisode.Asset) -> Bool {
        SpaceEpisode.declaresSHA256(asset)
            && (asset.bytes ?? 0) > 0
            && (asset.bytes ?? 0) <= maxAssetBytes
    }

    static func prepare(_ episode: SpaceEpisode,
                        initialNodeId: String?) async -> PreparedRemoteEpisode {
        let service = SpaceEpisodeService.shared
        // Deterministic verified-file paths for every downloadable
        // declared asset, whether or not it has landed yet.
        var paths: [String: String] = [:]
        for asset in episode.assets where downloadable(asset) {
            // Expired downloads are deleted before their path is
            // referenced, so the player cannot show stale bytes
            // while the re-download is still in flight.
            await service.pruneExpiredAsset(episode: episode, asset: asset)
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
        // Cancelled while loading (the host was dismissed): never
        // start a background prefetch nobody is left to cancel.
        if !Task.isCancelled {
            prepared.startBackgroundPrefetch(entryIDs: entryIDs)
        }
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

    /// Entry assets first (retrying any whose entry wait timed out;
    /// landed ones are cache hits), then the remaining package
    /// assets in scene order, four at a time. Cancelled when the
    /// space closes or the account changes; a cancelled prefetch
    /// simply leaves later scenes to download on demand (voice) or
    /// show the avatar until re-entry (pictures).
    func startBackgroundPrefetch(entryIDs: [String]) {
        guard prefetchGate.mayStart(taskIsCancelled: Task.isCancelled) else { return }
        prefetchTask?.cancel()
        let rest = episode.backgroundPrefetchAssetIDs(entryIDs: entryIDs)
            .compactMap { episode.asset($0) }
            .filter(Self.downloadable)
        guard !rest.isEmpty else { return }
        let package = self.episode
        prefetchTask = Task(priority: .utility) {
            let service = SpaceEpisodeService.shared
            for chunk in stride(from: 0, to: rest.count, by: 4) {
                if Task.isCancelled { return }
                let slice = Array(rest[chunk..<min(chunk + 4, rest.count)])
                await withTaskGroup(of: Void.self) { group in
                    for asset in slice {
                        group.addTask {
                            _ = try? await service.downloadAsset(
                                episode: package, asset: asset)
                        }
                    }
                }
            }
        }
    }

    func cancelPrefetch() {
        prefetchGate.cancel()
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

/// Writes an episode's completion memory into the same store the
/// bundled acts use, under deterministic ids so replays never
/// duplicate a memory. One layer only, like the bundled acts: the
/// choice summary plus the date, written together on completion.
/// Per-question records are never written, and completing a replay
/// clears legacy per-question records (and, when the new run saved
/// nothing, the previous summary/date) before writing the new ones,
/// so a changed answer cannot leave the old one remembered. An
/// all-do-not-save completion writes nothing at all, date included.
/// The full record also stays in the progress save, so nothing is
/// lost if this fails.
@MainActor
enum RemoteSpaceEpisodeMemory {
    @discardableResult
    static func write(episode: SpaceEpisode, companion: CompanionProfile,
                      account: String, progress: SpaceEpisodeProgress, chinese: Bool) -> UUID? {
        guard AccountLocalCache.isStillCurrent(account),
              let role = episode.flagshipRole,
              let namespace = AccountLocalCache.memoryNamespace(for: companion) else { return nil }
        let plan = SpaceEpisodeMemoryPlan.plan(
            episode: episode, progress: progress, chinese: chinese,
            day: progress.completedAt.map(day))
        guard !plan.entries.isEmpty || !plan.legacyPurposes.isEmpty
                || !plan.clearedPurposes.isEmpty else { return nil }
        let keyChapter = SpaceRelationship.Chapter(role: role, episodeID: episode.episodeId) == .key
        let keyID = keyChapter ? SharedStoryPilot.shared.keyID(account) : nil
        func id(_ purpose: String) -> UUID {
            // Use the same single summary for the memory manager and callbacks.
            // Replays and guest sign-in must not create a second key fact.
            if let keyID, purpose == "choiceSubject" { return keyID }
            return memoryID(account: account, role: role, episode: episode, purpose: purpose)
        }
        let context = PersistenceController.shared.mainContext
        do {
            // Clear stale records first, then write the new layer.
            // Legacy per-question ids are remembered as deleted;
            // summary/date cleared by a do-not-save run are not, so
            // a later saving replay can write them again.
            for (purposes, remember) in [(plan.legacyPurposes, true),
                                         (plan.clearedPurposes, false)] {
                var stale: [StoredMemoryItem] = []
                for purpose in purposes {
                    let staleID = id(purpose)
                    let query = FetchDescriptor<StoredMemoryItem>(
                        predicate: #Predicate { $0.id == staleID })
                    if let existing = try context.fetch(query).first,
                       existing.namespace == namespace, !existing.pendingDeletion {
                        stale.append(existing)
                    }
                }
                if !stale.isEmpty {
                    try CompanionMemorySync.shared.stage(
                        stale, for: companion.id, deleting: true,
                        rememberDeleted: remember)
                }
            }
            var items: [StoredMemoryItem] = []
            var keyReference: UUID?
            for entry in plan.entries {
                guard let memory = CompanionMemory(
                    kind: entry.kind, subject: sanitized(entry.subject),
                    value: sanitizedValue(entry.value)) else { continue }
                let entryID = id(entry.purpose)
                guard !CompanionMemorySync.shared.wasDeleted(entryID, namespace: namespace)
                else { continue }
                let query = FetchDescriptor<StoredMemoryItem>(
                    predicate: #Predicate { $0.id == entryID })
                if let existing = try context.fetch(query).first {
                    guard existing.namespace == namespace else { continue }
                    // A row pending deletion that was not remembered
                    // as deleted was cleared by a do-not-save run,
                    // not by the user: this saving run revives it.
                    existing.pendingDeletion = false
                    existing.text = memory.storedText
                    existing.updatedAt = .now
                    existing.source = "user"
                    items.append(existing)
                } else {
                    let item = StoredMemoryItem(id: entryID, text: memory.storedText,
                                                namespace: namespace, source: "user")
                    context.insert(item)
                    items.append(item)
                }
                if keyChapter, entry.purpose == "choiceSubject", progress.keyPlace(in: memory) != nil {
                    keyReference = entryID
                }
            }
            if !items.isEmpty {
                try CompanionMemorySync.shared.stage(items, for: companion.id)
            }
            return keyReference
        } catch {
            context.rollback()
            return nil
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
/// bundled space entry. The list endpoint returns summaries only;
/// selecting one hands the summary to the root presenter (the same
/// `openSpace` path as the bundled space), which fetches the full
/// package before playing. Renders nothing until summaries arrive,
/// and nothing at all when the network or the catalogue is empty —
/// the bundled space stays the only entry, no blocking error.
struct RemoteSpaceEpisodeSection: View {
    let companion: CompanionProfile
    let account: String
    var bottomPadding: CGFloat = 0
    var inChat = false
    @State private var pilot = SharedStoryPilot.shared
    /// Whether the root presenter is currently showing a space;
    /// when it closes, the list reloads (progress, unpublishing).
    let spacePresented: Bool
    let open: (SpaceEpisodeSummary, String) -> Void

    @State private var summaries: [SpaceEpisodeSummary] = []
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
        // the list instead of showing the stale row. The episode
        // itself is presented by the root StorySpacePresenter, not
        // by this section, so an entry refresh cannot dismiss it.
        .task(id: "\(account)-\(companion.id)-\(tick)") { await load() }
        .onChange(of: spacePresented) { _, presented in
            if !presented { tick += 1 }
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
        let chosen = SpaceRelationship.Chapter.preferredIDs(role: role, ids: fetched.map(\.episodeId))
        summaries = fetched.filter { chosen.contains($0.episodeId) }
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
                open(summary, account)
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

// MARK: - Continuing stories

/// Picks are resolved on sheet dismissal, before handing control to the root presenter.
struct SpaceSeriesLink {
    let account: String
    let current: String?
    let select: @MainActor (SpaceEpisodeSummary?) -> Void
}

@MainActor @Observable
final class SpaceDirectory {
    var showing = false
    private(set) var shelf: SpaceSeries?
    private(set) var failed = false
    private(set) var loading = false
    private var selection: SpaceEpisodeSummary?
    private var choseOpening = false
    private var request = UUID()

    func invalidate() {
        request = UUID()
        shelf = nil
        failed = false
        loading = false
    }

    func load(role: FlagshipRole, account: String) async {
        guard AccountLocalCache.isStillCurrent(account) else { return }
        let token = UUID()
        request = token
        loading = true
        failed = false
        defer { if request == token { loading = false } }
        let published = try? await SpaceEpisodeService.shared.allEpisodes(role: role)
        guard !Task.isCancelled, request == token, AccountLocalCache.isStillCurrent(account) else { return }
        failed = published == nil
        shelf = SharedStoryPilot.shared.series(role: role, account: account, published: published ?? [])
    }

    func choose(_ summary: SpaceEpisodeSummary?) {
        selection = summary
        choseOpening = summary == nil
        showing = false
    }

    func dismissed(_ link: SpaceSeriesLink) {
        defer { selection = nil; choseOpening = false }
        guard (selection != nil || choseOpening), AccountLocalCache.isStillCurrent(link.account) else { return }
        link.select(selection)
    }
}

struct SpaceDirectorySheet: View {
    let directory: SpaceDirectory
    let role: FlagshipRole
    let link: SpaceSeriesLink
    let inPlayer: Bool
    @Environment(\.locale) private var locale
    private var zh: Bool { locale.language.languageCode?.identifier == "zh" }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    row(role.script.title, summary: nil, done: SharedStoryPilot.shared.hasFinished(role, account: link.account))
                    if let shelf = directory.shelf {
                        ForEach(shelf.episodes) { item in
                            row(item.summary.title.text(chinese: zh), summary: item.summary,
                                done: item.status == .finished, reading: item.status != .unread)
                        }
                    }
                    if directory.loading {
                        ProgressView().frame(maxWidth: .infinity)
                    } else if directory.failed {
                        Text(zh ? "暂时无法更新目录，下拉重试。" : "Couldn’t update stories. Pull to retry.")
                            .foregroundStyle(.secondary)
                    }
                } header: {
                    Text(zh ? "持续更新" : "Ongoing series")
                } footer: {
                    Text(zh ? "下次从伙伴页点她的大图，就能接着看。新故事也会出现在这里。"
                            : "Tap her banner in Companions to pick up where you left off. New stories appear here too.")
                }
            }
            .navigationTitle(zh ? "故事目录" : "Stories")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(zh ? "关闭" : "Close") { directory.showing = false }
                }
            }
            .refreshable { await directory.load(role: role, account: link.account) }
            .task { await directory.load(role: role, account: link.account) }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func row(_ title: String, summary: SpaceEpisodeSummary?, done: Bool, reading: Bool = false) -> some View {
        let current = inPlayer && link.current == summary?.episodeId
        let started = summary == nil ? SharedStoryPilot.shared.openingStarted(role, account: link.account) : reading
        let label = current ? (zh ? "当前" : "Here") : done ? (zh ? "已看完" : "Finished")
            : started ? (zh ? "继续" : "Resume") : (zh ? "未读" : "Unread")
        return Button {
            if current { directory.showing = false }
            else { directory.choose(summary) }
        } label: {
            HStack {
                Image(systemName: done ? "checkmark.circle" : "play.circle")
                Text(title).foregroundStyle(.primary).multilineTextAlignment(.leading)
                Spacer()
                Text(label).font(.caption).foregroundStyle(.secondary)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

extension PreparedRemoteEpisode {
    /// No voice, progress mutation or analytics during banner display.
    static func banner(_ summary: SpaceEpisodeSummary) async throws -> UIImage? {
        let service = SpaceEpisodeService.shared
        let episode = try await service.episode(id: summary.episodeId, version: summary.version)
        guard !Task.isCancelled, episode.episodeId == summary.episodeId,
              episode.version == summary.version, episode.flagshipRole == summary.flagshipRole,
              let asset = episode.asset(episode.startNode?.backgroundAssetId), downloadable(asset)
        else { return nil }
        let url = try await service.downloadAsset(episode: episode, asset: asset)
        try Task.checkCancellation()
        return await PublicAvatarImageCache.shared.portrait(for: url)
    }
}

// MARK: - Bundled space voice disk cache + launch prefetch

/// Fixed bundled-act lines, cached on disk (owner 2026-12-31: opening
/// the app caches the spaces to the phone; entering a space must not
/// wait on a download). Keyed by role + line hash only — the audio is
/// the same for every account, so nothing user-specific is stored and
/// account switches cannot cross-contaminate. A hit never touches the
/// network; a miss fetches once, writes the file, and replays from
/// disk from then on. Failures stay silent and retry next launch.
@MainActor
enum BundledSpaceVoiceCache {
    private static var memory: [String: Data] = [:]
    private static var pending: [String: Task<Data?, Never>] = [:]

    private static var directory: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("velora-space-voice", isDirectory: true)
    }

    static func fileURL(role: String, text: String) -> URL? {
        let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty, let directory else { return nil }
        let digest = SHA256.hash(data: Data("\(role)\n\(line)".utf8))
            .map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent("\(role)-\(digest).mp3")
    }

    static func isCached(role: String, text: String) -> Bool {
        guard let url = fileURL(role: role, text: text) else { return false }
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int
        return (size ?? 0) > 100
    }

    static func data(role: String, text: String) async -> Data? {
        let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty, let url = fileURL(role: role, text: line) else { return nil }
        let key = url.lastPathComponent
        if let cached = memory[key] { return cached }
        if let pending = pending[key] { return await pending.value }
        let task = Task<Data?, Never> {
            if let disk = try? Data(contentsOf: url), disk.count > 100 {
                return disk
            }
            guard let fetched = await fetch(role: role, text: line) else { return nil }
            if let directory {
                try? FileManager.default.createDirectory(
                    at: directory, withIntermediateDirectories: true)
            }
            try? fetched.write(to: url, options: .atomic)
            return fetched
        }
        pending[key] = task
        let result = await task.value
        pending[key] = nil
        if let result, !result.isEmpty { memory[key] = result }
        return result
    }

    /// One prepared line from the gateway; does not spend Energy.
    private static func fetch(role: String, text: String) async -> Data? {
        var request = URLRequest(
            url: GatewayBaseURL.current.appendingPathComponent("v1/story-voice"))
        request.timeoutInterval = 15
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let authorization = BackendAuth.authorizationHeader {
            request.setValue(authorization, forHTTPHeaderField: "Authorization")
        }
        request.httpBody = try? JSONSerialization.data(
            withJSONObject: ["role": role, "text": text])
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse,
                  http.statusCode == 200, data.count > 100 else { return nil }
            return data
        } catch {
            return nil
        }
    }
}

/// Launch-time background download of everything the bundled spaces
/// need: every fixed voice line of all three acts plus the remote
/// node/option pictures (Sua/Odette). Bundle references are already
/// on the phone and skipped. Runs at utility priority after the age/
/// consent gates, never blocks launch, and anything that fails is
/// simply retried on the next launch (cache hits are free).
@MainActor
enum BundledSpaceAssetPrefetch {
    private static var started = false

    static func start() {
        guard !started else { return }
        started = true
        Task(priority: .utility) { await run() }
    }

    static func run() async {
        let chinese = Locale.current.language.languageCode?.identifier == "zh"
        for role in FlagshipRole.allCases {
            guard let act = try? StorySpaceAct.load(for: role) else { continue }
            // Pictures first: they are what the eye waits on. Every
            // question's picture must already be on the phone when
            // the question opens — the previous scene's picture must
            // never stand in for it (owner 2026-12-31). Sua/Odette
            // shots are remote: cover all six (node pictures plus
            // the answer shot a free reply can switch to).
            var references: [String] = act.nodes.compactMap(\.background)
            if role != .vivienne {
                for shot in ["arrival", "close", "trust", "meaning", "answer", "tomorrow"] {
                    references.append(
                        "https://www.velora.black/portraits/story/\(role.rawValue)-\(shot).jpg")
                }
            }
            for reference in references {
                guard !Task.isCancelled else { return }
                // bundle: files ship with the app; only https downloads.
                guard let url = StorySpaceAct.secureURL(reference) else { continue }
                _ = await PublicAvatarImageCache.shared.portrait(for: url)
            }
            // Then every fixed line, in the language she will speak
            // plus English (the prepared clips are English; a Chinese
            // line that has no clip just retries next launch).
            var seen = Set<String>()
            var lines: [String] = []
            for node in act.nodes {
                for copy in node.lines + node.options.compactMap(\.reply) {
                    lines.append(copy.text(chinese: chinese))
                    lines.append(copy.en)
                }
            }
            lines += StorySpaceAct.stayEnding(role: role, chinese: chinese) ?? []
            lines += StorySpaceAct.stayEnding(role: role, chinese: false) ?? []
            for line in lines where seen.insert(line).inserted {
                guard !Task.isCancelled else { return }
                if BundledSpaceVoiceCache.isCached(role: role.rawValue, text: line) {
                    continue
                }
                _ = await BundledSpaceVoiceCache.data(role: role.rawValue, text: line)
            }
        }
    }
}
