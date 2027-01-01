import SwiftUI

/// What's going on behind the pages, for the whole app (`StatusCapsule` shows it): the Git downloads, one
/// at a time for each project, and what's being refreshed. Switching to another project doesn't stop one.
@MainActor @Observable
final class GitDownloads {
    static let shared = GitDownloads()

    typealias Work = @MainActor (_ progress: @escaping @Sendable (FetchProgress) -> Void) async throws -> Void

    struct Download {
        let id = UUID()
        var title: String
        var progress = FetchProgress.start
        var isCanceling = false
    }

    /// Changes ten times a second: read it only where its progress shows.
    private(set) var downloads: [String: Download] = [:]
    /// Changes only as one starts or ends.
    private(set) var active: Set<String> = []
    /// What else is going on.
    private var activities: [Activity] = []
    /// The open project, while its files' symbols are read. Changes only as that starts or ends.
    private(set) var readingSymbols: String?
    /// How many of them are read, from 0 to 1. Read it only where it shows.
    private(set) var symbolsRead = 0.0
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

    private struct Activity: Equatable {
        /// `nil`: shown whatever's open, the list of projects too.
        let projectID: String?
        /// "Merging #12…", or what a refresh asks about: "Issues".
        let name: String
        let isRefresh: Bool
    }

    private func showing<Value>(_ activity: Activity, _ work: @MainActor () async throws -> Value) async rethrows -> Value {
        activities.append(activity)
        defer { if let index = activities.firstIndex(of: activity) { activities.remove(at: index) } }
        return try await work()
    }

    /// "Merging #12…", or else "Refreshing Branches and Issues…".
    func activity(in projectID: String) -> String? {
        let shown = activities.filter { $0.projectID == nil || $0.projectID == projectID }
        if let other = shown.last(where: { !$0.isRefresh }) { return other.name }
        let refreshed = Set(shown.map(\.name)).sorted()
        return refreshed.isEmpty ? nil : String(localized: "Refreshing \(refreshed.formatted(.list(type: .and)))…")
    }

    /// What `StatusCapsule` shows.
    nonisolated enum Status { case work, failure, symbols }

    /// The first of these that's going on. `nil`: nothing.
    func status(of projectID: String) -> Status? {
        if active.contains(projectID) || activity(in: projectID) != nil { return .work }
        if failures[projectID] != nil { return .failure }
        return readingSymbols == projectID ? .symbols : nil
    }

    /// `nil`: no longer reading.
    func symbols(of projectID: String, read: Double?) {
        let reading = read == nil ? nil : projectID
        if reading != readingSymbols { readingSymbols = reading }
        symbolsRead = read ?? 0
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
        if !activities.contains(where: { $0.projectID == projectID && $0.isRefresh }) { failures[projectID] = nil }
        return try await showing(Activity(projectID: projectID, name: name, isRefresh: true), work)
    }

    /// A pull request is being merged or closed: one at a time.
    func isChanging(_ projectID: String) -> Bool {
        activities.contains { $0.projectID == projectID && !$0.isRefresh }
    }

    /// Shows `title` while `work` runs.
    func changing(_ title: String, projectID: String, _ work: @MainActor () async -> Void) async {
        await showing(Activity(projectID: projectID, name: title, isRefresh: false), work)
    }

    /// Shows that it's being deleted while `work` runs, which goes on for a while with the app in the background.
    func deleting(_ name: String, _ work: @MainActor () async -> Void) async {
        let task = UIApplication.shared.beginBackgroundTask()
        await showing(Activity(projectID: nil, name: String(localized: "Deleting \(name)…"), isRefresh: false), work)
        UIApplication.shared.endBackgroundTask(task)
    }

    func download(for projectID: String) -> Download? {
        downloads[projectID]
    }

    /// Nothing is going on, or another branch, whose place `branch` takes.
    func canStart(branch: String?, in projectID: String) -> Bool {
        !active.contains(projectID) || branch != nil && branches[projectID] != nil
    }

    /// Runs `work`, unless something else is going on (see `canStart`): then, or cancelled, it
    /// throws `CancellationError`. However it ends, the views showing the project are told.
    func run(projectID: String, title: String, branch: String?,
             _ work: @escaping Work) async throws {
        guard canStart(branch: branch, in: projectID) else { throw CancellationError() }
        tasks[projectID]?.cancel()
        ProjectBranches.of(projectID).stopUpdating()
        let shown = Download(title: title)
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
    func start(projectID: String, title: String, branch: String?, failure: String, work: @escaping Work) {
        Task {
            do {
                try await run(projectID: projectID, title: title, branch: branch, work)
            } catch is CancellationError {
            } catch {
                await failed(failure, error)
            }
        }
    }

    func clone(_ project: ProjectInfo) {
        start(projectID: project.id, title: String(localized: "Cloning \(project.title)…"), branch: nil,
              failure: String(localized: "Couldn’t Clone")) { progress in
            try await CloneStore.shared.clone(project, progress: progress)
        }
    }

    func pull(projectID: String) {
        start(projectID: projectID, title: String(localized: "Pulling…"), branch: nil,
              failure: String(localized: "Couldn’t Pull")) { progress in
            try await CloneStore.shared.pull(projectID: projectID, progress: progress)
        }
    }

    /// The checked-out branch's.
    func fetchOlder(projectID: String) {
        start(projectID: projectID, title: String(localized: "Fetching Older…"), branch: nil,
              failure: String(localized: "Couldn’t Download")) { progress in
            try await CloneStore.shared.loadMoreHistory(of: [], step: CloneStore.historyStep, projectID: projectID,
                                                        progress: progress)
        }
    }

    /// Connecting, it takes a while to stop.
    func cancel(projectID: String) {
        downloads[projectID]?.title = String(localized: "Canceling…")
        downloads[projectID]?.isCanceling = true
        tasks[projectID]?.cancel()
    }
}
