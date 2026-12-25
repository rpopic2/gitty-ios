import Foundation
import SwiftTreeSitter

/// Grows a selection to the smallest syntax node bigger than it: `Y` → `X.Y` → `foo(X.Y, b)` → the
/// statement…
nonisolated enum SyntaxSelection {
    /// `nil` without a grammar, or when the selection is already all of it.
    static func range(enclosing selection: NSRange, in text: String, fileExtension: String) -> NSRange? {
        guard let language = SymbolLanguage.forExtension(fileExtension) else { return nil }
        let original = text as NSString
        guard selection.length > 0, NSMaxRange(selection) <= original.length else { return nil }
        let parser = Parser()
        // Ranges are UTF-16.
        guard (try? parser.setLanguage(language.language)) != nil,
              let root = parser.parse(language.prepare(original))?.rootNode
        else { return nil }
        // The deepest node around the selection, and the way down.
        var path: [Node] = [root]
        descend: while let node = path.last {
            for index in 0..<node.childCount {
                guard let child = node.child(at: index) else { continue }
                if contains(child.range, selection) {
                    path.append(child)
                    continue descend
                }
                if child.range.location > selection.location { break }
            }
            break
        }
        for node in path.reversed() {
            let range = node.range
            if contains(range, selection), range.length > selection.length, NSMaxRange(range) <= original.length {
                return range
            }
        }
        return nil
    }

    private static func contains(_ outer: NSRange, _ inner: NSRange) -> Bool {
        outer.location <= inner.location && NSMaxRange(outer) >= NSMaxRange(inner)
    }
}
