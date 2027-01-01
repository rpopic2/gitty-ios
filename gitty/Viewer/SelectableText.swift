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
        return result
    }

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
