# Product compiler implementation plan

**Status: bounded implementation present; verification is scoped.** The root-reported Crystal suite passed 1,641 examples, and the separate v5 loader gate passed one positive plus 35 typed-refusal controls. The historical-map projection checker also passed (result SHA-256 `50649b89ba2d9ce171e869633e1982d3972eb5edb4cf3cf791a846e90ea4d0f6`); that check is not ProductCompiler CLI evidence. Both external product CLI aggregate results remain `FAIL` for wrong diagnostic expectations. Root continuation audit `b53bf35c169ff199507ec5460f1f295c0db5be8fc674bb2a02378ca9f4b2d1c9` independently verified dependency range `[28,35)`, the missing-root response, and output absence. See the [ProductCompiler CLI evidence packet](../.landmark/evidence/product-compiler-cli.json); this continuation audit does not promote the failed aggregates.

## Owned paths

- `src/adamas_v2/compiler/product_compiler.cr` — one-session orchestration and result object retaining the snapshot and optional native result.
- `src/adamas_v2/cli/compile_command.cr` — options, validation, compile callback boundary, JSON formatting, and revision-authenticated locations.
- `bin/adamas-v2.cr` — product entrypoint.
- `src/adamas_v2.cr` — one require for the product service only; `bin/adamas-v2.cr` and its spec explicitly require the CLI command module.
- `shard.yml` — change only the existing target main to `bin/adamas-v2.cr`.
- `spec/compiler/product_compiler_spec.cr` and `spec/cli/compile_command_spec.cr` — focused orchestration, argument-side-effect, and unit-level serialization controls. End-to-end CLI controls run in the separately supervised gate documented by the evidence packet.
- `docs/PRODUCT_COMPILER_SDD.md` and this plan.
- `tools/candidate/source_closure_candidate_schema_v5.json` and its loader — reseal the existing library source anchor after adding the product-service require.
- `spec/frontend/check_source_closure_named_call_arguments_projection.py` and its epoch-2 map fixture — retain historical positives under their exact immutable map and require the live loader to refuse both older capture epochs.
- `.landmark/evidence/product-compiler-cli.json`, `FEATURES.md`, and `LANDMARKS.md` — publish the bounded behavior and preserved failed aggregates.

Do not modify `tools/candidate/native_slice_cli.cr`, parser grammar, CompileSession internals, native lowering/backend, manifests, or unrelated evidence and docs.

## Implementation sequence

1. Land this SDD and these focused specs, then observe one bounded RED on the pinned Crystal S0 before production edits.
2. Implement `ProductCompiler#compile(root_path:, output_directory:, target:, mode:)` with injected `CompileSession` and `NativeSliceCompiler`. Call `session.run` once, retain its result, return refusal without native invocation unless readiness is `ReadyForSemanticPhase`, and pass the identical snapshot to the project compile overload with `harness: false`.
3. Implement `CompileCommand` over an internal callback from validated `CompileCommandOptions` to the product result. Parse all arguments before invoking the callback. Reject empty and NUL-containing values, missing values, a flag token used as another flag's value, and `--help` combined with any other argument before provider/toolchain/output access. Permit an option-looking path when explicitly prefixed, such as `./--help`. The product entrypoint must wire this seam to the concrete `ProductCompiler`; there is no caller-supplied or CLI-selected compiler. Support only the required flags, optional debug/release mode, standalone help, and one JSON result for all non-help invocations.
4. Around only `FileSourceProvider.new`, translate `File::Error` and the provider's directory-validation `ArgumentError` to `ProjectRootUnavailable`. The command catches only that typed exception and emits the location-free invocation refusal; unrelated callback exceptions remain visible as implementation failures.
5. Wire the entrypoint to the fixed `CompileSessionBudget` (8 units, 16 require edges, depth 4, 65,536 bytes per file and aggregate), `ParseBudget` (128 nesting, 20,000 nodes, depth 256), project-root provider, parser port, toolchain manifest, and target. Do not read source or instantiate provider/toolchain/output state on an argument-parse failure.
6. Run the focused owned specs for orchestration and serialization. Use the separate supervised CLI gate for the bounded supported/unsupported CLI, runtime-overflow, and PATH-shim controls, retaining its individual receipts and aggregate status. Do not promote parser readiness or a successful artifact to general language/compiler readiness.

## Verification and recovery

The initial RED was observed and reviewed before production work. Preserve the raw streams, argv/environment receipt, exact input hashes, exit status, timeout/cap, and process-group cleanup for subsequent gates.

The post-implementation DoD commands and expected signals are listed in the SDD. The reported Crystal suite, v5-loader gate, and historical-map checker passed at their recorded input epochs. The CLI aggregate remains `FAIL` for a wrong expected message, although the root continuation audit confirms dependency location `[28,35)`, a location-free missing-root refusal, and no output artifact. The evidence packet retains the external gate's per-case status. The strongest counterexample is a mixed pair: the bounded scalar program must compile and run silently, while `puts(1)` must return a typed refusal without publishing an output executable. The range adversary requires a foreign/uncaptured owner to omit location and a range owned by another captured dependency to map to that dependency's path. On any mismatch, correct only the product orchestration/CLI seam and rerun all gates whose input bytes changed.

Rollback is atomic across the owned implementation, target wiring, tests, and docs. A toolchain/session/parser/native boundary change reopens its dependent evidence; no old result transfers automatically to new bytes.
