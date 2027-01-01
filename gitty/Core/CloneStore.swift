import CryptoKit
import Foundation
import Observation

/// A project cloned with Git, or a local folder.
nonisolated struct CloneRecord: Codable, Equatable, Sendable {
    let projectID: String
    var ref: GitRef
    var commit: String
    /// How many commits were fetched (`nil`: all of them).
    var depth: Int?
    /// The project's raw file address at `ref`, to the repository's root. Files under it are read from
    /// the clone.
    var rawPrefix: String
    var checkedOutAt: Date
    let folderName: String
    /// The remote's branches and tags, as last listed.
    var remoteRefs: ProjectRefs? = nil
    /// A local folder (`ProjectSource.local`), used where it is. gitty never deletes it.
    var localFolder: LocalFolder? = nil
    /// Its files when last read (`LocalFiles.signature`), to tell whether anything changed.
    var localSignature: String? = nil
    /// Its `origin`, if that's on a forge.
    var origin: RepoLink? = nil

    var isLocal: Bool { localFolder != nil }

    /// The remote's branch, as last listed, isn't at the commit checked out.
    var hasNewCommits: Bool {
        guard case .branch(let name) = ref, let latest = remoteRefs?.commits?[name] else { return false }
        return latest != commit
    }
}

extension ProjectInfo {
    /// A local folder's, a clone's or a Web project's icon.
    static func symbolImage(forID id: String) -> String {
        if id.hasPrefix("local/") { return "folder" }
        return CloneIndex.shared.record(forProject: id) != nil ? "shippingbox" : "globe"
    }

    var symbolImage: String { Self.symbolImage(forID: id) }
}

/// Which projects are cloned, and their files. Read by `DocumentStore` from any thread.
nonisolated final class CloneIndex: @unchecked Sendable {
    static let shared = CloneIndex()

    static let defaultDirectory = URL.applicationSupportDirectory.appending(path: "Clones", directoryHint: .isDirectory)

    let directory: URL
    private let lock = NSLock()
    private var records: [String: CloneRecord]?
    /// Listed once per checkout.
    private var fileLists: [String: [DocumentMetadata]] = [:]

    init(directory: URL = CloneIndex.defaultDirectory) {
        self.directory = directory
    }

    private var indexURL: URL { directory.appending(path: "clones.json") }

    func record(forProject projectID: String) -> CloneRecord? {
        lock.withLock { loaded()[projectID] }
    }

    func allRecords() -> [CloneRecord] {
        lock.withLock { Array(loaded().values) }
    }

    func save(_ record: CloneRecord) {
        lock.withLock {
            var all = loaded()
            all[record.projectID] = record
            records = all
            fileLists[record.projectID] = nil
            write(all)
        }
    }

    func remove(projectID: String) {
        lock.withLock {
            var all = loaded()
            all[projectID] = nil
            records = all
            fileLists[projectID] = nil
            write(all)
        }
    }

    /// The working tree, with `.git` inside.
    func folder(of record: CloneRecord) -> URL {
        if let local = record.localFolder {
            return LocalFolderAccess.shared.url(of: local)
                ?? directory.appending(path: "unreachable-\(local.id.uuidString)", directoryHint: .isDirectory)
        }
        return directory.appending(path: record.folderName, directoryHint: .isDirectory)
    }

    func isRepository(_ record: CloneRecord) -> Bool {
        guard record.isLocal else { return true }
        return FileManager.default.fileExists(atPath: folder(of: record).appending(path: ".git").path)
    }

    static func folderName(for projectID: String) -> String {
        SHA256.hash(data: Data(projectID.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    func location(of url: URL) -> (record: CloneRecord, path: String)? {
        let address = url.absoluteString
        let all = lock.withLock { loaded() }
        guard let record = all.values.filter({ address.hasPrefix($0.rawPrefix) })
            .max(by: { $0.rawPrefix.count < $1.rawPrefix.count })
        else { return nil }
        let relative = String(address.dropFirst(record.rawPrefix.count))
        let path = relative.removingPercentEncoding ?? relative
        guard !path.isEmpty, !path.split(separator: "/").contains(where: { $0 == ".." || $0 == ".git" }) else {
            return nil
        }
        return (record, path)
    }

    /// A cloned file, as if it had been downloaded. `nil` if it isn't in a clone.
    func document(for url: URL) -> StoredDocument? {
        guard let (record, path) = location(of: url) else { return nil }
        let file = folder(of: record).appending(path: path)
        guard let data = try? Data(contentsOf: file, options: .mappedIfSafe) else { return nil }
        return StoredDocument(url: url, data: data, metadata: metadata(url, record))
    }

    func bytes(of record: CloneRecord) -> Int64 {
        guard !record.isLocal else { return 0 }
        var bytes: Int64 = 0
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .totalFileAllocatedSizeKey]
        let enumerator = FileManager.default.enumerator(at: folder(of: record), includingPropertiesForKeys: Array(keys))
        while let file = enumerator?.nextObject() as? URL {
            guard let values = try? file.resourceValues(forKeys: keys), values.isRegularFile == true else { continue }
            bytes += Int64(values.totalFileAllocatedSize ?? 0)
        }
        return bytes
    }

    /// Every file in the clones, as saved documents.
    func allFiles() -> [DocumentMetadata] {
        allRecords().flatMap { files(of: $0) }
    }

    /// In Git's order, listed once per checkout.
    func files(of record: CloneRecord) -> [DocumentMetadata] {
        if let list = lock.withLock({ fileLists[record.projectID] }) { return list }
        let root = folder(of: record)
        // What's there now, not just what's committed.
        let paths = record.isLocal
            ? LocalFiles.list(at: root, repository: try? GitRepository(at: root)).map(\.path)
            : (try? GitRepository(at: root).checkedOutFilePaths()) ?? walk(root)
        var list: [DocumentMetadata] = []
        list.reserveCapacity(paths.count)
        for path in paths {
            let encoded = path.split(separator: "/")
                .map { $0.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? String($0) }
                .joined(separator: "/")
            guard let url = URL(string: record.rawPrefix + encoded) else { continue }
            list.append(metadata(url, record))
        }
        lock.withLock { fileLists[record.projectID] = list }
        return list
    }

    /// If Git couldn't say.
    private func walk(_ root: URL) -> [String] {
        let rootPath = root.standardizedFileURL.path + "/"
        var paths: [String] = []
        let enumerator = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsPackageDescendants])
        while let file = enumerator?.nextObject() as? URL {
            if file.lastPathComponent == ".git" {
                enumerator?.skipDescendants()
                continue
            }
            guard (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { continue }
            paths.append(String(file.standardizedFileURL.path.dropFirst(rootPath.count)))
        }
        return paths.sorted()
    }

    private func metadata(_ url: URL, _ record: CloneRecord) -> DocumentMetadata {
        DocumentMetadata(url: url, etag: record.commit, lastModified: nil, contentType: nil,
                         fetchedAt: record.checkedOutAt)
    }

    // MARK: Disk (call with the lock held)

    private func loaded() -> [String: CloneRecord] {
        if let records { return records }
        let list = (try? Data(contentsOf: indexURL)).flatMap { try? JSONDecoder().decode([CloneRecord].self, from: $0) } ?? []
        let loaded = Dictionary(list.map { ($0.projectID, $0) }, uniquingKeysWith: { _, last in last })
        records = loaded
        return loaded
    }

    private func write(_ records: [String: CloneRecord]) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var folder = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true  // can be cloned again
        try? folder.setResourceValues(values)
        if let data = try? JSONEncoder().encode(Array(records.values)) {
            try? data.write(to: indexURL, options: .atomic)
        }
    }
}

nonisolated enum CloneError: LocalizedError, Equatable {
    case notABranchOrTag(String)
    case notCloned
    /// Not downloaded: pull it first.
    case notFetched(String)
    /// Its hash.
    case missingCommit(String)
    /// Not back to where two branches split.
    case historyTooShort
    /// The one checked out; what was downloaded stays.
    case deletedOnRemote(String)

    var errorDescription: String? {
        switch self {
        case .notABranchOrTag(let ref):
            "“\(ref)” isn’t a branch or tag. Choose a branch or tag to clone."
        case .notCloned:
            "This project isn’t cloned."
        case .notFetched(let ref):
            "“\(ref)”’s latest commit isn’t downloaded."
        case .missingCommit(let id):
            "Commit \(String(id.prefix(7))) isn’t downloaded."
        case .historyTooShort:
            "The downloaded history doesn’t go back to where they split. Load more history to compare them."
        case .deletedOnRemote(let ref):
            "“\(ref)” was deleted on GitHub. You can keep reading it here, or switch to another branch."
        }
    }
}

actor CloneStore {
    static let shared = CloneStore()

    static let initialDepth = 1
    /// For a comparison.
    static let deepenStep = 100
    /// Few, so it's quick: each one brings the files it changed.
    static let historyStep = 10

    private let index: CloneIndex
    private let documents: DocumentStore
    private var running: [String: Task<Void, Never>] = [:]

    init(index: CloneIndex = .shared, documents: DocumentStore = .shared) {
        self.index = index
        self.documents = documents
    }

    func record(forProject projectID: String) -> CloneRecord? {
        index.record(forProject: projectID)
    }

    /// Clones the project's branch or tag (or the default branch), the latest commit only. Its files
    /// downloaded one by one are deleted.
    func clone(_ project: ProjectInfo, progress: @escaping @Sendable (FetchProgress) -> Void) async throws {
        guard let link = project.link, let remote = link.forge.cloneURL(owner: link.owner, repo: link.repo) else {
            throw CloneError.notABranchOrTag(project.ref ?? "")
        }
        let token = await GitHubAuth.shared.token()  // sent to GitHub only (`GitRepository.fetch`)
        let folderName = CloneIndex.folderName(for: project.id)
        let folder = index.directory.appending(path: folderName, directoryHint: .isDirectory)
        let depth = Self.initialDepth

        // From Git, not GitHub's API.
        let (ref, refs, commit) = try await serially(project.id) { () throws -> (GitRef, ProjectRefs, String) in
            try? FileManager.default.removeItem(at: folder)  // a clone that didn't finish
            do {
                let repository = try GitRepository.create(at: folder, remote: remote)
                let refs = try repository.remoteRefs(token: token)
                guard let refName = project.ref ?? refs.defaultBranch else { throw CloneError.notABranchOrTag("") }
                let ref: GitRef
                if refs.branches.contains(refName) {
                    ref = .branch(refName)
                } else if refs.tags.contains(refName) {
                    ref = .tag(refName)
                } else {
                    throw CloneError.notABranchOrTag(refName)
                }
                try repository.fetch(ref, depth: depth, token: token, progress: progress,
                                     isCancelled: { Task.isCancelled })
                let commit = try repository.switchWorkingTree(to: ref, progress: Self.checkingOut(progress)).commit
                return (ref, refs, commit)
            } catch {
                try? FileManager.default.removeItem(at: folder)
                throw error
            }
        }
        var cloned = project
        cloned.ref = ref.name
        guard let rawPrefix = cloned.rawURL(for: "")?.absoluteString else { throw CloneError.notABranchOrTag(ref.name) }
        await documents.deleteDownloads(under: rawPrefix)
        index.save(CloneRecord(projectID: project.id, ref: ref, commit: commit, depth: Self.initialDepth,
                               rawPrefix: rawPrefix, checkedOutAt: .now, folderName: folderName,
                               remoteRefs: refs))
        await documents.clonesChanged()
    }

    /// A local folder is only forgotten: its files stay.
    func delete(projectID: String) async {
        guard let record = index.record(forProject: projectID) else { return }
        if !record.isLocal {
            let folder = index.folder(of: record)
            try? await serially(projectID) { try? FileManager.default.removeItem(at: folder) }
        }
        index.remove(projectID: projectID)
        await documents.clonesChanged()
    }

    // MARK: Local folders

    func addLocal(_ project: ProjectInfo) async throws {
        guard let local = project.localFolder, let rawPrefix = project.rawURL(for: "")?.absoluteString else { return }
        guard let root = LocalFolderAccess.shared.url(of: local) else { throw LocalFolderError.unreachable(local.name) }
        let empty = CloneRecord(projectID: project.id, ref: .branch(""), commit: "", depth: nil, rawPrefix: rawPrefix,
                                checkedOutAt: .now, folderName: "", localFolder: local)
        index.save(try await reading(root, empty))
        await documents.clonesChanged()
    }

    /// What's in a local folder now.
    private func reading(_ root: URL, _ record: CloneRecord) async throws -> CloneRecord {
        try await serially(record.projectID) {
            var record = record
            let repository = try? GitRepository(at: root)
            let head = repository?.head()
            record.ref = .branch(head?.branch ?? "")
            record.commit = head?.commit ?? ""
            record.remoteRefs = repository?.allRefs()
            record.origin = repository?.originAddress().flatMap { RepoLink(remote: $0) }
            record.localSignature = LocalFiles.signature(of: LocalFiles.list(at: root, repository: repository))
            return record
        }
    }

    /// Reads a local folder again. Returns whether anything changed.
    @discardableResult
    func refreshLocal(projectID: String) async throws -> Bool {
        guard let old = index.record(forProject: projectID), let local = old.localFolder else { return false }
        guard let root = LocalFolderAccess.shared.url(of: local) else { throw LocalFolderError.unreachable(local.name) }
        var record = try await reading(root, old)
        guard record != old else { return false }
        record.checkedOutAt = .now
        index.save(record)  // its file list is read again
        await documents.clonesChanged()
        return true
    }

    private func localTree(_ record: CloneRecord) async throws -> ProjectTree {
        let root = index.folder(of: record)
        guard FileManager.default.fileExists(atPath: root.path) else {
            throw LocalFolderError.unreachable(record.localFolder?.name ?? "")
        }
        return try await serially(record.projectID) {
            LocalFiles.tree(of: LocalFiles.list(at: root, repository: try? GitRepository(at: root)))
        }
    }

    /// Checks out another branch or tag, and returns its file list. Downloads it only when `pulling`;
    /// otherwise throws `CloneError.notFetched` if it isn't here.
    @discardableResult
    func switchTo(_ ref: GitRef, projectID: String, rawPrefix: String, pulling: Bool = false,
                  progress: @escaping @Sendable (FetchProgress) -> Void = { _ in }) async throws -> ProjectTree {
        guard var record = index.record(forProject: projectID) else { throw CloneError.notCloned }
        let folder = index.folder(of: record)
        let token = pulling ? await GitHubAuth.shared.token() : nil
        let depth = record.depth
        let isClone = !record.isLocal && ref != record.ref
        // Refused when an uncommitted change would be overwritten.
        let (branch, commit, fetched) = try await serially(projectID) { () throws -> (String?, String, Bool) in
            let repository = try GitRepository(at: folder)
            var fetched = false
            if pulling || repository.fetchedCommit(of: ref) == nil {
                guard pulling else { throw CloneError.notFetched(ref.name) }
                try repository.fetch(ref, depth: depth, token: token, progress: progress, isCancelled: { Task.isCancelled })
                fetched = true
            }
            // A clone's own branch may be old: made again from the fetched one (it never has commits of
            // its own).
            if isClone { repository.forgetBranch(ref) }
            let (branch, commit) = try repository.switchWorkingTree(to: ref, progress: fetched ? Self.checkingOut(progress) : nil)
            return (branch, commit, fetched)
        }
        record.ref = branch.map { .branch($0) } ?? ref
        record.commit = commit
        record.rawPrefix = rawPrefix
        record.localSignature = nil
        record.checkedOutAt = .now
        index.save(record)
        if fetched { await noteFetched([ref], projectID: projectID) }
        await documents.clonesChanged()
        return try await tree(projectID: projectID)
    }

    func tree(projectID: String) async throws -> ProjectTree {
        guard let record = index.record(forProject: projectID) else { throw CloneError.notCloned }
        if record.isLocal { return try await localTree(record) }
        let folder = index.folder(of: record)
        let ref = record.ref
        return try await serially(projectID) { try GitRepository(at: folder).tree(of: ref) }
    }

    /// The branches and tags the clone has, less the branches the remote has newer commits on (as last
    /// listed).
    func fetchedRefs(projectID: String) async -> Set<String> {
        guard let record = index.record(forProject: projectID) else { return [] }
        // A local folder has every branch it lists: none to pull.
        if record.isLocal, let refs = record.remoteRefs { return Set(refs.branches + refs.tags) }
        let folder = index.folder(of: record)
        let listed = record.remoteRefs?.commits ?? [:]
        return (try? await serially(projectID) { () throws -> Set<String> in
            let repository = try GitRepository(at: folder)
            return repository.fetchedRefNames().filter { !repository.isBehind($0, listed) }
        }) ?? []
    }

    /// The downloaded branches' latest commits here: the remote may have newer ones.
    func latestCommits(projectID: String) async -> [String: GitCommit] {
        guard let record = index.record(forProject: projectID), let refs = record.remoteRefs else { return [:] }
        let names = refs.branches
        let folder = index.folder(of: record)
        let isLocal = record.isLocal
        return (try? await serially(projectID) { () throws -> [String: GitCommit] in
            let repository = try GitRepository(at: folder)
            var commits: [String: GitCommit] = [:]
            for name in names {
                let commit = isLocal ? repository.fetchedCommit(of: .branch(name)) : repository.originCommit(of: .branch(name))
                commits[name] = commit.flatMap { try? repository.commit($0) }
            }
            return commits
        }) ?? [:]
    }

    /// Which of these downloaded branches are in `base`: their commits or, in a clone, their changes
    /// (squashed). One with nothing of its own yet isn't.
    func merged(_ names: [String], into base: String, projectID: String) async -> Set<String> {
        guard let record = index.record(forProject: projectID) else { return [] }
        let folder = index.folder(of: record)
        let isLocal = record.isLocal
        return (try? await serially(projectID) { () throws -> Set<String> in
            let repository = try GitRepository(at: folder)
            func commit(of name: String) -> String? {
                isLocal ? repository.fetchedCommit(of: .branch(name)) : repository.originCommit(of: .branch(name))
            }
            guard let baseCommit = commit(of: base) else { return [] }
            return Set(names.filter { name in
                guard let head = commit(of: name), head != baseCommit else { return false }
                return repository.mergeBase(baseCommit, head) == head
                    || !isLocal && repository.hasChanges(of: head, in: baseCommit)
            })
        }) ?? []
    }

    /// The remote's list may be older than what was just fetched: it gets those commits.
    private func noteFetched(_ refs: [GitRef], projectID: String) async {
        guard let record = index.record(forProject: projectID), !record.isLocal else { return }
        let folder = index.folder(of: record)
        let commits = (try? await serially(projectID) { () throws -> [String: String] in
            let repository = try GitRepository(at: folder)
            var commits: [String: String] = [:]
            for case .branch(let name) in refs { commits[name] = repository.originCommit(of: .branch(name)) }
            return commits
        }) ?? [:]
        guard var latest = index.record(forProject: projectID), latest.remoteRefs?.commits != nil else { return }
        for (name, commit) in commits { latest.remoteRefs?.commits?[name] = commit }
        index.save(latest)
    }

    /// Lists the remote's branches and tags again, and deletes the downloaded ones it doesn't have
    /// (except the one checked out). Nothing is downloaded.
    @discardableResult
    func refreshRefs(projectID: String) async throws -> ProjectRefs {
        guard let record = index.record(forProject: projectID) else { throw CloneError.notCloned }
        let folder = index.folder(of: record)
        let token = await GitHubAuth.shared.token()
        let ref = record.ref
        let refs = try await serially(projectID) { () throws -> ProjectRefs in
            let repository = try GitRepository(at: folder)
            let refs = try repository.remoteRefs(token: token)
            repository.pruneRefs(notIn: refs, keeping: ref)
            return refs
        }
        try await keepRefs(refs, projectID: projectID)
        return index.record(forProject: projectID)?.remoteRefs ?? refs
    }

    /// A local folder's own, not one of its `origin`.
    func deleteBranch(_ name: String, projectID: String) async throws {
        guard let record = index.record(forProject: projectID) else { throw CloneError.notCloned }
        let folder = index.folder(of: record)
        try await serially(projectID) { try GitRepository(at: folder).deleteBranch(name) }
        try await refreshLocal(projectID: projectID)
    }

    /// A clone's list is the remote's; a local folder's, its own branches (`git branch -a`).
    private func keepRefs(_ refs: ProjectRefs?, projectID: String) async throws {
        guard var latest = index.record(forProject: projectID) else { return }
        if latest.isLocal {
            try await refreshLocal(projectID: projectID)
        } else if let refs {
            latest.remoteRefs = refs
            index.save(latest)
        }
    }

    /// `git pull --prune --ff-only`, in a clone or a local folder. The new commits are marked
    /// (`UnseenCommits`). Refused over an uncommitted change it would overwrite, or commits of the
    /// branch's own. The other downloaded branches' new commits are fetched too, nothing more. Returns
    /// whether anything changed in what's checked out.
    @discardableResult
    func pull(projectID: String, progress: @escaping @Sendable (FetchProgress) -> Void = { _ in }) async throws -> Bool {
        guard let before = index.record(forProject: projectID) else { throw CloneError.notCloned }
        // A folder without Git: there's only reading it again.
        guard index.isRepository(before) else { return try await refreshLocal(projectID: projectID) }
        let folder = index.folder(of: before)
        let token = await GitHubAuth.shared.token()
        let ref = before.ref
        let startDepth = before.depth
        let commit: String, depth: Int?, new: [String]
        do {
            // Listed first: offline or refused, the fetch below fails, and nothing is pruned.
            let refs = try? await serially(projectID) {
                let repository = try GitRepository(at: folder)
                let refs = try repository.remoteRefs(token: token)
                repository.pruneRefs(notIn: refs, keeping: ref)
                return refs
            }
            if let refs {
                try await keepRefs(refs, projectID: projectID)
                let names = if case .tag = ref { refs.tags } else { refs.branches }
                if !names.contains(ref.name) { throw CloneError.deletedOnRemote(ref.name) }
            }
            (commit, depth, new) = try await serially(projectID) { () throws -> (String, Int?, [String]) in
                let repository = try GitRepository(at: folder)
                let old = repository.resolve(.checkedOut)
                var depth = startDepth
                func fetch() throws {
                    try repository.fetch(ref, depth: depth, token: token, progress: progress, isCancelled: { Task.isCancelled })
                }
                try fetch()
                // More new commits than the clone is deep: deeper, until they reach the old one.
                for step in [Self.historyStep, Self.deepenStep] {
                    guard let current = depth, let old, let latest = repository.originCommit(of: ref),
                          repository.mergeBase(old, latest) == nil
                    else { break }
                    depth = current + step
                    try fetch()
                }
                try repository.switchWorkingTree(to: ref)  // a clone from before checked out no branch of its own
                let commit = try repository.fastForward(progress: Self.checkingOut(progress))
                // Last: one rebased onto this branch needs its new commits.
                let moved = (refs?.commits ?? [:]).filter { name, latest in
                    repository.originCommit(of: .branch(name)).map { $0 != latest } ?? false
                }
                // Failing, it's still pulled: they're fetched the next time.
                if !moved.isEmpty {
                    try? repository.fetchNew(Array(moved.keys), token: token, progress: progress, isCancelled: { Task.isCancelled })
                }
                guard let old, old != commit else { return (commit, depth, []) }
                return (commit, depth, try repository.commits(from: old, to: commit, limit: 500).commits
                    .filter { !$0.isMerge }.map(\.id))  // those have no posts
            }
        } catch {
            // Read again all the same (its edits).
            if before.isLocal { _ = try? await refreshLocal(projectID: projectID) }
            throw error
        }
        await UnseenCommits.shared.add(new, for: projectID)
        // Its edits too.
        if before.isLocal { return try await refreshLocal(projectID: projectID) || commit != before.commit }
        guard var record = index.record(forProject: projectID) else { return false }
        record.depth = depth
        if case .branch(let name) = ref { record.remoteRefs?.commits?[name] = commit }
        let isMoved = commit != record.commit
        if isMoved {
            record.commit = commit
            record.checkedOutAt = .now
        }
        index.save(record)
        if isMoved { await documents.clonesChanged() }
        return isMoved
    }

    /// A checkout's progress, reported as a download's last phase.
    private static func checkingOut(_ progress: @escaping @Sendable (FetchProgress) -> Void) -> @Sendable (Double) -> Void {
        { fraction in progress(FetchProgress(fraction: fraction, receivedBytes: 0, phase: .checkingOut)) }
    }

    // MARK: History
    // A Web project's history is `GitHubHistory`'s.

    func history(projectID: String, path: String, limit: Int = 500) async throws -> GitFileHistory {
        guard let record = index.record(forProject: projectID) else {
            return try await GitHubHistory.shared.log(projectID: projectID, path: path, limit: limit)
        }
        let folder = index.folder(of: record)
        return try await serially(projectID) {
            try GitRepository(at: folder).history(of: path, limit: limit)
        }
    }

    func log(projectID: String, limit: Int) async throws -> GitFileHistory {
        guard let record = index.record(forProject: projectID) else {
            return try await GitHubHistory.shared.log(projectID: projectID, limit: limit)
        }
        let folder = index.folder(of: record)
        return try await serially(projectID) {
            try GitRepository(at: folder).log(limit: limit)
        }
    }

    /// Fetches `historyStep` older commits of the checked-out branch or tag.
    func loadMoreHistory(projectID: String,
                         progress: @escaping @Sendable (FetchProgress) -> Void = { _ in }) async throws {
        guard var record = index.record(forProject: projectID), let depth = record.depth else { return }
        let folder = index.folder(of: record)
        let token = await GitHubAuth.shared.token()
        let deeper = depth + Self.historyStep
        let ref = record.ref
        try await serially(projectID) {
            try GitRepository(at: folder).fetch(ref, depth: deeper, token: token, progress: progress,
                                                isCancelled: { Task.isCancelled })
        }
        record.depth = deeper
        index.save(record)
        await noteFetched([ref], projectID: projectID)
    }

    // MARK: Comparing

    /// Works out a comparison in the clone, offline. Throws `.notFetched` for a side it doesn't have,
    /// `.historyTooShort` when where they split isn't downloaded.
    func compare(_ comparison: GitComparison, projectID: String) async throws -> ResolvedComparison {
        guard let record = index.record(forProject: projectID) else {
            return try await GitHubHistory.shared.compare(comparison, projectID: projectID)
        }
        let folder = index.folder(of: record)
        let isLocal = record.isLocal
        let listed = record.remoteRefs?.commits ?? [:]
        return try await serially(projectID) { () throws -> ResolvedComparison in
            let repository = try GitRepository(at: folder)
            // A clone's branch is the one fetched, at the remote's latest commit (as last listed).
            func commit(of side: GitSide) throws -> String {
                let commit: String?
                if !isLocal, case .branch(let name) = side {
                    commit = repository.isBehind(name, listed) ? nil : repository.originCommit(of: .branch(name))
                } else {
                    commit = repository.resolve(side)
                }
                guard let commit else { throw CloneError.notFetched(side.label) }
                return commit
            }
            let base = try commit(of: comparison.base)
            let head = try commit(of: comparison.head)
            guard let split = repository.mergeBase(base, head) else { throw CloneError.historyTooShort }
            let (commits, hasMore) = try repository.commits(from: split, to: head, limit: 200)
            return ResolvedComparison(comparison: comparison, before: split, after: head,
                                      commits: commits, hasMoreCommits: hasMore)
        }
    }

    func changes(projectID: String, from before: String, to after: String) async throws -> [GitChange] {
        guard let record = index.record(forProject: projectID) else {
            return try await GitHubHistory.shared.changes(projectID: projectID, from: before, to: after)
        }
        let folder = index.folder(of: record)
        return try await serially(projectID) { try GitRepository(at: folder).changes(from: before, to: after) }
    }

    func patch(projectID: String, from before: String, to after: String, path: String,
               wholeFile: Bool = false) async throws -> String {
        guard let record = index.record(forProject: projectID) else {
            // GitHub's patches always have 3 lines around each change.
            return try await GitHubHistory.shared.patch(projectID: projectID, from: before, to: after, path: path)
        }
        let folder = index.folder(of: record)
        return try await serially(projectID) {
            try GitRepository(at: folder).patch(from: before, to: after, path: path, wholeFile: wholeFile)
        }
    }

    /// Downloads a branch or tag without checking it out.
    func fetchRef(_ ref: GitRef, projectID: String,
                  progress: @escaping @Sendable (FetchProgress) -> Void) async throws {
        guard let record = index.record(forProject: projectID) else { throw CloneError.notCloned }
        let folder = index.folder(of: record)
        let token = await GitHubAuth.shared.token()
        let depth = record.depth
        try await serially(projectID) {
            try GitRepository(at: folder).fetch(ref, depth: depth, token: token, progress: progress,
                                                isCancelled: { Task.isCancelled })
        }
        await noteFetched([ref], projectID: projectID)
    }

    /// `git fetch --prune`. Nothing is checked out.
    func fetchAll(projectID: String, progress: @escaping @Sendable (FetchProgress) -> Void) async throws {
        let refs = try await refreshRefs(projectID: projectID)
        guard let record = index.record(forProject: projectID) else { throw CloneError.notCloned }
        let folder = index.folder(of: record)
        let token = await GitHubAuth.shared.token()
        try await serially(projectID) {
            try GitRepository(at: folder).fetchNew(["*"], token: token, progress: progress, isCancelled: { Task.isCancelled })
        }
        await noteFetched(refs.branches.map { .branch($0) }, projectID: projectID)
    }

    /// Downloads what a comparison needs: each side, then older history until where they split is in.
    func download(for comparison: GitComparison, projectID: String,
                  progress: @escaping @Sendable (FetchProgress) -> Void) async throws {
        let refs = [comparison.base, comparison.head].compactMap(\.ref)
        let fetched = await fetchedRefs(projectID: projectID)
        for ref in refs where !fetched.contains(ref.name) {
            try await fetchRef(ref, projectID: projectID, progress: progress)
        }
        var depth = index.record(forProject: projectID)?.depth
        while true {
            do {
                _ = try await compare(comparison, projectID: projectID)
                return
            } catch CloneError.historyTooShort, CloneError.notFetched {
                // Older history: where they split, or a commit side, is further back.
            }
            guard depth != nil else { return }  // the whole history is in: nothing more to fetch
            try await loadMoreHistory(for: refs, projectID: projectID, progress: progress)
            let deeper = index.record(forProject: projectID)?.depth
            guard deeper != depth else { return }
            depth = deeper
            try Task.checkCancellation()
        }
    }

    /// More history, so where a comparison's sides split can be found.
    func loadMoreHistory(for refs: [GitRef], projectID: String,
                         progress: @escaping @Sendable (FetchProgress) -> Void) async throws {
        guard var record = index.record(forProject: projectID) else { return }
        let folder = index.folder(of: record)
        let token = await GitHubAuth.shared.token()
        // A clone with all its history (no depth) gets all of theirs too.
        let deeper = record.depth.map { $0 + Self.deepenStep }
        let all = Array(Set(refs + [record.ref]))
        try await serially(projectID) {
            let repository = try GitRepository(at: folder)
            for ref in all {
                try repository.fetch(ref, depth: deeper, token: token, progress: progress,
                                     isCancelled: { Task.isCancelled })
            }
        }
        record.depth = deeper
        index.save(record)
        await noteFetched(all, projectID: projectID)
    }

    /// At the checked-out commit.
    func blame(projectID: String, path: String) async throws -> [GitBlameHunk] {
        guard let record = index.record(forProject: projectID) else { throw CloneError.notCloned }
        let folder = index.folder(of: record)
        // In a line of their own: a big file's takes long, and nothing else should wait for it.
        return try await serially("blame:" + projectID) {
            try Task.checkCancellation()
            return try GitRepository(at: folder).blame(of: path)
        }
    }

    func commit(projectID: String, id: String) async throws -> GitCommit {
        guard let record = index.record(forProject: projectID) else {
            return try await GitHubHistory.shared.commit(projectID: projectID, id: id)
        }
        let folder = index.folder(of: record)
        return try await serially(projectID) {
            let repository = try GitRepository(at: folder)
            guard let commit = try? repository.commit(id) else { throw CloneError.missingCommit(id) }
            return commit
        }
    }

    func changes(projectID: String, commit: String) async throws -> [GitChange] {
        guard let record = index.record(forProject: projectID) else {
            return try await GitHubHistory.shared.changes(projectID: projectID, commit: commit)
        }
        let folder = index.folder(of: record)
        return try await serially(projectID) { try GitRepository(at: folder).changes(in: commit) }
    }

    func patch(projectID: String, commit: String, path: String, wholeFile: Bool = false) async throws -> String {
        guard let record = index.record(forProject: projectID) else {
            return try await GitHubHistory.shared.patch(projectID: projectID, commit: commit, path: path)
        }
        let folder = index.folder(of: record)
        return try await serially(projectID) {
            try GitRepository(at: folder).patch(in: commit, path: path, wholeFile: wholeFile)
        }
    }

    // MARK: Running

    /// Off the main thread, after the project's previous operation.
    private func serially<Result: Sendable>(_ projectID: String,
                                            _ work: @escaping @Sendable () throws -> Result) async throws -> Result {
        let previous = running[projectID]
        let task = Task.detached(priority: .userInitiated) { () -> Swift.Result<Result, any Error> in
            await previous?.value
            return Swift.Result { try work() }
        }
        running[projectID] = Task { _ = await task.value }
        return try await withTaskCancellationHandler {
            try await task.value.get()
        } onCancel: {
            task.cancel()
        }
    }
}

/// Counts each project's changes, for the views showing it to follow.
@MainActor @Observable
final class CloneChanges {
    static let shared = CloneChanges()

    /// Cloned, pulled, something downloaded, another branch checked out, or the clone deleted.
    private(set) var changes: [String: Int] = [:]
    /// The filter changed (editing it ended with other patterns): the Code level indexes again.
    private(set) var filters: [String: Int] = [:]
    func didChange(_ projectID: String) {
        ProjectSizes.shared.invalidate(projectID)
        changes[projectID, default: 0] += 1
    }

    func didChangeFilter(_ projectID: String) {
        filters[projectID, default: 0] += 1
    }
}
