# Common Multi-Assignment Grammar SDD

Status: **VERIFIED within the exercised parser, source-membership, binding, integrity, regression, native-refusal, formatter, full-suite, and current source-capture scope** for the file-root and receiver-free grammar plus the represented `def self` control-body extension and implicit method-tail protected-body route. This does not establish native execution, full source closure, full Crystal compatibility, or bootstrap.
Owner: Adamas v2 frontend grammar and source-owned syntax tree.
Scope: parse-only flat multi-assignment with local and instance-variable target leaves in authenticated file-root, receiver-free or represented `def self` method, and already admitted control-body statement routes.

## Mixed-target contract

Admit two-or-more ordered `Var` and `InstanceVariable` targets in authenticated file-root statements, receiver-free or represented `def self` method bodies (including visibility-wrapped definitions), and already admitted control-body statement slots. Direct and nested control owners use the same target, source, and binding rules when their existing ownership checks establish statement membership. `StatementMembershipIndex` remains the direct-membership authority; the source validator authenticates each target's kind, exact spelling/span, position, flat target prefix, assignment token, and value separators. The child layout, target count, and one-or-matched RHS arity are unchanged.

The implicit method-tail route admits only the authenticated protected-body sequence of an `ExceptionHandler` with no own header/end delimiters, when it is the sole content child on an authenticated `MethodBody` route; this applies to receiver-free and `def self` methods. Rescue/else/ensure arms, explicit `begin` handlers, functions, and callbacks remain excluded.

Only local targets enter the lexical local map. A fresh final local moves to `Initializing` while the first RHS is parsed, then to `Bound` before the RHS suffix; an already-bound final local retains its state. Preceding fresh local targets remain pending until the RHS list finishes. At file root, a final IVar target parses only the first RHS in an isolated empty binding frame, then restores the outer frame before the suffix. Method bodies retain their normal binding context. An IVar target never becomes a local. Proc binding replay separately rejects forged RHS `Call`/`Var` classifications, while the source validator authenticates target spelling and layout. Postfix RHS control retains its body-before-condition lexical order. These are parser name-classification observations, not runtime assignment order or execution semantics.

The bounded target set remains `Var` or `InstanceVariable`. CVar, globals, constants/paths, `self`, property/index writes, splats, destructuring, setter forms, and postfix loops remain outside this slice. The narrow postfix `if`/`unless` form is specified below. This does not add loop-transfer or native-dispatch authority; `CallBlock` and `Proc` bodies and non-statement expression slots remain guarded. The strongest membership barriers are that a control expression inside a call argument is not itself a direct statement member and nested assignment in an admitted `CallBlock` remains `Unsupported`. Unsupported behavior is the current candidate boundary, not a claim that Pin rejects every excluded form. The source-integrity regressions reject authenticated trees that substitute a target kind, spelling, or source slot. Existing lexical-host and statement-membership checks remain active. If source ownership or binding replay fails, roll back the represented `def self` method-body admission and the implicit method-tail protected-body route, preserving the earlier verified file-root and receiver-free slice.

A valid root `MultiAssign` continues to receive whole-node native `UnsupportedSyntax` without scalar IR or artifacts. The normalized projection preserves the distinct target tags and ordered target/value lists; this does not imply execution semantics. Focused DoD: the pinned Crystal 1.21.1 run of `spec/frontend/multi_assignment_control_body_integrity_spec.cr` passes, preserving the direct-membership and `CallBlock` barriers above.

## Verification and evidence

Current verification (2026-10-25): the focused gate passed 194 examples and the exact-10 formatter check passed; the unfiltered suite passed 4,295 examples with zero failures, errors, or pending and natural exit 0 ([stdout](</opt/mldata_ssd/adamas-v2/receiver-multiassign-final-run-20261025-01/suite/logs/stdout.raw>), [status](</opt/mldata_ssd/adamas-v2/receiver-multiassign-final-run-20261025-01/suite/logs/exit-status.txt>)). The canonical source capture also exited naturally 0 in 22.522 seconds: 277 units (216 Complete, 61 Unsupported), 319 local and 39 pinned edges resolved, all 213 prior Complete units still Complete, and three units newly Complete; its first remaining diagnostic is `lex_macro_template_scanner.cr` at `[13936,13937)`: `valid same-line control-body syntax is outside the parser slice` ([stdout](</opt/mldata_ssd/adamas-v2/receiver-multiassign-final-run-20261025-01/capture/logs/stdout.raw>), [status](</opt/mldata_ssd/adamas-v2/receiver-multiassign-final-run-20261025-01/capture/logs/exit-status.txt>)). The capture is a bounded source-coverage observation, not full source closure.

Historical pre-tail-rescue evidence: the combined pre-change RED was 39 examples with 9 expected parser/binding/native failures and one Var-only source-guard error. The earlier focused gate passed 75 examples with zero failures, errors, or pending; the earlier unfiltered suite passed 3,385 with zero failures, errors, or pending. Format-12 passed on the 12 nonfixture parser/spec Crystal paths. The prior full-suite result is [here](</opt/mldata_ssd/adamas-v2/common-call-block-gates-20261023-01/full-mixed-target-01/result.json>) (SHA-256 `4df7a875b69a92f7c0677968285e480366e2370b0bd63ac121f76aff2774110c`); the prior focused result is [here](</opt/mldata_ssd/adamas-v2/common-call-block-gates-20261023-01/mixed-target-focused-green-03/result.json>) (SHA-256 `d27273534f6ab994631703d2f393b4447eb7c2bd8f4e7be8f98bcdf28fad9f65`).

Historical WholeAST-331 evidence reported 253 matches, 44 both-refused, 32 incomparable, two known Unsupported gaps, and zero comparable mismatches. It preserved all 328 prior fixture outcomes and the raw Pin prefix; all three added mixed-target fixtures matched. The controlled exit 1 reflects those declared nonmatch categories. All 96 offline comparator/policy self-tests passed. See the [receipt](</opt/mldata_ssd/adamas-v2/multi-assignment-mixed-target-wholeast-331-20261023-01/whole-ast-diff-s2g837r0/receipt.json>) (SHA-256 `3892f04c167e1983ba370b814050c4fc4c199dee366f896389844f3b7fe941e5`).

The v34 source capture was Stable / closure Rejected / NotReady at 205 units (87 Complete, 118 Unsupported, 0 Rejected); it preserved all 205 prior URIs and all 86 prior Complete units, with no units added or removed and `syntax_tree.cr` advanced to Complete. The v35 capture below is also retained as historical evidence; the current inventory is recorded above.

## Replay, rollback, and decay

Portable regression commands from the repository root:

```sh
python3 scripts/test.py -- spec/frontend/common_multi_assignment_spec.cr spec/frontend/multi_assignment_binding_spec.cr spec/frontend/multi_assignment_integrity_spec.cr spec/frontend/multi_assignment_control_body_integrity_spec.cr spec/frontend/statement_membership_integrity_spec.cr spec/frontend/multi_assignment_rhs_binding_integrity_spec.cr spec/frontend/multi_assignment_postfix_control_spec.cr spec/frontend/multi_assignment_postfix_integrity_spec.cr spec/native/multi_assignment_guard_spec.cr
python3 scripts/test.py
```

For the normalized projection, run `python3 scripts/prepare_oracle.py --verify`, then follow the [WholeAST contract](../tools/oracle/whole_ast_differential/contract.md) with the same pinned Crystal authority and a fresh external-SSD temp root. Refresh the focused/full, format, WholeAST, and source-capture evidence when any covered parser, validator, binding replayer, fixture, oracle tool, source map, or compiler authority changes. Roll back the mixed-target parser/validation/binding changes to parent `51af216` if a forged target is accepted, binding classes drift, a held-out target is admitted, or native lowering produces a partial artifact.

The WholeAST-331 receipt predates the current descriptive update to `contract.md`; this documentation-only edit does not change projection code, fixture bytes, or gate results.

## Postfix If/Unless around MultiAssign

Status: **VERIFIED within bounded parser, source-membership, binding, integrity, regression, native-refusal, full-suite, format, selected normalized-AST, and v35 source-capture scope.** The Pin 1.21.1 matrix measured 16 accepted projections and five parse refusals across 21 rows. Its receipt is [here](</Volumes/Nata's Data/MLData/adamas-v2/multi-assignment-postfix-pin-20261023-01/pin-run-root/whole-ast-diff-pat44q44/receipt.json>) (SHA-256 `31802ca1c94121b031211f6cd03ed89c3aea2c705ac42dae7e7ed2f4cbda698e`). The separately hashed matrix file is a fixture inventory; measured decisions and raw ASTs are in the receipt and its retained outputs.

Pin accepts root and receiver-free method `if`/`unless` statements, postfix controls inside admitted prefix-control bodies, mixed `Var`/`InstanceVariable` targets, and grouped RHS delimiters. The parser constructs the postfix wrapper; after source and owner validation, the statement-membership index grants direct membership to its then-child MultiAssign only when the wrapper itself is an authenticated direct statement member. The condition and wrapper retain their ordinary expression/statement roles. Postfix loops and MultiAssign in ordinary expression slots remain unsupported. The body is parsed before the condition, preserving the measured root and method `Call`/`Var` binding classifications. These are parser name-classification observations, not runtime assignment order or execution semantics.

A separate four-row Pin extent receipt ([run result](</opt/mldata_ssd/adamas-v2/multi-assignment-postfix-extent-20261023-01/pin-attempt-02/run-result.json>), SHA-256 `27ab5d9eb0ff3e6bdb1e7596502eb9aaa11a3cc3b8eccecfcaa5029350081790`; raw AST SHA-256 `129c8d51cab506dc4770b9d24c12cb72f8a406b7fed3ad9f535a65977f8e05a7`) includes `a, b = 0, 1 + break(2)` and its postfix-`if` counterpart. They show that the MultiAssign/transfer raw span ends at `2` while the wrapper's physical source extent includes the consumed `)`. Candidate source-layout validation and regression tests preserve that distinction; this does not claim AST spans were normalized to physical cursor positions.

The admitted form is limited to an `If`/`Unless` wrapper that is already an authenticated direct statement member: only its then-child MultiAssign gains direct membership. Keep MultiAssign out of ordinary expression kinds. Do not promote wrappers or assignments in call arguments, scalar RHS, prefix conditions, collections, callbacks, Proc bodies, or postfix loops. A valid Call argument containing scalar `Assign` is not evidence that MultiAssign is a call-argument expression. Native lowering continues to reject the whole MultiAssign node with no scalar IR or artifact.

The postfix focused gate passed 89 examples and the unfiltered suite passed 3,399 examples, both with zero failures, errors, or pending; Format-08 passed on the eight changed Crystal paths. The [focused result](</opt/mldata_ssd/adamas-v2/common-call-block-gates-20261023-01/postfix-multiassign-focused-03/result.json>) has SHA-256 `2d51483dd613e9b72d61a95cdf668b1c51f40947354bc2a5ac507d37f57995e6`; the [full result](</opt/mldata_ssd/adamas-v2/common-call-block-gates-20261023-01/full-postfix-multiassign-01/result.json>) has SHA-256 `d7fac6b03ec58a077c611ed1d0a9d2e1b3b0d27f2865f02f892e889152c34e9c`.

V35 source capture is Stable / closure Rejected / NotReady: 205 units (87 Complete, 118 Unsupported, 0 Rejected), with all 205 prior URIs and all 87 prior Complete units preserved; no units were added or removed and no unit status changed. Three diagnostic records changed: two local-binding diagnostic offsets, and the `sync/mutex.cr` diagnostic moved from the postfix-assignment site `[2189,2191)` to the later `pointerof(@mu)` receiver-command site `[2337,2346)`. The source inventory still stops there; this is not source closure or a claim that same-line receiver commands are admitted. The [v35 report](</opt/mldata_ssd/adamas-v2/postfix-multi-assignment-source-capture-20261023-01/capture-01/probe-report.json>) has SHA-256 `1d3833d34262eebc1a90cf38373efdae2e8e59918b114a2712d7306ed8d0b1e0`; the [receipt](</opt/mldata_ssd/adamas-v2/postfix-multi-assignment-source-capture-20261023-01/capture-01/receipt.json>) has SHA-256 `d84ad1fd4328c79841c7b0b5553a5cbd7da99aa45ee90999ee3f0cd342877762`; the [cleanup record](</opt/mldata_ssd/adamas-v2/postfix-multi-assignment-source-capture-20261023-01/capture-01/cleanup.json>) has SHA-256 `9ca884b9000f4c63549124fb8a81d8456c7686f2bf2b9cf726a3ceef512eac7c`. This result binds to the recorded 217-file `src`/`bin` map, HEAD `a4fdd3be3d431714026e86bd6efb168bb4c5b436` on `codex/bootstrap`, and pinned Crystal 1.21.1 authority.

WholeAST-340 reported 261 matches, 44 both-refused outcomes, 33 incomparable rows, two known Unsupported gaps, and zero comparable mismatches. It preserved the 331-row baseline result records and raw Pin/candidate prefixes. Rows 38–44 and 46 matched; row 45 parsed on both sides but is incomparable because receiver-call-arguments projection is refused by both probes. The [receipt](</Volumes/Nata's Data/MLData/adamas-v2/postfix-multi-assignment-wholeast-340-20261023-01/whole-ast-diff-hd0siiz2/receipt.json>) has SHA-256 `1947350b98a2df3a2b10164a7ef1586f16e9fa41e7647ca263d37cc9a20add67`. The strongest falsifiers remain expression-slot laundering, wrong body/condition binding order, loss of consumed-close extent when locating the postfix marker, a changed binding class, or any partial native lowering. Roll back only postfix-specific changes to mixed-target parent `a4fdd3be3d431714026e86bd6efb168bb4c5b436`; preserve the verified mixed-target slice.

## Historical local-only baseline (verified before mixed-target work)

The following sections retain the previous local-target decision and its evidence. They describe the last verified local-only slice, not verification of the current mixed-target frontier.

### Previous local-only decision

Admit a flat list of at least two plain local targets in a direct file-root statement or a direct MethodBody statement slot. This includes free/root and nominal methods, plus the measured private/protected method wrappers. The list must be followed by one assignment operator. Its right side contains either one expression or exactly as many top-level expressions as targets. A complete parse publishes a `MultiAssign` node; it does not imply executable scalar IR or runtime evaluation semantics.

Guard multi-assignment in nominal declaration bodies themselves, Proc and brace-call blocks, nested control-flow bodies, defaults, conditions, call/operator arguments, typed initializers, and expression-value positions. Do not broaden the parent host set by adding the node to a general expression list.

Targets are source-authenticated ordinary local names. Preserve order and duplicate occurrences. Exclude discard names, ivars, cvars, globals, constants/paths, `self`, receiver/property/index writes, splats, nested destructuring, and setter forms. Existing single-target assignment stays on its current `Assign` route.

### Previous node and source ownership

The node carries immutable `MultiAssignmentLayout(target_count : Int32, assignment_span : SourceSpan)` metadata. Children are flat and ordered: the first `target_count` are target references, followed by one or more RHS references. Require at least two targets, and require the RHS count to be one or equal to the target count. Keep duplicate targets as separate children.

Authenticate each top-level RHS child as an ordinary expression kind or a scalar `Assign` node. Keep `MultiAssign` out of the shared ordinary-expression allowlist; a nested multi-assignment cannot be smuggled into a value position through a hand-built syntax tree.

The node span covers the first target through the last RHS expression. The source-association validator owns the target separators, the single `=`, and any top-level RHS separators. Nested call, command-call, and parenthesized-argument commas remain with their existing expression productions. Validate target and RHS order against source spans; do not infer the boundary from child kind alone.

Ownership validation caches full statement membership for the file-root, method-body, and nominal-body source sequences, plus owner verdicts including negative results, so multiple assignments do not rescan the same members. Preserve the reverse membership check for visibility wrappers: a private method wrapper omitted from the nominal member list must not be accepted by validating only the methods that remain listed.

### Previous shared parser and binding seam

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

### Previous refusal boundary

Unsupported targets, wrong RHS counts, bare comma lists, and unadmitted parent slots remain on an explicit parser error or unsupported route. Native scalar compilation and lowering must return `UnsupportedSyntax` for a valid root `MultiAssign`; no consumer may crash or silently lower it into scalar assignments. Preserve existing scalar `Assign` behavior.

The direct-statement host fence is intentional. Proc, control-flow, and nominal declaration-body hosts remain closed unless a separate Pin discriminator and source-owner review admits them.

### Previous adversarial checks and verification

The public Parser regressions check exact child grouping, target count, assignment-token span, source separators, and measured Call/Var classifications. The source-integrity suite attacks malformed metadata, operator spans, separator ownership, target/value reordering, child kinds, and unadmitted hosts. A valid parsed node reaches an explicit native `UnsupportedSyntax` guard without producing IR. A postfix-control assignment remains tree-free Unsupported; Proc, nested control, nominal declaration-body, defaults, conditions, and expression-value hosts stay closed.

The public-constructor RHS-kind falsifier used source `a, b = Int32` with authentic spans and a `TypeName("Int32")` node. It was red before the RHS-kind guard because `SyntaxTree.new` accepted the tree; with the guard, it raises `ArgumentError` under the `MultiAssign layout:` prefix.

The root method-visibility regression surfaced in the 3,152-example full run (two failures and two errors). The visibility rule was narrowed to preserve the root `self`-receiver refusal while admitting receiver-free root methods. The focused 29-example gate then passed; WholeAST-02 matched the added typed private and protected root methods.

At the final measured source state, the unfiltered full suite passed 3,152 examples with zero failures, errors, or pending examples; all 796 declared inputs remained stable. Format-02 checked 25 Crystal paths with no changes. WholeAST-02 covered 202 fixtures: 161 normalized matches, 24 distinct both-refused outcomes, 16 incomparable rows, and one `unsupported_gap`, with no AST mismatch. Its controlled exit 1 reflects those declared nonmatch classes; all 74 comparator self-tests passed, and the previous 174 and 200 fixture outcomes and normalized records were preserved. Root review was ROBUST within the measured parser, source-integrity, native-refusal, and selected-AST scope.

Capture-01 is `Stable / Rejected / NotReady` across 197 source units (64 Complete, 133 Unsupported, 0 Rejected), with 133 untruncated diagnostics. All 63 prior Complete units survived with no removals; `prefix_loop_source_shape_validator.cr` advanced from Unsupported to Complete, while all three new MultiAssign modules remain Unsupported. The audit verified 211 repository source hashes, 197 unit bytes, 10 logs, and five successful stages; runtime was absent and owned cleanup removed 44,885,860 bytes. This does not establish full source closure, runtime execution, native lowering, full Crystal compatibility, or S1/bootstrap. These results are bound to the frozen full-suite, AST, and capture input maps and expire when a covered source, spec, oracle, fixture, capture tool, or pinned compiler input changes.

See the [full-suite result](</opt/mldata_ssd/adamas-v2/multi-assignment-gates-20261022-01/full-02/result.json>), [full-suite audit](</opt/mldata_ssd/adamas-v2/multi-assignment-gates-20261022-01/full-02/root-audit.json>), [WholeAST-02 receipt](</opt/mldata_ssd/adamas-v2/multi-assignment-gates-20261022-01/whole-ast-02/whole-ast-diff-0fpd4kv5/receipt.json>), [WholeAST-02 audit](</opt/mldata_ssd/adamas-v2/multi-assignment-gates-20261022-01/whole-ast-02/whole-ast-diff-0fpd4kv5/root-audit.json>), [Capture-01 report](</opt/mldata_ssd/adamas-v2/multi-assignment-source-capture-20261022-01/capture-01/probe-report.json>), [Capture-01 receipt](</opt/mldata_ssd/adamas-v2/multi-assignment-source-capture-20261022-01/capture-01/receipt.json>), [Capture-01 cleanup](</opt/mldata_ssd/adamas-v2/multi-assignment-source-capture-20261022-01/capture-01/cleanup.json>), and [Capture-01 audit](</opt/mldata_ssd/adamas-v2/multi-assignment-source-capture-20261022-01/capture-01/root-audit.json>).

### Previous stop, rollback, and evidence lifetime

Stop on any unexpected Pin result, Call/Var mismatch, parser exception, source-association gap, orphaned arena node, unadmitted host acceptance, or native path other than explicit `UnsupportedSyntax`. Do not widen AST normalization to turn a mismatch into a match. Diagnose whether the mismatch belongs to dispatch, binding classification, source ownership, projection, or host admission.

Rollback only the MultiAssign dispatch, node validation/source ownership, binding route, and directly owned tests. If an admitted host fails, remove it from the frontier or revert that host without changing scalar assignment semantics. Revalidate after changes to pinned compiler identity, candidate source, or oracle fixtures. Runtime evaluation and native lowering require separate frontiers.
