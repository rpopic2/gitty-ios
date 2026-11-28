; Rule sets in CSS, for Symbols mode.
;
; Uses the tags.scm conventions: the definition is captured as @definition.<kind> and its name
; as @name; @name.prefix is shown before the name (`@keyframes fade`). A rule set is named by its
; selectors (`.button, .button:hover`). Rule sets inside `@media` and `@supports` are listed like
; the others; ones nested in a rule set are part of it.

(rule_set (selectors (_) @name)) @definition.rule
(keyframes_statement "@keyframes" @name.prefix (keyframes_name) @name) @definition.rule
