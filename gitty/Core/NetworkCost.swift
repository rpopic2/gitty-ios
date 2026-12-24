import Foundation
import Network

/// Whether the network costs: cellular, a personal hotspot, or Low Data Mode. Downloads
/// ask first then, unless Settings says otherwise (`DownloadPrompt`).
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

    /// Not a network that costs, once that's known (waited for a little, as the app starts).
    func isKnownCheap() async -> Bool {
        for _ in 0..<20 {
            if let path = lock.withLock({ self.path }) { return !path.isExpensive && !path.isConstrained }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return false
    }

    /// Known a moment after the app starts (`false` until then).
    var isExpensive: Bool {
        lock.withLock { path.map { $0.isExpensive || $0.isConstrained } ?? false }
    }
}

/// When something that isn't downloaded asks before it is (Settings): a clone, a branch, a diff.
/// (Pull, Fetch Older and Download are buttons for just that: they never ask.)
nonisolated enum DownloadPrompt: String, CaseIterable, Sendable {
    case onMobile, always, never

    static let key = "downloadPrompt"

    var title: String {
        switch self {
        case .onMobile: String(localized: "On Mobile")
        case .always: String(localized: "Always")
        case .never: String(localized: "Never")
        }
    }

    /// It asks, on this network.
    static var asks: Bool {
        switch UserDefaults.standard.string(forKey: key).flatMap({ DownloadPrompt(rawValue: $0) }) ?? .onMobile {
        case .onMobile: NetworkCost.shared.isExpensive
        case .always: true
        case .never: false
        }
    }
}

/// Whether gitty does something by itself, on which networks (Settings).
nonisolated enum AutoUpdate: String, CaseIterable, Sendable {
    case off, wifiOnly, always

    /// Listing the open project's branches.
    static let refreshKey = "autoRefreshBranches"
    /// Downloading the branches in the sidebar's Diffs.
    static let downloadKey = "autoDownloadBranches"

    var title: String {
        switch self {
        case .off: String(localized: "Off")
        case .wifiOnly: String(localized: "Wi-Fi Only")
        case .always: String(localized: "Wi-Fi and Mobile")
        }
    }

    /// The setting `key` allows it on this network.
    static func isAllowed(_ key: String) async -> Bool {
        switch UserDefaults.standard.string(forKey: key).flatMap({ AutoUpdate(rawValue: $0) }) ?? .off {
        case .off: false
        case .always: true
        case .wifiOnly: await NetworkCost.shared.isKnownCheap()
        }
    }
}
