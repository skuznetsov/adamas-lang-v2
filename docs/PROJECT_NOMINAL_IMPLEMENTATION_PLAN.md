# Project Nominal Inventory Implementation Plan

**Status: VERIFIED only within the implementation and evidence scopes below.** This record describes [Project Nominal Inventory and Cross-Unit Query](PROJECT_NOMINAL_SDD.md) built on the committed CompileSession baseline `34a21d51f003cc458fc0df44be34fdb6c62a11db`. Slice A's require-once validator update permits an authenticated back-edge to an already captured unit in the measured graph; final focused (47 examples), dynamic full (78 specs / 1,207 examples), and exact four-path format gates passed at the recorded dirty source bindings in [the compatibility packet](../.landmark/evidence/project-require-once-compatibility.json). This evidence covers the measured capture and nominal replay only. Source-status counts, AST parity, runtime, and bootstrap remain separate claims.

## Implemented ownership and sequence

The following sequence records the completed implementation; it is not a list
of pending work.

1. Added `spec/semantic/project_nominal_index_spec.cr` first. Preserve the
   existing one-unit suite unchanged. The first positive is a root module
   reopening around `require "./child"`: register `Root::Before`, then the
   child's `Root::Child`, then `Root::After`; repeat the require and prove the
   child contribution appears once. Query a clean root-authored
   `Root::Child` path and prove it finds the child-owned slot.
2. Added the nested DFS discriminator with direct file-level requires only:
   root `Before → require child → After`; child `ChildBefore → require
   grandchild → ChildAfter`; grandchild declares `Grandchild`. Require exact
   order `Before, ChildBefore, Grandchild, ChildAfter, After`. This rejects
   breadth-first replay while respecting the admitted CompileSession require
   slots.
3. Implemented the narrow read-only count accessors in
   `src/adamas_v2/compiler/compile_session_types.cr` and
   `src/adamas_v2/frontend/syntax_tree.cr`: `unit_count`,
   `require_edge_count`, `parse_count`, `diagnostic_count`, and `node_count`.
   Check exact supported concrete classes before trusting them. Do not widen
   constructors or expose mutable backing arrays.
4. Added the project-qualified data and typed result types in
   `src/adamas_v2/semantic/project_nominal_index_types.cr`, then the
   independent public-snapshot validator in
   `project_nominal_input_validator.cr`. It checks count limits before the
   corresponding defensive-copy getter; it checks concrete
   `SourceRevision` before trusting `byte_size` and before reading `.bytes`.
   The byte cap is aggregate only. Capture-derived `CapturedUnit` key/count/
   digest invariants are constructor-backed; do not add unsupported mutation
   hooks to test them.
5. Refactored `NominalCapturedUnitInventoryCollector` in
   `src/adamas_v2/semantic/nominal_inventory.cr` into one explicit-stack
   collector with source-ordered declaration/require events, preserving the
   existing declaration list and legacy one-unit output. Project calls pass
   event/node/AST-depth limits and check capacity before processing, append,
   or stack push. `max_ast_depth` is whole-tree node-count height for every
   captured tree, including method/control branches that emit no nominal
   events; root height is 1, the cap passes, and cap-plus-one returns budget
   exhaustion. `max_unit_depth` counts edges in active first-seen DFS frames,
   with root depth 0; validate duplicate edges but do not push or charge an
   already-visited target. It is not longest DAG-path depth.
6. In `src/adamas_v2/semantic/nominal_registration.cr`, extracted the shared
   registration transition behind narrow `feed(fact, revision, arena_id,
   has_required_unit)` and `finish` operations. The one-unit facade must
   retain exact existing outputs, source-local `event_ordinal`, and Unknown
   behavior. Project replay supplies the original per-fact revision/arena and
   maps each ArenaId-stamped `NodeRef` to its `ProjectNominalNodeRef` owner;
   each fact also receives a distinct
   `project_event_ordinal` across declarations and require markers. Preserve
   every fact's original owner stamp. Kind/generic conflict diagnostics must
   include both original qualified declaration locations and both owner
   stamps, never the last inventory's ownership. Do not synthesize a combined
   arena/inventory.
7. Added iterative require-event replay in
   `src/adamas_v2/semantic/project_nominal_event_replay.cr`, then immutable
   snapshot/query responsibilities in `project_nominal_snapshot.cr` and
   `project_nominal_query.cr`. Add the thin builder in
   `project_nominal_index.cr` and require it from `src/adamas_v2.cr` only
   after the types and dependencies are stable.
8. Added structural falsifiers from a valid snapshot: missing/extra parse,
   a parse supplied from a separately constructed same-unit revision (so its
   revision, bytes, and constructor-derived digest disagree with the captured
   unit), key/path mismatch, missing, duplicated or reordered require edge,
   foreign consumer revision, nonmember target, forged back-edge, orphan unit,
   invalid declaration owner, foreign qualified ref, a namespace handle from
   another project snapshot, and exact-concrete-class refusal where applicable.
   Also prove that a caller-constructed, structurally self-consistent snapshot
   with the required ready/stable local-profile fields can be indexed as the
   captured bytes supplied to the builder; there is no CompileSession issuer
   identity, filesystem-currentness proof, or provider-context seal. Include
   whole-tree AST-height cap/cap-plus-one
   cases with the excess depth in an otherwise skipped method/control branch,
   and a shared require target first seen shallowly then encountered beneath a
   deeper active DFS branch to distinguish frame depth from longest DAG-path
   depth.
   Do not claim an independently mutated `CapturedUnit` byte count or digest;
   those values derive from its immutable revision in the supported
   constructor. A span paired with a foreign consumer revision is rejected by
   the `LocalRequireEdge` constructor, so a span-only forgery is not an
   independently reachable builder input.
   Include arena-local equal-index refs, nested lexical owner paths,
   cross-unit reopenings, kind/generic conflicts that report both original
   qualified source locations and per-fact owner stamps, Unknown prefixes,
   and `TypeContext` remaining Unknown. A complete local graph must not
   produce the single-unit `RequiredUnitNotCaptured` reason solely because it
   contains a require.
9. Wired the new builder through the semantic aggregator without changing the
   legacy one-unit API. Keep CompileSession capture/resolver/readiness and all
   existing source-closure profiles unchanged.

## Measured source-status profile

After the parser and spec inputs were frozen, the opt-in status-only profile
`project-nominal-source-v1` was measured with
`tools/candidate/compare_source_closure.py` and
`spec/frontend/check_source_closure_harness.py`. Its isolated output root is
`.cache/oracle/verification/project-nominal/source-closure/`. It preserves the
older `compile-session-source-v1`, `owner-static-method-source-v1`, and prior
profile identities, defaults, denominators, and output roots.

The reviewed manifest contains 85 members. Pin accepted all 85; the candidate
reported 7 Complete, 77 Unsupported, and 1 Rejected. The capture used a
separately configured source-census manifest and caps, not an instance of
`ProjectNominalIndexBudget`. Its 100 bound inputs remained stable across three
bounded commands with complete raw output (199,413 bytes total). This is
parser-status evidence only. It does not establish full-source AST parity,
project-index correctness for every production file, runtime, or bootstrap.
The immutable manifest, identity, closure, and terminal receipt are indexed in
[the evidence packet](../.landmark/evidence/project-nominal-index.json).

## Recorded verification

The focused pinned-compiler command was:

```sh
.cache/oracle/crystal-73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/source/.build/crystal spec spec/semantic/project_nominal_index_spec.cr spec/semantic/nominal_index_spec.cr spec/frontend/compile_session_spec.cr
```

It passed 57 examples with no failures, errors, or pending tests. The pinned
formatter passed the exact 12 changed Crystal paths. The dynamically enumerated
public suite passed 1,050 examples across 59 specs with no failures, errors, or
pending tests. Gate records and raw-stream hashes are indexed in the evidence
packet; these runs tested dirty precommit source/spec/tool inputs at
`ec479ca233df06f4ebfa4a7b30e29aaac49d1cff`. All seven final metadata paths
(this SDD and plan, `FEATURES.md`, `README.md`, `LANDMARKS.md`,
`docs/FRONTIER_SDD.md`, and the evidence packet) are documentation-only and
were not part of those tested bytes.

The reviewed ignored gate and structural checker are
`.cache/oracle/verification/project-nominal/test-gate/preparation/project_nominal_gate_v2.py`
and `check_project_nominal_gate_v2.py`. The frozen helper uses no-clobber
labels and a pinned Python interpreter; the commands and recorded labels are
indexed in the packet. A new capture must use a fresh label paired between
preflight and run. Structural validation does not itself prove execution.

## Rollback

Remove the project-index modules and aggregator requires; remove the narrow
count accessors; restore the previous collector walk and registration replay.
Keep the existing one-unit nominal-index and CompileSession behavior intact.
The later opt-in source profile can be removed independently without changing
the older profiles or CompileSession behavior.
