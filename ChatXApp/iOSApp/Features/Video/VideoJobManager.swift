import Foundation
import SwiftData
import UIKit
import ChatXStorage
import ChatXNetworking
import ChatXIAP

/// App 级别的视频任务管理器。把视频生成任务从 ViewModel 里解耦出来，
/// 让任务在用户切到其他 tab、甚至 App 重启之后都能继续轮询、保存结果。
///
/// 核心保证：**只要 SwiftData 里有 status = queued/processing/pending 的记录，
/// 就一定会有 Task 在轮询它的状态，结果一定会写回 SwiftData**。
///
/// 用户付的钱不会丢，最差也是变成 failed 写进历史记录。
@MainActor
final class VideoJobManager {

    static let shared = VideoJobManager()

    private let context: ModelContext
    private var videoService: any VideoService
    /// 正在轮询的任务（用 record.id 而不是 task_id，因为 task_id 可能还没拿到），
    /// 连同提交它的账号：切换身份后旧账号的任务必须停轮询，不能在新会话下
    /// 重新 submit 或扣本地余额。
    private var activeTasks: [UUID: (accountID: String, task: Task<Void, Never>)] = [:]
    private var didStart = false

    private init(
        context: ModelContext = PersistenceController.shared.mainContext,
        videoService: any VideoService = DependencyContainer.live.videoService
    ) {
        self.context = context
        self.videoService = videoService
    }

    /// App 启动时调用一次。扫描 SwiftData，把所有未完成的任务恢复起来。
    /// 同时注册前台/后台通知，App 回到前台时再扫一次（防止后台任务被系统杀掉）。
    func bootstrap() {
        guard !didStart else { return }
        didStart = true

        NotificationCenter.default.addObserver(
            self, selector: #selector(handleEnterForeground),
            name: UIApplication.didBecomeActiveNotification, object: nil
        )

        scanAndResumeAll()
    }

    @objc private func handleEnterForeground() {
        // App 回到前台后再扫一次，给那些被系统挂起的任务一次重续机会
        scanAndResumeAll()
    }

    /// 扫一遍 SwiftData，给所有 in-flight 的记录开后台轮询任务（去重）。
    func scanAndResumeAll() {
        let account = AccountLocalCache.accountID
        // Stop polling jobs that belong to a previous identity.
        for (recordId, active) in activeTasks where active.accountID != account {
            active.task.cancel()
            activeTasks.removeValue(forKey: recordId)
        }
        guard let account else { return }
        let descriptor = FetchDescriptor<VideoGenerationRecord>(
            predicate: #Predicate { $0.status == "queued" || $0.status == "processing" || $0.status == "pending" },
            sortBy: [SortDescriptor(\.createdAt, order: .forward)]
        )
        let records = ((try? context.fetch(descriptor)) ?? [])
            .filter { $0.accountID == account }
        for record in records {
            startPolling(for: record)
        }
    }

    /// 给一个新提交的任务开轮询（在 ViewModel 提交后调用）。
    func track(record: VideoGenerationRecord) {
        startPolling(for: record)
    }

    // MARK: - Polling lifecycle

    private func startPolling(for record: VideoGenerationRecord) {
        let recordId = record.id
        guard activeTasks[recordId] == nil,
              let account = AccountLocalCache.accountID,
              record.accountID == account else { return }

        let prompt = record.prompt
        let durationSeconds = record.duration
        let modeRaw = record.mode
        let qualityRaw = record.quality
        let initialJobId = record.jobId

        let task = Task { [weak self] in
            guard let self else { return }
            defer { self.activeTasks.removeValue(forKey: recordId) }

            // 任务可能还没拿到 task_id（App 在 submit 完成前被杀过），要先重新 submit
            var jobId = initialJobId
            if jobId.isEmpty {
                let mode = VideoSubmitRequest.Mode(rawValue: modeRaw) ?? .textToVideo
                let quality = VideoSubmitRequest.Quality(rawValue: qualityRaw) ?? .standard
                let request = VideoSubmitRequest(
                    prompt: prompt, mode: mode,
                    durationSeconds: durationSeconds, quality: quality,
                    costAuthorization: VideoCostAuthorization(
                        tier: AppEntitlements.shared.tier.rawValue,
                        creditBucket: durationSeconds >= 10 ? "video_10s" : "video_5s"
                    )
                )
                // Pre-send account check: cancellation on account switch is
                // cooperative and may not have landed yet.
                guard AccountLocalCache.isStillCurrent(account) else { return }
                do {
                    jobId = try await self.videoService.submit(request)
                    self.update(recordId: recordId) { rec in
                        rec.jobId = jobId
                        rec.status = "queued"
                    }
                } catch is CancellationError {
                    return
                } catch {
                    print("[VideoJobManager] submit failed for \(recordId): \(error)")
                    self.update(recordId: recordId) { rec in
                        rec.status = "failed"
                        rec.completedAt = .now
                    }
                    return
                }
            }

            guard AccountLocalCache.isStillCurrent(account),
                  await self.debitDeferredCoinsIfNeeded(recordId: recordId) else {
                return
            }

            // 持续轮询直到 done / failed / 超时
            do {
                let stream = self.videoService.subscribeProgress(jobId: jobId)
                for try await update in stream {
                    switch update.status {
                    case .queued, .processing:
                        let pct = update.progressPct
                        let statusRaw = update.status == .processing ? "processing" : "queued"
                        self.update(recordId: recordId) { rec in
                            rec.status = statusRaw
                            rec.progressPct = pct
                        }
                    case .done:
                        let urlString = update.resultURL?.absoluteString
                        // 第一时间把 URL 写回，避免 24h 链接过期之前 App 又被杀
                        self.update(recordId: recordId) { rec in
                            rec.status = "done"
                            rec.progressPct = 100
                            if let urlString { rec.remoteURL = urlString }
                            rec.completedAt = .now
                        }
                        // 然后下载到本地（重要！即梦/可灵的视频 URL 通常只活 24 小时）
                        if let remoteURL = update.resultURL {
                            await self.downloadAndCache(recordId: recordId, remoteURL: remoteURL)
                        }
                    case .failed:
                        self.update(recordId: recordId) { rec in
                            rec.status = "failed"
                            rec.completedAt = .now
                        }
                    }
                }
            } catch is CancellationError {
                return
            } catch {
                print("[VideoJobManager] poll error for \(recordId): \(error)")
                // 不直接标 failed —— 网络抖动很常见，下次进入前台 scanAndResumeAll
                // 会再续起来。只在真正超时（VideoService 内部已处理）才会标 failed。
            }
        }
        activeTasks[recordId] = (accountID: account, task: task)
    }

    private func debitDeferredCoinsIfNeeded(recordId: UUID) async -> Bool {
        let descriptor = FetchDescriptor<VideoGenerationRecord>(
            predicate: #Predicate { $0.id == recordId }
        )
        guard let record = (try? context.fetch(descriptor))?.first,
              let pendingCoinCost = record.pendingCoinCost,
              record.coinsDebitedAt == nil else {
            return true
        }

        let consumed = await DependencyContainer.live.iapService.consumePack(
            bucket: IAPProductCatalog.coinBucket,
            count: pendingCoinCost
        )
        guard consumed else {
            update(recordId: recordId) { rec in
                rec.status = "failed"
                rec.completedAt = .now
            }
            return false
        }

        update(recordId: recordId) { rec in
            rec.coinsDebitedAt = .now
        }
        return true
    }

    // MARK: - Local file caching

    /// 把生成好的视频下载到 App Documents/VideoCache 目录，写回 localCachePath。
    /// 这样即使远端 URL 过期、App 被杀，用户的视频也还能在本地播放。
    private func downloadAndCache(recordId: UUID, remoteURL: URL) async {
        // mock:// 之类的 placeholder URL 跳过下载
        guard remoteURL.scheme == "https" || remoteURL.scheme == "http" else { return }

        let filename = "\(recordId.uuidString).mp4"
        guard let cacheDir = videoCacheDirectory() else { return }
        let destURL = cacheDir.appendingPathComponent(filename)

        // 已经下载过就不重复下
        if FileManager.default.fileExists(atPath: destURL.path) {
            update(recordId: recordId) { rec in
                rec.localCachePath = destURL.path
            }
            return
        }

        do {
            let (tmpURL, _) = try await URLSession.shared.download(from: remoteURL)
            // download API 返回的是临时文件，需要立刻搬走，否则 URLSession 会清掉
            if FileManager.default.fileExists(atPath: destURL.path) {
                try? FileManager.default.removeItem(at: destURL)
            }
            try FileManager.default.moveItem(at: tmpURL, to: destURL)
            update(recordId: recordId) { rec in
                rec.localCachePath = destURL.path
            }
            print("[VideoJobManager] cached video at \(destURL.path)")
        } catch {
            print("[VideoJobManager] download failed for \(recordId): \(error)")
            // 下载失败不影响 done 状态——远端 URL 还在，UI 可以播放（短期内）
        }
    }

    private func videoCacheDirectory() -> URL? {
        guard let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
            return nil
        }
        let dir = docs.appendingPathComponent("VideoCache", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    // MARK: - SwiftData write helper

    private func update(recordId: UUID, _ mutate: (VideoGenerationRecord) -> Void) {
        let descriptor = FetchDescriptor<VideoGenerationRecord>(
            predicate: #Predicate { $0.id == recordId }
        )
        guard let record = (try? context.fetch(descriptor))?.first else { return }
        mutate(record)
        do {
            try context.save()
        } catch {
            print("[VideoJobManager] save failed: \(error)")
        }
    }
}
