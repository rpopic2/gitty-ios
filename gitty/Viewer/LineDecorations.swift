import UIKit

extension NSAttributedString.Key {
    /// A `UIColor` filling the whole width of every line it covers, edge to edge (a diff's
    /// added and removed lines). `.backgroundColor` only goes behind the characters.
    nonisolated static let lineBackground = NSAttributedString.Key("gittyLineBackground")
}

/// TextKit 1's layout manager, plus `.lineBackground`: drawn under the text, across the
/// whole line, insets included.
final class LineBackgroundLayoutManager: NSLayoutManager {
    override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: CGPoint) {
        if let storage = textStorage, let context = UIGraphicsGetCurrentContext() {
            let characters = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
            storage.enumerateAttribute(.lineBackground, in: characters) { value, range, _ in
                guard let color = value as? UIColor else { return }
                let glyphs = glyphRange(forCharacterRange: range, actualCharacterRange: nil)
                color.setFill()
                enumerateLineFragments(forGlyphRange: glyphs) { rect, _, container, _, _ in
                    // The fragment spans the container; reach the insets on either side too.
                    let full = CGRect(x: -origin.x, y: rect.minY + origin.y,
                                      width: container.size.width + 2 * origin.x, height: rect.height)
                    context.fill(full)
                }
            }
        }
        super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
    }
}
