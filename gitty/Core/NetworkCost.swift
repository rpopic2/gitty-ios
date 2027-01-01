import Foundation
import Network

/// Whether the network costs: cellular, a hotspot, or Low Data Mode.
nonisolated final class NetworkCost: @unchecked Sendable {
    static let shared = NetworkCost()

    private let monitor = NWPathMonitor()
    private let lock = NSLock()
    private var path: NWPath?

    private init() {
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            lock.withLock { self.path = path }
        }
        monitor.start(queue: DispatchQueue(label: "NetworkCost"))
    }

    /// `false` too while it isn't known (waited for a little).
    func isKnownCheap() async -> Bool {
        for _ in 0..<20 {
            if let path = lock.withLock({ self.path }) { return !path.isExpensive && !path.isConstrained }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return false
    }

    /// No network at all.
    var isOffline: Bool {
        lock.withLock { path.map { $0.status != .satisfied } ?? false }
    }

    /// `false` until it's known, a moment after launch.
    var isExpensive: Bool {
        lock.withLock { path.map { $0.isExpensive || $0.isConstrained } ?? false }
    }
}

/// On which networks gitty does something by itself (Settings).
nonisolated enum AutoUpdate: String, CaseIterable, Sendable {
    case always, wifiOnly, off

    static let refreshKey = "autoRefreshBranches"
    static let downloadKey = "autoDownload"
    static let defaultRefresh = always
    static let defaultDownload = wifiOnly

    static var refresh: AutoUpdate { saved(refreshKey) ?? defaultRefresh }

    /// Whether a download asks first. The Pull, Fetch Older and Download buttons never do.
    static var asksToDownload: Bool {
        switch saved(downloadKey) ?? defaultDownload {
        case .always: false
        case .wifiOnly: NetworkCost.shared.isExpensive
        case .off: true
        }
    }

    private static func saved(_ key: String) -> AutoUpdate? {
        UserDefaults.standard.string(forKey: key).flatMap { AutoUpdate(rawValue: $0) }
    }

    var title: String {
        switch self {
        case .always: String(localized: "Wi-Fi and Mobile")
        case .wifiOnly: String(localized: "Wi-Fi Only")
        case .off: String(localized: "Off")
        }
    }

    func isAllowed() async -> Bool {
        switch self {
        case .always: true
        case .wifiOnly: await NetworkCost.shared.isKnownCheap()
        case .off: false
        }
    }
}
