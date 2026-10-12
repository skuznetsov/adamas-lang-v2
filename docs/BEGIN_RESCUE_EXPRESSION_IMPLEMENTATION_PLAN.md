# Begin/Rescue bounded implementation plan

Status: **VERIFIED within the bounded module extraction, refreshed V5 wire/loader epoch, and 12 fixture-local artifact scope.** Gate -12 passed all 14 steps, including 73 focused examples and the full 143-spec / 1,732-example roster with zero failures, errors, or pending examples. Root independently audited the raw receipts and source snapshot and returned **ROBUST**. See the [frontier SDD](BEGIN_RESCUE_EXPRESSION_SDD.md) and [module evidence packet](../.landmark/evidence/begin-rescue-body-module-v5.json).

## Executed DoD

The recorded supervised gate-child invocation was:

```json
[
  "/opt/homebrew/Caskroom/miniconda/base/bin/python3.12",
  "-I",
  "-B",
  "-S",
  "-X",
  "pycache_prefix=/private/tmp/adamas-v2-alias-standalone-tests-20261011-09/driver-pycache-prefix",
  "/private/tmp/adamas-v2-begin-rescue-final-gate-draft-20261012-12/begin_rescue_final_gate.py",
  "run"
]
```

Expected signal: all 14 gate steps pass; focused selection reports 73 examples and zero failures, errors, or pending; the full roster reports 143 spec files / 1,732 examples and zero failures, errors, or pending; prepared inputs are unchanged across execution. The recorded -12 run produced those signals, with identical 3,453,949-byte prepared/before/after state. Documentation preparation did not rerun it. Refresh this claim with a newly frozen package and gate execution after source, map, fixture, roster, or toolchain changes.

## Delivered boundary

The parser moved its existing protected-expression and rescue-Return callbacks from `ParserRun` to private `BeginRescueBodyParser` without widening grammar, owner admission, diagnostics, or source spans. `parser.cr` now measures 64,237 bytes under the fixed 65,536-byte captured-member cap; the independent coverage-source cap remains 131,072 bytes. The current V5 map has 80 kinds and 62 bindings (raw SHA-256 `c29d791c5c57033801a3062f800b4f1a1e2f826c4e8ecd11358360851bf2067c`). The 12 refreshed fixture-local Parser/MemberSerializer outputs cover four Begin/Rescue, five named-call, two Alias, and one left-shift fixture. They preserve prior tree digests and do not establish production VerifiedView provenance or Pin AST parity.

## Verification and lineage

Gate -12 result: `/private/tmp/adamas-v2-begin-rescue-final-gate-draft-20261012-12/execution-01/execution-result.json`, SHA-256 `e00bb2eb4a5f2950985b13569250d794e042e5183f3794ef6612fa3d13a48120`. Its supervised child returned PASS / exit 0 at `/private/tmp/adamas-v2-postsplit-v5-gate-run-20261012-12-01/process/step-result.json`, SHA-256 `f76a1347c3af85c16d3e82f9be940472ea1b40ccbed2d98949b8363731a0b332`. Prepared, before, and after state were identical (3,453,949 bytes; SHA-256 `cc9aa40b23fa6313f4de2f0d4bedd2ed5d950129b499c3051cbcc505a1999f8a`); the source snapshot was 5,443 rows / 140,430,645 bytes. Root audited all 14 raw receipts and live source pins and returned ROBUST.

Attempts -09 and -10 remain immutable failures: stale map byte-count expectation, then a capture-tree versus wire Unicode digest-domain mismatch. Attempt -11 remains an aggregate failure because its finalizer compared the correct held-77 guard child output against the immediate 80-kind map. Gate -12 corrected only those held-77 finalizer fields. Its secondary launcher exited 2 after the supervised child passed because it caught its own `SystemExit(0)`; the raw child result and independent audit are the gate evidence.

## Claim limits and continuation

This verifies the bounded module and synthetic fixture epoch only. The old `.landmark/evidence/begin-rescue-bounded-syntax-v5.json` remains byte-identical historical syntax evidence. No production census, production VerifiedView provenance, Pin AST equality, exception runtime behavior, native lowering, full Crystal compatibility, or S1/bootstrap is claimed.

After the coherent module-and-epoch unit is atomically committed, run and audit the clean-HEAD production census and full-roster capture immediately. That separate frontier remains pending. Roll back the helper extraction and its source/map/fixture epoch together if behavior or bindings diverge; do not revert unrelated changes.
