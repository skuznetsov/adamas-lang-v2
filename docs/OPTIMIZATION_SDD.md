# Crystal-Specific Optimization and Pass Pipeline SDD

**Status:** Two internal native pilots are implemented. The general pass architecture remains proposed.
**Current frontier:** The scalar export path can fold exact union tests.
The instance path can forward successive values of several local fields
across sealed scalar method calls, including joins after explicit
`if/else`. In native main it can also replace reference getters and
calls that return `self` or their sole parameter. Both pilots are opt-in
and preserve allocation effects.
A runtime benefit after LLVM optimization remains open.

Root maintenance is a separate [runtime policy](MEMORY_SDD.md#selective-root-maintenance)
shared by all instance schedules. Historical instance instruction counts
and object sizes below use the v1 prefix walks. Re-measure them before
drawing conclusions about the shipped v2 policy. The opt-in
[v3 lifetime analysis](MEMORY_SDD.md#last-use-of-native-roots) groups
logical references before mapping their last use to surviving physical
slots. This also applies to the direct schedule. The opt-in
[v4 layout](MEMORY_SDD.md#reuse-of-retired-root-slots) uses the same
proof to share table space between non-overlapping lifetimes after
virtual allocations have been removed. The opt-in
[v5 directed lifetimes](MEMORY_SDD.md#directed-graph-root-lifetimes)
track possible owners and field targets across dynamic factory returns.
Only a definite overwrite can kill an old edge. Unrelated members may
retire while the selected subgraph is still in use. The lifetime budget
is separate from SROA and getter forwarding. Exhausting it restores the
whole v4 lifetime schedule. The opt-in
[v6 branch policy](MEMORY_SDD.md#runtime-retirement-of-unselected-factory-roots)
also computes a set of conditional clears per distinct fresh result.
The emitter compares the returned address with the packed slot addresses
before the next operation in main. It never re-evaluates the source tests.
In v6 only unconditional deadlines authorize reuse. The opt-in
[v7 policy](MEMORY_SDD.md#dynamic-reuse-of-branch-slots) also lends cleared
slots within their original static intervals when all outcomes are covered
and the resulting table shrinks. Graph replay, alternative traversal, the
maximum clear matrix and the loan search share one budget. The opt-in
[v8 policy](MEMORY_SDD.md#reusing-a-cleared-range-in-a-later-factory)
also matches whole factory ranges after virtual allocations are removed.
Only accept a contiguous range on every arm, with a separate deadline
for each surviving allocation. Check the final packing before publishing
the schedule. Both getter forwarding and branch retirement use the same
runtime slot addresses as the allocating call.
The opt-in [v9 policy](MEMORY_SDD.md#relending-a-range-through-dynamic-factories)
composes those addresses across calls. Verify each new range against one
already checked lender and reuse its SSA addresses directly. The number
of phi inputs is the sum of the donor mappings for accepted loans.
The opt-in [v10 policy](MEMORY_SDD.md#preserving-completed-root-loans)
retains completed ranges when the remaining visits cannot pay for the
next loan. Compute all lifetimes first. Keep that request and its suffix
in the static packing and revalidate every earlier loan against the
combined layout. Incomplete graph replay still falls back to v4.

The opt-in [v11 policy](MEMORY_SDD.md#independent-root-components)
retains completed lifetime proofs across independent components. Partition
using every historical strong edge, including late writes. Charge replay
and propagation to one budget without refunds. An interrupted component
keeps its v4 deadlines and has no conditional clears. Pack mixed schedules
statically. Only complete replay permits the v10 loan search.

The opt-in [v12 policy](MEMORY_SDD.md#loans-between-proved-components)
admits loans between fully replayed components on mixed schedules. Exclude
failed components on both sides before searching with the remaining budget.
Revalidate the complete packing, including conservative roots.

The opt-in [v13 policy](MEMORY_SDD.md#reserving-root-search-visits)
protects search credit once complete replay provably cannot fit. Estimate
later request widths after scalar replacement. Charge actual searches to
the same budget and retain v12 eligibility and packing checks. Reserving
visits can reduce the number of exact branch schedules on partial replay.

The opt-in [v14 policy](MEMORY_SDD.md#pricing-borrower-lifetimes) reserves
visits only when a later request of suitable projected width can also
meet a necessary lifetime bound on every arm. Direct uses follow aliases
and forwarding calls. Keep indirect liveness, exact donor checks and
the authority to reuse a slot in the existing replay and search.

The opt-in [v15 policy](MEMORY_SDD.md#pricing-contiguous-donor-runs)
requires a contiguous projected run of sufficient width on every arm
before reserving visits. Only deadlines inside qualifying runs count.
This can leave more visits for replay when free slots are interleaved
with live objects. Actual reuse still requires the exact search.

The opt-in [v16 policy](MEMORY_SDD.md#pricing-individual-slot-lifetimes)
compares projected donor deadlines with the lower bound for each
borrower offset. One request must fit every arm. Share the comparison
allowance across candidates and keep v15's price for an unresolved
width. This changes only how many visits to reserve for exact search.

For v7 through v16, use the [range index](../src/adamas_v2/native/native_instance_root_loan_index.cr)
to skip lenders and starting positions that cannot meet the width or
first deadline. Preserve newest-lender and lowest-offset order. Budget
inconclusive searches as well as exact matches. Index maintenance belongs
to the planner and adds no operations to the emitted program.

**Compatibility base:** Crystal 1.21.1 and its standard library at upstream commit [`73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef`](https://github.com/crystal-lang/crystal/tree/73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef). Keep this pin during ordinary SDD edits; changing it requires an explicit re-pin and refreshed compatibility differentials. Language extensions remain additive and gated.
**Scope:** Optional Crystal-specific optimization and its handoff to LLVM. This is not a language, inference, layout/ABI, or hybrid-memory implementation specification; those boundaries are linked below.

## Goal and evidence boundary

The product goal includes Crystal-specific analysis and optimization that may reduce compilation and LLVM optimization work while preserving the full pinned Crystal language and standard library. Generated-program speed, compile time, LLVM time, code size, memory behavior, and editor responsiveness are separate outcomes. Any advantage over upstream Crystal or another language remains a hypothesis until measured on a declared workload.

Crystal already has typed semantic analysis and specialization; its pinned `call` path builds typed method instances from specialization inputs. A new higher-level pass could duplicate upstream work or increase code size, analysis invalidation, and compilation cost even if it emits fewer IR nodes. Do not claim novelty or value from pass names, source-level cleverness, IR size, or instruction counts alone. ([pinned typed-call path](https://github.com/crystal-lang/crystal/blob/73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/src/compiler/crystal/semantic/call.cr#L365), [typed definition key](https://github.com/crystal-lang/crystal/blob/73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/src/compiler/crystal/semantic/types.cr#L865))

The legacy checkout inspected for bounded pressure examples is dirty/in-progress. Its source shows a MIR pass schedule and a separate LLVM optimization gate, but this is source-shape evidence, not a clean-build or runtime result. In the legacy CLI, MIR optimization is optional and can be deferred to parallel backend workers; its reported MIR timing may then be zero while work is included in LLVM timing. Inline-Array facts are populated after MIR optimization because rewrites can clone GEPs or drop stride/provenance, a concrete producer/consumer ordering seam. A source comment reports an old timing comparison but is not a fresh benchmark. ([MIR schedule](../../adamas/src/compiler/mir/optimizations.cr#L2005), [CLI MIR gate](../../adamas/src/compiler/cli.cr#L3254), [worker deferral](../../adamas/src/compiler/mir/llvm_backend.cr#L18954), [Array fact ordering](../../adamas/src/compiler/cli.cr#L3322), [LLVM gate](../../adamas/src/compiler/cli.cr#L3843))

Pinned-source inspection establishes that upstream already performs some reductions before or during code generation; it does not measure their value or authorize a new pass. The compiler parses, normalizes, runs semantic analysis, and then code-generates; the main visitor expects selected surface forms to have been normalized away. Macro/call handling materializes splats into temporaries to avoid duplicate evaluation and tracks block environments. Code generation can omit unused result PHIs, choose known truthiness arms, and emit runtime branches for unknown truthiness. The LLVM pipeline selection is source-conditional on LLVM version; the selected source does not pin an LLVM binary, target, linker, or runtime. ([parse/semantic/codegen order](https://github.com/crystal-lang/crystal/blob/73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/src/compiler/crystal/compiler.cr#L236), [normalize inputs](https://github.com/crystal-lang/crystal/blob/73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/src/compiler/crystal/compiler.cr#L309), [normalized forms](https://github.com/crystal-lang/crystal/blob/73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/src/compiler/crystal/semantic/main_visitor.cr#L3651), [call/block handling](https://github.com/crystal-lang/crystal/blob/73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/src/compiler/crystal/semantic/main_visitor.cr#L1318), [known-result reductions](https://github.com/crystal-lang/crystal/blob/73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/src/compiler/crystal/codegen/codegen.cr#L348), [known-truthiness branches](https://github.com/crystal-lang/crystal/blob/73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/src/compiler/crystal/codegen/codegen.cr#L997), [version-conditional LLVM pipeline](https://github.com/crystal-lang/crystal/blob/73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/src/compiler/crystal/compiler.cr#L896))

The proposed baseline is full Crystal 1.21.1 source and standard-library behavior with extensions disabled. Internal IR shape, pass names/order, and optimization pipeline need not match upstream. Supported source-visible behavior, diagnostics required for acceptance, runtime semantics, and supported platform C/FFI contracts remain governed by the other SDDs. A selected differential corpus is evidence only for the covered cases, not proof of all language or library behavior.

## Required semantics versus optional optimization

Parsing, name and overload resolution, macros, type inference, required generic specialization, layout/ABI facts, and semantics-preserving lowering needed to compile an accepted program are mandatory semantic work. A compile budget cannot silently skip one of these and emit code that pretends the requested closure is complete. It must complete, report a supported incomplete/error result, or fail the build with a typed diagnostic.

An optional optimizer receives a valid mandatory-lowered IR checkpoint. While the owning job remains active, it may return an unchanged checkpoint or skip a rewrite when legality facts are unknown, a pass budget expires, or a pass-local stop is requested. Those cases preserve language semantics because the backend can consume that checkpoint. A pass failure that leaves IR partially mutated must restore the checkpoint or abort; it cannot pass malformed or mixed-revision IR onward.

Cancellation of the owning compilation or LSP request is distinct from a pass-local stop: a retained checkpoint is only a recovery artifact and does not authorize further code generation or output publication for a canceled compilation. For LSP, still send the protocol-required cancellation response and follow the request's result policy; suppress obsolete diagnostic/publication side effects. Follow the owning request's cancellation contract rather than treating its cancellation as an optimizer skip.

Optimization happens after the pinned semantic and compile-time event obligations that determine the program have run. In particular, a runtime-dead branch is not permission to suppress macro expansion/reflection events, required diagnostics, or compile-time effects. Optional dead-code removal cannot decide that a parse, type, or overload error no longer matters.

## Proposed pass contract

Each pass runs privately over a specific IR revision and declares its required facts and invalidation behavior. A candidate shape is:

```text
IRRevision = {
  id, parent?, sourceSnapshot, orderedRootAndInclusionKey,
  semanticFactSignature, layoutAbiProfile, unitFingerprint
}

Fact<T> = Known(value, provenance, coverage, dependencyKeys)
        | Unknown(reason, knownPortion?, missingDependencies)

PassSpec = {
  id, version, phase, reads: FactKey[], writes: IRRegion[],
  requiredLegalityFacts: FactKey[], optionalBudget
}

PassResult = Unchanged(revision)
           | Changed(privateRevision, changeSet, invalidatedFacts, witness)
           | Skipped(revision, reason)
           | Failed(diagnostic, validCheckpoint?)
```

This is a proposed interface, not a prescribed public API. Hashes may index lookup buckets; equality validates full structural keys and dependency signatures. `Unknown` is not false, zero, or an empty effect set. For an optional rewrite, any unknown legality fact means skip and retain the valid input revision.

Semantic and layout/ABI facts already published for a snapshot remain immutable. Optimization transforms private compiler IR and publishes a distinct revision only after its change set, invalidations, and required verifications are complete. A pass stages its edits privately or retains a valid pre-pass checkpoint; cancellation, budget exhaustion, or failure cannot leave a half-rewritten CFG, ownership transfer, root operation, or ABI transition. Analyses keyed to the parent revision cannot be read as if valid for a mutated revision before invalidation or explicit revalidation. A pass may preserve an analysis only when its declared dependency set remains valid. Deleting an IR unit clears cached analyses keyed by that unit. Target/profile changes produce a different layout/ABI dependency key and require fresh dependent facts; no pass edits an already-published ABI plan.

Optional rewrites preserve the
[checked memory obligations](MEMORY_SDD.md#analysis-and-publication-boundary)
of the input checkpoint. The shared IR editor enforces that publication
boundary for every optional pass. The first scheduler runs an explicit list
of built-in passes on one specialization at a time. Exercise the extension
point with a second pass that uses existing MIR operations and facts. Its
introduction should add one pass file, one line in the schedule, and one
focused spec. A required change to lowering, the IR editor, validation, or
the backend for that pass exposes coupling in the interface.

LLVM's New Pass Manager uses `PreservedAnalyses` to invalidate cached analyses and requires clearing entries for deleted IR units; narrow preservation is useful only when its correctness and measured compile-time benefit justify its complexity. This is a design reference, not a requirement to use LLVM's API in earlier IR. ([LLVM New Pass Manager: invalidation and deleted units](https://llvm.org/docs/NewPassManager.html#implementing-analysis-invalidation))

## Phase placement and bounded scheduling

Proposed order:

```text
captured inputs
  -> required parse / declaration and macro event phases
  -> requested semantic and specialization closure
  -> required layout and ABI demands
  -> mandatory typed lowering
  -> bounded optional Crystal-specific passes
  -> pinned LLVM code generation/optimization profile
  -> object or executable
```

The semantic and macro builder may perform provisional analysis and layout queries in its private BuilderView, as required by the semantic and layout SDDs. Only a stable requested closure is resealed into authoritative immutable facts. Optional passes consume that closure; they do not retroactively replay completed immediate macro-reflection events or share request-local, untracked external effects across snapshots.

Use an explicit bounded pipeline or work queue. Passes declare ordering/dependencies; scheduler iteration, instruction/work, and time budgets are finite and observable. Do not run an unbounded “until stable” loop or freeze unrelated functions/modules to finish one local optimization. If a pass needs a semantic/layout fact not in its input, it returns a typed missing-fact request before mutation; the private builder may complete that demand, then must refresh mandatory lowering into a valid baseline checkpoint before retrying. The retry cannot consume incomplete IR or mutate shared/published facts. A changed target/profile or dependency starts a new valid revision rather than mutating published facts.

LSP queries consume the semantic closure they need and must not wait for LLVM optimization or whole-program code generation. Optional optimization must not make Hover, diagnostics, or completion less fresh by expanding their required closure. Effectful or non-reproducible macro results remain request-local under the snapshot contracts; an optimizer cannot promote them into cross-request cache authority.

## Candidate optional passes

These are candidate seams for falsification, not selected algorithms or admitted implementations.

| Candidate | Required facts and possible rewrite | Guard and discriminating falsifier |
|---|---|---|
| Exact union test simplification | A `UnionIs(UnionWrap(value, variant), expected)` may become a constant only when the wrap is the exact SSA producer, `UnionIs` equality is exact, and one completed descriptor/context/profile fact proves an ordinary tagged aggregate and its exact tag mapping. | Do not rewrite raw `variant_type_id` into `UnionTypeIdGet`, or cross load, alias, phi, mutation, conversion, or unknown representation. Exclude subtype/polymorphic tests unless the same fact proves their semantics. Keep evaluation of `value` exactly once, including calls and exceptions, and preserve any required wrap, root, copy, and ownership operations; a constant test alone never authorizes later DCE to erase them. Compare enabled/disabled results on ordinary tagged unions and negative controls: nullable pointer, all-reference, scalar, nested/union-to-union, storage-reloaded, phi-merged, safe/unsafe unwrap, and effectful producers. Preserve tag/payload, diagnostics, calls, and exceptions. |
| Proven constant branch simplification | Replace a conditional branch only when the condition is a proven constant and evaluation of the condition has already occurred exactly once. | Preserve operand evaluation order, exceptions, macro/type-checking events, and diagnostics. Add a runtime-dead branch containing compile-time macro/reflection work and a constant condition with an effectful or raising producer. |
| Dead instruction/block removal | Remove only operations proven unobservable under complete effect, exception, identity, ownership, and ABI facts. | Unknown effects, finalizers, weak references, address exposure, FFI retention, GC/root operations, or aliasing block removal. Compare side effects, exceptions, object identity, weak/finalizer behavior, and FFI callbacks. |
| Exact constant folding | Fold only when the operation's Crystal numeric, overflow, trap, and floating-point rules are established for the target/profile. | Differentially test boundaries, division/shift traps, NaN, infinities, signed zero, and conversions. LLVM `nnan`, `nsw`, and related flags change defined behavior and can produce poison; they require an explicit proof, never a convenient optimization label. ([LLVM LangRef: fast-math flags](https://llvm.org/docs/LangRef.html#fast-math-flags), [LLVM LangRef: `nsw` overflow](https://llvm.org/docs/LangRef.html#add-instruction)) |

The union-test row is a narrow candidate drawn from legacy source shape: the legacy peephole pass folds direct constant-boolean branches but does not handle union MIR operations. Legacy backend lowering chooses different tagged, raw-reference, and nullable-specialized paths for union queries; a raw variant type ID is not by itself proof of runtime encoding. The legacy encoding is not a contract for v2. ([legacy peephole](../../adamas/src/compiler/mir/optimizations.cr#L1816), [union type-id lowering](../../adamas/src/compiler/mir/llvm_backend.cr#L26345), [union test lowering](../../adamas/src/compiler/mir/llvm_backend.cr#L26487))

## First native optimization slice

After mandatory semantic lowering and ABI facts exist, test one optional exact-producer `UnionIs` simplification with a hard no-op fallback. Do not alter allocation policy, ownership, layout, public ABI, or macro scheduling in this slice. First establish that the IR pattern is semantically exact and the selected representation emits a check/branch it can remove; if no such case exists, reject or reshape the candidate rather than force a transformation.

Compare pass enabled versus disabled on the same pinned source snapshot, fixed LLVM pass pipeline/options, target CPU/features, compiler/runtime/linker/debug artifacts and settings, and cache state. Any reduced LLVM pipeline is a separate experiment arm, not part of the initial Crystal-pass attribution. Require equal diagnostics and program-observable results across valid cases, and explicit no-change/skip behavior on dynamic or unknown cases. Record optimized IR only as explanatory evidence. Do not treat fewer nodes or branches as success without stage timings and downstream measurements.

### Native baseline and entry gate

The v1 HIR and MIR analyses and passes are migration candidates, including
escape and taint analysis, local CSE, copy propagation, peepholes, and DCE.
Escape-guided placement follows the [memory and effects contract](MEMORY_SDD.md).
The [scalar backend](../src/adamas_v2/native/llvm_scalar_backend.cr) runs
`opt` with `verify` in debug and `default<O2>,verify` in release. Both
modes use the pinned `llc` code-generation default. The LLVM 22.1.8 binary
reports a default of `-O2` in `llc --help-hidden`. A code-generation policy
for unoptimized debug builds is a separate decision. At the original
baseline `a31cbe0`, the [scalar IR](../src/adamas_v2/native/scalar_ir.cr)
lacked a tagged-union value.
Use a private `Int32 | Bool` value for the first lowering exercise. Its
representation facts belong to the [Layout and ABI Facts SDD](LAYOUT_ABI_SDD.md).

The [baseline spec](../spec/native/union_tag_baseline_spec.cr) uses pinned
Crystal 1.21.1 on Apple arm64. Crystal runs the
[explicit cast](../spec/native/fixtures/union_tag_baseline/exact.adm) and the
[merged value](../spec/native/fixtures/union_tag_baseline/merged.adm), each
printing `11` to account for matching and nonmatching variants. The scalar
C export fixtures compare the Crystal oracle with native C clients on `42`,
`-7`, `0`, and `Int32::MIN` in debug and release. They cover runtime-selected
variants, mixed `unless` arms, nested conditionals with a union on both
sides of the outer merge, and a union local to a scalar helper. The
checked payload fixture also expects `OverflowError` from Crystal and
`SIGTRAP` at the C boundary for `Int32::MAX`.

The first native lowering slice admits a private `Int32 | Bool` value
in an opted-in `.adm` scalar C library. A conditional with one
`Int32` arm and one `Bool` arm wraps the chosen result. The value may be
kept in an ordinary local and queried with `is_a?(Int32)` or
`is_a?(Bool)`. The chosen arm still evaluates its payload, including
any checked arithmetic or calls, before the tag test. The unchosen arm
is skipped.

An explicit `.as(Int32 | Bool)` or `.as(Bool | Int32)` widens a
supported scalar operand of type `Int32` or `Bool` in the same private
scope. It produces one `UnionWrap`, with the original operand evaluated
once, and permits a direct `is_a?` on that cast. The parse tree seals the
cast and predicate separately. Publication authenticates the widening
against the cast's full span, target, and operand. A direct tag query
therefore has an exact producer even before LLVM is invoked. The
[widened export](../spec/native/fixtures/union_tag_baseline/widened.adm)
checks an exact match and miss and preserves the checked call and its
overflow behavior. In the native release IR, LLVM 22.1.8 removes both
tag tests. The exported function still branches on the argument's sign
and traps on `Int32::MAX` when the checked arm is selected.

Union signatures, other variant pairs and tag queries, public layout,
and payload extraction remain outside this slice. Their admission
requires separate semantic and layout evidence. The C export and its
helpers keep their existing scalar signatures. The spec checks that the
validators reject forged union node payloads and spans, a private union
scope on the project main tree, and a tag test whose kind differs from its
source `is_a?`.

Build the oracle sources with Crystal `--emit llvm-ir --single-module`
and replay that IR with LLVM 22.1.8 `opt -S -passes='default<O2>,verify'`.
Before optimization, Crystal emits exact tag equality checks for the
explicit cast and a tag check within the merged-value predicate. After O2,
both predicate definitions disappear and both programs write the two
constant bytes of `11`. The merged fixture exercises a tag that varies
within a specialization before LLVM sees the constant callers. The
[runtime-input fixture](../spec/native/fixtures/union_tag_baseline/runtime.adm)
retains an input-dependent result in its exported function after O2. LLVM
reduces its tag test to a sign test on the input. The tag comparison
disappears in all three fixtures in this IR comparison.

At `22cfced`, the Adamas release pipeline also removes the tag test for
both the runtime-input and checked-payload exports. The LLVM emitted
before O2 still constructs and tests the union. After O2, the runtime
case uses a sign test and the checked case retains its overflow check
and trap. Recheck both with the shipped `default<O2>,verify` pipeline
after changing the representation. These cases establish correctness
and allow a compile-time comparison.

The native baseline spec inspects the emission from the validated export
plan. The widened fixture tests two directly constructed aggregates and
calls the checked helper once. The runtime fixture tests a tag loaded
from the local assigned by two branches. The spec also disassembles the
objects published by `ProductCompiler` in debug and release. On the
pinned arm64 toolchain, the spec checks the release opcode sequences.
The runtime fixture reduces to a sign test and a select. The widened
fixture retains the sign branch and the overflow check and trap.
The spec checks the SHA-256 of the disassembler beside the manifested
`llc` before inspecting either object. Refresh these expectations when
the representation, lowering, or LLVM pin changes. Use these cases as
correctness and compilation controls for the optional pass.

A separate LLVM IR probe with that pipeline folds the test of the exact SSA
wrap even when an opaque call receives the address of a stored copy. The
test survives after reloading the tag from storage the call can write.
A read-only argument-memory contract lets LLVM remove the reload.
The [argument-memory probe](#llvm-argument-memory-attributes) exercises
this boundary through a separately linked caller and callee.

1. Admit the private local case first. Check both variants and the zero
   boundary from a C client in debug and release. Run a checked payload
   control that traps only when the selected arm overflows. Verify the
   direct widening in the same C library and keep the explicit cast
   outside this scope and the union-signature refusal without artifacts.
   Keep mandatory lowering usable with no optional passes.
2. Inspect the lowered v2 IR. Require a removable test of an exact wrap and
   a merged control whose result still depends on its tag. Check that
   successful, effectful, and trapping operands retain their evaluation
   behavior. A merge, reload, or missing representation fact makes the fold
   inapplicable.
3. Compare direct backend handoff, the empty scheduler, and the scheduler
   with the single fold under the same LLVM pipeline. Record results,
   rewrites, and skips. Use the first pair to measure scheduling overhead
   and the second to measure the pass and downstream compile-time costs.
   The cast, merge, and runtime-input fixtures supply correctness and
   compilation-cost cases. Close the exact-wrap pilot at this scope. For a
   future pass based on facts across calls or memory, first establish a
   work difference after the shipped O2 pipeline. Include a positive
   control in the same timing harness that detects a known work difference
   at the scale of the claimed effect with equivalent observable results.

Run `python3 -B scripts/test.py -- spec/native/union_tag_baseline_spec.cr`
with the pinned oracle and the host's declared native toolchain manifest.
Refresh these checks when the native union representation, parser admission,
C export rules, or toolchain pin changes.

### Exact union tag pilot

`NativeSliceCompiler` accepts an internal mode for the direct path, an empty
schedule, or the schedule with `ExactUnionTagFold`. The CLI uses the direct
path. The backend validates the export layout and runs the built-in schedule
over one sealed callable body at a time. The pass records constant results
only for tag tests whose immediate receiver is a `UnionWrap` of a supported
scalar. The emitter still evaluates and wraps the receiver once before using
the constant. The schedule leaves the validated tree, control flow, and
representation intact. A tag read from a merged local retains its test.

The spec checks both exact outcomes in `widened.adm`, a Bool match in a
helper, and unchanged IR for the three merged-value controls. It records
the IR reaching the assembler during actual debug and release publication.
The empty schedule gives the same input as the direct path. The pilot removes
both tag checks from the widened fixture's assembler input and retains the
checked call. The C client gets the same values and `SIGTRAP` on overflow.

On Apple arm64, a release-built compiler probe emitted each sealed plan in
12 batches of 20,000 iterations per mode. Separate measurements ran each
pinned LLVM stage in 24 alternating trials per mode, including subprocess
startup. The medians below were measured while the full suite was running.

| Fixture | Emission median (µs), direct / empty / fold | LLVM O2 median (ms), direct / empty / fold |
| --- | --- | --- |
| `widened.adm` | 14.500 / 14.628 / 14.501 | 15.883 / 15.807 / 16.044 |
| `runtime.adm` | 12.325 / 12.266 / 12.299 | 13.702 / 13.562 / 13.736 |

`runtime.adm` is the no-op timing control. Its assembler input is
identical across the three modes. In `widened.adm` the fold removes tag
tests from the assembler input and the release objects remain byte-identical.
The overlapping ranges are exploratory measurements under load. They do not
resolve the overhead of the schedule or the fold. Measure on a quiet host if
that compile-time cost becomes a decision criterion.

The immediate wrapper writes a literal tag to an SSA aggregate. The tag
query extracts that same field, so the backend can see the constant even
when it cannot simplify the payload. In a matching LLVM 22.1.8 probe,
`instcombine` and the shipped O2 pipeline both fold the query and retain the
opaque payload call. A tag reload through memory the callee may write
survives both pipelines. Keep the exact fold as an exercise of the scheduler
and defer runtime measurement to a pass that uses facts LLVM lacks.

A general MIR editor and analysis invalidation remain separate work. The
[first shadow memory slice](MEMORY_SDD.md#first-bounded-memory-slice)
derives receiver origins across lowered instance calls. Tests query those
facts at the assembler handoff and verify that the input bytes are
unchanged. The local and returned allocation forms below distinguish
method escape and field effects.

### Local ownership elision

Storage choice precedes local field optimizations. Under the experimental
[hybrid profile](MEMORY_SDD.md#counted-local-ownership-and-joined-borrows),
`Direct` emits real ARC and AtomicARC for an eligible closed program.
`ElideLocalOwnership` uses the same proof and drop points, removing the
header and all count traffic. Compare against the ordinary manifest to
measure GC. The other schedules retain explicit counts on this path.
If the ownership proof declines, the selected collector schedule still
applies. A count mode alone grants no permission to replace GC.

### Local field forwarding

The [instance schedule](../src/adamas_v2/native/native_instance_optimization.cr)
is selected by the internal `instance_optimization` argument to
`NativeSliceCompiler`. The CLI keeps `Direct`, which bypasses the schedule.
`EmptySchedule` runs without substitutions. `ForwardLocalFields` computes
read-only maps for one validated emission plan. These three baseline
paths keep all stores. [`ElideLocalStores`](#redundant-local-field-stores)
extends forwarding with a separate decision about physical writes.
[`ScalarReplaceLocalFields`](#scalar-replacement-of-local-fields)
keeps fields in SSA between observation points.

For scalar reads each key is the exact call operation in the allocating
method. For each read in the emitted leaf, the map identifies the
reaching definition of that receiver field on each path. Each
allocation starts with a fresh table keyed by field declaration.
The caller's ordered initializer writes seed the table. An assignment
changes only the destination field and only after evaluating its
right-hand side. A read of a different field keeps its own definition.

For example, given `fresh = ::Counter.new(value)` followed by
`fresh.bump(3)`, the leaf `@value &- delta` can use `value &- 3` in
the caller. The [emitter](../src/adamas_v2/native/llvm_native_instance_emitter.cr)
uses the same authenticated Int32 operations as the leaf. With
`ForwardLocalFields` it retains the heap
request, null trap, volatile root, class header and every field store
in their original order. A call to `bump` on a returned object still
loads its field. There is no general inliner, shared IR edit or change
to the receiver ABI.

The [sequence fixture](../spec/native/fixtures/instance-bridge-field-sequence/main.cr)
reads the field twice before the first overwrite and once after each
of two overwrites. Its discarded checked addition can still trap. Each
assignment stores either the callee's scalar argument or a supported
binary result. The last expression reads the field or computes a binary
result. The emitter keeps the callee's values separate from the caller's
even when their formal IDs coincide. A read in a forwarded call reuses
the corresponding SSA value, while each assignment still updates the
constructed object. These guarantees describe the input to LLVM.

The [method IR](../src/adamas_v2/semantic/project_native_instance_ir.cr)
admits explicit nonempty `if/else` statements before a common scalar
result. The branches can nest or occur in sequence. Compare an Int32
receiver field or the scalar parameter with zero or that parameter using
the pinned signed `>` operation. The method seal checks the condition,
operand IDs, arm delimiters and source identities. An implicit else and
`elsif` send the method to the lane below, as does a conditional as the method
result. Calls inside the scalar leaf are refused.

A body with
[a `while` loop](../spec/native/native_instance_method_loops_product_spec.cr)
takes
[its own lane](../src/adamas_v2/semantic/project_native_instance_int32_body.cr).
So does
[a body without a loop](../spec/native/native_instance_straight_methods_product_spec.cr)
that has locals, several parameters, or an expression that the sequence above
does not cover, such as `@a + (x &+ 1)` or `x * x`. A one-parameter method
that the sequence covers stays there, because its fields can leave memory. The
method takes any number of Int32 parameters and creates no objects.
[A method without parameters](../spec/native/native_instance_parameterless_methods_product_spec.cr)
always takes this lane; `a.total` and `a.total()` are the same call.
[One that returns the object in a field](../spec/native/native_instance_object_getters_product_spec.cr),
such as `def item : ::Payload`, is a getter and follows the rules for getters
with an ignored parameter. The body
assigns Int32 locals and Int32 fields of the receiver, and the last expression
is the result. The main program passes a decimal literal for each parameter. Another
method can call it on an object that it created, and each argument is a
literal, an Int32 parameter, or one `+`, `&+` or `&-` of them. Calls of
methods that create objects follow the same rule. Loops and `if` statements
nest and can have empty bodies. The `else` is optional and `elsif` works.
[The operators](../spec/native/native_instance_int32_operators_product_spec.cr)
are the checked `+`, `-` and `*`, the wrapping `&+`, `&-` and `&*`, `//` and
`%`, the bitwise `&`, `|` and `^`, and the shifts `<<` and `>>`. A comparison
of two Int32 values uses `>`, `>=`, `<`, `<=`, `==` or `!=`. `//`, `%`, `<<`
and `>>` are methods of the pinned `int.cr`, described below. The others are
primitives of the sealed sources that define `Int32#+`. The prefix operators
`-` and `~` are methods of `int.cr` too. As there, `-x` is `0 - x`, so it
traps for the smallest Int32, and `~x` is `x ^ -1`. Prefix `+` is refused. A
read of a local needs an assignment on every path to it, because Crystal gives
any other local the type `Int32 | Nil`. The body of a loop can run zero times,
so an assignment in it does not count after the loop. Other operators are
refused, and so are calls, except those that follow.

[A call on `self`](../spec/native/native_instance_self_calls_product_spec.cr)
runs another Int32 method of the class on the same receiver. `add(x)`,
`add x`, `self.add(x)` and `self.add x` are the same call, and its arguments
are any Int32 values. A name without arguments is a call unless a local has
that name. The name and the number of arguments select the method. Classes
here have no superclass and no overloads by type, so the selection needs
nothing else. The called method can assign fields, so a caller reads them
again after the call, but a value that it read before stays. The called
method creates no objects. Then a frame, a reference count or the collector
has nothing to do at the call, and the ownership proofs check that for each
call. More than 64 nested calls are refused, where a recursive call does not
count. Methods with other parameters or results, named arguments, splats and
blocks are refused.

[Such a method can call itself](../spec/native/native_instance_recursive_methods_product_spec.cr),
directly or through other methods, on `self` or on the object in a field.
While the compiler lowers a method, a call back to it refers to the method,
and the call gets the body when that is complete. The checks of a call use
that body, so they are the same for each call. The analyses that follow calls
visit each method of a cycle once on a path: a recursive call runs only
operations that the path already has. A method on the cycle cannot create
objects. The depth of the recursion depends on the values, so the machine
stack that a program needs is not known when it is compiled. Recursion
without an end exhausts the stack, and a signal stops the program without the
message that Crystal prints. In a release build LLVM can turn it into a loop
without an end. `no alloc` is about objects and does not limit the depth.

[A call on the object in a field](../spec/native/native_instance_linked_calls_product_spec.cr),
such as `@pair.add(x)`, runs an Int32 method of the class of that field. The
field has one class without subclasses, so the call has one target. An Int32
method never stores a reference, so the field holds the same object before
and after the arguments. The object can be shared, can link back to the
caller, or can be the caller itself. So a caller reads its own fields again
after such a call too. The rules for the called method, its arguments,
recursion and nested calls are those of a call on `self`. In such a caller,
only a field can hold the receiver: a call on the result of a call is refused.

[A condition](../spec/native/native_instance_int32_conditions_product_spec.cr)
is one comparison, one other Bool value, or several of these that `&&`, `||`
and `!` join. The last one is the operation of the `if` or the loop. Each
earlier one is a test that either continues or jumps to a later label, so a
part runs only if the ones before it did not decide the result. `!` swaps the
two targets and adds no operation. A chain such as `a < b < c`, a Bool literal
and an Int32 value without a comparison are refused as conditions. The other
Bool values are parameters, locals, fields, calls, assignments and the results
of the operators below.

[A method can return a Bool](../spec/native/native_instance_predicates_product_spec.cr)
instead of an Int32. Its result, each `return` and each arm of a conditional
result is a condition, `true` or `false`. The IR has no Boolean values. The
result is the Int32 1 or 0, and a condition that calls the method compares it
with 0. The type of a method still decides where its calls can stand. A call
that returns a Bool is a condition, the value of a Bool local or argument, the
result of another such method, an operand of the operators below, or a statement
whose value is not used. So a Bool never meets Int32 arithmetic, and an Int32 is
never a condition.

[The main program can print such a result](../spec/native/native_instance_bool_output_product_spec.cr)
with `puts(object.method(...))`. The call must be the whole argument of `puts`.
The checked binding of each `puts` records whether its value is an Int32 or a
Bool, and the program is refused if the two differ. The emitter selects one of two
constant lines, `true` or `false`, and adds them only to a program that prints a
Bool. The main program has no other use for a Bool result, so `!`, `&&`, `==`,
a literal and an argument of another call are refused there.

[A local can hold a Bool](../spec/native/native_instance_bool_locals_product_spec.cr).
Its first assignment decides this. The value is then a condition, `true`,
`false`, another Bool local or field, or a conditional value with such arms. The slot
of the local holds the Int32 1 or 0, as the result of such a method does. The
local can stand in a condition, in another
assignment, as a Bool argument, as the value of a Bool field and as a Bool
result. It cannot be an Int32 operand, an index or the value of an Int32 field. A local that holds both types is refused:
Crystal gives it the type `Bool | Int32`. The check of the method seal finds
the Bool locals again in the source. It does not read them from the IR, where
both types look the same.

[A parameter can have the type Bool](../spec/native/native_instance_bool_parameters_product_spec.cr)
too, in any position. It is then used as a Bool local, and the body can assign
it. In a call on `self` or on the object in a field, its argument is a
condition, `true`, `false` or a conditional value with such arms, evaluated in
its place from left to right. The main program passes only `true` or `false`.
The generated function takes the Int32 1 or 0. A method with such a parameter
has no reference parameters and creates no objects, and a method that creates
objects cannot call it directly.

[A field can hold a Bool](../spec/native/native_instance_bool_fields_product_spec.cr).
It takes one byte in the object, as in Crystal. A read widens this byte to the
Int32 1 or 0, and a write stores its lowest bit, so methods see the same values
as in a local. A method can read the field where a Bool local can stand, and
assign it a value of the same forms. The field changes after the value is
complete. `initialize` takes the first value from a parameter, and the argument
of that parameter is `true` or `false`, in the main program and in a method that
creates objects. The field optimizer replaces Bool fields like Int32 fields.

[Two Bool values have the operators](../spec/native/native_instance_bool_operators_product_spec.cr)
`==`, `!=`, `&`, `|` and `^`. Unlike `&&` and `||`, these evaluate both sides,
from left to right. Both sides are 1 or 0, so the Int32 operations of the same
names give the result, and `==` compares the two numbers. A program that
reopens `Bool` or `Int32` is refused, so no other definition of an operator can
apply. An assignment to a Bool is itself a Bool value: a condition, a side of an
operator, or the value of another assignment. `&=`, `|=` and `^=` read the
target, then evaluate the right side. `||=` and `&&=` first test the target. If
the old value decides the result, the right side does not run and nothing is
stored. A comparison or an operator can also be a statement of its own. It then
runs for the effects of its calls and assignments. A chain such as `a == b == c`
is refused, because Crystal reads it as `a == b && b == c`. With parentheses,
`(a == b) == c` compares a result. The replay in the check of the method seal
repeats each of these forms, with its order of evaluation. The parser refuses a
compound assignment as the condition of an `if` or `unless` whose body follows
it. It accepts one in the postfix form, in `? :` and in a loop.

An `.adm` file whose classes have only scalar fields and which promises
`no alloc` for a method goes to the scalar compiler if one of the fields is not
an Int32. That compiler does not assign fields. So a file without root functions
goes to the instance compiler if every field is an Int32 or a Bool and the main
code or a promise reaches a method that assigns one. A method that is only
declared does not count, because the scalar compiler skips its body.

An assignment in the right side of `&&` counts where the whole `&&` holds, but
only if no code before that side assigns the same local. One in the right side
of `||` does not count after it. Both rules are those of Crystal. Crystal
1.21.1 also counts the assignment in `a && (b || (z = y) > 1)`, although it
runs only if `b` is false. A later read of `z` can then give an arbitrary
value, so this read is refused.

[An assignment](../spec/native/native_instance_int32_assignments_product_spec.cr)
can change a parameter, be compound, and be part of an expression. A compound
assignment reads its target before the right side runs, and it evaluates the
index of an array element once. `x = x` is refused, as in Crystal. `if`,
`unless` and `? :` can give a value or the result of the method. Then each arm
needs an Int32 value, because a missing one would add `Nil` to the type.

[A jump](../spec/native/native_instance_int32_jumps_product_spec.cr) is
`return` with one Int32 value, or `break` or `next` without a value in the body
of a loop. `until` is a loop with the two targets of its condition swapped. In
the IR a jump is one operation with a label. `next` jumps to the start of its
loop, `break` to a label after the loop, and `return` stores the result in a
slot and jumps to a label at the end of the method. The method keeps one exit,
so the rules for stack placement and for reference counts see no new case. A
path that ends with a jump does not take part in the check for assigned locals,
in the bounds of values, or in the value of a conditional. After a loop, the
locals that count are those assigned both where its condition fails and at
every `break`. Only a jump leaves a loop with the condition `true`, so there
the condition has no part in this, and a loop without `break` can be the last
statement. No code runs after such a loop. An `if` around it still counts the
locals assigned before it, because Crystal does, unless its body ends with a
jump. A statement that no path reaches is refused, although Crystal accepts it.
So is a `break` in the condition of an inner loop.

[`//` and `%`](../spec/native/native_instance_int32_division_product_spec.cr)
are methods of the pinned `int.cr`, so a program that uses them also needs the
digest of that file. They round toward the floor: `-5 // 3` is -2 and
`-5 % 3` is 1. A zero divisor traps in every build, as does
`-2147483648 // -1`, but `-2147483648 % -1` is 0. The machine division rounds
toward zero, so the emitter corrects its result where the operands have
different signs.

[`<<` and `>>`](../spec/native/native_instance_int32_shifts_product_spec.cr)
come from the same file. A negative count shifts by its absolute value in the
other direction, so a count of -2147483648 traps. A count above 31 gives 0,
also for a negative value: `-1 >> 32` is 0 and `-1 >> 31` is -1. A machine
shift does none of this, so the emitter selects the result without a branch.
Where the bounds of the count are from 0 to 31, as for a literal or for
`y & 31`, the optimized builds emit only the machine shift.

Each local is a numbered slot. So is each parameter that the body assigns,
which gets its first value at the entry, and the result of each conditional
value, which both arms store. So the IR needs no merges: a value from before a
conditional value stays valid after it, and no other SSA value crosses a
statement. The method seal replays the source and
requires exactly the operations, slots and value IDs that it implies. The
emitter gives each slot one `alloca` in the entry block, and LLVM's
`mem2reg` turns it into values. One pass over such a method is not its
access order. The field tracker therefore stops at a call of it, and the
calling method keeps its physical fields.

[Int32 array fields](../spec/native/native_instance_array_fields_product_spec.cr)
use the same lane. An `initialize` body consists of statements such as
`@items = StaticArray(::Int32, 8).new(0)`, and the object layout contains the
elements. LLVM merges the zero fill with a heap allocation into `calloc`.
The stack frame holds 4096 bytes of objects, so one array of up to 1023
elements fits. Otherwise the objects go to the heap.

A method can create an object with arrays, use it and return it, as it can any
other object. Its zero fill runs at each call. The seal of the method requires
the fill for exactly the array fields, with no value and no literal, and the
emission plan, the escape analysis and the ownership proof each check that
again. The frame limit covers the objects of the longest chain of calls. If
such a program exceeds it, the collector holds its objects in every profile,
because the reference counting proof covers no method that allocates.

The index rule is the one of the pinned `Indexable`: a negative index gets the
length added, and any other index outside the array traps in every build. One
comparison admits an index inside the array. Only the other branch, marked as
unlikely, adds the length and compares again. A `select` in place of that
branch would put the adjustment before every element address, and a loop whose
elements are its next indices would wait for it in each iteration.

[Adamas source](../spec/native/native_instance_adamas_array_fields_spec.cr)
has another rule: only a literal counts from the end. The lowering replaces
`@items[-1]` with the index of the last element. It refuses a literal outside
the array, also in code that never runs. Every computed index needs only the
first comparison, and a negative one traps. In such a method the range
analysis below knows that a checked index is not negative.

The optimized builds also drop overflow checks that a
[range analysis](../src/adamas_v2/native/native_instance_integer_ranges.cr)
proves unnecessary in these methods. An access that did not trap bounds its
index. An order comparison bounds both of its sides in each arm, and `==` and
`!=` do so in the arm where the sides are equal. If several comparisons of a
condition lead to one arm, it starts with the facts that they share. The bounds of a difference or
a product come from the bounds of its operands, and so do those of a quotient
and a remainder. A division omits its trap test if the bounds exclude a zero
divisor and the one overflow. It omits the correction too if the dividend is
not negative and the divisor is positive. After a division the divisor is
known not to be zero. `&` with a value that is not negative gives a result
from 0 to that value, so a mask is enough to drop later checks. `|` and `^`
keep the number of bits of their larger operand. A shift has bounds if its
count is not negative and a left shift loses no bits. A loop starts with no facts
about the locals it assigns, so one visit of its body holds for every
iteration. A value read from memory has no bounds. LLVM drops most of these
checks without help, but not the one in the inner loop of a sieve. The direct
builds keep every check, so the build matrix would expose a wrong proof. The
remaining addition carries no `nsw`, because LLVM then interleaves that inner
loop and divides twice before each short run.

The same analysis finds a repeated access: an array access whose index equals
the index of an earlier access that every path to it has passed, in an array
of the same length. The earlier access did not trap, so the optimized builds
reuse its checked position and emit only the address computation. Two reads of
one element count as equal only when no write to that array field can happen
between them. In `@marks[@items[index]] = @marks[@items[index]] &+ 1` the
write then uses the position that the read has checked. A call can write to
every array of the receiver, so an element read before it and one read after
it are not equal. The index of an access before the call stays checked, since
the length of an array is constant. The
[range tests](../spec/native/native_instance_integer_ranges_spec.cr) list the
repeated accesses of each method and run the trapping cases.

The operations need the sealed sources of `StaticArray`, `Indexable` and
`Indexable::Mutable`. The parser accepts no `::` before a generic type in this
position, so the inventory proves instead that the program names `StaticArray`
only in its array fields.

The length limit is 32768. Pinned Crystal needs about two minutes to compile
an array of that length and crashes at 65536. The longest array that the
specs compare with it has 1024 elements.

The [array benchmark](../tools/benchmarks/field_access/README.md#arrays)
compares five loops over such fields with safe Rust. The next step is one
benchmark that parses bytes on both sides, so that the comparison covers
views as well.

Keep a separate field table per allocation SSA ID for the lifetime of
the method. Each call selects its receiver's table, including calls that
resume updates after a different object was constructed or modified.
A direct or transitive alias names the same SSA receiver. A write
through any such name replaces the reaching definition seen through all
of them. Match a call to the allocation by validated receiver identity,
never by spelling, class or equal field values. This proof covers only
names local to the allocating method. Each write or join identifies
its caller operation as well as its position in the
shared leaf. A later call can be the first reader of an earlier merge,
even when the earlier scalar result is discarded. Mark that merge live
at the producing call. The emitter gives each invocation its own scalar
temporaries and retains the stored values and phis for subsequent calls.
Require proof of every target and field access through the final return
before forwarding any call. If either budget runs out, preserve the
entire sequence of ordinary calls. Use a single ordered field access
trace for all receivers. Check each witness against the selected
allocation source. Emission selects physical field addresses by that same
receiver ID, even for writes whose results come from forwarded SSA values.

Start both arms with the same incoming definitions. Leave an untouched
field unchanged on that path. At `FieldEnd`, keep identical definitions
and pair distinct ones by field. Walk back from the read sources to
select merges required by reads, including inner merges used only by an
outer join. This selection is conservative. A read that only produces a
discarded return value can still request a phi. Leave dead result removal
to LLVM. Emit a single `phi i32` for each selected field at that join. Use the
actual predecessor blocks after nested joins and checked arithmetic.
Keep checked arithmetic and stores in the arm that owns them. Ordinary
calls use receiver field addresses that dominate both arms.

Require the [local field proof](MEMORY_SDD.md#local-field-forwarding-proof).
The [product tests](../spec/native/native_instance_product_integration_spec.cr)
compare all three paths at the assembler handoff and run the mixed program
against pinned Crystal in debug and release. A debug control changes only
the stored local payload to 100. The ordinary calls print 101 twice.
Forwarding preserves 14 and 18, and the other calls still print 12, 38
and 24. Separate tests exercise both wrapping boundaries, checked overflow
and failure of each local heap request.

For the sequence, direct and empty inputs must match. Forwarding replaces
the local call and its four loads with scalar values, preserves both
checked additions and both overwrites, and leaves the shared method
unchanged. The program prints 16, 10, 18 and 20 in order. Feeding the
second checked addition the initializer changes only the two local
answers to 13 and 17. Separate overflow cases exercise the discarded
expression and the checked assignment in debug and release.

A separate allocation probe redirected the sequence's heap requests
through the [counting host](../spec/native/fixtures/instance-bridge-stack-trial/heap_request_count.c).
Direct and forwarded builds made three requests in debug and release.
Refusing the second trapped before any output. Refusing the third trapped
after 16, 10 and 18. On Darwin arm64 with LLVM 22.1.8, all three
unmodified release objects matched byte for byte (1,920 bytes). The
optimized IR retained three `GC_malloc` calls, three null checks and six
volatile root stores in each mode. LLVM combined each local header and
the final field value (19 or 23) into one vector store. The two shared
calls still loaded and updated their field. Repeat these probes after
changes to the allocation ABI, field operations or LLVM pipeline.

The [two-field fixture](../spec/native/fixtures/instance-bridge-multi-field/main.cr)
alternates writes to `@right` and `@left`. The caller initializes them
from a literal and a parameter respectively. At the assembler handoff
the forwarded body has no field loads and still writes both addresses
in order, including two initializations and four overwrites. Shared
calls keep their ordinary loads and stores. The three modes print
43, 32, 14, 40, 24 and 43 in debug and release. Using the stale right
initializer in the second checked addition changes both local results
to 40. A separate [three-field test](../spec/native/project_native_instance_program_spec.cr)
checks the exact defining operation when the read and write fields differ.

The counting host observes three requests in the forwarded two-field
case. Refusing request two traps before output and refusing request three
traps after 43, 32, 14, 40 and 24. On Darwin arm64 with LLVM 22.1.8,
the debug object grew from 2,072 to 2,096 bytes under forwarding.
All three release objects matched byte for byte (2,104 bytes). Their
O2 bitcode retained three heap requests, three null tests and six
volatile pointer stores. These measurements cover this fixture only.

The [branch fixture](../spec/native/fixtures/instance-bridge-field-join/main.cr)
uses a merged field in a second condition. In the allocating method,
forwarding emits three scalar phis, keeps the class header and all eight
field stores and removes the loads. Shared calls still use the ordinary
method. The three schedules agree with pinned Crystal in debug and
release on 7, -2, 13, 3 and -2147483642. The last call would overflow
if the unselected checked add ran. A separate control takes that arm
and traps. The debug counting host observes four requests and checks
the output prefix on failure of each of the three local allocations.

On Darwin arm64 with LLVM 22.1.8, the branch fixture's debug object
grew from 1,992 to 2,040 bytes under forwarding. The three release
objects matched byte for byte (2,168 bytes). The optimized bitcode
retained four heap requests, four null checks and ten volatile pointer
stores in each schedule. Recheck after changes to the leaf, allocation
protocol or LLVM pipeline.

The [call sequence](../spec/native/fixtures/instance-bridge-field-calls/main.cr)
invokes `step(3)`, `step(-2)`, `shift(4)` and `read(1)` on one fresh
receiver. The first three calls change `@value` and return `@other`.
Only the next call consumes each changed value. Direct, empty,
forwarding and store elimination agree with pinned Crystal in debug
and release on 13, -4, 40, 40, 6 and 42. Starting at `Int32::MAX` traps
in the first discarded call. Before LLVM optimization the forwarding
and store elimination schedules have two live scalar phis and no field
loads. `ForwardLocalFields` keeps all eight stores
including the header. `ElideLocalStores` keeps four. The shared methods
still operate on their receiver.

In a separate allocation probe, reuse the
[counting host](../spec/native/fixtures/instance-bridge-stack-trial/heap_request_count.c)
with the call sequence. The forwarded program made three requests in
debug and release. Refusing request two trapped before any output.
Refusing request three trapped after printing only 13.

With LLVM 22.1.8 on Darwin arm64 the debug object went from 2,304 to
2,296 bytes. The three baseline release objects were byte-identical
(2,056 bytes).
The O2 bitcode retained three heap requests, three null checks and six
volatile pointer stores in each schedule. Recheck these observations
after changes to this source, call lowering, root policy or LLVM pipeline.

The [alias fixture](../spec/native/fixtures/instance-bridge-field-alias/main.cr)
writes through `first`, updates through `obj`, overwrites through
`second = first` and reads through `third = obj`. The two invocations
return 13 and -4. The original owner starts with the same fields as the
first fresh object and still produces 6 after its own updates. Reading a
separate counter gives 21, then reading the owner again gives 6.
Compare direct, empty, forwarding and store elimination with pinned
Crystal in debug and release. Forwarding and store elimination keep
the allocation, null check, root store and two scalar phis. Neither
loads a field. Store elimination reduces the eight integer stores to four.

In a separate Darwin arm64 probe with LLVM 22.1.8, replace the aliases
with direct calls on `obj`, then try a chain from `hop0 = obj` through
`hop79 = hop78`. Call `step`, `step`, `shift` and `read` on `hop79`,
`obj`, `hop44` and `obj` respectively. For each baseline mode, all
three spellings produced byte-identical assembler inputs and objects.
Forwarding changed the debug object from 2,352 to 2,344 bytes. All
release objects matched at 2,264 bytes. This gives no evidence of a
release speedup. The counting host saw four requests with forwarding.
Refusing requests two, three or four trapped after zero, one or five
lines of output respectively. Recheck the generated program and method
seal when binding rules, allocation, emission or the toolchain change.

The [interleaved fixture](../spec/native/fixtures/instance-bridge-live-groups/main.cr)
constructs two counters with identical initial fields. The first call
precedes the second construction, so the object IDs are 2 and 4 while
their caller root offsets are 0 and 1. A branch on each receiver produces
two different joins. Subsequent calls through the two alias chains update
those fields independently. Reading the first object yields 15 and -6
across the two invocations. Changing just the final receiver yields 23
and 12. A third group with its own overwrite yields 1 and -14.

Compare direct, empty, forwarding and store elimination in debug and
release against the pinned outputs. Check both the SSA sources of
forwarded reads and the addresses of emitted stores. The latter detects
a wrong destination even if the SSA result still agrees.
The [allocation probe](../spec/native/fixtures/instance-bridge-live-groups/root_order.c)
checks the identity of every prior root before each heap request and
again at program exit. Making the two offsets coincide must fail at the
next request. Refusing the second allocation in the first invocation
must trap before output. In the second invocation it must trap just
after the first output line. The probe
keeps its own pointers to observe publication order. It cannot certify
collector reachability or permission to drop a root.

A Darwin arm64 probe of the [mixed fixture](../spec/native/fixtures/instance-bridge-stack-trial/main.cr)
captured `module.o` after `llc` for each unmodified input, before linking.
With LLVM 22.1.8 the debug object
changed under forwarding. The three release objects were byte-identical
(2,456 bytes). Both direct and forwarded O2 bitcode retained six collector
calls and stored the two local payloads with their class headers.
This example demonstrates the transformation before LLVM. It provides
no evidence of a release speedup.

### Redundant local field stores

Select `ElideLocalStores` internally to omit overwritten Int32 writes in
a fully forwarded local call chain. Apply the same [escape, access and
observability checks](MEMORY_SDD.md#local-field-forwarding-proof) to
the complete method. Keep constructor writes, shared methods, strong
reference stores and the allocation protocol unchanged.

Before each allocation and at the allocating method's return, walk every
live object's field definitions backwards through both arms of each
merge. Mark each reaching write by its call and leaf operation. A write
that reaches even one boundary on one path must stay at its original
position. The same leaf operation can be required on one invocation and
redundant on another. A merge visited for this purpose need not generate
a phi. Reads determine phi liveness separately.

The [emitter](../src/adamas_v2/native/llvm_native_instance_emitter.cr)
can skip only the physical store. It still records the computed SSA
value for later reads and phis. Evaluate checked arithmetic in place
even when a later overwrite makes its result entirely unused. A trap
terminates execution before subsequent operations. Revisit this rule
before admitting recoverable arithmetic failures, new observers or
additional collector entry points in the chain.

The [product checks](../spec/native/native_instance_product_integration_spec.cr)
compare the entire assembler input with forwarding alone. In the
[call sequence](../spec/native/fixtures/instance-bridge-field-calls/main.cr)
the first `step` feeds the second and the second feeds `shift`.
Each call overwrites the preceding value. Four physical writes
disappear and both phis remain.
In the [two-object variant](../spec/native/fixtures/instance-bridge-live-groups/main.cr)
the second allocation protects the first pair of writes. Inserting a
third allocation after the second step protects both pairs. Also run
the discarded checked result followed by an independent overwrite.
Pinned Crystal raises `OverflowError` and the native executable must trap
before output in both debug and release.

In a separate probe, extend the two-object fixture's
[root-order host](../spec/native/fixtures/instance-bridge-live-groups/root_order.c)
to read each published counter after checking its address, before the
next request and after program return. On Darwin arm64 the first local
counter held 10 before request three and 14 before request four.
The second invocation gave -11 and -7 at the corresponding boundaries.
Both debug and release agreed. Omitting the allocation boundary left
7 instead of 10. Omitting the exit boundary left 10 instead of 14.
The store elimination tests check the corresponding physical stores in
the assembler input. The shared host checks addresses by default and
opts into reading this layout for scalar replacement below.

A Darwin arm64 probe captured the call sequence's object after
`llc` and before linking with LLVM 22.1.8. The debug objects with
forwarding alone and with store elimination differed. All four release
objects were byte-identical (2,056 bytes). Each release module retained
three heap requests, six volatile pointer stores and six trap sites.
This fixture checks the transformation before LLVM. It shows no
release speedup. Recheck after changes to the calls, root protocol
or LLVM pipeline.

### Scalar replacement of local fields

Select `ScalarReplaceLocalFields` internally for scalar replacement of
aggregates (SROA) on the Int32 fields of fresh method-local objects.
For a mixed layout, match every initializer against the access trace.
For a physical object emit a strong store at its original position, including a
self link to the fresh allocation. Only the Int32 definitions enter the
field map, joins and deferred stores. The earlier forwarding and store
elimination schedules keep these mixed local calls intact.
Under the default runtime contract, keep the allocation, its null check,
volatile root publication and class header in their original order. Apply the [whole-method proof](MEMORY_SDD.md#local-field-forwarding-proof)
before deferring even one constructor store. The schedule returns the
forwarded calls and materializations together. A gap in either analysis
or an unmatched access leaves the entire allocating method unchanged.

Track one SSA definition per allocation ID and Int32 field declaration.
Constructor inputs in this profile are literals or already evaluated
formals. Each write updates a definition only after computing its value.
Keep arithmetic and traps at the original evaluation point. At a join,
a phi can be live solely because an observer needs the field. Register
its incoming merges recursively at the producing calls, including joins
that precede the call consuming the value.

Before a subsequent allocation and on normal return, compare each
definition with the last one stored for that object and field. Write
every changed definition, including an initializer with no later use.
A new definition counts as changed even if it computes the same number.
Create the field pointer at the first physical write and reuse it for
subsequent writes. Keep shared methods operating on the physical receiver.

In the [two-counter example](../spec/native/fixtures/instance-bridge-live-groups/main.cr)
the allocating caller writes two fields before the second allocation,
then three at return. The first counter's unchanged `@other` needs
no second store. The [product test](../spec/native/native_instance_product_integration_spec.cr)
runs the [C observer](../spec/native/fixtures/instance-bridge-live-groups/root_order.c)
with `live-fields` in debug and release. It checks root identities and
the actual field contents before each request and after the generated
entry point returns.
Deleting either write to the first local counter's `@value` in the
debug input must fail the observer before request three or four.
The [schedule tests](../spec/native/project_native_instance_program_spec.cr)
also cover an object used only for its allocation, nested joins live
only at return, and complete fallback when either budget runs out.

The [mixed example](../spec/native/fixtures/instance-bridge-mixed-locals/main.cr)
allocates two objects per call. One method initializes a self edge and
the other stores a reference parameter. In each first allocation the
pointer store precedes the branch merge and the updated scalar reaches
memory after the merge, before the second allocation. The
[C observer](../spec/native/fixtures/instance-bridge-mixed-locals/root_order.c)
checks payloads, exact links and root membership at allocation boundaries
and on return from the generated program. It forces a collection before
each request after the first. Removing the first local link or replacing
it with the enclosing receiver in either method must fail with exit 13.
The same four debug variants still print the expected numbers when the
observer skips field and root checks.

With mixed layouts enabled, all five schedules for the 34 existing
fixtures matched `feb7524` byte for byte at LLVM input. Only scalar
replacement changed the mixed example relative to direct emission.
LLVM verified all 175 modules. On Darwin arm64 with LLVM 22.1.8,
running the uninstrumented mixed modules through `default<O2>,verify`
and `llc` retained seven `GC_malloc` calls and 18 volatile root stores
in both modes. Direct emission reloaded the first local's Int32 after
each intervening allocation. Scalar replacement let LLVM fold both
checked increments to the known results 10 and 16. The Mach-O text
section shrank from 548 to 508 bytes. This comparison measures code
size only. Repeat after changes to the fixture, layout, emitter,
toolchain or field proof.

A separate Darwin arm64 probe interleaved two Int32 fields with a
reference argument and a final self link. Two calls took opposite arms
and passed different objects, one via an alias. Direct and scalar
replacement builds matched pinned Crystal output (42 and 28) in debug
and release. A C probe checked the two fields (53 and 41, then 15 and
27), reference identities and root membership at the next allocations
and after program return. With an initial value of `Int32::MAX`, the
first checked update trapped after request four, before request five
or any output, in all four builds. Repeat this probe on changes to
mixed field indexing, initialization order or pointer layout.

An earlier compatibility probe built the 34 `instance-bridge-*/main.cr`
fixtures in [the native suite](../spec/native/fixtures) with the
program builder and emitted all five schedules. LLVM verified all
170 modules. IR for the four earlier schedules matched `5c33125`
byte for byte. For the nine fixtures whose IR changed relative to
`ElideLocalStores`, the direct and scalar replacement builds through
`ProductCompiler` matched pinned Crystal output in debug and release.
Repeat this comparison when changing the schedule or emitter.

A separate C probe ran the nested-join test with `mix(3)`, `mix(-2)`
and `mix(35)` in debug and release on Darwin arm64. It saw the unused
object's fields `(71, 13, 89)` before the next request. At return the
second object held `(31, 16, 47)`, `(31, 13, 15)` and `(31, 35, 47)`
respectively. All three programs printed 31 and 5, matching pinned
Crystal. Forcing the second field back to 13 on the first path in
debug preserved stdout but failed the physical check with exit 27.

A separate uninstrumented build of the two-counter example emitted
10 payload stores in the allocating method with forwarding alone,
8 with store elimination and 5 with scalar replacement before LLVM
optimization. With LLVM 22.1.8 on Darwin arm64 all five schedules
retained six `GC_malloc` calls and 15 volatile pointer stores across the
release module after O2. Relative to store elimination, scalar replacement
reduced the Mach-O text section from 588 to 584 bytes while the
relocatable object grew from 2,344 to 2,448 bytes. No timings were
taken. Recheck these observations when the fixture, layout, allocation
protocol or toolchain changes.

### Eliminating local scalar allocations

The [virtual scalar contract](MEMORY_SDD.md#virtual-scalar-locals-experimental-placement-contract)
and its [graph extension](#eliminating-closed-local-graphs) allow the
[schedule](../src/adamas_v2/native/native_instance_optimization.cr) to
remove storage in `ScalarReplaceLocalFields`. The scalar case requires
an Int32 result, only Int32 and Bool fields, a complete
scoped `NoEscape` proof for every allocation and an exact field trace
covering every local call. Check every invocation against the same
method IR. A budget gap, finalizer, implicit base observer, thread
publication or foreign retention prevents virtualization. Returned
objects always stay physical. The scalar-only profile also keeps all
objects with strong links physical.

Virtualize the whole allocating method or none of it. A method
that calls another allocating method keeps its physical objects, but the
callee can still be virtual.

[A called method can have loops, its own calls on `self`, early returns and Bool fields](../spec/native/native_instance_image_calls_product_spec.cr).
The caller does not repeat such a method. It stores the known fields into
a [stack image](MEMORY_SDD.md#virtual-scalar-locals-experimental-placement-contract),
calls the function and loads the fields that the method can write. A field
that only some paths write is stored before the call as well, so its old
value survives on the other paths. A virtual receiver is the only case: a
physical object already has an address, so its method still blocks the
replacement of its fields.

Compute scalar
definitions, joins and checked operations in their original control
flow, including checks whose results are discarded. Omit writebacks,
allocation and the hidden root argument at both ends of the call.
For every invocation, retire its entire range of logical slots. Number
the survivors densely in their original order. The [emitter](../src/adamas_v2/native/llvm_native_instance_emitter.cr)
uses the same mapping for constructions, receiver and argument loads,
returned references, live prefixes and the registered table extent.

In the [mixed sequence](../spec/native/fixtures/instance-bridge-stack-trial/main.cr)
the two local calls disappear from the heap request stream. The
[observer](../spec/native/fixtures/instance-bridge-stack-trial/virtual_roots.c)
checks the four surviving objects against weak links and expected
fields before and after forced collections. Temporarily replacing the
first factory result in compacted slot 1 with the owner must fail at
request three, before restoration. Refusing request four must trap after
printing 14 and 18 under the experimental contract, after only 14
under the default contract. The [two-counter example](../spec/native/fixtures/instance-bridge-live-groups/main.cr)
reduces six requests to two while retaining the overflow trap.
Repeat the [product checks](../spec/native/native_instance_product_integration_spec.cr)
in debug and release whenever eligibility, the ABI or the slot mapping changes.

On Darwin arm64 with Crystal 1.21.1 and LLVM 22.1.8, all five schedules
under the default profile emitted byte-identical LLVM IR to `579a190`
across 46 instance fixtures (230 pairs). All 276 modules including the
experimental schedule assembled. Nine fixtures eliminated requests.
For those nine, both SROA profiles in debug and release matched Crystal
output. All nine retained fewer `GC_malloc` call sites after release
O2. No execution times were measured. Repeat the comparison if
the collector, lowering or toolchain changes.

### Eliminating closed local graphs

Require the [graph runtime contract](MEMORY_SDD.md#virtual-local-graphs),
the same whole-method escape, observer and call-site checks, and a
complete field trace. The [schedule](../src/adamas_v2/native/native_instance_optimization.cr)
records fresh allocation IDs in program order. Check each reference
initializer and every arm of each setter against the IDs available at
that point. Reject used setter results. Reject external children even
when their fields are never read. Each admitted setter must perform
one exact strong store and return a literal. Replay its write witness
against the sealed trace even when the call disappears.

Track links by holder ID and field. Follow one edge per source getter
through sharing, self links, cycles and later rewrites. Keep the existing
bounds on link maps and paths. A failed proof cannot retire even a
prefix of a method's roots. In a virtual graph, omit every constructor
request, root argument, field store, pointer select and setter call.
Validate all original Int32 comparisons. Emit the predicates used by
remaining scalar selects at their original dominating choices. Preserve
checked reads even when their values are discarded before a rewire.

The [product test](../spec/native/native_instance_product_integration_spec.cr)
calls the [cyclic method](../spec/native/fixtures/instance-bridge-local-graphs/main.cr)
twice between physical constructions. The [collector probe](../spec/native/fixtures/instance-bridge-local-graphs/retired_graph_roots.c)
checks the compacted table at every surviving request, forces collection
and checks the exact cycle, self link and payloads after the producer
thread exits. Clearing only the final root must clear its weak link
while the cycle survives. Refuse each surviving request independently
and require a trap at the corresponding output prefix. Repeat in debug
and release after changes to the graph proof, collector or slot mapping.

On Darwin arm64 with Crystal 1.21.1 and LLVM 22.1.8, the five default
schedules plus scalar-only SROA produced byte-identical LLVM IR to
`f7f7a53` on 46 admitted fixtures (276 pairs). Six refusals were
unchanged. Graph SROA changed eight of the 46 inputs relative to
scalar-only SROA. For those eight, all 32 executions across both
profiles and both build modes matched Crystal. Each graph version
had fewer static `GC_malloc` call sites after O2.

A separate probe redirected just the generated calls to a counting
wrapper around the same allocator. Debug and release agreed on all
eight pairs and still matched Crystal output. In the
[shared selection example](../spec/native/fixtures/instance-bridge-local-shared-select/main.cr)
eight static sites became one after O2, while requests at runtime
fell from 57 to one. The [cyclic example](../spec/native/fixtures/instance-bridge-local-graphs/main.cr)
went from six requests to one. The [mixed closed and external cases](../spec/native/fixtures/instance-bridge-local-links/main.cr)
went from twelve to eight. These counts measure heap requests only.
Repeat both probes after changes to the profile, lowering or toolchain.

### Partial virtualization of returned graphs

Use the [partial graph runtime contract](MEMORY_SDD.md#partial-graph-placement)
for methods with several fresh allocations, Int32 fields and strong links.
Match every escape fact to its source and scope. Preserve every allocation
named by the sealed return operand, including aliases and both arms of
each nested choice. The [schedule](../src/adamas_v2/native/native_instance_optimization.cr)
independently checks each store against the proposed virtual IDs, including
unread and overwritten alternatives. A physical holder needs a physical
target. A virtual holder may reference either kind. Require the complete
field trace, matching call sites, and a replacement for every scalar call.
Otherwise keep all requests and roots.

Keep every physical link store in order. Publish dirty physical scalars
before the next surviving request and at return. Preserve checked arithmetic
and guard evaluations on virtual nodes. Compact surviving slots in original
order within each invocation. Resolve the call's physical base by taking
the first survivor in its own range. The [emitter](../src/adamas_v2/native/llvm_native_instance_emitter.cr)
advances its root pointer by the physical allocation count. Only the
v1 profile uses that count for a post-call prefix reload.
A static return maps one original slot through this compaction.

For a terminal `if/else` or `unless/else`, the private method returns a
pointer to the selected caller-owned slot. Compare immutable Int32
parameters and select between surviving slot addresses after the ordered
body. Only pure comparisons and selects may run for both arms. No extra
root is needed. Keep the selected slot per invocation, propagate it through elided
`keep` and `pick`, and load the object through it at each use. A runtime
choice cannot authorize substitution of a particular constructor's fields.
Direct emission uses the same selection with the full range of slots.
Virtualization still requires the opt-in profile and complete proofs.

In the [two-call example](../spec/native/fixtures/instance-bridge-partial-graphs/main.cr),
a three-node returned cycle stays physical, a private two-node cycle and
a local pointing into the result disappear. With the owner this leaves
seven of thirteen slots. The [product checks](../spec/native/native_instance_product_integration_spec.cr)
compare both modes with pinned Crystal, including opposite choices and a
checked overflow on a retired node. One variation returns the third
construction via an alias. Retiring the first makes the result the second
physical object. Another returns the last construction after intervening
calls. All five predecessors disappear and two calls keep distinct results.

Two runtime selections within the same cycle also retain seven slots
including the owner. Choosing between two disjoint cycles retains eleven
of thirteen slots. Only the incoming holder disappears in each call.
A nested choice reaches four different leaves across four calls and
checks the selected slots after forwarding. The [GC control](../spec/native/fixtures/instance-bridge-partial-graphs/partial_graph_roots.c)
checks prior roots and dirty fields at allocation, refuses each request
separately, and collects after the producer exits. Clear two direct roots and retain the
children through links alone, then repeat with the first link broken.
Only that second run should lose the two children. Repeat after changes to
lowering, placement, root layout, runtime policy or the collector.

### Reading scalars through a local reference field

In a scalar-returning allocating method, `item.link(0).read(1)` has
two ordered reads. The [method IR](../src/adamas_v2/semantic/project_native_instance_ir.cr)
attaches a nonempty ordered path of getters to the scalar call.
The receiver ID names the original holder. Direct emission feeds each
result to the next getter and the final pointer to the scalar leaf.
Source validation checks path length and each target, literal, receiver
and source handle. Every getter must read a strong field directly,
and the leaf must perform a checked scalar read.

The leaf can compute its result from that read with
[any Int32 operator and constants](../spec/native/native_instance_linked_values_product_spec.cr),
and it can lack the parameter. Forwarding repeats the whole computation in
the caller on the stored value, including a division that traps. Other
methods of the general Int32 lane stay calls, because they can loop or
write. On a virtual receiver such a call works on a
[stack image](../spec/native/native_instance_image_calls_product_spec.cr).

Under `ScalarReplaceLocalFields`, replay the [ordered effects](MEMORY_SDD.md#local-field-forwarding-proof)
against the most recent store to that holder and field, starting at
the initializer. Keep link identities separate from scalar SSA values.
Follow a self link to the current field definition, including writes
through aliases after an earlier materialization. For a reference
argument at the end of the path, replace only the getters. Call the
original checked leaf on that argument in source order.
Publish these receiver substitutions with the rest of the method proof.
An incomplete trace or exhausted budget keeps all calls in the method.

The [linked example](../spec/native/fixtures/instance-bridge-local-links/main.cr)
writes 9 and -10 before allocating a second object. Further updates
produce 12 and -13. The final linked reads must return 13 and -12.
Two external children return 38 and 72. With the first child's value
set to `Int32::MAX - 1`, the discarded addition of 2 must trap before
the addition of 1 can succeed. The [C observer](../spec/native/fixtures/instance-bridge-local-links/root_order.c)
checks every prior allocation's root membership, scalar values and
exact links at the next request and all 12 objects on program return.
Clearing root slot 8 after return must fail this last check even when
the output is correct. The observer also refuses requests 6 and 12
in separate runs.

At introduction, all 175 previous LLVM inputs matched `ed76259` across
35 fixtures and five schedules. Only scalar replacement changed the
linked example relative to direct emission. LLVM verified all 180
modules. With LLVM 22.1.8 on Darwin arm64, `default<O2>,verify` left
eight Int32 loads under direct emission and four under scalar replacement.
Both kept 12 calls to `GC_malloc` and 46 volatile pointer stores.
The generated text section measured 1,252 and 1,164 bytes respectively.
These figures compare the complete schedules on this fixture. They
do not isolate the cost of a getter or establish a runtime speedup.
Recheck after changes to the admitted calls, emitter, layout or toolchain.

### Conditional local links

An allocating method can use a sequence of explicit `if/else` or
`unless/else` trees to set strong reference fields. Each guard is an
authenticated signed `>` comparison of an immutable Int32 parameter with
a decimal Int32 literal. Each arm is another tree or a single setter call. All
leaves of one tree share the same fresh receiver, setter and scalar
literal. A leaf chooses a previously constructed local or alias, or
the reference formal of a method that returns Int32.
Different trees may update different holders. The
[method IR](../src/adamas_v2/semantic/project_native_instance_ir.cr)
records both child origins and nested guards. Authenticate every leaf
against the original syntax, even an arm that no Int32 input can take.
Bind each guard to its own exact formal and literal, including inside
another guard. Reject missing arms, unrelated effects and computed
conditions. The new signature accepts two or more Int32 inputs and
returns Int32. It requires fresh locals and at least one setter tree.
Existing reference-parameter signatures keep their own admission rules.

#### Bounded reference states

For a single Int32 input, the
[link states](../src/adamas_v2/semantic/project_native_instance_link_states.cr)
partition the signed domain in descending order. An interval's
inclusive upper endpoint is a representative because every admitted
comparison is constant throughout it. A new threshold splits just the
interval containing it, copying that interval's current holder-to-child
map. An existing threshold or `Int32::MAX` causes no split. Thus K
distinct thresholds on a single input give at most K + 1 live maps,
even with repeated or nested decisions. A new tree updates one field
in every interval using its representative. Unconditional writes and
initializations update all maps. With F live link slots this costs O((K + 1) * F)
space for bindings. Work can still be quadratic in the number of
guards. No Cartesian product of branch histories is constructed.

Follow each projected path from start to finish in the *same* map.
Combining two paths at an intermediate getter could invent a receiver.
Scalar state remains per allocation because each scalar write names a
definite object. At a read, collect the latest scalar definitions,
including alias writes and earlier field merges. For one input, emit a
select only where the receiver changes between adjacent intervals,
from high to low. Evaluate the checked leaf once. If every map leads to
the same external argument, read it directly. The holders may differ.
A path with both external and local receivers or an incomplete
[proof](MEMORY_SDD.md#local-field-forwarding-proof) keeps direct
emission for the whole method.

#### Independent inputs

For methods with several Int32 formals, associate each feasible guard
path with its complete map from allocation and field to child identity.
This includes methods that also take references. One threshold axis is
sound only if a single Int32 formal decides every choice.
Share identical maps even across disconnected paths. Keep conditions
separate from map equality. Equal scalar values or one equal projected
receiver cannot establish equivalence. Overwriting a link can remove a
distinction, including after an unconditional store.

Intersect signed bounds on the same formal before following each branch.
An implied comparison has one successor. Skip an impossible subtree
during transfer only. The source validator and evidence budgets still
cover every arm. Neither folding nor pruning removes any physical setter,
allocation, root, scalar check or failure path.

For one strong write, traverse its setter tree first. At a leaf, walk
the previous selector under the accumulated assumptions to recover
the other fields. For `x > k`, intersect the current `(lower, upper]`
range for x with each arm, using Int64 for the sentinel below Int32::MIN.
An upper bound at or below k rules out the high arm. A lower bound at
or above k rules out the low arm. Restore the range for sibling paths.

Reuse an existing output map when the new child and every untouched
binding match. Share a decision only for the same formal, signed cut
and pair of successors. Drop it if both successors agree. Both analyses
and the forwarding pass visit maps in first-encounter order. Keep every
occurrence in the selector. Four paths can select two maps in the order
A, B, B, A.

Cap each completed selector at 32 distinct maps and 32 paths, counting
repeated leaves. Check map capacity before copying and sum child path
counts before publishing a branch. Bound the work of building selectors
separately, with 4,096 visits across transfers in one method analysis
and at most 64 decisions on the combined traversal stack. Count visits
even when a comparison is implied or a leaf reuses a map. Build each
transfer privately. On any limit, discard it and keep the entire method
direct. This can reject a tree that would simplify with more work.
The limits bound visits and live alternatives. Comparing or copying a
map still depends on the number of initialized links.

These limits bound only the analyses. The checks in lowering, in the IR
validator and in the emission plan need no states, since
[the declared types suffice](MEMORY_SDD.md#local-field-forwarding-proof).
[Factories with two Int32 formals and a reference](../spec/native/native_instance_factory_inputs_product_spec.cr)
check the values and the traps, also past the limits.

The [product tests](../spec/native/native_instance_product_integration_spec.cr)
check the twelve regions for x, y and z, then add overwritten inputs
u and v. The resulting 48 raw combinations still admit SROA. Six live
binary decisions on different holders produce 64 distinct maps and
must emit the direct method byte for byte. The
[C observer](../spec/native/fixtures/instance-bridge-local-independent/root_order.c)
checks all 29 root slots, physical links and scalar contents through
forced collections, including a reduced 36-region history with seven
allocation sites and thirteen setter calls in the method.

#### Choosing a scalar at a read

After matching every map's evidence, the
[forwarding pass](../src/adamas_v2/native/native_instance_optimization.cr)
projects the reference selector onto the definitions for this read.
Each leaf names the final receiver allocation and its exact initializer,
call-site write or merge. This permits two different physical link maps
to select one definition. The complete link maps remain available to
later reads.

Within a straight-line local graph, replay every read's complete access
trace before looking up the ordered vector of these definitions. While
the selector is unchanged, equal vectors prove the same signed intervals
choose the same scalar. Even different getter paths can then reuse the
earlier read's last select. Keep the checked add at each read, including
discarded calls. An equal first receiver or equal Int32 payloads alone
cannot justify reuse.

Record every link and scalar location in the read's validated trace,
including receivers reached only in later maps. A location pairs the
allocation origin with the field declaration. An unconditional write
through any alias invalidates every proof containing that pair. A
conditional write suspends those proofs until a fresh read can check
them. Writing a holder's scalar leaves a choice through its link intact
unless the holder is itself a possible scalar receiver. Two paths
sharing one SSA result retain separate dependencies. Allocation still
clears all proofs.

The trace cursor after the most recent link store identifies the current
selector within the method. Each setter consumes at least one write.
Even an unrelated setter can merge, split or reorder maps. In the
[reordering example](../spec/native/fixtures/instance-bridge-reordered-maps/main.cr),
the same ordered leaves are controlled first by x and then by y. Across
that boundary consider only the same starting receiver, ordered getter
methods and scalar leaf method. All getters are pure reads that ignore
their literal argument. The scalar add still uses the current call's
argument.

A suspended proof cannot supply a vector hit or an unchecked path hit.
Replay the complete read and compare its new scalar selection with the
original SSA producer. Walk the two schedules under the same signed
intervals, keyed by caller formal. Each `x > k` splits only an undecided
interval into `x > k` and `x <= k`. A select index is local to its own
schedule. Require the same receiver allocation and exact scalar definition
on every feasible path. A new field phi may be followed through its
branches when the sealed condition reads a field still initialized from
the caller formal and compares it with zero or the leaf's literal argument.
A changed guard source supplies no such proof. Keep the actual branch,
its arithmetic and any physical writeback. Replace the saved dependencies
with the current trace even when both paths select the same scalar.

Through a series of conditional writes, keep unmatched versions of the
same path suspended in the existing table. An intermediate read can need
a different select or none at all. Neither case rules out later restoration.
Compare a fresh selection against suspended producers newest first, stopping
at the first full proof. If an active vector already supplied a producer,
only retire a suspended entry for that same producer and path. Keep each
read's own arithmetic and record the current dependencies on admission.

In the [compensating writes](../spec/native/fixtures/instance-bridge-compensating-writes/main.cr),
inputs above 10 reach `b`, then `d`, then `b` again. Other inputs always
reach `c`, even though the final write changes the physical graph there.
The third read can use the first select. Moving just the final cut to 11
leaves a counterexample at 11. The third read now selects between the
definition of `b` above 11 and the second read's input at or below 11.

If no whole producer matches, try the suspended producers of the same
path on each live subtree of the fresh selection. Visit parents before
children. Keep a separate set of signed intervals for each live path
to a shared node. Narrow only the tested formal on each edge. An absent
bound means the full domain. Keeping the formals together preserves
correlations between them. Substitute one earlier scalar only when it
passes the whole-read comparison under every incoming set of bounds.
Stop descending at a match. A path through a replaced parent contributes
no further constraints to its children.

For one producer and one shared node, keep the bounds used by each
successful comparison. When a signed cut takes only one arm, intersect
the proof with that half-interval if the incoming path alone forced it.
A cut decided solely by a recursive split follows from that split.
An undecided cut checks both arms. Accumulate requirements from both,
including guards on the old producer and on scalar field merges.
A later path can skip the comparison if one proof contains the whole
path or several proofs together cover every point of it. Discard these
proofs when changing the producer or node. Propagate the original path
bounds.

Treat the bounds on all formals as one box of signed intervals
`(lower, upper]`. A single containing proof wins immediately. During the
same scan, score each partial intersection by counting the sides on
which the path extends beyond the proof. Each such side leaves one
outside slab. If at least two proofs intersect, subtract the one leaving
the fewest slabs, breaking ties by original proof order. This minimizes
the immediate split. A different order can still cost fewer total visits.

Check each outside slab before narrowing the core on that axis. Use
the cuts themselves at both boundaries. The final core lies inside
the chosen proof. Keep all other intersecting proofs, even earlier ones.
On each slab try the other lowest-scoring proofs first for containment,
then the rest. If no proof contains the slab, choose again using the
scores computed on that slab. The selector's occurrence bound lets
these sets fit in fixed-width masks. No sort, lookahead or additional
probe budget is needed. If any slab is uncovered, compare the original
path while budget remains.
The [coverage tests](../spec/native/native_instance_projection_coverage_spec.cr)
include a missing center that independent per-axis unions would hide.
The two complementary halves can occupy 182 ordered pairs of positions
among twelve interior strips. Each placement takes 14 initial probes
and one containment hit.

In the [proof order example](../spec/native/fixtures/instance-bridge-proof-order/main.cr),
four paths reach the same selection on `z`. For `q > 25` and `y > 1`,
the proof for `0 < x <= 10` leaves two slabs. The proofs on either
side of zero each leave just one, covered by the other. The
[schedule test](../spec/native/project_native_instance_program_spec.cr)
requires 140 visits and one spare visit to publish. Lowering just this
path's `y` cut to zero leaves `y == 1` uncovered outside the middle
interval. At `x == 15` using the original scalar there would return
17 instead of 32.

In the [joint coverage example](../spec/native/fixtures/instance-bridge-proof-coverage/main.cr),
three paths reach the same selection on `z`. The first proof needs
`x <= 0` and `y > 0`. The second needs only `x > 0`, even though that
path also has `y <= 0`. Together they cover the third path at `q > 1`
and `y > 0` for every `x`. Raising the producer's and first path's
`y` cuts to 1 leaves a hole at `x <= 0, y == 1`.

In the [shared proof](../spec/native/fixtures/instance-bridge-proof-reuse/main.cr)
example, both `0 < x <= 10` and `x > 20` reach the same selection on `y`.
Comparing the old producer to that selection requires only `x > 0`.
The gap reaches a different holder and keeps its own scalar input.
Changing the old cut to 1 leaves the first comparison above 20 valid
but requires rechecking the other interval, which fails at 1.

In the [disjoint ranges](../spec/native/fixtures/instance-bridge-disjoint-ranges/main.cr)
example, both `x <= 0` and `x > 10` reach the same choice on `y`. The
change from `d` to `e` in the gap affects neither use. Both can use the
first read's final scalar. Moving just the first upper cut to 11 makes
that substitution wrong at 11 and keeps the shared choice live.

For one input, the fresh selection is a descending chain of cuts.
It exposes subtrees for the upper intervals. A single rotation can also
expose the longest matching lower suffix. In the
[partial restoration](../spec/native/fixtures/instance-bridge-partial-restoration/main.cr),
the third read uses the first producer above 11 and the second at or
below 11. Only the join needs a new select. Moving the middle cut to 11
invalidates the lower proof at exactly 11.

Keep the complete logical selection and current dependencies for later
proofs. Emission follows a live mask and direct references to the final
scalar select of each earlier read. These references carry no pointer
values or proof chains. Every checked addition still executes in order.

For the [guarded link](../spec/native/fixtures/instance-bridge-guarded-write/main.cr),
the read visits `hub` only above 10. Its link changes only at or below
10. Raising the setter threshold to 11 makes the change visible at 11.
For the [guarded scalar](../spec/native/fixtures/instance-bridge-guarded-write/scalar.cr),
the read visits `b` at or below 10. The update above 10 can still
overflow, even though the next read selects `c` there.

Sum the lengths of retained vectors, which can now differ. Allow at most
32 definitions per method, charging each retained path version separately
even for shared producers. Retire a matched candidate before charging its
replacement. At capacity retain existing proofs and emit misses locally.
Each dependency set comes from a disjoint interval of the already
budgeted access trace. A lookup compares at most 32 definitions and
checks at most 32 paths, each no longer than the current read when
comparing getter steps. A store tests one location per live proof.
Revalidation has a separate limit of 4096 visits across the method and
depth 64. Whole comparisons, suffix probes, live path occurrences and
subtree comparisons share this budget across reads, including failed
comparisons and any retry with physical placement. Charge the root and
each incoming occurrence before copying bounds. A direct hit replaces
the root comparison. Only a direct miss without a joint search shares
its last probe with the comparison root. Charge one visit for every
other probe, including all probes on residual slabs. Each recursive
step drops at least one proof and copies at most one scope. No residual
proofs are cached. Search order can affect whether coverage fits the
budget. The number of saved proofs is bounded by incoming occurrences
and their axes by the incoming path.
A selector with at most 32 leaf occurrences has at most 31 internal
occurrences, even when nodes are shared. Discard a tentative partial
schedule if either limit runs out or if a guard on a propagated edge
is already decided. The original
32-definition limit admits at most 31 selects per cached producer.
Skip comparison if the fresh schedule has more than 31 selects.
Single-input reads can still emit
larger schedules. An unknown result or exhausted comparison
budget keeps the current read's own selection. The link transfer and full
access trace retain their independent limits.
The [selective write example](../spec/native/fixtures/instance-bridge-selective-writes/main.cr)
shares one select across unrelated scalar and link writes and computes
a fresh one after the alias changes a possible leaf.

Visit both arms before their parent. Keep connected ranges pending
until a boundary or the root requires a value. Reuse identical inputs
and intern each surviving select by formal, signed cut and ordered
pair of inputs. Each input is a definition or the index of an earlier
select in this read. Dropping a cut retains the shared input and every
other live descendant. The last select gives the result. With no selects,
all paths agree with the first definition. A binary tree with at most 32
leaf occurrences needs at most 63 visits and 31 selects per read.
The single-input path still walks the descending intervals iteratively.

The emitter reuses comparisons from the original setter conditions. It no longer
combines upper bounds into an OR for each scalar alternative. In the
[three-input example](../spec/native/fixtures/instance-bridge-local-shared-select/main.cr),
the last setter splits the maps by y. For x ≤ 0 both sides use the same
z decision. The [product tests](../spec/native/native_instance_product_integration_spec.cr)
require one copy of that decision and run all eight combinations. Other
cases exercise an unrelated setter, two chains ending at one receiver,
and repeated reads separated by scalar updates.

On Darwin arm64 with LLVM 22.1.8, compare release ProductCompiler builds
using the internal scalar replacement schedule against `268046a` with
the same source in each build. Count Int32 selects and boolean ORs in
the local method at the assembler input. Count arm64 instructions in
that method in the linked executable after `default<O2>,verify`.

| Input | Int32 selects | Boolean ORs | Method instructions | Executable `__text` bytes |
| --- | ---: | ---: | ---: | ---: |
| [Two inputs](../spec/native/fixtures/instance-bridge-local-independent/main.cr) | 3 → 3 | 1 → 0 | 100 → 97 | 1,344 → 1,332 |
| [Three inputs](../spec/native/fixtures/instance-bridge-local-shared-select/main.cr) | 5 → 4 | 4 → 0 | 104 → 101 | 3,512 → 3,500 |

Both methods retained four pointer selects, seven allocations and seven
volatile root stores in the input IR. These measurements describe code
size. In the two-input method the arm64 `csel` count even rose from five
to six. Call-site constants can change what LLVM removes. Repeat with
the same fixture, schedule, target and toolchain before comparing sizes.

A separate timing probe removed the three-input fixture's main and
exposed the local method to a C driver before O2. The driver used the
original ABI, a registered root array and Boehm 8.2.12. Each process
timed two million calls. For unsigned 32-bit i starting at zero, take
bits 27, 28 and 29 of `i * 2654435761u` for x, y and z (set means 1,
clear means −1). The sum was 69,999,857. Two runs of twelve alternating
pairs under concurrent test load gave median times of 91.01 → 91.13 ms
and 89.68 → 90.62 ms. A third run after the suite gave 91.80 → 91.66 ms.
Median paired ratios (new over old) were 0.999, 1.015 and 1.004.
This probe includes heap allocation and shows no reliable speedup.
It does not time the unmodified product executable.

#### Physical edges and checked results

The [emitter](../src/adamas_v2/native/llvm_native_instance_emitter.cr)
shares comparisons within a method. For physical graphs it evaluates pure pointer selects
over already rooted children and calls the original strong setter once
per tree. Normalize `unless` by exchanging the two source arms under
the original positive comparison. Validate every arm before optimization.

Schedules with field forwarding track a signed interval `(lower, upper]`
per immutable Int32 formal on each path through a setter or return tree.
Use the same [guard range](../src/adamas_v2/semantic/project_native_instance_link_states.cr)
as the independent-input transfer. For `x > k`, take only the true arm
when `lower >= k` and only the false arm when `upper <= k`. Otherwise
split at `k`. Each arm starts from the parent interval. Restore it at
the join and start each tree with the full domain. The Int64 sentinel
below `Int32::MIN` keeps that endpoint reachable. A setter guarded by
`x > Int32::MAX` still runs once with the false arm's argument.

The iterative walk visits each reachable node once with path storage
proportional to nesting depth. It also folds identical SSA operands
bottom up. Direct and empty schedules keep the full tree.

At a join on `x > k`, the [range rule](../src/adamas_v2/native/native_instance_optimization.cr)
compares the lowest interval of the high arm with the highest interval
of the low arm. Follow only cuts on the same immutable parameter x.
For `l < k < h`, suppose the high arm selects A or B at h and the low
arm selects B or C at l. The intervals `(k, h]` and `(l, k]` both produce B.
On the remaining ranges `x <= l` and `x > h`, all three predicates agree.
Drop k and select A above h, B above l and C otherwise. If one arm
already supplies B everywhere, keep just the other arm's select.
Require the same SSA operand or the same projected definition or select
index. Equal payloads on different objects do not establish identity.

Cache the two outermost inputs of each pending subtree. They suffice
even when several other cuts separate the matching intervals from the
parent. When both arms contain selects and the touching inputs match,
mark the cut redundant. During emission, build the lower subtree first
and feed its result down the low edges of the upper subtree to replace
its lowest interval. Above the parent cut the lower subtree always
returns its highest input, which is exactly the value being replaced.
At or below the cut every comparison in the upper subtree takes its low
edge. Repeating this substitution preserves the other intervals.

Keep at most 31 pending cuts per connected subtree, including marked
joins. Before a join would exceed that limit, emit its children and
start a new window with their opaque results. A change of formal or
an out-of-order threshold likewise closes that arm. Each endpoint test
takes constant work. Each pending node is emitted or skipped once.
There is no product of paths, and the containing pointer traversal
still uses space proportional to nesting depth. The multi-input transfer
keeps its separate bounds of 32 leaf occurrences, 4096 visits and depth 64.
Never infer a method's domain from observed calls. Only the
[validated projection](#choosing-a-scalar-at-a-read) may carry a range
decision to another read. A dependent conditional write requires
revalidation before reuse.

The [adjacent example](../spec/native/fixtures/instance-bridge-equivalent-guards/main.cr)
drops the comparison at 15 even though inputs 15 and 16 reach opposite
arms. The [nested example](../spec/native/fixtures/instance-bridge-propagated-ranges/main.cr)
returns B throughout `(10, 20]` and C throughout `(20, 30]`. It drops
both 15 and 25, retaining 10, 20, 30 and 35. The
[boundary test](../spec/native/project_native_instance_program_spec.cr)
adds a redundant outer cut to alternating leaves in a chain and in a
tree split across both arms. The cut disappears with 31 pending
comparisons and survives at 32.

Validate the comparison binding of every original guard before pruning,
including guards in unreachable arms. Reserve one definition per method
and (formal, threshold) pair at its first source choice. With field
forwarding, fill that position only when emitting a pointer or scalar
`select` that reads the predicate. This preserves dominance across
later reads even when the setter itself disappears. Omit unused positions
when writing the module. A missing predicate must never justify skipping
a store, a checked operation or a root publication.

The [nested guard example](../spec/native/fixtures/instance-bridge-nested-guards/main.cr)
reduces three pointer selects to one before LLVM. In the
[threshold example](../spec/native/fixtures/instance-bridge-threshold-guards/main.cr),
`x > 20` implies `x > 10` and `x <= 10` implies `x <= 15`. Four selects
become two. The comparisons at 10 and 20 remain and the one at 15
disappears. All allocations and root slots remain in the plan.

SROA selects the scalar from the map for the entire getter path.
This separation lets a C observer detect a wrong physical edge even
when the scalar result is correct.

In the [nested example](../spec/native/fixtures/instance-bridge-local-branches/main.cr)
seven guards in three trees cut the input at 0, 10 and 20. The two
getters visit `a → c → b` or `a → d → e`. In increasing input order the
answers are 55, 24, 55 and 24. The [observer](../spec/native/fixtures/instance-bridge-local-branches/root_order.c)
checks the other holder too. A checked addition on the first child
can overflow only when that child is selected.

The [single-guard example](../spec/native/fixtures/instance-bridge-local-choice/main.cr)
uses `if value > 0` to store either `b` or `c` in `a`.
In the [product tests](../spec/native/native_instance_product_integration_spec.cr)
the two children become 23 and 34. The result is 24 for a positive
input and 35 for zero or a negative input. Selecting the same child
in both arms removes both the scalar and pointer selections under SROA. The
[C observer](../spec/native/fixtures/instance-bridge-local-choice/root_order.c)
checks the physical link and both values across forced collections.
The overflow variant puts the first child at `Int32::MAX` and still
returns 35 when the second child is selected.

At introduction the 190 earlier LLVM inputs matched `91e2fc4` byte for
byte across five schedules. LLVM 22.1.8 verified all 195 inputs. On
Darwin arm64, `default<O2>,verify` left four Int32 loads with direct
emission and one with scalar replacement on the example. Both kept
five `GC_malloc` calls and six volatile pointer stores. Mach-O text
measured 392 and 352 bytes respectively. These are whole-module
observations. Recheck after changes to the setter contract, path
representation, roots, fixture or toolchain.

### Graphs of local objects

In a scalar-returning method, each intermediate holder must be a fresh
local. A link joins two locals or ends at the method's reference formal,
and the target has the declared class of the field. A setter or a [later constructor](../spec/native/native_instance_stack_built_graphs_product_spec.cr)
can make it. Count the scalar fields of each object by its own class. A holder may
[have none](../spec/native/native_instance_stack_pure_holders_product_spec.cr). At each
[sealed setter](MEMORY_SDD.md#first-method-local-allocation-and-shadow-escape-facts),
check the ordered write witness and update the target allocation ID for
that holder and field. Keep the setter call for every physical holder.
It performs one strong store and returns a literal without allocating,
reading scalar fields or running user callbacks. Any extension of that
contract requires a new proof of what can observe pending scalar writes.

At each use, start from the base allocation and look up each successive
edge by the current holder ID and the getter's field declaration.
Advance once per source getter, even if a cycle revisits the same
allocation. Match each read witness before advancing. Only the final
receiver supplies the scalar definition, including writes made through
aliases. Each caller lowers its own copy of a leaf, so compare a read
with the copy that this call names. Comparing it with the emitted copy
[forwards the reads of the first caller only](../spec/native/project_native_instance_program_spec.cr). Preserve checked arithmetic even when the result is unused.
Keep every object's root and materialize dirty scalars before the next
allocation and at exit.

In the [graph example](../spec/native/fixtures/instance-bridge-local-graphs/main.cr),
`a` and `c` first point to `b`. The first two reads use the initializer
and then the update to `b`. After rewiring `a` to `c`, the final read
uses the update to `c`, even though `c` and `d` now form a cycle.
The [proof test](../spec/native/project_native_instance_program_spec.cr)
charges 64 operations in each analysis. A budget of 63 in either one
withholds all substitutions and writebacks. In the
[product tests](../spec/native/native_instance_product_integration_spec.cr),
three getter calls and three scalar read calls disappear from the
allocating method. All six setter calls remain. The
[C observer](../spec/native/fixtures/instance-bridge-local-graphs/root_order.c)
checks root membership, strong pointers and values before each subsequent
heap request and after program return. It forces collections between
allocations and refuses each of the six requests in separate runs.

At introduction, all 180 earlier LLVM inputs matched `bc8b9f4` across
36 fixtures and five schedules. LLVM verified all 185 inputs. On Darwin
arm64 with LLVM 22.1.8, `default<O2>,verify` left six Int32 loads under
direct emission and one under scalar replacement. Both modules kept six
`GC_malloc` calls and seven volatile pointer stores. The Mach-O text
section measured 488 and 416 bytes respectively. These whole-module
counts do not measure runtime. Recheck when changing the fixture,
calls, proof budgets, GC protocol, layout or toolchain.

The [multi-hop example](../spec/native/fixtures/instance-bridge-local-paths/main.cr)
first follows `c → b → a → b`. Its discarded read must still trap on
overflow. After rewiring, `a → c → d` selects 40 and the
program prints 41 and 11. Scalar replacement removes five getters and
two scalar reads from the allocating method. All six strong stores and
all five local allocations remain. The same C observer checks the
graph at allocator entry and on return. A separate product case follows
`back(8).link(0)` through two different fields to an external argument.
Both checked calls on that argument remain.

Each analysis consumes 64 operations on the multi-hop example.
Extending the final path to 17 getters raises the cost to 94 per analysis.
With either budget exhausted the method keeps direct emission. With
both budgets extended, the final read uses the latest write through
`c_alias`. These budgets bound the proof independently of path length
in the source.

On Darwin arm64 at introduction, the 185 prior LLVM inputs matched
`62647bd` byte for byte across all five schedules. LLVM 22.1.8 verified
all 190 inputs. On the multi-hop example, `default<O2>,verify` left
five Int32 loads with direct emission and one with scalar replacement.
Both kept six calls to `GC_malloc` and seven volatile pointer stores.
The respective Mach-O text sections were 476 and 416 bytes. These are
whole-module observations. Recheck after changes to lowering, the
schedule, runtime layout, fixture or tools before comparing again.

### Strong reference field forwarding

For a root-level invocation any forwarding schedule can replace an
exact getter consisting solely of a reference field read on `self` and
a return of that read. For a single origin the [ordered origin query](MEMORY_SDD.md#strong-reference-fields-and-shadow-retention)
must prove the exact allocation within 64 transfers. In program order,
record each construction as a root reference and each rooted factory
result as a reference to its producing invocation. Key the replacement
by getter invocation, since calls to one getter can observe different
objects. At that call site the emitter snapshots the child with a volatile
load. The emission plan maps the construction ID or producer result ID
to the existing physical slot. Keep the getter if the proof is incomplete
or the root is unavailable. Keep every allocation, failure edge, strong
store, root publication and reload. Programs with a joined thread or
foreign retention bypass reference forwarding.

For a runtime factory choice, require a separate proof for every possible
returned allocation in the same invocation. Project a strong field through
each alternative in source order and snapshot the mapping at the getter.
Only replace the call when every key and target resolves to a surviving
root. Dispatch on the slot returned by that invocation. Never replay the
factory guard or guess an arm. A later write through a possible alias
must invalidate affected fields while preserving previously saved values.

The [choice analysis](../src/adamas_v2/semantic/project_native_instance_choice_flow.cr)
shares 64 transfers across one forward scan of the main program.
Charge allocations inside methods, strong initializers, setters, guards,
return leaves, forwarded formals and each projected alternative. Reusing
a stored dynamic selection costs one transfer. Expanding a stored static
root costs one per candidate. Exhaustion stops the scan and leaves
completed snapshots available. Separately limit each projection, alias
walk and origin export to 64 edges. An incomplete alias walk clears all
current field facts.
The [schedule](../src/adamas_v2/native/native_instance_optimization.cr)
admits up to eight terminal paths and sixteen selection nodes per getter
across all producers. Charge unary nodes and repeated paths through a
shared child even when emission reuses its instructions. Each nested
selection uses the slot returned by its own invocation, even when
both arms call the same factory with overlapping allocation ordinals.
Follow only stored edges. A holder choosing between two independently
selected pairs has four paths, without a Cartesian product of guard
histories. A repeated producer on a path uses its existing binding.
Reuse the selected slot for an identity projection and a single slot for
a common target. Keep the original getter on incomplete coverage, missing
roots or budget exhaustion. Publish no partial projection instructions.

The [emitter](../src/adamas_v2/native/llvm_native_instance_emitter.cr)
shares pure slot expressions across proven getters within one emission
of main. Use the operation and its ordered SSA operands as the key.
A comparison uses the producer's selected address and the physical
candidate slot. A disjunction uses both predicates. A pointer `select`
uses its predicate, true address and false address in that order. Resolve
children first so identical inner selections can serve different outer
choices. Publish new definitions together only after every arm resolves.
Each getter still reloads the object through its slot. Main has a single
success path, so published definitions dominate later uses. If main gains
control-flow joins, restrict reuse to dominating definitions or clear
the cache at those boundaries.

For each non-identity projection, group arms by the exact target slot
expression after resolving every key and target. The producer returns
exactly one of the covered slots. Use the largest group as the default,
breaking ties in reverse arm order. Combine the comparisons for each
other group with `or i1` and emit or reuse one pointer `select` for that
group. All-distinct targets retain the old order. Equal field values cannot
merge distinct slots. Different dynamic expressions may still select
the same slot at runtime. No grouping reduces the analysis charge or
publishes a projected value before validation.

At the innermost pair of groups, also look up the default group's
complete predicate with the two target slots exchanged. Every other
group has an outer selection that masks this pair. On the remaining
keys exactly one of the pair matches. Reuse the earlier definition if
both orientations exist, so a later getter cannot change the operand
of an already shared outer selection. A lookup miss emits nothing.
Never cache the two predicates as global complements.

The [inverse fixture](../spec/native/fixtures/instance-bridge-inverted-choice/main.cr)
maps three possible holders A, B, C to `[Y, Y, X]` and `[Z, Y, X]`.
The first read computes `select(C, X, Y)`. The second can use it instead
of `select(B, Y, X)` under the outer choice for A. On A the inner
expressions disagree. Across three calls this saves three comparisons
and three pointer selections before LLVM. The
[grouped test](../spec/native/project_native_instance_program_spec.cr)
also checks disjunctions. Changing one outer key to the default group
makes the old inverse insufficient and requires a separate selection.

The [repeated-target fixture](../spec/native/fixtures/instance-bridge-repeated-choice/main.cr)
projects `[A, B, B]` and `[A, A, B]` from each of three calls. Each getter
uses one comparison and one pointer selection. The two getters need
different predicates even though they share the same candidate slots.
With both fields mapped to `[A, B, B]`, six getter loads use just three
selections, one per invocation, across an intervening collection.
The [five-arm test](../spec/native/project_native_instance_program_spec.cr)
projects `[A, B, A, B, A]` twice onto equal-valued objects, then follows
two more links. Two comparisons feed one disjunction. The ordered target
pairs `(B, A)`, `(H, C)` and `(H, A)` require three separate selections.

The [product tests](../spec/native/native_instance_product_integration_spec.cr)
compare two invocations of the same factory against pinned Crystal.
The compacted cycle loses six getter calls. The disjoint graphs lose
nine, including a saved read followed by a store and a fresh read.
A self link followed by an item getter chooses between an object rooted
by main and one rooted by an earlier method call. Check the later
receiver reload as well as the initial load. These counts describe the
input to LLVM and make no claim about latency.

In the [independent factory fixture](../spec/native/fixtures/instance-bridge-independent-factories/main.cr)
two calls each select a node from a distinct cycle. Two more calls choose
holders pointing into those cycles. Reverse both levels of selection on
a second input. Save a link, allocate between two reads of a holder,
then overwrite a link through an alias and read saved and current values.
Forward four holder getters and three link getters. Keep both reads of
the original cycle selections since either could have been overwritten.
Both forwarding configurations reuse the two holder selections and
the two nested cycle selections. The LLVM input has six pointer selections
instead of ten and still has four distinct address comparisons.
The [collection probe](MEMORY_SDD.md#strong-reference-fields-and-shadow-retention)
exercises the compacted slots in both modes. A separate
[three-way cycle](../spec/native/project_native_instance_program_spec.cr)
checks that two distinct arm predicates serve two different rotations.

The [two-holder fixture](../spec/native/fixtures/instance-bridge-field-flow/main.cr)
starts both fields at object 0, saves a getter result, overwrites one
field through an alias and restores it from the saved result. The four
getter results refer to objects 0, 1, 0, 0. A preceding method allocation
makes their physical slots 0, 2, 0, 0. Compare the three schedules against
pinned Crystal in debug and release and inspect the actual assembler input.
Also check a holder reached through another field, a returned allocation
stored into a known holder, and a recursive call that can write only one
of two holders. A store through an unresolved receiver must invalidate
both potential holders.

The [product test](../spec/native/native_instance_product_integration_spec.cr)
uses the main-thread prefix of the [invocation fixture](../spec/native/fixtures/instance-bridge-invocation-identity/main.cr).
Two calls to the same factory create children 2 and 3 in slots 1 and 2.
After saving the second child, replacing it with the first and restoring
the saved reference, the three reads must load slots 2, 1 and 2.
Compare the complete input to `llvm-as` with the direct baseline after
substituting the three getter pairs and replacing `got.pick(first)` by
its receiver. In this fixture `pick` returns `self`. Compare stdout with
pinned Crystal in both modes. A getter budget of two transfers proves
none of the three reads. Three permits the first two substitutions and
six permits all three. Selecting a returned formal is independent of
that budget.
These checks establish the rewrite before LLVM.

For this factory example on Darwin arm64, a separate probe copied
`module.o` immediately after the backend ran LLVM 22.1.8 `llc`. Direct
and empty schedules produced identical objects in each mode. In release
the forwarded object shrank from 1,936 to 1,920 bytes. Its `__text` had
110 instructions instead of 113. The three reads each saved one `ldr`
after O2 by loading the child directly from its root. Recheck with the
same source, target and disassembler after any change to root layout,
lowering or the toolchain. Runtime was not measured.

The [mixed factory fixture](../spec/native/fixtures/instance-bridge-factory-fields/main.cr)
returns two holders, each with a payload reference, an Int32 tag and a
self link. Resolve the four payload getters to the corresponding main
roots and the two self getters to the producing calls' result slots.
The second holder's saved child still yields 74 after replacement through
an alias. Reading the new child yields 13. Both self links lead to tag
17 while the factory receiver has tag 99. Preserve both factory calls,
all scalar reads, every field store and all five root slots. Check the
complete assembler input against the direct baseline with only the six
getter substitutions. Count five heap requests and refuse requests
four and five in separate runs. Both failures must trap before output.
The [chained factory](../spec/native/fixtures/instance-bridge-factory-chain/main.cr)
stores one earlier result in two fields. Replacing one must leave the
other and the saved getter result bound to the child's caller root.
The scalar-pair control keeps both Int32 values and all allocation effects.

The [independent-argument factory](../spec/native/fixtures/instance-bridge-factory-arguments/main.cr)
passes two payloads and a token as `(left, token, right)` and initializes
`(right, token, left, 17)` plus a self link. Another call aliases both
payloads. Forward nine getters using each actual argument's own history.
An alias replaces only the first result's left field. The saved left,
new left and untouched right produce 12, 33 and 74 respectively.
[Product tests](../spec/native/native_instance_product_integration_spec.cr)
compare with pinned Crystal in debug and release, check direct and empty
IR equality, and allow only those nine substitutions. Preserve seven
caller roots, both invocations of the factory and all allocation effects.
The [publication control](../spec/native/project_native_instance_program_spec.cr)
follows the replacement, the token and the right payload through the
returned object. The old left payload remains outside the published graph.

The [mixed-argument factory](../spec/native/fixtures/instance-bridge-factory-mixed-arguments/main.cr)
takes `(left, first, right, second)` and writes
`(second, right, first, left)` plus a self link. Use the original
formal index for each reference, counting scalar positions too.
The two shorter signatures place the Int32 first and last.
In debug and release, compare all three schedules with pinned Crystal.
Of those three, only `ForwardLocalFields` replaces the eight reference
getter calls with root loads. The complete IR comparison preserves scalar reads, all
four factory calls and their [root obligations](MEMORY_SDD.md#first-returned-method-allocation).
After replacing the left field, the saved getter result still names the
original child. A separate [thread publication test](../spec/native/project_native_instance_program_spec.cr)
uses the fixture's setup and publishes the holder after replacement.
Shadow analysis follows the new child and the untouched right child.

The [computed-argument fixture](../spec/native/fixtures/instance-bridge-factory-computed-arguments/main.cr)
interleaves three checked sums with two uses of a saved reference.
The producers mutate one counter by 1, 2 and 4. Their values after
addition are 13, 16 and 22. The constructor stores them in reverse order.
Process each producer at its own instruction before analyzing the
factory. Scalar SSA operands have no reference edges. Forward the three
getters to the original payload root, including both reads from the
new holder after the old holder's field changes. Compare the entire
assembler input across schedules with only those getter substitutions
and check [allocation order and traps](MEMORY_SDD.md#first-returned-method-allocation)
in debug and release.

The [inline reference fixture](../spec/native/fixtures/instance-bridge-factory-inline-references/main.cr)
passes a getter, a field mutation and a fresh child directly to another
factory. Follow each argument's producer at its own call site. The
getter and the read through the new holder both select the original
child. A later read through the original receiver selects the replacement.
The remaining three getters select the individual nested factory results.
Check all six substitutions against the direct assembler input and
preserve the [order of heap requests](MEMORY_SDD.md#first-returned-method-allocation).
The [semantic tests](../spec/native/project_native_instance_program_spec.cr)
also publish the first holder to a joined thread. Its strong edges reach
the original child and the nested child. The replacement and the second
holder's children stay local. This publication check uses shadow analysis.

The [chained receiver fixture](../spec/native/fixtures/instance-bridge-chained-receivers/main.cr)
uses factory and getter results directly as receivers. The
[product tests](../spec/native/native_instance_product_integration_spec.cr)
compare direct and empty schedules byte for byte at the assembler input.
Forwarding replaces five getter calls with loads from the existing roots.
Every other instruction must match, including the seven factory calls
and the calls that mark argument evaluation. A second case writes
through a getter and reuses a previously saved child inside a nested
factory argument. Compare both paths with pinned Crystal and recheck
[root publication order](MEMORY_SDD.md#first-returned-method-allocation)
after changes to receiver lowering, storage or forwarding.

For native main, `ForwardLocalFields` can also remove a call whose
[validated method IR](../src/adamas_v2/semantic/project_native_instance_ir.cr)
consists solely of returning `self` or the sole same-class parameter.
The [schedule](../src/adamas_v2/native/native_instance_optimization.cr)
requires a reference argument, no counter and no result slot. The same
joined-thread and foreign-retention exclusions apply as for getters.
Keep the invocation in the semantic program for reference flow and
publication analysis. At emission, evaluate the receiver and argument
in order, including both operands' volatile loads where required. Bind
the call result to the selected LLVM value. Reusing the original value
preserves getter snapshots even if the argument changes the field.

In the [forwarded receiver fixture](../spec/native/fixtures/instance-bridge-forwarded-receivers/main.cr),
`keep` returns the receiver and `pick` returns the argument. The assembler
input must match direct emission after exactly three getter substitutions,
removal of four `keep` and five `pick` calls and replacement of their uses.
All five factory calls and four markers remain. A renamed variant gives
`keep` to an effectful integer update and requires all four updates to
remain. Compare output with pinned Crystal and repeat the [root and
trap checks](MEMORY_SDD.md#first-returned-method-allocation) after
changes to method validation, reference provenance or call scheduling.

For the forwarded receiver fixture, a Darwin arm64 probe compared
`ForwardLocalFields` with the getter-only schedule at `07cfdee` using
LLVM 22.1.8. Capturing the product files before linking showed that
`module.ll` shrank from 19,908 to 19,242 bytes. The 111 volatile pointer
loads and 42 volatile pointer stores were identical in order and operands.
The debug object shrank from 3,728 to 3,608 bytes. Release objects were
byte-identical at 3,000 bytes after O2. This comparison measures code
size only. Recheck after fixture, pipeline, target or toolchain changes.

For the mixed-argument fixture, a Darwin arm64 probe captured
`module.opt.bc` and `module.o` after LLVM 22.1.8 `llc`. Direct and empty
objects were byte-identical in each mode. At O2, forwarding reduced
ordinary pointer loads from eight to zero. Both versions retained
92 volatile pointer loads, 36 volatile pointer stores and eight
`GC_malloc` calls. Disassembly showed 123 to 115 `ldr` instructions and
302 to 294 total instructions. Object size fell from 3,120 to 3,088
bytes. Recheck after fixture, emitter, root policy, target or toolchain
changes. These measurements cover static code only.

On the independent-argument fixture, a Darwin arm64 probe copied
`module.opt.bc` and `module.o` after `llc` and before linking. With LLVM
22.1.8 at O2, the direct and empty schedules produced identical objects.
Forwarding removed all nine nonvolatile pointer loads. Both versions kept
70 volatile root loads, 28 volatile root stores and seven `GC_malloc` calls.
Disassembly showed 90 to 81 `ldr` instructions and 222 to 213 instructions
in total. The object shrank from 2,520 to 2,488 bytes. These are static
counts. Recheck them after changes to the fixture, emitter, root policy,
target or toolchain.

A separate Darwin arm64 probe on the mixed fixture copied `module.opt.bc`
and `module.o` after `llc` and before linking. With LLVM 22.1.8 at O2,
direct and empty schedules produced identical objects. Forwarding removed
six nonvolatile pointer loads from the optimized IR. Both variants kept
38 volatile root loads, 15 volatile root stores and five `GC_malloc` calls.
Disassembly showed 52 to 46 `ldr` instructions and 149 to 143 instructions
in total. The object shrank from 2,088 to 2,064 bytes. Recheck these counts
after changes to the fixture, root policy, target or toolchain. Runtime
was not measured.

In a separate Darwin arm64 probe with LLVM 22.1.8, capture the two-holder
fixture's `module.o` after `llc` and before linking. Direct and empty
release objects matched byte for byte (2,352 bytes). Enabling scalar
forwarding alone by bypassing the reference substitutions in the emitter
produced the same release object. With both enabled the object was 2,288
bytes. Disassembly of `__text` showed 149 instructions instead of 154,
with four fewer `ldr` and one fewer `adrp`. This measures code size only.
Repeat after changes to this fixture, lowering, roots or the LLVM pipeline.

With the [counting host](../spec/native/fixtures/instance-bridge-stack-trial/heap_request_count.c),
the forwarded build requested all five allocations in debug and release.
Refusing request two trapped before any output. Refusing request five
trapped after printing only 91.

### LLVM argument-memory attributes

For a tag reloaded across a call, test emitting a proven LLVM memory
attribute before designing a MIR rewrite across the reload. The exact SSA
producer fold above remains the first exercise of the optional scheduler.

`memory(argmem: read)` allows observable reads of argument-based memory
and excludes writes and effects on other memory locations. Emitting it
requires a sealed proof for the implementation selected by linking or
dispatch. Cover the lowered body, transitive calls and callbacks, and
foreign or replaceable targets under their applicable linkage and ABI
contracts. Generated lowering operations count toward the proof. Refresh
it when any dependency changes. Emit the ordinary declaration whenever
coverage is incomplete. Prove retention, aliasing, and other effects
independently. LLVM treats writes that violate the contract as undefined
behavior. ([LLVM LangRef](https://releases.llvm.org/22.1.0/docs/LangRef.html#function-attributes))

The probe runs the same caller through LLVM 22.1.8 `default<O2>,verify`,
toggling only the callee declaration attribute. Both callers link to the
same separately compiled C reader with LTO disabled and return `1` and
`10` for the two input tags. The annotated IR eliminates the tag reload.
The unannotated caller also links to a writer, which changes the tag
and reverses the results. A fourth link case deliberately pairs the
annotated caller with the writer. LLVM verifies the caller IR, and the
spec expects exit status `1` and the exact stale-tag diagnostic from the
C runtime check. This case violates the attribute contract and calibrates
the test on the pinned toolchain. Recheck the observed failure when the
toolchain pin changes.
([Probe spec](../spec/native/llvm_argument_memory_spec.cr))

Before enabling emission in Adamas, change a proven reader into a writer
with the same ABI. Require the compiler to withhold the attribute after
invalidation and preserve the writer's observable result at the same O2
setting. Compare attribute enabled and disabled with the reader unchanged.
Executable work and runtime benefit need separate measurements on a
representative workload.

## Correctness and differential matrix

For each optional pass, preserve or test:

- Crystal evaluation order, compile-time macro/reflection order, required type errors, overload selection, diagnostics, and exception/trap behavior.
- Numeric overflow/conversion behavior, NaN/infinity and signed-zero behavior, and any poison-generating LLVM preconditions.
- Do not derive `noalias`, `nounwind`, `willreturn`, or similar LLVM promises from an imprecise memory/effect flag; each emitted promise needs its own language- and call-context-specific proof.
- Union tag and payload representation, callee ABI and caller transition, closure captures, `yield`, `break`, block returns, and recursive specialization.
- Pointer/object identity, aliasing, weak references, finalizers/resurrection, GC roots and control APIs, FFI retention/callbacks, and memory-effect ordering.
- Determinism for identical captured/replayable inputs across discovery and worker schedules, while preserving source-visible inclusion and macro-event order. Untracked external macro effects remain non-reproducible and cannot be used for cross-run equivalence claims.
- Pass-local budget exhaustion or stop returns the last valid checkpoint while the owning request remains active, never partial mutation. Owning-request cancellation stops further compilation output and follows its cancellation/response policy. Re-running an unchanged pass after a no-op/skip is stable; changing one dependency invalidates only affected analyses and derived IR.

Before executing an upstream differential, enumerate its exact program set and gates. A passing selected corpus establishes only those tested cases. The extension-off corpus and extension-specific tests remain separate; do not hide a behavior change inside a pass.

## Measurements and promotion rule

Record a metric vector rather than a single proxy:

| Dimension | Measure separately |
|---|---|
| Mandatory semantic pipeline | Parse, macro, resolve/inference, specialization, and required-lowering wall time and work counts. |
| Crystal optional passes | Per-pass wall/CPU time, transform/clone/transaction overhead, analysis time, invalidation/recompute cost, work budget use, and cache hit/miss causes. |
| Backend | LLVM codegen time, LLVM optimization wall time, summed worker CPU, critical-path wall time, and object/link time. A moved or zero-valued timing bucket is not removed work. |
| Output | Executable/object size, IR metrics for diagnosis, runtime distribution on controlled workloads, and peak/retained memory where observable. |
| Editor | LSP query/edit latency and cancellation/freshness behavior; do not attribute LLVM work to an editor response that should not require it. |
| Compatibility | Differential outcome, diagnostic agreement, and the exact target, corpus, standard library, and artifact metadata. |

Establish a cold baseline after the relevant full mandatory pipeline exists. Run matched enabled/disabled ablations per candidate and account for added analysis, invalidation, codegen, and runtime costs. Compare serial and parallel modes without confusing summed CPU with wall time. No numeric promotion threshold is set until the pinned corpus, target, workload, and measurement noise are declared. A pass is not promoted on fewer LLVM instructions if end-to-end compile time, runtime, memory, correctness, or editor behavior regresses.

## Admitted, rejected, guard-only, and open

**Admitted:** Mandatory lowering of a private `Int32 | Bool` local and its exact tag tests within the scalar C library scope above.

**Rejected shortcuts:** Treating IR size as the objective; running Crystal-specific specialization without comparison to existing upstream specialization; using unknown facts as legality proof; adding LLVM poison/fast-math promises without proof; deleting work before compile-time macro, diagnostic, identity, and effect obligations complete; or reporting a moved timing bucket as a reduction.

**Guard-only:** Exact union-tag folding, local field forwarding, redundant local store elimination and scalar replacement have internal opt-in paths. Default promotion requires their semantic, layout/ABI, invalidation and matched-measurement checks.

**Open inputs:** Target triples/data layouts, LLVM/backend artifact, runtime/collector artifacts, pass corpus/workload, compile and optimization budgets, extension inventory, and numeric performance promotion rules. Cross-compiler private Crystal binary interoperability remains separate from supported platform C/FFI contracts.

## References to adjacent contracts

[Frontier SDD](FRONTIER_SDD.md) gives product goals, admitted status, and staged entry gates.

[Frontend and Project Snapshot SDD](FRONTEND_SDD.md) owns source snapshots, project closure, and LSP lifecycle.

[Semantic Kernel SDD](SEMANTIC_SDD.md) owns identities, demand solving, specialization keys, and macro event ordering.

[Layout and ABI Facts SDD](LAYOUT_ABI_SDD.md) owns target/profile-specific layout and call-transition facts.

[Effects, Escape, and Hybrid Memory SDD](MEMORY_SDD.md) owns effect, observability, tracing, ownership, and reclamation evidence.
