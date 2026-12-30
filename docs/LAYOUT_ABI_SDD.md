# Layout and ABI Facts SDD

**Status:** PROPOSED. No layout, ABI, or backend capability is admitted or design-sealed.
**Purpose:** Define the boundary from semantic identities and target inputs to immutable, context-specific representation and call facts. This is a candidate contract, not an implementation plan.
**Crystal profile.** Follow [FRONTIER_SDD.md](FRONTIER_SDD.md) for admitted behavior against Crystal 1.21.1 and its standard library at upstream commit `73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef`. The [Adamas profile](ADAMAS_LANGUAGE_DESIGN_SDD.md) requires explicit interfaces. Cross-compiler Crystal binary interoperability is a separate open contract. Keep the release pin fixed during ordinary SDD edits; a new pin requires an explicit decision and refreshed compatibility differentials.

## Problem and bounded evidence

The v2 repository has only its Crystal module scaffold. The legacy `../adamas` checkout is dirty and in progress; the source and historical records below describe inspected source shape, not independently reproduced runtime failures or current correctness.

| Evidence in legacy checkout | Design pressure (not a claim that the bug remains) |
|---|---|
| A historical layout record reports a generic value owner taking an 8-byte fallback before a 16-byte type was registered; it also records later fixes and rejects relayout during lowering. ([incident](../../adamas/docs/layout_freeze_proposal.md#L37), [recorded fix/rejections](../../adamas/docs/layout_freeze_proposal.md#L95), [late owner case](../../adamas/docs/layout_freeze_proposal.md#L148)) | A finite layout demand must be complete before dependent facts are published or consumed. No guessed size and no silent relayout underneath an active consumer. |
| HIR computes union field storage before MIR union descriptors are available, using names and HIR metadata; MIR later registers descriptors and refreshes union storage. ([HIR classifier](../../adamas/src/compiler/hir/ast_to_hir.cr#L51551), [MIR registration/refresh](../../adamas/src/compiler/mir/hir_to_mir.cr#L3353)) | Preserve distinct contexts, but give each fact one owner and a dependency-checked handoff. |
| Legacy source has an actively consumed shared `LayoutContract` across HIR, MIR, and LLVM, while retaining distinct field, container, and tuple predicates/plans. ([tuple geometry](../../adamas/src/compiler/layout_contract.cr#L89), [field consumer](../../adamas/src/compiler/hir/ast_to_hir.cr#L51907), [container consumer](../../adamas/src/compiler/mir/hir_to_mir.cr#L997), [LLVM consumer](../../adamas/src/compiler/mir/llvm_backend.cr#L3289)) | Existing unification is useful precedent, not proof that all ABI questions share one representation. Keep context explicit and do not port a mechanism without new falsifiers. |
| MIR type registration consumes `ClassInfo.size` and `ivar.offset` when constructing backend-facing types. ([registration](../../adamas/src/compiler/mir/hir_to_mir.cr#L3461), [offset handoff](../../adamas/src/compiler/mir/hir_to_mir.cr#L3508)) | Lowering should consume a versioned layout fact rather than silently substituting another size/offset oracle. |
| Legacy source has a tagged-union payload alignment computation and separate raw-pointer union kinds; HIR also classifies some unions before MIR metadata exists. ([HIR union descriptor](../../adamas/src/compiler/hir/hir.cr#L3271), [MIR union kind/layout](../../adamas/src/compiler/mir/mir.cr#L1435), [descriptor construction](../../adamas/src/compiler/mir/hir_to_mir.cr#L3353)) | Union tag, payload, alignment, and carrier must be represented together, including specialized representations; one early size alone is insufficient. |

Pinned Crystal source provides an important counterexample to copying legacy geometry: `Proc` is represented as a two-pointer pair and nullable proc representation can reuse that pair, while mixed unions use a target-aligned tag/payload form. The target-machine `DataLayout` supplies pointer size, size, field offsets, and ABI alignment; pointer scanning is a separate recursive property, not a synonym for value/reference representation. ([pinned `Proc` type mapping](https://github.com/crystal-lang/crystal/blob/73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/src/compiler/crystal/codegen/llvm_typer.cr#L59), [DataLayout use](https://github.com/crystal-lang/crystal/blob/73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/src/compiler/crystal/codegen/llvm_typer.cr#L582), [pinned union layout](https://github.com/crystal-lang/crystal/blob/73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/src/compiler/crystal/codegen/unions.cr#L17), [pointer scanning](https://github.com/crystal-lang/crystal/blob/73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/src/compiler/crystal/codegen/types.cr#L48)) These are selected-target source facts to preserve, not universal representations to impose on v2. The pinned GC surface distinguishes allocation/collection modes and exposes controls, roots, weak references, and finalizer hooks; `object_id`, `same?`, weak references, and FFI can make identity/retention observable. Representation or ownership decisions must retain relevant GC/address/weak-reference/finalizer/FFI dependencies; exact linked collector behavior remains an open target/runtime contract ([GC API](https://github.com/crystal-lang/crystal/blob/73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/src/gc/boehm.cr#L306), [WeakRef](https://github.com/crystal-lang/crystal/blob/73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/src/weak_ref.cr#L16), [Reference.same?](https://github.com/crystal-lang/crystal/blob/73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/src/reference.cr#L69)).

## Proposed fact model

`TypeKey` and `MethodInstanceKey` remain semantic identities as defined by the [Semantic Kernel SDD](SEMANTIC_SDD.md). They contain no byte size, offset, carrier, or calling convention. A semantic type can have different representations in different contexts. Display strings and hash values may index lookups; structural keys/digests must be equality-checked.

```text
TargetKey = (triple, dataLayout, ABI/platform options, runtime ABI revision,
             backend/compiler artifact identity)
RepresentationProfileKey = (layout-affecting carrier/header policy, revision)

BuilderLayoutKey = (builderId, inputViewEpoch, TypeKey, LayoutContext, TargetKey,
                    RepresentationProfileKey, knownDependencySet)
LayoutFactKey = (projectSnapshotId, TypeKey, LayoutContext, TargetKey,
                 RepresentationProfileKey, dependencySignature)
CalleeAbiKey = (projectSnapshotId, MethodInstanceKey | ExternalSignatureKey,
                BoundaryContext, TargetKey, RepresentationProfileKey,
                declarationDependencies)
CallTransitionKey = (projectSnapshotId, callSiteKey, CalleeAbiKey,
                     actualArgumentTypesAndPromotions, callerOwnershipAndEffectContext,
                     blockCaptureContext, TargetKey, RepresentationProfileKey,
                     dependencySignature)

LayoutFacts = { size, alignment, fieldOffsets?, elementStride?, tag?, payload?,
                carrier?, accessPlan?, pointerTraceShape?, sourceVisibleQueries?,
                dependencies }
AbiFacts = { calleePhysicalSignature?, callSiteTransitions?, callingConvention,
             closureEnvironment?, cleanup/root obligations, dependencies }
FactResult<T> = Ready(T) | Waiting(demands) | Partial(unknowns) |
                Failed(diagnostic) | Cancelled
```

These are proposed data roles, not required public types. `BuilderLayoutKey` identifies private provisional work before the final input signature exists; its facts may satisfy builder-local semantic/layout demands but cannot enter shared caches or be served externally. Only after closure stabilizes may those results be resealed as immutable snapshot-bound `LayoutFactKey`/`CalleeAbiKey`/`CallTransitionKey` facts. Final dependency signatures cover semantic contribution state, selected target/backend/runtime inputs, representation policy that can affect shape, and transitive source/semantic/layout inputs. Hashes are indexes only; cache admission checks structural keys and the recorded dependency set. Partial/failed values never masquerade as `Ready` and are not admitted to complete-fact caches.

**Representation and memory seam.** Separate the physical representation policy from placement and reclamation. Stack, slab, or heap placement and ARC, atomic ARC, or GC reclamation must not be one mutually exclusive layout enum. Establish a stable baseline `RepresentationProfileKey` before publishing layout, or include every layout-affecting choice in that key and invalidate dependent facts before publication. Later memory selection may vary placement/reclamation without changing published facts only when it preserves their representation contract. If it changes object headers or a carrier, it is a new profile and requires recomputation of dependent layout and ABI facts; a finalized ABI fact cannot silently drift. Semantic class identity is independent. Source-visible `sizeof`, `instance_sizeof`, `alignof`, `offsetof`, pointer/address behavior, and documented GC/weak-reference/finalizer contracts follow pinned Crystal semantics; hidden allocator metadata is not automatically source-visible layout. Ownership facts must retain dependencies on GC participation, address/weak/finalizer observability, and FFI exposure/retention where those affect a legal plan. Strong-reference liveness alone does not prove transparent substitution of reclamation strategies. Detailed ownership and reclamation algorithms belong in the later Memory SDD.

## Layout contexts and one authority

The authoritative layout service owns size, alignment, and offsets for a semantic type under a context, target, and representation profile. Context is explicit; equal results in two contexts are allowed but not assumed.

| `LayoutContext` | Facts consumers need |
|---|---|
| Object/value field | Owner-relative offset, slot extent/alignment, access/materialization operation, and any carrier indirection. |
| Tuple or named-tuple element | Element representation and aligned slot geometry; preserve semantic field/key order independently of byte offsets. |
| Union value or union payload | Variant mapping, tag representation/offset, payload offset/extent/alignment, total size/alignment, and wrap/unwrap operations. Nullable/raw-reference cases are explicit specialized facts, not name heuristics. |
| Array buffer element | Element stride and alignment, allocation extent arithmetic, and element load/store/copy/drop operations. Container header layout is a separate context. |
| `Pointer(T)` pointee / `Slice(T)` element / `StaticArray(T, N)` element | Pointee or inline-element size/alignment/stride under the selected target; do not infer element stride from the descriptor or an unrelated field slot. |
| Call argument / result / closure capture | Physical carrier and access/ownership operations for that boundary position. These may differ from field representation. |
| External C field / argument / result / callback | Platform C ABI layout and calling facts plus retention, root, pin, and callback-lifetime obligations where applicable. |

The layout service must complete all finite by-value dependencies before returning `Ready`. A reference edge can close recursive object layout when its selected representation is finite; a by-value cycle with no finite representation fails with a typed diagnostic. Size, alignment, offset, stride, and allocation arithmetic are checked for overflow and valid alignment. Unknown target facts, unresolved generic arguments, or unsupported representation rules yield `Waiting`, `Partial`, or `Failed`, never a magic pointer size or a guessed offset. Pointer-width values come from the target-machine `DataLayout` in `TargetKey`, not an implicit global 64-bit constant. Where GC scanning is required, the fact handoff carries a target/profile-bound recursive trace shape; the Memory SDD owns how it is used for allocation, roots, and reclamation.

Layout consumers do not reconstruct by spelling, independently classify a union, or recalculate an offset. The backend may lower a `LayoutFacts`/`AbiFacts` plan into target IR, but names and hash iteration order are not authority. Any unavoidable backend-specific lowering rule must be represented in the target/profile dependency and checked against the authoritative fact.

## Access, copy, and union operations

A slot's reserved extent is not necessarily the value's semantic size or the operation's access width. The plan distinguishes slot size, value size, address/carrier, load/store width, and materialization. This allows a pointer-carried value to occupy a pointer slot while its pointee has a different size, and allows fields, array elements, and call boundaries to use different carriers lawfully.

Copy/move/borrow/drop and load/store are explicit operations attached to the context facts or a referenced ownership contract. A bulk-copy plan records source/destination extents, alignment, element stride, overlap permission, and required per-element work. Use a target-valid non-overlapping copy only when disjointness is established; use an overlap-safe operation or element semantics when it is not. A raw byte copy is not presumed valid for nested pointer-bearing values, unions, or values with ownership obligations. These rules do not select a memory strategy.

Union facts contain the complete selected representation: variant-to-tag mapping when tagged, tag width/alignment, payload offset/alignment/maximum extent when present, total size/alignment, and conversion operations. A `Nil | Proc` or other reference-like union is not assumed to be either a raw pointer or a tagged payload merely from spelling; the pinned target rule decides. For Crystal 1.21.1, preserve its nullable-proc pair representation where selected and its mixed-union geometry. Separate value, field, container, and call contexts may require different carriers while preserving the same semantic union identity.

The initial `.adm` scalar C library slice keeps `Int32 | Bool` private
to one function. Its single lowering rule uses a typed LLVM aggregate
with a boolean tag and an integer payload. The tag is false for
`Int32` and true for `Bool`. LLVM computes aggregate geometry from the
validated target data layout. The backend emits typed operations on
private slots and never exposes the aggregate in a signature, derives
byte offsets, or moves references into it. Any layout consumer outside
this private lowering requires the full union facts above.

## Call ABI and ownership handoff

Separate the callee's physical function signature from each caller-to-callee transition. `CalleeAbiKey` describes one specialized Crystal method or declared external signature under a boundary and target. It does not encode ownership context at every call site. `CallTransitionKey` adds the actual call binding: actual argument types, required promotions, caller ownership/effect context, selected callee, and block/capture context. Therefore the same callee ABI may have distinct valid call transitions. A C variadic call is keyed by its external declaration plus the types/promotions of its actual variadic arguments; do not fabricate a `MethodInstanceKey` for it. Internal calls and exposed C/FFI boundaries have distinct `BoundaryContext`s. The internal convention may be optimized independently when source-visible behavior is preserved; supported platform C/FFI conventions and Crystal's documented boundary behavior are compatibility obligations. Cross-compiler Crystal private binary interoperation remains open.

For each callee formal/result and each call-site actual, block/closure environment, and callback, facts state whether transport is direct/by-value, split, indirect/by-address, or another target convention; this is a target-selected result, not a fixed policy here. They also identify semantic type, physical carrier, extension attributes only when justified by proven facts, and the required ownership transition (borrow, retain/own, copy, move, or drop) with cleanup/unwind, GC-root/pin, and foreign-retention obligations. Compiler cleanup/drop actions are distinct from user `Reference#finalize`; one must never be substituted for the other without pinned semantic evidence. An address exposure or callback lifetime cannot be erased because escape analysis calls a value local. Atomic reference counting alone is not a mutable-data race guarantee. The Memory SDD owns proof/selection of reclamation and concurrency strategies; this SDD requires the ABI boundary to carry their obligations.

The proposed hosted Adamas C export consumes an explicit status mapping
and a proven non-unwinding boundary. Record the mapping and its success
output layout as callee ABI inputs. A mapping or layout edit invalidates
the generated wrapper and its foreign-facing contract. See the
[typed failure contract](ADAMAS_LANGUAGE_EVOLUTION_SDD.md#typed-failure-and-propagation).

## Target-dependent semantic queries and phase order

`sizeof`, `instance_sizeof`, `alignof`, and `offsetof` are semantic demands over authoritative layout facts, keyed by the captured target and all relevant layout dependencies. Preserve Crystal's source-position and `stable_abi?` restrictions on macro queries and its staged constant-folding/generic-argument rules; the presence of a demand API does not make every query legal. A query may wait on a layout demand, return a supported partial/error, or resolve to an integer with the producing `LayoutFactKey` attached. If that integer becomes a generic value argument, the resulting semantic fact retains the layout dependency. Do not substitute estimates. Any query involving a target-layout cycle must use an explicitly supported demand/SCC rule or produce the pinned-language diagnostic before publication.

Proposed handoff order:

1. Capture immutable source/environment inputs into a private `BuilderView`; include `TargetKey`, runtime/backend identity, and the representation-affecting profile for this analysis. The builder is not yet a published `ProjectSnapshot`. A target artifact not yet pinned remains an explicit unresolved builder input, not a reason to reject every target.
2. Semantic and layout demands may proceed iteratively against this captured view. Semantic macros can request supported layout queries; provisional layout work is deduplicated by `BuilderLayoutKey` (builder, input-view epoch, context, profile, and known dependencies). Complete builder-local facts may answer further builder demands, but are private and non-shareable. Recursive reference identity can be provisional; it is not a size.
3. Close only the finite layout and ABI demands required by the requested semantic closure. For a by-value dependency cycle, fail or solve only under an explicit pinned-language rule. Any builder-local result stays private while semantic/macro input discovery can still extend the closure.
4. Once the requested closure and captured inputs stabilize, compute its final transitive input signature, reseal complete facts as immutable snapshot-bound `LayoutFactKey`, `CalleeAbiKey`, and `CallTransitionKey` results, and admit them only after dependency/effect-scope validation. Untracked effects can still yield semantically complete CLI work but remain non-reproducible and non-shareable; request-local LSP facts retain their request owner.
5. MIR/backend consumers and external queries accept only finalized facts from a compatible snapshot/profile. They may materialize operations from those facts but cannot repair a missing fact with a local guess.

A change in any recorded field contribution, generic/value argument, union variant, target, backend/runtime ABI, or layout-affecting profile invalidates dependent query values, callee/call facts, copy plans, and backend artifacts before replacement publication. Invalidation is transitive and scoped; it does not require unrelated method bodies to complete.

## Falsifiers and first representation pressure

These are future tests, not evidence already run. The existing Frontier's imported generic value edit is the initial pressure case: keep the consuming unit unchanged, change a generic value from 8 to 16 bytes, and require a new layout/ABI dependency closure before consumers are admitted. The byte sizes describe only a declared 64-bit fixture, not a universal target rule.

| Case | Required signal |
|---|---|
| Imported generic value changes 8→16 bytes while owner/caller is unchanged | Semantic identity may remain stable if the declaration anchor/shape is unchanged; contribution and layout dependencies change; owner offsets, field access, call/copy facts refresh together. No mid-consumer relayout or stale 8-byte slot. |
| 64-byte struct nested in tuple/carrier, then read/write and passed/returned | Tuple slot, nested field, argument, and result plans state their own extents/carriers; all accesses stay within their contract. No hidden pointer/inline assumption based on `size > word`. |
| `Nil | Proc` and a mixed value/reference union with wrap/unwrap | Nullable-proc geometry follows the pinned pair representation where applicable; mixed-union tag/payload geometry follows the selected target. Construction, field/Array storage, branch extraction, and calls agree without imposing one encoding on both. |
| Widened then narrowed union at phi and call boundaries | Physical phi/call types match the selected ABI facts; conversion is explicit and round-trips each variant. |
| Array buffer of a struct or union whose stride differs from field slot | Allocation size, indexing, bulk copy/move, and destruction use element stride, not field-slot size. Include overlapping source/destination to distinguish copy from move. |
| FFI callback retains or exposes an address to a value, with GC/WeakRef/finalizer observation | ABI facts carry roots/pins/retention and address dependencies; memory selection preserves documented Crystal-visible behavior or rejects an unsupported boundary. No escape-only proof silently erases it. |
| Same callee is reached from callers with different ownership/effect states; a C variadic call uses different actual types/promotions | Callee signature facts may be shared only where identical; call transitions remain distinct by caller context, and external varargs use declaration plus promoted actual types. No call-site ownership or promotion fact leaks across calls. |
| Switch between two valid allocation/reclamation policies | If layout/carrier is unchanged, existing fact identity remains valid; if header/carrier changes, profile key differs and dependent field/call/copy facts cannot be reused. |
| Recursive reference versus recursive by-value member; layout query feeds generic value argument | Reference representation terminates with finite facts; unsized value fails explicitly. Legal query is target/dependency-bound; unsupported query keeps the pinned diagnostic. |
| Change target triple, data layout, backend ABI revision, or layout-affecting profile | All affected sizes, alignments, offsets, call transports, and query constants are recomputed; stale facts are refused. |

Collect target/artifact identity, query/cache outcomes, invalidation counts, layout-demand work, and compile/backend time for later baseline and ablation. Do not set numeric latency goals or claim a runtime/compiler win until a pinned corpus/target and measurements exist. A structural validator or LLVM verifier can check only the properties it executes; end-to-end value, FFI, GC, and callback tests remain necessary.

## Open choices and entry gate

Still open: concrete target triples and target data layouts; backend/LLVM artifact versions; representation-profile granularity; per-target union and internal calling-convention choices; which Crystal allocation, finalizer, weak-reference, pointer, and foreign-retention behaviors are observable obligations; and the exact FFI surface supported by the first implementation. Resolve these contracts with pinned upstream differentials for the admitted Crystal surface and separate ABI tests for Adamas. Exact cross-compiler Crystal binary compatibility is separate from supported C/FFI compatibility.

Before layout/backend implementation, enumerate the pinned Crystal 1.21.1 cases and selected target artifacts, define the fact keys/dependency invalidation for one target and the imported-generic edit, and write unit plus end-to-end falsifiers for offsets, stride, union conversion, call transport, and FFI boundary. Once a behavior exists, compare cold recomputation with cached/reused facts on identical replayable inputs; do not claim completeness from a schema or doc validator. The strongest risk in this proposal is that a later ownership/memory decision changes hidden headers or carriers after downstream facts were published. The `RepresentationProfileKey` and switch-policy falsifier are intended to expose that seam; if they cannot represent the change without mixing facts, the contract is insufficient and must be revised before the memory work proceeds.

## Related SDDs

- [Compiler + LSP Frontier SDD](FRONTIER_SDD.md): product goals, shared laws, and staged roadmap.
- [Frontend and Project Snapshot SDD](FRONTEND_SDD.md): immutable source/project inputs, revision ownership, and publication.
- [Semantic Kernel SDD](SEMANTIC_SDD.md): canonical semantic identities, demand solving, and the layout-query seam.
- [Effects, Escape, and Hybrid Memory SDD](MEMORY_SDD.md): typed lifetime/effect evidence, memory-plan axes, and ownership/root obligations handed across this ABI boundary.
