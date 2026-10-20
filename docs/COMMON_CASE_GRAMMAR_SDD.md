# Common Case Grammar SDD

**Status:** VERIFIED within the measured syntax, local source-role, refusal, and regression scope. Case uses the common expression and arm-statement paths; the legacy migration and unfiltered suite are green. This status does not cover complete source-token representation or Case execution.

**Current frontier:** Parse subject-bearing `case` through the shared expression and statement grammar, while preserving Case-local source/shape checks and existing control-flow boundaries.

**Bounded context:** Crystal-compatible syntax parsing and public-tree validation for the Case forms listed below. This does not establish semantic legality, native lowering, execution, wire/profile support, full Crystal compatibility, or bootstrap readiness.

## Evidence boundary

The Pin tool reports Crystal 1.21.1 source commit `73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef` (compiler SHA-256 `0fbbf5525be2735361d085caddab74fb4bf81d64f76eb99d9d137ff106dcb3b8`). Its materialized source has no Git metadata, so the reported commit label is not independently verified; the source hashes and raw parser output are the evidence authority. The primary packet `common-case-primary-20261020-01` records candidate targets, not nine guaranteed acceptance cases. One untyped free-function fixture is outside the current Adamas function-signature grammar (`expected ':' before parameter type`); do not count it as a Case failure. Typed free-function Case syntax appears in the 34-case control matrix, but Pin syntax alone does not establish candidate support.

The corrected v4 candidate baseline ran at HEAD `9dce047a5159b8e2b63a1d6003601deb73a5100e`: 52 examples, 35 failures, 0 errors, with unchanged inputs and empty scratch. The run is `/opt/mldata_ssd/adamas-v2/repro-test-runner-20261019-01/common-case-baseline-01`; the independent input audit is `/opt/mldata_ssd/adamas-v2/source-closure-grammar-20261019-01/common-case-baseline-inputs-20261020-01/root-baseline-audit.json`, SHA-256 `b5ffa8baed4282d506cc47de851698fb4dde33ed0579879677ec4625a11a3135`. This is a measured RED baseline, not a green result.

The separate Pin-only control packet `common-case-control-boundary-20261020-01` parsed 34/34 fixture sources as ASTs. Its root audit is `97c10839be20cb36a00f399361d9cbec8f2cb04a0240c411aca5225fb6e0fb03`. It covers return/if/unless/break/next across method, top-level, free-function, callback, and loop contexts, plus the seven former Case-refusal forms. This establishes parser syntax observations only.

Three additional Pin composition cases—nested Case subject, grouped nested subject, and grouped Case call argument—also produced ASTs. The packet is `common-case-composition-pin-20261020-01`, receipt SHA-256 `2527f7b3e6d0f7b27728c8fbbbf38e8d581a10b9bfe460ab42afa236cad787cd`, root-audit SHA-256 `512dc9c9ae2d81c821e6976cd1cfe301d130dfb6e368c0527a5a8de63e1939b4`. This evidence does not establish candidate support or semantic behavior.

## Target grammar

The target is one subject-bearing production, `case <expression> ... end`, routed through the ordinary expression atom and statement entry. Reuse the existing Case parser for the subject, ordered `when` arms, optional final `else`, source spans, and closing `end`. A Case arm continues through the common statement parser with its real enclosing `StatementContext`; do not synthesize `MethodBody` context or create direct-self/visibility Case admission variants.

Subject-bearing Case should compose wherever the existing ordinary expression or statement grammar admits the surrounding construct. The primary targets cover nominal method, top-level, admitted free-function, callback, control-body, local-assignment RHS, direct-call argument, nested Case body, and inline `then` use. Record each candidate result independently; Pin positivity alone is not a candidate result. In particular, the local-assignment RHS target is also RED in the candidate baseline, and must not be described as an already-passing assignment baseline.

Do not add a Case-by-owner or Case-by-form permission table. Keep existing statement-context rules in force. In particular, Pin syntax acceptance of `return`, `break`, or `next` in top-level, free-function, or callback sources does not authorize Adamas semantic/lowering support there. Preserve the current loop-transfer policy and its direct-self `self_case_candidate` behavior; do not derive transfer authority from Case ancestry. The observed return-enclosing-loop refusal belongs to the independent `ReturnWhileOwnershipValidator`, not the Case statement slot; retain it as a separate boundary. Preserve visibility wrapper and receiver-method ownership checks independently of Case. A Case in a callback body is a target for common syntax; a callback nested in a Case subject remains refused by the subject CallWithBlock guard.

## Rejected and guard-only surface

- Subjectless `case` remains Unsupported pending a separate grammar decision, even though Pin accepts it.
- `in` patterns remain outside this slice. The existing numeric `in` example is Pin-invalid; valid exhaustive patterns remain uncharacterized.
- Missing `end` remains malformed and must produce no public tree.
- Case-arm same-line semicolon policy is unresolved. The three measured semicolon controls prove that semicolons around Case in ordinary If/Unless bodies are Pin-valid; they do not characterize semicolons inside a Case arm. Preserve the current Case-local rule until separately measured.
- Typed-empty subject restrictions, CallWithBlock-in-subject refusal, malformed separators, missing subjects/arms, and existing body/context restrictions remain in force.

These are grammar/publication boundaries, not claims about Crystal semantics. Do not widen native lowering, wire profiles, serialization, or runtime support as a side effect.

## Design laws and retained validation

1. Route Case through the existing expression parser and shared statement continuation. Keep one Case syntax implementation and ordinary precedence/parenthesized/call composition.
2. Carry the actual arm `StatementContext` through expression-start checks, statement dispatch, and separator handling. Do not turn an unsupported control form into a supported form by hard-coding `MethodBody`.
3. Keep local Case validation: exact keyword bytes/locations for `case`, `when`, optional `then`, `else`, and `end`, plus node/end spans; required subject; at least one ordered `WhenArm`; optional final `ElseArm`; nonempty bodies; arm/body child slots; and current line/trivia rules.
4. Keep `WhenImplicitReceiver` tied to the exact root receiver Call in the owning `WhenHeader` condition and arm. Keep `validate_case_subject_call_blocks!`, which rejects a CallWithBlock anywhere in the Case subject. Global CallWithBlock ownership remains separately validated.
5. Preserve tree arena/revision, topology, reachability, and span checks. Removing ancestor permission is not permission to weaken local source/edge validation or to claim complete source-to-tree token coverage.

`CaseWhenOwnershipValidator` now retains local shape/source checks without the Case-specific ancestor permission corridor. `SyntaxTreeValidator` constructs it with only the revision; the Case-specific source-index arguments and caller wiring are removed. The deleted corridor comprised:

- `validate_statement_owner!`, `validate_assignment_case_owner!`, and `direct_case_or_case_assignment?`;
- `validate_call_block_statement_owner!`, `validate_while_body_owner!`, and `valid_while_case_source_shape?`;
- `validate_control_then_owner!`, `source_linked_chain_child?`, and `exact_chain_end_span?`;
- `validate_nominal_method_body_owner!`, `validate_case_arm_owner!`, and `validate_ordered_statement_container!`.

The former corridor was the only consumer of `@if_chain_source_index`, `@if_nodes_by_start`, and `@named_call_source_index` in this validator; those indexes remain available to their independent validators. `validate_when_implicit_receiver_owner!`, `validate_case_subject_call_blocks!`, and all local Case/When shape/source checks remain. Case expression classification reuses `SyntaxNodeExpressionValidator.ordinary_expression_kind?`, with only Case-specific additions for statement/control nodes and hash `when` conditions.

## Falsifiers and stop rule

The strongest false-acceptance attack is a public-tree Case rehomed or clipped while retaining valid arena topology and plausible child-span containment but using the wrong `case`/`when`/`then`/`end` bytes or arm edge. Add an authenticated wrong-edge or borrowed-token forgery paired with an unchanged rebased control. Do not treat a constructor pass as proof that every significant source token is represented.

The shared expression classification, common arm-statement path, and Case-owner-corridor removal are implemented. Five legacy specs now test measured grammar composition while retaining independent class-variable and transfer refusals. Their coordinated 74-example run passed. The earlier Focus08 and Full-01 failures remain recorded as superseded RED observations, not successful gates.

The strongest measured public-tree attack rebased an authentic Case and a following statement into a valid fresh arena, then forged an `Expressions` statement list as `Assign.child[1]`. That forgery and its scalar counterpart were accepted before the repair. `SyntaxNodeExpressionValidator` now requires one expression in that slot. All four source-boundary regressions pass: unchanged rebased control, Case forgery refusal, scalar forgery refusal, and explicit parenthesized composition. The existing independent transfer adversary also retains its three passing controls. The verdict is **ROBUST for these measured source-role and transfer attacks**; it is not proof that every significant source token is represented by an arbitrary public tree.

Unfiltered **Full-03 passed 2,831 examples, zero failures, errors, or pending**, at the working-tree source state based on HEAD `9dce047a5159b8e2b63a1d6003601deb73a5100e`. Its recorded test command is:

```text
/opt/homebrew/Caskroom/miniconda/base/bin/python3.12 -I -B -S scripts/test.py --temp-root "/Volumes/Nata's Data/MLData/adamas-v2/repro-test-runner-20261019-01/common-case-full-03/scratch" -- --error-trace
```

The pinned wrapper and runner are retained in `/opt/mldata_ssd/adamas-v2/repro-test-runner-20261019-01`. The independent Full-03 audit recomputed all 726 source/test/script, ten projection/tool, two JSON-fixture, and 616 extra-fixture hashes, confirmed unchanged before/after inputs and empty scratch, and rechecked the pinned compiler binary. Root-audit SHA-256: `85598572c862cbf87ebe869448609ba9a1f81625dd2f67881371c2c48b823ea1`; result SHA-256: `046fb81b5c5e3da1cfd9298b2eae7619195f969b7d2c21e8df55d0d86cadd753`. Format-04 passed the exact 35 non-fixture Crystal paths; root-audit SHA-256: `7309cd3130d081f7a2ebecd5f96e1998f04d62d852a1966f7134dd0189cc2ce0`.

Capture-03 remains **Stable / NotReady / Rejected**, with 190 units: 46 Complete, 144 Unsupported, zero Rejected. No surviving prior Complete unit regressed; there is no source-closure gain or S1 result. All five capture stages exited zero and its immutable receipt has no capture failure. The original runner nevertheless exited one because its cleanup guard still named `capture-02`. A separate audited recovery changed only that path-name guard, rehashed the captured inputs and records, and removed 42,905,238 bytes of owned runtime files without rerunning compilation. The original receipt and exit outcome were preserved. Capture root-audit SHA-256: `30e5d6380fa86bbbc85aca7aeeb13c17d790f262df3974658ea7f744774b8037`; original receipt: `8a1c891c4cb406e91a6e0fe8906c1726a839709d32d999c60488c7f07419bb7b`; recovery cleanup: `4aa05dd1a096e9ab96bdb41900c3ad3a5c0a11f6d671002d4b5c741baa4c54d1`.

Evidence decays when a recorded source, fixture, tool, or command changes. Refresh the affected gate and direct source capture at the changed source state; documentation-only edits do not change the captured Crystal inputs. These gates establish neither full Crystal syntax compatibility nor Case semantics, native/wire support, or bootstrap readiness.

Stop and roll back only the Case integration if it requires owner-by-form grants or weaker Case/When source and edge checks. Preserve unrelated work and all other grammar changes during rollback.

## Next local track

The next grammar frontier is common If/Unless expression composition. Pin25 produced 22 ASTs and three SyntaxErrors; the candidate baseline passed 12 of its 25 examples, with eight failures and five assertion errors, while the accompanying 74 legacy checks passed. The assertion errors concern missing explicit end spans, not parser crashes. A common prefix parser and retained independent consumer/transfer guards are being prepared separately. Native/lowering, wire/profile, semantic behavior, exhaustive `in`, Case-arm separator changes, full-source token coverage, and bootstrap remain open. Current source-capture first blockers are localization evidence, not a forecast of which files the next grammar change will complete.
