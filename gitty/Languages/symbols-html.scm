; Elements in HTML, for Symbols mode.
;
; Uses the tags.scm conventions: the definition is captured as @definition.<kind> and its name
; as @name; @name.prefix is shown before the name, with a # between (`section#about`). Elements
; with an id are listed, and every <script> and <style>, in file order: one inside another is
; listed too (elements are containers, see SymbolLanguage.html), under its own name.

((element
  (start_tag
    (tag_name) @name.prefix
    (attribute
      (attribute_name) @_attribute
      [(attribute_value) @name (quoted_attribute_value (attribute_value) @name)]))) @definition.element
  (#eq? @_attribute "id"))

(script_element (start_tag (tag_name) @name)) @definition.element
(style_element (start_tag (tag_name) @name)) @definition.element
