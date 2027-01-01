import SwiftUI

/// An issue or a pull request, with what happened to it: a page of the stack. Its links to others, and to
/// commits, open on top.
struct IssuePage: View {
    let model: IssueModel
    let branches: ProjectBranches
    let stackActions: StackActions?
    @State private var isBarHidden = false
    @State private var isAtEnd = false
    @State private var hasScrolled = false
    @State private var isWriting = false
    @State private var asksToMerge = false
    @State private var asksToDelete = false

    var body: some View {
        ScrollViewReader { list in page(list) }
    }

    private func page(_ list: ScrollViewProxy) -> some View {
        BarPage(isHidden: $isBarHidden) {
            List {
                if let issue = model.issue {
                    VStack(alignment: .leading, spacing: 16) {
                        VStack(alignment: .leading, spacing: 10) {
                            IssueHeader(issue: issue, isNew: false)
                                .modifier(PostMenu(post: .issue(issue), link: model.link))
                            IssueContent(issue: issue, branches: branches)
                        }
                        PostActions(id: "issue:\(issue.id)", branches: branches, issue: issue,
                                    onComments: { jump(to: Self.end, in: list) })
                    }
                    .postRow()
                    EventRows(events: model.events)
                    VStack {
                        if model.writer != nil {
                            CommentRow(issue: model.id, projectID: branches.projectID) { isWriting = true }
                        }
                    }
                    .postRow()
                    .listRowSeparator(.hidden)
                    .opacity(isWriting ? 0 : 1)  // the field on the keyboard covers its place
                    .id(Self.comment)
                    // The bar's room. A row, as scrolling to one may not count the list's margins.
                    Color.clear
                        .frame(height: StackCaption<EmptyView>.height + 12)
                        .listRowInsets(EdgeInsets())
                        .listRowSeparator(.hidden)
                        .id(Self.end)
                } else if let message = model.errorMessage {
                    Text(message).foregroundStyle(.red)
                } else {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .listRowSeparator(.hidden)
                }
            }
            .modifier(PostTextSize())
            .listStyle(.plain)
            .scrollDismissesKeyboard(.interactively)
            .refreshable { await Task { await model.refresh() }.value }  // not cancelled as the list changes
            .onScrollPhaseChange { _, phase in if phase == .interacting { hasScrolled = true } }
            .opacity(isAtEnd || !model.startsAtEnd ? 1 : 0)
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
        .overlay {
            if isWriting, let service = model.writer {
                GeometryReader { place in
                    KeyboardDocked {
                        CommentField(issue: model.id, projectID: branches.projectID, service: service,
                                     onClose: { isWriting = false }) { sent in
                            isWriting = false
                            model.add(sent)
                            jump(to: Self.end, in: list)
                        }
                        .frame(width: place.size.width)  // or it's only as high as one line
                    }
                }
                .ignoresSafeArea(.keyboard)
            }
        }
        // As it starts to come up, the list has its room already. By itself a list doesn't move up with it.
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            if isWriting { jump(to: Self.comment, in: list) }
        }
        .task {
            let loading = Task { await model.loadOnce() }
            if model.startsAtEnd {
                await Task {
                    await startAtEnd(of: list)
                    await loading.value
                    await stayAtEnd(of: list)  // its branch's line moved it down
                }.value
            }
            await loading.value
        }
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

    // MARK: Scrolling

    private static let comment = "comment", end = "end"

    /// With what the feed knew, then with all of it, unless you've scrolled.
    private func startAtEnd(of list: ScrollViewProxy) async {
        await stayAtEnd(of: list)
        isAtEnd = true
        model.startsAtEnd = false
        if !model.events.hasMore, !model.events.hasLoaded { await model.events.more(fromStart: true) }  // the feed's
        await loadEvents()
        await stayAtEnd(of: list)
    }

    /// Twice: the first time, the heights of the rows above are only guessed.
    private func stayAtEnd(of list: ScrollViewProxy) async {
        for _ in 1...2 {
            try? await Task.sleep(for: .milliseconds(50))
            if !hasScrolled { list.scrollTo(Self.end, anchor: .bottom) }
        }
    }

    private func loadEvents() async {
        while model.events.hasMore {
            await model.events.more()
            try? await Task.sleep(for: .milliseconds(50))  // the list may be loading them already
        }
    }

    /// Where the latest comments are.
    private func jump(to row: String, in list: ScrollViewProxy) {
        Task {
            await loadEvents()
            try? await Task.sleep(for: .milliseconds(100))  // until they're in the list
            withAnimation { list.scrollTo(row, anchor: .bottom) }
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
    /// For its comments, not its text.
    @ObservationIgnored var startsAtEnd: Bool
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
        self.startsAtEnd = startsAtEnd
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
        if issue == nil { await load() }
        if PullBranches.of(projectID).known[id] == nil { await loadBranch() }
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
