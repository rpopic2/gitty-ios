import Foundation
import Observation

/// A project's branches as last listed, and which are read. One for each project, for the whole app.
@MainActor @Observable
final class ProjectBranches {
    private static var all: [String: ProjectBranches] = [:]

    static func of(_ projectID: String) -> ProjectBranches {
        if let branches = all[projectID] { return branches }
        let branches = ProjectBranches(projectID: projectID)
        all[projectID] = branches
        return branches
    }

    static func forget(_ projectID: String) {
        all[projectID] = nil
    }

    let projectID: String
    /// A view reading it is drawn again when the project changes.
    var clone: CloneRecord? {
        _ = (CloneChanges.shared.changes[projectID], refs)
        return CloneIndex.shared.record(forProject: projectID)
    }
    private(set) var refs: ProjectRefs?
    /// Those the clone has.
    private(set) var fetched: Set<String> = []
    /// When their latest commits were made, as far as known: from the clone, or as the remote told.
    private(set) var dates: [String: Date] = [:]
    @ObservationIgnored private var clonedDates: [String: Date] = [:]
    var current: String? {
        didSet { if current != oldValue { update() } }
    }
    /// The oldest commit first, to catch up in the order they were made.
    private(set) var names: [String] = []
    /// Since they last changed.
    private(set) var unread: Set<String> = []
    private(set) var merged: Set<String> = []
    /// What `findMerged` has asked about, for which commit of the default branch: not again.
    @ObservationIgnored private var askedMerged: (base: String, remote: Set<String>, here: Set<String>) = ("", [], [])
    /// Since the list was last pulled down or filtered: they stay in it until then. Saved, for opening
    /// the app again.
    private var justRead: Set<String> = [] {
        didSet { UserDefaults.standard.set(Array(justRead), forKey: "justReadBranches:" + projectID) }
    }
    /// In the list until its bookmark is taken off. The feed's other posts are here too, by their ids.
    private(set) var bookmarked: Set<String> = []
    @ObservationIgnored private var autoTask: Task<Bool, Never>?
    @ObservationIgnored private var lastAutoRefresh: (date: Date, worked: Bool)?

    private init(projectID: String) {
        self.projectID = projectID
        justRead = Set(UserDefaults.standard.stringArray(forKey: "justReadBranches:" + projectID) ?? [])
        // From before they had their times: older than any change since.
        if let old = UserDefaults.standard.stringArray(forKey: "flaggedBranches:" + projectID) {
            bookmarks = Dictionary(uniqueKeysWithValues: Set(old).map { (sharedName($0), 1) }).merging(bookmarks) { $1 }
            UserDefaults.standard.removeObject(forKey: "flaggedBranches:" + projectID)
        }
        readBookmarks()
    }

    // MARK: Bookmarks

    /// By repository, not by project: a local folder has those of the same project from its forge.
    static func bookmarksKey(of projectID: String) -> String {
        let link = RepoLink.ofProject(projectID)
        return "bookmarks:" + (link.map { "\($0.forge.host)/\($0.owner)/\($0.repo)".lowercased() } ?? projectID)
    }

    /// When each was last put on, in milliseconds, or taken off (negative): devices can then combine theirs.
    private var bookmarks: [String: Int] {
        get { UserDefaults.standard.dictionary(forKey: Self.bookmarksKey(of: projectID)) as? [String: Int] ?? [:] }
        set { CloudSync.save(newValue, forKey: Self.bookmarksKey(of: projectID)) }
    }

    /// A local folder calls the remote's branch `x` `origin/x`. Its own branches are only for folders.
    private func sharedName(_ name: String) -> String {
        guard projectID.hasPrefix("local/"), !name.contains(":") else { return name }
        return name.hasPrefix("origin/") ? String(name.dropFirst(7)) : "local:" + name
    }

    private func ownName(_ shared: String) -> String? {
        let isFolder = projectID.hasPrefix("local/")
        if shared.hasPrefix("local:") { return isFolder ? String(shared.dropFirst(6)) : nil }
        return isFolder && !shared.contains(":") ? "origin/" + shared : shared
    }

    private func readBookmarks() {
        bookmarked = Set(bookmarks.filter { $0.value > 0 }.keys.compactMap(ownName))
    }

    func toggleBookmark(_ name: String) {
        let now = Int(Date.now.timeIntervalSince1970 * 1000)
        bookmarks[sharedName(name)] = bookmarked.contains(name) ? -now : now
        // Another project may be of the same repository.
        for branches in Self.all.values { branches.readBookmarks() }
    }

    /// Another device's came.
    static func reloadSaved() {
        for branches in all.values {
            branches.readBookmarks()
            branches.update()
        }
    }

    /// All, or the unread, just read and bookmarked ones.
    func diffs(unreadOnly: Bool) -> [String] {
        names.filter { !unreadOnly || unread.contains($0) || justRead.contains($0) || bookmarked.contains($0) }
    }

    /// The remote's `name`, if it was there when last listed.
    func listed(_ name: String) -> String? {
        let own = clone?.isLocal == true ? "origin/" + name : name
        return refs?.branches.contains(own) == true ? own : nil
    }

    /// The remote's default one. A folder's repository doesn't say: `main` or `master`.
    var defaultBranch: String? {
        refs?.defaultBranch ?? ["main", "master"].first { refs?.branches.contains($0) == true }
    }

    /// With the default branch, or else the checkout.
    func comparison(for name: String) -> GitComparison {
        GitComparison(base: defaultBranch.map { .branch($0) } ?? .checkedOut, head: .branch(name))
    }

    /// What to download first for its diff: itself, or the default branch (`nil`: both are here).
    func missing(for name: String) -> String? {
        guard clone != nil else { return nil }
        return [name, defaultBranch].compactMap { $0 }.first { !fetched.contains($0) }
    }

    // MARK: Reading

    /// The commit each branch was read at ("" when the list had none): elsewhere now, it's unread.
    private var readCommits: [String: String] {
        get { UserDefaults.standard.dictionary(forKey: "readRefs:" + projectID) as? [String: String] ?? [:] }
        set { CloudSync.save(newValue, forKey: "readRefs:" + projectID) }
    }

    func markRead(_ names: [String]) {
        readCommits.merge(names.map { ($0, refs?.commits?[$0] ?? "") }) { $1 }
        justRead.formUnion(names)
        update()
    }

    func markUnread(_ name: String) {
        readCommits[name] = "unread"  // not taken out: another device's would come back
        update()
    }

    func forgetJustRead() {
        justRead = []
    }

    func update() {
        guard let refs else { return }
        let saved = savedDates, read = readCommits
        dates = (refs.commits ?? [:]).compactMapValues { saved[$0] }.merging(clonedDates) { $1 }
        names = refs.branches.sorted { dates[$0] ?? .distantPast < dates[$1] ?? .distantPast }
        unread = Set(names.filter { read[$0] != refs.commits?[$0] ?? "" })
    }

    // MARK: Listing

    /// Lists the branches and tags, from the clone or the remote, with their dates, one load at a time.
    /// Then, not waited for, the remote is asked for what's merged.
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
        // A clone without the remote's list still knows what it has.
        fetched = clone == nil ? [] : await CloneStore.shared.fetchedRefs(projectID: projectID)
        clonedDates = clone == nil ? [:] : await CloneStore.shared.branchDates(projectID: projectID)
        update()
        await fetchDates()
    }

    /// Listed again from the remote. Nothing is downloaded. A Web project's commits are asked for again
    /// too, the next time they're listed.
    func refresh() async throws {
        try await GitDownloads.shared.refreshing(String(localized: "Branches"), projectID: projectID) {
            if clone != nil {
                _ = try await CloneStore.shared.refreshRefs(projectID: projectID)
            } else {
                await GitHubHistory.shared.forget(projectID: projectID)
                _ = try await ProjectStore.shared.refs(for: projectID, refresh: true)
            }
            await load()
        }
    }

    /// Downloads what its diff needs, without checking it out.
    func download(_ name: String) async throws {
        let comparison = comparison(for: name), id = projectID
        try await GitDownloads.shared.run(projectID: id, title: String(localized: "Downloading \(name)…"), branch: name) {
            try await CloneStore.shared.download(for: comparison, projectID: id, progress: $0)
        }
    }

    /// Checks out a branch, downloading its latest commit first if it isn't in. A Web project's files
    /// are listed at it instead.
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
                // A folder's `origin/x` checks out as `x`.
                let ref = await CloneStore.shared.record(forProject: id)?.ref.name ?? ""
                _ = try await ProjectStore.shared.setRef(ref.isEmpty ? name : ref, for: id, tree: tree)
            } else {
                _ = try await ProjectStore.shared.setRef(name, for: id)
            }
            RecentNamesStore.refs.add(name, for: id)
            self.current = await ProjectStore.shared.project(id: id)?.ref ?? self.current
        }
    }

    // MARK: Deleting

    /// Its name there. `nil`: a local folder's own.
    private func remoteName(_ name: String) -> String? {
        guard projectID.hasPrefix("local/") else { return name }
        return name.hasPrefix("origin/") ? String(name.dropFirst(7)) : nil
    }

    /// Not the default one, nor the one checked out. On a remote, gitty can only sign in to GitHub.
    func canDelete(_ name: String) -> Bool {
        let remote = remoteName(name)
        return name != clone?.ref.name ?? current && remote ?? name != defaultBranch
            && (remote == nil || RepoLink.ofProject(projectID)?.forge == .github)
            && !GitDownloads.shared.active.contains(projectID)
    }

    /// To confirm.
    func deletion(of name: String) async -> BranchDeletion {
        let remote = remoteName(name)
        var warnings: [String] = []
        var isMerged = merged.contains(name)
        if let remote, let pull = await PullBranches.of(projectID).latest(from: remote) {
            isMerged = isMerged || pull.isMerged
            if pull.isOpen { warnings.append(String(localized: "Its pull request #\(String(pull.id)) is open: GitHub will close it.")) }
        }
        if !isMerged { warnings.append(String(localized: "It isn’t merged: its commits may be lost.")) }
        warnings.append(remote == nil ? String(localized: "It’s deleted from the folder on this device.")
                                      : String(localized: "It’s deleted on GitHub, for everyone."))
        return BranchDeletion(name: name, warning: warnings.joined(separator: " "))
    }

    func delete(_ name: String) {
        let remote = remoteName(name), id = projectID
        GitDownloads.shared.start(projectID: id, title: String(localized: "Deleting \(name)…"),
                                  failure: String(localized: "Couldn’t Delete the Branch")) { _ in
            if let remote {
                guard let link = RepoLink.ofProject(id), let address = link.forge.cloneURL(owner: link.owner, repo: link.repo)
                else { return }
                try await RemoteCommits.deleteBranch(remote, on: address, token: GitHubAuth.shared.token())
                try? await self.refresh()
            } else {
                try await CloneStore.shared.deleteBranch(name, projectID: id)
                await self.load()
            }
            if self.bookmarked.contains(name) { self.toggleBookmark(name) }
        }
    }

    /// For `RemoteCommits`; `nil` for a folder.
    private func gitAddress() async -> URL? {
        guard clone?.isLocal != true, let link = await ProjectStore.shared.project(id: projectID)?.link else { return nil }
        return link.forge.cloneURL(owner: link.owner, repo: link.repo)
    }

    // MARK: Merged

    /// They stay merged, so they're saved.
    private var savedMerged: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: "mergedCommits:" + projectID) ?? []) }
        set { UserDefaults.standard.set(Array(newValue), forKey: "mergedCommits:" + projectID) }
    }

    /// The remote tells whose commits are in the default branch, downloaded or not; a squashed one can
    /// only be told once it's downloaded. Each is looked at again when it or the default branch moves.
    private func findMerged() async {
        guard let base = defaultBranch else { return merged = [] }
        if clone?.isLocal == true {
            merged = await CloneStore.shared.merged(names, into: base, projectID: projectID)
            return
        }
        guard let listed = refs?.commits, let baseCommit = listed[base] else { return }
        if askedMerged.base != baseCommit { askedMerged = (baseCommit, [], []) }
        var found: Set<String> = []
        func keep(_ ids: Set<String>) {
            found = savedMerged.union(ids).intersection(listed.values)
            if !ids.isEmpty { savedMerged = found }
            merged = Set(names.filter { listed[$0].map(found.contains) == true })
        }
        keep([])

        let ids = Set(names.compactMap { listed[$0] }).subtracting(found).subtracting(askedMerged.remote)
            .subtracting([baseCommit])  // just made: nothing of its own yet
        if !ids.isEmpty, let remote = await gitAddress(),
           let unmerged = try? await RemoteCommits.unmerged(Array(ids), into: baseCommit, from: remote,
                                                            token: GitHubAuth.shared.token()) {
            guard askedMerged.base == baseCommit else { return }  // it moved meanwhile: asked again
            askedMerged.remote.formUnion(ids)
            keep(ids.subtracting(unmerged))
        }
        if clone != nil, fetched.contains(base) {
            let unasked = names.filter { name in
                guard fetched.contains(name), let id = listed[name] else { return false }
                return !found.contains(id) && !askedMerged.here.contains(id)
            }
            if !unasked.isEmpty {
                let here = await CloneStore.shared.merged(unasked, into: base, projectID: projectID)
                guard askedMerged.base == baseCommit else { return }
                askedMerged.here.formUnion(unasked.compactMap { listed[$0] })
                keep(Set(here.compactMap { listed[$0] }))
            }
        }
    }

    // MARK: Dates

    /// By hash: they never change, so each is asked for once.
    private var savedDates: [String: Date] {
        get { UserDefaults.standard.dictionary(forKey: "commitDates:" + projectID) as? [String: Date] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: "commitDates:" + projectID) }
    }

    /// Asks the remote for the missing ones. Failing says nothing: it's tried again next time.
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

    /// At most once a minute, if Settings says so on this network. Not a local folder's. Failing says
    /// nothing.
    /// - Returns: whether they're the latest.
    @discardableResult
    func updateAutomatically() async -> Bool {
        if let autoTask { return await autoTask.value }
        guard clone?.isLocal != true else {
            if refs == nil { await load() }
            return true
        }
        guard !GitDownloads.shared.active.contains(projectID) else { return false }
        if let lastAutoRefresh, lastAutoRefresh.date.timeIntervalSinceNow > -60 { return lastAutoRefresh.worked }
        let task = Task {
            defer { autoTask = nil }
            let isAllowed = await AutoUpdate.refresh.isAllowed()
            // What the clone knows shows until the remote answers.
            if refs == nil, clone?.remoteRefs != nil || !isAllowed { await load() }
            guard isAllowed else { return false }
            let worked = (try? await refresh()) != nil
            lastAutoRefresh = (.now, worked)
            return worked
        }
        autoTask = task
        return await task.value
    }

    /// What was asked for goes first.
    func stopUpdating() {
        autoTask?.cancel()
    }
}
