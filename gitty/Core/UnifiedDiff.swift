import Foundation

/// One file's `git diff`, as lines to draw. The `diff --git`, `index`, `---` and `+++` lines are left
/// out.
nonisolated struct UnifiedDiff: Equatable, Sendable {
    nonisolated struct Line: Codable, Hashable, Sendable {
        enum Kind: Codable, Hashable, Sendable {
            /// `@@ -10,7 +10,8 @@ func draw()`
            case hunk
            case added, removed, context
            /// `\ No newline at end of file`, `Binary files … differ`, mode changes.
            case note
        }

        let kind: Kind
        /// Without its `+`, `-` or space.
        let text: String
        /// `nil` for an added line.
        var oldNumber: Int?
        /// `nil` for a removed line.
        var newNumber: Int?

        /// As in the unified diff.
        var marked: String {
            switch kind {
            case .added: "+" + text
            case .removed: "-" + text
            case .context: " " + text
            case .hunk, .note: text
            }
        }
    }

    let lines: [Line]

    var added: Int { lines.filter { $0.kind == .added }.count }
    var removed: Int { lines.filter { $0.kind == .removed }.count }

    init(_ patch: String) {
        var lines: [Line] = []
        var oldLine = 0, newLine = 0
        var inHunk = false
        for raw in patch.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = raw.hasSuffix("\r") ? raw.dropLast() : raw
            if line.hasPrefix("@@") {
                inHunk = true
                (oldLine, newLine) = Self.starts(of: line)
                lines.append(Line(kind: .hunk, text: String(line)))
                continue
            }
            guard inHunk else {
                // Only the header lines worth saying are kept.
                if line.hasPrefix("Binary files") || line.hasPrefix("old mode") || line.hasPrefix("new mode")
                    || line.hasPrefix("rename from") || line.hasPrefix("rename to") {
                    lines.append(Line(kind: .note, text: String(line)))
                }
                continue
            }
            switch line.first {
            case "+":
                lines.append(Line(kind: .added, text: String(line.dropFirst()), newNumber: newLine))
                newLine += 1
            case "-":
                lines.append(Line(kind: .removed, text: String(line.dropFirst()), oldNumber: oldLine))
                oldLine += 1
            case " ":
                lines.append(Line(kind: .context, text: String(line.dropFirst()), oldNumber: oldLine, newNumber: newLine))
                oldLine += 1
                newLine += 1
            case "\\":
                lines.append(Line(kind: .note, text: String(line)))
            case nil:
                continue  // the end of the patch
            default:
                // The next file's header.
                inHunk = false
                if line.hasPrefix("Binary files") { lines.append(Line(kind: .note, text: String(line))) }
            }
        }
        self.lines = lines
    }

    /// Some lines, for a comment: where they start before and after the change, and as a unified diff
    /// again.
    func selection(_ indices: ClosedRange<Int>) -> (old: Int?, new: Int?, text: String) {
        guard !lines.isEmpty else { return (nil, nil, "") }
        let picked = lines[max(0, indices.lowerBound)...min(lines.count - 1, indices.upperBound)]
        return (picked.lazy.compactMap(\.oldNumber).first, picked.lazy.compactMap(\.newNumber).first,
                picked.map(\.marked).joined(separator: "\n"))
    }

    /// The first old and new line numbers in `@@ -12,5 +12,7 @@`.
    private static func starts(of header: Substring) -> (Int, Int) {
        func number(after marker: Character) -> Int {
            guard let start = header.firstIndex(of: marker) else { return 1 }
            let digits = header[header.index(after: start)...].prefix { $0.isNumber }
            return Int(digits) ?? 1
        }
        return (number(after: "-"), number(after: "+"))
    }
}
