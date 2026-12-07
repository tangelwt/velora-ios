import Foundation

/// Thread-safe permission gate for delayed audio callbacks.
public final class ListeningPermissionGate: @unchecked Sendable {
    private let lock = NSLock()
    private var enabled = false

    public init() {}

    public var isEnabled: Bool {
        lock.withLock { enabled }
    }

    public func setEnabled(_ enabled: Bool) {
        lock.withLock {
            self.enabled = enabled
        }
    }
}
