// swift-tools-version:5.9
import PackageDescription

// The Zig grammar from tree-sitter-grammars/tree-sitter-zig, which has no Swift package of its
// own: its generated parser, built as a C library. See README.md.
let package = Package(
    name: "tree-sitter-zig",
    products: [
        .library(name: "TreeSitterZig", targets: ["TreeSitterZig"]),
    ],
    targets: [
        .target(
            name: "TreeSitterZig",
            path: "Sources/TreeSitterZig",
            sources: ["parser.c"],
            publicHeadersPath: "include",
            cSettings: [.headerSearchPath(".")]
        ),
    ],
    cLanguageStandard: .c11
)
