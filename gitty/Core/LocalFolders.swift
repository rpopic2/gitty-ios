import CryptoKit
import Foundation

/// A folder on this device that's a project, read where it is, uncommitted edits included.
nonisolated struct LocalFolder: Codable, Hashable, Sendable {
    let id: UUID
    var name: String
    var bookmark: Data
}

nonisolated enum LocalFolderError: LocalizedError, Equatable {
    /// Moved, deleted, or its drive is gone.
    case unreachable(String)
    /// Switching would overwrite them.
    case uncommittedChanges
    case noSuchBranch(String)
    /// A pull would need a merge: the branch has commits of its own.
    case diverged(String)

    var errorDescription: String? {
        switch self {
        case .unreachable(let name):
            "“\(name)” can’t be opened. It may have moved or been deleted: add it again from the sidebar."
        case .uncommittedChanges:
            "Some changes that aren’t committed would be overwritten. Commit or stash them, then switch branches."
        case .noSuchBranch(let name):
            "There’s no branch “\(name)” here."
        case .diverged(let name):
            "“\(name)” has commits that aren’t on the remote, so it can’t simply move forward. Merge or rebase it in Terminal, then refresh."
        }
    }
}

/// The folders picked, kept open while the app runs. Their files have `gitty-local://<id>/<path>`
/// addresses, the same wherever the folder is and whichever branch is checked out.
nonisolated final class LocalFolderAccess: @unchecked Sendable {
    static let shared = LocalFolderAccess()

    static let scheme = "gitty-local"

    private let lock = NSLock()
    private var urls: [UUID: URL] = [:]

    static func prefix(of id: UUID) -> String {
        "\(scheme)://\(id.uuidString.lowercased())/"
    }

    static func folder(picked url: URL) throws -> LocalFolder {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        let bookmark = try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        return LocalFolder(id: UUID(), name: url.lastPathComponent, bookmark: bookmark)
    }

    /// Opened for reading and writing (a checkout writes to it). `nil` if it can't be found.
    func url(of folder: LocalFolder) -> URL? {
        if let url = lock.withLock({ urls[folder.id] }) { return url }
        var isStale = false
        guard let url = try? URL(resolvingBookmarkData: folder.bookmark, options: [], relativeTo: nil,
                                 bookmarkDataIsStale: &isStale)
        else { return nil }
        _ = url.startAccessingSecurityScopedResource()  // for as long as the app runs
        lock.withLock { urls[folder.id] = url }
        return url
    }
}

/// Everything but `.git` and what Git ignores, in path order.
nonisolated enum LocalFiles {
    nonisolated struct Item: Sendable, Hashable {
        let path: String
        let size: Int
        let modified: Date?
    }

    static func list(at root: URL, repository: GitRepository?) -> [Item] {
        let rootPath = root.standardizedFileURL.path.hasSuffix("/")
            ? root.standardizedFileURL.path : root.standardizedFileURL.path + "/"
        let keys: [URLResourceKey] = [.isDirectoryKey, .isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        var items: [Item] = []
        // Goes into packages (`X.xcodeproj`) too.
        let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys)
        while let file = enumerator?.nextObject() as? URL {
            let path = file.standardizedFileURL.path
            guard path.hasPrefix(rootPath) else { continue }
            let relative = String(path.dropFirst(rootPath.count))
            let values = try? file.resourceValues(forKeys: Set(keys))
            if values?.isDirectory == true {
                if file.lastPathComponent == ".git" || repository?.isIgnored(relative + "/") == true {
                    enumerator?.skipDescendants()
                }
                continue
            }
            guard values?.isRegularFile == true, file.lastPathComponent != ".git",
                  repository?.isIgnored(relative) != true
            else { continue }
            items.append(Item(path: relative, size: values?.fileSize ?? 0, modified: values?.contentModificationDate))
        }
        return items.sorted { $0.path < $1.path }
    }

    static func tree(of items: [Item]) -> ProjectTree {
        var folders: Set<String> = []
        var entries: [ProjectTree.Entry] = []
        for item in items {
            var parts = item.path.split(separator: "/").dropLast()
            while !parts.isEmpty {
                let folder = parts.joined(separator: "/")
                guard folders.insert(folder).inserted else { break }
                entries.append(ProjectTree.Entry(path: folder, kind: .folder, sha: "", size: nil))
                parts = parts.dropLast()
            }
            entries.append(ProjectTree.Entry(path: item.path, kind: .file, sha: stamp(of: item), size: item.size))
        }
        return ProjectTree(entries: entries, truncated: false, etag: nil, fetchedAt: .now)
    }

    /// Changes whenever the file does.
    static func stamp(of item: Item) -> String {
        "\(item.modified?.timeIntervalSince1970 ?? 0)-\(item.size)"
    }

    /// Changes whenever any file is added, removed or changed.
    static func signature(of items: [Item]) -> String {
        // Not `Hasher`: this is saved, and that differs in each launch.
        var hash = SHA256()
        for item in items { hash.update(data: Data("\(item.path)\n\(stamp(of: item))\n".utf8)) }
        return Data(hash.finalize()).base64EncodedString()
    }
}
