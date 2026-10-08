# Statement Grammar Composition Implementation Plan

**Status: VERIFIED for the first slice's bounded parser syntax/ownership profile at the tested pre-commit source state.**
This status covers only the nine production/spec paths listed below. The broader
statement/control grammar redesign remains PROPOSED.

## Owned paths

- `src/adamas_v2/frontend/parser_types.cr`
- `src/adamas_v2/frontend/parse_session.cr`
- `src/adamas_v2/frontend/parser.cr`
- `src/adamas_v2/frontend/nominal_member_parser.cr`
- `src/adamas_v2/frontend/expression_parser.cr`
- `src/adamas_v2/frontend/syntax_node_expression_validator.cr`
- `src/adamas_v2/frontend/syntax_tree_validator.cr`
- `spec/frontend/class_variable_call_block_spec.cr`
- `spec/frontend/class_variable_call_block_ownership_spec.cr`

## Verification source state

At final verification, the repository baseline was HEAD `d0e66c8b3b419945b2077ca1d9cb5f40695d6b88`. The nine-path feature was uncommitted relative to that baseline; the gates bind those exact working bytes. They passed the final full suite and exact-path formatter with a stable 2,400-input snapshot, dynamic 81-spec roster, and no timeout or output-cap event. FULL12 ran 1,264 examples with 0 failures, 0 errors, and 0 pending; FORMAT13 passed the nine-path roster. Their exact record, preflight, and stream bindings are recorded in the SDD and indexed by the [direct-implicit-call-block-syntax evidence packet](../.landmark/evidence/direct-implicit-call-block-syntax.json).

Earlier REDs were corrected before the final verification: FULL07 exposed the missing `ParseSession` forwarding method; FULL08 exposed four fixture/owner/visibility failures; FULL09 used unavailable `File.read_bytes`; FULL10 expected a nested `while` body to reach `do` although this parser rejects `while` at its keyword; FORMAT12 requested indentation-only changes in two files. Historical FULL11 passed after the test corrections but before the final formatting-only repair. These runs are diagnostic lineage, not substitutes for the final FULL12/FORMAT13 result.

## Target behavior

When the already-bounded parser has classified an unbound, childless implicit
call as a direct statement in a typed method body, it may attach a following
`do` block to that same Call. The measured witness is `loop do` in
`admitted_method_body_for_op_assignment(index : Int32)` at source-closure
order 29. The implementation must preserve the Call as the block owner and
the existing `CallWithBlock` wrapper as its candidate-tree transport node.

This is not a rule that converts a bare identifier into a call. Existing
`parse_name` classification remains authoritative: an unbound name can already
be `CallForm::Implicit`; a bound local or parameter is a `Var`. The positive
fixture must assert that its parsed `loop` node is already `CallForm::Implicit`
before asserting block attachment. No name-resolution or runtime behavior is
inferred from the syntax-only test.

The SDD contains the exact source, candidate artifact, Pin artifact, receipt,
and hashes. The measured full08 matrix at
`/private/tmp/adamas-v2-source-closure-all105-preparation-20261008-03/all105-checkpoint-06/matrix-output-01/matrix.json`
(SHA-256
`4185e738c1f0beb8c4d971741f600dc43c24e1ea59c6ec813217f3756f7b117b`)
reported the order-29 first issue as `UnsupportedSyntax` at `do`. This is a
first-stop movement target only: a fresh capture may expose a later issue and
is not required to make the whole source `Complete`.

## Minimal implementation seam

1. Add a private one-shot statement grant in
   `src/adamas_v2/frontend/parser_types.cr`, modeled on the existing
   `IndexWriteStatementGrant` lifecycle but with a separate type and purpose.
   It is minted only for a non-assignment expression entering
   `ParserRun.parse_statement_inner` in `StatementContext::MethodBody` at a
   direct receiver-free method-body position. The ordinary route uses
   `StatementSlot::DirectMethodBody`; the visibility-wrapped route uses the
   new `StatementSlot::DirectVisibilityMethodBody`. Bind the grant to the
   statement start and consume it at most once. It does not change identifier
   classification.
2. Add `DirectVisibilityMethodBody` in `parser_types.cr`. In
   `NominalMemberParser.parse_visibility_modifier`, preserve the direct-method
   position only for a receiver-free visibility-wrapped method: convert an
   incoming `DirectMethodBody` to `DirectVisibilityMethodBody` through a
   dedicated continuation, and map all other slots to `Disabled`. Keep the
   receiver-bearing visibility callback on `case_disabled_statements`.
   In `ParserRun`, the first regular visibility-method callback preserves only
   `DirectVisibilityMethodBody`; all other incoming slots become `Disabled`.
   The receiver-bearing callback remains disabled. This two-hop propagation is
   why the ninth path, `nominal_member_parser.cr`, belongs to this same feature.
3. Thread the grant through the ordinary method-expression path in
   `src/adamas_v2/frontend/parser.cr` and its
   `method_statement_expression_continuation`. Add the narrow predicate
   forwarder `ParseSession.implicit_call_without_arguments?` in
   `src/adamas_v2/frontend/parse_session.cr` beside `receiver_call?`; the
   underlying arena predicate already exists in `parser_types.cr`. In
   `ExpressionParser.parse_statement`, use the grant only at the final
   `attach_call_block` call. Do not pass it through condition callbacks,
   recursive unary finishing, assignments, control-body callbacks, or nested
   `CallBlockBody` parsing. Existing private/protected Case rejection and
   receiver, index-write, and assignment permissions must remain unchanged.
4. In `ExpressionParser.attach_call_block`, preserve the current receiver-call
   path unchanged. The new path may claim the grant only when the already
   parsed expression is a childless `CallForm::Implicit`, begins at the bound
   statement byte, and is immediately followed by source-owned `do`. Calls
   with arguments, receiver shorthand, non-call expressions, and `Var` nodes
   remain outside the admission. Do not hard-code `loop`; the rule relies on
   the parser-produced node and measured source witness.
5. Update `syntax_node_expression_validator.cr` to accept only the narrow
   childless implicit-call shape with valid wrapper/source spans, preserving
   current metadata and adjacency checks. Update `syntax_tree_validator.cr` so
   the implicit form is owned only as a direct method-body statement in either
   actual layout: singleton `MethodBody` → `CallWithBlock`, or
   multi-statement `MethodBody` → its immediate statement `Expressions` →
   `CallWithBlock`. Reject nested `Expressions`. Require the `MethodBody` to
   be the final child of a receiver-free `MethodDef` with exact
   `[MethodSignature, MethodBody]` children, and use
   `ReceiverFreeNominalMethodOwnerValidator.valid?(..., allow_visibility_wrapper:
   true)` to establish the nominal owner. This permits an unwrapped method or
   the helper's exact source-authentic one-child `private`/`protected` wrapper.
   Do not weaken the helper or other `CallWithBlock` ownership rules.

The complete feature changes all nine paths together. No changes are planned to
`ControlFlowParser`, statement sequencing, normalization, semantic analysis,
scalar/native lowering, ABI, or runtime. If a caller/owner fact cannot be
carried without widening one of those boundaries, stop and revise the design
instead of adding a broad flag or special case.

## Tests and falsifiers

Use the existing focused suites:

- `spec/frontend/class_variable_call_block_spec.cr` for parser-produced
  behavior and preservation of current receiver-call cases.
- `spec/frontend/class_variable_call_block_ownership_spec.cr` for malformed
  shapes and parent/slot ownership.

The focused tests should cover the following discriminators.

| Case | Expected result |
| --- | --- |
| Typed `LoopProbe#run : Int32` whose only statement is `loop do; 1; end` | `Complete`; the statement is a direct `CallWithBlock` child of `MethodBody`. Its first child is the same parsed zero-child `CallForm::Implicit` for `loop`, followed by its Block child. Assert source spans, child order, and block ownership. |
| Typed `LoopProbe#run : Int32` containing `loop do; 1; end` followed by `42` | `Complete`; the `CallWithBlock` is a direct child of the immediate statement `Expressions` wrapper under `MethodBody`. Assert the exact receiver-free `MethodDef` → `MethodBody` owner chain, child order, and spans. |
| Typed private `LoopProbe#run : Int32` with singleton `loop do; 1; end` | `Complete`; preserve `VisibilityModifier(Private)` as the one-child nominal member wrapper and assert the same exact MethodBody owner chain and Call/Block spans. |
| Typed protected `LoopProbe#run : Int32` with singleton `loop do; 1; end` | `Complete`; preserve `VisibilityModifier(Protected)` under the same existing source-authentic wrapper contract. Protected is an admitted positive, not a rejection case. |
| A typed method that binds `loop = 1` and then has `loop do; 2; end` | The ordinary bound-name control remains a `Var`; the do-following form stays tree-free and unsupported at the block boundary. It must not be rewritten to an implicit Call. |
| Implicit call with arguments followed by `do` | Remains unsupported; the grant is not an argument-bearing call admission. |
| Receiver call with `do`, including already-covered nested receiver-call cases | Preserves existing parse results, spans, and owner structure. |
| Implicit form placed in a condition, nested call-block body, top level, function body, or nominal body | No grant is available; existing unsupported or rejected behavior remains. |
| A well-shaped singleton implicit `CallWithBlock` forged directly under a `MethodBody` owned by a receiver-bearing `MethodDef` | The tree ownership guard rejects it because that parser route has a disabled statement slot. |
| A well-shaped implicit `CallWithBlock` forged at the root or inside `FunctionBody`, or nested below a second `Expressions` wrapper | The tree ownership guard rejects it even if local Call/Block node shapes pass. |
| A forged visibility wrapper whose metadata says `Private` while its source says `protected`, or a wrapper with an extra child | The existing wrapper validator rejects the malformed or source-mismatched owner; valid private and protected wrappers remain accepted. |
| Detached, swapped, or malformed Call/Block child structure | Existing shape and ownership guards reject it. |
| Missing closing `end` on a supported receiver-call block | Existing malformed-input diagnostic priority is unchanged; grammar support must not mask it with an unsupported result. |
| Unchanged order-29 operator-assignment source parsed from exact bytes and digest | `Complete` with published tree/root, or tree-free `Unsupported` whose first issue starts at or after byte 1429, past the previously unsupported `do` span `[1427,1429)`. Reject earlier issues, `Rejected`, and `BudgetExceeded`. This is a parser-frontier regression, not an AST comparison or a requirement that the full file complete. |

The source-level local-shadow fixture is deliberately separate from the
positive fixture: a failed parse has no tree to inspect, so the standalone
bound-name control proves the existing `Var` classification while the
shadowed-do source proves that lookahead does not create a successful block
tree. These tests constrain this parser slice; they do not establish complete
Crystal local-variable resolution.

## Verification and release boundary

The final pre-commit DoD has passed for the exact source bytes. The fixed
isolated Python gate invocations were:

```sh
/opt/homebrew/Caskroom/miniconda/base/bin/python3.12 -I -B \
  tools/candidate/owner_static_method_gate.py \
  --mode full --label owner-static-full-20261008-12 --run
```

The exact nine-path formatting invocation was:

```sh
/opt/homebrew/Caskroom/miniconda/base/bin/python3.12 -I -B \
  tools/candidate/owner_static_method_gate.py \
  --mode format --label owner-static-format-20261008-13 \
  --path src/adamas_v2/frontend/parser_types.cr \
  --path src/adamas_v2/frontend/parse_session.cr \
  --path src/adamas_v2/frontend/parser.cr \
  --path src/adamas_v2/frontend/nominal_member_parser.cr \
  --path src/adamas_v2/frontend/expression_parser.cr \
  --path src/adamas_v2/frontend/syntax_node_expression_validator.cr \
  --path src/adamas_v2/frontend/syntax_tree_validator.cr \
  --path spec/frontend/class_variable_call_block_spec.cr \
  --path spec/frontend/class_variable_call_block_ownership_spec.cr \
  --run
```

The full suite includes the source-keyed order-29 regression against the
unchanged 6,803-byte production source and digest. It accepts a published
`Complete` tree or tree-free `Unsupported` only when the first issue begins at
or after byte 1429, beyond the old `do` span; it rejects earlier issues,
`Rejected`, and `BudgetExceeded`. This proves first-stop advancement only. A
current-manifest capture was not run against the dirty feature because the
manifest validator requires clean production-source bindings. After the
atomic feature commit, a fresh current manifest and separately reviewed
candidate capture may test whether order 29 moves past that `do` stop. It may
expose a later unsupported/rejected issue and need not complete the file.
Compare only with the immutable source-matched Pin observation. Do not call
this AST parity unless normalization and the full graph comparator also return
`Equal`.

This slice does not complete any all105 parser-coverage, S0, S1, S2, S3,
typechecking, native execution, or self-hosting milestone. Keep the measured
first-stop count distinct from any eventual recovered-file count.

## Risk and rollback

**Risk: CAUTION.** The main failure mode is a broad relaxation that promotes a
bound `Var`, an argument-bearing call, or a nested/condition expression into a
block owner. The one-shot direct-statement grant, node-shape check, exact owner
chain, and shadowing/placement falsifiers guard that risk. Existing receiver
call behavior and malformed terminator diagnostics are compatibility
controls.

If any ownership or scope falsifier fails, revert the one atomic parser slice
(runtime, validators, and its focused specs together). Preserve the historical
Pin/candidate captures and matrix as immutable evidence; they are not rolled
back with code. Evidence decays on changes to these parser/validator/spec
files, the pinned Crystal source, or the bound capture/source identities; a
new claim requires fresh bounded gates and a source-bound capture.
