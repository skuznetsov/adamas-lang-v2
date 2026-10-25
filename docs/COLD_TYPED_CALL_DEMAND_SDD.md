# Cold Typed-Call Candidate Catalog SDD

**Status:** Provisional candidate-catalog facts and passive typed-call data types only. This contract does not admit typed call selection or semantic-instance publication.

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

## Passive typed-call data algebra

The file `src/adamas_v2/semantic/project_hir/project_hir_typed_call_types.cr` defines a passive value model. This increment adds no require seam, source resolver, unifier, body typer, worklist, or public analyze entrypoint. Constructors and result variants carry data; they do not authenticate source facts or prove a demand is closed.

- `ProjectHirTypeKey` has exact-class variants for primitive kinds `Int32` and `Bool`, and method-owned forall variables keyed by the exact `ProjectNominalNodeRef` plus zero-based parameter position. `ProjectHirTypeBinding` binds that variable to another supported key. The key validates that every method type binding belongs to its exact method declaration.
- A future provisional key contains the method declaration ref, substituted receiver key, ordered type and value bindings, ordered formal-to-actual mapping, argument type keys, block contract, and semantic options. Equality and hashing cover every field. Collections are copied on construction and access; semantic-option and diagnostic strings are returned as defensive copies so even an unsafe pointer mutation of an exposed string cannot mutate the stored value. Since declaration refs carry snapshot/revision/arena identity, `ProjectHirProvisionalMethodInstanceKey` is query-local; it is not a cross-run `DeclKey` or completed `MethodInstanceKey`.
- Candidate-set and resolved nested-call dependencies are stored separately from instance identity. A resolved nested-call edge carries its selected provisional target key. `ProjectHirBodyPending` additionally carries source-owned `ProjectHirPendingNestedCallRequest` records for calls whose target has not yet been selected; each retains the exact call-site object and derives its call ref without fabricating a target. The demand owner must authenticate those sites and later replace the pending request with a resolved edge or an explicit refusal/diagnostic. Dependency records never change key equality.
- Formal outcomes are separate from body outcomes. `ProjectHirFormalApplicable` retains the exact call-site object and candidate declaration ref plus bindings/mapping; it has no body result field. `NotApplicable` and `Unknown` retain reasons and source ownership. A body result may be checked, pending, unknown, or diagnostic. An overload's body/result failure cannot be used to discard it and select another formally viable overload.
- Budget and analysis variants describe future solver outputs: `Ready`, `Unknown`, diagnostic, ambiguity, or `BudgetExceeded`. They are constructible data records, not issuance authority. A future analyze boundary must resolve exact root sites internally, infer argument types from captured source, retain all relevant non-hook Unknown barriers, validate bodies and recursive dependencies, and close the requested SCC before publishing Ready. Work limits must return measured `BudgetExceeded`; an unfinished recursive entry is never Ready.

These type records do not prove primitive identity. A `ProjectHirPrimitiveTypeKey` may only be constructed by a later profile-bound primitive resolver after the application closure and resolved nominal identities have been checked for contradictions, aliases, reopenings, and unresolved relevant contributions. The source authority row previously measured for pinned Crystal 1.21.1 `src/primitives.cr` is 18,146 bytes, SHA-256 `62fe263764198ee4be5ca4a3f5f723686fb233ce2201212927aa911093de80cf`; that file identity is provenance, not evidence that this general parser has semantically parsed the file. `int.cr`, `bool.cr`, and `primitives.cr` must not be described as fully parsed core semantics. Unrecognized or conflicting relevant project contributions remain Unknown/refused. Site `scope` is a collector traversal lane; it alone does not make a nested call in a supported argument/body context ineligible.

The internal formal matcher may consume actual type keys only when supplied by its owning source-derived demand/body solver, together with the exact index, site, template, and snapshot. It must validate root/free/direct positional call form and formal/actual correspondence itself. The external analysis API must not accept caller-fed final type vectors. Later root declarations remain candidates regardless of source ordinal unless pinned behavior proves a declaration-before-use rule. Alpha-renaming comparisons use normalized shape under a declaration correspondence, not equality across distinct snapshot-local keys.

## Rejected claims in this increment

The catalog produces no `Ready`, `Found`, semantic `Absent`, overload selection, type inference, body validation, call-graph closure, specialization, or cache key. The data algebra includes a passive Ready variant but no source-owned analyzer can issue it yet. A present declaration template does not prove it is visible or applicable. A missing template does not prove no declaration can contribute through an opaque hook, unsupported syntax, or visibility context.

Any later typed demand must bind source-owned call-site and argument handles through the composing inventory/session. It must preserve every non-hook `Unknown` and every declaration-hook barrier until the exact required closure is reconciled. Candidate coverage/fingerprints are dependency witnesses, not semantic identity.

The eventual `MethodInstanceKey` must reuse the full key in `docs/SEMANTIC_SDD.md`: method declaration, substituted receiver, bound type/value arguments, formal argument mapping, argument `TypeKey`s, block contract, and semantic options. Declaration plus substitution alone is insufficient. Recursive body calls remain pending dependencies; no in-progress entry is a semantic result.

## Falsifiers and completion

The focused spec checks root `FunctionDef` and `MethodDef` declarations and calls, multiple root and nested/body sites, duplicate same-name declarations, an empty provisional query with retained barriers, a retained opaque barrier, foreign/stale/reconstructed sites, defensive copies, and a root callable `forall` event/site whose template and all barriers survive the query. The catalog API accepts no caller-fed type vector. The passive analysis algebra may represent Ready, but this increment has no analyzer capable of issuing it. The focused pinned semantic spec and formatter are the DoD; rollback removes only this additive contract, modules, and spec. No native admission or full-suite claim follows.
