import SwiftUI
import UIKit

/// EXPERIMENT: a project's first screen, under the Code level: its commits (the checked-out branch's),
/// branches, issues and pull requests as one feed. The new ones are on top, the
/// oldest first, then the just fetched ones; then those never seen, back in time from where you left off. Or all of them, the latest
/// first. What was here last time shows at once; what loads comes in below what you've reached. Tap a commit or a branch for its diff, an issue for all of it.
struct FeedPage: View {
    static let symbolName = "newspaper"
    static let margin: CGFloat = 12
    /// Posts made ready below the one showing.
    private static let lookahead = 5

    let branches: ProjectBranches
    let filter: FeedFilter
    /// The one at the bottom. The capsule at the top hides with it.
    let isBarHidden: Bool
    let randomFunctions: () async -> [CodeSymbol]
    let onOpen: (CodeSymbol) -> Void
    let onOpenIssue: (Issue, _ atEnd: Bool) -> Void
    let onToDo: () -> Void
    /// The checked-out branch's.
    @State private var history: HistoryModel
    /// `nil` until what's saved is read.
    @State private var project: ProjectInfo?
    /// There's something to list: what's on the device, or in a new project the first pages.
    @State private var isReady = false
    /// The first pages are loaded, so the new posts are known.
    @State private var isComplete = false
    /// By itself.
    @State private var isUpdating = false
    /// By a pull.
    @State private var isRefreshing = false
    @State private var reached = Reached()
    @State private var issueNumbers = IssueNumbers()
    /// The posts here at first (`FeedPlace.Post.key`): any other was fetched since.
    @State private var arranged: Set<String> = []
    /// Of the fetched ones, those listed while more is asked for: the rest come in together, once all is known.
    @State private var listedFetched: Set<String>?
    /// That was tapped: the fetched ones come before the other new ones.
    @State private var isBrought = false
    /// The issues' texts and comments that show whole, and how much taller that makes their posts.
    @State private var expanded: [String: CGFloat] = [:]
    @State private var diffs = FeedDiffs()
    @State private var functions = FeedFunctions()
    /// Under You're All Caught Up, among the old posts. Both wait for them, as one may be on top.
    @State private var suggestions: [Item]?
    /// Once it's near the screen.
    @State private var isLoadingSuggestions = false
    @State private var isLoadingMore = false
    /// The last page had nothing the filter lists: the next waits for a tap, or it'd go through them all.
    @State private var foundNothing = false
    /// How many commits there were when older ones were last fetched by themselves: not again if none came.
    @State private var fetchedAt = 0
    /// How many times You're All Caught Up bounced.
    @State private var size = CGSize.zero
    /// Of a commit's, over its changes.
    @ScaledMetric(relativeTo: .subheadline) private var textHeight: CGFloat = 150
    @Environment(\.codeTextStyle) private var codeTextStyle
    @Environment(DiffRequests.self) private var diffRequests: DiffRequests?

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
        case post(PostItem)
        /// `nil`: it's a bookmark.
        case suggestion(PostItem, IssueSuggestion?)
        case function(CodeSymbol)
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
            if case .suggestion(let post, _) = subject { post.id } else { id }
        }

        var isPost: Bool {
            if case .suggestion = subject { true } else { kind != nil }
        }

        /// `nil`: not a post, or one shown again.
        var kind: FeedFilter.Kind? {
            if case .post(let post) = subject { post.kind } else { nil }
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

    /// `PostItem.issueNumbers`, by `FeedPlace.Post.key`: found once, as the order is made often.
    private final class IssueNumbers {
        var known: [String: [Int]] = [:]
    }

    private var reachedItems: [Item] {
        guard reached.filter == filter, reached.arrangement == place.arrangement else { return [] }
        // None are while a page covers them.
        guard let last = reached.items.lastIndex(where: { reached.shown.contains($0.id) }) else { return reached.items }
        return Array(reached.items[...last])
    }

    /// `nil` for a folder that isn't on a forge.
    private var link: RepoLink? { project?.forgeLink }

    private var showsAll: Bool { filter.showsAll }
    private var showsCommits: Bool { filter.lists(.commits) }
    private var hasMoreCommits: Bool { showsCommits && history.hasMoreHere }
    private var hasMoreIssues: Bool {
        guard let issues, filter.lists(.issues) || filter.lists(.pullRequests) else { return false }
        return issues.hasMore && !issues.items.isEmpty
    }

    private func isListed(_ item: Item) -> Bool {
        item.kind.map(filter.lists) ?? true
    }

    private var commits: [GitCommit] {
        history.commits.isEmpty ? kept.commits(on: project?.ref) : history.commits
    }

    /// All that's known, in no order. Not what a pull request's post says already: its branch, and the commit
    /// that merged it.
    private var known: [Item] {
        let pulled = PullBranches.of(branches.projectID).names
        let here = Set(commits.map(\.id))
        // The new ones aren't downloaded yet: their posts are without their changes.
        let new = history.newCommits.filter { !here.contains($0.id) }
        var posts = (new + commits).filter { !$0.isMerge }.map(PostItem.commit)
        posts += branches.names.filter { !pulled.contains($0) }.map(PostItem.branch)
        posts += (issues?.items ?? []).map(PostItem.issue)
        return posts.map { Item(id: $0.id, date: $0.date(in: branches) ?? .distantPast, subject: .post($0)) }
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
            case .olderCommits: current[item.id]  // it goes once it's done
            default: current[item.id] ?? item
            }
        }
        let ids = Set(stay.map(\.id))
        return stay + inOrder.filter { !ids.contains($0.id) }
    }

    /// Down to where every list with more to come has got: past it, more would be put in over what's read.
    private func ordered(_ known: [Item], under top: [Item]) -> [Item] {
        // The latest first.
        let listed = known.filter { $0.date >= end && isListed($0) && !isWaiting($0) }.sorted { $0.date > $1.date }
        var past = showsAll ? listed : listed.filter { place.isToExplore($0.post) }
        if showsCommits, history.canFetchOlder, !history.hasMoreHere, let last = history.commits.last {
            past.insert(Item(id: "older:", date: last.date, subject: .olderCommits),
                        at: past.firstIndex { $0.date < last.date } ?? past.endIndex)
        }
        guard !showsAll else {
            // After the last new one. Another id: made again when the filter changes, its suggestions load.
            let seen = past.lastIndex { $0.kind != nil && place.isNew($0.post) }.map { $0 + 1 } ?? 0
            if isComplete { past.insert(Item(id: "caughtUp:all", date: .now, subject: .caughtUp), at: seen) }
            return past
        }
        let new = listed.filter { place.isNew($0.post) }.reversed()
        let waiting = new.filter { !wasFetched($0) }, fetched = new.filter(wasFetched)
        var items = grouped(isBrought ? fetched + waiting : waiting + fetched)
        guard isComplete else { return items + past }
        items.append(Item(id: "caughtUp:", date: .now, subject: .caughtUp))
        return suggestions == nil ? items : items + mixed(past, under: items + top)
    }

    /// Those about the same issue together, where the first of them is: the issue, its commits, then its
    /// pull request.
    private func grouped(_ items: [Item]) -> [Item] {
        var groups: [[Item]] = []
        var places: [Int: Int] = [:]  // of an issue's group
        for item in items {
            let issues = numbers(of: item)
            let found = Set(issues.compactMap { places[$0] }).sorted()
            let place = found.first ?? groups.count
            if found.isEmpty { groups.append([]) }
            // It's about several: their groups become one.
            for other in found.dropFirst() {
                groups[place] += groups[other]
                groups[other] = []
                places = places.mapValues { $0 == other ? place : $0 }
            }
            groups[place].append(item)
            for number in issues { places[number] = place }
        }
        return groups.flatMap { group in
            [FeedFilter.Kind.issues, .branches, .commits, .pullRequests].flatMap { kind in group.filter { $0.kind == kind } }
        }
    }

    private func numbers(of item: Item) -> [Int] {
        guard case .post(let post) = item.subject else { return [] }
        if let known = issueNumbers.known[item.post.key] { return known }
        let found = post.issueNumbers
        issueNumbers.known[item.post.key] = found
        return found
    }

    /// With the suggestions: each time, a post is next in 30 of 100. The rest of them follow once there are
    /// no more posts.
    private func mixed(_ posts: [Item], under new: [Item]) -> [Item] {
        let listed = Set(new.map(\.id))
        var left = (suggestions ?? []).filter { item in
            // With a filter, only what it's for.
            guard case .suggestion(let post, _) = item.subject else { return filter.only == nil }
            return filter.lists(post.kind) && !listed.contains(item.postID)
        }[...]
        // Not a post as well: once older posts came, its suggestion would go, and move the others.
        let suggested = Set(left.map(\.postID))
        var past = posts.filter { !suggested.contains($0.id) }[...]
        var items: [Item] = []
        var count = 0
        while true {
            // Random, but the same each time the list is made.
            let random = left.first.map { Double(UInt(bitPattern: $0.id.hashValue) % 1000 + 1) / 1000 }
            if let random, random > pow(0.3, Double(count + 1)) {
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
        let items = self.items
        let isBusy = GitDownloads.shared.isShowing(branches.projectID)
        return List {
            ForEach([history.errorMessage, issues?.errorMessage].compactMap { $0 }, id: \.self) {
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
                        if isPassed, !was, passed(items[...index]) { place.checks += 1 }
                    }
                    .postRow()
            }
            if foundNothing, hasMoreCommits || hasMoreIssues {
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
        .background(StatusBarTap {
            if let first = items.first { withAnimation { list.scrollTo(first.id, anchor: .top) } }
            if !isRefreshing { Task { await load(isPulled: true) } }
        }.ignoresSafeArea())
        .contentMargins(.top, 36, for: .scrollContent)  // the capsule's: it doesn't cover the first title
        .contentMargins(.bottom, StackCaption<EmptyView>.height + 24, for: .scrollContent)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
        .refreshable { await Task { await load(isPulled: true) }.value }  // not cancelled as the list changes
        .modifier(HistoryEvents(model: history))
        // Not each time it's come back to from another screen.
        .task { if !isComplete { await Task { await load() }.value } }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            Task { await load() }
        }
        // Not the first time: where the new posts start isn't known.
        .onChange(of: isHere, initial: true) { _, isHere in
            guard isHere, !isReady, place.isStarted else { return }
            arrange()
        }
        .onChange(of: Set(items.filter { $0.kind != nil && place.isNew($0.post) }.map(\.post.key)), initial: true) {
            place.listedNew = $1
        }
        .onChange(of: items.filter(wasFetched).count) { old, count in
            let below = items.dropFirst(reachedItems.count).filter(wasFetched).count
            guard count > old, below > 0 else { return }
            if below <= count - old { isBrought = false }  // you've reached those before
        }
        // The posts don't show behind the status bar.
        .overlay(alignment: .top) {
            Color.clear
                .frame(height: 0)
                .background(Color(uiColor: .systemBackground), ignoresSafeAreaEdges: .top)
        }
        // Over the list: nothing moves as they come and go.
        .overlay(alignment: .top) {
            // With the bar at the bottom, where the status shows.
            let isShown = !isBarHidden && !isBusy
            let hasPull = isShown && !history.newCommits.isEmpty
            let hasCount = isShown && !hasPull && isReady && place.unreadCount > 0
            ZStack {
                if hasPull { pullCapsule.transition(.opacity) }
                if hasCount {
                    Button { bringFetched(in: list) } label: {
                        let count = Self.countText(new: items.filter(hasDot).count, unread: place.unreadCount)
                        Text("\(Text.newDot) \(count)")
                            .modifier(BlurIn())
                            .id(count)
                            .padding(.horizontal, 16)
                            .modifier(Floating())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Goes to them")
                    .transition(.opacity)
                }
            }
            .animation(.floating, value: [hasPull, hasCount])
        }
        .overlay(alignment: .top) { ReadCheck(place: place) }
        .onChange(of: place.unreadCount > 0, initial: true) { if $1 { place.isCelebrated = false } }
        // A local folder's files are yours: only the button moves them.
        .onChange(of: history.newCommits.count, initial: true) { _, count in
            if count > 0, !AutoUpdate.asksToDownload, history.clone?.isLocal == false { history.pull() }
        }
        // Read again, with other files.
        .onChange(of: CloneChanges.shared.filters[branches.projectID]) { diffs = FeedDiffs() }
        // The pages skipped are needed now.
        .onChange(of: showsAll) { if issues?.hasGap == true { Task { await load(isPulled: true) } } }
    }

    private var spinner: some View {
        ProgressView()
            .frame(maxWidth: .infinity)
            .listRowSeparator(.hidden)
    }

    /// The new commits' posts are without their changes until then.
    private var pullCapsule: some View {
        Button { history.pull() } label: {
            let title = String(localized: "Pull \(history.newCommits.count) New Commits")
            Label {
                Text(title)
            } icon: {
                Image(systemName: "arrow.down.circle").foregroundStyle(.tint)
            }
            .padding(.horizontal, 16)
            .modifier(Floating())
        }
        .buttonStyle(.plain)
    }

    // MARK: Loading

    /// All there is on the device: it shows at once.
    private var isHere: Bool {
        project != nil && !commits.isEmpty && (branches.clone == nil || branches.refs != nil)
    }

    private func wasFetched(_ item: Item) -> Bool {
        item.kind != nil && place.isNew(item.post) && !arranged.contains(item.post.key)
    }

    /// For what else is new.
    private func isWaiting(_ item: Item) -> Bool {
        listedFetched.map { wasFetched(item) && !$0.contains(item.post.key) } ?? false
    }

    /// The blue dot.
    private func hasDot(_ item: Item) -> Bool {
        wasFetched(item) && !place.read.contains(item.post.key)
    }

    private static func countText(new: Int, unread: Int) -> String {
        if new == 0 { return String(localized: "\(unread) Unread") }
        if unread > new { return String(localized: "\(new) New · \(unread) Unread") }
        return new == 1 ? String(localized: "1 New Post") : String(localized: "\(new) New Posts")
    }

    /// To right under what you've reached, so none is skipped.
    private func bringFetched(in list: ScrollViewProxy) {
        isBrought = true
        Task {
            try? await Task.sleep(for: .milliseconds(100))  // until they're moved in the list
            guard let first = items.dropFirst(reachedItems.count).first else { return }
            withAnimation { list.scrollTo(first.id, anchor: .top) }
        }
    }

    /// Not as it appears: the list makes it before it's on screen, and new posts would come in under it.
    private func reach(_ index: Int, in items: [Item]) {
        let count = reachedItems.count
        reached.shown.insert(items[index].id)
        guard index >= count else { return }
        reached.items = Array(items[...index])
        reached.filter = filter
        reached.arrangement = place.arrangement
    }

    /// Reads the next posts' changes, and lists more before the end comes on screen.
    private func appeared(_ index: Int, in items: [Item]) {
        for item in items.dropFirst(index + 1).prefix(Self.lookahead) {
            switch item.subject {
            case .post(.commit(let commit)), .suggestion(.commit(let commit), _):
                guard let project = hunksProject(commit) else { continue }
                Task { await diffs.load(commit.id, project: project, theme: codeTextStyle.theme) }
            case .function(let symbol):
                Task { await functions.load(symbol, theme: codeTextStyle.theme) }
            default: continue
            }
        }
        // You may not be caught up. Once a minute at most, and only if Settings says so.
        if items.dropFirst(index).prefix(Self.lookahead).contains(where: { $0.id.hasPrefix("caughtUp:") }) {
            Task { await load() }
        }
        if suggestions == nil, !isLoadingSuggestions,
           items.dropFirst(index).prefix(Self.lookahead).contains(where: { $0.id == "caughtUp:" }) {
            isLoadingSuggestions = true
            Task { await loadSuggestions() }
        }
        if !foundNothing, index + Self.lookahead >= items.count { loadMore() }
    }

    /// `nil`: its hunks don't show. Only a clone's do: from GitHub, it'd be a request for each.
    private func hunksProject(_ commit: GitCommit) -> ProjectInfo? {
        !commit.isBoundary && branches.clone != nil && !history.isNew(commit) ? project : nil
    }

    /// On opening, on coming back to the app, near You're All Caught Up, and on a pull: that one asks
    /// whatever Settings says, and puts the posts in order again. What's here shows meanwhile.
    private func load(isPulled: Bool = false) async {
        let isAllowed = await isPulled ? true : AutoUpdate.refresh.isAllowed()
        let isAsked = isPulled || isAllowed && kept.isDue
        guard isPulled || !isUpdating && !isRefreshing && (!isComplete || isAsked) else { return }
        if isPulled { isRefreshing = true } else { isUpdating = true }
        defer { if isPulled { isRefreshing = false } else { isUpdating = false } }
        await kept.readSaved()
        project = await ProjectStore.shared.project(id: branches.projectID)
        listedFetched = Set(known.filter(wasFetched).map(\.post.key))
        async let isListed = loadCommits(isPulled: isPulled)
        if isAsked {
            if let link, link.forge.issues(of: link) != nil { await kept.refresh() }
            kept.askedAt = .now
        }
        let isUpToDate = await isListed && isAllowed
        listedFetched = nil
        if isPulled || !isReady { arrange() }
        isComplete = true
        if isUpToDate, history.errorMessage == nil, issues?.errorMessage == nil {
            place.save(allPosts, end: listedEnd)
            kept.save(commits: branches.clone == nil ? history.commits : [], on: project?.ref,
                      readTo: place.savedDate ?? .now)
        }
        if isPulled, !showsAll, suggestions != nil { await loadSuggestions() }
    }

    /// The branches too. The new ones are pulled meanwhile.
    /// - Returns: whether they're the latest.
    private func loadCommits(isPulled: Bool) async -> Bool {
        if isPulled { Task { await readFiles() } }
        let isListed = await isPulled ? history.refresh() : branches.updateAutomatically()
        await history.loadOnce()
        if isListed, !isPulled { await history.reload() }
        return isListed
    }

    /// What isn't from Git: a Web project's file list, and a folder's files, edits included.
    private func readFiles() async {
        let projectID = branches.projectID
        guard let clone = branches.clone else {
            _ = try? await ProjectStore.shared.tree(for: projectID, refresh: true)
            return
        }
        guard !CloneIndex.shared.isRepository(clone) else { return }
        do {
            try await CloneStore.shared.refreshLocal(projectID: projectID)
            _ = try await ProjectStore.shared.tree(for: projectID, refresh: true)
            CloneChanges.shared.didChange(projectID)
        } catch {
            await GitDownloads.shared.failed(String(localized: "Couldn’t Read the Folder"), error)
        }
    }

    /// In random order, by how likely each kind is, however many it has. Without a connection, or the
    /// feed's issues, there are only functions, and bookmarks that aren't issues.
    private func loadSuggestions() async {
        // Of the other 70 (times 5): functions, open, forgotten, bookmarks.
        let chances = [1, 4, 2, 7]
        var lists = [await randomFunctions().map { symbol in
            Item(id: "function:\(symbol.id)", date: .distantPast, subject: .function(symbol))
        }]
        let service = issues?.hasLoaded != true ? nil : link.flatMap { $0.forge.issues(of: $0) }
        // All at once: the old posts wait for them.
        let loading = IssueSuggestion.allCases.map { suggestion in
            (suggestion, Task { (try? await service?.issues(suggestion)) ?? [] })
        }
        // Not all: each issue is a request.
        let projectID = branches.projectID
        let bookmarks = branches.bookmarked.shuffled().prefix(10).map { id in
            Task { try? await PostItem.read(id, projectID: projectID) }
        }
        for (suggestion, task) in loading {
            lists.append(await task.value.map { issue in
                Item(id: "suggested:issue:\(issue.id)", date: issue.date, subject: .suggestion(.issue(issue), suggestion))
            })
        }
        var bookmarked: [Item] = []
        for task in bookmarks {
            guard let post = await task.value else { continue }
            bookmarked.append(Item(id: "suggested:" + post.id, date: post.date(in: branches) ?? .distantPast,
                                   subject: .suggestion(post, nil)))
        }
        lists.append(bookmarked)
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
                if !showsAll { issues?.skip(to: place.page) }
                await issues?.more()
            } else {
                await history.showMore()
            }
            // Not while it's still getting back to where you left off.
            foundNothing = items.count == count && (showsAll || end < place.explored)
            isLoadingMore = false
        }
    }

    /// Scrolled past: a fast scroll skips some, so it's all those before the last too, once each. They
    /// stay seen when you scroll back.
    /// - Returns: whether one won't be listed again: a new one, which the full timeline still has.
    private func passed(_ items: ArraySlice<Item>) -> Bool {
        let new = items.filter(\.isPost).reversed().prefix { place.passed.insert("\(showsAll) \($0.post.key)").inserted }
        for item in new.reversed() { saw(item) }
        return !showsAll && new.contains { $0.kind != nil && place.isNew($0.post) }
    }

    private func saw(_ item: Item) {
        place.see(item.post)
        clearDot(of: item)
        // Only with all of them here: the others would be skipped.
        guard isComplete, !showsAll, filter.only == nil, history.errorMessage == nil,
              issues.map({ $0.hasLoaded && $0.errorMessage == nil }) ?? true,
              item.kind != nil, place.isToExplore(item.post) else { return }
        // One that came in later is still under it.
        guard !items.dropFirst(reachedItems.count).contains(where: {
            $0.kind != nil && $0.date > item.date && place.isToExplore($0.post)
        }) else { return }
        var page: Int?
        if case .post(.issue(let issue)) = item.subject { page = issues?.pages[issue.id] }
        place.explore(item.post, page: page)
    }

    /// In the lists of commits and branches. A pull request's post is its branch's too.
    private func clearDot(of item: Item) {
        var branch: String?
        switch item.subject {
        case .post(.commit(let commit)), .suggestion(.commit(let commit), _):
            UnseenCommits.shared.markSeen(commit.id, in: branches.projectID)
        case .post(.branch(let name)), .suggestion(.branch(let name), _):
            branch = name
        case .post(.issue(let issue)), .suggestion(.issue(let issue), _):
            let pull = PullBranches.of(branches.projectID).known[issue.id]
            branch = pull.flatMap { $0.isFork ? nil : branches.listed($0.name) }
        case .function, .caughtUp, .olderCommits:
            break
        }
        if let branch, branches.unread.contains(branch) { branches.markRead([branch]) }
    }

    /// Lists what's after where you left off as new. Nothing more is loaded to get back there.
    private func arrange() {
        place.arrange(end: listedEnd)
        if !isReady { arranged = Set(allPosts.map(\.key)) }
        isReady = true
    }

    /// Whatever the filter leaves out: it's still new.
    private var allPosts: [FeedPlace.Post] { known.map(\.post) }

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
        case .post(.commit(let commit)), .suggestion(.commit(let commit), _):
            post(item, .commit(commit), onTap: { history.open(commit, in: diffRequests) }) {
                PostHeader(title: Reference.linked(AttributedString(commit.summary), in: link), isNew: hasDot(item),
                           detail: "\(commit.author) · \(commit.shortID)", date: commit.date, symbolImage: "plusminus",
                           avatar: link?.avatar(ofEmail: commit.email))
            } content: {
                let details = commit.message.dropFirst(commit.summary.count)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !details.isEmpty {
                    CutText(text: Reference.linked(AttributedString(details), in: link),
                            lineLimit: expanded[item.id] == nil ? 4 : nil) { expanded[item.id] = $0 }
                        .font(.subheadline)
                }
            } media: {
                if let project = hunksProject(commit) {
                    FeedHunks(commit: commit.id, project: project, diffs: diffs,
                              size: CGSize(width: size.width - 2 * Self.margin, height: size.height - 196 - textHeight)) { hunk in
                        saw(item)
                        diffRequests?.showCommit(commit, path: hunk.path, line: hunk.line)
                    }
                }
            }
        case .post(.branch(let name)), .suggestion(.branch(let name), _):
            post(item, .branch(name), onTap: { diffRequests?.showComparison(branches.comparison(for: name)) }) {
                PostHeader(title: AttributedString(name), isNew: hasDot(item), font: .headline.monospaced(),
                           detail: branches.merged.contains(name) ? String(localized: "Merged") : String(localized: "Branch"),
                           date: branches.dates[name], symbolImage: "arrow.triangle.branch")
            } content: {} media: {}
        case .post(.issue(let issue)), .suggestion(.issue(let issue), _):
            issuePost(item, issue)
        case .function(let symbol):
            FeedFunction(symbol: symbol, functions: functions) { onOpen(symbol) }
        case .caughtUp:
            ContentUnavailableView {
                CaughtUpLabel(place: place)
            } description: {
                Text("You’ve seen all new posts.")
            } actions: {
                Button("To Do", systemImage: ToDoPage.symbolName, action: onToDo)
                    .buttonStyle(.borderless)  // only the button, not the whole row
            }
                // The last new ones may not get to scroll off.
                .onScrollVisibilityChange(threshold: 0.95) { isShown in
                    let items = self.items
                    guard isShown, let end = items.firstIndex(where: { $0.id == item.id }) else { return }
                    _ = passed(items[..<end])
                    place.isCelebrated = true
                }
        case .olderCommits:
            olderRow
        }
    }

    /// Why a suggestion is there.
    private func label(of item: Item) -> Label<Text, Image>? {
        switch item.subject {
        case .suggestion(let post, .random?):
            Label(post.kind == .pullRequests ? "Open PR" : "Open Issue", systemImage: post.kind.symbolImage)
        case .suggestion(_, .forgotten?): Label("Forgotten", systemImage: "moon.zzz")
        case .suggestion(_, nil): Label("Bookmarked", systemImage: "bookmark")
        case .function: Label("Random Function", systemImage: "dice")
        case .post, .caughtUp, .olderCommits: nil
        }
    }

    private func issuePost(_ item: Item, _ issue: Issue) -> some View {
        let updates = kept.updates(of: issue)
        let parts = [item.postID] + updates.map(\.id)
        // Just closed, its text rarely matters anymore. Updated, you've likely read it: about half of what fits.
        let isClosed = issue.state == .closed || issue.state == .merged
        let isLast = (updates.last?.content.date ?? issue.stateDate).timeIntervalSince(issue.stateDate) < 5  // not to the second
        let limit = isClosed && isLast ? 0 : issue.isUpdated ? 12 : nil
        return HeightLimit(height: maxPostHeight + parts.reduce(0) { $0 + (expanded[$1] ?? 0) }) {
            post(item, .issue(issue), onTap: { onOpenIssue(issue, false) }) {
                IssueHeader(issue: issue, isNew: hasDot(item))
            } content: {
                IssueContent(issue: issue, branches: branches, lineLimit: expanded[item.postID] == nil ? limit : nil) {
                    expanded[item.postID, default: 0] += $0
                }
            } media: {}
        }
    }

    /// Too tall, the content gives way first, then the comments.
    private func post(_ item: Item, _ post: PostItem, onTap: @escaping () -> Void,
                      @ViewBuilder header: () -> some View, @ViewBuilder content: () -> some View,
                      @ViewBuilder media: () -> some View) -> some View {
        let issue: Issue? = if case .issue(let issue) = post { issue } else { nil }
        return VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 10) {
                header()
                    .modifier(PostMenu(post: post, link: link))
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
    private var olderRow: some View {
        let isBusy = GitDownloads.shared.active.contains(branches.projectID)
        return Button("Fetch Older Commits", systemImage: "arrow.down.circle") { history.fetchOlder() }
            .frame(maxWidth: .infinity)
            .disabled(isBusy)
            .onAppear {
                guard !isBusy, !AutoUpdate.asksToDownload, fetchedAt != history.commits.count else { return }
                fetchedAt = history.commits.count
                history.fetchOlder()
            }
            .id(isBusy)  // appears again once something else is done
    }
}

/// Behind a list: told of a tap on the status bar in its place, also when the list is at the top already.
private struct StatusBarTap: UIViewRepresentable {
    let onTap: () -> Void

    func makeUIView(context: Context) -> TapView { TapView() }

    func updateUIView(_ view: TapView, context: Context) {
        view.onTap = onTap
        // iOS asks none if there are two.
        if view.list == nil { view.list = view.findList() }
        view.list?.scrollsToTop = false
    }

    final class TapView: UIScrollView, UIScrollViewDelegate {
        var onTap: () -> Void = {}
        weak var list: UIScrollView?

        init() {
            super.init(frame: .zero)
            delegate = self
            contentInsetAdjustmentBehavior = .never
            showsVerticalScrollIndicator = false
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        /// Never at its top: it wouldn't be asked there.
        override func layoutSubviews() {
            super.layoutSubviews()
            let size = CGSize(width: bounds.width, height: bounds.height + 1)
            if contentSize != size { contentSize = size }
            if contentOffset.y != 1 { contentOffset.y = 1 }
        }

        func scrollViewShouldScrollToTop(_ scrollView: UIScrollView) -> Bool {
            onTap()
            return false
        }

        /// The nearest one that can be pulled.
        func findList() -> UIScrollView? {
            var place = superview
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
}
