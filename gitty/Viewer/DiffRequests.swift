import Foundation
import Observation

/// Diffs asked for from anywhere (a commit in History, a comparison chosen, a commit in a
/// diff's info): the Code level opens each as a page of its stack, then sets it back to `nil`.
@MainActor @Observable
final class DiffRequests {
    /// The diff to show next.
    private(set) var diffToShow: DiffToShow?
    /// Goes up with each one shown: the sheets it was chosen in (and the sidebar) close.
    private(set) var requestCount = 0
    /// Goes up when History should open again (a commit opened from it, gone back from).
    private(set) var historyRequestCount = 0
    /// The commit last opened from History: History opens again scrolled to it.
    private(set) var historyCommit: String?

    struct DiffToShow: Identifiable {
        let id = UUID()
        let name: String
        let diff: DiffSpec
        /// A file to open its card at, on top of the diff's page (its path in the repository).
        var path: String? = nil
        /// Where in that file (1-based, in the diff's newer version): its change on screen.
        var line: Int? = nil
        /// Its info comes up over it (a comparison just chosen: its sides and way of comparing
        /// can be changed there).
        var showsInfo = false
        /// Chosen in History: going back from its page opens History again.
        var isFromHistory = false
    }

    func showDiff(named name: String, diff: DiffSpec, path: String? = nil, line: Int? = nil,
                  showsInfo: Bool = false, isFromHistory: Bool = false) {
        diffToShow = DiffToShow(name: name, diff: diff, path: path, line: line, showsInfo: showsInfo,
                                isFromHistory: isFromHistory)
        requestCount += 1
    }

    /// A comparison's diff, as a page of the stack, its info up (where it can be changed).
    func showComparison(_ comparison: GitComparison) {
        let source = DiffSpec.Source.comparison(base: comparison.base, head: comparison.head, mode: comparison.mode)
        showDiff(named: DiffSpec.name(for: source), diff: DiffSpec(source: source), showsInfo: true)
    }

    /// A commit's changes, as a page of the stack (a file's card on top, at a line, if given).
    func showCommit(_ commit: GitCommit, path: String? = nil, line: Int? = nil, isFromHistory: Bool = false) {
        let source = DiffSpec.Source.commit(commit.id)
        if isFromHistory { historyCommit = commit.id }
        showDiff(named: DiffSpec.name(for: source, commitSummary: commit.summary),
                 diff: DiffSpec(source: source), path: path, line: line, isFromHistory: isFromHistory)
    }

    /// History opens again, in the sidebar.
    func showHistory() {
        historyRequestCount += 1
    }

    func didShowDiff() {
        diffToShow = nil
    }
}
