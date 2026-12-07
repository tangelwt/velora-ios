import Foundation
import ChatXCore

/// Base URL for the Velora Gateway.
///
/// 优先级：
/// 1. Info.plist 里的 `VELORA_GATEWAY_URL`（开发期指本地 Vapor，例如 `http://127.0.0.1:8080`）
/// 2. 旧 `CHATX_GATEWAY_URL` 作为迁移期 fallback
/// 3. 默认 `https://www.velora.black`
///
/// 在 Info.plist 里设置可以让 Debug build 走本地 backend，Release build 不设置就走线上。
public enum GatewayBaseURL {

    public static let current: URL = {
        if let override = Bundle.main.infoDictionary?["VELORA_GATEWAY_URL"] as? String,
           !override.isEmpty,
           !override.hasPrefix("$("),
           let url = URL(string: override) {
            return url
        }
        if let override = Bundle.main.infoDictionary?["CHATX_GATEWAY_URL"] as? String,
           !override.isEmpty,
           !override.hasPrefix("$("),               // 防止 xcconfig 占位字符串泄漏
           let url = URL(string: override) {
            return url
        }
        return URL(string: "https://www.velora.black")!
    }()

    /// 是否启用本地 Gateway 模式。当 baseURL 的 host 是 127.0.0.1/localhost 时，
    /// App 端的 service 会跳过自身的鉴权/签名，直接把请求体透传给 backend。
    public static var isLocalGateway: Bool {
        let host = current.host?.lowercased() ?? ""
        return host == "127.0.0.1" || host == "localhost" || host.hasPrefix("192.168.")
    }
}
