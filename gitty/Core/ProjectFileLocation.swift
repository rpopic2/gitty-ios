import Foundation

/// A file's project, and its path in the repository.
nonisolated struct ProjectFileLocation: Equatable, Sendable {
    let project: ProjectInfo
    /// From the repository's root, unescaped.
    let path: String

    /// `nil` for a file outside every project, or at a branch the project has left.
    static func locate(_ url: URL, in projects: [ProjectInfo]) -> ProjectFileLocation? {
        guard let project = ProjectSymbolIndex.project(containing: url, in: projects),
              let root = project.rawURL(for: "")?.absoluteString,
              let path = url.path(under: root), !path.isEmpty
        else { return nil }
        return ProjectFileLocation(project: project, path: path)
    }
}

nonisolated extension URL {
    /// From where a project's files start, as it's read. `nil`: it isn't there.
    func path(under prefix: String) -> String? {
        let address = absoluteString
        guard address.hasPrefix(prefix) else { return nil }
        let path = String(address.dropFirst(prefix.count))
        return path.removingPercentEncoding ?? path
    }
}
