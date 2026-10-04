# Direct nominal constant assignment

Status: **VERIFIED only within the measured parser, owner, selected AST
projection, native fail-closed, and current-source status scopes** recorded in
the [evidence packet](../.landmark/evidence/nominal-constant-member-syntax.json).
The syntax is additive; it does not add constant evaluation or general Crystal
compatibility.

## Admitted syntax

A direct nominal constant assignment has the syntax-tree shape
`Assign(Path, value)` and must be a direct child of the final `NominalBody` of
a `ClassDef` or `ModuleDef`. The measured owners include modules, classes,
structs, abstract classes, and nested nominal declarations. Target Paths may be
relative, qualified, or rooted with `::`; sibling order is retained.

One visibility route is admitted:
`VisibilityModifier(Assign(Path, value))`, with source and metadata agreeing
on `private` or `protected`. The wrapper must have a Path target, a horizontal-
only source gap after the keyword, and the same direct final nominal owner.
Every visibility-to-Assign edge is checked, including forged Var-target
assignments. Only the declared Private and Protected metadata values pass; an
unknown enum payload fails. A `private class` wrapper instead encloses the
ClassDef, so a constant within that class remains a direct class-body member.
These routes are distinct.

The allowed RHS node kinds are `StringLiteral`, `NumberLiteral`,
`BoolLiteral`, `Path`, and a bare zero-child implicit `Call`. The parser checks
the completed arena node kind and CallForm, rather than inferring eligibility
from the first token. Other parsed expression roots return tree-free
Unsupported before final tree validation. This excludes the measured operator,
receiver-call, nil, parenthesized, and command-call forms. NumberLiteral follows
the parser's supported payload and validation range, not only values that
happened to occur in the fixture corpus.

Each RHS parses under an empty local-binding map and restores the enclosing map
in `ensure`. Thus a name previously introduced by a Property assignment is an
implicit Call inside the constant RHS, and parser state after the RHS resumes
with the prior map. Constants do not introduce local bindings. This does not
change method-local binding isolation.

## Source and ownership invariants

The constant parser reuses the existing Path and expression parsers while
checking their source geometry before publishing an Assign. A Path's leading
`::` begins its span; internal `::` separators are contiguous with their
preceding segment and only horizontal trivia may follow a separator. The
equals corridor and visibility prefix are source-owned and horizontal-only.
Out-of-slice Path trivia returns Unsupported without creating a tree or
deferring an invalid tree to the validator. The shared Path grammar and legacy
scanner policy remain unchanged.

The three measured typed-colon forms are Rejected, not TypeDeclarations. The
parser uses the TypeColon scan decision only while recognizing a constant
target and its operator boundary, rejects `:`, then restores Legacy before
parsing the RHS. Compound `+=`, `-=`, and `*=` are rejected at the operator
span. Legacy colon and method-Path compound-assignment controls remain on their
existing routes.

Local Assign validation requires exactly two ordered children, a source-owned
Path target, the horizontal equals/value corridor, and an allowed RHS node.
After ordered span validation, unique parent-index construction, and
reachability checks, the final owner validator accepts only the direct nominal
route or its exact private/protected wrapper. It rejects top-level, method,
control-body, expression-nested, and arbitrary-wrapper placements. It also
checks every visibility wrapper whose child is an Assign so a forged non-Path
target cannot bypass the constant-specific proof.

## Measured status and projection

The fixed 40-row candidate matrix is 22 Complete, 12 Unsupported, and 6
Rejected. The 22 Complete rows contain 18 constant forms and four existing
Property/method preservation controls. The 12 Unsupported rows cover syntax
outside this slice; the six Rejected rows cover typed-colon forms, missing RHS,
malformed target Path, and compound reassignment. The original pre-change
candidate baseline was four Complete and 36 Unsupported.

The exact selected projection uses fixture schema 1 and profile
`nominal-constant-full-ast-v1`, provenance profile
`nominal-constant-full-ast-provenance-v1`, and this explicit selector tuple:

```text
nominal_constant_schema = nominal-constant-v1
property_schema         = property-nominal-v1
def_field_schema        = call-block-full-ast-v1
ast_field_schema        = generic-types-v2
```

All 22 selected fixtures match their pinned ASTs exactly: 140 pin nodes and
224 candidate nodes across the captured wires. The checker also exercises 22
selector, source, and forgery controls. This is selected fixture projection,
not authentication of arbitrary wire inputs or full-source AST parity. The
status-only 56-source closure has three Complete and 53 tree-free Unsupported
results; full-source AST projection and parity remain open.

An extracted admitted Assign fails closed in the native scalar consumer:
`ScalarLowerer#lower_roots(tree, [assign.ref], assign.span)` returns
`InvalidScalarTree` with “assignment target is not a local” and no
`ScalarTree`. This establishes a syntax boundary only.

## Exclusions and falsifiers

No TypeDeclaration route is added. Hash/binary RHS, control-flow placement,
method or receiver-method constants, nested dynamic RHS, top-level assignment,
and parenthesized local assignment remain outside the slice. The measured
receiver-method row is blocked by missing receiver-method result support; it
does not prove a dynamic-constant diagnostic. The nested Path-assignment row
is preempted by parenthesized-expression grammar and does not establish a
general nested-dynamic rule.

No constant evaluation, macro expansion, accessor behavior, name/type
resolution, type inference, native assignment lowering, runtime semantics,
ABI behavior, or bootstrap capability follows from these results. The
strongest regressions to watch are RHS binding leakage, a non-allow-listed RHS
or visibility route passing validation, malformed Path trivia creating a
tree, owner bypass through a forged wrapper, or a change to ordinary Legacy
colon/operator behavior. Refresh the packet-bound claims if production,
fixtures, projection tooling, pinned compiler, toolchain, or admitted owner
policy changes.
