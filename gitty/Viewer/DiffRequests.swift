import Foundation
import Observation

/// Diffs and histories asked for from anywhere: the Code level opens each as a page of its stack, then
/// sets it back to `nil`.
@MainActor @Observable
final class DiffRequests {
    private(set) var diffToShow: DiffToShow?
    /// A file's.
    private(set) var historyToShow: URL?

    struct DiffToShow: Identifiable {
        let id = UUID()
        let name: String
        let diff: DiffSpec
        /// A file to open the card of, alone.
        let path: String?
        /// 1-based, in the diff's newer version of that file.
        let line: Int?
    }

    func showDiff(_ diff: DiffSpec, name: String) {
        diffToShow = DiffToShow(name: name, diff: diff, path: nil, line: nil)
    }

    func showComparison(_ comparison: GitComparison) {
        let diff = DiffSpec(source: .comparison(base: comparison.base, head: comparison.head))
        showDiff(diff, name: diff.name)
    }

    func showCommit(_ commit: GitCommit) {
        showDiff(DiffSpec(source: .commit(commit.id)), name: name(of: commit))
    }

    /// Only that file's card, at `line`.
    func showFile(_ path: String, line: Int?, of commit: GitCommit) {
        diffToShow = DiffToShow(name: name(of: commit), diff: DiffSpec(source: .commit(commit.id)), path: path, line: line)
    }

    /// Its message.
    private func name(of commit: GitCommit) -> String {
        let summary = commit.summary.trimmingCharacters(in: .whitespacesAndNewlines)
        return summary.isEmpty ? DiffSpec(source: .commit(commit.id)).name : String(summary.prefix(60))
    }

    func showHistory(of file: URL) {
        historyToShow = file
    }

    func didShowDiff() {
        diffToShow = nil
    }

    func didShowHistory() {
        historyToShow = nil
    }
}
