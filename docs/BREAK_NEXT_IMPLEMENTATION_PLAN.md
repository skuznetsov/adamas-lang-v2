# Break/Next implementation record

Status: **VERIFIED within the bounded scope in `BREAK_NEXT_SDD.md`.** The integrated checks ran on reviewed precommit working-tree bytes based on `c3b170128406187081851f038890b7962a7dd79b`, with stable per-gate inputs. This record does not claim a post-commit source census.

## Implemented surfaces

The parser uses explicit transfer grants on existing statement continuations and independently validates the completed source-authentic tree. The grant routes are receiver-free/visibility method statements and their admitted nested body edges, the existing typed direct-self Case-arm path, the typed owner-static `While` body child 1, and measured callback Block-body routes. A bare direct-self method root, a While condition, transfer expression/value positions, and unmeasured callback ancestry remain denied.

A transfer carries the appended `Break`/`Next` kind, standard empty/default unrelated node fields, a half-open keyword-through-value source span, and zero or one ordered expression child. The parser accepts its existing optional-expression subset after horizontal whitespace. Exact Pin full-AST parity is verified for the four measured complete-file fixtures; the projector is not fixture-name gated. Its optional-value guard admits source-authenticated `NumberLiteral` patterns within the existing admitted expression subset. It rejects adjacent-operator and parenthesized transfer forms, whose Pin tree or delimiters differ from the supported candidate form. Current-v4 appends kind ordinals 73/74 while preserving prior v1-v3 mappings.

Native validation covers two valued I64 transfer refusals before optional-value decoding. It does not test execution or establish a loop-target/type semantics rule.

## Ownership by changed surface

- Parser, full-tree ownership, tree shape, and native refusal: `src/adamas_v2.cr`; `src/adamas_v2/frontend/{case_when_ownership_validator,control_flow_parser,expression_parser,loop_transfer_ownership_validator,method_parser,parse_session,parser,syntax_node,syntax_node_expression_validator,syntax_node_shape_validator,syntax_tree_validator}.cr`; `src/adamas_v2/native/scalar_lowering.cr`.
- Frontend/native tests: `spec/frontend/break_next_spec.cr`, `spec/frontend/break_next_keyword_boundary_spec.cr`, `spec/frontend/class_variable_call_block_spec.cr`, and `spec/native/break_next_refusal_spec.cr`.
- Pin projection and strict current-v4 handling: `tools/oracle/source_span_full_ast.cr`; `tools/candidate/source_span_pin_normalizer.py`, `source_span_while_projection.py`, `source_span_break_next_projection.py`, `source_closure_candidate_schema.py`, `source_closure_candidate_schema_v4.json`, `source_closure_candidate_tree/wire.py`, and `source_closure_candidate_tree/loop_transfer_wire.py`; `spec/frontend/check_source_span_break_next_projection.py` and `check_source_closure_candidate_tree.py`.
- Four paired Pin fixtures live under `spec/frontend/fixtures/parser_source_span_full_file/`: `break_next_zero`, `break_next_one`, `break_next_postfix`, and `break_next_callback_not` (`.cr` source and `.json` Pin tree for each).

The transfer projector recomputes ownership from the complete tree and uses object-identity grants only after source, references, and topology validate. It bounds transfer ancestry at 256 and returns typed refusal for over-depth/malformed inputs. It adds no proof field or wire schema variant. The current-v4 kind additions are appended; v1-v3 remain unchanged.

## Verification performed

Root's integrated driver at `/private/tmp/adamas-v2-break-next-root-ast-review-20261010-01/run-02/record.json` passed all five checks, with 273 stable before/after inputs. Run-02 revalidated the helper after removal of one trailing newline byte; run-01 remains historical for the prior helper bytes. Its components include the Break/Next projection checker, legacy Not and While preservation checks, source-span capture, and oracle formatting. The public suite passed 1,497 examples with no failures, errors, or pending examples. The exact format gate covered 17 `.cr` paths.

The Break/Next checker passed four real Pin full-AST pairs (37 nodes), nine transfer-shape/source mutations, eight ownership controls, thirteen direct Pin schema controls, three selector refusals, and three projector grant-cleanup cases. It also exercised two candidate-only positive owner cases; those are not Pin comparisons. The separate current-v4 wire checker passed. Native tests establish only two valued refusal cases at the transfer span before child decoding.

Primary records and hashes are indexed in `.landmark/evidence/break-next-syntax.json`. The SDD and packet separate parser admission from Pin projection and both from native refusal.

## Historical falsifiers and residual work

- The pre-guard ancestry helper accepted depth 200 and leaked `RecursionError` at depth 1,050 (`/private/tmp/adamas-v2-break-next-root-review-20261010-01/deep-ancestry-red-record.json`, SHA-256 `99269245dbca7ac13a89e517be4764134027443758dd0bcd1cb2e66fbbe274a3`). The tested helper now refuses over its 256-level bound with a typed result; this is not a parser-depth claim.
- The pre-bound UInt64 helper exposed a `ValueError` for a 5,001-digit spelling (`/private/tmp/adamas-v2-break-next-root-u64-adversary-20261010-01/record.json`, SHA-256 `9b0173f70656319e1d8a139f1b21c5680cc16200b7e75b9f4892cea57305d215`). The bounded helper control now admits the exact maximum and typed-refuses overflow and the 5,001-digit input (`...-02/record.json`, SHA-256 `1b906c68e021816b4caae9e90f972420a62d0d3cc72d91115dd6f1a535a64118`).
- Earlier checker attempts `rootfix-01` and `verify-02` stopped on checker integration errors, not behavior regressions. They are retained as harness history in the evidence packet; verify-07 and the root integrated driver are the passing records.
- The original nine-case candidate RED was recorded at base commit `1ff9a4804d0d430e7e1f1cc3ae2b7afb2c6464dd` under `/private/tmp/adamas-v2-break-next-red-20261009-03` (record SHA-256 `8a6f0ec3d30de297ee302bc16a493c3c5865646be002574d8ab30e51436b626e`; outcome SHA-256 `c51b027c00ea71bf0fce549eefbea05abf701bb7e98db9528f264ea5e27a9cd7`). It is historical and was not rerun at the verified source state; its streams were decoded/re-encoded, not retained as raw bytes.
- A root-observed direct Pin-validator probe found pre-guard normalizer source `19e519…` accepted a Break/Next selector under all five AST schemas; no standalone RED receipt was retained. The final normalizer (`1109ebf01eda9c194f16ce194227a25cf4ac84cc34f3e40670bed2503c9b45c0`) refuses the four legacy schemas and preserves `generic-types-v2`; this is covered by the integrated checker’s 13 direct Pin-schema controls.

After the feature commit, obtain a fresh census/view/capture/replay before describing a later compiler-source corpus. Semantic target legality, transfer execution, broad expression-value projection, general native lowering, full-source AST parity, full Crystal compatibility, and `S1`/bootstrap remain open. The next useful current-state signal is the post-commit source-corpus chain, not an expansion of the claims above.
