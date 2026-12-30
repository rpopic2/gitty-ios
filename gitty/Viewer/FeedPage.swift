import SwiftUI
import UIKit

/// EXPERIMENT: a project's first screen, under the Code level: its commits (the checked-out branch's),
/// branches, issues and pull requests as one feed, or only the bookmarks. The new ones are on top, the
/// oldest first; then those never seen, back in time from where you left off. Or all of them, the latest
/// first. What was here last time shows at once; what loads comes in below what you've reached. Tap a commit or a branch for its diff, an issue for all of it.
struct FeedPage: View {
    static let symbolName = "newspaper"
    static let margin: CGFloat = 12
    /// Posts made ready below the one showing, and those new in a new project.
    private static let lookahead = 5

    let branches: ProjectBranches
    let filter: FeedFilter
    let isBarHidden: Bool
    let randomFunctions: () async -> [CodeSymbol]
    let onOpen: (CodeSymbol) -> Void
    let onOpenIssue: (Issue, _ atEnd: Bool) -> Void
    let onToDo: () -> Void
    /// The checked-out branch's.
    @State private var history: HistoryModel
    @State private var project: ProjectInfo?
    /// What's saved is.
    @State private var isRead = false
    @State private var hasUpdated = false
    /// The branches and the issues were asked for, and the branches came.
    @State private var isUpToDate = false
    /// There's something to list: what's on the device, or in a new project the first pages.
    @State private var isReady = false
    /// The first pages are loaded, so the new posts are known.
    @State private var isComplete = false
    @State private var isUpdating = false
    @State private var isRefreshing = false
    @State private var reached = Reached()
    /// The posts here as they were arranged (`FeedPlace.Post.key`): any other came in later.
    @State private var arranged: Set<String> = []
    /// New posts came in under what you've reached.
    @State private var hasNewBelow = false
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
    /// The To Do list was asked for, for its count.
    @State private var hasToDo = false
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

    init(branches: ProjectBranches, filter: FeedFilter, isBarHidden: Bool,
         randomFunctions: @escaping () async -> [CodeSymbol], onOpen: @escaping (CodeSymbol) -> Void,
         onOpenIssue: @escaping (Issue, _ atEnd: Bool) -> Void, onToDo: @escaping () -> Void) {
        self.branches = branches
        self.filter = filter
        self.isBarHidden = isBarHidden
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

    /// The items down to the last one on screen: they stay in place, whatever loads.
    private final class Reached {
        var items: [Item] = []
        /// On screen now. As the list opens, it's more for a moment: the rows start out short.
        var shown: Set<String> = []
        var filter: FeedFilter?
        var arrangement = 0
    }

    /// The same as long as rows only come in under those reached.
    private var listing: ListFinder.Listing { ListFinder.Listing(filter: filter, arrangement: place.arrangement) }

    private var reachedItems: [Item] {
        guard reached.filter == filter, reached.arrangement == place.arrangement else { return [] }
        // None are while a page covers them.
        guard let last = reached.items.lastIndex(where: { reached.shown.contains($0.id) }) else { return reached.items }
        return Array(reached.items[...last])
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

    private var commits: [GitCommit] {
        history.commits.isEmpty ? kept.commits(on: project?.ref) : history.commits
    }

    /// All that's known, in no order.
    private var known: [Item] {
        var items = commits.map { Item(id: "commit:" + $0.id, date: $0.date, subject: .commit($0)) }
        items += branches.names.map { Item(id: $0, date: branches.dates[$0] ?? .distantPast, subject: .branch($0)) }
        items += (issues?.items ?? []).map { Item(id: "issue:\($0.id)", date: $0.date, subject: .issue($0)) }
        return items
    }

    /// What you've reached, then the rest in order.
    private var items: [Item] {
        guard isReady else { return [] }
        let all = known, top = reachedItems
        let inOrder = ordered(all, under: top)
        guard !top.isEmpty else { return inOrder }
        let current = Dictionary((inOrder + all).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let stay = top.compactMap { item -> Item? in
            switch item.subject {
            case .toPull, .olderCommits: current[item.id]  // they go once they're done
            default: current[item.id] ?? item
            }
        }
        let ids = Set(stay.map(\.id))
        return stay + inOrder.filter { !ids.contains($0.id) }
    }

    /// Down to where every list with more to come has got: past it, more would be put in over what's read.
    private func ordered(_ known: [Item], under top: [Item]) -> [Item] {
        // The latest first.
        let listed = known.filter { $0.date >= end && isListed($0) }.sorted { $0.date > $1.date }
        var past = showsAll ? listed : listed.filter { item in item.kind.map { place.isToExplore(item.post, $0) } == true }
        if showsCommits, history.canFetchOlder, !history.hasMoreHere, let last = history.commits.last {
            past.insert(Item(id: "older:", date: last.date, subject: .olderCommits),
                        at: past.firstIndex { $0.date < last.date } ?? past.endIndex)
        }
        let toPull = showsCommits && !history.newCommits.isEmpty ? [Item(id: "pull:", date: .now, subject: .toPull)] : []
        guard !showsAll else {
            // After the last new one. Another id: made again when the filter changes, its suggestions load.
            let seen = past.lastIndex { $0.kind != nil && place.isNew($0.post) }.map { $0 + 1 } ?? 0
            if isComplete { past.insert(Item(id: "caughtUp:all", date: .now, subject: .caughtUp), at: seen) }
            return toPull + past
        }
        var items = Array(listed.filter { place.isNew($0.post) }.reversed())
        items += toPull
        guard isComplete else { return items + past }
        items.append(Item(id: "caughtUp:", date: .now, subject: .caughtUp))
        return suggestions == nil ? items : items + mixed(past, under: items + top)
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
        ScrollViewReader { feed($0) }
    }

    private func feed(_ list: ScrollViewProxy) -> some View {
        let items = showsBookmarks
            ? (bookmarks ?? []).filter { branches.bookmarked.contains($0.id) && isListed($0) }
            : self.items
        return List {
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
                    .onScrollVisibilityChange(threshold: 0.01) { isShown in
                        if isShown { reach(index, in: items) } else { reached.shown.remove(item.id) }
                    }
                    .onDisappear { reached.shown.remove(item.id) }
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
            if phase == .idle { finder.keepPlace(in: listing) }
        }
        .onDisappear { finder.isCovered = true }
        .onAppear {
            guard finder.isCovered else { return }
            Task {
                for _ in 1...2 {  // the list may lay out its rows once more
                    finder.goBack(in: listing)
                    try? await Task.sleep(for: .milliseconds(50))
                }
                finder.isCovered = false
            }
        }
        .contentMargins(.bottom, StackCaption<EmptyView>.height + 24, for: .scrollContent)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
        .refreshable { await Task { await refresh() }.value }  // not cancelled as the list changes
        .modifier(HistoryEvents(model: history))
        // Not each time it's come back to from another screen.
        .task { if !hasUpdated { await Task { await update() }.value } }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            Task { await update() }
        }
        // Not the first time: where the new posts start isn't known.
        .onChange(of: isHere, initial: true) { _, isHere in
            guard isHere, !isReady, place.isStarted else { return }
            arrange()
            isReady = true
        }
        .onChange(of: history.hasLoaded && hasUpdated) { _, hasLoaded in
            guard hasLoaded, !isComplete else { return }
            Task {
                if isUpToDate { await history.reload() }
                if !isReady {
                    arrange()
                    isReady = true
                }
                finish()
            }
        }
        .onChange(of: firstBelow(in: items)) { _, first in
            hasNewBelow = first.map { first in !reachedItems.contains { $0.id == first } } ?? false
        }
        // The posts don't show behind the status bar.
        .overlay(alignment: .top) {
            Color.clear
                .frame(height: 0)
                .background(Color(uiColor: .systemBackground), ignoresSafeAreaEdges: .top)
        }
        // Over the list: nothing moves as they come and go.
        .overlay(alignment: .top) {
            if isReady, isUpdating || !isComplete, !showsBookmarks {
                ProgressView()
                    .padding(8)
                    .background(.regularMaterial, in: Circle())
            }
        }
        .overlay(alignment: .bottom) {
            if hasNewBelow {
                Button {
                    if let first = firstBelow(in: self.items) { withAnimation { list.scrollTo(first, anchor: .top) } }
                } label: {
                    Label("New Posts", systemImage: "arrow.down")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(.regularMaterial, in: Capsule())
                }
                .buttonStyle(.plain)
                .padding(.bottom, isBarHidden ? 8 : StackCaption<EmptyView>.height + 20)
                .animation(.smooth(duration: 0.25), value: isBarHidden)
            }
        }
        // A local folder's files are yours: only the button moves them.
        .onChange(of: history.newCommits.count, initial: true) { _, count in
            if count > 0, !AutoUpdate.asksToDownload, history.clone?.isLocal == false { history.pull() }
        }
        // The pages skipped are needed now.
        .onChange(of: showsAll) { if issues?.hasGap == true { Task { await refresh() } } }
        .onChange(of: filter.hidden) { if issues?.hasGap == true { Task { await refresh() } } }
        .task(id: showsBookmarks) {
            if !showsBookmarks { bookmarks = nil } else if bookmarks == nil { await loadBookmarks() }
        }
    }

    private var spinner: some View {
        ProgressView()
            .frame(maxWidth: .infinity)
            .listRowSeparator(.hidden)
    }

    // MARK: Loading

    /// All there is on the device: it shows at once.
    private var isHere: Bool {
        isRead && !commits.isEmpty && (branches.clone == nil || branches.refs != nil)
    }

    private func cameLater(_ item: Item) -> Bool {
        item.kind != nil && place.isNew(item.post) && !arranged.contains(item.post.key)
    }

    /// The first new post under what you've reached, if some came in later: maybe one that was here, as none
    /// is skipped. Not once you're among them.
    private func firstBelow(in items: [Item]) -> String? {
        let top = reachedItems
        guard isReady, !showsBookmarks, !isRefreshing, !top.isEmpty else { return nil }
        let below = items.dropFirst(top.count)
        guard below.contains(where: cameLater) else { return nil }
        return below.first { $0.kind != nil && place.isNew($0.post) }?.id
    }

    /// Not as it appears: the list makes it before it's on screen, and new posts would come in under it.
    private func reach(_ index: Int, in items: [Item]) {
        guard !showsBookmarks else { return }
        let count = reachedItems.count
        reached.shown.insert(items[index].id)
        guard index >= count else { return }
        reached.items = Array(items[...index])
        reached.filter = filter
        reached.arrangement = place.arrangement
        if cameLater(items[index]) { arranged = Set(allPosts.map(\.key)) }  // you're among them
    }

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
        if let message = items.dropFirst(index).prefix(Self.lookahead).first(where: { $0.id.hasPrefix("caughtUp:") }) {
            if !hasToDo, issues?.hasLoaded == true {
                hasToDo = true
                Task { await ToDoList.of(branches.projectID).load() }
            }
            if message.id == "caughtUp:", suggestions == nil, !isLoadingSuggestions {
                isLoadingSuggestions = true
                Task { await loadSuggestions() }
            }
        }
        if !showsBookmarks, !foundNothing, index + Self.lookahead >= items.count { loadMore() }
    }

    /// `nil`: its hunks don't show. Only a clone's do: from GitHub, it'd be a request for each.
    private func hunksProject(_ commit: GitCommit) -> ProjectInfo? {
        !commit.isBoundary && !commit.isMerge && branches.clone != nil ? project : nil
    }

    /// Asks for what's new only if Settings lets it. What's here shows either way.
    private func update() async {
        let isAllowed = await AutoUpdate.refresh.isAllowed()
        let isAgain = isComplete
        guard !isUpdating, !isRefreshing, !isAgain || isAllowed && kept.isDue else { return }
        isUpdating = true
        defer { isUpdating = false }
        if isAgain { arranged = Set(allPosts.map(\.key)) }
        project = await ProjectStore.shared.project(id: branches.projectID)
        await kept.readSaved()
        isRead = true
        async let hasBranches = branches.updateAutomatically()
        if isAllowed, kept.isDue { await loadIssues() }
        isUpToDate = await hasBranches && isAllowed
        hasUpdated = true
        guard isAgain else { return }
        if isUpToDate { await history.reload() }
        finish()
    }

    private func loadIssues() async {
        project = await ProjectStore.shared.project(id: branches.projectID)
        if let link, link.forge.issues(of: link) != nil { await kept.refresh() }
        kept.askedAt = .now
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
        // Of the other 55 (times 5): functions, open, forgotten.
        let chances = [1, 7, 3]
        let seen = place.suggested
        var lists = [await randomFunctions().map { symbol in
            Item(id: "function:\(symbol.id)", date: .distantPast, subject: .function(symbol))
        }]
        let service = issues?.hasLoaded != true ? nil : link.flatMap { $0.forge.issues(of: $0) }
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
        guard !finder.isCovered else { return }  // it moved by itself
        let mode = "\(showsAll) \(showsBookmarks) "
        let new = items.filter(\.isPost).reversed().prefix { place.passed.insert(mode + $0.id).inserted }
        for item in new.reversed() { saw(item) }
    }

    private func saw(_ item: Item) {
        if case .suggestion = item.subject { return place.sawSuggested(item.post) }
        place.see(item.post)
        guard isComplete, !showsAll, !showsBookmarks, let kind = item.kind, place.isToExplore(item.post, kind) else { return }
        // One that came in later is still under it.
        let below = items.dropFirst(reachedItems.count)
        guard !below.contains(where: { below in
            below.date > item.date && below.kind.map { place.isToExplore(below.post, $0) } == true
        }) else { return }
        // Those that may have more before it, not listed yet, stay where they were.
        var kinds = shownKinds
        if history.canFetchOlder, let last = history.commits.last, item.date < last.date {
            kinds.removeAll { $0 == .commits }
        }
        if issues?.hasLoaded != true || issues?.errorMessage != nil { kinds.removeAll { $0 == .issues || $0 == .pullRequests } }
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
        isRefreshing = true
        async let isListed = history.refresh()
        await loadIssues()
        isUpToDate = await isListed
        arrange()
        isReady = true
        finish()
        isRefreshing = false
        if hasToDo { Task { await ToDoList.of(branches.projectID).load() } }
        if suggestions != nil { await loadSuggestions() }
    }

    /// Lists what's after where you left off as new. Nothing more is loaded to get back there: what's
    /// older than the first page of commits or issues counts as seen.
    private func arrange() {
        let posts = allPosts
        place.arrange(posts, end: listedEnd, newCount: Self.lookahead)
        arranged = Set(posts.map(\.key))
        hasNewBelow = false
    }

    /// Everything that was asked for came, or failed.
    private func finish() {
        isComplete = true
        guard isUpToDate, history.errorMessage == nil, issues?.errorMessage == nil else { return }
        place.save(allPosts, end: listedEnd)
        kept.save(commits: branches.clone == nil ? history.commits : [], on: project?.ref)
    }

    /// Whatever the filter leaves out, and the commits to pull: they're still new.
    private var allPosts: [FeedPlace.Post] {
        known.map(\.post) + history.newCommits.map { FeedPlace.Post(id: "commit:" + $0.id, date: $0.date) }
    }

    private var listedEnd: Date {
        [history.hasMoreHere ? history.commits.last?.date : nil, issues?.hasMore == true ? issues?.items.last?.date : nil]
            .compactMap { $0 }.max() ?? .distantPast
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

    /// Why a suggestion is there.
    private func label(of item: Item) -> Label<Text, Image>? {
        switch item.subject {
        case .suggestion(let issue, .random):
            Label(issue.isPullRequest ? "Open PR" : "Open Issue", systemImage: issue.symbolImage)
        case .suggestion(_, .forgotten): Label("Forgotten", systemImage: "moon.zzz")
        case .function: Label("Random Function", systemImage: "dice")
        case .commit, .branch, .issue, .toPull, .caughtUp, .olderCommits: nil
        }
    }

    private func issuePost(_ item: Item, _ issue: Issue) -> some View {
        let parts = [item.postID] + kept.updates(of: issue).map(\.id)
        return HeightLimit(height: maxPostHeight + parts.reduce(0) { $0 + (expanded[$1] ?? 0) }) {
            post(item, url: issue.url, issue: issue, onTap: { onOpenIssue(issue, false) }) {
                IssueHeader(issue: issue)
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
            if let issue, case let updates = kept.updates(of: issue), !updates.isEmpty {
                let lastComment = updates.last { if case .comment = $0.content { true } else { false } }
                VStack(spacing: 2) {
                    ForEach(updates) { event in
                        let isWhole = event.id == lastComment?.id || expanded[event.id] != nil
                        EventRow(event: event, isNew: event.id == updates.last?.id,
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
    struct Listing: Equatable {
        let filter: FeedFilter
        let arrangement: Int
    }

    weak var view: UIView?
    /// By a page of the stack, or not yet back where it was.
    var isCovered = false
    /// The first row on screen when the list last came to rest, and how far from the top it was.
    private var place: (listing: Listing, row: IndexPath, y: CGFloat)?

    func keepPlace(in listing: Listing) {
        guard !isCovered, let list = list as? UICollectionView, let row = list.indexPathsForVisibleItems.min(),
              let frame = list.layoutAttributesForItem(at: row)?.frame else { return }
        place = (listing, row, frame.minY - list.contentOffset.y)
    }

    /// Covered, the list guesses its rows' heights again: the same offset is another post.
    func goBack(in listing: Listing) {
        guard let place, place.listing == listing, let list = list as? UICollectionView,
              place.row.section < list.numberOfSections,
              place.row.item < list.numberOfItems(inSection: place.row.section) else { return }
        list.layoutIfNeeded()
        func distance() -> CGFloat? {
            list.layoutAttributesForItem(at: place.row).map { $0.frame.minY - list.contentOffset.y - place.y }
        }
        guard let moved = distance(), abs(moved) > 1 else { return }
        list.scrollToItem(at: place.row, at: .top, animated: false)
        list.layoutIfNeeded()  // now its height is known
        if let left = distance() { list.contentOffset.y += left }
    }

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
