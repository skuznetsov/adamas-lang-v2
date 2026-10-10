# Binary floor-division implementation plan

**Status: VERIFIED within the admitted syntax, strict transport, selected Pin projection, and native-refusal scope.** This plan records the implementation and DoD for [the floor-division SDD](FLOOR_DIVISION_SDD.md), not a whole-language or current-corpus claim. Verification is tied to the frozen precommit working-tree bytes based on HEAD `90d64cc3da71432a1ce2350475cc6db997e6cf50`.

## Implemented boundary

The scanner and expression parser admit binary `//` in the nominal product tier after a completed left operand, with horizontal spaces/tabs only. Five narrow, source-authenticated non-demanding continuation yields protect completed expression paths, postfix entry, index-read assignment lookahead, the post-`]` safe-suffix check, and completed receiver method names. The product tail rescans and consumes under scoped context and restores that context before parsing the RHS. Ordinary `Call`/`CallForm::Operator` nodes retain ordered operands, exact spans, and a mandatory two-byte source-backed name span. No new `SyntaxNodeKind`, `CallForm`, wire field, precedence tier, or v4 enum-domain member was added; one lexer token kind was appended after the preserved ordinal prefix.

The strict v4 source validator triggers from the physical horizontal `//` corridor between ordered child spans before mutable parent tags can hide the operator. It verifies serialized order, Call/Operator form, exact operator name and span, envelope, and neutral metadata. This applies independently of the closed `floor_division_schema` selector; the selector gates only full-AST projection. The projection matches four selected Pin 1.21.1 full-file trees. Native lowering refuses `//` before child execution; the existing Int32 control `7 + 5` produces `VALUE 12`.

The current-v4 refresh changed only the six affected coverage-source hash/citation rows and their matching expected bindings for the existing 26-path roster. Wire facts, field sets, enum domains, caps, coverage roster, historical v1-v3 map bytes and loader policy remain unchanged. No new public operation mode or unmeasured operation-table input was added.

## Executed checks

The reviewed fixed integration record is `/private/tmp/adamas-v2-floor-division-root-review-20261010-02/execution-01/record.json` (SHA-256 `9c1cdf56b215eab4666b90286cc74cd6a42e3c726c173aaf19c0fac8ec8b6777`): all nine steps passed with 2,823 input bindings, stable input snapshot `3e2ee172ac425d2c97dafd9f225f0289f7a127632655a5ee5f9ed8a1af0f1aff`, and stable base HEAD. Root's independent review is `/private/tmp/adamas-v2-floor-division-integrated-root-independent-review-20261010-01.json` (SHA-256 `b840faff7853050587d9d4c72dd216854f90ca609c05bbc72a66c92097858bf6`).

- Focused Crystal suite: 22 examples, zero failures/errors/pending. Full Crystal suite: 1,519 examples, zero failures/errors/pending.
- Pinned format gate: all 18 declared paths passed.
- Pin projection checker: invoke `python3.12 -I -B -S spec/frontend/check_source_span_floor_division_projection.py --output-root <fresh-absent-private-directory>`; four exact full-AST comparisons passed (87 Pin nodes / 103 candidate references). The checker also passed 20 strict-tree mutations and 18 projection controls.
- Strict v4 source-reader controls accepted the genuine candidate and rejected seven malformed source-authentic cases. Root replayed the five retained compound public-reader RED artifacts and confirmed each now rejects with a floor-specific error. The compound probe used a caller-bound synthetic envelope, not verifier-produced closure provenance. Historical v1-v3 closure controls passed.
- Unary-Not and method-While preservation gates, the Break/Next projection regression, and the full-AST capture-contract check passed.
- Native refusal check produced `UnsupportedSyntax` before child execution for `//`; the Int32 control printed `VALUE 12`.

The first integrated attempt surfaced an obsolete assertion in `nominal_arithmetic_spec.cr` that expected `1 // 2` to remain Unsupported. That assertion was updated for the admitted syntax and the final run02 passed. The retained parser RED at baseline HEAD and five-case source-reader RED are historical falsifiers, not final failures. Root's adversary verdict is ROBUST only within the bounded scope above. The integrated records contain UTF-8 text decoded with replacement, not raw child bytes.

## Residual boundary and refresh

Comment/newline continuation, `//=`, regex/operator lookalikes, native division, general arithmetic semantics, and out-of-slice malformed receiver syntax remain refused. The strict reader tests do not authenticate a verifier-produced closure from their synthetic envelope. No whole-source Pin parity, general Crystal/stdlib compatibility, typechecking, runtime division, or S1/bootstrap is claimed. The H4fe current-v4 corpus chain predates this feature and remains historical; run a fresh clean-HEAD census/view/capture/replay before making any later current-corpus claim. Changes to scanner/parser/validator, current-v4 bindings, selected fixtures, Pin/toolchain inputs, or verification commands decay the corresponding evidence and require the affected gates to be refreshed.

Rollback is one coherent slice: remove the `//` token/context and continuation yields, product-tail branch, source-first validator rule, projection selector support, and associated tests together if a guard fails. Preserve unrelated implementation work and historical map bytes.
