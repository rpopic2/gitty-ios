import Foundation

/// An issue or a pull request.
nonisolated struct Issue: Identifiable, Codable, Hashable, Sendable {
    enum State: Codable, Sendable { case open, draft, merged, closed }

    /// Its number, unique in the repository.
    let id: Int
    let isPullRequest: Bool
    let state: State
    let title: String
    let text: AttributedString
    let author: String
    let avatar: URL?
    let openedAt: Date
    /// When it was closed or merged, or opened if it's open.
    let stateDate: Date
    /// When it last changed: the lists are in this order.
    let date: Date
    /// Of any reaction. `nil`: it can't be liked here.
    let likeCount: Int?
    /// By you: a like is a ❤️ reaction.
    let isLiked: Bool
    let commentCount: Int
    let url: URL
}

nonisolated struct IssueComment: Codable, Hashable, Sendable {
    /// To like or change it. `nil` for a review: on Codeberg neither works.
    let number: Int?
    /// What a review came to.
    let title: String?
    let author: String
    let avatar: URL?
    let date: Date
    let editedAt: Date?
    let text: AttributedString
    /// Both as an issue's.
    let likeCount: Int
    let isLiked: Bool
}

/// What can be liked, by its number.
nonisolated enum Likable: Hashable, Identifiable, Sendable {
    case issue(Int), comment(Int)

    var id: Self { self }
}

/// Someone's: one person may have several.
nonisolated struct Reaction: Identifiable, Sendable {
    let author: String
    let avatar: URL?
    let emoji: String

    var id: String { author + emoji }
}

/// Something that happened to an issue or a pull request.
nonisolated struct IssueEvent: Identifiable, Codable, Hashable, Sendable {
    enum Content: Codable, Hashable, Sendable {
        case comment(IssueComment)
        /// Closed, merged, mentioned somewhere (a link)…
        case action(AttributedString, symbolImage: String, date: Date?)
        /// Not listed (who follows it, say), but it counts in its page.
        case other

        /// `nil`: not known, or not listed.
        var date: Date? {
            switch self {
            case .comment(let comment): comment.date
            case .action(_, _, let date): date
            case .other: nil
            }
        }
    }

    let id: String
    let content: Content
}

/// What last happened to an issue: why it's in the feed again.
nonisolated struct IssueChange: Codable, Sendable {
    /// Up to three, the latest last.
    let events: [IssueEvent]
    /// The last one's.
    let date: Date
    /// One that will close it: GitHub changes the issue's date too, but tells of it only there.
    let pullReopened: Date?

    /// Or something else changed it since (its text was edited, say). Not each mention changes its date.
    func explains(_ issue: Issue) -> Bool { isLast(date, of: issue) || isOnlyReopened(issue) }

    /// Only its pull request was, so there's nothing new in the issue.
    func isOnlyReopened(_ issue: Issue) -> Bool {
        !isLast(date, of: issue) && pullReopened.map { isLast($0, of: issue) } == true
    }

    private func isLast(_ change: Date, of issue: Issue) -> Bool { change.timeIntervalSince(issue.date) > -60 }
}

/// How a pull request's commits go into its base.
nonisolated enum MergeMethod: String, CaseIterable, Sendable { case merge, squash, rebase }

/// Where a pull request's changes are.
nonisolated struct PullBranch: Codable, Equatable, Sendable {
    let name: String
    /// What it goes into.
    let base: String
    /// Once it's merged.
    let mergeCommit: String?
    /// Its branch is in another repository.
    let isFork: Bool
}

nonisolated let issuePageSize = 30
/// The most GitHub gives: nearly always all of an issue's, in one request.
nonisolated let eventPageSize = 100

/// Why an old issue is worth another look.
/// In any order, each until it's closed.
nonisolated enum IssueSuggestion: CaseIterable, Sendable {
    /// Open.
    case random
    /// Open and assigned to you, without a change for a month.
    case forgotten
}

/// What waits for you, the longest without a change first.
nonisolated struct ToDoIssues: Sendable {
    /// Pull requests you're asked to review.
    var reviews: [Issue] = []
    /// Pull requests you opened.
    var pulls: [Issue] = []
    /// Issues and pull requests, without those above.
    var assigned: [Issue] = []

    var all: [Issue] { reviews + pulls + assigned }
}

/// Where a repository's issues and pull requests come from: one for each forge that has them
/// (`RepoLink.issues`). Clones use it too, as Git doesn't know them.
nonisolated protocol IssueService: Sendable {
    /// `issuePageSize` at a time, from page 1, the latest to change first.
    func issues(page: Int, onlyOpen: Bool) async throws -> [Issue]
    func issue(_ id: Int) async throws -> Issue
    /// The best first.
    func suggested(_ suggestion: IssueSuggestion) async throws -> [Issue]
    /// Open or not, the best matches first.
    func search(_ text: String) async throws -> [Issue]
    /// The open ones that are yours to do.
    func toDo() async throws -> ToDoIssues
    /// Comments too. `eventPageSize` at a time, the oldest first.
    func events(of id: Int, page: Int) async throws -> [IssueEvent]
    /// What last happened to these, by number: as many as it can tell.
    func lastChanges(of issues: [Issue], page: Int) async throws -> [Int: IssueChange]
    /// Of the pull requests that changed last (in one request), by number.
    func pullBranches() async throws -> [Int: PullBranch]
    func pullBranch(of id: Int) async throws -> PullBranch
    /// - Parameter post: where it is, from `Reference.image`.
    func image(_ url: URL, in post: String) async throws -> Data
}

/// One that gitty can sign in to.
nonisolated protocol IssueWriter: IssueService {
    /// Yours. `nil`: signed out.
    func login() async -> String?
    func comment(on id: Int, text: String) async throws -> IssueEvent
    /// A comment's Markdown.
    func text(ofComment number: Int) async throws -> String
    func edit(_ number: Int, on id: Int, text: String) async throws -> IssueEvent
    func like(_ post: Likable, isOn: Bool) async throws
    /// The first 100.
    func reactions(to post: Likable) async throws -> [Reaction]
    func merge(_ id: Int, by method: MergeMethod) async throws
    /// A pull request, without merging it.
    func close(_ id: Int) async throws
}

nonisolated extension RepoLink {
    var issues: any IssueService {
        switch forge {
        case .github: GitHubIssues(link: self)
        case .codeberg: CodebergIssues(link: self)
        }
    }
}

nonisolated struct GitHubIssues: IssueWriter {
    let link: RepoLink

    func issues(page: Int, onlyOpen: Bool) async throws -> [Issue] {
        let query = "state=\(onlyOpen ? "open" : "all")&sort=updated&direction=desc&"
        return await withLikes(try await get([Item].self, "issues", query: query + paging(page)))
    }

    func issue(_ id: Int) async throws -> Issue {
        let item = try await get(Item.self, "issues/\(id)", query: nil)
        return await withLikes([item])[0]
    }

    func suggested(_ suggestion: IssueSuggestion) async throws -> [Issue] {
        let login = await GitHubAuth.shared.login
        if suggestion == .forgotten, login == nil { return [] }
        let query = switch suggestion {
        // As many as GitHub gives at once: nearly always all of them.
        case .random: "state=open&per_page=100"
        case .forgotten: "state=open&assignee=\(login ?? "")&sort=updated&direction=asc&" + paging(1)
        }
        let found = await withLikes(try await get([Item].self, "issues", query: query))
        let changed: Date = suggestion == .random ? .distantFuture : .now.addingTimeInterval(-30 * 24 * 60 * 60)
        return found.filter { $0.date < changed }.shuffled()
    }

    /// The lists don't say which you like: asked for all of them in one more request. Signed out, GitHub
    /// doesn't answer it.
    private func withLikes(_ items: [Item]) async -> [Issue] {
        struct Liked: Decodable { let hearts: Hearts }
        if items.isEmpty { return [] }
        let all = items.map {
            "i\($0.number): issueOrPullRequest(number: \($0.number)) { ... on Reactable { \(Self.hearts) } }"
        }.joined(separator: " ")
        let liked = (try? await graphQL([String: Liked?].self, repositoryQuery(all))) ?? [:]
        return items.map { item in
            let found = liked["i\(item.number)"] ?? nil
            return item.issue(in: link, isLiked: found?.hearts.viewerHasReacted == true)
        }
    }

    private struct Hearts: Decodable { let viewerHasReacted: Bool }
    private static let hearts = "hearts: reactions(content: HEART) { viewerHasReacted }"

    /// As `withLikes`, but only those with a reaction are asked for.
    private func listed(_ events: [Event], of id: Int) async -> [IssueEvent] {
        struct Liked: Decodable { let id: String, hearts: Hearts }
        let nodes = events.filter { ($0.reactions?.totalCount ?? 0) > 0 }.compactMap(\.nodeId)
        var liked: Set<String> = []
        if !nodes.isEmpty {
            // Named as what `graphQL` reads.
            let query = "{ repository: nodes(ids: [\"\(nodes.joined(separator: "\", \""))\"]) { ... on Reactable { id \(Self.hearts) } } }"
            let found = (try? await graphQL([Liked?].self, query)) ?? []
            liked = Set(found.compactMap { $0 }.filter(\.hearts.viewerHasReacted).map(\.id))
        }
        return events.map { event in
            let isLiked = event.nodeId.map { liked.contains($0) } ?? false
            return IssueEvent(id: event.key, content: event.content(in: link, of: id, isLiked: isLiked))
        }
    }

    private struct Found: Decodable { let items: [Item] }

    func search(_ text: String) async throws -> [Issue] {
        let query = GitHubHistory.queryValue(text + " repo:\(link.owner)/\(link.repo) (is:issue OR is:pr)")
        // Without `advanced_search`, no "or".
        let found = try await ProjectStore.shared.api("/search/issues", query: "q=\(query)&advanced_search=true&per_page=50")
        return await withLikes(try decode(Found.self, from: found).items)
    }

    func toDo() async throws -> ToDoIssues {
        guard let login = await GitHubAuth.shared.login else { throw ProjectError.signedOut }
        let order = "&sort=updated&per_page=100"
        async let assigned = get([Item].self, "issues", query: "state=open&assignee=\(login)&direction=asc" + order)
        // Only the search knows whose review is asked for.
        let query = GitHubHistory.queryValue("is:open is:pr repo:\(link.owner)/\(link.repo) (author:@me OR review-requested:@me)")
        async let found = ProjectStore.shared.api("/search/issues", query: "q=\(query)&advanced_search=true&order=asc" + order)
        let pulls = await withLikes(try decode(Found.self, from: try await found).items)
        let ids = Set(pulls.map(\.id))
        return ToDoIssues(reviews: pulls.filter { $0.author != login }, pulls: pulls.filter { $0.author == login },
                          assigned: await withLikes(try await assigned).filter { !ids.contains($0.id) })
    }

    func events(of id: Int, page: Int) async throws -> [IssueEvent] {
        await listed(try await get([Event].self, "issues/\(id)/timeline", query: "per_page=\(eventPageSize)&page=\(page)"), of: id)
    }

    /// - Parameter events: the oldest first.
    private static func change(from events: [IssueEvent], pullReopened: Date?) -> IssueChange? {
        var seen: Set<String> = []
        let last = events.compactMap { event -> (date: Date, event: IssueEvent)? in
            switch event.content {
            case .comment(let comment):
                return seen.insert(event.id).inserted ? (comment.editedAt ?? comment.date, event) : nil
            // At the same moment only the first: merged, which closed it.
            case .action(_, _, let date?):
                return seen.insert("\(date)").inserted ? (date, event) : nil
            default:
                return nil
            }
        }.sorted { $0.date < $1.date }.suffix(3)
        return last.last.map { IssueChange(events: last.map(\.event), date: $0.date, pullReopened: pullReopened) }
    }

    /// One request for all of them. Signed out, GitHub doesn't answer it.
    @concurrent
    func lastChanges(of issues: [Issue], page: Int) async throws -> [Int: IssueChange] {
        if issues.isEmpty { return [:] }
        struct Timeline: Decodable {
            /// `nil`: one you can't see.
            struct Nodes: Decodable { let nodes: [Event?] }
            struct Pulls: Decodable { let nodes: [Pull?] }
            struct Pull: Decodable { let timelineItems: Nodes }
            let number: Int, lastEditedAt: Date?, editor: User?, timelineItems: Nodes, comments: Nodes
            /// Those that will close it.
            let pulls: Pulls?
        }
        var found: [Int: IssueChange] = [:]
        for case let timeline? in try await graphQL([String: Timeline?].self, timelineQuery(for: issues)).values {
            guard let issue = issues.first(where: { $0.id == timeline.number }) else { continue }
            var events = (timeline.timelineItems.nodes + timeline.comments.nodes).compactMap { $0 }.map {
                IssueEvent(id: $0.key, content: $0.content(in: link, of: issue.id, isLiked: $0.hearts?.viewerHasReacted == true))
            }.filter { $0.content.date.map { $0 > issue.openedAt } ?? false }  // the commits it was opened with
            if let date = timeline.lastEditedAt {
                let text = String(localized: "\(timeline.editor?.login ?? "ghost") edited this")
                events.append(IssueEvent(id: "edited \(date.timeIntervalSince1970)",
                                         content: .action(AttributedString(text), symbolImage: "pencil", date: date)))
            }
            let reopened = timeline.pulls?.nodes.compactMap { $0?.timelineItems.nodes.first??.createdAt }.max()
            found[issue.id] = Self.change(from: events, pullReopened: reopened)
        }
        return found
    }

    /// GraphQL, with the names `Event` has. A comment edited last may be from further back.
    private func timelineQuery(for issues: [Issue]) -> String {
        let actions = """
            Assigned Unassigned Labeled Unlabeled Milestoned Demilestoned RenamedTitle Closed Reopened Merged Referenced \
            CrossReferenced IssueTypeAdded IssueTypeChanged IssueTypeRemoved SubIssueAdded SubIssueRemoved ParentIssueAdded \
            ParentIssueRemoved BlockedByAdded BlockedByRemoved BlockingAdded BlockingRemoved Connected Disconnected \
            MarkedAsDuplicate UnmarkedAsDuplicate Pinned Unpinned Locked Unlocked Transferred CommentDeleted ReadyForReview \
            ConvertToDraft ReviewRequested ReviewRequestRemoved ReviewDismissed BaseRefChanged HeadRefForcePushed \
            HeadRefRestored AutoMergeEnabled AutoMergeDisabled AddedToMergeQueue RemovedFromMergeQueue
            """.split(separator: " ").map { "... on \($0)Event { actor { login } createdAt }" }.joined(separator: " ")
        let comment = "fullDatabaseId user: author { login avatarUrl } body updatedAt: lastEditedAt reactions { totalCount } \(Self.hearts)"
        let commit = "... on Commit { oid htmlUrl: url }"
        let pull = "... on PullRequest { number title htmlUrl: url }"
        let event = """
            fragment event on Node { event: __typename \(actions)
              ... on IssueComment { createdAt \(comment) }
              ... on PullRequestReview { state submittedAt \(comment) }
              ... on PullRequestCommit { from: commit { oid title: messageHeadline date: committedDate author { name } } }
              ... on CrossReferencedEvent { from: source { ... on Issue { number title htmlUrl: url } \(pull) } }
              ... on ReferencedEvent { by: commit { \(commit) } }
              ... on MergedEvent { by: commit { \(commit) } }
              ... on ClosedEvent { by: closer { \(commit) \(pull) } }
              ... on LabeledEvent { label { name } }
              ... on UnlabeledEvent { label { name } }
              ... on IssueTypeAddedEvent { issueType { name } }
              ... on IssueTypeChangedEvent { issueType { name } }
              ... on AssignedEvent { assignee { ... on Actor { login } } }
              ... on UnassignedEvent { assignee { ... on Actor { login } } }
              ... on MilestonedEvent { milestoneTitle }
              ... on DemilestonedEvent { milestoneTitle }
              ... on RenamedTitleEvent { currentTitle }
            }
            """
        let timeline = """
            { number lastEditedAt editor { login } timelineItems(last: 10) { nodes { ...event } }
              comments(first: 1, orderBy: {field: UPDATED_AT, direction: DESC}) { nodes { ...event } } }
            """
        let all = issues.map { "i\($0.id): issueOrPullRequest(number: \($0.id)) { ...issue ...pulls ...pull }" }.joined(separator: " ")
        return """
            \(repositoryQuery(all))
            fragment issue on Issue \(timeline)
            fragment pulls on Issue {
              pulls: closedByPullRequestsReferences(first: 5, includeClosedPrs: true) {
                nodes { timelineItems(last: 1, itemTypes: REOPENED_EVENT) { nodes { ... on ReopenedEvent { createdAt } } } }
              }
            }
            fragment pull on PullRequest \(timeline)
            \(event)
            """
    }

    private static func committed(_ id: String, title: String, by author: String?, date: Date?, in link: RepoLink) -> IssueEvent.Content {
        var target = AttributedString(title)
        target.link = link.webURL(ofCommit: id)
        return .action(AttributedString(String(localized: "\(author ?? "") committed") + " ") + Reference.linked(target, in: link),
                       symbolImage: "plusminus", date: date)
    }

    func login() async -> String? { await GitHubAuth.shared.login }

    func comment(on id: Int, text: String) async throws -> IssueEvent {
        try await sent("POST", "issues/\(id)/comments", on: id, text: text)
    }

    func text(ofComment number: Int) async throws -> String {
        try await get(Event.self, "issues/comments/\(number)", query: nil).body ?? ""
    }

    func edit(_ number: Int, on id: Int, text: String) async throws -> IssueEvent {
        try await sent("PATCH", "issues/comments/\(number)", on: id, text: text)
    }

    private func sent(_ method: String, _ address: String, on id: Int, text: String) async throws -> IssueEvent {
        let data = try await ProjectStore.shared.send(method, path(address), body: ["body": text])
        return await listed([try decode(Event.self, from: data)], of: id)[0]
    }

    /// An attachment's own address needs GitHub's cookies in a private repository. Its post as a web page
    /// has one for a few minutes, with the attachment's id in it.
    func image(_ url: URL, in post: String) async throws -> Data {
        struct Page: Decodable { let bodyHtml: String }
        let parts = url.path().split(separator: "/").map(String.init)
        guard url.host()?.lowercased() == "github.com", let id = parts.last else { return try await ProjectStore.shared.data(at: url) }
        // A file of a repository.
        if parts.count > 4, ["blob", "raw"].contains(parts[2]) {
            let path = (parts[..<2] + parts[3...]).joined(separator: "/")
            guard let file = URL(string: "https://raw.githubusercontent.com/" + path) else { throw ProjectError.notFound }
            return try await ProjectStore.shared.data(at: file)
        }
        let page = try decode(Page.self, from: try await ProjectStore.shared.fullPost(path(post)))
        let found = page.bodyHtml.components(separatedBy: "src=\"").dropFirst()
            .compactMap { $0.components(separatedBy: "\"").first }.first { $0.contains(id) }
        let address = found.flatMap { URL(string: $0.replacingOccurrences(of: "&amp;", with: "&")) }
        return try await ProjectStore.shared.data(at: address ?? url)
    }

    private func reactionsPath(_ post: Likable) -> String {
        switch post {
        case .issue(let number): path("issues/\(number)/reactions")
        case .comment(let number): path("issues/comments/\(number)/reactions")
        }
    }

    func like(_ post: Likable, isOn: Bool) async throws {
        struct Reaction: Decodable { let id: Int }
        let path = reactionsPath(post)
        // One that's there already is answered as it is: its number is needed to take it back.
        let data = try await ProjectStore.shared.send("POST", path, body: ["content": "heart"])
        if isOn { return }
        let reaction = try decode(Reaction.self, from: data).id
        _ = try await ProjectStore.shared.send("DELETE", path + "/\(reaction)", body: nil)
    }

    func reactions(to post: Likable) async throws -> [Reaction] {
        struct Item: Decodable { let user: User?, content: String }
        let emojis = ["+1": "👍", "-1": "👎", "laugh": "😄", "confused": "😕", "heart": "❤️", "hooray": "🎉", "rocket": "🚀", "eyes": "👀"]
        let data = try await ProjectStore.shared.api(reactionsPath(post), query: "per_page=100")
        return try decode([Item].self, from: data).map {
            Reaction(author: $0.user?.login ?? "ghost", avatar: $0.user?.avatarUrl, emoji: emojis[$0.content] ?? $0.content)
        }
    }

    func merge(_ id: Int, by method: MergeMethod) async throws {
        _ = try await ProjectStore.shared.send("PUT", path("pulls/\(id)/merge"), body: ["merge_method": method.rawValue])
    }

    func close(_ id: Int) async throws {
        _ = try await ProjectStore.shared.send("PATCH", path("pulls/\(id)"), body: ["state": "closed"])
    }

    /// Which of these it has depends on `event`.
    private struct Event: Decodable {
        struct Author: Decodable { let name: String?, date: Date? }
        struct Source: Decodable { let issue: Linked? }
        /// An issue, a pull request or a commit.
        struct Linked: Decodable {
            let number: Int?, oid: String?, title: String?, htmlUrl: URL?, date: Date?, author: Author?

            func text(in link: RepoLink) -> AttributedString? {
                guard let name = oid.map({ String($0.prefix(7)) }) ?? number.map({ "#\($0) \(title ?? "")" }) else { return nil }
                var text = AttributedString(name)
                text.link = htmlUrl
                return Reference.linked(text, in: link)
            }
        }
        /// `nil`: a comment just sent. GraphQL's are types: "SubIssueAddedEvent".
        private let event: String?
        private var kind: String {
            switch event {
            case nil, "IssueComment": "commented"
            case "PullRequestReview": "reviewed"
            case "PullRequestCommit": "committed"
            case "CrossReferencedEvent": "cross-referenced"
            case "RenamedTitleEvent": "renamed"
            case let event? where event.hasSuffix("Event"):
                String(event.dropLast(5).reduce("") { $0 + ($1.isUppercase ? "_" : "") + $1.lowercased() }.dropFirst())
            case let event?: event
            }
        }
        let id: Int?
        let user: User?
        let actor: User?
        let body: String?
        let state: String?
        let createdAt: Date?
        let submittedAt: Date?
        /// A comment's.
        let updatedAt: Date?
        let reactions: Reactions?
        /// Its id in GraphQL.
        let nodeId: String?
        /// Where it's mentioned.
        let source: Source?
        /// What mentions, closed or merged it: maybe a fork's.
        let commitId: String?
        let commitUrl: String?
        // A pull request's commit.
        let sha: String?
        let message: String?
        let author: Author?
        let assignee: User?
        let label: Named?
        let issueType: Named?
        let milestone: Milestone?
        let rename: Rename?
        struct Named: Decodable { let name: String }
        struct Milestone: Decodable { let title: String }
        struct Rename: Decodable { let to: String }
        // Only GraphQL's. `from`: what mentions it, or its commit.
        let hearts: Hearts?
        let fullDatabaseId: String?
        let from: Linked?
        let by: Linked?
        let milestoneTitle: String?
        let currentTitle: String?

        private var number: Int? { id ?? fullDatabaseId.flatMap { Int($0) } }

        var key: String {
            "\(kind) \(number.map { String($0) } ?? sha ?? from?.oid ?? (source?.issue ?? from)?.htmlUrl?.absoluteString ?? "") \(createdAt?.timeIntervalSince1970 ?? 0)"
        }

        func content(in link: RepoLink, of issue: Int, isLiked: Bool) -> IssueEvent.Content {
            let name = (user ?? actor)?.login ?? "ghost"
            func action(_ text: String, _ symbolImage: String, _ target: AttributedString? = nil) -> IssueEvent.Content {
                .action(AttributedString(text) + (target.map { AttributedString(" ") + $0 } ?? AttributedString()),
                        symbolImage: symbolImage, date: createdAt ?? submittedAt ?? author?.date)
            }
            func comment(_ title: String? = nil) -> IssueEvent.Content {
                let post = (kind == "reviewed" ? "pulls/\(issue)/reviews/" : "issues/comments/") + String(number ?? 0)
                return .comment(IssueComment(number: kind == "commented" ? number : nil, title: title, author: name, avatar: user?.avatarUrl,
                                      date: createdAt ?? submittedAt ?? .distantPast,
                                      editedAt: updatedAt == createdAt ? nil : updatedAt,
                                      text: IssueText.styled(body ?? "", in: link, post: post), likeCount: reactions?.totalCount ?? 0,
                                      isLiked: isLiked))
            }
            // Its address in the API, made the page's.
            let commitPage = commitUrl.flatMap {
                URL(string: $0.replacingOccurrences(of: "api.github.com/repos/", with: "github.com/")
                    .replacingOccurrences(of: "/commits/", with: "/commit/"))
            }
            let commit = (by ?? Linked(number: nil, oid: commitId, title: nil, htmlUrl: commitPage, date: nil, author: nil))
                .text(in: link)
            switch kind {
            case "commented":
                return comment()
            case "reviewed":
                let hasText = body?.isEmpty == false
                switch state?.lowercased() {
                case "approved":
                    return hasText ? comment(String(localized: "Approved"))
                        : action(String(localized: "\(name) approved this"), "checkmark.circle")
                case "changes_requested":
                    return hasText ? comment(String(localized: "Requested Changes"))
                        : action(String(localized: "\(name) requested changes"), "exclamationmark.circle")
                default:
                    return hasText ? comment(String(localized: "Review"))
                        : action(String(localized: "\(name) reviewed this"), "eye")
                }
            case "cross-referenced":
                guard let issue = source?.issue ?? from, let text = issue.text(in: link) else { return .other }
                let isPullRequest = issue.htmlUrl?.pathComponents.contains("pull") == true
                return action(String(localized: "\(name) mentioned this in"),
                              isPullRequest ? "arrow.triangle.pull" : "smallcircle.filled.circle", text)
            case "referenced":
                guard let commit else { return .other }
                return action(String(localized: "\(name) mentioned this in commit"), "arrow.turn.down.right", commit)
            case "committed":
                guard let sha = sha ?? from?.oid else { return .other }
                return GitHubIssues.committed(sha, title: String((message ?? from?.title ?? sha).prefix { $0 != "\n" }),
                                              by: (author ?? from?.author)?.name,
                                              date: createdAt ?? author?.date ?? from?.date, in: link)
            case "closed":
                return commit.map { action(String(localized: "\(name) closed this in"), "checkmark.circle", $0) }
                    ?? action(String(localized: "\(name) closed this"), "checkmark.circle")
            case "merged":
                return commit.map { action(String(localized: "\(name) merged this in commit"), "arrow.triangle.merge", $0) }
                    ?? action(String(localized: "\(name) merged this"), "arrow.triangle.merge")
            case "reopened":
                return action(String(localized: "\(name) reopened this"), "arrow.counterclockwise.circle")
            case "labeled":
                return action(String(localized: "\(name) added the label \(label?.name ?? "")"), "tag")
            case "unlabeled":
                return action(String(localized: "\(name) removed the label \(label?.name ?? "")"), "tag.slash")
            case "milestoned":
                return action(String(localized: "\(name) added this to the milestone \(milestone?.title ?? milestoneTitle ?? "")"), "flag")
            case "demilestoned":
                return action(String(localized: "\(name) removed this from the milestone \(milestone?.title ?? milestoneTitle ?? "")"), "flag.slash")
            case "issue_type_added", "issue_type_changed":
                return action(String(localized: "\(name) set the type to \(issueType?.name ?? "")"), "tag")
            case "assigned":
                return action(String(localized: "\(name) assigned \(assignee?.login ?? "")"), "person")
            case "unassigned":
                return action(String(localized: "\(name) unassigned \(assignee?.login ?? "")"), "person.slash")
            case "renamed":
                return action(String(localized: "\(name) renamed this to “\(rename?.to ?? currentTitle ?? "")”"), "pencil")
            // Someone only follows it now, or the branch went after merging.
            case "subscribed", "unsubscribed", "mentioned", "head_ref_deleted":
                return .other
            default:
                // GitHub adds kinds: whatever changed the issue shows, in its own words.
                guard actor != nil else { return .other }
                return action("\(name): " + kind.replacingOccurrences(of: "_", with: " "), "circle.dotted")
            }
        }
    }

    private struct Item: Decodable {
        struct PullRequest: Decodable { let mergedAt: Date? }
        let number: Int
        let title: String
        let body: String?
        let user: User?
        let state: String
        let draft: Bool?
        let createdAt: Date
        let updatedAt: Date
        let closedAt: Date?
        let comments: Int
        let htmlUrl: URL
        let reactions: Reactions?
        let pullRequest: PullRequest?

        func issue(in link: RepoLink, isLiked: Bool) -> Issue {
            let state: Issue.State = if pullRequest?.mergedAt != nil {
                .merged
            } else if self.state != "open" {
                .closed
            } else {
                draft == true ? .draft : .open
            }
            return Issue(id: number, isPullRequest: pullRequest != nil, state: state, title: title,
                         text: IssueText.styled(body ?? "", in: link, post: "issues/\(number)"), author: user?.login ?? "ghost", avatar: user?.avatarUrl,
                         openedAt: createdAt, stateDate: closedAt ?? createdAt, date: updatedAt,
                         likeCount: reactions?.totalCount ?? 0, isLiked: isLiked, commentCount: comments, url: htmlUrl)
        }
    }

    private struct Pull: Decodable {
        struct Side: Decodable {
            struct Repository: Decodable { let id: Int }
            let ref: String
            /// `nil`: a fork that's gone.
            let repo: Repository?
        }
        let head: Side
        let base: Side
        let mergedAt: Date?
        /// Before it's merged, GitHub's own try at it.
        let mergeCommitSha: String?

        var branch: PullBranch {
            PullBranch(name: head.ref, base: base.ref, mergeCommit: mergedAt == nil ? nil : mergeCommitSha,
                       isFork: head.repo?.id != base.repo?.id)
        }
    }

    /// Only what's needed of them: the list's 100 are over 2 MB, as GitHub doesn't compress it. Signed out, it
    /// doesn't answer this.
    func pullBranches() async throws -> [Int: PullBranch] {
        struct Repository: Decodable {
            struct Pulls: Decodable { let nodes: [Pull] }
            struct Pull: Decodable {
                let number: Int, headRefName: String, baseRefName: String, mergeCommit: Commit?, isCrossRepository: Bool
            }
            struct Commit: Decodable { let oid: String }
            let pullRequests: Pulls
        }
        let query = repositoryQuery("""
            pullRequests(first: 100, orderBy: {field: UPDATED_AT, direction: DESC}) { nodes {
              number headRefName baseRefName mergeCommit { oid } isCrossRepository
            } }
            """)
        return Dictionary(try await graphQL(Repository.self, query).pullRequests.nodes.map { pull in
            (pull.number, PullBranch(name: pull.headRefName, base: pull.baseRefName, mergeCommit: pull.mergeCommit?.oid,
                                     isFork: pull.isCrossRepository))
        }, uniquingKeysWith: { first, _ in first })
    }

    func pullBranch(of id: Int) async throws -> PullBranch {
        try await get(Pull.self, "pulls/\(id)", query: nil).branch
    }

    /// `nil` for a deleted account, which GitHub shows as "ghost".
    private struct User: Decodable {
        let login: String
        let avatarUrl: URL?
    }
    private struct Reactions: Decodable { let totalCount: Int }

    private func path(_ path: String) -> String { "/repos/\(link.owner)/\(link.repo)/\(path)" }
    private func paging(_ page: Int) -> String { "per_page=\(issuePageSize)&page=\(page)" }

    private func get<Answer: Decodable>(_ type: Answer.Type, _ path: String, query: String?) async throws -> Answer {
        try decode(type, from: try await ProjectStore.shared.api(self.path(path), query: query))
    }

    private struct GraphQLAnswer<Repository: Decodable>: Decodable {
        struct Content: Decodable { let repository: Repository }
        let data: Content
    }

    private func repositoryQuery(_ fields: String) -> String {
        "{ repository(owner: \"\(link.owner)\", name: \"\(link.repo)\") { \(fields) } }"
    }

    /// Only signed in.
    private func graphQL<Repository: Decodable>(_ type: Repository.Type, _ query: String) async throws -> Repository {
        let data = try await ProjectStore.shared.send("POST", "/graphql", body: ["query": query])
        return try decode(GraphQLAnswer<Repository>.self, from: data).data.repository
    }

    private func decode<Answer: Decodable>(_ type: Answer.Type, from data: Data) throws -> Answer {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(type, from: data)
    }
}

/// Markdown as one text: bold, links and code as such, headings bold, lists with bullets, images as links.
nonisolated enum IssueText {
    /// - Parameter post: for its images (`Reference.image`).
    static func styled(_ markdown: String, in link: RepoLink, post: String) -> AttributedString {
        let image = Reference.imagePrefix(post: post)
        var text = markdown.replacingOccurrences(of: "\r\n", with: "\n")
        for (pattern, replacement) in [
            (#"(?s)<!--.*?-->"#, ""),  // a template's instructions
            (#"(\]\(|src=")/(?!/)"#, "$1https://\(link.forge.host)/"),  // Codeberg's attachments
            (#"!\[([^\]]*)\]\(([^)\s]+)[^)]*\)"#, "[Image: $1](\(image)$2)"),
            (#"<img[^>]*?src="([^"]+)"[^>]*>"#, "[Image](\(image)$1)"),
            (#"(?m)^#{1,6} +(.+)$"#, "**$1**"),
            (#"(?m)^( *)[-*] +"#, "$1• "),
        ] {
            text = text.replacingOccurrences(of: pattern, with: replacement, options: .regularExpression)
        }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return Reference.linked((try? AttributedString(markdown: text, options: options)) ?? AttributedString(text), in: link)
    }
}
