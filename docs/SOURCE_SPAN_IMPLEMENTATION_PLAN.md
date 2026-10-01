# SourceSpan whole-unit syntax: implementation record

**Status: VERIFIED at the bounded syntax and normalized-AST scope in the [evidence packet](../.landmark/evidence/source-span-syntax.json).** This records completed work; it does not admit general Crystal grammar, semantic/type completeness, compiler output, LSP authority, or an S1/S2/S3 stage. The umbrella target remains full Crystal 1.21.1 language and standard-library compatibility.

## Target and bounded contract

The input is the unchanged `src/adamas_v2/frontend/source_span.cr` (1,299 bytes, SHA-256 `b3f51e35521a268f9e0c4266450dd2bc33bd6067b936e9a05761ad6093d923ad`). The pre-edit exact-source behavioral RED, replayed against unchanged candidate source and a frozen spec, expected `Complete` but received `Unsupported`: `/private/tmp/adamas-v2-source-unit-root/root-source-span-pre-edit-red-result.json` (SHA-256 `e3fc170482917084bae798e2823cb747d6eb9a1e71821b3c2eec725ba14577ce`), log SHA-256 `ceb681709db7d3fba0f0dbe2490489d74a3a3831df10dcfe7a318ad8768f5ddb`. This RED establishes the whole-unit status gap only; full field/edge/location comparison was added and measured by the final differential.

The [syntax SDD](SOURCE_SPAN_SYNTAX_SDD.md) defines the admitted grammar and fail-closed boundary. The pinned oracle is Crystal 1.21.1 commit `73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef`, canonical S0 binary SHA-256 `5f590888d9d47b135afb1c3947c143b29ba3c10f89baabd6596bf215e1e44b88`. The exact source revision, parser helpers, fixture, adapter, comparator, scripts, and both toolchain manifests are bound by the before/after freeze records in the evidence packet; no code/spec/tool/fixture input changed during root acceptance.

## Implemented ownership and scope

The parser keeps whole-file eager lexing and publishes a tree only after complete-source finalization. Immutable typed syntax payloads describe integer kind and new method/member/expression/control forms; `ParserRun` owns recursive dispatch and `ParseSession` owns per-parse state and budgets. Narrow helpers divide nominal members, method headers/bodies, expressions, and control flow. The raw byte ledger remains gapless and source-owned. Projection accounts for every candidate reference, explicitly collapses helper nodes, and records the two pin-rewrite assignments derived from `@ivar` shorthand in an origin sidecar. The validated full-tree nominal inventory still contains only the explicit module and class; the `SourceRevisionId` annotation remains unresolved and `TypeContextUnknown`.

Production paths in this increment are `src/adamas_v2.cr`; `src/adamas_v2/frontend/{lex_item,lexer,nominal_declaration_parser,parse_session,parser,parser_types,syntax_node,control_flow_parser,expression_parser,method_parser,nominal_member_parser,source_span_syntax_payloads}.cr`; `src/adamas_v2/native/scalar_lowering.cr`; the focused lexer/parser/native/inventory specs; the exact SourceSpan fixture; and `tools/candidate/{compare_parser_slice.py,parser_slice_projection.cr,source_span_candidate_wire.cr,source_span_pin_normalizer.py}`. The full file list and per-file hashes are in the evidence packet. No grammar change was made to the target source file.

Only two rows in the frozen nominal-declaration profile intentionally advance from Unsupported to Complete with normalized pin AST comparison: `instance_variable_type_declaration` and `method_in_nominal_body`. Other rows and the core, function, and source-unit profiles retain their recorded outcomes. The SourceSpan profile compares the full 125-node normalized Crystal tree (fields, ordered edges, and locations); it is not a count-only or prefix comparison. It observes 147 candidate references and two provenance-linked shorthand derivations. The candidate's separate native boundary rejects whole-source, method/type-bearing, and HexUInt8 cases without output artifacts; existing Int32/Bool behavior remains covered by preservation tests.

## Reproduction commands and observed DoD

Use the pinned binary from `tools/oracle/oracle-manifest.json`, the repository candidate modules, private caches, and the bounded runner. The decisive projection invocation is:

```sh
python3 tools/candidate/compare_parser_slice.py \
  --fixture spec/frontend/fixtures/parser_source_span.json \
  --candidate tools/candidate/source_span_candidate_wire.cr \
  --crystal .cache/oracle/crystal-73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/source/.build/crystal \
  --profile source-span
```

It passed 125 normalized pin nodes, accounted 147 candidate references, and checked two derived shorthand assignments (actual exit 0). The unchanged preservation profiles passed: core 158 rows/117 ASTs; functions 17/13; nominal declarations 28/14; source-unit 24/12. The nominal result contains 14 oracle comparisons, 9 valid-but-unsupported rows, and 5 rejected rows. Only the two named rows above differ from the predecessor status.

The full repository suite passed 163 examples, zero failures/errors/pending, in 51.957 seconds under canonical S0 with a 240-second and 1 MiB cap. The 24-path formatter check and `git diff --check` passed. Root independently froze and replayed the 77-file candidate closure plus pinned compiler/parser/AST/lexer inputs; all source hashes were identical before and after. Exact commands, result-record/log hashes, output bounds, and input-freeze hashes are recorded in the packet.

Focused falsifiers also passed for raw-ledger reconstruction, UTF-8 endpoint ownership, reference accounting, shifted-source origins, projection sensitivity to semantic mutation, method/parameter boundaries, old scalar conditional preservation, and native fail-closed behavior. The typed HexUInt8 guard was added only after a normal-parser/lowerer probe showed the kind otherwise reached Int32 validation and failed late. The complete SourceSpan syntax tree remains outside the existing ScalarIR feature subset.

## Residual boundary and rollback

This result is syntax and projection evidence. It establishes no type resolution, getter/macro expansion, method execution, general semantic analysis, code generation, linking, runtime behavior, LSP/editor authority, performance, full compiler/stdlib parsing, or bootstrap stage. The separate exact `source_revision.cr` diagnostic remains lexer `UnsupportedSyntax [227,2628)` and parser `Unsupported` on the same revision, with no tree/root and `prefix_acceptance_inferred=false`; it does not prove any earlier prefix was accepted. Its current result is linked in the packet.

The next parser task is a behavior-neutral extraction of the large `SyntaxTree` family-shape validators, preserving public API, diagnostics, budgets, and all admitted profiles. Only after that extraction should the next grammar contract address `source_revision.cr` / class-variable and source-revision forms. Keep the full compatibility goal unchanged; refresh the source/require inventory and pinned differentials for each later boundary. If AST projection, raw coverage, ownership, fail-closed classification, or any preserved profile regresses, roll back this coherent syntax slice without weakening its guards or raising parse budgets.
