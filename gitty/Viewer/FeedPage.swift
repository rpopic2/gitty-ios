import SwiftUI

/// EXPERIMENT: a project's first screen, under the Code level: its commits (the checked-out branch's),
/// branches, issues and pull requests as one feed, the latest first, more as you scroll. Tap a commit or a
/// branch for its diff, an issue for all of it.
struct FeedPage: View {
    static let symbolName = "newspaper"
    private static let step = 10

    let branches: ProjectBranches
    /// The checked-out branch's.
    @State private var history: HistoryModel
    /// `nil` for a local folder.
    @State private var link: RepoLink?
    /// `nil` if the forge has none.
    @State private var issues: PagedList<Issue>?
    @State private var openIssue: Issue?
    /// Items listed so far.
    @State private var limit = FeedPage.step
    /// How many commits there were when older ones were last fetched by themselves: not again if none came.
    @State private var fetchedAt = 0
    @State private var height: CGFloat = 0
    @ScaledMetric(relativeTo: .subheadline) private var lineHeight: CGFloat = 20
    @Environment(DiffRequests.self) private var diffRequests: DiffRequests?

    init(branches: ProjectBranches) {
        self.branches = branches
        _history = State(initialValue: HistoryModel(scope: .branch(projectID: branches.projectID), source: Self.symbolName))
    }

    private enum Subject {
        /// - Parameter isHere: not one that Pull would bring.
        case commit(GitCommit, isHere: Bool)
        case branch(String)
        case issue(Issue)
        /// Where the downloaded commits end.
        case olderCommits
    }

    private struct Item: Identifiable {
        /// What it's flagged by: a branch's name (`ProjectBranches.flagged`), or with a colon, which no
        /// branch's has.
        let id: String
        let date: Date
        let subject: Subject
    }

    private var hasMoreIssues: Bool { issues.map { $0.hasMore && !$0.items.isEmpty } ?? false }

    /// Down to where every list with more to come has got: past it, more would be put in over what's read.
    private var items: [Item] {
        var items = history.newCommits.map {
            Item(id: "commit:" + $0.id, date: $0.date, subject: .commit($0, isHere: false))
        }
        items += history.commits.map { Item(id: "commit:" + $0.id, date: $0.date, subject: .commit($0, isHere: true)) }
        items += branches.names.map { Item(id: $0, date: branches.dates[$0] ?? .distantPast, subject: .branch($0)) }
        items += (issues?.items ?? []).map { Item(id: "issue:\($0.id)", date: $0.date, subject: .issue($0)) }
        if history.canFetchOlder, !history.hasMoreHere, let last = history.commits.last {
            items.append(Item(id: "older:", date: last.date.addingTimeInterval(-1), subject: .olderCommits))
        }
        let end = max(commitsEnd, issuesEnd)
        return items.filter { $0.date >= end }.sorted { $0.date > $1.date }
    }

    private var commitsEnd: Date { history.hasMoreHere ? history.commits.last?.date ?? .distantPast : .distantPast }
    private var issuesEnd: Date { hasMoreIssues ? issues?.items.last?.date ?? .distantPast : .distantPast }

    var body: some View {
        let items = self.items
        List {
            ForEach([history.errorMessage, issues?.errorMessage].compactMap { $0 }, id: \.self) {
                Text($0).foregroundStyle(.red)
            }
            ForEach(items.prefix(limit)) { row($0) }
            if !history.hasLoaded || items.count > limit || history.hasMoreHere || hasMoreIssues {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .onAppear { loadMore(isListed: items.count <= limit) }
                    // A new one each time, made only once it's scrolled to: the same one went on loading.
                    .id(limit + history.commits.count + (issues?.items.count ?? 0))
                    .listRowSeparator(.hidden)
            }
        }
        .listStyle(.plain)
        .contentMargins(.bottom, StackCaption<EmptyView>.height + 24, for: .scrollContent)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        .refreshable { await Task { await refresh() }.value }  // not cancelled as the list changes
        .modifier(HistoryEvents(model: history))
        .task { await Task { await loadIssues() }.value }
        .sheet(item: $openIssue) { issue in
            IssueView(issue: issue, actions: actions(id: "issue:\(issue.id)", url: issue.url, issue: issue))
        }
    }

    // MARK: Loading

    private func loadIssues() async {
        guard issues == nil, let link = await ProjectStore.shared.project(id: branches.projectID)?.link else { return }
        self.link = link
        guard let service = link.forge.issues(of: link) else { return }
        let list = PagedList { try await service.issues(page: $0) }
        issues = list
        await list.more()
    }

    /// - Parameter isListed: every item known is.
    private func loadMore(isListed: Bool) {
        guard isListed else { return limit += Self.step }
        guard history.hasLoaded else { return }
        Task {
            if hasMoreIssues, issuesEnd >= commitsEnd { await issues?.more() } else { await history.showMore() }
        }
    }

    private func refresh() async {
        await history.refresh()
        await issues?.more(fromStart: true)
    }

    // MARK: Posts

    /// What fits on the screen with the header, the title, the buttons and the bar.
    private var lineLimit: Int { max(4, Int((height - 240) / lineHeight)) }

    @ViewBuilder
    private func row(_ item: Item) -> some View {
        switch item.subject {
        case .commit(let commit, let isHere):
            post(item, url: link?.webURL(ofCommit: commit.id)) {
                PostHeader(name: commit.author, detail: commit.shortID, date: commit.date, symbolImage: "plusminus") {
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
                        .lineLimit(lineLimit)
                }
            } onTap: {
                if isHere {
                    diffRequests?.showCommit(commit)
                } else if DownloadPrompt.asks {
                    history.toPull = commit
                } else {
                    history.pull(opening: commit, in: diffRequests)
                }
            }
        case .branch(let name):
            post(item, url: link?.webURL(ofBranch: name)) {
                PostHeader(name: String(localized: "Branch"),
                           detail: branches.merged.contains(name) ? String(localized: "Merged") : String(localized: "Updated"),
                           date: branches.dates[name], symbolImage: "arrow.triangle.branch") {}
                Text(verbatim: name)
                    .font(.headline.monospaced())
            } onTap: {
                diffRequests?.showComparison(branches.comparison(for: name))
            }
        case .issue(let issue):
            post(item, url: issue.url, issue: issue) {
                IssueContent(issue: issue, lineLimit: lineLimit)
            } onTap: {
                openIssue = issue
            }
        case .olderCommits:
            olderRow
        }
    }

    private func post<Content: View>(_ item: Item, url: URL?, issue: Issue? = nil, @ViewBuilder content: () -> Content,
                                     onTap: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Button(action: onTap) {
                VStack(alignment: .leading, spacing: 10, content: content)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            actions(id: item.id, url: url, issue: issue)
        }
        .padding(.vertical, 8)
    }

    private func actions(id: String, url: URL?, issue: Issue? = nil) -> PostActions {
        PostActions(id: id, branches: branches, link: link, url: url, issue: issue)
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
                    guard !DownloadPrompt.asks, fetchedAt != history.commits.count else { return }
                    fetchedAt = history.commits.count
                    history.fetchOlder()
                }
        }
    }
}
