import Foundation

/// A branch, a tag, a commit, or what's checked out.
nonisolated enum GitSide: Hashable, Codable, Sendable {
    case branch(String)
    case tag(String)
    case commit(String)
    case checkedOut

    var label: String {
        switch self {
        case .branch(let name), .tag(let name): name
        case .commit(let id): String(id.prefix(7))
        case .checkedOut: String(localized: "Checked Out")
        }
    }

    var systemImage: String {
        switch self {
        case .branch: "arrow.triangle.branch"
        case .tag: "tag"
        case .commit: "smallcircle.filled.circle"
        case .checkedOut: "checkmark.circle"
        }
    }

    init(_ ref: GitRef) {
        switch ref {
        case .branch(let name): self = .branch(name)
        case .tag(let name): self = .tag(name)
        }
    }

    /// `nil`: a commit or the checkout, which can't be fetched.
    var ref: GitRef? {
        switch self {
        case .branch(let name): .branch(name)
        case .tag(let name): .tag(name)
        case .commit, .checkedOut: nil
        }
    }

    /// 7 to 40 hexadecimal digits.
    static func commitHash(in text: String) -> String? {
        let hash = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard (7...40).contains(hash.count), hash.allSatisfy(\.isHexDigit) else { return nil }
        return hash
    }
}

/// What `head` changed since it split off `base` (`base...head`).
nonisolated struct GitComparison: Hashable, Sendable {
    var base: GitSide
    var head: GitSide

    var title: String { base.label + "..." + head.label }
}

/// Its diff starts from where the two split.
nonisolated struct ResolvedComparison: Hashable, Sendable {
    let comparison: GitComparison
    let before: String
    let after: String
    let afterCommit: GitCommit
    let commits: [GitCommit]
    let hasMoreCommits: Bool

    var title: String { comparison.title }
}
