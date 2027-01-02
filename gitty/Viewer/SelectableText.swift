import SwiftUI
import UIKit

/// A text whose parts can be selected: SwiftUI's own copies only all of it, and in a list not even that.
struct SelectableText: View {
    let text: AttributedString
    /// In the menu of what's selected. `nil`: not there.
    let onEdit: (() -> Void)?

    private enum Part {
        case text(AttributedString)
        case table([[AttributedString]])
    }

    var body: some View {
        let parts = self.parts
        VStack(alignment: .leading, spacing: 12) {
            ForEach(parts.indices, id: \.self) { index in
                switch parts[index] {
                case .text(let text): MeasuredOnce { SelectableTextView(text: text, onEdit: onEdit) }
                case .table(let rows): MarkdownTable(rows: rows, onEdit: onEdit)
                }
            }
        }
    }

    /// A line of dashes and bars makes a table, with the line above it and those with bars below.
    private var parts: [Part] {
        let string = String(text.characters), lines = string as NSString
        func piece(_ range: NSRange) -> AttributedString {
            Range(range, in: text).map { AttributedString(text[$0]) } ?? AttributedString()
        }
        var parts: [Part] = []
        var end = 0
        for table in Self.tables.matches(in: string, range: NSRange(location: 0, length: lines.length)) {
            if table.range.location > end {
                parts.append(.text(piece(NSRange(location: end, length: table.range.location - end))))
            }
            end = table.range.upperBound
            var rows: [[NSRange]] = []
            lines.enumerateSubstrings(in: table.range(at: 1), options: .byLines) { _, line, _, _ in
                rows.append(Self.cells.matches(in: string, range: line).map { $0.range(at: 1) })
            }
            // A bar at the end of a line makes an empty cell after it, which isn't one.
            let columns = rows.remove(at: 1).count { $0.length > 0 }
            parts.append(.table(rows.map { row in
                (0..<columns).map { $0 < row.count ? piece(row[$0]) : AttributedString() }
            }))
        }
        if end < lines.length { parts.append(.text(piece(NSRange(location: end, length: lines.length - end)))) }
        return parts
    }

    private static let tables = try! NSRegularExpression(
        pattern: #"(?m)\n*(^[^|\n]*\|.*\n(?=.*-)[ \t:-]*\|[ \t:|-]*$(?:\n[^|\n]*\|.*$)*)\n*"#)
    private static let cells = try! NSRegularExpression(pattern: #"(?:^\s*\|?|\|)\s*((?:\\.|[^|\\])*?)\s*(?=\||$)"#)
}

/// As wide as the page, with equal columns. (The system's own tables in a text view don't draw a cell as
/// high as its row.)
private struct MarkdownTable: View {
    let rows: [[AttributedString]]
    let onEdit: (() -> Void)?

    var body: some View {
        Grid(horizontalSpacing: 0, verticalSpacing: 0) {
            ForEach(rows.indices, id: \.self) { row in
                GridRow {
                    ForEach(rows[row].indices, id: \.self) { column in
                        MeasuredOnce { SelectableTextView(text: rows[row][column], onEdit: onEdit) }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            // From 0: a long text would make its column wider.
                            .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                            .background(Color(uiColor: row == 0 ? .secondarySystemFill : .clear))
                            .border(Color(uiColor: .separator), width: 0.5)
                    }
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// A list asks for a row's size many times over, and each time a text view lays out all of its text.
/// Kept by width until the view inside changes.
private nonisolated struct MeasuredOnce: Layout {
    func makeCache(subviews: Subviews) -> [CGFloat: CGSize] { [:] }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout [CGFloat: CGSize]) -> CGSize {
        // A grid first asks how narrow and how wide it can be: it lays out the text for nothing.
        guard let view = subviews.first, let width = proposal.width, width > 0, width.isFinite else { return .zero }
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
    let onEdit: (() -> Void)?
    @Environment(\.openURL) private var openURL
    /// Made again when it changes.
    @Environment(\.dynamicTypeSize) private var typeSize

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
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
        coordinator.onEdit = onEdit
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
        for index in text.characters.indices {
            guard let symbol = IssueText.symbol(ofBox: text.characters[index]) else { continue }
            let image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(font: font))
            let box = NSMutableAttributedString(attachment: NSTextAttachment(image: image ?? UIImage()))
            let color = symbol == "circle" ? UIColor.secondaryLabel : .tintColor
            box.addAttributes([.font: font, .foregroundColor: color], range: NSRange(location: 0, length: box.length))
            // As long as the character, so the others stay in place.
            result.replaceCharacters(in: NSRange(index..<text.characters.index(after: index), in: text), with: box)
        }
        return result
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var text: AttributedString?
        var typeSize: DynamicTypeSize?
        var open: (URL) -> Void = { _ in }
        var onEdit: (() -> Void)?

        func textView(_ textView: UITextView, editMenuForTextIn range: NSRange, suggestedActions: [UIMenuElement]) -> UIMenu? {
            guard let onEdit else { return nil }  // the system's own
            return UIMenu(children: [UIAction(title: String(localized: "Edit")) { _ in onEdit() }] + suggestedActions)
        }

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
