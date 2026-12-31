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

extension CodeTextStyle {
    /// The pages' font for SwiftUI text, at a fixed size. The same `Font` each time, so a redrawn title
    /// compares equal and isn't laid out again.
    @MainActor
    var swiftUIFont: Font {
        Self.font(uiFont)
    }

    /// The cards' smaller preview text.
    @MainActor
    var previewFont: Font {
        Self.font(uiFont(size: max(9, size - 2)))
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
