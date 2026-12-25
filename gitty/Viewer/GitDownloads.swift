import SwiftUI

/// The Git downloads going on (Clone, Pull, a branch, a comparison, older commits), for the whole
/// app: one at a time for each project, shown the same wherever it shows. Switching to another
/// project doesn't stop one, and coming back shows how far it's got.
@MainActor @Observable
final class GitDownloads {
    static let shared = GitDownloads()

    typealias Work = @MainActor (_ progress: @escaping @Sendable (FetchProgress) -> Void) async throws -> Void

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
    /// The branch being downloaded for its diff, or checked out, by project.
    private(set) var branches: [String: String] = [:]
    @ObservationIgnored private var tasks: [String: Task<Void, any Error>] = [:]

    func download(for projectID: String) -> Download? {
        downloads[projectID]
    }

    /// Whether a branch can be downloaded now: nothing is, or another branch, whose place it takes.
    func canStartBranch(in projectID: String) -> Bool {
        !active.contains(projectID) || branches[projectID] != nil
    }

    /// Runs `work`, unless something else is going on (see `canStartBranch`). Cancelled, or not
    /// run, it throws `CancellationError`. However it ends, the views showing the project are told,
    /// to show what it did.
    /// - Parameter branch: the branch it's for, if it's a branch's.
    func run(projectID: String, title: String, estimate: Int64? = nil, branch: String? = nil,
             _ work: @escaping Work) async throws {
        guard !active.contains(projectID) || (branch != nil && canStartBranch(in: projectID))
        else { throw CancellationError() }
        tasks[projectID]?.cancel()
        ProjectBranches.of(projectID).stopUpdating()
        let shown = Download(title: title, estimate: estimate)
        downloads[projectID] = shown
        active.insert(projectID)
        branches[projectID] = branch
        let (updates, continuation) = AsyncStream.makeStream(of: FetchProgress.self, bufferingPolicy: .bufferingNewest(1))
        Task {
            // Not after it's finished (a last update can arrive late).
            for await update in updates where downloads[projectID]?.id == shown.id {
                downloads[projectID]?.progress = update
            }
        }
        let task = Task { try await work { continuation.yield($0) } }
        tasks[projectID] = task
        let result = await task.result
        continuation.finish()
        if downloads[projectID]?.id == shown.id {
            downloads[projectID] = nil
            tasks[projectID] = nil
            active.remove(projectID)
            branches[projectID] = nil
        }
        CloneChanges.shared.didChange(projectID)
        do { try result.get() } catch { throw task.isCancelled ? CancellationError() as any Error : error }
    }

    /// `run`, on its own. Its error, unless it was cancelled, goes to `onError`.
    func start(projectID: String, title: String, estimate: Int64? = nil, work: @escaping Work,
               onError: @escaping @MainActor (any Error) async -> Void) {
        Task {
            do {
                try await run(projectID: projectID, title: title, estimate: estimate, work)
            } catch is CancellationError {
            } catch {
                await onError(error)
            }
        }
    }

    /// Pull, from the sidebar or a History page; `then` once it's done.
    func pull(projectID: String, then done: @escaping @MainActor () -> Void = {},
              onError: @escaping @MainActor (any Error) async -> Void) {
        start(projectID: projectID, title: String(localized: "Pulling…"), work: { progress in
            try await CloneStore.shared.pull(projectID: projectID, progress: progress)
            _ = try? await ProjectStore.shared.tree(for: projectID, refresh: true)  // its file list now
            done()
        }, onError: onError)
    }

    func cancel(projectID: String) {
        tasks[projectID]?.cancel()
    }
}
