# Bounded source-closure baseline

This records the current Gate A bounded inventory for the literal local production `require` closure rooted at `src/adamas_v2.cr`. It establishes captured membership and bounded Parser/pin classifications, not full-source AST parity or Crystal compatibility. The detailed source, tool, test, and capture bindings are indexed by the [Gate A evidence packet](../.landmark/evidence/contextual-cursor-gate-a.json).

## Current capture

The fresh guarded run is `run-gate-a-schema2-guarded-20261001-01`, a stable dirty snapshot at HEAD `ec9fcb35bae14aa2380ff186541d1250e880b8ba` with eight dirty frontend source paths. The literal closure contains 44 members / 444,120 bytes, 48 local edges, and 7 external edges across 5 names. Closure SHA-256 is `1de2ce71a01415b4ceb0c4ce2b387540f8bbe50ac4480c5223532fd9e8e990b3`; the canonical manifest SHA-256 is `2971df9934ed028a3a563990d2e2d0bbcad621450aa5a350a8fa0fa12ba5337d`, and the manifest file SHA-256 is `55b77a39c2e95e3a232f6b33c66fe5ac4227a70e36220ece173bbd760838a7e2`.

The candidate returned 1 `Complete`, 3 `Rejected`, and 40 `Unsupported` rows; schema-2 phases were 1 `complete` and 43 neutral `parser_result`. The pin accepted all 44. Candidate-to-pin AST parity and full projection remain open for every row. For `source_revision.cr`, the actual Parser result is `Unsupported/UnsupportedSyntax [366,368)`, with no tree/root and no prefix acceptance inferred. The standalone eager inventory separately observes `Syntax [2594,2628)`; this is not the Parser's selected authority.

## Verification and limits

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

The verified claim is limited to Gate A's Parser diagnostic-selection boundary, source membership, adapter completion, schema-2 classification, and the recorded preservation checks. Whole-closure AST parity/projection, broader grammar, symbol/colon and slash-versus-division/regex classification, full standard-library support, semantics/runtime, LSP, and S0–S3 bootstrap remain open. Refresh when any reachable source bytes/edges, candidate or pin adapter, runner/harness, compiler, resource limit, or claim scope changes. A post-commit manifest-only capture may bind identical source bytes to a clean committed HEAD; it does not replace the dirty execution record.
