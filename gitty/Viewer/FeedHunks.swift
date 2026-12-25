import SwiftUI
import UIKit

/// The start of a commit's changes, for its post.
nonisolated struct FeedDiff: Sendable {
    struct Line: Identifiable, Sendable {
        let id: Int
        let kind: UnifiedDiff.Line.Kind
        let text: AttributedString
        let length: Int
    }

    /// Without lines: a file that isn't text, or only moved.
    struct Hunk: Identifiable, Sendable {
        let id: Int
        let path: String
        let change: GitChange.Kind
        var lines: [Line]
        var hiddenLines: Int
    }

    let hunks: [Hunk]
    /// Not read.
    let moreFiles: Int

    /// No more files are read past either.
    private static let maxLines = 120, maxFiles = 10
    /// Of one line, however long.
    private static let maxLength = 400

    static func read(commit: String, project: ProjectInfo, theme: SyntaxTheme) async -> FeedDiff? {
        guard let (sides, all, _) = try? await DiffContents.changes(DiffSpec(source: .commit(commit)), project: project)
        else { return nil }
        let filter = ProjectFilterStore.standard.filter(for: project.id)
        let folder = project.folder.map { $0.isEmpty ? "" : $0 + "/" } ?? ""
        let changes = all.filter { filter.matches(String($0.path.dropFirst(folder.count))) }
        var hunks: [Hunk] = []
        var fileCount = 0, lineCount = 0
        for change in changes.prefix(maxFiles) where lineCount < maxLines {
            fileCount += 1
            let patch = (try? await DiffContents.patch(of: change.path, sides: sides, projectID: project.id)) ?? ""
            let found = DiffContents.hunks(of: UnifiedDiff(patch))
            if found.isEmpty {
                hunks.append(Hunk(id: hunks.count, path: change.path, change: change.kind, lines: [], hiddenLines: 0))
            }
            for hunk in found where lineCount < maxLines {
                let shown = hunk.lines.prefix(maxLines)
                hunks.append(Hunk(id: hunks.count, path: change.path, change: change.kind,
                                  lines: lines(of: shown, path: change.path, theme: theme),
                                  hiddenLines: hunk.lines.count - shown.count))
                lineCount += shown.count
            }
        }
        return FeedDiff(hunks: hunks, moreFiles: changes.count - fileCount)
    }

    /// Colored together: a comment can span lines.
    private static func lines(of lines: ArraySlice<UnifiedDiff.Line>, path: String, theme: SyntaxTheme) -> [Line] {
        let texts = lines.map { String($0.text.prefix(maxLength)).replacingOccurrences(of: "\t", with: "    ") }
        let colored = theme.attributed(texts.joined(separator: "\n"), fileExtension: (path as NSString).pathExtension)
        let pieces = colored.characters.split(separator: "\n", omittingEmptySubsequences: false)
        return zip(lines, pieces).enumerated().map { index, pair in
            Line(id: index, kind: pair.0.kind, text: AttributedString(colored[pair.1.startIndex..<pair.1.endIndex]),
                 length: pair.1.count)
        }
    }

    /// As many hunks on each as fit; one taller than a page is cut. Counted, not measured: the font's
    /// letters are all as wide.
    func pages(columns: Int, rows: Int) -> [[Hunk]] {
        var pages: [[Hunk]] = []
        var used = 0
        for hunk in hunks {
            var height = 1  // its path
            let fitting = hunk.lines.prefix { line in
                height += max(1, (line.length + columns - 1) / columns)
                return height <= rows
            }
            var shown = hunk
            shown.lines = Array(hunk.lines.prefix(max(1, fitting.count)))
            shown.hiddenLines += hunk.lines.count - shown.lines.count
            height = min(height, rows)
            if pages.isEmpty || used + height > rows {
                pages.append([])
                used = 0
            }
            pages[pages.count - 1].append(shown)
            used += height
        }
        return pages
    }
}

/// Those read since the feed opened.
@MainActor @Observable
final class FeedDiffs {
    private(set) var read: [String: FeedDiff] = [:]
    @ObservationIgnored private var started: Set<String> = []

    func load(_ commit: String, project: ProjectInfo, theme: SyntaxTheme) async {
        guard started.insert(commit).inserted else { return }
        read[commit] = await Task.detached { await FeedDiff.read(commit: commit, project: project, theme: theme) }.value
            ?? FeedDiff(hunks: [], moreFiles: 0)
    }
}

/// A commit's hunks, read as its post shows. Those that don't fit on the screen are on pages to the side.
struct FeedHunks: View {
    let commit: String
    let project: ProjectInfo
    let diffs: FeedDiffs
    /// The most it may take.
    let size: CGSize
    let onTap: () -> Void
    @State private var page: Int?
    @Environment(\.codeTextStyle) private var codeTextStyle

    var body: some View {
        if let diff = diffs.read[commit] {
            let font = codeTextStyle.uiFont(size: max(9, codeTextStyle.size - 2))  // `previewFont`
            let letter = ("0" as NSString).size(withAttributes: [.font: font]).width
            let pages = diff.pages(columns: max(10, Int((size.width - 12) / letter)),
                                   rows: max(6, Int(size.height / font.lineHeight)))
            if !pages.isEmpty {
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: 0) {
                        ForEach(pages.indices, id: \.self) { index in
                            VStack(alignment: .leading, spacing: 0) {
                                ForEach(pages[index]) { hunk($0) }
                                if index == pages.count - 1, diff.moreFiles > 0 {
                                    note("\(diff.moreFiles) more files")
                                }
                            }
                            .containerRelativeFrame(.horizontal, alignment: .leading)
                        }
                    }
                    .scrollTargetLayout()
                }
                .scrollTargetBehavior(.paging)
                .scrollPosition(id: $page)
                .scrollIndicators(.hidden)
                .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                .background(Color(uiColor: .secondarySystemBackground))
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(alignment: .topTrailing) {
                    if pages.count > 1 {
                        Text(verbatim: "\((page ?? 0) + 1)/\(pages.count)")
                            .font(.caption2.monospacedDigit())
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(.regularMaterial, in: Capsule())
                            .padding(5)
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture(perform: onTap)  // a button would take the swipe
                .accessibilityAddTraits(.isButton)
            }
        } else {
            ProgressView()
                .frame(maxWidth: .infinity)
                .task { await diffs.load(commit, project: project, theme: codeTextStyle.theme) }
        }
    }

    @ViewBuilder
    private func hunk(_ hunk: FeedDiff.Hunk) -> some View {
        HStack(spacing: 5) {
            Image(systemName: hunk.change.systemImage)
                .foregroundStyle(hunk.change.tint)
            Text(verbatim: hunk.path)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.head)
        }
        .font(.caption2)
        .padding(.leading, 6)
        .padding(.trailing, 44)  // under the page's number
        .padding(.vertical, 5)
        ForEach(hunk.lines) { line in
            Text(line.text)
                .font(codeTextStyle.previewFont)
                .padding(.horizontal, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(line.kind == .added ? Color.green.opacity(0.16)
                            : line.kind == .removed ? Color.red.opacity(0.16) : .clear)
        }
        if hunk.hiddenLines > 0 { note("\(hunk.hiddenLines) more lines") }
    }

    private func note(_ text: LocalizedStringKey) -> some View {
        Text(text)
            .font(.caption2)
            .foregroundStyle(.secondary)
            .padding(6)
    }
}
