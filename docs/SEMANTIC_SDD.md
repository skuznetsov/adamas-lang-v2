# Semantic Kernel SDD

**Status:** PROPOSED; no semantic resolver, type engine, macro engine, or semantic cache is admitted.
**Boundary:** Project-snapshot inputs through names, types, calls, inference, macro-visible semantic queries, and immutable semantic results. Parsing/source ownership is specified in [Frontend and Project Snapshot SDD](FRONTEND_SDD.md). Layout, ABI, lifetime, backend, and runtime behavior remain separate downstream contracts.
**Parent frontier:** [Compiler + LSP Frontier SDD](FRONTIER_SDD.md).
**Compatibility base:** Full Crystal 1.21.1 language and standard library at upstream commit [`73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef`](https://github.com/crystal-lang/crystal/tree/73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef), plus additive, opt-in language extensions. The pin stays fixed during ordinary SDD edits; changing it requires an explicit re-pin and relevant compatibility differentials.

## Problem and bounded evidence

The semantic core must give CLI, LSP, macro evaluation, and later layout one coherent answer to “which declaration/type/call is this?” while accepting useful editor queries over incomplete source. It must retain Crystal's source-order and macro reflection behavior, tolerate recursion without demanding whole-program completion, and never publish an answer whose inputs changed underneath it. v2 remains a module/spec scaffold; the old compiler checkout is dirty and in progress. The following old-source observations are evidence about design pressure, not runtime proof of a current failure.

| Source observation | Design pressure |
|---|---|
| Legacy HIR reconstructs union member storage from string names before later MIR registration consumes `ClassInfo.size` and field offsets. ([HIR union storage](../../adamas/src/compiler/hir/ast_to_hir.cr#L51564), [MIR type registration](../../adamas/src/compiler/mir/hir_to_mir.cr#L3463)) | Keep semantic type identity separate from representation facts; do not let one phase reconstruct another phase's identity from display text. |
| Legacy has structured semantic/generic identity types, but also name-only identity constructors; its call lookup key compares a rolling argument hash rather than the full argument vector. ([semantic type key](../../adamas/src/compiler/semantic/identity/semantic_type_id.cr#L64), [name-only constructor](../../adamas/src/compiler/semantic/identity/semantic_type_id.cr#L136), [lookup key](../../adamas/src/compiler/semantic/type_inference_engine.cr#L108)) | Make structured declaration/type identity authoritative. A hash may select a bucket, but structural key equality must check every resolution input; a collision cannot imply equality. |
| A legacy method-body in-progress key contains method and receiver identity but not argument/substitution inputs; its recursion guard can return `Nil`. The macro expansion cache is keyed by expression ID while expansion reads current owner/bindings. ([body key/guard](../../adamas/src/compiler/semantic/type_inference_engine.cr#L133), [guard](../../adamas/src/compiler/semantic/type_inference_engine.cr#L12791), [macro cache/use](../../adamas/src/compiler/semantic/type_inference_engine.cr#L2753)) | In-progress is not a semantic result. Recursion keys must include the complete method-instance inputs; macro reuse must include the event scope and bindings. These are source risks, not reproduced wrong answers. |
| The historical generic-owner record describes a late 8-to-16-byte layout discovery and separately records fixes/rejections around relayout and forcing. ([incident](../../adamas/docs/layout_freeze_proposal.md#L37), [recorded outcomes](../../adamas/docs/layout_freeze_proposal.md#L95)) | Semantic demands may be recursive and scoped, but a downstream finite layout cannot publish until its dependencies are complete. This document does not specify layout. |
| Legacy AST `ExprId` is a bare arena index; the frontend proposal already records file-arena replacement and offset changes. ([legacy ID](../../adamas/src/compiler/frontend/ast.cr#L24), [frontend SDD](FRONTEND_SDD.md#identity-and-cross-edit-mapping)) | Every live semantic fact that points at syntax must carry its snapshot/arena owner; normalized cross-run keys are a separate representation. |

Pinned-source anchors for validating candidate rules include [union construction](https://github.com/crystal-lang/crystal/blob/73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/src/compiler/crystal/program.cr#L437), [inferred type merge](https://github.com/crystal-lang/crystal/blob/73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/src/compiler/crystal/semantic/type_merge.cr#L37), [overload matching](https://github.com/crystal-lang/crystal/blob/73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/src/compiler/crystal/semantic/method_lookup.cr#L3), [method instance and block caching](https://github.com/crystal-lang/crystal/blob/73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/src/compiler/crystal/semantic/call.cr#L365), [syntactic ivar inference](https://github.com/crystal-lang/crystal/blob/73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/src/compiler/crystal/semantic/type_declaration_processor.cr#L131), [top-level declaration phases](https://github.com/crystal-lang/crystal/blob/73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/src/compiler/crystal/semantic/top_level_visitor.cr#L3), and [stable-ABI macro queries](https://github.com/crystal-lang/crystal/blob/73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/src/compiler/crystal/macros/interpreter.cr#L607), [constant-folded layout queries](https://github.com/crystal-lang/crystal/blob/73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/src/compiler/crystal/semantic/main_visitor.cr#L2740), and [generic-argument query checks](https://github.com/crystal-lang/crystal/blob/73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/src/compiler/crystal/semantic/type_lookup.cr#L256). The public Crystal 1.21 reference pages cited below explain user-visible syntax; tagged source is the exact-patch implementation authority. No differential was run for this draft.

## Admitted, rejected, and guarded

**Admitted now:** None beyond the existing scaffold. All algorithms below are candidates to falsify against the pinned compiler.

**Rejected shortcuts:** display names as identity; bare arena indices across revisions; “selected callee only” as a call-cache dependency; `Unknown` treated as missing or absent; one global fixed point that replays earlier macros against later namespace state; and whole-program inference/freeze before any useful query.

**Guard-only future:** cross-run semantic cache reuse, cross-edit declaration matching, incremental overload indexes, parallel demand solving, macro result caching, and editor inference. Enable each only after its normalized-result and invalidation falsifiers pass. A worklist budget or unsupported construct produces an explicit scoped result; it does not silently drop work or poison a reusable cache.

## Identity model

Live handles are snapshot-owned. Every dereference checks ownership, even where a foreign slot is in bounds. Cross-run identities are structured normalized keys for comparing or caching complete facts; they are not pointers and cannot dereference an AST or snapshot.

```text
SnapshotDeclRef = (SnapshotId, DeclSlot)
SnapshotTypeRef = (SnapshotId, TypeSlot)
SnapshotCallRef = (SnapshotId, CallSlot)
SnapshotExpansionRef = (SnapshotId, ExpansionSlot)

NominalSlotKey = (resolvedParentNamespaceKey, terminalIdentifier)
NamespaceKey = NominalSlotKey
RegistrationShape = (declarationKind, incomingGenericHeader?)
DeclKey = (SourceUnitKey, NamespaceKey, contributionKind, normalizedHeaderOrSignature,
           sourceOrdinal)
ContributionStateKey = (DeclKey, contributionDigest)
TypeConstructorKey = PrimitiveKey | Named(NamespaceKey) | TypeVariable(ownerKey, index) |
                     Union([TypeKey]) | Tuple([TypeKey]) |
                     NamedTuple([(orderedName, TypeKey)]) | Proc(...) |
                     Virtual(TypeConstructorKey) | Metaclass(TypeConstructorKey)
TypeKey = (TypeConstructorKey, [GenericArgKey])
GenericArgKey = TypeArgument(TypeKey) | ValueArgument(typeKey, normalizedConstant)
MethodInstanceKey = (methodDeclKey, substitutedReceiverKey,
                     boundTypeAndValueArguments, formalArgumentMapping,
                     argumentTypeKeys, blockContractKey, semanticOptionsKey)
ProvisionalTypeRef = (SnapshotId, TypeSlot)  # points to a reserved identity record, never embeds its body
```

`NominalSlotKey` reserves one nominal class/module/type-constructor slot by its resolved semantic parent namespace and terminal identifier. Declaration kind and incoming generic-header compatibility are checked against that slot; they do not partition lookup identity. In a closed semantic registry, compatibility is directional: a headerless reopening preserves an existing generic header, while an explicit incoming header must match the registered generic slot and cannot be added to a proven non-generic slot. A captured-unit inventory without ambient namespace closure treats an unobserved header as unknown rather than proving non-genericity. The syntactic declaration owner and resolved semantic parent are distinct. Reopenings retain separate ordered contribution identities. `RegistrationShape` records the compatibility facts for one contribution. Fields, method bodies, and reopening contributions remain separate `ContributionStateKey`s and dependency digests. Thus adding a field may preserve a nominal `TypeKey` while invalidating member, inference, and later layout facts. If the declaration's namespace/header identity actually changes, recompute without promising continuity. `DeclKey` is normalized evidence for cross-run comparison, not a promise that declarations remain the same after arbitrary edits or moves. `sourceOrdinal` is assigned in language-visible inclusion order, never worker completion order. If a key is ambiguous or its callable signature changes, discard correspondence and recompute. Runtime slot numbers, `SnapshotId`, `SourceRevisionId`, editor versions, and worklist sequence numbers never enter cross-run equality.

`TypeConstructorKey` describes only a finite semantic constructor and its explicit arguments; it never recursively embeds member/body facts. Reserve the constructor identity first and store completion/provisional/partial state in a snapshot-owned `TypeIdentityRecord`. Recursive references point to `ProvisionalTypeRef`; they do not expand the incomplete object graph into a new key. Unbound type variables retain their declaring owner/position. Ordered named-tuple keys, virtual types, metaclasses, and other Crystal constructors must be represented explicitly rather than falling back to display strings.

Each alias keeps its own declaration/source identity and points to a resolved target `TypeKey`; diagnostics and reflection can retain alias provenance while semantic equality follows the pinned language rules. A reopened class/module is one canonical namespace key with distinct ordered declaration contributions. A declaration contribution remains identifiable by its own `DeclKey`; merging does not erase source order or origin.

Union identity must follow Crystal's two relevant operations rather than one universal set normalization. Explicit union construction interns a canonical member identity; inferred `type_merge` flattens/deduplicates, expands finite aliases, maps `Void` to `Nil`, removes `NoReturn`, and joins eligible common ancestors. Equal-length tuple unions join pointwise; named-tuple joins require the same keys and preserve the left entry order. Keep semantic key equality distinct from display/presentation order; the latter is observable for named tuples and reflection and follows language/source operand order, never cache or worker completion. (`T?` is a language form for `T | Nil`, and `StaticArray` demonstrates a compile-time value generic argument; the [1.21 type grammar](https://crystal-lang.org/reference/1.21/syntax_and_semantics/type_grammar.html) and [union types](https://crystal-lang.org/reference/1.21/syntax_and_semantics/union_types.html) pages explain syntax/behavior.) `Nil` remains an ordinary semantic type/member where Crystal requires it. `NoReturn` is represented as a non-returning/bottom fact, not as missing information or a synonym for `Nil`; exact identity and display normalization are guarded by pinned differentials.

Generic identity includes both type arguments and compile-time value arguments (for example, a type parameter and an integer size parameter). Normalize value arguments only after evaluating them under the captured semantic environment; preserve the source expression separately for diagnostics. Bind receiver and class-method generic variables only as Crystal permits: a free method variable may be inferred in a class method while the enclosing receiver's type parameters remain unbound, and `Parent()` can differ from `Parent.new` when inferring a variadic parameter. These are compatibility cases, not a generic “infer all from use” rule ([explanatory Crystal 1.21 generics reference](https://crystal-lang.org/reference/1.21/syntax_and_semantics/generics.html)). A demand can allocate a provisional identity for its exact `MethodInstanceKey`/`TypeKey`, so recursive references can point to it before its body finishes. Provisional/unresolved is not `Nil`, `NoReturn`, or an empty union and must never be defaulted to one of them. A growing sequence of distinct keys is not recursion closure: when a generic generates an unbounded chain, terminate by the declared demand budget with `BudgetExceeded`, never merge different keys or cache the partial chain as complete.

## Namespaces, lookup, and calls

The internal semantic builder consumes parser-owned `NodeRef`s through the frontend's captured `BuilderView`: captured immutable bytes/configuration plus provisional namespace and event facts that may reveal further captured inputs. It cannot assume a frozen `ProjectSnapshot` while macro/type inquiries are still discovering the requested closure. External queries and authoritative published facts consume only the resulting frozen snapshot. Before authoritative ordinary lookup can claim absence or a final overload set, the builder completes the ordered declaration inventory required by that scope, including later methods/subclasses and applicable hook barriers; body inference remains demand-scoped. This is a declaration-inventory barrier, not a whole-project body-inference or layout freeze. The builder constructs ordered namespace contributions from roots, `require`s, reopenings, `include`/`extend`, declarations, and generated syntax in Crystal's source-visible order. Work may run concurrently, but namespace visibility and top-level execution order follow the pinned language order.

Name lookup returns a result with both the answer and the set of facts that made it the answer:

```text
LookupResult<T> = Found(T, CandidateSetKey) | Absent(CandidateSetKey) |
                  Unknown(UnknownReason, observedCandidates) | Error(DiagnosticKey)
CandidateSetKey = (namespace/scope key, queried name, visibility/context,
                   ordered candidates, negativeLookupDependencies, scopeEpoch,
                   inventoryStatus)
DeclarationInventory = Complete(scopeKey, orderedDeclDigests) | Partial(UnknownSet)
```

`Absent` and a final overload set are valid only after the relevant declaration inventory is complete. Crystal's declaration pass establishes classes/methods across the source-visible closure before ordinary body resolution; a later method or subclass can change a candidate set or virtual type even when its consumer body is untouched. This is a declaration-inventory barrier, not a whole-project body-inference or layout freeze. In a partial namespace, missing dependency, or budget stop, return `Unknown` with covered-known candidates, not absence or a final overload claim. Record positive and negative edges for namespace/member names, overload candidates, aliases, constants, type variables, and reflected member sets. Adding an overload or declaration can change resolution without touching the formerly selected callee; candidate-set or conservative scope-epoch invalidation must catch it.

Resolve a call in two steps. First compute its ordered visible candidate set and bind the call's receiver, visibility, positional/named arguments, defaults, splats, block presence/yield contract, and source context according to Crystal 1.21.1. Then apply the pinned overload ranking/conversion rules to that complete set. The cache dependency is the candidate-set fingerprint plus every binding/ranking input, including failed candidates and negative lookups, not only the winning declaration. Do not replace Crystal's partial specificity/ambiguity and documented ordering behavior with an invented total score. Keep call-site identity and source span separate from method-body specialization so equivalent instantiations can share a body only when Crystal semantics permit it. (The [Crystal 1.21 overloads](https://crystal-lang.org/reference/1.21/syntax_and_semantics/overloading.html) and [splats and tuples](https://crystal-lang.org/reference/1.21/syntax_and_semantics/splats_and_tuples.html) pages are explanatory documentation, not exact-patch implementation verification.)

`MethodInstanceKey` is the completed shared-specialization key: selected method declaration, substituted receiver, canonical type/value bindings, formal-to-actual mapping (including named/default/splat behavior), inferred argument types, and any block contract that affects body semantics. That contract may include block-body identity, yielded argument/result types, and relevant capture types; it is not just a `hasBlock` bit. If required block/capture facts are not yet known, create a call/context-owned provisional body record `(SnapshotId, provisionalContextOwner, methodRef, knownInputs, unresolvedInputRefs, dependencies, resultSlot)` before body evaluation. A recursive back-edge reuses that slot only within the same provisional context owner and when all currently known inputs structurally match: receiver, generic/value substitutions, formal-to-actual mapping, argument types, relevant lexical/block identity, capture-environment identity/types, and semantic/effect environment. Different known contexts or block identities get distinct slots or a typed budget result; equal-context recursion reuses its slot rather than allocating indefinitely. The provisional record permits inference to proceed without waiting for the result or inventing `Nil`/`NoReturn`. Do not finalize, compare across calls, or admit a shared `MethodInstanceKey` until its required inputs are known. Preserve Crystal's no-shared-cache path where applicable, including inline-yield blocks and captured `Proc` blocks whose return type is unknown. Once inputs resolve, finalize the key and share only if the pinned rules permit it. Include lexical owner/self, visibility, extension set, and other language options only when they affect body semantics or lookup; omit irrelevant caller identity so equivalent instances can deduplicate. Hashes may accelerate lookup, but equality compares every structural field to defeat collisions. Exact fields and equality rules remain subject to upstream tests, especially for blocks, macros, and compile-time values.

Reopened namespaces update the ordered candidate set. Aliases resolve to their target while retaining declaration provenance. Visibility changes, new overloads, added/missing `require` targets, extension hooks, and reflection over a member list invalidate the affected lookup edges. For a full Crystal build, do not replace syntactic language rules with “infer anything from call sites”: for example, instance-variable inference follows Crystal's syntactic/type-declaration restrictions and initialization rules, not an arbitrary constructor-call-site union. ([Crystal 1.21.1 type inference](https://crystal-lang.org/reference/1.21/syntax_and_semantics/type_inference.html#type-inference))

## Demand graph and inference

Semantic analysis is demand-driven. A request names roots such as a declaration lookup, call resolution, method body, type query, macro semantic inquiry, or downstream layout handoff. Demands pull dependencies; they do not require unrelated declarations or the entire project to finish.

```text
DemandKey = (demandKind, structuredTargetKey, semanticEnvironmentKey,
             builderId, capturedInputViewEpoch, effectScope)
DemandState = Discovered | Queued | Running | Waiting([DemandKey]) |
              Provisional(Approximation, dependencySet) |
              Complete(FactKey, dependencySet) | Partial(UnknownSet, dependencySet) |
              Failed(DiagnosticKey) | Cancelled
SemanticClosure = (builderId, inputViewEpoch, requestedRoots, demandStates,
                   facts, dependencies, status: Complete | Partial | Failed | Cancelled)
```

`Provisional` is an internal fixed-point approximation, distinct from semantic `Unknown` caused by incomplete source/input or unsupported behavior. A `Waiting` demand subscribes to its dependencies and is re-enqueued when one changes; it is not terminal. The final frozen input signature is not available until closure construction ends: provisional dedup uses the builder/input-view epoch; completed cache admission is resealed against the final snapshot signature and transitive dependency set.

Candidate solver:

```text
solve(builderView, roots, budget):
    enqueue roots in deterministic source/semantic order
    loop:
        drain ready demands in language order
        for each demand:
            if complete for this builder view/environment/effectScope: continue
            if active on the dependency path: add SCC back-edge to its reserved identity
            enforce work, depth, specialization, and expansion budgets
            discover demands and input/event requests; record all dependencies
            evaluate against current provisional approximations or subscribe as Waiting
            update private provisional state; enqueue reverse dependents on any change
        solve dirty SCCs with internal approximants, not by waiting for all members Complete
        if facts change, enqueue dependents; if inputs/events are requested, extend captured view and continue
    until no ready demands, dirty SCCs, newly discovered inputs/events, or changed dependents remain
    classify every root-reachable obligation Complete, Partial, Failed, or Cancelled
    freeze immutable results for roots and their transitive demand closure
```

Queue-empty is only quiescence, not completion. Waiting consumers must be reactivated when dependency facts change; SCC solving may discover more calls, generic instances, macro inquiries, or captured inputs and therefore re-enter the outer closure loop. A typed approximation lattice is required inside SCCs; unresolved provisional values are not complete facts. The queue's semantic ordering is stable across worker schedules. A parallel implementation may execute independent ready demands concurrently, but commits and macro-visible events are serialized by the coordinator's deterministic semantic order. Cache deduplication uses `DemandKey`, not hash-table iteration order. An SCC is not automatically an error: allocate provisional declaration/method identities, solve reference recursion under the pinned rules, and iterate type facts until stable. Type inference joins reachable branch facts using canonical union rules and applies syntax-defined narrowing on each branch; assignments invalidate affected refinements. Loops and recursive calls iterate their dependency SCC until stable or until a measured bound is reached. `NoReturn` marks a non-reaching path; `Unknown` marks an unproved path and must not be erased by a join. The Crystal-specific syntactic rules for instance/class-variable inference and initialization remain authoritative; generic call-site dataflow cannot silently broaden which upstream programs are accepted.

The solver returns only the requested closure. A method-body demand may be complete while unrelated project demands remain absent; the enclosing project snapshot separately records source-closure and capture status. A recursive reference type can have a finite semantic identity even when some later by-value layout is unsized. Layout is a distinct demand and may reject that cycle without invalidating the semantic type identity.

Budget exhaustion is deterministic and typed (`BudgetExceeded` with the unfinished demand and dependency path). CLI compilation fails if the requested code-generation closure is not complete. LSP may expose covered results as partial, but cannot report an unfinished call/type as absent or complete. Failed/partial results are not inserted into complete-result caches. A generic demand chain that keeps creating new specialization keys must fail this way; do not merge keys, spin indefinitely, or poison later requests.

## Macro events and semantic closure

Crystal macros may inspect semantic state and generate declarations, hooks, and further input demands. Snapshot construction therefore permits provisional parse/resolve/type work and macro semantic inquiries against an internal builder view. It does not require a frozen full snapshot before macros can make progress. Only stable captured inputs plus the requested semantic closure are published as immutable authoritative facts.

Macro expansion is an ordered semantic event, not a global “re-run every expansion until the whole namespace stops changing” rule. Pin the event model to Crystal 1.21.1: immediate hooks can observe an empty method list before a later class reopening; later reopenings must not retroactively change what an earlier macro saw. A `finished` hook observes the language-defined completed extension set at its barrier, which can require declaration discovery before the hook but does not imply that all method bodies, inference demands, or layouts are complete. See the pinned [macro hooks reference](https://crystal-lang.org/reference/1.21/syntax_and_semantics/macros/hooks.html).

```text
SemanticEvent = (orderedInclusionPosition, eventOrdinal, phaseKey, attemptOrdinal,
                 namespaceViewKey, eventKind, sourceOrigin,
                 state: Pending | Deferred | Complete | Failed)
ExpansionKey = (definitionDeclKey, definitionBodyDigest, callSiteKey, phaseKey, attemptOrdinal,
                namespaceViewKey, macroArguments, relevantSemanticFacts, extension/options,
                capturedEffectManifest, effectScope)
ExpansionRecord = (ExpansionKey, generatedSourceRevision, originMap,
                   declarations, hooks, dependencies, effectStatus)
```

Builder loop: capture inputs; advance the language-ordered event cursor; satisfy only semantic demands needed by the next event; attempt each event against its phase-specific namespace view. A deferred/missing-constant expansion may be retried in a later language-defined phase, with a distinct phase/attempt key; pinned-compatible macro effect execution counts must be tested rather than assumed exactly-once. Add generated declarations/hooks at the correct language position and satisfy resulting inventory/hook barriers. Never replay a completed immediate reflection event against a later scope just because a dependency changed. On a new project snapshot, rebuild the event sequence under that snapshot's ordered inputs. Reflection over a scope records a dependency on that exact ordered scope view (or its conservative scope epoch), so later additions invalidate cross-snapshot consumers without altering within-snapshot event history.

Expansion keys include the macro definition body digest, all semantic facts read by the macro, and the event-specific namespace view; cache admission also validates transitive dependencies, with hashes used only as indexes followed by structural/digest equality. A macro effect that cannot be captured may still run for compatible CLI semantics, but its result is non-reproducible and not cross-run cacheable. In LSP, effect-dependent facts are `RequestLocal(RequestId, EffectPolicyId)`; a later request cannot reuse them, even in the same project generation. It may reuse safe captured source/parse facts and re-execute under its own request/policy or return partial when policy disallows the effect. Request-local work cannot mutate a shared namespace after publication.

## Publication, invalidation, and handoff

```text
SemanticResult<T> = {
  snapshotId, projectGeneration, inputSignature, requestedClosureKey,
  effectScope, status: Complete | Partial | Failed | Cancelled,
  value: T?, unknowns, dependencySet
}
```

Builder facts are provisional until the snapshot coordinator admits them. Published facts are immutable and tied to the exact input signature, snapshot, requested closure, and effect scope. Before serving a query or publishing a derived fact, validate all those coordinates; an old request may finish against its captured snapshot, but cannot overwrite a newer current result. This follows the frontend coordinator and protocol contracts, not a new LSP response field.

Invalidation edges include source declarations and their namespace candidate sets; negative lookups; selected and rejected overload candidates; alias targets; generic constant/value arguments; type/constant queries; `responds_to?`/member enumeration/reflection; macro event views and expansion outputs; `require` winners and misses; ordered roots/inclusions; search configuration; and captured or request-local external effects. On change, invalidate affected dependent facts before admitting replacements. If precise edges are unavailable, bump the owning scope epoch and invalidate conservatively. A stable declaration anchor across an edit is not an exact semantic cache key.

The semantic-to-layout boundary is explicit and deferred: `TypeKey` and `MethodInstanceKey` contain no byte size, field offset, storage carrier, or calling convention. Some Crystal compile-time forms query layout, subject to source-position and stable-ABI restrictions. The following is a candidate internal demand interface, not a promise that each query form is user-legal in every macro, type expression, or generic argument:

```text
LayoutQueryKey = (TypeKey, Size | InstanceSize | Alignment | FieldOffset(fieldKey),
                  storageContext, targetKey, ABIOptionsKey)
LayoutQueryResult = Ready(value, LayoutFactKey, dependencySet) |
                    Waiting(LayoutDemandKey) | Unknown(reason, dependencySet) |
                    Failed(DiagnosticKey)
```

The later layout/ABI SDD defines the meaning and completion rules for that interface. This demand surface does not make every query legal at every source site: preserve Crystal's `stable_abi?` restrictions for macro `sizeof`/`alignof` and its staged constant-folding/generic-argument rules; unsupported or not-yet-folded forms retain the upstream diagnostic. A semantic macro records the returned `LayoutFactKey` and dependencies; if the result contributes to a generic value argument, its normalized value remains paired with the layout dependency that produced it. Target/platform facts belong to the captured snapshot. An unresolved size/offset is never replaced with a fallback estimate. If semantic expansion and layout form a cycle, expose the typed cycle to the pinned-language rule and either solve a supported SCC or return the specified error/unknown; do not publish guessed layout. `TypeKey` and `MethodInstanceKey` still contain no layout plan. The semantic core can state that a reference cycle has a valid semantic identity without claiming its by-value representation is finite. Backends cannot infer layout from names or a generic semantic type ID.

## Executable falsifiers

| Case | Required signal |
|---|---|
| Same generic type reached from an explicit annotation and a call; same method call reached through equivalent demands | Equal normalized `TypeKey` for the type; equal `MethodInstanceKey` only for semantically equivalent calls; one live handle per snapshot owner; no dependence on demand order. |
| Force equal lookup hashes for distinct argument type vectors | Full structural equality distinguishes vectors; overload result cannot be reused from the colliding entry. |
| Re-enter the same method/receiver with changed generic substitution or argument types | Distinct recursive `MethodInstanceKey`s or an explicit bounded failure; no false cycle and no provisional-to-`Nil` fallback. |
| Recursive inline/captured blocks have equal known inputs, then changed receiver/bindings/arguments, block identity, or capture environment/types while block result remains unknown—even at the same block source site | Equal known context under one provisional owner reuses its slot; changed known context uses a distinct slot or typed budget result; unresolved block/capture inputs never enter a shared key; no false merge or infinite equal-context slot allocation, and completed sharing follows pinned cache rules. |
| Expand one macro expression under different bindings, owners, or hook-time namespace views | Expansion keys differ when observed context differs; no expression-ID-only reuse. |
| Imported generic value changes from 8 to 16 bytes while the unchanged consumer remains open | If namespace/header identity is unchanged, nominal `TypeKey` may remain stable while `ContributionStateKey` and dependent facts change; layout is recomputed downstream, never patched into old facts. A changed declaration key has no continuity promise. |
| Supported macro/generic-value `sizeof` or `alignof` query versus a source form Crystal rejects at that phase | Legal query records a typed layout dependency and target; changing relevant inputs invalidates its value. The rejected form keeps the upstream diagnostic; no guessed size enters published facts. |
| Reopen namespace, alias, `Nil` union, and `NoReturn` path | Lookup order and normalized types match pinned Crystal; alias provenance survives while target equivalence is correct; absent, unknown, and non-returning remain distinct. |
| Recursive reference type versus recursive by-value layout demand | Reference recursion reaches finite semantic facts; by-value layout is left to the layout contract and later rejects only when its finite-size dependency is unsatisfied. |
| Add a later method/overload or subclass in another visible file after an unchanged caller; vary default, named, splat, block/yield, and lexical context | Declaration inventory completes before authoritative candidate absence/finality; candidate-set dependency changes despite untouched caller; `MethodInstanceKey` matches pinned behavior. |
| Macro reflects members before a later reopening; `finished` observes the completed extension set; generated declarations trigger `method_added` or another defined event | Earlier completed reflection is not replayed against final scope. Later deferred attempts and hook phases occur only where Crystal defines them; generated declaration order matches, without a global re-expansion fixpoint. |
| Edit a macro body without changing its normalized signature; invoke same macro expression under distinct owner/bindings | Body-content dependency changes expansion validity; contextual keys separate different outputs; no expression-ID or signature-only cache reuse. |
| Same-generation hovers A/B run an effectful macro whose external value changes without file/config notification | B cannot reuse A's effect-dependent facts; it reexecutes under B's request scope or returns partial. CLI closure may remain semantically complete while marked non-reproducible/non-cacheable. |
| Invalid dependency followed by repair; unresolved type/member later appears | First result is scoped partial/unknown; repair or appearance invalidates negatives and yields a new complete result; no poisoned fact survives. |
| Cold versus warm analysis on identical captured, replayable inputs | Compare normalized declarations, types, selected calls, diagnostics, and expansion outputs; no raw IDs. Untracked effects are excluded from warm/cold equality claims. |
| Reverse file discovery and vary parallel worker completion while preserving inclusion order | Normalized results and macro-visible source order remain pinned-equivalent; scheduling cannot reorder semantic events. |
| Generic template produces an unbounded chain of distinct specializations; forced budget exhaustion inside a recursive SCC | Work terminates with typed failure/partial status and dependency path; no complete cache entry or silent key merging is produced. |

Before differential execution, enumerate the exact pinned upstream corpus and feature gates and record the compiler artifact/target. Passing applies only to that enumerated coverage, not proof of the full language or stdlib. Compare source-observable semantics, not internal slot IDs or AST/MIR shape. Tests are future falsifiers; this SDD does not claim they have run.

## Open choices and entry gate

Genuine bounded decisions before implementation are: exact upstream artifact and target metadata used by the differential; candidate-set granularity versus scope-epoch invalidation cost; normalized representation of compile-time value arguments; deterministic work/recursion/macro budgets derived from corpus data; and editor policy for uncaptured macro effects. These choices cannot relax the fixed Crystal 1.21.1 compatibility base. The exact additive extension inventory is still open under the parent frontier.

Before implementing semantic behavior, validate the pinned source rules for alias/union normalization, generic arguments, overload selection, inference restrictions, recursion, and hook ordering; enumerate covered upstream tests; and write the smallest implementation plan around the generic-value imported-edit slice already proposed in the parent frontier. The first cold full-demand implementation establishes its baseline before semantic cache reuse, parallel solving, or performance claims. Later layout/ABI work requires its own SDD and falsifiers. This document is a candidate semantic contract, not an implementation plan or design seal.

## Related SDDs

- [Compiler + LSP Frontier SDD](FRONTIER_SDD.md): goals, shared laws, first bounded slice, and roadmap.
- [Frontend and Project Snapshot SDD](FRONTEND_SDD.md): source revisions, syntax ownership, input capture, LSP lifecycle, and publication.
