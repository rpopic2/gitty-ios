import Foundation
import Observation

/// The commits Pull brought whose diffs or posts haven't been seen yet: a blue dot in History and search, and on the
/// Code level's bar until the project's page is opened.
@MainActor @Observable
final class UnseenCommits {
    static let shared = UnseenCommits()
    private static let key = "unseenCommits"

    private var commits: [String: [String]] = UserDefaults.standard.dictionary(forKey: UnseenCommits.key) as? [String: [String]] ?? [:] {
        didSet { UserDefaults.standard.set(commits, forKey: Self.key) }
    }

    /// Since the last ones came.
    private var opened: [String] = UserDefaults.standard.stringArray(forKey: "openedHistories") ?? [] {
        didSet { UserDefaults.standard.set(opened, forKey: "openedHistories") }
    }

    func add(_ ids: [String], for projectID: String) {
        guard !ids.isEmpty else { return }
        commits[projectID] = Array(Set(ids + (commits[projectID] ?? [])))
        opened.removeAll { $0 == projectID }
    }

    func ids(for projectID: String) -> Set<String> {
        Set(commits[projectID] ?? [])
    }

    func hasNew(in projectID: String) -> Bool {
        commits[projectID] != nil && !opened.contains(projectID)
    }

    func openedProject(_ projectID: String) {
        if hasNew(in: projectID) { opened.append(projectID) }
    }

    func markSeen(_ id: String, in projectID: String) {
        guard let ids = commits[projectID], ids.contains(id) else { return }
        let left = ids.filter { $0 != id }
        commits[projectID] = left.isEmpty ? nil : left
    }

    func forget(_ projectID: String) {
        commits[projectID] = nil
        opened.removeAll { $0 == projectID }
    }

    func markAllSeen(in projectID: String) {
        commits[projectID] = nil
    }
}
