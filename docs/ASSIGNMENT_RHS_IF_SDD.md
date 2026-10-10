# Assignment-RHS Prefix `if` Value

**Status: VERIFIED within the bounded parser/owner, strict-v4 source guard, two selected Pin-pair, and five-gate regression scope recorded below.** Root raw-audited the integrated result as ROBUST within that scope. This SDD defines a narrow syntax and ownership slice; it does not admit general Crystal keyword expressions or establish whole-source closure, HIR, runtime, native, S1, or upstream compatibility behavior.

## Selected gap and source evidence

The selected unchanged source witness is `src/adamas_v2/frontend/decimal_int64_literal.cr` at source HEAD `a1ebed912d7483f1dfe771e0ffd220c641617581`. Its current-v4 member artifact reports the first issue at bytes `[2484,2486)`, line 60, byte-column 15: the authored `if` in `value = if negative`. The source is 2,961 bytes with SHA-256 `d7ca04516315aa4537ccec13c064dc13d00662cfa6dd6875c0c7571bf6baeb88`; the member artifact SHA-256 is `86bc903eeb3e01bf6419033c3275eea3dbea10d283d7bd432a1d885d6a93253e`. The artifact has no tree and its projection is `NotAttempted`. This is a first-stop observation, not a claim that parsing continues through the file after this byte range.

The current-v4 census packet `.landmark/evidence/current-v4-corpus-a1ebed9.json` records 134 source members and selects this lane. Its root-accepted H391 comparison found 123 exact shared path/byte-count/SHA keys, zero parse-status transitions and zero projection-status transitions. The shared set contains 20 `Complete` and 103 `Unsupported`/`NotAttempted` keys. The unchanged DecimalInt64 key remains `Unsupported`/`NotAttempted`, with its first issue moving from the earlier receiver-brace byte in the historical source state to this assignment-RHS `if`. Aggregate differences came from changed and new source keys. This evidence establishes the selected source seam and unchanged-key status stability; it does not establish semantic compatibility, full-source completion, or bootstrap sufficiency.

The source and census were measured at `a1ebed912d7483f1dfe771e0ffd220c641617581`; the pre-change candidate/Pin baseline also ran once against that source state. Base commit `befc53960c72b8d2a8629fcbac15b04499aa03d2` does not contain the feature. C03 later bound the modified source, fixtures, tools, and inputs to the stable snapshot recorded below; the historical census and baseline remain separate evidence.

## Current implementation and bounded verification

The parser, source index, immutable owner validator, Python strict-v4 helper, Pin adapter, selector registration, and v4 source-binding refresh are present in the feature worktree. Current v4 `coverage_sources` has 41 bindings: four were added (`assignment_rhs_if_expression_parser.cr`, `assignment_rhs_if_owner_validator.cr`, `assignment_rhs_if_source_index.cr`, and `method_parser.cr`) and six were refreshed (`src/adamas_v2.cr`, `parse_session.cr`, `parser.cr`, `parser_types.cr`, `syntax_tree.cr`, and `syntax_tree_validator.cr`). The previous schema had 37 bindings. Every non-binding schema field is unchanged, including all top-level fields, enum domains, and capture limits; no schema key, domain, or cap was added or changed.

Focused package `/private/tmp/adamas-v2-assignment-rhs-if-focused-crystal-20261010-05` records `PASS` for the scoped formatter check and the two focused specs, with `24 examples, 0 failures, 0 errors`. Its `execution-01/result.json` SHA-256 is `17ff3687ad75d0923697fa51c2c3444171ca0b11bd6c40a6bedf94d88e9dfa9f`; root raw-audited the result. This check did not run candidate projection, Pin capture, or the full Adamas v2 public Crystal-language spec roster, so it does not establish Pin parity or full regression.

## Admitted syntax

Admit a prefix `if` only when it is the complete right-hand side of a simple local assignment that occupies a direct statement position in an already admitted direct-self nominal method body:

```text
local = if condition
  one_expression
else
  one_expression
end
```

Each arm contains exactly one expression. A nested prefix `if` may appear only as the complete expression of an arm, and it must have its own explicit `else` and one expression per arm. The first arm expression and all other ordinary expressions use the existing expression grammar. The condition uses the ordinary non-assignment expression entry point. Assignment conditions such as `if selected = image` remain excluded until their separate owner and binding rules are specified.

The target is the existing simple local `Var` form. The complete assignment must be either the sole statement child of a `MethodBody` or a direct member of the parser-created `Expressions` grouping for that method body. The owner must be the same authenticated direct-self nominal method route already admitted by the direct-self signature and owner policy, with the final body belonging to a `ClassDef` or `ModuleDef`. No general method-body or `StatementSlot` permission is added.

The value-If has the existing three-child shape `[condition, then_value, else_value]`. The assignment shape is `Assign.children[0] = target Var` and `Assign.children[1] = the complete If`. The source range for each `If` covers its own `if` through its independently matched `end`; nested values have separate source ends. This is value nesting and is not the statement-level `if/elsif` chain, whose linked member occupies `If.children[2]`.

The assignment parser begins the target binding before parsing the RHS and binds it only after the expression returns. The dedicated value-If path must preserve that order across every nested arm. In particular, `value = if flag; value; else; 1; end` must retain the existing `SelfInitialization` refusal. This feature does not add name/type resolution; binding state remains the parser's current syntactic initialization check.

### Preserved generic compatibility lane

The feature grant is narrower than the pre-existing generic expression parser. Root expressions and typed `FunctionDef` bodies retain their historical generic prefix-If behavior through the old parser path; that behavior is not an assignment-RHS-If feature member and receives no nominal owner grant. Preserve source-authenticated assignments such as `value = if true; 1; else; 2; end`, generic multi-statement or assignment-bearing arms that the old route admits, and complete RHS wrappers such as `... end + 1`. A nested assignment can remain inside an admitted generic If arm or expression wrapper when the old parser accepts it. The root form `value = if true; 1; else; 2; end if true` remains Unsupported at the existing top-level same-line boundary; it is not a compatibility positive.

This compatibility path must be classified separately from the nominal one-expression family. Its source/tree guard authenticates the actual assignment statement slot, the complete prefix If source span and its explicit `else`/matching `end`, then validates the entire RHS wrapper path and the inherited root or typed-FunctionDef ancestry. It does not seal any If into `SyntaxTree.assignment_rhs_if_member?`, and it cannot reclassify source written under a nominal class/module method or callback by rerooting a candidate arena. The old generic parser's own refusals remain in force for absent `else`, `elsif`, empty arms, and unsupported separators; this change must not widen them.

## Owner capability and validation order

The parser receives a distinct one-shot assignment-RHS-If capability minted only for the existing admitted direct-self nominal method route. `MethodParser` reuses the current receiver and direct-self signature admission predicate (`allow_direct_self_case` plus `DirectSelfNominalMethodSignaturePolicy.valid_for_case?`); only after that predicate succeeds does it install the exact method-keyword start byte in `ParseSession`. That method-invocation scope is restored with `ensure`, so it cannot leak to a sibling method after either success or parser abort. At the actual statement dispatcher, `ParserRun` additionally requires `StatementContext::MethodBody`, the unchanged `DirectSelfCaseMethodBody` slot, a simple local assignment, and an authored prefix `if` immediately after `=` before minting the separate per-assignment one-shot capability. The capability binds the exact method start, assignment statement start/target spelling, and RHS If byte. The immutable owner pass independently reauthenticates ancestry with `DirectSelfNominalMethodOwnerFact` and the same signature policy; it does not consume or trust parser grants. Keep current `StatementSlot` meanings unchanged. Do not retag `DirectSelfCaseMethodBody`, widen `StatementContext::MethodBody`, or reuse Case, control-condition, or callback grants. The existing `parse_assignment` callers for method-if conditions and Case subjects stay ungranted.

Parsing dispatches the direct RHS-leading prefix `if` to a dedicated modular parser. Its condition is assignment-free. It parses exactly one expression before the matching `else`, exactly one expression before the matching `end`, and allows recursive value-If parsing only when `if` is the whole arm expression. It reuses existing nesting, node-count, and full-tree depth budgets; it publishes no partial tree on failure. It must not grow `ExpressionParser` or `ControlFlowParser` into a second general keyword-expression parser.

Tree validation follows this execution order; “source-first” describes the authority for membership, not when the source index runs:

1. Validate the arena, revision, spans, refs, reachability, and parent topology using existing checks.
2. Run existing shape and owner validators.
3. Construct the assignment-RHS-If source index from immutable source bytes, independently of candidate node kinds, names, spans, child links, or caller selectors.
4. Reconcile each source fact one-to-one with the exact `Assign` target/RHS slots, explicit `else`, independently matched nested `end` spans, one-expression arm shape, and source ownership.
5. Seal membership only after proving the assignment is a direct MethodBody statement and the full ancestry reaches the authenticated direct-self `MethodDef` and its final nominal owner. Any failure still precedes publishing a tree.

`SyntaxTree` may retain only derived, validated member refs, exposed by a read-only membership query. It must not retain caller grants, mutable source-fact lists, or candidate-provided authority. Detached or rebased authentic subtrees do not inherit ownership.

## Admission boundaries

| Surface | Rule |
| --- | --- |
| Direct-self nominal `MethodBody` | Admit only the complete RHS of a simple local assignment; the assignment is a singleton body statement or a direct `Expressions` member. |
| Nominal owner | Reuse the existing authenticated direct-self route for both `ClassDef` and `ModuleDef`; do not broaden signature eligibility. |
| Arms | Require explicit `else`; each arm has exactly one expression. A nested explicit-else value-If is allowed only as the entire arm expression. |
| Condition | Reuse ordinary expression parsing without assignment continuation. Assignment-valued conditions remain refused. |
| Existing statement controls | Preserve ordinary statement If/elsif links, Case ownership, and their current slot policies. This feature does not reuse those grants. |
| Other locations | The new feature grant is absent at top level, receiver-free methods, `FunDef`, method parameters/defaults, call arguments, control or Case bodies, callback bodies, nested expression positions, and detached/rebased trees. Preserve the separate inherited generic root and typed-`FunctionDef` route above without feature membership; preserve existing parser refusals in the other locations. |
| Other controls | The new prefix-RHS form refuses `unless`, postfix control syntax, `elsif`, implicit or missing `else`, empty/multiple arm expressions, and arbitrary keyword expressions. The separate legacy generic route preserves only forms already admitted by the old parser; the root suffix form `... end if true` remains Unsupported at the existing same-line boundary. Existing postfix assignment-RHS controls remain on their ordinary parser path; they are not members of this prefix-RHS family. |
| Arm statements | Do not add statement-level assignments or other statement forms inside either value arm. |
| Resource limits | Apply current parser nesting, node-count, and full-AST-depth budgets to each nested value-If. |
| Native and runtime | Preserve existing lowering. Parser admission and Pin AST parity alone establish no new native, HIR, runtime, or S1 behavior. |

## Strict-v4 source and projection boundary

The source omission guard is unconditional and selector-free in strict v4. The implemented helper is `tools/candidate/source_closure_candidate_tree/assignment_rhs_if_validation.py`; it discovers authored source forms independently of candidate metadata and selector state, then reconciles the source bytes with reachable raw-tree edges. The public Pin normalizer uses `source_has_nominal_assignment_rhs_if` for the no-selector refusal; the broader `source_has_assignment_rhs_if` API preserves the generic legacy detector. A coherent tree that omits or retags a source-authored nominal value-If is rejected even when the projection selector is absent. The C03 checker exercised selector presence and refusal, including omitted-selector source rejection. Selector state requests Pin projection; it is never authority to admit source or tree structure. Existing postfix assignment-RHS controls retain no `assignment_rhs_if_member?` authority.

The implemented Pin adapter is `tools/candidate/source_span_assignment_rhs_if_projection.py`, with selector `assignment-rhs-if-v1` registered in the existing selector path. Full-tree comparisons use `Crystal::ClassDef` and `Crystal::ModuleDef` roots with the complete selected AST and required method/parameter/body metadata. Default, legacy, nominal-if-else, and statement-if/elsif selections remain unchanged; mixed assignment-plus-elsif Pin selector combinations remain refused. The current v4 schema has nine top-level keys, six closed enum domains, and 41 `coverage_sources` (37 before this feature's four additions). Only source bindings changed; no other schema fields, domains, or caps changed.

The immutable Pin captures are `spec/frontend/fixtures/parser_source_span_full_file/assignment_rhs_if_nested_class.json` and `assignment_rhs_if_module_single.json`. Both use `profile: source-span` and retain `pin.ast`, `parse_mode`, `root_kind`, and `node_count`; do not recapture them. The mixed wire-only case is backed by `spec/frontend/fixtures/parser_source_span_assignment_rhs_if/mixed_with_elsif.cr` (SHA-256 `9f227fe40f3b5c8915554cbba61e6a180826c438d8e7a8528a940950fa9980f1`). It combines a nested assignment-RHS If with ordinary statement If/elsif chains. The checker labels this as strict-wire-only, reads the corresponding `mixed_with_elsif/candidate-wire.json`, and leaves selector membership unprojected. C03 passed the mixed strict-wire control and the separate five-fixture old-elsif Pin comparison. The mixed wire-only check grants no combined assignment-plus-elsif Pin selector permission and establishes no Pin parity for that combination.

The Pin baseline reports `end_location.byte_offset` inclusively. For the minimized fixture, the outer Pin `If` starts at byte 96; its inclusive `end_location` is 184, the final character of `end`. The authored half-open outer If span is `[96,185)`, and the `end` token is `[182,185)`. Do not treat `[96,184)` as the source range.

## Integrated verification and failure lineage

C03 at `/private/tmp/adamas-v2-assignment-rhs-if-continuation-20261010-03/execution-01/result.json` is `PASS`, `inputs_stable=true`, with all five gates passing. Its result is 16,758 bytes, SHA-256 `1a7e1189d9fe14d59bcb4b42419ef60e970644b077372ed4ebb3ce93f63d4f7c`; the measured source/input base was `befc53960c72b8d2a8629fcbac15b04499aa03d2`. Root rehashed 3,191 snapshot rows and verified canonical snapshot SHA-256 `39e618a6019f7b797336a68da4bec3a3ad62632fe8e95e5b9c913f9ce1da831e`. All five raw streams were complete, exit 0, uncapped and untimed-out; no child process group leaked. This documentation-only closure follows C03 and is not part of its tested input snapshot.

| C03 gate | Audited evidence |
| --- | --- |
| Assignment-RHS projection and strict-wire checker | `assignment-checker/checker-output/result.json`, SHA-256 `f1f786eefe1e40e8ca4957999fd550551dbb431e7bdc4beacdf0489c63121eeb`; two immutable Pin pairs (20 + 13 = 33 Pin nodes; 27 + 19 = 46 candidate references), 11 + 8 nominal mutation refusals, eight selector guards per pair plus omitted-selector refusal. It also rejected eight target-Var mutations and two LF/CRLF postfix counterfeits, and checked two decoys and assignment/elsif lexical ownership. Five candidate wires cover the nominal pairs plus mixed-wire, postfix, and generic-root controls. Raw stdout: 176 bytes, SHA-256 `a5f75a24f9276d55bcc3fbc3571989826fc1d24cb6852127249b887c6db4916d`. |
| Existing selector and root-prefix guards | Nominal/default/Case-control stdout: 43 bytes, SHA-256 `61ca1163f606fdf39d7fe3f4469f7a95798e19c05599a23c88f3424227730a1d`; root-prefix stdout: 42 bytes, SHA-256 `00e204305a9169c7c01652fc1ebf19f9208b2b9d508356b15642b98403b3e8fc`. |
| Existing elsif full-AST checker | Result SHA-256 `4d32b87b4adac0ce2d646fb04b57952c21c3bbdb0af7c9ae98a25080dd59afbb`; five Pin fixtures, eight complete candidate parses, and 32 authenticated artifact mutation controls. Three extra candidate-only controls make no Pin-parity claim. Raw stdout: 173 bytes, SHA-256 `8317ce1fcc7dd088f62ac62f8e71bd2832dc3a9b896ffaed2da4ea95edaab459`. |
| Full Adamas v2 public Crystal-language spec roster | Dynamically enumerated 124 spec files; 1,593 examples, 0 failures, 0 errors, 0 pending. Roster SHA-256 `4612140cba65f77e75a3e4c8237cbaa183c79176c7b399ca154022cf5d5fa43e`. Raw stdout: 7,641 bytes, SHA-256 `ae5d99ac2bd742c262a3443bdfe2f5b6aedd4196e83145f17ed75228994e8e44`; stderr empty. This is not the upstream Crystal compiler/stdlib suite. |

Focused-05 separately passed its scoped formatter check and two specs (24 examples, 0 failures, 0 errors); result SHA-256 `17ff3687ad75d0923697fa51c2c3444171ca0b11bd6c40a6bedf94d88e9dfa9f`. Its scope is narrower than C03. The C03 data-only diagnostic receipt SHA-256 `89b695e19ec650e7e3aec6cbe229be7b5fad44c62e655b176e93d8913cdbccb9` is not semantic evidence. The five candidate serializations and containment/build probes had passed before the first checker stopped; the retained Pin captures were not recaptured.

Three earlier stops remain failure lineage, not passes:

| Attempt | Result | Failure and bounded repair |
| --- | --- | --- |
| Integrated-01 | `/private/tmp/adamas-v2-assignment-rhs-if-integrated-20261010-01/execution-01/result.json`, SHA-256 `90cf1941114d7f3bb99655f0741cceaa134d40770909fb0bf4a577528098de70` | Checker stopped because `compare_files` did not forward required `property_schema` to `validate_fixture_profile`; forwarding was repaired without weakening validation. The containment probes, build, and five candidate serializations had passed. |
| Continuation-01 | `/private/tmp/adamas-v2-assignment-rhs-if-continuation-20261010-01/execution-01/result.json`, SHA-256 `22893414bbc6d258b2ffb1a34336d6d9dfeedf9aa3f6020f15045d8b9a584aa0` | The helper incorrectly required `name_span` on canonical target `Var`; source and Pin authenticate local name plus whole span, with `name_span` absent. Three Var guards were corrected to require absent/null while preserving the name, token, span, and owner checks. |
| Continuation-02 | `/private/tmp/adamas-v2-assignment-rhs-if-continuation-20261010-02/execution-01/result.json` (1,292 bytes), SHA-256 `ab9071415571290874bb8eb3af9d0196a06c59c6ef6cceba698694e4d40b0a76` | The runner stopped before gates with `KeyError: 'status'`; serializer success is nested at `build.process.status`, not top-level `build.status`. The runner read was corrected. |

The canonical candidate `Var` contract is name plus whole source span with absent/null `name_span`; `Call` and `Def` retain their separate authored name-span representation. C03 establishes only the bounded parser/owner and projection result above. It does not establish current source-census counts, whole-corpus Pin parity, all-source parser support, DecimalInt64 full-file admission, semantic/type behavior, HIR/native/runtime, S1, or bootstrap sufficiency. Mixed assignment-plus-elsif remains wire-only, and mixed Pin selector combinations remain refused.

## Falsifiers

The highest-risk parser leak is a one-shot capability that escapes the direct assignment statement or changes existing Case/condition slots. The highest-risk validator leak is a coherent source-shaped Assign/If subtree whose `else`, `end`, target, or direct owner edge is omitted, borrowed, or relinked while retaining plausible node shapes.

The contract and adversarial review use these discriminators. The bounded claim covers only the checks summarized above, not whole-language or whole-corpus coverage:

- Positive full-AST comparisons for the nested `ClassDef` fixture and a minimized direct-self `ModuleDef` fixture, plus parser positives for both a singleton `MethodBody` assignment and a direct `Expressions` member.
- Exact assignment/RHS/If child slots, half-open source spans, explicit `else`, nested end ownership, target initialization, and no partial root on failure.
- Negative source cases for absent `else`, `elsif`, `unless`, prefix-RHS postfix form, empty/multiple arm expressions, assignment-valued condition, call-argument/default nesting, control/Case/callback/top-level/function/receiver-free owners, and a nested If that is not the entire arm expression. Separate compatibility positives preserve existing postfix `If` and `Unless` assignment RHS values while asserting that neither is sealed as a prefix-family member.
- Legacy-compatibility positives for root and typed-`FunctionDef` assignments, multi-statement/assignment arms, nested assignments inside a generic control/expression wrapper, and supported RHS wrappers ending in `+ 1`; all remain outside feature membership. Assert that the root suffix form `... end if true` remains Unsupported at the existing same-line boundary. A source-authentic occurrence rerooted from a nominal method must not pass as generic root compatibility.
- Immutable-tree mutations that remove or retag the RHS If, move it to a wrong Assign slot, replace the target, borrow an unrelated/nested/method `else` or `end`, alter parent links, or rebase/detach the subtree. Each must fail the appropriate source/shape/owner check after local topology checks.
- Strict-v4 omission and retagging mutants with and without `assignment-rhs-if-v1`; quoted/comment decoys must not create source facts, and unrelated source stays on its existing selector path.
- Existing assignment, statement If/elsif, Case26, default/legacy, and nominal-if-else regressions. Exact resource ceilings pass; one-less node/depth settings fail with current diagnostics and no published tree.

## Claims deliberately left open

The existing scalar lowerer has branches for `Assign` and `If`: it lowers the RHS before binding a fresh local, restricts If conditions to Bool/Int32, and requires matching Bool/Int32 arm types. This SDD does not change those routes, prove that the direct-self method roots are consumed by the native path, or claim that DecimalInt64's Int64-valued control is natively lowerable. Semantic type facts, branch-join semantics, runtime behavior, and the larger S0→S1→S2→S3 goal remain separate work.

## Baseline and evidence lineage

The minimized fixture `/private/tmp/adamas-v2-assignment-rhs-if-preparation-a1ebed9-20261010-01/fixtures/assignment_rhs_if_nested.cr` is 206 bytes, SHA-256 `bc38b73578e947f424b06861ede925fa230c15dd46ff73555b85185a866d8d43`. Its single reviewed baseline run used `/opt/homebrew/Caskroom/miniconda/base/bin/python3.12 -I -B -S /private/tmp/adamas-v2-assignment-rhs-if-preparation-a1ebed9-20261010-01/run_baselines_v2.py`, with wrapper SHA-256 `251e20b960a47e758b06bad097043a11c35282a3aab47d786488e303cd531b15` and input snapshot SHA-256 `fd78159193662503d5a07cb6a9f1abf1cc8ddde24fef80ddcfed7446e757925d`. It ran candidate refusal then Pin full AST once, with no retry; both child HEAD and input snapshots remained stable at `a1ebed9`.

| Baseline | Retained result | Signal |
| --- | --- | --- |
| Candidate refusal | `runs/candidate-refusal-baseline/result.json`, SHA-256 `9bca6983c99e0d04d2076552742c9215a6f1a1d268779aac0e164ec551d2b753`; stdout SHA-256 `6b7529425532cb2c30fffcaef2ab670d9f58d906863c44bf5838a26d385b673e`; stderr SHA-256 `7b0ef3189fcd86dcdd4fc70b3b9e8ef2a1c7117a541c53b17a3ad47d260d2743` | Exit 0; exact tree-free `UnsupportedSyntax`, message `keyword expression is outside the method expression slice`, `[96,98)` at the RHS `if`; no tree/root. |
| Pin full AST | `runs/pin-full-ast-baseline/result.json`, SHA-256 `71b50a6b3ed747dde51c1fdf6328e80090ac1841b5df9e1fe366966c5af36ee7`; stdout SHA-256 `d5688797bac44ddb27facd6749ec18971f1ea51d3a5b34cf9c265f8fc3e00949`; stderr has the same 184-byte SHA above | Exit 0; Pin 1.21.1, EOF checked, source SHA matches, full 20-node `Crystal::ClassDef` AST. The method body contains `Expressions -> Assign -> If`, with an explicit nested If in the then value and an explicit outer else. |

The run summary is `runs/summary.json`, 1,071 bytes, SHA-256 `8a041ded521b051bde44faa26a1d4762e237cab8e6d113f89b32ce083a27fdf9`, status `BOTH_BASELINES_MATCHED`. These are one minimized fixture's pre-change candidate refusal and Pin AST acceptance, not whole-file parity or implementation evidence. The captured refusal remains historical evidence at source HEAD `a1ebed9`; source/tool drift means it cannot prove current post-change behavior, and it does not need to be rerun. C03 later bound the post-change worktree and inputs in a fresh no-clobber run; future claims after any bound input changes need refreshed evidence.

## Risk, rollback, and claim decay

Risk is CAUTION because this adds a new value-forming grammar entry and a method-owner permission. The main failure modes are grant leakage into another slot, arm/end misassociation, loss of the target's initializing state, and source-tree omission accepted by a selector or generic schema check. Keep the capability single-use, source membership independent of candidate metadata, and final ancestry validation separate from provisional parsing facts.

Rollback the assignment-RHS-If parser, source index, owner seal, projection helper/selector, fixtures, and tests as one feature. Preserve existing assignment parsing, ordinary expression behavior, statement If/elsif, Case policies, current v4 schema domains/caps, and native lowering. The evidence decays on any relevant source, Pin, toolchain, fixture, or closure change; a new source census or changed current first issue requires re-selection rather than silently carrying this priority forward.
