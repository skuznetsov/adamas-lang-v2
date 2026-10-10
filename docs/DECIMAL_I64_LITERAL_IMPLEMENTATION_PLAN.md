# Decimal `_i64` literal implementation record

**Status: VERIFIED within the companion [SDD](DECIMAL_I64_LITERAL_SDD.md).** The measured implementation inputs were based on precommit HEAD `f93ad42dd52a4a7f519b5a6ddc18ad5b23e7f7e7`. Gate records have separate snapshots; this is not a shared-snapshot or clean-commit claim. The [evidence packet](../.landmark/evidence/decimal-i64-literal.json) contains the record paths, hashes, and decay boundary.

## Implemented surface

- `src/adamas_v2/frontend/decimal_int64_literal.cr` supplies bounded signed decoding and is required by `src/adamas_v2.cr`. `lex_scan_candidate.cr`, `lex_scan_engine.cr`, and `lex_item.cr` recognize and authenticate the exact token. `DecimalInt64OutOfRange` maps through `parse_session.cr` to existing `ParseIssueCode::IntegerOutOfRange`.
- The existing integer routes in `parser.cr`, `expression_parser.cr`, and `nominal_arithmetic_parser.cr`—including `unsigned_signed_integer`—preserve the Decimal kind, source spelling, signed payload, and tree-free overflow refusal. `syntax_node_expression_validator.cr` checks source spelling and token boundaries.
- `tools/candidate/source_span_pin_normalizer.py` preserves the Pin NumberLiteral kind/value contract. `tools/candidate/parser_slice_projection.cr` selects I64 from exact `_i64` raw spelling before magnitude inference. The matching schema loader and v4 JSON contain the authorized seven-row source-binding refresh; all nonbinding schema fields, enum domains, roster, limits, loader policy, and historical v3 bytes remain unchanged.
- `src/adamas_v2/native/scalar_lowering.cr` refuses explicit `_i64` before `to_i32?`; the ordinary Int32 path remains supported.
- Coverage is in `spec/frontend/decimal_i64_literal_spec.cr`, `spec/frontend/check_decimal_i64_projection.py`, the direct-core fixture `spec/frontend/fixtures/parser_slice_i64.json`, the two Pin fixture pairs `decimal_i64_literals` and `decimal_i64_subtraction_context`, and `spec/native/decimal_i64_guard_spec.cr`.

## Executed DoD

- Focused parser, source-span, and owner controls: 126 examples passed. Regression controls: 53 passed. Core direct-root projection: 18 rows, 18 Pin parses, 11 AST comparisons. The direct-root I64 cases passed while bare `42` stayed I32 and `_u64` remained U64.
- Two selected full-AST Pin fixtures matched exactly (30 Pin nodes total). Projection controls exercised accepted spellings, semantic refusals, and source-boundary mutations. The refreshed v4 wire suite passed after seven stale source digests were refreshed in the existing coverage rows and mirrored loader expectations.
- Native postguard: 3 examples passed, including tree/program/artifact refusal for `_i64` and the existing Int32 `42` execution control. A preguard run failed closed with `InvalidScalarTree` where the required public result was `UnsupportedSyntax`; it did not execute an I64 value.
- `_u64` preservation controls passed. Formatting passed. The full public suite passed 1,474 examples, with zero failures, errors, or pending examples. Root's adversary review returned **ROBUST within the SDD scope**.

The records belong to separately bound operations, not one common immutable snapshot. The full gate and final gates each reported stable inputs for their own run; root checked the final source bytes against those operation closures. An earlier wire run stopped before assertions on stale coverage-source digests. An earlier focused assertion and a format check also failed for harness-only reasons; those were corrected and are not behavioral counterexamples.

## Rollback and next signal

The coherent implementation, focused tests, fixtures, binding refresh, and these docs form one feature slice and should roll back together. The later current-v4 chain at clean HEAD `9e62e68c7b84eb6f061437a98402455b2c4e6408` measured 127 members within the unchanged 128-member profile, with view, capture, and strict replay recorded separately. This is a source-publication result, not an additional `_i64` behavior test. The prior 21/126 result remains historical at its recorded HEAD. A later coherent source/tool change requires a fresh census/view/capture/replay chain before making a later current-corpus claim.

Native I64 execution, arithmetic semantics, radix or separated `_i64`, inferred Int64, full-language compatibility, whole-source AST parity, LSP/performance, and S1/bootstrap remain outside the verified boundary. Relevant source, fixture, schema-binding, toolchain, or gate changes decay the evidence for later-state claims and require the affected gates to be refreshed.
