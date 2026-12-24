import CryptoKit
import Foundation
import Observation

/// A project cloned with Git (Clone, in the Project tab): which branch or tag, how much history,
/// and where its files are on this device.
nonisolated struct CloneRecord: Codable, Equatable, Sendable {
    let projectID: String
    var ref: GitRef
    /// The commit checked out.
    var commit: String
    /// How many commits were fetched (`nil`: all of them).
    var depth: Int?
    /// The project's raw file address at `ref`, up to the repository's root
    /// (`https://raw.githubusercontent.com/owner/repo/main/`). Files under it are read from the
    /// clone instead of being downloaded.
    var rawPrefix: String
    var checkedOutAt: Date
    /// The clone's folder under `CloneIndex.directory`.
    let folderName: String
    /// The remote's branches and tags, listed (not downloaded) when cloning and on each fetch:
    /// the project's branch menu, without GitHub's API.
    var remoteRefs: ProjectRefs? = nil
    /// A folder on this device (`ProjectSource.local`): not a clone of gitty's, but read,
    /// switched, fetched and pulled the same way, where it is. gitty never deletes it.
    var localFolder: LocalFolder? = nil
    /// A local folder's files when it was last read (`LocalFiles.signature`): a refresh that
    /// finds the same changes nothing.
    var localSignature: String? = nil

    var isLocal: Bool { localFolder != nil }

    /// The remote's branch, as last listed, isn't at the commit checked out: Pull has something.
    var hasNewCommits: Bool {
        guard case .branch(let name) = ref, let latest = remoteRefs?.commits?[name] else { return false }
        return latest != commit
    }
}

extension ProjectInfo {
    /// Its icon: a folder on this device, a clone (on this device too), or a Web project, read
    /// file by file from GitHub.
    static func symbolImage(forID id: String) -> String {
        if id.hasPrefix("local/") { return "folder" }
        return CloneIndex.shared.record(forProject: id) != nil ? "shippingbox" : "globe"
    }

    var symbolImage: String { Self.symbolImage(forID: id) }
}

/// Which projects are cloned, and their files: read by `DocumentStore` (from any thread) so a
/// cloned project's files come from the clone.
nonisolated final class CloneIndex: @unchecked Sendable {
    static let shared = CloneIndex()

    static let defaultDirectory = URL.applicationSupportDirectory.appending(path: "Clones", directoryHint: .isDirectory)

    let directory: URL
    private let lock = NSLock()
    private var records: [String: CloneRecord]?
    /// Each clone's files (raw URLs), listed once per checkout.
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

    /// The clone's folder: its working tree, with `.git` inside. A local folder's is where it
    /// is on this device.
    func folder(of record: CloneRecord) -> URL {
        if let local = record.localFolder {
            return LocalFolderAccess.shared.url(of: local)
                ?? directory.appending(path: "unreachable-\(local.id.uuidString)", directoryHint: .isDirectory)
        }
        return directory.appending(path: record.folderName, directoryHint: .isDirectory)
    }

    /// Whether the project has Git's history (a local folder may be a plain folder).
    func isRepository(_ record: CloneRecord) -> Bool {
        guard record.isLocal else { return true }
        return FileManager.default.fileExists(atPath: folder(of: record).appending(path: ".git").path)
    }

    static func folderName(for projectID: String) -> String {
        SHA256.hash(data: Data(projectID.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    /// The clone a file address is in, and the file's path inside the repository.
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

    /// A cloned file, read from the clone, as if it had been downloaded (when it was checked
    /// out). `nil` if the address isn't in a clone, or the clone doesn't have that file.
    func document(for url: URL) -> StoredDocument? {
        guard let (record, path) = location(of: url) else { return nil }
        let file = folder(of: record).appending(path: path)
        guard let data = try? Data(contentsOf: file, options: .mappedIfSafe) else { return nil }
        return StoredDocument(url: url, data: data, metadata: metadata(url, record))
    }

    /// How many projects are cloned and the space their clones take (files and Git's data), for
    /// Settings. Goes through every file: call it off the main thread. (Local folders aren't
    /// gitty's to count.)
    func storageUsage() -> (count: Int, bytes: Int64) {
        let records = allRecords().filter { !$0.isLocal }
        return (records.count, records.reduce(0) { $0 + bytes(of: $1) })
    }

    /// The space one clone takes: its files and Git's data. Off the main thread.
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

    /// Every file in the clones, as saved documents (for the project's symbols, and the saved
    /// marks in the Project tab).
    func allFiles() -> [DocumentMetadata] {
        allRecords().flatMap { files(of: $0) }
    }

    /// A clone's files, in Git's order (`GitRepository.checkedOutFilePaths`): listed once per
    /// checkout.
    func files(of record: CloneRecord) -> [DocumentMetadata] {
        if let list = lock.withLock({ fileLists[record.projectID] }) { return list }
        let root = folder(of: record)
        // A local folder: what's there now (not just what's committed), less what Git ignores.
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

    /// The files in a clone's folder, if Git couldn't say (in no particular order).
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
    /// The project is at a commit, not a branch or tag.
    case notABranchOrTag(String)
    case notCloned
    /// The clone hasn't downloaded this branch or tag: pull it first.
    case notFetched(String)
    /// The downloaded history doesn't go back far enough (to where two branches split).
    case historyTooShort
    /// The branch or tag checked out isn't on GitHub any more (what was downloaded stays).
    case deletedOnRemote(String)

    var errorDescription: String? {
        switch self {
        case .notABranchOrTag(let ref):
            "“\(ref)” isn’t a branch or tag. Choose a branch or tag to clone."
        case .notCloned:
            "This project isn’t cloned."
        case .notFetched(let ref):
            "“\(ref)”’s latest commit isn’t downloaded."
        case .historyTooShort:
            "The downloaded history doesn’t go back to where they split. Load more history to compare them."
        case .deletedOnRemote(let ref):
            "“\(ref)” was deleted on GitHub. You can keep reading it here, or switch to another branch."
        }
    }
}

/// Clones projects (shallow: just the latest commit), switches them between branches and tags,
/// and reads their history. Git work runs off the main thread, one operation per project at a
/// time.
actor CloneStore {
    static let shared = CloneStore()

    /// The first clone: the latest commit only.
    static let initialDepth = 1
    /// How many more commits a comparison's Load More History fetches.
    static let deepenStep = 100
    /// How many older commits a history's Fetch Older fetches: few, so it's quick (each one
    /// brings the files it changed).
    static let historyStep = 10

    private let index: CloneIndex
    private let documents: DocumentStore
    /// Projects with an operation running (each one's operations wait for the one before).
    private var running: [String: Task<Void, Never>] = [:]

    init(index: CloneIndex = .shared, documents: DocumentStore = .shared) {
        self.index = index
        self.documents = documents
    }

    func record(forProject projectID: String) -> CloneRecord? {
        index.record(forProject: projectID)
    }

    /// Clones the project at its branch or tag (with none yet, the default branch), the latest
    /// commit only, then reads its files from the clone: the files downloaded one by one are
    /// deleted.
    /// - Parameter progress: how far the download has got.
    func clone(_ project: ProjectInfo, progress: @escaping @Sendable (FetchProgress) -> Void) async throws {
        guard let link = project.link, let remote = link.forge.cloneURL(owner: link.owner, repo: link.repo) else {
            throw CloneError.notABranchOrTag(project.ref ?? "")
        }
        let token = await GitHubAuth.shared.token()  // sent to GitHub only (`GitRepository.fetch`)
        let folderName = CloneIndex.folderName(for: project.id)
        let folder = index.directory.appending(path: folderName, directoryHint: .isDirectory)
        let depth = Self.initialDepth

        // The remote's branches and tags, from Git itself: whether the project's is a branch
        // or a tag, and the branch menu from now on.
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

    /// Deletes the clone. The project's files download one by one again when opened. A local
    /// folder is only forgotten: it's yours, and stays where it is.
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

    /// A local folder just added as a project: read from where it is, from now on.
    func addLocal(_ project: ProjectInfo) async throws {
        guard let local = project.localFolder, let rawPrefix = project.rawURL(for: "")?.absoluteString else { return }
        guard let root = LocalFolderAccess.shared.url(of: local) else { throw LocalFolderError.unreachable(local.name) }
        let (branch, commit, refs, signature) = try await serially(project.id) { () -> (String?, String?, ProjectRefs?, String) in
            let repository = try? GitRepository(at: root)
            let head = repository?.head()
            let items = LocalFiles.list(at: root, repository: repository)
            return (head?.branch, head?.commit, repository?.allRefs(), LocalFiles.signature(of: items))
        }
        index.save(CloneRecord(projectID: project.id, ref: .branch(branch ?? ""), commit: commit ?? "", depth: nil,
                               rawPrefix: rawPrefix, checkedOutAt: .now, folderName: "", remoteRefs: refs,
                               localFolder: local, localSignature: signature))
        await documents.clonesChanged()
    }

    /// Reads a local folder again (pull down, Refresh, or coming back to the app): its files, its
    /// branch and its branches. Returns whether anything changed.
    @discardableResult
    func refreshLocal(projectID: String) async throws -> Bool {
        guard var record = index.record(forProject: projectID), let local = record.localFolder else { return false }
        guard let root = LocalFolderAccess.shared.url(of: local) else { throw LocalFolderError.unreachable(local.name) }
        let (branch, commit, refs, signature) = try await serially(projectID) { () -> (String?, String?, ProjectRefs?, String) in
            let repository = try? GitRepository(at: root)
            let head = repository?.head()
            let items = LocalFiles.list(at: root, repository: repository)
            return (head?.branch, head?.commit, repository?.allRefs(), LocalFiles.signature(of: items))
        }
        let ref = GitRef.branch(branch ?? "")
        guard signature != record.localSignature || ref != record.ref || (commit ?? "") != record.commit
                || refs != record.remoteRefs
        else { return false }
        record.ref = ref
        record.commit = commit ?? ""
        record.remoteRefs = refs
        record.localSignature = signature
        record.checkedOutAt = .now
        index.save(record)  // its file list is read again
        await documents.clonesChanged()
        return true
    }

    /// Every local folder read again (coming back to the app): the ones that changed.
    func refreshLocalFolders() async -> [String] {
        var changed: [String] = []
        for record in index.allRecords() where record.isLocal {
            if (try? await refreshLocal(projectID: record.projectID)) == true { changed.append(record.projectID) }
        }
        return changed
    }

    /// A local folder's file list as it is now.
    private func localTree(_ record: CloneRecord) async throws -> ProjectTree {
        let root = index.folder(of: record)
        guard FileManager.default.fileExists(atPath: root.path) else {
            throw LocalFolderError.unreachable(record.localFolder?.name ?? "")
        }
        return try await serially(record.projectID) {
            LocalFiles.tree(of: LocalFiles.list(at: root, repository: try? GitRepository(at: root)))
        }
    }

    /// Switches the clone to another branch or tag, and returns its file list (from the clone).
    /// One it has downloaded before is just checked out, offline, as it was fetched then; one it
    /// hasn't is downloaded only when `pulling` (its latest commits), otherwise it throws
    /// `CloneError.notFetched`.
    /// - Parameter rawPrefix: the project's raw file address at the new ref.
    @discardableResult
    func switchTo(_ ref: GitRef, projectID: String, rawPrefix: String, pulling: Bool = false,
                  progress: @escaping @Sendable (FetchProgress) -> Void = { _ in }) async throws -> ProjectTree {
        guard var record = index.record(forProject: projectID) else { throw CloneError.notCloned }
        let folder = index.folder(of: record)
        let token = pulling ? await GitHubAuth.shared.token() : nil
        let depth = record.depth
        let isClone = !record.isLocal && ref != record.ref
        // Checked out like `git checkout`, a clone and your folder alike (refused when an
        // uncommitted change would be overwritten).
        let (branch, commit, fetched) = try await serially(projectID) { () throws -> (String?, String, Bool) in
            let repository = try GitRepository(at: folder)
            var fetched = false
            if pulling || repository.fetchedCommit(of: ref) == nil {
                guard pulling else { throw CloneError.notFetched(ref.name) }
                try repository.fetch(ref, depth: depth, token: token, progress: progress, isCancelled: { Task.isCancelled })
                fetched = true
            }
            // A clone's own branch from the last time it was here is where it was then: made
            // again from the one fetched since (it never has commits of its own).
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

    /// The file list at the clone's branch or tag, from the clone.
    func tree(projectID: String) async throws -> ProjectTree {
        guard let record = index.record(forProject: projectID) else { throw CloneError.notCloned }
        if record.isLocal { return try await localTree(record) }
        let folder = index.folder(of: record)
        let ref = record.ref
        return try await serially(projectID) { try GitRepository(at: folder).tree(of: ref) }
    }

    /// The branches and tags the clone has downloaded (by name), for the branch menu, but not a
    /// branch the remote has newer commits on (as last listed): from the clone's own refs, so a
    /// clone made before the list was kept has them too.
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

    /// When each downloaded branch's latest commit was made, for the most recent ones first.
    func branchDates(projectID: String) async -> [String: Date] {
        guard let record = index.record(forProject: projectID), let refs = record.remoteRefs else { return [:] }
        let fetched = await fetchedRefs(projectID: projectID)
        let names = refs.branches.filter(fetched.contains)
        let folder = index.folder(of: record)
        let isLocal = record.isLocal
        return (try? await serially(projectID) { () throws -> [String: Date] in
            let repository = try GitRepository(at: folder)
            var dates: [String: Date] = [:]
            for name in names {
                let commit = isLocal ? repository.fetchedCommit(of: .branch(name)) : repository.originCommit(of: .branch(name))
                dates[name] = commit.flatMap { try? repository.commit($0).date }
            }
            return dates
        }) ?? [:]
    }

    /// Which of these branches, all downloaded, are merged into `base`: their commits or, in a
    /// clone, their changes (squashed) are in it. One with nothing of its own yet isn't.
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

    /// Branches just fetched: the remote's list has the commits they're at now (it may have been
    /// listed before they moved there).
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

    /// Refresh in the branch picker: the remote's branches and tags listed again, and the
    /// downloaded ones it doesn't have any more deleted (except the one checked out). Nothing
    /// is downloaded.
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

    /// The branch menu's list after asking the remote: a clone's is the remote's; your folder's,
    /// its own branches and those fetched (`git branch -a`), read again from it.
    private func keepRefs(_ refs: ProjectRefs?, projectID: String) async throws {
        guard var latest = index.record(forProject: projectID) else { return }
        if latest.isLocal {
            try await refreshLocal(projectID: projectID)
        } else if let refs {
            latest.remoteRefs = refs
            index.save(latest)
        }
    }

    /// Pull, like `git pull --prune --ff-only`, in a clone and your folder alike: lists the
    /// remote's branches and tags again (the downloaded ones it doesn't have any more go), fetches
    /// the branch's latest commits, and moves the branch forward to them, checked out safely. The
    /// new commits are marked (`UnseenCommits`). Refused (by libgit2) over an uncommitted change
    /// it would overwrite, and when the branch has commits of its own. Returns whether anything
    /// changed.
    /// - Throws: `CloneError.deletedOnRemote` when the one checked out is gone from the remote
    ///   (nothing to fetch; the remote's list is saved all the same).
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
                guard let old, old != commit else { return (commit, depth, []) }
                return (commit, depth, try repository.commits(from: old, to: commit, limit: 500).commits.map(\.id))
            }
        } catch {
            // Your folder is read again all the same (its edits), offline or refused.
            if before.isLocal { _ = try? await refreshLocal(projectID: projectID) }
            throw error
        }
        await UnseenCommits.shared.add(new, for: projectID)
        // Your folder: read again, its edits too.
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
    // A project that isn't cloned (a Web project) has its history from GitHub's API instead:
    // `GitHubHistory`.

    /// The commits that changed a file (its path in the repository), newest first.
    func history(projectID: String, path: String, limit: Int = 500) async throws -> GitFileHistory {
        guard let record = index.record(forProject: projectID) else {
            return try await GitHubHistory.shared.log(projectID: projectID, path: path, limit: limit)
        }
        let folder = index.folder(of: record)
        return try await serially(projectID) {
            try GitRepository(at: folder).history(of: path, limit: limit)
        }
    }

    /// The checked-out branch or tag's commits, newest first.
    func log(projectID: String, limit: Int) async throws -> GitFileHistory {
        guard let record = index.record(forProject: projectID) else {
            return try await GitHubHistory.shared.log(projectID: projectID, limit: limit)
        }
        let folder = index.folder(of: record)
        return try await serially(projectID) {
            try GitRepository(at: folder).log(limit: limit)
        }
    }

    /// Fetches `historyStep` older commits of the checked-out branch or tag (only when asked:
    /// the history shows what's in the clone, offline). Cancelled with its task.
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

    /// Works out a comparison in the clone, offline: both sides' commits, where they split
    /// (for `.sinceSplit`) and the commits in between. Throws `CloneError.notFetched` for a side
    /// it doesn't have, and `.historyTooShort` when where they split isn't downloaded.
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
            let split = repository.mergeBase(base, head)
            let before: String
            switch comparison.mode {
            case .sinceSplit:
                guard let split else { throw CloneError.historyTooShort }
                before = split
            case .direct:
                before = base
            }
            let (commits, hasMore) = try repository.commits(from: split ?? base, to: head, limit: 200)
            return ResolvedComparison(comparison: comparison, before: before, after: head,
                                      afterCommit: try repository.commit(head), commits: commits,
                                      hasMoreCommits: hasMore)
        }
    }

    /// The files that differ from one commit to another.
    func changes(projectID: String, from before: String, to after: String) async throws -> [GitChange] {
        guard let record = index.record(forProject: projectID) else {
            return try await GitHubHistory.shared.changes(projectID: projectID, from: before, to: after)
        }
        let folder = index.folder(of: record)
        return try await serially(projectID) { try GitRepository(at: folder).changes(from: before, to: after) }
    }

    /// - Parameter wholeFile: every line of the file around the changes, not just 3.
    func patch(projectID: String, from before: String, to after: String, path: String,
               wholeFile: Bool = false) async throws -> String {
        guard let record = index.record(forProject: projectID) else {
            // GitHub's patches have 3 lines around each change, whatever `wholeFile` asks.
            return try await GitHubHistory.shared.patch(projectID: projectID, from: before, to: after, path: path)
        }
        let folder = index.folder(of: record)
        return try await serially(projectID) {
            try GitRepository(at: folder).patch(from: before, to: after, path: path, wholeFile: wholeFile)
        }
    }

    /// Downloads a branch or tag into the clone (its latest commits, as many as the clone is
    /// deep), without checking it out: a comparison's side that wasn't there.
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

    /// Downloads a comparison's branches ahead of time. Older history, for where
    /// they split, only while the clone is shallow: a branch that shares none (`gh-pages`) would
    /// go on until all of it was in.
    func downloadForDiff(_ comparison: GitComparison, projectID: String,
                         progress: @escaping @Sendable (FetchProgress) -> Void) async throws {
        let refs = [comparison.base, comparison.head].compactMap(\.ref)
        let fetched = await fetchedRefs(projectID: projectID)
        for ref in refs where !fetched.contains(ref.name) {
            try await fetchRef(ref, projectID: projectID, progress: progress)
        }
        do {
            _ = try await compare(comparison, projectID: projectID)
        } catch CloneError.historyTooShort {
            guard let depth = index.record(forProject: projectID)?.depth, depth < Self.deepenStep else { return }
            try await loadMoreHistory(for: refs, projectID: projectID, progress: progress)
        }
    }

    /// Everything a comparison needs that the clone doesn't have, in one go: each side's branch
    /// or tag (its latest commit), then older history a step at a time until where they split is
    /// in (or the whole history is). Cancelled with its task.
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

    /// More history for a comparison's branches and tags (and the checked-out one), so where
    /// they split can be found.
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

    /// Who last changed each run of a file's lines (its path in the repository), at the
    /// checked-out commit.
    func blame(projectID: String, path: String) async throws -> [GitBlameHunk] {
        guard let record = index.record(forProject: projectID) else { throw CloneError.notCloned }
        let folder = index.folder(of: record)
        return try await serially(projectID) { try GitRepository(at: folder).blame(of: path) }
    }

    func commit(projectID: String, id: String) async throws -> GitCommit {
        guard let record = index.record(forProject: projectID) else {
            return try await GitHubHistory.shared.commit(projectID: projectID, id: id)
        }
        let folder = index.folder(of: record)
        return try await serially(projectID) { try GitRepository(at: folder).commit(id) }
    }

    func changes(projectID: String, commit: String) async throws -> [GitChange] {
        guard let record = index.record(forProject: projectID) else {
            return try await GitHubHistory.shared.changes(projectID: projectID, commit: commit)
        }
        let folder = index.folder(of: record)
        return try await serially(projectID) { try GitRepository(at: folder).changes(in: commit) }
    }

    /// - Parameter wholeFile: every line of the file around the changes, not just 3.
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

    /// Runs `work` off the main thread after the project's previous operation has finished.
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

/// Pulls and downloads, for the views showing the project to follow: a pull changes the
/// checked-out files, and a comparison's Download brings branches in (the sidebar's list shows
/// it). Counted per project.
@MainActor @Observable
final class CloneChanges {
    static let shared = CloneChanges()

    private(set) var pulls: [String: Int] = [:]
    private(set) var fetches: [String: Int] = [:]
    /// The filter changed (editing it ended with other patterns): the Code level indexes again.
    private(set) var filters: [String: Int] = [:]
    /// The last branch or tag switch, per project: its files' addresses before and after (a
    /// GitHub project's have the branch in them; a local folder's stay the same).
    private(set) var switches: [String: RefSwitch] = [:]

    struct RefSwitch: Equatable {
        let count: Int
        let oldPrefix: String
        let newPrefix: String
    }

    func didSwitch(_ projectID: String, from oldPrefix: String, to newPrefix: String) {
        ProjectSizes.shared.invalidate(projectID)
        let count = (switches[projectID]?.count ?? 0) + 1
        switches[projectID] = RefSwitch(count: count, oldPrefix: oldPrefix, newPrefix: newPrefix)
    }

    func didPull(_ projectID: String) {
        ProjectSizes.shared.invalidate(projectID)
        pulls[projectID, default: 0] += 1
    }

    func didFetch(_ projectID: String) {
        fetches[projectID, default: 0] += 1
    }

    /// Delete Clone (the project's swipe in the sidebar): its section shows Clone again.
    private(set) var deletedClones: [String: Int] = [:]

    func didDeleteClone(_ projectID: String) {
        ProjectSizes.shared.invalidate(projectID)
        deletedClones[projectID, default: 0] += 1
    }

    func didChangeFilter(_ projectID: String) {
        filters[projectID, default: 0] += 1
    }
}
