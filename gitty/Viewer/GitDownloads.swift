import SwiftUI

/// What's going on behind the pages, for the whole app (`StatusCapsule` shows it): the Git downloads, one
/// at a time for each project, and what's being refreshed. Switching to another project doesn't stop one.
@MainActor @Observable
final class GitDownloads {
    static let shared = GitDownloads()

    typealias Work = @MainActor (_ progress: @escaping @Sendable (FetchProgress) -> Void) async throws -> Void

    struct Download {
        var title: String
        /// Being downloaded for its diff, or checked out.
        let branch: String?
        fileprivate let task: Task<Void, any Error>
        var isCanceling = false
    }

    /// By project.
    private(set) var downloads: [String: Download] = [:]
    /// Theirs. It changes ten times a second: read it only where it shows.
    private(set) var progress: [String: FetchProgress] = [:]
    /// What else is going on.
    private var activities: [Activity] = []
    /// An alert shows it (`GitProblemAlert`).
    var problem: Problem?
    /// Why the last refresh failed, by project, until `StatusCapsule` has shown it.
    private(set) var failures: [String: Problem] = [:]

    struct Problem {
        let id = UUID()
        let title: String
        let message: String
        /// A button for it. `nil`: there's nothing to do here.
        let fix: Fix?

        enum Fix { case signIn, chooseRepositories }
    }

    private struct Activity: Equatable {
        /// `nil`: shown whatever's open, the list of projects too.
        let projectID: String?
        /// "Merging #12…", or what a refresh asks about: "Issues".
        let name: String
        let kind: Kind

        enum Kind { case change, refresh, symbols }
    }

    private func showing<Value>(_ activity: Activity, _ work: @MainActor () async throws -> Value) async rethrows -> Value {
        activities.append(activity)
        defer { if let index = activities.firstIndex(of: activity) { activities.remove(at: index) } }
        return try await work()
    }

    /// "Merging #12…", or else "Refreshing Branches and Issues…", or else "Reading Symbols…".
    func activity(in projectID: String) -> String? {
        let shown = activities.filter { $0.projectID == nil || $0.projectID == projectID }
        if let change = shown.last(where: { $0.kind == .change }) { return change.name }
        let refreshed = Set(shown.filter { $0.kind == .refresh }.map(\.name)).sorted()
        return refreshed.isEmpty ? shown.first?.name : String(localized: "Refreshing \(refreshed.formatted(.list(type: .and)))…")
    }

    /// What `StatusCapsule` shows.
    nonisolated enum Status { case work, failure }

    /// The first of these that's going on. `nil`: nothing.
    func status(of projectID: String) -> Status? {
        if downloads[projectID] != nil || activity(in: projectID) != nil { return .work }
        return failures[projectID] != nil ? .failure : nil
    }

    /// Shows that symbols are being read while `work` runs.
    func readingSymbols(projectID: String, _ work: @MainActor () async -> Void) async {
        await showing(Activity(projectID: projectID, name: String(localized: "Reading Symbols…"), kind: .symbols), work)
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
        let isSignedIn = await GitHubAuth.shared.login != nil
        let fix: Problem.Fix? = switch error {
        case ProjectError.notFoundOnGitHub, ProjectError.signedOut: isSignedIn ? .chooseRepositories : .signIn
        case let error as GitError where error.isAuthentication: isSignedIn ? .chooseRepositories : .signIn
        case ProjectError.rateLimited: isSignedIn ? nil : .signIn
        default: nil
        }
        return Problem(title: title, message: error.localizedDescription, fix: fix)
    }

    /// Shows that `name` is being refreshed while `work` runs. The first of them is another try.
    func refreshing<Value>(_ name: String, projectID: String,
                           _ work: @MainActor () async throws -> Value) async rethrows -> Value {
        if !activities.contains(where: { $0.projectID == projectID && $0.kind == .refresh }) { failures[projectID] = nil }
        return try await showing(Activity(projectID: projectID, name: name, kind: .refresh), work)
    }

    /// A pull request is being merged or closed: one at a time.
    func isChanging(_ projectID: String) -> Bool {
        activities.contains { $0.projectID == projectID && $0.kind == .change }
    }

    /// Shows `title` while `work` runs.
    func changing(_ title: String, projectID: String, _ work: @MainActor () async -> Void) async {
        await showing(Activity(projectID: projectID, name: title, kind: .change), work)
    }

    /// Shows that it's being deleted while `work` runs, which goes on for a while with the app in the background.
    func deleting(_ name: String, _ work: @MainActor () async -> Void) async {
        let task = UIApplication.shared.beginBackgroundTask()
        await showing(Activity(projectID: nil, name: String(localized: "Deleting \(name)…"), kind: .change), work)
        UIApplication.shared.endBackgroundTask(task)
    }

    /// Nothing is going on, or another branch, whose place `branch` takes.
    func canStart(branch: String?, in projectID: String) -> Bool {
        downloads[projectID] == nil || branch != nil && downloads[projectID]?.branch != nil
    }

    /// Runs `work`, unless something else is going on (see `canStart`): then, or cancelled, it
    /// throws `CancellationError`. However it ends, the views showing the project are told.
    func run(projectID: String, title: String, branch: String?,
             _ work: @escaping Work) async throws {
        guard canStart(branch: branch, in: projectID) else { throw CancellationError() }
        downloads[projectID]?.task.cancel()
        let (updates, continuation) = AsyncStream.makeStream(of: FetchProgress.self, bufferingPolicy: .bufferingNewest(1))
        let task = Task { try await work { continuation.yield($0) } }
        downloads[projectID] = Download(title: title, branch: branch, task: task)
        progress[projectID] = .start
        Task {
            // A last update can arrive late.
            for await update in updates where downloads[projectID]?.task == task { progress[projectID] = update }
        }
        let result = await task.result
        continuation.finish()
        if downloads[projectID]?.task == task {
            downloads[projectID] = nil
            progress[projectID] = nil
        }
        CloneChanges.shared.didChange(projectID)
        do { try result.get() } catch {
            if task.isCancelled { throw CancellationError() }
            // gitty can't sign in to Codeberg, which asks for it if there's no such repository.
            let isCodeberg = RepoLink.ofProject(projectID)?.forge == .codeberg
            throw isCodeberg && (error as? GitError)?.isAuthentication == true ? ProjectError.notFound : error
        }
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
        downloads[projectID]?.task.cancel()
    }
}
