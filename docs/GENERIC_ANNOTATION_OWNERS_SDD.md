# Generic annotations on direct nominal owners

**Status: VERIFIED at the bounded syntax, exact-projection, owner/source-span,
preservation, and fail-closed-consumer scope recorded in
[the evidence packet](../.landmark/evidence/generic-annotation-owners.json).**
This SDD extends the existing Generic type grammar to two additional
source-owned declaration slots. It does not claim full Crystal compatibility,
semantic generic handling, or whole-source closure.

## Problem and evidence

Before this owner slice, the Generic type slice admitted recursive
`GenericType` and `NilableType` only in a direct nominal method's ordinary
parameter restriction and receiver-free result. Stored fields and typed getters
use the same parsed type grammar in Crystal; this slice admits those two exact
source-owned positions without turning a type-node kind into permission to use
it anywhere.

The pin-only capture
`.cache/oracle/verification/generic-annotation-owners-design/preparation/runs/generic-owners-pin-20261003-01/record.json`
(SHA-256 `4b3381aa4454aa20cd3806a7c657a5df3c4b8544b175ad995e4782861e60bf37`)
contains eight Accepted rows and 71 nodes. Four are the measured target
owners: direct stored fields and `getter` declarations in ClassDef and
ModuleDef bodies. Their 37 nodes show that the field is a
`TypeDeclaration(InstanceVariable, type)`, while a getter is an implicit
`Call(name="getter")` with one `TypeDeclaration(Var, type)` child. The
captured nested form includes qualified paths, nested Generic applications,
and Nilable wrappers. The other four rows are pin-accepted controls for a
visibility-wrapped getter, an `@ivar` method parameter, a receiver-qualified
method result, and a top-level function parameter; they remain outside this
slice. Candidate status and exact target AST parity are established by the
later bounded v2 route recorded in the evidence packet, not by pin acceptance
alone.

The four target rows are `class_field_array` (7 nodes),
`class_getter_array` (8), `module_field_nested_qualified_nullable` (14), and
`module_getter_array` (8). The nested module field source is
`@items : Hash(String, Array(::AdamasV2::NodeRef?))?`; it exercises qualified
Path ownership through both Generic and Nilable wrappers. The four pin-valid
controls are `private_getter_visibility_control`,
`ivar_parameter_control`, `receiver_result_control`, and
`function_parameter_control`.

## Admitted behavior

Keep the existing Generic grammar unchanged: a Generic node has one Path base
followed by one or more ordered type arguments, with the existing adjacency,
trivia, source-span, suffix, and nesting rules. Nilable and Generic wrappers
may nest recursively in the admitted type slots. No new initializer, macro,
generic argument form, or type semantic is implied.

Admission is limited to direct members of the final `NominalBody` child of a
valid `ClassDef` or `ModuleDef`, preserving the owner's existing flags,
header, type parameters, superclass, and child order:

- A stored field is exactly a `TypeDeclaration` with children
  `[InstanceVariable, type]`; the target's source name begins with `@`, and
  source layout owns the declaration's colon and type. It has no initializer.
- A typed getter is exactly a direct `Call` with name `getter`,
  `CallForm::ImplicitArguments`, no receiver, a source-matching keyword
  `name_span`, and exactly one child: `TypeDeclaration([Var, type])`. The
  getter name, colon, type, and spans must match the source.
- The owner must be the final `ClassDef` or `ModuleDef` body. Existing
  `ClassDef` struct/abstract flags are preserved; they are not a new
  admission discriminator.

The complete tree validator must follow ownership through every
`GenericType` argument and `NilableType` wrapper, then prove the exact
TypeDeclaration slot, direct NominalBody membership, and final ClassDef or
ModuleDef body. A generic implicit-arguments Call shape alone is insufficient:
the validator must reject a forged `setter`, a getter with a receiver or
parentheses, multiple or reordered children, a getter nested in a method or
block, a visibility-wrapped getter, and a Generic tree transplanted through a
Nilable wrapper into another owner.

## Denied and guard-only behavior

Keep Generic outside the two slots above, including `InstanceVariableParameter`
(`@ivar` method arguments), receiver-qualified results, function signatures,
blocks, `NilableCast`, class-variable declarations, and arbitrary
implicit-argument calls or macros. A `VisibilityModifier` that wraps the
field/getter member makes it non-direct and remains denied. This does not
exclude an otherwise-valid enclosing nominal owner merely because an existing
visibility wrapper surrounds that owner; preserve the existing outer-owner
and method behavior. Do not add getter parameters, multiple getter names,
property macros, or field initializers. Existing Path and Nilable behavior
remains as-is.

The established native boundary also remains: syntax-tree validation must
reject an owner-forged tree, and a parser-created admitted Generic ref passed
directly to `ScalarLowerer.lower_roots` must return `UnsupportedSyntax`.
Generic semantics, specialization, and executable output are not part of this
slice.

## Schema and compatibility contract

Keep `generic-types-v1` unchanged as the explicit method-only AST and nominal
projection schema paired with `shared-types-v1` Def fields. The explicit
`generic-types-v2` schema covers the broader owner surface and preserves all
captured AST fields, including `has_doc: false` on ClassDef, ModuleDef, and
TypeDeclaration, Call `name_size`, and NumberLiteral `number_kind`. V2 pairs
with the existing `call-block-full-ast-v1` Def schema, including captured
`has_doc: false` and `has_free_vars: false`. Schemas are selected explicitly;
fixture paths and node shapes do not choose them. Legacy-v1 defaults and
imported no-keyword APIs remain unchanged, and the default and explicit legacy
selectors preserve the existing 43-row route.

The measured v2 nominal roster contains 39 rows: 22 oracle, 12 Unsupported,
and 5 Rejected. It includes the prior method forms, both former field/getter
Unsupported expectations, the four captured ClassDef/ModuleDef owner forms,
the four struct/abstract ClassDef preservation forms, and the pin-accepted
out-of-slice controls. The original ten method AST fixtures remain immutable
and preserve 90 pin nodes under v1 with `shared-types-v1`; the v2 full-AST
route captures and compares the same ten source forms under
`generic-types-v2` and `call-block-full-ast-v1`. The v2 provenance records 18
full pin AST fixtures / 157 nodes: eight owner forms (four ordinary
ClassDef/ModuleDef owners and four struct/abstract ClassDef preservation
forms) plus those ten preserved method controls. Two typed legacy controls
and three exact owner/schema mutants are included in projection checks. The exact fixture
provenance is
[`generic_type_v2_full_ast_provenance.json`](../spec/frontend/fixtures/generic_type_v2_full_ast_provenance.json).

## Falsifiers and residual limits

The measured guards reject Generic smuggled through an outer Nilable into an
unrelated tree location, a getter inside method/block ownership, a
visibility-wrapped member, and malformed getter/schema forms. A parser-created
Generic root still fails closed at native scalar lowering. These checks bound
the exercised attacks; they do not prove general hostile-wire authentication.
The exact pin AST fields, source spans, and declaration metadata are preserved
for all 18 recorded v2 fixtures.

Keep the slice's claim bounded if a denied owner admits a tree, an old default
schema changes output, the v2 route needs a weakened legacy profile, or
whole-source status movement is presented as full-file parsing or AST parity.
Rollback remains limited to the owner admission, v2 projection/normalizer
selectors, and their fixtures; retain the method-only Generic implementation.

The full Crystal/stdlib S0–S3 bootstrap objective remains open.
