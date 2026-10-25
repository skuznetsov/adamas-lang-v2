# Cold Typed-Call Candidate Catalog SDD

**Status:** The provisional catalog, passive data algebra, internal formal matcher, primitive authority, and conditional body checker are implemented within the bounded profiles below. General semantic argument inference, overload selection, pending-call resumption, and semantic-instance publication remain open.

**Native scope (2026-10-25):** `NativeSliceCompiler` executes one
unambiguous root/free `forall` declaration when every type variable is bound by
checked Int32/Bool operands. Macro admission precedes selection; the actual
source body is lowered under those bindings and its result is checked. The
specialization memo stays local to the captured graph; unsupported competitors
and unresolved barriers refuse. General semantic
`Ready`, primitive-authority composition, and bootstrap remain open.

Ordinary three-child root runtime `If` is admitted in the existing
single source walk. Executable descendants retain exact call-site ownership;
declarations, macros, require/include hooks, root assignment families, and other
conditional forms retain their barriers. Callable-body assignment behavior is
preserved. Native tests execute both branches with generic calls and an inferred
Bool predicate in debug/release. Assignment and hook controls guard against
silently dropping declaration effects. Rollback reverts the collector and its
tests together.

The native-generic/inventory, call-graph, and candidate-catalog focuses passed
23, 39, and 5 examples respectively. The unfiltered suite passed 4,098 examples
with zero failures/errors/pending on pinned Crystal 1.21.1; the runner and five
affected source/spec inputs were unchanged across that run.

Reproduce with `python3 scripts/test.py --crystal <pinned Crystal 1.21.1> --temp-root <SSD scratch>`.
[Native integration tests](../spec/native/native_generic_free_function_spec.cr)
cover debug/release execution and terminal refusal controls;
[full raw output](</opt/mldata_ssd/adamas-v2/root-runtime-if-full-final-20261025-itz1227w/logs/full.stdout>) records the unfiltered gate.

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

The file `src/adamas_v2/semantic/project_hir/project_hir_typed_call_types.cr` defines a passive value model. Its constructors and result variants carry data; they do not authenticate source facts or prove a demand is closed. The separate `ProjectHirTypeUnifier` leaf below consumes this algebra for one candidate at a time; it adds no public analyze entrypoint, argument-type inference, body typer, worklist, or demand closure.

- `ProjectHirTypeKey` has exact-class variants for primitive kinds `Int32` and `Bool`, and method-owned forall variables keyed by the exact `ProjectNominalNodeRef` plus zero-based parameter position. `ProjectHirTypeBinding` binds that variable to another supported key. The key validates that every method type binding belongs to its exact method declaration.
- A future provisional key contains the method declaration ref, substituted receiver key, ordered type and value bindings, ordered formal-to-actual mapping, argument type keys, block contract, and semantic options. Equality and hashing cover every field. Collections are copied on construction and access; semantic-option and diagnostic strings are returned as defensive copies so even an unsafe pointer mutation of an exposed string cannot mutate the stored value. Since declaration refs carry snapshot/revision/arena identity, `ProjectHirProvisionalMethodInstanceKey` is query-local; it is not a cross-run `DeclKey` or completed `MethodInstanceKey`.
- Candidate-set and resolved nested-call dependencies are stored separately from instance identity. A resolved nested-call edge carries its selected provisional target key. `ProjectHirBodyPending` additionally carries source-owned `ProjectHirPendingNestedCallRequest` records for calls whose target has not yet been selected; each retains the exact call-site object and derives its call ref without fabricating a target. The demand owner must authenticate those sites and later replace the pending request with a resolved edge or an explicit refusal/diagnostic. Dependency records never change key equality.
- Formal outcomes are separate from body outcomes. `ProjectHirFormalApplicable` retains the exact call-site object and candidate declaration ref plus bindings/mapping; it has no body result field. `NotApplicable` and `Unknown` retain reasons and source ownership. A body result may be checked, pending, unknown, or diagnostic. An overload's body/result failure cannot be used to discard it and select another formally viable overload.
- Budget and analysis variants describe future solver outputs: `Ready`, `Unknown`, diagnostic, ambiguity, or `BudgetExceeded`. They are constructible data records, not issuance authority. A future analyze boundary must resolve exact root sites internally, infer argument types from captured source, retain all relevant non-hook Unknown barriers, validate bodies and recursive dependencies, and close the requested SCC before publishing Ready. Work limits must return measured `BudgetExceeded`; an unfinished recursive entry is never Ready.

These passive records do not prove primitive identity. A future caller may derive a `ProjectHirPrimitiveTypeKey` only from source-owned, exact-issuer primitive evidence; the authority leaf below does not itself produce a type key or close calls. Unrecognized or conflicting relevant project contributions remain Unknown/refused. Site `scope` is a collector traversal lane; it alone does not make a nested call in a supported argument/body context ineligible.

`ProjectHirTypeUnifier.match_formals(index, site, template, actual_type_keys, sources)` is an internal leaf, not an external analysis API. At this seam, `actual_type_keys` are explicit supplied inputs; this leaf does not prove that primitive keys were derived from captured argument expressions. A future owning demand/body solver must derive and authorize those keys from source before calling the matcher. No user-facing analyze API may accept caller-fed final type vectors. The matcher validates the exact index, snapshot, site, template, root/free/direct positional call shape, and formal/actual correspondence. Later root declarations remain candidates regardless of source ordinal unless pinned behavior proves a declaration-before-use rule. Alpha-renaming comparisons use normalized shape under a declaration correspondence, not equality across distinct snapshot-local keys.

## Bounded source-owned formal matcher

The additive `src/adamas_v2/semantic/project_hir/project_hir_type_unifier.cr` leaf classifies formal applicability for one exact source-owned candidate/site pair. Its admitted declaration shape is a root callable whose positional parameter restrictions name method-owned `forall` variables; its admitted call shape is a direct root/free positional call. Bindings are keyed by exact declaration identity and forall position, so equal spelling in another declaration is not interchangeable. An admitted matcher result carries ordered bindings and positional argument mapping only; it does not check the body or declared result. A supported arity mismatch or conflicting actual keys for a repeated variable is `NotApplicable`. Unsupported/concrete formal shapes and uncertain ownership, visibility, or binding forms are `Unknown`, so the candidate is not silently discarded. The call-site `UnexpandedHook` remains attached and undisposed; a formal result does not select an overload or make the call Ready.

The matcher accepts explicit `ProjectHirTypeKey` inputs for its internal leaf contract. Its current focused tests construct these keys directly. It does not infer actual argument types or authenticate primitive identity. The primitive authority below is implemented separately; a source-derived demand owner must still compose and authorize these facts.

## Rejected claims in this increment

The catalog and matcher produce no `Ready`, `Found`, semantic `Absent`, overload selection, source-derived type inference, body/result validation, call-graph closure, specialization, or cache key. The data algebra includes a passive Ready variant but no source-owned analyzer can issue it yet. A present declaration template does not prove it is visible or selected. A missing template does not prove no declaration can contribute through an opaque hook, unsupported syntax, or visibility context.

Any later typed demand must bind source-owned call-site and argument handles through the composing inventory/session. It must preserve every non-hook `Unknown` and every declaration-hook barrier until the exact required closure is reconciled. Candidate coverage/fingerprints are dependency witnesses, not semantic identity.

The eventual `MethodInstanceKey` must reuse the full key in `docs/SEMANTIC_SDD.md`: method declaration, substituted receiver, bound type/value arguments, formal argument mapping, argument `TypeKey`s, block contract, and semantic options. Declaration plus substitution alone is insufficient. Recursive body calls remain pending dependencies; no in-progress entry is a semantic result.

## Falsifiers and completion

The candidate-catalog spec checks root `FunctionDef` and `MethodDef` declarations and calls, multiple root and nested/body sites, duplicate same-name declarations, an empty provisional query with retained barriers, a retained opaque barrier, foreign/stale/reconstructed sites, defensive copies, and a root callable `forall` event/site whose template and all barriers survive the query.

The passive algebra spec covers exact-key identity, defensive copies, dependency separation, pending calls, and distinct formal/body/closure outcomes. The unifier spec covers repeated and ordered method-owned forall bindings, top-level and body call contexts, retained hook barriers, `NotApplicable` for supported arity/repeated-variable conflicts, later same-name candidates and unsupported concrete signatures remaining `Unknown`, unsupported binding forms, declaration-specific identity, and foreign/stale source handles. The unifier focus passed five examples with zero failures/errors/pending, and formatting passed both changed Crystal paths. It ran on the committed passive-type composition plus exactly the two unifier files: 2,689 safe files, with identical before/after map SHA-256 `2c77b23f2507c396988ce331726b1510e20959e52be463e17792d6dbd10a4128`. See the [unifier receipt](</opt/mldata_ssd/adamas-v2/native-typed-call-requalify-605720-20261024-01/unifier-focus-01/receipt.json>) and [focused stdout](</opt/mldata_ssd/adamas-v2/native-typed-call-requalify-605720-20261024-01/unifier-focus-01/spec.stdout.raw>). This focused leaf does not establish a full-suite, public analysis, native admission, or bootstrap result. Rollback removes only the additive type-algebra, matcher, and focused specs/doc changes.

## Primitive authority leaf

`ProjectHirPrimitiveAuthority` is a profile-bound fact issuer, not a core-library parser. It captures the locked `int.cr`, `bool.cr`, and `primitives.cr` rows through the authenticated pinned source environment; their hashes establish provenance only, not parsed or globally closed core semantics. It admits exact absolute `::Int32` and `::Bool` annotations, `_i32` decimal literals within the signed Int32 range, and Bool literals. Unsuffixed decimals, `_i64`, out-of-range integers, bare/other type syntax, and unary-negative expressions remain `Unknown`; general Crystal integer widening is outside this leaf.

Binding requires complete nominal declaration coverage, complete callable inventory coverage, and zero `Unknown` barriers in both. A same-name ordinary method cannot discharge a root `UnexpandedHook`: pinned prelude macros precede ordinary resolution, and the pinned `record(Foo)` / `record(Int32, sentinel : Int32)` probes still macro-expand with an ordinary `def record` present (retained run13/run15 evidence). Root and canonically rooted nested `Int32` / `Bool` contributions refuse through resolved nominal slots; unrelated `Other::Int32` stays distinct. Evidence is usable only with its exact authority and source snapshot. This leaf does not parse core semantics, resolve calls, type bodies, infer forall variables, select overloads, or publish `Ready`.

Qualification: pinned format checks and `crystal spec spec/semantic/project_hir_primitive_authority_spec.cr` passed 10 examples with zero failures/errors/pending over 2,691 unchanged safe inputs ([receipt](</opt/mldata_ssd/adamas-v2/primitive-authority-requalify-9d457-20261024-01/evidence/focus-05/focus.receipt.json>)). The strongest guards retain same-name `record` macro barriers, reject foreign/reconstructed evidence and mutated core bytes, and preserve the private core-binding roster after caller mutation. Changes to these source inputs or the locked profile require requalification. Rollback removes the two additive Crystal files and this documentation entry.

## Provisional source-owned body checking

The internal `ProjectHirTypedBodyChecker` checks a body under a supplied provisional instantiation whose declaration, signature, body, parameter bindings, positional mapping, profile, and method-owned substitutions it revalidates from the exact source snapshot. The initial linear profile admits parameter references and authority-issued absolute `::Int32`/`::Bool` annotations and `_i32`/Bool literals, with a final expression or final direct `return`. Unsupported forms remain `Unknown`; a supported declared-result mismatch is diagnostic. A nested direct call returns `Pending` with its exact inventory-issued site, with no resume operation. `BodyChecked` means only that the body fits that supplied context; it does not infer actual call argument types, select an overload, issue `Ready`, or establish native execution or bootstrap.

Pinned format checks and `scripts/test.py --crystal <pin> --temp-root <owned-SSD-root> -- spec/semantic/project_hir/project_hir_typed_body_checker_spec.cr` passed one focused example with multiple controls over 2,693 unchanged safe inputs ([receipt](</opt/mldata_ssd/adamas-v2/body-checker-requalify-cde5608-20261024-01/qualification-receipt.json>)). The controls cover supplied-context/source mismatches, unresolved forall keys, early returns, result mismatch, unsupported literals, and exact pending-site identity among two same-named calls. This qualifies the checker with the sealed primitive authority, without closing actual-argument inference or macro lookup. Source/dependency or pinned-profile changes require requalification. Rollback removes the two additive checker/spec files and this documentation entry.

## Integrated regression gate and next falsifier (2026-10-25)

At committed source state `b6d46c3dcd4532f2cbfcd27f8007b683d19921bb`, unfiltered `scripts/test.py --crystal <pin> --temp-root <owned-SSD-root>` completed naturally with 4,054 examples, zero failures/errors/pending, and exit 0. Root independently compared all 2,693 safe files (35,175,097 bytes) with the committed Git blobs and both run maps, checked the raw output and pinned executable, and confirmed that the owned process groups were absent. The [full receipt](</opt/mldata_ssd/adamas-v2/body-checker-full-gate-cde5608-20261024-01/evidence/full-suite-receipt.json>) has SHA-256 `f69bafdd875016aa7744baf11a9c3b99e5840fe613a2868614231602f8295a9f`; the [root review](</opt/mldata_ssd/adamas-v2/body-checker-full-gate-cde5608-20261024-01/evidence/root-review-receipt.json>) has SHA-256 `10bf1dfc3c5a3483c01b52fa0a87defe9516b2adab0222c52ffd614eacda2faf`. The verdict is ROBUST within that regression execution. Timeout cleanup was not exercised. Refresh after relevant source, spec, runner, input-set, or pinned-profile changes.

That historical gate exposed a native dispatch error: ordinary `record(7)` was accepted where pinned Crystal selected a prelude macro. Commit `694c152` added the [native macro admission guard](NATIVE_MACRO_ADMISSION_SDD.md), with 119 focused and 4,080 full-suite examples passing. It refuses macro-owned and unknown calls before ordinary resolution. Macro expansion, composition with this typed-demand pipeline, full Crystal compatibility, and bootstrap remain open.
