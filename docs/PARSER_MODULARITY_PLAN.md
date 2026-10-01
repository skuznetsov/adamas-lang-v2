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
