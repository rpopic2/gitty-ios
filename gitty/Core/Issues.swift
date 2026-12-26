import Foundation

/// An issue or a pull request.
nonisolated struct Issue: Identifiable, Sendable {
    enum State: Sendable { case open, draft, merged, closed }

    /// Its number, unique in the repository.
    let id: Int
    let isPullRequest: Bool
    let state: State
    let title: String
    let text: AttributedString
    let author: String
    let avatar: URL?
    /// When it last changed: the lists are in this order.
    let date: Date
    /// Of any reaction.
    let likeCount: Int
    let commentCount: Int
    let url: URL
}

nonisolated struct IssueComment: Identifiable, Sendable {
    let id: Int
    let author: String
    let avatar: URL?
    let date: Date
    let text: AttributedString
    let likeCount: Int
}

nonisolated let issuePageSize = 30

/// Why an old issue is worth another look.
nonisolated enum IssueSuggestion: CaseIterable, Sendable {
    /// Open, and the longest without a change.
    case forgotten
    /// The most comments.
    case discussed
}

/// Where a repository's issues and pull requests come from: one for each forge that has them
/// (`Forge.issues(of:)`). Clones use it too, as Git doesn't know them.
nonisolated protocol IssueService: Sendable {
    /// `issuePageSize` at a time, from page 1: open or not, the latest to change first.
    func issues(page: Int) async throws -> [Issue]
    func issue(_ id: Int) async throws -> Issue
    /// One page, the best first.
    func issues(_ suggestion: IssueSuggestion) async throws -> [Issue]
    /// The oldest first.
    func comments(on id: Int, page: Int) async throws -> [IssueComment]
}

nonisolated extension Forge {
    func issues(of link: RepoLink) -> (any IssueService)? {
        switch self {
        case .github: GitHubIssues(link: link)
        case .codeberg: nil
        }
    }
}

nonisolated struct GitHubIssues: IssueService {
    let link: RepoLink

    func issues(page: Int) async throws -> [Issue] {
        try await get([Item].self, "issues", query: "state=all&sort=updated&direction=desc&" + paging(page)).map { $0.issue(in: link) }
    }

    func issue(_ id: Int) async throws -> Issue {
        try await get(Item.self, "issues/\(id)").issue(in: link)
    }

    func issues(_ suggestion: IssueSuggestion) async throws -> [Issue] {
        let query = switch suggestion {
        case .forgotten: "state=open&sort=updated&direction=asc&"
        case .discussed: "state=all&sort=comments&direction=desc&"
        }
        let found = try await get([Item].self, "issues", query: query + paging(1)).map { $0.issue(in: link) }
        return switch suggestion {
        case .forgotten: found.filter { $0.date < .now.addingTimeInterval(-30 * 24 * 60 * 60) }
        case .discussed: found.filter { $0.commentCount > 2 }
        }
    }

    func comments(on id: Int, page: Int) async throws -> [IssueComment] {
        struct Comment: Decodable {
            let id: Int
            let body: String?
            let user: User?
            let createdAt: Date
            let reactions: Reactions?
        }
        return try await get([Comment].self, "issues/\(id)/comments", query: paging(page)).map {
            IssueComment(id: $0.id, author: $0.user?.login ?? "ghost", avatar: $0.user?.avatarUrl, date: $0.createdAt,
                         text: IssueText.styled($0.body ?? "", in: link), likeCount: $0.reactions?.totalCount ?? 0)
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
        let updatedAt: Date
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
                         text: IssueText.styled(body ?? "", in: link), author: user?.login ?? "ghost", avatar: user?.avatarUrl, date: updatedAt,
                         likeCount: reactions?.totalCount ?? 0, commentCount: comments, url: htmlUrl)
        }
    }

    /// `nil` for a deleted account, which GitHub shows as "ghost".
    private struct User: Decodable {
        let login: String
        let avatarUrl: URL?
    }
    private struct Reactions: Decodable { let totalCount: Int }

    private func paging(_ page: Int) -> String { "per_page=\(issuePageSize)&page=\(page)" }

    private func get<Answer: Decodable>(_ type: Answer.Type, _ path: String, query: String? = nil) async throws -> Answer {
        let data = try await ProjectStore.shared.api("/repos/\(link.owner)/\(link.repo)/\(path)", query: query)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(type, from: data)
    }
}

/// Markdown as one text: bold, links and code as such, headings bold, lists with bullets, images as links.
nonisolated enum IssueText {
    static func styled(_ markdown: String, in link: RepoLink) -> AttributedString {
        var text = markdown.replacingOccurrences(of: "\r\n", with: "\n")
        for (pattern, replacement) in [
            (#"(?s)<!--.*?-->"#, ""),  // a template's instructions
            (#"!\[([^\]]*)\]\(([^)\s]+)[^)]*\)"#, "[Image: $1]($2)"),
            (#"<img[^>]*?src="([^"]+)"[^>]*>"#, "[Image]($1)"),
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
