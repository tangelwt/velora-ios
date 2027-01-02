import Foundation
import Observation
import ChatXCore
import ChatXNetworking

/// A previously verified snapshot is available synchronously on cold launch.
/// Remote controls never gate the first frame or replace a valid cache on error.
@MainActor @Observable
final class SpaceControlCenter {
    static let shared = SpaceControlCenter()
    private(set) var settings: SpaceControls.Settings = .standard
    private(set) var catalogueTag = ""
    var catalogueKey: String { settings.episodesEnabled ? "enabled." + catalogueTag : "paused" }
    private let bucket: Int
    private let endpoint: URL
    private let cacheKey: String
    private let defaults: UserDefaults
    private var revision = -1
    private var lastSuccess: Date?
    private var pending: Task<Data?, Never>?

    init(defaults: UserDefaults = .standard, gateway: URL = GatewayBaseURL.current) {
        self.defaults = defaults
        endpoint = gateway.appendingPathComponent("v1/app/space-controls")
        cacheKey = "space.controls.v1." + gateway.absoluteString
        let key = "space.controls.installationBucket"
        if let saved = defaults.object(forKey: key) as? Int, (0..<100).contains(saved) {
            bucket = saved
        } else {
            bucket = Int.random(in: 0..<100)
            defaults.set(bucket, forKey: key)
        }
        if let data = defaults.data(forKey: cacheKey), let snapshot = SpaceControls.decode(data) {
            catalogueTag = snapshot.catalogueTag ?? ""
            revision = snapshot.revision
            settings = snapshot.effective(bucket: bucket)
        }
    }

    func refresh() async {
        guard AgeGate.isConfirmed, ThirdPartyAIConsent.isConfirmed else { return }
        if let lastSuccess, (0..<60).contains(Date().timeIntervalSince(lastSuccess)) { return }
        let request = pending ?? Task { [endpoint] in await Self.fetch(endpoint) }
        pending = request
        let data = await request.value
        pending = nil
        guard let data, let snapshot = SpaceControls.decode(data, minimumRevision: max(0, revision)),
              AgeGate.isConfirmed, ThirdPartyAIConsent.isConfirmed else { return }
        lastSuccess = .now
        let currentTag = snapshot.catalogueTag ?? ""
        guard snapshot.revision > revision || currentTag != catalogueTag else { return }
        if currentTag != catalogueTag { catalogueTag = currentTag }
        revision = snapshot.revision
        defaults.set(data, forKey: cacheKey)
        let next = snapshot.effective(bucket: bucket)
        let resume = !settings.downloadsEnabled && next.downloadsEnabled
        if next != settings { settings = next }
        if !next.downloadsEnabled {
            BundledSpaceAssetPrefetch.stop()
            await SpaceBackgroundDownloads.shared.cancelQueued()
        } else if resume {
            BundledSpaceAssetPrefetch.start()
        }
    }

    private nonisolated static func fetch(_ endpoint: URL) async -> Data? {
        guard endpoint.scheme == "https" else { return nil }
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 5)
        request.httpShouldHandleCookies = false
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse, http.statusCode == 200, http.url == endpoint,
              data.count <= 32_768 else { return nil }
        return data
    }
}
