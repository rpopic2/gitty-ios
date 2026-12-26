import SwiftUI

/// An issue or a pull request, with its comments: a page of the stack. Its links to others, and to
/// commits, open on top.
struct IssuePage: View {
    let model: IssueModel
    let branches: ProjectBranches
    let stackDepth: Int
    let stackActions: StackActions?
    @State private var isBarHidden = false

    var body: some View {
        BarPage(isHidden: $isBarHidden) {
            List {
                if let issue = model.issue {
                    VStack(alignment: .leading, spacing: 16) {
                        HStack {
                            IssueHeader(issue: issue)
                            OpenOnForge(link: model.link, url: issue.url)
                        }
                        VStack(alignment: .leading, spacing: 10) { IssueContent(issue: issue) }
                            .textSelection(.enabled)
                        PostActions(id: "issue:\(issue.id)", branches: branches, issue: issue)
                    }
                    .padding(.vertical, 8)
                    CommentRows(comments: model.comments)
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
            StackCaption(depth: stackDepth, showsDepth: true, symbolImage: model.symbolImage,
                         title: model.title, actions: stackActions, isMenuOpen: isMenuOpen) {}
        }
        .task { await Task { await model.loadOnce() }.value }
    }
}

/// Kept with its page, so going back finds it as it was.
@MainActor @Observable
final class IssueModel: StackPageContent {
    let id: Int
    let source: AnyHashable
    let comments: PagedList<IssueComment>
    private(set) var issue: Issue?
    private(set) var link: RepoLink?
    private(set) var errorMessage: String?
    @ObservationIgnored private var hasLoaded = false
    private let projectID: String

    /// - Parameter issue: as the feed has it.
    init(id: Int, issue: Issue? = nil, projectID: String, source: AnyHashable) {
        self.id = id
        self.issue = issue.map(Self.linked)
        self.projectID = projectID
        self.source = source
        comments = PagedList { page in
            let link = await ProjectStore.shared.project(id: projectID)?.link
            guard let service = link.flatMap({ $0.forge.issues(of: $0) }) else { return [] }
            return try await service.comments(on: id, page: page).map { comment in
                var comment = comment
                comment.text = Reference.linked(comment.text)
                return comment
            }
        }
    }

    var title: String { issue?.title ?? "#\(id)" }
    var symbolImage: String { issue?.symbolImage ?? "smallcircle.filled.circle" }

    func loadOnce() async {
        guard !hasLoaded else { return }
        hasLoaded = true
        link = await ProjectStore.shared.project(id: projectID)?.link
        if issue == nil { await load() }
    }

    func refresh() async {
        await load()
        await comments.more(fromStart: true)
    }

    private func load() async {
        guard let service = link.flatMap({ $0.forge.issues(of: $0) }) else { return }
        do {
            issue = Self.linked(try await service.issue(id))
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private static func linked(_ issue: Issue) -> Issue {
        var issue = issue
        issue.text = Reference.linked(issue.text)
        return issue
    }
}
