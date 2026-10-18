# Project HIR Frontier SDD

Document status: **VERIFIED within the bounded production slice** — root authenticated the exact format, focused, and dynamic public-suite receipts recorded below.

Historical frontier: cold, cross-unit source-owned HIR facts for one direct receiver call, verified only for the exact captured input shape below.

The [captured-closure successor](PROJECT_HIR_CLOSURE_SDD.md) now removes the
incidental exact two-unit, one-`./lib`-require, and one-call restrictions.
The counts, topology limits, and evidence below describe the earlier baseline;
the successor retains the validated capture and nominal-result authority.

Bounded context: AdamasV2 compiler-internal semantic data built from a complete `ParsedSourceSnapshot` and its validated `ProjectNominalIndexSnapshot`. This is an evolving internal interface, not a stable language, runtime, or external ABI promise.

## Existing facts and evidence

`ParsedSourceSnapshot` is defined in `src/adamas_v2/compiler/compile_session_types.cr:262`. `ProjectNominalIndexBuilder` validates a project snapshot before sealing its nominal index (`src/adamas_v2/semantic/project_nominal_index.cr`; validation in `src/adamas_v2/semantic/project_nominal_input_validator.cr:52+` and owner checks in `src/adamas_v2/semantic/project_nominal_snapshot.cr:188+`). The existing native `NominalStaticMethodIndex` binds a same-unit source call through its exact parse/tree, nominal snapshot, and owner certificate (`src/adamas_v2/native/nominal_static_method_index.cr:113-160,273-343`). This slice adds cross-unit source-owned semantic facts without changing or replacing that native resolver.

The isolated v6 witness passed at clean HEAD `2638d7cada89a525f250ef7322e1428e36366b2b`: 13 examples, 0 failures, 0 errors, 0 pending; the child exited 0 in 5.0028 seconds and the wrapper exited 0; no timeout or output cap occurred; 2,416 bound input rows and HEAD were stable before and after the child. Its record is `/private/tmp/adamas-v2-semantic-hir-v6-20261009-01/hir-v6-focused-spec-20261009-01/record.json` (SHA-256 `2dfcadf726b75d4ff21689588ba2603dc6a85f0e792cf99c5ed9c61bc822ac97`), with prechild SHA-256 `3e050b47d9dfe9ce5fce0432f7b74a37fc3a59c8230307f93be06684eede097d` and stdout SHA-256 `0fc75ae3d3a1231f043b30cb60286011ded49a6d80a25f4e1af7ed27040caef8`. This remains scratch-only evidence; the production gates below are separate.

The production integration is **VERIFIED only** at precommit worktree bytes based on HEAD `2638d7cada89a525f250ef7322e1428e36366b2b`: the exact five-`.cr` format gate passed with zero output, the focused Project HIR spec passed 13 examples, and the dynamic public suite passed 1,317 examples across 85 specs. All three receipts bind the same 2,411-row input snapshot `842ad0f4aba8383b9fb17e779ccfc3c8bd9d1f0821c8c1ee5e7d24c275441b85`; HEAD and inputs were stable, with no timeout or output cap. Focused and full runs emitted only the known non-fatal linker warning. The gate input closure does not include this SDD, the implementation plan, or either source-closure schema file. Their exact bytes are separately bound in the [evidence packet](../.landmark/evidence/project-hir-call-binding.json); root separately authenticated the entrypoint source-binding refresh and schema-domain invariance. These receipts are precommit evidence, not postcommit reruns.

## Admitted production behavior

The three `ProjectHir*` modules build a cold two-unit view from the existing validated snapshot APIs, retain revision/arena/node ownership in issued handles, inventory a deliberately small set of direct root declarations, and bind a direct parenthesized receiver call to a unique captured method. The result identity is derived from the method's explicit result annotation. The body remains an owned syntax handle; it is not inferred or typechecked.

The current inventory guard admits only two captured units, exactly one root require with literal path `./lib`, and exactly one root-level parenthesized receiver call. The focused fixture names those files `main.cr` and `lib.cr` and uses a call of the form `Owner.answer()`. This is the supported internal input shape, not a claim that Crystal rejects other filenames or require topologies.

The nominal lookup boundary preserves `Found`, `Unknown`, `Absent`, and `InvalidReference` as distinct typed outcomes. `Absent` means absent from the captured nominal index only. An earlier uncertain inventory lookup may reject before a later direct query is reached; callers must not collapse that order into global absence.

## Rejected surface and non-goals

This slice rejects incomplete or forged snapshots, stale/foreign/out-of-range node references, unsupported or ambiguous declarations, overloads, reopenings, aliases, nested or generic owners, non-class or abstract owners, and receiver paths outside one relative root name. It does not add type inference/checking, overload or generic specialization, lowering, native/backend consumers, runtime semantics, incremental reuse, LSP performance claims, ABI guarantees, or bootstrap readiness. Existing parser, nominal-index, native, backend, and schema-domain behavior stays outside this change.

## Design laws and execution order

1. Only a complete validated source snapshot and its owner-checked nominal index may issue HIR handles or facts. Caller-provided readiness flags, equal spellings, and display names are not authority.
2. Handles preserve exact `SourceUnitKey`, `SourceRevision`, `ArenaId`, and `NodeRef` ownership. Resolution rejects a handle from another snapshot before returning a syntax node.
3. Keys identify the captured declaration and nominal kind; annotations resolve through the captured index. Unknown or absent identity never falls back to spelling.
4. Keep identity/ref validation, declaration inventory, and call binding in three small modules. Constructors that establish snapshot authority remain private.
5. Add the modules through `src/adamas_v2.cr` and expose one focused gate mode for the exact 13-case spec. Do not modify the existing same-unit native index.
6. Once the entrypoint bytes are fixed, refresh only its existing source hash in both `source_closure_candidate_schema.py` and `source_closure_candidate_schema_v1.json`, including the JSON source line range if its length changed. Preserve every non-source JSON/AST field and add no HIR schema row.

## Falsifier roster and stop rule

The production focused spec adapts the 13 scratch examples, including cold imported-edit identity change, A-handle refusal in B, forged/stale/foreign/out-of-range ownership, Unknown versus direct Absent, builder-level Absent in a closed fixture, unsupported topology refusals, and explicit annotation/body disagreement. The focused gate passed 13/0/0/0; format covered exactly five `.cr` paths; and the live full roster passed 85 specs / 1,317 examples. All three receipts bind the stable source snapshot cited above. The durable packet records raw, prechild, and record hashes, prior failed v5 evidence, and the earlier format15 failure without promoting them to successful gates.

A first refusal, failing gate, changed input row, or unstable HEAD is retained and stops the sequence. Do not retry by weakening a guard or expanding accepted syntax. Roll back only this HIR integration and its two entrypoint source-binding updates; preserve unrelated and concurrent work.

## Evidence decay and implementation seal

The scratch result decays for any change to its bound modules, spec, runner, plan, closure, toolchain, or source snapshot. Production gate results will decay when any bound source/spec/schema/helper/toolchain row changes. Refresh means a new reviewed live preflight and execution; a packet or hash list alone is not proof.

- Slice: three compiler-internal HIR modules plus one focused spec and gate mode.
- Sources: `src/adamas_v2/semantic/project_hir/`, `spec/semantic/project_hir/project_hir_call_binding_spec.cr`, `src/adamas_v2.cr`, and the narrowly scoped gate/schema source-binding files.
- Falsifiers: format, focused 13-example spec, full public suite, and exact source-binding/non-source-schema invariance review.
- Evidence: format16 (`owner-static-format-20261009-16`), focused13 (`owner-static-project-hir-20261009-01`), and full85/1,317 (`owner-static-full-20261009-03`); raw, prechild, and record references are in the [evidence packet](../.landmark/evidence/project-hir-call-binding.json). The scratch record above remains separately scoped.
- Boundary: no typechecking, lowering, native use, incremental cache, or bootstrap claim.
- Next local track: finish the reviewed typed-local-declaration integration, then separately specify cross-unit nominal static `Int32` native execution. HIR consumers and generalization remain a later, separate falsifier. General HIR/MIR, type checking, arbitrary native use, and bootstrap remain open.
