import SwiftUI

/// EXPERIMENT: what's unread in the project as one feed, newest first: the checked-out branch's commits and
/// the branches that changed. Tap a post for its diff, swipe right to mark it read or unread, left to flag a branch. One just read stays
/// until the page is pulled down. Those read before come after, if you want them, more as you scroll.
struct FeedPage: View {
    static let symbolName = "newspaper"

    let branches: ProjectBranches
    /// The checked-out branch's.
    let history: HistoryModel
    let stackDepth: Int
    let stackActions: StackActions?
    @State private var isMenuOpen = false
    @AppStorage("showsReadPosts") private var showsRead = false
    /// Read posts listed so far.
    @State private var readLimit = FeedPage.step
    /// How many commits there were when older ones were last fetched by themselves: not again if none came.
    @State private var fetchedAt = 0
    private static let step = 20
    /// Commits read since the page was pulled down.
    @State private var justSeen: Set<String> = []
    @Environment(DiffRequests.self) private var diffRequests: DiffRequests?

    private enum Subject {
        /// - Parameter isHere: not one that Pull would bring.
        case commit(GitCommit, isHere: Bool)
        case branch(String)
    }

    private struct Post: Identifiable {
        let id: String
        let date: Date
        let isUnread: Bool
        /// Unread, just read or flagged.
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
        let topBranches = Set(branches.diffs(unreadOnly: true))
        let changed = branches.names.map {
            Post(id: "branch:" + $0, date: branches.dates[$0] ?? .distantPast, isUnread: branches.unread.contains($0),
                 isOnTop: topBranches.contains($0), subject: .branch($0))
        }
        return (new + pulled + changed).sorted { $0.date > $1.date }
    }

    /// Down to the oldest commit listed: with more to come, older branches would have commits put in
    /// over them.
    private func read(in posts: [Post]) -> [Post] {
        let end = history.hasMoreHere || history.canFetchOlder ? history.commits.last?.date : nil
        return posts.filter { !$0.isOnTop && $0.date >= end ?? .distantPast }
    }

    var body: some View {
        let posts = self.posts
        ZStack(alignment: .bottom) {
            List {
                ForEach(posts.filter(\.isOnTop)) { row($0) }
                Group {
                    if let message = history.errorMessage {
                        Text(message).foregroundStyle(.red)
                    } else if history.hasLoaded {
                        ContentUnavailableView {
                            Label("You’re All Caught Up", systemImage: "checkmark.circle")
                        } description: {
                            Text("Pull down to look for new commits and branches.")
                        } actions: {
                            Button(showsRead ? "Hide Read Posts" : "Show Read Posts") {
                                showsRead.toggle()
                                readLimit = Self.step
                            }
                            .buttonStyle(.bordered)
                        }
                    } else {
                        ProgressView().frame(maxWidth: .infinity)
                    }
                }
                .listRowSeparator(.hidden)
                if showsRead, history.hasLoaded {
                    let older = self.read(in: posts)
                    ForEach(older.prefix(readLimit)) { row($0) }
                    moreRow(isListed: older.count <= readLimit)
                        .listRowSeparator(.hidden)
                }
            }
            .listStyle(.plain)
            .contentMargins(.bottom, StackCaption<EmptyView>.height + 24, for: .scrollContent)
            .refreshable { await Task { await refresh() }.value }  // not cancelled as the list changes
            if isMenuOpen {
                Rectangle()
                    .fill(.ultraThinMaterial)
                    .ignoresSafeArea()
                    .onTapGesture { isMenuOpen = false }
                    .transition(.opacity)
            }
            StackCaption(depth: stackDepth, showsDepth: true, symbolImage: Self.symbolName,
                         title: String(localized: "Feed"), actions: stackActions, isMenuOpen: $isMenuOpen) {}
                .padding(.horizontal, 24)
                .padding(.bottom, 8)
        }
        .animation(.smooth(duration: 0.25), value: isMenuOpen)
        .toolbar(.hidden, for: .navigationBar)
        .modifier(HistoryEvents(model: history))
    }

    /// Lists more as it comes on screen. Older commits that aren't in the clone are fetched by themselves
    /// only if Settings doesn't ask before downloading.
    /// - Parameter isListed: every post known is.
    @ViewBuilder
    private func moreRow(isListed: Bool) -> some View {
        if !isListed || history.hasMoreHere {
            ProgressView()
                .frame(maxWidth: .infinity)
                .task(id: [readLimit, history.commits.count]) {
                    if isListed {
                        await Task { await history.showMore() }.value  // not cancelled as it's scrolled away
                    } else {
                        readLimit += Self.step
                    }
                }
        } else if history.canFetchOlder {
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
                    header(commit.author, detail: commit.shortID, symbolImage: "person.fill", post: post) {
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
