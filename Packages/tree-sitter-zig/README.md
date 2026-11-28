# tree-sitter-zig

The Zig grammar for gitty's symbols and syntax highlighting, from
[tree-sitter-grammars/tree-sitter-zig](https://github.com/tree-sitter-grammars/tree-sitter-zig)
v1.1.2 (commit `b670c8df85a1568f498aa5c8cae42f51a90473c0`, MIT License, see `LICENSE`). That
repository has no Swift package, so its generated parser is kept here as one, with the product
`TreeSitterZig` and the function `tree_sitter_zig()`.

- `Sources/TreeSitterZig/parser.c` and `Sources/TreeSitterZig/tree_sitter/` are the repository's
  `src/parser.c` and `src/tree_sitter/`, unchanged.
- `Sources/TreeSitterZig/include/tree_sitter_zig.h` declares `tree_sitter_zig()` for Swift.

To update: copy those files from the new tag, then the tag's `queries/highlights.scm` to
`gitty/Languages/highlights-zig.scm` (changing `#lua-match?` to `#match?`), and check that
`symbols-zig.scm` still compiles and the Zig tests pass.
