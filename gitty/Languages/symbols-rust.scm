; Items and their members in Rust, for Symbols mode.
;
; Uses the tags.scm conventions: the definition is captured as @definition.<kind> and its name
; as @name. @name.prefix is shown before the name (`impl Display for Point`). Structs, unions,
; enums, traits, impl blocks and inline modules are containers (see SymbolLanguage.rust), so their
; members get cards too, named `Point.new`. Members of an impl use the type's name, without its
; generic arguments. When patterns give one item two kinds, the later one wins: a function is a
; method in an impl or a trait.

; Types
(struct_item name: (type_identifier) @name) @definition.struct
(union_item name: (type_identifier) @name) @definition.struct
(enum_item name: (type_identifier) @name) @definition.enum
(trait_item name: (type_identifier) @name) @definition.interface
(type_item name: (type_identifier) @name) @definition.type
(associated_type name: (type_identifier) @name) @definition.type

; impl blocks: `impl Point`, `impl Display for Point`.
(impl_item
  "impl" @name.prefix
  !trait
  type: [
    (type_identifier) @name
    (scoped_type_identifier) @name
    (primitive_type) @name
    (generic_type type: (_) @name)
  ]) @definition.type
(impl_item
  "impl" @name.prefix
  trait: (_) @name.prefix
  "for" @name.prefix
  type: [
    (type_identifier) @name
    (scoped_type_identifier) @name
    (primitive_type) @name
    (generic_type type: (_) @name)
  ]) @definition.type

; Inline modules (`mod tests { … }`); `mod inner;` only names a file.
(mod_item name: (identifier) @name body: (_)) @definition.module

; Functions, and methods in impls and traits
(function_item name: (identifier) @name) @definition.function
(function_signature_item name: (identifier) @name) @definition.function
(impl_item body: (declaration_list (function_item name: (identifier) @name) @definition.method))
(trait_item body: (declaration_list (function_item name: (identifier) @name) @definition.method))
(trait_item body: (declaration_list (function_signature_item name: (identifier) @name) @definition.method))

; Macros
(macro_definition name: (identifier) @name) @definition.macro

; Constants and statics; associated constants are properties
(const_item name: (identifier) @name) @definition.constant
(static_item name: (identifier) @name) @definition.variable
(impl_item body: (declaration_list (const_item name: (identifier) @name) @definition.property))
(trait_item body: (declaration_list (const_item name: (identifier) @name) @definition.property))

; Fields (named ones; a tuple struct's have no names) and enum variants
(field_declaration name: (field_identifier) @name) @definition.field
(enum_variant name: (identifier) @name) @definition.enum_member
