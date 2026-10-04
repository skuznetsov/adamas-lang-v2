# Property Nominal-Member Syntax SDD

Status: **VERIFIED within the measured Property syntax and projection scope**.
This slice adds direct nominal `property` command syntax with source-backed
binding, shape, and final-owner checks. The linked evidence packet records the
exact inputs and bounded results. It does not establish general Crystal
compatibility, runtime property behavior, or full-source AST parity.

## Admitted contract

A direct `property` command in a class or module nominal body produces a
`CallForm::NominalProperty` with an exact name span and an ordered zero-or-more
argument list. An optional single direct `VisibilityModifier` wrapper is
admitted only for the measured `private` and `protected` forms. Ordinary
expression and method-body Calls retain their prior forms; in particular,
`ImplicitArguments` remains a one-child Call.

The measured argument shapes are:

- An unbound bare name is an implicit Call. A name bound by an earlier
  untyped Property argument may be a Var.
- An untyped default is `Assign(Var, value)`. The assignment updates binding
  state for later Property arguments; a typed declaration does not bind.
- A typed declaration is `TypeDeclaration(Var, type[, value])`. The declared
  type is child 1. Generic applications are admitted in that type position,
  including nested Generic/Nilable type syntax. Generic syntax in initializer
  child 2 is rejected, including through Nilable ancestry.

The captured parser binding state is retained across the measured nested and
sibling nominal classes, including cross-class assignment followed by a
Property reference. Method-local assignment remains isolated. These are
captured parser-to-AST behaviors, not name resolution or runtime scope rules.

## Shape and ownership

The final owner proof requires every `NominalProperty` Call to be a direct
member of the final `NominalBody` of a ClassDef or ModuleDef, or to occupy its
exact measured private/protected wrapper route. Every Property-owned
TypeDeclaration is checked, and every three-child TypeDeclaration anywhere
in the tree must satisfy the Property owner proof, including nongeneric
forms. Existing stored-field, getter, and method generic ownership remains
intact.

Source spelling and spans are checked in the Property-specific context; a
shape-valid renamed Var does not satisfy the source-name requirement. Ordinary
expression Call and initializer grammar is not widened. The native guard
extracts the parsed Property Call and confirms scalar lowering rejects at
that exact Call span.

## Projection contract

Projection is opt-in and accepts the exact composition
`property-nominal-v1` + Def schema `call-block-full-ast-v1` + AST schema
`generic-types-v2`. The immutable Property fixtures retain their measured
`property-nominal-full-ast-v1` profile. The Property Block field vocabulary
and measured nominal-sequence root are enabled only under this selector
composition. Old/default selectors, old Block emission, and legacy selector
behavior remain covered by separate controls.

The main status roster has 31 rows: 22 Complete, 6 Unsupported, and 3
Rejected. The supplemental binding roster has eight rows: 6 Complete, 1
Unsupported, and 1 Rejected. The exact projection set is 28 fixtures (22 main
plus 6 binding), 203 pin nodes and 282 candidate references. Fresh projection
emits 29 wires: the 28 Property fixtures plus a separate legacy-default
control. The separate source-closure check is status-only: 54 pin members are
Accepted; candidate status is 2 Complete and 52 tree-free Unsupported. AST
projection and parity for all 54 closure members remain open.

## Validation

The pre-implementation public RED reported 39 examples, 28 intended status
failures, zero errors, and 11 passing controls. The horizontal colon/equals
guard RED reported 8 examples (6 intended failures, zero errors, 2 controls);
the corrected focused guard run passed 17 examples. Current-source format
passed for 16 paths, the full suite passed 593 examples with zero failures or
errors, and the separate main31 and binding8 status rosters matched their
measured partitions. Fresh projection passed 28 exact Property pairs, 25
controls, the 125-node legacy control, and the historical 11-node
CallWithBlock control. The 54-source closure run matched the bound source
manifest and status expectations. The evidence packet contains exact records,
hashes, and the setup-failure history.

## Exclusions

This slice does not implement macro expansion, generated accessors,
initialization, property runtime semantics, name/type resolution, generic
specialization, general lowering, arbitrary initializer grammar, complete
Crystal/stdlib compatibility, whole-source AST parity, or bootstrap
completion. Native lowering remains fail-closed for the Property Call.
