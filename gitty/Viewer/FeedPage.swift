import SwiftUI
import UIKit

/// EXPERIMENT: a project's first screen, under the Code level: its commits (the checked-out branch's, and the
/// latest of the other downloaded ones), issues and pull requests as one feed. The new ones are on top, the
/// oldest first; then those never seen, back in time from where you left off. Or all of them, the latest
/// first. What was here last time shows at once; what loads comes in below what you've reached. Tap a commit for its diff, an issue for all of it.
struct FeedPage: View {
    static let symbolName = "newspaper"
    static let margin: CGFloat = 12
    /// Posts made ready below the one showing.
    private static let lookahead = 5
    /// Of an issue's text, and of its last comment.
    private static let maxLines = 12

    let branches: ProjectBranches
    /// Seen or not, the latest first. A binding: a task that outlasts a change of it reads the new one.
    @Binding var showsAll: Bool
    /// The one at the bottom. A binding: only `FeedCapsule` reads it, so the feed isn't drawn again with it.
    @Binding var isBarHidden: Bool
    let onOpenIssue: (Issue, _ atEnd: Bool) -> Void
    /// `nil` until what's saved is read.
    @State private var project: ProjectInfo?
    /// There's something to list: what's on the device, or in a new project the first pages.
    @State private var isReady = false
    /// The first pages are loaded, so the new posts are known.
    @State private var isComplete = false
    /// One at a time (see `load`).
    @State private var loading: Task<Void, Never>?
    /// Made by `makeList`.
    @State private var items: [Item] = []
    @State private var reached = Reached()
    /// The issues' texts and comments that show whole.
    @State private var expanded: Set<String> = []
    @State private var diffs = FeedDiffs()
    /// Under You're All Caught Up, among the old posts. Both wait for them, as one may be on top.
    @State private var suggestions: [Item]?
    /// Once it's near the screen.
    @State private var isLoadingSuggestions = false
    @State private var isLoadingMore = false
    /// The next page waits for a tap: the last one had nothing to list, or it'd go through them all, or
    /// older commits have to be fetched.
    @State private var foundNothing = false
    /// How many commits there were when older ones were last fetched by themselves: not again if none came.
    @State private var fetchedAt = 0
    @State private var size = CGSize.zero
    @Environment(\.codeTextStyle) private var codeTextStyle
    @Environment(\.colorScheme) private var colorScheme
    @Environment(DiffRequests.self) private var diffRequests: DiffRequests?

    private struct Item: Identifiable {
        let id: String
        let date: Date
        /// `nil`: You're All Caught Up.
        let content: PostItem?
        /// Why it's suggested. `nil`: it isn't.
        let reason: Label<Text, Image>?

        var post: FeedPlace.Post { FeedPlace.Post(id: postID, date: date) }

        /// What it's bookmarked by (`ProjectBranches.bookmarked`).
        var postID: String { content?.id ?? id }

        /// `nil`: not a post, or one shown again.
        var kind: PostItem.Kind? { reason == nil ? content?.kind : nil }
    }

    private final class Reached {
        /// On screen now. As the list opens, it's more for a moment: the rows start out short.
        var shown: Set<String> = []
        /// `reachedCount` as the last one came on screen.
        var count = 0
    }

    /// The items down to the last one on screen: they stay in place, whatever loads.
    private var reachedCount: Int {
        // None are while a page covers them.
        items.lastIndex { reached.shown.contains($0.id) }.map { $0 + 1 } ?? reached.count
    }

    /// `nil` for a folder that isn't on a forge.
    private var link: RepoLink? { project?.forgeLink }

    private var hasMoreCommits: Bool { history.hasMoreHere || history.canFetchOlder }
    /// What comes next has to be downloaded.
    private var isFetchNext: Bool { !history.hasMoreHere && history.canFetchOlder && !isIssuesNext }
    private var isIssuesNext: Bool { hasMoreIssues && issuesEnd >= commitsEnd }
    private var hasMoreIssues: Bool {
        guard let issues else { return false }
        return issues.hasMore && !issues.items.isEmpty
    }

    private var commits: [GitCommit] {
        history.commits.isEmpty ? kept.commits(on: project?.ref) : history.commits
    }

    /// The downloaded branches, less the checked-out one. Not a pull request's, whose post says it already.
    private var others: [String] {
        let pulled = PullBranches.of(branches.projectID).names
        let current = branches.clone?.ref.name ?? ""
        return branches.names.filter {
            branches.latest[$0] != nil && $0 != current && $0 != "origin/" + current && !pulled.contains($0)
        }
    }

    /// What Pull would bring: the checked-out branch's new commits, and the latest of the others.
    private var notPulled: [FeedPlace.Post] {
        history.newCommits.map { FeedPlace.Post(id: "commit:" + $0.id, date: $0.date) } + others.compactMap { name in
            branches.newCommit(on: name).map { FeedPlace.Post(id: "commit:" + $0, date: branches.dates[name] ?? .distantPast) }
        }
    }

    /// Where a commit is, if it isn't on the checked-out branch.
    private func branch(of commit: GitCommit) -> String? {
        guard !commits.contains(where: { $0.id == commit.id }) else { return nil }
        return others.first { branches.latest[$0]?.id == commit.id && !branches.merged.contains($0) }
    }

    /// All that's known, in no order. A commit once, whichever branches it's on, and not one that merges: its
    /// pull request's post says it.
    private var known: [Item] {
        var ids: Set<String> = []
        var posts = (commits + others.compactMap { branches.latest[$0] })
            .filter { !$0.isMerge && ids.insert($0.id).inserted }.map(PostItem.commit)
        posts += (issues?.items ?? []).map(PostItem.issue)
        return posts.map { Item(id: $0.id, date: $0.date(in: branches) ?? .distantPast, content: $0, reason: nil) }
    }

    /// What you've reached, then the rest in order. Only as something in it changes, not each time the page
    /// is drawn.
    private func makeList() {
        guard isReady else { return }
        let all = known, top = Array(items.prefix(reachedCount))
        let inOrder = ordered(all, under: top)
        let current = Dictionary((inOrder + all).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let stay = top.map { current[$0.id] ?? $0 }
        let ids = Set(stay.map(\.id))
        items = stay + inOrder.filter { !ids.contains($0.id) }
        place.listedNew = Set(items.filter { $0.kind != nil && place.isNew($0.post) }.map(\.post.key))
    }

    /// Down to where every list with more to come has got: past it, more would be put in over what's read.
    private func ordered(_ known: [Item], under top: [Item]) -> [Item] {
        // New ones show even if commits as old aren't downloaded. The latest first.
        let end = self.end, newEnd = listedEnd
        let listed = known.filter { $0.date >= (place.isNew($0.post) ? newEnd : end) }
            .sorted { $0.date > $1.date }
        var past = showsAll ? listed : listed.filter { place.isToExplore($0.post) }
        guard !showsAll else {
            // After the last new one. Another id: made again when `showsAll` changes, its suggestions load.
            let seen = past.lastIndex { $0.kind != nil && place.isNew($0.post) }.map { $0 + 1 } ?? 0
            if isComplete { past.insert(Item(id: "caughtUp:all", date: .now, content: nil, reason: nil), at: seen) }
            return past
        }
        var items = grouped(listed.filter { place.isNew($0.post) }.reversed())
        guard isComplete else { return items + past }
        items.append(Item(id: "caughtUp:", date: .now, content: nil, reason: nil))
        return suggestions == nil ? items : items + mixed(past, under: items + top)
    }

    /// Those about the same issue together, where the first of them is: the issue, its commits, then its
    /// pull request.
    private func grouped(_ items: [Item]) -> [Item] {
        var issues: [Int: Int] = [:]  // the first one each pull request is about
        for item in items where item.kind == .pullRequests {
            if let numbers = item.content?.issueNumbers, numbers.count > 1 { issues[numbers[0]] = numbers[1] }
        }
        var groups: [[Item]] = []
        var places: [Int: Int] = [:]  // of an issue's group
        for item in items {
            let number = item.content?.issueNumbers.first.map { issues[$0] ?? $0 }
            if let number, let place = places[number] {
                groups[place].append(item)
            } else {
                if let number { places[number] = groups.count }
                groups.append([item])
            }
        }
        return groups.flatMap { group in
            PostItem.Kind.allCases.flatMap { kind in group.filter { $0.kind == kind } }
        }
    }

    /// With the suggestions: each time, a post is next in 30 of 100. The rest of them follow once there are
    /// no more posts.
    private func mixed(_ posts: [Item], under new: [Item]) -> [Item] {
        let listed = Set(new.map(\.id))
        var left = (suggestions ?? []).filter { !listed.contains($0.postID) }[...]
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

    /// The checked-out branch's.
    private var history: HistoryModel { HistoryModel.of(branches.projectID) }
    private var kept: FeedIssues { FeedIssues.of(branches.projectID) }
    private var issues: PagedList<Issue>? { kept.list }
    private var place: FeedPlace { FeedPlace.of(branches.projectID) }
    private var end: Date { max(commitsEnd, issuesEnd) }
    private var commitsEnd: Date { hasMoreCommits ? history.commits.last?.date ?? .distantPast : .distantPast }
    private var issuesEnd: Date { hasMoreIssues ? issues?.items.last?.date ?? .distantPast : .distantPast }

    var body: some View {
        ScrollViewReader { feed($0) }
            // Not while it refreshes: what's new comes in together, once all is known.
            .onChange(of: sources) { if loading == nil { makeList() } }
            .onChange(of: order) {
                items = []  // nothing stays in place
                makeList()
            }
    }

    /// What the list is made of. Unchanged arrays are compared at once.
    private var sources: [AnyHashable] {
        let latest: [GitCommit?] = others.map { branches.latest[$0] }
        return [AnyHashable(commits), AnyHashable(issues?.items), AnyHashable(latest)]
    }

    private var order: [AnyHashable] { [AnyHashable(place.arrangement), AnyHashable(showsAll)] }

    /// Always one view: the list makes only the rows near the screen.
    private func listRow(_ index: Int, in items: [Item]) -> some View {
        let item = items[index]
        return VStack(alignment: .leading, spacing: 10) {
            item.reason
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            row(item)
        }
        .modifier(TurnsIntoCheck(isOn: { hasDot(item) }) {
            if hasDot(item) { place.checks += 1 }
            passed(items[...index])
        })
        .onAppear { appeared(index, in: items) }
        .onScrollVisibilityChange(threshold: 0.01) { isShown in
            if isShown { reach(item) } else { reached.shown.remove(item.id) }
        }
        .onDisappear { reached.shown.remove(item.id) }
        .postRow()
    }

    private func feed(_ list: ScrollViewProxy) -> some View {
        // The rows' places are in this one, also once there's a newer one.
        let items = self.items, notPulled = Set(self.notPulled.map(\.id))
        return List {
            ForEach(items.enumerated().map { $0 }, id: \.element.id) { index, _ in listRow(index, in: items) }
            if foundNothing, hasMoreCommits || hasMoreIssues {
                moreButton
            } else if !isReady || hasMoreCommits || hasMoreIssues || (!showsAll && suggestions == nil) {
                // Seen only when what was loaded ahead had nothing to list yet, or is slow.
                spinner
                    .onAppear { loadMore() }
                    // A new one each time: the same one went on loading.
                    .id("\(history.commits.count) \(issues?.items.count ?? 0) \(suggestions == nil) \(isFetchNext)")
            }
        }
        .listStyle(.plain)
        .scrollIndicators(.hidden)
        .background(StatusBarTap {
            if let first = items.first { withAnimation { list.scrollTo(first.id, anchor: .top) } }
            if loading == nil { Task { await load(isPulled: true) } }
        }.ignoresSafeArea())
        // The list's own showed gray over the first post for a moment as a menu's blur went.
        .scrollContentBackground(.hidden)
        .background(Color(uiColor: .systemBackground))
        .contentMargins(.top, 36, for: .scrollContent)  // the capsule's: it doesn't cover the first title
        .contentMargins(.bottom, StackCaption<EmptyView>.height + 24, for: .scrollContent)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
        .refreshable { await Task { await load(isPulled: true) }.value }  // not cancelled as the list changes
        .onChange(of: CloneChanges.shared.changes[branches.projectID]) {
            Task {
                await history.reload()
                makeList()  // the same commits may have no older ones now
                // Goes on, but not if none came.
                if fetchedAt != history.commits.count { foundNothing = false }
            }
        }
        // Not each time it's come back to from another screen.
        .task {
            if !isComplete { await Task { await load(isPulled: false) }.value }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            Task { await load(isPulled: false) }
        }
        // Not the first time: where the new posts start isn't known.
        .onChange(of: isHere, initial: true) { _, isHere in
            guard isHere, !isReady, place.isStarted else { return }
            arrange()
            makeList()
        }
        // Over the list: nothing moves as they come and go.
        .overlay(alignment: .top) {
            FeedCapsule(projectID: branches.projectID, notPulled: notPulled.count, isReady: isReady, isBarHidden: $isBarHidden)
        }
        .overlay(alignment: .top) { ReadCheck(place: place, feedWidth: size.width) }
        // A local folder's files are yours: only the button moves them.
        .onChange(of: notPulled, initial: true) { old, new in
            // Not as they come in: only the first time, when both are the same, and for more.
            guard !new.isEmpty, old == new || !new.isSubset(of: old), history.clone?.isLocal == false else { return }
            let projectID = branches.projectID
            Task { if await AutoUpdate.download.isAllowed() { GitDownloads.shared.pull(projectID: projectID) } }
        }
        // Read again, with other files.
        .onChange(of: CloneChanges.shared.filters[branches.projectID]) { diffs = FeedDiffs() }
        // The pages skipped are needed now.
        .onChange(of: showsAll) { if issues?.hasGap == true { Task { await load(isPulled: true) } } }
    }

    private var moreButton: some View {
        let title: LocalizedStringKey = isFetchNext ? "Fetch Older Commits" : "Look Further Back"
        return Button(title, systemImage: "arrow.down.circle") {
            if isFetchNext { GitDownloads.shared.fetchOlder(projectID: branches.projectID) } else { loadMore() }
        }
        .frame(maxWidth: .infinity)
        .disabled(GitDownloads.shared.downloads[branches.projectID] != nil)
        .listRowSeparator(.hidden)
    }

    private var spinner: some View {
        ProgressView()
            .frame(maxWidth: .infinity)
            .listRowSeparator(.hidden)
    }

    // MARK: Loading

    /// All there is on the device: it shows at once.
    private var isHere: Bool {
        project != nil && !commits.isEmpty && (branches.clone == nil || branches.refs != nil)
    }

    /// The blue dot: scrolled past, it turns into a check.
    private func hasDot(_ item: Item) -> Bool {
        item.kind != nil && place.isNew(item.post) && !place.read.contains(item.post.key)
    }

    /// Not as it appears: the list makes it before it's on screen, and new posts would come in under it.
    private func reach(_ item: Item) {
        reached.shown.insert(item.id)
        reached.count = reachedCount
    }

    /// Reads the next posts' changes, and lists more before the end comes on screen.
    private func appeared(_ index: Int, in items: [Item]) {
        for item in items.dropFirst(index + 1).prefix(Self.lookahead) {
            guard case .commit(let commit)? = item.content, let project = hunksProject(commit), let key = hunksKey else { continue }
            Task { await diffs.of(commit.id).load(pages: 3, project: project, key: key, rows: hunkRows) }
        }
        // You may not be caught up. Once a minute at most, and only if Settings says so.
        if items.dropFirst(index).prefix(Self.lookahead).contains(where: { $0.id.hasPrefix("caughtUp:") }) {
            Task { await load(isPulled: false) }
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
        !commit.isBoundary && branches.clone != nil ? project : nil
    }

    /// `nil` until the feed's width is known.
    private var hunksKey: CodeLayoutKey? {
        var style = codeTextStyle
        style.size = style.previewSize
        return size.width > 0 ? CodeLayoutKey(width: size.width - 2 * Self.margin - 2 * RawTextStyle.insets.left, style: style,
                                              isDark: colorScheme == .dark) : nil
    }

    private var hunkRows: Int {
        let font = codeTextStyle.uiFont(size: codeTextStyle.previewSize)
        return max(6, Int(size.height * 0.6 / font.lineHeight.rounded(.up)))
    }

    /// On opening, on coming back to the app, near You're All Caught Up, and on a pull: that one asks
    /// whatever Settings says, and puts the posts in order again. What's here shows meanwhile. One
    /// at a time: a pull waits for the one going on.
    private func load(isPulled: Bool) async {
        let isAllowed = await isPulled ? true : AutoUpdate.refresh.isAllowed()
        let isAsked = isPulled || isAllowed && kept.isDue
        let last = loading
        guard isPulled || last == nil && (!isComplete || isAsked) else { return }
        let task = Task<Void, Never> {
            await last?.value
            await kept.readSaved()
            project = await ProjectStore.shared.project(id: branches.projectID)
            async let isListed = loadCommits(isPulled: isPulled, isAsked: isAsked)
            if isAsked, link != nil { await kept.refresh() }
            kept.hasLatestBranches = await isListed
            if isAsked { kept.askedAt = .now }
            let isUpToDate = kept.hasLatestBranches && isAllowed
            if isPulled || !isReady { arrange() }
            isComplete = true
            if isUpToDate, history.errorMessage == nil, issues?.errorMessage == nil {
                // Those not pulled aren't here yet: without them, they'd count as seen.
                place.save(allPosts + notPulled, end: listedEnd)
                kept.save(commits: branches.clone == nil ? history.commits : [], on: project?.ref,
                          readTo: place.savedDate ?? .now)
            }
            makeList()
            await tell(issues?.error ?? history.error)
            if isPulled, !showsAll, suggestions != nil { await loadSuggestions() }
        }
        loading = task
        await task.value
        if loading == task { loading = nil }
    }

    /// Not in the list: it would move.
    private func tell(_ error: (any Error)?) async {
        if let error { await GitDownloads.shared.refreshFailed(error, projectID: branches.projectID) }
    }

    /// The branches too. The new ones are pulled meanwhile.
    /// - Returns: whether they're the latest.
    private func loadCommits(isPulled: Bool, isAsked: Bool) async -> Bool {
        if isPulled { Task { await readFiles() } }
        // What's known shows until the remote answers.
        let first = isComplete ? nil : Task { await history.reload() }
        if branches.refs == nil { await branches.load() }
        await first?.value
        let isLocal = branches.clone?.isLocal == true
        var isListed = isLocal || kept.hasLatestBranches
        guard isAsked else { return isListed }
        // Only a pull asks a folder's remote. It may have no Git.
        if isPulled ? branches.clone.map({ CloneIndex.shared.isRepository($0) }) ?? true : !isLocal {
            do {
                try await branches.refresh()
                isListed = true
            } catch {
                isListed = false
                if isPulled { await tell(error) }
            }
        }
        await history.reload()
        return isListed
    }

    /// What isn't from Git: a Web project's file list, and a folder's files, edits included.
    private func readFiles() async {
        let projectID = branches.projectID
        guard let clone = branches.clone else {
            if (try? await ProjectStore.shared.tree(for: projectID, refresh: true)) != nil {
                CloneChanges.shared.didListFiles(projectID)
            }
            return
        }
        guard !CloneIndex.shared.isRepository(clone) else { return }
        do {
            try await CloneStore.shared.refreshLocal(projectID: projectID)
            CloneChanges.shared.didChange(projectID)
        } catch {
            await GitDownloads.shared.failed(String(localized: "Couldn’t Read the Folder"), error)
        }
    }

    /// In random order, by how likely each kind is, however many it has. Without a connection, or the
    /// feed's issues, there are only bookmarks that aren't issues.
    private func loadSuggestions() async {
        let chances = [4, 2, 7]  // open, forgotten, bookmarks
        var lists: [[Item]] = []
        let service = issues?.hasLoaded == true ? link?.issues : nil
        // All at once: the old posts wait for them.
        let loading = IssueSuggestion.allCases.map { suggestion in
            (suggestion, Task { (try? await service?.suggested(suggestion)) ?? [] })
        }
        // Not branches, whose names have no colon, and not all: each issue is a request.
        let projectID = branches.projectID
        let bookmarks = branches.bookmarked.filter { $0.contains(":") }.shuffled().prefix(10).map { id in
            Task { try? await PostItem.read(id, projectID: projectID) }
        }
        for (suggestion, task) in loading {
            lists.append(await task.value.map { issue in
                Item(id: "suggested:issue:\(issue.id)", date: issue.date, content: .issue(issue),
                     reason: reason(suggestion, for: issue))
            })
        }
        var bookmarked: [Item] = []
        for task in bookmarks {
            guard let post = await task.value else { continue }
            bookmarked.append(Item(id: "suggested:" + post.id, date: post.date(in: branches) ?? .distantPast,
                                   content: post, reason: Label("Bookmarked", systemImage: "bookmark")))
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
        makeList()
    }

    private func loadMore() {
        guard isReady, showsAll || suggestions != nil, hasMoreCommits || hasMoreIssues, !isLoadingMore else { return }
        isLoadingMore = true
        foundNothing = false
        let count = items.count
        Task {
            if isFetchNext {
                await fetchOlder()
                foundNothing = true  // until they're here
                isLoadingMore = false
                return
            }
            if isIssuesNext {
                if !showsAll { issues?.skip(to: place.page) }
                await issues?.more(fromStart: false)
                await tell(issues?.error)
            } else {
                await history.showMore()
                await tell(history.error)
            }
            makeList()
            // Not while it's still getting back to where you left off.
            foundNothing = items.count == count && !isFetchNext && (showsAll || end < place.explored)
            isLoadingMore = false
        }
    }

    /// By themselves only if Settings allows it.
    private func fetchOlder() async {
        let projectID = branches.projectID
        guard await AutoUpdate.download.isAllowed(), GitDownloads.shared.downloads[projectID] == nil,
              fetchedAt != history.commits.count else { return }
        fetchedAt = history.commits.count
        GitDownloads.shared.fetchOlder(projectID: projectID)
    }

    /// Scrolled past: a fast scroll skips some, so it's all those before the last too, once each. They
    /// stay seen when you scroll back.
    private func passed(_ items: ArraySlice<Item>) {
        let new = items.filter { $0.content != nil }.reversed().prefix { place.passed.insert("\(showsAll) \($0.post.key)").inserted }
        for item in new.reversed() { saw(item) }
    }

    private func saw(_ item: Item) {
        place.see(item.post)
        // Only with all of them here: the others would be skipped.
        guard isComplete, !showsAll, history.errorMessage == nil,
              issues.map({ $0.hasLoaded && $0.errorMessage == nil }) ?? true,
              item.kind != nil, place.isToExplore(item.post) else { return }
        // One that came in later is still under it.
        guard !items.dropFirst(reachedCount).contains(where: {
            $0.kind != nil && $0.date > item.date && place.isToExplore($0.post)
        }) else { return }
        var page: Int?
        if case .issue(let issue)? = item.content { page = issues?.pages[issue.id] }
        place.explore(item.post, page: page)
    }

    /// Lists what's after where you left off as new. Nothing more is loaded to get back there.
    private func arrange() {
        place.arrange(end: listedEnd)
        isReady = true
    }

    private var allPosts: [FeedPlace.Post] { known.map(\.post) }

    private var listedEnd: Date {
        [history.hasMoreHere ? history.commits.last?.date : nil, issues?.hasMore == true ? issues?.items.last?.date : nil]
            .compactMap { $0 }.max() ?? .distantPast
    }

    // MARK: Posts

    @ViewBuilder
    private func row(_ item: Item) -> some View {
        switch item.content {
        case .commit(let commit)?:
            post(item, .commit(commit), onTap: { diffRequests?.showCommit(commit) }) {
                PostHeader(title: Reference.linked(AttributedString(commit.summary), in: link), isNew: { hasDot(item) },
                           detail: "\(commit.author) · \(commit.shortID) ·", date: commit.date, symbolImage: "plusminus",
                           color: .accentColor, avatar: link?.avatar(ofEmail: commit.email))
            } content: {
                if let name = branch(of: commit) {
                    // The default one is what the others are compared with.
                    BranchLine(name: name, action: name == branches.defaultBranch ? nil : {
                        saw(item)
                        diffRequests?.showComparison(branches.comparison(for: name))
                    })
                }
                let details = commit.message.dropFirst(commit.summary.count)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !details.isEmpty {
                    CutText(text: Reference.linked(AttributedString(details), in: link),
                            lineLimit: expanded.contains(item.id) ? nil : 4,
                            background: Color(uiColor: .systemBackground)) { expanded.insert(item.id) }
                        .font(.subheadline)
                }
            } media: {
                if let project = hunksProject(commit), let key = hunksKey {
                    FeedHunks(commit: diffs.of(commit.id), project: project, key: key, rows: hunkRows) { hunk in
                        saw(item)
                        diffRequests?.showFile(hunk.path, line: hunk.line, of: commit)
                    }
                }
            }
        case .branch?:
            EmptyView()  // not listed
        case .issue(let issue)?:
            issuePost(item, issue)
        case nil:
            ContentUnavailableView {
                CaughtUpLabel(place: place)
            } description: {
                Text("You’ve seen all new posts.")
            }
                // The last new ones may not get to scroll off.
                .onScrollVisibilityChange(threshold: 0.95) { isShown in
                    let items = self.items
                    guard isShown, let end = items.firstIndex(where: { $0.id == item.id }) else { return }
                    passed(items[..<end])
                    place.isCelebrated = true
                }
        }
    }

    private func reason(_ suggestion: IssueSuggestion, for issue: Issue) -> Label<Text, Image> {
        switch suggestion {
        case .random:
            issue.isPullRequest ? Label("Open PR", systemImage: "arrow.triangle.pull")
                                : Label("Open Issue", systemImage: "smallcircle.filled.circle")
        case .forgotten: Label("Forgotten", systemImage: "moon.zzz")
        }
    }

    private func issuePost(_ item: Item, _ issue: Issue) -> some View {
        let updates = kept.updates(of: issue)
        // Just closed, its text rarely matters anymore.
        let isClosed = issue.state == .closed || issue.state == .merged
        let isLast = (updates.last?.content.date ?? issue.stateDate).timeIntervalSince(issue.stateDate) < 5  // not to the second
        let limit = isClosed && isLast ? 0 : Self.maxLines
        return post(item, .issue(issue), onTap: { onOpenIssue(issue, false) }) {
            IssueHeader(issue: issue, isNew: { hasDot(item) })
        } content: {
            IssueContent(issue: issue, branches: branches, lineLimit: expanded.contains(item.postID) ? nil : limit) {
                expanded.insert(item.postID)
            }
        } media: {}
    }

    private func post(_ item: Item, _ post: PostItem, onTap: @escaping () -> Void,
                      @ViewBuilder header: () -> some View, @ViewBuilder content: () -> some View,
                      @ViewBuilder media: () -> some View) -> some View {
        let issue: Issue? = if case .issue(let issue) = post { issue } else { nil }
        return VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 10) {
                header()
                    .modifier(PostMenu(post: post, link: link))
                content()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture {  // a button would take the links' taps
                saw(item)
                onTap()
            }
            .accessibilityAddTraits(.isButton)
            media()
            PostActions(id: item.postID, branches: branches, issue: issue) {
                saw(item)
                if let issue { onOpenIssue(issue, true) }
            }
            // A new one's labels aren't news.
            if let issue, case let updates = kept.updates(of: issue), !updates.isEmpty {
                let lastComment = updates.last { if case .comment = $0.content { true } else { false } }
                VStack(spacing: 2) {
                    ForEach(updates) { event in
                        let limit = event.id == lastComment?.id ? Self.maxLines : 3
                        EventRow(event: event, projectID: branches.projectID, isNew: event.id == updates.last?.id,
                                 lineLimit: expanded.contains(event.id) ? nil : limit,
                                 onExpand: { expanded.insert(event.id) }, onEdit: nil)
                    }
                }
            }
        }
    }
}

/// At the top, with the bar at the bottom, where the status shows: what Pull would bring, or what's unread.
private struct FeedCapsule: View {
    let projectID: String
    let notPulled: Int
    let isReady: Bool
    @Binding var isBarHidden: Bool

    var body: some View {
        let place = FeedPlace.of(projectID), unread = place.unreadCount
        let isShown = !isBarHidden && GitDownloads.shared.status(of: projectID) == nil
        let hasPull = isShown && notPulled > 0, hasUnread = isShown && !hasPull && isReady && unread > 0
        ZStack {
            if hasPull { pullButton.transition(.opacity) }
            if hasUnread {
                Text("\(Text.newDot) \(unread) Unread")
                    .modifier(BlurIn())
                    .id(unread)
                    .padding(.horizontal, 16)
                    .modifier(Floating())
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
        }
        .animation(.floating, value: [hasPull, hasUnread])
        .onChange(of: unread > 0, initial: true) { if $1 { place.isCelebrated = false } }
    }

    /// The new commits have posts from then on.
    private var pullButton: some View {
        Button { GitDownloads.shared.pull(projectID: projectID) } label: {
            let title = notPulled == 1 ? String(localized: "Pull 1 New Commit")
                : String(localized: "Pull \(notPulled) New Commits")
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
