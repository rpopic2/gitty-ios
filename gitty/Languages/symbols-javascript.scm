; Classes, functions and their members in JavaScript (and JSX), for Symbols mode.
;
; Uses the tags.scm conventions: the definition is captured as @definition.<kind> and its name
; as @name. @name.prefix is shown before the name (`get area`). Classes are containers (see
; SymbolLanguage.javascript), so their methods and fields get cards too, named `Shape.draw`. An
; exported declaration's card starts at `export`. When patterns give one declaration two kinds,
; the later one wins: a constant whose value is a function is a function, and one that's a
; `require(…)` is an import, which isn't shown.

; Classes, functions
(class_declaration name: (identifier) @name) @definition.class
(function_declaration name: (identifier) @name) @definition.function
(generator_function_declaration name: (identifier) @name) @definition.function

; Methods and fields in classes; getters and setters say so
(method_definition name: (_) @name) @definition.method
(method_definition ["get" "set"] @name.prefix name: (_) @name) @definition.method
(field_definition property: (_) @name) @definition.property

; Variables at the top level (not a `for` loop's)
(program (lexical_declaration (variable_declarator name: (identifier) @name)) @definition.variable)
(program (variable_declaration (variable_declarator name: (identifier) @name)) @definition.variable)
(export_statement (lexical_declaration (variable_declarator name: (identifier) @name)) @definition.variable)
(export_statement (variable_declaration (variable_declarator name: (identifier) @name)) @definition.variable)

; …whose value is a function: `const add = (x, y) => x + y;`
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
