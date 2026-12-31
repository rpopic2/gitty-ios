import Foundation
import Observation

/// A project's issues for its feed. What was listed last is saved, to show while they load.
@MainActor @Observable
final class FeedIssues {
    private static var all: [String: FeedIssues] = [:]

    static func of(_ projectID: String) -> FeedIssues {
        if let issues = all[projectID] { return issues }
        let issues = FeedIssues(projectID: projectID)
        all[projectID] = issues
        return issues
    }

    static func forget(_ projectID: String) {
        all[projectID] = nil
        try? FileManager.default.removeItem(at: file(of: projectID))
    }

    /// `nil` if they weren't asked for and none are saved, or the forge has none.
    private(set) var list: PagedList<Issue>?
    /// What last happened to each issue.
    private(set) var changes: [Int: IssueChange] = [:]
    /// A Web project's: a clone has them.
    private var commits: [GitCommit] = []
    /// The branch those are on.
    private var ref: String?
    /// When all of the feed was asked for last, issues or not.
    @ObservationIgnored var askedAt = Date.distantPast
    private let projectID: String

    /// By itself, it's asked for once a minute at most, unless it failed.
    var isDue: Bool { askedAt.timeIntervalSinceNow < -60 || list?.errorMessage != nil }

    private init(projectID: String) {
        self.projectID = projectID
    }

    func commits(on ref: String?) -> [GitCommit] { ref == self.ref ? commits : [] }

    /// What last happened to it, under its post: the last one is always what updated it.
    func updates(of issue: Issue) -> [IssueEvent] {
        guard issue.isUpdated else { return [] }
        let change = changes[issue.id]
        if let change, change.explains(issue) { return change.events }
        let updated = IssueEvent(id: "updated", content: .action(AttributedString(localized: "Updated"),
                                                                 symbolImage: "arrow.clockwise", date: issue.date))
        return Array(((change?.events ?? []) + [updated]).suffix(3))
    }

    /// The first page again, or for the first time.
    func refresh() async {
        let list = self.list ?? makeList([])
        self.list = list
        await GitDownloads.shared.refreshing(String(localized: "Issues"), projectID: projectID) {
            await list.refresh()
        }
    }

    /// Its page has loaded it again, so it's been seen.
    /// - Parameter events: all that happened to it, or none if that isn't known.
    func update(_ issue: Issue, events: [IssueEvent]) {
        list?.put(issue)
        let last = events.filter { $0.content.date != nil }.suffix(3)
        if let date = last.last?.content.date {
            changes[issue.id] = IssueChange(events: Array(last), date: date, pullReopened: changes[issue.id]?.pullReopened)
        }
        FeedPlace.of(projectID).see(FeedPlace.Post(id: "issue:\(issue.id)", date: issue.date))
    }

    private func makeList(_ saved: [Issue]) -> PagedList<Issue> {
        PagedList(saved: saved) { [weak self] page in try await self?.load(page) ?? [] }
    }

    private func load(_ page: Int) async throws -> [Issue] {
        guard let link = await ProjectStore.shared.project(id: projectID)?.forgeLink,
              let service = link.forge.issues(of: link) else { return [] }
        let found = try await service.issues(page: page, onlyOpen: false)
        let known = list?.items ?? []
        let changed = found.filter { issue in
            let isTold = changes[issue.id]?.explains(issue) == true
                && known.contains { $0.id == issue.id && $0.date == issue.date }
            return issue.isUpdated && !isTold
        }
        // With what the posts show under them, or they'd grow.
        async let told = service.lastChanges(of: changed, page: page)
        if page == 1 { await PullBranches.of(projectID).loadLatest() }
        let latest = (try? await told) ?? [:]
        changes.merge(latest) { $1.date < $0.date ? $0 : $1 }  // what was known may be later
        for issue in changed {
            guard let change = changes[issue.id], change.isOnlyReopened(issue) else { continue }
            FeedPlace.of(projectID).keepSeen("issue:\(issue.id)", from: change.date, to: issue.date)
        }
        return found
    }

    // MARK: Saved

    private nonisolated struct Saved: Codable, Sendable {
        let issues: [Issue]
        let changes: [Int: IssueChange]
        let commits: [GitCommit]
        let ref: String?
    }

    private static func file(of projectID: String) -> URL {
        URL.cachesDirectory.appending(path: "Feed/\(String(CodeSymbol.fileHash(projectID), radix: 16)).json")
    }

    /// Once: later, what's here is newer.
    func readSaved() async {
        guard list == nil, commits.isEmpty else { return }
        let file = Self.file(of: projectID)
        let saved = await Task.detached(priority: .userInitiated) {
            (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Saved.self, from: $0) }
        }.value
        guard let saved, list == nil, commits.isEmpty else { return }
        if !saved.issues.isEmpty { list = makeList(saved.issues) }
        changes = saved.changes
        commits = saved.commits
        ref = saved.ref
    }

    /// - Parameter date: how far they're all read. Those after it are saved, and a page at least.
    func save(commits: [GitCommit], on ref: String?, readTo date: Date) {
        self.commits = Array(commits.prefix(issuePageSize))
        self.ref = ref
        let listed = list?.unbroken ?? [], unread = listed.prefix { $0.date > date }.count
        let issues = Array(listed.prefix(max(issuePageSize, unread))), ids = Set(issues.map(\.id))
        let saved = Saved(issues: issues, changes: changes.filter { ids.contains($0.key) }, commits: self.commits, ref: ref)
        let file = Self.file(of: projectID)
        Task.detached(priority: .utility) {
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? JSONEncoder().encode(saved).write(to: file, options: .atomic)
        }
    }
}
