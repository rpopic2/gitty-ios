import Foundation
import Observation

/// Diffs and histories asked for from anywhere: the Code level opens each as a page of its stack, then
/// sets it back to `nil`.
@MainActor @Observable
final class DiffRequests {
    private(set) var diffToShow: DiffToShow?
    /// A file's.
    private(set) var historyToShow: URL?
    /// Up each time Clone is tapped, wherever that is.
    private(set) var cloneCount = 0

    struct DiffToShow: Identifiable {
        let id = UUID()
        let name: String
        let diff: DiffSpec
        /// A file to open the card of, alone.
        let path: String?
        /// 1-based, in the diff's newer version of that file.
        let line: Int?
        /// With its info up, to change its sides.
        let showsInfo: Bool
    }

    func showDiff(_ diff: DiffSpec, name: String, showsInfo: Bool) {
        diffToShow = DiffToShow(name: name, diff: diff, path: nil, line: nil, showsInfo: showsInfo)
    }

    /// Its info comes up anyway when there's something to download.
    func showComparison(_ comparison: GitComparison, showsInfo: Bool) {
        let diff = DiffSpec(source: .comparison(base: comparison.base, head: comparison.head))
        showDiff(diff, name: diff.name, showsInfo: showsInfo)
    }

    func showCommit(_ commit: GitCommit, showsInfo: Bool) {
        showDiff(DiffSpec(source: .commit(commit.id)), name: name(of: commit), showsInfo: showsInfo)
    }

    /// Only that file's card, at `line`.
    func showFile(_ path: String, line: Int?, of commit: GitCommit) {
        diffToShow = DiffToShow(name: name(of: commit), diff: DiffSpec(source: .commit(commit.id)), path: path, line: line,
                                showsInfo: false)
    }

    /// Its message.
    private func name(of commit: GitCommit) -> String {
        let summary = commit.summary.trimmingCharacters(in: .whitespacesAndNewlines)
        return summary.isEmpty ? DiffSpec(source: .commit(commit.id)).name : String(summary.prefix(60))
    }

    func showHistory(of file: URL) {
        historyToShow = file
    }

    /// The open project.
    func clone() {
        cloneCount += 1
    }

    func didShowDiff() {
        diffToShow = nil
    }

    func didShowHistory() {
        historyToShow = nil
    }
}
