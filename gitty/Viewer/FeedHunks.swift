import SwiftUI
import UIKit

/// A commit's changes as far as they're read, for its post: on pages, laid out.
nonisolated struct FeedDiff: Sendable {
    /// Without code: a file that isn't text, or only moved.
    struct Hunk: Identifiable, Sendable {
        let id: Int
        /// Which of the files, from 1.
        let file: Int
        let path: String
        let change: GitChange.Kind
        /// The one above its first change, in the newer version: removed lines have no number there. `nil`:
        /// the change is at the file's start.
        let line: Int?
        let texts: [CodeText]
        let layouts: [CodePieceLayout]
        /// There are more lines than its page has room for.
        let isCut: Bool
    }

    /// What's read later only adds to the last one, and more of them.
    private(set) var pages: [[Hunk]] = []
    private(set) var hunkCount = 0
    /// Those the project's filter lets through.
    let files: [GitChange]
    /// What it's laid out for.
    let key: CodeLayoutKey
    /// Of a page.
    let rows: Int
    private let sides: DiffSides
    private var readFiles = 0
    /// The last read file's, not laid out yet.
    private var waiting: ArraySlice<[UnifiedDiff.Line]> = []
    /// Of the last page.
    private var usedRows = 0

    /// Of one line, however long.
    private static let maxLength = 400

    var hasMore: Bool { !waiting.isEmpty || readFiles < files.count }

    init(commit: String, project: ProjectInfo, key: CodeLayoutKey, rows: Int) async {
        let found = try? await DiffContents.changes(DiffSpec(source: .commit(commit)), project: project)
        let isShown = DiffContents.filter(of: project)
        files = (found?.changes ?? []).filter { isShown($0.path) }
        sides = found?.sides ?? DiffSides(commit: commit, before: commit, after: commit)
        self.key = key
        self.rows = rows
    }

    /// Until there are as many pages.
    mutating func read(pages count: Int, project: ProjectInfo) async {
        while pages.count < count, hasMore {
            if let lines = waiting.popFirst() {
                add(lines)
                continue
            }
            let change = files[readFiles]
            readFiles += 1
            let patch = (try? await CloneStore.shared.patch(of: change, sides, projectID: project.id, wholeFile: false)) ?? ""
            waiting = DiffContents.hunks(of: UnifiedDiff(patch)).map { $0.lines }[...]
            if waiting.isEmpty { add([]) }
        }
    }

    /// On the last page if it fits; one taller than a page is cut. Counted, not measured: the font's
    /// letters are all as wide.
    private mutating func add(_ lines: [UnifiedDiff.Line]) {
        let change = files[readFiles - 1], style = key.style
        let letter = ("0" as NSString).size(withAttributes: [.font: style.uiFont]).width
        let columns = style.wrapsLines ? max(10, Int(key.width / letter)) : .max
        var height = 2  // its path
        let start = lines.prefix(rows).map { line in
            UnifiedDiff.Line(kind: line.kind, text: TabExpansion.expand(String(line.text.prefix(Self.maxLength))),
                             oldNumber: line.oldNumber, newNumber: line.newNumber)
        }
        let fitting = start.prefix { line in
            let length = line.text.count
            height += length <= columns ? 1 : length / columns + 2  // it wraps between words
            return height < rows  // with room for the "…"
        }
        height = min(height, rows)
        let shown = Array(start.prefix(max(1, fitting.count)))
        let texts = shown.isEmpty ? [] : CodePieces.diffTexts(
            shown, fileExtension: (change.path as NSString).pathExtension, highlighted: style.theme != .none)
        let first = lines.firstIndex { $0.kind == .added || $0.kind == .removed } ?? 0
        if pages.isEmpty || usedRows + height > rows {
            pages.append([])
            usedRows = 0
        }
        pages[pages.count - 1].append(Hunk(
            id: hunkCount, file: readFiles, path: change.path, change: change.kind, line: lines[..<first].last?.newNumber,
            texts: texts, layouts: texts.map { CodePieceLayout($0, key: key) }, isCut: shown.count < lines.count))
        usedRows += height
        hunkCount += 1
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
    @ObservationIgnored private var reading: Task<Void, Never>?
    private let commit: String

    init(commit: String) {
        self.commit = commit
    }

    /// At least as many pages, one read at a time. Made again for another look; the old ones show meanwhile.
    func load(pages: Int, project: ProjectInfo, key: CodeLayoutKey, rows: Int) async {
        let last = reading, commit = commit
        let task = Task<Void, Never> {
            await last?.value
            let known = read.flatMap { $0.key == key && $0.rows == rows ? $0 : nil }
            if let known, known.pages.count >= pages || !known.hasMore { return }
            read = await Task.detached {
                var diff: FeedDiff
                if let known { diff = known } else {
                    diff = await FeedDiff(commit: commit, project: project, key: key, rows: rows)
                }
                await diff.read(pages: pages, project: project)
                return diff
            }.value
        }
        reading = task
        await task.value
    }
}

/// A commit's hunks, read as its post shows. Those that don't fit on the screen are on pages to
/// the side, read as they're swiped to.
struct FeedHunks: View {
    let commit: CommitDiff
    let project: ProjectInfo
    /// The code's look and width.
    let key: CodeLayoutKey
    /// Of code, at most.
    let rows: Int
    let onTap: (FeedDiff.Hunk) -> Void
    @State private var page: Int?
    /// Asked for with the counter: shown once it's read.
    @State private var nextFile: Int?
    @ScaledMetric(relativeTo: .caption2) private var counterWidth: CGFloat = 80

    var body: some View {
        content
            // Two pages ahead.
            .task(id: [AnyHashable(page ?? 0), AnyHashable(key), AnyHashable(rows)]) {
                await commit.load(pages: (page ?? 0) + 3, project: project, key: key, rows: rows)
            }
    }

    @ViewBuilder
    private var content: some View {
        if let diff = commit.read {
            let pages = diff.pages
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
                    .frame(height: isPaged ? CGFloat(diff.rows) * diff.key.style.lineHeight.rounded(.up) : nil)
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
                .task(id: [diff.hunkCount, nextFile ?? 0]) {
                    guard let file = nextFile else { return }
                    if let index = pages.firstIndex(where: { $0.contains { $0.file == file } }) {
                        nextFile = nil
                        withAnimation { self.page = index }
                    } else {
                        await commit.load(pages: pages.count + 1, project: project, key: key, rows: rows)
                    }
                }
            }
        } else {
            ProgressView()
                .frame(maxWidth: .infinity)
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
            .font(.system(size: key.style.size))
            .padding(.leading, RawTextStyle.insets.left)
            .padding(.trailing, counterWidth)  // under the file's number
            .padding(.vertical, 5)
            ForEach(hunk.layouts.indices, id: \.self) { index in
                CodePieceView(layout: hunk.layouts[index], firstFileLine: 1, isPeeking: false, blame: nil, mark: nil)
            }
            .padding(.horizontal, RawTextStyle.insets.left)
            if hunk.isCut {
                Text(verbatim: "…")
                    .font(.system(size: key.style.size))
                    .padding(.horizontal, RawTextStyle.insets.left)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(hunk.path)
        .accessibilityValue(hunk.texts.map(\.string).joined(separator: "\n"))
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
