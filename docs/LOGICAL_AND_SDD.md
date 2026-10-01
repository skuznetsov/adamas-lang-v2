# Logical `&&` syntax slice

Status: **VERIFIED** for the bounded nominal/method expression syntax, exact
SourceSpan projection, preservation profiles, and fail-closed consumer and
forgery guards below. This does not claim full Crystal, semantic, runtime, LSP,
or bootstrap support.

## Current whole-source frontier

The fresh full-file candidate classifier reports
`Unsupported/UnsupportedSyntax [2594,2628)` for the unchanged 2,628-byte
`src/adamas_v2/frontend/source_revision.cr` (SHA-256
`76be7bc929b004b8a9c8e3d98c88bc35dd5a3c84da2d3bea8482cd867ab7959f`). It
returns no tree/root and `prefix_acceptance_inferred=false`. Byte 2594 is the
authored `[` in `@bytes[offset.to_i32]`. The observation is
`whole-source-status-logical-and-final-20261001-a` in
`.cache/oracle/verification/logical-and-frontier/runs/` (record SHA-256
`c3476a69cb5289003a6fbf96b88caa3b877154007770f005006bbb8c1006e3bd`). The
entry observation `[1550,2628)` at `&&` is historical, not the current
frontier. The facade eagerly classifies the complete lexer stream; neither
result establishes prefix acceptance. Full ordered pin-AST parity for the
source remains open.

## Pin contract and entry evidence

The pin is Crystal 1.21.1 commit
`73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef`, binary SHA-256
`a8dcc320d058107ee84f8504ce42d87d929e2a31ec7f7e41a08992079aaf4fe6`. Its
parser precedence is `or` → `and` → equality/relational → bitwise; its AST has
a distinct `Crystal::And` node. Pinned observations establish that `&&` is
left-associative, binds below equality and above `||`, and is distinct from
single `&`. Parentheses override grouping. A right operand may follow `&&` on
a new line or after a line comment terminated before the operand; newline or
comment before `&&` is rejected. `&&=` is a separate OpAssign form; `&&&` and
dangling `&&` are rejected.

The entry source walk recorded 214 nodes across 24 kinds, including two And
nodes. It records kind, order, location, and ancestry, but not every field or
ordered edge, so it is an inventory rather than full AST parity. The And node
locations begin at byte 1513 (left-expression span start); the source operator
offsets are 1550 and 1580. The entry candidate status matrix reported valid And
and `&&=` as Unsupported/no tree with an Or control Complete. Only one
pre-implementation exact comparator RED was captured for minimal And, plus an
Or comparator GREEN; do not imply that each later fixture had an individual
pre-edit comparator run. These historical entry records and pin matrices are
retained under `.cache/oracle/verification/logical-and-frontier/runs/`.

The supplemental three-case boundary input contained `&&&` and two function
cases. The pin accepted valid And in a typed function and rejected the
malformed function and `&&&`; the candidate's separate scalar/function
`ParserRun` remains Unsupported/no tree for valid And. Post-admission
malformed-status evidence applies to the admitted nominal route only and does
not promise malformed diagnostic parity for the deferred scalar/function
route.

## Admitted syntax

The lexer recognizes exact `&&` as a distinct item and the expression tree
uses a distinct And node. `ExpressionParser` now parses
`parse_or` → `parse_and` → `parse_relational`; `parse_and` folds
left-associatively over complete relational operands. And has exactly two
nonempty expression children in left/right order, no unrelated payload, and a
source span covering both operands. It preserves logical identity; it is not
normalized to Or, a generic call, or single-bitwise `&`.

Horizontal trivia may precede `&&`, but a newline or comment before the token
is rejected. After `&&`, pin-valid whitespace, newline, or a terminated line
comment may precede the right operand. A comment clipped at the operand
boundary is rejected. `&&=` remains Unsupported; `&&&`, leading/misplaced
And, and missing-right-operand And are Rejected/no tree on the admitted
nominal route. Valid And in deferred scalar/function ParserRun remains typed
Unsupported/no tree. The broader ParserRun grammar is unchanged.

## Projection and consumers

And projects to `Crystal::And` with exact ordered children and source
locations. The candidate tree validator and the Python SourceSpan projector
check the source-owned `&&`, strict trivia gap, nonempty operands, child order,
and unrelated metadata. The actual Complete-wire checker rejects empty/Nop or
TypeName children, swapped/duplicate/extra children, altered parent/operand
spans, unrelated payload/metadata, changed operator bytes, a right operand
inside a clipped comment, duplicate node refs, and foreign source revision.
Changing And to Or is rejected by exact pin-AST parity; this is not claimed as
an Or projection guard, and the wire has no ArenaId field from which to claim
a general arena-owner check. Positive pin fixtures preserve path operands and
newline/comment continuations.

No short-circuit execution, truthiness, semantic resolution, lowering, or
runtime behavior is admitted. Native scalar consumers remain fail-closed, and
the nominal inventory remains unchanged; method-body expressions are not
walked into the index.

## Verification at this scope

All 12 current fixtures under
`spec/frontend/fixtures/parser_source_span_logical_and/` pass exact pinned
SourceSpan AST comparisons. They cover minimal and path operands, equality,
And/Or precedence, association, bitwise neighbors, parentheses,
newline/comment after And, Or preservation, and a typed receiver-method case.
The exact records are the `span-*-and-20261001-a` entries and
`span-receiver-and-typed-20261001-a` in
`.cache/oracle/verification/logical-and-frontier/runs/`.

The final focused frontend/parser run reports 73 examples with zero failures,
errors, or pending; focused native and semantic guards report 26/0/0/0. The
full S0 `crystal spec` suite reports 218 examples with zero failures, errors,
or pending. Preserved profiles pass: core 158 rows/117 AST comparisons,
functions 17/13, source-unit 24/12, nominal 34/17, and SourceSpan 125
nodes/147 refs/2 derived. The distinct UInt64 core control is 4 rows/4 pin
checks/4 AST comparisons. The post-admission status matrix confirms malformed
nominal forms are Rejected/no tree, `&&=` is Unsupported/no tree, and valid
scalar/function And is Unsupported/no tree. The actual-wire checker passes
its positive controls and 21 projection guards; And-to-Or is rejected at
exact parity and the foreign revision is rejected before projection.

The curated records and decisive output captures are in
[`logical-and-syntax.json`](../.landmark/evidence/logical-and-syntax.json).
Full-suite and whole-source stderr each contain a configured 184-byte LLD
search-path warning; neither run had empty stderr. The recorded runner
inherits ambient environment and the evidence does not claim hermeticity.

## Falsifiers and residual boundary

This scope would be falsified by any mismatch in the exact pin comparisons, an
And/Or/`&`/`&&=` confusion, malformed nominal And producing a tree, valid
scalar/function And becoming Complete, a well-formed forged And passing the
tree or wire guards, or any projection field/location/child-order mismatch.
It would also be a claim error to call the full source Complete because the
lexer moved past historical byte 1550: the current whole-file result remains
Unsupported at `[2594,2628)` with no tree and no prefix inference.

The adversary verdict is **ROBUST within the bounded syntax, exact projection,
preservation, and fail-closed guard scope above**. Full ordered pin-AST parity,
complete Crystal/stdlib support, semantic/runtime behavior, LSP, and S0–S3
bootstrap remain open.
