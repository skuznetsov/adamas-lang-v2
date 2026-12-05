# Effects, Escape, and Hybrid Memory SDD

**Status:** PROPOSED. The native instance path supplies a GC baseline. Hybrid placement and reclamation, ownership analysis, and concurrency contracts remain open.
**Purpose:** Specify the fact boundary for automating lifetime/storage decisions while preserving pinned Crystal behavior. This is an architecture contract, not an allocator implementation plan.
**Compatibility:** Full Crystal 1.21.1 plus its standard library at commit `73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef`, with additive gated extensions, as pinned in [FRONTIER_SDD.md](FRONTIER_SDD.md). Supported platform C/FFI contracts are required; cross-compiler Crystal binary interoperability remains a separate open contract.

## Goal and current evidence

The product target includes a hybrid stack of slab allocation, ARC, atomic ARC, and GC, selected using analyses that reduce manual ownership/lifetime work and may reduce compile-time and LLVM optimization work. The intended convenience and any advantage over Rust's borrowing model are hypotheses: compare representative programs and explicit guarantees. Runtime speed, compile time, LLVM time, memory use, and LSP latency are separate measures. No source label or selected analysis fact proves a benefit.

The current v2 native instance path provides a source-backed GC baseline for
the first shadow slice. The legacy `../adamas` checkout is dirty/in-progress.
The legacy excerpts below establish inspected source shape.

| Bounded observation | Pressure on this design |
|---|---|
| Legacy `MemoryStrategy` groups Stack/Slab placement with ARC/AtomicARC/GC reclamation labels, and its balanced selector consumes thread-sharing, FFI, cycle, and size facts. ([strategy axes](../../adamas/src/compiler/hir/memory_strategy.cr#L14), [selector](../../adamas/src/compiler/hir/memory_strategy.cr#L264)) | Represent placement, ownership operations, reclamation, tracing, and concurrency as distinct dimensions. Names alone do not promise a mechanism. |
| Legacy escape summaries and taint summaries are separate passes; taint seeds thread/FFI/cycle/mutable provenance, while escape recognizes returns, captures, field/index stores, yields, and unknown virtual calls. ([escape rules](../../adamas/src/compiler/hir/escape_analysis.cr#L202), [taint rules](../../adamas/src/compiler/hir/taint_analysis.cr#L266)) | Keep provenance/effects distinct from escape and ownership, with explicit coverage and unknown states. These source paths are not a general soundness proof. |
| Legacy slab helpers allocate/free by size class while frame push/pop are empty; non-Darwin ARC helpers are no-ops, and one local cleanup path is disabled. ([slab helpers](../../adamas/src/compiler/mir/llvm_backend.cr#L7613), [ARC helpers](../../adamas/src/compiler/mir/llvm_backend.cr#L7590), [cleanup path](../../adamas/src/compiler/mir/hir_to_mir.cr#L4559)) | A selector result must bind to a real target-specific implementation contract; do not treat these labels as safe fallback behavior. |
| Pinned Crystal source recursively determines pointer-scanning requirements; GC APIs expose controls, roots, finalizers, and disappearing links; `WeakRef` documents nondeterministic collection. ([pointer scanning](https://github.com/crystal-lang/crystal/blob/73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/src/compiler/crystal/codegen/types.cr#L48), [GC API](https://github.com/crystal-lang/crystal/blob/73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/src/gc/boehm.cr#L306), [WeakRef](https://github.com/crystal-lang/crystal/blob/73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/src/weak_ref.cr#L16)) | Scanning is not implied by high-level type kind; rooting, weak/finalizer behavior, and the exact linked collector belong in compatibility tests. |

## Proposed fact model

Effects describe information flow/reachability conditions that constrain plans; escape describes lifetime beyond a scope; ownership describes required value operations. None proves the other. A typed summary should make coverage visible instead of encoding missing information as false:

```text
Fact<T> = KnownPresent(value, evidence, dependencySignature, coverage)
        | KnownAbsent(evidence, dependencySignature, closedCoverage)
        | Unknown(reason, observedEvidence, missingDependencies)

EffectSummary = map<EffectKind, Fact<Provenance>>
EffectKind = ThreadShared | FFIExposed | ForeignRetained | CyclicReachability
           | Mutable | SecurityInfluence
ObservabilitySummary = map<ObservableOperation, Fact<Provenance>>
ObservableOperation = WeakReference | UserFinalizer | Resurrection | ObjectIdentity
                    | RawAddress | UnsafeConstruction | GCControl | ExplicitCollection

EscapeSummary = { lifetime: NoEscape(scope) | Escapes(destination) | Unknown(reason),
                  aliases, captures, stores, callTransfers, dependencies, coverage }
OwnershipSummary = { incoming: Borrow | Own | Copy | Move | Unknown,
                     outgoing: Borrow | Own | Copy | Move | Unknown,
                     cleanup: DropPlan | Unknown, dependencies, coverage }

MemoryPlan = { placement: Stack | Slab(region) | Heap | External(contract),
               lifetime: ScopeBound(scope) | RegionBound(region) | ReferenceManaged
                       | CollectorManaged(profile) | ForeignManaged(contract) | Unknown,
               ownership: OwnershipSummary,
               reclamation: ScopeExit | RegionEnd(region) | ARC | AtomicARC
                          | GC(collectorProfile) | External(contract) | Unknown,
               pointerEdges: { strong: EdgeFact, weakDisappearing: EdgeFact,
                               opaqueForeign: EdgeFact },
               collectorAllocation: GCScanned | GCAtomicPointerFree
                                   | GCWeakLinkAware(contract) | NonGC | Unknown,
               rootObligations: Set<RootObligation> | Unknown,
               pinning: PinContract | NotRequired | Unknown,
               initialization: Cleared | Uninitialized | APIRequired(mode) | Unknown,
               observability: ObservabilitySummary,
               sharing: Confined | Published(syncContract) | Unknown,
               dependencies }

RootObligation = Rooted(scope) | ForeignRoot(contract)
PinContract = Pinned(contract)
EdgeFact = NoEdges | Edges(shape) | Unknown
```

This is candidate vocabulary, not a requirement to introduce these exact public types. `KnownAbsent` is a closed-world conclusion for one effect kind only when evidence and dependency coverage include every relevant body, candidate call target, alias edge, macro expansion, and FFI/runtime boundary; an empty list of observed effects is not that proof. `KnownPresent` records the effect and provenance. Missing, open, or unsupported edges yield `Unknown`. A method without an applicable summary is `Unknown`. Hashes may index summaries, but structural keys and transitive dependencies determine equality/admission. Facts are scoped to a source/project snapshot, target, representation profile, and relevant runtime/FFI policy. A changed dependency invalidates affected downstream plans before replacement publication.

Taint/provenance is typed by meaning and flow edge: thread publication, FFI exposure/retention, cyclic reachability, mutation, and security/influence when supported. Every effect kind in the analyzed domain has a fact state: omitted kinds are `Unknown`, never implicitly absent. Positive observations may be recorded while coverage remains incomplete; only `KnownAbsent` with closed coverage certifies no such edge in the declared domain. It is not a single risk score and is not exclusively a security analysis. Escape analysis separately determines whether an address or value can outlive a candidate region. Ownership analysis separately determines borrow/retain/copy/move/drop obligations. For example, an FFI-exposed value may not escape if the call is proven non-retaining; unknown retention makes that conclusion unknown. Thread sharing may be known while mutation synchronization remains unknown.

Observability is another typed, per-operation summary, not a generic dependency bit: weak-reference registration, user finalizers/resurrection, object identity, raw-address exposure, unsafe construction, GC controls, and explicit collection each carry `KnownPresent`, `KnownAbsent`, or `Unknown` plus provenance and coverage. Omitted operations are `Unknown`, just as omitted effect kinds are. Unknown runtime/library/observer reachability blocks an optimization that could alter that operation and retains the supported baseline. A local `NoEscape` fact does not prove that another reachable body cannot compare identity, retain an address, inspect a weak link, or invoke GC controls. Positive known observations remain useful even when unrelated closure coverage is open.

## Independent plan axes and safety contracts

The freestanding handler experiment needs separate facts for dynamic
allocation and unwinding. Check each required absence over the reachable
call graph, including cleanup, indirect targets and runtime calls.
For a handler under a proposed `no alloc` or `no raise` contract, refuse
at an external call whose relevant effect is unknown. Typed failure
returned through an ordinary result path can coexist with a proven
no-unwind contract. A future check needs a closed positive call graph,
a transitive forbidden effect and a foreign call without effect evidence.

1. **Placement and lifetime:** Stack, slab region, heap, and externally supplied storage select where bytes reside; lifetime names the scope, region, reference manager, collector, or foreign owner that keeps them valid. Stack storage is scope-bound and ends at scope exit; it has no individual ARC release, so a stack object cannot receive an ARC/AtomicARC decrement. Slab storage is region-bound and is reclaimed at region end unless an explicitly modeled suballocator says otherwise. A region may also own child references that need drops, roots, or foreign releases before the region storage expires; those child cleanups do not change the region's storage-reclamation rule. Heap placement alone says nothing about lifetime or reclamation. An external buffer/object requires its foreign-owner contract. Stack or slab placement requires complete non-escape evidence for the selected scope/region; unknown escape cannot select either.
2. **Ownership operations:** Borrow, own/retain, copy, move, drop, and cleanup describe value transfer and lifetime obligations. Plans cover normal return, early return, exception/unwind, and callback boundaries. Internal cleanup/drop is not user `Reference#finalize`, and it cannot silently create RAII semantics.
3. **Reclamation:** ARC, atomic ARC, and GC describe reclamation mechanisms. Atomic ARC can protect a reference count across publication; it does not synchronize mutable object contents or prove race freedom. Non-atomic ARC requires a confinement/publication guarantee. Ordinary ARC cycles can leak; adding an atomic count does not solve cycles.
4. **Tracing, weak links, roots, and pinning:** These are independent obligations. `pointerEdges` records strong, weak/disappearing, and opaque foreign fields separately, so one aggregate may contain all three. An edge shape describes collector reachability and does not imply the absence of raw pointer words. Opaque foreign fields require an explicit FFI classification; an unclassified edge is `Unknown` and blocks both scan and atomic-allocation promotion. `collectorAllocation` records whether the selected mechanism is scanned, atomic under a proven pointer-free API promise, or explicitly weak-link-aware. `GCAtomicPointerFree` means there are no unregistered GC-strong pointer contents; an unregistered pointer-bearing slot cannot be treated as pointer-free. A WeakRef-style object may contain raw pointer bits registered as a disappearing link; that is a special weak-link-aware contract, not evidence that arbitrary pointer-containing atomic allocations are safe. The pinned [WeakRef implementation](https://github.com/crystal-lang/crystal/blob/73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/src/weak_ref.cr#L21) uses an atomic wrapper plus a registered disappearing link, so the representation requires that exact collector capability. `rootObligations` keeps an object reachable at specified compiler/foreign boundaries; `pinning` keeps its address stable if the collector can move it. A scanned value may still need explicit roots or pinning, and roots do not make an unscanned allocation trace its children. If the collector cannot represent the weak-link contract, keep that case on a compatible baseline. A `Pointer.malloc`-like allocation containing nested strong references needs a compatible scanned allocation unless the pinned atomic-allocation promise is proven. FFI callbacks, address-exposed objects, and values held across foreign calls may require scanning, roots, and pinning together.
5. **Effects and concurrency:** Sharing/FFI/cycle/mutation facts constrain legal plans but do not choose one by themselves. Reference-count synchronization does not make shared writes safe. A plan must name the required synchronization model or stay unknown/fail closed.

The axes may be factored internally, but no consumer may collapse them into one enum whose variants conflate location with lifetime. Proposed compatibility constraints include: Stack requires `ScopeBound` plus `ScopeExit`; Slab requires matching `RegionBound(region)` plus `RegionEnd(region)`; ARC/AtomicARC requires a release-capable managed allocation and may not release stack storage; GC requires a collector-compatible allocation mode, typed pointer-edge facts, any required roots/pinning, initialization contract, and compatible observability facts; External requires a declared owner/retention contract. Root obligations and pinning are independently composable; neither implies the other. Other combinations need an explicit proof and target evidence. A `MemoryPlanKey` depends on semantic identity, snapshot/input dependencies, escape/effect/ownership/observability facts, target and representation profile, collector/runtime profile, and call/FFI boundary. Caller context can change a transition without changing the callee's physical ABI; see [Layout and ABI Facts SDD](LAYOUT_ABI_SDD.md). If a memory choice changes headers, carriers, or source-visible geometry, it changes the representation profile and invalidates affected layout/ABI facts before publication.

### Unknowns, cycles, and compatibility

- Unknown escape never means non-escape. Unknown effect/provenance never means untainted. Unknown ownership or collector behavior never authorizes eliding a retain, root, pin, copy, or cleanup obligation.
- Fallback must be an actually implemented, pinned-compatible behavior for that target. Do not call a sentinel allocator, no-op ARC helper, or merely named `GC` path a safe fallback. If no compatible plan is known, reject that optimization or report an explicit unsupported/incomplete result rather than emitting unsafe code.
- Detect cycles over conservative reachable-object relationships, including nested generic values, closures/Proc captures, arrays/containers, unknown call edges, and foreign retention. A cycle crossing ARC/GC domains is not solved by an atomic count or one cycle-taint bit. Until a collector or explicit protocol covers the whole reachable cycle, keep the affected group on a compatible baseline or refuse the promotion.
- Preserve pinned observable behavior for `GC` controls, weak references, finalizer registration/order and possible resurrection, `object_id`/`same?`, raw addresses, `unsafe_construct`, pointer reallocation, initialization/zeroing, and foreign retention. In pinned Crystal, `GC.malloc` is cleared and scanned, while `GC.malloc_atomic` carries a pointer-free promise and is not cleared; size and trace correctness alone cannot justify replacing one with the other. Reallocation may move storage, so address invalidation is part of the API contract. WeakRef uses a disappearing link rather than a strong trace edge; treating every raw pointer as strong can suppress collection and change observable weak-reference behavior. GC collection timing need not be invented where Crystal leaves it nondeterministic; exact behavior of the selected linked collector and target artifact remains an explicit compatibility question. Do not promise that strong-reference liveness makes ARC/slab substitution transparent. ([pinned GC allocation contract](https://github.com/crystal-lang/crystal/blob/73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/src/gc.cr#L106), [reallocation](https://github.com/crystal-lang/crystal/blob/73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/src/pointer.cr#L353), [WeakRef disappearing link](https://github.com/crystal-lang/crystal/blob/73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/src/weak_ref.cr#L16))
- Collector finalizers are not deterministic destructors. No eager ARC/drop may invoke, suppress, or reorder a user finalizer unless pinned semantics and adversarial tests establish equivalence. Keep finalizer/weak/address-observable cases on a compatible baseline until that proof exists.

## Analysis and publication boundary

Effect, escape, and ownership summaries are derived from the semantic snapshot and explicit transfer summaries. Each summary has `Known` or `Unknown` per fact family, evidence provenance, dependencies, and a bounded coverage statement. Calls with incomplete overload sets, dynamic dispatch, missing FFI contracts, unknown aliases, or incomplete macro expansion widen affected facts to `Unknown`; they do not inherit an optimistic default. Better summaries may refine an unknown only in a new immutable analysis result.

Analysis is demand-scoped. A CLI memory plan is requested only for code being emitted and must close the transitive lifetime/effect/root/cycle/observability dependencies required for that plan. LSP queries may use partial facts for diagnostics/hover and must not force unrelated whole-program memory analysis. Partial editor facts never become backend allocation or reclamation authority. Requests/results remain bound to the captured snapshot and dependency signatures defined in the [Frontend SDD](FRONTEND_SDD.md); stale work cannot publish into a newer project generation.

Shadow analyses key summaries by sealed callable specialization and fact
family within the captured snapshot and analysis profile. Argument
and result slots are symbolic. Runtime values and caller paths leave the key
unchanged. Discover the requested reachable graph from sealed call targets
under a finite work budget. Incomplete discovery yields `Unknown` for the
affected facts. Budget-limited results stay within the owning request.

Classify strongly connected components in that graph before evaluating
summaries. Treat each call within a recursive component, including a
self-call, as `Unknown` for the facts that depend on the edge. Preserve
positive facts established independently in a body or through covered
outgoing calls. An unresolved recursive edge blocks affected absence and
`NoEscape` proofs. Share one dependency set across a component for its
member bodies and call targets, including unresolved edges. Each summary
also records its coverage and any outgoing summaries it used. Changes
to those inputs invalidate affected facts. Defer fixed-point evaluation
until more precision is needed.

Plan publication is after all facts required by that plan are complete for its closure. An unknown may be an explicit supported result for an LSP view; it is not a complete `MemoryPlan`. Do not mutate a plan after code generation consumes it. If new dependency information arrives, invalidate and recompute affected facts before any new publication. Deterministic comparison applies to identical captured/replayable inputs; macros or external effects not captured remain non-reproducible and cannot be shared across requests/snapshots.

When MIR makes retain, transfer, drop, root, and unroot explicit, verify
each edited specialization against its sealed memory plan before publishing
the new revision. Track each resource across live control-flow paths. Every
exit covered by the plan must discharge each obligation exactly once or
transfer it as permitted by the contract. The verifier also checks that
required roots cover calls and other operations that can collect, even if
a rewrite would preserve the count of root operations. Until the verifier
exists, the shared IR editor admits optional edits only when the whole
specialization is free of explicit ownership and protection operations in
both revisions and the captured facts establish that both have no memory
obligations. This eligibility check covers control-flow edits. A refusal
retains the valid checkpoint.

Before publishing an edit, check new calls and recheck calls affected by
changes to targets, operands, or lifetime and effect dependencies. This
includes calls exposed by inlining. Use sealed summaries for all resulting
targets and apply them to the candidate operands' provenance, lifetimes,
and transfer permissions.
Reuse an input summary only while its callable body, ABI profile, and
effect dependencies still match. A required summary that is missing,
stale, or `Unknown` makes the editor keep the input checkpoint. A known
effect that introduces an obligation must pass the same publication checks
as an explicit memory operation.

## First bounded memory slice

The [test-only receiver report](../spec/support/native_instance_emission_observation.cr)
reads a sealed
[`ProjectNativeInstanceEmissionPlan`](../src/adamas_v2/native/project_native_instance_emission_plan.cr)
at the native backend handoff. The
[instance program builder](../src/adamas_v2/semantic/project_native_instance_program.cr)
resolves local aliases to allocation IDs and records the receiver and
method IR on each invocation. The program validator checks those bindings
against the captured source. The
[`ProjectNativeInstanceSliceCompiler`](../src/adamas_v2/native/project_native_instance_slice_compiler.cr)
binds the validated program to the target and runtime facts in the plan.

The report pairs each known receiver ID with the invocation's source call
and method declaration. It records the source snapshot, ordered unit keys,
and toolchain manifest digest. Escape is `Unknown` for every allocation.
Storage selection and root edits require the publication checks above.

The [handoff spec](../spec/native/native_instance_product_integration_spec.cr)
checks `[0, 1, 0]` and `[1, 1, 0]` for the two alias fixtures. It resolves
the reported source calls and method declarations in the captured snapshot.
Both plans emit two scanned allocations and one static table with two slots,
registered by one `GC_add_roots` call. The emitter keeps the references rooted
until process exit. The oracle checks executable results against pinned
Crystal. The two objects stay reachable throughout those runs, so runtime
behavior supplies no escape or reclamation discriminator for them.

For each fixture the spec compares the actual file supplied to `llvm-as` in
debug with the report enabled and disabled. The inputs must be byte-identical.
Appending valid LLVM metadata to the staged input must change the bytes and
still let the build finish. A separate check compares debug and release with
the report disabled, before the optimization pipelines diverge.

### First reference-flow and escape inputs

Start with a reference returned from a statically selected instance
method and consumed as a receiver. Accept exact source class identities in
the method signature and lower the returned reference, the call result,
and its later use. The first pair creates `Counter.new(11)` and
`Counter.new(37)` as `first` and `second`. In
`chosen = first.forward(second)`, the method
`forward(other : ::Counter) : ::Counter` returns `self` in one program
and `other` in the other. With `bump` reading the initialized field
and adding an `Int32` argument, `puts(chosen.bump(1))` prints 12 or 38.
The shadow query derives the allocation by applying the method's return
flow to the call operands. A mutation that ignores the transfer or always
chooses `first` must fail. Require `Unknown` when budget exhaustion leaves
a transfer uncovered. Compare cold recomputation and warm queries across
query orders on the fact states, values, coverage, and normalized
dependencies. Use the derived provenance for subsequent taint queries.

For escape, use `fresh = Counter.new(value)` inside the same method scope
in both programs. The local case returns `fresh.bump(1)` as `::Int32`.
The escaping case returns `fresh` as `::Counter` and the caller invokes
`bump(1)` on it. With `value = 11` both print 12. Their shadow facts
must distinguish `NoEscape(scope)` from `Escapes(caller)`. Preserve the GC
baseline while checking that distinction. An always-`NoEscape` mutation
must fail even though the two programs produce the same output.

The four probes produced those stdout values on pinned Crystal 1.21.1.
The debug CLI at `f90ae96` on `aarch64-apple-darwin25.6.0` ran the direct alias control
(`chosen = first`, output 12). It refused all four probes without
publishing an artifact. The
[instance inventory](../src/adamas_v2/semantic/project_native_instance_inventory.cr)
refused each signature with a class reference as outside the scalar
carrier profile. The local allocation probe reached the
[method lowerer](../src/adamas_v2/semantic/project_native_instance_ir.cr),
which requires a single supported binary `Int32` expression.

Foreign retention, thread publication, and recursive retention each need
lowered inputs that express those edges. Hand-built summary graphs can
check the analysis algorithms. Once recursive reference flow is admitted,
add a mutually recursive pair that changes a scalar counter on each call.
One body retains the argument directly. Its retention is known and its
caller's retention through the recursive edge is `Unknown`. Both block
`NoEscape`, and the changing counter creates no new summary keys. Remove
the retention while keeping the recursion. Retention becomes `Unknown`
for both. Break the cycle to close the now-local case and prove
`NoEscape`. Each edit invalidates the affected summaries.

Use those facts to qualify a later explicit ownership contract at public
and foreign calls, with inference inside the checked body. Compare a
call that borrows bytes for the duration of the call with one that takes
ownership. Exercise a use after transfer and an attempted retention of
the borrowed bytes. Track mutation permission independently of transfer.
Reuse the checked contract in caller dependencies and ABI validation.

| Future falsifier | Required signal |
|---|---|
| Local value versus return, closure capture, field store, and unknown virtual call | Only the genuinely local case can be proven `NoEscape`; unknown call/capture paths block stack selection. Recovered edits invalidate the old summary. |
| FFI call with known non-retaining contract versus missing/retaining contract | Only the declared, covered boundary refines retention; unknown or retained pointers preserve root/pin/lifetime obligations. |
| Thread-published immutable value versus shared mutable value | Atomic reference-count selection does not erase the separate data synchronization requirement; absent synchronization stays unknown/diagnosed. |
| Nested references inside `Pointer.malloc` aggregate versus a proven pointer-free aggregate | Trace shape distinguishes scanned allocation from atomic/pointer-free allocation; type name alone cannot decide. |
| Strong references versus `WeakRef` disappearing links in otherwise similar aggregates | Preserve the explicit disappearing-link registration and collector contract; raw pointer representation alone cannot promote weak edges to strong ones or justify a generic atomic allocation. |
| Rooted foreign value versus pinned foreign value under a moving collector | Root and pin obligations compose independently; satisfying one does not discharge the other. |
| Direct, nested-generic, container, closure-capture, and cross ARC/GC cycles | Unknown graph edges cannot be omitted; no cross-domain reclamation promotion without a whole-cycle proof or compatible baseline. |
| Cleared/scanned allocation versus uninitialized pointer-free allocation; realloc may move | Preserve each API's initialization and tracing semantics. Reallocation refreshes address-dependent facts and callers cannot retain an invalidated old address. |
| Finalizer observes `GC.disable/enable`, explicit collection, weak link, resurrection, object identity, `unsafe_construct`, or exposed address | Optimized plan preserves pinned observable behavior, or the case remains on compatible baseline; cleanup/drop never impersonates finalization. |
| Exception/early return and C callback retaining a value | Every owned/rooted resource is released or retained according to ABI contract on all exits; user finalizer behavior remains distinct. |
| Before the MIR verifier exists, an optional pass deletes a drop, introduces a root, or redirects a live exit around cleanup | The shared editor rejects each candidate and retains the input checkpoint. A legal edit in a specialization proven free of memory obligations still passes. |
| An optional pass redirects a call that takes a short-lived borrow to a same-ABI callee that retains it, or to a target with missing or stale facts | The editor checks the resulting target and operands and retains the checkpoint. A control with a behaviorally equivalent sealed non-retaining target and compatible obligations passes. |
| With the MIR verifier, an optional pass deletes a drop on one live typed-failure exit or removes a required root across a collecting call | The verifier rejects the edited revision before LLVM codegen and retains the valid checkpoint. |
| Change one dependency/FFI summary while consumers remain open in LSP | Only affected shadow facts invalidate; partial LSP facts do not become codegen plans. |

After this shadow slice, promotion to any allocator or ownership rewrite requires separate differential runtime tests and a target-specific compatibility argument. Benchmark each dimension separately: analysis/compile time, LLVM optimization time, executable runtime, allocation/retention/peak memory, LSP latency, and diagnostic precision. Use cold/warm baselines, realistic workloads, and per-analysis/per-optimization ablations; set no numeric target until the pinned target and baseline are recorded. A compile-time reduction is not a runtime speedup; less LLVM work is not by itself a product or novelty claim.

## Rejected shortcuts, risks, and open contracts

**Rejected shortcuts:** one `MemoryStrategy` enum for placement and reclamation; treating false/default summary flags as proof; stack or slab on unknown escape; considering atomic ARC a data-race solution; assuming RC handles cycles; assuming every GC label scans/root-protects; turning cleanup into user finalization; or changing policy because a microbenchmark appears faster without compatibility falsifiers.

**Largest risk:** a false `NoEscape` or pointer-free conclusion can create use-after-free or an untraced pointer, while a wrong finalizer/weak/address assumption changes observable behavior. The shadow-only slice and explicit `Unknown` coverage are intended to attack this before allocator switching. If an unknown flows to a promoted plan or a pinned observable case changes, the proposed contract is insufficient.

**Open, bounded decisions:** selected target and linked collector/backend artifact; thread/fiber publication and synchronization model; the supported FFI retention/root/pin declarations; cycle policy across reclamation domains; how extensions expose optional ownership controls; and representative workloads/measurement thresholds. These choices do not reopen the confirmed product goal of an automated hybrid memory stack. Full Crystal/stdlib behavior remains the compatibility oracle; extension inventory and exact performance levels remain open.

Before production memory behavior changes, enumerate the pinned upstream memory/FFI/GC cases to be exercised, pin the executable collector/runtime artifacts for the target, define unit and runtime falsifiers for each selected axis, and implement the shadow analysis before enabling allocation/lifetime transformations. Verify each target boundary as it is added; a passing summary/schema test alone does not establish safe reclamation.

## Related SDDs

- [Compiler + LSP Frontier SDD](FRONTIER_SDD.md): product goals and staged roadmap.
- [Frontend and Project Snapshot SDD](FRONTEND_SDD.md): immutable inputs, dependency freshness, and publication.
- [Semantic Kernel SDD](SEMANTIC_SDD.md): canonical identity, demand solving, and effectful macro inputs.
- [Layout and ABI Facts SDD](LAYOUT_ABI_SDD.md): representation profiles and ownership/root obligations at boundaries.
