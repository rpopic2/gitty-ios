import SwiftUI
import UIKit

/// A text whose parts can be selected: SwiftUI's own copies only all of it, and in a list not even that.
struct SelectableText: View {
    let text: AttributedString

    var body: some View {
        MeasuredOnce { SelectableTextView(text: text) }
    }
}

/// A list asks for a row's size many times over, and each time a text view lays out all of its text.
/// Kept by width until the view inside changes.
private nonisolated struct MeasuredOnce: Layout {
    func makeCache(subviews: Subviews) -> [CGFloat: CGSize] { [:] }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout [CGFloat: CGSize]) -> CGSize {
        guard let view = subviews.first else { return .zero }
        guard let width = proposal.width, width > 0, width.isFinite else { return view.sizeThatFits(proposal) }
        if let size = cache[width] { return size }
        let size = view.sizeThatFits(ProposedViewSize(width: width, height: nil))
        cache[width] = size
        return size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout [CGFloat: CGSize]) {
        // As it was measured, or it would be again.
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: nil))
    }

    // None: finding the text's baseline lays it out too.
    func explicitAlignment(of guide: HorizontalAlignment, in bounds: CGRect, proposal: ProposedViewSize,
                           subviews: Subviews, cache: inout [CGFloat: CGSize]) -> CGFloat? { nil }
    func explicitAlignment(of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize,
                           subviews: Subviews, cache: inout [CGFloat: CGSize]) -> CGFloat? { nil }
}

private struct SelectableTextView: UIViewRepresentable {
    let text: AttributedString
    @Environment(\.openURL) private var openURL
    /// Made again when it changes.
    @Environment(\.dynamicTypeSize) private var typeSize

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UITextView {
        // TextKit 2 draws a table's cells only as high as their own text, not as their row.
        let view = UITextView(usingTextLayoutManager: false)
        view.isEditable = false
        view.isScrollEnabled = false
        view.backgroundColor = .clear
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.delegate = context.coordinator
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        let coordinator = context.coordinator
        coordinator.open = { openURL($0) }
        // Setting it again would drop the selection.
        guard coordinator.text != text || coordinator.typeSize != typeSize else { return }
        coordinator.text = text
        coordinator.typeSize = typeSize
        view.attributedText = styled
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width > 0, width.isFinite else { return nil }
        return CGSize(width: width, height: uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height)
    }

    /// As `Text` shows it: UIKit doesn't know Markdown's bold, italics and code.
    private var styled: NSAttributedString {
        let font = UIFont.preferredFont(forTextStyle: .subheadline, compatibleWith: UITraitCollection(
            preferredContentSizeCategory: UIContentSizeCategory(typeSize)))
        let result = NSMutableAttributedString(string: String(text.characters),
                                               attributes: [.font: font, .foregroundColor: UIColor.label])
        for run in text.runs {
            let range = NSRange(run.range, in: text)
            if let link = run.link { result.addAttribute(.link, value: link, range: range) }
            guard let intent = run.inlinePresentationIntent else { continue }
            var traits = font.fontDescriptor.symbolicTraits
            if intent.contains(.stronglyEmphasized) { traits.insert(.traitBold) }
            if intent.contains(.emphasized) { traits.insert(.traitItalic) }
            let base = intent.contains(.code) ? font.fontDescriptor.withDesign(.monospaced) : font.fontDescriptor
            if let descriptor = base?.withSymbolicTraits(traits) ?? base {
                result.addAttribute(.font, value: UIFont(descriptor: descriptor, size: 0), range: range)
            }
            if intent.contains(.strikethrough) {
                result.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: range)
            }
        }
        makeTables(in: result, font: font)
        return result
    }

    /// The system draws Markdown's tables: a line of dashes and bars, the one above it, and those with bars below.
    private func makeTables(in text: NSMutableAttributedString, font: UIFont) {
        let string = text.string as NSString
        for table in Self.tables.matches(in: text.string, range: NSRange(location: 0, length: string.length)).reversed() {
            var rows: [[NSRange]] = []
            string.enumerateSubstrings(in: table.range, options: .byLines) { _, line, _, _ in
                rows.append(Self.cells.matches(in: text.string, range: line).map { $0.range(at: 1) })
            }
            // A bar at the end of a line makes an empty cell after it, which isn't one.
            let columns = rows.remove(at: 1).count { $0.length > 0 }
            let block = NSTextTable()
            block.numberOfColumns = columns
            block.collapsesBorders = true
            let result = NSMutableAttributedString()
            for (row, cells) in rows.enumerated() {
                for column in 0..<columns {
                    let cell = NSTextTableBlock(table: block, startingRow: row, rowSpan: 1, startingColumn: column, columnSpan: 1)
                    cell.setWidth(1, type: .absolute, for: .border)
                    cell.setWidth(4, type: .absolute, for: .padding)
                    cell.setBorderColor(.separator)
                    if row == 0 { cell.backgroundColor = .secondarySystemFill }
                    let style = NSMutableParagraphStyle()
                    style.textBlocks = [cell]
                    let start = result.length
                    if column < cells.count { result.append(text.attributedSubstring(from: cells[column])) }
                    result.append(NSAttributedString(string: "\n", attributes: [.font: font]))
                    result.addAttribute(.paragraphStyle, value: style,
                                        range: NSRange(location: start, length: result.length - start))
                }
            }
            text.replaceCharacters(in: table.range, with: result)
        }
    }

    private static let tables = try! NSRegularExpression(
        pattern: #"(?m)^[^|\n]*\|.*\n(?=.*-)[ \t:-]*\|[ \t:|-]*$(?:\n[^|\n]*\|.*$)*\n?"#)
    private static let cells = try! NSRegularExpression(pattern: #"(?:^\s*\|?|\|)\s*((?:\\.|[^|\\])*?)\s*(?=\||$)"#)

    final class Coordinator: NSObject, UITextViewDelegate {
        var text: AttributedString?
        var typeSize: DynamicTypeSize?
        var open: (URL) -> Void = { _ in }

        func textView(_ textView: UITextView, primaryActionFor textItem: UITextItem, defaultAction: UIAction) -> UIAction? {
            guard case .link(let url) = textItem.content else { return defaultAction }
            return UIAction { [weak self] _ in self?.open(url) }
        }

        /// The system can't open or share gitty's own links.
        func textView(_ textView: UITextView, menuConfigurationFor textItem: UITextItem,
                      defaultMenu: UIMenu) -> UITextItem.MenuConfiguration? {
            if case .link(let url) = textItem.content, Reference(url) != nil { return nil }
            return UITextItem.MenuConfiguration(menu: defaultMenu)
        }
    }
}
