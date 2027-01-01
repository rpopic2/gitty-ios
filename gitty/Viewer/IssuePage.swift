import SwiftUI

/// An issue or a pull request, with what happened to it: a page of the stack. Its links to others, and to
/// commits, open on top.
struct IssuePage: View {
    let model: IssueModel
    let branches: ProjectBranches
    let stackActions: StackActions?
    @Environment(\.openURL) private var openURL
    @Environment(\.codeTextStyle) private var codeTextStyle
    @Environment(DiffRequests.self) private var diffRequests: DiffRequests?
    @State private var isBarHidden = false
    /// To the end.
    @State private var jumps = 0
    @State private var asksToMerge = false
    @State private var asksToDelete = false

    var body: some View {
        BarPage(isHidden: $isBarHidden) {
            PostTable(rows: rows, isGoingToEnd: model.isGoingToEnd, jumps: jumps, isBarHidden: $isBarHidden,
                      onRefresh: { await model.refresh() })
                .ignoresSafeArea(edges: .vertical)  // the keyboard's too: the table makes room for it
        } bar: { isMenuOpen in
            StackCaption(symbolImage: model.symbolImage,
                         title: model.title, actions: stackActions, viewItems: viewItems, isMenuOpen: isMenuOpen) {
                if model.isChanging { ProgressView().controlSize(.small) }
            }
            .confirmationDialog("Merge #\(String(model.id)) into \(branch?.base ?? "")?", isPresented: $asksToMerge,
                                titleVisibility: .visible) {
                ForEach(MergeMethod.allCases, id: \.self) { method in
                    Button(Self.name(of: method)) { model.merge(by: method) }
                }
            }
            .confirmationDialog("Delete \(branch?.name ?? "")?", isPresented: $asksToDelete, titleVisibility: .visible) {
                Button("Delete Branch", role: .destructive) {
                    if let branch { model.deleteBranch(branch.name) }
                }
            } message: {
                if model.issue?.state == .closed {
                    Text("It wasn’t merged: its commits may be lost. It’s deleted on GitHub, for everyone.")
                } else {
                    Text("It’s deleted on GitHub, for everyone.")
                }
            }
        }
        .task {
            await Task { await model.loadOnce() }.value
        }
    }

    // MARK: Its rows

    private var rows: [PostTableRow] {
        guard let issue = model.issue, !model.isGoingToEnd else {
            return [row(.note, vertical: 12) {
                if let message = model.errorMessage {
                    Text(message).foregroundStyle(.red)
                } else {
                    ProgressView().frame(maxWidth: .infinity)
                }
            }]
        }
        let events = model.events
        let listed = events.items.filter { if case .other = $0.content { false } else { true } }
        var rows = [row(.post, vertical: 12) {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 10) {
                    IssueHeader(issue: issue, isNew: false)
                        .modifier(PostMenu(post: .issue(issue), link: model.link))
                    IssueContent(issue: issue, branches: branches)
                }
                PostActions(id: "issue:\(issue.id)", branches: branches, issue: issue, onComments: {
                    jumps += 1
                    Task { await model.loadToEnd() }
                })
            }
            .overlay(alignment: .bottom) { Divider().offset(y: 12) }
        }]
        rows += listed.map { event in
            row(.event(event.id), vertical: 2) {
                EventRow(event: event, isNew: !events.hasMore && event.id == listed.last?.id)
            }
        }
        if let message = events.errorMessage {
            rows.append(row(.note, vertical: 12) { Text(message).foregroundStyle(.red) })
        } else if events.hasMore {
            rows.append(row(.more(events.items.count), vertical: 12) {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .onAppear { Task { await events.more() } }
            })
        } else if listed.isEmpty {
            rows.append(row(.note, vertical: 12) { ContentUnavailableView("No Comments", systemImage: "bubble.right") })
        }
        if let service = model.writer {
            rows.append(row(.field, vertical: 12) {
                CommentField(issue: model.id, projectID: branches.projectID, service: service) { sent in
                    model.add(sent)
                    jumps += 1
                }
            })
        }
        return rows
    }

    private func row(_ id: PostTableRow.ID, vertical: CGFloat, @ViewBuilder content: () -> some View) -> PostTableRow {
        PostTableRow(id: id, content: AnyView(content()
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, vertical)
            .padding(.horizontal, FeedPage.margin)
            .modifier(PostTextSize())
            .environment(\.openURL, openURL)
            .environment(\.codeTextStyle, codeTextStyle)
            .environment(diffRequests)))
    }

    // MARK: Its branch

    private var branch: PullBranch? { PullBranches.of(branches.projectID).known[model.id] }

    /// Whether it can be merged, GitHub says.
    private var viewItems: [[FanItem]] {
        guard let issue = model.issue, let branch, model.writer != nil, !model.isChanging else { return [] }
        switch issue.state {
        case .open:
            return [[FanItem(id: "merge", title: String(localized: "Merge…"), symbolImage: "arrow.triangle.merge",
                             action: { asksToMerge = true })]]
        case .merged, .closed:
            guard !branch.isFork, branch.name != branches.defaultBranch, branches.isOnRemote(branch.name) else { return [] }
            return [[FanItem(id: "deleteBranch", title: String(localized: "Delete Branch…"), symbolImage: "trash",
                             isDestructive: true, action: { asksToDelete = true })]]
        case .draft: return []
        }
    }

    private static func name(of method: MergeMethod) -> LocalizedStringKey {
        switch method {
        case .merge: "Merge"
        case .squash: "Squash and Merge"
        case .rebase: "Rebase and Merge"
        }
    }
}

/// Kept with its page, so going back finds it as it was.
@MainActor @Observable
final class IssueModel: StackPageContent {
    let id: Int
    let source: AnyHashable
    let events: PagedList<IssueEvent>
    private(set) var issue: Issue?
    private(set) var link: RepoLink?
    private(set) var errorMessage: String?
    /// Being merged, or its branch deleted.
    private(set) var isChanging = false
    /// For its comments, not its text: shown once they're all in, or its end would keep moving.
    private(set) var isGoingToEnd: Bool
    @ObservationIgnored private var hasLoaded = false
    private let projectID: String

    /// - Parameters:
    ///   - issue: as the feed has it.
    ///   - latest: what last happened to it, shown until all of it is loaded.
    init(id: Int, issue: Issue? = nil, latest: [IssueEvent] = [], projectID: String, source: AnyHashable, startsAtEnd: Bool = false) {
        self.id = id
        self.issue = issue
        self.projectID = projectID
        self.source = source
        isGoingToEnd = startsAtEnd
        events = PagedList(saved: latest, pageSize: eventPageSize) { page in
            let link = await ProjectStore.shared.project(id: projectID)?.forgeLink
            guard let service = link.flatMap({ $0.forge.issues(of: $0) }) else { return [] }
            return try await service.events(of: id, page: page)
        }
    }

    var title: String { issue?.title ?? "#\(id)" }
    var symbolImage: String { issue?.symbolImage ?? "smallcircle.filled.circle" }

    func loadOnce() async {
        guard !hasLoaded else { return }
        hasLoaded = true
        link = await ProjectStore.shared.project(id: projectID)?.forgeLink
        let comments = Task {
            if !events.hasMore, !events.hasLoaded { await events.more(fromStart: true) }  // it has the feed's
            if isGoingToEnd { await loadRest() }
        }
        if issue == nil { await load() }
        if PullBranches.of(projectID).known[id] == nil { await loadBranch() }
        await comments.value
        isGoingToEnd = false
    }

    func loadToEnd() async {
        guard events.hasMore else { return }
        isGoingToEnd = true
        await loadRest()
        isGoingToEnd = false
    }

    private func loadRest() async {
        while events.hasMore {
            await events.more()
            try? await Task.sleep(for: .milliseconds(20))  // `more` returns at once while the list loads them
        }
    }

    private func loadBranch() async {
        if issue?.isPullRequest == true { await PullBranches.of(projectID).load(id) }
    }

    func refresh() async {
        await load()
        await loadBranch()
        await events.more(fromStart: true)
        updateFeed()
    }

    /// A comment just sent.
    func add(_ event: IssueEvent) {
        events.add(event)
        Task {
            await load()
            updateFeed()
        }
    }

    private func updateFeed() {
        guard let issue, errorMessage == nil else { return }
        FeedIssues.of(projectID).update(issue, events: events.hasMore ? [] : events.items)
    }

    /// `nil`: gitty can only read there.
    var writer: (any IssueWriter)? { link.flatMap { $0.forge.issues(of: $0) as? any IssueWriter } }

    func merge(by method: MergeMethod) {
        change(failure: String(localized: "Couldn’t Merge")) { [id] in try await $0.merge(id, by: method) }
    }

    func deleteBranch(_ name: String) {
        change(failure: String(localized: "Couldn’t Delete the Branch")) { try await $0.deleteBranch(name) }
    }

    private func change(failure: String, _ work: @escaping (any IssueWriter) async throws -> Void) {
        guard let writer, !isChanging else { return }
        isChanging = true
        Task {
            defer { isChanging = false }
            do {
                try await work(writer)
                await refresh()
                try? await ProjectBranches.of(projectID).refresh()  // GitHub may have deleted it too
            } catch {
                await GitDownloads.shared.failed(failure, error)
            }
        }
    }

    private func load() async {
        guard let service = link.flatMap({ $0.forge.issues(of: $0) }) else { return }
        do {
            issue = try await service.issue(id)
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
