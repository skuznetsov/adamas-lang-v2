# Binary wrapping-add syntax: `&+`

**Status:** Verified against the private source snapshot identified below within the bounded shared-additive syntax, source-shape, scalar-refusal, formatting, and regression scope recorded here. This syntax-only slice does not establish whole-source closure or the `S0 → S1 → S2 → S3` bootstrap.

## Scope

The canonical input is committed HEAD `596793cec07a681b5801cc5fa4b08e8492e64c1e`, filtered through `/opt/mldata_ssd/adamas-v2/isa-lexscan-private-4b673e6-20261024-01/root-committed-effective-input-manifest-01.json` (SHA-256 `837ba6cbee12ef6ee6be8110bce61d631e135431b7271e144df7a99c44c3a455`). That filtered safe map has 2,624 effective file rows; the four protected names are already absent. `source_count=247` denotes 246 `src/*.cr` inputs plus the tracked ignored `bin/adamas-v2.cr`, not the total repository file count. The private implementation is derived from the filtered copy; the protected files were not read or hashed.

This slice admits binary `&+` in the shared additive expression tier. It adds no type or runtime semantics, scalar IR operation, native lowering, executable behavior, whole-source compatibility, or S1/bootstrap claim.

## Grammar and source shape

- The lexer appends `LexTokenKind::WrappingPlus`, preserving existing enum ordinals. It recognizes the exact `&+` spelling after the existing compound-assignment table, so `&+=` remains one compound-assignment token and `&-` / `&*` remain outside this slice.
- `NominalArithmeticParser#parse_sum` folds `&+` with `+` and `-`, left to right; multiplication remains tighter. The signed-command-call ambiguity guard remains limited to ordinary `+` and `-`.
- The source validator admits `&+` only as `CallForm::Operator` with exactly two children, an exact same-revision two-byte `name_span`, valid parent and child extents, and operator token boundaries. It rejects forged `&&+` substrings, `&+=`, missing or truncated spans, foreign revisions, and direct-call, receiver, or unary forms. An immediately following `+` is permitted because Pin tokenizes `1&++2` as binary `&+` followed by unary `+`.
- The original `&+` focused slice recorded horizontal-only operator gaps. The shared additive grammar now permits newline or comment continuation after `+`, `-`, `&+`, and `&-`; a newline before the binary operator and semicolons remain statement boundaries. See the current [shared wrapping-subtraction contract](COMPOSITIONAL_GRAMMAR_SDD.md#wrapping-subtraction--). The run receipts below remain historical evidence for the source snapshots they identify.

## Downstream boundary

`ProjectScalarProgramLowerer` still refuses the parsed operator with `UnsupportedSyntax` (`call form is outside the scalar slice`) and retains the exact source range. This change does not add an `Int32WrappingAdd` node to scalar IR or enable native execution. Other consumers remain subject to their existing source-form and operation checks.

## Verification

The initial authorized full run (`run-full-01`) ended naturally with rc 1: 3,969 examples, one failure, zero errors or pending examples. The failure was the stale lexer fixture that still expected `&+` to remain opaque. The first corrected focused attempt (`run-focused-03`) reported 89 passing examples but had removed `&+` from the operator iteration array, leaving its new `Complete` classification branch unreachable. That result is preserved as historical and is not lexical coverage evidence. The final test correction restores `&+` to the iterated set and checks its exact token kind, span, value, and reconstruction.

The corrected focused roster passed with pinned Crystal 1.21.1: 89 examples, zero failures, errors, or pending examples. It covers the lexer case plus additive precedence/associativity, shape validation, compound assignment, and scalar refusal. The formatter passed for the corrected lexer spec; the earlier formatter pass covered the nine changed Crystal implementation/spec files. The focused stderr contains the existing linker warning for the pinned compiler's missing `lib/crystal` search directory; the command still returned zero.

The single authorized corrected full run (`run-full-02`) invoked `scripts/test.py` with the pinned Crystal 1.21.1 binary and an SSD-local temp root under a process-group-aware 1,800-second bound. It ended naturally with rc 0: 3,969 examples, zero failures, errors, or pending examples. The frozen map contains 2,626 safe effective files, excludes all four protected names, and has SHA-256 `53d1ee5f094a169cc195bd25a3e5f5b12f89ff3c12939792f16e751c3fdd7414`. Before/after source maps are byte-identical (SHA-256 `880501747482300a52c1faf5a9ea1591c78379288f5dcae93ff00dff57327871`); the pinned Crystal binary stayed at SHA-256 `0fbbf5525be2735361d085caddab74fb4bf81d64f76eb99d9d137ff106dcb3b8`, and `scripts/test.py` was unchanged. Full stderr preserves the compiler banner and its linker search-path warning.

The pinned Crystal 1.21.1 controls evaluated `1&++2`, `value &+ +2`, and spaced bitwise `1 & +2` to `3`, `3`, and `0`; malformed `1 &+* 2` exited 1 with `unexpected token: "*"`. These are pinned Crystal parse/evaluation observations only; they establish no Adamas evaluation or native-execution behavior. Binary `&+` remains the only admitted call shape; direct, receiver, unary, malformed, stale-revision, and scalar-consumer cases refuse.

No source-capture census, `Complete` whole-file claim, wrapping-add evaluation, native lowering/execution, general Crystal compatibility, or S0–S3 bootstrap is claimed.

## Rollback and evidence decay

Rollback removes only the owned wrapping-add lexer/parser/shape changes, the focused parser and refusal tests, this SDD, and its `FEATURES.md` row. The evidence decays if the pinned Crystal binary, canonical input map, or any owned production/spec file changes. All artifacts are private to `/opt/mldata_ssd/adamas-v2/wrapping-add-grammar-private-20261024-01`.

## Evidence paths

- Tested code/spec input snapshot for full run02, before the post-gate docs-only update: `safe-overlay-map-final-03.json` (SHA-256 `53d1ee5f094a169cc195bd25a3e5f5b12f89ff3c12939792f16e751c3fdd7414`) and `patch-final-03.diff` (SHA-256 `14174528ca08035078e504b05175713f1b3c7e06f011f344864ec35f15feb15b`). The packet also retains the docs-inclusive map05 and patch05; their hashes are recorded outside this document to avoid embedding a self-referential final-map digest.
- Corrected focused receipt and streams: `run-focused-04/receipt.json` (SHA-256 `bc282d25575ded064dc22d54dd4ef2d18738f3613a6b37ebca50d4e5ab58fbe6`), `stdout.bin` (SHA-256 `eaee5227dee18e991b04df8dabd54bb7cd1c65b484977d2cbd0bd747048e0b0d`), and `stderr.bin` (SHA-256 `0ea1331ee0496a6ddd3c7193705423e588e44bc9ec8d582ee42bca89da254677`).
- Corrected lexer-spec format receipt: `run-format-04/receipt.json` (SHA-256 `8fb54c90ac5cf9248755410daae34dcc6527ee25eaab6082dfa4b9adfbe257cc`); both streams are empty and the source hash is unchanged.
- Full gate receipt and raw streams: `run-full-02/launch-receipt.json` (SHA-256 `8aae4a9a63c91c92c0c6d7663763b9bf5a70a32051310130cdcc9860b9cbbcb7`), `stdout.bin` (SHA-256 `ff1c5ebb3dc0332bc1f7f899663164bffe083168ca7723c568d173b8a8e32c96`), and `stderr.bin` (SHA-256 `514e4f6c7fe24359c00073892522cc046ab655adfa381936216b1d51ddab9443`). Before/after input maps are `run-full-02/source-map-before.json` and `source-map-after.json`.
- Historical full-run failure remains unchanged under `run-full-01/launch-receipt.json` (SHA-256 `75e8931a8f560e3e2fef08b744dea8a5dd27eb63a0a72e3751cbe48fc1ca53b2`). The coverage-invalid focused correction remains under `run-focused-03/receipt.json`; neither result is relabeled.
- Pin adjacent and malformed inputs/results: `pin-adjacent-01/adjacent.cr`, `pin-adjacent-01/malformed.cr`, `pin-adjacent-01/run-valid/receipt.json`, `pin-adjacent-01/run-malformed/receipt.json`.
- Runtime-cleanup guards: `cleanup-focused-format-03-04-guard.json` and `cleanup-full-run-02-guard.json`.
