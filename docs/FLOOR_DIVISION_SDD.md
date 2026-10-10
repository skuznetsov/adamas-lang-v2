# Binary floor-division syntax and transport

**Design status: VERIFIED within the declared boundary. Feature status: VERIFIED for bounded parser syntax, source-authenticated tree validation, strict current-v4 transport, four selected Pin AST projections, and native refusal only.** The verification is tied to the recorded precommit working-tree bytes based on `90d64cc3da71432a1ce2350475cc6db997e6cf50`; it does not establish a fresh current-corpus result or bootstrap capability.

## Problem and boundary

`src/adamas_v2/frontend/decimal_uint64_literal.cr` uses `(MAX_VALUE - digit) // 10_u64` in its checked decimal accumulation. This is the concrete source witness for the slice; parsing or compiling this expression does not establish support for the entire source file.

The authenticated baseline is commit `90d64cc3da71432a1ce2350475cc6db997e6cf50`. The focused RED record is `/private/tmp/adamas-v2-floor-division-red-20261010/capture-01/record.json`, SHA-256 `f3e65e73167f05b9a3251a7f0f7d0082a121fa0e289649d293d6c7e248c13f95`: six examples, four intended-positive failures, two refusal controls passing, zero errors or pending examples. The four failures reported `source suffix is outside the parser slice`. This is baseline evidence only; it does not establish a fix.

The public-reader boundary had a source-authentication bypass: five compound mutations were accepted when `name` was changed from `//` to `+` and `name_span` was missing or shifted, children were reversed, or the node kind/form was forged after erasing the identifying tags. The five-case RED is `/private/tmp/adamas-v2-floor-division-public-bypass-probe-20261010-03/record.json` (SHA-256 `0fb21db51718ceb6d52a80c8646ee1a6ed062e9b4913252bddde066b53ab26f4`). This probe used a caller-bound synthetic artifact envelope and public reader; it did not establish verifier-produced closure provenance. The integrated checker now accepts the genuine candidate baseline and rejects seven source-authentic malformed cases. Root independently replayed the five retained compound cases successfully at `/private/tmp/adamas-v2-floor-division-public-root-post-fix-review-20261010-01.json` (SHA-256 `74f560a0a269b97be8e54d9fe31a1899da57bc72a52fff8f8bbd3a8d76b55ff5`).

The first implementation admits exact binary `//` in the existing nominal product precedence tier. Its candidate representation remains the existing `Call` with `CallForm::Operator`, name `//`, ordered operands `[left, right]`, a complete half-open expression span, and a mandatory `name_span` covering exactly the two slash bytes. Append a `LexTokenKind` while preserving the existing 41-value ordinal prefix. Add no `SyntaxNodeKind`, `CallForm`, wire field, precedence tier, or v4 enum-domain member.

Initially permit only horizontal spaces and tabs around the operator. Keep comment and newline trivia unsupported, even where Pin accepts continuation. Preserve existing `*` handling. `a //= b` is a separate Pin `OpAssign(op="//")` shape and remains unsupported by this binary operator slice.

Keep `/`, regex literals, `%`, `///`, `////`, `//=`, regex RHS forms such as `a // /regex/`, comment/newline continuation, and malformed receiver forms such as `a.//b` outside the slice. This work adds syntax and source-authenticated transport only; it does not add division semantics, native execution, or bootstrap capability.

## Scanner and parser contract

At the authenticated baseline, the scanner refused slash starts. Enabling `//` only after the product-tail parser receives a left node is too late: atom, path, or postfix lookahead can demand the slash first and propagate `UnsupportedContext`. A tail-only switch cannot recover from that propagated refusal.

Use a non-demanding `peek_after_ignored` at source-authenticated continuation points to recognize a candidate raw `//`; never infer it from an unsupported event's span, which can extend to EOF. Check the actual source bytes, reject a third slash or `=`, and require the gap between the completed left expression and the operator to contain only spaces or tabs. Comments and newlines remain refused.

Yield only after a completed expression operand. The yield is not a term-wide grant and does not make slash legal at expression start. A completed left operand nested inside an argument, parenthesized expression, or an outer RHS may reach its own product continuation; the grant for the current operator must be restored before its RHS is parsed. Do not switch grammar based on diagnostic text.

The inspected source path has five pre-demand seams to preserve narrowly:

- Expression constant paths: `ExpressionParser.parse_atom` may opt into an expression-only path continuation before `PathParser` demands a possible `::`; type, declaration, nominal, and receiver paths keep their current behavior.
- The receiver-postfix loop must yield before initial typed-hash/array checks that demand a token.
- An index read may skip only its assignment lookahead when the exact operator candidate is pending, then return to the common postfix continuation. Index writes remain unchanged.
- Inside `IndexAccessParser.parse_after`, after consuming the closing `]` and before inspecting an immediately adjacent optional safe `?`, yield only for the exact pending floor-division candidate. This is a separate continuation site from the earlier index-read assignment-lookahead skip. If yielded, do not consume the safe suffix; return the completed index read to the common postfix continuation. Preserve ordinary `[]?` recognition when no exact candidate is pending.
- After a valid receiver method name, bypass only the optional-parenthesis lookahead when the candidate is pending, construct the completed no-parentheses call, and return to the common continuation. An incomplete dot receiver does not yield.

At the product tail, rescan and consume a fresh `//` under the narrow scan context. Do not reuse a buffered unsupported event or token across the context switch. Restore the prior context on both success and refusal, before parsing the RHS. Any context state must participate in cache identity/equality. A completed RHS can independently reach its own product continuation; the current grant cannot leak into the start of that RHS.

## Tree validation and strict transport

Floor-division guard activation must be source-first, before dispatch can dismiss a node based on its mutable `kind`, `call_form`, `name`, `name_span`, or parent envelope. After basic child-reference and source-range validation, inspect any two-child node's physically ordered child ranges. If their exact intervening bytes are horizontal whitespace, `//`, and horizontal whitespace, invoke the strict floor-division validator regardless of the serialized child order or parent tags. The helper must then validate the actual serialized order against physical source order and enforce the exact representation below. This makes simultaneous name/span erasure or shifting, including a reversed-child forgery, reach the refusal path instead of hiding the operator from the guard.

The `//` validator requires the operator call form, exact name, exactly two operands in physical source order, a span covering the complete left-to-right expression, and a mandatory two-byte source-backed `name_span`. The operator bytes must be exactly `//`; the operand/operator gaps may contain only horizontal whitespace. Reject absent, shifted, short, or extended name spans, wrong call form/name, swapped or duplicated children, a mismatched envelope, and extra payload/declaration/literal/header/end metadata.

The generic v4 serializer representation remains unchanged. Strict wire validation applies to every relevant v4 node and performs its source, reference, topology, range, and containment checks regardless of projection selector. A closed `floor_division_schema` selector enables only the matching full-AST projection; it does not gate common wire validation or grant arbitrary AST shapes. Update only required current-v4 source bindings and the matching loader binding after source bytes freeze. Preserve the v4 wire facts, domains, caps, and coverage roster; keep historical v1-v3 maps and loader rules unchanged. Do not change the operation table unless an actual missing input is measured.

The projection helper and dedicated checker must use the authenticated source/tree, not fixture names. Re-seal mutated outer digests where needed so tests reach the intended source, shape, and topology guards. Keep legacy/default projection refusals intact.

## Falsifiers and completion criteria

The focused parser suite must cover product precedence, associativity, grouping, local and implicit-call left operands, constant paths, receiver calls, indexed reads, and horizontal-spacing variants. Negative controls must retain refusal for naked `//`, argument-start `//`, regex RHS, `///`, `//=`, comments/newlines, and malformed receiver syntax. In particular, a supported completed left operand that still propagates `UnsupportedContext` before the product tail falsifies the scanner handoff.

Source-tree validation must exercise wrong/missing name spans, operand order and identity, envelope mismatches, wrong call forms, and forbidden metadata. In particular, re-seal and reject the five compound public-reader mutations recorded above, while retaining acceptance of the genuine candidate artifact. The full-AST checker must compare selected fixtures to pinned Crystal 1.21.1 using the existing `call-block-full-ast-v1` definition and `generic-types-v2` schema. Strict v4 validation must accept a genuine compiled artifact and reject re-sealed forged operator/source/tree mutations while preserving legacy v1-v3 behavior.

Native verification is refusal-only: a typed method containing `//` must produce `UnsupportedSyntax` before child execution, while the existing owner-static Int32 control computes `7 + 5` and prints `VALUE 12\n`. Do not claim arithmetic evaluation or native division.

The declared DoD has passed on frozen inputs: focused and full Crystal specs, the four-fixture Pin full-AST checker, strict current-v4 and historical-reader controls, native refusal/control checks, and the exact format roster. Required current-v4 coverage-source and loader bindings were refreshed without changing wire facts, enum domains, caps, or the coverage roster. The fixed integrated record is `/private/tmp/adamas-v2-floor-division-root-review-20261010-02/execution-01/record.json` (SHA-256 `9c1cdf56b215eab4666b90286cc74cd6a42e3c726c173aaf19c0fac8ec8b6777`); root independently reviewed it at `/private/tmp/adamas-v2-floor-division-integrated-root-independent-review-20261010-01.json` (SHA-256 `b840faff7853050587d9d4c72dd216854f90ca609c05bbc72a66c92097858bf6`). The claim is limited to the stated syntax, tree/transport, selected projection, and refusal tests. Run a fresh clean-HEAD census/view/capture/replay before making a later current-corpus claim; this does not erase the recorded feature result.

## Risk and rollback

Risk is CAUTION because scanner cache/context behavior and a new grammar production can change parsing outside the intended expression. The strongest failure is a stale or wrongly reused slash event that either refuses a valid completed-left continuation or admits slash at an expression start/RHS. Preserve old behavior for every non-`//` path, test context restoration after both successful consumption and RHS refusal, and keep all unrelated parser profiles green. Roll back the token/context, continuation seams, product-tail branch, validator, and strict-wire rule together if those guards fail; preserve unrelated work.


## Verification record

The integrated run passed all nine checks with 2,823 stable inputs at base HEAD `90d64cc3da71432a1ce2350475cc6db997e6cf50`: focused floor suite 22 examples; full suite 1,519 examples; exact 18-path format check; four Pin full-AST comparisons (87 Pin nodes / 103 candidate references); strict current-v4 source/tree controls; historical v1-v3 controls; unary-Not and method-While preservation gates; Break/Next projection regression; and full-AST capture-contract check. The floor checker also passed 20 strict-tree mutations and 18 source-projection controls, including seven public-reader negatives with genuine-baseline acceptance. Native `//` is refused as `UnsupportedSyntax` before child execution; the scalar preservation control `7 + 5` prints `VALUE 12`. Root's adversary verdict is ROBUST within these bounded controls.

The first integrated attempt exposed an obsolete arithmetic test expectation that still treated `1 // 2` as Unsupported; after migrating that assertion, run02 passed. The earlier parser RED and five-case public-reader RED remain historical falsifiers, not post-fix failures. Integrated command records retain decoded UTF-8 text with replacement, not original child bytes. No fresh current-v4 census after this feature change, whole-source Pin parity, general semantics/typechecking, runtime division, full compatibility, or S1/bootstrap is claimed.
