import SwiftUI
import UIKit

/// A commit's changes as far as they're read, for its post.
nonisolated struct FeedDiff: Sendable {
    struct Line: Sendable {
        let kind: UnifiedDiff.Line.Kind
        /// In the hunk's text.
        let range: Range<AttributedString.Index>
        let length: Int
    }

    /// Neighboring lines of one kind: one view for all of them, not one for each.
    struct Block: Identifiable {
        let id: Int
        let kind: UnifiedDiff.Line.Kind
        let text: AttributedString
    }

    /// Without lines: a file that isn't text, or only moved.
    struct Hunk: Identifiable, Sendable {
        let id: Int
        /// Which of the files, from 1.
        let file: Int
        let path: String
        let change: GitChange.Kind
        /// The one above its first change, in the newer version: removed lines have no number there. `nil`:
        /// the change is at the file's start.
        let line: Int?
        /// All of its lines, colored.
        let text: AttributedString
        var lines: [Line]
        /// There are more than its page has room for.
        var isCut = false

        var blocks: [Block] {
            var blocks: [Block] = []
            var start = 0
            for end in lines.indices where end + 1 == lines.count || lines[end + 1].kind != lines[end].kind {
                let range = lines[start].range.lowerBound..<lines[end].range.upperBound
                blocks.append(Block(id: start, kind: lines[end].kind, text: AttributedString(text[range])))
                start = end + 1
            }
            return blocks
        }
    }

    private(set) var hunks: [Hunk] = []
    /// Those the project's filter lets through.
    let files: [GitChange]
    private let sides: DiffSides
    private var readFiles = 0
    /// The last read file's, not colored yet.
    private var waiting: ArraySlice<[UnifiedDiff.Line]> = []

    /// Of one hunk: no page has room for more.
    private static let maxLines = 120
    /// Of one line, however long.
    private static let maxLength = 400

    var hasMore: Bool { !waiting.isEmpty || readFiles < files.count }

    init(commit: String, project: ProjectInfo) async {
        let found = try? await DiffContents.changes(DiffSpec(source: .commit(commit)), project: project)
        let isShown = DiffContents.filter(of: project)
        files = (found?.changes ?? []).filter { isShown($0.path) }
        sides = found?.sides ?? DiffSides(commit: commit, before: commit, after: commit)
    }

    /// About three pages.
    mutating func readMore(project: ProjectInfo, theme: SyntaxTheme) async {
        var rows = 0
        while rows < 120, hasMore {
            guard let lines = waiting.popFirst() else {
                let change = files[readFiles]
                readFiles += 1
                let patch = (try? await CloneStore.shared.patch(of: change, sides, projectID: project.id, wholeFile: false)) ?? ""
                waiting = DiffContents.hunks(of: UnifiedDiff(patch)).map { $0.lines }[...]
                if waiting.isEmpty {
                    hunks.append(Hunk(id: hunks.count, file: readFiles, path: change.path, change: change.kind,
                                      line: nil, text: AttributedString(), lines: []))
                    rows += 2
                }
                continue
            }
            let change = files[readFiles - 1]
            let first = lines.firstIndex { $0.kind == .added || $0.kind == .removed } ?? 0
            let shown = lines.prefix(Self.maxLines)
            let text = Self.text(of: shown, path: change.path, theme: theme)
            let pieces = text.characters.split(separator: "\n", omittingEmptySubsequences: false)
            hunks.append(Hunk(id: hunks.count, file: readFiles, path: change.path, change: change.kind,
                              line: lines[..<first].last?.newNumber, text: text,
                              lines: zip(shown, pieces).map { line, piece in
                                  Line(kind: line.kind, range: piece.startIndex..<piece.endIndex, length: piece.count)
                              }))
            rows += 2 + min(lines.count, 40)  // a taller one is cut
        }
    }

    /// Colored together: a comment can span lines.
    private static func text(of lines: ArraySlice<UnifiedDiff.Line>, path: String, theme: SyntaxTheme) -> AttributedString {
        let texts = lines.map { line in
            // An empty one at a block's end wouldn't show.
            line.text.isEmpty ? " " : TabExpansion.expand(String(line.text.prefix(maxLength)))
        }
        return theme.attributed(texts.joined(separator: "\n"), fileExtension: (path as NSString).pathExtension)
    }

    /// As many hunks on each as fit; one taller than a page is cut. Counted, not measured: the font's
    /// letters are all as wide. What's read later only adds to the last page, and more pages.
    func pages(columns: Int, rows: Int) -> [[Hunk]] {
        var pages: [[Hunk]] = []
        var used = 0
        for hunk in hunks {
            var height = 2  // its path
            let fitting = hunk.lines.prefix { line in
                height += line.length <= columns ? 1 : line.length / columns + 2  // it wraps between words
                return height < rows  // with room for the "…"
            }
            var shown = hunk
            shown.lines = Array(hunk.lines.prefix(max(1, fitting.count)))
            shown.isCut = shown.lines.count < hunk.lines.count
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

/// Those read since the feed opened. Each is observed by itself: one that's read doesn't draw the others again.
@MainActor
final class FeedDiffs {
    private var commits: [String: CommitDiff] = [:]

    func of(_ commit: String) -> CommitDiff {
        if let known = commits[commit] { return known }
        let new = CommitDiff(commit: commit)
        commits[commit] = new
        return new
    }
}

@MainActor @Observable
final class CommitDiff {
    private(set) var read: FeedDiff?
    @ObservationIgnored private var isReading = false
    private let commit: String

    init(commit: String) {
        self.commit = commit
    }

    /// The first pages.
    func load(project: ProjectInfo, theme: SyntaxTheme) async {
        if read == nil { await readMore(project: project, theme: theme) }
    }

    func readMore(project: ProjectInfo, theme: SyntaxTheme) async {
        let known = read, commit = self.commit
        guard known?.hasMore != false, !isReading else { return }
        isReading = true
        read = await Task.detached {
            var diff: FeedDiff
            if let known { diff = known } else { diff = await FeedDiff(commit: commit, project: project) }
            await diff.readMore(project: project, theme: theme)
            return diff
        }.value
        isReading = false
    }
}

/// A commit's hunks, read as its post shows. Those that don't fit on the screen are on pages to
/// the side, read as they're swiped to.
struct FeedHunks: View {
    let commit: CommitDiff
    let project: ProjectInfo
    /// The most it may take.
    let size: CGSize
    let onTap: (FeedDiff.Hunk) -> Void
    @State private var page: Int?
    /// Asked for with the counter: shown once it's read.
    @State private var nextFile: Int?
    @ScaledMetric(relativeTo: .caption2) private var counterWidth: CGFloat = 80
    @Environment(\.codeTextStyle) private var codeTextStyle

    var body: some View {
        if let diff = commit.read {
            let font = codeTextStyle.uiFont(size: codeTextStyle.previewSize)
            let letter = ("0" as NSString).size(withAttributes: [.font: font]).width
            let lineHeight = font.lineHeight.rounded(.up)
            let rows = max(6, Int(size.height / lineHeight))
            let columns = codeTextStyle.wrapsLines ? max(10, Int((size.width - 12) / letter)) : .max
            let pages = diff.pages(columns: columns, rows: rows)
            let isPaged = pages.count > 1 || diff.hasMore
            let page = min(self.page ?? 0, pages.count - 1)
            if !pages.isEmpty {
                VStack(spacing: 10) {
                    ScrollView(.horizontal) {
                        LazyHStack(alignment: .top, spacing: 0) {
                            ForEach(pages.indices, id: \.self) { index in
                                VStack(alignment: .leading, spacing: 0) {
                                    ForEach(pages[index]) { hunk($0) }
                                }
                                .containerRelativeFrame(.horizontal, alignment: .leading)
                            }
                        }
                        .scrollTargetLayout()
                    }
                    .scrollTargetBehavior(.paging)
                    .scrollPosition(id: $page)
                    // The same for all pages: the post doesn't grow as they're read.
                    .frame(height: isPaged ? CGFloat(rows) * lineHeight : nil)
                    .scrollIndicators(.hidden)
                    .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                    .background(Color(uiColor: .secondarySystemBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .overlay(alignment: .topTrailing) {
                        if isPaged, let last = pages[page].last {
                            let hasNext = last.file < diff.files.count
                            Button { if hasNext { nextFile = last.file + 1 } } label: {
                                HStack(spacing: 4) {
                                    Text("\(Image(systemName: "doc")) \(last.file)/\(diff.files.count)")
                                    if hasNext { Image(systemName: "chevron.right").imageScale(.small) }
                                }
                                .font(.caption2.monospacedDigit())
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(.regularMaterial, in: Capsule())
                                .padding(5)
                                .padding([.leading, .bottom], 14)  // easier to hit than the code under it
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("File \(last.file) of \(diff.files.count)")
                            .accessibilityHint(hasNext ? "Shows the next file" : "")
                        }
                    }
                    if isPaged { PageDots(page: page, count: pages.count, hasMore: diff.hasMore) { self.page = $0 } }
                }
                // Two pages ahead, or up to the file asked for.
                .task(id: [page, diff.hunks.count, nextFile ?? 0]) {
                    if let file = nextFile, let index = pages.firstIndex(where: { $0.contains { $0.file == file } }) {
                        nextFile = nil
                        withAnimation { self.page = index }
                        return  // runs again for that page
                    }
                    guard nextFile != nil || page + 2 >= pages.count else { return }
                    await commit.readMore(project: project, theme: codeTextStyle.theme)
                }
            }
        } else {
            ProgressView()
                .frame(maxWidth: .infinity)
                .task { await commit.load(project: project, theme: codeTextStyle.theme) }
        }
    }

    private func hunk(_ hunk: FeedDiff.Hunk) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 5) {
                Image(systemName: hunk.change.systemImage)
                    .foregroundStyle(hunk.change.tint)
                Text(verbatim: hunk.path)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.head)
            }
            .font(.system(size: codeTextStyle.previewSize))
            .padding(.leading, 6)
            .padding(.trailing, counterWidth)  // under the file's number
            .padding(.vertical, 5)
            ForEach(hunk.blocks) { block in
                Text(block.text)
                    .font(codeTextStyle.previewFont)
                    .modifier(CodeLines())
                    .padding(.horizontal, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(uiColor: block.kind.background ?? .clear))
            }
            if hunk.isCut {
                Text(verbatim: "…")
                    .font(codeTextStyle.previewFont)
                    .padding(.horizontal, 6)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { onTap(hunk) }  // a button would take the swipe
        .accessibilityAddTraits(.isButton)
    }
}

/// Which page it is, as on Instagram: smaller at an end with more. Held or swiped, a finger goes through them.
private struct PageDots: View {
    let page: Int
    let count: Int
    /// After those counted.
    let hasMore: Bool
    let onChange: (Int) -> Void
    /// How many pages the finger is to the right of where it started. `nil`: it isn't on them.
    @State private var steps: Int?

    var body: some View {
        let start = max(0, min(page - 3, count - 7)), end = min(start + 7, count)
        HStack(spacing: 4) {
            ForEach(start..<end, id: \.self) { index in
                let fromEnd = min(start > 0 ? index - start : 2, hasMore || end < count ? end - 1 - index : 2)
                Circle()
                    .fill(index == page ? Color.accentColor : Color(uiColor: .systemGray4))
                    .frame(width: index == page || fromEnd > 1 ? 6 : fromEnd == 1 ? 4.5 : 3)
            }
        }
        .frame(height: 6)
        .animation(.default, value: page)
        .background {
            Capsule()
                .fill(.quaternary)
                .padding(.horizontal, -10)
                .padding(.vertical, -7)
                .opacity(steps == nil ? 0 : 1)
                .animation(.default, value: steps == nil)
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle().inset(by: -11))
        .gesture(SidewaysDrag(steps: $steps) {
            let hold = UILongPressGestureRecognizer()
            hold.minimumPressDuration = 0.2
            return hold
        })
        .gesture(SidewaysDrag(steps: $steps) {
            let swipe = UIPanGestureRecognizer()
            swipe.maximumNumberOfTouches = 1
            return swipe
        })
        // Not in the gesture: it'd keep the page and the count from when it started.
        .onChange(of: steps) { old, new in
            guard let new else { return }
            let next = min(max(page + new - (old ?? 0), 0), count - 1)
            if next != page { onChange(next) }
        }
        .sensoryFeedback(.selection, trigger: page) { _, _ in steps != nil }
        .accessibilityElement()
        .accessibilityLabel("Page \(page + 1)")
    }
}

/// The list's scrolling waits for it, and it fails at once if it goes up or down: SwiftUI's own could stop
/// the list there.
private struct SidewaysDrag: UIGestureRecognizerRepresentable {
    @Binding var steps: Int?
    let recognizer: () -> UIGestureRecognizer

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIGestureRecognizer {
        let drag = recognizer()
        drag.delegate = context.coordinator
        return drag
    }

    func handleUIGestureRecognizerAction(_ drag: UIGestureRecognizer, context: Context) {
        let x = drag.location(in: nil).x
        switch drag.state {
        case .began:
            context.coordinator.startX = x
            steps = 0
            // Not as a swipe starts.
            if drag is UILongPressGestureRecognizer { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
        case .changed:
            steps = Int((x - context.coordinator.startX) / 12)
        default:
            steps = nil
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var startX: CGFloat = 0

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let drag = gestureRecognizer as? UIPanGestureRecognizer else { return true }
            let speed = drag.velocity(in: drag.view)
            return abs(speed.x) > abs(speed.y)
        }

        /// Not the left edge's, which goes back.
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            other is UIPanGestureRecognizer && !(other is UIScreenEdgePanGestureRecognizer)
        }
    }
}
