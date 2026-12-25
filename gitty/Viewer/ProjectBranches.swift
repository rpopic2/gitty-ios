import Foundation
import Observation

/// A project's branches as last listed, and which are read: what the capsule's hold
/// menu and the Branches page show. One for each project, for the whole app.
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
    /// The project's clone, if it's cloned, as it is now: a view showing it does again when the
    /// project changes or its branches are listed.
    var clone: CloneRecord? {
        _ = (CloneChanges.shared.changes[projectID], refs)
        return CloneIndex.shared.record(forProject: projectID)
    }
    /// Branches and tags (`nil`: not listed yet).
    private(set) var refs: ProjectRefs?
    /// A cloned project's branches and tags the clone has downloaded (the others need a pull).
    private(set) var fetched: Set<String> = []
    /// When the branches' latest commits were made, as far as known: the downloaded ones' from the
    /// clone, the others' as the remote told.
    private(set) var dates: [String: Date] = [:]
    @ObservationIgnored private var clonedDates: [String: Date] = [:]
    /// The branch checked out.
    var current: String? {
        didSet { if current != oldValue { update() } }
    }
    /// The branches but the default one, the oldest commit first, to catch up in the order they were made.
    private(set) var others: [String] = []
    /// Those not read since they last changed: a blue dot.
    private(set) var unread: Set<String> = []
    /// Those merged into the default branch, as far as known.
    private(set) var merged: Set<String> = []
    /// What `findMerged` has asked about, and for which commit of the default branch: not again.
    @ObservationIgnored private var askedMerged: (base: String, remote: Set<String>, here: Set<String>) = ("", [], [])
    /// Those read since the list was last pulled down or filtered: they stay in it until then
    /// (saved, so opening the app again doesn't take them away).
    private var justRead: Set<String> = [] {
        didSet { UserDefaults.standard.set(Array(justRead), forKey: "justReadBranches:" + projectID) }
    }
    /// Flagged, to come back to: a flag, and in the list until it's taken off.
    private(set) var flagged: Set<String> = [] {
        didSet { UserDefaults.standard.set(Array(flagged), forKey: "flaggedBranches:" + projectID) }
    }
    /// The branch being downloaded for its diff, or checked out.
    var downloading: String? { GitDownloads.shared.branches[projectID] }
    @ObservationIgnored private var autoTask: Task<Void, Never>?
    @ObservationIgnored private var lastAutoRefresh: Date?

    private init(projectID: String) {
        self.projectID = projectID
        justRead = Set(UserDefaults.standard.stringArray(forKey: "justReadBranches:" + projectID) ?? [])
        flagged = Set(UserDefaults.standard.stringArray(forKey: "flaggedBranches:" + projectID) ?? [])
    }

    /// The Branches page's rows: all, or the unread ones, those just read and those flagged.
    func diffs(unreadOnly: Bool) -> [String] {
        others.filter { !unreadOnly || unread.contains($0) || justRead.contains($0) || flagged.contains($0) }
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

    /// The commit each branch was at when it was read ("" when the list had none): one that's
    /// elsewhere now is unread.
    private var readCommits: [String: String] {
        get { UserDefaults.standard.dictionary(forKey: "readRefs:" + projectID) as? [String: String] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: "readRefs:" + projectID) }
    }

    func markRead(_ names: [String]) {
        readCommits.merge(names.map { ($0, refs?.commits?[$0] ?? "") }) { $1 }
        justRead.formUnion(names)
        update()
    }

    func markUnread(_ name: String) {
        readCommits[name] = nil
        update()
    }

    func toggleFlag(_ name: String) {
        flagged.formSymmetricDifference([name])
    }

    /// The page pulled down or filtered again: the ones just read go.
    func forgetJustRead() {
        justRead = []
    }

    /// From the list and what's been read, as they are now.
    func update() {
        guard let refs else { return }
        let saved = savedDates, read = readCommits
        dates = (refs.commits ?? [:]).compactMapValues { saved[$0] }.merging(clonedDates) { $1 }
        others = refs.branches.filter { $0 != defaultBranch ?? current }
            .sorted { dates[$0] ?? .distantPast < dates[$1] ?? .distantPast }
        unread = Set(others.filter { read[$0] != refs.commits?[$0] ?? "" })
    }

    // MARK: Listing

    /// The branches and tags: a cloned project's from the clone (listed from the remote when
    /// cloning and on each pull or refresh; now, if it never was), with which ones it has
    /// downloaded; a Web project's from GitHub. One at a time: the next finds what the last one did.
    /// Then, not waited for, the remote is asked for what the list doesn't say.
    func load(refresh: Bool = false) async {
        let last = listing
        let task = Task {
            await last?.value
            await list(refresh: refresh)
        }
        listing = task
        await task.value
        let lastAsked = asking
        asking = Task {
            await lastAsked?.value
            await fetchDates()
            await findMerged()
        }
    }

    @ObservationIgnored private var listing: Task<Void, Never>?
    @ObservationIgnored private var asking: Task<Void, Never>?

    private func list(refresh: Bool) async {
        if let clone, !clone.isLocal {
            if let listed = clone.remoteRefs {
                refs = listed
            } else if let listed = try? await CloneStore.shared.refreshRefs(projectID: projectID) {
                refs = listed
            }
        } else if let listed = try? await ProjectStore.shared.refs(for: projectID, refresh: refresh) {
            refs = listed
        }
        // Whatever the list came from: a clone without the remote's list still knows what it has.
        fetched = clone == nil ? [] : await CloneStore.shared.fetchedRefs(projectID: projectID)
        clonedDates = clone == nil ? [:] : await CloneStore.shared.branchDates(projectID: projectID)
        update()
    }

    /// Listed again from the remote (a clone's gone ones deleted), nothing downloaded.
    func refresh() async throws {
        if clone != nil {
            try await CloneStore.shared.refreshRefs(projectID: projectID)
        } else {
            _ = try await ProjectStore.shared.refs(for: projectID, refresh: true)
        }
        await load()
    }

    /// Downloads what a branch's diff needs, without switching to it. Cancelled, it throws
    /// `CancellationError`.
    func download(_ name: String) async throws {
        let comparison = comparison(for: name), id = projectID
        try await GitDownloads.shared.run(projectID: id, title: String(localized: "Downloading \(name)…"), branch: name) {
            try await CloneStore.shared.download(for: comparison, projectID: id, progress: $0)
        }
    }

    /// Checks out a branch: in the clone (or your folder), downloading its latest commit first if
    /// it isn't in; a Web project's files are listed at it instead. The Code
    /// level follows (`CodeDocumentModel.projectChanged`). Cancelled, it throws `CancellationError`.
    func checkOut(_ name: String) async throws {
        guard let old = await ProjectStore.shared.project(id: projectID), old.ref != name else { return }
        var moved = old
        moved.ref = name
        guard let prefix = moved.rawURL(for: "")?.absoluteString else { return }
        let id = projectID, isCloned = clone != nil, isHere = fetched.contains(name)
        try await GitDownloads.shared.run(projectID: id, title: String(localized: "Checking Out \(name)…"), branch: name) { progress in
            if isCloned {
                let tree = try await CloneStore.shared.switchTo(.branch(name), projectID: id, rawPrefix: prefix,
                                                                pulling: !isHere, progress: progress)
                // The branch checked out now (your folder's `origin/x` checks out as `x`).
                let ref = await CloneStore.shared.record(forProject: id)?.ref.name ?? ""
                _ = try await ProjectStore.shared.setRef(ref.isEmpty ? name : ref, for: id, tree: tree)
            } else {
                _ = try await ProjectStore.shared.setRef(name, for: id)
            }
            RecentNamesStore.refs.add(name, for: id)
            self.current = await ProjectStore.shared.project(id: id)?.ref ?? self.current
        }
    }

    /// Where Git's protocol is asked about commits (`RemoteCommits`); `nil` for a folder.
    private func gitAddress() async -> URL? {
        guard clone?.isLocal != true, let link = await ProjectStore.shared.project(id: projectID)?.link else { return nil }
        return link.forge.cloneURL(owner: link.owner, repo: link.repo)
    }

    // MARK: Merged

    /// The commits known to be merged: they stay so, so they're saved.
    private var savedMerged: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: "mergedCommits:" + projectID) ?? []) }
        set { UserDefaults.standard.set(Array(newValue), forKey: "mergedCommits:" + projectID) }
    }

    /// Finds which branches are merged. The remote tells whose commits are in the default branch,
    /// downloaded or not; one squashed as it was merged can only be told once it's downloaded.
    /// Each is looked at again when the default branch or it has moved.
    private func findMerged() async {
        guard let base = defaultBranch else { return merged = [] }
        if clone?.isLocal == true {
            merged = await CloneStore.shared.merged(others, into: base, projectID: projectID)
            return
        }
        guard let listed = refs?.commits, let baseCommit = listed[base] else { return }
        if askedMerged.base != baseCommit { askedMerged = (baseCommit, [], []) }
        var found: Set<String> = []
        func keep(_ ids: Set<String>) {
            found = savedMerged.union(ids).intersection(listed.values)
            if !ids.isEmpty { savedMerged = found }
            merged = Set(others.filter { listed[$0].map(found.contains) == true })
        }
        keep([])

        let ids = Set(others.compactMap { listed[$0] }).subtracting(found).subtracting(askedMerged.remote)
            .subtracting([baseCommit])  // just made: nothing of its own yet
        if !ids.isEmpty, let remote = await gitAddress(),
           let unmerged = try? await RemoteCommits.unmerged(Array(ids), into: baseCommit, from: remote,
                                                            token: GitHubAuth.shared.token()) {
            guard askedMerged.base == baseCommit else { return }  // it moved meanwhile: asked again
            askedMerged.remote.formUnion(ids)
            keep(ids.subtracting(unmerged))
        }
        if clone != nil, fetched.contains(base) {
            let names = others.filter { name in
                guard fetched.contains(name), let id = listed[name] else { return false }
                return !found.contains(id) && !askedMerged.here.contains(id)
            }
            if !names.isEmpty {
                let here = await CloneStore.shared.merged(names, into: base, projectID: projectID)
                guard askedMerged.base == baseCommit else { return }
                askedMerged.here.formUnion(names.compactMap { listed[$0] })
                keep(Set(here.compactMap { listed[$0] }))
            }
        }
    }

    // MARK: Dates

    /// The dates of commits that aren't downloaded, by hash: they never change, so each is asked
    /// for once.
    private var savedDates: [String: Date] {
        get { UserDefaults.standard.dictionary(forKey: "commitDates:" + projectID) as? [String: Date] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: "commitDates:" + projectID) }
    }

    /// Asks the remote for the dates still missing (`RemoteCommits`). Failing says nothing: it's
    /// tried again next time.
    private func fetchDates() async {
        let listed = Set((refs?.commits ?? [:]).filter { clonedDates[$0.key] == nil }.values)
        let saved = savedDates.filter { listed.contains($0.key) }
        let missing = listed.subtracting(saved.keys)
        guard !missing.isEmpty, let remote = await gitAddress(),
              let fetched = try? await RemoteCommits.dates(of: Array(missing), from: remote, token: GitHubAuth.shared.token())
        else { return }
        savedDates = saved.merging(fetched) { $1 }
        update()
    }

    // MARK: By itself

    /// As the app opens or is come back to (at most once a minute): lists the branches, if
    /// Settings says so on this network. Not your folder's: its repository changes only when you
    /// ask. Failing says nothing: it's tried again next time.
    func updateAutomatically() {
        guard autoTask == nil, !GitDownloads.shared.active.contains(projectID), clone?.isLocal != true else { return }
        if let lastAutoRefresh, lastAutoRefresh.timeIntervalSinceNow > -60 { return }
        lastAutoRefresh = .now
        autoTask = Task {
            if await AutoUpdate.isAllowed(AutoUpdate.refreshKey) {
                try? await refresh()
            } else if refs == nil {
                await load()
            }
            autoTask = nil
        }
    }

    /// Git does one thing at a time: what was asked for goes first.
    func stopUpdating() {
        autoTask?.cancel()
    }
}
