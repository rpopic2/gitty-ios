import Foundation
import Observation

/// The commits Pull brought whose diffs haven't been opened yet, by project: a blue dot in
/// History, and on its row in the sidebar.
@MainActor @Observable
final class UnseenCommits {
    static let shared = UnseenCommits()
    private static let key = "unseenCommits"

    private var commits: [String: [String]] = UserDefaults.standard.dictionary(forKey: UnseenCommits.key) as? [String: [String]] ?? [:] {
        didSet { UserDefaults.standard.set(commits, forKey: Self.key) }
    }

    func add(_ ids: [String], for projectID: String) {
        guard !ids.isEmpty else { return }
        commits[projectID] = Array(Set(ids + (commits[projectID] ?? [])))
    }

    func ids(for projectID: String) -> Set<String> {
        Set(commits[projectID] ?? [])
    }

    func hasAny(in projectID: String) -> Bool {
        commits[projectID] != nil
    }

    /// Its diff opened.
    func markSeen(_ id: String, in projectID: String) {
        guard let ids = commits[projectID], ids.contains(id) else { return }
        let left = ids.filter { $0 != id }
        commits[projectID] = left.isEmpty ? nil : left
    }

    func markAllSeen(in projectID: String) {
        commits[projectID] = nil
    }
}
