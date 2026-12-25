import Foundation

nonisolated struct CodeSymbol: Identifiable, Hashable, Sendable {
    enum Kind: String, Sendable, CaseIterable {
        case function, type, macro, global
        /// A module inside a file (Rust's `mod tests { … }`).
        case module
        /// A CSS rule set (named by its selectors) or `@keyframes`.
        case rule
        case element
        /// Members of types (C# and similar).
        case method, property, field, enumMember
        case file
        /// Some lines of a file (see `LineEntries`): around an occurrence, say.
        case lines
        /// In a diff (`diff` has its lines).
        case hunk

        var title: String {
            switch self {
            case .function: "Function"
            case .type: "Type"
            case .macro: "Macro"
            case .global: "Global"
            case .module: "Module"
            case .rule: "Rule"
            case .element: "Element"
            case .method: "Method"
            case .property: "Property"
            case .field: "Field"
            case .enumMember: "Enum Case"
            case .file: "File"
            case .lines: "Lines"
            case .hunk: "Change"
            }
        }

        var systemImage: String {
            switch self {
            case .function: "function"
            case .type: "cube"
            case .macro: "number"
            case .global: "globe"
            case .module: "shippingbox"
            case .rule: "paintbrush"
            case .element: "chevron.left.forwardslash.chevron.right"
            case .method: "m.square"
            case .property: "p.square"
            case .field: "f.square"
            case .enumMember: "e.square"
            case .file: "doc.text"
            case .lines: "text.alignleft"
            case .hunk: "plusminus"
            }
        }
    }

    /// In the Code level's list, `stableID`: the same as the list grows. Other lists number theirs.
    let id: Int
    let name: String
    let kind: Kind
    /// UTF-16 range in the document, including the comment directly above the definition.
    let range: NSRange
    let line: Int
    /// The first few lines of the definition, for the card.
    let preview: String
    let fileURL: URL
    var endLine: Int? = nil
    /// `false`: just a title, which downloads the file.
    var isDownloaded = true
    /// `false`: its symbols aren't read yet.
    var isIndexed = true
    /// A diff's card: its file's change, and for a hunk its lines.
    var diff: DiffPart? = nil
    /// Tells its file's text from an older one, for what's kept of its code or blame. 0: not in the
    /// Code level's list.
    var fileVersion = 0

    var lineLabel: String {
        switch kind {
        case .file: String(localized: "File")
        case .lines: Self.linesLabel(line, endLine ?? line)
        default: String(localized: "Line \(line)")
        }
    }

    var spokenDescription: String {
        switch kind {
        case .file: "\(kind.title) \(name)"
        case .lines: "\(lineLabel): \(name)"
        default: "\(kind.title) \(name), line \(line)"
        }
    }

    static func linesLabel(_ start: Int, _ end: Int) -> String {
        start == end ? String(localized: "Line \(start)") : String(localized: "Lines \(start)–\(end)")
    }

    /// Its file's address and its place in the file, hashed. Not negative (folder headers' are).
    static func stableID(fileHash: UInt64, index: Int) -> Int {
        var value = fileHash ^ (UInt64(truncatingIfNeeded: index) &* 0x9E37_79B9_7F4A_7C15)
        // splitmix64's finish: every bit of both counts.
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        value ^= value >> 31
        return Int(truncatingIfNeeded: value >> 1)
    }

    /// FNV-1a: the same on every launch, unlike `Hasher`.
    static func fileHash(_ address: String) -> UInt64 {
        var hash: UInt64 = 0xCBF2_9CE4_8422_2325
        for byte in address.utf8 {
            hash = (hash ^ UInt64(byte)) &* 0x0000_0100_0000_01B3
        }
        return hash
    }

    /// The same symbol at another place in a combined list.
    func moved(to id: Int, fileVersion: Int? = nil) -> CodeSymbol {
        CodeSymbol(id: id, name: name, kind: kind, range: range, line: line, preview: preview, fileURL: fileURL,
                   endLine: endLine, isDownloaded: isDownloaded, isIndexed: isIndexed, diff: diff,
                   fileVersion: fileVersion ?? self.fileVersion)
    }
}
