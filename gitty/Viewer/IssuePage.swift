import SwiftUI

/// An issue or a pull request, with what happened to it: a page of the stack. Its links to others, and to
/// commits, open on top.
struct IssuePage: View {
    let model: IssueModel
    let branches: ProjectBranches
    let stackDepth: Int
    let stackActions: StackActions?
    @State private var isBarHidden = false
    /// To add one.
    @State private var isShowingComments = false

    var body: some View {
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
                                    onComments: { isShowingComments = true })
                    }
                    .postRow()
                    EventRows(events: model.events)
                } else if let message = model.errorMessage {
                    Text(message).foregroundStyle(.red)
                } else {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .listRowSeparator(.hidden)
                }
            }
            .listStyle(.plain)
            .contentMargins(.bottom, StackCaption<EmptyView>.height + 24, for: .scrollContent)
            .refreshable { await Task { await model.refresh() }.value }  // not cancelled as the list changes
        } bar: { isMenuOpen in
            StackCaption(depth: stackDepth, symbolImage: model.symbolImage,
                         title: model.title, actions: stackActions, isMenuOpen: isMenuOpen) {}
        }
        .task { await Task { await model.loadOnce() }.value }
        .sheet(isPresented: $isShowingComments) {
            if let service = model.link.flatMap({ $0.forge.issues(of: $0) }) {
                CommentsView(issue: model.id, projectID: branches.projectID, service: service, events: model.events)
            }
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
    @ObservationIgnored private var hasLoaded = false
    private let projectID: String

    /// - Parameter issue: as the feed has it.
    init(id: Int, issue: Issue? = nil, projectID: String, source: AnyHashable) {
        self.id = id
        self.issue = issue
        self.projectID = projectID
        self.source = source
        events = PagedList { page in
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
