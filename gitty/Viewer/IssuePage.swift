import SwiftUI

/// An issue or a pull request, with what happened to it: a page of the stack. Its links to others, and to
/// commits, open on top.
struct IssuePage: View {
    let model: IssueModel
    let branches: ProjectBranches
    let stackActions: StackActions
    @Environment(\.openURL) private var openURL
    @Environment(\.codeTextStyle) private var codeTextStyle
    @Environment(DiffRequests.self) private var diffRequests: DiffRequests?
    @State private var isBarHidden = false
    @State private var isMenuOpen = false
    /// To the end.
    @State private var jumps = 0
    @State private var fieldHeight: CGFloat = 0
    @State private var asksToMerge = false
    @State private var asksToClose = false
    @State private var toDelete: BranchDeletion?

    var body: some View {
        BarPage(isHidden: $isBarHidden) {
            ZStack {
                PostTable(rows: rows, isGoingToEnd: model.isGoingToEnd, jumps: jumps, isBarHidden: $isBarHidden,
                          fieldHeight: fieldHeight, edited: model.editing.map { .event($0.event) },
                          onRefresh: { await model.refresh() })
                    .ignoresSafeArea(edges: .bottom)  // the keyboard's too: the table makes room for it
                if let service = model.writer {
                    DockedField(model: model, service: service, isMenuOpen: isMenuOpen, isBarHidden: $isBarHidden,
                                height: $fieldHeight) { jumps += 1 }
                }
            }
        } bar: { isMenuOpen in
            StackCaption(symbolImage: model.symbolImage,
                         title: model.title, actions: stackActions, viewItems: viewItems, isMenuOpen: isMenuOpen) {}
            .onChange(of: isMenuOpen.wrappedValue) { _, isOpen in self.isMenuOpen = isOpen }
            .confirmationDialog("Merge #\(String(model.id)) into \(branch?.base ?? "")?", isPresented: $asksToMerge,
                                titleVisibility: .visible) {
                ForEach(MergeMethod.allCases, id: \.self) { method in
                    Button(Self.name(of: method)) { model.merge(by: method, onMerged: deleteBranch) }
                }
            } message: {
                if let name = branchToDelete {
                    Text("Then “\(name)” is deleted on GitHub, for everyone.")
                }
            }
            .confirmationDialog("Close #\(String(model.id)) without merging?", isPresented: $asksToClose,
                                titleVisibility: .visible) {
                Button(branchToDelete == nil ? "Close" : "Close and Delete Branch", role: .destructive) {
                    model.close(onClosed: deleteBranch)
                }
            } message: {
                if let name = branchToDelete {
                    Text("Deleting “\(name)” removes it on GitHub, for everyone. It isn’t merged: its commits may be lost.")
                }
            }
            .modifier(DeleteBranchDialog(deletion: $toDelete, branches: branches))
        }
        .task {
            await Task { await model.loadOnce() }.value
        }
    }

    // MARK: Its rows

    private var rows: [PostTableRow] {
        guard let issue = model.issue, !model.isGoingToEnd else {
            return [row(.note, showing: [model.errorMessage], vertical: 12) {
                if let message = model.errorMessage {
                    Text(message).foregroundStyle(.red)
                } else {
                    ProgressView().frame(maxWidth: .infinity)
                }
            }]
        }
        let events = model.events
        let listed = events.items.filter { if case .other = $0.content { false } else { true } }
        var rows = [row(.post, showing: [issue], vertical: 12) {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 10) {
                    IssueHeader(issue: issue, isNew: { false })
                        .modifier(PostMenu(post: .issue(issue), link: model.link))
                    IssueContent(issue: issue, branches: branches, lineLimit: nil, onExpand: nil)
                }
                PostActions(id: "issue:\(issue.id)", branches: branches, issue: issue, onComments: goToEnd)
            }
            .overlay(alignment: .bottom) { Divider().offset(y: 12) }
        }]
        rows += listed.map { event in
            let isNew = !events.hasMore && event.id == listed.last?.id
            let edited = model.editableComment(event)
            let onEdit: (() -> Void)? = edited.map { number in
                { model.edit(number, event: event.id) }
            }
            return row(.event(event.id), showing: [event, isNew, edited], vertical: 2) {
                EventRow(event: event, projectID: branches.projectID, isNew: isNew, lineLimit: nil, onExpand: nil, onEdit: onEdit)
            }
        }
        if let message = events.errorMessage {
            rows.append(row(.note, showing: [message], vertical: 12) { Text(message).foregroundStyle(.red) })
        } else if events.hasMore {
            rows.append(row(.more(events.items.count), showing: [], vertical: 12) {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .onAppear { Task { await events.more(fromStart: false) } }
            })
        } else if listed.isEmpty {
            rows.append(row(.note, showing: ["empty"], vertical: 12) { ContentUnavailableView("No Comments", systemImage: "bubble.right") })
        }
        return rows
    }

    private func goToEnd() {
        jumps += 1
        Task { await model.loadToEnd() }
    }

    /// - Parameter value: all that `content` shows, but for what its views watch by themselves.
    private func row(_ id: PostTableRow.ID, showing value: [AnyHashable], vertical: CGFloat,
                     @ViewBuilder content: () -> some View) -> PostTableRow {
        PostTableRow(id: id, value: value + [codeTextStyle], content: AnyView(content()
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

    private var deletableBranch: String? {
        guard let branch, !branch.isFork, let name = branches.listed(branch.name), branches.canDelete(name) else { return nil }
        return name
    }

    /// With the pull request, if that's ticked.
    private var branchToDelete: String? { branches.deletesWithPull ? deletableBranch : nil }

    private func deleteBranch() {
        if let name = branchToDelete { branches.delete(name) }
    }

    /// Whether it can be merged or closed, GitHub says.
    private var viewItems: [[FanItem]] {
        guard let issue = model.issue, branch != nil, model.writer != nil,
              !GitDownloads.shared.isChanging(branches.projectID) else { return [] }
        let close = FanItem(id: "close", title: String(localized: "Close…"), symbolImage: "xmark.circle",
                            isDestructive: true, action: { asksToClose = true })
        switch issue.state {
        case .open, .draft:
            let merge = FanItem(id: "merge", title: String(localized: "Merge…"), symbolImage: "arrow.triangle.merge",
                                action: { asksToMerge = true })
            let actions = issue.state == .draft ? [close] : [merge, close]
            guard deletableBranch != nil else { return [actions] }
            return [actions, [FanItem(id: "deletes", title: String(localized: "Delete Branch Afterwards"), symbolImage: "trash",
                                      isTicked: branches.deletesWithPull, action: { branches.deletesWithPull.toggle() })]]
        case .merged, .closed:
            guard let name = deletableBranch else { return [] }
            return [[FanItem(id: "deleteBranch", title: String(localized: "Delete Branch…"), symbolImage: "trash",
                             isDestructive: true, action: { Task { toDelete = await branches.deletion(of: name) } })]]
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
    let events: PagedList<IssueEvent>
    private(set) var issue: Issue?
    let link: RepoLink?
    private(set) var errorMessage: String?
    /// For its comments, not its text: shown once they're all in, or its end would keep moving.
    private(set) var isGoingToEnd: Bool
    /// A new comment's text, kept until it's sent.
    var draft = "" {
        didSet { UserDefaults.standard.set(draft, forKey: draftKey) }
    }
    /// The comment being changed, in the field.
    var editing: (number: Int, event: IssueEvent.ID, text: String)?
    /// The field is being used.
    var isWriting = false
    /// Yours.
    private var login: String?
    @ObservationIgnored private var hasLoaded = false
    private let projectID: String

    /// - Parameters:
    ///   - issue: as the feed has it.
    ///   - startsAtEnd: what last happened to it, as the feed has it, shows until all of it is loaded.
    init(id: Int, issue: Issue?, projectID: String, startsAtEnd: Bool) {
        self.id = id
        self.issue = issue
        self.projectID = projectID
        isGoingToEnd = startsAtEnd
        let link = RepoLink.ofProject(projectID)
        self.link = link
        let latest = startsAtEnd ? FeedIssues.of(projectID).changes[id]?.events ?? [] : []
        events = PagedList(saved: latest, pageSize: eventPageSize) { page in
            try await link?.issues.events(of: id, page: page) ?? []
        }
        draft = UserDefaults.standard.string(forKey: draftKey) ?? ""
    }

    /// At the end of what's in the field. As after sharing it, the review is then done.
    var insertReview: UIAction? {
        let review = ReviewDraft.of(projectID)
        guard review.review.hasDraft else { return nil }
        return UIAction(title: String(localized: "Insert Review"), image: UIImage(systemName: "text.bubble")) { [weak self] _ in
            guard let self else { return }
            if let editing {
                self.editing?.text = ReviewText.appending(review.text, to: editing.text)
            } else {
                draft = ReviewText.appending(review.text, to: draft)
            }
            review.didShare()
        }
    }

    private var draftKey: String { "commentDraft:\(id):" + projectID }

    var title: String { issue?.title ?? "#\(id)" }
    var symbolImage: String { issue?.symbolImage ?? "smallcircle.filled.circle" }

    func loadOnce() async {
        guard !hasLoaded else { return }
        hasLoaded = true
        login = await writer?.login()
        let comments = Task {
            if !events.hasMore, !events.hasLoaded { await events.more(fromStart: true) }  // it has the feed's
            if isGoingToEnd { await loadRest() }
        }
        if issue == nil || FeedIssues.of(projectID).isDue { await load() }
        if PullBranches.of(projectID).known[id] == nil { await loadBranch() }
        await comments.value
        isGoingToEnd = false
        updateFeed()
    }

    func loadToEnd() async {
        guard events.hasMore else { return }
        isGoingToEnd = true
        await loadRest()
        isGoingToEnd = false
    }

    private func loadRest() async {
        while events.hasMore { await events.more(fromStart: false) }
    }

    private func loadBranch() async {
        if issue?.isPullRequest == true { await PullBranches.of(projectID).load(id) }
    }

    func refresh() async {
        login = await writer?.login()
        await load()
        await loadBranch()
        await events.more(fromStart: true)
        updateFeed()
    }

    /// Its number: yours, one at a time.
    func editableComment(_ event: IssueEvent) -> Int? {
        guard editing == nil, let login, case .comment(let comment) = event.content, comment.author == login else { return nil }
        return comment.number
    }

    /// Its text shown has no Markdown anymore, and may have been changed elsewhere.
    func edit(_ number: Int, event: IssueEvent.ID) {
        guard let writer else { return }
        Task {
            do {
                let text = try await writer.text(ofComment: number)
                if editing == nil { editing = (number, event, text) }  // or it was tapped twice
            } catch {
                await GitDownloads.shared.failed(String(localized: "Couldn’t Edit the Comment"), error)
            }
        }
    }

    /// A comment just sent.
    func add(_ event: IssueEvent) {
        events.add(event)
        loadAgain()
    }

    /// A comment just changed.
    func replace(_ event: IssueEvent) {
        events.replace(event)
        loadAgain()
    }

    private func loadAgain() {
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
    var writer: (any IssueWriter)? { link?.issues as? any IssueWriter }

    /// - Parameter onMerged: only once it worked, and the branches are listed again.
    func merge(by method: MergeMethod, onMerged: @escaping () -> Void) {
        change(title: String(localized: "Merging #\(String(id))…"), failure: String(localized: "Couldn’t Merge")) { [id] writer in
            try await writer.merge(id, by: method)
        } then: { [projectID] in
            try? await ProjectBranches.of(projectID).refresh()  // GitHub may have deleted it too
            onMerged()
        }
    }

    /// - Parameter onClosed: only once it worked.
    func close(onClosed: @escaping () -> Void) {
        change(title: String(localized: "Closing #\(String(id))…"), failure: String(localized: "Couldn’t Close")) { [id] writer in
            try await writer.close(id)
        } then: {
            onClosed()
        }
    }

    /// - Parameter title: the top capsule's, also once the page is left.
    private func change(title: String, failure: String, _ work: @escaping (any IssueWriter) async throws -> Void,
                        then: @escaping () async -> Void) {
        guard let writer, !GitDownloads.shared.isChanging(projectID) else { return }
        Task {
            await GitDownloads.shared.changing(title, projectID: projectID) {
                do {
                    try await work(writer)
                    await refresh()
                    await then()
                } catch {
                    await GitDownloads.shared.failed(failure, error)
                }
            }
        }
    }

    private func load() async {
        guard let service = link?.issues else { return }
        do {
            issue = try await service.issue(id)
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

/// Above the capsules, or on top of the keyboard. It hides with them, but not while it's used, and as their
/// menu is out: the blur would be solid there. Its own view, as `SlidesAway`.
private struct DockedField: View {
    let model: IssueModel
    let service: any IssueWriter
    let isMenuOpen: Bool
    @Binding var isBarHidden: Bool
    @Binding var height: CGFloat
    let onSent: () -> Void
    @Environment(\.codeTextStyle) private var codeTextStyle

    var body: some View {
        let isHidden = isMenuOpen || isBarHidden && !model.isWriting
        GeometryReader { page in
            KeyboardDocked(lift: StackCaption<EmptyView>.height + 8, menuItem: { [model] in model.insertReview }) {
                CommentField(model: model, service: service, onSent: onSent)
                    .modifier(FieldBar())
                    .modifier(PostTextSize())
                    .environment(\.codeTextStyle, codeTextStyle)
                    .frame(width: page.size.width)  // or it's measured as if on one line
                    .gesture(SwipeDown())
                    .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { height = $0 }
                    // As `BarPage`'s bar. In here: outside, it'd stay docked to the screen's bottom and only fade.
                    .offset(y: isHidden ? 120 : 0)
                    .opacity(isHidden ? 0 : 1)
                    .animation(.smooth(duration: 0.25), value: isHidden)
            }
        }
        .ignoresSafeArea(.keyboard)
        .allowsHitTesting(!isHidden)
    }
}
