import SwiftUI

/// What's going on behind the pages, for the whole app (`StatusCapsule` shows it): the Git downloads, one
/// at a time for each project, and what's being refreshed. Switching to another project doesn't stop one.
@MainActor @Observable
final class GitDownloads {
    static let shared = GitDownloads()

    typealias Work = @MainActor (_ progress: @escaping @Sendable (FetchProgress) -> Void) async throws -> Void

    struct Download {
        let id = UUID()
        let title: String
        let estimate: Int64?
        var progress = FetchProgress.start
    }

    /// Changes ten times a second: read it only where its progress shows.
    private(set) var downloads: [String: Download] = [:]
    /// Changes only as one starts or ends.
    private(set) var active: Set<String> = []
    /// What the remote is being asked about, by project.
    private(set) var refreshes: [String: [String]] = [:]
    /// The pull request being merged or closed, by project: "Merging #12…".
    var changes: [String: String] = [:]
    /// The projects being deleted, or their clones. Shown whatever's open, the list of projects too.
    private(set) var deletions: [String] = []
    /// An alert shows it (`GitProblemAlert`).
    var problem: Problem?
    /// Why the last refresh failed, by project, until `StatusCapsule` has shown it.
    private(set) var failures: [String: Problem] = [:]
    /// Being downloaded for its diff, or checked out, by project.
    private(set) var branches: [String: String] = [:]
    @ObservationIgnored private var tasks: [String: Task<Void, any Error>] = [:]

    struct Problem {
        let id = UUID()
        let title: String
        let message: String
        /// GitHub turned it away.
        let needsSignIn: Bool
    }

    func isShowing(_ projectID: String) -> Bool {
        active.contains(projectID) || changes[projectID] != nil || refreshes[projectID]?.isEmpty == false
            || failures[projectID] != nil || !deletions.isEmpty
    }

    func failed(_ title: String, _ error: any Error) async {
        problem = await makeProblem(title, error)
    }

    /// Most start by themselves, so it's no alert until it's tapped.
    func refreshFailed(_ error: any Error, projectID: String) async {
        let title = NetworkCost.shared.isOffline ? String(localized: "No Internet Connection") : String(localized: "Couldn’t Refresh")
        failures[projectID] = await makeProblem(title, error)
    }

    func forgetFailure(_ id: UUID, projectID: String) {
        if failures[projectID]?.id == id { failures[projectID] = nil }
    }

    private func makeProblem(_ title: String, _ error: any Error) async -> Problem {
        var needsSignIn = false
        if (error as? GitError)?.isAuthentication == true { needsSignIn = await !GitHubAuth.shared.isSignedIn }
        return Problem(title: title, message: error.localizedDescription, needsSignIn: needsSignIn)
    }

    /// Shows that `name` is being refreshed while `work` runs. The first of them is another try.
    func refreshing<Value>(_ name: String, projectID: String,
                           _ work: @MainActor () async throws -> Value) async rethrows -> Value {
        if refreshes[projectID]?.isEmpty != false { failures[projectID] = nil }
        refreshes[projectID, default: []].append(name)
        defer {
            if let index = refreshes[projectID]?.firstIndex(of: name) { refreshes[projectID]?.remove(at: index) }
        }
        return try await work()
    }

    /// Shows that it's being deleted while `work` runs, which goes on for a while with the app in the background.
    func deleting(_ name: String, _ work: @MainActor () async -> Void) async {
        let task = UIApplication.shared.beginBackgroundTask()
        deletions.append(name)
        await work()
        if let index = deletions.firstIndex(of: name) { deletions.remove(at: index) }
        UIApplication.shared.endBackgroundTask(task)
    }

    func download(for projectID: String) -> Download? {
        downloads[projectID]
    }

    /// Nothing is going on, or another branch, whose place it takes.
    func canStartBranch(in projectID: String) -> Bool {
        !active.contains(projectID) || branches[projectID] != nil
    }

    /// Runs `work`, unless something else is going on (see `canStartBranch`): then, or cancelled, it
    /// throws `CancellationError`. However it ends, the views showing the project are told.
    func run(projectID: String, title: String, estimate: Int64?, branch: String?,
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
            // A last update can arrive late.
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

    /// `failure`: the alert's title if it fails.
    func start(projectID: String, title: String, estimate: Int64?, failure: String, work: @escaping Work) {
        Task {
            do {
                try await run(projectID: projectID, title: title, estimate: estimate, branch: nil, work)
            } catch is CancellationError {
            } catch {
                await failed(failure, error)
            }
        }
    }

    func pull(projectID: String) {
        start(projectID: projectID, title: String(localized: "Pulling…"), estimate: nil,
              failure: String(localized: "Couldn’t Pull")) { progress in
            try await CloneStore.shared.pull(projectID: projectID, progress: progress)
            _ = try? await ProjectStore.shared.tree(for: projectID, refresh: true)  // its file list now
        }
    }

    /// The checked-out branch's.
    func fetchOlder(projectID: String) {
        start(projectID: projectID, title: String(localized: "Fetching Older…"), estimate: nil,
              failure: String(localized: "Couldn’t Download")) { progress in
            try await CloneStore.shared.loadMoreHistory(of: [], step: CloneStore.historyStep, projectID: projectID,
                                                        progress: progress)
        }
    }

    func cancel(projectID: String) {
        tasks[projectID]?.cancel()
    }
}
