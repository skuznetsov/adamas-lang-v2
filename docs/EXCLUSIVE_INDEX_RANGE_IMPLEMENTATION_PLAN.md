# Exclusive Index Range Implementation Plan

Status: `VERIFIED` within bounded syntax, ownership, represented-transport, and regression scope. Final06 passed all 17 classified steps at precommit HEAD `8a9f1d82ba01b98fca504756906f367f411d0920`: focused 142/0/0/0; 26-path exact format; full 144 specs / 1,762/0/0/0; outer RUN exit 0. Root independently audited the run and returned `ROBUST_WITHIN_BOUNDED_RANGE_AND_REGRESSION_SCOPE`. Earlier final01–05 failures remain preserved as historical evidence. This CAUTION slice changes parser admission, source ownership, and represented V5 transport while preserving predecessor identities.

## Scope and ownership

The feature admits source-owned exclusive variable-bounded ranges only in the ordinary read-only index corridor defined by [EXCLUSIVE_INDEX_RANGE_SDD.md](EXCLUSIVE_INDEX_RANGE_SDD.md). It does not claim full Crystal compatibility, RangeLiteral source-to-Pin normalization, runtime semantics, stdlib closure, or any `S1`/self-hosted-bootstrap capability.

The owned implementation spans the scanner/parser, immutable syntax-tree ownership, active V5 transport, and focused regressions. The active map identity is raw `c795601a6821e39d9558b6aba8fb0bd8e52c779d0b06e321afdc982cd3eeb6e7` / canonical `89751a3988d99ddb2f2ba7f5eef663f410cbdefb4c32c6263d84a48d8932705d`, with 81 syntax kinds and 66 source bindings. The immutable c29d map remains the historical closed 80-kind route.

## Implemented boundary

A RangeLiteral is admitted only as child 1 of ordinary IndexRead, with a source-authenticated Var receiver, exactly two ordered bound Var endpoints, and contiguous `...` bytes. The range can reach a direct receiver-bearing `def self` method-body statement through ordinary call argument slots. Endpoints must be method parameters or earlier direct simple assignments. The parser and immutable owner guard reject unbound names, forged source gaps, and excluded owners. Safe reads, writes, op-assignment, standalone/general expression ranges, control-flow/block corridors, and native lowering remain refused.

The V5 change adds the represented RangeLiteral node without a wire-key expansion. Final06 passed the 16,312-byte Parser/MemberSerializer artifact and public RangeLiteral validator with operator, caller-domain, and historical-map refusal controls. Fixture-local synthetic identity metadata is not VerifiedView/CaptureRunner provenance. Source omission/retagging and RangeLiteral candidate-to-Pin normalization remain separate obligations. Separately, final05/final06 TypeAlias controls compared two epoch-11 current candidate complete ModuleDefs with immutable source-bound Pin trees, establishing exact equality for those fixtures and selected Alias-role controls only. The epoch-11 capture itself launched zero Pin children; this is not fresh Pin execution, general/corpus-wide Pin parity, or RangeLiteral Pin parity.

## Evidence and gate status

- Final gate 04 classified seven steps PASS, then stopped before TypeAlias projection because the frozen checker transposed the epoch-11 run-plan digest; root authenticated the failure and the unchanged states.
- Final gate 05 classified 16 steps PASS, including TypeAlias supported-projection and historical-epoch controls, range ownership wire helper, Parser/MemberSerializer RangeLiteral artifact, and public V5 validation. The complete dynamic suite ran 144 specs / 1,762 examples and failed two examples (0 errors, 0 pending) in `spec/frontend/candidate_schema_v5_named_argument_domain_spec.cr`: line 97 omitted `RangeLiteral` from the active 81-kind domain; line 162 read active c795 while expecting immutable historical c29d. The execution aggregate is `/private/tmp/adamas-v2-exclusive-index-range-final-gate-draft-20261013-05/execution-01/execution-result.json`, SHA-256 `8fd2a8acbddda90085149ec9138ceb20396220ad4fdbfd9689c2b91f7fe45ec5`; step17 receipt is SHA-256 `b8da762b53846ac478499dd8d1bc75dbbd5888dd2e9163f6410e71173f80ad45`. Prepared/before/after raw state hashes match at `18898b7b990a6c5bce6a4fdebc38edf8f773683b0cbb28a4e7f9909cf2512343`; canonical snapshots match at `078601e1c93fb2b3b013d5e70da4a5d9d76b619d96006c841af90923783d280a`. At the final05 boundary, root authentication confirmed failure and the integrated claim remained `IN_PROGRESS`; final06 later passed as recorded below.

Final06 passed all 17 bounded gate steps; root-audited exact receipts and limits are in the evidence packet. The PREPARE wrapper's exit 1 is separately recorded; its child exit was not captured, so only the independently authorized RUN is claimed PASS. Verification was recorded at precommit HEAD, and docs metadata edits are not a rerun.

The earlier Begin/Rescue extraction gate -12 remains historical module-specific evidence (14 steps; 73 focused examples; 143 specs / 1,732 examples; parser 64,237 bytes; then-current map 80 kinds / 62 bindings). It is not evidence for this RangeLiteral extension.

## Definition of Done

The DoD is met at the bound final06 source epoch: silent exact changed-source formatting; focused and complete dynamic Crystal specs with zero failures, errors, or pending examples; active-loader and historical-route checks; range source-owner/binder refusals; a genuine current Parser/MemberSerializer Range artifact accepted by public V5 validation; preserved TypeAlias epoch-11 projection controls; exact prepared/before/after input equality; and an independent root `ROBUST` verdict. Final05 remains a separately authenticated failure from two active-versus-historical schema assertions; final06 passed after those bindings were corrected. This result does not establish general Range semantics or runtime capability.

The strongest failure mode is parser/owner disagreement: parsing yields a range under an unauthenticated source corridor, or a forged Var/Assign layout invents an endpoint binding. The local guards and mutation fixtures target those cases. Passing structural checks still proves only the properties they execute.

## Next frontier and limits

A separate private candidate-17 pure-helper whole-vector identity preflight is root-authenticated GREEN (17 examples, 0 failures/errors/pending). It covers target-root identity and first-present selection controls only. After the Range change is committed, the next frontier is Candidate-17 foundation application, still unlaunched and establishing no I/O provider, product source closure, or bootstrap. The earlier candidate-16 RED remains separate historical evidence. The new syntax does not add native/runtime lowering, RangeLiteral normalization, full-file support, or production-roster completeness; no `S1` or self-hosted-bootstrap capability is claimed. The 65,536-byte per-member source cap and separate 131,072-byte coverage/index/view limits remain unchanged.

## Rollback

Rollback only the RangeLiteral scanner/parser/ownership/transport additions and append-only enum/map edits. Preserve concurrent changes, the immutable c29d map, historical fixture bytes, and unrelated specs. Use a path-scoped inverse patch or the root-selected safety commit; do not reset or clean the shared worktree.
