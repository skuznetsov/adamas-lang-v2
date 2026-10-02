# Shared Path and Nilable Type Parser Implementation Plan

**Status:** **VERIFIED within the bounded syntax, validated-producer projection, preservation, and fail-closed consumer scope recorded below.** The correlated adversary verdict is ROBUST within the declared projection and producer route; full-language and whole-source claims remain open.
**Risk:** CAUTION — private scanner behavior and the public language surface change.
**Rollback:** revert only the eventual shared-type feature paths as one coherent unit; preserve the committed receiver-read slice.

## Phase 1: design, frozen pin fixtures, and public RED

Phase 1 records the predecessor behavior, not the current representation: the former function-only `TypeName` boundary is historical. The current shared parser uses the `Path` / `NilableType` representation within the admitted slots described by the SDD.

**Authorized tracked paths:** `.gitignore` (two docs allowlist lines only), this SDD, this plan, `spec/frontend/fixtures/parser_source_span_types/top_level_nullable.json`, `spec/frontend/fixtures/parser_source_span_types/nominal_nullable.json`, and one focused example in `spec/frontend/parser_slice_spec.cr`. The ignored evidence lab is `.cache/oracle/verification/shared-type-parser-phase1/`.

**Measured pin and candidate behavior:** Crystal pin `73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef`, binary SHA-256 `a8dcc320d058107ee84f8504ce42d87d929e2a31ec7f7e41a08992079aaf4fe6`. The full-AST pin capture accepted all six cases; its principal function tree has 9 nodes, and the nominal typed-ivar/method tree has 21 nodes. The pin output includes sequential preorder IDs, exact locations and edges, and full `ast` plus `node_count`; fixtures retain that contract. Fixture SHA-256 values are `top_level_nullable.json` `0fb86f8e9777b3073e76c5e79db37794e9bcd11dd5af0b512692043f84bfa26d` and `nominal_nullable.json` `0902795a3e1db7722a7677a3b2fab5b974166494331d8e65ce3a8200b0eeee25`. Record: `.cache/oracle/verification/shared-type-parser-phase1/runs/shared-type-pin-full-ast-20261002-03/record.json` (record SHA-256 `eab594b30a1ef92bbc532b1e48a0680858d414643d65e5d266e1f856294d6bc5`, stdout SHA-256 `e59bd7c27ba52dc8e59506ea2b53dd6c0880aa3c2c566aaeae028407c6b7da6a`). It bound 59 stable inputs, including all 45 source files at that historical capture.

Before Phase 2, the public parser probe reported the principal function source as `Unsupported`, `UnsupportedSyntax`, tree absent, range `[16,37)` (the first `?` is byte 16). A nominal method-only/typed-ivar aggregate stopped earlier at `[19,96)` on the typed-ivar colon: Legacy colon admission saw the following `:` of global `::Root::Cell??` before the caller could parse the annotation. That range was neither a nullable-suffix nor type-root diagnostic. Pin-valid union, generic, grouped, and existing `self` controls were retained. Record: `.cache/oracle/verification/shared-type-parser-phase1/runs/shared-type-candidate-status-20261002-02/record.json` (stdout SHA-256 `5c16c9dcbc22d7c638d70bb7af75d4249f63dea40eea587fab97c9703a23cdc1`). It bound 60 stable inputs, including all 45 then-current sources. These captures were taken at predecessor HEAD `7631e1ce36d8ad7ea5ce32719a815022a058b07b`; root authenticated all 45 source hashes against the committed receiver baseline `13d648d80e1b621850dbef41353006f290b1c00f`.

A bounded pin/candidate discriminator then established another narrow status gap: the pin accepts parameter annotations `typeof(1)`, `self?`, and `_`, while the pre-guard candidate returned `Rejected`/`UnexpectedToken` with ranges `[10,16)`, `[10,15)`, and `[10,11)`. The implemented candidate now classifies these valid but unadmitted roots as tree-free `Unsupported`; they remain outside the implemented grammar. Pin acceptance record `.cache/oracle/verification/shared-type-final-adversary/runs/shared-type-pin-typeof-20261002-01/record.json` SHA-256 `e5789b08aa7aae7545c7dc77a82f74977dbccd97e0573bfdb477646fadfeb75d`; candidate RED `.cache/oracle/verification/shared-type-final-adversary/runs/shared-type-candidate-typeof-red-20261002-01/record.json` SHA-256 `72c7496493d2c5feab2039970a2f2cf00da69efce173df5fec24158e50cbedfb`, stdout SHA-256 `4f7dd5f6e239c62582eb2e2f33645a5e9a59e63a3ee6942df8351a73357b3a07`. Root authenticated 54 stable inputs, including all 47 source modules in that pre-guard capture; these are not the later current source snapshot.

The focused expected-Complete RED was executed as `.cache/oracle/verification/shared-type-parser-phase1/runs/shared-type-public-red-20261002-01/record.json` (record SHA-256 `7d8a6c44a99bb902f291e054aa253fddaaf68e4b90f2e29ebd178aaefcb30042`, stdout SHA-256 `3a1c054b5596753907ccbcbb1d3b8cd35d269b3c557c850a5fb39a9438118c3c`; stderr is only the existing linker warning). It exited 1 with `64 examples, 1 failures, 0 errors, 0 pending`; the sole failure is the expected status assertion at `spec/frontend/parser_slice_spec.cr:545` (`Complete` expected, `Unsupported` received). The target command recorded in the run is the pinned Crystal `spec spec/frontend/parser_slice_spec.cr`; the record also contains the before/after hashes for all 45 sources, `spec_helper`, the focused spec, both fixtures, and the probe inputs. The runner wrapper was invoked with a fresh label and an explicit sorted expansion of all 45 `src/**/*.cr` paths. The record stores the target argv and bound input hashes, not the outer wrapper argv.

The one public expected-Complete example must fail specifically at the status assertion, with no Crystal compilation errors. It uses the literal principal source, checks `NilableType` and `Path` via `kind.to_s` so the spec compiles before the new enum member exists, and verifies the complete wrapper/child source spans after implementation. Do not use a normalizer or preflight mismatch as the RED.

### Phase 1 reproduction recipe

This is a reproduction recipe, not a claim that a literal label is reusable. Use a fresh safe label. The runner record stores the target argv and bound input hashes; retain the exact outer invocation alongside any new run when exact command-line provenance is needed. The copied runner privately scopes cache and temporary files and enforces 120 seconds / 1 MiB.

```zsh
SRC_INPUTS=(${(z)$(python3 -c 'from pathlib import Path; print(" ".join(f"--input {p}" for p in sorted(Path("src").rglob("*.cr"))))')})
CRYSTAL=.cache/oracle/crystal-73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/source/.build/crystal

python3 .cache/oracle/verification/shared-type-parser-phase1/run_bounded.py \
  --label shared-type-public-red-FRESH $SRC_INPUTS \
  --input spec/spec_helper.cr \
  --input spec/frontend/parser_slice_spec.cr \
  --input spec/frontend/fixtures/parser_source_span_types/top_level_nullable.json \
  --input spec/frontend/fixtures/parser_source_span_types/nominal_nullable.json \
  -- $CRYSTAL spec spec/frontend/parser_slice_spec.cr
```

Expected RED: nonzero spec exit, exactly one expected `Complete` status assertion failure, zero compiler errors; all 45 source files, `spec_helper`, focused spec, and both frozen fixtures are explicit inputs. Pin captures also bind the pinned parser, AST, lexer, token, location, exception, syntax entrypoint, compiler/toolchain/oracle manifests, probe, case matrix, and copied runner. Their raw records and stdout are the source of the frozen fixture ASTs.

## Phase 2: implementation after separate review

### Completed bounded verification

The corrected context matrix contains 32 pin-accepted cases and binds the exact current 47 source modules. Candidate status is 8 `Complete` and 24 tree-free `Unsupported`: six qualified nullable paths and two currently admitted `self` forms complete; 18 valid deferred roots and six caller-gated `self?` forms remain unsupported. Its record is `.cache/oracle/verification/shared-type-final-adversary/runs/shared-type-final-context-matrix-20261002-02/record.json` (SHA-256 `fc490a87a853f0e3579032d95efac991918d056789462b0e532120aa417954dd`; stdout SHA-256 `055ab147bae46c9d0c756b37d9b1b29b1a84c24e4509b169ed237182f882115c`). Root authenticated 1,680 stable input bindings. The correlated adversary verdict is ROBUST for this status matrix and the narrow scalar type-spelling representation predicate.

Both frozen source-span fixtures match the full pinned AST. The top-level nullable fixture passed with 9 pin nodes / 11 candidate references (record `.cache/oracle/verification/shared-type-adapter-phase2/runs/cli-top-nullable-shared-20261002-01/record.json`, SHA-256 `f994ff2031ec862da8c1906b54bbddb85c619e7d1034600875033d30f172fabb`); the nominal nullable fixture passed with 21 pin nodes / 25 candidate references (record `.cache/oracle/verification/shared-type-adapter-phase2/runs/cli-nominal-nullable-shared-20261002-01/record.json`, SHA-256 `9c55de80961ebec827b29b82d98d1e83e4d4994aa1587faf7213dbfce63e2514`). Both report zero shorthand-derived assignments. The retained wires pass with explicit `shared-types-v1`; the same wires reject under the default `legacy-v1` contract for missing `free_vars`. Historical 125-node SourceSpan and 16-node receiver-read fixtures still pass their existing schemas.

The final mutation probe rejected the exercised malformed wrapper, stale revision, ref/accounting, metadata, and missing-pin-field mutations against an explicit shared-types baseline (record `.cache/oracle/verification/shared-type-adapter-phase2/runs/adapter-mutations-final-20261002-01/record.json`, SHA-256 `6a6833806bc6f78323de081a512d23d5a2192573fbd545714954cbe45f696deb`). The 251-suffix full-depth comparison passed and rejects schema/mismatch/metadata controls (`schema-depth-compare-20261002-01`, SHA-256 `30e8c469011673521a2f00f4e4d50e40109b0231380339aa74a51d8cf442ffc3`). These tests do not establish authentication of arbitrary raw wire records. The correlated final reviewer report is `.cache/oracle/verification/shared-type-final-adversary/FINAL_REPORT.md` (SHA-256 `a126f1e3877a6c2d55aaca60ab131d0ff205a37c558165a6a80455fa721ac19b`); it returns ROBUST for the declared projection and validated Parser-to-SyntaxTree producer route. Root separately authenticated source bindings and records.

The full Crystal suite passed 268 examples with zero failures, errors, or pending in `.cache/oracle/verification/shared-type-parser-phase1/runs/shared-type-full-spec-recheck-20261002-01/record.json` (SHA-256 `c04abd555d9ef973918867053a3022987f8545f9b0fc950316f332e6702deba3`; stdout SHA-256 `641e7457401f3f27767c98a9080bef0b718b145106199a648b7ab3bfd4bc3da9`). At the authenticated capture, its 152 bound inputs included all 47 production sources and all 24 specs. A separately bound Python helper for the adapter harness changed later; root confirmed no Crystal spec imports or invokes that helper, so the recorded Crystal suite remains a result for its executed source/spec snapshot. The native/nominal integration run passed 35 examples (record `.cache/oracle/verification/shared-type-parser-phase1/runs/shared-type-native-nominal-recheck-20261002-01/record.json`, SHA-256 `c1e7f52d2a9657e0b2332498ea1366819957a957d083096592df2b874f23a7c9`).

The full-source `src` format check passed at `.cache/oracle/verification/shared-type-parser-phase1/runs/shared-type-all-source-format-20261002-01/record.json` (SHA-256 `ddedd391b7ddb57f44ad2f6b179db4c858b077653ae67376260b5dba6d5744f2`); the explicit owned source/spec format check passed at `.../shared-type-owned-format-20261002-01/record.json` (SHA-256 `3ff0eb8d41b8cbf5a7b05b0e6133d2d7c9898ec3913a10b6aba6da40570871f9`). An earlier whole `src spec` formatter attempt recorded three files: `expression_parser.cr`, which was subsequently formatted, and the two untouched fixtures `spec/semantic/fixtures/relative_prefix_root_only.cr` and `relative_vs_absolute_namespace_parent.cr`, verified unchanged from HEAD. Its record is `.cache/oracle/verification/shared-type-parser-phase1/runs/shared-type-format-20261002-01/record.json` (SHA-256 `34eefbf4ec750dc38c7b50317567b1f39bed978e37c845083903150d22bd0766`). A final whole-tree `src spec` format pass was not recorded; the scoped checks above are the current green format evidence.

The final-source bounded Python closure harness passed 32 tests, including a 47-member positive and 48-member denominator rejection with the other cap tests intact: `.cache/oracle/verification/shared-type-parser-phase1/runs/shared-type-closure-harness-final-20261002-02/record.json` (SHA-256 `d51ff7a8ae07a0afb8592442839afab37d97e4588e82a045965f5266aebc2922`). It bound all 47 current source modules and the closure harness/tool with stable before/after hashes. This is distinct from the adapter-owned operator projection harness. The fresh closure run passed with 47 pin-accepted sources, 1 `Complete`, 42 `Unsupported`, and 4 `Rejected`; 47 members / 463,919 bytes / 51 local edges / 7 external edges / 5 external names. Closure digest is `8106fe4317173e5d760d29397d373022de0c9ec76dcae8ffe4b083d1ddbb0444`. The result bytes SHA-256 is `07b47e9f4ea9b8971618f938fd54ee7494ce3f480794e57e52a57a201fe689f6`. The saved manifest file SHA-256 `a04ded9b8d6a98f032c34773ea79f3b0702773ee8be333fea7344df6522590f0` is distinct from its canonical manifest SHA-256 `5a1d760160894fe033a8e436c84056e503c2eda8aaf2c5547baef3c14e15ef61`. The four rejected rows are pin-accepted/current-candidate-rejected typed defaults and `.nil?` postfix corridors listed in the SDD; no claim is made that these are unchanged from an earlier candidate.

The full-AST comparisons, preservation/consumer gates, closure guard, and scoped adversarial review are complete and root-authenticated. The evidence packet records the dirty candidate state and exact claim scope; refresh it if any bound source, fixture, adapter, pin, runner, or declared claim changes.

### Owned implementation surface

- Add only `src/adamas_v2/frontend/path_parser.cr` and `type_parser.cr`; update the actual `require` graph in `src/adamas_v2.cr`. Integrate the shared path recognizer into `src/adamas_v2/frontend/expression_parser.cr` and keep the current parser budgets and token-consumption boundary.
- Private scanner corridor: `src/adamas_v2/frontend/{lex_item,lex_scan_candidate,lex_scan_engine,token_cursor,parse_session}.cr`. Reuse the existing private `TypeColon` decision only at caller-owned annotation colons; append `Question` without renumbering existing token kinds and emit it only for private `TypeSyntax`. Enter TypeColon before the first demanding `current_item`/`current_token` that can scan that colon. `skip_horizontal_and_comments` only buffers raw events and does not demand an unsupported event, so it may run first if the cursor then invalidates and rescans the unconsumed suffix. In `MethodParser`, the optional `(` probe is an early demand point for a no-parentheses result annotation; TypeColon must be active before this probe, not merely before the later result-colon branch. Keep `Lexer.lex` / Legacy bytes and buffered consumed-prefix semantics unchanged. `lex_scan_cursor.cr` is not currently in scope; its existing checkpoint restore API suffices unless implementation exposes a concrete gap.
- Cursor transition law: apply the same scoped transition to TypeColon and TypeSyntax. Enter TypeSyntax before the shared `PathParser`'s first suffix-facing `current_token` or `::` lookahead. At entry preserve consumed prefix, head, and exact committed checkpoint; if a buffered entry exists at head, require its `before.same?(@committed)`, otherwise require the scanner checkpoint to equal committed. Truncate only the unconsumed suffix, restore the scanner to committed, and then change the decision. Exit on normal return or `ParserAbort` by truncating unconsumed lookahead, restoring at the then-current committed checkpoint, and restoring the exact prior decision. Support nested scopes. Keep the existing buffer compaction policy and never copy the consumed prefix on suffix invalidation.
- Caller integration: `src/adamas_v2/frontend/{parser,method_parser,nominal_member_parser}.cr` function headers, nominal method headers, and typed ivar/getter declarations. Each owner consumes only its already-committed annotation colon under `TypeColon`, then enters `TypeSyntax` for the shared type parser. The no-parentheses method-result path arms TypeColon before the optional `(` probe; other callers arm it before the first demand that can scan their colon. This admits global `::` type paths without making all colons type colons. These callers retain their current header, separator, target, body, and `self` policies.
- Source tree validation: `src/adamas_v2/frontend/{syntax_node,syntax_node_shape_validator,syntax_node_callable_validator,syntax_node_declaration_validator,syntax_tree_validator,syntax_source_layout}.cr`. Validate exact one-byte suffix ownership, same-revision child spans, ordered containment, and pin-admitted trivia.
- Candidate/pin projection: `tools/candidate/parser_slice_projection.cr`, the embedded oracle adapter in `tools/candidate/compare_parser_slice.py`, and `tools/candidate/source_span_pin_normalizer.py`. Keep full pin-AST and node-count comparison mandatory.
- Consumer guards and tests: `src/adamas_v2/native/{scalar_function_lowering,scalar_lowering,scalar_program}.cr`, `spec/frontend/{parser_slice_spec,source_span_parser_spec,lexer_spec,lex_scan_cursor_spec,nominal_declarations_spec}.cr` (`lex_scan_cursor_spec.cr` adds direct private `TokenCursor`/`ParseSession` scope tests; `nominal_declarations_spec.cr` keeps bare `Foo::Bar` outside expression scope while accepting a qualified function annotation as `Path`), `spec/native/{source_span_guard_spec,function_slice_spec}.cr` (direct lowering fail-closed/no-artifact guard and scalar-function compatibility), and `spec/semantic/nominal_index_spec.cr`. `scalar_program.cr` may validate only the pre-existing `TypeName` or a relative one-segment `Path` whose segment equals the expected `Int32`/`Bool`; global, qualified, and nilable types remain outside scalar records. Do not add type resolution or runtime behavior.
- Closure guard only after the two modules are actually required: `tools/candidate/compare_source_closure.py` and `spec/frontend/check_source_closure_harness.py`, with a fresh exact manifest. Set maximum members to 47; measure the new local-edge count from actual requires. Leave all other cap dimensions unchanged.

### Steps and strongest risks

1. Implement shared `PathParser` and a type parser for `Path "?"*`; scan suffixes iteratively and construct nested wrapper nodes under existing budgets. Probe `String?`, `foo?`, qualified/global paths, repeated `T??`, and the private question rescan. The private cursor spec must seed a Legacy-buffered terminal `?`, enter TypeSyntax before path suffix lookahead, consume `?` with a buffered delimiter, switch back, cover nested scopes, and catch `ParserAbort` while checking committed checkpoint and prior decision restoration. Guard the consumed token prefix and Legacy lexer output.
2. Integrate the three existing caller slots without moving colon/name/delimiter/header policy. Keep all existing `self` gates at their current owners.
3. Add `NilableType` shape and source-layout laws; reject forged/malformed child, suffix, span, and revision layouts. Assert the exact unchanged defaults (`max_nesting=128`, `max_nodes=100000`, `max_ast_depth=256`) and exercise the deepest legal wrapper chain (251 wrappers, appended depth 256) plus a tree-free `AstDepthLimit` at 252 wrappers. Public controls must also prove that `TypeSyntax` ends before the body (`Foo?; 1` retains the Legacy unsupported suffix range), `foo?` remains a predicate-call control, `A::?` keeps current priority before unterminated-string and invalid-UTF-8 tails, and comments/newlines cannot be skipped into an admitted suffix. Exercise global parameter/result annotations, `@value : ::Root::Cell?`, the existing `@value : String` path, leading-global-path union/grouped forms that remain tree-free `Unsupported` after their committed colon, and valid but unadmitted `typeof(expression)`, `self?`, and `_` roots that remain tree-free `Unsupported`.
4. Update both candidate serialization and pin normalization; compare complete fixture ASTs including synthetic global `Nil`, exact node count, edges, and every source location.
5. Prove valid nilable type roots fail closed in scalar lowering with no native artifacts, while existing `Int32`/`Bool` outputs and nominal-index order/`Unknown` behavior remain unchanged.
6. Refresh source closure only after real module requires; raise only the member allowance to 47, record actual local edges, and pressure-test both the exact ceiling and one-over rejection.

**Strongest likely failure:** speculative Legacy scanning consumes or misclassifies `?`, or the `NilableType` adapter synthesizes pin `Nil` at the suffix instead of the wrapped operand. The required preservation and full-AST comparisons distinguish these failures.

### Phase 2 DoD commands and expected signals

Use fresh bounded labels and bind all current `src/**/*.cr` plus every directly used spec/helper, fixture, serializer, normalizer, manifest, and pin source input.

```sh
CRYSTAL=.cache/oracle/crystal-73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/source/.build/crystal
RUNNER=.cache/oracle/verification/shared-type-parser-phase1/run_bounded.py
RUN_TAG=shared-type-unique-safe-label
MANIFEST_PATH=.cache/oracle/verification/shared-type-parser-phase1/runs/${RUN_TAG}-manifest.json
CLOSURE_OUT=.cache/oracle/verification/shared-type-parser-phase1/runs/${RUN_TAG}-closure
SRC_INPUTS=(${(z)$(python3 -c 'from pathlib import Path; print(" ".join(f"--input {p}" for p in sorted(Path("src").rglob("*.cr"))))')})
SPEC_INPUTS=(${(z)$(python3 -c 'from pathlib import Path; print(" ".join(f"--input {p}" for p in sorted(Path("spec").rglob("*")) if p.is_file()))')})

python3 "$RUNNER" --label targeted-$RUN_TAG $SRC_INPUTS \
  --input spec/spec_helper.cr \
  --input spec/frontend/parser_slice_spec.cr \
  --input spec/frontend/source_span_parser_spec.cr \
  --input spec/frontend/lexer_spec.cr \
  --input spec/frontend/lex_scan_cursor_spec.cr \
  --input spec/frontend/nominal_declarations_spec.cr \
  --input spec/native/source_span_guard_spec.cr \
  --input spec/native/function_slice_spec.cr \
  --input spec/semantic/nominal_index_spec.cr \
  --input spec/frontend/fixtures/parser_source_span_types/top_level_nullable.json \
  --input spec/frontend/fixtures/parser_source_span_types/nominal_nullable.json \
  -- "$CRYSTAL" spec spec/frontend/parser_slice_spec.cr spec/frontend/lexer_spec.cr \
  spec/frontend/source_span_parser_spec.cr spec/frontend/lex_scan_cursor_spec.cr \
  spec/frontend/nominal_declarations_spec.cr spec/native/source_span_guard_spec.cr \
  spec/native/function_slice_spec.cr spec/semantic/nominal_index_spec.cr
python3 "$RUNNER" --label compare-top-$RUN_TAG $SRC_INPUTS \
  --input spec/frontend/fixtures/parser_source_span_types/top_level_nullable.json \
  --input tools/candidate/compare_parser_slice.py \
  --input tools/candidate/parser_slice_projection.cr \
  --input tools/candidate/source_span_pin_normalizer.py \
  --input tools/candidate/source_span_candidate_wire.cr \
  --input "$CRYSTAL" -- \
  python3 tools/candidate/compare_parser_slice.py --fixture spec/frontend/fixtures/parser_source_span_types/top_level_nullable.json \
  --candidate tools/candidate/source_span_candidate_wire.cr \
  --crystal "$CRYSTAL" \
  --profile source-span --source-span-def-schema shared-types-v1
python3 "$RUNNER" --label compare-nominal-$RUN_TAG $SRC_INPUTS \
  --input spec/frontend/fixtures/parser_source_span_types/nominal_nullable.json \
  --input tools/candidate/compare_parser_slice.py \
  --input tools/candidate/parser_slice_projection.cr \
  --input tools/candidate/source_span_pin_normalizer.py \
  --input tools/candidate/source_span_candidate_wire.cr \
  --input "$CRYSTAL" -- \
  python3 tools/candidate/compare_parser_slice.py --fixture spec/frontend/fixtures/parser_source_span_types/nominal_nullable.json \
  --candidate tools/candidate/source_span_candidate_wire.cr \
  --crystal "$CRYSTAL" \
  --profile source-span --source-span-def-schema shared-types-v1
python3 "$RUNNER" --label full-spec-$RUN_TAG $SRC_INPUTS $SPEC_INPUTS -- "$CRYSTAL" spec
python3 "$RUNNER" --label format-$RUN_TAG $SRC_INPUTS $SPEC_INPUTS -- "$CRYSTAL" tool format --check src spec
python3 "$RUNNER" --label closure-harness-$RUN_TAG $SRC_INPUTS \
  --input spec/frontend/check_source_closure_harness.py \
  --input tools/candidate/compare_source_closure.py \
  --input tools/native/toolchain-manifest.json --input tools/oracle/oracle-manifest.json \
  --input "$CRYSTAL" -- python3 spec/frontend/check_source_closure_harness.py
python3 "$RUNNER" --label closure-manifest-$RUN_TAG $SRC_INPUTS \
  --input tools/candidate/compare_source_closure.py -- \
  python3 tools/candidate/compare_source_closure.py --manifest-only --output "$MANIFEST_PATH"
python3 "$RUNNER" --label closure-run-$RUN_TAG $SRC_INPUTS \
  --input "$MANIFEST_PATH" --input tools/candidate/compare_source_closure.py -- \
  python3 tools/candidate/compare_source_closure.py --manifest "$MANIFEST_PATH" --run --output "$CLOSURE_OUT"
```

Choose `RUN_TAG` as a fresh unique safe label before running. For every bounded Phase 2 run, resolve `crystal` to `$CRYSTAL`, use the copied runner with no-clobber labels, and bind sorted explicit `--input` entries for all current source files and every transitive spec, fixture, candidate, adapter, manifest, pin source, and tool input; retain the expanded invocation. The recipes above name target commands. Expected: targeted and full specs pass; both complete pin fixtures compare with exact tree/node counts; Legacy controls are unchanged; invalid UTF-8 still wins; valid deferred grammar is tree-free `Unsupported`; native roots fail closed without artifacts; nominal contributions and conservative guards are preserved; format and closure checks pass at 47 members with 51 measured local edges. The current candidate closure result is 1 `Complete`, 42 `Unsupported`, and 4 `Rejected`, while all 47 pin files are accepted; the remaining typed-default and keyword-postfix rejections are recorded in the SDD and remain outside this slice. Per-file/total-source, timeout, capture, sample, parser nesting/node/depth limits remain at their existing values. These are reproduction recipes; each execution must choose fresh labels and preserve the actual expanded invocation and record rather than treating example labels as prior evidence.
