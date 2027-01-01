# Effects, Escape, and Hybrid Memory SDD

**Status:** PROPOSED. The native instance path supplies a GC baseline for method allocations with scalar or reference results. A bounded escape query distinguishes the two source lifetimes. Queries record sealed field effects, strong-field retention, the origin of a reference at each supported getter call, publication to one joined source thread, and foreign exposure and retention. A shadow escape query follows strong fields from the object retained in a private TLS key, including self-links and mutual cycles. A shadow placement query combines escape and field-effect facts with measured layout and reports outstanding proofs. An internal optimization can forward scalar and strong reference fields without changing placement. One pinned FFI boundary checks a private TLS key's lifecycle. Hybrid placement and reclamation, general ownership analysis, and general concurrency contracts remain open.
**Purpose:** Specify the fact boundary for automating lifetime/storage decisions while preserving pinned Crystal behavior. This is an architecture contract, not an allocator implementation plan.
**Compatibility:** Full Crystal 1.21.1 plus its standard library at commit `73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef`, with additive gated extensions, as pinned in [FRONTIER_SDD.md](FRONTIER_SDD.md). Supported platform C/FFI contracts are required; cross-compiler Crystal binary interoperability remains a separate open contract.

## Goal and current evidence

The product target includes a hybrid stack of slab allocation, ARC, atomic ARC, and GC, selected using analyses that reduce manual ownership/lifetime work and may reduce compile-time and LLVM optimization work. The intended convenience and any advantage over Rust's borrowing model are hypotheses: compare representative programs and explicit guarantees. Runtime speed, compile time, LLVM time, memory use, and LSP latency are separate measures. No source label or selected analysis fact proves a benefit.

The experimental [ownership profile](#counted-local-ownership-and-joined-borrows)
supports local ARC, atomic ARC and count elision for closed objects,
including acyclic graphs with immutable reference edges, Int32 updates
and one joined reader.
The [bounded stack profile](#bounded-main-stack-placement) can also omit
heap requests for small graphs that live within main's frame, including
cycles formed by direct reference stores and one scoped reader.
The current v2 native instance path provides a source-backed GC baseline for
the first shadow slice. The baseline retains slot contents until exit.
The opt-in [last-use policy](#last-use-of-native-roots) shortens binding
lifetimes without changing placement or table registration.
The opt-in [reuse policy](#reuse-of-retired-root-slots) also lets
non-overlapping bindings share table space.
The opt-in [branch policy](#runtime-retirement-of-unselected-factory-roots)
uses the returned slot address to retire roots exclusive to other factory
results. The opt-in [dynamic reuse policy](#dynamic-reuse-of-branch-slots)
lets later constructors reuse those slots during the original reservation.
The opt-in [factory policy](#reusing-a-cleared-range-in-a-later-factory)
extends this to whole ranges of surviving factory allocations.
The opt-in [chain policy](#relending-a-range-through-dynamic-factories)
allows a factory to lend a borrowed range on its own return.
The opt-in [prefix policy](#preserving-completed-root-loans) keeps
completed loans if search runs out of visits after full lifetime analysis.
The opt-in [component policy](#independent-root-components) isolates
budget exhaustion during lifetime analysis itself.
The opt-in [proved reuse policy](#loans-between-proved-components)
allows completed components to exchange root slots after such exhaustion.
The [reservation policies](#reserving-root-search-visits) preserve a bounded
search allowance. The latest [offset policy](#pricing-individual-slot-lifetimes)
checks each borrower's minimum lifetime at its actual projected position.
The shipped policy still retains bindings until exit.
The legacy `../adamas` checkout is dirty/in-progress.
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
The [experimental `no alloc` checker](ADAMAS_LANGUAGE_EVOLUTION_SDD.md#a-checked-allocation-contract)
refuses unknown external effects and follows calls through typed failure
and recovery. The [experimental `no raise` checker](ADAMAS_NO_RAISE_SDD.md)
checks unwinding separately on concrete scalar functions, C exports and
closed immutable stack methods. Typed failure travels through the ordinary
result path. A trap remains permitted. General runtime cleanup and callbacks
still need their own evidence.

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

The [instance program builder](../src/adamas_v2/semantic/project_native_instance_program.cr)
represents a reference as a main-program construction identity or a
previously defined SSA call result. Local aliases preserve that operand.
The emission plan maps construction identities to physical root slots.
The program validator checks the bindings, result types, and operands
against captured source. The
[`ProjectNativeInstanceSliceCompiler`](../src/adamas_v2/native/project_native_instance_slice_compiler.cr)
binds the validated program to the target and runtime facts. Forwarded
references stay in SSA. A reference to an object allocated in a method is
loaded from the caller's result slot.

[`ProjectNativeInstanceReferenceFlow`](../src/adamas_v2/semantic/project_native_instance_reference_flow.cr)
answers receiver-origin queries on one sealed program. A known result
contains the allocation and the source handles of the call and return at
each transfer. A query follows the returned formal through the actual
receiver or argument of its defining call. The session caches transfer
edges, and every query counts its traversed edges against its own budget,
including cached edges. Incomplete queries return `Unknown` with their
reason and the evidence already traversed. For a sealed factory, the
[origin of its result](#strong-reference-fields-and-shadow-retention)
is the allocation at that invocation. A second call creates another
origin even when the factory and argument are identical.

The [test-only receiver report](../spec/support/native_instance_emission_observation.cr)
requests those facts at the native backend handoff. It records the source
snapshot, ordered unit keys, toolchain manifest digest, and invocation and
method sources. The default compiler emits the program without starting
an analysis session. General escape from the main program remains
`Unknown`. The report separately asks which allocations
[escape through the private TLS key](#escape-through-strong-fields).
Allocating methods use the bounded query below.
Storage selection and root edits require the publication checks above.

The [handoff spec](../spec/native/native_instance_product_integration_spec.cr)
checks `[0, 1, 0]` and `[1, 1, 0]` for two aliases already bound to root
slots. It resolves the reported source calls and method declarations in
the captured snapshot. The same spec compares the actual file supplied to
`llvm-as` with the report enabled and disabled. A metadata control changes
that file and still assembles. Debug and release use the same assembler
input before their optimization pipelines diverge.

### First reference-flow and escape inputs

The implemented reference transfer takes one argument annotated with the
exact absolute method owner type and returns that type. The method body
is a single expression, either `self` or the parameter name. The spec creates
`Counter.new(11)` and `Counter.new(37)` as `first` and `second`. In
`chosen = first.forward(second)`, only the body of
`forward(other : ::Counter) : ::Counter` changes between the two programs.
The caller aliases the result as `shared` and uses it in
`twice = first.forward(shared)`. The assembler input contains the pointer
results and their uses. The native executables and pinned Crystal print
12 twice for `self` and 38 twice for `other`.

The spec computes each `bump` output from the reported allocation's initial
value and the call's actual argument. Both executables must match those
predictions. A mutation that always follows the receiver must fail the
argument case. The sealed method validates the source name from the return
operand, and the spec rejects a well-typed return using the opposite formal.
The last receiver traces through one transfer for `self` and two for `other`.
With one less transfer allowed, the query returns `Unknown` even after a
complete warm query. Reversing the order of the short and chained queries
preserves the facts and traversed evidence. This origin query supplies
provenance for future taint facts.

These fixtures keep both scanned allocations in one static two-slot table,
registered by one `GC_add_roots` call. A forwarded reference aliases an
already rooted object. The roots remain live until process exit, so the
runtime outputs exercise reference flow and supply no escape or
reclamation discriminator.

The escape discriminator uses `fresh = ::Counter.new(value)` inside
the same method scope in both programs. The local case returns
`fresh.bump(1)` as `::Int32`. The escaping case returns `fresh` as
`::Counter` and the caller invokes `bump(1)`. Pinned Crystal 1.21.1
prints 12 in both cases with `value = 11`. The two forms and their
protection obligations are specified below.
Both cases are needed to distinguish `NoEscape(method scope)` from
`Escapes(caller)`. Mutations that answer always `NoEscape` or always
`Escapes` must each fail.

Before admitting method-local allocations, establish the protection
contract for the pinned scanned collector. Each active invocation needs
its own protected live references. A returned object must remain
protected through transfer to the caller and through any later collecting
call while it is live. A static slot per allocation site cannot protect
distinct instances of that site. Call the same site twice with different
initial values and use both results afterwards. Keep the first result
protected across collecting operations in the second call. Exercise
simultaneous active invocations when reentry is admitted. The `owner`
constructed in `main` stays on its existing process-rooted baseline.
Its scope-escape fact remains `Unknown` in this discriminator.

The [collector control](../spec/native/native_instance_gc_roots_spec.cr)
qualifies root protection on the pinned arm64 macOS collector at `-O0`
and `-O2`. It calls one allocation site twice. After the second slot
store it forces collection and checks that the collection counter
advanced. The joined first worker no longer contributes stack or register
roots. The first object's weak link clears for an unregistered mapped
slot and survives when its range is registered.

The pinned collector already scans the static slots in this executable.
Distinct static slots preserve both values without explicit registration.
Omitting the first store or overwriting its slot clears the first weak
link. The current `module-static-pointer-table` emission retains explicit
registration as a defensive measure on this target. The control exercises
the collector directly. Replay it when the target, collector, or root
representation changes.

The [product control](../spec/native/native_instance_product_integration_spec.cr)
runs the emitted entry point on a collector-managed thread in debug and
release. The host joins that thread and forces collection before loading
either watched slot. Both objects survive with or without explicit
registration. Removing the first store or redirecting the second to the
first slot clears the first weak link. The spec also compares the source
program's output with pinned Crystal. At each allocation, the entry probe
checks that every prior slot holds a non-null, distinct reference and
checks the first slot's identity against its weak link. At the second
allocation, the probe rejects a delayed first store or the root table's
address temporarily stored in the first slot. At the third allocation, it
rejects a delayed second store or a second slot temporarily holding the
first object's reference. All four mutations preserve both objects after
collection.
This exercises `store_before_may_collect` at both nonempty prefixes of
the emitted fixture's process-rooted table.

For the first straight-line native method slice, the emission plan must
identify the live slots by invocation and record which references must
be rooted across each collecting operation. A returned reference must
remain protected through transfer to a live caller root or its last use.
Probe the emitted invocation slots at collecting calls and the receiving
slot at handoff. Include a delayed store to check the ordering requirement.
Boehm can keep the returned object live through a running thread's stack
and registers. For a survival check, arrange for the caller-owned slots
to outlive the producer thread, then collect after joining it and before
the observing thread loads either reference. Omit or overwrite the first
caller store in that control to check that it distinguishes loss of the
root. Slot observations during invocation cover roots that are cleared
on return.
The source profile still refuses explicit collection calls.

### Bounded root maintenance in LLVM IR

The original v1 policy remains available for existing manifests.
The [instance emitter](../src/adamas_v2/native/llvm_native_instance_emitter.cr)
uses the physical slot prefix after placement. At a construction or an
allocating method call in main, let `p` be the first new physical slot
and `k` the number of surviving allocations. Before the operation, visit
`[0, p)` in ascending order, loading and immediately storing each pointer
back to the same slot. After successful publication, load `[0, p + k)`
in order. All these accesses are volatile. Each physical allocation keeps
its null check and original publication point. A fully virtual call adds
no roots or walks. The collector, registration, and lifetime rules stay
the same.

Prefixes of up to eight slots stay inline. Longer prefixes call one of
two shared, non-allocating `noinline` loops with the exclusive end.
The module has one slot address per physical root and bounded IR per
site. Execution still visits every required slot, so the number of
accesses can grow quadratically.

The [v1 compatibility test](../spec/native/project_native_instance_program_spec.cr)
checks the exact walk bounds for six allocating calls.
The [product test](../spec/native/native_instance_product_integration_spec.cr)
and [C observer](../spec/native/fixtures/instance-root-walk.c) force a
collection before each of twelve allocations and trace the loaded or
stored object and slot across the inline boundary. Redirecting stores
to slot zero changes the trace even when the printed result survives.

### Selective root maintenance

The shipped [root policy](NATIVE_INSTANCE_RUNTIME_SDD.md#admitted-surface)
is `registered-static-root-table-publish-once-v2`. The checked collector
build is non-moving. Each physical allocation has a distinct, permanent
slot in one registered table. The only change to a slot is its transition
from null to the newly allocated object. A field write, a new alias or
selection between existing slots cannot change that binding.

Register the whole table before the first allocation. On success, main
or the allocating method publishes the pointer with a volatile store
immediately after the null check, before the next possible collection.
Methods publish into the caller's reserved physical range. Partial
virtualization compacts that range before emission. Retired objects need
no slots. Root-backed operands load from their actual slot with volatile
access at use, including the slot chosen by a dynamic return. References
carried in SSA still require reachable backing storage and stable addresses.
Strong field stores, traps, external retention and thread handoffs keep
their own obligations.

This gives one publication per physical allocation and one load per
root read. No live-prefix scan or dirty bitmap is needed. The bound
excludes work inside the collector, including scanning the registered
table. Revisit the proof before changing collector builds, moving objects,
reusing slots, shortening root lifetimes or allowing concurrent writers.
An unreviewed collector digest fails validation under v2. An explicit v1
manifest retains the original walk. Neither policy licenses eliding an
allocation or changing a placement decision.

The [scaling tests](../spec/native/project_native_instance_program_spec.cr)
check 6, 18 and 108 calls and a partial graph that retains 13 physical
slots for 25 logical allocations. The call bases in the compacted table
are 1, 4, 7 and 10. The [product tests](../spec/native/native_instance_product_integration_spec.cr)
and [observer](../spec/native/fixtures/instance-selective-root.c) record
publications and uses around forced collections. The observer checks
all prior slots for identity. Its own scans are test instrumentation.
Redirect a store or a receiver load to distinguish a wrong live set
from a wrong read. Separate weak-link checks after producer exit guard
against accidental retention by the running thread.

### Last use of native roots

The opt-in `registered-static-root-table-last-use-v3` policy keeps the
v2 collector, static registration and immediate publication contract.
It changes how long a published pointer must remain in its slot.
Policies v3 through v16 permit an explicit volatile null store after the last
proven use. The v3 policy grants no slot reuse, direct deallocation or additional
placement permissions. The table remains registered until process exit.

Use whole instructions on main's single normal path. An allocating
method owns its entire physical range until it returns. A scalar result
cannot carry any of those local references. A reference result can carry
any surviving member, including a runtime selection. Count both operands
of a forwarding call but follow only the returned formal. Keep each
strongly linked group together across getters, field replacement and
cycles. A saved getter can outlive the original field value. Hold a
published group through a successful join or TLS key deletion. Failure
paths still terminate. An unsupported reference transfer must withhold
the clearing schedule.

The [component analysis](../src/adamas_v2/native/native_instance_root_components.cr)
unites logical slots by size with path halving. It records the latest
instruction per component and projects only surviving slots through the
sealed placement decision. This keeps compile-time work near linear.
An entire component can live longer than an individual member, even
after a strong edge is overwritten. A contribution to `Object` or
`Reference`, or an allocated class with a finalizer, disables clearing
for the program. Revisit this gate when adding reference transfers,
implicit observers, nonlocal exits or a moving collector.

The [IR tests](../spec/native/project_native_instance_program_spec.cr)
check one clear per physical allocation on the normal path, with no
runtime traversal. The [product observer](../spec/native/fixtures/instance-last-use.c)
checks slot identity at intervening allocations and weak links after
the producing thread exits. Early, missing and wrong-slot clears fail
the alias control. A load of an empty slot fails before dereference.
Retaining the final slot keeps its weak link alive.
The dynamic factory control overwrites a field before the next
collection and uses the saved getter afterwards, with 13 direct slots
and 11 after partial virtualization.
Conservative stack roots can keep a dead object alive. Clearing a slot
only removes that root, with no guarantee of immediate collection.

### Reuse of retired root slots

The opt-in `registered-static-root-table-reuse-v4` policy retains the v3
lifetime proof, allocation effects and process-long registration. A slot
can change owners only between complete instructions. Reserve a contiguous
range for all surviving allocations of a call before releasing any of its
operands. Keep callee offsets in allocation order after partial SROA.
Use the same projection for publication, volatile loads, selected slot
addresses and retirement. A slot address identifies its owner only during
that generation. No later write can revive an old alias.

The [layout planner](../src/adamas_v2/native/native_instance_root_reuse.cr)
uses a segment tree to find the leftmost free run wide enough for each
instruction. A clear must match the logical owner of the physical slot.
For I instructions, L logical allocations and P surviving allocations,
layout takes O(I + L + P log(P + 1)) time. The tree and owner map take
O(P) space. The emitted program performs no search. Fragmentation can
leave holes, so capacity can exceed peak occupancy.

Unknown lifetimes keep the original distinct slots published. Joined
thread and foreign-retention programs retain the v3 layout and clearing
rules. An assignment that overlaps a live generation, clears its successor
or breaks a callee range must fail the layout or execution checks.
This changes static storage only. It grants no additional placement,
allocation elimination, ownership transfer or explicit deallocation.

The [product observer](../spec/native/fixtures/instance-root-reuse.c)
checks the owner of each slot across collections before allocation and
after publication. Disappearing links check reachability after the
producer thread has exited. Negative controls in the [product tests](../spec/native/native_instance_product_integration_spec.cr)
alter the slot, stored value, publication or clear. The [layout tests](../spec/native/project_native_instance_program_spec.cr)
also replace a valid retirement with one from a previous generation.
Recheck before widening the instruction set, reference transfers,
placement rules, collector contract or callee root offsets.

### Directed graph root lifetimes

The opt-in `registered-static-root-table-graph-v5` policy keeps v4's
allocation effects, collector pin, publication and reuse rules. On sealed
straight-line programs replay reference transfers in logical slots.
A getter captures the target at the read, even across later overwrites.
Keep the old target through the complete replacing call and both operands
through forwarding. For the remaining field edges propagate the latest
use from owner to target, never backwards. A detached cycle can retire as
a unit. A shared child stays protected through its last live owner or use.

The [graph analysis](../src/adamas_v2/native/native_instance_graph_lifetime.cr)
can discard an overwritten edge because the setter consumes its owner
and protects the displaced target through that instruction. Every earlier
use of the edge ends by then. Within a factory, every fresh allocation
and reference operand stays protected until the call returns. Only the
final edges can extend a deadline beyond these boundaries. Visit seeds
in descending instruction order and follow final edges iteratively.
The first propagation to a slot gives its latest possible deadline, so
cycles require no repeated scans.

For a runtime factory return collect the possible fresh slots from all
leaves of the sealed choice, independently for each invocation. Use the
same rule for a conditional store to a fresh local. Keep every candidate
through a use of the selection. A getter takes a snapshot of the union of
the current field targets. A store through a single proven owner replaces
the edge. Through multiple possible owners it adds the new targets to
each owner's previous targets because a given owner might be untouched.
Keep sets of logical slots and never enumerate combinations of conditions.
This permits earlier retirement of unrelated members. It does not clear
the unselected arm at runtime or prove a unique origin for forwarding.

Bound choice expansion separately from placement and getter forwarding.
Charge each guard and each visit to a member of a multi-target set, including
merges and final propagation. Spend at most 4,096 such visits across the
whole replay. Exact transfers need no choice budget. Work is linear in
replayed operations, operands, instructions, logical slots, exact edges
and charged visits.

Compute deadlines in logical slots. Project only surviving allocations
when packing generations. Discard the entire replay on unresolved transfers,
recursive stores, foreign retention or joined threads. Through v10,
choice budget exhaustion during replay also discards the entire proof.
Use the conservative v4 schedule in those cases. An implicit
observer such as a finalizer still disables early retirement. Clearing a
root permits collection without promising a time of reclamation or granting
placement or deallocation authority. Recheck the proof when adding aliasing
writes, reference transfers, observers or control flow to the sealed program.

The [logical tests](../spec/native/project_native_instance_program_spec.cr)
cover nested returns, a getter saved before an ambiguous store, budget
exhaustion during final propagation and repeated writes across the hard
limit. The [collector probe](../spec/native/fixtures/instance-choice-lifetime.c)
checks that both candidate graphs survive until the getter, that a saved
child outlives its owner and that later allocations reuse retired slots.
Compare v4 and v5 under identical placement policies, in direct and
partial SROA schedules, and check weak links after the worker exits.

### Runtime retirement of unselected factory roots

The opt-in `registered-static-root-table-branch-v6` policy inherits the
v5 collector, placement, publication and packing rules. On normal return
from a sealed factory, compare its returned slot address with the physical
slots of the possible fresh results. Clear only fresh slots reachable from
some result and unreachable from the actual result. Follow all possible
final strong edges at return, including shared children and cycles. Stop
at external arguments. The factory can write references only into its own
fresh objects, so an older object cannot point back into this generation
at this boundary. A new publication route must invalidate this proof.

Charge each distinct alternative, every traversed edge and the product of
alternative count and fresh allocation count to the same 4,096-visit
lifetime budget. Reserve that product before traversing any arm. Discard
all conditional releases on replay failure and use v4. Project logical
slots after SROA and slot packing. A missing selector or unmatched address
authorizes no conditional stores. Static deadlines still govern reuse and
may clear a null slot again. This policy grants no deallocation or new
placement permission.

Check both actual selections before the first getter and at subsequent
allocations. Include a saved shared child whose owner link is overwritten
before the next allocation. A missing clear must leave an extra root and
reversing the address test must lose a required root. Check that exhaustion
after an earlier choice leaves no conditional releases for that choice.

### Dynamic reuse of branch slots

The opt-in `registered-static-root-table-dynamic-reuse-v7` policy may lend
a cleared slot to a later single construction in main. Require a distinct
available slot on **every** possible return arm of one earlier factory.
An alternative that clears nothing therefore prevents a loan. The borrower's
final graph use must be no later than the donor's unconditional deadline on
each arm. Otherwise the old cleanup or static packer could overwrite a live
root. The next borrower must start strictly after the previous one's last use.

Charge the search for a factory, arm and candidate to the same 4,096 visits.
Never combine different factories' outcomes into a product. Exhaustion
discards the whole graph schedule and restores v4. Keep the v6 layout if
any needed slot is absent after projection or the packed table would not
shrink. Callee ranges stay contiguous. Select the cleared address on the
existing return edge and use it for publication, reloads and retirement.
An impossible unmatched return must trap before a loan can be used.
Joined threads, foreign retention, placement and reclamation are unchanged.

Check both outcomes with overlapping borrowers, an extra allocation and
saved references. Inspect the table before collection and after last use.
Reject a donor that retires too soon, an uncovered arm and an overlapping
second borrower of the same slot. A forced wrong address must be observable.

### Reusing a cleared range in a later factory

The opt-in `registered-static-root-table-factory-reuse-v8` policy extends
v7 to later factory calls in main. Keep the existing callee ABI. Every arm
of one earlier invocation must offer a contiguous run for **all** surviving
allocations in callee publication order, followed by the range of its
[nested calls](#allocating-calls-in-factories). Match each slot against its own
propagated deadline and exclude overlapping loans. Do not lend a borrowed
range again through a second dynamic choice. A borrowed factory can still
retire its own unselected roots.

Use logical identities for graph replay and remove virtual sites only when
matching the physical run. Charge the search to the same 4,096 visits and
fall back to v4 on exhaustion. Verify continuity after packing. The caller
must pass the selected base, reload results and forwarded children through
the corresponding addresses, and clear each surviving slot at last use.
Check fragmented donors, a late child, and the budget boundary. Force GC
between callee publications on both arms. A wrong base must fail even if
conservative stack scanning keeps the overwritten object alive. When the
borrower itself chooses a result, check the selected and unselected slots
before its first read on every combination of the two choices.

### Relending a range through dynamic factories

The opt-in `registered-static-root-table-chain-reuse-v9` policy allows a
factory called from main to lend slots that it borrowed and then cleared.
Choose one earlier invocation for each loan. Each arm must have an
available contiguous run in that invocation. A child must retire no later
than its immediate donor at every offset. Keep the parent's reservation
through its own deadline, even after its conditional clear. This nests
all descendant lifetimes inside the original reservation and keeps
overlapping siblings apart.

Validate in program order. A static range supplies packed positions.
A borrowed range supplies relative offsets only after the entire range
has been checked on every incoming arm. Each new address uses a phi over
the immediate lender's addresses. Do not expand paths through earlier
choices or combine unrelated lenders. Keep the v8 strict capacity check
and the shared 4,096-visit budget with complete v4 fallback on exhaustion.
The collector, observer exclusions, placement and callee ABI stay unchanged.

Force collection at publication and check the identities of live ancestors
on every return path of a three-factory chain. A wrong second-hop address
must fail. Check that the number of incoming addresses follows the local
choices, including after SROA, and that an expired member blocks the loan.

### Searching cleared root ranges

For v7 through v16, index the earlier lenders in reverse call order and
each arm's possible starts in ascending projected order. A free start
supplies its contiguous projected width and the first donor's deadline.
Take componentwise maxima over alternatives and minima across required
arms. These bounds can only rule out candidates. The two maxima can come
from different starts, and a later offset can still be busy or expire
too soon. Verify continuity, availability and each member's own deadline
on every arm before reserving anything. Restore each offset with its
immediate donor's deadline only after the borrower's last instruction.

Charge each lender, arm and tested offset to the remaining choice budget.
Also charge a dead end when neither child of a qualifying node qualifies.
Every descent then leads to a charged visit or stops the search. Index
updates cost a logarithmic path per lender or reserved and reopened
position. The earlier branch matrix charge covers building the arm trees.

Limit search to at most `N × (1 + 2A)` visits, where `N` counts logical
slots and `A` is the maximum number of arms in a branch schedule. This
allows one full singleton match per slot and bounds repeated false hits.
The 4,096-visit cap still covers replay and search together. The matrix
charge implies `A ≤ 64` since each return alternative needs a fresh slot.
In v7 through v9, exhausting either limit discards the entire dynamic
schedule. A single request can examine several candidates. Check crossed
bounds, occupied and expired donors, and reuse after retirement under
forced collection.

Measure [planner time and memory](../tools/benchmarks/README.md) separately
from the visit bound. Match logical size and check both arms of the wide
factory before attributing changes to fragmentation. Report conservative
fallback separately because it gives up loans and skips trial packing.
The number of physical roots describes generated storage. It does not
measure compiler heap usage.

### Preserving completed root loans

The opt-in `registered-static-root-table-prefix-reuse-v10` policy uses
v9's search order and both of its limits. Finish the entire graph replay,
branch snapshots and final deadline propagation before attempting a loan.
An incomplete replay still requires v4. A later use or store can extend
the lifetime of an earlier allocation through an alias or a strong edge.

On search exhaustion, stop at the first unfinished request. Keep the
complete release schedule and only earlier loans proven on every arm at
every projected offset. Even a zero-loan result retains the proven clears.
Pack the unfinished request and suffix statically, then check the entire
trial packing including all previously borrowed ranges. Publish loans only
if that packing passes validation and strictly reduces physical capacity.
Do not retry the search or spend a new budget. A malformed proof still
fails closed. This grants no new placement, escape or collector authority.

Check every visit boundary in a three-hop chain and the production cap
on growing graphs. Force collection with a borrowed range followed by a
static allocation. Check both ancestors, publication, clears and worker
exit under direct emission and partial SROA.

### Independent root components

For `registered-static-root-table-component-reuse-v11`, first build the
conservative v4 components over the entire sealed program. Include all
historical strong edges, reference arguments retained by returned graphs,
and every fresh slot in one call. A common receiver alone does not link
separate fresh results. Record every operand use at its original instruction,
even for a forwarding call that returns the other operand. Group slots
and steps only after the final union. Scan each group's steps forward
for transfers and backward for propagation, without rescanning the
program for each component.

Replay in order of first logical slot. Use one visit budget across all
components, including failed attempts, final propagation and loan search.
Publish exact deadlines and branch clears only for a whole component.
If a charge fails, replace every deadline in that component with its v4
deadline and discard all its conditional clears. Other components may
still finish with the unspent budget. Skip dynamic loans on a mixed
schedule. After complete replay use the v10 search and packing checks.
Placement, publication, observer and collector requirements do not change.

Check exhaustion at the last use and during propagation, a late store
joining previously separate factories, an exact component after a failed
one, and agreement with v10 when replay fits. Force collection between a
proved factory and a conservative one and check root identity on both arms.

### Loans between proved components

The opt-in `registered-static-root-table-proved-reuse-v12` policy permits
dynamic reuse on a mixed v11 schedule. Only completed components publish
lenders. Mark every logical slot of an interrupted component, including
slots removed by SROA. Exclude these borrowers before searching for donors.
The first logical slot identifies the whole fresh range because partitioning
joins all allocations of each call. A later strong edge can therefore
exclude an earlier construction or factory from borrowing.

Reopen a reserved slot immediately after its borrower's last use, even
when the next instruction is skipped. Use only unspent visits for the v10
search, including chains.
Keep conservative slots in the combined static packing. Require a strict
capacity reduction and validate the entire trial layout before emission.
The collector, allocation effects, observer exclusions and default policy
are unchanged.

Check both sides of the remaining search budget, a late edge to a failed
component, and a later independent borrower. Check both outcomes of the
donor call under forced collection, including the conservative roots.

### Reserving root search visits

The opt-in `registered-static-root-table-budget-reuse-v13` policy shares
the same 4,096 choice visits between component replay and v12 loan search.
An incomplete replay can otherwise spend the last affordable search visit
on a guard immediately before a matrix that cannot fit.

Before replay, bound the mandatory work of pending components from below.
For a flat return choice between two distinct fresh allocations count one
guard, two rows over all fresh slots, two origins and two visits per direct
use of that result. Omit indirect uses, nested choices and edge traversal.
This estimate reads the partitioned steps once. It performs no speculative
closure walks. Recheck the bound if the sealed choice or charge rules change.

Scan instructions backward for the minimum width of a strictly later
request. Count a construction as one and a reference factory by its
surviving slots after projection, including those of its nested calls.
Ignore fully virtual ranges. For each
completed lender with enough drops on every possible arm, price one
first-hit search at `1 + arms * (1 + width)`. These metadata scans take
linear work in steps, instructions and logical slots.

At component boundaries, hold the sum of those prices, capped by unspent
visits, only if pending mandatory work strictly exceeds the remaining
budget and at least one priced search is affordable. Keep held visits
unavailable to replay, then release the hold once for actual search.
Never refund a failed attempt. Apply the v12 eligibility, deadline,
contiguity, charging and whole-layout checks. A width estimate grants no right
to reuse a slot. A later borrower may itself fall back or miss a deadline.
The policy can trade some conditional clears for smaller tables and can
miss a possible loan. It preserves the v12 schedule when full replay fits.
The collector, allocation effects, root ABI and default policy stay unchanged.

Check exact fit and a one-visit shortfall, an oversized borrower, a
projected borrower, and the shared cap. Under forced GC check all choices
of the proved and conservative calls and corrupt the selected donor.

### Pricing borrower lifetimes

The opt-in `registered-static-root-table-deadline-reuse-v14` policy
refines the v13 reservation estimate. A cheap, narrow request may outlive
every donor. Holding visits for it can prevent another component from
finishing replay even though no such loan is possible.

Associate each request's projected width with a lower bound on the
latest deadline of its surviving members. Count creation and direct
reference uses, including initializer inputs and forwarded references.
SROA preserves returned origins. A use of a factory result keeps at least
one member live. Stop at getters and indirect edges. A component's last
use can overstate an individual borrower's lifetime after an overwrite.

For each proved lender, every arm needs enough drops and at least one
drop living through the request's bound. Price the narrowest strictly
later request meeting both conditions. Keep width and deadline paired.
An indirect use can extend a lifetime beyond the estimate. A fragmented
range, an occupied offset or incomplete replay can also defeat the loan.
Leave exact per-offset checks, charging, packing, root ownership and the
default policy unchanged.

Build the [request index](../src/adamas_v2/native/native_instance_root_loan_requests.cr)
in reverse instruction order. Propagate the latest direct use through
the selected formal of a forwarding call and count both operands at the
call itself. Within each width discard earlier requests dominated by a
later request with an equal or earlier deadline. The remaining starts and
deadlines both decrease strictly. Binary search for the latest start that
meets the weakest arm's deadline and require it to follow the lender.
The reverse scan is linear in instructions, operands and logical slots
with expected constant-time hash access. Storage is linear. The number
of width probes is bounded by the already charged branch matrix cells,
each probe taking at most logarithmic time in the request count.

Check both a lost replay and a useful reservation at the budget boundary.
Force collection on the emitted path and observe the discarded root before
the next allocation. A missed clear must fail even if all slots are empty
at program exit.

### Pricing contiguous donor runs

The opt-in `registered-static-root-table-fragment-reuse-v15` policy
refines v14 before setting aside search visits. Two isolated free slots
cannot serve a two-slot borrower. Split each arm's ordered drops into
maximal runs of consecutive ranks after SROA. A virtual allocation
between two survivors leaves no gap. A retained physical slot does.

For width W, take the latest deadline in any run of length at least W
on each arm, then the earliest of those arm limits. A missing run on
any arm rules out W. Every member of a qualifying run lies in some
W-slot window. One such member must live through the request's lower
bound on the latest use, even when the other members die earlier.
Never borrow a deadline from an isolated slot to qualify a longer run.
Use the v14 request index to price the narrowest eligible width.

Processing a run of length L for at most L widths keeps the extra work
linear in the charged branch matrix. Bound scratch space by the smallest
arm's drop count. Keep the 4,096 visit cap, exact per-offset search,
component fallback, publication and packing checks. An occupied offset
or mismatched deadlines may still prevent a loan. The estimate cannot
authorize a clear or a loan.

Distinguish striped and contiguous donors under the same budget. Check
unequal arm limits, a projected gap that closes, and collection before
the next allocation with a deliberately omitted retirement.

### Pricing individual slot lifetimes

The opt-in `registered-static-root-table-offset-reuse-v16` policy
refines the v15 estimate for multi-slot loans. A long-lived child can
keep a run's peak high even after its parent expires. A later factory
that needs both slots through a read cannot use that pair.

In the [request index](../src/adamas_v2/native/native_instance_root_loan_requests.cr),
map every possible returned allocation to its allocation ordinal once
per distinct method IR. Include all leaves of a dynamic return. Skip
virtual objects when building the ordered request. Each remaining
offset requires the creation visit. Extend each possible returned
origin through the latest direct use, including forwarded references,
as required by lifetime replay. Indirect uses can extend these bounds.
Keep every multi-slot vector in reverse call order. An earlier request
dominated on peak lifetime can still fit at different offsets.

Keep the singleton fast path and the v15 width and peak prefilter.
For each surviving width, seek one strictly later request with a
consecutive window on every arm. Window starts can differ between
arms. Each donor slot must reach its paired lower bound. Count every
offset comparison, including a gap or a failed deadline. Share one
comparison per projected drop of this lender across all starts,
requests and widths. On exhaustion keep the current coarse price.
Reject a width only if all candidates were ruled out. The extra work
is bounded by the charged arm matrix plus linear index construction
and storage. The 4,096 replay and search visits remain shared.

Reservation alone never authorizes borrowing or clearing. Exact replay
and search still check actual lifetimes, occupation and component
eligibility. Check a saved child across forced collection, an omitted
retirement, a successful loan at its budget boundary and incompatible
per-arm requests. Revisit these bounds if replay stops touching every
possible returned origin on each direct use.

### Counted local ownership and joined borrows

The opt-in runtime profile `bdwgc-8.2.12-hybrid-arc-v1` admits an owned
heap before committing to a collector request. The shipped manifest stays
on the scanned heap. [The proof](../src/adamas_v2/native/native_instance_ownership.cr)
starts with the same exact emission plan, validated against the current
manifest, layout, source, core bindings and method catalog. A stale plan
fails compilation. A valid plan outside the following domain keeps its
entire GC schedule, including the selected root policy. No allocation
crosses heaps.

* Require the measured arm64 Darwin target, alignment dividing eight,
  checked room for an eight-byte prefix, constructors in main and fully
  initialized Int32 or strong reference fields. Only the validated
  initializer writes reference fields on the owned heap.
  Neither padding nor uninitialized storage is observable.
* Follow construction IDs through local aliases in straight-line main.
  Admit scalar literals, checked addition, output and direct calls to
  leaf methods that read or write Int32 fields, perform checked addition,
  wrapping addition or subtraction and return an Int32.
  A reference leaf can return its receiver or its sole same-class argument
  if the validated body contains exactly that return. Check the whole
  emitted method catalog. A direct getter may read one immutable reference
  field and return it. Reject source contributions to the implicit bases
  `Object` and `Reference`, finalizers, self links, reference mutators,
  allocating methods, indirect captures, foreign retention and unknown
  instructions from this proof.
* Permit one read-only worker joined by main. It may call a scalar leaf
  on the capture or read one immutable reference field and call the leaf
  on that child. Its context belongs to main through successful join.
  Publish initialized fields before create and consume the result after
  join. The thread API provides ordering. Atomic reference counts alone
  cannot protect mutable fields.

The [counted implementation](../src/adamas_v2/native/llvm_native_instance_ownership.cr)
uses one checked `malloc` per construction. A private i64 at the base
starts at one. The object following it keeps the measured class header
and field offsets. Each alias adds one reference. At every normal
instruction boundary the count of a live object equals one plus the
aliases introduced so far and the number of incoming fields in live
holders. During publication the worker temporarily
owns one additional reference, acquired before create and dropped after
its last access. All owners of the capture, including incoming field edges
and earlier aliases, use atomic operations with monotonic retain and
acquire-release decrement. The instruction and field counts
are each bounded by Int32. Even if every field of every construction
targets one object, its count including aliases and a capture fits i64.
Only the final decrement frees the allocation base. No callback can
observe the reference count.

The proof records each construction, alias and operand use in program
order. Both operands must survive a forwarding call. Its SSA result borrows
the selected construction. A map binds each result directly to that
construction, including nested calls and arguments with the same origin.
The emitter passes the actual returned pointer to the next call. Retains,
atomic classification and drops use the proved origin. Only a new named
alias adds an owner. A joined instruction ends after join.

For an immutable reference field, resolve the initializer's source formal
against the constructor arguments. Accept only a root already constructed
in main, with the exact field type. The field index identifies the stored
edge. Multiple fields can own the same child. A getter result borrows
that child and can outlive its holder. A self edge or reference write
through a method invalidates the heap proof.

For [straight-line scalar updates](../spec/native/native_instance_heap_update_product_spec.cr),
each write must target a declared Int32 field of formal zero, consume a
defined scalar and produce no SSA result. Stores leave every ownership
edge unchanged, so the reverse walk and drop order remain valid. Preserve
checked addition before the store, wrapping addition and later reads
through other aliases. The worker has a separate read-only admission check.
Main may update a captured receiver or its child before creation and
after successful join. Both the heap and the frame use this rule.

The same proof covers [conditional scalar updates](../spec/native/native_instance_conditional_update_product_spec.cr).
Validate the checked and wrapping operations in both arms. A branch
tests a known Int32 against zero or the argument using the sealed
greater-than binding. The source validator checks nesting and SSA scope.
No admitted arm can change a reference edge, allocate or publish the
receiver, so the ownership state is identical at the merge. Leave the
branch and arithmetic in the emitter. A discarded call can still trap,
but an overflowing addition on the untaken arm must never run. Exercise
both outcomes and the nested three-path case after changing the field IR,
validator or worker boundary.

It also covers [methods with loops](../spec/native/native_instance_method_loops_product_spec.cr).
Their locals hold only Int32 values, so no number of iterations changes a
reference edge or adds storage. The receiver stays borrowed until the
call returns. A joined worker does not run such a method.

An [Int32 array field](../spec/native/native_instance_array_fields_product_spec.cr)
is storage inside its object. It holds no references and nothing can point at
an element, so it needs no owner of its own. The index check keeps each access
inside the field.

Resolve the capture in main before inspecting the worker. For a getter
evaluated in main, the returned child itself can be the capture. For a
getter executed by the worker, the holder is the capture. The worker's
result zero is local to that worker even when main also has a result zero.
Follow the sealed field edge to type-check the leaf. The worker borrows
the child without touching its count. Main keeps the holder and its
entire graph of immutable edges live until join, so only the holder needs an
atomic count in this case.

Start with each construction's last direct or borrowed use. For each edge
`parent → child`, extend the child's end to at least the parent's end.
Construction order is topological because an edge can only target an
earlier object. One reverse walk therefore visits each edge once after
all incoming extensions are known. Bucket drops in that order so a
parent dies first at a shared boundary. Even an unobserved field holds a
live child until its holder dies. This step costs linear space and work
in instructions, objects and reference fields with expected constant-time
map operations. It has no recursive traversal or path enumeration.

In counted mode acquire an owner per field after successful allocation
and before initialization. Release every outgoing owner immediately after
the last release of its holder, using the known child pointers. The
destructor needs no load from freed memory. In elided mode free each
construction once in the same order. Release all aliases and the owner
at the last use, including an unused construction at its initializer
unless a holder extends its lifetime. The owner dominates every borrowed
use, and no alias or outstanding worker exists beyond that group.
Consequently `ElideLocalOwnership` may erase all increments, decrements
and the prefix and free the object directly at the same point. This
changes request size. Each mode checks its actual allocation for null
before initialization and traps on failure. On LLVM 22.1.8 the declarations
of both allocator functions carry `nobuiltin`. Applying it only at call
sites allowed O2 to discard the null trap on the synchronous fixture.
Checked arithmetic remains observable.
Trap and failed create/join terminate the process without running
normal-path cleanup.

The emission decision also controls [packaging](NATIVE_INSTANCE_PRODUCT_INTEGRATION_SDD.md#runtime-and-artifact-boundary).
The compiler authenticates the runtime manifest, including the collector
available for fallback. A fully owned executable only links libSystem,
with no collector file, initialization or runtime search path. If the
proof declines, the checked collector bundle remains mandatory.

The [product controls](../spec/native/native_instance_arc_product_spec.cr)
compare uninstrumented outputs with pinned Crystal, inspect the real
release bitcode before code generation and interpose a [C observer](../spec/native/fixtures/instance-arc-observer.c)
on separate builds. Check balance, distinct local and atomic families,
worker lifetime, later uses after join, missing releases, null allocation,
thread failures and GC fallback. The [forwarding controls](../spec/native/native_instance_arc_forwarding_spec.cr)
check both operands at method entry. The [graph controls](../spec/native/native_instance_arc_graph_spec.cr)
check a shared child read after both holders die. The [joined graph controls](../spec/native/native_instance_arc_joined_graph_spec.cr)
distinguish the two getter positions, check the counter family on field
release and read a shared child again after join. The observer tracks
allocation generations through publication and both sides of join.
The [drop schedule tests](../spec/native/native_instance_ownership_graph_spec.cr)
exercise transitive, repeated and unobserved fields. An intentionally early logical
release must fail before a stale field can be read. That negative control
keeps the bytes allocated until process exit. Requalify on changes to accepted
instructions, initialization, alias binding, layout, target, publication
or cleanup. This argument covers the stated finite language. General
borrows, counted mutable reference edges or cycles, asynchronous publication and
equivalence to Rust's memory safety guarantees remain open.

### Bounded main stack placement

The separate manifest profile `bdwgc-8.2.12-hybrid-stack-v1` permits
`ElideLocalOwnership` to select frame storage **before** issuing any heap
request. `Direct` uses counted heap allocation where proved. The CLI requests
elision only in release. Both profiles still authenticate the collector,
its root contract and the required effects of every fallback allocation.
The stack profile changes failure semantics for eligible graphs. There is
no heap request or null check for those objects. Stack exhaustion follows
host behavior. A caller that needs checked heap allocation can select
the ARC profile.

Share the [heap proof's](#counted-local-ownership-and-joined-borrows)
target, observer, layout, sealed method and instruction checks. Decline
frame storage for foreign retention or unbounded publication. The five
`instance-bridge-foreign-*` fixtures also compare an object's address with
`GC_base`, which returns null for a stack address. They need the collector
even if the retention itself is bounded. Every reference
visible in main originates in storage owned by main, including
[factory output slots](#caller-owned-factory-results). Neither a borrow
returned by a method nor a field points into a callee's frame. All uses finish
before main returns. No address reaches an unknown call, observable
identity operation or finalizer.

The only cross-thread borrow is the [sealed joined instruction](../src/adamas_v2/semantic/project_native_instance_joined_thread_source.cr).
It captures one already evaluated receiver. A worker may borrow one
child through a getter and read an Int32 field. Its only output is an
Int32 in the thread context. Main does no graph work between creation
and join. It reads that result only after a successful join. Either
failure exits the process without returning from main. The frame keeps
the entire graph and the context live across this interval, including
objects behind updated fields. This proof issues no per-object releases
and grants no detached or concurrent writer access.

Allocating methods and factories may appear in the same program. Main
calls them before creation or after join, and the sealed worker cannot
allocate. The captured receiver can be a factory result, whose output
slot belongs to main's frame. The source rules admit a fixed returned
allocation there and reject a result chosen at run time. Check the
worker's getter against the field's declared class. The exact target is
unknown, but every candidate lives
in main until join.
The [joined factory control](../spec/native/native_instance_stack_joined_factory_product_spec.cr)
reads a relinked factory result in the worker, reuses it after join and
keeps the collector when the frame limit is exceeded.

The [stack update control](../spec/native/native_instance_stack_update_product_spec.cr)
checks aliases, independent instances and writes on both sides of join.

The [joined cycle](../spec/native/native_instance_stack_joined_product_spec.cr)
distinguishes the receiver saved before a rewire from the one observed
after it. Compare with pinned Crystal and inspect both the input and the
release bitcode. The [failure controls](../spec/native/native_instance_stack_join_failure_spec.cr)
substitute failed creation without starting a worker and failed join
after a real join, preserving both error branches. Recheck on any change
to the worker's operations, capture, status checks or context lifetime.

Charge each nonempty measured layout rounded up to eight bytes. Compare
the site count with the remaining aligned capacity divided by the rounded
size before multiplying. A main construction counts as one site.
The 4096-byte limit includes dead constructions and bounds main's
constructions and factory outputs together to 512 entries.
Reserve the largest eligible method's temporary object
storage first. The limit excludes spills, other frame contents and native
stack usage outside those objects. Check capacity for the entire program before
accepting a single operation that requires frame storage. If any object
exceeds the remaining allowance, discard the list and attempt only the
ordinary heap proof. A failed proof keeps every object on the collector.

Only the frame proof allows a constructor to write its receiver into a
reference field and a method to replace one such field with its reference
argument. The setter takes a reference and an Int32, optionally stores
the exact declared type into a field of the receiver, then returns an
Int32 literal or passes the same receiver and reference to another such
method. The final link can depend on the depth of the recursion, so the
frame proof does not track which object a field holds. Every constructor
and setter keeps the field's declared type, and every possible target
lives in the same frame until main returns. A getter result therefore needs
only its class. Check every method in the catalog, including those reached
only by a tail call. Rewiring, sharing and cycles require no recursive
lifetime traversal, and the counter value does not matter. Recursion uses
native stack outside the object limit, as it does with the collector.
Only the heap proof tracks exact links, for its drop schedule.
`NativeInstanceMainFrame` has no individual drop schedule. A cycle
cannot enter the heap proof's reverse walk.

The [recursive product](../spec/native/native_instance_stack_recursive_product_spec.cr)
updates two fields through mutual recursion at zero, negative and large
counters, reads them back through an alias and shares a factory result
with a joined reader.

The [cycle product](../spec/native/native_instance_stack_graph_product_spec.cr)
checks the saved value, a mutual cycle and an untouched self link against
pinned Crystal. Inspect the actual release bitcode and run both collector
fallbacks. The [boundary cases](../spec/native/native_instance_stack_graph_spec.cr)
include a setter whose child has a different class, a recursive setter,
a late budget overrun after a self link, a worker and a foreign cycle.

The [emitter](../src/adamas_v2/native/llvm_native_instance_ownership.cr)
reserves a distinct eight-aligned entry alloca per construction. Header
and field initialization, calls, checked arithmetic and output stay in
source order. A single arena with interior pointers retained stores at O2
on the shared graph. Separate objects let LLVM remove those stores.
The [proof tests](../spec/native/native_instance_ownership_graph_spec.cr)
check 4096 versus 4104 aligned bytes, implicit observers, join and
initialization after a checked expression. The [product tests](../spec/native/native_instance_stack_product_spec.cr)
compare output with pinned Crystal, inspect the actual release bitcode
passed to code generation, trigger overflow and exercise both fallbacks.
Recheck these boundaries on changes to layout, stack budget, address
observability, publication, method effects or target. The [constant graph
benchmark](../tools/benchmarks/graph_lifetime/README.md) measures the
result of folding the entire computation, including the common sink.

### Per-function storage under `no alloc`

A [checked Adamas declaration](ADAMAS_LANGUAGE_EVOLUTION_SDD.md#a-checked-allocation-contract)
requires a placement decision before emission in debug and release.
Root scalar functions can replace closed local objects with private
[typed field slots](../src/adamas_v2/native/scalar_stack_object_profile.cr).
Each Boolean contributes one byte, either 32-bit integer contributes four
and a UInt64 contributes eight. For a file combining scalar functions and
methods, the [mixed plan](../src/adamas_v2/native/mixed_stack_plan.cr)
passes immutable fields by value. No receiver address crosses a call.
The plan checks exact receiver identity, field order and argument types
before emission. It adds each frame's field bytes to the largest nested
peak, capped at 4096 bytes. Calls to unmarked helpers use the same check.
Rebuild the plan from the sealed source whenever any declaration changes.

For native instance methods, [the per-method proof](../src/adamas_v2/native/native_instance_method_frames.cr)
reuses the typed fresh-object and field checks below. It records own bytes
and peak bytes by exact method identity. The maximum live path starts at
each promised method and excludes main. It rejects fresh factory results
even if a separate whole-program optimization could move them into main.

The [emitter](../src/adamas_v2/native/llvm_native_instance_emitter.cr) rebuilds
the decision from the validated plan. Every caller uses the same callee
signature. Proven sites need no result-root parameter. The conservative
root table can still reserve unused slots for those sites. They never hold
a stack address. Other methods retain their selected storage and root
policy. Changes to call targets, source, layout, observer handling or
runtime lowering require a fresh proof and the
[mixed placement tests](../spec/native/no_alloc_method_spec.cr).

### Bounded method stack placement

Under the same explicit stack contract, [the ownership proof](../src/adamas_v2/native/native_instance_ownership.cr)
also admits temporary graphs inside methods returning an Int32. The
sealed signatures take
[references and Int32 inputs in any number and order](../spec/native/native_instance_method_inputs_product_spec.cr).
Two references can name one object, because these methods never write to an
object of their caller. Resolve each actual against a literal, an earlier
scalar result or a live object of the formal's exact type in main.
Exclude observers, foreign publication and publication of a local object to
a worker. Main may also call forwarding
methods. Their result is one of two operands that main already owns, and
a private object can never be an operand. The [sealed plan](../src/adamas_v2/native/project_native_instance_emission_plan.cr)
checks fresh receivers, constructor writes, exact call
targets, operands and scalar returns. Resolve calls against the exact declaration in
the same inventory. Main and a local call can lower the same declaration
separately, while emission uses a single validated body.

Within each allocating invocation, record fresh SSA identities in order.
Each reference field starts at its own newly allocated receiver or a
reference formal. The latter borrows a longer-lived object in main.
An initializer may copy that reference into a fresh field. Only a
fresh local can receive a setter. Its incoming reference must already
be fresh in the same invocation, including every arm of every guarded
choice. In a scalar-returning method, the setter or any arm can also
take the reference formal. A getter path can end only in a sealed scalar
read, with every field and nominal owner matched to the emitted catalog. It
can pass objects of the caller. No call through that path can publish a
temporary. Scalar leaves can update fresh Int32 fields without exporting
a reference. The [graph tests](../spec/native/native_instance_method_graph_spec.cr)
reject a write of a fresh pointer into a caller of the same type,
exercise the combined frame limit and distinguish caller-owned outputs
from private temporaries. The [product tests](../spec/native/native_instance_method_graph_product_spec.cr)
compare cycles, paths and conditional writes with the pinned oracle.
In `instance-bridge-field-flow`, a holder in main can link to a payload
of another class while a method uses a separate private temporary.
In `instance-bridge-local-links`, two calls initialize temporary holders
with different caller payloads. Reading through each link must return the
corresponding value. The payloads remain readable after the calls.
The [forwarding product](../spec/native/native_instance_stack_forwarding_product_spec.cr)
passes forwarded objects to such methods, updates them through both names
and captures one in a joined reader.

Private objects can have [other classes](../spec/native/native_instance_stack_other_class_product_spec.cr)
than their method's receiver. Take the size, type id and field layout of
each site from its own sealed initializer. A factory can create them
[too](#factories-with-several-classes), but it returns an object of its
receiver class. The program also plans the classes that only
methods create, which exposes their finalizers to the observer check.

A method can also [call another allocating method](../spec/native/native_instance_stack_nested_calls_product_spec.cr)
on one of its private objects. The callee takes one Int32
[argument](#scalar-arguments-of-nested-calls),
returns an Int32 and never touches the receiver's fields, so no private
address reaches it. A factory can make such a call [too](#allocating-calls-in-factories).
Lowering rejects recursion through allocating methods and more than 64
nested calls.

A setter can [link private objects of different classes](../spec/native/native_instance_stack_linked_classes_product_spec.cr).
If the constructor stored a caller object in that field, the holder has an
external edge and keeps its allocation in the virtual profiles.

A constructor in a method can [take an earlier private object](../spec/native/native_instance_stack_built_graphs_product_spec.cr)
of the field's class. All private objects of a call have the same lifetime,
so the order of construction adds no lifetime rule. The graph profiles can
then remove a graph of several classes completely. A constructor in a
[factory](#factories-with-several-classes) follows the same rule.

A setter can also [store the caller's object](../spec/native/native_instance_stack_borrowed_links_product_spec.cr)
in a private one. This is the borrow that a constructor already makes:
the caller keeps the object alive until the method returns, and the
private holder ends before that. The formal cannot receive a setter, so
no private address reaches the caller. An arm of a choice follows the
same rule.

The setter of a factory can [store the caller's object](../spec/native/native_instance_stack_factory_links_product_spec.cr)
in the same way, although the caller keeps the holder. This is the link
that a factory already makes when it passes a formal to a constructor.
Main or an [Int32 method](#factory-calls-in-int32-methods) calls the
factory. The argument lives at least as long as that caller, and so does
the result. With the collector, the link itself retains the object:
root analysis joins every reference argument to the result, and field
tracking unites all possible targets of each arm. The factory still
returns only its own objects. A factory with one object can call setters
as well. It needs no result pointer, since the caller knows the address.

That test also replaces the collector with an
[exact one](../spec/native/fixtures/instance-exact-roots.c). It marks from
the root table alone before each allocation and overwrites everything
else, so a lost root changes the output. Conservative scanning could hide
the same error behind a stale stack word.

Objects of all active methods exist at the same time. Sum each site's
eight-byte rounded layout within a method and add the largest sum among
the methods it calls. Compute this once per method, since the number of
call paths can grow exponentially. Add the maximum to main's complete
footprint, including unused objects. This logical budget does not predict
physical frame size after inlining. The [boundary tests](../spec/native/native_instance_method_stack_spec.cr)
include 4088 + 8 bytes and 4064 + 32 bytes across two different methods.
One extra object, an escaping temporary or an unsupported effect keeps the
whole program on the collector.

The [emitter](../src/adamas_v2/native/llvm_native_instance_emitter.cr)
reserves a separate entry alloca for each site in the allocating function.
It omits caller root parameters at both ends of the call. Headers,
initializers and scalar calls still execute at their source operations.
[Product controls](../spec/native/native_instance_method_stack_product_spec.cr)
exercise repeated calls and aliases, overflow in both a discarded and a
returned computation, and calls alongside factories. Recheck on changes to the validated
instruction set, catalog identity, publication, nesting or call ABI.

### Caller-owned factory results

The elided stack profile reserves output storage for factories in the
frame of the caller, which is main or an
[Int32 method](#factory-calls-in-int32-methods). In the simplest case the body allocates one object of the receiver class,
initializes every field exactly once and returns that exact object.
Int32 fields come from a scalar formal or a literal. A reference field
can name the fresh allocation itself or a reference formal of the exact
field type. The initializer cannot use the factory receiver in place
of the new object or publish a callee-local address. Reject nested
allocating calls, implicit observers and foreign retention. Only the
[sealed joined reader](#bounded-main-stack-placement) may borrow a result
on another thread.

For N explicit parameters the sealed IR numbers them 1 through N and
assigns the new object ID N+1. Check once per method that every field
starts from a formal of its exact type, a literal or the new object.
For each invocation check every argument before
publishing the result. A scalar must be a literal or an earlier checked
SSA value. Resolve each reference to its existing main-frame origin
and check its nominal type. Give each invocation its own output slot.
The [product tests](../spec/native/native_instance_caller_arguments_product_spec.cr)
check the initializer's mapping against Crystal, including several fields
from one formal and two swapped arguments of the same type. In the
[nominal case](../spec/native/fixtures/instance-caller-nominal/main.cr)
the two readers load different offsets. Giving a getter result the class
of the other field in the proof must invalidate placement. Evaluation of computed arguments,
including mutations and checked arithmetic, stays in source order. An
overflow in an argument must trap even if its field is never read.
All caller objects live for the entire main frame. A private method
can borrow those objects under the [one-way rule](#bounded-method-stack-placement).

The [frame proof](../src/adamas_v2/native/native_instance_ownership.cr)
indexes each output by its invocation result ID. The signed origin map
reserves negative IDs for those results so they cannot collide with
nonnegative construction IDs. A getter result gets a negative ID the same
way. The ID records a class and a lifetime in main, never which object
it is. The emitted loads and stores decide that, so a reference
saved by a getter before a later update still denotes the old target.
Charge the rounded layout at every invocation, including the second
call of the same factory. All outputs stay live throughout main.
The 4096-byte object limit includes those results, main constructions
and the maximum temporary method footprint. Reject the entire placement
if any required site cannot fit. The [budget tests](../spec/native/native_instance_method_stack_spec.cr)
cover the exact limit and one extra object with and without temporaries.
The [mixed graph](../spec/native/native_instance_method_graph_spec.cr)
checks that result storage counts even when another factory borrows it.
A result includes the objects of [nested factory calls](#factory-calls-in-factories).
The two-site cases cover both a fixed second result and a runtime
choice at 4096 bytes and at 4104 bytes.

Main passes a distinct entry alloca as the last argument of a simple
single-site call. The callee initializes the header and fields through this
pointer and returns void. Main reuses that address as the SSA result.
No pointer to callee storage is returned. The [product test](../spec/native/native_instance_caller_frame_product_spec.cr)
compares both results with Crystal after an intervening construction.
Its 4104-byte variant must ship the collector and execute the same reads.
The [self-linked case](../spec/native/fixtures/instance-caller-self/main.cr)
keeps a getter result from the first call, constructs a second object,
then rewires the first via an alias. Reading the saved reference still
gives 10 before addition. Following the updated field gives 20.
Check two distinct 16-byte output addresses and the initializer's store
of the output pointer into its own field.
The [mixed case](../spec/native/native_instance_method_stack_product_spec.cr)
also checks a saved alias and a second field alongside an ordinary
allocating method that takes no output pointer. Direct emission retains
the collector ABI. Recheck these boundaries if result identity, argument
evaluation, layout, invocation multiplicity or the call ABI changes.

#### Factories with several classes

A factory can create objects of
[any known class](../spec/native/native_instance_stack_factory_graphs_product_spec.cr)
and pass an earlier one to a constructor. The caller sees only the result,
so check the class where the method returns, on every arm of a choice.
Other objects of the call can have any class, including one that main
never names. They reach main through the result's fields alone.

Main owns every object of the call, whether or not the result refers to
it. The order of construction therefore adds no lifetime rule. Size each
output slot by its own class and round each size separately before adding
it to the budget. With the collector, take the fields of a new object from
its constructor arguments, including those that name an earlier object of
the same call. If such an edge is lost, a policy that releases roots early
can free a node that main still reads. The product test runs three such
policies, and one that never releases a root, with the exact collector.

A later object or the object under construction cannot be an argument.
An object of another class cannot be the result.

#### Scalar arguments of nested calls

A scalar call inside a method can
[pass on an Int32 parameter](../spec/native/native_instance_stack_forwarded_arguments_product_spec.cr)
of that method instead of a decimal literal. This holds for a leaf, a
linked read and an allocating callee, in Int32 methods and in factories.
The sealed call stores the parameter itself, not its name or a number.
Validation resolves the source argument again and requires the same
parameter object, so a call cannot switch to another parameter or method.

A number carries no address. Frame sizes, root ranges and lifetimes do not
depend on it. One proof does: a leaf that compares a field with its
argument gives a fixed cut on the caller's parameter only when the argument
is a literal. With any other bound the two arms stay unrelated to earlier
selections, and a later linked read selects its value again.

The argument can also be
[one sum or difference](../spec/native/native_instance_stack_computed_arguments_product_spec.cr):
`+`, `&+` or `&-` on two operands, each a decimal literal or an Int32
parameter. The operation belongs to the call and has no value ID, so the
numbering of objects and results stays the same. Validation resolves the
operator, both operands and the exact source node again. The emission plan
requires each parameter to be the caller's own.

The caller computes the argument just before the call, after any getters in
the receiver. An overflow of `+` traps there, even if the callee ignores
its parameter. All arguments of a factory call are ready before it starts.

A method with several Int32 parameters must use one in a choice or in an
argument of a call or constructor. The second argument of a setter, which
the callee ignores, and the argument of a getter stay literals. A nested
sum, a field or a local cannot be an argument yet. Recheck the order of
reads and writes when an argument can read a field.

A constructor inside a method
[takes the same scalar arguments](../spec/native/native_instance_stack_constructor_arguments_product_spec.cr),
also when its class has a single field. A literal or computed value belongs
to the write that initializes the field and has no value ID. A plain
parameter keeps its ID. Validation permits one of the two, never both, and
checks it against the source argument.

The method computes the arguments from left to right before it creates the
object. It still computes them if the optimizer removes the object or if
nothing reads the field, because `+` can trap. Forwarded reads use that one
result.

#### Allocating calls in factories

A factory can call an
[allocating Int32 method](../spec/native/native_instance_stack_factory_calls_product_spec.cr)
on one of its private objects. The callee returns only a number, so its
objects die at that call while the factory's own objects stay with main.
The two groups need different storage:

- Without a collector, main holds the factory's objects and the callee
  holds its own. Charge main for the deepest path that starts at any
  allocating Int32 method, even if only a factory calls it. The factory
  adds a level to the depth limit but no bytes to that path.
- With a collector, main reserves one root range for the call. The
  factory's own roots come first, then one range that its nested calls
  share. The result can never refer to a nested slot, so a policy that
  releases roots early can clear those slots when the call returns.

A later factory that borrows released roots needs a run for the whole
range. If the run covers only the factory's own objects, a nested call
overwrites the root of a neighbour that main can still read. Nested slots
need to stay free only until the factory returns. Price the search with
the same width.

A projected read cannot call an allocating method.

#### Factory calls in factories

A factory can also
[keep the result of another factory](../spec/native/native_instance_stack_nested_factories_product_spec.cr),
under the same rules as an [Int32 method](#factory-calls-in-int32-methods).
Its own result can refer to every object of that call, so all of them pass
to the caller:

- A factory's persistent range starts with the objects that it constructs.
  The ranges of the factories that it calls follow in call order. Main and
  Int32 methods reserve this whole range, on the stack and in the root table.
- Without a collector, a factory passes on a part of the addresses that it
  received. It has no storage of its own.
- With a collector, the roots of scalar calls come after the whole range.
- A policy that clears roots early replays the bodies of all levels. If a
  setter changes a nested result that is one of several objects, the replay
  gives up and the coarser schedule applies.
- A called factory that removes its private objects writes the others to the
  first slots of its part. The replay must use the same slots. Otherwise it
  clears the only root of an object that the caller still holds.
- Main and each caller can lower one factory separately, but the compiler
  emits a single body. The replay takes that body, not the caller's copy.

A factory returns only an object that it constructs itself. The caller finds
it among the first slots of the range. The result of another factory cannot
be returned, either directly or by an arm of a choice.

Each level can double the number of objects, so the depth limit does not
bound them. The factories called from one factory can create at most 1024
objects together. Recheck these rules when a method can return its argument
or a nested result.

#### Factory calls in Int32 methods

An Int32 method can
[keep the result of a factory](../spec/native/native_instance_stack_method_factories_product_spec.cr)
in a local. The receiver is an object that the method owns. An argument is
a [scalar argument](#scalar-arguments-of-nested-calls), a reference parameter or an owned
object of the parameter's class. The result is always new, so the method
can use it like an object from its own constructor. It can alias, update
or link the result and call its methods, including another factory.

The result can refer to its arguments and to every object that the factory
created. All of them must outlive the calling method's last use:

- Without a collector, the method reserves one output slot for each object
  of the factory and passes the addresses, as main does. Charge these slots
  to the method, once per call. The factory's own frame holds no objects,
  but a path through it can reach an allocating Int32 method. That path
  still counts toward the frame limit.
- With a collector, the method's range has three parts: its own objects,
  the objects of each factory call in source order, and one part that all
  scalar calls share. A factory may write past its own objects, because
  its nested calls need roots too. Those slots are free when it returns, so
  the next call can reuse them. The range must cover the widest call.

A factory may keep an argument in its result. A method with a factory call
therefore keeps all its own objects in memory in the virtual profiles.
A factory can still remove its private objects. It then writes
fewer roots, and the caller must skip the missing ones to find the result.

The receiver cannot be `self`, a parameter or a projected object. A method
that returns its argument, a field or an Int32 cannot supply the local.
A factory counts toward the limit of 64 nested calls. Recheck the root
layout when a method can branch around a call or repeat it.

#### Graph factories

Reserve a separate main entry alloca for every fresh site of every
invocation. Pass the addresses in allocation order after the original
arguments. Count unused nodes and every candidate of a nested choice.
Preserve the order of construction, checked calls and link updates.
The sealed plan checks each allocation and initializer, the nominal
type of each projection and the return alternatives. The placement proof
requires a fresh receiver for each setter, a fresh object or a formal on
every arm and a fresh result of the receiver's class on every return path. Nonallocating scalar
calls cannot publish a reference. Cycles and sharing need no recursive escape
traversal since all nodes live through main.

A multi-site or choosing factory returns the selected address as
`ptr`. A later setter through that result could change a link visible
through an earlier alias. This is safe because getter results rely only
on the nominal type and the lifetime in main. This proof cannot authorize individual drops, ownership transfer to a worker or a
heap schedule. If it fails or exceeds the shared budget, keep the collector.

The [graph product tests](../spec/native/native_instance_caller_graph_product_spec.cr)
compare a fixed later site, nested choices and two factories against
pinned Crystal in debug and release. Keep independent invocations live
together and check distinct storage in the emitted calls. Recheck the
proof when adding a reference source, publication, a new projection,
an allocating callee or a change to the output ABI.

### Ownership sanitizer control

The [optional ASan runner](../scripts/check_native_instance_ownership.py)
uses the [graph driver](../tools/benchmarks/graph_lifetime/compile.cr) to
copy the file passed to `llvm-as` and run the ordinary release executable.
It requires a collector-free bundle. The cases cover factory results in main and in methods, method locals,
including cycles and selected links,
straight-line and conditional Int32 updates,
recursive setters, stack cycles with and without a joined reader, factory results read by
a joined worker and both counted and elided forms of
a shared child, a joined worker and forwarded references.
Each executable must produce its fixture's expected
output with empty standard error.

Mark every function in a private copy of the pre-O2 module, run
`opt -asan-opt-same-temp=false -asan-use-stack-safety=false -asan-use-after-return=always -passes=asan,verify`
and require both load
and store instrumentation. A store through a previously read SSA address
must get its own check. Disable stack safety in the instrumented copy
because LLVM 22 otherwise skips all stores in the method-local fixture.
Run the result with the manifested toolchain's ASan runtime. Using the
pre-O2 IR keeps accesses visible even when O2 would fold the whole graph.
The instrumented binary must produce the same expected output.

Two further copies poison eight bytes just before a live read. After the
last holder dies, a saved result still reads a four-byte field of its heap
child. The first getter in the stack cycle reads an eight-byte self link.
A third copy poisons the receiver after computing the new Int32 and before
writing it. A fourth poisons the first method object's header granule
before its first field store. Require ASan's use-after-poison report.
A fifth copy deliberately publishes the first local graph node and reads
its header in main after the method returns. Require a four-byte read and
a stack-use-after-return report. Substituting the live caller receiver
must allow the ordinary successful run. A sixth copy poisons the first
caller-owned object after the second call and must detect a four-byte
read through the saved result. A seventh poisons the self link just
after the factory initializes it. The getter in main must trigger an
eight-byte read after the factory returns. An eighth poisons the child
saved by a getter before the next argument rewires its parent. Reading
the saved child through the returned holder must trigger a four-byte
read after the outer factory returns. A ninth poisons the second site
after a two-site factory's second call. The first getter on that result
must trip an eight-byte read on the main stack. A tenth poisons a caller's
object after a private holder stores its address. The projected getter must
trip a four-byte read on the main stack. An eleventh poisons a captured
factory result just before main creates the worker. The worker thread
itself must report the eight-byte read of the main stack. A twelfth poisons a
holder before a recursive call whose first method stores nothing. The
method reached by the tail call must trip an eight-byte write on the main
stack. All twelve faults must produce the
expected access kind and width, empty standard output and exit 72.
Recheck the injection sites on changes
to fixtures, layout, drop order or IR names. These controls exercise
specific dynamic accesses. They cannot establish race freedom, absence
of leaks or safety of all executions. Leak detection is disabled.

### First returned method allocation

A two-statement factory returns its exact absolute owner type. It takes
one or more parameters. References and `::Int32` parameters can appear
in any order. [Factories with only `::Int32` parameters](../spec/native/native_instance_scalar_factories_product_spec.cr)
can take several of them, too.
Each reference in a multi-parameter signature must name the exact class
of a declared strong field. Reference arguments can name local aliases,
earlier factory results or saved getter results. In main a chain rooted
at a local can continue through a fresh factory, a direct reference field
getter or a method returning `self` or its sole reference parameter.
The getter reads its receiver's field and takes one Int32 literal or
[no argument](../spec/native/native_instance_object_getters_product_spec.cr).
The forwarding method takes and returns the exact receiver class and
its body consists of the selected formal alone. Factories and forwarding
methods can also take these chains as reference arguments. Each argument
must match the exact nominal type, even if the method returns `self`.
An Int32 factory argument can be an unsuffixed decimal literal, an admitted
Int32 call on a local or chained receiver, or a checked sum of these expressions.
Parentheses group operands. Ordinary calls, counters, worker calls and
direct constructors keep their existing argument restrictions.

Evaluate a chain from the innermost receiver out. Bind the receiver
to the preceding call's exact result ID, evaluate computed arguments
once from left to right, then assign the enclosing call's result ID.
The [program validator](../src/adamas_v2/semantic/project_native_instance_program.cr)
checks computed scalar and reference operands against earlier definitions
of the right type and the exact source occurrences, looking through
grouping. A saved local can reuse an old result ID. A nested producer
takes its own place in the ordered sequence of computed arguments.
Main instructions follow source order, with each enclosing expression
completed after its children.
A trap in a producer or addition stops before later arguments and before
the factory's allocation. The constructor may consume a parameter several
times without reevaluating its producer.

The receiver stays first. Emit ordinary arguments in source order as
`ptr` or `i32`, followed by a pointer to the first surviving root in the
call's allocation range. A factory taking
`(reference, ::Int32)` uses both values as ordinary operands. The
separate counter convention requires an Int32 result and applies to
reference stores and guarded tail calls. Scalar operands occupy formal
positions but introduce no edges into the reference graph.

The simplest factory binds a fresh local to `::Owner.new(...)`, then returns it.
Resolve the constructor to the same inventoried class and reuse its sealed
initializer. The [method IR](../src/adamas_v2/semantic/project_native_instance_ir.cr)
requires one `Allocate`, one ordered `InitializeField` per write and a
terminal `ReturnValue` of that allocation. The scalar form below inserts
one or more `CallInt32` operations before the return.

`Allocate` owns the source `new` call and produces a fresh reference
(value `N + 1` after the receiver and `N` parameters). It has no field,
initializer or value operand. Its lowering requests the owner's measured
size from the collector, traps on null, installs the volatile caller root
and writes the class header.
Each `InitializeField` stores a typed parameter (values `1..N`), a
decimal Int32 literal in a multi-field initializer, or the new object
for the initializer's final `@link = self`. With several allocations it
can also store an earlier one. The constructor may reorder
or repeat any compatible parameter. The initializer's formal zero denotes
the new object, whereas method formal zero denotes the factory receiver.
The operation has no result. The method validator
checks the receiver, value, field identity and write source against the
sealed initializer and the constructor arguments. It rejects missing, reordered and
cross-owner writes before emission. The existing `FieldRead` in a scalar
leaf remains a separate access.

The top-level program keeps its construction instruction with its own
initializer IR. Both paths use the same header and field emitters.
Separating the store grants no authority to elide a heap request, move
the null trap, or shorten a root's lifetime.

For this single-allocation factory the native plan gives each invocation
a distinct caller-owned slot in the existing process-rooted table. Constructors
and allocating invocations receive physical slots in execution order.
The plan records a prefix of already installed roots at each allocation
boundary. The caller preserves that prefix across the call and uses
the result slot for later reference loads. The callee receives the
slot address as a hidden output argument and installs the new object
there before returning. In this leaf body the allocation is the only
collecting operation. The result uses its caller slot as protection as
soon as it exists, without a callee-local slot or a second handoff copy.

The [mixed-argument fixture](../spec/native/fixtures/instance-bridge-factory-mixed-arguments/main.cr)
creates four main objects and four factory results. The instrumented
[host](../spec/native/fixtures/instance-bridge-live-groups/root_order.c)
compares every previously installed slot with its allocation address
before each request and checks the full table on return. It records
complemented addresses and forces a collection between requests,
checking the collector's cycle count. Redirecting the first result
from slot 4 to slot 5 must fail the address check before request 6.
Conservative stack roots can preserve an object despite a missing store,
so observing a collection alone cannot establish root order. Refusing
any one of requests 5 through 8 must trap before output.

A computed argument may itself call an allocating scalar method.
The [product tests](../spec/native/native_instance_product_integration_spec.cr)
interleave three such calls with two factories. The initial owner,
two producers, first result, third producer and second result occupy
slots 0 through 5 in that order. Check each previous slot before every
request, including the two factory requests. Refusing request 3 traps
inside a producer, before either factory. A separate
[trace](../spec/native/fixtures/instance-bridge-factory-computed-arguments/mark_order.c)
records the effects before the first and middle overflow. Refusal of
the factory request would produce its own marker even if both failures
end in the same trap.

The [inline reference fixture](../spec/native/fixtures/instance-bridge-factory-inline-references/main.cr)
places four main objects in slots 0 through 3. An early getter snapshots
the original child before a later argument replaces the field through an
alias. Its existing root stays live. A nested factory publishes the next
child in slot 4 before the outer call installs the holder in slot 5.
Two sibling calls publish distinct children in slots 6 and 7, followed by
their holder in slot 8. In direct and forwarding builds the instrumented
host checks previous slot identities and forces collections between
requests. Entry markers distinguish the mutation and the three child
calls even when reordering would produce identical output. Refuse each
request from 5 through 9 separately and check the trace ends at that trap.

The [chained receiver fixture](../spec/native/fixtures/instance-bridge-chained-receivers/main.cr)
starts with four main roots. The first two factories publish a holder
in slot 4 and a child in slot 5. In
`factory.fresh(first).fresh(second.create(state.mark(2)))` the receiver
allocation precedes `mark(2)`. Its result must occupy slot 6 before the
argument allocates the child in slot 7. The outer call publishes in slot 8.
Two further receivers use slots 9 and 10. A getter preserves the identity
of the object it read and consumes no new slot.
The [product test](../spec/native/native_instance_product_integration_spec.cr)
checks each prior slot before collection, records both markers and
refuses requests 5 through 11 individually. The
[publication test](../spec/native/project_native_instance_program_spec.cr)
passes the final child to a joined worker. Its provenance includes the
intermediate calls, while only the captured child escapes to that thread.
Worker receiver syntax and the process-lifetime root policy stay unchanged.

The [forwarded receiver fixture](../spec/native/fixtures/instance-bridge-forwarded-receivers/main.cr)
distinguishes evaluation from identity. Both operands run, receiver first.
The returned reference follows only the selected operand and uses its
existing root. Even the fresh argument discarded by `keep` occupies its
own slot. With [call elimination](OPTIMIZATION_SDD.md#strong-reference-field-forwarding),
the result aliases the already evaluated receiver or argument. Neither
operand loses its producer, publication, reload or overflow check.
Reusing that pointer across later calls relies on stable addresses in
the current Boehm profile. A moving collector would require a fresh
proof of pointer validity at each use.
The host checks all nine roots, forces collections between requests and
refuses requests 5 through 9 one at a time. Four markers and the output
prefix at each trap check ordering. Overflow inside a discarded argument
or receiver must trap before request 5 reaches the allocator. In the
paired thread publication tests, only the selected fresh object reaches
the joined worker. Exhausting the traversal budget leaves publication
unknown.

Compare two calls to the same method on the emitted product path with
pinned Crystal in debug and release. Interleave a main construction
to distinguish physical slots from the two independent value ID
sequences. Check exact prior-root identities before every allocation
and the initialized result at each handoff. A temporary invalid
root at either boundary must fail even when both references survive
after join. The handoff probe exercises both a delayed slot store and
a temporarily wrong pointer with the expected field value. Clear the
first result slot after its last source use to check that the weak-link
control detects actual loss. The collector profile and shipped
process-lifetime policy remain the same.

A separate Darwin arm64 probe ran the emitted [chained factory](../spec/native/fixtures/instance-bridge-factory-chain/main.cr)
on a GC-managed worker. After the last read the host cleared the child's
direct root. The worker exited before forced collection. Keeping the
holder's `@backup` edge preserved payload 71. Clearing that edge too
cleared the child's disappearing link. Repeat with the pinned collector
in debug and release under direct emission and `ForwardLocalFields`
after layout or rooting changes. Production keeps the direct root.

### First method-local allocation and shadow escape facts

In a scalar method, admit one or more constructions of inventoried classes interleaved
with fresh alias bindings and calls on previously constructed objects.
Scalar calls take a decimal Int32 literal, an Int32 parameter or
[one sum of them](#scalar-arguments-of-nested-calls) and return an Int32. A
reference setter also takes a local of the receiver's class as its first
argument. The two operands may alias.
The final statement must be a scalar call and supplies the result
of the allocating method.
In a constructor, an Int32 operand can be a decimal literal, an Int32
parameter or one sum or difference of them. A strong reference operand must be
an exact nominal reference parameter. A scalar-returning method may also
pass an earlier local or its alias of the field's class. A final initializer assignment
such as `@link = self` binds the fresh allocation's ID. The enclosing
method receiver cannot stand in for either source. Check each write
against its own declaration and source even when values coincide.

A scalar-returning allocating method may also take a reference followed
by an Int32. At the main call site supply a local of the declared class
and a decimal literal. The sealed body distinguishes this form from
a reference-tail method with the same signature. Only the tail form
carries a recursion counter. See the [mixed local fixture](../spec/native/fixtures/instance-bridge-mixed-locals/main.cr).

A direct scalar call must resolve to another
[allocating method](#bounded-method-stack-placement) or to a sealed leaf
that reads Int32 receiver
fields and returns an Int32. A leaf can overwrite a field with its argument
or the result of pinned Int32 arithmetic on the same or another field.
An explicit `if/else` can select which writes execute before the result.
Both arms are limited to the sealed scalar operations and nested branches.
The method IR records each allocation immediately followed by its
initializer writes in parameter order. Calls and allocations share a
source-ordered sequence of fresh SSA IDs. Check the exact receiver, target,
source argument and distinct SSA result for every scalar call, even if
its result is discarded.

A [linked read](../spec/native/fixtures/instance-bridge-local-links/main.cr)
can use a finite path of direct strong-field getters before a scalar leaf. Seal each getter, its source and its literal argument, if it
has one, in receiver evaluation order. The path starts at a fresh local or
a factory result. Resolve each getter in the declared class of the previous field. A
repeated allocation or declaration still consumes a step. The path can pass
[a reference parameter or a factory result](../spec/native/native_instance_linked_reads_product_spec.cr).
Its links are unknown to the method, so both proofs give up there and the
whole method keeps direct emission. They still accept a path that ends at a
parameter. Intermediate pointers need no new root slots because these
getters cannot allocate, publish or invoke other methods. The original
local roots and strong stores remain live.

Resolve the leaf against the declared type of the last field. It takes one
Int32 argument or none and
[computes its result from one field read](../spec/native/fixtures/instance-linked-values/main.cr)
with Int32 arithmetic and constants. Refuse a leaf that reads twice or not
at all, writes, branches or calls another method, since the plan counts one
access for each such call. Reject computed getter arguments and writes
through projections.
Both proof budgets must cover every repeated getter or the whole method
retains direct emission.

For a scalar result, a statement such as `copy = obj` can introduce a
fresh local name for the same allocation. Resolve the right side using
only earlier bindings. An alias of an alias preserves that identity.
Lowering and method validation each walk the source in order. Confirm
the receiver at every call and require the last statement to be a call.
The binding introduces no call, allocation, root or new IR value.
A method that constructs and returns a reference can use the same local
bindings and intermediate operations. A final local name or alias selects
one fresh allocation statically. Both lowering and validation resolve
that name to the same `Allocate` operation. Calls also produce SSA values,
so count only constructors to obtain its zero-based index. A terminal
[conditional return](#partial-graph-placement) instead identifies the
possible allocations and leaves the selection to each invocation.
Reject rebinding, aliases of `self` or the parameter, unknown sources,
reentry, unproven reference stores and incomplete calls.

A [local graph](../spec/native/fixtures/instance-bridge-local-graphs/main.cr)
can connect fresh objects with a call such as
`a.replace(b_alias, 0)`. Both operands must resolve to earlier local
allocations. The callee stores its first argument in one strong field
on its receiver and returns a literal. Check the source operands, field,
method and literal against the sealed IR. The argument and both arms of
a choice must have the declared class of the field. The call carries the argument's
allocation ID separately from the receiver ID. Recursive setters and
writes through a getter, a parameter or the enclosing receiver are outside
this proof. Every edge written this way stays inside the method's fresh
objects. For a scalar return, sharing and cycles alone create no path
from caller-owned storage to a fresh object. A reference return adds a
publication point and requires the [directed closure](#partial-graph-placement).
Revisit both cases before admitting a publishing call or an external store.

[Conditional links](OPTIMIZATION_SDD.md#conditional-local-links) choose
among already rooted local children. Keep one physical strong store per
top-level setter tree in source order. Simplifying a scalar or pointer
select grants no authority to retire a slot or remove an allocation. Both the
[single-guard](../spec/native/fixtures/instance-bridge-local-choice/root_order.c)
and [nested](../spec/native/fixtures/instance-bridge-local-branches/root_order.c)
observers check prior root membership, exact links and scalar values
before and after collection at each subsequent request, then on normal
return. In the nested case the seventh allocation observes all three
physical links and both alias writes, including the unselected objects.
The [independent-input observer](../spec/native/fixtures/instance-bridge-local-independent/root_order.c)
checks exact addresses in 29 slots across four invocations, including
each prior group at every later collection boundary. Refusing a request
must still trap with only the output of earlier completed calls.
Explicit slot checks matter because a conservative scan can retain an
unrooted object.

Reserve one contiguous range of caller slots per invocation, with one
slot per allocation in source order. The caller passes the base address.
If the method calls other allocating methods, append the widest range that
any of them needs. Its nested calls run one at a time and share that part,
while the caller's own slots stay published. A [collection at every
request](../spec/native/fixtures/instance-nested-roots.c) checks the
objects of every active caller.
The method publishes each fresh pointer in its own slot before the next
allocation or nested call. Scalar calls can consume SSA IDs without
consuming slots. Each slot remains a process-lifetime root, and the
source result travels as an Int32. Runtime retention in this baseline
and source-level escape are separate facts.

[`ProjectNativeInstanceEscapeAnalysis`](../src/adamas_v2/semantic/project_native_instance_escape_analysis.cr)
offers `query_all` over the sealed method IR. It issues one fact per
allocation in source order after one shared traversal. A return of its
reference establishes `Escapes(caller)`. A scalar return after the
closed scalar calls establishes `NoEscape(method scope)` only if the
query covers every call and all its leaf operations. Storing an Int32 into the
receiver publishes no reference. Record the allocation,
method scope, covered operation sources and resolved callee dependencies.
Return `Unknown` for every allocation on missing coverage or insufficient
operation budget. The singular query also returns `Unknown` for a method
with multiple allocations.
These queries are bound to the supplied sealed IR. They publish no
cross-snapshot cache and carry no authority to choose storage or edit roots.

The [product spec](../spec/native/native_instance_product_integration_spec.cr)
compares the local and returned forms against pinned Crystal in debug and
release. It compares debug assembler input with the report enabled and
disabled. For the original single addition the local escape query visits
four method operations and three leaf operations. The returned form
visits three operations. Both charge the scalar store as a use of its
destination. A budget of six for the local form or two for the returned
form stops before the terminal return and yields `Unknown(BudgetExhausted)`.
In both modes the spec checks the branch to the null trap and the
order of the volatile root
store, header, field write and first use in the actual assembler input.

### Shadow field effects from method IR

[`ProjectNativeInstanceTaintAnalysis`](../src/adamas_v2/semantic/project_native_instance_taint_analysis.cr)
records field initialization, reads, scalar overwrites and strong
stores in source order from sealed native instance method IR. With a budget
of one, only `Allocate` has been visited. The initialization remains
`Unknown` and there is no initializer dependency. A budget of two
reaches `InitializeField` and records both the write witness and the
initializer declaration. Later initializations add their own field
witnesses and share this declaration dependency within the same construction.
Record that dependency again for each new object. Resolve each call's
receiver ID to its own allocation source. Both queries charge repeated invocations
of the same sealed body separately and record their dependencies in order.
Each witness records the access source, field declaration and receiver
origin.
In a query of the leaf itself, its declaration identifies the symbolic
receiver. The enclosing method, covered operations, and initializer and
callee declarations bind the result to the captured source. Execution may
terminate before a covered access.

For a conditional, visit the condition and both arms in source order.
Presence means an access occurs in the sealed code. An execution takes
only one arm. Count `FieldIf`, `FieldElse` and `FieldEnd` against both
escape and effect budgets. The markers cannot publish a reference or
access a field themselves. A condition that reads a field has its own
explicit `FieldRead` witness. Visit the condition and body of a loop once
in the same way. An execution can repeat those accesses or skip the body,
so their order in the list is not an execution order.

The ordered `field_accesses` list distinguishes `InitializeField` from
later `FieldWrite` operations and includes repeated reads. It is a copy
of the covered prefix. The two presence queries still describe the first
initialization and first read. Charge each visited operation once.
Preserve an observed effect as `KnownPresent` even when a later operation
is uncovered or the budget runs out. An unobserved effect is `Unknown`
in that case. Only complete coverage yields `KnownAbsent` for either one.
A local construction followed by scalar calls has both effects. A method
that returns the constructed reference initializes the field, and any
read by its caller is outside that query. An isolated leaf reads its
receiver field.

The product observation requests these facts from the sealed backend plan
and compares the actual debug LLVM assembler input with and without the
report.
This query supplies no authority to change placement or root obligations.
Foreign retention, publication and collector behavior have separate checks.

### Local field forwarding proof

The [optional instance schedule](OPTIMIZATION_SDD.md#local-field-forwarding)
can reuse the most recently stored Int32 at each read. Query escape and
field effects on the current sealed plan. Each query has a separate
default budget per allocating method. The internal schedule allows 1024
operations if the method calls one that does more than compute with one
field read, because such a call pays for the whole called body. It allows
256 for two or more link guards and retains 64 otherwise. An
explicit limit overrides the default for that query. Include each
allocation, one operation per initializer field, each call and the caller
return. For M objects with N fields and K calls this costs
`M * (N + 1) + K + 1` caller operations
plus each callee body through its return. Charge a setter's store
and literal return on every invocation. Record a write witness for the
holder and update only the named field. For a linked read with H getters,
charge another `2 * H` operations in each query, including repeated calls
to the same declaration. Record dependencies in evaluation order.
Attribute each getter read to the holder at that step. Use the resulting
child as the next holder. Attribute the scalar read to the last allocation
or to the exact parameter declaration for an external link. A missing
origin leaves the proof incomplete.

For a conditional setter tree with G guards, charge two operations
per guard (statement and condition) and three per leaf (call, store,
literal return). Traverse in source order and record each alternative's
write at its store, including a cut before its return. Charge every arm
even if its guard is infeasible. The
[setter visitor](../src/adamas_v2/semantic/project_native_instance_projection_effect.cr)
charges each condition before checking its child allocations. A short
query stops there without a preliminary scan of the remaining guards.
Only a complete visit permits updating the map.

For a later projected call charge the caller operation
once, then a complete trace per distinct link map in first-visit order
for multiple scalar inputs, or per descending interval for one input.
H getters, a three-operation leaf and P such traces cost
`1 + P * (2 * H + 3)`. Two maps that happen to read the same receiver
still need both traces. Disconnected paths with identical maps share
one trace and retain their positions in the reference selector.
Only after matching all traces may the optimizer
[combine scalar choices for this read](OPTIMIZATION_SDD.md#choosing-a-scalar-at-a-read).
Sharing an earlier select still charges the full trace and evaluates
this read's checked arithmetic. A write through an alias affects every
path that reads the allocation and field in any map. An unconditional
write drops the affected proofs. After a conditional write, reuse
requires the same receiver and scalar definition on every signed interval
reaching the reused part of the read. For a shared subtree, one producer
must match all [disjoint incoming ranges](../spec/native/fixtures/instance-bridge-disjoint-ranges/main.cr),
including their constraints on other formals. A gap can exclude a
changed field from that comparison. Paths to one node may
[share a scalar equality proof](../spec/native/fixtures/instance-bridge-proof-reuse/main.cr)
for the same producer. Several proofs for that pair may
[cover one path together](../spec/native/fixtures/instance-bridge-proof-coverage/main.cr)
only if they cover every combination of its inputs. Choosing the proof
that leaves the fewest regions changes the cost of that check. All
regions still need coverage within the shared visit budget. This grants no
authority to merge link maps, remove physical stores or carry a scalar
across an allocation. In the [product check](../spec/native/native_instance_product_integration_spec.cr)
the observer checks all six roots before and after collection and
the actual link after collection. Both the covered case and the
one-value gap rebuild all seven scalar choices after allocation.
The [four-path example](../spec/native/fixtures/instance-bridge-proof-order/main.cr)
uses the same observer with a collection between reads. Rebuild all
twelve choices after allocation in both cases, even when the cheapest
split allowed reuse before collection.
The optimizer still consumes the full access trace and preserves every
physical link and root obligation.
Refresh the entire dependency set even when a new intermediate holder
leads to the same leaf. Independent paths can keep their selected scalar.
An intervening read with a different result leaves older proofs suspended
within the same budget. Each version carries its own dependencies, so an
unconditional write can discard it even while suspended. Every allocation
clears all versions.
The [product probe](../spec/native/native_instance_product_integration_spec.cr)
updates the holder's scalar between two reads of its child's scalar.
It rebuilds the selection after the fifth heap request. The
[C observer](../spec/native/fixtures/instance-bridge-local-choice/root_order.c)
checks the four live roots, physical links and updated holder value on
both sides of the collection before request five, then all five roots
when the program returns.
The [guarded write observer](../spec/native/fixtures/instance-bridge-guarded-write/observe.c)
checks all six local roots before and after forced collection, then
inspects the physical link even when the read cannot reach the holder.
Both earlier reads share one scalar selection. A third read after the
allocation recomputes it. The observer checks slot contents directly
because a conservative collector can also retain incidental pointers.
The same observer checks [compensating writes](../spec/native/fixtures/instance-bridge-compensating-writes/main.cr).
Only the first and third reads share a selection. The middle read retains
its own overflow check and the fourth read after allocation starts fresh.
With the final threshold raised to 11, the third read reuses the middle
scalar only at or below 11. The observer checks the changed physical
link at 11 and the same six roots across collection. Both scalar selects
after allocation are fresh, including the previously reusable subtree.
For [disjoint ranges](../spec/native/fixtures/instance-bridge-disjoint-ranges/main.cr),
the observer checks the physical link on both outer ranges and in the gap.
All six roots must survive collection. Five scalar selects precede the
allocation and the next read computes three fresh selects.
This grants no permission to discard a physical link, setter, allocation,
root or writeback. Ordinary calls and unconditional stores still count once.
After a choice, a read through a link to a caller object needs
[every link state to end at that object](../spec/native/fixtures/instance-stack-borrowed-links/main.cr).
A mix of caller and local receivers lacks a proof. Exhausting the escape
or field-effect budget withholds all substitutions and writebacks for the
method. Exhausting the separate range comparison budget only withholds
the attempted reuse.

The [proof tests](../spec/native/project_native_instance_program_spec.cr)
require 44 operations for the single guard and 68 for its seven-hop
variant. The latter still falls back by default. Seven guards in three
setter trees and a two-hop read across four intervals cost 104. The
24-guard stress case needs five intervals and 243 operations. With 32
distinct cuts the 33 intervals cost 447 operations in total, so this
method keeps direct emission by default and scalarizes at the exact
explicit budget. These limits bound the recorded analysis evidence.
They do not measure the cost of source validation or copying link maps.

For [independent scalar inputs](OPTIMIZATION_SDD.md#independent-inputs)
each proof has independent limits of 32 maps, 32 selector paths,
4,096 transfer visits and 64 nested decisions. These apply alongside
the evidence limit. Five binary inputs changing five different holders
fit exactly. Six and 24 such inputs exceed capacity even with explicit
4,096-operation evidence budgets. Repeated overwrites of the same
holder can fit. A 33rd disjoint path can still exhaust the budget
with only two maps. An incomplete transfer leaves every allocation's
escape result unknown and field coverage interrupted with
`BudgetExhausted`. No partial replacement or delayed writeback survives.

Validation authenticates every source guard, arm and field without
constructing the product. It keeps no link states. A constructor sets each
link of its object, and a setter replaces it by an object of exactly the
declared class. So the declared types prove every
[linked read](../spec/native/native_instance_linked_reads_product_spec.cr),
even past these limits. They cannot justify a scalar replacement. Revisit
this argument before admitting optional links or subclasses.

Source-only alias bindings are checked before these queries. They change
neither the IR operation count nor the allocation identity of a witness.
Require `NoEscape` for every allocation, complete field coverage and no
observability blocker. Match every access in order to the allocation's
receiver origin, the accessed field's declaration, operation kind and source.
Even a cut after the last access prevents forwarding. The
[budget test](../spec/native/project_native_instance_program_spec.cr)
admits 58 writes followed by a read and return for a single field. A
59th write gives ordinary IR identical to direct emission.

Each `Allocate` owns the immediately following `InitializeField` operations.
Each `CallInt32` consumes a fully initialized reference and can precede
another construction. The final call feeds `ReturnValue`. Require a
complete access trace through the last return before replacing any call.
The nested target and the emitted catalog entry must have the same
inventory, method and source operations. The IR validator replays
the field, operand IDs, operator bindings and return against the source.
Start a fresh map for each allocation. Seed one definition per Int32
field from the ordered initializer writes. In partial scalar replacement
every reference initializer consumes its own trace entry and stays in
memory. A forwarded scalar read must find its exact field in the map.
Only a validated scalar write to that declaration changes its definition
along an arm. Fork the map at the branch and join the
two normal exits by field identity. A later read can depend on several
definitions. It cannot see a write from a sibling arm. Carry each field's
exit definition into the next call on that same allocation, including a
join with no reader in its own method. Calls on other objects leave
this map intact. Identify a write or join by both its invocation and its
operation in the shared body. Keep ordinary emission for unsupported
operations, returned references, missing proofs or observable allocations.
The schedule recomputes the proof at emission
and never consumes a projected root table. Placement decisions remain
shadow-only. All three runtime
obligations for root lifetime, allocation failure and collection stand.

[Local store elimination](OPTIMIZATION_SDD.md#redundant-local-field-stores)
uses this same proof. A forwarded read consumes an SSA definition.
A collector entry can observe physical storage. Preserve the last
definition of every Int32 field on every incoming path before each
`Allocate` and at the caller's normal exit, even when no later source
read uses that value. Retain all initializer writes, allocation failure
checks and root publications. These facts grant no permission to remove
a reference store, write barrier or root. If the proof is incomplete,
publish no substitutions for the allocating method.

[Scalar replacement](OPTIMIZATION_SDD.md#scalar-replacement-of-local-fields)
uses the same whole-method proof for scalar and mixed layouts. Under
the default contract the runtime receives every allocation request
with its original size.
Keep the null trap, caller root slot, header and root lifetime unchanged.
Keep each initializer's strong stores and every subsequent setter
call in place. Track each link by allocation ID and field declaration.
A [local path](OPTIMIZATION_SDD.md#graphs-of-local-objects) selects the
last child's current scalar definitions at the read, even after a write
through another alias. Take one step per source getter, including self
links. Never expand the graph beyond those calls.
For an external link, the proof identifies only the receiver. Keep the
checked scalar call on the original reference parameter, even when its
result is discarded. No edge permits removing a root.
Only Int32 stores can move. All reachable local objects must contain
their current scalar values at every subsequent allocator entry and at
normal method return. A checked trap terminates before any later observer.

This permission depends on the closed set of operations between those
points. A new collector entry, recoverable exit or observable use needs
an explicit materialization rule before it can be admitted. Keep direct
field storage for escaping allocations under the default contract.
[Partial graph placement](#partial-graph-placement) permits deferred scalar
stores on physical objects up to those boundaries. Pointer edges still
block stack placement for these method-local objects. Scalar replacement alone grants no authority to
remove a GC root or change a write barrier.

### Shadow check for stack placement

The placement report exposes `escapes` in allocation order. The legacy
`escape` field describes only the first allocation. The
`MultipleAllocations` gap blocks projecting out a range of roots even
when every allocation has a complete local proof. Field forwarding
retains the entire range.

Run the placement query on request against the exact sealed native
instance emission plan. Each result identifies the source allocations and
method through its escape facts and carries the measured layout of the
allocated class and the field-effect summary. The two analyses have
independent operation budgets per method. A direct reference return
blocks the non-escape requirement. An incomplete escape or field-effect
query blocks its respective requirement even when the other query closes.

For sealed local allocations with Int32 receiver calls, the
initializer may install the sealed strong edges described above. Later
leaf operations are limited to scalar field reads, writes and arithmetic.
Require complete operation coverage and non-escape
to close this local observability check. Keep it open and report the source
witness when an allocated class declares `finalize`, the project contributes
to an implicit `Object` or `Reference` base, or the program has a joined
thread or a foreign-retention region. Pinned Crystal construction can
register finalizers without an explicit source call. This check covers
source uses in the current instance profile. Allocation failure and
collector entry remain part of the placement contract.

The implicit-base observer check is defensive in this profile. The class
inventory refuses every source declaration whose root name belongs to the
pinned prelude catalog, so no admitted input reaches the check. Crystal
rejects an added instance variable on `Object` or `Reference` but accepts
an added method, so the refusal is conservative. Support for reopening
prelude types requires their pinned definitions and separate parity checks.

Trace the exact emitted record through the sealed class and measured field
offsets. Its header is an `i32`. Every admitted reference carrier denotes a
strong field edge, and scalar carriers add none. A local mixed record
can have a complete non-escape proof and still carry strong edges.
A returned mixed record also escapes to the caller. Either strong edges
or an escape blocks a stack root projection. Keep the pointer-edge
proof obligation open until stack tracing accounts for every edge.

To isolate this check, run the mixed fixture's `SelfMixed` class with
only `owner.local(7)` and remove the second construction and its call.
The single allocation has `NoEscape` and permits scalar replacement.
Its self edge withholds the shadow root projection. Removing the self
edge permits the projection. Adding a `finalize` method to the mixed
class instead blocks scalar replacement and restores direct IR.

Each assessment derives its open `RootTransitions`, `AllocationFailure`,
and `CollectorEntry` proof obligations from the plan's issued runtime
allocation effects. For a method with a single allocation, the query
projects its caller-root layout when escape, field coverage, observability
and pointer edges allow a local candidate. It binds to the exact
emission plan and every root-level invocation of the exact method IR.
The projection retires those calls' original caller slots and gives every
surviving slot a dense index in the original allocation order. That
index is the live prefix size before the corresponding heap allocation.
Reference returns and top-level constructions keep separate slots.
If evidence is incomplete or the method's calls disagree on the exact
IR, withhold the projection.

Check root ownership against the sealed instruction stream before
emission and before a shadow query can retire any slot. Constructions
and allocating invocations must own consecutive slots in execution
order. Other instructions own none. Reject extra entries, duplicates
and swaps, including a swap between a local and a returned record
that preserves the size of the table and the layout of both records.
With two classes declaring the same local method name, interleave
both sets of calls and a reference return. Each projection must retire
only calls to its exact method and preserve the aliased result.

The projection serves as shadow evidence for placement. Ordinary
compilation uses scanned GC allocation and a caller root. An ABI that
consumes a projection must keep unassigned slots null at every allocation
boundary and keep stack-local addresses out of the process root table.
The projected record uses a fixed-size callee-entry slot and initializes
its header and Int32 field before the scalar leaf reads it. Future
placement must account for all observable bytes and any repeated
allocation in the same frame.

The mixed product control consumes the projection from the current plan
at the assembler handoff in specs. It projects two calls to the same
sealed local scalar method onto a callee stack allocation without a
caller root parameter. It compacts the six original slots to four and
keeps the caller-root handoff for both calls returning heap references.
Before each heap allocation, the collector probe checks the installed
identities and the null suffix. It forces collection at a later
allocation and again after the worker exits to check that the returned
heap objects survive.
A late handoff, a transient wrong live root, a stack address in a future
slot, and a cleared root at worker return each have distinct probe
failures. Later root stores overwrite the leaked stack address, so
post-worker survival alone cannot distinguish that case. The ordinary
and projected source outputs agree with pinned Crystal in debug and
release.

Exercise the local and returned forms over successive captures of the
same file, along with separate low escape and low field-effect budgets.
Run the query at the product backend handoff and compare the actual
assembler input with observation disabled. Compare ordinary local and
returned executable output with pinned Crystal. Use source-defined
finalizers and implicit base contributions to check the observability
barrier and the constructed holder to distinguish scalar layout from a
layout with a reference. Removing an independent proof requirement must
break the corresponding control.

### Allocation effects before stack placement

The validated native runtime profile issues a contract that keeps caller
roots installed for the life of the process, traps on a null allocation
before initialization, and treats each scanned allocation as a possible
collector entry. The manifest identifies the pinned profile and root
policy. The runtime facts loader owns the effect contract. Plan validation
requires the exact effect set supported by the current emitter and
rejects a missing or additional effect before code generation. This check
also applies when a plan reaches the native backend for emission.

The product control forces null at the exact local heap allocation and
observes the trap before the first scalar is printed. The stack trial
omits that call and its failure path.

Also check failures at later, retained allocations. At the product
assembler handoff route the generated allocation calls through a
counter. Forward each request to the pinned collector except for one
chosen ordinal, which returns null. Use unbuffered output in the test
host to observe completed prints before a trap. Count only generated
requests, independently of the root table.

| Mixed program in debug and release | Requests on success | Refuse request 4 | Refuse request 6 |
| --- | --- | --- | --- |
| Ordinary heap | 6 | Trap after 14 | Trap after 14 and 18 |
| Stack trial with the checked requests retained | 6 | Trap after 14 | Trap after 14 and 18 |
| Stack trial without the two local requests | 4 | Trap after 14 and 18 | Complete normally |

The bridge constructor moves from request 4 to 3 and the second
returned object from 6 to 4. Refusing each at its new ordinal recovers
the corresponding output prefix. Every successful run must match Pin.
The retained-request control still uses the projected root table and
leaves the unused heap results unrooted. It isolates the effect of the
request sequence under injection. It provides no equivalence guarantee
for collection, heap pressure, or the point of natural exhaustion.

The pinned collector probe uses the same eight-byte record in a
standalone process on Darwin arm64. It retains the returned pointers
in static roots, caps the heap at 2 MiB, and uses the default failure
handler with zero allocation retries. The collection counter advances
across a successful allocation, and a later allocation returns null
within the cap. Exercise both with C compiled at `-O0` and `-O2`.
The probe makes no forced collection call and does not specify when
collection or exhaustion occurs in product execution.

Reclamation can change later exhaustion even when each call to
`GC_malloc` requests the same bytes. In a standalone variant of that
probe, initialize and read each record, then either leave its static slot
installed or clear it. The retained run reaches null. The cleared run
completes the request budget under the same heap cap. A change to root
lifetime must account for this effect as well as collection during the
current allocation.

At the actual assembler handoff, exercise earlier root clearing separately
from stack placement. Use the mixed fixture and the current sealed
projection to clear the two local slots after their scalar calls return.
Keep all six slots, the same allocation requests, and the checked heap
ABI. Check slot identity and emptiness before each allocation.
Use weak links after worker exit to distinguish the two collectible
locals from the four preserved heap objects. A delayed clear must fail
at the next allocating call. Keeping an extra static reference to a
cleared local must fail the weak-link check even when all six slots have
their expected contents. Force a null return at the second local
allocation to check that the trap still follows the first scalar result
and precedes all subsequent output.

Probe whether the scalar leaf can read from a stack copy while the
original checked heap allocation, initialized record, and caller root
remain in place. Observe the actual leaf receiver and force a collection
at each local allocation boundary. Compare the successful source output
against Pin and force null at each local call. Use separate controls
for a heap receiver, a skipped collection probe, and a cleared root.
Perturb only the verified stack copy at leaf entry and check the changed
output to distinguish its field read from a read through the heap root.
Redirect the emitted field read to the heap root as a separate mutant
control while retaining the stack receiver observation.
This test uses the pinned Darwin arm64 stack bounds and keeps all heap
allocations. The probe controls the collection schedule. Its own reads
can keep pointers live on a conservatively scanned stack. The result
establishes which copy the leaf reads under instrumentation. It cannot
establish that the collector needs a particular slot or that omitting
the allocation preserves observable effects.

Keep the checked allocation and its collector effects in the ordinary
native profile. A change in storage for an otherwise eligible record
needs a contract for both effects before it can remove or move that
allocation. Non-escape, complete field initialization, an empty typed
pointer map, and matching successful output establish other parts of
the placement decision. The Pin comparison covers successful source
execution. Pin's behavior under exhaustion and equivalence of
collection timing are separate obligations.

Keep all three runtime proof obligations open for the pinned profile.
A slot projection still describes a candidate for a separate trial.
Changing root lifetime or replacing a heap allocation requires a
reviewed runtime contract for that transformation and positive and
distinguishing negative controls on the emitted path.

### Virtual scalar locals (experimental placement contract)

The separate `bdwgc-8.2.12-virtual-scalar-locals-v1` profile permits
a completely scalar, method-private record to exist solely as SSA values
when the internal `ScalarReplaceLocalFields` schedule proves every use.
A virtual record has no heap address, allocation request, collector
entry, null check or process root.

A larger method runs as a function and needs an address for its receiver.
For the time of that call the record has an image in the frame of the
caller. The image gets every scalar field that the method can read or
write, and the caller reads the written ones back after the call. Nothing
else uses the image, it never holds a reference, and its address is not an
identity of the object. A called method cannot store or return the address,
because every such method already fails the escape proof.

Virtual records can change allocation ordinals,
exhaustion and collection timing compared with the scanned-instance
profile. Checked arithmetic, evaluation order and source outputs remain
obligations. Every surviving heap request retains all three runtime
effects and a distinct slot, published before the next possible
collection for the lifetime required by the selected root policy.
The default manifest and Direct mode retain all
requests. No escape or field proof alone grants this permission.

The [allocation schedule](OPTIMIZATION_SDD.md#eliminating-local-scalar-allocations)
leaves the sealed plan and its logical roots intact. It changes only
the physical root table for that emission. This contract makes no
claim about stack tracing, reclaiming an existing root early or
preserving the default profile's exhaustion threshold. A new observer,
field representation or collector entry needs a fresh proof.

### Virtual local graphs

The opt-in `bdwgc-8.2.12-virtual-graph-locals-v1` profile includes the
[scalar permission](#virtual-scalar-locals-experimental-placement-contract)
and extends it to a closed graph of fresh objects with Int32 and strong
reference fields. A local graph has no heap identity only after the
[whole-method check](OPTIMIZATION_SDD.md#eliminating-closed-local-graphs)
proves every use. Every edge must stay inside that method's allocation
set for its entire lifetime. A reference to a formal disqualifies the
method even if a later store overwrites it before the first read.
A missing fact, an exhausted budget or any observer leaves the physical
allocation and rooting obligations in force.

Self links, mutual cycles and multiple incoming edges can then exist
as allocation IDs alone. No physical object can point into a virtual
graph. Retire the entire invocation's slot range together. Every
remaining heap object keeps its own registered slot across calls and
collections, including when it participates in a separate physical
cycle. Only a virtual request loses its opportunity for allocation
failure and collection. The default runtime and the scalar-only profile
continue to allocate objects with strong links.

### Partial graph placement

The opt-in `bdwgc-8.2.12-partial-graph-locals-v1` profile includes the
[closed graph contract](#virtual-local-graphs). Under internal
`ScalarReplaceLocalFields` it also permits mixed placement within one
allocating method. Use the [sealed return](../src/adamas_v2/semantic/project_native_instance_ir.cr)
to identify all possible roots. During the budgeted [escape walk](../src/adamas_v2/semantic/project_native_instance_escape_analysis.cr)
record each local holder's possible strong targets, including previous
values and both arms of every conditional setter. The admitted constructor
can only bind self or a formal. A formal edge disqualifies this placement.

Visit each reachable allocation ID once. Mark the whole reachable set
`EscapesToCaller` conservatively, even if a later store cuts the path.
An incoming edge alone cannot cause its holder to escape. Only a complete
walk can mark the remaining objects `NoEscape`. The [consumer](OPTIMIZATION_SDD.md#partial-virtualization-of-returned-graphs)
must independently reject every physical-to-virtual store. Unknown facts,
missing coverage, finalizers, foreign retention and thread publication keep
the whole method physical. This proof grants no stack placement, change
to the collector or permission to retire the returned slot.

The [plan](../src/adamas_v2/native/project_native_instance_emission_plan.cr)
records the original range start and, for a statically selected result,
the start plus its allocation index. Check both entries against source order.
The callee writes surviving objects in order from the first physical
slot of this call. The caller reloads the selected result through its
own slot after compaction. A retired prefix can move the range start,
and a retained predecessor can make the result differ from that start.
Neither changes the invocation's logical identity or creates another root.

A factory can end with an explicit `if/else` or `unless/else`. Each arm
names a previously constructed local or alias, or contains another
complete choice. Normalize both forms to the positive guard and retain
the exact source of each arm.
Each guard compares an Int32 parameter with a decimal Int32 literal using
the authorized `>` operation. Reject missing arms, nonlocal references
and effects inside the arms. Validate each guard and leaf against the
source bindings. Both escape and field analyses charge the condition and
both arm sources for each guard. A short budget keeps every allocation.

Seed one reachability walk with all possible results. Retain the union
of their outward closures, including disjoint cycles, without enumerating
paths or retiring the unselected branch at runtime. The plan must leave
the static result slot empty. The callee selects an address within its
caller's surviving range. The caller reloads the object from that slot
on use, including through an eliminated forwarding call. The
[product checks](../spec/native/native_instance_product_integration_spec.cr)
exercise opposite selections after compaction, subsequent allocations,
mutations, allocation failures and collection after the producer exits.

### Strong reference fields and shadow retention

A main-program construction may combine Int32 and strong reference
fields. Each reference parameter names an exact absolute class in the
captured inventory. Different fields may name different classes. Each
reference argument must name a previously constructed local of its
declared class, including a local alias. Two arguments may denote the
same object. Following the implicit parameter writes, an initializer may end with a single
assignment of the form `@link = self` to a fresh field of the receiver
class. The assignment binds formal zero, the newly allocated receiver,
without consuming a call argument. With no parameters, both `Node.new`
and `Node.new()` construct a self-linked object. All fields must be
initialized once. Keep the single assignment limit. With consecutive
`@first = self` and `@second = self` writes, pinned Crystal can infer a
nilable second field because the first write already uses `self`.
Main constructors still exclude invocation-result arguments.
[Method-local objects](#first-method-local-allocation-and-shadow-escape-facts)
also admit the final self edge. Arbitrary initializer bodies remain
outside the profile. A method with one Int32 parameter or
[none](../spec/native/native_instance_object_getters_product_spec.cr) may
return an exact field directly, including a field of its own receiver
class. A sealed
[reference store](#first-recursive-reference-retention-query) may replace
the constructor value.

Measure each pointer offset through pinned LLVM TargetData and keep the
scanned Boehm allocation and process-lifetime root table. The constructor
seal checks the local and nominal type at each argument position. The
field-load seal checks the source field, physical receiver and terminal
result. The shadow query `field_retentions` records one witness per strong
initializer write in execution order. The value witness identifies the
source argument or the initializer's explicit `self` expression.
This history survives subsequent overwrites. Scalar records have no such
edges. The one-field query returns `Unknown` on a multi-reference record,
even when all arguments denote the same object.

The [origin query](../src/adamas_v2/semantic/project_native_instance_reference_flow.cr)
replays the sealed program in source order. Key each field by the holder's
logical construction ID and the exact field declaration. Resolve aliases
and known call results to that identity. A getter captures the current
child at its call site. Overwriting the field changes future reads while
earlier results still denote the original child. This also applies when
the holder itself came from another getter.

An unconditional store with a literal return installs its reference
argument if both identities are known. An unknown argument invalidates
that slot. An unknown receiver invalidates the matching declaration on
every possible holder. For a guarded tail call, visit each reachable
method once and invalidate every possible store on the same receiver.
A constructor-only factory preserves existing field facts and initializes
slots keyed by the new invocation's identity. With [several constructors](../spec/native/fixtures/instance-bridge-selected-factory/main.cr),
take only the writes whose receiver is the returned allocation. Within
that group each initializer write identifies a constructor position. The corresponding method IR operand identifies
the factory parameter, which selects the actual value and its precise
source occurrence. Each field carries that argument's saved transfer
history, even after its original holder changes. A self write creates a
cycle on the new object. A getter through that cycle visits the producing
invocation once.
An unresolved argument leaves the affected slot unknown, and so does an
operand that names an earlier object of the same call. The same
ordered initializer writes supply historical retention witnesses.
A factory with further local operations and a statically selected result
still contributes a fresh returned identity. Its initial fields may have
changed before return, so leave its current slots unknown. Never forward
a getter from a historical witness.
Publication follows the current slots, including the self edge, and
charges each distinct object once after tracing the capture.
Other allocating bodies, incomplete tail graphs, other calls inside a
method and foreign or thread boundaries clear current field facts.
A later exact store can establish a new fact.

A statically known [returned allocation](../src/adamas_v2/semantic/project_native_instance_program.cr)
pairs an invocation in the sealed main program with the method's exact
allocation operation. A runtime choice supplies no such identity. Its
origin stays unresolved for analyses requiring one constructor, so it
cannot justify forwarding a getter from any one candidate.

The [conditional projection](../src/adamas_v2/semantic/project_native_instance_choice_flow.cr)
keeps the producing invocation and maps each possible returned constructor
ordinal to the target visible at the getter. A field can hold a main
construction, a statically rooted result, or another runtime selection.
Preserve the producing call at each level. Two invocations of the same
factory can use identical ordinals for different objects. When a path
revisits a producer, keep its earlier choice on that path.
Key strong field state by invocation and constructor ordinal. A store
through a dynamic receiver kills that field on every possible holder
across the nested selections. An incomplete walk clears current facts.
A subsequent read of the same selection can use the exact stored value
until another write. Earlier getter results retain their own identities.
No conditional proof changes escape, placement, lifetime or the root table.

The [emitter](../src/adamas_v2/native/llvm_native_instance_emitter.cr)
projects both sides of the mapping through the physical slot plan before
using it. Keep the chosen slot address across calls and reload its
contents on use. Getters can share comparisons, disjunctions and selected
slot addresses across a collection. Always prove the field mapping at
the current read before looking up an expression. A previous selection
does not establish a field's current target after a write. Never reuse
a loaded object pointer. A missing slot keeps the original call and
discards all new expressions from that projection. The
[forwarding limits](OPTIMIZATION_SDD.md#strong-reference-field-forwarding)
apply independently of the placement budgets.

A getter may group return arms only when their projected target slot
expressions match. Validate every physical key and target first, including
arms whose comparisons will be omitted. Preserve all root publications,
strong writes and per-use volatile reloads. In the
[repeated-target program](../spec/native/fixtures/instance-bridge-repeated-choice/main.cr)
three factory calls exercise all three arms. Save six getter results,
force collection at the final allocation and reload each receiver through
its selected address. In a second variant both fields have the same
targets. Allocate between the two groups of getters and check that each
pair loads separately through the same selected address. In both variants
the [probe](../spec/native/fixtures/instance-bridge-independent-factories/choice_roots.c)
checks thirteen distinct survivors after worker exit and detects the loss
of just the last object when its slot is cleared.

In the [nested guard fixture](../spec/native/fixtures/instance-bridge-nested-guards/main.cr)
only two of the four slots per call can be selected. Keep all four in
each of three calls, plus both objects created by main. The
[probe](../spec/native/fixtures/instance-bridge-independent-factories/choice_roots.c)
checks the prior slots before every allocation and all fourteen objects
after worker exit. Its negative control clears the slot for the last
`d`, a self-linked object on an impossible return path. Only that weak
link may disappear.

The [threshold fixture](../spec/native/fixtures/instance-bridge-threshold-guards/main.cr)
selects three of four possible slot addresses over six calls just below,
at and above 10 and 20. Even though no input can select `d`, keep its
allocation and root on every call. The same probe checks all 26 roots,
including the two main objects, and detects loss of only the last `d`
when its slot is cleared. Compare output against pinned Crystal in
debug and release with direct emission and field scalar replacement.

The [adjacent range fixture](../spec/native/fixtures/instance-bridge-equivalent-guards/main.cr)
returns the slot for that invocation's `b` throughout `(10, 20]`.
Eliminating the cut at 15 changes only the slot selection. The same probe
checks all 30 roots for seven calls and two main objects, including a
negative control that clears the last unselectable `d` after all calls.

The [nested range fixture](../spec/native/fixtures/instance-bridge-propagated-ranges/main.cr)
removes two comparisons from the return choice. All four objects remain
possible results. Each of thirteen calls still publishes four distinct
slots before returning. With the two main objects, the probe checks 54
roots before and after collection. The last call returns `a`. Clearing
only its self-linked `d` slot before worker exit must lose just that
object after the worker is gone. This also checks the lifetime of an
unselected alternative.

The [inverse selection fixture](../spec/native/fixtures/instance-bridge-inverted-choice/main.cr)
keeps fourteen physical roots. Its second getter may reuse the first
getter's slot selection inside an outer choice after collection. This
requires the same producer and both exchanged slot addresses. Check
every default key, including keys in a disjunction, and retain the
outer choice. Check fresh getter and receiver loads in the assembler input.
After worker exit the probe checks survival with all slots intact and
loss of only the isolated final node when its slot is cleared.

The [independent choice probe](../spec/native/fixtures/instance-bridge-independent-factories/choice_roots.c)
checks membership of every prior allocation in the root table before
forcing each subsequent collection. The [program](../spec/native/fixtures/instance-bridge-independent-factories/main.cr)
has thirteen requests. Reference forwarding alone retains all thirteen.
Partial graph placement removes one private node per cycle factory call.
The final allocation forces collection between projections of the second
holder. Check the shared slot address and both volatile loads in the
actual assembler input. After worker exit, force another collection and check
eleven distinct objects through disappearing links. As a negative control,
clear the last, self-linked node's slot before worker exit. Only its weak link
must disappear. This tests the physical root table and does not infer
reachability from stack contents during the run.

Calls with a statically known result have distinct identities even with
identical arguments. A factory result starts a new origin
at its call and return sites. A single argument may annotate this
transfer. With several arguments only the individual field witnesses
select argument sites. The factory receiver contributes no earlier
history to that result. Main construction IDs come first,
followed by returned allocations in invocation order. These IDs are local
to the sealed program. The emission plan assigns physical root slots in
execution order. For a proven getter the optimizer retains the kind of
root together with its owner. A construction uses its logical ID and a
returned allocation uses its producing invocation's result ID. The plan
resolves that ID to the selected object's slot even when earlier
constructors retain their own roots. Loading at the getter preserves
the reference across later field writes. The load uses an existing GC
root without shortening its lifetime or changing placement.

A separate Darwin arm64 probe adapted the [caller root host](../spec/native/fixtures/instance-bridge-method-allocation/compiled_roots.c)
to the [two factory calls](OPTIMIZATION_SDD.md#strong-reference-field-forwarding)
in slots 1 and 2, with the holder in slot 3. After worker exit and forced
collection, both returned objects survived in debug and release. Clearing
slot 1 before exit lost the first object. Clearing slot 2 alone failed
the slot check even though the holder kept the second object alive.
Clearing slots 2 and 3 lost that object. Recheck both slot identity and
weak links if the collector, holder layout or root lifetime changes.

Both publication walks can reach returned objects through field stores.
Direct foreign slot arguments still require main construction roots.
A return escapes the method to its caller even if the object never reaches
a joined worker or foreign slot. None of these facts changes GC placement.

Proof links share earlier results. A query walks them iteratively, charging
the selected formal for a direct return and both the receiver and value
paths for a field transfer. Count each sealed invocation once per query,
even when the two paths share a getter. A store carries its own source
witness. The transfer limit bounds proof expansion per query. The initial replay and
finite tail walk are separate. A short budget or missing origin supplies
no allocation certificate, even on a repeated query. Neither retention
nor field identity authorizes a placement change, a root removal or
an escape decision.

Compare two source aliases against pinned Crystal, then compare the
actual assembler input with and without observation. A separate runtime
control clears the direct child roots after the last source use in a
GC-managed worker. Collection after worker exit must preserve the
retained child and clear the unretained one. Allocating just the holder
with the collector's atomic allocator is the negative control.
The worker in that retention control belongs to the test harness.

### Joined thread publication

The first source-level handoff is a root execution region in the pinned
Crystal native instance profile:

```crystal
result = 0
::Thread.new { result = selected.bump(1) }.join
puts(result)
```

The region has three consecutive statements and an otherwise unused
result local. The block captures one local bound to a construction in
main or to a saved reference. Main may compose direct field getters with
methods that return exactly `self` or their sole reference parameter.
The receiver, parameter and result of such a method have the same
nominal type. Local aliases preserve the same binding. A worker can read its scalar
receiver directly as above or obtain it through one reference field, as in the
[graph fixture](../spec/native/fixtures/instance-bridge-thread-graph/main.cr).

```crystal
result = 0
::Thread.new { result = selected.item(7).bump(1) }.join
puts(result)
```

The context carries `selected`. The worker evaluates the getter once and
passes its result directly to the scalar call. The getter must read and
return a single reference field on its receiver. The scalar method has a
receiver with one `Int32` field and may read it and perform wrapping
arithmetic. Both calls take one literal `Int32` each. Worker result IDs
are local to this region. A worker getter can have the same numeric
result ID as a main call. The two values belong to separate scopes.

The program seal checks both operands against the source. To check the
capture, follow the receiver of each getter and only the returned operand
of each forwarding call back to a main construction or the result of
a sealed factory invocation in main. The sealed method IR identifies
the returned formal or the exact returned allocation. The other operand
keeps its evaluation and rooting effects.
The seal checks getter receivers. Resolving the value stored in the field
is a separate shadow query that may yield `Unknown`. A second getter
inside the worker, checked worker arithmetic, worker allocation, worker
mutation, detached execution and multiple handoffs remain outside scope.
The program seal checks the exact receiver expression, creation site,
join and output. A project declaration that can replace or reopen
`::Thread` closes this path. The seal authenticates the locked Crystal
thread and pthread sources. Ordinary macro admission applies to both
worker calls and the output.

Use the verified collector's pthread create and join entry points on the
pinned Darwin arm64 target, with a stack context owned by main. The
receiver remains in the existing scanned process-lifetime root table.
Main initializes the context before creation and observes the worker's
scalar write only after successful join. A create or join error terminates
the process before the continuation or the context's lifetime can end.
The worker does not use Crystal's event loop or standard output.

The direct `ThreadShared` query identifies the captured allocation
and records the call on it and the join. Resolve the captured value from
the result saved when main executed the call. Its `transfers` preserve the
getter calls, initializer bindings and intervening reference stores with
their source handles. For a field read, visit the receiver before the
stored value. For a forwarding call, record the call and exact return
expression, plus the argument source only when the parameter is returned.
Follow only that operand's history, even if both operands denote the same
object. Count shared calls once. An alias adds no invocation. A later
replacement of the same field cannot change this history.

The separate shadow escape query takes the last known field bindings at
`::Thread.new`, including writes through aliases. Later writes after
`join` cannot change that snapshot.
Starting at the capture, follow every strong field, even on branches the
worker never reads. The walk shares the [strong field traversal](#escape-through-strong-fields)
with foreign retention. Each boundary supplies its own root and snapshot.
`EscapesToThread` records the creation and join sites and the first
breadth-first path to each visited object. Each positive fact carries
the capture's historical `transfers` and its own forward `path`. The
capture has an empty path. A holder in the history escapes only if it is
also reachable at publication. Mark objects on discovery to terminate
self-links and mutual cycles.

After reference replay, charge one operation per distinct transfer to
resolve the capture. The direct query also charges one publication lookup.
The escape query instead charges one operation per expanded allocation,
including the capture. An unresolved capture or incomplete origin yields
`Unknown` for every candidate. Keep proven paths when a sibling edge is
unresolved. An incomplete walk yields `Unknown` for unproven objects.
A missing region or an object from another capture also yields
`Unknown` in the escape query. Only complete coverage permits
`NoEscape`, scoped to this handoff alone. These facts grant no placement,
ownership or reclamation authority. Observing them must preserve the input
to `llvm-as` byte for byte.

Verify at the ProductCompiler boundary against pinned Crystal in debug
and release, using two captures of the same nominal type with distinct
values. A runtime probe checks that the worker ran on a different system
thread. A synchronous replacement must fail that probe, and a forged
same-type capture must fail the program seal. Deferred execution makes a
load moved before join observe the initial zero. Forced pthread create
and join failures prevent the continuation. Refusals leave no native
artifact.

The [main getter fixture](../spec/native/fixtures/instance-bridge-thread-capture/main.cr)
saves a node through `a.link(0)` and its payload through `saved.item(0)`.
Main then replaces both fields. Publishing the saved payload yields 38.
Publishing the saved node and reading its current payload on the worker
yields 12. Following the replacement link from `a` would yield 72.
Check these distinct outcomes against pinned Crystal and verify that
losing an earlier store witness or charging a shared transfer twice
breaks the evidence or budget assertions.

The [forwarding fixture](../spec/native/fixtures/instance-bridge-thread-forward/main.cr)
changes only the body of `pick`. Returning `self` publishes the first saved
payload and yields 12. Returning the argument publishes the second and
yields 38. Each history includes two selected calls to `pick` and one
getter. Both programs evaluate `fresh(71)` into a separate caller root.
Reversing one inner call selects the factory result and yields 72
for each choice of return operand.

The [invocation fixture](../spec/native/fixtures/instance-bridge-invocation-identity/main.cr)
calls one factory twice, then stores the second result in a holder. Main
saves that object through a getter and a forwarding call before replacing
the field with the first result. The worker observes 72. Main still
observes 12 from the first object. Check the history in order from
`pick` through `item` and `replace` to the second `fresh`. Capturing
the second result directly requires only its own call. One operation
short of the required budget must leave the origin or publication unknown.
Use equal factory arguments as a separate identity check.

### First foreign reference boundary

Admit one source-owned POSIX thread-specific storage round trip in the
pinned single-file Crystal native instance profile on Darwin arm64. The root
`lib ForeignSlot` declares the exact collector `GC_base` and libSystem entry points.
An identity check against `GC_base` observes an already constructed object
through a call with no retaining effect. A separate sequence creates a
private `pthread_key_t`, stores an already constructed object's address,
reads the address back, checks its identity, and deletes the key. Arguments
can name aliases of earlier root constructions. Each guard exits with status
1 on failure, before the continuation. A failed path may leave the key for
process teardown. The sealed program checks the FFI declarations, the source
operands, the private key and the order of the region. Other foreign calls,
callbacks, raw pointer use, a key that outlives the region and additional
source contributions to the binding are outside this corridor.

The shadow query reports `FFIExposed` for either object and
`ForeignRetained` for the object stored in the foreign slot. These facts
describe edges in the admitted region, including storage after the retaining
call returns and before deletion. The release witness marks key deletion.
A query outside the sealed allocation set or operation budget yields
`Unknown`. `KnownAbsent` refers to coverage of these explicit source FFI
edges. Boehm liveness comes from the usual scanned root slots during the
TLS lifetime. The shadow report provides evidence. Placement, root removal,
and reclamation require a published memory plan.

Check both objects with different values through the real ProductCompiler
and pinned Crystal. A successful status substituted for the storing call
must fail the address comparison at runtime. Exercise source refusal and
forge a same-type retained operand to test the seal. Compiling with a
shadow observer must preserve the assembler input. This change can be
reverted as a single native instance corridor.

### Escape through strong fields

On the successful path through the sealed region, the private TLS key
keeps the stored address until deletion. Ask which allocations visible
to main are reachable through that address. The
[escape query](../src/adamas_v2/semantic/project_native_instance_escape_analysis.cr)
seeds `EscapesToForeignSlot` only at the construction passed to
`pthread_setspecific`. The `GC_base` borrow supplies no seed. The
direct FFI effects above still describe only the addresses passed to C.

Use the [ordered field state](../src/adamas_v2/semantic/project_native_instance_reference_flow.cr)
at the store. The sealed region admits no intervening source mutation.
An exact write through an alias replaces the old edge. A later write
after key deletion cannot change the snapshot. Follow every resolved
strong field from its holder to its current child. Other holders of that
child gain no fact from the incoming edge. For each hop record the holder,
child, initializer or store source, call site and the expression that
supplied the value, including an initializer's `self`.
Only positive facts carry the store and deletion witnesses. The retained
root has an empty path.

After source replay, traverse in breadth-first order. Enqueue each
allocation once and keep its first predecessor. This selects a shortest
path, with field declaration order breaking ties. Charge one unit per
expanded allocation, including the root. Two fields that reach the same
object still have distinct initializer witnesses. They share one expansion.
The budget bounds expansions, while the cost of each expansion depends
on the number of fields. A self edge or a back edge to a discovered
object remains visible in the field snapshot. Neither can replace a
predecessor, including the root's empty path. The traversal still explores
the other fields. A disconnected cycle gains no reachability from its
own links. Test the edges themselves as well as reachability, since
deleting a back edge can leave the same set reachable.

An unresolved field leaves resolved siblings available for traversal.
Keep proven paths and the first cause of incompleteness in traversal
order. A later budget stop cannot erase an earlier missing field. Unproven
objects remain `Unknown` on an incomplete walk. An absent region or an
allocation from another capture also yields `Unknown`. Only a complete
walk can issue `NoEscape`, scoped to this key and interval. Allocations that
remain inside a method, other sinks, storage placement and root removal
need separate proofs.

The [chain fixture](../spec/native/fixtures/instance-bridge-foreign-graph/main.cr)
distinguishes the constructor child, its replacement before the store,
and the replacement after deletion. The [branching fixture](../spec/native/fixtures/instance-bridge-foreign-branch/main.cr)
reads the child of each holder before the store and after an alias
write following key deletion. Compare both native modes to pinned Crystal and
compare assembler input with the observer disabled. The
[semantic tests](../spec/native/project_native_instance_program_spec.cr)
cover shared children, duplicate siblings, a shorter third edge, nominal
mismatches, field-specific invalidation and exact budget boundaries.

The [cycle fixture](../spec/native/fixtures/instance-bridge-foreign-cycle/main.cr)
reads distinct payloads one and two hops away, before publication and
after deletion. A mutual pair returns to its starting objects and a
disconnected self-link stays on its own object. Check both the observed
values against pinned Crystal and the field edges against the source.
Move the TLS seed to that self-link, then connect it to the pair via
an alias. Query every budget in reverse object order and keep the path
to the cycle entry unchanged. The [zero-argument fixture](../spec/native/fixtures/instance-bridge-foreign-self/main.cr)
also checks the emitted root store precedes each self write. These
controls establish reachability for this key. They supply no evidence
of cycle reclamation.

### First recursive reference-retention query

The first recursive input is a native instance method with an exact reference
formal, an Int32 counter, and an Int32 result. Its body can store that formal
into its receiver's exact strong reference field before either returning an
Int32 literal or tail-calling a method on the same receiver and forwarding the
reference unchanged. The recursive arm requires a positive counter and uses
wrapping subtraction by one. The other arm returns an Int32 literal. Calls
are sealed to the same source inventory before emission. No allocation, foreign
call, or thread operation is admitted in these bodies. The current scanned
collector and existing root policy still apply.

The query follows at most one outgoing call per visited method. Its work
budget counts distinct discovered method bodies in the sealed program. Full
discovery includes identifying a recursive component and its unresolved
edges. A store gives a positive may-retain witness. A covered acyclic caller
can inherit that witness. Retention through an unresolved recursive edge
remains `Unknown` and blocks `NoEscape`. A previously observed direct store
remains a witness after a budget cutoff. The [ordered field query](#strong-reference-fields-and-shadow-retention)
separately determines which value a later getter can observe.

Compare a mutually recursive pair with a store in one body, the same cycle
without a store, and acyclic calls with and without retention. Repeat fresh
bounded queries in both entry orders and compare exact dependency and cycle
edge handles. Vary the input counter at the source and rebuild. Compare
executable results against pinned Crystal and require the shadow observer to
leave the assembler input identical. These summaries are scoped to the
sealed program. They do not authorize changes to allocation or reclamation.

### Call-scoped C export borrows

The C export boundary takes its ABI from the exact root declaration in the
sealed source inventory. Its validated emission plan binds the public
symbol to that declaration's body. Both the C header and the LLVM
wrapper use this authority. A reachable helper with the same ABI cannot
serve as the public entry.

The `BorrowedBytes` input borrows the caller's bytes for one call and
allows checked reads. The `FrameOutput` argument allows staged writes
for one call. The wrapper passes a private stage to Adamas and publishes
its fields to the caller only on success. The closed scalar graph
allows these handles as local values and as parameters to validated
helpers. Returning a handle, storing it in a longer-lived location, or
passing it to foreign or unknown code is outside this slice. The borrow
contract grants no ownership transfer or exclusive aliasing guarantee.

The same-signature helper control must verify which body the emitted
wrapper invokes. A reachable helper returning a borrowed handle must
fail before artifact publication. The hosted byte and frame controls
cover checked reads, failure without changing the caller's output, and
the C and C++ ABI in debug and release.

### First consuming foreign call

On the pinned Darwin arm64 instance path, the exact root `ForeignSlot`
region owns one private `pthread_key_t` after a successful
`pthread_key_create`. It may check that the fresh slot is empty with
`pthread_getspecific(key).null?` before the existing store and read.
`pthread_getspecific` borrows the key for a read. `pthread_setspecific`
uses the key to write the thread's slot while retaining the object there.
`pthread_key_delete` consumes the key on the success path and removes
the foreign storage edge. The GC object remains subject to the existing
root and collector policy. Each failed guard exits before the continuation.

The region seals the acquisition, any empty-slot read, the store and read,
and the consuming call to the exact source operands and target ABI.
Only this sequence may use the private key. A later root use, including
a copy or a second deletion, is refused at the key before staging.
An isolated assignment to the key receives the unsupported rebinding
diagnostic. A read on the right of an assignment still refers to the
consumed key. A matching formal in a separate definition, block, or Proc
body does not refer to the root key. Captures still count as uses.
General handle aliases, key reuse, additional lifetimes, and branch
joins are outside this slice. No general FFI ownership inference or
allocation plan takes this call as authority.

The pinned Crystal oracle and ProductCompiler run the read-before-write
sequence in debug and release. A linked C probe observes the exact key
passed to the real POSIX create and delete operations. Replacing
deletion with a success status must leave an outstanding key at process
exit and fail the probe. Negative source cases cover reading, writing,
deleting, copying, and rebinding the key. The program seal rejects an
outside binding independently of the builder, and it requires the
empty-slot witness to be present exactly when its call is in the source.
Revert the corridor as one change.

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
