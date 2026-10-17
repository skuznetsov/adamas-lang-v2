# Implementation plan: nominal receiver call assignment RHS

Status: VERIFIED within the bounded syntax and owner-routing scope. V7 formatting, focused, and full gates passed; root review is ROBUST within exercised syntax, source geometry, and preserved-guard cases. The actual CLI remains refused at the later parser frontier. This plan does not claim call semantics, native behavior, Pin AST parity, complete process-read closure, full Crystal compatibility, or S1/bootstrap.
Risk: CAUTION — this changes bounded frontend admission and Proc owner validation.

## Exact ownership

Production paths in this slice:

- New src/adamas_v2/frontend/nominal_assignment_path_call_owner_fact.cr
- src/adamas_v2/frontend/nominal_member_parser.cr
- src/adamas_v2/frontend/proc_literal_ownership_validator.cr
- src/adamas_v2/frontend/named_call_arguments_owner_validator.cr
- src/adamas_v2/frontend/named_call_arguments_call_block_owner_validator.cr
- src/adamas_v2/frontend/named_call_arguments_source_index.cr
- Require the helper from src/adamas_v2.cr

Focused spec: [spec/frontend/nominal_receiver_call_assignment_spec.cr](../spec/frontend/nominal_receiver_call_assignment_spec.cr), 12 examples at SHA-256 `88846489da12cc759b5813cb353d0a558b93e547b2293225dcbc6688a4b14751`. This is the corrected frozen spec; the earlier pre-correction 12-example spec hash was `af1ff3babe111e1148b41091c654c8834d62f1185ce648808405d693279b51ad`. RED3 recorded 12 examples, 3 failures, 0 errors, and 0 pending; V5 recorded 12 examples, 1 failure, 0 errors, and 0 pending. V6 passed formatting and recorded 12 examples, 1 failure, 0 errors, and 0 pending. The parser returned `Complete` for the named-callback fixture, but the helper expected an `Expressions` wrapper for the sole top-level ModuleDef; the parser contract returns `statements.first` for one statement. The remaining failure is a test-helper root-shape mismatch. The authorized spec-only correction retains the remaining assertions. V7 focused/full verification and the actual CLI probe are recorded below.

Formatter set: the seven production Crystal paths above plus the focused spec (eight paths total).

## V7 verification result

The formatter passed for seven production Crystal paths plus the focused spec (eight paths in the actual argv; the frozen runner's prose annotation saying seven is stale). The focused 12-example gate and exact 173-spec full gate passed with 0 failures, errors, or pending; the full run measured 2,197 examples in 166,732 ms. The unchanged CLI probe exits 1 with `ParseFailure` at `bin/adamas-v2.cr` bytes `[1426,1459)`, line 42, column 8, on `command.run(ARGV, STDOUT, STDERR)`. The earlier `[103,1417)` enclosing-call refusal is passed. Native compilation is not reached and no native output files are produced.

The [format receipt](</opt/mldata_ssd/adamas-v2/nominal-receiver-call-rhs-20261017-01/verification-07/runs-gc-v1/green-20261017T215721.506360Z/steps/format-check/step-result.json>) is `47e9c2238f215d82320bf091fd2fa1bda922bbd828ffe87d0c45296c970ebb5d`; the [focused receipt](</opt/mldata_ssd/adamas-v2/nominal-receiver-call-rhs-20261017-01/verification-07/runs-gc-v1/green-20261017T215721.506360Z/steps/focused-spec/step-result.json>) is `06be332b0841ec673e189fe18b135df8d18d13e3fca7c5e611ff5479f78a73ef`; and the [full receipt](</opt/mldata_ssd/adamas-v2/nominal-receiver-call-rhs-20261017-01/verification-07/runs-gc-v1/green-20261017T215745.218947Z/steps/full-spec-roster/step-result.json>) is `0f18a276442ab44f43fa3f42f3860a34b00dedd5756e6ce610de7b411f1999ff`. The [actual CLI receipt](</opt/mldata_ssd/adamas-v2/nominal-receiver-call-rhs-20261017-01/verification-07/runs-gc-v1/product-cli-20261017T221822.861373Z/steps/product-cli/step-result.json>) is `9c10efeeb6701782474d7d1ad2a34075cb1a79a7cf94b9d09463325de4e04f2b`; its raw stdout is SHA-256 `e546008411c84379e54e49ede27b7590f7963e7c5a0a11e103a8ec762218db40`. Root's [final review](</opt/mldata_ssd/adamas-v2/nominal-receiver-call-rhs-20261017-01/verification-07/root-final-nominal-review.json>) is SHA-256 `27472b28247c9a60a59838089dd295390ec0cf96190e2da8884a523432f11fcf` and returns ROBUST within exercised syntax, source geometry, and preserved-guard cases. The runner's declared 1,307-input superset is not complete process-read closure. Two span-forgery controls use existing method-context positional-Proc donors; the class-under-block concern was static-only. No call semantics, native execution, Pin AST parity, full Crystal/stdlib compatibility, or S1/bootstrap is claimed. Evidence decays when source, focused spec, verifier, declared inputs, or pinned compiler changes.

## Steps

1. RED3 recorded 12 examples with 9 preservation/guard cases passing, 3 failures, 0 errors, and 0 pending. V5 recorded 12 examples with 11 passing, 1 failure, 0 errors, and 0 pending. V6 passed formatting and recorded 12 examples, 1 failure, 0 errors, and 0 pending; the parser returned `Complete` for the named-callback fixture, while the helper incorrectly expected an `Expressions` wrapper for the sole ModuleDef. The corrected spec-only helper is frozen at the hash above; retain the earlier spec hash as historical pre-correction evidence. RED v1 was not sufficient: it had 5 examples, 4 failures, and 0 errors; two forged-span cases stopped at Proc ownership, and the statement-position assertion expected the wrong status. RED2 was formatter-only and did not launch the spec.
2. Implement NominalAssignmentPathCallOwnerFact for only Call → Assign (RHS slot 1, target Var) → NominalBody → ClassDef or ModuleDef, using ClassDef.is_struct for structs. Integrate this fact narrowly in ProcLiteralOwnershipValidator, NamedCallArgumentsOwnerValidator, NamedCallArgumentsCallBlockOwnerValidator, and NamedCallArgumentsSourceIndex. Allow the named edge only as ProcLiteral → NamedArgument (single value) → that exact Call. Preserve the direct positional-Proc route and all current raw-source, span, occurrence, ordering, shape, and ancestor checks. In the call-block validator, keep the leading `inside_do_body?` check and all attached-block/BeginRescue checks; waive only the generic Path-receiver route rule when this helper authenticates the exact nominal assignment owner route. Retain the ancestor scan for Block, CallWithBlock, BeginRescue, and RescueArm. In the source index, extend discovery beyond methods only with exact-call span hints authenticated by this fact; keep the token scanner’s independent full call/argument reconstruction and all ownership/occurrence checks authoritative.
3. In NominalMemberParser, admit only a root ReceiverParenthesized call with a Path receiver on a nominal-body local-assignment RHS. Keep root statement-position and attached-block exclusions; do not broaden nested parser contexts or general expression grammar.
4. The V7 focused gate passed all 12 examples. The exact frozen full roster passed 173 specs and 2,197 examples with zero failures, errors, or pending.
5. The V7 formatter passed the actual eight-path argv: seven production Crystal paths and the focused spec. The runner prose annotation still says seven; the recorded argv and result establish eight.
6. After the focused/full gate, the unchanged product CLI probe exited 1 with ParseFailure at bin/adamas-v2.cr bytes [1426,1459), line 42, column 8, on command.run(ARGV, STDOUT, STDERR). The prior [103,1417) refusal is passed. Native compilation was not reached and no native output files were produced; this is a parser-frontier observation, not CLI success.

## Verifier binding

V7 used the frozen Crystal profile and external per-step environments. Root rechecked the 1,307-row declared input superset and the recorded source/spec pins; this establishes declared-input stability, not complete process-read closure. The frozen design-copy manifest records the four design files as they stood before the run; this final documentation amendment follows that freeze. The evidence does not establish Pin AST parity or runtime read closure.

## Falsifiers and Definition of Done

- The root Path-call assignment is admitted with source-authenticated receiver, method, and argument spans.
- The exact named Proc route is admitted; malformed NamedArgument/Proc nesting and detached or reparented owners remain refused.
- The two forged receiver/method-span tests use existing method-context positional-Proc donors to reach global geometry checks; they do not directly forge candidates through the new nominal assignment route.
- Existing Implicit and ParenthesizedDirect assignments remain admitted; variable receiver, attached block, and root statement-position call remain rejected, with the statement retaining InvalidAssignmentTarget.
- Unsupported Proc-body forms remain rejected.
- Focused GREEN, full roster, and formatter pass with captured counts, receipt/raw-output references, and reviewed declared-input/adversary results. The CLI diagnostic is recorded separately from parser GREEN; no HIR/native execution, native i64, S1, bootstrap, or full-compatibility claim.

## Rollback

Remove only the new owner-fact helper/require, this slice’s parser, three-validator and source-index hunks, and its focused spec (or revert only their owned hunks if shared files have concurrent edits). Preserve all other working-tree changes.
