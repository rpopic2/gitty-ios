import SwiftUI

/// EXPERIMENT: a project's first screen, under the Code level: what's unread in it as one feed, newest
/// first, of the checked-out branch's commits and the branches that changed. Tap a post for its diff,
/// swipe right to mark it read or unread, left to flag a branch. One just read stays until the page is
/// pulled down. Those read before come after, unless hidden, more as you scroll.
struct FeedPage: View {
    static let symbolName = "newspaper"

    let branches: ProjectBranches
    /// The checked-out branch's.
    @State private var history: HistoryModel
    @AppStorage("showsReadPosts") private var showsRead = true
    /// Posts listed so far.
    @State private var limit = FeedPage.step
    /// How many commits there were when older ones were last fetched by themselves: not again if none came.
    @State private var fetchedAt = 0
    private static let step = 10
    /// Commits read since the page was pulled down.
    @State private var justSeen: Set<String> = []
    @Environment(DiffRequests.self) private var diffRequests: DiffRequests?

    init(branches: ProjectBranches) {
        self.branches = branches
        _history = State(initialValue: HistoryModel(scope: .branch(projectID: branches.projectID), source: Self.symbolName))
    }

    private enum Subject {
        /// - Parameter isHere: not one that Pull would bring.
        case commit(GitCommit, isHere: Bool)
        case branch(String)
    }

    private struct Post: Identifiable {
        let id: String
        let date: Date
        let isUnread: Bool
        /// Unread or just read.
        let isOnTop: Bool
        let subject: Subject
    }

    private var posts: [Post] {
        let unseen = UnseenCommits.shared.ids(for: branches.projectID)
        let new = history.newCommits.map {
            Post(id: $0.id, date: $0.date, isUnread: true, isOnTop: true, subject: .commit($0, isHere: false))
        }
        let pulled = history.commits.map {
            Post(id: $0.id, date: $0.date, isUnread: unseen.contains($0.id),
                 isOnTop: unseen.contains($0.id) || justSeen.contains($0.id), subject: .commit($0, isHere: true))
        }
        let changed = branches.names.map {
            Post(id: "branch:" + $0, date: branches.dates[$0] ?? .distantPast, isUnread: branches.unread.contains($0),
                 isOnTop: branches.isFresh($0), subject: .branch($0))
        }
        return (new + pulled + changed).sorted { $0.date > $1.date }
    }

    private enum Item: Identifiable {
        case post(Post)
        case caughtUp

        var id: String {
            switch self {
            case .post(let post): post.id
            case .caughtUp: "caughtUp"
            }
        }
    }

    /// Those on top, You're All Caught Up, then the read ones. These end at the oldest commit listed: with
    /// more to come, older branches would have commits put in over them.
    private var items: [Item] {
        let posts = self.posts
        let end = history.hasMoreHere || history.canFetchOlder ? history.commits.last?.date : nil
        let read = posts.filter { !$0.isOnTop && $0.date >= end ?? .distantPast }
        var items = posts.filter(\.isOnTop).map(Item.post)
        items.append(.caughtUp)
        if showsRead, history.hasLoaded { items += read.map(Item.post) }
        return items
    }

    var body: some View {
        let items = self.items
        List {
            ForEach(items.prefix(limit)) { item in
                switch item {
                case .post(let post): row(post)
                case .caughtUp: caughtUp.listRowSeparator(.hidden)
                }
            }
            moreRow(isListed: items.count <= limit)
                .listRowSeparator(.hidden)
        }
        .listStyle(.plain)
        .contentMargins(.bottom, StackCaption<EmptyView>.height + 24, for: .scrollContent)
        .refreshable { await Task { await refresh() }.value }  // not cancelled as the list changes
        .modifier(HistoryEvents(model: history))
    }

    @ViewBuilder
    private var caughtUp: some View {
        if let message = history.errorMessage {
            Text(message).foregroundStyle(.red)
        } else if history.hasLoaded {
            ContentUnavailableView {
                Label("You’re All Caught Up", systemImage: "checkmark.circle")
            } description: {
                Text("Pull down to look for new commits and branches.")
            } actions: {
                Button(showsRead ? "Hide Read Posts" : "Show Read Posts") { showsRead.toggle() }
                    .buttonStyle(.bordered)
            }
        } else {
            ProgressView().frame(maxWidth: .infinity)
        }
    }

    /// Lists more as it comes on screen. Older commits that aren't in the clone are fetched by themselves
    /// only if Settings doesn't ask before downloading.
    /// - Parameter isListed: every item known is.
    @ViewBuilder
    private func moreRow(isListed: Bool) -> some View {
        if !isListed || showsRead && history.hasMoreHere {
            ProgressView()
                .frame(maxWidth: .infinity)
                .onAppear {
                    if isListed { Task { await history.showMore() } } else { limit += Self.step }
                }
                // A new one each time, made only once it's scrolled to: the same one went on loading.
                .id(limit + history.commits.count)
        } else if showsRead, history.canFetchOlder {
            if GitDownloads.shared.active.contains(branches.projectID) {
                DownloadProgressRow(projectID: branches.projectID)
            } else {
                Button("Fetch Older", systemImage: "arrow.down.circle") { history.fetchOlder() }
                    .frame(maxWidth: .infinity)
                    .onAppear {
                        guard !DownloadPrompt.asks, fetchedAt != history.commits.count else { return }
                        fetchedAt = history.commits.count
                        history.fetchOlder()
                    }
            }
        }
    }

    private func refresh() async {
        await history.refresh()
        branches.forgetJustRead()
        justSeen = []
    }

    private func row(_ post: Post) -> some View {
        Button { open(post) } label: {
            VStack(alignment: .leading, spacing: 10) {
                switch post.subject {
                case .commit(let commit, let isHere):
                    header(commit.author, detail: commit.shortID, symbolImage: "plusminus", post: post) {
                        if !isHere {
                            Image(systemName: "icloud.and.arrow.down")
                                .foregroundStyle(.secondary)
                                .accessibilityLabel("Not downloaded")
                        }
                    }
                    Text(verbatim: commit.summary)
                        .font(.headline)
                    let details = commit.message.dropFirst(commit.summary.count)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if !details.isEmpty {
                        Text(verbatim: details)
                            .font(.subheadline)
                            .lineLimit(6)
                    }
                case .branch(let name):
                    header(String(localized: "Branch"), detail: nil, symbolImage: "arrow.triangle.branch", post: post) {
                        if branches.flagged.contains(name) {
                            Image(systemName: "flag.fill")
                                .foregroundStyle(.orange)
                                .accessibilityLabel("Flagged")
                        }
                        if branches.merged.contains(name) {
                            Image(systemName: "arrow.triangle.merge")
                                .foregroundStyle(.purple)
                                .accessibilityLabel("Merged")
                        }
                    }
                    Text(verbatim: name)
                        .font(.headline.monospaced())
                }
            }
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .foregroundStyle(.primary)
        .swipeActions(edge: .leading) {
            // One not here is unread until it's pulled.
            if case .commit(_, isHere: false) = post.subject {} else {
                Button(post.isUnread ? "Read" : "Unread", systemImage: post.isUnread ? "envelope.open" : "envelope.badge") {
                    toggleRead(post)
                }
                .tint(.blue)
            }
        }
        .swipeActions(edge: .trailing) {
            if case .branch(let name) = post.subject {
                let isFlagged = branches.flagged.contains(name)
                Button(isFlagged ? "Unflag" : "Flag", systemImage: isFlagged ? "flag.slash" : "flag") {
                    branches.toggleFlag(name)
                }
                .tint(.orange)
            }
        }
    }

    private func toggleRead(_ post: Post) {
        switch post.subject {
        case .commit(let commit, _):
            if post.isUnread {
                justSeen.insert(commit.id)
                UnseenCommits.shared.markSeen(commit.id, in: branches.projectID)
            } else {
                UnseenCommits.shared.add([commit.id], for: branches.projectID)
            }
        case .branch(let name):
            if post.isUnread { branches.markRead([name]) } else { branches.markUnread(name) }
        }
    }

    /// Who or what it's from, and when, as over a photo.
    private func header<Icons: View>(_ name: String, detail: String?, symbolImage: String, post: Post,
                                     @ViewBuilder icons: () -> Icons) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbolImage)
                .foregroundStyle(.tint)
                .frame(width: 36, height: 36)
                .background(.quaternary, in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: name)
                    .font(.subheadline.weight(.semibold))
                HStack(spacing: 4) {
                    if post.date != .distantPast { Text(post.date, format: .relative(presentation: .named)) }
                    if let detail { Text(verbatim: "· " + detail).monospaced() }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            .lineLimit(1)
            Spacer(minLength: 8)
            icons()
                .font(.footnote)
            if post.isUnread { NewDot() }
        }
    }

    /// `CodeScreen.showDiff` marks it read, and offers what has to be downloaded.
    private func open(_ post: Post) {
        switch post.subject {
        case .commit(let commit, isHere: true):
            if post.isUnread { justSeen.insert(commit.id) }
            diffRequests?.showCommit(commit)
        case .commit(let commit, isHere: false):
            if DownloadPrompt.asks { history.toPull = commit } else { history.pull(opening: commit, in: diffRequests) }
        case .branch(let name):
            diffRequests?.showComparison(branches.comparison(for: name))
        }
    }
}
