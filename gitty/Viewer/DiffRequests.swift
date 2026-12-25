import Foundation
import Observation

/// Diffs and histories asked for from anywhere: the Code level opens each as a page of its stack, then
/// sets it back to `nil`.
@MainActor @Observable
final class DiffRequests {
    private(set) var diffToShow: DiffToShow?
    private(set) var historyToShow: HistoryToShow?
    /// Up each time the project's page is asked for (Clone for Blame).
    private(set) var projectCount = 0

    struct DiffToShow: Identifiable {
        let id = UUID()
        let name: String
        let diff: DiffSpec
        /// A file to open its card at, on top of the diff's page.
        var path: String? = nil
        /// 1-based, in the diff's newer version of that file.
        var line: Int? = nil
        /// With its info up, to change its sides.
        var showsInfo = false
    }

    struct HistoryToShow: Identifiable {
        let id = UUID()
        let scope: HistoryScope
    }

    func showDiff(named name: String, diff: DiffSpec, path: String? = nil, line: Int? = nil,
                  showsInfo: Bool = false) {
        diffToShow = DiffToShow(name: name, diff: diff, path: path, line: line, showsInfo: showsInfo)
    }

    /// Its info comes up anyway when there's something to download.
    func showComparison(_ comparison: GitComparison, showsInfo: Bool = false) {
        let source = DiffSpec.Source.comparison(base: comparison.base, head: comparison.head)
        showDiff(named: DiffSpec.name(for: source), diff: DiffSpec(source: source), showsInfo: showsInfo)
    }

    /// With `path`, that file's card on top, at `line`.
    func showCommit(_ commit: GitCommit, path: String? = nil, line: Int? = nil, showsInfo: Bool = false) {
        let source = DiffSpec.Source.commit(commit.id)
        showDiff(named: DiffSpec.name(for: source, commitSummary: commit.summary),
                 diff: DiffSpec(source: source), path: path, line: line, showsInfo: showsInfo)
    }

    func showHistory(_ scope: HistoryScope) {
        historyToShow = HistoryToShow(scope: scope)
    }

    func showProject() {
        projectCount += 1
    }

    func didShowDiff() {
        diffToShow = nil
    }

    func didShowHistory() {
        historyToShow = nil
    }
}
