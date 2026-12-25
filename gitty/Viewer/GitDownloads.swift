import SwiftUI

/// The Git downloads going on (Clone, Pull, pull down, a branch), by project, for the whole app:
/// switching to another project doesn't stop one, and coming back shows how far it's got.
@MainActor @Observable
final class GitDownloads {
    static let shared = GitDownloads()

    struct Download {
        let id = UUID()
        let title: String
        /// Roughly how much it downloads, when known.
        let estimate: Int64?
        var progress = FetchProgress.start
    }

    /// Changes ten times a second while one goes on: read it only where its progress shows.
    private(set) var downloads: [String: Download] = [:]
    /// The projects downloading: changes only as one starts or ends (the sidebar's marks).
    private(set) var active: Set<String> = []
    @ObservationIgnored private var tasks: [String: Task<Void, Never>] = [:]

    func download(for projectID: String) -> Download? {
        downloads[projectID]
    }

    /// Runs `work` (replacing the project's download, if one is going on). Its error, unless
    /// it was cancelled, goes to `onError`. However it ends, the views showing the project (perhaps
    /// new ones) are told, to show what it did.
    func start(projectID: String, title: String, estimate: Int64?,
               work: @escaping @MainActor (_ progress: @escaping @Sendable (FetchProgress) -> Void) async throws -> Void,
               onError: @escaping @MainActor (any Error) async -> Void) {
        tasks[projectID]?.cancel()
        ProjectBranches.of(projectID).stopUpdating()
        let shown = Download(title: title, estimate: estimate)
        downloads[projectID] = shown
        active.insert(projectID)
        let (updates, continuation) = AsyncStream.makeStream(of: FetchProgress.self, bufferingPolicy: .bufferingNewest(1))
        Task {
            // Not after it's finished (a last update can arrive late).
            for await update in updates where downloads[projectID]?.id == shown.id {
                downloads[projectID]?.progress = update
            }
        }
        tasks[projectID] = Task {
            do {
                try await work { continuation.yield($0) }
            } catch {
                if !Task.isCancelled { await onError(error) }
            }
            continuation.finish()
            if downloads[projectID]?.id == shown.id {
                downloads[projectID] = nil
                tasks[projectID] = nil
                active.remove(projectID)
            }
            CloneChanges.shared.didChange(projectID)
        }
    }

    /// Pull, from the sidebar or a History page; `then` once it's done.
    func pull(projectID: String, then done: @escaping @MainActor () -> Void = {},
              onError: @escaping @MainActor (any Error) async -> Void) {
        guard !active.contains(projectID) else { return }
        start(projectID: projectID, title: String(localized: "Pulling…"), estimate: nil, work: { progress in
            try await CloneStore.shared.pull(projectID: projectID, progress: progress)
            _ = try? await ProjectStore.shared.tree(for: projectID, refresh: true)  // its file list now
            done()
        }, onError: onError)
    }

    func cancel(projectID: String) {
        tasks[projectID]?.cancel()
    }
}

extension FetchProgress {
    /// Runs `work`, showing its progress as it goes. (A last update can arrive just after it ends.)
    @MainActor
    static func reporting(to show: @escaping @MainActor (FetchProgress) -> Void,
                          _ work: @MainActor (@escaping @Sendable (FetchProgress) -> Void) async throws -> Void) async throws {
        let (updates, continuation) = AsyncStream.makeStream(of: FetchProgress.self, bufferingPolicy: .bufferingNewest(1))
        defer { continuation.finish() }
        Task { for await update in updates { show(update) } }
        try await work { continuation.yield($0) }
    }
}
