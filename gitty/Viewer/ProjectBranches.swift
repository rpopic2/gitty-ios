import Foundation
import Observation

/// A project's branches as last listed, and which are read: what the sidebar (the branch row, the
/// picker, Diffs' count) and the Diffs page show. One for each project, for the whole app.
@MainActor @Observable
final class ProjectBranches {
    private static var all: [String: ProjectBranches] = [:]

    static func of(_ projectID: String) -> ProjectBranches {
        if let branches = all[projectID] { return branches }
        let branches = ProjectBranches(projectID: projectID)
        all[projectID] = branches
        return branches
    }

    let projectID: String
    /// The project's clone, if it's cloned.
    var clone: CloneRecord?
    /// Branches and tags (`nil`: not listed yet).
    private(set) var refs: ProjectRefs?
    /// A cloned project's branches and tags the clone has downloaded (the others need a pull).
    private(set) var fetched: Set<String> = []
    /// When the branches' latest commits were made, as far as known.
    private(set) var dates: [String: Date] = [:]
    /// The branch checked out: its new commits are Pull's to tell, so it counts as read.
    var current: String? {
        didSet { if current != oldValue { update() } }
    }
    /// The branches but the default one, the latest first.
    private(set) var others: [String] = []
    /// Those not read since they last changed: a blue dot.
    private(set) var unread: Set<String> = []
    /// Those read since the branches were last listed: they stay among the unread until then.
    private var justRead: Set<String> = []
    /// The branch being downloaded for its diff (tapped, or by itself: `updateAutomatically`).
    private(set) var downloading: String?
    @ObservationIgnored private var autoTask: Task<Void, Never>?
    @ObservationIgnored private var lastAutoRefresh: Date?

    private init(projectID: String) {
        self.projectID = projectID
    }

    /// Diffs' rows: all, the latest first; or the unread ones and those just read, the oldest
    /// first, to catch up in the order they were made (those with no date known last).
    func diffs(unreadOnly: Bool) -> [String] {
        guard unreadOnly else { return others }
        let rows = others.filter { unread.contains($0) || justRead.contains($0) }
        return rows.filter { dates[$0] != nil }.reversed() + rows.filter { dates[$0] == nil }
    }

    /// The branch diffs are against, as a pull request's: the remote's default one. A folder's
    /// repository doesn't say: `main` or `master`.
    var defaultBranch: String? {
        refs?.defaultBranch ?? ["main", "master"].first { refs?.branches.contains($0) == true }
    }

    /// A branch's diff: with the default branch (with none, the checkout).
    func comparison(for name: String) -> GitComparison {
        GitComparison(base: defaultBranch.map { .branch($0) } ?? .checkedOut, head: .branch(name))
    }

    /// The branch to download first for a branch's diff: itself, or the default one (`nil`:
    /// both are here).
    func missing(for name: String) -> String? {
        guard clone != nil else { return nil }
        return [name, defaultBranch].compactMap { $0 }.first { !fetched.contains($0) }
    }

    // MARK: Reading

    func markRead(_ names: [String]) {
        RefDatesStore.standard.markRead(names, for: projectID)
        justRead.formUnion(names)
        update()
    }

    func markUnread(_ name: String) {
        RefDatesStore.standard.markUnread(name, for: projectID)
        update()
    }

    /// Read, and out of the unread ones now.
    func remove(_ name: String) {
        RefDatesStore.standard.markRead([name], for: projectID)
        justRead.remove(name)
        update()
    }

    /// Diffs filtered again: the ones just read go.
    func forgetJustRead() {
        justRead = []
    }

    /// From the list and what's been read, as they are now.
    func update() {
        guard let refs else { return }
        let store = RefDatesStore.standard
        store.note(refs, current: current, for: projectID)
        others = store.newestFirst(refs.branches.filter { $0 != defaultBranch ?? current }, commitDates: dates, for: projectID)
        unread = store.unread(in: refs, for: projectID).intersection(others)
    }

    // MARK: Listing

    /// The branches and tags: a cloned project's from the clone (listed from the remote when
    /// cloning and on each pull or refresh; now, if it never was), with which ones it has
    /// downloaded; a Web project's from GitHub.
    func load(refresh: Bool = false) async {
        clone = await CloneStore.shared.record(forProject: projectID)
        if let clone, !clone.isLocal {
            if let listed = clone.remoteRefs {
                refs = listed
            } else if let listed = try? await CloneStore.shared.refreshRefs(projectID: projectID) {
                refs = listed
                self.clone = await CloneStore.shared.record(forProject: projectID)
            }
        } else if let listed = try? await ProjectStore.shared.refs(for: projectID, refresh: refresh) {
            refs = listed
            if refresh { justRead = [] }
        }
        // Whatever the list came from: a clone without the remote's list still knows what it has.
        if clone != nil {
            fetched = await CloneStore.shared.fetchedRefs(projectID: projectID)
        }
        let known = clone == nil ? [:] : await CloneStore.shared.branchDates(projectID: projectID)
        setDates(known)
        update()
        if await fetchDates(besides: known) {
            setDates(known)
            update()
        }
    }

    /// Listed again from the remote (a clone's gone ones deleted), nothing downloaded but the
    /// first unread ones, if Settings says so.
    func refresh() async throws {
        try await list()
        updateAutomatically(refreshing: false)
    }

    private func list() async throws {
        clone = await CloneStore.shared.record(forProject: projectID)  // a clone never asks GitHub's API
        if clone != nil {
            try await CloneStore.shared.refreshRefs(projectID: projectID)
            justRead = []
            await load()
        } else {
            refs = try await ProjectStore.shared.refs(for: projectID, refresh: true)
            justRead = []
            await load()
        }
    }

    /// Downloads what a branch's diff needs, without switching to it.
    func download(_ name: String) async throws {
        stopUpdating()
        downloading = name
        defer { if downloading == name { downloading = nil } }
        try await CloneStore.shared.download(for: comparison(for: name), projectID: projectID)
        ProjectSizes.shared.invalidate(projectID)
        fetched = await CloneStore.shared.fetchedRefs(projectID: projectID)
    }

    // MARK: Dates

    /// The dates of commits that aren't downloaded, by hash: they never change, so each is asked
    /// for once.
    private var savedDates: [String: Date] {
        get { UserDefaults.standard.dictionary(forKey: "commitDates:" + projectID) as? [String: Date] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: "commitDates:" + projectID) }
    }

    /// The downloaded branches' dates, and the others' as far as they're saved.
    private func setDates(_ known: [String: Date]) {
        let saved = savedDates
        dates = (refs?.commits ?? [:]).compactMapValues { saved[$0] }.merging(known) { $1 }
    }

    /// Asks the remote for the dates still missing (`CommitDates`). Failing says nothing: it's
    /// tried again next time. Returns whether any came.
    private func fetchDates(besides known: [String: Date]) async -> Bool {
        let listed = Set((refs?.commits ?? [:]).filter { known[$0.key] == nil }.values)
        let saved = savedDates.filter { listed.contains($0.key) }
        let missing = listed.subtracting(saved.keys)
        guard !missing.isEmpty, clone?.isLocal != true,
              let link = await ProjectStore.shared.project(id: projectID)?.link,
              let remote = link.forge.cloneURL(owner: link.owner, repo: link.repo),
              let fetched = try? await CommitDates.fetch(Array(missing), from: remote, token: GitHubAuth.shared.token())
        else { return false }
        savedDates = saved.merging(fetched) { $1 }
        return true
    }

    // MARK: By itself

    /// As the app opens or is come back to (at most once a minute): lists the branches, then
    /// downloads the first unread ones, each if Settings says so on this network. Not your
    /// folder's: its repository changes only when you ask. Failing says nothing: it's tried again
    /// next time.
    func updateAutomatically(refreshing: Bool) {
        guard autoTask == nil, !GitDownloads.shared.active.contains(projectID), clone?.isLocal != true else { return }
        if refreshing {
            if let lastAutoRefresh, lastAutoRefresh.timeIntervalSinceNow > -60 { return }
            lastAutoRefresh = .now
        }
        autoTask = Task {
            if refreshing, await AutoUpdate.isAllowed(AutoUpdate.refreshKey) {
                try? await list()
            } else if refs == nil {
                await load()
            }
            await downloadDiffs()
            autoTask = nil
        }
    }

    /// Git does one thing at a time: what was asked for goes first.
    func stopUpdating() {
        autoTask?.cancel()
    }

    /// The first 5 unread, so they open at once.
    private func downloadDiffs() async {
        guard clone != nil, await AutoUpdate.isAllowed(AutoUpdate.downloadKey) else { return }
        let waiting = diffs(unreadOnly: true).filter(unread.contains).prefix(5).filter { missing(for: $0) != nil }
        guard !waiting.isEmpty else { return }
        for name in waiting where !Task.isCancelled {
            downloading = name
            try? await CloneStore.shared.downloadForDiff(comparison(for: name), projectID: projectID)
            if downloading == name { downloading = nil }
        }
        ProjectSizes.shared.invalidate(projectID)
        await load()
    }
}
