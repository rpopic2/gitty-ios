import Foundation

/// A Web project's history, from GitHub's API: what `CloneStore` reads from a clone, for a
/// project that has none. A branch's or a file's commits, a commit's files and their patches,
/// and two sides compared. Kept for the run; pull to refresh (`forget`) asks again. Only for a
/// project with no clone: a cloned one (or a folder on this device) reads its own, offline.
actor GitHubHistory {
    static let shared = GitHubHistory()

    /// GitHub's page size, at most.
    private static let pageSize = 100

    /// A list's commits fetched so far (by project, ref and path), and the lists that ended.
    private var lists: [String: [GitCommit]] = [:]
    private var ended: Set<String> = []
    /// A commit's, and a comparison's (`before..after`), files and patches.
    private var files: [String: [ChangedFile]] = [:]
    private var commits: [String: GitCommit] = [:]

    private nonisolated struct ChangedFile: Sendable {
        let change: GitChange
        /// `nil`: GitHub gives none (a binary file, or a very big change).
        let patch: String?
    }

    /// Asked again next time: pull to refresh.
    func forget(projectID: String) {
        let prefix = projectID + "|"
        lists = lists.filter { !$0.key.hasPrefix(prefix) }
        ended = ended.filter { !$0.hasPrefix(prefix) }
        files = files.filter { !$0.key.hasPrefix(prefix) }
        commits = commits.filter { !$0.key.hasPrefix(prefix) }
    }

    // MARK: Commits

    /// The project's branch or tag's commits, newest first; with `path`, those that changed it.
    func log(projectID: String, path: String? = nil, limit: Int) async throws -> GitFileHistory {
        let (link, ref) = try await repository(projectID)
        let key = projectID + "|" + ref + "|" + (path ?? "")
        var listed = lists[key] ?? []
        while listed.count < limit, !ended.contains(key) {
            var query = "per_page=\(Self.pageSize)&page=\(listed.count / Self.pageSize + 1)&sha=\(Self.queryValue(ref))"
            if let path { query += "&path=" + Self.queryValue(path) }
            let items = try await decode([Item].self, path: "/repos/\(link.owner)/\(link.repo)/commits", query: query)
            listed += items.map(\.commit)
            if items.count < Self.pageSize { ended.insert(key) }
        }
        lists[key] = listed
        return GitFileHistory(commits: Array(listed.prefix(limit)),
                              hasMoreHere: listed.count > limit || !ended.contains(key))
    }

    /// A commit (by hash, or a branch or tag's latest).
    func commit(projectID: String, id: String) async throws -> GitCommit {
        try await detail(projectID: projectID, id: id).commit
    }

    func changes(projectID: String, commit: String) async throws -> [GitChange] {
        try await detail(projectID: projectID, id: commit).files.map(\.change)
    }

    func patch(projectID: String, commit: String, path: String) async throws -> String {
        Self.patch(of: path, in: try await detail(projectID: projectID, id: commit).files)
    }

    private func detail(projectID: String, id: String) async throws -> (commit: GitCommit, files: [ChangedFile]) {
        let key = projectID + "|" + id
        if let commit = commits[key], let files = files[key] { return (commit, files) }
        let (link, _) = try await repository(projectID)
        let item = try await decode(Item.self, path: "/repos/\(link.owner)/\(link.repo)/commits/\(Self.pathSegment(id))")
        let changed = (item.files ?? []).map(Self.changedFile)
        // By its hash too: a branch's name moves on.
        for name in [key, projectID + "|" + item.sha] {
            commits[name] = item.commit
            files[name] = changed
        }
        return (item.commit, changed)
    }

    // MARK: Comparing

    /// Two sides compared on GitHub (`base...head`, or `base..head` for `.direct`). The checkout
    /// is the project's branch or tag.
    func compare(_ comparison: GitComparison, projectID: String) async throws -> ResolvedComparison {
        nonisolated struct Response: Decodable {
            let base_commit: Item
            let merge_base_commit: Item
            let commits: [Item]
            let total_commits: Int
            let files: [Item.File]?
        }
        let (link, ref) = try await repository(projectID)
        func name(_ side: GitSide) -> String {
            switch side {
            case .branch(let name), .tag(let name), .commit(let name): name
            case .checkedOut: ref
            }
        }
        let separator = comparison.mode == .sinceSplit ? "..." : ".."
        let basehead = Self.pathSegment(name(comparison.base)) + separator + Self.pathSegment(name(comparison.head))
        let response = try await decode(Response.self, path: "/repos/\(link.owner)/\(link.repo)/compare/\(basehead)")
        let after = try await commit(projectID: projectID, id: name(comparison.head))
        let before = comparison.mode == .sinceSplit ? response.merge_base_commit.sha : response.base_commit.sha
        files[Self.key(projectID, before, after.id)] = (response.files ?? []).map(Self.changedFile)
        let listed = response.commits.reversed().map(\.commit)  // GitHub's are oldest first
        return ResolvedComparison(comparison: comparison, before: before, after: after.id, afterCommit: after,
                                  commits: listed, hasMoreCommits: response.total_commits > listed.count)
    }

    /// The files that differ from one commit to another (as `compare` found them).
    func changes(projectID: String, from before: String, to after: String) async throws -> [GitChange] {
        try await compared(projectID, before, after).map(\.change)
    }

    func patch(projectID: String, from before: String, to after: String, path: String) async throws -> String {
        Self.patch(of: path, in: try await compared(projectID, before, after))
    }

    /// `before` is where `after` split off, or a side compared directly (then `compare` has
    /// already kept it).
    private func compared(_ projectID: String, _ before: String, _ after: String) async throws -> [ChangedFile] {
        let key = Self.key(projectID, before, after)
        if let known = files[key] { return known }
        nonisolated struct Response: Decodable { let files: [Item.File]? }
        let (link, _) = try await repository(projectID)
        let basehead = Self.pathSegment(before) + "..." + Self.pathSegment(after)
        let changed = (try await decode(Response.self, path: "/repos/\(link.owner)/\(link.repo)/compare/\(basehead)")
            .files ?? []).map(Self.changedFile)
        files[key] = changed
        return changed
    }

    // MARK: GitHub

    /// A commit as GitHub lists it; with its files, for one commit.
    private nonisolated struct Item: Decodable {
        nonisolated struct Inner: Decodable {
            nonisolated struct Person: Decodable { let name: String?; let email: String?; let date: Date? }
            let message: String
            let author: Person?
        }

        nonisolated struct File: Decodable {
            let filename: String
            let status: String
            let previous_filename: String?
            let patch: String?
        }

        let sha: String
        let inner: Inner
        let files: [File]?

        enum CodingKeys: String, CodingKey {
            case sha, inner = "commit", files
        }

        var commit: GitCommit {
            GitCommit(id: sha, summary: String(inner.message.prefix { $0 != "\n" }), message: inner.message,
                      author: inner.author?.name ?? "", email: inner.author?.email ?? "",
                      date: inner.author?.date ?? .distantPast)
        }
    }

    /// Its repository, and the branch or tag it's on (`HEAD`, the default branch, until known).
    private func repository(_ projectID: String) async throws -> (RepoLink, String) {
        guard let project = await ProjectStore.shared.project(id: projectID), let link = project.webLink else {
            throw CloneError.notCloned
        }
        return (link, project.ref ?? "HEAD")
    }

    private func decode<Value: Decodable>(_ type: Value.Type, path: String, query: String? = nil) async throws -> Value {
        let data = try await ProjectStore.shared.api(path, query: query)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(type, from: data)
    }

    private static func changedFile(_ file: Item.File) -> ChangedFile {
        let kind: GitChange.Kind = switch file.status {
        case "added": .added
        case "removed": .deleted
        case "renamed": .renamed
        case "copied": .copied
        case "changed": .typeChanged
        default: .modified
        }
        return ChangedFile(change: GitChange(path: file.filename, oldPath: file.previous_filename, kind: kind),
                           patch: file.patch)
    }

    /// As `git diff` gives it from its first hunk (what `UnifiedDiff` reads); a note when GitHub
    /// has none.
    private static func patch(of path: String, in files: [ChangedFile]) -> String {
        guard let file = files.first(where: { $0.change.path == path }) else { return "" }
        return file.patch ?? "Binary files differ, or the change is too big to show"
    }

    private static func key(_ projectID: String, _ before: String, _ after: String) -> String {
        projectID + "|" + before + ".." + after
    }

    /// A ref or hash in the path (a branch's slashes kept).
    private static func pathSegment(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? text
    }

    private static func queryValue(_ text: String) -> String {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&+=?#")
        return text.addingPercentEncoding(withAllowedCharacters: allowed) ?? text
    }
}
