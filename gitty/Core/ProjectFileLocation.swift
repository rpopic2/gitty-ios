import Foundation

/// Where a file address is in a project: the project, and the file's path in the repository
/// (for its history in the clone).
nonisolated struct ProjectFileLocation: Equatable, Sendable {
    let project: ProjectInfo
    /// From the repository's root (the folder a project starts at included), unescaped.
    let path: String

    /// `nil` for a file outside every project (or at a branch the project has since left).
    static func locate(_ url: URL, in projects: [ProjectInfo]) -> ProjectFileLocation? {
        guard let project = ProjectSymbolIndex.project(containing: url, in: projects),
              let root = project.rawURL(for: "")?.absoluteString,
              url.absoluteString.hasPrefix(root)
        else { return nil }
        let relative = String(url.absoluteString.dropFirst(root.count))
        let path = relative.removingPercentEncoding ?? relative
        guard !path.isEmpty else { return nil }
        return ProjectFileLocation(project: project, path: path)
    }
}
