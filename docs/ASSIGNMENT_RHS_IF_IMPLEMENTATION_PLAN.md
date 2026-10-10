# Assignment-RHS Prefix `if`: Implementation Plan

**Status: VERIFIED within the bounded parser/owner, strict-v4 wire, two selected Pin-pair, old-elsif, and public Adamas v2 spec scope recorded below.** C03 passed all five gates with stable inputs, and root raw-audited the result as ROBUST within this scope. The accepted pre-change probe remains historical; do not rerun or overwrite it.

## Anchor, scope, and expected result

The selected source witness is the unchanged `src/adamas_v2/frontend/decimal_int64_literal.cr` at `a1ebed912d7483f1dfe771e0ffd220c641617581`, bytes `[2484,2486)`, line 60 byte-column 15: `value = if negative`. Its current-v4 artifact has no tree and reports `UnsupportedSyntax`. The fresh census and root-accepted H391 exact-source comparison record 123 shared path/byte-count/SHA keys with zero parse/projection status transitions; this DecimalInt64 source remains Unsupported/NotAttempted. This is a selected syntax seam, not a forecast that the whole file or source corpus will become Complete.

The root-accepted one-shot baseline used the 206-byte fixture SHA `bc38b73578e947f424b06861ede925fa230c15dd46ff73555b85185a866d8d43` and the run package `/private/tmp/adamas-v2-assignment-rhs-if-preparation-a1ebed9-20261010-01`. The source-state and exact artifacts are recorded in the SDD. The probe is already executed once: candidate returned the expected tree-free Unsupported result, while Pin emitted the full 20-node ClassDef AST with `Assign.value -> If`. Do not rerun this historical pre-change baseline. The implementation worktree is based on committed `befc53960c72b8d2a8629fcbac15b04499aa03d2`; that commit does not contain the feature. Every post-change run must bind the exact frozen modified source/input snapshot in that worktree.

Implementation adds only the complete RHS form `local = if condition ... else ... end` in a direct-self nominal MethodBody statement slot. The assignment target is a simple local. Require one expression per arm and explicit `else`; recursive prefix If is permitted only as a complete arm expression. Conditions are assignment-free. Both ClassDef and ModuleDef owner paths must have positives. Do not widen existing statement controls, general expression parsing, condition-assignment routes, native lowering, or the current v4 schema domains/caps.

## Current implementation and evidence

The Crystal parser, source index, owner validator, SyntaxTree membership seal, strict-v4 Python helper, Pin adapter, selector registration, and schema source-binding refresh are physically present. A focused package `/private/tmp/adamas-v2-assignment-rhs-if-focused-crystal-20261010-05` records `PASS` for its scoped formatter check and two focused specs: `24 examples, 0 failures, 0 errors`. The root raw-audited `execution-01/result.json` (SHA-256 `17ff3687ad75d0923697fa51c2c3444171ca0b11bd6c40a6bedf94d88e9dfa9f`). The package did not run candidate projection, Pin capture, or the full public Crystal-language spec roster.

The v4 schema had 37 `coverage_sources` before the feature and now has 41: four bindings were added for `assignment_rhs_if_expression_parser.cr`, `assignment_rhs_if_owner_validator.cr`, `assignment_rhs_if_source_index.cr`, and `method_parser.cr`; six were refreshed for `src/adamas_v2.cr`, `parse_session.cr`, `parser.cr`, `parser_types.cr`, `syntax_tree.cr`, and `syntax_tree_validator.cr`. All non-binding fields/domains/caps are unchanged. The exact frozen Python integration files and their C03-bound hashes are listed below.

## Falsifier-first order

1. **Keep the reviewed baseline immutable.** The existing candidate refusal and Pin AST records already distinguish the intended syntax boundary. Use their exact hashes from the SDD; no additional pre-change process is needed.
2. **Implemented: parser and ownership regression coverage.** The ClassDef and ModuleDef parser/source fixtures and focused specs are present. The focused-05 package records the scoped formatter and two-spec result; it does not cover Pin projection or the full public spec roster.
3. **Implemented: narrow parser capability and recursive value-If parser.** `parse_assignment` retains target initialization order. Assignment-valued conditions and non-direct statement contexts remain ungranted.
4. **Implemented: separate source classes and immutable owner validation.** Nominal facts and inherited generic-root/typed-`FunctionDef` compatibility facts are distinguished. Legacy assignments validate without receiving feature membership. The validator executes topology and existing shape/owner checks before constructing the assignment-RHS source index and reconciling/sealing feature membership; source bytes remain the authority regardless of execution order.
5. **Implemented: strict-v4 guard and Pin projection adapter.** The v4 source guard is unconditional and selector-free. The Pin adapter requires the explicit closed selector tuple and refuses unsupported combinations.
6. **Completed: integrated and broad verification.** C03 passed the strict-wire and selected ClassDef/ModuleDef Pin checks, public selector presence/refusal checks, the inherited old-elsif five-fixture comparison, and the full dynamically enumerated Adamas v2 public Crystal-language spec roster. The exact result, stable snapshot, and raw streams are recorded below and in the evidence packet. Do not recapture the retained Pin fixtures.

## File ownership and seams

C03 tested the frozen feature and input snapshot; this documentation closure followed the run and is not part of that snapshot. Keep the mixed assignment-plus-elsif Pin selector refused.

### Implemented parser and source-owner implementation

- `src/adamas_v2/frontend/parser_types.cr` — defines a distinct one-shot `AssignmentRhsIfGrant` capability. Existing `StatementSlot` names and meanings are preserved. The capability binds to the admitted method invocation, actual statement start, simple target, and RHS control start; it is claim-once.
- `src/adamas_v2/frontend/parse_session.cr` — holds the exact MethodDef keyword start byte only inside a scoped method invocation. `MethodParser` opens this scope after receiver and signature eligibility succeed; the helper restores the prior value in `ensure`, including parser aborts. No ambient eligibility Bool is stored.
- `src/adamas_v2/frontend/method_parser.cr` — reuses the current direct-self body predicate (`allow_direct_self_case` and `DirectSelfNominalMethodSignaturePolicy.valid_for_case?`) for ClassDef and ModuleDef nominal methods. Only that eligible route enters the scoped ParseSession identity; signature admission is unchanged.
- `src/adamas_v2/frontend/parser.cr` — mints a separate one-shot grant only at the actual statement dispatcher for `MethodBody`, `DirectSelfCaseMethodBody`, a simple local target, and an authored prefix `if` immediately after `=`. It binds method start, statement start, target spelling, and RHS If byte, and is passed only through that assignment's `parse_assignment` call. Method-if-condition and Case-subject callers remain ungranted; other assignment behavior is preserved.
- `src/adamas_v2/frontend/assignment_rhs_if_expression_parser.cr` — parses the assignment-free condition, one expression before required `else`, one expression before the matching `end`, and recursion only when nested prefix If is the complete arm expression. Existing nesting/node/depth limits apply.
- `src/adamas_v2.cr` — registers the new parser module. `ExpressionParser` and `ControlFlowParser` do not own the new scanner, source ownership, or arbitrary keyword-expression logic.

`parse_assignment` currently marks a new local `Initializing` before parsing the RHS and binds it only after `parse_expression` returns (`parser.cr` near `parse_assignment`). Keep this exact ordering around the complete nested value-If. The old method-if condition and Case-subject continuations are separate callers and must not inherit the new statement grant.

### Source and immutable owner validation

- `src/adamas_v2/frontend/assignment_rhs_if_source_index.cr` — performs byte-only source discovery for the nominal feature family and a separate inherited generic-root/typed-`FunctionDef` compatibility class. Discovery does not read candidate node kind/name/span/edge data or selector state; incomplete feature occurrences remain visible so tree omission cannot hide unsupported authored forms. Prefix `if`/`while` expression openers are balanced so their ends cannot be misattributed to later assignments.
- `src/adamas_v2/frontend/assignment_rhs_if_owner_validator.cr` — reconciles source facts with `Assign[target Var, rhs If]`, exact child slots, source spans, explicit else and each matching end. Nominal membership is sealed only after MethodBody singleton/direct-Expressions ownership and authenticated direct-self nominal ancestry. Inherited generic root/typed-`FunctionDef` occurrences are validated through their actual statement slot, full RHS wrapper, source-matched If/end, and allowed lexical owner path, without feature membership. Existing direct-self owner facts and signature policy are reused. Condition and ordinary-arm subtrees are checked for unadmitted assignment/control nodes; a whole-arm nested If is exempt only with exact source-proven parent/slot ownership, then checked separately.
- `src/adamas_v2/frontend/syntax_tree_validator.cr` and `syntax_tree.cr` — run topology/range/reachability and existing shape/owner checks first. The assignment-RHS source index and owner validator are constructed near the end; reconciliation and final membership seal occur there. “Source-first” means source-authenticated authority rather than chronological execution. Only derived validated membership is retained; there is no public authority grant or mutable retained source-fact list.
- `src/adamas_v2/frontend/syntax_node_expression_validator.cr` — touch only if a small dispatch is necessary; keep detailed source scanning and ancestry in their separate helpers.
- `src/adamas_v2.cr` — A registers the source-index and owner-validation helpers.
- `spec/frontend/assignment_rhs_if_ownership_spec.cr` — A-owned authentic-tree positive and source/span/slot/ancestry/detachment and forbidden-subtree mutation coverage.

### Strict-v4 source guard, Pin projection, and checker

- `tools/candidate/source_closure_candidate_tree/assignment_rhs_if_validation.py` — unconditional selector-free strict-v4 source omission and raw-tree edge validator. Its dispatch follows generic transport/topology validation; source discovery remains independent of mutable candidate metadata and projection selection. The no-selector Pin refusal uses `source_has_nominal_assignment_rhs_if`; the separate broader `source_has_assignment_rhs_if` API covers authored generic `= if` occurrences.
- `tools/candidate/source_span_assignment_rhs_if_projection.py` — full Pin-tree projection adapter using selector `assignment-rhs-if-v1`, registered in the current selector/normalizer and compare path. Selected projection is requested only under its explicit closed selector tuple.
- `spec/frontend/check_source_span_assignment_rhs_if_projection.py` — full-AST parity and strict-wire checker; C03 passed its two selected Pin pairs, selector presence/refusal, postfix and legacy wire controls, and mutation checks. Mixed assignment-plus-elsif remains wire-only.
- The current schema has 41 `coverage_sources`, up from 37: four added, six refreshed, and no removals. All non-binding fields, closed enum domains, and capture limits are unchanged. Do not add schema keys, enum values, or caps.

The two immutable Pin captures are `spec/frontend/fixtures/parser_source_span_full_file/assignment_rhs_if_nested_class.json` and `assignment_rhs_if_module_single.json`. Their `profile` is `source-span`; each retains `pin.ast`, `parse_mode`, `root_kind`, and `node_count`. Do not recapture these inputs. The mixed wire-only fixture is `spec/frontend/fixtures/parser_source_span_assignment_rhs_if/mixed_with_elsif.cr`, SHA-256 `9f227fe40f3b5c8915554cbba61e6a180826c438d8e7a8528a940950fa9980f1`. It contains the nested assignment-RHS If and ordinary statement If/elsif chains. C03 passed this strict-wire-only input/check and explicitly left assignment feature membership unprojected. It does not authorize combined assignment-plus-elsif Pin selector use or establish Pin parity for that combination.

Additional C03-bound checker and mixed-wire hashes:

| Path | SHA-256 |
| --- | --- |
| `spec/frontend/check_source_span_assignment_rhs_if_projection.py` | `af54341ea859053bb13689c5018bba456dcae537133d8d34f70e0aedc2d777a0` |
| `tools/candidate/source_closure_candidate_tree/elsif_chain_validation.py` | `aa3553d785d36e931de32661db2ac4b943a856da28b34587445414ecad86f3d7` |
| `spec/frontend/fixtures/parser_source_span_assignment_rhs_if/mixed_with_elsif.cr` | `9f227fe40f3b5c8915554cbba61e6a180826c438d8e7a8528a940950fa9980f1` |

C03-bound Python integration hashes:

| Path | SHA-256 |
| --- | --- |
| `tools/candidate/source_span_pin_normalizer.py` | `564d9baebb1090f6038e5b8da922e5305fec3ed78cba1e392b856e934327a458` |
| `tools/candidate/compare_parser_slice.py` | `78c4b6a910f8492ab1b0e5086c9178b8fa3181c1f3be6140ee2d3a212ddbaeb2` |
| `tools/candidate/source_closure_candidate_tree/assignment_rhs_if_validation.py` | `270ce32c8df6aefd5654cd64803d9a27439ecf891efb8e7d5fd55326f25ac194` |
| `tools/candidate/source_span_assignment_rhs_if_projection.py` | `6a09dd744fe6002e203dc785ddf0d4e262d21af2263dfd744b81f6819203eb75` |

### Test source and fixtures

- `spec/frontend/assignment_rhs_if_spec.cr` — parser positives/negatives, exact AST shape/spans, initialization state, resource boundaries, and unchanged statement-control/assignment controls; included in focused-05.
- `spec/frontend/assignment_rhs_if_ownership_spec.cr` — source-owned immutable tree members and adversarial structural changes; included in focused-05.
- The existing 206-byte nested ClassDef source and ModuleDef source back the two retained immutable full-AST Pin captures. Pin `end_location` is inclusive: the baseline outer If source range is `[96,185)`, with outer `end` bytes `[182,185)`. Keep both captures unchanged.
- A projection selector never changes source admission. Default, legacy, nominal-if-else, and statement If/elsif selections remain unchanged.

## Regression matrix and admitted discriminators

The integrated result covers the tested positives, controls, strict-wire mutations, selector refusals, and the existing elsif Pin fixtures summarized in the SDD and evidence packet. The matrix below remains the contract boundary; it is not a claim of full-language or whole-corpus coverage.

| Class | Smallest required case | Expected signal |
| --- | --- | --- |
| Positive parser | Direct-self ClassDef and ModuleDef methods; one value-If; explicit else; one ordinary expression per arm, including parenthesized condition and arm expressions | `Complete`, exact `Assign[Var, If]`, correct half-open spans and authored end ownership. |
| Positive nesting | Nested explicit-else If is the entire then or else expression | Complete tree; each If has its own source end; existing nesting/node/depth budgets are charged. |
| Positive body positions | Assignment is the singleton MethodBody child and a direct child of its parser-created `Expressions` group | Both owned; a nested expression/statement group is not treated as transparent. |
| Binding guard | Target is read from one of its own arms before the RHS finishes | Existing `SelfInitialization`; no tree/root. |
| Grammar refusal | Missing/implicit else, `elsif`, `unless`, postfix-control syntax as a prefix RHS, empty/multiple arm values, arbitrary keyword arm | Existing Unsupported/Rejected policy; no partial tree. |
| Existing postfix compatibility | `value = flag if flag` and `value = flag unless flag` | Preserve the ordinary postfix assignment-RHS route; parse completes, each control has no authored `end`, and neither is an `assignment_rhs_if_member?`. |
| Legacy generic compatibility | Root or typed-`FunctionDef` assignments with explicit nonempty generic If branches; multi-statement/assignment arms, nested controls, and supported RHS wrappers such as `... end + 1` | Preserve forms already accepted by the generic parser; source/tree checks authenticate the actual owner and full If span, while `assignment_rhs_if_member?` remains false. The root suffix form `... end if true` remains Unsupported at the existing same-line boundary. Do not use this lane to admit source authored in a nominal method or callback. |
| Condition refusal | `local = if condition = value ...` | Refuse; method-if/case assignment-condition support is not imported. |
| Feature grant boundary | Receiver-free method, `FunDef`, argument/default, call argument, control/Case/callback body, or nested expression position | No feature capability or membership; preserve the old parser's existing result. Root and typed-`FunctionDef` generic compatibility are covered separately above and are not feature members. |
| Source-owner laundering | Re-root a source-authentic nominal/callback assignment under a generic root candidate, or attach an assignment directly in an If condition/Call argument slot | Immutable source/owner validation rejects; an allowed ancestor kind alone is not sufficient. |
| Capability escape | Reuse a grant on a second assignment, different RHS byte, method-if condition, Case subject, or nested parser continuation | Refused; one-shot origin mismatch/consumption. |
| Tree forgery | Remove/retag If, swap Assign slots, alter target, borrow nested/outer/method else/end, relink or detach/rebase | Exact source/shape/owner validation rejects after local topology checks. |
| Wire omission | Keep source, delete or retag RHS If in a coherent reachable envelope, with selector both present and absent | Unconditional strict-v4 source guard rejects; selector is not authority. |
| Lexical controls | Decoy `if`/`else`/`end` in accepted strings/comments and ordinary non-family source | No false source family; existing parser/projection behavior remains. |
| Regression controls | Existing assignment, Case26, statement If/elsif, default/legacy, nominal-if-else, and same-line postfix assignment controls | Existing results unchanged; prefix RHS membership remains distinct from generic compatibility and postfix layouts. |
| Budgets | Exact node/depth maxima and one-below controls with nested value-If | Existing limit outcomes; failures publish no partial tree. |

## Commands and Definition of Done

The historical pre-change baseline command is recorded in the SDD; do not invoke it again. Focused-05 has already run the scoped format check and the two Crystal specs in package `/private/tmp/adamas-v2-assignment-rhs-if-focused-crystal-20261010-05`; result SHA-256 is `17ff3687ad75d0923697fa51c2c3444171ca0b11bd6c40a6bedf94d88e9dfa9f`, with `24 examples, 0 failures, 0 errors`. Root raw-audited the result. This focused result does not substitute for C03 or establish full regression by itself.

The exact focused Crystal command used by that bounded package was:

```sh
/Users/sergey/Projects/Adamas/adamas_v2/.cache/oracle/crystal-73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/source/.build/crystal spec \
  spec/frontend/assignment_rhs_if_spec.cr \
  spec/frontend/assignment_rhs_if_ownership_spec.cr
```

The focused-05 package ran `crystal tool format --check` on the scoped source/spec roster below and recorded exit 0. Recheck this roster if its inputs change. C03 passed the dynamically enumerated 124-file public roster with 1,593 examples, 0 failures, 0 errors, and 0 pending; this is not the upstream Crystal/stdlib suite.

```sh
/Users/sergey/Projects/Adamas/adamas_v2/.cache/oracle/crystal-73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/source/.build/crystal tool format --check \
  /Users/sergey/Projects/Adamas/adamas_v2/src/adamas_v2.cr \
  /Users/sergey/Projects/Adamas/adamas_v2/src/adamas_v2/frontend/parser_types.cr \
  /Users/sergey/Projects/Adamas/adamas_v2/src/adamas_v2/frontend/parse_session.cr \
  /Users/sergey/Projects/Adamas/adamas_v2/src/adamas_v2/frontend/method_parser.cr \
  /Users/sergey/Projects/Adamas/adamas_v2/src/adamas_v2/frontend/parser.cr \
  /Users/sergey/Projects/Adamas/adamas_v2/src/adamas_v2/frontend/assignment_rhs_if_expression_parser.cr \
  /Users/sergey/Projects/Adamas/adamas_v2/src/adamas_v2/frontend/assignment_rhs_if_source_index.cr \
  /Users/sergey/Projects/Adamas/adamas_v2/src/adamas_v2/frontend/assignment_rhs_if_owner_validator.cr \
  /Users/sergey/Projects/Adamas/adamas_v2/src/adamas_v2/frontend/syntax_tree.cr \
  /Users/sergey/Projects/Adamas/adamas_v2/src/adamas_v2/frontend/syntax_tree_validator.cr \
  /Users/sergey/Projects/Adamas/adamas_v2/spec/frontend/assignment_rhs_if_spec.cr \
  /Users/sergey/Projects/Adamas/adamas_v2/spec/frontend/assignment_rhs_if_ownership_spec.cr
```

If code review adds another Crystal source or spec file, update the roster in the reviewed wrapper before execution. Do not format the repository broadly.

The checker accepts `--candidate-output-root PATH` and `--output-dir PATH`; `--pin-capture-root PATH` defaults to `spec/frontend/fixtures/parser_source_span_full_file`. Optional control inputs are `--postfix-source`, `--postfix-candidate-wire`, `--legacy-root-source`, and `--legacy-root-candidate-wire`. C03 used base commit `befc53960c72b8d2a8629fcbac15b04499aa03d2`, binding 3,191 input rows to canonical SHA-256 `39e618a6019f7b797336a68da4bec3a3ad62632fe8e95e5b9c913f9ce1da831e`; root verified stable inputs and complete uncapped, untimed-out streams with no child process-group leak. The retained Pin fixtures were not recaptured. The base commit alone does not contain the feature; do not replay this historical C03 run as a substitute for refreshed evidence after a bound code, fixture, toolchain, or test input changes.

C03 met the bounded DoD: both direct-self nominal owner kinds matched the immutable complete Pin ASTs; strict-wire omission/relabeling refused without selector dependency, including the mixed wire-only control; selector presence/refusal and legacy postfix/root controls passed; the old-elsif five-fixture comparison passed; and the dynamically enumerated public Adamas v2 spec roster passed. Separately, Focused-05 passed the scoped format check and focused parser/ownership specs. Root independently audited all five C03 raw streams, the 3,191-row stable input snapshot, and the complete 124-spec argv roster. The 37-to-41 `coverage_sources` binding refresh leaves every non-binding field, domain, and cap unchanged. This is not the upstream Crystal compiler/stdlib suite. No Decimal full-file admission, whole-source completion, typechecking, HIR/native/runtime, or S1 claim follows.

## Risk and rollback

Risk tier is CAUTION: parser control flow, method-owner capability, source geometry, and candidate omission behavior all change together. Strongest likely failure is an overly broad one-shot grant leaking into a condition or nested owner, followed by source/tree arm-end mismatch or target initialization being closed too early. The direct-slot grant, exact owner seal, source-derived spans, and adversarial tests are the guard.

Rollback the assignment-RHS-If parser/capability, source index and owner validator, SyntaxTree seal member, v4 helper/adapter/selector bindings, fixtures, and tests as one feature. Preserve existing local assignment logic, general expression parsing, statement If/elsif, Case policies, current v4 keys/domains/caps, and scalar lowering. Do not widen this slice if the required source grammar cannot be reconciled within these owners; revise the design first.

The priority signal decays on a fresh source census, a changed DecimalInt64 source key/first issue, changed Pin or candidate binaries, fixture changes, or any relevant source closure change. Re-run a fresh reviewed census/comparison before using this SDD to select a later implementation frontier. The feature's syntax-only result does not close the larger S0→S1→S2→S3 objective.
