import Foundation

/// What Occurrences looks for: a text and, with Same Kind on, the identifier it is.
nonisolated struct OccurrenceTerm: Equatable, Sendable {
    let text: String
    /// `nil`: the whole word anywhere, comments and strings too.
    let identifier: IdentifierHighlight?

    static let sameKindKey = "occurrencesSameKind"
    static var isSameKind: Bool { UserDefaults.standard.object(forKey: sameKindKey) as? Bool ?? true }
}

/// Where a word is used, whole and with its exact case.
nonisolated enum Occurrences {
    /// `nil` for nothing, more than one line, or something too long to be a name or a short phrase.
    static func term(fromSelection selection: String) -> String? {
        let term = selection.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty, term.count <= 200, !term.contains(where: \.isNewline) else { return nil }
        return term
    }

    /// As a whole word: no word character beside an end that is one (`a.b` still matches inside
    /// `x.a.b.c`).
    static func wholeWords(_ term: String, in text: NSString) -> [NSRange] {
        let needle = term as NSString
        guard needle.length > 0, needle.length <= text.length else { return [] }
        let startsWithWord = isWordCharacter(needle.character(at: 0))
        let endsWithWord = isWordCharacter(needle.character(at: needle.length - 1))
        var found: [NSRange] = []
        var location = 0
        while location < text.length {
            let range = text.range(of: term, options: .literal,
                                   range: NSRange(location: location, length: text.length - location))
            guard range.location != NSNotFound else { break }
            let end = NSMaxRange(range)
            let before = range.location > 0 && isWordCharacter(text.character(at: range.location - 1))
            let after = end < text.length && isWordCharacter(text.character(at: end))
            if !(startsWithWord && before) && !(endsWithWord && after) { found.append(range) }
            location = range.location + 1
        }
        return found
    }

    /// And any character outside ASCII (letters of other scripts).
    static func isWordCharacter(_ c: unichar) -> Bool {
        switch c {
        case 48...57, 65...90, 97...122, 95, 36: true
        case 0..<128: false
        default: true
        }
    }

    /// With an identifier, only those of its kind (any identifier in another language). Files without a
    /// grammar, or without the word, are never parsed.
    static func ranges(of term: OccurrenceTerm, in text: String, fileExtension: String) -> [NSRange] {
        let textRanges = wholeWords(term.text, in: text as NSString)
        guard let identifier = term.identifier, !textRanges.isEmpty,
              SymbolLanguage.forExtension(fileExtension) != nil
        else { return textRanges }
        let map = IdentifierMap(text: text, fileExtension: fileExtension)
        guard map.language != nil else { return textRanges }
        return map.occurrences(of: identifier)
    }

    /// 0-based, both.
    static func line(of location: Int, lineStarts starts: [Int]) -> Int {
        var low = 0, high = starts.count
        while low < high {
            let middle = (low + high) / 2
            if starts[middle] <= location { low = middle + 1 } else { high = middle }
        }
        return max(low - 1, 0)
    }
}
