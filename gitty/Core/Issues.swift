import Foundation

/// An issue or a pull request.
nonisolated struct Issue: Identifiable, Codable, Sendable {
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
    let commentCount: Int
    let url: URL
}

nonisolated struct IssueComment: Codable, Sendable {
    /// What a review came to.
    let title: String?
    let author: String
    let avatar: URL?
    let date: Date
    let editedAt: Date?
    let text: AttributedString
    let likeCount: Int
}

/// Something that happened to an issue or a pull request.
nonisolated struct IssueEvent: Identifiable, Codable, Sendable {
    enum Content: Codable, Sendable {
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

    /// Or something else changed it since (its text was edited, say). Not each mention changes its date.
    func explains(_ issue: Issue) -> Bool { date.timeIntervalSince(issue.date) > -60 }
}

/// How a pull request's commits go into its base.
nonisolated enum MergeMethod: String, CaseIterable, Sendable { case merge, squash, rebase }

/// Where a pull request's changes are.
nonisolated struct PullBranch: Sendable {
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
    /// Issues and pull requests, without those above.
    var assigned: [Issue] = []
}

/// Where a repository's issues and pull requests come from: one for each forge that has them
/// (`Forge.issues(of:)`). Clones use it too, as Git doesn't know them.
nonisolated protocol IssueService: Sendable {
    /// `issuePageSize` at a time, from page 1, the latest to change first.
    func issues(page: Int, onlyOpen: Bool) async throws -> [Issue]
    func issue(_ id: Int) async throws -> Issue
    /// The best first.
    func issues(_ suggestion: IssueSuggestion) async throws -> [Issue]
    /// Open or not, the best matches first.
    func search(_ text: String) async throws -> [Issue]
    /// The open ones that are yours to do.
    func toDo() async throws -> ToDoIssues
    /// Comments too. `eventPageSize` at a time, the oldest first.
    func events(of id: Int, page: Int) async throws -> [IssueEvent]
    /// What last happened to each issue that changed lately, by its number.
    func lastChanges() async throws -> [Int: IssueChange]
    /// Of the pull requests that changed last (in one request), by number.
    func pullBranches() async throws -> [Int: PullBranch]
    func pullBranch(of id: Int) async throws -> PullBranch
    /// - Parameter post: where it is, from `Reference.image`.
    func image(_ url: URL, in post: String) async throws -> Data
}

/// One that gitty can sign in to.
nonisolated protocol IssueWriter: IssueService {
    func comment(on id: Int, text: String) async throws -> IssueEvent
    /// - Returns: the reaction, to take it back, and whether it wasn't there yet.
    func like(_ id: Int) async throws -> (reaction: Int, isNew: Bool)
    func unlike(_ id: Int, reaction: Int) async throws
    func merge(_ id: Int, by method: MergeMethod) async throws
    func deleteBranch(_ name: String) async throws
}

nonisolated extension Forge {
    func issues(of link: RepoLink) -> (any IssueService)? {
        switch self {
        case .github: GitHubIssues(link: link)
        case .codeberg: CodebergIssues(link: link)
        }
    }
}

nonisolated struct GitHubIssues: IssueWriter {
    let link: RepoLink

    func issues(page: Int, onlyOpen: Bool) async throws -> [Issue] {
        let query = "state=\(onlyOpen ? "open" : "all")&sort=updated&direction=desc&"
        return try await get([Item].self, "issues", query: query + paging(page)).map { $0.issue(in: link) }
    }

    func issue(_ id: Int) async throws -> Issue {
        try await get(Item.self, "issues/\(id)").issue(in: link)
    }

    func issues(_ suggestion: IssueSuggestion) async throws -> [Issue] {
        let login = await GitHubAuth.shared.login
        if suggestion == .forgotten, login == nil { return [] }
        let query = switch suggestion {
        // As many as GitHub gives at once: nearly always all of them.
        case .random: "state=open&per_page=100"
        case .forgotten: "state=open&assignee=\(login ?? "")&sort=updated&direction=asc&" + paging(1)
        }
        let found = try await get([Item].self, "issues", query: query).map { $0.issue(in: link) }
        let changed: Date = suggestion == .random ? .distantFuture : .now.addingTimeInterval(-30 * 24 * 60 * 60)
        return found.filter { $0.date < changed }.shuffled()
    }

    private struct Found: Decodable { let items: [Item] }

    func search(_ text: String) async throws -> [Issue] {
        let query = GitHubHistory.queryValue(text + " repo:\(link.owner)/\(link.repo) (is:issue OR is:pr)")
        // Without `advanced_search`, no "or".
        let found = try await ProjectStore.shared.api("/search/issues", query: "q=\(query)&advanced_search=true&per_page=50")
        return try decode(Found.self, from: found).items.map { $0.issue(in: link) }
    }

    func toDo() async throws -> ToDoIssues {
        guard let login = await GitHubAuth.shared.login else { throw ProjectError.signedOut }
        let order = "&sort=updated&per_page=100"
        async let assigned = get([Item].self, "issues", query: "state=open&assignee=\(login)&direction=asc" + order)
        // Only the search knows whose review is asked for.
        async let found = ProjectStore.shared.api("/search/issues", query: "q=is:open+is:pr+review-requested:@me"
                                                      + "+repo:\(link.owner)/\(link.repo)&order=asc" + order)
        let reviews = try decode(Found.self, from: try await found).items.map { $0.issue(in: link) }
        let ids = Set(reviews.map(\.id))
        return ToDoIssues(reviews: reviews,
                          assigned: try await assigned.map { $0.issue(in: link) }.filter { !ids.contains($0.id) })
    }

    func events(of id: Int, page: Int) async throws -> [IssueEvent] {
        try await get([Event].self, "issues/\(id)/timeline", query: "per_page=\(eventPageSize)&page=\(page)").map {
            IssueEvent(id: $0.key, content: $0.content(in: link, of: id))
        }
    }

    /// From all the issues' latest events and comments: a request for each, however many issues.
    @concurrent
    func lastChanges() async throws -> [Int: IssueChange] {
        async let events = get([Event].self, "issues/events", query: "per_page=100")
        async let comments = get([Event].self, "issues/comments", query: "sort=updated&direction=desc&per_page=100")
        async let others = commitsAndMentions()  // not among the events
        let (latestEvents, latestComments) = try await (events, comments)
        var found: [Int: [(date: Date, event: IssueEvent)]] = [:]
        for event in latestEvents {
            guard let id = event.issue?.number else { continue }
            let content = event.content(in: link, of: id)
            guard case .action(_, _, let date?) = content else { continue }
            // The latest come first. At the same moment only the earlier one: merged, which closed it.
            if found[id]?.last?.date == date { found[id]?.removeLast() }
            found[id, default: []].append((date, IssueEvent(id: event.key, content: content)))
        }
        for comment in latestComments {
            guard let id = comment.issueUrl.flatMap({ Int($0.lastPathComponent) }), let date = comment.updatedAt else { continue }
            found[id, default: []].append((date, IssueEvent(id: comment.key, content: comment.content(in: link, of: id))))
        }
        found.merge(await others, uniquingKeysWith: +)
        return found.mapValues { all in
            let last = all.sorted { $0.date < $1.date }.suffix(3)
            return IssueChange(events: last.map(\.event), date: last.last?.date ?? .distantPast)
        }
    }

    /// Of the issues and pull requests that changed last: the commits since a pull request was opened, and
    /// where they're mentioned. Only GraphQL has them in one request, and only signed in.
    private func commitsAndMentions() async -> [Int: [(date: Date, event: IssueEvent)]] {
        struct Answer: Decodable {
            struct Content: Decodable { let repository: Repository }
            struct Repository: Decodable { let pullRequests: Nodes<Pull>, issues: Nodes<Numbered> }
            struct Nodes<Node: Decodable>: Decodable { let nodes: [Node] }
            struct Pull: Decodable { let number: Int, createdAt: Date, commits: Nodes<Pushed>, timelineItems: Nodes<Mention> }
            struct Numbered: Decodable { let number: Int, timelineItems: Nodes<Mention> }
            struct Mention: Decodable { let createdAt: Date, actor: Actor?, source: Source }
            struct Actor: Decodable { let login: String }
            /// Empty if you can't see it.
            struct Source: Decodable { let kind: String?, number: Int?, title: String?, url: URL? }
            struct Pushed: Decodable { let commit: Commit }
            struct Commit: Decodable { let oid: String, messageHeadline: String, committedDate: Date, author: Author? }
            struct Author: Decodable { let name: String? }
            let data: Content
        }
        let latest = "first: \(issuePageSize), orderBy: {field: UPDATED_AT, direction: DESC}"
        let mentions = """
            timelineItems(last: 3, itemTypes: [CROSS_REFERENCED_EVENT]) { nodes { ... on CrossReferencedEvent {
              createdAt actor { login } source {
                kind: __typename ... on Issue { number title url } ... on PullRequest { number title url }
              } } } }
            """
        let query = """
            { repository(owner: "\(link.owner)", name: "\(link.repo)") {
              pullRequests(\(latest)) { nodes {
                number createdAt commits(last: 3) { nodes { commit { oid messageHeadline committedDate author { name } } } } \(mentions)
              } }
              issues(\(latest)) { nodes { number \(mentions) } }
            } }
            """
        guard await GitHubAuth.shared.login != nil,
              let data = try? await ProjectStore.shared.send("POST", "/graphql", body: ["query": query]).data,
              let repository = try? decode(Answer.self, from: data).data.repository else { return [:] }
        var found: [Int: [(date: Date, event: IssueEvent)]] = [:]
        for pull in repository.pullRequests.nodes {
            found[pull.number] = pull.commits.nodes.map(\.commit).filter { $0.committedDate > pull.createdAt }.map { commit in
                (commit.committedDate, IssueEvent(id: "committed \(commit.oid)", content: Self.committed(
                    commit.oid, title: commit.messageHeadline, by: commit.author?.name, date: commit.committedDate, in: link)))
            }
        }
        let mentioned = repository.issues.nodes.map { ($0.number, $0.timelineItems.nodes) }
            + repository.pullRequests.nodes.map { ($0.number, $0.timelineItems.nodes) }
        for (id, mentions) in mentioned {
            for mention in mentions {
                let source = mention.source, date = mention.createdAt
                guard let number = source.number, let title = source.title, let url = source.url else { continue }
                let content = Self.mentioned(in: "#\(number) \(title)", at: url, isPullRequest: source.kind == "PullRequest",
                                             by: mention.actor?.login, date: date, link: link)
                let event = IssueEvent(id: "cross-referenced \(url) \(date.timeIntervalSince1970)", content: content)
                found[id, default: []].append((date: date, event: event))
            }
        }
        return found
    }

    private static func mentioned(in title: String, at url: URL, isPullRequest: Bool, by author: String?, date: Date?,
                                  link: RepoLink) -> IssueEvent.Content {
        var target = AttributedString(title)
        target.link = url
        return .action(AttributedString(String(localized: "\(author ?? "ghost") mentioned this in") + " ") + Reference.linked(target, in: link),
                       symbolImage: isPullRequest ? "arrow.triangle.pull" : "smallcircle.filled.circle", date: date)
    }

    private static func committed(_ id: String, title: String, by author: String?, date: Date?, in link: RepoLink) -> IssueEvent.Content {
        var target = AttributedString(title)
        target.link = link.webURL(ofCommit: id)
        return .action(AttributedString(String(localized: "\(author ?? "") committed") + " ") + Reference.linked(target, in: link),
                       symbolImage: "plusminus", date: date)
    }

    func comment(on id: Int, text: String) async throws -> IssueEvent {
        let data = try await ProjectStore.shared.send("POST", path("issues/\(id)/comments"), body: ["body": text]).data
        let event = try decode(Event.self, from: data)
        return IssueEvent(id: event.key, content: event.content(in: link, of: id))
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
        let page = try decode(Page.self, from: try await ProjectStore.shared.api(path(post), accept: "application/vnd.github.full+json"))
        let found = page.bodyHtml.components(separatedBy: "src=\"").dropFirst()
            .compactMap { $0.components(separatedBy: "\"").first }.first { $0.contains(id) }
        let address = found.flatMap { URL(string: $0.replacingOccurrences(of: "&amp;", with: "&")) }
        return try await ProjectStore.shared.data(at: address ?? url)
    }

    func like(_ id: Int) async throws -> (reaction: Int, isNew: Bool) {
        struct Reaction: Decodable { let id: Int }
        let (data, isNew) = try await ProjectStore.shared.send("POST", path("issues/\(id)/reactions"), body: ["content": "heart"])
        return (try JSONDecoder().decode(Reaction.self, from: data).id, isNew)
    }

    func unlike(_ id: Int, reaction: Int) async throws {
        do {
            _ = try await ProjectStore.shared.send("DELETE", path("issues/\(id)/reactions/\(reaction)"))
        } catch ProjectError.notFound {}  // taken back on GitHub already
    }

    func merge(_ id: Int, by method: MergeMethod) async throws {
        _ = try await ProjectStore.shared.send("PUT", path("pulls/\(id)/merge"), body: ["merge_method": method.rawValue])
    }

    func deleteBranch(_ name: String) async throws {
        _ = try await ProjectStore.shared.send("DELETE", path("git/refs/heads/\(GitHubHistory.pathSegment(name))"))
    }

    /// Which of these it has depends on `event`.
    private struct Event: Decodable {
        struct Author: Decodable { let name: String?, date: Date? }
        struct Source: Decodable { let issue: Mention? }
        struct Mention: Decodable {
            struct PullRequest: Decodable {}
            let number: Int
            let title: String
            let htmlUrl: URL
            let pullRequest: PullRequest?
        }
        /// `nil`: a comment just sent.
        private let event: String?
        private var kind: String { event ?? "commented" }
        let id: Int?
        let user: User?
        let actor: User?
        let body: String?
        let state: String?
        let createdAt: Date?
        let submittedAt: Date?
        /// A comment's, like `issueUrl`.
        let updatedAt: Date?
        let issueUrl: URL?
        let reactions: Reactions?
        /// Where it's mentioned.
        let source: Source?
        /// Whose it is, among all the issues' events.
        let issue: Numbered?
        struct Numbered: Decodable { let number: Int }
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

        var key: String {
            "\(kind) \(id.map(String.init) ?? sha ?? source?.issue?.htmlUrl.absoluteString ?? "") \(createdAt?.timeIntervalSince1970 ?? 0)"
        }

        func content(in link: RepoLink, of issue: Int) -> IssueEvent.Content {
            let name = (user ?? actor)?.login ?? "ghost"
            func action(_ text: String, _ symbolImage: String, _ target: AttributedString? = nil) -> IssueEvent.Content {
                .action(AttributedString(text) + (target.map { AttributedString(" ") + $0 } ?? AttributedString()),
                        symbolImage: symbolImage, date: createdAt ?? submittedAt ?? author?.date)
            }
            func target(_ title: String, _ url: URL?) -> AttributedString {
                var target = AttributedString(title)
                target.link = url
                return Reference.linked(target, in: link)
            }
            func comment(_ title: String? = nil) -> IssueEvent.Content {
                let post = (kind == "reviewed" ? "pulls/\(issue)/reviews/" : "issues/comments/") + String(id ?? 0)
                return .comment(IssueComment(title: title, author: name, avatar: user?.avatarUrl,
                                      date: createdAt ?? submittedAt ?? .distantPast,
                                      editedAt: updatedAt == createdAt ? nil : updatedAt,
                                      text: IssueText.styled(body ?? "", in: link, post: post), likeCount: reactions?.totalCount ?? 0))
            }
            let commit = commitId.map { id in
                // Its address in the API, made the page's.
                target(String(id.prefix(7)), commitUrl.flatMap {
                    URL(string: $0.replacingOccurrences(of: "api.github.com/repos/", with: "github.com/")
                        .replacingOccurrences(of: "/commits/", with: "/commit/"))
                })
            }
            switch kind {
            case "commented":
                return comment()
            case "reviewed":
                let hasText = body?.isEmpty == false
                switch state {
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
                guard let issue = source?.issue else { return .other }
                return GitHubIssues.mentioned(in: "#\(issue.number) \(issue.title)", at: issue.htmlUrl,
                                              isPullRequest: issue.pullRequest != nil, by: name, date: createdAt, link: link)
            case "referenced":
                guard let commit else { return .other }
                return action(String(localized: "\(name) mentioned this in commit"), "arrow.turn.down.right", commit)
            case "committed":
                guard let sha else { return .other }
                return GitHubIssues.committed(sha, title: String((message ?? sha).prefix { $0 != "\n" }), by: author?.name,
                                              date: createdAt ?? author?.date, in: link)
            case "closed":
                return commit.map { action(String(localized: "\(name) closed this in commit"), "checkmark.circle", $0) }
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
                return action(String(localized: "\(name) added this to the milestone \(milestone?.title ?? "")"), "flag")
            case "demilestoned":
                return action(String(localized: "\(name) removed this from the milestone \(milestone?.title ?? "")"), "flag.slash")
            case "issue_type_added", "issue_type_changed":
                return action(String(localized: "\(name) set the type to \(issueType?.name ?? "")"), "tag")
            case "assigned":
                return action(String(localized: "\(name) assigned \(assignee?.login ?? "")"), "person")
            case "unassigned":
                return action(String(localized: "\(name) unassigned \(assignee?.login ?? "")"), "person.slash")
            case "renamed":
                return action(String(localized: "\(name) renamed this to “\(rename?.to ?? "")”"), "pencil")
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

        func issue(in link: RepoLink) -> Issue {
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
                         likeCount: reactions?.totalCount ?? 0, commentCount: comments, url: htmlUrl)
        }
    }

    private struct Pull: Decodable {
        struct Side: Decodable {
            struct Repository: Decodable { let id: Int }
            let ref: String
            /// `nil`: a fork that's gone.
            let repo: Repository?
        }
        let number: Int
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

    func pullBranches() async throws -> [Int: PullBranch] {
        let pulls = try await get([Pull].self, "pulls", query: "state=all&sort=updated&direction=desc&per_page=100")
        return Dictionary(pulls.map { ($0.number, $0.branch) }, uniquingKeysWith: { first, _ in first })
    }

    func pullBranch(of id: Int) async throws -> PullBranch {
        try await get(Pull.self, "pulls/\(id)").branch
    }

    /// `nil` for a deleted account, which GitHub shows as "ghost".
    private struct User: Decodable {
        let login: String
        let avatarUrl: URL?
    }
    private struct Reactions: Decodable { let totalCount: Int }

    private func path(_ path: String) -> String { "/repos/\(link.owner)/\(link.repo)/\(path)" }
    private func paging(_ page: Int) -> String { "per_page=\(issuePageSize)&page=\(page)" }

    private func get<Answer: Decodable>(_ type: Answer.Type, _ path: String, query: String? = nil) async throws -> Answer {
        try decode(type, from: try await ProjectStore.shared.api(self.path(path), query: query))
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
