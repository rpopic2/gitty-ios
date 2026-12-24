import Foundation
import Observation

/// Diffs and histories asked for from anywhere (a commit in History, a comparison chosen, a
/// commit in a diff's info, History in the sidebar or a file's info): the Code level opens each
/// as a page of its stack, then sets it back to `nil`.
@MainActor @Observable
final class DiffRequests {
    /// The diff to show next.
    private(set) var diffToShow: DiffToShow?
    /// The history to show next.
    private(set) var historyToShow: HistoryToShow?
    /// The project whose Diffs page to show next.
    private(set) var diffsToShow: String?
    /// Goes up with each one shown: the sheets it was chosen in (and the sidebar) close.
    private(set) var requestCount = 0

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
    }

    struct HistoryToShow: Identifiable {
        let id = UUID()
        let scope: HistoryScope
    }

    func showDiff(named name: String, diff: DiffSpec, path: String? = nil, line: Int? = nil,
                  showsInfo: Bool = false) {
        diffToShow = DiffToShow(name: name, diff: diff, path: path, line: line, showsInfo: showsInfo)
        requestCount += 1
    }

    /// A comparison's diff, as a page of the stack. Its info (where it can be changed) comes up
    /// only when there's something to download for it.
    func showComparison(_ comparison: GitComparison, showsInfo: Bool = false) {
        let source = DiffSpec.Source.comparison(base: comparison.base, head: comparison.head, mode: comparison.mode)
        showDiff(named: DiffSpec.name(for: source), diff: DiffSpec(source: source), showsInfo: showsInfo)
    }

    /// A commit's changes, as a page of the stack (a file's card on top, at a line, if given;
    /// or its info up).
    func showCommit(_ commit: GitCommit, path: String? = nil, line: Int? = nil, showsInfo: Bool = false) {
        let source = DiffSpec.Source.commit(commit.id)
        showDiff(named: DiffSpec.name(for: source, commitSummary: commit.summary),
                 diff: DiffSpec(source: source), path: path, line: line, showsInfo: showsInfo)
    }

    /// The branch's or a file's commits, as a page of the stack.
    func showHistory(_ scope: HistoryScope) {
        historyToShow = HistoryToShow(scope: scope)
        requestCount += 1
    }

    /// The project's other branches, as a page of the stack.
    func showDiffs(of projectID: String) {
        diffsToShow = projectID
        requestCount += 1
    }

    func didShowDiffs() {
        diffsToShow = nil
    }

    func didShowDiff() {
        diffToShow = nil
    }

    func didShowHistory() {
        historyToShow = nil
    }
}
