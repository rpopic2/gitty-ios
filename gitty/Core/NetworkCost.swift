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

    /// `false` until it's known, a moment after launch.
    var isExpensive: Bool {
        lock.withLock { path.map { $0.isExpensive || $0.isConstrained } ?? false }
    }
}

/// When a download asks first (Settings). The Pull, Fetch Older and Download buttons never do.
nonisolated enum DownloadPrompt: String, CaseIterable, Sendable {
    case always, onMobile, never  // the default first, as Settings lists them

    static let key = "downloadPrompt"

    var title: String {
        switch self {
        case .onMobile: String(localized: "On Mobile")
        case .always: String(localized: "Always")
        case .never: String(localized: "Never")
        }
    }

    static var asks: Bool {
        switch UserDefaults.standard.string(forKey: key).flatMap({ DownloadPrompt(rawValue: $0) }) ?? .always {
        case .onMobile: NetworkCost.shared.isExpensive
        case .always: true
        case .never: false
        }
    }
}

/// What gitty does by itself, and on which networks (Settings).
nonisolated enum AutoUpdate: String, CaseIterable, Sendable {
    case off, wifiOnly, always

    static let refreshKey = "autoRefreshBranches"

    var title: String {
        switch self {
        case .off: String(localized: "Off")
        case .wifiOnly: String(localized: "Wi-Fi Only")
        case .always: String(localized: "Wi-Fi and Mobile")
        }
    }

    static func isAllowed(_ key: String) async -> Bool {
        switch UserDefaults.standard.string(forKey: key).flatMap({ AutoUpdate(rawValue: $0) }) ?? .off {
        case .off: false
        case .always: true
        case .wifiOnly: await NetworkCost.shared.isKnownCheap()
        }
    }
}
