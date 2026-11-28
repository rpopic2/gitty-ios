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

/// What Symbols mode and syntax highlighting need to know about one language. Adding a language
/// means adding its tree-sitter grammar package, a `symbols-<name>.scm` query and its
/// `highlights-<name>.scm` in `gitty/Languages/`, and an entry in `all`.
nonisolated struct SymbolLanguage: Sendable {
    let name: String
    let fileExtensions: Set<String>
    let language: Language
    /// Definitions found inside these nodes aren't top-level (function bodies, struct fields,
    /// parameters), so they're dropped.
    let bodyNodeTypes: Set<String>
    /// Definitions that keep their members as symbols too (C# classes). Members are named
    /// `Container.Member`. Any other definition swallows what's inside it.
    let containerNodeTypes: Set<String>
    /// Nodes just above a definition that belong to it, like the comment above it: its card starts
    /// with them (Rust's `#[derive(Debug)]`).
    let leadingNodeTypes: Set<String>
    /// Nodes around a definition that belong to it: its card starts with them (Python's
    /// `decorated_definition`, with the decorators).
    let wrapperNodeTypes: Set<String>
    /// Whether members are named after their container (`Type.member`). HTML's aren't: an
    /// element with an id inside another is just `section#about`.
    let qualifiesMembers: Bool
    /// Goes between a name's prefix and the name instead of the usual space (HTML's `#`).
    let prefixSeparator: String?
    /// Runs on the text before parsing. The result must have the same UTF-16 length.
    let prepare: @Sendable (NSString) -> String
    /// The compiled symbols query (`symbols-<name>.scm`, tags.scm conventions).
    let query: Query
    /// The grammar's own highlights query (`highlights-<name>.scm`), for syntax highlighting.
    let highlightsQuery: Query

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
        query = Self.load(queryResource, for: language)
        highlightsQuery = Self.load(highlightsResource, for: language)
    }

    /// A missing or broken query file is a bug in the app, not something to recover from.
    private static func load(_ resource: String, for language: Language) -> Query {
        guard let url = Bundle.main.url(forResource: resource, withExtension: "scm") else {
            fatalError("\(resource).scm is missing from the app bundle")
        }
        do {
            return try Query(language: language, url: url)
        } catch {
            fatalError("\(resource).scm doesn't compile: \(error)")
        }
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
        // Nothing inside these defines anything (an rpc's options, a field's).
        bodyNodeTypes: ["field_options", "enum_value_option"],
        // Their members get cards too: `Person.name`, `People.Get`, `Status.STATUS_OK`. A oneof
        // isn't one: its fields are the message's.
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
        // Their members get cards too: `Point.x`, `Shape.Circle`, `Draw.draw`, `Point.new` (from
        // `impl Point`), `tests.it_works` (from `mod tests { … }`).
        containerNodeTypes: ["struct_item", "union_item", "enum_item", "trait_item", "impl_item", "mod_item"],
        leadingNodeTypes: ["attribute_item"]
    )

    static let python = SymbolLanguage(
        name: "Python",
        fileExtensions: ["py", "pyi"],
        language: Language(tree_sitter_python()),
        queryResource: "symbols-python",
        highlightsResource: "highlights-python",
        // A function's body is a `block`, like a class's: what's inside a function is dropped
        // because the function isn't a container.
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
        // Function bodies, and the blocks of `comptime { }` and tests.
        bodyNodeTypes: ["block"],
        // `const Point = struct { … };`: its fields, functions and declarations get cards too,
        // `Point.init`. (Other constants have nothing inside them that's captured.)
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
        // Their methods and fields get cards too: `Shape.draw`.
        containerNodeTypes: ["class_declaration"],
        wrapperNodeTypes: ["export_statement"]
    )

    static let typeScript = SymbolLanguage(
        name: "TypeScript",
        fileExtensions: ["ts", "mts", "cts"],
        language: Language(tree_sitter_typescript()),
        queryResource: "symbols-typescript",
        highlightsResource: "highlights-typescript",
        // What's inside a function or method is dropped because they aren't containers. (Not
        // `statement_block`: a namespace's body is one too.)
        bodyNodeTypes: [],
        // Their members get cards too: `Circle.draw`, `Shape.area`, `Color.Red`, `Geometry.area`.
        containerNodeTypes: ["class_declaration", "abstract_class_declaration", "interface_declaration",
                             "enum_declaration", "internal_module", "module"],
        // `export`, `declare`, and the statement a `namespace` is.
        wrapperNodeTypes: ["export_statement", "ambient_declaration", "expression_statement"]
    )

    /// TypeScript with JSX: its own grammar, the same symbols query.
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

    /// Every file extension that has symbols (for the project tree's code icon).
    static let symbolFileExtensions: Set<String> = Set(all.flatMap(\.fileExtensions))

    static func extensionHasSymbols(_ fileExtension: String) -> Bool {
        symbolFileExtensions.contains(fileExtension.lowercased())
    }

    static func forExtension(_ fileExtension: String) -> SymbolLanguage? {
        let ext = fileExtension.lowercased()
        return all.first { $0.fileExtensions.contains(ext) }
    }
}
