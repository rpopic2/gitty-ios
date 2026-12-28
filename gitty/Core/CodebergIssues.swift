import Foundation

/// Codeberg's (Forgejo's API), only to read. Not signed in.
nonisolated struct CodebergIssues: IssueService {
    let link: RepoLink

    func issues(page: Int, onlyOpen: Bool) async throws -> [Issue] {
        try await issues("state=\(onlyOpen ? "open" : "all")&sort=recentupdate&page=\(page)&limit=\(issuePageSize)")
    }

    func issue(_ id: Int) async throws -> Issue {
        try await get(Item.self, "issues/\(id)").issue(in: link)
    }

    func issues(_ suggestion: IssueSuggestion) async throws -> [Issue] {
        switch suggestion {
        case .random:
            try await issues("state=open&page=1&limit=50").shuffled()
        case .forgotten:
            try await issues("state=open&sort=leastupdate&page=1&limit=\(issuePageSize)")
                .filter { $0.date < .now.addingTimeInterval(-30 * 24 * 60 * 60) }
        case .discussed:
            try await issues("state=all&sort=mostcomment&page=1&limit=\(issuePageSize)").filter { $0.commentCount > 2 }
        }
    }

    func search(_ text: String) async throws -> [Issue] {
        try await issues("state=all&sort=relevance&page=1&limit=50&q=\(GitHubHistory.queryValue(text))")
    }

    /// It doesn't know who you are.
    func toDo() async throws -> ToDoIssues { ToDoIssues() }

    /// All of them at once: that's what it does without a page.
    func events(of id: Int, page: Int) async throws -> [IssueEvent] {
        guard page == 1 else { return [] }
        return try await list(Event.self, "issues/\(id)/timeline").map { event in
            IssueEvent(id: String(event.id), content: content(event.type ?? "", by: event.user, date: event.createdAt, event))
        }
    }

    /// From what happened in the repository, the latest first: comments, closing, merging and reviews, but
    /// not labels. The list of all comments starts at the oldest.
    @concurrent
    func lastChanges() async throws -> [Int: IssueChange] {
        let kinds = [
            "comment_issue": "comment", "comment_pull": "comment",
            "close_issue": "close", "close_pull_request": "close",
            "reopen_issue": "reopen", "reopen_pull_request": "reopen",
            "merge_pull_request": "merge_pull", "auto_merge_pull_request": "merge_pull",
            "approve_pull_request": "approve", "reject_pull_request": "reject",
        ]
        var found: [Int: [(date: Date, event: IssueEvent)]] = [:]
        for activity in try await list(Activity.self, "activities/feeds", query: "page=1&limit=50") {
            // "<number>|<title>"
            guard let kind = kinds[activity.opType], let id = Int(activity.content.prefix { $0 != "|" }) else { continue }
            let event = IssueEvent(id: "activity \(activity.id)", content: content(kind, by: activity.actUser,
                                                                                  date: activity.created, activity.comment))
            found[id, default: []].append((activity.created, event))
        }
        return found.mapValues { all in
            IssueChange(events: all.prefix(3).reversed().map(\.event), date: all.first?.date ?? .distantPast)
        }
    }

    func pullBranches() async throws -> [Int: PullBranch] {
        let pulls = try await list(Pull.self, "pulls", query: "state=all&sort=recentupdate&page=1&limit=50")
        return Dictionary(pulls.map { ($0.number, $0.branch) }, uniquingKeysWith: { first, _ in first })
    }

    func pullBranch(of id: Int) async throws -> PullBranch {
        try await get(Pull.self, "pulls/\(id)").branch
    }

    func image(_ url: URL, in post: String) async throws -> Data {
        try await ProjectStore.shared.data(at: url)
    }

    /// - Parameter kind: the timeline's name for it.
    private func content(_ kind: String, by user: User?, date: Date, _ event: Event?) -> IssueEvent.Content {
        let name = user?.login ?? "Ghost"
        let hasText = event?.body?.isEmpty == false
        func action(_ text: String, _ symbolImage: String, _ title: String? = nil, _ url: URL? = nil) -> IssueEvent.Content {
            var target = AttributedString(title.map { " " + $0 } ?? "")
            target.link = url
            return .action(AttributedString(text) + Reference.linked(target, in: link), symbolImage: symbolImage, date: date)
        }
        func comment(_ title: String? = nil) -> IssueEvent.Content {
            let editedAt = event?.updatedAt == event?.createdAt ? nil : event?.updatedAt
            return .comment(IssueComment(title: title, author: name, avatar: user?.avatar, date: date, editedAt: editedAt,
                                         text: IssueText.styled(event?.body ?? "", in: link, post: "issues"), likeCount: 0))
        }
        switch kind {
        case "comment":
            return comment()
        case "review":
            return hasText ? comment(String(localized: "Review")) : action(String(localized: "\(name) reviewed this"), "eye")
        case "approve":
            return hasText ? comment(String(localized: "Approved"))
                : action(String(localized: "\(name) approved this"), "checkmark.circle")
        case "reject":
            return hasText ? comment(String(localized: "Requested Changes"))
                : action(String(localized: "\(name) requested changes"), "exclamationmark.circle")
        case "close":
            return action(String(localized: "\(name) closed this"), "checkmark.circle")
        case "reopen":
            return action(String(localized: "\(name) reopened this"), "arrow.counterclockwise.circle")
        case "merge_pull":
            return action(String(localized: "\(name) merged this"), "arrow.triangle.merge")
        case "pull_push":
            return action(String(localized: "\(name) pushed commits"), "plusminus")
        case "issue_ref", "comment_ref", "pull_ref":
            guard let issue = event?.refIssue else { return .other }
            return action(String(localized: "\(name) mentioned this in"),
                          issue.pullRequest == nil ? "smallcircle.filled.circle" : "arrow.triangle.pull",
                          "#\(issue.number) \(issue.title)", issue.htmlUrl)
        case "commit_ref":
            guard let hash = event?.refCommitSha, !hash.isEmpty else { return .other }
            return action(String(localized: "\(name) mentioned this in commit"), "arrow.turn.down.right",
                          String(hash.prefix(7)), link.webURL(ofCommit: hash))
        case "label":
            guard let label = event?.label?.name else { return .other }
            return event?.body == "1" ? action(String(localized: "\(name) added the label \(label)"), "tag")
                : action(String(localized: "\(name) removed the label \(label)"), "tag.slash")
        case "milestone":
            if let milestone = event?.milestone?.title {
                return action(String(localized: "\(name) added this to the milestone \(milestone)"), "flag")
            }
            return action(String(localized: "\(name) removed this from the milestone \(event?.oldMilestone?.title ?? "")"), "flag.slash")
        case "assignees":
            let assignee = event?.assignee?.login ?? ""
            return event?.removedAssignee == true ? action(String(localized: "\(name) unassigned \(assignee)"), "person.slash")
                : action(String(localized: "\(name) assigned \(assignee)"), "person")
        case "change_title":
            return action(String(localized: "\(name) renamed this to “\(event?.newTitle ?? "")”"), "pencil")
        case "delete_branch":
            return .other
        default:
            return action("\(name): " + kind.replacingOccurrences(of: "_", with: " "), "circle.dotted")
        }
    }

    /// Something in an issue's timeline, or a comment (without a type).
    private struct Event: Decodable {
        struct Label: Decodable { let name: String }
        struct Milestone: Decodable { let title: String }
        let id: Int
        let type: String?
        let user: User?
        /// A comment's text, or for a label "1" if it was added.
        let body: String?
        let createdAt: Date
        let updatedAt: Date
        let refIssue: Item?
        let refCommitSha: String?
        let label: Label?
        let milestone: Milestone?
        let oldMilestone: Milestone?
        let assignee: User?
        let removedAssignee: Bool?
        let newTitle: String?
    }

    private struct Activity: Decodable {
        let id: Int
        let opType: String
        let actUser: User?
        let content: String
        let comment: Event?
        let created: Date
    }

    private struct Item: Decodable {
        struct PullRequest: Decodable { let merged: Bool, draft: Bool? }
        let number: Int
        let title: String
        let body: String?
        let user: User?
        let state: String
        let createdAt: Date
        let updatedAt: Date
        let comments: Int
        let htmlUrl: URL
        let pullRequest: PullRequest?

        func issue(in link: RepoLink) -> Issue {
            let state: Issue.State = if pullRequest?.merged == true {
                .merged
            } else if self.state != "open" {
                .closed
            } else {
                pullRequest?.draft == true ? .draft : .open
            }
            return Issue(id: number, isPullRequest: pullRequest != nil, state: state, title: title,
                         text: IssueText.styled(body ?? "", in: link, post: "issues"), author: user?.login ?? "Ghost",
                         avatar: user?.avatar, openedAt: createdAt, date: updatedAt,
                         likeCount: nil, commentCount: comments, url: htmlUrl)
        }
    }

    private struct Pull: Decodable {
        struct Side: Decodable {
            /// The branch's name; `ref` is something else once it's gone.
            let label: String
            let repoId: Int
        }
        let number: Int
        let head: Side
        let base: Side
        let merged: Bool
        let mergeCommitSha: String?
        /// 1: pushed without a branch (AGit).
        let flow: Int?

        var branch: PullBranch {
            PullBranch(name: head.label, base: base.label, mergeCommit: merged ? mergeCommitSha : nil,
                       isFork: head.repoId != base.repoId || flow == 1)
        }
    }

    private struct User: Decodable {
        let login: String
        /// "" without one, which isn't a URL.
        let avatarUrl: String?
        var avatar: URL? { avatarUrl.flatMap { URL(string: $0) } }
    }

    private func issues(_ query: String) async throws -> [Issue] {
        try await list(Item.self, "issues", query: query).map { $0.issue(in: link) }
    }

    /// Forgejo sends `null` for an empty list, and for something it couldn't read.
    private func list<Element: Decodable>(_ type: Element.Type, _ path: String, query: String? = nil) async throws -> [Element] {
        try await get([Element?]?.self, path, query: query)?.compactMap { $0 } ?? []
    }

    private func get<Answer: Decodable>(_ type: Answer.Type, _ path: String, query: String? = nil) async throws -> Answer {
        let address = "https://\(link.forge.host)/api/v1/repos/\(link.owner)/\(link.repo)/\(path)"
        guard let url = URL(string: address + (query.map { "?" + $0 } ?? "")) else { throw ProjectError.notFound }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(type, from: try await ProjectStore.shared.data(at: url))
    }
}
