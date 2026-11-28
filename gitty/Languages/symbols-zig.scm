; Declarations and their members in Zig, for Symbols mode.
;
; Uses the tags.scm conventions: the definition is captured as @definition.<kind> and its name
; as @name. @name.prefix is shown before the name (`test "adds"`). A constant whose value is a
; struct, enum, union, opaque or error set is a type, and a container (see SymbolLanguage.zig):
; its fields, functions and declarations get cards too, named `Point.init`. When patterns give
; one declaration two kinds, the later one wins, so the more specific patterns come last.

; Constants and variables; inside a container they're its properties
(variable_declaration "const" (identifier) @name) @definition.constant
(variable_declaration "var" (identifier) @name) @definition.variable
[
  (struct_declaration (variable_declaration (identifier) @name) @definition.property)
  (enum_declaration (variable_declaration (identifier) @name) @definition.property)
  (union_declaration (variable_declaration (identifier) @name) @definition.property)
  (opaque_declaration (variable_declaration (identifier) @name) @definition.property)
]

; Functions, and methods in containers
(function_declaration name: (identifier) @name) @definition.function
[
  (struct_declaration (function_declaration name: (identifier) @name) @definition.method)
  (enum_declaration (function_declaration name: (identifier) @name) @definition.method)
  (union_declaration (function_declaration name: (identifier) @name) @definition.method)
  (opaque_declaration (function_declaration name: (identifier) @name) @definition.method)
]

; Tests
(test_declaration "test" @name.prefix [(string) (identifier)] @name) @definition.function

; Fields, enum values and errors
(container_field name: (identifier) @name) @definition.field
(enum_declaration (container_field name: (identifier) @name) @definition.enum_member)
(error_set_declaration (identifier) @name @definition.enum_member)

; Types: `const Point = struct { … };`
(variable_declaration
  (identifier) @name
  [(struct_declaration) (enum_declaration) (union_declaration) (opaque_declaration)
   (error_set_declaration)]) @definition.type

; Imports aren't symbols: `const std = @import("std");`
((variable_declaration
  (identifier) @name
  (builtin_function (builtin_identifier) @_builtin)) @definition.import
  (#eq? @_builtin "@import"))
