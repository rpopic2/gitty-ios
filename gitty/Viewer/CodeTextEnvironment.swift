import SwiftUI

extension EnvironmentValues {
    /// Set at the root, so code views redraw when it changes.
    @Entry var codeTextStyle = CodeTextStyle.current
    /// A word the blocks mark, whole and with its exact case (an occurrences page's). `nil`: the
    /// highlighted identifier.
    @Entry var codeMark: String? = nil
}

/// Code as SwiftUI text: its lines are cut at the edge if they don't wrap.
struct CodeLines: ViewModifier {
    @Environment(\.codeTextStyle) private var codeTextStyle

    func body(content: Content) -> some View {
        if codeTextStyle.wrapsLines {
            content
        } else {
            content
                .fixedSize(horizontal: true, vertical: false)
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                .clipped()
        }
    }
}

/// A post's text grows and shrinks with the code: one of the system's text sizes for every 2 pt.
struct PostTextSize: ViewModifier {
    @Environment(\.codeTextStyle) private var codeTextStyle
    @Environment(\.dynamicTypeSize) private var systemSize

    func body(content: Content) -> some View {
        let sizes = DynamicTypeSize.allCases
        let steps = Int(((codeTextStyle.size - CodeTextStyle.defaultSize) / 2).rounded(.down))
        let index = (sizes.firstIndex(of: systemSize) ?? 0) + steps
        content.dynamicTypeSize(sizes[min(max(index, 0), sizes.count - 1)])
    }
}

extension CodeTextStyle {
    /// The pages' font for SwiftUI text, at a fixed size. The same `Font` each time, so a redrawn title
    /// compares equal and isn't laid out again.
    @MainActor
    var swiftUIFont: Font {
        Self.font(uiFont)
    }

    var previewSize: CGFloat { max(9, size - 2) }

    /// The cards' smaller preview text.
    @MainActor
    var previewFont: Font {
        Self.font(uiFont(size: previewSize))
    }

    @MainActor private static var fonts: [ObjectIdentifier: Font] = [:]

    @MainActor private static func font(_ uiFont: UIFont) -> Font {
        let id = ObjectIdentifier(uiFont)
        if let known = fonts[id] { return known }
        let font = Font(uiFont)
        fonts[id] = font
        return font
    }
}
