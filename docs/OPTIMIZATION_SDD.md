# Crystal-Specific Optimization and Pass Pipeline SDD

**Status:** PROPOSED. No optimization capability or performance improvement is admitted by this document.
**Current frontier:** Establishing the tagged-union lowering baseline for the first optional pass.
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

The union-test row is a narrow candidate drawn from legacy source shape: the legacy peephole pass folds direct constant-boolean branches but does not handle union MIR operations. Legacy backend lowering chooses different tagged, raw-reference, and nullable-specialized paths for union queries; a raw variant type ID is not by itself proof of runtime encoding. No backend encoding or benefit has been verified here. ([legacy peephole](../../adamas/src/compiler/mir/optimizations.cr#L1816), [union type-id lowering](../../adamas/src/compiler/mir/llvm_backend.cr#L26345), [union test lowering](../../adamas/src/compiler/mir/llvm_backend.cr#L26487))

## First future optimization slice

After mandatory semantic lowering and ABI facts exist, test one optional exact-producer `UnionIs` simplification with a hard no-op fallback. Do not alter allocation policy, ownership, layout, public ABI, or macro scheduling in this slice. First establish that the IR pattern is semantically exact and the selected representation emits a check/branch it can remove; if no such case exists, reject or reshape the candidate rather than force a transformation.

Compare pass enabled versus disabled on the same pinned source snapshot, fixed LLVM pass pipeline/options, target CPU/features, compiler/runtime/linker/debug artifacts and settings, and cache state. Any reduced LLVM pipeline is a separate experiment arm, not part of the initial Crystal-pass attribution. Require equal diagnostics and program-observable results across valid cases, and explicit no-change/skip behavior on dynamic or unknown cases. Record optimized IR only as explanatory evidence. Do not treat fewer nodes or branches as success without stage timings and downstream measurements.

### Native baseline and entry gate

The v1 HIR and MIR analyses and passes are migration candidates, including
escape and taint analysis, local CSE, copy propagation, peepholes, and DCE.
Escape-guided placement follows the [memory and effects contract](MEMORY_SDD.md).
On the v2 baseline `a31cbe0`, the
[scalar backend](../src/adamas_v2/native/llvm_scalar_backend.cr) runs LLVM
`verify` in debug and `default<O2>,verify` in release. The
[scalar IR](../src/adamas_v2/native/scalar_ir.cr) lacks a tagged-union value.
Use a private `Int32 | Bool` value for the first lowering exercise. Its
representation facts belong to the [Layout and ABI Facts SDD](LAYOUT_ABI_SDD.md).

The [baseline spec](../spec/native/union_tag_baseline_spec.cr) checks two
sources on Apple arm64. Pinned Crystal 1.21.1 runs each and prints `11`,
which accounts for a matching and a nonmatching variant. With the `.adm`
profile enabled, both debug and release refuse without publishing artifacts.
The [explicit cast](../spec/native/fixtures/union_tag_baseline/exact.adm)
stops at the parser's predicate receiver check. The
[merged value](../spec/native/fixtures/union_tag_baseline/merged.adm) passes
the frontend and stops at native signature admission.

Crystal's single-module pre-optimization LLVM IR for the explicit cast
contains a tag equality check in each predicate. The merged fixture emits a
tag check on a union passed from a function that can return either variant.
Both fixtures' predicate definitions disappear when that Crystal IR is
replayed through LLVM 22.1.8 `default<O2>,verify`. Use this observation to
choose the measurement points when the equivalent path runs in Adamas.

1. Admit the two measured source shapes and lower the tagged value and
   its exact type test using complete internal layout facts for the pinned
   target. Exercise both outcomes through the native entrypoint. Keep this
   lowering usable with no optional passes.
2. Inspect the lowered v2 IR. Require a removable test of an exact wrap and
   a merged control whose result still depends on its tag. Check that
   successful, effectful, and trapping operands retain their evaluation
   behavior. A merge, reload, or missing representation fact makes the fold
   inapplicable.
3. Compare pass on and off with the same release LLVM pipeline. Record
   correctness, transformation and skip outcomes, and the costs defined
   below. Use those results to decide whether to retain the pass.

Run `python3 -B scripts/test.py -- spec/native/union_tag_baseline_spec.cr`
with the pinned oracle and the host's declared native toolchain manifest.
Refresh the refusal expectations when the relevant parser or lowerer admits
the fixture. Refresh the IR observations when the compiler or LLVM pin changes.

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

**Admitted:** No optimizer or compiler capability beyond the scaffold. The contracts here are proposed.

**Rejected shortcuts:** Treating IR size as the objective; running Crystal-specific specialization without comparison to existing upstream specialization; using unknown facts as legality proof; adding LLVM poison/fast-math promises without proof; deleting work before compile-time macro, diagnostic, identity, and effect obligations complete; or reporting a moved timing bucket as a reduction.

**Guard-only:** Exact union-tag/control-flow simplification and all other Crystal-specific passes until their semantic, layout/ABI, invalidation, and matched-measurement falsifiers pass.

**Open inputs:** Target triples/data layouts, LLVM/backend artifact, runtime/collector artifacts, pass corpus/workload, compile and optimization budgets, extension inventory, and numeric performance promotion rules. Cross-compiler private Crystal binary interoperability remains separate from supported platform C/FFI contracts.

## References to adjacent contracts

[Frontier SDD](FRONTIER_SDD.md) gives product goals, admitted status, and staged entry gates.

[Frontend and Project Snapshot SDD](FRONTEND_SDD.md) owns source snapshots, project closure, and LSP lifecycle.

[Semantic Kernel SDD](SEMANTIC_SDD.md) owns identities, demand solving, specialization keys, and macro event ordering.

[Layout and ABI Facts SDD](LAYOUT_ABI_SDD.md) owns target/profile-specific layout and call-transition facts.

[Effects, Escape, and Hybrid Memory SDD](MEMORY_SDD.md) owns effect, observability, tracing, ownership, and reclamation evidence.
