# Receiver-brace postfix-control implementation plan and verification record

**Implementation status: VERIFIED within the bounded parser, immutable-tree ownership, projection, strict-v4 transport, and native-refusal scope.** The full Adamas v2 public Crystal-language spec roster passed; this is not the upstream Crystal compiler or stdlib suite. Runtime block execution, S1/bootstrap progress, whole-source closure, and general compatibility remain unclaimed. **Document status: post-run specification rewrite.** The prior test-time document bodies were not recoverable byte-for-byte in the bounded trace attempt; their hashes are retained for lineage below.

## Objective and completion boundary

Admit a receiver-call brace block only when it is the complete condition after postfix `if` or `unless` in the existing nominal MethodBody statement corridor. Bind the authored source, callback tree, owner edges, projection, and wire representation; preserve the old assignment-brace and `do/end` policies; make native scalar lowering refuse the sealed family before recursion.

The implementation and attempt-03 DoD are complete for that boundary. This plan records the exact module responsibilities, adversarial matrix, historical command, results, and refresh procedure. It does not authorize grammar expansion. The assignment-RHS If at the old DecimalInt64 stop is a separate future decision after fresh census.

## Module ownership and integration seams

### Crystal parser, immutable tree, and native boundary

| Path | Responsibility |
| --- | --- |
| `src/adamas_v2.cr` | Require the new parser, byte source index, body validator, and final owner validator as focused modules. |
| `src/adamas_v2/frontend/expression_parser.cr` | Parse the existing condition expression, dispatch to `ReceiverBracePostfixControlParser`, then retain the existing `do/end` fallback. Assignment-RHS brace parsing remains delegated separately. |
| `src/adamas_v2/frontend/receiver_brace_postfix_control_parser.cr` | Admit only a direct `CallForm::Receiver` with one receiver child, only in a MethodBody context where call blocks are allowed and no callback scope is active. Parse a one-simple-parameter brace and same-line body; append Block and CallWithBlock in the existing AST shape. |
| `src/adamas_v2/frontend/receiver_brace_postfix_control_source_index.cr` | Derive postfix keyword and callback geometry from source bytes alone: keyword, condition, receiver/name, opening/matched closing brace, header, parameter, and trimmed body ranges. Skip comments and quoted strings/chars; avoid method/scope/suffix keyword lookalikes. |
| `src/adamas_v2/frontend/receiver_brace_postfix_control_body_validator.cr` | Share the exact ordinary-Call or ordered `And(>=, <=)` body predicate between parser and owner. Bound traversal defensively and refuse nested Block/CallWithBlock descendants. Callback context plus the existing ShorthandBlock owner excludes receiver shorthand; the Python source-wire guard also rejects ShorthandBlock descendants. |
| `src/adamas_v2/frontend/receiver_brace_postfix_control_owner_validator.cr` | After earlier validators succeed, reconcile every provisional source fact to one exact control/wrapper/block subtree, source-bind Call/Var spellings and HexUInt8 operands, prove nominal MethodBody ancestry, then return derived sealed member refs. |
| `src/adamas_v2/frontend/syntax_node_expression_validator.cr` | Preserve generic node-shape contracts and dispatch the narrowly supported postfix-control shape without broadening ordinary Block or CallWithBlock grammar. |
| `src/adamas_v2/frontend/syntax_tree_validator.cr` | Validate all refs and metadata spans before any byte read; run containment, single-parent topology, reachability, shapes, and existing owner validators; run If-chain ownership before the final receiver-brace seal. Defer the old brace-owner check only for the exact postfix Receiver condition shape. |
| `src/adamas_v2/frontend/parenthesized_brace_call_block_owner_validator.cr` | Keep the old ParenthesizedDirect assignment-RHS owner and independent single-Call body restriction. It does not consume the new postfix control grant. |
| `src/adamas_v2/frontend/syntax_tree.cr` | Retain only validator-derived control/CallWithBlock/Block refs and expose a read-only `receiver_brace_postfix_control_member?` query. |
| `src/adamas_v2/native/scalar_lowering.cr` | Refuse selected sealed controls and their supported condition members with `UnsupportedSyntax` before condition or arm recursion; compilation fails without publishing an output artifact. |

`SyntaxTreeValidator.validate!` establishes every candidate span before constructing source indexes (`syntax_tree_validator.cr:26-40`). It then proves arena topology and reachability and runs the general shape and owner checks. The receiver-brace owner receives the successful If-chain member set and runs last (`:128-146`). The new source facts are provisional until this final seal. CallWithBlock's existing owner validator defers only an exact direct Receiver child of postfix If/Unless (`:149-230`); the parenthesized assignment owner remains on its old path.

### Candidate source closure and projection

| Path | Responsibility |
| --- | --- |
| `tools/candidate/source_closure_candidate_tree/receiver_brace_control_validation.py` | Unconditional byte-first source-family discovery, candidate tree reconciliation, exact callback geometry, Call/Var source binding, owner route, and omission/retagging refusal. |
| `tools/candidate/source_closure_candidate_tree/wire.py` | Invoke `validate_receiver_brace_control_wire(nodes, child_slots, spans, source_bytes)` unconditionally with the other family guards. No selector is needed for the omission check. |
| `tools/candidate/source_span_block_projection.py` | Project the selected full Block AST under the declared selector. |
| `tools/candidate/source_span_block_parameter_projection.py` | Project the one Block parameter under the declared parameter selector. |
| `tools/candidate/source_span_pin_normalizer.py` | Normalize the selected Pin full-AST tuple for strict comparison. |
| `tools/candidate/source_closure_candidate_schema.py`, `tools/candidate/source_closure_candidate_schema_v4.json` | Bind the new helper/source paths in v4 coverage sources without adding wire keys or changing closed domains/caps. |
| `spec/frontend/check_receiver_brace_postfix_control_wire.py` | Run the retained Pin/candidate comparisons and strict-wire adversarial inputs. |

The selector is explicit and orthogonal to source discovery: `profile=source-span`, `def_field_schema=call-block-full-ast-v1`, `ast_field_schema=generic-types-v2`, `block_parameter_schema=call-block-params-v1`, and `block_ast_schema=source-span-full-ast-block-v1`. All three retained full-file captures and comparisons use `Crystal::ClassDef` roots and compare the selected full AST plus Block parameter metadata. The v4 document has 9 top-level keys, 6 enum domains, and 37 `coverage_sources`. v1-v3 bytes are unchanged; v4 non-coverage keys, domains, profiles, and caps are unchanged. The coverage-source roster itself is refreshed to bind the new helper.

## Adversarial verification matrix

| Risk | Discriminator and expected result | Retained coverage |
| --- | --- | --- |
| Wrong AST topology or source span could be accepted as a postfix condition | Mutate condition/wrapper/block slots, receiver, parameter, or spans; rebase a detached but otherwise locally authentic tree. The final owner rejects it. | `spec/frontend/receiver_brace_postfix_control_ownership_spec.cr`; checker mutation corpus. |
| A changed Var name could retain a valid source span | Mutate only receiver Var or ordinary body Var name and retain its original span. The immutable owner rejects both with `postfix receiver brace Call/Var subtree differs from source-authenticated geometry`. | Focused owner RED/GREEN receipts below; strict-v4 source-name mutants. |
| The source grant could escape the nominal MethodBody corridor | Rehome an otherwise authentic control outside the method or beneath an outer callback; validate a forged nested receiver `do/end` descendant. The owner rejects detached/outer-callback routes; body validation rejects nested callbacks. | Ownership spec plus separate nested-do owner receipt. |
| Parenthesized assignment brace could borrow the new And allowance | Put the same `>= && <=` body under the old assignment RHS `ParenthesizedDirect` route. It remains Unsupported with `brace call block body must be one Call expression`. | Parser spec and old assignment/do-end preservation spec. |
| A source family could disappear by deleting or retagging candidate nodes | Run unconditional source-first wire validation against authored source with missing/retagged/moved candidate family, wrong spans/edges, or unsupported selector. It rejects before accepting a caller-controlled omission. | 49 public negative artifacts; 22-node synthetic shorthand negative reported separately. |
| Scanner could mistake unrelated braces or keywords for this family | Exercise strings with `}`, comments, hash/collection/Proc/ordinary brace sources, receiver/member/scope names, suffixed identifiers, and repeated lexical decoys. Only the authored postfix condition with matching receiver call/header is discovered. | Quoted-close parser positive; six unique scanner decoys repeated three times; checker corpus. |
| And predicate could silently become arbitrary expression support | Require exactly two ordered operator Calls, exact parameter spelling on each left Var, and admitted HexUInt8 payloads on the right. Wrong binding, wrong operator/order, decimal literal, or extra arm refuses. | Parser positives and negative cases; immutable owner/source-wire checks. |
| Native lowering could execute an unimplemented callback or publish partial output | Select If/Unless, CallWithBlock, and Block roots; require `UnsupportedSyntax` at the selected span. Then attempt native compilation and verify no output/temp artifact appears. | `spec/native/receiver_brace_postfix_control_refusal_spec.cr`. |
| Existing feature contracts could drift | Run If-chain, Case26, old assignment-brace/`do/end`, v1-v3, full-AST capture, and other listed regression steps. | Integrated attempt 03; Case26 11/13/2 unchanged. |

The Var-name regression's retained pre-fix record is `/private/tmp/adamas-v2-postfix-brace-var-source-red-20261010-01/record.json`, SHA-256 `82bf74b6fef880ad93fadbc1d20390b798da226bc4bba38960a7b4107fbcf6b2` (7 examples, 2 expected failures). The post-fix focused record is `/private/tmp/adamas-v2-postfix-brace-var-source-green-20261010-01/focused-final/record.json`, SHA-256 `5068056398a2ef68b756b774ae008d4d44554fa418ec3b244d67228198ed7354` (7 examples, 0 failures); its 14-path format record is `/private/tmp/adamas-v2-postfix-brace-var-source-green-20261010-01/format-check-final/record.json`, SHA-256 `ceb37ef637d5380b606d416b7a2e516be6811c7bb41843c5c55c03c09be4330d`.

The nested-do forged-owner focused green receipt is `/private/tmp/adamas-v2-postfix-owner-nested-do-20261010-01/nested_callback_owner_receipt.json`, SHA-256 `a1f43102c3dda7877f86635293266a6e343c683074f6187114ebd7dc2d3f5baf`; it records 5 examples, 0 failures, and source SHA-256 `d36dbd62a585ed1e54213f07a00f38f3497561461f5f0862a0a1688315660a72`. The corresponding pre-fix 5-example/1-failure result was observed but its raw streams were not retained. An earlier malformed construction was inconclusive and is not counted as a RED.

## Definition of Done and observed result

The bounded gate command that was actually executed was:

```sh
/opt/homebrew/Caskroom/miniconda/base/bin/python3.12 -I -B -S \
  /private/tmp/adamas-v2-receiver-brace-integrated-review-20261010-01/run_integrated_03.py
```

It ran from `/Users/sergey/Projects/Adamas/adamas_v2`. The immutable input snapshot was SHA-256 `8620a951f24ebc1018a9e36a98deb1ad815ade2d16285c915f602ed5a5a9dbfd`, with 2,859 inputs, stable source state, and stable status/HEAD. The record is `/private/tmp/adamas-v2-receiver-brace-integrated-review-20261010-01/execution-03/record.json`, SHA-256 `9d4f90c511c5592c0f863b0c64ac8e5ec5d39558b5cde3705813043baf13d5e6`; it reports 18/18 gates passed. Root's independent ROBUST review is `/private/tmp/adamas-v2-receiver-brace-postfix-root-review-20261010-01.json`, SHA-256 `e23ed14061ab75a9390f298634a9f667e775f63c72c53edb55122eb5b2c7a14f`.

The 18 executed steps were:

1. `changed-crystal-format` — Crystal `tool format --check` over the exact 14 implementation/spec paths below.
2. `elsif-focused-specs` — 29 examples, no failures/errors/pending.
3. `receiver-brace-focused-specs` — 20 examples, no failures/errors/pending.
4. `five-pin-full-ast-projection-and-strict-wire` — retained If/elsif projection and strict-wire controls.
5. `receiver-brace-unless-candidate-wire`.
6. `receiver-brace-if-candidate-wire`.
7. `receiver-brace-decimal-candidate-wire`.
8. `receiver-brace-pin-projection-and-strict-wire` — 3 source/Pin pairs, 69 Pin nodes and 93 candidate refs; 49 public negatives, 3 valid baselines, a separate 22-node shorthand negative, and 18 scanner-decoy checks.
9. `current-v4-synthetic-run-reader-controls` — caller-bound transport controls, not verifier-produced corpus provenance.
10. `case-control-preservation-spec` — Case26 status matrix remained 11 Complete / 13 Unsupported / 2 Rejected.
11. `old-parenthesized-direct-brace-and-do-end-preservation-spec`.
12. `legacy-v1-v3-closure-controls` — v1-v3 bytes unchanged.
13. `unary-not-projection-regression`.
14. `method-while-projection-regression`.
15. `break-next-projection-regression`.
16. `floor-division-projection-regression`.
17. `full-ast-capture-contract`.
18. `full-crystal-spec` — the full Adamas v2 public Crystal-language spec roster: 1,569 examples, zero failures/errors/pending, using pinned Crystal. This is not an upstream compiler or stdlib test run.

The exact 14-path formatter roster in step 01 was:

```sh
/Users/sergey/Projects/Adamas/adamas_v2/.cache/oracle/crystal-73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/source/.build/crystal tool format --check \
  /Users/sergey/Projects/Adamas/adamas_v2/src/adamas_v2.cr \
  /Users/sergey/Projects/Adamas/adamas_v2/src/adamas_v2/frontend/expression_parser.cr \
  /Users/sergey/Projects/Adamas/adamas_v2/src/adamas_v2/frontend/parenthesized_brace_call_block_owner_validator.cr \
  /Users/sergey/Projects/Adamas/adamas_v2/src/adamas_v2/frontend/receiver_brace_postfix_control_body_validator.cr \
  /Users/sergey/Projects/Adamas/adamas_v2/src/adamas_v2/frontend/receiver_brace_postfix_control_owner_validator.cr \
  /Users/sergey/Projects/Adamas/adamas_v2/src/adamas_v2/frontend/receiver_brace_postfix_control_parser.cr \
  /Users/sergey/Projects/Adamas/adamas_v2/src/adamas_v2/frontend/receiver_brace_postfix_control_source_index.cr \
  /Users/sergey/Projects/Adamas/adamas_v2/src/adamas_v2/frontend/syntax_node_expression_validator.cr \
  /Users/sergey/Projects/Adamas/adamas_v2/src/adamas_v2/frontend/syntax_tree.cr \
  /Users/sergey/Projects/Adamas/adamas_v2/src/adamas_v2/frontend/syntax_tree_validator.cr \
  /Users/sergey/Projects/Adamas/adamas_v2/src/adamas_v2/native/scalar_lowering.cr \
  /Users/sergey/Projects/Adamas/adamas_v2/spec/frontend/receiver_brace_postfix_control_spec.cr \
  /Users/sergey/Projects/Adamas/adamas_v2/spec/frontend/receiver_brace_postfix_control_ownership_spec.cr \
  /Users/sergey/Projects/Adamas/adamas_v2/spec/native/receiver_brace_postfix_control_refusal_spec.cr
```

The recorded focused commands were `crystal spec spec/frontend/elsif_chain_spec.cr spec/frontend/elsif_chain_ownership_spec.cr spec/native/elsif_chain_refusal_spec.cr` and `crystal spec spec/frontend/receiver_brace_postfix_control_spec.cr spec/frontend/receiver_brace_postfix_control_ownership_spec.cr spec/native/receiver_brace_postfix_control_refusal_spec.cr`, using the pinned Crystal binary and isolated environment in the wrapper. The full-roster command was pinned Crystal `spec` with no path restriction.

## Fixtures, attempts, and document lineage

The three fixture sources are:

| Source | Bytes | Source SHA-256 | Retained Pin JSON SHA-256 |
| --- | ---: | --- | --- |
| `spec/frontend/fixtures/parser_source_span_full_file/receiver_brace_postfix_unless.cr` | 147 | `4a9848d1e537d29337a5591e862150c705cb6cfdb0803d2f3c9ae0dda13cc100` | `a6c442f480ce21f9f95b0f134478091bbd065f96f352b4f7c4093b5000a4ac62` |
| `spec/frontend/fixtures/parser_source_span_full_file/receiver_brace_postfix_if.cr` | 139 | `3a48960a7a62919730b56d3a37684dbd4891ff9133bb926e3332800e70b649e8` | `a4f7b0c107e7e1cbe79a54a14eb4ff148b345c456f8207f36bd9192bf6df6745` |
| `spec/frontend/fixtures/parser_source_span_full_file/receiver_brace_decimal_i64_inspect.cr` | 362 | `5257d0378d656917a564e554cc17761d2919fe924f38de59b5dc029fefcee315` | `ac416a53777c6c76d914d857f01b7106f676a3365fcce76d320d4d7cf054f3ef` |

The Pin JSON files reuse previously successful source-bound captures. Capture labels 80–82 were reservations and were not executed. Do not present them as new capture runs.

Two earlier integrated attempts are retained as superseded failures: execution 01, SHA-256 `f288420e9cb06f4eb7683ea315810132a260f35b370417e6d2dfde82940a774f`, stopped on the missing projection forwarder for `receiver_brace_fact`; execution 02, SHA-256 `1823819ce294eea7c7f250d86d28e289e75f1305f72196bf67a2fe34c7960cd9`, stopped because the candidate wire envelope lacked `source`. Neither is a passing gate; execution 03 is the verified result.

The execution-03 input snapshot retains the test-time SDD hash `9531b4cec10f98f92431b87b4175835a36fe1cbbd2328fe48bb323e8ff85dfc0` and plan hash `00772371225bad0272e8acc9e9be03732f9cc2821965b649be0711c52be5d3a3`. The bounded recovery did not recover their exact bodies. The current SDD/plan are post-run specification rewrites, and their new bytes were not part of execution 03. Root independently verified after the close that all 1,041 executable/source/test/tool inputs remained byte-identical. The evidence index binds the current post-run document hashes separately from the executed input snapshot. The packet remains an evidence index, not proof by itself.

## Risk, rollback, and refresh protocol

**Primary failure mode:** a broad brace exception or a source marker inferred from mutable tree tags could admit an unrelated callback, bypass the legacy assignment owner, or make omitted candidate syntax look absent. The guard check is the byte-first unconditional wire family validator plus exact immutable owner validation. The cross-lane assignment-And negative, lexical-decoy set, omitted/retagged source mutations, and source-preserving Var-name mutants attack this risk directly.

**Rollback unit:** parser collaborator, source index, body/owner validators, syntax-tree sealing/dispatch, candidate source-first helper, projection/source-binding updates, fixtures, and the three focused specs. If a false-positive brace family, invalid owner route, assignment-policy bypass, selector-dependent omission, or native artifact publication is observed, keep the feature fail-closed and revert or narrow this cohesive slice; do not relax the generic lexer, CallWithBlock validator, or assignment owner to rescue a test.

**Refresh after any bound input changes:**

1. Create a new exclusive private run package and a new unused execution directory. Execution 03 and its child-output path are consumed and must not be overwritten. Keep prior records immutable.
2. Freeze the current source revision, repo status, tool/compiler identity, fixture bytes, current schemas, selectors, and the full set of live path/hash inputs. Recompute a new snapshot; do not reuse the 2,859-input snapshot or claim current inputs equal it.
3. Bind new fixture and Pin artifacts to exact source bytes, root kind, offsets, selected AST tuple, and compiler identity. If a capture is run, reserve a new unique label; labels 80–82 remain unused. If an old Pin capture is reused, state that explicitly and bind its recorded source hash.
4. Run the focused parser/owner/native tests, format check, candidate source-first/strict-wire checks, selected Pin projection comparisons, legacy assignment and `do/end` controls, v1-v3 and Case26 preservation, and the full Adamas v2 public spec roster under the pinned toolchain. Use a bounded wrapper with retained child streams and explicit output/time/input caps.
5. Require stable before/after input hashes, status and HEAD; inspect all records; independently review artifact/schema bindings and adversarial scope before refreshing VERIFIED. A new packet alone does not satisfy review.

Do not select another syntax lane from the old DecimalInt64 `value = if negative` first stop at bytes `[2484,2486)`. That observation belongs to an earlier source snapshot. The next frontier decision requires a fresh clean-HEAD source census and exact source/AST evidence; this feature's run was not that census.

## Decay and current evidence index

The integrated claim decays if a bound source, fixture, checker, projector, schema, selector, compiler, or path-resolution input changes. Refresh the full input crosswalk and bounded gates before reusing it. Root's attempt-03 independent review is ROBUST only for the stated syntax/projection/wire/native-refusal scope; no downstream runtime or bootstrap claim inherits that verdict.

Evidence packet: `.landmark/evidence/receiver-brace-postfix-control.json`. The final implementation gate is record SHA-256 `9d4f90c511c5592c0f863b0c64ac8e5ec5d39558b5cde3705813043baf13d5e6`; root review SHA-256 `e23ed14061ab75a9390f298634a9f667e775f63c72c53edb55122eb5b2c7a14f`.
