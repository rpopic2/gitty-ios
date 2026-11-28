; Classes, functions and their members in Python, for Symbols mode.
;
; Uses the tags.scm conventions: the definition is captured as @definition.<kind> and its name
; as @name. Classes are containers (see SymbolLanguage.python), so their methods and attributes
; get cards too, named `Class.method`. A decorated definition's card starts at its decorators.
; When patterns give one definition two kinds, the later one wins: a function in a class is a
; method. Imports aren't captured.

; Classes
(class_definition name: (identifier) @name) @definition.class

; Type aliases (`type Vector = list[float]`)
(type_alias_statement left: (type (identifier) @name)) @definition.type

; Functions, and methods in classes
(function_definition name: (identifier) @name) @definition.function
(class_definition body: (block (function_definition name: (identifier) @name) @definition.method))
(class_definition body: (block (decorated_definition definition: (function_definition name: (identifier) @name) @definition.method)))

; Globals at the top level (`MAX = 10`, `a, b = 1, 2`, `counter: int = 0`)
(module (expression_statement (assignment left: (identifier) @name)) @definition.variable)
(module (expression_statement (assignment left: (pattern_list (identifier) @name))) @definition.variable)
(module (expression_statement (assignment left: (tuple_pattern (identifier) @name))) @definition.variable)

; Class attributes (`name = "shape"`, a dataclass's `x: int`)
(class_definition body: (block (expression_statement (assignment left: (identifier) @name)) @definition.property))
