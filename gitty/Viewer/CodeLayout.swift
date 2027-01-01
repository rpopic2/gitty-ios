import CoreText
import SwiftUI
import UIKit

/// What code is laid out for. The colors are resolved into the layout.
nonisolated struct CodeLayoutKey: Hashable, Sendable {
    let width: CGFloat
    let style: CodeTextStyle
    let isDark: Bool
}

/// Code laid out by Core Text off the main thread, which only draws it. (SwiftUI's `Text` measured
/// every block on the main thread as it scrolled in.)
nonisolated final class CodePieceLayout: @unchecked Sendable {
    let key: CodeLayoutKey
    let height: CGFloat
    private let frame: CTFrame
    private let lines: [CTLine]
    private let origins: [CGPoint]
    /// Each row that starts a line, and which line of the piece it is.
    private let lineStarts: [(row: Int, line: Int)]
    /// Counted from its block's first (0).
    let firstLine: Int
    /// For marking a word in it.
    private let string: NSString
    /// See `CodeText.diffLines`.
    let diffLines: [DiffLineMark]?
    /// The last word marked. Main thread only.
    private var markCache: (word: String, rects: [CGRect])?
    /// The symbol's own indentation, so its level is at the edge.
    private let shift: CGFloat

    /// - Parameter indent: in spaces: the code is drawn that far left. A line indented less is cut off.
    init(_ text: CodeText, key: CodeLayoutKey, indent: Int) {
        self.key = key
        firstLine = text.firstLine
        diffLines = text.diffLines
        let traits = UITraitCollection(userInterfaceStyle: key.isDark ? .dark : .light)
        let font = key.style.uiFont
        let attributed = NSMutableAttributedString(string: text.string, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String):
                RawTextStyle.textColor.resolvedColor(with: traits).cgColor,
        ])
        for run in text.runs {
            guard let category = run.category, let color = key.style.theme.color(for: category) else { continue }
            attributed.addAttribute(NSAttributedString.Key(kCTForegroundColorAttributeName as String),
                                value: color.resolvedColor(with: traits).cgColor, range: run.range)
        }
        let shift = indent > 0 ? (String(repeating: " ", count: indent) as NSString).size(withAttributes: [.font: font]).width : 0
        self.shift = shift
        if shift > 0 {
            var headIndent = shift
            let style = withUnsafeBytes(of: &headIndent) { bytes in
                var setting = CTParagraphStyleSetting(spec: .headIndent, valueSize: MemoryLayout<CGFloat>.size,
                                                      value: bytes.baseAddress!)
                return CTParagraphStyleCreate(&setting, 1)
            }
            attributed.addAttribute(NSAttributedString.Key(kCTParagraphStyleAttributeName as String), value: style,
                                    range: NSRange(location: 0, length: attributed.length))
        }
        let framesetter = CTFramesetterCreateWithAttributedString(attributed as CFAttributedString)
        // Not wrapped, what's past the edge isn't drawn.
        let width = key.style.wrapsLines ? max(1, key.width + shift) : 100_000
        let suggested = CTFramesetterSuggestFrameSizeWithConstraints(
            framesetter, CFRange(location: 0, length: 0), nil,
            CGSize(width: width, height: .greatestFiniteMagnitude), nil)
        let height = max(ceil(suggested.height), ceil(font.lineHeight))
        self.height = height
        frame = CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: 0),
                                         CGPath(rect: CGRect(x: 0, y: 0, width: width, height: height), transform: nil), nil)
        lines = (CTFrameGetLines(frame) as? [CTLine]) ?? []
        var origins = [CGPoint](repeating: .zero, count: lines.count)
        CTFrameGetLineOrigins(frame, CFRange(location: 0, length: 0), &origins)
        self.origins = origins

        let utf16 = text.string as NSString
        self.string = utf16
        var starts: [(row: Int, line: Int)] = []
        var line = 0
        var counted = 0  // where newlines have been counted up to
        for (row, ctLine) in lines.enumerated() {
            let location = CTLineGetStringRange(ctLine).location
            guard location == 0 || (location <= utf16.length && utf16.character(at: location - 1) == 0x0A) else { continue }
            if location > counted {
                var index = counted
                while index < location {
                    if utf16.character(at: index) == 0x0A { line += 1 }
                    index += 1
                }
                counted = location
            }
            starts.append((row: row, line: line))
        }
        lineStarts = starts
    }

    /// A row's.
    private func top(of row: Int) -> CGFloat {
        var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
        CTLineGetTypographicBounds(lines[row], &ascent, &descent, &leading)
        return height - origins[row].y - ascent
    }

    /// The line at `y` (counted from the block's first), and where its first row starts in this piece.
    func line(atY y: CGFloat) -> (line: Int, top: CGFloat)? {
        guard !lines.isEmpty else { return nil }
        var row = 0
        while row + 1 < lines.count, top(of: row + 1) <= y { row += 1 }
        guard let start = lineStarts.last(where: { $0.row <= row }) ?? lineStarts.first else { return nil }
        return (firstLine + start.line, top(of: start.row))
    }

    /// Each line (counted from the block's first), with its rows' top and bottom.
    func lineRows() -> [(line: Int, top: CGFloat, bottom: CGFloat)] {
        var rows: [(line: Int, top: CGFloat, bottom: CGFloat)] = []
        for (index, start) in lineStarts.enumerated() where start.row < origins.count {
            let next = index + 1 < lineStarts.count ? lineStarts[index + 1].row : lines.count
            rows.append((firstLine + start.line, top(of: start.row), next < lines.count ? top(of: next) : height))
        }
        return rows
    }

    /// Whole words, exact case: a rectangle per row. Worked out once per word.
    func rects(of word: String) -> [CGRect] {
        if let markCache, markCache.word == word { return markCache.rects }
        var rects: [CGRect] = []
        let ranges = Occurrences.wholeWords(word, in: string)
        if !ranges.isEmpty {
            for (row, line) in lines.enumerated() {
                let lineRange = CTLineGetStringRange(line)
                for range in ranges {
                    let start = max(range.location, lineRange.location)
                    let end = min(NSMaxRange(range), lineRange.location + lineRange.length)
                    guard start < end else { continue }
                    var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
                    CTLineGetTypographicBounds(line, &ascent, &descent, &leading)
                    let x0 = CTLineGetOffsetForStringIndex(line, start, nil)
                    let x1 = CTLineGetOffsetForStringIndex(line, end, nil)
                    let top = height - origins[row].y - ascent
                    rects.append(CGRect(x: origins[row].x + x0 - 1 - shift, y: top - 1,
                                        width: x1 - x0 + 2, height: ascent + descent + 2))
                }
            }
        }
        markCache = (word, rects)
        return rects
    }

    func draw(in context: CGContext) {
        context.saveGState()
        context.textMatrix = .identity
        context.translateBy(x: -shift, y: height)
        context.scaleBy(x: 1, y: -1)
        CTFrameDraw(frame, context)
        context.restoreGState()
    }

    /// Each on its line's first row, right-aligned at `right`.
    func drawNumbers(in context: CGContext, right: CGFloat, firstFileLine: Int) {
        let font = UIFont.monospacedDigitSystemFont(ofSize: max(9, key.style.size - 2), weight: .regular)
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: UIColor.secondaryLabel]
        UIGraphicsPushContext(context)
        for (row, line) in lineStarts where row < origins.count {
            // A hunk's lines have their own (none for a note).
            let number: Int? = if let diffLines { line < diffLines.count ? diffLines[line].number : nil }
                               else { firstFileLine + firstLine + line }
            guard let number else { continue }
            let label = String(number) as NSString
            let size = label.size(withAttributes: attributes)
            let baseline = height - origins[row].y
            label.draw(at: CGPoint(x: right - size.width, y: baseline - font.ascender), withAttributes: attributes)
        }
        UIGraphicsPopContext()
    }
}

/// Draws a `CodePieceLayout`, whose height it takes, so SwiftUI never measures text. While peeking, the
/// line numbers show left of the code.
struct CodePieceView: UIViewRepresentable {
    let layout: CodePieceLayout
    /// In its file.
    let firstFileLine: Int
    let isPeeking: Bool
    let blame: BlameStore.FileBlame?
    /// See `CodePieceLayout.rects(of:)`.
    let mark: String?

    func makeUIView(context: Context) -> CodePieceUIView {
        CodePieceUIView()
    }

    func updateUIView(_ view: CodePieceUIView, context: Context) {
        view.update(layout: layout, firstFileLine: firstFileLine, isPeeking: isPeeking)
        view.showBlame(blame)
        view.mark = mark
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: CodePieceUIView, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? layout.key.width, height: layout.height)
    }
}

/// What it draws are views of their own, there only near the screen: each takes a bitmap of its size, and all
/// of a file with 10,000 lines took 3 GB, for which iOS ends the app.
final class CodePieceUIView: UIView {
    private var layout: CodePieceLayout?
    private var firstFileLine = 1
    private var isPeeking = false
    private let code = CodeDrawingView()
    private let numbers = CodeLineNumbersView()
    private let blameView = CodeBlameView()
    /// Edge to edge, past the code's margins.
    private let diffBackground = CodeDiffBackgroundView()
    /// While the blame shows.
    private(set) var blame: BlameStore.FileBlame?
    var mark: String? {
        didSet {
            guard mark != oldValue else { return }
            code.mark = mark
            code.setNeedsDisplay()
        }
    }
    /// `nil`: in a menu's preview.
    private weak var table: CodeTableView?

    /// The peek's slide and the block's margin.
    static let gutterWidth = CodePeek.width + RawTextStyle.insets.left

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        isUserInteractionEnabled = false  // taps go to SwiftUI (see `SymbolCodeText`)
        clipsToBounds = false  // the numbers sit left of the code
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func showBlame(_ blame: BlameStore.FileBlame?) {
        guard blame != self.blame else { return }
        self.blame = blame
        blameView.hunks = blame?.hunks ?? []
        blameView.setNeedsDisplay()
        showWhatsNear()
    }

    func update(layout: CodePieceLayout, firstFileLine: Int, isPeeking: Bool) {
        self.layout = layout
        self.firstFileLine = firstFileLine
        self.isPeeking = isPeeking
        showWhatsNear()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        var view = superview
        while let other = view, !(other is CodeTableView) { view = other.superview }
        table = view as? CodeTableView
        table?.pieces.add(self)
        showWhatsNear()
    }

    /// Up to a screen above and below.
    private var isNearScreen: Bool {
        guard window != nil else { return false }
        guard let table else { return true }
        let frame = convert(bounds, to: table), screen = table.bounds.insetBy(dx: 0, dy: -table.bounds.height)
        return frame.maxY > screen.minY && frame.minY < screen.maxY
    }

    /// As it's placed, and as the table scrolls.
    func showWhatsNear() {
        let isNear = isNearScreen
        show(diffBackground, isNear && layout?.diffLines != nil)
        show(code, isNear)
        show(numbers, isNear && isPeeking)
        show(blameView, isNear && blame != nil)
    }

    private func show(_ view: CodeOverlayView, _ isShown: Bool) {
        guard isShown, let layout else {
            if view.superview != nil {
                view.removeFromSuperview()
                view.layer.contents = nil
            }
            return
        }
        if view.superview == nil || view.layout !== layout || view.firstFileLine != firstFileLine {
            view.layout = layout
            view.firstFileLine = firstFileLine
            view.setNeedsDisplay()
        }
        if view.superview == nil {
            insertSubview(view, at: view === diffBackground ? 0 : subviews.count)
            UIView.performWithoutAnimation(placeViews)
        }
    }

    private func placeViews() {
        let width = Self.gutterWidth, margin = RawTextStyle.insets.left
        code.frame = bounds
        numbers.frame = CGRect(x: -width, y: 0, width: width, height: bounds.height)
        diffBackground.frame = CGRect(x: -margin, y: 0, width: bounds.width + 2 * margin, height: bounds.height)
        blameView.frame = CGRect(x: -width - CodePeek.blameWidth, y: 0, width: CodePeek.blameWidth,
                                 height: bounds.height)
    }

    /// See `layoutSubviews`.
    private var isPlaced = false

    override func layoutSubviews() {
        super.layoutSubviews()
        // Put in place inside the list's row animation, a new piece flew in from the top left corner:
        // its first place isn't animated.
        if !isPlaced, window != nil {
            isPlaced = true
            layer.removeAllAnimations()
            superview?.layer.removeAllAnimations()
        }
        placeViews()
        showWhatsNear()
    }

    /// For a tap in the blame. Found when asked, so nothing tracks the pieces while scrolling.
    static func piece(atWindowY y: CGFloat, in window: UIWindow) -> CodePieceUIView? {
        var views: [UIView] = [window]
        while let view = views.popLast() {
            if let piece = view as? CodePieceUIView, piece.blame != nil {
                let frame = piece.convert(piece.bounds, to: nil)
                if frame.minY <= y, y < frame.maxY { return piece }
            }
            views.append(contentsOf: view.subviews.filter { !$0.isHidden && $0.alpha > 0 })
        }
        return nil
    }

    /// `nil` if there's none.
    func blameHunk(atWindowY y: CGFloat) -> (hunk: GitBlameHunk, focus: BlameFocus)? {
        guard let blame, let found = layout?.line(atY: convert(CGPoint(x: 0, y: y), from: nil).y) else { return nil }
        let line = firstFileLine + found.line
        guard let hunk = blame.hunks.first(where: { $0.lines.contains(line) }) else { return nil }
        // In the commit's version of the file.
        let lineThere = (hunk.originalStartLine ?? hunk.startLine) + (line - hunk.startLine)
        return (hunk, BlameFocus(path: hunk.originalPath ?? blame.path, line: lineThere))
    }
}

/// The line a blame was tapped on, in the commit it names: where that file's diff opens.
nonisolated struct BlameFocus: Hashable, Sendable {
    let path: String
    /// 1-based, in the commit's version of the file.
    let line: Int
}

/// Where to open a page: its `line` (0-based) with its top at `screenY` (window coordinates).
nonisolated struct PageAnchor: Codable, Hashable, Sendable {
    let line: Int
    let screenY: CGFloat
}

/// What a piece draws: its code, or what's beside or behind it.
class CodeOverlayView: UIView {
    var layout: CodePieceLayout?
    var firstFileLine = 1

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        isUserInteractionEnabled = false
        contentMode = .redraw
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
}

/// The code, with the word marked in it.
final class CodeDrawingView: CodeOverlayView {
    /// See `CodePieceLayout.rects(of:)`.
    var mark: String?

    override func draw(_ rect: CGRect) {
        guard let layout, let context = UIGraphicsGetCurrentContext() else { return }
        if let mark, !mark.isEmpty {
            tintColor.withAlphaComponent(0.3).setFill()
            for rect in layout.rects(of: mark) {
                UIBezierPath(roundedRect: rect, cornerRadius: 3).fill()
            }
        }
        layout.draw(in: context)
    }
}

/// Who last changed a piece's lines: "Kim · 3y" at the first line of each commit's run, and a bar
/// beside it, stronger the more recent.
final class CodeBlameView: CodeOverlayView {
    var hunks: [GitBlameHunk] = []

    override func draw(_ rect: CGRect) {
        guard let layout, !hunks.isEmpty else { return }
        let size = max(9, layout.key.style.size - 3)
        let font = UIFont.monospacedDigitSystemFont(ofSize: size, weight: .regular)
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font, .foregroundColor: UIColor.secondaryLabel, .paragraphStyle: style,
        ]
        let now = Date()
        // Runs of rows from the same hunk.
        var runs: [(hunk: GitBlameHunk, top: CGFloat, bottom: CGFloat)] = []
        for row in layout.lineRows() {
            let line = firstFileLine + row.line
            guard let hunk = hunks.first(where: { $0.lines.contains(line) }) else { continue }
            if let last = runs.last, last.hunk == hunk {
                runs[runs.count - 1].bottom = row.bottom
            } else {
                runs.append((hunk, row.top, row.bottom))
            }
        }
        for run in runs {
            let days = max(0, now.timeIntervalSince(run.hunk.date) / 86_400)
            let strength = run.hunk.isBoundary ? 0.1 : max(0.1, 0.7 * exp(-days / 180))
            let bar = CGRect(x: bounds.width - 7, y: run.top + 1, width: 3, height: max(2, run.bottom - run.top - 2))
            tintColor.withAlphaComponent(strength).setFill()
            UIBezierPath(roundedRect: bar, cornerRadius: 1.5).fill()
            let label = Self.label(for: run.hunk, now: now) as NSString
            label.draw(with: CGRect(x: 4, y: run.top, width: bounds.width - 16, height: font.lineHeight),
                       options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attributes, context: nil)
        }
    }

    /// "Kim · 3y", or "older" for a change from before the downloaded history.
    static func label(for hunk: GitBlameHunk, now: Date) -> String {
        let name = hunk.author.split(separator: " ").first.map(String.init) ?? hunk.author
        guard !hunk.isBoundary else { return name + " · " + String(localized: "older") }
        return name + " · " + age(since: hunk.date, now: now)
    }

    /// "now", "5m", "3h", "2d", "4w", "8mo", "3y".
    static func age(since date: Date, now: Date) -> String {
        let seconds = max(0, now.timeIntervalSince(date))
        switch seconds {
        case ..<60: return String(localized: "now")
        case ..<3_600: return "\(Int(seconds / 60))m"
        case ..<86_400: return "\(Int(seconds / 3_600))h"
        case ..<(86_400 * 7): return "\(Int(seconds / 86_400))d"
        case ..<(86_400 * 30): return "\(Int(seconds / (86_400 * 7)))w"
        case ..<(86_400 * 365): return "\(Int(seconds / (86_400 * 30)))mo"
        default: return "\(Int(seconds / (86_400 * 365)))y"
        }
    }
}

/// Green for added lines, red for removed ones, across the block's whole width.
final class CodeDiffBackgroundView: CodeOverlayView {
    override func draw(_ rect: CGRect) {
        guard let layout, let marks = layout.diffLines else { return }
        for row in layout.lineRows() {
            let index = row.line - layout.firstLine
            guard index >= 0, index < marks.count, let color = Self.color(for: marks[index].kind) else { continue }
            color.setFill()
            UIRectFill(CGRect(x: 0, y: row.top, width: bounds.width, height: row.bottom - row.top))
        }
    }

    /// The same as the diff pages' (`DiffText`).
    static func color(for kind: UnifiedDiff.Line.Kind) -> UIColor? {
        switch kind {
        case .added: UIColor.systemGreen.withAlphaComponent(0.16)
        case .removed: UIColor.systemRed.withAlphaComponent(0.16)
        case .hunk, .context, .note: nil
        }
    }
}

final class CodeLineNumbersView: CodeOverlayView {
    override func draw(_ rect: CGRect) {
        guard let layout, let context = UIGraphicsGetCurrentContext() else { return }
        layout.drawNumbers(in: context, right: bounds.width - CodePeek.numberGap, firstFileLine: firstFileLine)
    }
}
