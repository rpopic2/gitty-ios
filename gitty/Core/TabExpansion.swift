import Foundation

/// Tabs as spaces up to the next tab stop: SwiftUI's `Text` has none.
nonisolated enum TabExpansion {
    private static let tabWidth = 8

    static func expand(_ text: String) -> String {
        guard text.utf8.contains(UInt8(ascii: "\t")) else { return text }
        // Much faster than Characters, and columns only matter for ASCII code.
        var result = String.UnicodeScalarView()
        result.reserveCapacity(text.utf8.count + 64)
        var column = 0
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\t":
                let spaces = tabWidth - column % tabWidth
                for _ in 0..<spaces { result.append(" ") }
                column += spaces
            case "\n", "\r":
                result.append(scalar)
                column = 0
            default:
                result.append(scalar)
                column += 1
            }
        }
        return String(result)
    }
}
