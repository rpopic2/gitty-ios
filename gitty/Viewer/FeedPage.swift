import SwiftUI
import UIKit

/// EXPERIMENT: a project's first screen, under the Code level: its commits (the checked-out branch's),
/// branches, issues and pull requests as one feed, or only the bookmarks. The new ones are on top, the
/// oldest first; then those never seen, back in time from where you left off. Or all of them, the latest
/// first. Tap a commit or a branch for its diff, an issue for all of it.
struct FeedPage: View {
    static let symbolName = "newspaper"
    static let margin: CGFloat = 12
    /// Posts made ready below the one showing, and those new in a new project.
    private static let lookahead = 5

    let branches: ProjectBranches
    let filter: FeedFilter
    let randomFunctions: () async -> [CodeSymbol]
    let onOpen: (CodeSymbol) -> Void
    let onOpenIssue: (Issue, _ atEnd: Bool) -> Void
    let onToDo: () -> Void
    /// The checked-out branch's.
    @State private var history: HistoryModel
    @State private var project: ProjectInfo?
    @State private var hasUpdated = false
    /// The branches and the issues were asked for, and the branches came.
    @State private var isUpToDate = false
    /// The first pages are loaded, so the new posts are known: they're listed from the oldest.
    @State private var isReady = false
    /// The issues' texts and comments that show whole, and how much taller that makes their posts.
    @State private var expanded: [String: CGFloat] = [:]
    @State private var diffs = FeedDiffs()
    @State private var functions = FeedFunctions()
    /// `nil` until they're read.
    @State private var bookmarks: [Item]?
    @State private var bookmarksError: String?
    /// Under You're All Caught Up, among the old posts. Both wait for them, as one may be on top.
    @State private var suggestions: [Item]?
    /// Once it's near the screen.
    @State private var isLoadingSuggestions = false
    @State private var isLoadingMore = false
    /// The last page had nothing the filter lists: the next waits for a tap, or it'd go through them all.
    @State private var foundNothing = false
    @State private var finder = ListFinder()
    /// How far down the list was as that tap took it to the top.
    @State private var jumpedFrom: CGFloat = 0
    /// How many commits there were when older ones were last fetched by themselves: not again if none came.
    @State private var fetchedAt = 0
    @State private var size = CGSize.zero
    @Environment(\.codeTextStyle) private var codeTextStyle
    @Environment(DiffRequests.self) private var diffRequests: DiffRequests?
    @Environment(ReviewDraft.self) private var review: ReviewDraft?

    init(branches: ProjectBranches, filter: FeedFilter,
         randomFunctions: @escaping () async -> [CodeSymbol], onOpen: @escaping (CodeSymbol) -> Void,
         onOpenIssue: @escaping (Issue, _ atEnd: Bool) -> Void, onToDo: @escaping () -> Void) {
        self.branches = branches
        self.filter = filter
        self.randomFunctions = randomFunctions
        self.onOpen = onOpen
        self.onOpenIssue = onOpenIssue
        self.onToDo = onToDo
        _history = State(initialValue: HistoryModel(scope: .branch(projectID: branches.projectID), source: Self.symbolName))
    }

    private enum Subject {
        case commit(GitCommit)
        case branch(String)
        case issue(Issue)
        case suggestion(Issue, IssueSuggestion)
        case function(CodeSymbol)
        /// The commits Pull would bring: without their changes, they aren't posts yet.
        case toPull
        case caughtUp
        /// Where the downloaded commits end.
        case olderCommits
    }

    private struct Item: Identifiable {
        /// A branch's name, or with a colon, which no branch's has.
        let id: String
        let date: Date
        let subject: Subject

        var post: FeedPlace.Post { FeedPlace.Post(id: postID, date: date) }

        /// What it's bookmarked by (`ProjectBranches.bookmarked`).
        var postID: String {
            if case .suggestion(let issue, _) = subject { "issue:\(issue.id)" } else { id }
        }

        var isPost: Bool {
            if case .suggestion = subject { true } else { kind != nil }
        }

        /// `nil`: not a post, or one shown again.
        var kind: FeedFilter.Kind? {
            switch subject {
            case .commit: .commits
            case .branch: .branches
            case .issue(let issue): issue.isPullRequest ? .pullRequests : .issues
            case .suggestion, .function, .toPull, .caughtUp, .olderCommits: nil
            }
        }
    }

    /// `nil` for a folder that isn't on a forge.
    private var link: RepoLink? { project?.forgeLink }

    private var showsBookmarks: Bool { filter.showsOnlyBookmarks }
    private var showsAll: Bool { filter.showsAll }
    private var shownKinds: [FeedFilter.Kind] { FeedFilter.Kind.allCases.filter { !filter.hidden.contains($0) } }
    private var showsCommits: Bool { !filter.hidden.contains(.commits) }
    private var hasMoreCommits: Bool { showsCommits && history.hasMoreHere }
    private var hasMoreIssues: Bool {
        guard let issues, !filter.hidden.isSuperset(of: [.issues, .pullRequests]) else { return false }
        return issues.hasMore && !issues.items.isEmpty
    }

    private func isListed(_ item: Item) -> Bool {
        item.kind.map { !filter.hidden.contains($0) } ?? true
    }

    /// All that's known, in no order.
    private var known: [Item] {
        var items = history.commits.map { Item(id: "commit:" + $0.id, date: $0.date, subject: .commit($0)) }
        items += branches.names.map { Item(id: $0, date: branches.dates[$0] ?? .distantPast, subject: .branch($0)) }
        items += (issues?.items ?? []).map { Item(id: "issue:\($0.id)", date: $0.date, subject: .issue($0)) }
        return items
    }

    /// Down to where every list with more to come has got: past it, more would be put in over what's read.
    private var items: [Item] {
        guard isReady else { return [] }
        // The latest first.
        let listed = known.filter { $0.date >= end && isListed($0) }.sorted { $0.date > $1.date }
        var past = showsAll ? listed : listed.filter { item in item.kind.map { place.isToExplore(item.post, $0) } == true }
        if showsCommits, history.canFetchOlder, !history.hasMoreHere, let last = history.commits.last {
            past.insert(Item(id: "older:", date: last.date, subject: .olderCommits),
                        at: past.firstIndex { $0.date < last.date } ?? past.endIndex)
        }
        let toPull = showsCommits && !history.newCommits.isEmpty ? [Item(id: "pull:", date: .now, subject: .toPull)] : []
        guard !showsAll else { return toPull + past }
        var items = Array(listed.filter { place.isNew($0.post) }.reversed())
        items += toPull
        items.append(Item(id: "caughtUp:", date: .now, subject: .caughtUp))
        return suggestions == nil ? items : items + mixed(past, under: items)
    }

    /// With the suggestions: each time, a post is next in 45 of 100. The rest of them follow once there are
    /// no more posts.
    private func mixed(_ posts: [Item], under new: [Item]) -> [Item] {
        let listed = Set(new.map(\.id))
        var left = (suggestions ?? []).filter { item in
            // With a filter, only what it's for.
            guard case .suggestion(let issue, _) = item.subject else { return filter.hidden.isEmpty }
            return !filter.hidden.contains(issue.isPullRequest ? .pullRequests : .issues) && !listed.contains(item.postID)
        }[...]
        // Not a post as well: once older posts came, its suggestion would go, and move the others.
        let suggested = Set(left.map(\.postID))
        var past = posts.filter { !suggested.contains($0.id) }[...]
        var items: [Item] = []
        var count = 0
        while true {
            // Random, but the same each time the list is made.
            let random = left.first.map { Double(UInt(bitPattern: $0.id.hashValue) % 1000 + 1) / 1000 }
            if let random, random > pow(0.45, Double(count + 1)) {
                items.append(left.removeFirst())
                count = 0
            } else if let post = past.popFirst() {
                items.append(post)
                count += 1
            } else {
                break
            }
        }
        return items + (hasMoreCommits || hasMoreIssues ? [] : left)
    }

    private var kept: FeedIssues { FeedIssues.of(branches.projectID) }
    private var issues: PagedList<Issue>? { kept.list }
    private var place: FeedPlace { FeedPlace.of(branches.projectID) }
    private var end: Date { max(commitsEnd, issuesEnd) }
    private var commitsEnd: Date { hasMoreCommits ? history.commits.last?.date ?? .distantPast : .distantPast }
    private var issuesEnd: Date { hasMoreIssues ? issues?.items.last?.date ?? .distantPast : .distantPast }

    var body: some View {
        let items = showsBookmarks
            ? (bookmarks ?? []).filter { branches.bookmarked.contains($0.id) && isListed($0) }
            : self.items
        List {
            ForEach([history.errorMessage, issues?.errorMessage, showsBookmarks ? bookmarksError : nil].compactMap { $0 },
                    id: \.self) {
                Text($0).foregroundStyle(.red)
            }
            ForEach(items.enumerated().map { $0 }, id: \.element.id) { index, item in
                // Always one view: the list makes only the rows near the screen.
                VStack(alignment: .leading, spacing: 10) {
                    label(of: item)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    row(item)
                }
                    .onAppear { appeared(index, in: items) }
                    // Its end went off the top of the screen.
                    .onGeometryChange(for: Bool.self) { $0.frame(in: .global).maxY < 40 } action: { was, isPassed in
                        if isPassed, !was { passed(items[...index]) }
                    }
                    .postRow()
            }
            if showsBookmarks {
                if bookmarks == nil {
                    spinner
                } else if items.isEmpty {
                    ContentUnavailableView("No Bookmarks", systemImage: "bookmark")
                        .listRowSeparator(.hidden)
                }
            } else if foundNothing, hasMoreCommits || hasMoreIssues {
                Button("Look Further Back", systemImage: "arrow.down.circle") { loadMore() }
                    .frame(maxWidth: .infinity)
                    .listRowSeparator(.hidden)
            } else if !isReady || hasMoreCommits || hasMoreIssues || (!showsAll && suggestions == nil) {
                // Seen only when what was loaded ahead had nothing to list yet, or is slow.
                spinner
                    .onAppear { loadMore() }
                    // A new one each time: the same one went on loading.
                    .id(history.commits.count + (issues?.items.count ?? 0) + (suggestions == nil ? 0 : 1))
            }
        }
        .listStyle(.plain)
        .scrollIndicators(.hidden)
        .background(ListFinderView(finder: finder))
        .onScrollPhaseChange { old, phase, context in
            let place = context.geometry.contentOffset.y + context.geometry.contentInsets.top
            // Only the status bar's tap moves the list by itself.
            if phase == .animating { jumpedFrom = place }
            if old == .animating, phase == .idle, place < 1, jumpedFrom > size.height / 2 { refreshAtTop() }
        }
        .contentMargins(.bottom, StackCaption<EmptyView>.height + 24, for: .scrollContent)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
        .refreshable { await Task { await refresh() }.value }  // not cancelled as the list changes
        .modifier(HistoryEvents(model: history))
        .task { await Task { await update() }.value }
        .onChange(of: history.hasLoaded && hasUpdated) { _, hasLoaded in
            guard hasLoaded, !isReady else { return }
            Task {
                if isUpToDate { await history.reload() }
                arrange()
                isReady = true
            }
        }
        // A local folder's files are yours: only the button moves them.
        .onChange(of: history.newCommits.count, initial: true) { _, count in
            if count > 0, !AutoUpdate.asksToDownload, history.clone?.isLocal == false { history.pull() }
        }
        // The pages skipped are needed now.
        .onChange(of: showsAll) { if issues?.hasGap == true { Task { await refresh() } } }
        .onChange(of: filter.hidden) { if issues?.hasGap == true { Task { await refresh() } } }
        .task(id: showsBookmarks) { if showsBookmarks { await loadBookmarks() } }
    }

    private var spinner: some View {
        ProgressView()
            .frame(maxWidth: .infinity)
            .listRowSeparator(.hidden)
    }

    // MARK: Loading

    /// Reads the next posts' changes, and lists more before the end comes on screen.
    private func appeared(_ index: Int, in items: [Item]) {
        for item in items.dropFirst(index + 1).prefix(Self.lookahead) {
            switch item.subject {
            case .commit(let commit):
                guard let project = hunksProject(commit) else { continue }
                Task { await diffs.load(commit.id, project: project, theme: codeTextStyle.theme) }
            case .function(let symbol):
                Task { await functions.load(symbol, theme: codeTextStyle.theme) }
            default: continue
            }
        }
        if suggestions == nil, !isLoadingSuggestions, items.dropFirst(index).prefix(Self.lookahead).contains(where: { $0.id == "caughtUp:" }) {
            isLoadingSuggestions = true
            Task { await loadSuggestions() }
            if issues != nil { Task { await ToDoList.of(branches.projectID).load() } }
        }
        if !showsBookmarks, !foundNothing, index + Self.lookahead >= items.count { loadMore() }
    }

    /// `nil`: its hunks don't show. Only a clone's do: from GitHub, it'd be a request for each.
    private func hunksProject(_ commit: GitCommit) -> ProjectInfo? {
        !commit.isBoundary && !commit.isMerge && branches.clone != nil ? project : nil
    }

    /// Asks for what's new only if Settings lets it. What's here shows either way.
    private func update() async {
        project = await ProjectStore.shared.project(id: branches.projectID)
        async let hasBranches = branches.updateAutomatically()
        let isAllowed = await AutoUpdate.refresh.isAllowed()
        if isAllowed { await loadIssues() }
        isUpToDate = await hasBranches && isAllowed
        hasUpdated = true
    }

    private func loadIssues() async {
        project = await ProjectStore.shared.project(id: branches.projectID)
        guard let link, let service = link.forge.issues(of: link) else { return }
        let list = issues ?? PagedList { try await service.issues(page: $0, onlyOpen: false) }
        kept.list = list
        async let changes: Void = loadChanges()
        await list.more(fromStart: true)
        await changes  // before the posts show, or they'd move
    }

    private func loadChanges() async {
        guard let link, let service = link.forge.issues(of: link) else { return }
        async let pulls: Void = PullBranches.of(branches.projectID).loadLatest()
        kept.changes = (try? await service.lastChanges()) ?? kept.changes
        await pulls
    }

    /// All of them, however far down the feed: those not listed yet are read one by one.
    private func loadBookmarks() async {
        bookmarks = nil
        bookmarksError = nil
        let known = Dictionary(self.known.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var found: [Item] = []
        for id in branches.bookmarked {
            do {
                if let item = known[id] {
                    found.append(item)
                    continue
                }
                switch try await PostItem.read(id, projectID: branches.projectID) {
                case .commit(let commit): found.append(Item(id: id, date: commit.date, subject: .commit(commit)))
                case .issue(let issue): found.append(Item(id: id, date: issue.date, subject: .issue(issue)))
                case .branch, nil: break  // a branch that's gone
                }
            } catch {
                bookmarksError = error.localizedDescription
            }
        }
        guard !Task.isCancelled else { return }
        bookmarks = found.sorted { $0.date > $1.date }
    }

    /// In random order, by how likely each kind is, however many it has. Without a connection, or the
    /// feed's issues, they're all functions.
    private func loadSuggestions() async {
        // Of the other 55 (times 5): functions, still open, forgotten, discussed.
        let chances = [1, 6, 3, 1]
        let seen = place.suggested
        var lists = [await randomFunctions().map { symbol in
            Item(id: "function:\(symbol.id)", date: .distantPast, subject: .function(symbol))
        }]
        let service = issues == nil ? nil : link.flatMap { $0.forge.issues(of: $0) }
        // All at once: the old posts wait for them.
        let loading = IssueSuggestion.allCases.map { suggestion in
            (suggestion, Task { (try? await service?.issues(suggestion)) ?? [] })
        }
        for (suggestion, task) in loading {
            let items = await task.value.map { issue in
                Item(id: "suggested:\(issue.id)", date: issue.date, subject: .suggestion(issue, suggestion))
            }
            // An open one comes back until it's closed, the others don't.
            lists.append(items.filter { suggestion == .random || !seen.contains($0.post.key) })
        }
        var listed: Set<String> = []
        var found: [Item] = []
        while let kind = lists.indices.flatMap({ Array(repeating: $0, count: lists[$0].isEmpty ? 0 : chances[$0]) })
            .randomElement() {
            let item = lists[kind].removeFirst()
            if listed.insert(item.post.key).inserted { found.append(item) }
        }
        suggestions = found
    }

    private func loadMore() {
        guard isReady, showsAll || suggestions != nil, hasMoreCommits || hasMoreIssues, !isLoadingMore else { return }
        isLoadingMore = true
        foundNothing = false
        let count = items.count
        Task {
            if hasMoreIssues, issuesEnd >= commitsEnd {
                if !showsAll { issues?.skip(to: place.page(of: shownKinds)) }
                await issues?.more()
            } else {
                await history.showMore()
            }
            // Not while it's still getting back to where you left off.
            foundNothing = items.count == count && (showsAll || end < place.exploredEnd(of: shownKinds))
            isLoadingMore = false
        }
    }

    /// Scrolled past: a fast scroll skips some, so it's all those before the last too, once each. They
    /// stay seen when you scroll back.
    private func passed(_ items: ArraySlice<Item>) {
        let mode = "\(showsAll) \(showsBookmarks) "
        let new = items.filter(\.isPost).reversed().prefix { place.passed.insert(mode + $0.post.key).inserted }
        for item in new.reversed() { saw(item) }
    }

    private func saw(_ item: Item) {
        if case .suggestion = item.subject { return place.sawSuggested(item.post) }
        place.see(item.post)
        guard !showsAll, !showsBookmarks, let kind = item.kind, place.isToExplore(item.post, kind) else { return }
        // Those that may have more before it, not listed yet, stay where they were.
        var kinds = shownKinds
        if history.canFetchOlder, let last = history.commits.last, item.date < last.date {
            kinds.removeAll { $0 == .commits }
        }
        if issues == nil || issues?.errorMessage != nil { kinds.removeAll { $0 == .issues || $0 == .pullRequests } }
        var page: Int?
        if case .issue(let issue) = item.subject { page = issues?.pages[issue.id] }
        place.explore(item.post, kinds: kinds, page: page)
    }

    /// With the spinner a pull shows: SwiftUI can't start that by itself.
    private func refreshAtTop() {
        guard let list = finder.list, let spinner = list.refreshControl, !spinner.isRefreshing else { return }
        spinner.beginRefreshing()
        list.setContentOffset(CGPoint(x: 0, y: -list.adjustedContentInset.top), animated: true)
        Task {
            await refresh()
            spinner.endRefreshing()
        }
    }

    private func refresh() async {
        async let isListed = history.refresh()
        await loadIssues()
        isUpToDate = await isListed
        arrange()
        if suggestions != nil {
            let list = ToDoList.of(branches.projectID)
            async let toDo: Void = list.load()
            await loadSuggestions()
            await toDo
        }
    }

    /// Lists what's after where you left off as new. Nothing more is loaded to get back there: what's
    /// older than the first page of commits or issues counts as seen.
    private func arrange() {
        // Whatever the filter leaves out, and the commits to pull: they're still new.
        let toPull = history.newCommits.map { FeedPlace.Post(id: "commit:" + $0.id, date: $0.date) }
        let ends = [history.hasMoreHere ? history.commits.last?.date : nil,
                    issues?.hasMore == true ? issues?.items.last?.date : nil]
        place.arrange(known.map(\.post) + toPull, end: ends.compactMap { $0 }.max() ?? .distantPast,
                      newCount: Self.lookahead,
                      isComplete: isUpToDate && history.errorMessage == nil && issues?.errorMessage == nil)
    }

    // MARK: Posts

    /// The screen's, without the bar and the space around a post.
    private var maxPostHeight: CGFloat { max(200, size.height - StackCaption<EmptyView>.height - 48) }

    @ViewBuilder
    private func row(_ item: Item) -> some View {
        switch item.subject {
        case .commit(let commit):
            post(item, url: link?.webURL(ofCommit: commit.id), onTap: { diffRequests?.showCommit(commit) }) {
                PostHeader(title: Reference.linked(AttributedString(commit.summary), in: link),
                           detail: "\(commit.author) · \(commit.shortID)", date: commit.date, symbolImage: "plusminus",
                           avatar: link?.avatar(ofEmail: commit.email))
            } content: {
                let details = commit.message.dropFirst(commit.summary.count)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !details.isEmpty {
                    CutText(text: Reference.linked(AttributedString(details), in: link), lineLimit: 4)
                        .font(.subheadline)
                }
            } media: {
                if let project = hunksProject(commit) {
                    FeedHunks(commit: commit.id, project: project, diffs: diffs,
                              size: CGSize(width: size.width - 2 * Self.margin, height: size.height - 346)) { hunk in
                        saw(item)
                        diffRequests?.showCommit(commit, path: hunk.path, line: hunk.line)
                    }
                }
            }
        case .branch(let name):
            post(item, url: link?.webURL(ofBranch: name),
                 onTap: { diffRequests?.showComparison(branches.comparison(for: name)) }) {
                PostHeader(title: AttributedString(name), font: .headline.monospaced(),
                           detail: branches.merged.contains(name) ? String(localized: "Merged") : String(localized: "Branch"),
                           date: branches.dates[name], symbolImage: "arrow.triangle.branch")
            } content: {} media: {}
        case .issue(let issue):
            issuePost(item, issue)
        case .suggestion(let issue, _):
            issuePost(item, issue)
        case .function(let symbol):
            FeedFunction(symbol: symbol, functions: functions) { onOpen(symbol) }
        case .toPull:
            if GitDownloads.shared.active.contains(branches.projectID) {
                DownloadProgressRow(projectID: branches.projectID)
            } else {
                Button("Pull \(history.newCommits.count) New Commits", systemImage: "arrow.down.circle") { history.pull() }
                    .frame(maxWidth: .infinity)
            }
        case .caughtUp:
            let toDoCount = ToDoList.of(branches.projectID).count(review)
            ContentUnavailableView {
                Label("You’re All Caught Up", systemImage: "checkmark.circle")
            } description: {
                Text("Pull down to look for new posts.")
            } actions: {
                if toDoCount > 0 {
                    Button("\(toDoCount) To Do", systemImage: ToDoPage.symbolName, action: onToDo)
                        .buttonStyle(.borderless)  // only the button, not the whole row
                }
            }
                // The last new ones may not get to scroll off.
                .onScrollVisibilityChange(threshold: 0.95) { isShown in
                    let items = self.items
                    if isShown, let end = items.firstIndex(where: { $0.id == item.id }) { passed(items[..<end]) }
                }
        case .olderCommits:
            olderRow
        }
    }

    /// Why it's under You're All Caught Up.
    private func label(of item: Item) -> Label<Text, Image>? {
        switch item.subject {
        case .suggestion(_, .random): Label("Still Open", systemImage: "smallcircle.filled.circle")
        case .suggestion(_, .forgotten): Label("Forgotten", systemImage: "moon.zzz")
        case .suggestion(_, .discussed): Label("Most Discussed", systemImage: "bubble.left.and.bubble.right")
        case .function: Label("Random Function", systemImage: "dice")
        case .commit, .branch, .issue:
            showsAll || showsBookmarks || place.isNew(item.post) ? nil : Label("Earlier", systemImage: "clock.arrow.circlepath")
        case .toPull, .caughtUp, .olderCommits: nil
        }
    }

    private func issuePost(_ item: Item, _ issue: Issue) -> some View {
        let parts = [item.postID] + (kept.changes[issue.id]?.events.map(\.id) ?? [])
        return HeightLimit(height: maxPostHeight + parts.reduce(0) { $0 + (expanded[$1] ?? 0) }) {
            post(item, url: issue.url, issue: issue, onTap: { onOpenIssue(issue, false) }) {
                IssueHeader(issue: issue, isExplained: kept.changes[issue.id]?.explains(issue) == true)
            } content: {
                // Updated, you've likely read it: about half of what fits.
                IssueContent(issue: issue, branches: branches,
                             lineLimit: issue.isUpdated && expanded[item.postID] == nil ? 12 : nil) {
                    expanded[item.postID, default: 0] += $0
                }
            } media: {}
        }
    }

    /// Too tall, the content gives way first, then the comments.
    private func post(_ item: Item, url: URL?, issue: Issue? = nil, onTap: @escaping () -> Void,
                      @ViewBuilder header: () -> some View, @ViewBuilder content: () -> some View,
                      @ViewBuilder media: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top) {
                    header()
                    OpenOnForge(link: link, url: url)
                }
                .layoutPriority(1)
                content()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture {  // a button would take the links' taps
                saw(item)
                onTap()
            }
            .accessibilityAddTraits(.isButton)
            .layoutPriority(-1)
            media()
            PostActions(id: item.postID, branches: branches, issue: issue) {
                saw(item)
                if let issue { onOpenIssue(issue, true) }
            }
            .layoutPriority(1)
            // A new one's labels aren't news.
            if let issue, issue.isUpdated, let change = kept.changes[issue.id] {
                let lastComment = change.events.last { if case .comment = $0.content { true } else { false } }
                VStack(spacing: 2) {
                    ForEach(change.events) { event in
                        let isWhole = event.id == lastComment?.id || expanded[event.id] != nil
                        EventRow(event: event, isNew: event.id == change.events.last?.id && change.explains(issue),
                                 lineLimit: isWhole ? nil : 3) { expanded[event.id, default: 0] += $0 }
                    }
                }
            }
        }
    }

    /// Fetched by themselves only if Settings doesn't ask before downloading.
    @ViewBuilder
    private var olderRow: some View {
        if GitDownloads.shared.active.contains(branches.projectID) {
            DownloadProgressRow(projectID: branches.projectID)
        } else {
            Button("Fetch Older Commits", systemImage: "arrow.down.circle") { history.fetchOlder() }
                .frame(maxWidth: .infinity)
                .onAppear {
                    guard !AutoUpdate.asksToDownload, fetchedAt != history.commits.count else { return }
                    fetchedAt = history.commits.count
                    history.fetchOlder()
                }
        }
    }
}

/// The UIKit list under a SwiftUI one.
@MainActor
private final class ListFinder {
    weak var view: UIView?

    /// The nearest one around the view, which is behind it.
    var list: UIScrollView? {
        var place = view?.superview
        while let around = place {
            if let found = Self.list(in: around) { return found }
            place = around.superview
        }
        return nil
    }

    private static func list(in view: UIView) -> UIScrollView? {
        if let list = view as? UIScrollView, list.refreshControl != nil { return list }
        return view.subviews.lazy.compactMap { Self.list(in: $0) }.first
    }
}

private struct ListFinderView: UIViewRepresentable {
    let finder: ListFinder

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        finder.view = view
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {}
}

/// A project's, while gitty runs: with automatic refreshing off, they're asked for only when the feed is
/// pulled down.
@MainActor @Observable
private final class FeedIssues {
    private static var all: [String: FeedIssues] = [:]

    static func of(_ projectID: String) -> FeedIssues {
        if let issues = all[projectID] { return issues }
        let issues = FeedIssues()
        all[projectID] = issues
        return issues
    }

    /// `nil` if they weren't asked for, or the forge has none.
    var list: PagedList<Issue>?
    /// What last happened to each issue.
    var changes: [Int: IssueChange] = [:]
}
