import CryptoKit
import Foundation

/// Where a repository is hosted. Only GitHub's are read without a clone (Web projects).
nonisolated enum Forge: String, Codable, Sendable, CaseIterable {
    case github, codeberg

    var host: String {
        switch self {
        case .github: "github.com"
        case .codeberg: "codeberg.org"
        }
    }

    var name: String {
        switch self {
        case .github: "GitHub"
        case .codeberg: "Codeberg"
        }
    }

    /// Its projects can be read without a clone.
    var hasWebAPI: Bool { self == .github }

    /// `www.` or not.
    static func at(host: String) -> Forge? {
        let host = host.lowercased()
        let bare = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        return allCases.first { $0.host == bare }
    }

    func cloneURL(owner: String, repo: String) -> URL? {
        URL(string: "https://\(host)/\(owner)/\(repo).git")
    }

    /// A file's address in gitty, and for a Web project where it downloads from.
    func rawURL(owner: String, repo: String, ref: String, path: String) -> URL? {
        var components = URLComponents()
        components.scheme = "https"
        switch self {
        case .github:
            components.host = "raw.githubusercontent.com"
            components.path = "/" + [owner, repo, ref, path].joined(separator: "/")
        case .codeberg:
            components.host = host
            components.path = "/" + [owner, repo, "raw", ref, path].joined(separator: "/")
        }
        return components.url
    }
}

/// A repository link that opens as a project: `github.com/owner/repo`, optionally with
/// `/tree/<ref>/<folder>`. GitHub's file links and other pages aren't. Another forge's link opens its
/// repository, whatever page it's of.
nonisolated struct RepoLink: Hashable, Codable, Sendable {
    let forge: Forge
    let owner: String
    let repo: String
    /// After `/tree/`: a ref, possibly followed by a folder. Refs can contain slashes, so it's split
    /// only when the tree is fetched.
    let treePath: [String]

    /// `owner/repo` plus anything after `/tree/`, after the forge's host (GitHub's without it).
    var id: String {
        forge == .github ? path : forge.host + "/" + path
    }

    private var path: String {
        ([owner, repo] + (treePath.isEmpty ? [] : ["tree"] + treePath)).joined(separator: "/")
    }

    /// The repository (or folder) on its forge.
    var webURL: URL? {
        var components = URLComponents()
        components.scheme = "https"
        components.host = forge.host
        components.path = "/" + path
        return components.url
    }

    init(forge: Forge = .github, owner: String, repo: String, treePath: [String] = []) {
        self.forge = forge
        self.owner = owner
        self.repo = repo
        self.treePath = treePath
    }

    private enum CodingKeys: String, CodingKey {
        case forge, owner, repo, treePath
    }

    /// Without a forge: GitHub's.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        forge = try container.decodeIfPresent(Forge.self, forKey: .forge) ?? .github
        owner = try container.decode(String.self, forKey: .owner)
        repo = try container.decode(String.self, forKey: .repo)
        treePath = try container.decode([String].self, forKey: .treePath)
    }

    func webURL(ofCommit id: String) -> URL? { page("commit/" + id) }

    func webURL(ofBranch name: String) -> URL? { page((forge == .github ? "tree/" : "src/branch/") + name) }

    /// The picture of whoever commits with it: an image's address, not the API. GitHub has the address
    /// already, with the commit.
    func avatar(ofEmail email: String) -> URL? {
        guard forge == .github, let email = email.addingPercentEncoding(withAllowedCharacters: .alphanumerics)
        else { return nil }
        return URL(string: "https://avatars.githubusercontent.com/u/e?email=\(email)&s=108")
    }

    private func page(_ path: String) -> URL? {
        URL(string: "https://\(forge.host)/\(owner)/\(repo)")?.appending(path: path)
    }

    /// A local folder's is its `origin`'s.
    static func ofProject(_ id: String) -> RepoLink? {
        id.hasPrefix("local/") ? CloneIndex.shared.record(forProject: id)?.origin : typed(id)
    }

    /// `owner/repo`, `github.com/owner/repo`, or a whole link. `nil` for anything else.
    /// - Parameter owner: of just `repo`.
    static func typed(_ text: String, owner: String? = nil) -> RepoLink? {
        var address = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let owner, !address.isEmpty, !address.contains("/") { address = owner + "/" + address }
        let lowered = address.lowercased()
        if lowered.hasPrefix("http://") {
            address = "https://" + address.dropFirst("http://".count)
        } else if !lowered.hasPrefix("https://") {
            let hasHost = Forge.allCases.contains {
                lowered.hasPrefix($0.host + "/") || lowered.hasPrefix("www." + $0.host + "/")
            }
            address = "https://" + (hasHost ? "" : "github.com/") + address
        }
        return URL(string: address).flatMap { RepoLink($0) }
    }

    /// A forge ignores case in names.
    func isSameRepository(as other: RepoLink) -> Bool {
        forge == other.forge && owner.lowercased() == other.owner.lowercased() && repo.lowercased() == other.repo.lowercased()
    }

    /// A Git remote's address, SSH ones too (`git@github.com:owner/repo.git`).
    init?(remote: String) {
        var address = remote
        if !address.contains("://"), let colon = address.firstIndex(of: ":") {
            address = "ssh://\(address[..<colon])/\(address[address.index(after: colon)...])"
        }
        guard let url = URL(string: address), ["https", "ssh"].contains(url.scheme?.lowercased()),
              let host = url.host(), let page = URL(string: "https://\(host)\(url.path())")
        else { return nil }
        self.init(page)
    }

    /// The repository a raw file link is in.
    init?(rawFile url: URL) {
        guard url.host()?.lowercased() == "raw.githubusercontent.com" else { return nil }
        let parts = url.pathComponents.filter { $0 != "/" }  // owner, repo, ref…, path…
        guard parts.count >= 4 else { return nil }
        self.init(owner: parts[0], repo: parts[1])
    }

    init?(_ url: URL) {
        guard url.scheme?.lowercased() == "https", let forge = url.host().flatMap(Forge.at(host:)) else { return nil }
        let parts = url.pathComponents.filter { $0 != "/" }
        guard parts.count >= 2 else { return nil }
        var repo = parts[1]
        if repo.hasSuffix(".git") { repo.removeLast(4) }
        guard !repo.isEmpty else { return nil }
        switch parts.count {
        case 2:
            self.init(forge: forge, owner: parts[0], repo: repo)
        case _ where !forge.hasWebAPI:
            self.init(forge: forge, owner: parts[0], repo: repo)  // any page of it: the repository
        case 3... where parts[2] == "tree" && parts.count >= 4:
            self.init(owner: parts[0], repo: repo, treePath: Array(parts[3...]))
        default:
            return nil  // a file, an issue, a pull request…
        }
    }
}

/// A repository (or a folder of one) on a forge, or a folder on this device.
nonisolated enum ProjectSource: Hashable, Sendable {
    case repository(RepoLink)
    case local(LocalFolder)
}

/// A project, at a ref.
nonisolated struct ProjectInfo: Hashable, Codable, Sendable, Identifiable {
    let source: ProjectSource
    /// The branch, tag or commit, known once the tree has been fetched.
    var ref: String?
    /// The folder the project starts at ("" for the whole repository).
    var folder: String?
    let addedAt: Date

    init(link: RepoLink, ref: String?, folder: String?, addedAt: Date) {
        self.init(source: .repository(link), ref: ref, folder: folder, addedAt: addedAt)
    }

    init(source: ProjectSource, ref: String?, folder: String?, addedAt: Date) {
        self.source = source
        self.ref = ref
        self.folder = folder
        self.addedAt = addedAt
    }

    /// `nil` for a local folder.
    var link: RepoLink? {
        if case .repository(let link) = source { link } else { nil }
    }

    /// Where its issues are: a local folder's `origin` too.
    var forgeLink: RepoLink? { link ?? CloneIndex.shared.record(forProject: id)?.origin }

    /// `nil` when it can only be read from a clone.
    var webLink: RepoLink? {
        link.flatMap { $0.forge.hasWebAPI ? $0 : nil }
    }

    var localFolder: LocalFolder? {
        if case .local(let folder) = source { folder } else { nil }
    }

    var id: String {
        switch source {
        case .repository(let link): link.id
        case .local(let folder): "local/" + folder.id.uuidString.lowercased()
        }
    }

    /// `allang`, or `allang/alc` for a folder.
    var title: String {
        switch source {
        case .local(let local):
            return local.name
        case .repository(let link):
            guard let folder, !folder.isEmpty else { return link.repo }
            return link.repo + "/" + folder
        }
    }

    /// The owner, or that it's on this device, and the branch.
    var subtitle: String {
        let place = switch source {
        case .repository(let link): link.owner
        case .local: String(localized: "On This Device")
        }
        return [place, ref].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    var webURL: URL? { link?.webURL }

    /// A file's address, by its path in the repository. A repository's needs `ref`; a local folder's is
    /// a `gitty-local://` one.
    func rawURL(for path: String) -> URL? {
        switch source {
        case .local(let local):
            var components = URLComponents()
            components.scheme = LocalFolderAccess.scheme
            components.host = local.id.uuidString.lowercased()
            components.path = "/" + path
            return components.url
        case .repository(let link):
            guard let ref else { return nil }
            return link.forge.rawURL(owner: link.owner, repo: link.repo, ref: ref, path: path)
        }
    }

    /// How its files' addresses start, on every branch.
    var filesPrefix: String? {
        guard let link else { return rawURL(for: "")?.absoluteString }
        return link.forge.rawURL(owner: link.owner, repo: link.repo, ref: "", path: "")
            .map { String($0.absoluteString.dropLast()) }  // the empty ref's slash
    }

    // GitHub projects are saved as `link`, as they always were.
    private enum CodingKeys: String, CodingKey {
        case link, local, ref, folder, addedAt
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let local = try container.decodeIfPresent(LocalFolder.self, forKey: .local) {
            source = .local(local)
        } else {
            source = .repository(try container.decode(RepoLink.self, forKey: .link))
        }
        ref = try container.decodeIfPresent(String.self, forKey: .ref)
        folder = try container.decodeIfPresent(String.self, forKey: .folder)
        addedAt = try container.decode(Date.self, forKey: .addedAt)
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch source {
        case .repository(let link): try container.encode(link, forKey: .link)
        case .local(let local): try container.encode(local, forKey: .local)
        }
        try container.encodeIfPresent(ref, forKey: .ref)
        try container.encodeIfPresent(folder, forKey: .folder)
        try container.encode(addedAt, forKey: .addedAt)
    }
}

/// A repository's files.
nonisolated struct ProjectTree: Codable, Sendable {
    nonisolated struct Entry: Codable, Sendable, Hashable {
        enum Kind: String, Codable, Sendable {
            case file = "blob", folder = "tree", submodule = "commit"
        }
        let path: String
        let kind: Kind
        /// Git's hash of the file.
        let sha: String
        let size: Int?

        var name: String { path.split(separator: "/").last.map(String.init) ?? path }
    }

    let entries: [Entry]
    /// GitHub cuts very large trees short (about 100k entries).
    let truncated: Bool
    let etag: String?
    let fetchedAt: Date

    nonisolated struct Directory: Sendable, Identifiable {
        /// Relative to the project's folder.
        let path: String
        let files: [Entry]

        var id: String { path }
    }

    /// The files inside `folder` that the filter lets through, by directory: the top first, then in
    /// path order. In each, files with symbols come first, then the others, A–Z.
    func directories(under folder: String, matching filter: FileFilter = .none) -> [Directory] {
        let prefix = folder.isEmpty ? "" : folder + "/"
        var groups: [String: [Entry]] = [:]
        for entry in entries where entry.kind == .file && entry.path.hasPrefix(prefix) {
            let relative = entry.path.dropFirst(prefix.count)
            guard filter.matches(String(relative)) else { continue }
            let directory = relative.lastIndex(of: "/").map { String(relative[..<$0]) } ?? ""
            groups[directory, default: []].append(entry)
        }
        return groups.keys.sorted(by: Self.isDirectoryBefore).map { path in
            Directory(path: path, files: (groups[path] ?? []).sorted(by: Self.isFileBefore))
        }
    }

    /// At any depth.
    func files(under folder: String, matching filter: FileFilter = .none) -> [Entry] {
        let prefix = folder.isEmpty ? "" : folder + "/"
        return entries.filter {
            $0.kind == .file && $0.path.hasPrefix(prefix)
                && filter.matches(String($0.path.dropFirst(prefix.count)))
        }
    }

    static func isCode(_ entry: Entry) -> Bool {
        let ext = (entry.name as NSString).pathExtension
        return SymbolLanguage.extensionHasSymbols(ext)
    }

    /// By path components, so subdirectories follow their directory directly.
    private static func isDirectoryBefore(_ lhs: String, _ rhs: String) -> Bool {
        let left = lhs.split(separator: "/"), right = rhs.split(separator: "/")
        for (a, b) in zip(left, right) where a != b {
            return a.localizedStandardCompare(b) == .orderedAscending
        }
        return left.count < right.count
    }

    private static func isFileBefore(_ lhs: Entry, _ rhs: Entry) -> Bool {
        let left = isCode(lhs), right = isCode(rhs)
        if left != right { return left }
        return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
    }
}

nonisolated enum ProjectError: LocalizedError, Equatable {
    case notFound
    case rateLimited
    /// With what the server says about it.
    case badStatus(Int, String)
    case unknownProject
    case signedOut

    var errorDescription: String? {
        switch self {
        case .notFound: "This repository, branch or folder couldn't be found. If it's private on GitHub, check your sign-in in Settings."
        case .rateLimited: "The server's limit on requests was reached. Try again in a while."
        case .badStatus(let code, let reason): "The server responded with status \(code). \(reason)"
        case .unknownProject: "This project is no longer in the list."
        case .signedOut: "Sign in to GitHub in Settings first."
        }
    }
}

nonisolated struct ProjectRefs: Codable, Equatable, Sendable {
    let branches: [String]
    let tags: [String]
    /// The remote's `HEAD`, when Git listed them.
    var defaultBranch: String? = nil
    /// When the remote listed them.
    var commits: [String: String]? = nil
}

/// Projects and their file lists. A list is fetched when a project is added, and again only when asked
/// (a conditional request).
actor ProjectStore {
    static let shared = ProjectStore()

    static let defaultDirectory: URL = URL.applicationSupportDirectory
        .appending(path: "Projects", directoryHint: .isDirectory)

    private let directory: URL
    private let session: URLSession
    /// For private repositories, and a higher request limit.
    private let authorizer: (any RequestAuthorizer)?

    init(directory: URL = ProjectStore.defaultDirectory,
         configuration: URLSessionConfiguration = .ephemeral,
         authorizer: (any RequestAuthorizer)? = GitHubAuth.shared) {
        self.directory = directory
        self.authorizer = authorizer
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 30
        self.session = URLSession(configuration: configuration, delegate: Usage.shared, delegateQueue: nil)
    }

    // MARK: Projects

    /// In the sidebar's order.
    func projects() -> [ProjectInfo] {
        loadIndex()
    }

    /// Any not in `ids` (added meanwhile) stay last.
    func setOrder(_ ids: [String]) {
        let index = loadIndex()
        let byID = Dictionary(index.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let listed = Set(ids)
        saveIndex(ids.compactMap { byID[$0] } + index.filter { !listed.contains($0.id) })
    }

    func project(id: String) -> ProjectInfo? {
        loadIndex().first { $0.id == id }
    }

    /// Only once it's found: a Web project with its file list, another as Git answers.
    func add(_ link: RepoLink) async throws -> ProjectInfo {
        if let existing = project(id: link.id) { return existing }
        var project = ProjectInfo(link: link, ref: nil, folder: nil, addedAt: .now)
        if link.forge.hasWebAPI {
            let (ref, folder, tree) = try await firstTree(of: link)
            project.ref = ref
            project.folder = folder
            saveTree(tree, for: link.id)
        } else if let remote = link.forge.cloneURL(owner: link.owner, repo: link.repo) {
            let refs = remote.appending(path: "info/refs")
                .appending(queryItems: [URLQueryItem(name: "service", value: "git-upload-pack")])
            let (data, response) = try await session.data(from: refs)
            try check(response, data)
        }
        saveIndex(loadIndex().filter { $0.id != link.id } + [project])
        return project
    }

    func add(local folder: LocalFolder) -> ProjectInfo {
        var index = loadIndex()
        let project = ProjectInfo(source: .local(folder), ref: nil, folder: "", addedAt: .now)
        index.append(project)
        saveIndex(index)
        return project
    }

    func remove(id: String) {
        trees[id] = nil
        refsCache[id] = nil
        saveIndex(loadIndex().filter { $0.id != id })
        try? FileManager.default.removeItem(at: treeURL(for: id))
    }

    // MARK: Trees

    /// Fetched only if there's none saved (or `refresh`).
    func tree(for id: String, refresh: Bool = false) async throws -> (ProjectInfo, ProjectTree) {
        guard var project = project(id: id) else { throw ProjectError.unknownProject }
        // A local folder, or no Web API: listed as it is now, not saved.
        guard let link = project.webLink else {
            if !refresh, let tree = trees[id] { return (project, tree) }
            // Not cloned yet: no files until it is.
            if project.link != nil, await CloneStore.shared.record(forProject: id) == nil {
                return (project, ProjectTree(entries: [], truncated: false, etag: nil, fetchedAt: .now))
            }
            let tree = try await CloneStore.shared.tree(projectID: id)
            // `nil` for a plain folder, or HEAD detached.
            let branch = await CloneStore.shared.record(forProject: id)?.ref.name
            let shown = branch?.isEmpty == false ? branch : nil
            if project.ref != shown {
                project.ref = shown
                update(project)
            }
            trees[id] = tree
            return (project, tree)
        }
        let saved = savedTree(for: id)
        if let saved, !refresh { return (project, saved) }

        if let clone = await CloneStore.shared.record(forProject: id) {
            let tree = try await CloneStore.shared.tree(projectID: id)
            project.ref = clone.ref.name
            update(project)
            saveTree(tree, for: id)
            return (project, tree)
        }

        // `nil`: unchanged (304), only when there's a saved tree.
        guard let ref = project.ref, let tree = try await fetchTree(link, ref: ref, etag: saved?.etag) ?? saved else {
            throw ProjectError.notFound
        }
        saveTree(tree, for: id)
        return (project, tree)
    }

    /// With the ref (they can contain slashes) and the folder its link means.
    private func firstTree(of link: RepoLink) async throws -> (ref: String, folder: String, tree: ProjectTree) {
        for (ref, folder) in try await refCandidates(for: link) {
            do {
                guard let tree = try await fetchTree(link, ref: ref, etag: nil) else { continue }
                if !folder.isEmpty, !tree.entries.contains(where: { $0.path == folder && $0.kind == .folder }) {
                    continue  // that split didn't name a real folder
                }
                return (ref, folder, tree)
            } catch ProjectError.notFound {
                continue  // try the next way of splitting ref and folder
            }
        }
        throw ProjectError.notFound
    }

    // MARK: Branches and tags

    /// Fetched once per run (or on `refresh`).
    func refs(for id: String, refresh: Bool = false) async throws -> ProjectRefs {
        guard let project = project(id: id) else { throw ProjectError.unknownProject }
        if !refresh, let known = refsCache[id] { return known }
        // A local folder's own, read again; a clone's as Git listed them.
        guard let link = project.webLink, let remote = link.forge.cloneURL(owner: link.owner, repo: link.repo) else {
            try await CloneStore.shared.refreshLocal(projectID: id)
            return await CloneStore.shared.record(forProject: id)?.remoteRefs ?? ProjectRefs(branches: [], tags: [])
        }
        // Over Git: GitHub doesn't count it as a request.
        let refs = try await RemoteCommits.refs(of: remote, token: GitHubAuth.shared.token())
        refsCache[id] = refs
        return refs
    }

    private var refsCache: [String: ProjectRefs] = [:]

    /// Moves the project to another branch or tag: its files' addresses change with it.
    func setRef(_ ref: String, for id: String) async throws -> (ProjectInfo, ProjectTree) {
        guard var project = project(id: id) else { throw ProjectError.unknownProject }
        guard let link = project.webLink else { throw ProjectError.notFound }  // a clone checks out instead
        guard let tree = try await fetchTree(link, ref: ref, etag: nil) else { throw ProjectError.notFound }
        project.ref = ref
        update(project)
        saveTree(tree, for: id)
        return (project, tree)
    }

    /// With its file list from the clone: no network.
    func setRef(_ ref: String, for id: String, tree: ProjectTree) throws -> (ProjectInfo, ProjectTree) {
        guard var project = project(id: id) else { throw ProjectError.unknownProject }
        project.ref = ref
        update(project)
        if project.webLink == nil { trees[id] = tree } else { saveTree(tree, for: id) }
        return (project, tree)
    }

    /// (ref, folder) pairs, most likely first.
    private func refCandidates(for link: RepoLink) async throws -> [(String, String)] {
        guard !link.treePath.isEmpty else {
            return [(try await defaultBranch(of: link), "")]
        }
        let parts = link.treePath
        return (1...min(parts.count, 4)).map { count in
            (parts[..<count].joined(separator: "/"), parts[count...].joined(separator: "/"))
        }
    }

    private func defaultBranch(of link: RepoLink) async throws -> String {
        nonisolated struct Repository: Decodable { let default_branch: String }
        let (data, response) = try await get(path: "/repos/\(link.owner)/\(link.repo)", etag: nil)
        try check(response, data)
        return try JSONDecoder().decode(Repository.self, from: data).default_branch
    }

    /// `nil`: unchanged (HTTP 304).
    private func fetchTree(_ link: RepoLink, ref: String, etag: String?) async throws -> ProjectTree? {
        nonisolated struct Response: Decodable {
            nonisolated struct Item: Decodable { let path: String; let type: String; let sha: String; let size: Int? }
            let tree: [Item]
            let truncated: Bool
        }
        let encodedRef = ref.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? ref
        let (data, response) = try await get(
            path: "/repos/\(link.owner)/\(link.repo)/git/trees/\(encodedRef)", query: "recursive=1", etag: etag)
        if (response as? HTTPURLResponse)?.statusCode == 304 { return nil }
        try check(response, data)
        let decoded = try JSONDecoder().decode(Response.self, from: data)
        let entries = decoded.tree.compactMap { item in
            ProjectTree.Entry.Kind(rawValue: item.type).map {
                ProjectTree.Entry(path: item.path, kind: $0, sha: item.sha, size: item.size)
            }
        }
        return ProjectTree(entries: entries, truncated: decoded.truncated,
                           etag: (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "ETag"),
                           fetchedAt: .now)
    }

    /// For `GitHubHistory`.
    func api(_ path: String, query: String? = nil, accept: String = jsonType) async throws -> Data {
        // Not another type's: an image's address in it expires.
        let key = accept == Self.jsonType ? "\(path)?\(query ?? "")" as NSString : nil
        let last = key.flatMap { answers.object(forKey: $0) }
        let (data, response) = try await get(path: path, query: query, accept: accept, etag: last?.etag)
        let http = response as? HTTPURLResponse
        if let last, http?.statusCode == 304 { return last.data }
        try check(response, data)
        if let key, let etag = http?.value(forHTTPHeaderField: "ETag") {
            answers.setObject(Answer(etag: etag, data: data), forKey: key)
        }
        return data
    }

    /// GitHub's last ones: asked again, one that hasn't changed isn't counted as a request.
    private let answers = NSCache<NSString, Answer>()

    private nonisolated final class Answer {
        let etag: String
        let data: Data

        init(etag: String, data: Data) {
            self.etag = etag
            self.data = data
        }
    }

    /// Any address. Signed in only for GitHub's own.
    func data(at url: URL) async throws -> Data {
        let (data, response) = try await fetch(URLRequest(url: url), url: url)
        try check(response, data)
        return data
    }

    nonisolated static let jsonType = "application/vnd.github+json"

    /// Changes something on GitHub.
    /// - Returns: its answer, and whether it's something new.
    func send(_ method: String, _ path: String, body: [String: String]? = nil) async throws -> (data: Data, isNew: Bool) {
        let (data, response) = try await get(path: path, etag: nil, method: method,
                                             body: try body.map { try JSONEncoder().encode($0) })
        let status = (response as? HTTPURLResponse)?.statusCode
        if status == 401 { throw ProjectError.signedOut }
        if let http = response as? HTTPURLResponse, [409, 422].contains(http.statusCode) { throw refusal(http, data) }
        try check(response, data)
        return (data, status == 201)
    }

    private func get(path: String, query: String? = nil, accept: String = jsonType, etag: String?, method: String = "GET",
                     body: Data? = nil) async throws -> (Data, URLResponse) {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "api.github.com"
        components.percentEncodedPath = path
        components.percentEncodedQuery = query
        guard let url = components.url else { throw ProjectError.notFound }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpBody = body
        request.setValue(accept, forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        if let etag { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }
        return try await fetch(request, url: url)
    }

    private func fetch(_ request: URLRequest, url: URL) async throws -> (Data, URLResponse) {
        guard let authorization = await authorizer?.authorization(for: url) else {
            return try await session.data(for: request)
        }
        var signedIn = request
        signedIn.setValue(authorization, forHTTPHeaderField: "Authorization")
        let (data, response) = try await session.data(for: signedIn)
        guard (response as? HTTPURLResponse)?.statusCode == 401 else { return (data, response) }
        // Revoked or expired: ask again without it (public repositories still work).
        await authorizer?.tokenRejected()
        return try await session.data(for: request)
    }

    private func check(_ response: URLResponse, _ data: Data) throws {
        guard let http = response as? HTTPURLResponse else { throw ProjectError.badStatus(0, "") }
        switch http.statusCode {
        case 200, 201, 204: return
        case 401, 404, 409, 422: throw ProjectError.notFound  // 409: empty repository
        case 429: throw ProjectError.rateLimited
        case 403 where http.value(forHTTPHeaderField: "x-ratelimit-remaining") == "0":
            throw ProjectError.rateLimited
        default: throw refusal(http, data)
        }
    }

    /// With the server's reason.
    private func refusal(_ http: HTTPURLResponse, _ data: Data) -> ProjectError {
        nonisolated struct Reason: Decodable { let message: String }
        var reason = (try? JSONDecoder().decode(Reason.self, from: data))?.message ?? ""
        // What the token would have to be allowed.
        if let needed = http.value(forHTTPHeaderField: "X-Accepted-GitHub-Permissions") { reason += " (needs \(needed))" }
        return .badStatus(http.statusCode, reason)
    }

    // MARK: Disk

    private var indexURL: URL { directory.appending(path: "project-list.json") }
    /// From before projects could be reordered: oldest first.
    private var oldIndexURL: URL { directory.appending(path: "projects.json") }

    private func treeURL(for id: String) -> URL {
        let digest = SHA256.hash(data: Data(id.utf8))
        return directory.appending(path: digest.map { String(format: "%02x", $0) }.joined() + ".tree.json")
    }

    private func loadIndex() -> [ProjectInfo] {
        if let data = try? Data(contentsOf: indexURL) {
            return (try? JSONDecoder().decode([ProjectInfo].self, from: data)) ?? []
        }
        guard let data = try? Data(contentsOf: oldIndexURL),
              let old = try? JSONDecoder().decode([ProjectInfo].self, from: data)
        else { return [] }
        return old.sorted { $0.addedAt > $1.addedAt }
    }

    private func saveIndex(_ index: [ProjectInfo]) {
        ensureDirectory()
        guard let data = try? JSONEncoder().encode(index),
              (try? data.write(to: indexURL, options: .atomic)) != nil
        else { return }
        try? FileManager.default.removeItem(at: oldIndexURL)
        Task { @MainActor in ProjectListVersion.shared.bump() }
    }

    private func update(_ project: ProjectInfo) {
        saveIndex(loadIndex().map { $0.id == project.id ? project : $0 })
    }

    /// A big one takes a moment to decode.
    private var trees: [String: ProjectTree] = [:]

    private func savedTree(for id: String) -> ProjectTree? {
        if let tree = trees[id] { return tree }
        guard let data = try? Data(contentsOf: treeURL(for: id)),
              let tree = try? JSONDecoder().decode(ProjectTree.self, from: data)
        else { return nil }
        trees[id] = tree
        return tree
    }

    private func saveTree(_ tree: ProjectTree, for id: String) {
        trees[id] = tree
        ensureDirectory()
        if let data = try? JSONEncoder().encode(tree) { try? data.write(to: treeURL(for: id), options: .atomic) }
    }

    private func ensureDirectory() {
        guard !FileManager.default.fileExists(atPath: directory.path) else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var directory = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true  // can be fetched again
        try? directory.setResourceValues(values)
    }
}

/// Goes up each time the project list is saved, so the sidebar reads it again only then.
@MainActor @Observable
final class ProjectListVersion {
    static let shared = ProjectListVersion()
    private(set) var value = 0

    func bump() { value += 1 }
}
