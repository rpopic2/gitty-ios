import SwiftUI

/// A commit, a branch or an issue. As a bookmark, its `id` is in `ProjectBranches.bookmarked`.
enum PostItem: Identifiable {
    case commit(GitCommit)
    case branch(String)
    case issue(Issue)

    var id: String {
        switch self {
        case .commit(let commit): "commit:" + commit.id
        case .branch(let name): name
        case .issue(let issue): "issue:\(issue.id)"
        }
    }

    /// In the order of those about the same issue.
    enum Kind: CaseIterable {
        case issues, branches, commits, pullRequests
    }

    var kind: Kind {
        switch self {
        case .commit: .commits
        case .branch: .branches
        case .issue(let issue): issue.isPullRequest ? .pullRequests : .issues
        }
    }

    func date(in branches: ProjectBranches) -> Date? {
        switch self {
        case .commit(let commit): commit.date
        case .branch(let name): branches.dates[name]
        case .issue(let issue): issue.date
        }
    }

    /// The issues it's about, by number: its own too, as a squashed pull request's commit names it.
    var issueNumbers: [Int] {
        switch self {
        case .commit(let commit): Reference.issues(in: commit.summary, closing: false)
        case .branch: []
        case .issue(let issue) where issue.isPullRequest:
            [issue.id] + Reference.issues(in: issue.title, closing: false)
                + Reference.issues(in: String(issue.text.characters), closing: true)
        case .issue(let issue): [issue.id]
        }
    }

    static func read(_ id: String, projectID: String) async throws -> PostItem? {
        let parts = id.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return .branch(id) }
        if parts[0] == "commit" {
            return .commit(try await CloneStore.shared.commit(projectID: projectID, id: parts[1]))
        }
        guard parts[0] == "issue", let number = Int(parts[1]),
              let link = await ProjectStore.shared.project(id: projectID)?.forgeLink,
              let service = link.forge.issues(of: link) else { return nil }
        return .issue(try await service.issue(number))
    }
}

/// In a list of things to open: To Do, or what a search found.
struct PostRow: View {
    let title: String
    let detail: String
    let symbolImage: String
    var color = Color.secondary
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: symbolImage)
                    .foregroundStyle(color)
                    .frame(width: 20)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: title)
                        .font(.subheadline)
                        .foregroundStyle(Color.primary)
                        .lineLimit(2)
                    Text(verbatim: detail)
                        .font(.caption)
                        .foregroundStyle(Color.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                NavigationChevron()
            }
        }
        // Around the icon as around a blue dot (`newDotInsets`).
        .listRowInsets(EdgeInsets(top: 11, leading: 10, bottom: 11, trailing: 10))
    }
}

extension PostRow {
    init(_ item: PostItem, in branches: ProjectBranches, action: @escaping () -> Void) {
        let ago = item.date(in: branches)?.formatted(.relative(presentation: .named))
        switch item {
        case .commit(let commit):
            self.init(title: commit.summary, detail: [commit.author, commit.shortID, ago].compactMap { $0 }.joined(separator: " · "),
                      symbolImage: "plusminus", action: action)
        case .branch(let name):
            let merged = branches.merged.contains(name) ? String(localized: "Merged") : nil
            self.init(title: name, detail: [merged, ago ?? String(localized: "Branch")].compactMap { $0 }.joined(separator: " · "),
                      symbolImage: "arrow.triangle.branch", action: action)
        case .issue(let issue):
            self.init(title: issue.title, detail: ["#\(issue.id)", ago].compactMap { $0 }.joined(separator: " · "),
                      symbolImage: issue.symbolImage, color: issue.color, action: action)
        }
    }
}
