# Cold Typed-Call Candidate Catalog SDD

**Status:** Source-fact increment only. This contract admits provisional candidate discovery from an exact `ProjectCallableIndex`; it does not admit typed call selection or semantic-instance publication.

## Boundary

The catalog reuses the successful HIR snapshot, declaration inventory, and call-site facts already issued by `ProjectCallableIndex`. It adds no syntax walk and accepts no caller-supplied argument types, substitutions, candidate lists, or readiness claims.

`ProjectCallableCandidateCatalog.from_index(index)` accepts only the exact index class and retains its source snapshot authority. A site query accepts only the exact inventory-issued `ProjectDeclarationCallSite` object owned by that index and re-resolves its source handles in the index snapshot. Foreign, stale, or reconstructed sites are refused.

## Source facts

- A template retains the exact declaration event, declaration handle, optional captured signature handle, optional direct callable-body handle, and source/event ordinals.
- Callable events remain in inventory order. Same-name declarations, overloads, duplicates, root functions, and nominal methods remain separate facts. No winner is selected.
- A site query may return same-spelling templates as a provisional superset. It does not decide lexical visibility, receiver ownership, overload applicability, or whether an empty same-name list means absence.
- The catalog builds its private name-to-template buckets once from inventory order; each query returns a defensive copy. The passive public query/template records are not authority for later demand publication.
- Each template exposes the inventory's captured visibility and owner facts unchanged. The catalog does not filter by them.
- A root callable `forall` declaration remains the inventory-issued `MethodDef` event. Its final signature child is retained as the snapshot-owned `ForallTypeParameterList`; a matching root call site may query it only as a provisional same-spelling template. This composes source facts and does not bind type variables or establish applicability.
- Every call site and every inventory `Unknown` barrier remains available, including barriers unrelated to the queried spelling. Coverage stays the inventory's `Complete` or `Partial` state; even complete source accounting is not a closed name-resolution claim.
- Catalog and view arrays are defensive copies. Their handles remain bound to the originating snapshot.

## Rejected claims in this increment

No `Ready`, `Found`, semantic `Absent`, overload selection, type inference, body validation, call-graph closure, specialization, or cache key is produced. A present declaration template does not prove it is visible or applicable. A missing template does not prove no declaration can contribute through an opaque hook, unsupported syntax, or visibility context.

Any later typed demand must bind source-owned call-site and argument handles through the composing inventory/session. It must preserve every non-hook `Unknown` and every declaration-hook barrier until the exact required closure is reconciled. Candidate coverage/fingerprints are dependency witnesses, not semantic identity.

The eventual `MethodInstanceKey` must reuse the full key in `docs/SEMANTIC_SDD.md`: method declaration, substituted receiver, bound type/value arguments, formal argument mapping, argument `TypeKey`s, block contract, and semantic options. Declaration plus substitution alone is insufficient. Recursive body calls remain pending dependencies; no in-progress entry is a semantic result.

## Falsifiers and completion

The focused spec checks root `FunctionDef` and `MethodDef` declarations and calls, multiple root and nested/body sites, duplicate same-name declarations, an empty provisional query with retained barriers, a retained opaque barrier, foreign/stale/reconstructed sites, defensive copies, and a root callable `forall` event/site whose template and all barriers survive the query. The API must contain no caller-fed type vector and no `Ready` result. The focused pinned semantic spec and formatter are the DoD; rollback removes only this additive contract, modules, spec, and require seam. No native admission or full-suite claim follows.
