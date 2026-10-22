# Common Multi-Assignment Grammar SDD

Status: VERIFIED within the measured grammar, source-integrity, native-refusal, selected-AST, and source-capture scope; broader source closure and bootstrap remain open.
Owner: Adamas v2 frontend grammar and source-owned syntax tree.
Scope: parse-only flat multi-assignment to ordinary local names.

## Decision

Admit a flat list of at least two plain local targets in a direct file-root statement or a direct MethodBody statement slot. This includes free/root and nominal methods, plus the measured private/protected method wrappers. The list must be followed by one assignment operator. Its right side contains either one expression or exactly as many top-level expressions as targets. A complete parse publishes a `MultiAssign` node; it does not imply executable scalar IR or runtime evaluation semantics.

Guard multi-assignment in nominal declaration bodies themselves, Proc and brace-call blocks, nested control-flow bodies, defaults, conditions, call/operator arguments, typed initializers, and expression-value positions. Do not broaden the parent host set by adding the node to a general expression list.

Targets are source-authenticated ordinary local names. Preserve order and duplicate occurrences. Exclude discard names, ivars, cvars, globals, constants/paths, `self`, receiver/property/index writes, splats, nested destructuring, and setter forms. Existing single-target assignment stays on its current `Assign` route.

## Node and source ownership

The node carries immutable `MultiAssignmentLayout(target_count : Int32, assignment_span : SourceSpan)` metadata. Children are flat and ordered: the first `target_count` are target references, followed by one or more RHS references. Require at least two targets, and require the RHS count to be one or equal to the target count. Keep duplicate targets as separate children.

Authenticate each top-level RHS child as an ordinary expression kind or a scalar `Assign` node. Keep `MultiAssign` out of the shared ordinary-expression allowlist; a nested multi-assignment cannot be smuggled into a value position through a hand-built syntax tree.

The node span covers the first target through the last RHS expression. The source-association validator owns the target separators, the single `=`, and any top-level RHS separators. Nested call, command-call, and parenthesized-argument commas remain with their existing expression productions. Validate target and RHS order against source spans; do not infer the boundary from child kind alone.

Ownership validation caches full statement membership for the file-root, method-body, and nominal-body source sequences, plus owner verdicts including negative results, so multiple assignments do not rescan the same members. Preserve the reverse membership check for visibility wrappers: a private method wrapper omitted from the nominal member list must not be accepted by validating only the methods that remain listed.

## Shared parser and binding seam

Reuse ephemeral `PlainAssignmentParts` at the shared scalar/multi dispatch seam. It carries the final pending local target, assignment token, and first RHS reference without publishing target or assignment nodes. Let the expression grammar select scalar assignment on `=` or enter the multi-assignment production when its grammar consumes a target comma. Parse each production once. Do not pre-scan source text, duplicate expression parsing, or publish provisional Call/Assign nodes that later become unreachable; the syntax arena is append-only.

Reuse the scalar name-state transition through one final target while keeping all preceding targets pending: begin the final target's assignment state, parse the first RHS expression, bind that final target, parse the RHS suffix, and then bind the pending target prefix. Pin's parser source uses this final-target/prefix structure for N targets, and raw two- and three-target controls confirm the resulting name classifications. Larger target lists follow the same source structure but are not separately measured here. Do not apply the scalar transition independently to every target or claim runtime write/evaluation order.

The pinned parser observations are:

- Fresh `a, b = a, b`: RHS classifications are `Call(a)`, then `Var(b)`.
- Fresh `a, b = a, a`: RHS classifications are `Call(a)`, then `Call(a)`.
- Fresh `a, b = b, b`: Pin raises a self-initialization syntax exception for `b`.
- Fresh `a, b, c = a, b, c`: RHS classifications are `Call(a)`, `Call(b)`, then `Var(c)`.
- With `a` previously bound, `a, b, c = a, b, c` classifies the RHS names as `Var(a)`, `Call(b)`, then `Var(c)`.
- `a, b, c = c, b, a` raises a self-initialization syntax exception for `c`.
- Previously bound and mixed prior/fresh-name controls classify the observed RHS names as Vars.
- `a, a = 1, 2` is accepted and retains both target occurrences.
- The three-target duplicate-target control is accepted and retains source order.
- One RHS expression for three targets is accepted.
- One RHS expression for two targets is accepted; three RHS expressions for two targets and a bare comma list without `=` are refused.

These are parser AST and diagnostic observations, not evidence of runtime evaluation order. Pin's parser source and the measured two- and three-target AST rows support the final-target/prefix binding structure for this admitted grammar. Larger target lists follow the source structure but are not separately measured. Any other unmeasured binding route needs its own Pin control before admission.

## Refusal boundary

Unsupported targets, wrong RHS counts, bare comma lists, and unadmitted parent slots remain on an explicit parser error or unsupported route. Native scalar compilation and lowering must return `UnsupportedSyntax` for a valid root `MultiAssign`; no consumer may crash or silently lower it into scalar assignments. Preserve existing scalar `Assign` behavior.

The direct-statement host fence is intentional. Proc, control-flow, and nominal declaration-body hosts remain closed unless a separate Pin discriminator and source-owner review admits them.

## Adversarial checks and verification

The public Parser regressions check exact child grouping, target count, assignment-token span, source separators, and measured Call/Var classifications. The source-integrity suite attacks malformed metadata, operator spans, separator ownership, target/value reordering, child kinds, and unadmitted hosts. A valid parsed node reaches an explicit native `UnsupportedSyntax` guard without producing IR. A postfix-control assignment remains tree-free Unsupported; Proc, nested control, nominal declaration-body, defaults, conditions, and expression-value hosts stay closed.

The public-constructor RHS-kind falsifier used source `a, b = Int32` with authentic spans and a `TypeName("Int32")` node. It was red before the RHS-kind guard because `SyntaxTree.new` accepted the tree; with the guard, it raises `ArgumentError` under the `MultiAssign layout:` prefix.

The root method-visibility regression surfaced in the 3,152-example full run (two failures and two errors). The visibility rule was narrowed to preserve the root `self`-receiver refusal while admitting receiver-free root methods. The focused 29-example gate then passed; WholeAST-02 matched the added typed private and protected root methods.

At the final measured source state, the unfiltered full suite passed 3,152 examples with zero failures, errors, or pending examples; all 796 declared inputs remained stable. Format-02 checked 25 Crystal paths with no changes. WholeAST-02 covered 202 fixtures: 161 normalized matches, 24 distinct both-refused outcomes, 16 incomparable rows, and one `unsupported_gap`, with no AST mismatch. Its controlled exit 1 reflects those declared nonmatch classes; all 74 comparator self-tests passed, and the previous 174 and 200 fixture outcomes and normalized records were preserved. Root review was ROBUST within the measured parser, source-integrity, native-refusal, and selected-AST scope.

Capture-01 is `Stable / Rejected / NotReady` across 197 source units (64 Complete, 133 Unsupported, 0 Rejected), with 133 untruncated diagnostics. All 63 prior Complete units survived with no removals; `prefix_loop_source_shape_validator.cr` advanced from Unsupported to Complete, while all three new MultiAssign modules remain Unsupported. The audit verified 211 repository source hashes, 197 unit bytes, 10 logs, and five successful stages; runtime was absent and owned cleanup removed 44,885,860 bytes. This does not establish full source closure, runtime execution, native lowering, full Crystal compatibility, or S1/bootstrap. These results are bound to the frozen full-suite, AST, and capture input maps and expire when a covered source, spec, oracle, fixture, capture tool, or pinned compiler input changes.

See the [full-suite result](</opt/mldata_ssd/adamas-v2/multi-assignment-gates-20261022-01/full-02/result.json>), [full-suite audit](</opt/mldata_ssd/adamas-v2/multi-assignment-gates-20261022-01/full-02/root-audit.json>), [WholeAST-02 receipt](</opt/mldata_ssd/adamas-v2/multi-assignment-gates-20261022-01/whole-ast-02/whole-ast-diff-0fpd4kv5/receipt.json>), [WholeAST-02 audit](</opt/mldata_ssd/adamas-v2/multi-assignment-gates-20261022-01/whole-ast-02/whole-ast-diff-0fpd4kv5/root-audit.json>), [Capture-01 report](</opt/mldata_ssd/adamas-v2/multi-assignment-source-capture-20261022-01/capture-01/probe-report.json>), [Capture-01 receipt](</opt/mldata_ssd/adamas-v2/multi-assignment-source-capture-20261022-01/capture-01/receipt.json>), [Capture-01 cleanup](</opt/mldata_ssd/adamas-v2/multi-assignment-source-capture-20261022-01/capture-01/cleanup.json>), and [Capture-01 audit](</opt/mldata_ssd/adamas-v2/multi-assignment-source-capture-20261022-01/capture-01/root-audit.json>).

## Stop, rollback, and evidence lifetime

Stop on any unexpected Pin result, Call/Var mismatch, parser exception, source-association gap, orphaned arena node, unadmitted host acceptance, or native path other than explicit `UnsupportedSyntax`. Do not widen AST normalization to turn a mismatch into a match. Diagnose whether the mismatch belongs to dispatch, binding classification, source ownership, projection, or host admission.

Rollback only the MultiAssign dispatch, node validation/source ownership, binding route, and directly owned tests. If an admitted host fails, remove it from the frontier or revert that host without changing scalar assignment semantics. Revalidate after changes to pinned compiler identity, candidate source, or oracle fixtures. Runtime evaluation and native lowering require separate frontiers.
