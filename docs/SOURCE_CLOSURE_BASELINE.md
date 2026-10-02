# Bounded source-closure baseline

This records the latest bounded inventory for the literal local production `require` closure rooted at `src/adamas_v2.cr`. It establishes captured membership and bounded Parser/pin classifications, not full-source AST parity or Crystal compatibility. The current receiver-read capture is indexed by the [receiver-read evidence packet](../.landmark/evidence/receiver-ivar-read-syntax.json); the earlier Gate A result remains in its [historical packet](../.landmark/evidence/contextual-cursor-gate-a.json).

## Current receiver-read capture

The fresh guarded run is `receiver-ivar-phase2-20261002`, a dirty candidate worktree based on predecessor HEAD `7631e1ce36d8ad7ea5ce32719a815022a058b07b` with five dirty production-source paths. The literal closure contains 45 members / 455,554 bytes, 49 local edges, and 7 external edges. Closure SHA-256 is `1199e5411fb3a21b6e9c360cf78f17224a3ce81e53f3c5d137d1abaf73806cb1`; the canonical manifest SHA-256 is `b970e4579c453a4a4c4feb097e72a9e86743bb9b45917440157eb59043df9b3c`, and its file SHA-256 is `118c82dafe199e5fa19c45c998c4dd55232eb7e2c0315852467843a38d2a21b0`.

The candidate returned 1 `Complete`, 1 `Rejected`, and 43 `Unsupported` rows; schema-2 phases were 1 `complete` and 44 neutral `parser_result`. The pin accepted all 45. For `source_revision.cr` (2,628 bytes; SHA-256 `76be7bc929b004b8a9c8e3d98c88bc35dd5a3c84da2d3bea8482cd867ab7959f`), the candidate result is `Unsupported/UnsupportedSyntax [502,504)`, with no tree/root; the pin accepts 214 nodes, and full candidate projection remains open. The separate eager-lexer observation remains `UnsupportedSyntax [2594,2628)`; it is not the Parser's selected authority.

The result record is `.cache/oracle/verification/bootstrap-source-inventory/receiver-ivar-phase2-20261002/run/source-closure-result.json` (SHA-256 `f00ed2209d25affa9d0575f5e3813f724b49732d12125e6dc43ee276852f4cdd`). Pin inputs are Crystal 1.21.1 commit `73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef`, tree `730a7bb495489de56f9d9681e2f6fbcf86d64794`, and S0 binary SHA-256 `a8dcc320d058107ee84f8504ce42d87d929e2a31ec7f7e41a08992079aaf4fe6`. Per-file bytes (65,536), total source bytes (524,288), adapter timeout (120 seconds), captured output (1,048,576 bytes), pin kind samples (32), and parser budgets (nesting 128, nodes 100,000, AST depth 256) remain unchanged. This capture records source membership and bounded parser/pin status, not AST parity, full-source support, standard-library closure, or any S0–S3 stage.

## Historical Gate A capture

The fresh guarded run is `run-gate-a-schema2-guarded-20261001-01`, a stable dirty snapshot at HEAD `ec9fcb35bae14aa2380ff186541d1250e880b8ba` with eight dirty frontend source paths. The literal closure contains 44 members / 444,120 bytes, 48 local edges, and 7 external edges across 5 names. Closure SHA-256 is `1de2ce71a01415b4ceb0c4ce2b387540f8bbe50ac4480c5223532fd9e8e990b3`; the canonical manifest SHA-256 is `2971df9934ed028a3a563990d2e2d0bbcad621450aa5a350a8fa0fa12ba5337d`, and the manifest file SHA-256 is `55b77a39c2e95e3a232f6b33c66fe5ac4227a70e36220ece173bbd760838a7e2`.

The candidate returned 1 `Complete`, 3 `Rejected`, and 40 `Unsupported` rows; schema-2 phases were 1 `complete` and 43 neutral `parser_result`. The pin accepted all 44. Candidate-to-pin AST parity and full projection remain open for every row. For `source_revision.cr`, the actual Parser result is `Unsupported/UnsupportedSyntax [366,368)`, with no tree/root and no prefix acceptance inferred. The standalone eager inventory separately observes `Syntax [2594,2628)`; this is not the Parser's selected authority.

## Historical Gate A verification and limits

Gate A's captured gates include 124 focused and 233 full Crystal examples, 11 preserved differential profiles, a passing format check, a 1,100-statement scale probe, byte-identical standalone eager-Lexer projection, and 32 passing schema-2 Python harness tests. The packet records the pre-implementation Parser RED and schema-2 metadata/invalid-encoding REDs separately from successful compiler/parser gates. It also records 36 same-path, byte-identical members versus the adjacent schema-1 capture: standalone eager inventories and pin rows matched, while intentionally changed Parser diagnostic rows were not treated as equality targets.

The reviewed membership ceiling and denominator rose from 40 to 44, and expected local edges from 44 to 48, for the four scanner modules in the earlier cursor increment. Per-source bytes (65,536), total source bytes (524,288), adapter timeout (120 seconds), captured output (1,048,576 bytes), pin kind samples (32), and parser budgets (nesting 128, nodes 100,000, AST depth 256) remain unchanged. No AST budget was relaxed.

The capture is bound to dirty HEAD `ec9fcb35bae14aa2380ff186541d1250e880b8ba`; post-commit manifest-only publication has not been run. The older [source-closure packet](../.landmark/evidence/source-closure-baseline.json) remains unchanged as historical evidence for the earlier cursor snapshot at HEAD `211be4dd1d95207823c4194adfa7a42fc1383f33`; it is not the current Gate A result. The earlier 40-member baseline is also historical lineage.

## Reproduction

From a checkout containing the intended source snapshot and verified pinned oracle, use a new ignored output directory:

```sh
python3 scripts/prepare_oracle.py --verify
RUN_DIR=.cache/oracle/verification/bootstrap-source-inventory/run-source-closure-20261002T000000Z
mkdir -p "$RUN_DIR"
python3 tools/candidate/compare_source_closure.py --manifest-only \
  --output "$RUN_DIR/source-closure-manifest.json"
python3 tools/candidate/compare_source_closure.py --run \
  --manifest "$RUN_DIR/source-closure-manifest.json" --output "$RUN_DIR"
```

Use a fresh `RUN_DIR` for each capture. The expected membership, byte and edge counts, and closure digest are above; manifest metadata and its file hash vary with the captured HEAD and dirty-path state. This command reproduces the bounded inventory, not the separate parser/spec gates.

## Scope and refresh

The latest capture verifies only source membership and bounded parser/pin status; the receiver-read syntax capability is recorded separately in the [receiver-read packet](../.landmark/evidence/receiver-ivar-read-syntax.json). The historical Gate A claim is limited to its Parser diagnostic-selection boundary, membership, adapter completion, schema-2 classification, and recorded preservation checks. Whole-closure AST parity/projection, broader grammar, symbol/colon and slash-versus-division/regex classification, full standard-library support, semantics/runtime, LSP, and S0–S3 bootstrap remain open. Refresh when any reachable source bytes/edges, candidate or pin adapter, runner/harness, compiler, resource limit, or claim scope changes. A post-commit manifest-only capture may bind identical source bytes to a clean committed HEAD; it does not replace the dirty execution record.
