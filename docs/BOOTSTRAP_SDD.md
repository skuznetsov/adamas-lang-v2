# Self-Hosting Bootstrap SDD

**Status:** PROPOSED. No parser, compiler, or bootstrap stage is admitted. The only implemented compiler foundation is the bounded source-revision/span/node-owner slice recorded in the [evidence packet](../.landmark/evidence/source-foundation.json).
**Goal:** Preserve full Crystal 1.21.1 language and standard-library compatibility, then compile Adamas v2 with the official Crystal compiler and successively with Adamas v2 itself: `S0 → S1 → S2 → S3`.
**Compatibility pin:** Official Crystal 1.21.1 and its standard library at upstream commit [`73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef`](https://github.com/crystal-lang/crystal/tree/73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef). Extensions remain additive and opt-in; the compatibility baseline runs with them disabled.
**Parent frontier:** [Compiler + LSP Frontier SDD](FRONTIER_SDD.md).

## Current boundary

The v2 repository contains the five source/spec paths for copied immutable source revisions, UTF-8-validity tracking, revision-owned byte spans, and arena-owned node references with equality/hash and owner/bounds validation. Their admitted scope is limited to the [source-foundation packet](../.landmark/evidence/source-foundation.json) and [first-slice record](FIRST_SLICE_PLAN.md). There is no parser, resolver, code generator, compiler CLI, runtime, or stage artifact yet. The other design contracts remain proposed: [frontend](FRONTEND_SDD.md), [semantic kernel](SEMANTIC_SDD.md), [layout/ABI](LAYOUT_ABI_SDD.md), [hybrid memory](MEMORY_SDD.md), and [optimization](OPTIMIZATION_SDD.md).

The foundation was checked with a Crystal 1.21.0 development-host compiler; that binary and its stdlib are not the stage-zero oracle. Do not start a compatibility differential or call any stage self-hosted until the pinned 1.21.1 source, stdlib, executable artifact, and one executable target profile are verified together.

## Stage vocabulary and invariant inputs

| Name | Producer | Meaning |
|---|---|---|
| `S0` | Unmodified upstream Crystal 1.21.1 built from the official source pin above, with recorded seed/build provenance | Bootstrap compiler and external behavioral oracle. It is not part of v2 and must not be silently replaced by an installed development compiler. A local source build is not a publisher-signed binary artifact. |
| `S1` | `S0` compiles the frozen v2 compiler source closure | First Adamas v2 compiler artifact. |
| `S2` | `S1` compiles that same closure | First compiler-produced successor. |
| `S3` | `S2` compiles that same closure | Bounded three-generation bootstrap result. `S3` also compiles the same closure once as a bounded self-compilation check producing `S4`; this does not extend the requested stage chain. |

Freeze one `BootstrapManifest` before building `S1`. It names the exact ordered v2 compiler roots and their bytes, the complete pinned stdlib tree and resolution paths, generated and macro-expanded inputs, extension flags, compiler options, captured macro/environment effects, runtime and build dependencies, and the target/toolchain profile. It records host and code target separately, including target triple, CPU/features, data layout, SDK/sysroot, LLVM/backend, linker, runtime/collector, and any ABI-relevant flags. The initial chain uses one runnable host/target profile; another target needs its own chain and evidence.

`S1`, `S2`, `S3`, and the `S4` check consume the identical compiler source manifest, stdlib manifest, ordered roots/require closure, feature mode, target profile, and options. Only the recorded parent compiler artifact changes (`S0`, `S1`, `S2`, then `S3`). A source, stdlib, generated-input, target, or option change invalidates all later artifacts: restart at `S0` and rebuild the chain. Never mix a stale stage executable with a newer source closure. Keep each artifact in a separate output directory and bind its digest and test results to the manifest and parent digest.

The compiler source used for `S1` must parse and compile under official Crystal 1.21.1 syntax and libraries. It cannot rely on a future Adamas-only syntax extension unless a separate stage-zero-readable bootstrap surface is specified and tested. The stdlib manifest is the pinned upstream source; extension overlays, if later added, are separately versioned inputs and cannot replace or silently modify the base library.

```text
StageBuildRecord {
  stage, parentCompilerDigest, compilerSourceManifest,
  stdlibManifest, orderedInputClosure, effectCaptureState,
  hostProfile, targetProfile, options, toolchainArtifacts,
  outputArtifactDigest, reproducibilityState, testEvidence
}
```

This is a proposed evidence record, not an implemented API. Hashes identify content but do not establish behavioral equivalence. Uncaptured macro/external effects remain visible in the record as non-reproducible or unknown; source equality alone cannot promote a byte-reproducibility claim.

## Required stage gate

Before a stage may produce its successor, its executable must pass the same pinned, extension-off gate on the same manifest and target:

| Required check | Falsifier |
|---|---|
| Build the complete compiler source closure and required runtime/support inputs to the next artifact. `S3` must complete the same build for its bounded self-compilation check. | Missing source, unresolved compiler dependency, compiler crash, or a stage that accepts only a small compiler subset. |
| Compile and execute a meaningful independent Crystal corpus and end-to-end programs using the pinned stdlib. Check exit status, stdout/stderr, produced files and other specified side effects. Control environment, inputs, seeds, and schedules where behavior is nondeterministic. | A valid upstream-accepted program fails, output or side effects differ from the pinned oracle, or a code path only works when the host's Crystal executable is present. |
| Run an explicitly enumerated compatibility corpus and applicable upstream compiler/stdlib suites; report target-specific skips. Cover macros, generics, unions, overloads, errors, stdlib use, and supported platform C/FFI behavior as each boundary exists. Candidate results must pass through an explicit adapter or CLI that invokes Adamas parsing/compilation, using portable case inputs and assertions over the normalized observable contract. | Changed accepted/rejected status or observable behavior, unexplained diagnostics, or a claimed full compatibility result based only on the compiler's own source compiling. |
| Run each stage compiler on invalid-syntax, type-error, missing-input, and other diagnostic fixtures; verify rejection and compare normalized error class and source range with `S0`, retaining meaningful error text and phase. Invalid fixtures are compile-time checks and are never executed as generated programs. | A stage silently accepts an invalid program, loses the primary diagnostic, or disagrees with the pinned oracle outside an explicitly reviewed presentation-only normalization. |
| Run the compiler's own foundation and boundary tests through that stage. Keep same-slot/foreign-owner and stale-revision guards; once layout exists, include imported generic 8→16 refresh, tuple/carrier, union, and call-boundary checks. | A foreign node resolves in the current arena, a dependent fact stays stale, or field/call/storage facts mix layout revisions. Tests not yet implemented are a gate to add before stage admission, not a green result. |

The external harness may invoke `S0` to establish the oracle or to create `S1`, and may invoke each named stage as a test subject. Upstream parser/compiler code belongs in test-oracle tooling only; an Adamas stage must perform its own parsing, semantic analysis, and compilation. It cannot delegate those jobs to `S0`, another Crystal executable, or a wrapped upstream compiler. Explicitly pinned LLVM, assembler, linker, and native runtime tools are permitted stage dependencies and are recorded in the manifest; they are not Crystal-language frontends. Test delegation dynamically: put a seeded logging wrapper ahead of the oracle on `PATH` as a positive control and require the harness to detect it, then run the actual stage with the upstream executable removed or poisoned from `PATH` while pinned backend tools remain available. Also monitor child-process creation against an allowed-executable manifest of paths and identities so an absolute-path invocation is detectable; include a control that attempts that path to verify the monitor. Audit the complete Adamas product source and link-dependency closure for imported or linked upstream Crystal frontends, and validate the stage in an environment isolated from external compiler services, network, and IPC using platform-specific controls whose coverage is recorded. If that isolation is unavailable, report an evidence gap rather than a pass. These checks bound inspected dependencies and observed process/service paths; they do not prove absence of every covert channel, and source grep alone is insufficient.

Some upstream compiler specs directly import Crystal parser, AST, or program internals. Executing those specs unchanged against a candidate does not test Adamas and cannot count as candidate compatibility. Use the original specs with `S0` only to produce oracle fixtures; exercise the candidate through the Adamas adapter/CLI with the same portable source inputs and compare normalized observable behavior. List unported or nonportable cases as coverage gaps. The goal is language and stdlib compatibility, not compatibility with Crystal compiler-internal APIs.

`S3 → S4` is a bounded self-compilation capability probe: it checks whether `S3` can compile the entire frozen compiler source closure once. It is not another required bootstrap generation, an equal-artifact-hash condition, or a requirement for an infinite chain. Failure means the S3 compiler has not demonstrated this self-compile boundary. Passing this probe or observing stage agreement is limited evidence: all generations share source, so a common bug can reproduce identically. Triple-stage agreement is not a full correctness proof or a defense against trusting-the-compiler problems.

## Compatibility versus bootstrap evidence

The product goal is full Crystal 1.21.1 language and stdlib compatibility, with additive opt-in extensions. The compiler source closure is only the set of inputs needed to build this compiler; it is not the entire compatibility surface. A source tree that self-compiles proves neither broad program correctness nor all stdlib behavior. A selected corpus is a falsifier set and coverage report, never proof of all programs.

Run every applicable upstream compiler and stdlib suite for the selected target, plus separately enumerated Adamas unit and e2e cases. Differentially compare `S0`, `S1`, `S2`, and `S3` on the same controlled inputs. Keep parsing, type/macro behavior, diagnostics, runtime behavior, and ABI checks separate so a passing compile is not mistaken for passing execution. Compatibility corpus gaps and target-specific skips remain visible. Platform coverage beyond the initial target is a separate matrix.

Extensions are disabled for the base differential. Test an extension in its own gated mode, including unchanged upstream programs with the mode off and compatibility behavior when enabled. Do not use a bootstrap chain built with extensions to claim the extension preserves the base language.

## Artifact determinism and behavioral equivalence

These are different claims:

- **Artifact reproducibility** means identical build inputs, including the same parent executable, produce identical artifact bytes. Claim it only when timestamps, paths, compiler/linker behavior, macro effects, and all relevant inputs are captured or normalized by a justified reproducible-build contract. Cross-generation artifacts are not expected to have identical hashes merely because they compile the same sources.
- **Behavioral equivalence** means the stage executables compile and run the covered programs with equivalent acceptance, diagnostics, outputs, and specified side effects under controlled inputs. It is checked across stages and against `S0`; it does not require identical IR, machine code, addresses, cache IDs, or binary hashes.

When an effect cannot be captured, preserve language behavior for that run but mark reproducibility/cache status unknown or non-reproducible. Do not fabricate a deterministic comparison by omitting the effect. For randomized, time-dependent, or concurrent fixtures, compare only under controlled seeds/schedules or assert the documented invariant rather than requiring identical incidental output.

## Ordered implementation frontiers

1. **Pin the oracle and target.** Verify the official source/stdlib revision and obtain an executable built from that source; record artifact hash, version, target, toolchain/runtime and source paths. The currently recorded 1.21.0 development-host compiler does not pass this gate. Resolve a native runnable bootstrap profile and a compatibility corpus manifest before invoking a stage.
2. **Complete source ingestion and parser.** Keep the admitted source owner/span foundation. Implement the full-file lossless/contextual lexer and parser, diagnostics/recovery, and pinned-source differential before incremental reuse. This is the immediate v2 implementation frontier in [FRONTEND_SDD.md](FRONTEND_SDD.md); no stage may treat the parser proposal as implemented.
3. **Complete semantic and stdlib closure.** Implement and falsify declaration inventory, type/name/call resolution, inference, macro event ordering, and dependency capture from [SEMANTIC_SDD.md](SEMANTIC_SDD.md). Validate the full pinned stdlib source closure and errors; partial LSP answers do not satisfy compiler inputs.
4. **Complete one target's layout, ABI, backend, and conservative runtime.** Implement the context-specific facts in [LAYOUT_ABI_SDD.md](LAYOUT_ABI_SDD.md), and enough compatible runtime/GC/FFI behavior from [MEMORY_SDD.md](MEMORY_SDD.md) to pass the gate. Advanced hybrid placement/reclamation policies and optional optimizations are not prerequisites if a conservative, compatible baseline passes every relevant observable contract. Optional passes from [OPTIMIZATION_SDD.md](OPTIMIZATION_SDD.md) may be disabled; mandatory semantic lowering may not be skipped.
5. **Run the frozen chain.** Capture the complete manifest and budget, build `S1`, run its full gate, then use only `S1` to build `S2`; run its gate, then use only `S2` to build `S3`; run its gate and the bounded `S3 → S4` self-compilation probe. Stop at the first divergence. A fix to compiler sources restarts from `S0`.

The foundation and the other six subsystem/design documents define contracts and dependencies; they do not themselves satisfy any of these implementation gates. The [First Slice Plan](FIRST_SLICE_PLAN.md) records the only current implementation evidence. No stage command, binary, or success result is admitted by this SDD.

## Resource limits, stop rules, and unresolved local inputs

Before each build/test run record wall-time cap, memory cap, worker count, output/disk cap, cache state, and exact command. For the first run, choose explicit conservative caps from the available host capacity and report that basis; once measurements exist, revise caps only with observed peak/time and a stated justification. Sampled RSS threshold monitoring is a guard whose coverage depends on its sampling interval and mechanism, not proof of instantaneous peak RSS. If an exact peak measure is unavailable, record it as unknown while retaining the declared stop limits. A budget exit is `BudgetExceeded`, not success or proof of a compiler defect. Preserve the failure artifact/log, identify whether the signal is timeout, memory, toolchain, source drift, or semantic mismatch, and change a cap only when evidence justifies that change. Do not retry indefinitely with larger limits.

Stop the chain on any source/stdlib/target/options mismatch, unavailable pinned oracle, stage delegation to a Crystal executable, unexpected diagnostic or observable-output change, missing full-source build, foreign-owner/layout falsifier, or budget cap. Do not continue to the next generation or weaken the corpus to make a stage green. Preserve the last passing stage separately; it is not a later-stage pass.

Resolve locally before executable bootstrap: (a) the exact S0 binary and build provenance for the pinned source, (b) initial native target/runtime/LLVM/linker/SDK profile, (c) compiler and stdlib manifest-generation rules including macro effects, (d) enumerated upstream and Adamas test suites plus any target-specific skips, (e) diagnostic normalization policy that preserves class and range, and (f) numeric resource caps from target measurements. The compatibility goal and extension-off baseline are fixed; these are execution inputs, not questions about product scope.

## Falsifiers and claim ceiling

- Rebuild a stage from a changed compiler or stdlib digest without restarting at `S0`; any old artifact admitted is a manifest failure.
- Remove the pinned upstream executable from the stage's runtime `PATH`; if stage compilation delegates to it or stops working, self-hosting is false.
- Compare a stage that compiles its own source but fails an independent valid/invalid corpus; self-source acceptance is insufficient.
- Hold sources constant while perturbing the parent compiler; a changed diagnostic, result, or side effect outside the declared contract falsifies behavioral equivalence even if all later stages repeat it.
- Require `S3` to build the complete closure for `S4`; if only a source subset compiles, the requested self-compile boundary remains open.
- If binary hashes differ, first check whether artifact reproducibility was actually claimed and whether the manifest captured every input. Do not convert a hash mismatch alone into a semantic failure or a success claim.

Even a passing S0→S3 chain establishes evidence only for the pinned source/stdlib, exact manifest, target, and executed corpus. It does not prove every Crystal program, every platform, or full stdlib compatibility by itself. Keep the full compatibility goal intact and report remaining coverage gaps; do not relabel triple-bootstrap agreement as universal language proof or byte-level fixed point.
