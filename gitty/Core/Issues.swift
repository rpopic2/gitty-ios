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
    let date: Date
    let text: AttributedString
    let likeCount: Int
}

nonisolated let issuePageSize = 30

/// Where a repository's issues and pull requests come from: one for each forge that has them
/// (`Forge.issues(of:)`). Clones use it too, as Git doesn't know them.
nonisolated protocol IssueService: Sendable {
    /// `issuePageSize` at a time, from page 1: open or not, the latest to change first.
    func issues(page: Int) async throws -> [Issue]
    /// The oldest first.
    func comments(on issue: Issue, page: Int) async throws -> [IssueComment]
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
        struct Item: Decodable {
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
        }
        return try await get([Item].self, "issues", query: "state=all&sort=updated&direction=desc", page: page).map { item in
            let state: Issue.State = if item.pullRequest?.mergedAt != nil {
                .merged
            } else if item.state != "open" {
                .closed
            } else {
                item.draft == true ? .draft : .open
            }
            return Issue(id: item.number, isPullRequest: item.pullRequest != nil, state: state, title: item.title,
                         text: IssueText.styled(item.body ?? ""), author: item.user?.login ?? "ghost", date: item.updatedAt,
                         likeCount: item.reactions?.totalCount ?? 0, commentCount: item.comments, url: item.htmlUrl)
        }
    }

    func comments(on issue: Issue, page: Int) async throws -> [IssueComment] {
        struct Item: Decodable {
            let id: Int
            let body: String?
            let user: User?
            let createdAt: Date
            let reactions: Reactions?
        }
        return try await get([Item].self, "issues/\(issue.id)/comments", query: "", page: page).map {
            IssueComment(id: $0.id, author: $0.user?.login ?? "ghost", date: $0.createdAt,
                         text: IssueText.styled($0.body ?? ""), likeCount: $0.reactions?.totalCount ?? 0)
        }
    }

    /// `nil` for a deleted account, which GitHub shows as "ghost".
    private struct User: Decodable { let login: String }
    private struct Reactions: Decodable { let totalCount: Int }

    private func get<Items: Decodable>(_ type: Items.Type, _ path: String, query: String, page: Int) async throws -> Items {
        let data = try await ProjectStore.shared.api("/repos/\(link.owner)/\(link.repo)/\(path)",
                                                     query: "\(query)&per_page=\(issuePageSize)&page=\(page)")
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(type, from: data)
    }
}

/// Markdown as one text: bold, links and code as such, headings bold, lists with bullets, images as links.
nonisolated enum IssueText {
    static func styled(_ markdown: String) -> AttributedString {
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
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }
}
