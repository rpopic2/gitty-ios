import Foundation
import Observation

/// The commits Pull brought whose diffs or posts haven't been seen yet: a blue dot in a file's history and in search.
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

    func contains(_ id: String, in projectID: String) -> Bool {
        commits[projectID]?.contains(id) == true
    }

    func markSeen(_ id: String, in projectID: String) {
        guard let ids = commits[projectID], ids.contains(id) else { return }
        let left = ids.filter { $0 != id }
        commits[projectID] = left.isEmpty ? nil : left
    }

    func markAllSeen(in projectID: String) {
        commits[projectID] = nil
    }
}
