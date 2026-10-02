# Call-Attached Block Implementation Plan

**Status: VERIFIED at the bounded syntax and verification scope below.** This
records the implementation admitted by the [SDD](CALL_ATTACHED_BLOCK_SDD.md);
it does not close full Crystal grammar, semantics, native execution, or the
S0→S1→S2→S3 objective.

## Implemented boundary

`StatementBodyParser` shares method and block statement/separator handling.
The parser admits the reviewed method-body receiver-call `do ... end` forms,
including local assignment RHS, nested control/body forms, and block-local
binding restoration. `CallWithBlock` owns separate `[Call, Block]` children;
the block owns ordered statements and exact `do`, `end`, and source spans.
Existing validators reject malformed or foreign-owned trees. Scalar lowering
fails closed on the new nodes, and the one-unit nominal index does not register
method-body descendants. The lexer/cursor and Gate A demand policy are
unchanged.

The exact fixture has 43 rows: 23 oracle, 12 Unsupported, and 8 Rejected. The
six block oracle IDs are recorded in the SDD and fixture. New projection code
normalizes the pinned `Crystal::Call` with its separate `Call.block`; it does
not serialize the block as a call argument. All prior IDs remain in their
previous partitions.

## Verification records

- Exact-pin nominal differential: 43 parse checks, 23 AST matches; [record](../.cache/oracle/verification/call-attached-block/runs/nominal43-differential-repaired-20261002/record.json), SHA-256 `c43cb1b59f5310f33dcd8c715d889e2ef6cc83479bb1e50701e7f09cf0e51e52`.
- Old-row preservation: all 41 candidate and pin outputs are byte-identical to frozen captures; [record](../.cache/oracle/verification/call-attached-block/runs/old41-preservation-verified-20261002/record.json), SHA-256 `fe20945f4ffb641dd1cc9d750444d1057e99fc7f65ebc1127ae6bdb99c33f0ce`.
- Focused parser/consumer suite: 177 examples passed; full repository suite: 247 examples passed. See [focused record](../.cache/oracle/verification/call-attached-block/runs/focused-consumers-green-20261002/record.json) and [full record](../.cache/oracle/verification/call-attached-block/runs/full-spec-final-20261002/record.json), SHA-256 `2b71d6b1cf6e1f5a30a81bbc43f1603aa92447e73e6f9d34b4c0939e2f10332d`.
- Diagnostic-only LF/CRLF and receiver-shape probes: five admitted ASTs matched; three pin-accepted excluded forms remained tree-free Unsupported. [Record](../.cache/oracle/verification/call-attached-block/runs/block-diagnostics-lf-crlf-20261002/record.json), SHA-256 `55e98a6cddddde7d5407f552ea1db0cc6bbe43c7ae355d22deadd68278a83b25`.
- The 11 existing preservation profiles passed. Their records are `final-profile-{core,functions,nominal,source-span,source-unit,u64-core,u64-grouped,u64-int64-boundary,u64-max,u64-one,u64-zero}` under `../.cache/oracle/verification/call-attached-block/runs/`. Format check passed at [record](../.cache/oracle/verification/call-attached-block/runs/final-format-check/record.json). The eager Lexer projection remains byte-identical to its prior baseline: 40,717 bytes, SHA-256 `2e1cddce353d028ea0439beda1ce63733c97c63c0898df839fe1efa5c7fa96c2`; [record](../.cache/oracle/verification/call-attached-block/runs/final-eager-lexer-projection/record.json).
- The 45-member fresh closure capture and its manifest are indexed in the [evidence packet](../.landmark/evidence/call-attached-block-syntax.json). The closure harness command `python3 spec/frontend/check_source_closure_harness.py` passed 32 tests; [record](../.cache/oracle/verification/bootstrap-source-inventory/call-block-45-20261002/closure-harness/record.json), [stderr log](../.cache/oracle/verification/bootstrap-source-inventory/call-block-45-20261002/closure-harness/stderr.log).

Records for the full suite, old-row comparison, diagnostics, and fresh closure
bind their consumed input bytes to the executed runs. The older profile,
format, and eager-projection wrappers also observed and hashed
`compare_source_closure.py`, whose count constants were updated afterward;
those commands did not execute that tool. Their executed parser/spec/fixture
inputs remain unchanged, and the current closure tool and count guard are
covered by the fresh capture and 32-test harness record. Do not describe those
earlier wrappers as binding every declared tool hash to its later bytes.

## Closure, ceilings, and recovery

The literal local production closure is 45 members / 453,111 bytes / 49 local
edges / 7 external edges across 5 names (closure SHA-256
`08423ca9a6ce92a2bfb720e2ce4397def387ccf09a080a6b1851bfd0cff3db7f`). The
new `StatementBodyParser` is 2,299 bytes; total closure growth from Gate A is
8,991 bytes. The reviewed member maximum is now 45; the graph guard asserts
the measured local-edge count of 49 (it is an exact inventory check, not a
separate edge ceiling). The overflow fixture remains exactly one over the
member maximum. Per-file bytes (64 KiB), total
bytes (512 KiB), adapter time (120 seconds), captured output (1 MiB), sample
limit (32), and parser budgets (nesting 128, nodes 100,000, AST depth 256) are
unchanged.

The capture is a dirty snapshot at HEAD `a507c8aac37cf92675dc203d26f8becfd40a2474`
with 13 dirty production source paths. Crystal 1.21.1 pin
`73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef` and S0 SHA-256
`a8dcc320d058107ee84f8504ce42d87d929e2a31ec7f7e41a08992079aaf4fe6` were
verified. Pin parse acceptance is 45/45; the candidate reports 1 Complete, 3
Rejected, and 41 Unsupported. Full candidate AST projection remains open. The
closure run retained a 184-byte LLD warning on stderr, so this is not a claim
of hermetic execution or a post-commit clean snapshot.

Full parser and standard-library compatibility, block parameters/curly blocks,
general capture/effects, semantic resolution, native lowering/execution of
blocks, and S0→S1→S2→S3 remain open. Refresh the closure and affected differential
evidence after any source, fixture, adapter, compiler, environment, or
path-resolution change. Roll back this slice as one unit: shared body parser,
block nodes/validators, binding restoration, projections, fixture partition,
consumer guards, and tests. Keep the verified Gate A cursor and eager Lexer.
