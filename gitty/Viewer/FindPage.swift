import SwiftUI

/// What can be searched besides symbols (`StackSearch`).
nonisolated enum FindKind: String, Codable, CaseIterable, Sendable {
    /// As in the search menu, from the bottom up.
    case commit, branch, issue

    var title: String {
        switch self {
        case .issue: String(localized: "PR / Issue")
        case .commit: String(localized: "Commit")
        case .branch: String(localized: "Branch")
        }
    }

    var symbolImage: String {
        switch self {
        case .issue: "smallcircle.filled.circle"
        case .commit: "plusminus"
        case .branch: "arrow.triangle.branch"
        }
    }

    var placeholder: String {
        switch self {
        case .issue: String(localized: "Words or Number")
        case .commit: String(localized: "Message, Author or Hash")
        case .branch: String(localized: "Branch")
        }
    }

    /// Those the project has.
    static func kinds(for projectID: String) -> [FindKind] {
        let record = CloneIndex.shared.record(forProject: projectID)
        let link = RepoLink.ofProject(projectID)
        return allCases.filter { kind in
            switch kind {
            case .issue: link != nil
            case .commit, .branch: record.map { CloneIndex.shared.isRepository($0) } ?? (link?.forge.hasWebAPI == true)
            }
        }
    }
}

/// A search's page: commits and branches as it's typed, issues on Return, a request each time. Before that,
/// the latest are listed.
struct FindPage: View {
    @Bindable var model: FindModel
    let branches: ProjectBranches
    let stackActions: StackActions
    /// With what's known of it.
    let onOpenIssue: (Int, Issue?) -> Void
    @State private var isEditing: Bool
    @State private var isBarHidden = false
    @State private var toDelete: BranchDeletion?
    @Environment(DiffRequests.self) private var diffRequests: DiffRequests?

    init(model: FindModel, branches: ProjectBranches, stackActions: StackActions,
         onOpenIssue: @escaping (Int, Issue?) -> Void) {
        self.model = model
        self.branches = branches
        self.stackActions = stackActions
        self.onOpenIssue = onOpenIssue
        // Come forward to again, it's not being typed anymore.
        _isEditing = State(initialValue: model.isBlank)
    }

    var body: some View {
        BarPage(isHidden: $isBarHidden) {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(uiColor: .systemGroupedBackground))
        } bar: { isMenuOpen in
            if !isEditing {
                StackCaption(symbolImage: model.symbolImage, title: model.title,
                             actions: stackActions, isMenuOpen: isMenuOpen, onEditSearch: { isEditing = true }) {}
            }
        }
        .overlay {
            if isEditing {
                SymbolSearchEditor(query: $model.query, isSearching: model.isPending,
                                   placeholder: model.kind.placeholder, isCode: false,
                                   onClose: { isEditing = false }, onSubmit: submit)
            }
        }
        .modifier(DeleteBranchDialog(deletion: $toDelete, branches: branches))
        .task(id: model.isBlank ? branches.bookmarked : nil) {
            if model.isBlank { await model.loadYours() }
        }
        .onChange(of: branches.refs?.branches) { model.branchesChanged() }
        .onChange(of: CloneChanges.shared.changes[branches.projectID]) { model.projectChanged() }
    }

    @ViewBuilder
    private var content: some View {
        if model.isBlank || !model.results.isEmpty {
            List {
                if model.isBlank { yours }
                let recent = model.isBlank ? RecentPages.of(branches.projectID).posts(of: model.kind) : []
                if !recent.isEmpty {
                    Section("Recent") { ForEach(recent) { row($0) } }
                }
                if model.isBlank, let list = model.openIssues {
                    openIssues(list)
                } else if model.isBlank, model.searched != "" {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                } else {
                    results
                }
            }
            .listStyle(.insetGrouped)
            .contentMargins(.bottom, StackCaption<EmptyView>.height + 40, for: .scrollContent)
            .id(model.searched)  // from the top again
        } else if let message = model.errorMessage {
            ContentUnavailableView("Couldn’t Search", systemImage: model.kind.symbolImage, description: Text(message))
        } else if model.isPending {
            ProgressView()
        } else if model.searched == model.text {
            ContentUnavailableView {
                Label("No Results", systemImage: "magnifyingglass")
            } actions: {
                furtherBack
            }
        } else {
            ContentUnavailableView("Press Return to Search", systemImage: "magnifyingglass")
        }
    }

    @ViewBuilder
    private func row(_ item: PostItem) -> some View {
        switch item {
        case .commit(let commit):
            CommitButton(commit: commit) { open(item) }
        case .branch(let name):
            BranchRow(name: name, branches: branches, toDelete: $toDelete) { open(item) }
        case .issue:
            PostRow(item, in: branches) { open(item) }
        }
    }

    @ViewBuilder
    private var yours: some View {
        section("Reviews Asked of You", model.toDo?.reviews ?? [])
        section("Assigned to You", model.toDo?.assigned ?? [])
        section("Your Pull Requests", model.toDo?.pulls ?? [])
        let bookmarks = model.bookmarks.filter { branches.bookmarked.contains($0.key) }.values
            .map { (item: $0, date: $0.date(in: branches) ?? .distantPast) }
            .sorted { ($0.date, $0.item.id) > ($1.date, $1.item.id) }
        if !bookmarks.isEmpty {
            Section("Bookmarks") {
                ForEach(bookmarks, id: \.item.id) { item, _ in
                    if case .branch = item {
                        row(item)  // swipes by itself
                    } else {
                        row(item).swipeActions {
                            Button("Remove Bookmark", systemImage: "bookmark.slash") { branches.toggleBookmark(item.id) }
                                .tint(.orange)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func section(_ title: LocalizedStringKey, _ issues: [Issue]) -> some View {
        if !issues.isEmpty {
            Section(title) { ForEach(issues) { row(.issue($0)) } }
        }
    }

    private var results: some View {
        Section {
            ForEach(model.results) { row($0) }
            if let message = model.errorMessage {
                Text(message).foregroundStyle(.red)
            } else if model.hasMore, !model.asksForMore {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .onAppear { model.showMore() }
                    .id(model.results.count)
            } else {
                furtherBack
            }
        }
    }

    /// The clone's start is reached: older ones are a download.
    @ViewBuilder
    private var furtherBack: some View {
        if model.hasMore {
            Button("Look Further Back", systemImage: "arrow.down.circle") { model.showMore() }
                .disabled(model.isPending)
        } else if model.canFetchOlder {
            Button("Fetch Older Commits", systemImage: "arrow.down.circle") {
                GitDownloads.shared.fetchOlder(projectID: branches.projectID)
            }
            .disabled(GitDownloads.shared.downloads[branches.projectID] != nil)
        }
    }

    /// The latest to change first.
    private func openIssues(_ list: PagedList<Issue>) -> some View {
        Section("Open") {
            ForEach(list.items) { issue in
                row(.issue(issue))
            }
            if let message = list.errorMessage {
                Text(message).foregroundStyle(.red)
            } else if list.hasMore {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .onAppear { Task { await list.more(fromStart: false) } }
                    .id(list.items.count)  // a new one for each page: the same one wouldn't appear again
            } else if list.items.isEmpty {
                Text("None").foregroundStyle(.secondary)
            }
        }
    }

    private func submit() {
        let text = model.text
        if model.kind == .issue, let number = Int(text.hasPrefix("#") ? String(text.dropFirst()) : text) {
            onOpenIssue(number, nil)
        } else {
            model.submit()
        }
    }

    private func open(_ item: PostItem) {
        switch item {
        case .commit(let commit):
            if let file = model.file {
                diffRequests?.showFile(file, line: nil, of: commit)
            } else {
                diffRequests?.showCommit(commit)
            }
        case .branch(let name): diffRequests?.showComparison(branches.comparison(for: name))
        case .issue(let issue): onOpenIssue(issue.id, issue)
        }
    }
}

/// Kept with its page.
@MainActor @Observable
final class FindModel: StackPageContent {
    /// What's listed at first, and added each time the end is reached. A Web project's commits are a
    /// request for each hundred.
    private static let step = 100
    /// Looked through at most.
    private static let maxCommits = 20_000

    let kind: FindKind
    /// Only the commits that changed it: its history. From the repository's root.
    let file: String?
    var query: String {
        didSet { if query != oldValue { changed() } }
    }
    private(set) var results: [PostItem] = []
    /// What `results` are for. `nil`: nothing yet.
    private(set) var searched: String?
    private(set) var isPending = false
    private(set) var errorMessage: String?
    /// Listed before anything's typed. Commits and branches: what's found for "", which is all of them.
    let openIssues: PagedList<Issue>?
    /// `nil` until they're loaded.
    private(set) var toDo: ToDoIssues?
    /// Those of its kind, by id. Ones that couldn't be read aren't here.
    private(set) var bookmarks: [String: PostItem] = [:]
    private let projectID: String
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var limit = FindModel.step
    /// The checked-out branch's latest, as many as were needed.
    @ObservationIgnored private var commits: [GitCommit] = []
    private var hasMoreCommits = true
    /// Older ones aren't in the clone.
    private(set) var canFetchOlder = false
    /// How many were looked through: a file changed in few of them.
    @ObservationIgnored private var looked = 0
    /// Until it's asked for more (`asksForMore`).
    @ObservationIgnored private var allowed = FindModel.step
    @ObservationIgnored private var reading: Task<Void, any Error>?

    init(kind: FindKind, query: String, file: String?, projectID: String) {
        self.kind = kind
        self.file = file
        self.query = query
        self.projectID = projectID
        openIssues = kind != .issue ? nil : PagedList(saved: [], pageSize: issuePageSize) {
            try await RepoLink.ofProject(projectID)?.issues.issues(page: $0, onlyOpen: true) ?? []
        }
        if kind != .issue || !text.isEmpty { search() }
    }

    deinit { task?.cancel() }

    var text: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    /// Nothing typed: the recent ones and the latest. Not a file's history.
    var isBlank: Bool { text.isEmpty && file == nil }
    var title: String {
        text.isEmpty ? file.map { String($0.split(separator: "/").last ?? "") } ?? kind.title : text
    }
    var symbolImage: String { file == nil ? kind.symbolImage : "clock.arrow.circlepath" }

    var hasMore: Bool { kind != .issue && results.count >= limit || kind == .commit && hasMoreCommits }

    /// Few may match: it'd send a request after another, or look through the whole clone for a file.
    var asksForMore: Bool { kind == .commit && (isCloned ? file != nil : !text.isEmpty) }

    private var isCloned: Bool { CloneIndex.shared.record(forProject: projectID) != nil }

    /// What isn't here yet, all at once: the list moves only one time.
    func loadYours() async {
        let ids = ProjectBranches.of(projectID).bookmarked.filter { id in
            bookmarks[id] == nil && kind == (id.contains(":") ? FindKind(rawValue: String(id.prefix { $0 != ":" })) : .branch)
        }
        let reading = ids.map { id in (id, Task { try? await PostItem.read(id, projectID: projectID) }) }
        var issues: ToDoIssues?
        if kind == .issue, toDo == nil { issues = try? await RepoLink.ofProject(projectID)?.issues.toDo() }
        var found: [String: PostItem] = [:]
        for (id, task) in reading { found[id] = await task.value }
        toDo = issues ?? toDo
        bookmarks.merge(found) { $1 }
    }

    func showMore() {
        guard !isPending else { return }
        limit += Self.step
        allowed = looked + Self.step
        search()
    }

    /// Return.
    func submit() {
        guard !text.isEmpty else { return }
        switch kind {
        case .issue: search()
        case .branch: if results.isEmpty, !isPending { listAgain() }
        case .commit: break
        }
    }

    /// The branch may have been made since.
    private func listAgain() {
        isPending = true
        Task {
            do {
                try await ProjectBranches.of(projectID).refresh()
            } catch {
                await GitDownloads.shared.refreshFailed(error, projectID: projectID)
            }
            search()
        }
    }

    func branchesChanged() {
        if kind == .branch { search() }
    }

    /// Pulled, say. As many as needed are read again.
    func projectChanged() {
        guard kind == .commit else { return }
        commits = []
        looked = 0
        hasMoreCommits = true
        search()
    }

    private func changed() {
        task?.cancel()
        // Back to what's listed (another one may have been on its way).
        guard text != searched else { return isPending = false }
        limit = Self.step
        if kind != .issue { return search() }
        results = []
        searched = nil
        isPending = false
        errorMessage = nil
    }

    private func search() {
        task?.cancel()
        isPending = true
        let text = text
        task = Task {
            do {
                let found = try await find(text)
                guard !Task.isCancelled else { return }
                results = found
                errorMessage = nil
            } catch {
                guard !Task.isCancelled else { return }
                if searched != text { results = [] }
                errorMessage = error.localizedDescription
            }
            searched = text
            isPending = false
        }
    }

    private func find(_ text: String) async throws -> [PostItem] {
        switch kind {
        case .issue:
            guard let link = RepoLink.ofProject(projectID) else { return [] }
            return try await link.issues.search(text).map { .issue($0) }
        case .commit:
            var found = await matches(text)
            while found.count < limit, hasMoreCommits, !asksForMore || looked < allowed {
                try await readMore()
                try Task.checkCancellation()
                found = await matches(text)
            }
            // On another branch. Once typing stops: a Web project's asks GitHub.
            if found.isEmpty, let hash = GitSide.commitHash(in: text) {
                try await Task.sleep(for: .milliseconds(250))
                return (try? await CloneStore.shared.commit(projectID: projectID, id: hash)).map { [.commit($0)] } ?? []
            }
            return found.map { .commit($0) }
        case .branch:
            let branches = ProjectBranches.of(projectID)
            if branches.refs == nil { await branches.load() }
            let dates = branches.dates
            let newest = (branches.refs?.branches ?? []).sorted { dates[$0] ?? .distantPast > dates[$1] ?? .distantPast }
            return SymbolSearch.matchingNames(text, in: newest).prefix(limit).map { .branch($0) }
        }
    }

    private func matches(_ text: String) async -> [GitCommit] {
        let commits = commits, limit = limit
        return await Task.detached(priority: .userInitiated) {
            let hash = text.lowercased()
            return Array(commits.lazy.filter { commit in
                text.isEmpty || commit.message.localizedCaseInsensitiveContains(text)
                    || commit.author.localizedCaseInsensitiveContains(text) || commit.id.hasPrefix(hash)
            }.prefix(limit))
        }.value
    }

    /// One at a time: typing on waits for the same one. A clone's are read from the start again, so many
    /// more each time.
    private func readMore() async throws {
        let task: Task<Void, any Error> = reading ?? Task {
            defer { reading = nil }
            let count = max(Self.step, isCloned ? looked * 4 : looked + Self.step)
            let log = try await CloneStore.shared.log(projectID: projectID, path: file, limit: count)
            commits = log.commits
            looked = count
            canFetchOlder = log.reachedDownloadedStart
            hasMoreCommits = log.hasMoreHere && count < Self.maxCommits
        }
        reading = task
        try await task.value
    }
}
