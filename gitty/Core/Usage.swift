import CryptoKit
import Foundation

/// What gitty costs on this device: its requests, their data, and the processor's time (iOS doesn't tell
/// an app how much battery it used). Saved when gitty leaves the screen.
nonisolated final class Usage: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    static let shared = Usage()

    enum Kind: String, Codable, Sendable { case issues, git, files, commits, images, signIn }

    struct Count: Codable, Sendable {
        var requests = 0
        var bytes: Int64 = 0
    }

    struct Counts: Codable, Sendable {
        var since = Date.now
        var openTime: TimeInterval = 0
        var processorTime: TimeInterval = 0
        /// Part of the processor's. `nil`: none yet, or saved by an older version.
        var symbolsTime: TimeInterval?
        var kinds: [Kind: Count] = [:]
    }

    private static let countsKey = "usage", isOnKey = "countsUsage"

    private let lock = NSLock()
    private var counts: Counts
    /// Where `update` left off. `nil`: not on screen.
    private var openedAt: Date?
    private var lastProcessorTime: TimeInterval = 0

    private override init() {
        counts = UserDefaults.standard.data(forKey: Usage.countsKey)
            .flatMap { try? JSONDecoder().decode(Counts.self, from: $0) } ?? Counts()
    }

    var isOn: Bool {
        get { UserDefaults.standard.object(forKey: Self.isOnKey) as? Bool ?? true }
        set {
            lock.withLock { update() }  // the time until now, by what it was
            UserDefaults.standard.set(newValue, forKey: Self.isOnKey)
        }
    }

    func current() -> Counts {
        lock.withLock {
            update()
            save()
            return counts
        }
    }

    func reset() {
        lock.withLock {
            update()
            counts = Counts()
            save()
        }
    }

    func setOnScreen(_ isOnScreen: Bool) {
        lock.withLock {
            update()
            openedAt = isOnScreen ? .now : nil
            save()
        }
    }

    func add(_ kind: Kind, bytes: Int64) {
        guard isOn else { return }
        lock.withLock {
            counts.kinds[kind, default: Count()].requests += 1
            counts.kinds[kind, default: Count()].bytes += bytes
        }
    }

    /// `work` reads symbols, all on this thread.
    func readingSymbols<Value>(_ work: () -> Value) -> Value {
        let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        let value = work()
        let time = TimeInterval(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start) / 1_000_000_000
        if isOn { lock.withLock { counts.symbolsTime = (counts.symbolsTime ?? 0) + time } }
        return value
    }

    // MARK: Requests

    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        for sent in metrics.transactionMetrics where sent.resourceFetchType == .networkLoad {
            guard let url = sent.request.url else { continue }
            add(Self.kind(of: url),
                bytes: sent.countOfRequestHeaderBytesSent + sent.countOfRequestBodyBytesSent
                    + sent.countOfResponseHeaderBytesReceived + sent.countOfResponseBodyBytesReceived)
        }
    }

    private static func kind(of url: URL) -> Kind {
        if url.host() == "raw.githubusercontent.com" { return .files }
        let parts = Set(url.pathComponents)
        if !parts.isDisjoint(with: ["git-upload-pack", "refs"]) { return .git }
        if !parts.isDisjoint(with: ["issues", "pulls", "graphql", "activities"]) { return .issues }
        if !parts.isDisjoint(with: ["commits", "compare"]) { return .commits }
        if parts.contains("login") || url.path() == "/user" { return .signIn }
        // A project's default branch or its file list. Images are on many hosts.
        return url.host() == "api.github.com" ? .files : .images
    }

    // MARK: Time (with the lock)

    private func update() {
        let processorTime = Self.processorTime(), now = Date.now
        if isOn {
            counts.processorTime += processorTime - lastProcessorTime
            if let openedAt { counts.openTime += now.timeIntervalSince(openedAt) }
        }
        lastProcessorTime = processorTime
        if openedAt != nil { openedAt = now }
    }

    private func save() {
        UserDefaults.standard.set(try? JSONEncoder().encode(counts), forKey: Self.countsKey)
    }

    /// Since gitty was launched.
    private static func processorTime() -> TimeInterval {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        return [usage.ru_utime, usage.ru_stime].reduce(0) { $0 + Double($1.tv_sec) + Double($1.tv_usec) / 1_000_000 }
    }
}

nonisolated extension URLSession {
    /// For what gitty keeps itself. Each has its own.
    static func uncached() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 30
        return URLSession(configuration: configuration, delegate: Usage.shared, delegateQueue: nil)
    }
}

nonisolated extension URL {
    /// Not in iCloud's backups (Apple's guideline): what's in it can be downloaded again.
    func createFolder() throws {
        try FileManager.default.createDirectory(at: self, withIntermediateDirectories: true)
        var folder = self
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
    }
}

nonisolated extension String {
    /// The start of its SHA-256 in hexadecimal, for a file's name.
    func hash(bytes: Int) -> String {
        SHA256.hash(data: Data(utf8)).prefix(bytes).map { String(format: "%02x", $0) }.joined()
    }
}
