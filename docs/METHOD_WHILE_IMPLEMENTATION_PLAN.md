# Method-body `while` implementation record

**Status: VERIFIED for the bounded scope in [METHOD_WHILE_SDD.md](METHOD_WHILE_SDD.md).** Verification was run on recorded working-tree bytes based at HEAD `d8948c2f7bea8395f9b0944e0d2e168612b4749a`. The implementation was not a clean-HEAD run; each operation has its own stable input snapshot. The [evidence packet](../.landmark/evidence/method-while.json) indexes the exact records and bindings.

## Implemented paths

- `src/adamas_v2/frontend/parser.cr` and `src/adamas_v2/frontend/control_flow_parser.cr`: statement-position method While admission, scoped loop-transfer refusal, and callback ancestry refusal.
- `tools/oracle/source_span_full_ast.cr`, `tools/candidate/source_span_while_projection.py`, and `tools/candidate/source_span_pin_normalizer.py`: While Pin observation and a narrow method-statement projection grant through authored control-body edges.
- `spec/frontend/method_while_spec.cr`, `spec/native/method_while_native_spec.cr`, `spec/frontend/check_method_while_projection.py`, and three source/Pin fixture pairs under `spec/frontend/fixtures/parser_source_span_full_file/`: parser, owner, consumer, boundary, and exact selected AST controls.

No candidate wire schema or native compiler implementation was changed for this feature. The existing owner-static native path supplies the bounded execution evidence.

## Completed checks

The root-owned bounded DoD driver `/private/tmp/method-while-root-dod-20261009/run_dod.py` (SHA-256 `1882c4917a3e8733ecbd31882edec4ebff4fe12d8e15de76f49f3805f66b8230`) recorded the following independent operations:

| Check | Result | Record |
| --- | --- | --- |
| Focused parser/native specs | 194 examples, 0 failures/errors/pending | `focus.json`, SHA-256 `6236f0b46f754c4c297efbc24816f83886cd7a9092f071957108987100546198` |
| Selected Pin AST projection | 3 exact pairs / 55 Pin nodes; 3 mutation controls; 9 scope refusals | `projection.json`, SHA-256 `07d75f688016d113a27dd85cc18d98f35af2b6dac11bff957ecc5f02ec3ece08` |
| Preserved nominal-if regression | Pass | `regressions.json`, SHA-256 `41000ea6339c693e737edb467b367a2992a6f99fed6de66b07ffe520da87ae77` |
| `git diff --check` | Pass | `diff.json`, SHA-256 `275889f0cef869b13abc519f34cd6b033ce9d52689f3dc26de571791da4fca42` |
| Full suite | 1,461 examples, 0 failures/errors/pending | `full.json`, SHA-256 `6d7081301722e2e1cd2e70e7d99eadc6034e68c8afa1ea8460a6a84529ac9f2c` |
| Exact format roster | Pass; byte-exact semicolon fixture excluded from formatting and retained in Pin comparison | `format.json`, SHA-256 `80d6478f43898f9acbef6abcbad91f18492780ca298fa93be80a1134d1c9acbf` |
| Public boundary probe | 12 expected Complete/Unsupported/Rejected rows | `boundary.json`, SHA-256 `882e0da53c3efea5e53fbe168abea71177e4599cfc087d2f71c2835faf589d1c` |

These records are in `/private/tmp/method-while-root-dod-20261009/records/`, except format and boundary records in the sibling `method-while-root-format-20261010/records/` and `method-while-root-boundary-20261010/records/` directories. Pin capture records for the three fixtures and their hashes are indexed in the evidence packet. The initial format-scope attempt is retained as a harness correction: the same-line-semicolon source is intentionally byte-exact and was omitted only from formatter inputs, not from comparison or source binding.

## Scope and recovery

The root's adversary review was **ROBUST within** the bounded syntax, callback/transfer refusals, three exact Pin pairs, and existing owner-static native corridor. It does not establish general method code generation, support for new locals introduced inside control-flow bodies, all loop semantics, full Crystal compatibility, corpus-wide parity, LSP, performance, or `S0 → S1 → S2 → S3`; no `S1` claim is made. Return after a loop is admitted, while `return`, `break`, `next`, and `rescue` within a loop remain refused.

The historical current-v4 126-member census at `d0313ae15895becf80128f3e252468d51fcf781b` predates these changes. It remains a valid historical run but must not be reused as a current-corpus result for later source bytes. A fresh census/view/capture/replay chain is required before asserting updated current-corpus counts. The next `_i64` suffix frontier is proposed only and is not part of this implementation.
