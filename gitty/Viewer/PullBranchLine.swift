import SwiftUI

/// The branches of a project's pull requests, which the forge's list of issues leaves out. One for each
/// project.
@MainActor @Observable
final class PullBranches {
    private static var all: [String: PullBranches] = [:]

    static func of(_ projectID: String) -> PullBranches {
        if let branches = all[projectID] { return branches }
        let branches = PullBranches(projectID: projectID)
        all[projectID] = branches
        return branches
    }

    /// By number.
    private(set) var known: [Int: PullBranch] = [:]
    /// Only the latest, or the feed would list their branches until they're loaded.
    @ObservationIgnored private var saved: [Int: PullBranch] = [:]
    private let projectID: String

    private init(projectID: String) {
        self.projectID = projectID
        if let data = UserDefaults.standard.data(forKey: "pullBranches:" + projectID) {
            saved = (try? JSONDecoder().decode([Int: PullBranch].self, from: data)) ?? [:]
        }
        known = saved
    }

    /// Those a pull request came from.
    var names: Set<String> {
        Set(known.values.filter { !$0.isFork }.flatMap { [$0.name, "origin/" + $0.name] })  // a folder lists `origin/x`
    }

    /// Those that changed lately. Failing, the line just doesn't show.
    func loadLatest() async {
        guard let latest = try? await service()?.pullBranches() else { return }
        known.merge(latest) { $1 }
        guard latest != saved else { return }
        saved = latest
        UserDefaults.standard.set(try? JSONEncoder().encode(latest), forKey: "pullBranches:" + projectID)
    }

    func load(_ id: Int) async {
        if let branch = try? await service()?.pullBranch(of: id) { known[id] = branch }
    }

    /// The last pull request from a branch. Whether it's open is asked, unless it was merged.
    func latest(from name: String) async -> (id: Int, isMerged: Bool, isOpen: Bool)? {
        if known.isEmpty { await loadLatest() }
        guard let (id, branch) = known.filter({ $0.value.name == name && !$0.value.isFork }).max(by: { $0.key < $1.key })
        else { return nil }
        if branch.mergeCommit != nil { return (id, true, false) }
        let state = try? await service()?.issue(id).state
        return (id, state == .merged, state == .open || state == .draft)
    }

    private func service() async -> (any IssueService)? {
        let link = await ProjectStore.shared.project(id: projectID)?.forgeLink
        return link.flatMap { $0.forge.issues(of: $0) }
    }
}

/// A post's branch. Tapped, it shows what's changed there.
struct BranchLine: View {
    let name: String
    /// `nil`: nothing to show.
    let action: (() -> Void)?

    var body: some View {
        if let action {
            Button(action: action) {
                HStack(spacing: 4) {
                    label
                    NavigationChevron()
                }
                .contentShape(Rectangle().inset(by: -8))
            }
            .buttonStyle(.borderless)  // only the button, not the whole post
            .accessibilityHint("Shows its changes")
        } else {
            label
                .foregroundStyle(.secondary)
        }
    }

    private var label: some View {
        // Not a `Label`: a list gives its icon a wide column.
        Text("\(Image(systemName: "arrow.triangle.branch")) \(Text(verbatim: name))")
            .lineLimit(1)
            .truncationMode(.middle)
            .font(.footnote.monospaced())
    }
}

/// Over a pull request's text: its branch. Tapped, it shows what the pull request changes.
struct PullBranchLine: View {
    let issue: Issue
    let branches: ProjectBranches
    @Environment(DiffRequests.self) private var diffRequests: DiffRequests?

    var body: some View {
        if issue.isPullRequest, let branch = PullBranches.of(branches.projectID).known[issue.id] {
            BranchLine(name: branch.name, action: action(for: branch))
        }
    }

    private func action(for branch: PullBranch) -> (() -> Void)? {
        guard let source = source(of: branch) else { return nil }
        let name = if case .commit = source { issue.title } else { DiffSpec.name(for: source) }
        return { diffRequests?.showDiff(named: name, diff: DiffSpec(source: source)) }
    }

    /// `nil`: nothing here to compare.
    private func source(of branch: PullBranch) -> DiffSpec.Source? {
        // Merged, its branch has nothing the base doesn't, if it's still there.
        if let commit = branch.mergeCommit { return .commit(commit) }
        // One just made may not be listed yet, but it's there while the pull request is open.
        // (A folder lists `origin/x`.)
        let names = [branch.name, "origin/" + branch.name]
        guard !branch.isFork, issue.state != .closed || branches.refs?.branches.contains(where: names.contains) == true
        else { return nil }
        return .comparison(base: .branch(branch.base), head: .branch(branch.name))
    }
}
