; Types, functions and their members in TypeScript (and TSX), for Symbols mode.
;
; Uses the tags.scm conventions: the definition is captured as @definition.<kind> and its name
; as @name. @name.prefix is shown before the name (`get area`). Classes, interfaces, enums and
; namespaces are containers (see SymbolLanguage.typeScript), so their members get cards too,
; named `Circle.draw`. An exported or `declare`d declaration's card starts at `export` or
; `declare` (and a class's decorators). When patterns give one declaration two kinds, the later
; one wins: a constant whose value is a function is a function, and one that's a `require(…)` is
; an import, which isn't shown. Overloads each get a card.

; Types
(class_declaration name: (type_identifier) @name) @definition.class
(abstract_class_declaration name: (type_identifier) @name) @definition.class
(interface_declaration name: (type_identifier) @name) @definition.interface
(type_alias_declaration name: (type_identifier) @name) @definition.type
(enum_declaration name: (identifier) @name) @definition.enum

; Namespaces and ambient modules (`declare module "lib"`)
(internal_module name: (_) @name) @definition.module
(module name: (_) @name) @definition.module

; Functions, with their overload signatures
(function_declaration name: (identifier) @name) @definition.function
(generator_function_declaration name: (identifier) @name) @definition.function
(function_signature name: (identifier) @name) @definition.function

; Methods and fields in classes, and interfaces' members; getters and setters say so
(method_definition name: (_) @name) @definition.method
(method_definition ["get" "set"] @name.prefix name: (_) @name) @definition.method
(method_signature name: (_) @name) @definition.method
(abstract_method_signature name: (_) @name) @definition.method
(public_field_definition name: (_) @name) @definition.property
(property_signature name: (_) @name) @definition.property

; Enum members
(enum_body (property_identifier) @name @definition.enum_member)
(enum_assignment name: (property_identifier) @name) @definition.enum_member

; Variables at the top level and in namespaces (not a `for` loop's)
(program (lexical_declaration (variable_declarator name: (identifier) @name)) @definition.variable)
(program (variable_declaration (variable_declarator name: (identifier) @name)) @definition.variable)
(export_statement (lexical_declaration (variable_declarator name: (identifier) @name)) @definition.variable)
(export_statement (variable_declaration (variable_declarator name: (identifier) @name)) @definition.variable)
(ambient_declaration (lexical_declaration (variable_declarator name: (identifier) @name)) @definition.variable)
(ambient_declaration (variable_declaration (variable_declarator name: (identifier) @name)) @definition.variable)

; …whose value is a function: `const sub = (x: number, y: number) => x - y;`
(program
  [(lexical_declaration (variable_declarator name: (identifier) @name
     value: [(arrow_function) (function_expression) (generator_function)]))
   (variable_declaration (variable_declarator name: (identifier) @name
     value: [(arrow_function) (function_expression) (generator_function)]))] @definition.function)
(export_statement
  [(lexical_declaration (variable_declarator name: (identifier) @name
     value: [(arrow_function) (function_expression) (generator_function)]))
   (variable_declaration (variable_declarator name: (identifier) @name
     value: [(arrow_function) (function_expression) (generator_function)]))] @definition.function)

; …or a `require(…)`: an import
((program
  [(lexical_declaration (variable_declarator name: (_) @name
     value: (call_expression function: (identifier) @_require)))
   (variable_declaration (variable_declarator name: (_) @name
     value: (call_expression function: (identifier) @_require)))] @definition.import)
  (#eq? @_require "require"))
