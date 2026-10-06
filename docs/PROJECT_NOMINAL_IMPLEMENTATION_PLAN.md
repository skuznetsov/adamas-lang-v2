# Project Nominal Inventory Implementation Plan

**Status: PROPOSED.** This plan implements
[Project Nominal Inventory and Cross-Unit Query](PROJECT_NOMINAL_SDD.md) on
the committed CompileSession baseline `34a21d51f003cc458fc0df44be34fdb6c62a11db`.
It does not authorize implementation by itself. Source closure and runtime
claims remain separate from the semantic-index result.

## Ownership and implementation order

1. Add `spec/semantic/project_nominal_index_spec.cr` first. Preserve the
   existing one-unit suite unchanged. The first positive is a root module
   reopening around `require "./child"`: register `Root::Before`, then the
   child's `Root::Child`, then `Root::After`; repeat the require and prove the
   child contribution appears once. Query a clean root-authored
   `Root::Child` path and prove it finds the child-owned slot.
2. Add the nested DFS discriminator with direct file-level requires only:
   root `Before → require child → After`; child `ChildBefore → require
   grandchild → ChildAfter`; grandchild declares `Grandchild`. Require exact
   order `Before, ChildBefore, Grandchild, ChildAfter, After`. This rejects
   breadth-first replay while respecting the admitted CompileSession require
   slots.
3. Implement the narrow read-only count accessors in
   `src/adamas_v2/compiler/compile_session_types.cr` and
   `src/adamas_v2/frontend/syntax_tree.cr`: `unit_count`,
   `require_edge_count`, `parse_count`, `diagnostic_count`, and `node_count`.
   Check exact supported concrete classes before trusting them. Do not widen
   constructors or expose mutable backing arrays.
4. Add the project-qualified data and typed result types in
   `src/adamas_v2/semantic/project_nominal_index_types.cr`, then the
   independent public-snapshot validator in
   `project_nominal_input_validator.cr`. It checks count limits before the
   corresponding defensive-copy getter; it checks concrete
   `SourceRevision` before trusting `byte_size` and before reading `.bytes`.
   The byte cap is aggregate only. Capture-derived `CapturedUnit` key/count/
   digest invariants are constructor-backed; do not add unsupported mutation
   hooks to test them.
5. Refactor `NominalCapturedUnitInventoryCollector` in
   `src/adamas_v2/semantic/nominal_inventory.cr` into one explicit-stack
   collector with source-ordered declaration/require events, preserving the
   existing declaration list and legacy one-unit output. Project calls pass
   event/node/AST-depth limits and check capacity before processing, append,
   or stack push. Keep AST depth separate from require-graph depth.
6. In `src/adamas_v2/semantic/nominal_registration.cr`, extract the shared
   registration transition behind narrow `feed(fact, revision, arena_id,
   has_required_unit)` and `finish` operations. The one-unit facade must
   retain exact existing outputs, ordinals, and Unknown behavior. Project
   replay supplies the original per-fact revision/arena and maps owners by
   qualified refs; it must not synthesize a combined arena/inventory.
7. Add iterative require-event replay in
   `src/adamas_v2/semantic/project_nominal_event_replay.cr`, then immutable
   snapshot/query responsibilities in `project_nominal_snapshot.cr` and
   `project_nominal_query.cr`. Add the thin builder in
   `project_nominal_index.cr` and require it from `src/adamas_v2.cr` only
   after the types and dependencies are stable.
8. Add structural falsifiers from a valid snapshot: missing/extra parse,
   a parse supplied from a separately constructed same-unit revision (so its
   revision, bytes, and constructor-derived digest disagree with the captured
   unit), key/path mismatch, missing, duplicated or reordered require edge,
   foreign consumer revision/span, nonmember target, cycle, orphan unit,
   invalid declaration owner, foreign qualified ref, a namespace handle from
   another project snapshot, and exact-concrete-class refusal where applicable.
   Do not claim an independently mutated `CapturedUnit` byte count or digest;
   those values derive from its immutable revision in the supported
   constructor.
   Include arena-local equal-index refs, nested lexical owner paths,
   cross-unit reopenings, kind/generic conflicts, Unknown prefixes, and
   `TypeContext` remaining Unknown. A complete local graph must not produce
   the single-unit `RequiredUnitNotCaptured` reason solely because it contains
   a require.
9. Wire the new builder through the semantic aggregator without changing the
   legacy one-unit API. Keep CompileSession capture/resolver/readiness and all
   existing source-closure profiles unchanged.

## Source-closure profile transition

Only after production/spec inputs freeze, prepare a fresh opt-in status-only
profile `project-nominal-source-v1` using
`tools/candidate/compare_source_closure.py` and
`spec/frontend/check_source_closure_harness.py`. Its isolated output root is
`.cache/oracle/verification/project-nominal/source-closure/`. Preserve
`compile-session-source-v1`, `owner-static-method-source-v1`, and all older
profile identities, defaults, denominators, and output roots.

Discover and review the exact source roster/counts under a separately
configured source-census manifest and reviewed caps. Do not bind the census
profile to an arbitrary `ProjectNominalIndexBudget` instance: the semantic
index budget and source-closure discovery limits are distinct inputs and
consumers. Reuse only resource categories deliberately, with separately
declared values. After discovery, freeze measured member/edge/external-name
counts and test output-root isolation, cross-profile substitution, and each
cap at and beyond its boundary. Then run one fresh bounded Pin/candidate
parser-status census with immutable label, complete raw streams, and stable
input receipts. It is status evidence only, not AST parity, index correctness,
runtime, or bootstrap evidence.

## Exact DoD

Use the reviewed ignored helper
`.cache/oracle/verification/project-nominal/test-gate/preparation/project_nominal_gate.py`;
do not reuse or mutate the frozen CompileSession gate.

```sh
/opt/homebrew/Caskroom/miniconda/base/bin/python3.12 -I -B .cache/oracle/verification/project-nominal/test-gate/preparation/check_project_nominal_gate.py
/opt/homebrew/Caskroom/miniconda/base/bin/python3.12 -I -B .cache/oracle/verification/project-nominal/test-gate/preparation/project_nominal_gate.py --mode focused --preflight --label project-nominal-focused-20261006-01
/opt/homebrew/Caskroom/miniconda/base/bin/python3.12 -I -B .cache/oracle/verification/project-nominal/test-gate/preparation/project_nominal_gate.py --mode focused --run --label project-nominal-focused-20261006-01
/opt/homebrew/Caskroom/miniconda/base/bin/python3.12 -I -B .cache/oracle/verification/project-nominal/test-gate/preparation/project_nominal_gate.py --mode format --preflight --label project-nominal-format-20261006-01
/opt/homebrew/Caskroom/miniconda/base/bin/python3.12 -I -B .cache/oracle/verification/project-nominal/test-gate/preparation/project_nominal_gate.py --mode format --run --label project-nominal-format-20261006-01
/opt/homebrew/Caskroom/miniconda/base/bin/python3.12 -I -B .cache/oracle/verification/project-nominal/test-gate/preparation/project_nominal_gate.py --mode full --preflight --label project-nominal-full-20261006-01
/opt/homebrew/Caskroom/miniconda/base/bin/python3.12 -I -B .cache/oracle/verification/project-nominal/test-gate/preparation/project_nominal_gate.py --mode full --run --label project-nominal-full-20261006-01
```

The helper uses no-clobber labels: choose a fresh `YYYYMMDD-NN` suffix for
each new mode run, and use the same complete label for its preflight and run
pair. The structural checker command above validates the ignored gate without
launching Crystal.

The focused child must use the pinned Crystal executable
`.cache/oracle/crystal-73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/source/.build/crystal`
and exactly:
`spec/semantic/project_nominal_index_spec.cr`,
`spec/semantic/nominal_index_spec.cr`, and
`spec/frontend/compile_session_spec.cr`. All examples pass, project ordering
and cross-unit query assertions pass, and structural adversaries return the
declared typed outcomes. The exact format roster is the changed Crystal set:

- `src/adamas_v2.cr`
- `src/adamas_v2/compiler/compile_session_types.cr`
- `src/adamas_v2/frontend/syntax_tree.cr`
- `src/adamas_v2/semantic/nominal_inventory.cr`
- `src/adamas_v2/semantic/nominal_registration.cr`
- `src/adamas_v2/semantic/project_nominal_index_types.cr`
- `src/adamas_v2/semantic/project_nominal_input_validator.cr`
- `src/adamas_v2/semantic/project_nominal_event_replay.cr`
- `src/adamas_v2/semantic/project_nominal_snapshot.cr`
- `src/adamas_v2/semantic/project_nominal_query.cr`
- `src/adamas_v2/semantic/project_nominal_index.cr`
- `spec/semantic/project_nominal_index_spec.cr`

The `full` mode enumerates public specs using sorted
`rg --files spec -g '*_spec.cr'` output and checks exact before/after roster and
input stability. The legacy nominal-index and CompileSession specs run as
regressions but are formatted only if edited. Report the actual example counts
and source-census counts from their records; do not hardcode unmeasured totals
or promote parser status into semantic or bootstrap readiness.

## Rollback

Remove the project-index modules and aggregator requires; remove the narrow
count accessors; restore the previous collector walk and registration replay.
Keep the existing one-unit nominal-index and CompileSession behavior intact.
The later opt-in source profile can be removed independently without changing
the older profiles or CompileSession behavior.
