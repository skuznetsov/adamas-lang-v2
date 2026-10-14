# Local compound assignment implementation plan

**Status: VERIFIED within the bounded local OpAssign syntax, V5 wire/loader, selected Pin projection, native-refusal, and regression scope in the SDD and evidence packet.** The tested source state was a dirty worktree based on HEAD `a1fbb45e471638493ddf90d0eee9179fc9a81a79`. This record makes no update-semantics, native execution, general Crystal/stdlib compatibility, corpus-wide/full-source parity, or bootstrap claim.

## Tested implementation boundary

The parser admits only already-bound local `Var` targets with `+=`, `-=`, or `*=` in the eight measured contexts listed in the [SDD](LOCAL_OP_ASSIGN_SDD.md). The 633-byte fixture contains 15 nodes (`+=` 8, `-=` 4, `*=` 3). Target binding remains syntax-time classification: an unbound name is rejected before RHS parsing and does not create a binding. The supported local OpAssign remains a syntax node; it is not lowered to a read/modify/write operation.

## Authenticated V15 gate

Root authenticated the one-run V15 gate at `/private/tmp/adamas-v2-local-opassign-profile-refresh-gate-20261014-01/execution-01/result.json` (70,592 bytes, SHA-256 `789bcc7db6bb4c46f4432bcd892eb0b55537dccba5adabfd0e5b50bc3f9bd3b7`). The enabled wrapper was `run_v5_opassign_profile_refresh_enabled.py` (88,275 bytes, SHA-256 `b5eaa2685200d61082c881b07f8044bd5cc2af90a792022177e661631f6d257d`); the tested base HEAD is recorded above. The prepared input snapshot was SHA-256 `edc980849b4ec174e47d4227619713b5fae9891ddf38dcf8a9e637efe079d477` both before and after execution. The preparation output was 4,211,100 bytes, SHA-256 `09cc48099a0e597aaa51c7bedbadb9dc9c5e8e4df8b800153d517d207cee768c`.

The gate authenticated 68 active V5 source bindings, 5,451 physical inventory rows, and 4,921 unique file-content hashes. The dynamic Adamas v2 spec roster contained 149 files and passed 1,826 examples; the focused frontend/native run passed 345 examples. The lexical direct-`it` lower bound was 1,713, which is an input sanity floor, not a language-coverage denominator.

The 15 ordered steps all completed with natural child exit, full EOF on both streams, observed process-group absence, no stop signals, no timeout, no output-cap crossing, and authenticated cleanup:

1. `format-exact-cr`
2. `focused-frontend-native`
3. `main-source-span-pin-capture`
4. `main-op-assign-member`
5. `type_alias_path_alias`
6. `type_alias_path_union_alias`
7. `v5-to-source-span-bridge`
8. `main-op-assign-source-span-projection`
9. `python-check_candidate_schema_v5_loader`
10. `python-check_type_alias_wire`
11. `python-check_source_closure_named_call_arguments_projection`
12. `python-check_begin_rescue_expression_wire`
13. `python-check_type_alias_epoch_bridge`
14. `type-alias-epoch15-pin-projection`
15. `dynamic-full-spec-roster`

The projection matched `source-span-function-if-while-v1` plus the selected implicit-method-call Block route: 15 OpAssign nodes, 95 projected Pin nodes, and 108 candidate references. The route also passed 25 implicit-Block adversarial refusals, six selector refusals, 13 selected-child-fact refusals, and a Pin-independence control. The gate's formatter checked 20 Crystal paths. The native-refusal specs passed within the focused run; the gate did not execute native OpAssign.

The accepted toolchain manifest is `toolchain-v2-pins.json` (4,541 bytes, SHA-256 `5f5289ce9b914ba0a7b527d3192166866fc5be2228d29e29c551008a34e63ad6`). Root reauthenticated 11 native-profile pins plus `xcrun` before and after. The direct-child supervisor was SUP03 at `/private/tmp/adamas-v2-supervisor-direct-child-review-20261013-01/sealed-20261013-03/supervisor_v2.py` (55,500 bytes, SHA-256 `04b0e8a07f765f9cbbd3c35eb729b6ab5a3313ef4e172cf4e76653bd4561f471`). End-of-run retained-artifact usage was 8,785,278 bytes against the 536,870,912-byte bound. Continuous peak monitoring was not performed.

The separate root-authenticated ternary probe is recorded in the SDD and packet: 22 source cases / 46 child executions, six Pin syntax errors aligned with candidate tree-free refusals, and 16 accepted controls with trees from both parsers. False-arm diagnostic text differed and full-AST parity was not measured.

## DoD and remaining work

The bounded syntax-slice DoD is met for the evidence scope above. `git diff --check` was not captured by this gate and remains an integration check; this record does not claim it passed. This documentation and evidence record describes the tested source snapshot and adds no source-validation claim.

The parser binding is 68,045 bytes, below the 131,072-byte V5 coverage-source cap. That binding does not make the 65,536-byte captured-member cap disappear: a whole-root CaptureRunner run containing `parser.cr` at its current size remains outside this gate. The selected fixtures and V5 coverage binding are distinct evidence surfaces.

The historical 22/160 own-source result and the historical dirty-worktree full-file lexer observation remain historical. This run did not measure a fresh full-own-source corpus or prove whole-source parser support. No result here establishes OpAssign update/type/definite-initialization/runtime semantics, native execution, general Crystal grammar or standard-library compatibility, complete source-to-Pin parity, or S0-to-S3 bootstrap completion.

**Risk and rollback:** the parser change is a bounded syntax/projection capability increment. If later source-boundary evidence falsifies it, revert the local Identifier lexer admission, shared OpAssignmentParser call sites, Var target-shape admission, selected projection support, and their focused tests together; preserve the preexisting ClassVariable behavior and diagnostics. Keep this documentation and evidence paired with the tested source snapshot identified above. The test-source evidence decays if any bound parser/lexer/spec/helper/map/wire/toolchain input changes.
