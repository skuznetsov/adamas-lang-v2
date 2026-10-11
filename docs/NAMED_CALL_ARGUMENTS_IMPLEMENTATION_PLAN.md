# Named call arguments: implementation plan

**Status: PROPOSED.** The version bridge and named-argument parser are not implemented. The separate Pin-oracle foundation is **VERIFIED only within its bounded emitter, formatting, and preservation scope**: five captures, two reusable six-case emitter runs, the gate02 five-path formatter check, and the dynamically enumerated 124-spec/1,594-example public suite all passed. The [oracle evidence packet](../.landmark/evidence/named-call-arguments-oracle.json) records exact commands and receipts. No named-argument parser, v5, candidate projection, or native semantic check has run.

## Phase 1: test the version bridge before grammar changes

Keep `syntax_node.cr`, parser grammar, and all enum declarations unchanged. Add a separate, explicit v5 contract and route:

- `tools/candidate/source_closure_candidate_schema_v5.py` and `source_closure_candidate_schema_v5.json`: complete source roster/hash binding and closed domains equal to the then-live declarations. Leave `source_closure_candidate_schema.py`, v4 JSON, and v4 domains unchanged.
- `tools/candidate/source_closure_candidate_tree/wire.py`: strict v4/v5 identity and domain dispatch. Selectors are explicit; mismatched schema IDs/domains and unknown kinds refuse.
- `tools/candidate/source_closure_candidate_tree/prepare_verified_view.py`: explicit v4 or v5 selection with the selected schema ID/digest in the view.
- `tools/candidate/source_closure_candidate_tree.cr`, `model.cr`, `capture_runner.cr`, and `member_serializer.cr`: propagate the selected schema identity and digest through parser output and capture. Do not use a default or fallback.
- `tools/candidate/source_closure_ast_comparison/batch_inputs.py`: support explicit v5 for current parser/Pin comparisons while preserving its independent source and Pin lineage validation.

Run one disposable parity probe on the same existing Complete positional-only call member and exact source bytes under v4 and v5. Require equal AST and Pin node/location payloads, with differences limited to the explicit versioned schema ID/digest envelope. Also require unchanged v4 source binding to load, changed/mismatched binding to refuse, v4/v5 selector mismatch to refuse, and both readers to reject unknown kinds. Do not publish or promise durable compatibility for interim v5 captures; final v5 schema bytes/domain are sealed only with the feature.

Classify the existing live-loader call sites and transitive tests in the SDD before proceeding. Proposed foundation checks:

```sh
/Users/sergey/Projects/Adamas/adamas_v2/.cache/oracle/crystal-73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/source/.build/crystal spec spec/frontend/candidate_schema_v5_bridge_spec.cr
/opt/homebrew/Caskroom/miniconda/base/bin/python3.12 -I -B -S spec/frontend/check_candidate_schema_v5_bridge.py --output-root /private/tmp/adamas-v2-candidate-schema-v5-bridge-01
```

The new checker must use a fresh output directory and report the exact v4/v5 schema IDs/digests and the parity member/source hash. Run the existing v4 schema/tree and current-v4 operation checks on the unchanged source tree. Require zero failures/errors, unchanged grammar/enum source hashes, unchanged stored v1-v4 schema contracts, exact old-form parity, and all selector/domain refusals. This foundation does not test historical artifact replay.

## Separate oracle-emitter preparation

Five bounded captures (runs 08–12) emitted direct, receiver, command-style, constant-key, and string-key ASTs under stable 20-input snapshots. They contain 48 Pin nodes, including ten `NamedArgument` nodes with exact key-through-value spans, null `name_location`, a `name` field, and one `value` edge. The reusable driver `spec/frontend/check_source_span_full_file_pin_named_arguments.py` then passed twice. Each run compiled once and compared six full ASTs (114 nodes), rehashed the same 31 input bindings before and after, and matched all five fresh named-fixture stdout hashes to retained capture streams; the sixth case is a positional-only control. Root reviewed the receipts and found **ROBUST only for this emitter regression scope**. Gate02 additionally passed check-only formatting on exactly the emitter and four non-direct `.cr` fixtures, and the dynamically enumerated Adamas v2 public suite (124 specs, 1,594 examples, zero failures/errors/pending). The earlier gate01 all-six formatting attempt failed on the immutable direct fixture's line-break/position/trailing-comma/trivia case; the direct fixture was excluded from gate02, so the formatter claim is five paths only. The [evidence packet](../.landmark/evidence/named-call-arguments-oracle.json) distinguishes source `.cr` and captured `.json` hashes, retains the earlier run-03 emitter failure and superseded one-shot receipt, and indexes the gate02 result/snapshot. Root audited the complete streams, exact argv, and all 3,255 source bindings. This is Pin emitter observation and preservation evidence only, not candidate parity or parser/v5 support. The small final documentation closure followed the source-bound runs.

## Phase 2: add the named-argument slice under final v5

1. Freeze the nine first-stop rows as source anchors (path, bytes/hash, key/colon span, owning Call context); do not predict nine full-file completions. Add minimized full-AST Pin fixtures for direct/receiver calls, mixed positional-before-named arguments, multiple keys, and one nested already-supported value.
2. Add `NamedArgument` to `src/adamas_v2/frontend/syntax_node.cr`. Implement `src/adamas_v2/frontend/named_call_argument_parser.cr` as a narrow helper called only by the `ExpressionParser#parse_regular_arguments` method-body direct/receiver routes; it owns identifier key/colon, comma, duplicate/order rules, named trailing commas, and delegates values. The separate root `Parser#parse_direct_call` and `TopLevelPathReceiverCallParser` routes remain deferred. Add `named_call_arguments_source_index.cr` and `named_call_arguments_owner_validator.cr` to discover source independently and reconcile exact spans, complete membership, and one Call parent. Do not grow `ExpressionParser` into a named-argument subsystem.
3. Seal the final v5 schema/source roster against the changed live declarations. Migrate only current-root producer/view/capture/comparison consumers to explicit v5. Preserve v4 schema bytes and extraction rules: because `syntax_node.cr` changes, the v4 live-source loader must refuse on the new root. Keep v4 wire/fixture tests as v4 and test the live v4 source-binding refusal. Do not implement historical replay using a hardcoded HEAD or treat source/declaration equality as artifact-production evidence.
4. Add a dedicated `tools/candidate/source_span_named_call_arguments_projection.py` and a small `source_closure_ast_comparison/call_mapping.py` adapter branch that separates `Call.args` from `Call.named_args`. Keep `source_span_pin_normalizer.py` a thin dispatcher. An unconditional source guard must reject omitted or retagged authored keys regardless of selector. In `src/adamas_v2/native/scalar_lowering.cr`, `ScalarLowering#lower_call` must reject any named child before operator logic, resolver calls, arity counting, or positional argument lowering; syntax acceptance is not runtime binding.
5. Add `spec/frontend/named_call_arguments_spec.cr`, `spec/frontend/check_named_call_arguments_schema_versions.py`, and `spec/frontend/check_source_span_named_call_arguments_projection.py`. Reclassify every direct/transitive consumer listed in the SDD: live-root paths select v5; v4-specific contract tests retain strict v4 behavior and refuse changed current-source bindings. Do not rename or relabel a current-v4 operation unless its complete input/output contract is migrated.

Proposed feature DoD commands, after both phases pass review:

```sh
/Users/sergey/Projects/Adamas/adamas_v2/.cache/oracle/crystal-73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/source/.build/crystal spec spec/frontend/named_call_arguments_spec.cr
/opt/homebrew/Caskroom/miniconda/base/bin/python3.12 -I -B -S spec/frontend/check_named_call_arguments_schema_versions.py
/opt/homebrew/Caskroom/miniconda/base/bin/python3.12 -I -B -S spec/frontend/check_source_span_named_call_arguments_projection.py --output-root /private/tmp/adamas-v2-named-call-arguments-projection-01
/Users/sergey/Projects/Adamas/adamas_v2/.cache/oracle/crystal-73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/source/.build/crystal spec
```

Require zero failures/errors/pending; exact source-to-AST Pin parity for each admitted minimized fixture; complete key membership; all order, duplicate, ownership, span, omission, retagging, selector, and closed-domain refusals; v4 source-binding refusal after frontend hash drift; and unchanged v1-v4 schema bytes. A separately reviewed native probe is required before any runtime-semantic claim.

**Adversary:** Try to turn an authored key into a positional child or omit it; alter key/value/owner spans; duplicate a name; place a positional argument after a named one; pass a v5 payload to a v4 reader; make v4 accept a modified source binding; or supply any changed-root source as v4. Require named trailing-comma parity while preserving the existing positional-only trailing-comma contract. Every case must refuse before publishing a tree/view. The native negative control must refuse a named Call before resolver/arity/positional processing.

**Risk and rollback:** CAUTION: this changes AST and wire-generation boundaries. Keep the bridge foundation small and independently falsifiable; its output artifacts are disposable until final v5 is sealed. Roll back the named parser, source index/validator, final v5 schema/identity route, Pin adapter, fixtures, and specs as one unit on any span, ownership, selector, or old-form regression. Never rewrite v1-v4 schema bytes/domains. Historical replay remains a separate design obligation requiring authenticated production provenance; matching a Git tree or declaration set alone is insufficient.
