import SwiftUI
import ChatXNetworking

/// Force-update gate (owner decision 2026-12-21).
///
/// On launch, asks the gateway for the minimum / latest app versions.
/// - current < min_version: blocking full-screen prompt, button opens the
///   App Store. Not dismissible.
/// - min_version <= current < latest_version: gentle prompt, dismissible,
///   shown once per latest_version (UserDefaults).
/// - Any network/parse failure: fail open, never block the user.
@MainActor
final class AppVersionGate: ObservableObject {
    enum Prompt: Identifiable {
        case forced(storeURL: URL, message: String)
        case gentle(storeURL: URL, message: String, latestVersion: String)
        var id: String {
            switch self {
            case .forced: return "forced"
            case .gentle(_, _, let v): return "gentle-\(v)"
            }
        }
    }

    @Published var prompt: Prompt?
    private var checked = false
    private let gentleShownKey = "velora.update.gentleShownForVersion"

    func checkIfNeeded() {
        guard !checked else { return }
        checked = true
        Task { await check() }
    }

    private func check() async {
        guard let current = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
              let info = await Self.fetch() else { return }
        if Self.compare(current, info.minVersion) == .orderedAscending {
            prompt = .forced(storeURL: info.storeURL, message: info.message)
        } else if Self.compare(current, info.latestVersion) == .orderedAscending {
            let shown = UserDefaults.standard.string(forKey: gentleShownKey)
            guard shown != info.latestVersion else { return }
            prompt = .gentle(storeURL: info.storeURL, message: info.message,
                              latestVersion: info.latestVersion)
        }
    }

    func dismissGentle() {
        if case .gentle(_, _, let version) = prompt {
            UserDefaults.standard.set(version, forKey: gentleShownKey)
        }
        prompt = nil
    }

    // MARK: - Fetch

    private struct VersionInfo {
        let minVersion: String
        let latestVersion: String
        let message: String
        let storeURL: URL
    }

    private static func fetch() async -> VersionInfo? {
        struct Envelope: Decodable {
            struct Data: Decodable {
                let min_version: String
                let latest_version: String
                let message: String
                let store_url: String
            }
            let code: Int
            let data: Data
        }
        let url = GatewayBaseURL.current.appendingPathComponent("v1/app/version")
        var request = URLRequest(url: url)
        request.timeoutInterval = 8
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let envelope = try? JSONDecoder().decode(Envelope.self, from: data),
              envelope.code == 0,
              let storeURL = URL(string: envelope.data.store_url) else { return nil }
        return VersionInfo(minVersion: envelope.data.min_version,
                           latestVersion: envelope.data.latest_version,
                           message: envelope.data.message,
                           storeURL: storeURL)
    }

    /// Numeric dotted-version compare: "1.0.1" < "1.0.10", "1.0" == "1.0.0".
    static func compare(_ a: String, _ b: String) -> ComparisonResult {
        let pa = a.split(separator: ".").map { Int($0) ?? 0 }
        let pb = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(pa.count, pb.count) {
            let x = i < pa.count ? pa[i] : 0
            let y = i < pb.count ? pb[i] : 0
            if x != y { return x < y ? .orderedAscending : .orderedDescending }
        }
        return .orderedSame
    }
}

/// Attach to RootView: `.modifier(AppVersionGateModifier())`
struct AppVersionGateModifier: ViewModifier {
    @StateObject private var gate = AppVersionGate()
    @Environment(\.openURL) private var openURL

    func body(content: Content) -> some View {
        content
            .task { gate.checkIfNeeded() }
            .fullScreenCover(item: Binding(
                get: { if case .forced = gate.prompt { return gate.prompt }; return nil },
                set: { _ in } // not dismissible
            )) { prompt in
                if case .forced(let storeURL, let message) = prompt {
                    VStack(spacing: 20) {
                        Text("Update Required").font(.title2.bold())
                        Text(message).multilineTextAlignment(.center)
                        Button("Update on the App Store") { openURL(storeURL) }
                            .buttonStyle(.borderedProminent)
                    }
                    .padding(32)
                    .interactiveDismissDisabled(true)
                }
            }
            .alert("Update Available", isPresented: Binding(
                get: { if case .gentle = gate.prompt { return true }; return false },
                set: { if !$0 { gate.dismissGentle() } }
            )) {
                if case .gentle(let storeURL, _, _) = gate.prompt {
                    Button("Update") { openURL(storeURL); gate.dismissGentle() }
                    Button("Later", role: .cancel) { gate.dismissGentle() }
                }
            } message: {
                if case .gentle(_, let message, _) = gate.prompt { Text(message) }
            }
    }
}
