# Frontier SDD: selected TypeAlias Pin mapping

Date: 2026-10-11
Status: **VERIFIED within the two captured fixture profile and Python normalization checks only.**
Tested source state: base HEAD `9377730246908376880fceaed66859fd7c299a81` plus the exact mapper, checker, and fixture bytes listed in the [evidence packet](../.landmark/evidence/type-alias-pin-projection.json).

## Admitted profile

The captured forms are a direct `ModuleDef` TypeAlias with a relative one-segment Path RHS, and a direct `ModuleDef` TypeAlias with an ordered flat two-Path Union RHS. The Alias is a direct `NominalBody` child, that body is the final direct `ModuleDef` child, and the name is a relative one-segment Path. Mapping authenticates the exact source corridor and byte spans. Union mapping is admitted only as the immediate second Alias child with the captured two-arm ordering and `b" | "` source gap.

For each fixture, the complete normalized ModuleDef member and selected Alias component compare `Equal` with the independently captured Crystal 1.21.1 Pin graphs, and every candidate semantic role is accounted for. The checker also validates current V5 wire input, source/member/Pin identities, authenticated mutation controls, owner/name/Union helper-only refusals, and preservation of existing `SelfType` and `TypeDeclaration` mapping behavior. Synthetic helper controls are not Pin-parity evidence.

## Verification

The seven-child Python regression gate passed at the tested source state. The supported TypeAlias checker reported two fixtures and five source-owned helper control groups. The other passing children covered AST comparison, Enum normalization, named-call projection, named-call modifier source indexing, TypeAlias wire, and the current V5 loader. Exact result, runner, step stdout hashes, and captured inputs are indexed in the [evidence packet](../.landmark/evidence/type-alias-pin-projection.json).

Root independently audited the prepared, before, and after input snapshots: all were byte-equal with snapshot SHA-256 `1519f36357ad221ee9d70205d3d17494edddf810fa391fe35174a69ee06b3b4d`. The audit physically checked 2,982 rows across 2,808 files (75,858,557 bytes), raw receipts, process-group cleanup, and Python cache absence. This is a bounded before/after input check, not a continuous immutable window. Root's adversary verdict was **ROBUST within the selected fixture and falsifier profile**.

The earlier mapper RED showed both complete candidates refusing tree-free at `TypeAlias.kind` with `ConstructorMappingNotImplemented`. An intervening green-run attempt failed in checker setup because JSON array values were compared with tuple expectations before mapping; that was corrected, and it is not product behavior. The packet retains both records compactly.

## Refusals and limits

The mapper remains fail-closed for qualified or absolute Alias names, non-final or invalid owner chains, UnionType outside the direct Alias RHS, and unsupported Union shape. This does not establish all-Alias compatibility, broader source or trivia variants, whole-repository Pin parity, name resolution, alias semantics, lowering, runtime behavior, complete Crystal compatibility, or bootstrap. No Crystal compiler/capture rerun was part of this Python-only mapping gate.

Refresh this evidence if any bound implementation, validator, comparator, SourceIndex, schema/loader, or constructor-mapping dependency changes, or if the Pin schema, fixtures, runtime, execution environment, or regression roster changes. Documentation and evidence-index metadata edits alone do not claim a fresh execution. The broader `S0 → S1 → S2 → S3` objective remains active; the next local frontiers are private BeginRescue work and the open V5 epoch bridge.
