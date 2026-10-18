# Project HIR captured-closure inventory

Status: **VERIFIED within captured local declaration facts and annotation-based binding.** The 20-example focused spec, six-path combined formatter, 74-example combined focus, and 174-spec / 2,208-example full suite passed. Root review is ROBUST within that bounded scope. The actual CLI remains refused before native compilation; it is not evidence of an HIR consumer or bootstrap.

This slice generalizes the compiler-internal nominal HIR inventory over the already captured local project closure. It supersedes only the two-unit, one-`./lib`-require, one-call limits recorded in [the earlier Project HIR SDD](PROJECT_HIR_SDD.md); that document's evidence remains historical. It does not widen the deliberate direct nominal-class/method HIR contract.

## Authority and admitted facts

`ProjectHirSourceSnapshot.capture` remains the sole authority boundary. It builds from one complete `ParsedSourceSnapshot` and the existing validated `ProjectNominalIndexSnapshot`; only the local units and require edges already admitted by that capture may contribute. Require declarations can occur in dependency units, including transitively. This change must not duplicate resolution, closure, ownership, or budget validation.

The method inventory may cover any number of units within the existing capture budget. It admits direct root class declarations that are concrete, nongeneric, non-reopened, and identified by one relative root path segment. In those classes it admits multiple distinct direct public `self` methods, each with zero parameters and an explicit result annotation resolving through the captured nominal index. The annotation remains the sole result identity; bodies stay owned syntax handles and are neither inferred nor typechecked.

Inventory order is deterministic: visit source units by the stable identity tuple `(workspace_id, uri, resolution_root_id)`, then visit each unit's direct declarations in AST source order. Binding order is the root unit's direct top-level receiver calls in AST source order. Zero or multiple supported root calls produce a valid index. Dependency-unit top-level calls remain refused. A call must still be a direct parenthesized receiver call with zero arguments and must bind to an admitted method.

Method lookup uses a private, construction-only signature hash keyed by `(owner nominal key, method name, arity)`. The current admitted arity is zero. Duplicate keys reject inventory construction instead of depending on traversal order or scanning for a winner. `Found`, `Unknown`, `Absent`, and `InvalidReference` remain distinct lookup outcomes; an earlier uncertain inventory result must not be relabeled as global absence.

## Refused surface and non-goals

Keep existing refusals for incomplete, forged, stale, or foreign snapshots and handles; unknown/absent/invalid nominal references; reopened, nested, abstract, generic, aliased, non-class, or non-root owners; wrapped members; duplicate/overloaded signatures; non-public or non-`self` methods; methods with parameters or without an explicit nominal result; non-root calls; dependency calls; and calls with unsupported forms or arity. Unsupported unrelated top-level declarations or expressions remain refused.

This is source-owned declaration inventory and annotation-based call binding only. It adds no scalar type system, body inference, method-body checking, overload resolution, generic specialization, lowering, native consumer, execution, ABI promise, incremental reuse, or bootstrap-readiness claim. Capture budgets continue to bound closure size; this SDD removes incidental exact counts and path spellings, not those bounds.

## Falsifiers and verification boundary

The focused spec must prove a three-file root-plus-two-require closure with a require in a dependency, multiple supported methods, and multiple root calls; transitive dependency capture; valid zero-call indexing; deterministic method and call ordering when parse-map insertion order is reversed; and dependency-call refusal. It must retain or add missing/Unknown/reopened owner, missing method, wrong method/call arity, duplicate signature, and stale/foreign handle refusals. Existing typed lookup distinctions and annotation provenance remain covered.

Before production edits, the current focused spec must produce a valid RED: the new admitted closure/multiplicity cases fail while existing preservation controls continue to pass. GREEN requires the pinned S0/supervisor-v3 focused spec and formatter to pass with ordinary `CRYSTAL_PATH`. The independent verifier owns the final full-suite and actual CLI frontier; those results are not inferred from the focused HIR tests.

Evidence decays on any change to these HIR modules, the focused spec, capture/nominal-index behavior, toolchain, or test runner. Re-run the focused spec and formatter after owned-source changes; repeat independent full/CLI review when a bound source or capture contract changes. Rollback is limited to this SDD, the two owned HIR files, and the focused spec; preserve all unrelated changes.

## Observed evidence

The pre-production focused RED recorded 20 examples with two failures at the
old exact-count guards. The final focused GREEN recorded 20 examples, zero
failures/errors/pending ([receipt](</opt/mldata_ssd/adamas-v2/project-hir-closure-20261018-01/reports/project-hir-green-04.json>),
SHA-256 `7515d58218e390fd0d5bc32caecff1e58ed011c9ad4abdd3b4b83a597dc0bc51`).
The three-unit fixture includes both a diamond and a transitive dependency,
multiple methods/calls, inverse parse-map insertion order, and exact
owner/result identities. Zero-call indexing, dependency-call rejection,
duplicate signatures, missing methods, wrong arity, typed lookup distinctions,
and stale/foreign handles retain their guards. Refusal fixtures first assert
complete, stable, diagnostic-free local capture with no pinned sources.

The final combined gates ran at base HEAD
`8d39d0018545ff246d6458d3ba356edf323c7133` plus this slice and the concurrent
nominal receiver-expression change: six format paths, 74 focused examples,
and the literal 174-spec roster / 2,208 examples all passed with zero failures,
errors, or pending. The declared 552 source/test/config rows and seven tool
rows remained stable; these are declared inputs, not a complete process-read
closure. See [focus](</opt/mldata_ssd/adamas-v2/closure-verification-20261018-01/runs/green-20261018T010354.599067Z/steps/focused-spec/step-result.json>)
and [full suite](</opt/mldata_ssd/adamas-v2/closure-verification-20261018-01/runs/green-20261018T010410.973492Z/steps/full-spec/step-result.json>)
(full receipt SHA-256 `677ff8564e9b259b3269949e5e77f48827089ae12eaee95c7912019f3f9d5131`).
Root checked the changed inventory/binder, signature-key equality/hash inputs,
deterministic ordering, existing closure validation and raw gate results.
The worker review shares model lineage and is correlated; root's source and
result checks supply the additional review evidence.

The unchanged CLI capture exited naturally with status 1 at `bin/adamas-v2.cr`
bytes `[131,133)`, `ProcLiteral is outside an admitted expression owner`
([receipt](</opt/mldata_ssd/adamas-v2/closure-verification-20261018-01/runs/product-cli-20261018T010704.539839Z/steps/product-cli/step-result.json>)).
No native output directory was created. That frontend refusal is the return
frontier, not an HIR call-binding or bootstrap success. General HIR/MIR,
inference, lowering, hybrid memory, ABI, LSP, and S1 remain open.
