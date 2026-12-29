import SwiftUI

/// An issue or a pull request, with what happened to it: a page of the stack. Its links to others, and to
/// commits, open on top.
struct IssuePage: View {
    let model: IssueModel
    let branches: ProjectBranches
    let stackDepth: Int
    let stackActions: StackActions?
    @State private var isBarHidden = false
    @State private var isAtEnd = false
    @State private var hasScrolled = false

    var body: some View {
        ScrollViewReader { list in page(list) }
    }

    private func page(_ list: ScrollViewProxy) -> some View {
        BarPage(isHidden: $isBarHidden) {
            List {
                if let issue = model.issue {
                    VStack(alignment: .leading, spacing: 16) {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack(alignment: .top) {
                                IssueHeader(issue: issue, isWhole: true)
                                OpenOnForge(link: model.link, url: issue.url)
                            }
                            IssueContent(issue: issue, branches: branches)
                        }
                        PostActions(id: "issue:\(issue.id)", branches: branches, issue: issue,
                                    onComments: { jumpToEnd(of: list) })
                    }
                    .postRow()
                    EventRows(events: model.events)
                    VStack {
                        if let service = model.link.flatMap({ $0.forge.issues(of: $0) as? any IssueWriter }) {
                            CommentField(issue: model.id, projectID: branches.projectID, service: service) { sent in
                                model.events.add(sent)
                                jumpToEnd(of: list)
                            }
                        }
                    }
                    .postRow()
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
            .listStyle(.plain)
            .scrollDismissesKeyboard(.interactively)
            .contentMargins(.bottom, StackCaption<EmptyView>.height + 24, for: .scrollContent)
            .refreshable { await Task { await model.refresh() }.value }  // not cancelled as the list changes
            .onScrollPhaseChange { _, phase in if phase == .interacting { hasScrolled = true } }
            .opacity(isAtEnd || !model.startsAtEnd ? 1 : 0)
        } bar: { isMenuOpen in
            StackCaption(depth: stackDepth, symbolImage: model.symbolImage,
                         title: model.title, actions: stackActions, isMenuOpen: isMenuOpen) {}
        }
        .task {
            let loading = Task { await model.loadOnce() }
            if model.startsAtEnd { await Task { await startAtEnd(of: list) }.value }
            await loading.value
        }
    }

    private static let end = "end"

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

    /// Where the latest comments and the field to add one are.
    private func jumpToEnd(of list: ScrollViewProxy) {
        Task {
            await loadEvents()
            try? await Task.sleep(for: .milliseconds(100))  // until they're in the list
            withAnimation { list.scrollTo(Self.end, anchor: .bottom) }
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
