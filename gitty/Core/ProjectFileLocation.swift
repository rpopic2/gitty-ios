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
              url.absoluteString.hasPrefix(root)
        else { return nil }
        let relative = String(url.absoluteString.dropFirst(root.count))
        let path = relative.removingPercentEncoding ?? relative
        guard !path.isEmpty else { return nil }
        return ProjectFileLocation(project: project, path: path)
    }
}
