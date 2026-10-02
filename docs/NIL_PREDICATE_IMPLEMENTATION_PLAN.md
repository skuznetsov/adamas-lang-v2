# Nil predicate syntax implementation plan

**Status:** DESIGN-SEALED; bounded syntax/projection VERIFIED.
**Risk:** CAUTION, because this changes public parser classification and the
normalized Crystal AST. Verification is limited to the syntax and consumer
scope stated in the [SDD](NIL_PREDICATE_SDD.md) and
[evidence packet](../.landmark/evidence/nil-predicate-syntax.json).

## Phase 1 — public-parser RED

Add `spec/frontend/nil_predicate_spec.cr` with a public `AdamasV2::Parser`
test that requires `value.nil?` in a typed nominal method body to be
`Complete` with a tree. Preserve an ordinary receiver-call control
(`value.to_s`) and a pin-rejected separated-argument control
(`value.nil? ()`, tree-free `Rejected`). The current predicate assertion must
fail specifically because the candidate rejects the `nil?` keyword after
`.`; a spec compilation error or projection preflight failure is not the RED.
The original RED capture bound the then-current 47 source modules. That
capture-time source set is historical after adding `NilPredicateParser`; final
candidate checks must enumerate and bind all 48 current closure sources, the
exact spec/helpers/fixtures/tools, the explicit cached Crystal 1.21.1 binary
and parser sources, and the bounded runner. Capture actual argv,
before/after hashes, logs, timeout, and 1 MiB output ceiling under a fresh
label.

The independent current RED matrix already records the parser boundary:
`.cache/oracle/verification/nil-predicate-design/runs/nil-predicate-boundary-candidate-20261002-02/record.json`
(SHA-256 `0f74777796da5466379f04fc02d2d9f976755b25227b887731ee0fbce572fe4b`).
The matching pin record is `runs/nil-predicate-boundary-pin-20261002-04/record.json`
(SHA-256 `5f31bcd4497d5a187afb253143a5473f1ff6cfa6aa9d97f83ba201971786cb27`).
The full-AST pin capture has 18 accepted shapes, 159 nodes, and 18 `IsA`
nodes: `.cache/oracle/verification/nil-predicate-full-ast/runs/nil-predicate-full-ast-20261002-01/record.json`
(SHA-256 `a1e6dda25057b05a4bf20e18f2311f8abdd5a7b6b846b27806d79dbf1fd5f684`).
The focused public-parser RED has also been captured: 3 examples, 1 intended
failure, 0 errors. Only the predicate `Complete` assertion fails with
`expected a method name after '.'`; the other two controls pass. Its stable
66-input record is
`.cache/oracle/verification/nil-predicate-design/runs/nil-predicate-public-red-20261002-01/record.json`
(SHA-256 `af0d0bd7472dbfc6f9daa91dff130cad2fed1b9fb2d70c6abc65b4408adff3a0`).
Root independently authenticated its stable inputs and log digests, as well as
those for the pin-only trivia AST capture below.

**Stop if:** the pin rejects the intended nominal body case, the focused spec
fails before its status assertion, or the record is not stable and bound to
the exact inputs. Repair the test/probe; do not weaken the assertion.

## Phase 2 — source-owned parser and node

After SDD review, add a small private parser helper at
`src/adamas_v2/frontend/nil_predicate_parser.cr` and require it in
`src/adamas_v2.cr` immediately before `expression_parser.cr`. On each
receiver-postfix iteration, call the helper before the existing
`current_token` demand and before consuming the dot. It performs speculative,
suffix-scoped raw `raw_item_at` lookahead across trivia, dot, trivia, and the
exact `Keyword nil?`. Commit only a recognized suffix through normal
`ParseSession` demand APIs; on no match leave the legacy cursor unchanged. The
measured trivia includes horizontal whitespace, newlines, and complete line
comments on either side of the dot; it excludes semicolons and standalone CR.
Do not broaden general cursor behavior.

Append the node kind in `syntax_node.cr`, and update `syntax_source_layout.cr`,
`syntax_node_expression_validator.cr`, `syntax_node_callable_validator.cr`,
and `syntax_node_shape_validator.cr` so `NilPredicate` has one validated
expression receiver, is admitted by the callable expression whitelist, and
has exact source-owned suffix bytes, no unrelated metadata, same-revision
spans, and no partial publication. Ensure current tree-validation dispatch
reaches these checks; edit `syntax_tree_validator.cr` only if the existing
dispatch requires it. Keep scanner/token changes and parser budgets out of
scope.

Source closure changes only for the new source file and its one root `require`:
the measured inventory moves from 47 members / 51 local edges to 48 / 52. Keep
the exact 48-member and 52-edge assertions and positive 48-member plus negative
49-member harness controls. Preserve the per-file 65,536-byte cap, aggregate
524,288-byte cap, 120-second timeout, 1 MiB capture cap, 32 pin samples, and
parser limits (nesting 128, nodes 100,000, AST depth 256).

## Phase 3 — projection and adversary checks

Adapter ownership for a separately coordinated implementation turn is
`tools/candidate/source_span_pin_normalizer.py`,
`tools/candidate/compare_parser_slice.py`, and
`tools/candidate/parser_slice_projection.cr`. Keep the legacy schema/API
default unchanged. Project only the explicit NilPredicate node to
`Crystal::IsA(receiver, global unlocated Nil, nil_check: true)` and compare
complete pin AST plus node count for immutable fixtures captured with the
explicit pin. Include receiver Var, NilLiteral, call, parenthesized/grouped,
instance-variable, and chained/suffix cases, plus representative method body,
default, and nominal initializer contexts. Preserve exact source locations
and AST child order.

The source-owned syntax-node/tree validator must reject a receiver with the
wrong source revision. The source-layout wire mutation gate must reject at
least wrong kind/receiver, zero-width or mismatched span, missing/extra children,
unexpected name/value/name span/call/declaration metadata, missing/hidden
dot, clipped `nil?` keyword, invalid suffix boundary, fake `)` inside a
comment, falsely absorbing a pin-rejected spaced `()` as adjacent optional
parentheses, nonempty optional arguments, and a forged span that omits or
extends beyond the suffix. Do not claim the wire mutation gate proves a
source-revision check: the wire has no source-revision identity. The node
layout guard validates only suffix-owned bytes and must allow later syntax,
including a trivia-separated later `()`, to remain subsequent parser input.
Include valid controls
for horizontal/newline/comment trivia around the dot; adjacent `()` with
spaces/tabs/CRLF/comments inside; `nil?x` as tree-free `Rejected`; and both
second-`?` forms as tree-free `Unsupported`. Preserve ordinary `Call` syntax.

The pin accepts `value.nil?? true : false` as `Crystal::If(ternary: true)`,
whose condition is `Crystal::Call(name: "nil?", obj: Var)`, not
`Crystal::IsA`; the condition's pin locations are byte offsets 39–48. Keep
both this and the naked `value.nil??` form tree-free `Unsupported` until
second-`?` scanner/ternary disambiguation is implemented. Do not add a blanket
second-`?` `Rejected` or EOF special case. The full-AST record is
`.cache/oracle/verification/nil-predicate-design/runs/nil-predicate-ternary-full-ast-20261002-01/record.json`
(SHA-256 `b500b27d21243e85d605341f0b72a447557e8a3ceb9805aa57bee0530f9b7a08`).
The separate pin-only trivia AST capture adds eight accepted fixture cases, 64
nodes, and eight `IsA` nodes. The separately captured supported no-`else` `if`
control adds one fixture, 11 nodes, and one `IsA`; its immutable record is
`.cache/oracle/verification/nil-predicate-full-ast/runs/nil-predicate-if-no-else-full-ast-20261002-01/record.json`
(SHA-256 `66721724d6738c140c443a07c2ffbb138111e1a936957e2fd7e1a5a6a15fc95d`).
Together, the three pin-only captures cover 27 distinct fixture cases, 234
nodes, and 27 `IsA` nodes; record:
`.cache/oracle/verification/nil-predicate-full-ast/runs/nil-predicate-trivia-full-ast-20261002-01/record.json`
(SHA-256 `710088c29225192df053137b6a2559d06813d7a05e38344b2c6e31d3e42129d9`).
These pin captures are design evidence, not candidate parity.

The native guard must take the published, tree-extracted `NilPredicate` ref
from a `Complete` nominal parse and invoke `ScalarLowerer.lower_roots` directly
on its span; expected
result is nil IR/tree and an `UnsupportedSyntax` diagnostic. Separately,
`NativeSliceCompiler` on the same source must fail closed with no executable,
output, or staging files. Do not substitute a containing-class rejection.

Keep the three existing pin-valid but out-of-slice nominal contexts distinct
from parity: the original `parser_nil_predicate_method_if_condition.json` has
an explicit `else`; `parser_nil_predicate_method_while_condition.json` uses a
`while` condition; and `parser_nil_predicate_nominal_body_assignment.json`
reaches the existing typed-ivar-colon `Unsupported` guard. Preserve these as
tree-free candidate `Unsupported` and retain pin ASTs as upstream evidence.
The adapter's separate no-`else` `if` fixture is the supported control; derive
final fixture, parity, and exclusion counts from immutable adapter records
rather than assuming every pin-accepted fixture is eligible.

Preserve separate, explicit SourceSpan schema contracts. The
`--source-span-def-schema` selector applies only to `Crystal::Def` fields
(including the `free_vars` distinction); the
`--source-span-ast-schema` selector applies to non-`Def` AST fields such as
`If`/`Unless`. Both CLI switches and both imported API parameters default to
`legacy-v1`. Existing `If`/`Unless` normalized fields encode
`has_else_location: false`, while the new no-`else` pin capture has
`else_location: null`. Every new NilPredicate fixture uses
`--source-span-def-schema shared-types-v1` and
`--source-span-ast-schema shared-types-v1`. Validate each complete pin tree
against the explicitly selected contracts; do not rewrite old fixtures, infer
a schema from tree shape, or change either legacy default.

## Phase 4 — bounded DoD and rollback

This phase is complete for the frozen source snapshot at predecessor HEAD
`429e76c3a9b45642744a99f872ec282e06042061`, with exact source/input bindings
and run records indexed in the evidence packet. It includes the full 292-example
Crystal suite, format check, Python checks, preserved parser comparisons,
schema controls, consumer guards, mutation/exclusion checks, and fresh 48/52
source-closure capture plus 48/49 harness controls. Bounded runs used the
120-second timeout and 1 MiB output ceiling. The closure capture establishes
membership and parser status, not whole-closure AST parity.

Preserve the 11 existing parser checks as five standard profiles plus six U64
fixture comparisons, not as 11 distinct profiles. Ten comparisons pass; the
nominal-declarations comparison remains a visible failed immutable check
because its expected `qualified_function_type` status is stale. A separate
stable exact-HEAD probe against all 47 sources at HEAD
`429e76c3a9b45642744a99f872ec282e06042061` records `Complete`, matching the
current candidate. The exact-HEAD record is
`.cache/oracle/verification/nil-predicate-integration/runs/nil-predicate-head429e-qualified-type-20261002-01/record.json`
(SHA-256 `54f87f5a0e253ec2db2ef43deb330036385a717e688cc2d5a6041818f3535752`).
Do not alter the failed comparison or count it as a pass in this feature
change; repair its fixture expectation in a separate tooling follow-up.

- `core`: `parser_slice.json`; `functions`: `parser_functions.json`;
  `source-unit`: `parser_source_unit.json`; and
  `nominal-declarations`: `parser_nominal_declarations.json`.
- `source-span`: `parser_source_span.json`, using the unchanged default
  `legacy-v1` schema.
- U64 core: `parser_slice_u64.json` with `core`; U64 SourceSpan:
  `parser_source_span_u64/{grouped,int64_boundary,max,one,zero}.json`, each
  with `source-span` and the default `legacy-v1` schema.

For the standard SourceSpan fixture, compare the CLI result with both schema
options omitted against the result with explicit
`--source-span-def-schema legacy-v1 --source-span-ast-schema legacy-v1`; they
must be identical. Assert that both schema parameters on imported
`SourceSpanProjector` and `compare_files` APIs default to `legacy-v1`. On a
new NilPredicate fixture whose pin tree contains both a `Crystal::Def` and a
no-`else` `Crystal::If`/`Unless`, compare with both selectors explicitly set
to `shared-types-v1`. Each one-sided combination (Def shared / AST legacy and
Def legacy / AST shared) must fail closed against that fixture. Unknown
values for either selector and non-SourceSpan use of a non-default selector
must also fail closed. This proves the independent schema boundaries without
changing the legacy CLI or API behavior. Continue to run
`check_typed_parameter_defaults_projection.py` on the established
shared-types fixtures with `--schema shared-types-v1 --check-legacy-rejection`
so explicit new-schema admission and legacy rejection remain covered. Format
all owned changed Crystal paths, compile the owned Python checkers, and bind
all their inputs. The supported matrix must end with `Complete`, pin-valid
out-of-slice rows tree-free `Unsupported`, recognized malformed rows
tree-free `Rejected`, exact normalized AST parity only on eligible fixtures,
and all consumer guards fail closed. Keep second-`?` forms outside the
malformed-row claim until disambiguated.

The strongest likely failure is treating `nil?` as an ordinary `Call`, losing
pin-valid trivia around the dot, or consuming a separated `()` that the pin
does not attach. The exact AST and trivia matrix are the discriminator. If a
source-layout or native guard fails, stop widening and correct that boundary.
Rollback is limited to the new
`NilPredicateParser`, require, appended enum/validator/layout changes, matching
owned specs/fixtures/adapters, the one-member closure update, and these two
docs/allowlist lines. Restore the prior 47-member / 51-edge inventory and
preserve all unrelated changes.

The bounded parser/projection claim is **VERIFIED** with 24 eligible full-AST
fixture matches (206 pin nodes), three pin-accepted but out-of-slice contexts
kept tree-free `Unsupported`, 34 boundary rows, 44 rejected malformed wire
variants, four positive trees, two source-layout positives, direct native
fail-closed checks, 292 passing specs, and the bounded source-closure and
schema gates. The ten successful legacy comparisons remain preserved; the
stale nominal status check is recorded and source-checked as described above.
Whole-source Crystal/stdlib compatibility, full-closure parity, native
predicate execution, and the S0→S1→S2→S3 bootstrap are outside this syntax
slice and remain open.
