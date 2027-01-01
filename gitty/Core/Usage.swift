import CryptoKit
import Foundation

/// What gitty costs on this device: its requests, their data, and the processor's time (iOS doesn't tell
/// an app how much battery it used).
nonisolated final class Usage: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    static let shared = Usage()

    enum Kind: String, Codable, CaseIterable, Sendable { case issues, git, files, commits, images, signIn }

    struct Count: Codable, Sendable {
        var requests = 0
        var bytes: Int64 = 0
    }

    struct Counts: Codable, Sendable {
        var since = Date.now
        var openTime: TimeInterval = 0
        var processorTime: TimeInterval = 0
        /// Part of the processor's.
        var symbolsTime: TimeInterval = 0
        var kinds: [Kind: Count] = [:]
    }

    private static let countsKey = "usage"

    private let lock = NSLock()
    private var counts: Counts
    /// Where `update` left off. `nil`: not on screen.
    private var openedAt: Date?
    private var lastProcessorTime: TimeInterval = 0

    private override init() {
        counts = UserDefaults.standard.data(forKey: Usage.countsKey)
            .flatMap { try? JSONDecoder().decode(Counts.self, from: $0) } ?? Counts()
    }

    func current() -> Counts {
        lock.withLock {
            update()
            return counts
        }
    }

    func reset() {
        lock.withLock {
            update()
            counts = Counts()
            update()
        }
    }

    func setOnScreen(_ isOnScreen: Bool) {
        lock.withLock {
            update()
            openedAt = isOnScreen ? .now : nil
        }
    }

    func add(_ kind: Kind, bytes: Int64) {
        lock.withLock {
            counts.kinds[kind, default: Count()].requests += 1
            counts.kinds[kind, default: Count()].bytes += bytes
            update()
        }
    }

    /// `work` reads symbols, or loads those saved, all on this thread.
    func readingSymbols<Value>(_ work: () -> Value) -> Value {
        let start = Self.seconds(CLOCK_THREAD_CPUTIME_ID)
        let value = work()
        let time = Self.seconds(CLOCK_THREAD_CPUTIME_ID) - start
        lock.withLock { counts.symbolsTime += time }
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

    /// Saves it all too, with each request: gitty may be stopped before it leaves the screen.
    private func update() {
        let processorTime = Self.seconds(CLOCK_PROCESS_CPUTIME_ID), now = Date.now
        counts.processorTime += processorTime - lastProcessorTime
        lastProcessorTime = processorTime
        if let openedAt {
            counts.openTime += now.timeIntervalSince(openedAt)
            self.openedAt = now
        }
        UserDefaults.standard.set(try? JSONEncoder().encode(counts), forKey: Self.countsKey)
    }

    /// The processor's, for this thread or since gitty was launched.
    private static func seconds(_ clock: clockid_t) -> TimeInterval {
        TimeInterval(clock_gettime_nsec_np(clock)) / 1_000_000_000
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
