# Parser Modularity Extraction Plan

**Status:** VERIFIED for the behavior-preserving ownership extraction at the frozen code/spec hashes and acceptance scope in the [parser-modularity evidence packet](../.landmark/evidence/parser-modularity.json). No grammar or parser-profile expansion is authorized by this plan.

## Exact production ownership

The extraction owns these eight code/spec paths:

- src/adamas_v2.cr — require ordering only.
- src/adamas_v2/frontend/parser.cr — retain public Parser, move mutable per-call coordination into private ParserRun, preserve eager lex admission, and route nominal forms with explicit context.
- src/adamas_v2/frontend/parser_types.cr — move existing parser result/types, abort type, and arena builder only as required by dependency order; preserve public names and behavior.
- src/adamas_v2/frontend/token_cursor.cr — private cursor with owned item sequence and position.
- src/adamas_v2/frontend/parse_session.cr — private one-call owner for cursor, arena, revision/budget, bindings, and nesting restoration.
- src/adamas_v2/frontend/nominal_declaration_parser.cr — private declaration collaborator and private StatementContext.
- spec/frontend/parser_slice_spec.cr — same-facade repeated-parse/fresh-arena regression.
- spec/frontend/nominal_declarations_spec.cr — cross-collaborator node-budget/no-tree regression.

Do not change fixtures, adapters, comparator, native guard, semantic index, language profiles, or the remaining expression/function/control grammar beyond plumbing explicit context. Keep helpers private; tests assert public Parser results, not helper implementation details.

This change also owns docs/PARSER_MODULARITY_SDD.md, docs/PARSER_MODULARITY_PLAN.md, narrowly scoped ownership/status updates to docs/PARSER_SDD.md and docs/PARSER_SLICE_PLAN.md, status pointers in README.md, LANDMARKS.md, docs/BOOTSTRAP_SDD.md, docs/FRONTIER_SDD.md, and docs/FULL_SOURCE_FRONTEND_PLAN.md, exactly two .gitignore documentation whitelist entries, and the [parser-modularity evidence packet](../.landmark/evidence/parser-modularity.json). These are the complete publication paths alongside the eight implementation/spec paths above. The packet references root production result/log records and frozen fixture/projection/runner provenance without copying logs.

## Sequence and acceptance

1. The extraction was transferred path-by-path onto nominal-index commit `3d5035d4c5cdc0d44164363962bc33a76ca3bda4`. The entry point retains the semantic-index require after parser collaborators. All eight code/spec paths match the accepted integrated rehearsal freeze; root independently replayed production acceptance against those paths.
2. Treat both seam specs as preservation controls, not manufactured REDs. The accepted base creates a new SyntaxArenaBuilder in each successful Parser#parse call (parser.cr:220), while ArenaId.create issues a distinct process-local nonce (node_ref.cr:12-24); the repeat-parse regression preserves this existing behavior through the new facade/session boundary. The shared-budget case, module A\nend\n1 with max_nodes: 5, also preserves existing behavior: BudgetExceeded/NodeLimit at the final root append with nil tree and root.
3. Preserve context restoration and cross-kind nesting checks (parser_slice_spec.cr existing binding and nesting examples; nominal_declarations_spec.cr existing nesting/node/depth examples). Keep parse aborts all-or-nothing.
4. Run each pinned S0 differential with compare_native_slice.run_bounded, the exact private cache/environment setup, and the source-built Crystal pin below. No network, global installation/cache mutation, or Homebrew oracle.

The four exact inner commands and expected signals are:

    python3 tools/candidate/compare_parser_slice.py --fixture spec/frontend/fixtures/parser_slice.json --candidate tools/candidate/parser_slice_projection.cr --crystal "$PIN" --profile core
    # exit 0; 158 rows, 117 normalized AST comparisons

    python3 tools/candidate/compare_parser_slice.py --fixture spec/frontend/fixtures/parser_functions.json --candidate tools/candidate/parser_slice_projection.cr --crystal "$PIN" --profile functions
    # exit 0; 17 rows, 13 AST comparisons

    python3 tools/candidate/compare_parser_slice.py --fixture spec/frontend/fixtures/parser_source_unit.json --candidate tools/candidate/parser_slice_projection.cr --crystal "$PIN" --profile source-unit
    # exit 0; 24 rows, 12 AST comparisons

    python3 tools/candidate/compare_parser_slice.py --fixture spec/frontend/fixtures/parser_nominal_declarations.json --candidate tools/candidate/parser_slice_projection.cr --crystal "$PIN" --profile nominal-declarations
    # exit 0; 28 rows, 12 AST comparisons

Set PIN to .cache/oracle/crystal-73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/source/.build/crystal; verify it is Crystal 1.21.1 with binary SHA-256 5f590888d9d47b135afb1c3947c143b29ba3c10f89baabd6596bf215e1e44b88. Use the established private per-check CRYSTAL_CACHE_DIR and TMPDIR, CRYSTAL_PATH including the checkout and pin source/lib, and pinned SDK/DeveloperDir from the existing nominal plan. Do not substitute the host/Homebrew compiler.

Focused and full acceptance commands:

    "$PIN" spec spec/frontend/parser_slice_spec.cr spec/frontend/nominal_declarations_spec.cr spec/native/nominal_declaration_guard_spec.cr spec/semantic/nominal_index_spec.cr
    # exit 0; zero failures/errors/pending (integrated scratch replay: 54 examples)

    "$PIN" spec
    # exit 0; zero failures/errors/pending (integrated scratch replay: 140 examples)

    "$PIN" tool format --check src/adamas_v2.cr src/adamas_v2/frontend/parser.cr src/adamas_v2/frontend/parser_types.cr src/adamas_v2/frontend/token_cursor.cr src/adamas_v2/frontend/parse_session.cr src/adamas_v2/frontend/nominal_declaration_parser.cr spec/frontend/parser_slice_spec.cr spec/frontend/nominal_declarations_spec.cr
    # exit 0; no formatting changes

    git diff --check
    # exit 0

The dedicated native guard remains fail-closed on its two complete-module inputs; no executable is emitted or run. Root independently verified the frozen source/spec manifest and production acceptance before this evidence publication. The evidence is bound to the listed source/spec hashes, not a checkout-cleanliness or commit-state claim.

## Stop and rollback

Stop if a profile status, issue range, AST child/order/span, parser-context classification, binding restoration, shared budget/nesting limit, or failure no-tree result changes. Revert only this exact-path extraction commit; preserve nominal-index and unrelated files. Do not respond to mismatch by changing frozen fixtures/projections or raising default budgets. The remaining grammar SCC is an explicit limit of this slice, not a blocker to this modularity seam.

## Successor slice: FunctionDefinitionParser (VERIFIED within the -05 gate scope)

This successor follows the committed OpAssign/native-profile feature at `cef4909`. The four-file extraction and bounded consumer repairs were tested in the worktree based on HEAD `cef4909f98a4c0c56ecdbdf957e9538a3a2ccacd`. The `-04` run below remains a pre-repair baseline; the terminal `-05` result and tested hashes are indexed in [the evidence packet](../.landmark/evidence/function-definition-parser-extraction.json).

### Exact paths

The four parser-slice paths are:

- `src/adamas_v2/frontend/parser.cr`
- `src/adamas_v2/frontend/function_definition_parser.cr` (new)
- `src/adamas_v2.cr`
- `spec/frontend/parser_slice_spec.cr`

The bounded nominal projection correction additionally owns only `spec/frontend/fixtures/parser_nominal_declarations.json`, `tools/candidate/parser_slice_projection.cr`, and `tools/candidate/compare_parser_slice.py`. It changes the fixture expectation and candidate/embedded-Pin projection for direct root typed-function parameter unions; it does not change parser grammar or V5 identities.

V5 identity maintenance is limited to:

- `tools/candidate/source_closure_candidate_schema_v5.json`
- `tools/candidate/source_closure_candidate_schema_v5.py`
- `tools/candidate/schema_history/source_closure_candidate_schema_v5.da5707a80e546baca007d897215c3270ab33c819c6f174f6c89ea22deb00549c.json` (immutable pre-change map)
- `tools/candidate/source_closure_candidate_tree/wire.py`
- `tools/candidate/source_closure_candidate_tree/member_serializer.cr`
- `spec/frontend/check_type_alias_wire.py`
- `spec/frontend/check_begin_rescue_expression_wire.py`
- `spec/frontend/check_source_closure_named_call_arguments_projection.py`
- `spec/frontend/candidate_schema_v5_named_argument_domain_spec.cr`
- `spec/frontend/check_candidate_schema_v5_loader.py`

The active V5 map adds one helper coverage-source row, bringing the total to 69, and refreshes parser and package-entry hashes/line ranges. The loader's expected source bindings and count become 69. Its 65,536-byte per-member cap, 131,072-byte coverage-source cap, and 2 MiB aggregate source cap remain unchanged; the proposed parser and helper are each below the per-member cap. Six files pin the active map digest: `wire.py`, `member_serializer.cr`, `check_type_alias_wire.py`, `check_begin_rescue_expression_wire.py`, `check_source_closure_named_call_arguments_projection.py`, and `candidate_schema_v5_named_argument_domain_spec.cr`. Refresh their raw digest; also refresh the canonical digest in `wire.py` and `check_begin_rescue_expression_wire.py`. `check_candidate_schema_v5_loader.py` receives only the source-count/path/comment update, and the V5 loader receives only the changed expected source bindings/count. Keep prior-epoch provenance constants in the bridge/checkers and all old capture fixtures unchanged. Because the map identity changes, any newly captured type-alias candidate belongs to a fresh epoch 16 artifact; do not rewrite epoch 15 or older Pin/candidate evidence.

The pre-repair `-04` gate reached 17 successful steps, then the nominal-declarations profile exited naturally with code 1 at step 18. The failure was before any nominal comparison summary: the `union_function_type` fixture row was marked unsupported, while the candidate projection rejected the parser's flat `UnionType` root with `candidate type root must be Path or NilableType`. The parser's existing typed-function guard already admits this direct parameter form. The authenticated result is `/private/tmp/adamas-v2-parser-modularity-gate-20261014-04/execution-01/result.json` (SHA-256 `7a913fd0f42f5aaebd4645bdc35ad83801d908a804d111f880ee86644155ab65`); the prepared input and physical snapshot were `49a5a104682d95095656a4d95cd566f57adfc9396cae49b2c51859dd6266bc7c` and `b96908c3c75b91139110d8316870ef4cc4dd7be417a96809fb848bf98df88442`. The 347-example focused step and the core, functions, and source-unit profiles passed. There was no timeout, cap, signal, or cleanup failure. The nominal profile and full 149-file suite remain unverified.

The applied correction keeps the union row ID and source, changes its expectation to `oracle`, and admits only a flat Path-only `UnionType` at a direct root `FunctionDef` parameter (root `Def` or direct `Def` child of a non-parenthesized root `Expressions`) in both the candidate projector and embedded Pin adapter. The current fixture expectation partition is 43 rows: 26 `oracle`, 9 `unsupported`, and 8 `rejected`; the terminal `-05` comparison passed all 43 pinned parse checks and 26 AST comparisons. `qualified_function_type` is already `oracle`; `generic_function_type` remains unsupported, as do return, method, nested, generic-argument, and other union positions.

### Bounded acceptance sequence

1. Apply the reviewed four-file parser-slice extraction onto the committed base. Keep the recursive body callback pointed at `ParserRun`; preserve current top-level context admission and all shared-session state. This extraction is now present in the working tree.
2. Refresh the map, loader bindings/count, history copy, and six active digest consumers listed above. Confirm the map still declares V5 and all three source caps are unchanged. Rebind the fresh closed-input snapshot to the resulting exact source/map identities; the older V15 result is historical and does not authorize this new source snapshot.

3. Under the already reviewed direct-child supervisor and the existing V5 producer/gate, run these four existing parser-oracle commands with the pinned Crystal resolved from the gate's toolchain manifest:

       /opt/homebrew/Caskroom/miniconda/base/bin/python3.12 -I -B -S tools/candidate/compare_parser_slice.py --fixture spec/frontend/fixtures/parser_slice.json --candidate tools/candidate/parser_slice_projection.cr --crystal "$PIN" --profile core
       /opt/homebrew/Caskroom/miniconda/base/bin/python3.12 -I -B -S tools/candidate/compare_parser_slice.py --fixture spec/frontend/fixtures/parser_functions.json --candidate tools/candidate/parser_slice_projection.cr --crystal "$PIN" --profile functions
       /opt/homebrew/Caskroom/miniconda/base/bin/python3.12 -I -B -S tools/candidate/compare_parser_slice.py --fixture spec/frontend/fixtures/parser_source_unit.json --candidate tools/candidate/parser_slice_projection.cr --crystal "$PIN" --profile source-unit
       /opt/homebrew/Caskroom/miniconda/base/bin/python3.12 -I -B -S tools/candidate/compare_parser_slice.py --fixture spec/frontend/fixtures/parser_nominal_declarations.json --candidate tools/candidate/parser_slice_projection.cr --crystal "$PIN" --profile nominal-declarations

   Each must exit zero and report its complete fixture comparison with no mismatch. Expected summaries are core 158 rows / 158 Pin checks / 118 AST comparisons; functions 17 / 17 / 13; source-unit 24 / 24 / 12; and nominal declarations 43 / 43 / 26. The nominal fixture expectation partition is 26 `oracle`, 9 `unsupported`, and 8 `rejected`. Preserve the exact stdout/stderr, command, resolved Pin identity, and authenticated natural-exit/EOF/group-absence receipt for each invocation.
4. Retain the existing focused commands and V5 checks from the sealed gate: exact Crystal format check; focused frontend/native specs; fresh Parser-to-MemberSerializer/V5 output for the three producer SOURCE_ROWS (`main-op-assign-member`, `type_alias_path_alias`, and `type_alias_path_union_alias`); fresh SourceSpan projection; V5 loader; type-alias wire; named-call projection; Begin/rescue wire; type-alias epoch bridge and fresh epoch-16 Pin projection. These three producer invocations construct fixture-local capture identities from source rows; the other public-parser fixtures are not fresh producer outputs in this gate, and this is not whole-source VerifiedView or CaptureRunner provenance. Run `crystal spec --error-trace` over the existing closed 149-file roster last. Do not substitute an unpinned host compiler or change any expected selector, artifact epoch, or schema cap to make the run pass.

The four oracle invocations are narrow preservation checks; the reused supervisor, closed-input inventory, producer, and output authentication were bound in the terminal `-05` run. Root independently authenticated the 69-row map, all 5,459 bindings, the 149 spec paths, Pin/toolchain manifest, 38 raw streams, and all returned receipts. The raw prepared/result/run references and exact measured summaries are in the evidence packet; no current result placeholder remains pending.


## Core local OpAssign consumer alignment (pre-repair -03/-04; resolved in -05)

This correction repaired the stale core-profile consumer contract exposed by the `-03` gate before the pre-repair `-04` run. It kept committed parser behavior and changed only the fixture expectation plus the candidate and embedded Pin projection guards; the core profile then passed at 158 rows / 158 Pin checks / 118 AST comparisons. The same fixture case ID and source remain `compound-operator-outside-slice` / `a = 1; a += 2`; its current expectation is `oracle`.

The authenticated `-03` core-profile receipt is a natural exit 1 after 5,865 ms with complete EOF streams, no signal, timeout, output-cap event, reader error, or cleanup failure. The candidate projection raised `candidate OpAssign is outside the nominal profile` before the Pin adapter ran. The exact result and receipt are indexed in the SDD successor proposal. The earlier 14 gate steps passed, including the focused frontend/native run (347 examples, zero failures/errors/pending); the three remaining parser profiles and full 149-spec suite were not reached. Treat the failure as a stale consumer/fixture mismatch, not as parser regression or full-gate evidence.

### Applied paths and guards

- `spec/frontend/fixtures/parser_slice.json`: change only this row's expectation from `unsupported` to `oracle`.
- `tools/candidate/parser_slice_projection.cr`: admit `OpAssign` in core only for a `Var` target, and retain nominal-profile admission only for a `ClassVariable` target. Both require exactly two candidate children and operator `+`, `-`, or `*`.
- `tools/candidate/compare_parser_slice.py`: make the embedded Pin adapter enforce the same profile/target/operator partition. Crystal's `OpAssign` AST contains target and value fields; the candidate projector independently enforces the exact two-child arena shape.
- `docs/PARSER_MODULARITY_SDD.md` and `docs/PARSER_MODULARITY_PLAN.md`: record this consumer correction without rewriting historical verified counts.

These three executable/profile-fixture files are not among the active V5 `coverage_sources` rows. The active V5 map remains at 69 rows with its member, coverage-source, and aggregate caps unchanged. The gate directly pins the comparator, candidate projector, and four profile fixtures, so refresh only those direct runner identities and the dependent private-helper/package roots. Do not refresh the V5 map, schema digest consumers, V5 loader, or alias epoch for this repair.

### Minimal discriminator and acceptance

The separate one-row core differential passed with 1 row / 1 Pin check / 1 AST comparison (receipt `/private/tmp/adamas-v2-parser-modularity-gate-20261014-04/probe-execution-01/steps/core-opassign-one-row/step-result.json`, SHA-256 `397096dffa02460c5cf117141444206429d833324575335e5892b747e652b6fe`). The full pre-repair `-04` core profile independently passed at 158 rows / 158 Pin checks / 118 AST comparisons. The terminal `-05` profiles passed: core 158 rows / 158 Pin checks / 118 AST comparisons; functions 17 / 17 / 13; source-unit 24 / 24 / 12; nominal declarations 43 / 43 / 26. The nominal 43/25 count was only the pre-repair `-04` expectation and is superseded by the measured 43/43/26 result.

Run the existing focused parser/native checks and the unchanged dynamic 149-file full suite after the profile comparisons. Preserve the nominal ClassVariable `+=`, `-=`, and `*=` controls; preserve core refusal for ClassVariable/receiver/index targets, `/=`, unsupported profiles, and malformed candidate child layouts. Do not delete or skip the row, change parser grammar, alter AST/node domains, or widen V5 coverage. The fresh closed snapshot and direct-child supervisor receipts were authenticated in `-05`. The pre-repair `-04` run stopped at the nominal profile; the post-repair `-05` run passed. Its 347-example focused set and full 149-file suite (1,828 examples) had zero failures, errors, or pending.
