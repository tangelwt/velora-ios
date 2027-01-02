@preconcurrency import BackgroundTasks
import UIKit
import ChatXCore
import ChatXNetworking

/// One public download queue per network policy. The system owns the file
/// transfers while the app is suspended and may reconnect them after relaunch.
@MainActor
final class SpaceBackgroundDownloads {
    static let shared = SpaceBackgroundDownloads()
    private static let refreshID = "black.velora.app.space.refresh"
    private static let picturesID = "black.velora.app.space.pictures"
    private static let mediaID = "black.velora.app.space.media"
    private let delegate = SpaceDownloadDelegate()
    private lazy var pictures = session(Self.picturesID, cellular: true)
    private lazy var media = session(Self.mediaID, cellular: false)
    private var completions: [String: () -> Void] = [:]
    private var generation: [FlagshipRole: UUID] = [:]
    private var lastSweep: Date?

    static var allowed: Bool {
        AgeGate.isConfirmed && ThirdPartyAIConsent.isConfirmed && SpaceControlCenter.shared.settings.downloadsEnabled
    }

    func cancelQueued() async {
        generation.removeAll()
        let first = await transfers(in: pictures)
        let others = await transfers(in: media)
        guard !Self.allowed else { return }
        for task in first + others { task.cancel() }
    }

    private func session(_ id: String, cellular: Bool) -> URLSession {
        let config = URLSessionConfiguration.background(withIdentifier: id)
        config.sessionSendsLaunchEvents = true
        config.allowsCellularAccess = cellular
        config.allowsExpensiveNetworkAccess = cellular
        config.allowsConstrainedNetworkAccess = false
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.httpMaximumConnectionsPerHost = 2
        config.timeoutIntervalForResource = 24 * 3600
        return URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
    }

    private func transfers(in session: URLSession) async -> [URLSessionTask] {
        await withCheckedContinuation { continuation in
            session.getAllTasks { continuation.resume(returning: $0) }
        }
    }

    func reconnect(_ id: String, completion: @escaping () -> Void) {
        guard id == Self.picturesID || id == Self.mediaID else { completion(); return }
        completions[id] = completion
        _ = id == Self.picturesID ? pictures : media
    }

    func finishedEvents(_ id: String) {
        completions.removeValue(forKey: id)?()
    }

    func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.refreshID, using: .main) { task in
            MainActor.assumeIsolated {
                let coordinator = SpaceBackgroundDownloads.shared
                coordinator.schedule()
                let work = Task { @MainActor in
                    _ = await coordinator.refresh()
                    task.setTaskCompleted(success: !Task.isCancelled)
                }
                task.expirationHandler = { work.cancel() }
            }
        }
    }

    func schedule() {
        guard Self.allowed else { return }
        let request = BGAppRefreshTaskRequest(identifier: Self.refreshID)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 6 * 3600)
        try? BGTaskScheduler.shared.submit(request)
    }

    /// Silent pushes carry no episode or user details. Resolve all three
    /// recommendations locally, including for devices without push delivery.
    func refresh(onlyMissing: Bool = false) async -> Bool {
        await SpaceControlCenter.shared.refresh()
        guard Self.allowed, !ProcessInfo.processInfo.isLowPowerModeEnabled else { return false }
        let account = AccountLocalCache.localNamespaceID
        return await withTaskGroup(of: Bool.self) { group in
            for role in FlagshipRole.allCases {
                if onlyMissing && generation[role] != nil { continue }
                group.addTask {
                    guard let items = try? await SpaceEpisodeService.shared.allEpisodes(role: role),
                          !Task.isCancelled else { return false }
                    return await self.enqueue(role: role, account: account, items: items)
                }
            }
            var changed = false
            for await result in group where result { changed = true }
            return changed
        }
    }

    /// Also called from the home page with the list it already fetched.
    @discardableResult
    func enqueue(role: FlagshipRole, account: String, items: [SpaceEpisodeSummary]) async -> Bool {
        guard Self.allowed, !Task.isCancelled, AccountLocalCache.isStillCurrent(account),
              !ProcessInfo.processInfo.isLowPowerModeEnabled else { return false }
        let token = UUID()
        generation[role] = token
        let service = SpaceEpisodeService.shared
        if lastSweep.map({ Date().timeIntervalSince($0) > 6 * 3600 }) ?? true {
            lastSweep = Date()
            await service.removeExpiredMedia()
        }
        guard !Task.isCancelled, generation[role] == token,
              AccountLocalCache.isStillCurrent(account) else { return false }
        let pilot = SharedStoryPilot.shared
        let shelf = pilot.series(role: role, account: account, published: items, anticipatingOpening: true)
        let pro = account != AccountLocalCache.guestLocalID && AppEntitlements.shared.tier == .pro
        var plans: [SpaceEpisodeService.BackgroundAsset] = []
        if let next = shelf.next(hasPro: pro, preferredID: SpaceControlCenter.shared.settings.pick(role)?.episodeId) {
            let saved = RemoteSpaceEpisodeProgressStore.load(account: account, role: role, summary: next.summary)
            let checkpoint = next.summary.layout.resume && saved?.isCompleted == false ? saved?.nodeId : nil
            do {
                plans = try await service.backgroundAssets(for: next.summary, checkpoint: checkpoint)
            } catch {
                if generation[role] == token { generation[role] = nil }
                return false
            }
        }
        let first = await transfers(in: pictures)
        let others = await transfers(in: media)
        guard !Task.isCancelled, Self.allowed, AccountLocalCache.isStillCurrent(account),
              generation[role] == token else { return false }
        var pending = Set(plans.map(\.url))
        for task in first + others {
            guard let previous = SpaceDownloadDelegate.asset(task), previous.role == role.rawValue else { continue }
            if let same = plans.first(where: { $0.url == previous.url && $0.digest == previous.digest }),
               same.entryPicture == previous.entryPicture, same.preview == previous.preview,
               task.state == .running, pending.remove(previous.url) != nil { continue }
            task.cancel()
        }
        var queued = false
        for item in plans where pending.contains(item.url) {
            guard let metadata = try? JSONEncoder().encode(item) else { continue }
            let task = (item.entryPicture ? pictures : media).downloadTask(with: item.url)
            task.taskDescription = String(decoding: metadata, as: UTF8.self)
            task.priority = item.entryPicture ? URLSessionTask.highPriority : URLSessionTask.lowPriority
            task.resume()
            queued = true
        }
        return queued
    }
}

private final class SpaceDownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let imports = DispatchGroup()

    static func asset(_ task: URLSessionTask) -> SpaceEpisodeService.BackgroundAsset? {
        guard let metadata = task.taskDescription else { return nil }
        return try? JSONDecoder().decode(SpaceEpisodeService.BackgroundAsset.self, from: Data(metadata.utf8))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        if totalBytesWritten > 32 * 1024 * 1024 { downloadTask.cancel() }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        guard let item = Self.asset(downloadTask),
              let response = downloadTask.response as? HTTPURLResponse else { return }
        // URLSession removes location as soon as this callback returns.
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        do { try FileManager.default.moveItem(at: location, to: file) } catch { return }
        imports.enter()
        Task(priority: .utility) {
            defer {
                try? FileManager.default.removeItem(at: file)
                self.imports.leave()
            }
            guard await SpaceBackgroundDownloads.allowed else { return }
            try? await SpaceEpisodeService.shared.acceptBackgroundAsset(item, file: file, response: response)
        }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        guard let id = session.configuration.identifier else { return }
        imports.notify(queue: .main) {
            MainActor.assumeIsolated { SpaceBackgroundDownloads.shared.finishedEvents(id) }
        }
    }
}
