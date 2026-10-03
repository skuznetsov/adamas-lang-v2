# Untyped Nominal Method Parameters — Implementation Plan

**Status: VERIFIED (bounded syntax slice only).** The implementation and declared gates passed on the final dirty snapshot described below. Keep this feature separate from adjacent parser slices; do not widen the grammar based on these results.

**Risk:** `CAUTION`. Parameter tree shape affects parser status, source ownership, validators, Oracle projection, and native-consumer behavior.

**Rollback:** revert only this parameter producer/validator/projection change, its focused tests, and new immutable fixtures as one unit. Preserve the existing typed-default and call-block slices and their fixtures. Never rewrite captured pin ASTs to fit candidate output.

## Historical design baseline and public RED

The design snapshot is HEAD `861149d27e646a99b7a6b6d3eee167ccd7ee7fd6`, with 50 Crystal source members. These records are historical baseline evidence, not final verification. The exact 18-case pin/candidate records are under `.cache/oracle/verification/untyped-method-parameter-design/preparation/runs/`:

| Record | SHA-256 | Observed result |
|---|---|---|
| `untyped-params-pin-20261002-01/record.json` | `1afa971a63eb8f0ce15182a92726aa67a49e4b5acd2920985bc689e59a140df4` | 14 Accepted, 4 Rejected |
| `untyped-params-candidate-20261002-01/record.json` | `f517b37bff0dc6f2e3ffc3d10783e35b6322cc16667f0a8645d6eba18bcb7e6f` | 4 Complete, 13 Unsupported, 1 Rejected |

Each record bound 132 physical inputs; root verified source/compiler/helper/case hashes, argv, log hashes, stability, and the 120-second/1-MiB limits. The seven measured pin-Accepted ordinary nominal rows were Unsupported in the design-time candidate snapshot. They are witnesses for the ordinary-identifier grammar, not a seven-example whitelist. The three pin-Accepted top-level, receiver-qualified, and untyped-ivar controls remain outside. Other pin-valid external-name, keyword, splat, and multiline header forms remain outside this slice and must stay tree-free `Unsupported`; these forms are not claimed in the 18-row measurement. The no-parentheses row is pin-Rejected and is not a candidate rejection-parity requirement.

The minimum public RED is retained as historical evidence at `.cache/oracle/verification/class-variable-call-block-implementation/runs/ump-red-minimal-20261002-01/record.json` (SHA-256 `d244995a868a5969050ae5144ac0dbcafa2909175100376a1a1d55760dd30789`). Its one-example spec had SHA-256 `8ab1f92f82ded66ce2c5bc117a2552086f68eb65cf3966869956f51a83d9d909`; the final expanded 28-example spec is a different input state. The RED child ran one example: the expected `Complete` assertion failed at the existing `untyped method parameters are outside the SourceSpan slice` Unsupported result; there were zero errors and zero pending examples. This is a behavioral RED, not a compiler or fixture-setup failure.

## Owned implementation surface

The changed implementation surface is limited to the following demonstrated seams; unchanged controls are listed separately:

| Responsibility | Paths |
|---|---|
| Nominal parameter parsing and node construction | `src/adamas_v2/frontend/method_parser.cr` |
| Parameter parsing facts, source layout, ownership and required-after-default validation | `src/adamas_v2/frontend/syntax_node_shape_input.cr`, `src/adamas_v2/frontend/syntax_node_callable_validator.cr`, and `src/adamas_v2/frontend/syntax_tree_validator.cr` |
| Focused parser contract | `spec/frontend/untyped_method_parameter_spec.cr` and `spec/native/source_span_guard_spec.cr` |
| Compact candidate projection and public nominal CLI | `tools/candidate/parser_slice_projection.cr` and `tools/candidate/compare_parser_slice.py`; the existing 43-row corpus in `spec/frontend/fixtures/parser_nominal_declarations.json` remained unchanged. The seven focused compact comparisons used a separate frozen derived input. |
| Full SourceSpan projection, checker, and immutable pin captures | `tools/candidate/source_span_pin_normalizer.py`, `spec/frontend/check_untyped_method_parameter_projection.py`, and 11 new fixtures under `spec/frontend/fixtures/parser_source_span_untyped_method_parameters/` |
| Unchanged preservation/consumer controls | Existing typed-default, parser-slice, nominal-declaration, SourceSpan candidate-wire, and native entry-point behavior; these paths were not changed by this slice. |

The compact Oracle emitter is embedded in `compare_parser_slice.py` (the `Crystal::Def`/`Crystal::Arg` branch). At the pre-change baseline, it required a restriction for every argument. The final implementation permits an absent restriction only for the nominal-declarations profile; the function profile remains typed-only. Preserve old fixture bytes and all existing schema defaults. A new standalone Python mutation checker would require a narrowly reviewed bounded-runner allowlist addition; do not execute it directly or widen the runner generally. Mutant cases may instead live in the owned Crystal spec if they can exercise the same structural boundary meaningfully.

## Ordered work and gates

1. **Review the measured contract.** Preserve the historical 18-case records and the minimal RED above as baseline evidence. Keep the parser's admission limited to parenthesized ordinary identifiers on receiver-free nominal `MethodDef`s. Do not alter top-level `FunctionDef`, receiver-qualified method, `@ivar`, lexer, invalid-UTF-8, budget, or default-expression routes.
2. **Make the producer change.** Parse the optional colon/restriction branch. After an ordinary identifier, `:` enters the typed branch, `=` enters the supported default branch, and `,` or `)` closes a required parameter/list after permitted same-line trivia. Do not accept arbitrary tokens as an absent restriction. Keep pin-valid but unimplemented external-name, keyword, splat, and multiline header forms tree-free `Unsupported`. The measured malformed controls—duplicate parameter names, a missing default RHS, and a required parameter after a default—are `Rejected`; other malformed forms do not inherit general rejection parity. An ordinary parameter may have no children, one `ParameterDefault` child when untyped and defaulted, one type child when typed, or `[type, ParameterDefault]` when typed and defaulted. Keep `InstanceVariableParameter` typed-only. For an untyped required parameter, use the exact name-token span; for a defaulted parameter, span from the name through the wrapper end. The seven measured target rows are evidence for this general grammar, not an exhaustive admission list.
3. **Preserve name-binding timing.** Parse each default before binding its own parameter name, bind the completed name before parsing the next parameter, and keep the method-header binding scope isolated from enclosing locals. Keep duplicate-name tracking separate. Tests must retain the captured `Call(value)`, `Var(first)`, `Call(later)`, and `Call(outer)` distinctions.
4. **Update validators by node kind.** Identify a restriction by its allowed type kind, not `children.size`. Permit `ParameterDefault` at child 0 only for an untyped ordinary parameter and child 1 after a typed restriction. Required-after-default uses wrapper presence. Preserve exact name/token/colon/default spans, allowed trivia, unique revision-owned references, parent ownership, all-or-nothing publication, and rejection of unrelated metadata. Keep `SelfType` restrictions governed by their existing direct-method ownership law.
5. **Add focused positive and negative cases.** Expand the original RED into the final focused spec for untyped required/defaulted and mixed lists, binding order, duplicates, missing RHS, required-after-default, typed-first/untyped-later after-comma newline (pin accepted, candidate Unsupported), and the still-excluded route controls. A separate typed-only newline guard is source-supported rather than a fresh pin measurement. Preserve all typed-default examples. Add forged-node guards for wrong child kind/order, invalid or missing colon/default spans, foreign references, extra metadata, and wrappers attached to `InstanceVariableParameter`.
6. **Prove both projection layers.** Compare the seven focused compact cases against exact pin output using their separate frozen derived input, then run the public nominal CLI against the unchanged 43-row corpus in `spec/frontend/fixtures/parser_nominal_declarations.json`. Capture immutable full pin ASTs for each pin-Accepted admitted example and compare full node order/count/locations/flags with the existing explicit schema selectors. Keep `legacy-v1` imported defaults and `shared-types-v1` selection explicit; do not infer a schema from fixture keys. Preserve the old typed-default fixture set unchanged.
7. **Check consumer behavior.** Directly pass an admitted nominal method tree to the native/source-span consumer and require its existing typed Unsupported failure with no output artifact. The parser improvement does not admit native lowering or runtime execution.
8. **Run gates on one frozen source state.** The final feature-local bounded route binds the 50-source implementation snapshot, the cached pin, a 120-second ceiling, and a 1-MiB capture cap. The historical one-example RED and the later 27-example newline-correction RED used predecessor source/spec snapshots; their records are lineage only. For reproduction, use the exact argv and bound inputs retained in the relevant run record through the approved bounded runner at `.cache/oracle/verification/untyped-method-parameter-implementation/run_bounded.py`, with a fresh no-clobber label. The checker command shown in the packet is only an argument-shape template, not a standalone invocation. Bind all changed source/spec/fixture/tool inputs. A post-commit run needs a fresh manifest and current HEAD/source bindings; the dirty-snapshot argv and evidence do not automatically carry forward. Do not use unbounded compiler/Python subprocesses as verification.
9. **Refresh whole-file status last.** Capture the current complete source files, not copied prefixes. The design-time issues were `source_revision.cr` `[710,711)`, `scalar_ir.cr` `[982,983)`, and `nominal_index_types.cr` `[1351,1352)`, each at `def hash(hasher)`. The fresh 50-source capture records later first diagnostics at `[1992,1993)`, `[2360,26456)`, and `[2061,2062)` respectively. This is status advancement only; all full-source projection/parity fields remain open.
10. **Adversary and stop conditions.** The strongest producer hazard is binding a parameter before parsing its own default; the strongest validator hazard is treating a sole `ParameterDefault` as a type restriction. Stop if the pin/candidate binding classifications diverge, a pin-rejected form is accidentally advertised as an admitted target, the typed-default profile changes, the new shape escapes into `FunctionDef` or `InstanceVariableParameter`, native failure becomes an exception/invalid tree, or any budget/schema default changes without a separate decision.

## Verified DoD at the final snapshot

The following gates passed on one dirty snapshot based on HEAD `861149d27e646a99b7a6b6d3eee167ccd7ee7fd6`. The dirty snapshot is not a clean commit; the cited records bind the exact tested files. The original design-time 18-row captures and the one-example RED above remain historical. The final focused record binds the expanded 28-example spec.

- focused contract passed; final full suite: 386 examples, zero failures/errors/pending.
- validators and native fail-closed controls passed in focused/targeted checks;
- seven exact compact AST comparisons and 43 public nominal rows passed, including 25 exact AST comparisons;
- 11 full-AST comparisons passed (81 pin nodes, 135 candidate refs), with Unicode layout and ten intended mutation rejects;
- the eight-row status crosswalk and native fail-closed behavior passed;
- preservation passed 103/103 SourceSpan rows and 21/21 typed-default pairs; the six-source Crystal formatter check and separate compact projection formatter check passed;
- a fresh 50-source closure records 1 Complete / 49 Unsupported and later first diagnostics for the three unchanged whole-file rows. Full projection/parity remain open.

The principal final records are:

- Full suite `.../untyped-final-full-spec-20261003-01/record.json`, SHA-256 `f653b469d1376b55d6006b24da83e481d280ed0d4a93bc50f36958d1703f280b`.
- Candidate full-AST checker `.../untyped-fullast-checker-20261003-01/record.json`, SHA-256 `40f87e6dd880adcd3255ef151cdb4b18e4c83d9764d417715ac2bcde035b8978`; compact seven-row check `.../untyped-seven-20261003-01/record.json`, SHA-256 `3cb07c22054d556016936dc84890c078a51bd963b0c4f4287e9deedee662a4e5`.
- Public nominal CLI `.../untyped-nominal-public43-20261003-02/record.json`, SHA-256 `bcbbbf74392296e7236b8445eaf4ca6d07267606af05575a674935d4305ea7aa`.
- Fresh whole-source result `.../untyped-method-parameters/run-fresh/source-closure-result.json`, SHA-256 `c4a464f33727b67d7193f3efe280e1a133ab70238f4ba6bdf01a19920a4a8c4c`.
- Compact projection formatter `.cache/oracle/verification/untyped-method-parameter-implementation/runs/untyped-format-projection-20261003-01/record.json`, SHA-256 `dad808a940d9d8c61e80b6a595adea2e32195e6009c7f5b95431b69325d3fd6d`.

The complete record index is in the [evidence packet](../.landmark/evidence/untyped-method-parameters.json). These gates do not claim full Crystal/stdlib compatibility, complete source AST parity, S0–S3, or bootstrap completion.
