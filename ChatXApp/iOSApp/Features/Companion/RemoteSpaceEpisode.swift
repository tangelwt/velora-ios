import AVFoundation
import Network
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
/// Build the player from verified local paths without waiting on network
/// assets. The portrait acknowledges the actual scene after it fades in.
@MainActor
final class PreparedRemoteEpisode {
    let episode: SpaceEpisode
    let act: StorySpaceAct
    /// Package sound effects by moment ("enter"/"choice"/"tap"/
    /// "knock"), as local file paths. A moment whose file has not
    /// landed yet keeps the bundled sound for that entry.
    let sfxReferences: [String: String]
    private let player = RemoteVoicePlayer()
    private var prefetchTask: Task<Void, Never>?
    private var prefetchGate = PrefetchGate()

    /// Assets larger than this are not downloaded at all; their slot
    /// stays empty rather than streaming unverified bytes.
    private static let maxAssetBytes: Int64 = 32 * 1024 * 1024

    // A foreground request for a clip or scene can join its prefetch.
    private var downloads: [String: Task<URL?, Never>] = [:]

    private init(episode: SpaceEpisode, act: StorySpaceAct,
                 sfxReferences: [String: String]) {
        self.episode = episode
        self.act = act
        self.sfxReferences = sfxReferences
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
        let firstPicture = (initialNodeId.flatMap { episode.node($0) } ?? episode.startNode)?.backgroundAssetId
        let files = episode.assets.filter { $0.id != episode.mix?.musicAssetId && downloadable($0) }
        let paths = await service.playbackPaths(episode: episode, assets: files, firstPicture: firstPicture)
        func reference(_ assetId: String?) -> String? {
            guard let assetId else { return nil }
            return paths[assetId]
        }

        let entryIDs = episode.entryAssetIDs(nodeId: initialNodeId)
        var sfx: [String: String] = [:]
        for (moment, assetId) in episode.mix?.sfx?.byMoment ?? [:] {
            if let path = paths[assetId] { sfx[moment] = path }
        }

        let prepared = PreparedRemoteEpisode(
            episode: episode,
            act: episode.makeAct(assetReference: reference),
            sfxReferences: sfx)
        // Cancelled while loading (the host was dismissed): never
        // start a background prefetch nobody is left to cancel.
        if !Task.isCancelled {
            prepared.startBackgroundPrefetch(entryIDs: entryIDs)
        }
        return prepared
    }

    private func fetch(_ asset: SpaceEpisode.Asset, forPlayback: Bool = false) async -> URL? {
        guard !Task.isCancelled else { return nil }
        let existing = downloads[asset.id]
        let task = existing ?? Task { [episode] in
            try? await SpaceEpisodeService.shared.downloadAsset(episode: episode, asset: asset)
        }
        downloads[asset.id] = task
        defer { if existing == nil { downloads[asset.id] = nil } }
        // A voice timeout must also stop a joined transfer or the player
        // could stay locked waiting for the next download attempt.
        // Cancelling picture warmup, however, must leave the scene loading.
        if forPlayback {
            return await withTaskCancellationHandler {
                await task.value
            } onCancel: {
                task.cancel()
            }
        }
        return await task.value
    }

    /// Start with the current scene. Refill each free slot without waiting
    /// for the slowest download in a batch.
    func startBackgroundPrefetch(entryIDs: [String]) {
        guard SpaceBackgroundDownloads.allowed, prefetchGate.mayStart(taskIsCancelled: Task.isCancelled) else { return }
        prefetchTask?.cancel()
        let rest = episode.backgroundPrefetchAssetIDs(entryIDs: entryIDs)
            .compactMap { episode.asset($0) }
            .filter { $0.id != episode.mix?.musicAssetId && Self.downloadable($0) }
        guard !rest.isEmpty else { return }
        prefetchTask = Task(priority: .utility) { [weak self] in
            await withTaskGroup(of: Void.self) { group in
                for (index, asset) in rest.enumerated() {
                    if index >= 4 { await group.next() }
                    guard !Task.isCancelled, SpaceBackgroundDownloads.allowed else { return }
                    group.addTask { [weak self] in
                        _ = await self?.fetch(asset)
                    }
                }
            }
        }
    }

    func cancelPrefetch() {
        prefetchGate.cancel()
        prefetchTask?.cancel()
        prefetchTask = nil
        for task in downloads.values { task.cancel() }
    }

    /// Fixed lines only. Ready clips download (or reuse the verified
    /// cache) and play; a known line whose clip is pending, failed
    /// verification or could not be fetched returns false so the
    /// player holds the subtitle for a readable dwell instead of
    /// flashing past it.
    func speak(nodeID: String, optionID: String?) async -> Bool {
        guard episode.effectiveAutoVoice else { return false }
        let assets = episode.playbackAssets(nodeID: nodeID, optionID: optionID)
        guard !assets.isEmpty, assets.allSatisfy(Self.downloadable) else { return false }
        var urls: [URL] = []
        for asset in assets {
            if Task.isCancelled { return false }
            guard let file = await fetch(asset, forPlayback: true), !Task.isCancelled else { return false }
            urls.append(file)
        }
        return await player.play(urls)
    }

    // Prioritize the selected path while its reply plays. Only the service
    // may write to these paths, after checking the size and digest.
    func preparePicture(nodeID: String) async {
        guard let node = episode.node(nodeID),
              let asset = episode.asset(node.backgroundAssetId), Self.downloadable(asset),
              !Task.isCancelled else { return }
        _ = await fetch(asset)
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
            return memoryID(seed: SpaceEpisodeProgress.memorySeed(
                account: account, role: role, episodeId: episode.episodeId,
                version: episode.version, purpose: purpose))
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

    static func memoryID(seed: String) -> UUID {
        let digest = SHA256.hash(data: Data(seed.utf8))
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
    var hasPro = false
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
            if SpaceControlCenter.shared.settings.episodesEnabled, let role = companion.flagship, !summaries.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(summaries) { summary in
                        if let chapter = SpaceRelationship.Chapter(role: role, episodeID: summary.episodeId) {
                            if pilot.visible(chapter, account: account, chat: false) {
                                row(summary, role: role, latest: true, chapter: chapter)
                            }
                        } else {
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
        .task(id: "\(account)-\(companion.id)-\(tick)-\(SpaceControlCenter.shared.catalogueKey)") { await load() }
        .onChange(of: spacePresented) { _, presented in
            if !presented { tick += 1 }
        }
    }

    private func load() async {
        guard SpaceControlCenter.shared.settings.episodesEnabled, let role = companion.flagship else { return }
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
                    if summary.locked(hasPro: hasPro) {
                        SpaceReleaseLabel(summary: summary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier(role.screenID + ".remoteEpisode." + summary.episodeId)

            if let progress {
                VStack(spacing: 6) {
                    Image(systemName: progress.isCompleted
                          ? "checkmark.circle.fill" : "play.circle")
                        .accessibilityLabel(progress.isCompleted
                            ? (String(localized: "Completed"))
                            : (String(localized: "In progress")))
                    Button {
                        RemoteSpaceEpisodeProgressStore.reset(
                            account: account, role: role, summary: summary)
                        tick += 1
                    } label: {
                        Image(systemName: "arrow.counterclockwise")
                    }
                    .accessibilityLabel(String(localized: "Restart episode"))
                }
                .buttonStyle(.plain)
            }
        }
    }
}

extension SpaceEpisodeSummary {
    func releaseText(now: Date) -> String {
        guard let release = spaceAccess?.releaseDate else {
            return String(localized: "Pro exclusive")
        }
        let days = max(0, Int(ceil(release.timeIntervalSince(now) / 86_400)))
        if days == 0 { return String(localized: "Available now") }
        return days == 1 ? String(localized: "Available in 1 day")
            : String(localized: "Available in \(days) days")
    }
}

private struct SpaceReleaseLabel: View {
    let summary: SpaceEpisodeSummary

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { tick in
            VStack(alignment: .leading, spacing: 3) {
                Text(summary.releaseText(now: tick.date)).font(.footnote.bold())
                if summary.locked(hasPro: false, at: tick.date) {
                    Label(String(localized: "Unlock now with Pro"), systemImage: "lock.fill")
                        .font(.caption)
                }
            }
        }
    }
}

// MARK: - Continuing stories

/// Picks are resolved on sheet dismissal, before handing control to the root presenter.
struct SpaceSeriesLink {
    let account: String
    let current: String?
    var hasPro = false
    let select: @MainActor (SpaceEpisodeSummary?) -> Void
}

@MainActor @Observable
final class SpaceDirectory {
    var showing = false
    private(set) var shelf: SpaceSeries?
    private(set) var failed = false
    private var selection: SpaceEpisodeSummary?
    private var choseOpening = false
    private var request = UUID()
    private var lastCatalogue: (account: String, role: FlagshipRole, items: [SpaceEpisodeSummary])?

    /// Re-read progress on dismissal before the network refresh. Only reuse
    /// this page's own successful catalogue for the same role and account.
    func refreshProgress(role: FlagshipRole, account: String) {
        guard let lastCatalogue, lastCatalogue.account == account, lastCatalogue.role == role,
              AccountLocalCache.isStillCurrent(account) else { return }
        shelf = SharedStoryPilot.shared.series(role: role, account: account, published: lastCatalogue.items)
    }

    func invalidate(forgetCatalogue: Bool = false) {
        if forgetCatalogue { lastCatalogue = nil }
        request = UUID()
        shelf = nil
        failed = false
    }

    func prime(role: FlagshipRole, account: String) async {
        guard SpaceControlCenter.shared.settings.episodesEnabled else { return }
        let token = request
        guard let cached = await SpaceEpisodeService.shared.cachedEpisodes(role: role),
              !Task.isCancelled, request == token, AccountLocalCache.isStillCurrent(account) else { return }
        display(cached, role: role, account: account)
    }

    func load(role: FlagshipRole, account: String) async {
        guard SpaceControlCenter.shared.settings.episodesEnabled else { invalidate(); return }
        guard AccountLocalCache.isStillCurrent(account) else { return }
        let token = UUID()
        request = token
        failed = false
        if let lastCatalogue, lastCatalogue.account != account || lastCatalogue.role != role {
            self.lastCatalogue = nil
            shelf = nil
        }
        let service = SpaceEpisodeService.shared
        await prime(role: role, account: account)
        guard !Task.isCancelled, request == token, AccountLocalCache.isStillCurrent(account) else { return }
        do {
            let updated = try await service.allEpisodes(role: role)
            guard !Task.isCancelled, request == token, AccountLocalCache.isStillCurrent(account) else { return }
            display(updated, role: role, account: account)
        } catch {
            guard !Task.isCancelled, request == token, AccountLocalCache.isStillCurrent(account) else { return }
            if case SpaceEpisodeServiceError.unpublished(_) = error {
                lastCatalogue = nil
                shelf = nil
            }
            failed = shelf == nil
        }
    }

    private func display(_ items: [SpaceEpisodeSummary], role: FlagshipRole, account: String) {
        lastCatalogue = (account, role, items)
        shelf = SharedStoryPilot.shared.series(role: role, account: account, published: items)
    }

    func prefetchNext(role: FlagshipRole, account: String) async {
        guard let lastCatalogue, lastCatalogue.account == account, lastCatalogue.role == role else { return }
        await SpaceBackgroundDownloads.shared.enqueue(role: role, account: account, items: lastCatalogue.items)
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
                    if SpaceControlCenter.shared.settings.episodesEnabled, let shelf = directory.shelf {
                        ForEach(shelf.episodes) { item in
                            row(item.summary.title.text(chinese: zh), summary: item.summary,
                                done: item.status == .finished, reading: item.status != .unread)
                        }
                    }
                    if SpaceControlCenter.shared.settings.episodesEnabled && directory.failed {
                        Text(String(localized: "Couldn’t update stories. Pull to retry."))
                            .foregroundStyle(.secondary)
                    }
                } header: {
                    Text(String(localized: "Ongoing series"))
                } footer: {
                    Text(String(localized: "Tap her banner in Companions to pick up where you left off. New stories appear here too."))
                }
            }
            .navigationTitle(String(localized: "Stories"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "Close")) { directory.showing = false }
                }
            }
            .refreshable { await directory.load(role: role, account: link.account) }
            .task(id: SpaceControlCenter.shared.catalogueKey) {
                await directory.load(role: role, account: link.account)
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func row(_ title: String, summary: SpaceEpisodeSummary?, done: Bool, reading: Bool = false) -> some View {
        let current = inPlayer && link.current == summary?.episodeId
        let started = summary == nil ? SharedStoryPilot.shared.openingStarted(role, account: link.account) : reading
        let label = current ? (String(localized: "Current")) : done ? (String(localized: "Finished"))
            : started ? (String(localized: "Resume")) : (String(localized: "Unread"))
        return Button {
            if current { directory.showing = false }
            else { directory.choose(summary) }
        } label: {
            HStack {
                if let summary, summary.locked(hasPro: link.hasPro) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(title).multilineTextAlignment(.leading)
                        Text(summary.invitation.text(chinese: zh))
                            .font(.footnote).foregroundStyle(.secondary).lineLimit(2)
                        SpaceReleaseLabel(summary: summary)
                    }
                    Spacer()
                } else {
                    Image(systemName: done ? "checkmark.circle" : "play.circle")
                    Text(title).foregroundStyle(.primary).multilineTextAlignment(.leading)
                    Spacer()
                    Text(label).font(.caption).foregroundStyle(.secondary)
                }
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

extension PreparedRemoteEpisode {
    /// Prepare only the recommended episode. Use the opening on the banner
    /// and the saved question for playback. No progress changes or playback.
    static func banner(_ episode: SpaceEpisode, coverNodeID: String? = nil) async throws -> UIImage? {
        if let coverNodeID, let node = episode.node(coverNodeID), node.stage != "ending",
           let image = episode.asset(node.backgroundAssetId), image.kind == "image", downloadable(image),
           let url = try? await SpaceEpisodeService.shared.downloadAsset(episode: episode, asset: image),
           let cover = await PublicAvatarImageCache.shared.portrait(for: url) {
            return cover
        }
        try Task.checkCancellation()
        guard let asset = episode.asset(episode.startNode?.backgroundAssetId),
              downloadable(asset) else { return nil }
        let url = try await SpaceEpisodeService.shared.downloadAsset(episode: episode, asset: asset)
        try Task.checkCancellation()
        return await PublicAvatarImageCache.shared.portrait(for: url)
    }

    static func warmEntry(_ episode: SpaceEpisode, checkpoint: String?) async throws {
        guard SpaceBackgroundDownloads.allowed else { return }
        guard let node = checkpoint.flatMap({ episode.node($0) }) ?? episode.startNode else { return }
        let service = SpaceEpisodeService.shared
        if node.backgroundAssetId != episode.startNode?.backgroundAssetId,
           let picture = episode.asset(node.backgroundAssetId), downloadable(picture) {
            try Task.checkCancellation()
            let file = try await service.downloadAsset(episode: episode, asset: picture)
            _ = await PublicAvatarImageCache.shared.portrait(for: file)
        }
        // The system Wi-Fi queue warms remote voice clips. Foreground
        // playback can still fetch any requested clip immediately.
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
    private static var monitor: NWPathMonitor?
    private static var work: Task<Void, Never>?

    static func stop() {
        monitor?.cancel()
        monitor = nil
        work?.cancel()
        work = nil
    }

    static func start() {
        guard monitor == nil, SpaceBackgroundDownloads.allowed else { return }
        let pathMonitor = NWPathMonitor()
        monitor = pathMonitor
        pathMonitor.pathUpdateHandler = { path in
            let unmetered = path.status == .satisfied && !path.isExpensive && !path.isConstrained
                && !path.usesInterfaceType(.cellular)
            Task { @MainActor in
                guard unmetered, SpaceBackgroundDownloads.allowed,
                      !ProcessInfo.processInfo.isLowPowerModeEnabled else {
                    work?.cancel()
                    work = nil
                    return
                }
                guard work == nil else { return }
                work = Task(priority: .utility) { await run() }
            }
        }
        pathMonitor.start(queue: DispatchQueue(label: "black.velora.space.opening"))
    }

    static func run() async {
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
            // The English recording is shared by all subtitle languages.
            var seen = Set<String>()
            var lines: [String] = []
            for node in act.nodes {
                for copy in node.lines + node.options.compactMap(\.reply) {
                    lines.append(copy.en)
                }
                lines.append(node.spokenText(chinese: false))
                for reply in act.nodes.flatMap(\.options)
                    .filter({ $0.next == node.id })
                    .compactMap({ $0.reply?.en }) {
                    lines.append(node.spokenText(chinese: false, previousReply: reply))
                }
            }
            if let stay = StorySpaceAct.stayEnding(role: role, chinese: false) {
                lines += stay
                lines.append(stay.joined(separator: "\n"))
            }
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
