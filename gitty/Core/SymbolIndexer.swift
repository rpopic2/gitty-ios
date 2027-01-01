import Foundation
import SwiftTreeSitter

/// Finds the top-level definitions in a source file, and container types' members. The language's query
/// says what one is, by the tags.scm conventions: `@definition.<kind>` on the definition, `@name` on
/// its name (`@name.prefix` is shown before it). The later pattern wins, and a kind that isn't shown
/// (`@definition.import`) hides the node.
nonisolated enum SymbolIndexer {
    static let previewLineCount = 6

    /// A file's entry, before its symbols: it spans the whole text.
    static func fileEntry(of file: URL, text: String) -> CodeSymbol {
        CodeSymbol(id: 0, name: file.lastPathComponent, kind: .file,
                   range: NSRange(location: 0, length: (text as NSString).length),
                   line: 1, preview: preview(of: text.utf16), fileURL: file)
    }

    /// Its first lines, with tabs as `TabExpansion` has them. In one pass: a big project has a million.
    static func preview<Units: Sequence<unichar>>(of text: Units) -> String {
        var shown: [unichar] = [], line = 1, column = 0
        for unit in text {
            switch unit {
            case 9:
                let spaces = TabExpansion.tabWidth - column % TabExpansion.tabWidth
                shown.append(contentsOf: repeatElement(32, count: spaces))
                column += spaces
            case 10:
                if line == previewLineCount { return shown.text }
                shown.append(unit)
                line += 1
                column = 0
            case 13:
                column = 0
            default:
                shown.append(unit)
                column += 1
            }
        }
        return shown.text
    }

    /// Empty for a language it doesn't know.
    static func index(_ text: String, of file: URL) -> [CodeSymbol] {
        guard let language = SymbolLanguage.forExtension(file.pathExtension) else { return [] }
        let units = Array(text.utf16), original = NSString(characters: units, length: units.count)
        let prepared = language.prepare(original)
        let parser = Parser()
        // `parse(_:)` feeds UTF-16, so node ranges are NSRanges. `prepare` keeps the length, so they
        // work on the original too.
        guard (try? parser.setLanguage(language.language)) != nil,
              let tree = parser.parse(prepared)
        else { return [] }

        // Resolved, so the query's predicates apply.
        let matches = language.query.execute(in: tree).resolve(with: .init(string: prepared))
        let definitions = collectDefinitions(matches)
        let builder = SymbolBuilder(file: file, units: units, text: original, language: language)
        let kept = keepTopLevel(definitions, language: language, builder: builder)
        return kept.enumerated().map { index, item in
            builder.symbol(id: index, for: item.definition, name: item.name)
        }
    }

    // MARK: - Matches → definitions

    nonisolated struct Definition {
        let node: Node
        /// `nil`: something that isn't shown (an import).
        var kind: CodeSymbol.Kind?
        /// The one that gave it its kind.
        var pattern: Int
        var names: [NSRange]
        var prefixes: [NSRange]
    }

    /// One per definition node. Several declarators (`int a, b;`) are several matches for one node,
    /// each with its `@name`. The later pattern gives the kind (a Rust function in an impl is a
    /// method).
    private static func collectDefinitions<Matches: Sequence>(_ matches: Matches) -> [Definition]
    where Matches.Element == QueryMatch {
        var order: [UInt] = []
        var byID: [UInt: Definition] = [:]
        for match in matches {
            guard let definition = match.captures.first(where: { $0.nameComponents.first == "definition" }),
                  definition.nameComponents.count > 1
            else { continue }
            let shownKind = Self.kind(for: definition.nameComponents[1])
            let key = definition.node.id
            if byID[key] == nil {
                guard shownKind != nil else { continue }  // `@definition.import` on its own
                byID[key] = Definition(node: definition.node, kind: shownKind, pattern: match.patternIndex,
                                       names: [], prefixes: [])
                order.append(key)
            } else if match.patternIndex > byID[key]!.pattern {
                byID[key]!.kind = shownKind
                byID[key]!.pattern = match.patternIndex
            }
            for capture in match.captures where capture.range.length > 0 {
                switch capture.nameComponents {
                case ["name"] where !(byID[key]!.names.contains(capture.range)):
                    byID[key]!.names.append(capture.range)
                case ["name", "prefix"] where !(byID[key]!.prefixes.contains(capture.range)):
                    byID[key]!.prefixes.append(capture.range)
                default:
                    break
                }
            }
        }
        return order.compactMap { byID[$0] }
            .filter { $0.kind != nil && !$0.names.isEmpty }
            .map { definition in
                var definition = definition
                definition.names.sort { $0.location < $1.location }
                definition.prefixes.sort { $0.location < $1.location }
                return definition
            }
    }

    /// `nil`: not shown (references, imports…).
    private static func kind(for tagKind: String) -> CodeSymbol.Kind? {
        switch tagKind {
        case "function": .function
        case "method": .method
        case "class", "struct", "interface", "type", "enum": .type
        case "macro": .macro
        case "variable", "constant": .global
        case "property": .property
        case "field": .field
        case "enum_member": .enumMember
        case "module": .module
        case "rule": .rule
        case "element": .element
        default: nil
        }
    }

    /// In file order, each with its full name. Drops definitions inside a body (locals, fields,
    /// parameters), or inside a definition that isn't a container (C's `typedef struct {…} Size;`).
    private static func keepTopLevel(
        _ definitions: [Definition], language: SymbolLanguage, builder: SymbolBuilder
    ) -> [(definition: Definition, name: String)] {
        let byID = Dictionary(definitions.map { ($0.node.id, $0) }, uniquingKeysWith: { first, _ in first })
        let sorted = definitions.sorted {
            $0.node.range.location != $1.node.range.location
                ? $0.node.range.location < $1.node.range.location
                : $0.node.range.length > $1.node.range.length  // a type before its members
        }
        var kept: [(definition: Definition, name: String)] = []
        nextDefinition: for definition in sorted {
            var containers: [String] = []
            var current = definition.node.parent
            while let ancestor = current {
                let type = ancestor.nodeType ?? ""
                if language.bodyNodeTypes.contains(type) { continue nextDefinition }
                if let enclosing = byID[ancestor.id] {
                    guard language.containerNodeTypes.contains(type) else { continue nextDefinition }
                    if language.qualifiesMembers { containers.insert(builder.bareName(of: enclosing), at: 0) }
                }
                current = ancestor.parent
            }
            kept.append((definition, (containers + [builder.simpleName(of: definition)]).joined(separator: ".")))
        }
        return kept
    }
}

nonisolated private struct SymbolBuilder {
    let file: URL
    /// `text`'s.
    let units: [unichar]
    let text: NSString
    let language: SymbolLanguage

    /// Without its prefix, to qualify members: `Circle.hash` in `extension Circle`.
    func bareName(of definition: SymbolIndexer.Definition) -> String {
        definition.names.map { text.substring(with: $0) }.joined(separator: ", ")
    }

    /// Its `@name`s joined with ", ", after its prefixes: `impl Display for Point`. No space after
    /// punctuation (`~Circle`, `IList.Add`), and a language's own separator instead (HTML's
    /// `section#about`).
    func simpleName(of definition: SymbolIndexer.Definition) -> String {
        let names = bareName(of: definition)
        let prefix = definition.prefixes.map { text.substring(with: $0) }.joined(separator: " ")
        guard let last = prefix.last else { return names }
        if let separator = language.prefixSeparator { return prefix + separator + names }
        return prefix + (last.isLetter || last.isNumber ? " " : "") + names
    }

    func symbol(id: Int, for definition: SymbolIndexer.Definition, name: String) -> CodeSymbol {
        // Python's starts at its decorators.
        var node = definition.node
        while let parent = node.parent, language.wrapperNodeTypes.contains(parent.nodeType ?? "") {
            node = parent
        }
        let body = trimmingTrailingWhitespace(node.range)
        let start = leadingComment(of: node)?.range.location ?? body.location
        let range = NSRange(location: start, length: NSMaxRange(body) - start)
        return CodeSymbol(
            id: id,
            name: name,
            kind: definition.kind ?? .global,
            range: range,
            line: Int(node.pointRange.lowerBound.row) + 1,
            preview: SymbolIndexer.preview(of: units[body.location..<NSMaxRange(body)]),
            fileURL: file,
            isOneLine: text.rangeOfCharacter(from: .newlines, options: [], range: range).location == NSNotFound
        )
    }

    /// The first of the comments directly above the node: no blank line between, and not a trailing
    /// comment. Leading nodes (Rust's `#[derive(Debug)]`) count.
    private func leadingComment(of node: Node) -> Node? {
        var first: Node?
        var rowBelow = Int(node.pointRange.lowerBound.row)
        var sibling = node.previousNamedSibling
        while let comment = sibling, isLeading(comment) {
            let row = Int(comment.pointRange.lowerBound.row)
            guard Int(comment.pointRange.upperBound.row) + 1 >= rowBelow else { break }  // blank line
            if let before = comment.previousNamedSibling, !isLeading(before), endRow(of: before) == row {
                break  // `int x; // note` belongs to the line it's on
            }
            first = comment
            rowBelow = row
            sibling = comment.previousNamedSibling
        }
        return first
    }

    private func isLeading(_ node: Node) -> Bool {
        guard let type = node.nodeType else { return false }
        return type.contains("comment")  // comment, line_comment, block_comment…
            || language.leadingNodeTypes.contains(type)
    }

    /// Nodes that include their newline (`#define`) end at column 0 of the next line.
    private func endRow(of node: Node) -> Int {
        let range = node.pointRange
        let row = Int(range.upperBound.row)
        return range.upperBound.column == 0 && range.upperBound.row > range.lowerBound.row ? row - 1 : row
    }

    /// `#define` nodes include their newline.
    private func trimmingTrailingWhitespace(_ range: NSRange) -> NSRange {
        var end = NSMaxRange(range)
        while end > range.location,
              let scalar = Unicode.Scalar(text.character(at: end - 1)),
              CharacterSet.whitespacesAndNewlines.contains(scalar) {
            end -= 1
        }
        return NSRange(location: range.location, length: end - range.location)
    }
}

nonisolated extension [unichar] {
    /// Swift is slow at UTF-16, and nearly all code is ASCII.
    var text: String {
        allSatisfy { $0 < 128 } ? String(decoding: map { UInt8($0) }, as: UTF8.self) : String(decoding: self, as: UTF16.self)
    }
}
