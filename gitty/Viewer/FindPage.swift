import SwiftUI

/// What can be searched besides symbols alone (`StackSearch`).
nonisolated enum FindKind: String, Codable, CaseIterable, Sendable {
    /// Symbols too.
    case all
    case issue, commit, branch

    var title: String {
        switch self {
        case .all: String(localized: "All")
        case .issue: String(localized: "PR / Issue")
        case .commit: String(localized: "Commit")
        case .branch: String(localized: "Branch")
        }
    }

    var symbolImage: String {
        switch self {
        case .all: "magnifyingglass"
        case .issue: "smallcircle.filled.circle"
        case .commit: "plusminus"
        case .branch: "arrow.triangle.branch"
        }
    }

    var placeholder: String {
        switch self {
        case .all: String(localized: "Search Everything")
        case .issue: String(localized: "Words or Number")
        case .commit: String(localized: "Message, Author or Hash")
        case .branch: String(localized: "Branch")
        }
    }

    var recent: RecentNamesStore { RecentNamesStore(prefix: "recentSearches.\(rawValue):") }

    /// Those the project has, one by one.
    static func kinds(for projectID: String) -> [FindKind] {
        let record = CloneIndex.shared.record(forProject: projectID)
        let link = projectID.hasPrefix("local/") ? record?.origin : RepoLink.typed(projectID)
        return allCases.filter { kind in
            switch kind {
            case .all: false
            case .issue: link.flatMap { $0.forge.issues(of: $0) } != nil
            case .commit, .branch: record.map { CloneIndex.shared.isRepository($0) } ?? (link?.forge.hasWebAPI == true)
            }
        }
    }
}

/// A search's page: commits and branches (and All's symbols) as it's typed, issues on Return, a request
/// each time.
struct FindPage: View {
    @Bindable var model: FindModel
    let branches: ProjectBranches
    let stackDepth: Int
    let stackActions: StackActions?
    /// With what's known of it.
    let onOpenIssue: (Int, Issue?) -> Void
    /// Not listed: it may be new.
    let onLookUpBranch: (String) -> Void
    /// One of All's.
    let onOpenSymbol: (CodeSymbol, StackSearch) -> Void
    /// Of one of All's kinds (`nil`: symbols).
    let onShowAll: (FindKind?) -> Void
    @State private var isEditing: Bool
    @State private var isBarHidden = false
    @Environment(\.dismiss) private var dismiss
    @Environment(DiffRequests.self) private var diffRequests: DiffRequests?

    init(model: FindModel, branches: ProjectBranches, stackDepth: Int, stackActions: StackActions?,
         onOpenIssue: @escaping (Int, Issue?) -> Void, onLookUpBranch: @escaping (String) -> Void,
         onOpenSymbol: @escaping (CodeSymbol, StackSearch) -> Void, onShowAll: @escaping (FindKind?) -> Void) {
        self.model = model
        self.branches = branches
        self.stackDepth = stackDepth
        self.stackActions = stackActions
        self.onOpenIssue = onOpenIssue
        self.onLookUpBranch = onLookUpBranch
        self.onOpenSymbol = onOpenSymbol
        self.onShowAll = onShowAll
        // Come forward to again, it's not being typed anymore.
        _isEditing = State(initialValue: model.text.isEmpty)
    }

    var body: some View {
        BarPage(isHidden: $isBarHidden) {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(uiColor: .systemGroupedBackground))
        } bar: { isMenuOpen in
            if !isEditing {
                StackCaption(depth: stackDepth, symbolImage: model.kind.symbolImage, title: model.title,
                             actions: stackActions, isMenuOpen: isMenuOpen, onEditSearch: { isEditing = true }) {
                    if model.isPending { ProgressView().controlSize(.small) }
                }
            }
        }
        .overlay {
            if isEditing {
                KeyboardDocked {
                    SymbolSearchEditor(query: $model.query, isSearching: model.isPending,
                                       placeholder: model.kind.placeholder, isCode: false,
                                       onClose: close, onSubmit: submit, selectsAll: true)
                }
                .ignoresSafeArea(.keyboard)
            }
        }
    }

    /// Before anything was typed: back to where it was.
    private func close() {
        isEditing = false
        if model.text.isEmpty { dismiss() }
    }

    @ViewBuilder
    private var content: some View {
        if model.text.isEmpty {
            RecentQueriesList(queries: model.kind.recent.names(for: branches.projectID), onChoose: {
                model.query = $0
                model.submit()
            }) {
                if let list = model.openIssues { openIssues(list) }
            }
            .scrollDismissesKeyboard(.immediately)
            .contentMargins(.bottom, StackCaption<EmptyView>.height + 40, for: .scrollContent)
        } else if model.kind == .all {
            allResults
        } else if let message = model.errorMessage {
            ContentUnavailableView("Couldn’t Search", systemImage: model.kind.symbolImage, description: Text(message))
        } else if !model.results.isEmpty {
            List {
                Section {
                    ForEach(model.results) { item in
                        PostRow(item, date: date(of: item)) { open(item) }
                    }
                } footer: {
                    if model.results.count == FindModel.limit { Text("Only the first \(FindModel.limit) are listed.") }
                }
            }
            .listStyle(.insetGrouped)
            .scrollDismissesKeyboard(.immediately)
            .contentMargins(.bottom, StackCaption<EmptyView>.height + 40, for: .scrollContent)
            .id(model.searched)  // from the top again
        } else if model.isPending {
            ProgressView()
        } else if model.searched == model.text {
            ContentUnavailableView.search(text: model.text)
        } else {
            ContentUnavailableView("Press Return to Search", systemImage: "magnifyingglass")
        }
    }

    /// The latest to change first.
    private func openIssues(_ list: PagedList<Issue>) -> some View {
        Section("Open") {
            ForEach(list.items) { issue in
                PostRow(.issue(issue), date: issue.date) { open(.issue(issue)) }
            }
            if let message = list.errorMessage {
                Text(message).foregroundStyle(.red)
            } else if list.hasMore {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .onAppear { Task { await list.more() } }
                    .id(list.items.count)  // a new one for each page: the same one wouldn't appear again
            } else if list.items.isEmpty {
                Text("None").foregroundStyle(.secondary)
            }
        }
    }

    /// The first few of each kind.
    private var allResults: some View {
        let count = 5
        let hasResults = model.symbols?.results.isEmpty == false || model.parts.contains { !$0.results.isEmpty }
        return List {
            if let search = model.symbols, !search.results.isEmpty {
                Section("Symbol") {
                    ForEach(search.results.prefix(count)) { symbol in
                        PostRow(title: symbol.name, detail: symbol.fileURL.displayFileName,
                                symbolImage: symbol.kind.systemImage) {
                            isEditing = false
                            noteSearched()
                            onOpenSymbol(symbol, search)
                        }
                    }
                    if search.results.count > count { showAllButton(nil) }
                }
            }
            ForEach(model.parts, id: \.kind) { part in
                if !part.results.isEmpty || part.errorMessage != nil {
                    Section(part.kind.title) {
                        if let message = part.errorMessage { Text(message).foregroundStyle(.red) }
                        ForEach(part.results.prefix(count)) { item in
                            PostRow(item, date: date(of: item)) { open(item) }
                        }
                        if part.results.count > count { showAllButton(part.kind) }
                    }
                }
            }
            if model.isPending {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
            } else if model.parts.contains(where: { $0.kind == .issue && $0.searched != model.text }) {
                Button("Search PRs and Issues", systemImage: FindKind.issue.symbolImage) { submit() }
            } else if !hasResults {
                ContentUnavailableView.search(text: model.text)
                    .listRowBackground(Color.clear)
            }
        }
        .listStyle(.insetGrouped)
        .scrollDismissesKeyboard(.immediately)
        .contentMargins(.bottom, StackCaption<EmptyView>.height + 40, for: .scrollContent)
    }

    private func showAllButton(_ kind: FindKind?) -> some View {
        Button("Show All") {
            isEditing = false
            noteSearched()
            onShowAll(kind)
        }
    }

    private func date(of item: PostItem) -> Date? {
        switch item {
        case .commit(let commit): commit.date
        case .branch(let name): branches.dates[name]
        case .issue(let issue): issue.date
        }
    }

    private func submit() {
        close()
        guard !model.text.isEmpty else { return }
        noteSearched()
        if model.kind == .issue, let number = model.number {
            onOpenIssue(number, nil)
        } else if model.kind == .branch, model.results.isEmpty, !model.isPending {
            onLookUpBranch(model.text)
        } else {
            model.submit()
        }
    }

    private func open(_ item: PostItem) {
        noteSearched()
        isEditing = false
        switch item {
        case .commit(let commit): diffRequests?.showCommit(commit)
        case .branch(let name): diffRequests?.showComparison(branches.comparison(for: name))
        case .issue(let issue): onOpenIssue(issue.id, issue)
        }
    }

    private func noteSearched() {
        if !model.text.isEmpty { model.kind.recent.add(model.text, for: branches.projectID) }
    }
}

/// Kept with its page.
@MainActor @Observable
final class FindModel: StackPageContent {
    static let limit = 300
    /// A Web project's are a request for each hundred.
    private static let webCommits = 100
    private static let clonedCommits = 20_000

    let kind: FindKind
    let source: AnyHashable
    var query: String {
        didSet { if query != oldValue { changed() } }
    }
    private(set) var results: [PostItem] = []
    /// What `results` are for.
    private(set) var searched = ""
    private var isSearching = false
    private(set) var errorMessage: String?
    /// All's: one for each kind, and the symbols.
    let parts: [FindModel]
    let symbols: StackSearch?
    /// Listed before anything's typed.
    let openIssues: PagedList<Issue>?
    private let projectID: String
    @ObservationIgnored private var task: Task<Void, Never>?
    /// The checked-out branch's, read once.
    @ObservationIgnored private var commits: Task<[GitCommit], any Error>?

    init(kind: FindKind, query: String, projectID: String, source: AnyHashable, parts: [FindModel] = [],
         symbols: StackSearch? = nil) {
        self.kind = kind
        self.query = query
        self.projectID = projectID
        self.source = source
        self.parts = parts
        self.symbols = symbols
        openIssues = kind != .issue ? nil : PagedList {
            try await Self.issues(of: projectID)?.issues(page: $0, onlyOpen: true) ?? []
        }
        if kind != .all, !text.isEmpty { search() }
    }

    deinit { task?.cancel() }

    var text: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    var title: String { text.isEmpty ? kind.title : text }
    var isPending: Bool { isSearching || symbols?.isPending == true || parts.contains { $0.isPending } }
    /// An issue's, with or without its #.
    var number: Int? { Int(text.hasPrefix("#") ? String(text.dropFirst()) : text) }

    /// Return.
    func submit() {
        for part in parts { part.submit() }
        if kind == .issue, !text.isEmpty { search() }
    }

    private func changed() {
        symbols?.query = query
        for part in parts { part.query = query }
        guard kind != .all else { return }
        task?.cancel()
        // Back to what's listed (another one may have been on its way).
        guard text != searched else { return isSearching = false }
        if kind != .issue, !text.isEmpty { return search() }
        results = []
        searched = ""
        isSearching = false
        errorMessage = nil
    }

    private func search() {
        task?.cancel()
        isSearching = true
        let text = text
        task = Task {
            do {
                let found = try await find(text)
                guard !Task.isCancelled else { return }
                results = found
                errorMessage = nil
            } catch {
                guard !Task.isCancelled else { return }
                results = []
                errorMessage = error.localizedDescription
            }
            searched = text
            isSearching = false
        }
    }

    private func find(_ text: String) async throws -> [PostItem] {
        switch kind {
        case .all: return []  // its parts'
        case .issue:
            guard let service = await Self.issues(of: projectID) else { return [] }
            if let number { return [.issue(try await service.issue(number))] }
            return try await service.search(text).map { .issue($0) }
        case .commit:
            let commits = try await loadCommits(), limit = Self.limit
            let found = await Task.detached(priority: .userInitiated) { () -> [GitCommit] in
                let hash = text.lowercased()
                return Array(commits.lazy.filter { commit in
                    commit.message.localizedCaseInsensitiveContains(text)
                        || commit.author.localizedCaseInsensitiveContains(text) || commit.id.hasPrefix(hash)
                }.prefix(limit))
            }.value
            return found.map { .commit($0) }
        case .branch:
            let branches = ProjectBranches.of(projectID)
            if branches.refs == nil { await branches.load() }
            let dates = branches.dates
            let newest = (branches.refs?.branches ?? []).sorted { dates[$0] ?? .distantPast > dates[$1] ?? .distantPast }
            return SymbolSearch.matchingNames(text, in: newest).prefix(Self.limit).map { .branch($0) }
        }
    }

    private static func issues(of projectID: String) async -> (any IssueService)? {
        guard let link = await ProjectStore.shared.project(id: projectID)?.forgeLink else { return nil }
        return link.forge.issues(of: link)
    }

    private func loadCommits() async throws -> [GitCommit] {
        let projectID = projectID
        let limit = CloneIndex.shared.record(forProject: projectID) == nil ? Self.webCommits : Self.clonedCommits
        let loading = commits ?? Task { try await CloneStore.shared.log(projectID: projectID, limit: limit).commits }
        commits = loading
        do {
            return try await loading.value
        } catch {
            commits = nil  // the next one tries again
            throw error
        }
    }
}
