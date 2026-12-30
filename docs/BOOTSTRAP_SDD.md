# Self-Hosting Bootstrap SDD

**Status:** PROPOSED. No Adamas compiler stage (`S1`, `S2`, or `S3`) or bootstrap chain is admitted. The source foundation, bounded lexer/parser (including verified plain-string/top-level-require syntax, syntax-only nominal declarations, a one-unit nominal inventory/query slice, and a verified parser ownership extraction), manifested `S0` oracle, and bounded native scalar/control-flow slices have separate evidence scopes; none constitutes a full compiler stage ([source-unit evidence](../.landmark/evidence/source-unit.json), [nominal syntax evidence](../.landmark/evidence/nominal-declarations.json), [nominal index evidence](../.landmark/evidence/nominal-index.json), [parser-modularity evidence](../.landmark/evidence/parser-modularity.json)).

**Scope.** This document retains the original `S0 → S1 → S2 → S3` protocol
for a frozen Crystal-readable compiler and its pinned library. The product
goal is [successive replacement with Adamas compiler source](ADAMAS_LANGUAGE_DESIGN_SDD.md#bootstrap-by-successive-replacement).
That path has a separate bridge, input manifest and `A1 → A2 → A3` chain.
It requires no completed S ladder. Neither path has an admitted stage beyond
the pinned upstream oracle. All stage names and gates below refer to the
Crystal track.

**Compatibility pin:** Official Crystal 1.21.1 and its standard library at upstream commit [`73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef`](https://github.com/crystal-lang/crystal/tree/73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef). The Crystal differential runs with Adamas extensions disabled.
**Parent frontier:** [Compiler + LSP Frontier SDD](FRONTIER_SDD.md).

## Current boundary

The repository has bounded parser/source-ownership, Project HIR, and native slices, including selected `Int32`/`Bool` execution, checked arithmetic, and a limited forall path. Their subsystem SDDs define the admitted scopes; they do not amount to a general semantic resolver, full Crystal runtime/code generator, or Adamas-produced stage. The parser census of the captured source graph below is parse-only; it does not establish source closure or invoke ProductCompiler or NativeSlice. No Adamas-produced `S1`, `S2`, or `S3` exists. See the [frontend](FRONTEND_SDD.md), [semantic kernel](SEMANTIC_SDD.md), and [native scalar evidence](../.landmark/evidence/native-slice.json) for their separate boundaries.

The pinned Crystal 1.21.1 source and stdlib were built locally as `S0`; compiler identity and provenance are indexed in the [oracle packet](../.landmark/evidence/oracle-slice.json). The native slice also records one manifested macOS arm64 target profile ([manifest](../tools/native/toolchain-manifest.json)). These observations establish an available oracle/profile for bounded differentials, not an Adamas stage, publisher-signed toolchain, full platform closure, or bootstrap result. Refresh those identities before starting a stage build.

<a id="current-parser-capture-2026-10-24"></a>
<a id="current-parser-capture-2026-10-25"></a>
<a id="current-parser-capture-2026-10-26"></a>
<a id="current-parser-capture-2026-10-27"></a>
<a id="current-parser-capture-2026-11-06"></a>
<a id="current-parser-capture-2026-11-07"></a>
<a id="current-parser-capture-2026-11-08"></a>
### Current parser capture, 2026-11-08

The current parser-only grammar boundary is documented in the
[compositional grammar contract](COMPOSITIONAL_GRAMMAR_SDD.md).

The canonical parse-only capture is `Stable`, with closure `Rejected` and
readiness `NotReady`: 315 selected units (288 repository source units, 1 CLI
entry source unit, and 26 pinned stdlib), with 304 `Complete`, 11
`Unsupported`, and zero `Rejected`. All 301 previously `Complete` units remain
`Complete`; two existing units advanced to `Complete`, and one existing source
unit was newly captured. The first remaining diagnostic is pinned
`src/json/builder.cr` line 436, column 53, bytes `[10111, 10112)`: the bare `&`
in `self.build` remains `Unsupported` ([capture output](</opt/mldata_ssd/adamas-v2/populated-typed-hash-20261108-01/final-01/capture/logs/stdout.raw>),
SHA-256 `00235d01a8c9de1322f9d5551f79975c593fb4a062e19c2fa6ad43fe4373c714`).
The capture did not invoke `ProductCompiler` or `NativeSlice`; no `S1`, `S2`, or
`S3` stage was admitted.

The focused populated-hash gate passed 54 examples with zero failures, errors,
or pending; the updated compatibility spec passed the pinned formatter check.
The unfiltered suite-only final-02 run on the recorded working tree passed
4,897 examples with zero failures, errors, or pending (natural exit 0; [raw
suite output](</opt/mldata_ssd/adamas-v2/populated-typed-hash-20261108-01/final-02/suite/logs/stdout.raw>),
SHA-256 `4c2e874e5b601bec3633f8964dd981439d95ba3739ad33c36692e5472f38f95b`).
It reused the final-01 capture; the only post-capture source-map change was the
repaired compatibility spec, so production and captured source bytes match.

Separately, a development CLI built by pinned S0 from frozen Adamas commit
`3c06569` ran the profile-enabled self-source CLI and naturally refused during
Discovery at fixed depth/unit/edge limits ([raw CLI output](</opt/mldata_ssd/adamas-v2/populated-typed-hash-20261108-01/bootstrap-cli-probe/logs/profile-compile-realpath.stdout.raw>),
SHA-256 `46c911cf32085a0b33e9dd9456efad4ff2eb82269c824dee10fa37e6fbab239f`).
That probe entered no native phase and admitted no S1, S2, or S3; it records the
old pinned CLI baseline, not this working-tree parser change.

## Stage vocabulary and invariant inputs

| Name | Producer | Meaning |
|---|---|---|
| `S0` | Unmodified upstream Crystal 1.21.1 built from the official source pin above, with recorded seed/build provenance | Bootstrap compiler and external behavioral oracle. It is not part of v2 and must not be silently replaced by an installed development compiler. A local source build is not a publisher-signed binary artifact. |
| `S1` | `S0` compiles the frozen v2 compiler source closure | First Adamas v2 compiler artifact. |
| `S2` | `S1` compiles that same closure | First compiler-produced successor. |
| `S3` | `S2` compiles that same closure | Bounded three-generation bootstrap result. A separate optional `S3 → S4` self-compilation probe may follow; it is not a required generation and does not extend the chain. |

Freeze one `BootstrapManifest` before building `S1`. It names the exact ordered v2 compiler roots and their bytes, the complete pinned stdlib tree and resolution paths, generated and macro-expanded inputs, extension flags, compiler options, captured macro/environment effects, runtime and build dependencies, and the target/toolchain profile. It records host and code target separately, including target triple, CPU/features, data layout, SDK/sysroot, LLVM/backend, linker, runtime/collector, and any ABI-relevant flags. The initial chain uses one runnable host/target profile; another target needs its own chain and evidence.

`S1`, `S2`, and `S3` consume the identical compiler source manifest, stdlib manifest, ordered roots/require closure, feature mode, target profile, and options. If run, the separate optional `S3 → S4` probe uses those same inputs. Only the recorded parent compiler artifact changes (`S0`, `S1`, `S2`, then `S3`). A source, stdlib, generated-input, target, or option change invalidates all later artifacts: restart at `S0` and rebuild the chain. Never mix a stale stage executable with a newer source closure. Keep each artifact in a separate output directory and bind its digest and test results to the manifest and parent digest.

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
| Build the complete compiler source closure and required runtime/support inputs for each required successor through `S3`. The same complete build is required from `S3` only when the separate optional `S3 → S4` self-compilation probe is claimed. | Missing source, unresolved compiler dependency, compiler crash, or a stage that accepts only a small compiler subset; for an optional `S3 → S4` claim, failure to build the complete closure. |
| Compile and execute a meaningful independent Crystal corpus and end-to-end programs using the pinned stdlib. Check exit status, stdout/stderr, produced files and other specified side effects. Control environment, inputs, seeds, and schedules where behavior is nondeterministic. | A valid upstream-accepted program fails, output or side effects differ from the pinned oracle, or a code path only works when the host's Crystal executable is present. |
| Run an explicitly enumerated compatibility corpus and applicable upstream compiler/stdlib suites; report target-specific skips. Cover macros, generics, unions, overloads, errors, stdlib use, and supported platform C/FFI behavior as each boundary exists. Candidate results must pass through an explicit adapter or CLI that invokes Adamas parsing/compilation, using portable case inputs and assertions over the normalized observable contract. | Changed accepted/rejected status or observable behavior, unexplained diagnostics, or a claimed full compatibility result based only on the compiler's own source compiling. |
| Run each stage compiler on invalid-syntax, type-error, missing-input, and other diagnostic fixtures; verify rejection and compare normalized error class and source range with `S0`, retaining meaningful error text and phase. Invalid fixtures are compile-time checks and are never executed as generated programs. | A stage silently accepts an invalid program, loses the primary diagnostic, or disagrees with the pinned oracle outside an explicitly reviewed presentation-only normalization. |
| Run the compiler's own foundation and boundary tests through that stage. Keep same-slot/foreign-owner and stale-revision guards; once layout exists, include imported generic 8→16 refresh, tuple/carrier, union, and call-boundary checks. | A foreign node resolves in the current arena, a dependent fact stays stale, or field/call/storage facts mix layout revisions. Tests not yet implemented are a gate to add before stage admission, not a green result. |

The external harness may invoke `S0` to establish the oracle or to create `S1`, and may invoke each named stage as a test subject. Upstream parser/compiler code belongs in test-oracle tooling only; an Adamas stage must perform its own parsing, semantic analysis, and compilation. It cannot delegate those jobs to `S0`, another Crystal executable, or a wrapped upstream compiler. Explicitly pinned LLVM, assembler, linker, and native runtime tools are permitted stage dependencies and are recorded in the manifest; they are not Crystal-language frontends. Test delegation dynamically: put a seeded logging wrapper ahead of the oracle on `PATH` as a positive control and require the harness to detect it, then run the actual stage with the upstream executable removed or poisoned from `PATH` while pinned backend tools remain available. Also monitor child-process creation against an allowed-executable manifest of paths and identities so an absolute-path invocation is detectable; include a control that attempts that path to verify the monitor. Audit the complete Adamas product source and link-dependency closure for imported or linked upstream Crystal frontends, and validate the stage in an environment isolated from external compiler services, network, and IPC using platform-specific controls whose coverage is recorded. If that isolation is unavailable, report an evidence gap rather than a pass. These checks bound inspected dependencies and observed process/service paths; they do not prove absence of every covert channel, and source grep alone is insufficient.

Some upstream compiler specs directly import Crystal parser, AST, or program internals. Executing those specs unchanged against a candidate does not test Adamas and cannot count as candidate compatibility. Use the original specs with `S0` only to produce oracle fixtures; exercise the candidate through the Adamas adapter/CLI with the same portable source inputs and compare normalized observable behavior. List unported or nonportable cases as coverage gaps. The goal is language and stdlib compatibility, not compatibility with Crystal compiler-internal APIs.

`S3 → S4` is a bounded self-compilation capability probe: it checks whether `S3` can compile the entire frozen compiler source closure once. It is not another required bootstrap generation, an equal-artifact-hash condition, or a requirement for an infinite chain. Failure means the S3 compiler has not demonstrated this self-compile boundary. Passing this probe or observing stage agreement is limited evidence: all generations share source, so a common bug can reproduce identically. Triple-stage agreement is not a full correctness proof or a defense against trusting-the-compiler problems.

## Compatibility versus bootstrap evidence

The Crystal profile commits to the enumerated inputs and behaviors admitted for each release. The compiler source closure is only the set of inputs needed to build this compiler; it is not the entire compatibility surface. A source tree that self-compiles proves neither broad program correctness nor all stdlib behavior. A selected corpus is a falsifier set and coverage report, never proof of all programs.

Run every applicable upstream compiler and stdlib suite for the selected target, plus separately enumerated Adamas unit and e2e cases. Differentially compare `S0`, `S1`, `S2`, and `S3` on the same controlled inputs. Keep parsing, type/macro behavior, diagnostics, runtime behavior, and ABI checks separate so a passing compile is not mistaken for passing execution. Compatibility corpus gaps and target-specific skips remain visible. Platform coverage beyond the initial target is a separate matrix.

Extensions are disabled for the base differential. Test an extension in its own gated mode, including unchanged upstream programs with the mode off and compatibility behavior when enabled. Do not use a bootstrap chain built with extensions to claim the extension preserves the base language.

## Artifact determinism and behavioral equivalence

These are different claims:

- **Artifact reproducibility** means identical build inputs, including the same parent executable, produce identical artifact bytes. Claim it only when timestamps, paths, compiler/linker behavior, macro effects, and all relevant inputs are captured or normalized by a justified reproducible-build contract. Cross-generation artifacts are not expected to have identical hashes merely because they compile the same sources.
- **Behavioral equivalence** means the stage executables compile and run the covered programs with equivalent acceptance, diagnostics, outputs, and specified side effects under controlled inputs. It is checked across stages and against `S0`; it does not require identical IR, machine code, addresses, cache IDs, or binary hashes.

When an effect cannot be captured, preserve language behavior for that run but mark reproducibility/cache status unknown or non-reproducible. Do not fabricate a deterministic comparison by omitting the effect. For randomized, time-dependent, or concurrent fixtures, compare only under controlled seeds/schedules or assert the documented invariant rather than requiring identical incidental output.

## Ordered implementation frontiers

1. **Pin the oracle and target.** The repository has a locally built Crystal 1.21.1 `S0` and one manifested native profile; refresh their source/compiler/tool identities and record the complete intended bootstrap environment. Freeze the compatibility corpus and `BootstrapManifest` before invoking a stage. A local source build is not a publisher-signed binary artifact.
2. **Complete source ingestion and parser.** Keep the admitted source owner/span foundation and bounded lexer/parser slices, including the verified source-unit increment ([evidence](../.landmark/evidence/source-unit.json)). Extend them to the full-file lossless/contextual lexer and parser, diagnostics/recovery, and pinned-source differential before incremental reuse. The current parser is only the enumerated subset in [FRONTIER_SDD.md](FRONTIER_SDD.md); it does not satisfy full source ingestion or permit a stage build.
3. **Complete semantic and stdlib closure.** Implement and falsify declaration inventory, type/name/call resolution, inference, macro event ordering, and dependency capture from [SEMANTIC_SDD.md](SEMANTIC_SDD.md). Validate the full pinned stdlib source closure and errors; partial LSP answers do not satisfy compiler inputs.
4. **Complete one target's layout, ABI, backend, and conservative runtime.** Implement the context-specific facts in [LAYOUT_ABI_SDD.md](LAYOUT_ABI_SDD.md), and enough compatible runtime/GC/FFI behavior from [MEMORY_SDD.md](MEMORY_SDD.md) to pass the gate. Advanced hybrid placement/reclamation policies and optional optimizations are not prerequisites if a conservative, compatible baseline passes every relevant observable contract. Optional passes from [OPTIMIZATION_SDD.md](OPTIMIZATION_SDD.md) may be disabled; mandatory semantic lowering may not be skipped.
5. **Run the frozen chain.** Capture the complete manifest and budget, build `S1`, run its full gate, then use only `S1` to build `S2`; run its gate, then use only `S2` to build `S3` and run its gate. A separate optional `S3 → S4` self-compilation probe may follow, outside the three-generation chain. Stop at the first divergence. A fix to compiler sources restarts from `S0`.

The foundation, lexer/parser/native slice packets, and the other subsystem/design documents define bounded evidence or contracts; they do not satisfy the full-compiler implementation gates. The [First Slice Plan](FIRST_SLICE_PLAN.md) records the original source foundation. No `S1`, `S2`, or `S3` build command, Adamas-produced stage binary, or bootstrap success result is admitted by this SDD.

### Local product entry and pinned dependency controls

The [bounded bootstrap frontier spec](../spec/compiler/bootstrap_frontier_spec.cr)
runs the checked-in CLI entry through `ProductCompiler` with the CLI's
local discovery limits and extensions disabled. The entry parses completely.
Discovery reaches the source-unit budget at `src/adamas_v2.cr`. The test
requires this specific diagnostic and no native output on refusal. A future
successful build must produce an executable. A local required helper runs
under the same limits. A missing helper and a malformed entry distinguish
other failures from the observed budget limit.

The unit limit is one of several independent blockers. At `c1505c9`,
the CLI built by Crystal 1.21.1 on Darwin arm64 produced the following
results with its stock limits. Each command exited 1 without publishing
an output directory. The small control contains `require "sync/mutex"`
followed by `42` on the next line.

| Input | Local sources only | [Locked source profile](PINNED_CRYSTAL_CLI_DISCOVERY_SDD.md) |
| --- | --- | --- |
| `bin/adamas-v2.cr` | Discovery cannot resolve `sync/mutex` in `source_revision.cr` and `node_ref.cr`. It also exhausts the unit limit in `src/adamas_v2.cr`. | Discovery reaches the depth limit at `require "./waiter"` in pinned `src/sync/mu.cr`. The unit limit also fires in `src/adamas_v2.cr`. |
| Small control | Discovery reports `UnknownExternalDependency` on the require. | Capture and parsing complete. The CLI reports `PinnedSourcesUnsupported` on the require. Native compilation is skipped. |

In separate local-only `ProductCompiler` probes with larger discovery
budgets, 32 and 256 captured units still left unresolved external
dependencies. Returning to the stock limits reproduced the eight-unit
result. Changing the unit cap alone cannot provide a standard library.
Repeat both inputs in both profiles when the require graph, source pin,
discovery limits or native readiness rules change. Diagnostic ordering
and the exact require at a limit depend on those inputs.

This test exercises source capture and the bounded product path. It provides
no `S2` evidence. Stage admission still requires the frozen closure and a
successor built by an Adamas-produced compiler.

## Resource limits, stop rules, and unresolved local inputs

For each bootstrap stage build or full-stage verification gate, record wall-time cap, memory cap, worker count, output/disk cap, cache state, and exact command. For the first such run, choose explicit conservative caps from the available host capacity and report that basis; once measurements exist, revise caps only with observed peak/time and a stated justification. Sampled RSS threshold monitoring is a guard whose coverage depends on its sampling interval and mechanism, not proof of instantaneous peak RSS. If an exact peak measure is unavailable, record it as unknown while retaining the declared stop limits. A budget exit is `BudgetExceeded`, not success or proof of a compiler defect. Preserve the failure artifact/log, identify whether the signal is timeout, memory, toolchain, source drift, or semantic mismatch, and change a cap only when evidence justifies that change. Do not retry indefinitely with larger limits.

Stop the chain on any source/stdlib/target/options mismatch, unavailable pinned oracle, stage delegation to a Crystal executable, unexpected diagnostic or observable-output change, missing full-source build, foreign-owner/layout falsifier, or budget cap. Do not continue to the next generation or weaken the corpus to make a stage green. Preserve the last passing stage separately; it is not a later-stage pass.

Before executable bootstrap, refresh (a) the exact `S0` binary and build provenance for the pinned source, (b) the native target/runtime/LLVM/linker/SDK profile, (c) compiler and stdlib manifest-generation rules including macro effects, (d) enumerated upstream and Adamas test suites plus target-specific skips, (e) diagnostic normalization that preserves class and range, and (f) resource caps from target measurements. The current oracle and native profile packets are starting evidence for (a) and (b), not substitutes for a frozen bootstrap manifest. Keep the pin and extension-off baseline fixed for this chain.

## Falsifiers and claim ceiling

- Rebuild a stage from a changed compiler or stdlib digest without restarting at `S0`; any old artifact admitted is a manifest failure.
- Remove the pinned upstream executable from the stage's runtime `PATH`; if stage compilation delegates to it or stops working, self-hosting is false.
- Compare a stage that compiles its own source but fails an independent valid/invalid corpus; self-source acceptance is insufficient.
- Hold sources constant while perturbing the parent compiler; a changed diagnostic, result, or side effect outside the declared contract falsifies behavioral equivalence even if all later stages repeat it.
- If the optional `S3 → S4` probe is claimed, require `S3` to build the complete closure; a source subset does not establish that capability.
- If binary hashes differ, first check whether artifact reproducibility was actually claimed and whether the manifest captured every input. Do not convert a hash mismatch alone into a semantic failure or a success claim.

Even a passing S0→S3 chain establishes evidence only for the pinned source/stdlib, exact manifest, target, and executed corpus. It does not prove every Crystal program, every platform, or full stdlib compatibility by itself. Report remaining coverage gaps. Triple-bootstrap agreement cannot establish universal language compatibility or a byte-level fixed point.
