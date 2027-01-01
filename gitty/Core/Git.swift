import Foundation
import libgit2

/// A thin layer over libgit2. Calls block while it works, so make them off the main thread, one task at
/// a time per `GitRepository` (`CloneStore` does).

nonisolated struct GitError: LocalizedError, Equatable, Sendable {
    let message: String
    let code: Int32

    var errorDescription: String? { message }

    var isAuthentication: Bool { code == GIT_EAUTH.rawValue }
}

nonisolated enum GitRef: Hashable, Codable, Sendable {
    case branch(String)
    case tag(String)

    var name: String {
        switch self {
        case .branch(let name), .tag(let name): name
        }
    }

    fileprivate var refspec: String {
        switch self {
        case .branch(let name): "+refs/heads/\(name):refs/remotes/origin/\(name)"
        case .tag(let name): "+refs/tags/\(name):refs/tags/\(name)"
        }
    }

    /// Where the clone keeps it.
    fileprivate var localReference: String {
        switch self {
        case .branch(let name): "refs/remotes/origin/\(name)"
        case .tag(let name): "refs/tags/\(name)"
        }
    }
}

nonisolated struct GitCommit: Identifiable, Hashable, Codable, Sendable {
    let id: String
    let summary: String
    let message: String
    let author: String
    let email: String
    let date: Date
    /// The oldest commit downloaded: what it changed isn't known (its parent isn't here).
    var isBoundary = false
    /// Its changes are those of the commits it brings in.
    var isMerge = false

    var shortID: String { String(id.prefix(7)) }
}

nonisolated struct GitChange: Identifiable, Hashable, Sendable {
    enum Kind: String, Codable, Sendable {
        case added, deleted, modified, renamed, copied, typeChanged
    }

    /// Before the commit, for a deleted file.
    let path: String
    /// The path before, when it was renamed or copied.
    let oldPath: String?
    let kind: Kind

    var id: String { path }
}

nonisolated struct GitBlameHunk: Equatable, Sendable {
    /// 1-based.
    let startLine: Int
    let lineCount: Int
    let commitID: String
    let author: String
    let date: Date
    /// Traced to the oldest commit downloaded: it may be older.
    let isBoundary: Bool
    /// Its line and path in that commit's version of the file.
    var originalStartLine: Int? = nil
    var originalPath: String? = nil

    var lines: ClosedRange<Int> { startLine...(startLine + max(lineCount, 1) - 1) }
}

nonisolated struct GitFileHistory: Sendable {
    let commits: [GitCommit]
    /// There's more in the clone.
    var hasMoreHere = false
    /// Older ones have to be fetched.
    var reachedDownloadedStart = false
}

nonisolated final class GitRepository {
    private let pointer: OpaquePointer

    private init(pointer: OpaquePointer) {
        self.pointer = pointer
    }

    deinit {
        git_repository_free(pointer)
    }

    convenience init(at directory: URL) throws {
        Git.start()
        var repository: OpaquePointer?
        try Git.check(git_repository_open(&repository, directory.path))
        self.init(pointer: repository!)
    }

    /// An empty repository, ready for `fetch`. (libgit2's own clone would fetch every branch.)
    static func create(at directory: URL, remote: URL) throws -> GitRepository {
        Git.start()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var repository: OpaquePointer?
        try Git.check(git_repository_init(&repository, directory.path, 0))
        let created = GitRepository(pointer: repository!)
        var origin: OpaquePointer?
        try Git.check(git_remote_create_with_fetchspec(&origin, created.pointer, "origin", remote.absoluteString,
                                                       "+refs/heads/*:refs/remotes/origin/*"))
        git_remote_free(origin)
        return created
    }

    func add(pack: Data) throws {
        var indexer: OpaquePointer?
        try Git.check(git_indexer_new(&indexer, String(cString: git_repository_path(pointer)) + "objects/pack", 0, nil, nil))
        defer { git_indexer_free(indexer) }
        var progress = git_indexer_progress()
        try pack.withUnsafeBytes { try Git.check(git_indexer_append(indexer, $0.baseAddress, $0.count, &progress)) }
        try Git.check(git_indexer_commit(indexer, &progress))
    }

    var isShallow: Bool {
        git_repository_is_shallow(pointer) == 1
    }

    // MARK: Fetching

    /// Downloads `ref` from `origin`, `depth` commits deep (`nil`: all). `isCancelled` is checked as
    /// data arrives.
    func fetch(_ ref: GitRef, depth: Int?, token: String?,
               progress: @escaping @Sendable (FetchProgress) -> Void = { _ in },
               isCancelled: @escaping @Sendable () -> Bool = { false }) throws {
        try fetch([ref.refspec], depth: depth.map { Int32(clamping: $0) }
                      ?? Int32(truncatingIfNeeded: GIT_FETCH_DEPTH_UNSHALLOW.rawValue),
                  token: token, progress: progress, isCancelled: isCancelled)
    }

    /// These branches' new commits ("*": every one's). How far back the branches here go doesn't change.
    func fetchNew(_ branches: [String], token: String?, progress: @escaping @Sendable (FetchProgress) -> Void,
                  isCancelled: @escaping @Sendable () -> Bool) throws {
        try fetch(branches.map { GitRef.branch($0).refspec }, depth: 0, token: token, progress: progress, isCancelled: isCancelled)
    }

    private func fetch(_ refspecs: [String], depth: Int32, token: String?,
                       progress: @escaping @Sendable (FetchProgress) -> Void,
                       isCancelled: @escaping @Sendable () -> Bool) throws {
        var remote: OpaquePointer?
        try Git.check(git_remote_lookup(&remote, pointer, "origin"))
        defer { git_remote_free(remote) }

        let context = FetchContext(token: Self.isGitHub(remote) ? token : nil, progress: progress,
                                   isCancelled: isCancelled)
        var options = git_fetch_options()
        git_fetch_options_init(&options, UInt32(GIT_FETCH_OPTIONS_VERSION))
        options.depth = depth
        options.download_tags = GIT_REMOTE_DOWNLOAD_TAGS_NONE
        options.callbacks = Self.callbacks(for: context)
        options.callbacks.transfer_progress = { stats, payload in
            guard let payload else { return 0 }
            let context = Unmanaged<FetchContext>.fromOpaque(payload).takeUnretainedValue()
            if context.isCancelled() { return -1 }  // stops the fetch
            if let stats = stats?.pointee, stats.total_objects > 0 {
                let bytes = Int(stats.received_bytes)
                if stats.received_objects == stats.total_objects, stats.total_deltas > 0 {
                    context.report(FetchProgress(fraction: Double(stats.indexed_deltas) / Double(stats.total_deltas),
                                                 receivedBytes: bytes, phase: .resolving))
                } else {
                    context.report(FetchProgress(fraction: Double(stats.received_objects) / Double(stats.total_objects),
                                                 receivedBytes: bytes))
                }
            }
            return 0
        }
        // libgit2 writes only this fetch's boundaries to the shallow file, and walking another branch
        // would run into parents that aren't here. So every boundary still missing a parent is kept.
        let boundaries = shallowCommits()
        defer { Usage.shared.add(.git, bytes: Int64(git_remote_stats(remote)?.pointee.received_bytes ?? 0)) }
        try withExtendedLifetime(context) {
            try Git.withStrArray(refspecs) { refspecs in
                try Git.check(git_remote_fetch(remote, refspecs, &options, nil))
            }
        }
        keepBoundaries(boundaries + shallowCommits())
    }

    /// They sign in with its token.
    private static func callbacks(for context: FetchContext) -> git_remote_callbacks {
        var callbacks = git_remote_callbacks()
        git_remote_init_callbacks(&callbacks, UInt32(GIT_REMOTE_CALLBACKS_VERSION))
        callbacks.payload = Unmanaged.passUnretained(context).toOpaque()
        callbacks.credentials = { out, _, _, allowed, payload in
            guard let payload else { return GIT_PASSTHROUGH.rawValue }
            let context = Unmanaged<FetchContext>.fromOpaque(payload).takeUnretainedValue()
            // Once only: if GitHub turns the token down, asking again would loop.
            guard let token = context.token, !context.triedToken,
                  allowed & UInt32(truncatingIfNeeded: GIT_CREDENTIAL_USERPASS_PLAINTEXT.rawValue) != 0
            else { return GIT_PASSTHROUGH.rawValue }
            context.triedToken = true
            return git_credential_userpass_plaintext_new(out, "x-access-token", token)
        }
        return callbacks
    }

    /// The GitHub token goes to github.com only (`origin` may be anywhere).
    private static func isGitHub(_ remote: OpaquePointer?) -> Bool {
        guard let raw = git_remote_url(remote), let url = URL(string: String(cString: raw)),
              let host = url.host()?.lowercased()
        else { return false }
        return host == "github.com" || host == "www.github.com"
    }

    /// `git push origin refspec`.
    func push(_ refspec: String, token: String?) throws {
        var remote: OpaquePointer?
        try Git.check(git_remote_lookup(&remote, pointer, "origin"))
        defer { git_remote_free(remote) }
        let context = FetchContext(token: Self.isGitHub(remote) ? token : nil, progress: { _ in }, isCancelled: { false })
        var options = git_push_options()
        git_push_options_init(&options, UInt32(GIT_PUSH_OPTIONS_VERSION))
        options.callbacks = Self.callbacks(for: context)
        // A branch the remote refuses (a protected one) is told only here: the push itself succeeds.
        options.callbacks.push_update_reference = { _, status, payload in
            guard let status, let payload else { return 0 }
            Unmanaged<FetchContext>.fromOpaque(payload).takeUnretainedValue().refusal = String(cString: status)
            return 0
        }
        Usage.shared.add(.git, bytes: 0)  // libgit2 doesn't tell
        try withExtendedLifetime(context) {
            try Git.withStrArray([refspec]) { try Git.check(git_remote_push(remote, $0, &options)) }
        }
        if let refusal = context.refusal { throw GitError(message: refusal, code: GIT_ERROR.rawValue) }
    }

    /// `git ls-remote`, sorted by name.
    func remoteRefs(token: String?) throws -> ProjectRefs {
        var remote: OpaquePointer?
        try Git.check(git_remote_lookup(&remote, pointer, "origin"))
        defer { git_remote_free(remote) }
        let context = FetchContext(token: Self.isGitHub(remote) ? token : nil, progress: { _ in }, isCancelled: { false })
        var callbacks = Self.callbacks(for: context)
        return try withExtendedLifetime(context) {
            Usage.shared.add(.git, bytes: 0)  // libgit2 doesn't tell
            try Git.check(git_remote_connect(remote, GIT_DIRECTION_FETCH, &callbacks, nil, nil))
            defer { git_remote_disconnect(remote) }
            var heads: UnsafeMutablePointer<UnsafePointer<git_remote_head>?>?
            var count = 0
            try Git.check(git_remote_ls(&heads, &count, remote))
            var branches: [String] = []
            var tags: [String] = []
            var commits: [String: String] = [:]
            for index in 0..<count {
                guard let head = heads?[index]?.pointee, let raw = head.name else { continue }
                let name = String(cString: raw)
                if name.hasPrefix("refs/heads/") {
                    let branch = String(name.dropFirst("refs/heads/".count))
                    branches.append(branch)
                    var id = head.oid
                    commits[branch] = Git.string(&id)
                } else if name.hasPrefix("refs/tags/"), !name.hasSuffix("^{}") {
                    tags.append(String(name.dropFirst("refs/tags/".count)))
                }
            }
            var head = git_buf()
            defer { git_buf_dispose(&head) }
            let defaultBranch = git_remote_default_branch(&head, remote) == 0
                ? head.ptr.map { String(String(cString: $0).dropFirst("refs/heads/".count)) } : nil
            let order: (String, String) -> Bool = { $0.localizedStandardCompare($1) == .orderedAscending }
            return ProjectRefs(branches: branches.sorted(by: order), tags: tags.sorted(by: order),
                               defaultBranch: defaultBranch, commits: commits)
        }
    }

    /// The file list at `ref`, from the clone.
    func tree(of ref: GitRef) throws -> ProjectTree {
        var commit: OpaquePointer?
        try Git.check(git_revparse_single(&commit, pointer, referenceName(of: ref) + "^{commit}"))
        defer { git_object_free(commit) }
        var tree: OpaquePointer?
        try Git.check(git_object_peel(&tree, commit, GIT_OBJECT_TREE))
        defer { git_object_free(tree) }
        let collector = TreeCollector()
        try withExtendedLifetime(collector) {
            try Git.check(git_tree_walk(tree, GIT_TREEWALK_PRE, { root, entry, payload in
                guard let entry, let payload, let name = git_tree_entry_name(entry) else { return 0 }
                let collector = Unmanaged<TreeCollector>.fromOpaque(payload).takeUnretainedValue()
                let kind: ProjectTree.Entry.Kind
                switch git_tree_entry_type(entry) {
                case GIT_OBJECT_BLOB: kind = .file
                case GIT_OBJECT_TREE: kind = .folder
                case GIT_OBJECT_COMMIT: kind = .submodule
                default: return 0
                }
                let path = (root.map { String(cString: $0) } ?? "") + String(cString: name)
                collector.items.append((path, kind, git_tree_entry_id(entry).pointee))
                return 0
            }, Unmanaged.passUnretained(collector).toOpaque()))
        }
        var odb: OpaquePointer?
        try Git.check(git_repository_odb(&odb, pointer))
        defer { git_odb_free(odb) }
        let entries = collector.items.map { item -> ProjectTree.Entry in
            var id = item.id
            var size: Int?
            if item.kind == .file {
                var length = 0
                var type = GIT_OBJECT_ANY
                if git_odb_read_header(&length, &type, odb, &id) == 0 { size = length }
            }
            return ProjectTree.Entry(path: item.path, kind: item.kind, size: size)
        }
        return ProjectTree(entries: entries, etag: nil, fetchedAt: .now)
    }

    /// Where `origin`'s `ref` was when last fetched.
    func originCommit(of ref: GitRef) -> String? {
        var object: OpaquePointer?
        guard git_revparse_single(&object, pointer, ref.localReference + "^{commit}") == 0 else { return nil }
        defer { git_object_free(object) }
        return Git.string(git_object_id(object))
    }

    /// If it was ever fetched.
    func fetchedCommit(of ref: GitRef) -> String? {
        var object: OpaquePointer?
        guard git_revparse_single(&object, pointer, referenceName(of: ref) + "^{commit}") == 0 else { return nil }
        defer { git_object_free(object) }
        return Git.string(git_object_id(object))
    }

    /// A branch of your own first, then `origin`'s, then any remote's (`upstream/main`).
    private func referenceName(of ref: GitRef) -> String {
        guard case .branch(let name) = ref else { return ref.localReference }
        for candidate in ["refs/heads/\(name)", "refs/remotes/origin/\(name)", "refs/remotes/\(name)"]
        where hasReference(candidate) {
            return candidate
        }
        return ref.localReference
    }

    private func hasReference(_ name: String) -> Bool {
        var reference: OpaquePointer?
        guard git_reference_lookup(&reference, pointer, name) == 0 else { return false }
        git_reference_free(reference)
        return true
    }

    // MARK: A repository on this device

    /// `git branch -a`, and the tags.
    func allRefs() -> ProjectRefs {
        func names(_ glob: String, _ prefix: String) -> [String] {
            var names: [String] = []
            var iterator: UnsafeMutablePointer<git_reference_iterator>?
            guard git_reference_iterator_glob_new(&iterator, pointer, glob) == 0 else { return [] }
            defer { git_reference_iterator_free(iterator) }
            var name: UnsafePointer<CChar>?
            while git_reference_next_name(&name, iterator) == 0, let name {
                let full = String(cString: name)
                guard full.hasPrefix(prefix), !full.hasSuffix("/HEAD") else { continue }
                names.append(String(full.dropFirst(prefix.count)))
            }
            return names.sorted()
        }
        return ProjectRefs(branches: names("refs/heads/*", "refs/heads/") + names("refs/remotes/*", "refs/remotes/"),
                           tags: names("refs/tags/*", "refs/tags/"))
    }

    /// Where `origin` is, as written in the repository's settings.
    func originAddress() -> String? {
        var remote: OpaquePointer?
        guard git_remote_lookup(&remote, pointer, "origin") == 0 else { return nil }
        defer { git_remote_free(remote) }
        return git_remote_url(remote).map { String(cString: $0) }
    }

    /// `branch` is `nil` with HEAD detached, or before the first commit.
    func head() -> (branch: String?, commit: String?) {
        var reference: OpaquePointer?
        guard git_repository_head(&reference, pointer) == 0 else { return (nil, nil) }
        defer { git_reference_free(reference) }
        let commit = git_reference_target(reference).map { Git.string($0) }
        guard git_repository_head_detached(pointer) != 1, let short = git_reference_shorthand(reference) else {
            return (nil, commit)
        }
        return (String(cString: short), commit)
    }

    /// - Parameter path: from the repository's top; a folder's ends with `/`.
    func isIgnored(_ path: String) -> Bool {
        var ignored: Int32 = 0
        return git_ignore_path_is_ignored(&ignored, pointer, path) == 0 && ignored == 1
    }

    /// `git checkout`: a branch of yours, or a remote's (`feature` or `origin/feature`: yours of that
    /// name is made to follow it, if there's none); a tag detaches HEAD. Refused only when an
    /// uncommitted change would be overwritten (`LocalFolderError.uncommittedChanges`). Returns the
    /// branch (`nil` for a tag) and its commit.
    @discardableResult
    func switchWorkingTree(to ref: GitRef, progress: (@Sendable (Double) -> Void)? = nil)
        throws -> (branch: String?, commit: String) {
        let target: String
        var branch: String?
        var tracking: String?  // a remote's branch to make a branch of yours follow, once checked out
        switch ref {
        case .tag(let name):
            target = "refs/tags/\(name)"
        case .branch(let name):
            if hasReference("refs/heads/\(name)") {
                target = "refs/heads/\(name)"
                branch = name
            } else if hasReference("refs/remotes/origin/\(name)") {
                // From `origin`, not yet a branch of yours.
                target = "refs/remotes/origin/\(name)"
                tracking = "origin/" + name
                branch = name
            } else if hasReference("refs/remotes/\(name)") {
                // `origin/feature` → `feature`.
                let short = name.split(separator: "/", maxSplits: 1).dropFirst().first.map(String.init) ?? name
                if hasReference("refs/heads/\(short)") {
                    target = "refs/heads/\(short)"
                } else {
                    target = "refs/remotes/\(name)"
                    tracking = name
                }
                branch = short
            } else {
                throw LocalFolderError.noSuchBranch(name)
            }
        }
        var object: OpaquePointer?
        try Git.check(git_revparse_single(&object, pointer, target + "^{commit}"))
        defer { git_object_free(object) }
        try safeCheckout(object, progress: progress)
        if let tracking, let branch {
            var created: OpaquePointer?
            try Git.check(git_branch_create(&created, pointer, branch, object, 0))
            defer { git_reference_free(created) }
            _ = git_branch_set_upstream(created, tracking)
        }
        let id = git_object_id(object)
        if let branch {
            try Git.check(git_repository_set_head(pointer, "refs/heads/\(branch)"))
        } else {
            try Git.check(git_repository_set_head_detached(pointer, id))
        }
        return (branch, Git.string(id))
    }

    /// Never over an uncommitted change (`LocalFolderError.uncommittedChanges`).
    private func safeCheckout(_ commit: OpaquePointer?, progress: (@Sendable (Double) -> Void)?) throws {
        var options = git_checkout_options()
        git_checkout_options_init(&options, UInt32(GIT_CHECKOUT_OPTIONS_VERSION))
        options.checkout_strategy = UInt32(truncatingIfNeeded: GIT_CHECKOUT_SAFE.rawValue)
        let context = CheckoutContext(progress: progress ?? { _ in })
        if progress != nil {
            options.progress_payload = Unmanaged.passUnretained(context).toOpaque()
            options.progress_cb = { _, completed, total, payload in
                guard let payload, total > 0 else { return }
                Unmanaged<CheckoutContext>.fromOpaque(payload).takeUnretainedValue()
                    .report(Double(completed) / Double(total))
            }
        }
        do {
            try withExtendedLifetime(context) {
                try Git.check(git_checkout_tree(pointer, commit, &options))
            }
        } catch let error as GitError where error.code == GIT_ECONFLICT.rawValue {
            throw LocalFolderError.uncommittedChanges
        }
    }

    /// `git pull --ff-only`'s last step, to what was fetched. Returns the commit it's at. Throws
    /// `LocalFolderError.diverged` when the branch has commits of its own.
    @discardableResult
    func fastForward(progress: (@Sendable (Double) -> Void)? = nil) throws -> String {
        var headReference: OpaquePointer?
        try Git.check(git_repository_head(&headReference, pointer))
        defer { git_reference_free(headReference) }
        var current = git_reference_target(headReference)?.pointee ?? git_oid()
        guard git_repository_head_detached(pointer) != 1, let short = git_reference_shorthand(headReference) else {
            return Git.string(&current)  // a tag: nothing to move
        }
        let branch = String(cString: short)
        var upstream: OpaquePointer?
        guard git_branch_upstream(&upstream, headReference) == 0 else { return Git.string(&current) }
        defer { git_reference_free(upstream) }
        guard var fetched = git_reference_target(upstream)?.pointee, !Git.same(fetched, current) else {
            return Git.string(&current)
        }
        guard git_graph_descendant_of(pointer, &fetched, &current) == 1 else {
            throw LocalFolderError.diverged(branch)
        }
        var commit: OpaquePointer?
        try Git.check(git_object_lookup(&commit, pointer, &fetched, GIT_OBJECT_COMMIT))
        defer { git_object_free(commit) }
        try safeCheckout(commit, progress: progress)
        var moved: OpaquePointer?
        try Git.check(git_reference_set_target(&moved, headReference, &fetched, "pull: fast-forward"))
        git_reference_free(moved)
        return Git.string(&fetched)
    }

    /// By name, from its own refs.
    func fetchedRefNames() -> Set<String> {
        var names: Set<String> = []
        for (glob, prefix) in [("refs/remotes/origin/*", "refs/remotes/origin/"), ("refs/tags/*", "refs/tags/")] {
            // A full struct in libgit2's headers (its backends can make them), so not opaque here.
            var iterator: UnsafeMutablePointer<git_reference_iterator>?
            guard git_reference_iterator_glob_new(&iterator, pointer, glob) == 0 else { continue }
            defer { git_reference_iterator_free(iterator) }
            var name: UnsafePointer<CChar>?
            while git_reference_next_name(&name, iterator) == 0, let name {
                let full = String(cString: name)
                guard full.hasPrefix(prefix), full != "refs/remotes/origin/HEAD" else { continue }
                names.insert(String(full.dropFirst(prefix.count)))
            }
        }
        return names
    }

    /// `git fetch --prune`, except `kept`. Never a branch or tag of yours. Returns their names.
    @discardableResult
    func pruneRefs(notIn remote: ProjectRefs, keeping kept: GitRef) -> [String] {
        var gone: [(reference: String, name: String)] = []
        for (glob, prefix, names) in [("refs/remotes/origin/*", "refs/remotes/origin/", Set(remote.branches))] {
            var iterator: UnsafeMutablePointer<git_reference_iterator>?
            guard git_reference_iterator_glob_new(&iterator, pointer, glob) == 0 else { continue }
            defer { git_reference_iterator_free(iterator) }
            var name: UnsafePointer<CChar>?
            while git_reference_next_name(&name, iterator) == 0, let name {
                let full = String(cString: name)
                guard full.hasPrefix(prefix), full != "refs/remotes/origin/HEAD", full != kept.localReference else { continue }
                let short = String(full.dropFirst(prefix.count))
                if !names.contains(short) { gone.append((full, short)) }
            }
        }
        // Once the iterator is done with them.
        return gone.compactMap { git_reference_remove(pointer, $0.reference) == 0 ? $0.name : nil }
    }

    /// Not at the commit `listed` has for it.
    func isBehind(_ branch: String, _ listed: [String: String]) -> Bool {
        listed[branch].map { $0 != originCommit(of: .branch(branch)) } ?? false
    }

    /// The clone's own branch, not the one fetched from `origin`; only if both are there.
    func forgetBranch(_ ref: GitRef) {
        guard case .branch(let name) = ref, originCommit(of: ref) != nil else { return }
        _ = git_reference_remove(pointer, "refs/heads/" + name)
    }

    /// `git branch -D`. Refused for the one checked out.
    func deleteBranch(_ name: String) throws {
        var branch: OpaquePointer?
        try Git.check(git_branch_lookup(&branch, pointer, name, GIT_BRANCH_LOCAL))
        defer { git_reference_free(branch) }
        try Git.check(git_branch_delete(branch))
    }

    /// In Git's order, so a big clone's list needs no sorting, nor a walk through its folder.
    func checkedOutFilePaths() throws -> [String] {
        var tree: OpaquePointer?
        try Git.check(git_revparse_single(&tree, pointer, "HEAD^{tree}"))
        defer { git_object_free(tree) }
        let collector = PathCollector()
        try withExtendedLifetime(collector) {
            try Git.check(git_tree_walk(tree, GIT_TREEWALK_PRE, { root, entry, payload in
                guard let entry, let payload, git_tree_entry_type(entry) == GIT_OBJECT_BLOB,
                      let name = git_tree_entry_name(entry)
                else { return 0 }
                let collector = Unmanaged<PathCollector>.fromOpaque(payload).takeUnretainedValue()
                collector.paths.append((root.map { String(cString: $0) } ?? "") + String(cString: name))
                return 0
            }, Unmanaged.passUnretained(collector).toOpaque()))
        }
        return collector.paths
    }

    // MARK: History

    /// Newest first, looking at up to `limit` commits from HEAD.
    func history(of path: String, limit: Int) throws -> GitFileHistory {
        var walk: OpaquePointer?
        try Git.check(git_revwalk_new(&walk, pointer))
        defer { git_revwalk_free(walk) }
        git_revwalk_sorting(walk, UInt32(truncatingIfNeeded: GIT_SORT_TIME.rawValue))
        var head = git_oid()
        try Git.check(git_reference_name_to_id(&head, pointer, "HEAD"))
        try Git.check(git_revwalk_push(walk, &head))

        var commits: [GitCommit] = []
        var looked = 0
        var reachedBoundary = false
        var id = git_oid()
        while looked < limit, git_revwalk_next(&id, walk) == 0 {
            looked += 1
            var commit: OpaquePointer?
            guard git_commit_lookup(&commit, pointer, &id) == 0 else { continue }
            defer { git_commit_free(commit) }
            let entry = entryID(of: path, in: commit)
            if git_commit_parentcount(commit) == 0 {
                guard entry != nil else { continue }
                // The first commit, or the oldest downloaded.
                var info = Self.commit(commit)
                if isShallow {
                    info.isBoundary = true
                    reachedBoundary = true
                }
                commits.append(info)
                continue
            }
            var parent: OpaquePointer?
            let parentEntry: git_oid? = git_commit_parent(&parent, commit, 0) == 0 ? entryID(of: path, in: parent) : nil
            git_commit_free(parent)
            if !Git.same(entry, parentEntry) { commits.append(Self.commit(commit)) }
        }
        return GitFileHistory(commits: commits, hasMoreHere: looked >= limit, reachedDownloadedStart: reachedBoundary)
    }

    func blame(of path: String) throws -> [GitBlameHunk] {
        var options = git_blame_options()
        try Git.check(git_blame_options_init(&options, UInt32(GIT_BLAME_OPTIONS_VERSION)))
        var blame: OpaquePointer?
        try Git.check(git_blame_file(&blame, pointer, path, &options))
        defer { git_blame_free(blame) }
        return (0..<git_blame_get_hunk_count(blame)).compactMap { index -> GitBlameHunk? in
            guard let hunk = git_blame_get_hunk_byindex(blame, index)?.pointee else { return nil }
            var id = hunk.final_commit_id
            let signature = hunk.final_signature?.pointee
            return GitBlameHunk(
                startLine: Int(hunk.final_start_line_number),
                lineCount: Int(hunk.lines_in_hunk),
                commitID: Git.string(&id),
                author: signature?.name.map { String(cString: $0) } ?? "",
                date: Date(timeIntervalSince1970: TimeInterval(signature?.when.time ?? 0)),
                isBoundary: hunk.boundary != 0,
                originalStartLine: Int(hunk.orig_start_line_number),
                originalPath: hunk.orig_path.map { String(cString: $0) }
            )
        }
    }

    /// By its hash, or the start of one (at least 4 digits). Marked if it's a shallow clone's boundary.
    func commit(_ id: String) throws -> GitCommit {
        var oid = git_oid()
        let length = id.utf8.count
        try Git.check(git_oid_fromstrn(&oid, id, length))
        var commit: OpaquePointer?
        try Git.check(git_commit_lookup_prefix(&commit, pointer, &oid, length))
        defer { git_commit_free(commit) }
        var info = Self.commit(commit)
        info.isBoundary = git_commit_parentcount(commit) == 0 && isShallow
        return info
    }

    /// Newest first. A shallow clone's oldest is marked as its boundary.
    func log(limit: Int) throws -> GitFileHistory {
        var walk: OpaquePointer?
        try Git.check(git_revwalk_new(&walk, pointer))
        defer { git_revwalk_free(walk) }
        git_revwalk_sorting(walk, UInt32(truncatingIfNeeded: GIT_SORT_TIME.rawValue))
        var head = git_oid()
        try Git.check(git_reference_name_to_id(&head, pointer, "HEAD"))
        try Git.check(git_revwalk_push(walk, &head))

        var commits: [GitCommit] = []
        var reachedBoundary = false
        var id = git_oid()
        while commits.count < limit, git_revwalk_next(&id, walk) == 0 {
            var commit: OpaquePointer?
            guard git_commit_lookup(&commit, pointer, &id) == 0 else { continue }
            defer { git_commit_free(commit) }
            var info = Self.commit(commit)
            if git_commit_parentcount(commit) == 0, isShallow {
                info.isBoundary = true
                reachedBoundary = true
            }
            commits.append(info)
        }
        return GitFileHistory(commits: commits, hasMoreHere: commits.count >= limit && !reachedBoundary,
                              reachedDownloadedStart: reachedBoundary)
    }

    /// Against its first parent, with renames found.
    func changes(in commitID: String) throws -> [GitChange] {
        try withDiff(of: commitID, path: nil, Self.changeList)
    }

    func changes(from before: String, to after: String) throws -> [GitChange] {
        try withDiff(from: before, to: after, path: nil, Self.changeList)
    }

    /// - Parameter wholeFile: every line of the file, not just 3 around each change.
    func patch(from before: String, to after: String, path: String, wholeFile: Bool = false) throws -> String {
        try withDiff(from: before, to: after, path: path, wholeFile: wholeFile, Self.patchText)
    }

    private static func changeList(_ diff: OpaquePointer?) -> [GitChange] {
            (0..<git_diff_num_deltas(diff)).compactMap { index -> GitChange? in
                guard let delta = git_diff_get_delta(diff, index)?.pointee else { return nil }
                let newPath = String(cString: delta.new_file.path)
                let oldPath = String(cString: delta.old_file.path)
                let kind: GitChange.Kind
                switch delta.status {
                case GIT_DELTA_ADDED: kind = .added
                case GIT_DELTA_DELETED: kind = .deleted
                case GIT_DELTA_RENAMED: kind = .renamed
                case GIT_DELTA_COPIED: kind = .copied
                case GIT_DELTA_TYPECHANGE: kind = .typeChanged
                default: kind = .modified
                }
                return GitChange(path: kind == .deleted ? oldPath : newPath,
                                 oldPath: kind == .renamed || kind == .copied ? oldPath : nil, kind: kind)
            }
    }

    /// Empty if the commit didn't change it.
    func patch(in commitID: String, path: String, wholeFile: Bool = false) throws -> String {
        try withDiff(of: commitID, path: path, wholeFile: wholeFile, Self.patchText)
    }

    private static func patchText(_ diff: OpaquePointer?) -> String {
            var text = ""
            for index in 0..<git_diff_num_deltas(diff) {
                var patch: OpaquePointer?
                guard git_patch_from_diff(&patch, diff, index) == 0, patch != nil else { continue }
                defer { git_patch_free(patch) }
                var buffer = git_buf()
                defer { git_buf_dispose(&buffer) }
                guard git_patch_to_buf(&buffer, patch) == 0, let bytes = buffer.ptr else { continue }
                text += String(decoding: UnsafeRawBufferPointer(start: bytes, count: buffer.size), as: UTF8.self)
            }
            return text
    }

    // MARK: Comparing

    /// `nil` if it isn't downloaded.
    func resolve(_ side: GitSide) -> String? {
        let spec: String
        switch side {
        case .branch(let name): spec = referenceName(of: .branch(name))
        case .tag(let name): spec = referenceName(of: .tag(name))
        case .commit(let id): spec = id
        case .checkedOut: spec = "HEAD"
        }
        var object: OpaquePointer?
        guard git_revparse_single(&object, pointer, spec + "^{commit}") == 0 else { return nil }
        defer { git_object_free(object) }
        return Git.string(git_object_id(object))
    }

    /// `nil` if they don't meet in the downloaded history.
    func mergeBase(_ one: String, _ two: String) -> String? {
        var first = git_oid(), second = git_oid(), base = git_oid()
        guard git_oid_fromstr(&first, one) == 0, git_oid_fromstr(&second, two) == 0,
              git_merge_base(&base, pointer, &first, &second) == 0
        else { return nil }
        return Git.string(&base)
    }

    /// Merging `head` into `base` would change nothing: its changes are there, though its commits may
    /// not be (squashed or rebased).
    func hasChanges(of head: String, in base: String) -> Bool {
        var baseID = git_oid(), headID = git_oid()
        var baseCommit: OpaquePointer?, headCommit: OpaquePointer?
        defer { git_commit_free(baseCommit); git_commit_free(headCommit) }
        guard git_oid_fromstr(&baseID, base) == 0, git_oid_fromstr(&headID, head) == 0,
              git_commit_lookup(&baseCommit, pointer, &baseID) == 0,
              git_commit_lookup(&headCommit, pointer, &headID) == 0
        else { return false }
        var merged: OpaquePointer?, tree: OpaquePointer?, diff: OpaquePointer?
        defer { git_index_free(merged); git_tree_free(tree); git_diff_free(diff) }
        guard git_merge_commits(&merged, pointer, baseCommit, headCommit, nil) == 0,
              git_index_has_conflicts(merged) == 0,
              git_commit_tree(&tree, baseCommit) == 0,
              git_diff_tree_to_index(&diff, pointer, tree, merged, nil) == 0
        else { return false }
        return git_diff_num_deltas(diff) == 0
    }

    func commits(from base: String, to head: String, limit: Int) throws -> (commits: [GitCommit], hasMore: Bool) {
        var walk: OpaquePointer?
        try Git.check(git_revwalk_new(&walk, pointer))
        defer { git_revwalk_free(walk) }
        git_revwalk_sorting(walk, UInt32(truncatingIfNeeded: GIT_SORT_TIME.rawValue))
        var headID = git_oid(), baseID = git_oid()
        try Git.check(git_oid_fromstr(&headID, head))
        try Git.check(git_oid_fromstr(&baseID, base))
        try Git.check(git_revwalk_push(walk, &headID))
        _ = git_revwalk_hide(walk, &baseID)
        var commits: [GitCommit] = []
        var id = git_oid()
        while git_revwalk_next(&id, walk) == 0 {
            guard commits.count < limit else { return (commits, true) }
            var commit: OpaquePointer?
            guard git_commit_lookup(&commit, pointer, &id) == 0 else { continue }
            defer { git_commit_free(commit) }
            commits.append(Self.commit(commit))
        }
        return (commits, false)
    }

    // MARK: Helpers

    private func entryID(of path: String, in commit: OpaquePointer?) -> git_oid? {
        var tree: OpaquePointer?
        guard git_commit_tree(&tree, commit) == 0 else { return nil }
        defer { git_tree_free(tree) }
        var entry: OpaquePointer?
        guard git_tree_entry_bypath(&entry, tree, path) == 0 else { return nil }
        defer { git_tree_entry_free(entry) }
        return git_tree_entry_id(entry)?.pointee
    }

    private static func commit(_ commit: OpaquePointer?) -> GitCommit {
        let author = git_commit_author(commit)?.pointee
        return GitCommit(
            id: Git.string(git_commit_id(commit)),
            summary: git_commit_summary(commit).map { String(cString: $0) } ?? "",
            message: git_commit_message(commit).map { String(cString: $0) } ?? "",
            author: author?.name.map { String(cString: $0) } ?? "",
            email: author?.email.map { String(cString: $0) } ?? "",
            date: Date(timeIntervalSince1970: TimeInterval(author?.when.time ?? 0)),
            isMerge: git_commit_parentcount(commit) > 1
        )
    }

    private func withDiff<Result>(of commitID: String, path: String?, wholeFile: Bool = false,
                                  _ body: (OpaquePointer?) throws -> Result) throws -> Result {
        var id = git_oid()
        try Git.check(git_oid_fromstr(&id, commitID))
        var commit: OpaquePointer?
        try Git.check(git_commit_lookup(&commit, pointer, &id))
        defer { git_commit_free(commit) }
        var tree: OpaquePointer?
        try Git.check(git_commit_tree(&tree, commit))
        defer { git_tree_free(tree) }
        var parentTree: OpaquePointer?
        if git_commit_parentcount(commit) > 0 {
            var parent: OpaquePointer?
            if git_commit_parent(&parent, commit, 0) == 0 {
                _ = git_commit_tree(&parentTree, parent)
                git_commit_free(parent)
            }
        }
        defer { git_tree_free(parentTree) }
        return try withDiff(parentTree, tree, path: path, wholeFile: wholeFile, body)
    }

    private func withDiff<Result>(from before: String, to after: String, path: String?, wholeFile: Bool = false,
                                  _ body: (OpaquePointer?) throws -> Result) throws -> Result {
        func tree(of commitID: String) throws -> OpaquePointer? {
            var id = git_oid()
            try Git.check(git_oid_fromstr(&id, commitID))
            var commit: OpaquePointer?
            try Git.check(git_commit_lookup(&commit, pointer, &id))
            defer { git_commit_free(commit) }
            var tree: OpaquePointer?
            try Git.check(git_commit_tree(&tree, commit))
            return tree
        }
        let old = try tree(of: before)
        defer { git_tree_free(old) }
        let new = try tree(of: after)
        defer { git_tree_free(new) }
        return try withDiff(old, new, path: path, wholeFile: wholeFile, body)
    }

    /// `nil`: nothing, so everything is added.
    private func withDiff<Result>(_ parentTree: OpaquePointer?, _ tree: OpaquePointer?, path: String?,
                                  wholeFile: Bool = false,
                                  _ body: (OpaquePointer?) throws -> Result) throws -> Result {
        var options = git_diff_options()
        git_diff_options_init(&options, UInt32(GIT_DIFF_OPTIONS_VERSION))
        // The whole file as one hunk: more context than any file has lines.
        if wholeFile { options.context_lines = 1_000_000_000 }
        let paths = path.map { [$0] } ?? []
        return try Git.withStrArray(paths) { pathspec in
            if path != nil {
                options.pathspec = pathspec.pointee
                options.flags |= UInt32(truncatingIfNeeded: GIT_DIFF_DISABLE_PATHSPEC_MATCH.rawValue)
            }
            var diff: OpaquePointer?
            try Git.check(git_diff_tree_to_tree(&diff, pointer, parentTree, tree, &options))
            defer { git_diff_free(diff) }
            if path == nil { _ = git_diff_find_similar(diff, nil) }
            return try body(diff)
        }
    }
}

nonisolated private final class PathCollector {
    var paths: [String] = []
}

nonisolated private final class TreeCollector {
    var items: [(path: String, kind: ProjectTree.Entry.Kind, id: git_oid)] = []
}

/// The share of objects received and the bytes so far; then resolving deltas, and checking out.
nonisolated struct FetchProgress: Equatable, Sendable {
    enum Phase: Equatable, Sendable {
        case receiving
        case resolving
        case checkingOut
    }

    var fraction: Double
    var receivedBytes: Int
    var phase: Phase = .receiving

    static let start = FetchProgress(fraction: 0, receivedBytes: 0)
}

nonisolated private final class CheckoutContext {
    let progress: @Sendable (Double) -> Void
    private var lastReported: ContinuousClock.Instant?

    init(progress: @escaping @Sendable (Double) -> Void) {
        self.progress = progress
    }

    /// Ten times a second, and the end.
    func report(_ fraction: Double) {
        let now = ContinuousClock.now
        if let lastReported, now - lastReported < .milliseconds(100), fraction < 1 { return }
        lastReported = now
        progress(fraction)
    }
}

nonisolated private final class FetchContext {
    let token: String?
    var triedToken = false
    /// Why the remote didn't take a push.
    var refusal: String?
    let progress: @Sendable (FetchProgress) -> Void
    let isCancelled: @Sendable () -> Bool
    private var lastReported: ContinuousClock.Instant?

    init(token: String?, progress: @escaping @Sendable (FetchProgress) -> Void,
         isCancelled: @escaping @Sendable () -> Bool) {
        self.token = token
        self.progress = progress
        self.isCancelled = isCancelled
    }

    /// Ten times a second, and as each phase starts and ends.
    func report(_ progress: FetchProgress) {
        let now = ContinuousClock.now
        let isNew = progress.phase != lastPhase || (progress.fraction >= 1 && lastFraction < 1)
        if let lastReported, now - lastReported < .milliseconds(100), !isNew { return }
        lastReported = now
        lastPhase = progress.phase
        lastFraction = progress.fraction
        self.progress(progress)
    }
    private var lastPhase = FetchProgress.Phase.receiving
    private var lastFraction = 0.0
}

nonisolated enum Git {
    private static let started: Void = { _ = git_libgit2_init() }()

    static func start() {
        _ = started
    }

    /// Throws libgit2's last error for a negative status.
    static func check(_ status: Int32) throws {
        guard status < 0 else { return }
        let message = git_error_last()?.pointee.message.map { String(cString: $0) }
        throw GitError(message: message ?? "Git error \(status)", code: status)
    }

    static func string(_ id: UnsafePointer<git_oid>?) -> String {
        guard let id, let text = git_oid_tostr_s(id) else { return "" }
        return String(cString: text)
    }

    static func same(_ lhs: git_oid?, _ rhs: git_oid?) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil): return true
        case (var lhs?, var rhs?): return git_oid_equal(&lhs, &rhs) == 1
        default: return false
        }
    }

    /// `strings` as a `git_strarray`, valid inside `body`.
    static func withStrArray<Result>(_ strings: [String],
                                     _ body: (UnsafePointer<git_strarray>) throws -> Result) throws -> Result {
        var copies: [UnsafeMutablePointer<CChar>?] = strings.map { strdup($0) }
        defer { copies.forEach { free($0) } }
        return try copies.withUnsafeMutableBufferPointer { buffer in
            var array = git_strarray(strings: buffer.baseAddress, count: buffer.count)
            return try withUnsafePointer(to: &array) { try body($0) }
        }
    }
}

// MARK: - Where the clone's history stops

nonisolated extension GitRepository {
    // MARK: Shallow boundaries

    /// As the commit itself names them (libgit2 hides a shallow boundary's).
    private func rawParents(of id: git_oid, in odb: OpaquePointer?) -> [git_oid] {
        var id = id
        var object: OpaquePointer?
        guard git_odb_read(&object, odb, &id) == 0 else { return [] }
        defer { git_odb_object_free(object) }
        guard let data = git_odb_object_data(object) else { return [] }
        let bytes = UnsafeRawBufferPointer(start: data, count: git_odb_object_size(object))
        let prefix = Array("parent ".utf8)
        var parents: [git_oid] = []
        for line in bytes.split(separator: 0x0A, omittingEmptySubsequences: false) {
            if line.isEmpty { break }  // the headers end
            guard line.starts(with: prefix), line.count >= prefix.count + 40 else { continue }
            var parent = git_oid()
            let hex = String(decoding: line.dropFirst(prefix.count).prefix(40), as: UTF8.self)
            if git_oid_fromstr(&parent, hex) == 0 { parents.append(parent) }
        }
        return parents
    }

    /// From `tip` back, nearest first. (`log` and `commits(from:to:)` fail where a parent isn't here.)
    func commitsHere(from tip: String) -> [GitCommit] {
        var odb: OpaquePointer?
        guard git_repository_odb(&odb, pointer) == 0 else { return [] }
        defer { git_odb_free(odb) }
        var commits: [GitCommit] = []
        var seen: Set<String> = [tip]
        var next = [tip]
        while !next.isEmpty {
            let hash = next.removeFirst()
            var id = git_oid()
            guard let commit = try? self.commit(hash), git_oid_fromstr(&id, hash) == 0 else { continue }
            commits.append(commit)
            for var parent in rawParents(of: id, in: odb) {
                let hash = Git.string(&parent)
                if seen.insert(hash).inserted { next.append(hash) }
            }
        }
        return commits
    }

    private var gitDirectory: URL {
        URL(fileURLWithPath: String(cString: git_repository_path(pointer)), isDirectory: true)
    }

    private var shallowFile: URL { gitDirectory.appending(path: "shallow") }

    /// Where the clone's history stops.
    private func shallowCommits() -> [String] {
        guard let text = try? String(contentsOf: shallowFile, encoding: .utf8) else { return [] }
        return text.split(whereSeparator: \.isNewline).map(String.init).filter { $0.count >= 40 }
    }

    /// Those of `candidates` that are here and miss a parent.
    private func keepBoundaries(_ candidates: [String]) {
        var odb: OpaquePointer?
        guard git_repository_odb(&odb, pointer) == 0 else { return }
        defer { git_odb_free(odb) }
        git_odb_refresh(odb)  // the fetch's new pack
        var seen: Set<String> = []
        var kept: [String] = []
        for hex in candidates where seen.insert(hex).inserted {
            var id = git_oid()
            guard git_oid_fromstr(&id, hex) == 0, git_odb_exists(odb, &id) == 1 else { continue }
            let missesParent = rawParents(of: id, in: odb).contains { parent in
                var parent = parent
                return git_odb_exists(odb, &parent) != 1
            }
            if missesParent { kept.append(hex) }
        }
        if kept.isEmpty {
            try? FileManager.default.removeItem(at: shallowFile)
        } else {
            try? (kept.joined(separator: "\n") + "\n").write(to: shallowFile, atomically: true, encoding: .utf8)
        }
    }
}
