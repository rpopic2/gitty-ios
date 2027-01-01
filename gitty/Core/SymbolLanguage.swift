import Foundation
import SwiftTreeSitter
import TreeSitterC
import TreeSitterCSharp
import TreeSitterCSS
import TreeSitterHTML
import TreeSitterJavaScript
import TreeSitterProto
import TreeSitterPython
import TreeSitterRust
import TreeSitterSwift
import TreeSitterTSX
import TreeSitterTypeScript
import TreeSitterZig

/// Compiled when it's first needed: all the languages' together froze the app for half a second.
private nonisolated final class LazyQuery: @unchecked Sendable {
    private let resource: String
    private let language: Language
    private let lock = NSLock()
    private var compiled: Query?

    init(resource: String, language: Language) {
        self.resource = resource
        self.language = language
    }

    var query: Query {
        lock.withLock {
            if let compiled { return compiled }
            let query = compile()
            compiled = query
            return query
        }
    }

    /// A missing or broken query is a bug in the app.
    private func compile() -> Query {
        guard let url = Bundle.main.url(forResource: resource, withExtension: "scm") else {
            fatalError("\(resource).scm is missing from the app bundle")
        }
        do {
            return try Query(language: language, url: url)
        } catch {
            fatalError("\(resource).scm doesn't compile: \(error)")
        }
    }
}

/// What symbols and highlighting need to know about a language. To add one: its grammar's package (or one in
/// `Packages/`), `highlights-<name>.scm` and `symbols-<name>.scm` in `gitty/Languages`, and an entry in `all`.
/// In both, the later pattern wins; only `#eq?`, `#match?`, `#any-of?` and their `not-` forms work.
nonisolated struct SymbolLanguage: Sendable {
    let name: String
    let fileExtensions: Set<String>
    let language: Language
    /// Definitions inside these aren't top-level, so they're dropped.
    let bodyNodeTypes: Set<String>
    /// Their members are symbols too, named `Container.Member`.
    let containerNodeTypes: Set<String>
    /// Just above a definition, and part of it (Rust's `#[derive(Debug)]`).
    let leadingNodeTypes: Set<String>
    /// Around a definition, and part of it (Python's `decorated_definition`).
    let wrapperNodeTypes: Set<String>
    /// `Type.member`. HTML's aren't: just `section#about`.
    let qualifiesMembers: Bool
    /// Instead of the usual space (HTML's `#`).
    let prefixSeparator: String?
    let prepare: @Sendable (NSString) -> String
    private let symbols: LazyQuery
    private let highlights: LazyQuery
    /// `symbols-<name>.scm`.
    var query: Query { symbols.query }
    /// `highlights-<name>.scm`.
    var highlightsQuery: Query { highlights.query }

    init(
        name: String,
        fileExtensions: Set<String>,
        language: Language,
        queryResource: String,
        highlightsResource: String,
        bodyNodeTypes: Set<String>,
        containerNodeTypes: Set<String> = [],
        leadingNodeTypes: Set<String> = [],
        wrapperNodeTypes: Set<String> = [],
        qualifiesMembers: Bool = true,
        prefixSeparator: String? = nil,
        prepare: @escaping @Sendable (NSString) -> String = { $0 as String }
    ) {
        self.name = name
        self.fileExtensions = fileExtensions
        self.language = language
        self.bodyNodeTypes = bodyNodeTypes
        self.containerNodeTypes = containerNodeTypes
        self.leadingNodeTypes = leadingNodeTypes
        self.wrapperNodeTypes = wrapperNodeTypes
        self.qualifiesMembers = qualifiesMembers
        self.prefixSeparator = prefixSeparator
        self.prepare = prepare
        symbols = LazyQuery(resource: queryResource, language: language)
        highlights = LazyQuery(resource: highlightsResource, language: language)
    }

    static let c = SymbolLanguage(
        name: "C",
        fileExtensions: ["c", "h"],
        language: Language(tree_sitter_c()),
        queryResource: "symbols-c",
        highlightsResource: "highlights-c",
        bodyNodeTypes: ["compound_statement", "field_declaration_list", "parameter_list"],
        prepare: CMacroBlanking.blankingTopLevelMacroCalls(in:)
    )

    static let cSharp = SymbolLanguage(
        name: "C#",
        fileExtensions: ["cs", "csx"],
        language: Language(tree_sitter_c_sharp()),
        queryResource: "symbols-c-sharp",
        highlightsResource: "highlights-c-sharp",
        bodyNodeTypes: ["block", "arrow_expression_clause", "accessor_list",
                        "parameter_list", "bracketed_parameter_list"],
        containerNodeTypes: ["class_declaration", "struct_declaration", "interface_declaration",
                             "record_declaration", "enum_declaration"]
    )

    static let swift = SymbolLanguage(
        name: "Swift",
        fileExtensions: ["swift"],
        language: Language(tree_sitter_swift()),
        queryResource: "symbols-swift",
        highlightsResource: "highlights-swift",
        bodyNodeTypes: ["function_body", "computed_property", "lambda_literal", "willset_didset_block"],
        // `extension` is a class_declaration in this grammar.
        containerNodeTypes: ["class_declaration", "protocol_declaration"]
    )

    static let proto = SymbolLanguage(
        name: "Protocol Buffers",
        fileExtensions: ["proto"],
        language: Language(tree_sitter_proto()),
        queryResource: "symbols-proto",
        highlightsResource: "highlights-proto",
        // Options.
        bodyNodeTypes: ["field_options", "enum_value_option"],
        // Not a oneof: its fields are the message's.
        containerNodeTypes: ["message", "group", "enum", "service", "extend"]
    )

    static let rust = SymbolLanguage(
        name: "Rust",
        fileExtensions: ["rs"],
        language: Language(tree_sitter_rust()),
        queryResource: "symbols-rust",
        highlightsResource: "highlights-rust",
        // Function bodies, closures, `unsafe { }` and const blocks.
        bodyNodeTypes: ["block"],
        // `Point.new` from `impl Point`, `tests.it_works` from `mod tests { … }`.
        containerNodeTypes: ["struct_item", "union_item", "enum_item", "trait_item", "impl_item", "mod_item"],
        leadingNodeTypes: ["attribute_item"]
    )

    static let python = SymbolLanguage(
        name: "Python",
        fileExtensions: ["py", "pyi"],
        language: Language(tree_sitter_python()),
        queryResource: "symbols-python",
        highlightsResource: "highlights-python",
        // A function's body is a `block`, like a class's: its inside is dropped because it isn't a
        // container.
        bodyNodeTypes: ["lambda"],
        containerNodeTypes: ["class_definition"],
        wrapperNodeTypes: ["decorated_definition"]
    )

    static let zig = SymbolLanguage(
        name: "Zig",
        fileExtensions: ["zig"],
        language: Language(tree_sitter_zig()),
        queryResource: "symbols-zig",
        highlightsResource: "highlights-zig",
        // Also `comptime { }`'s and tests'.
        bodyNodeTypes: ["block"],
        // `const Point = struct { … };`. Other constants have nothing inside that's captured.
        containerNodeTypes: ["variable_declaration"]
    )

    static let javaScript = SymbolLanguage(
        name: "JavaScript",
        fileExtensions: ["js", "mjs", "cjs", "jsx"],
        language: Language(tree_sitter_javascript()),
        queryResource: "symbols-javascript",
        highlightsResource: "highlights-javascript",
        // Function and method bodies, and other blocks.
        bodyNodeTypes: ["statement_block"],
        // `Shape.draw`.
        containerNodeTypes: ["class_declaration"],
        wrapperNodeTypes: ["export_statement"]
    )

    static let typeScript = SymbolLanguage(
        name: "TypeScript",
        fileExtensions: ["ts", "mts", "cts"],
        language: Language(tree_sitter_typescript()),
        queryResource: "symbols-typescript",
        highlightsResource: "highlights-typescript",
        // Not `statement_block`: a namespace's body is one too. Functions aren't containers, so their
        // inside is dropped.
        bodyNodeTypes: [],
        // `Color.Red`, `Geometry.area`.
        containerNodeTypes: ["class_declaration", "abstract_class_declaration", "interface_declaration",
                             "enum_declaration", "internal_module", "module"],
        // The last is what a `namespace` is.
        wrapperNodeTypes: ["export_statement", "ambient_declaration", "expression_statement"]
    )

    /// Its own grammar, the same symbols query.
    static let tsx = SymbolLanguage(
        name: "TSX",
        fileExtensions: ["tsx"],
        language: Language(tree_sitter_tsx()),
        queryResource: "symbols-typescript",
        highlightsResource: "highlights-tsx",
        bodyNodeTypes: typeScript.bodyNodeTypes,
        containerNodeTypes: typeScript.containerNodeTypes,
        wrapperNodeTypes: typeScript.wrapperNodeTypes
    )

    static let html = SymbolLanguage(
        name: "HTML",
        fileExtensions: ["html", "htm", "xhtml"],
        language: Language(tree_sitter_html()),
        queryResource: "symbols-html",
        highlightsResource: "highlights-html",
        bodyNodeTypes: [],
        // An element with an id inside another is listed too, under its own name.
        containerNodeTypes: ["element"],
        qualifiesMembers: false,
        prefixSeparator: "#"
    )

    static let css = SymbolLanguage(
        name: "CSS",
        fileExtensions: ["css"],
        language: Language(tree_sitter_css()),
        queryResource: "symbols-css",
        highlightsResource: "highlights-css",
        // Rule sets nested in a rule set are part of it.
        bodyNodeTypes: []
    )

    static let all: [SymbolLanguage] = [.c, .cSharp, .swift, .proto, .rust, .python, .zig,
                                        .javaScript, .typeScript, .tsx, .html, .css]

    static func forExtension(_ fileExtension: String) -> SymbolLanguage? {
        let ext = fileExtension.lowercased()
        return all.first { $0.fileExtensions.contains(ext) }
    }
}
