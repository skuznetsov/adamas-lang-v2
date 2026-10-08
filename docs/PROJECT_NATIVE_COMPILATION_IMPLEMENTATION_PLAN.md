# Project-Native Compilation Implementation Plan

**Status: PROPOSED.** Slice A's require-once behavior is **VERIFIED only** for
the measured four-unit/six-edge capture and nominal replay. Final focused (47
examples), dynamic full (78 specs / 1,207 examples), and exact four-path format
gates passed at the recorded dirty source bindings; the RED and historical
formatter delta are indexed in the
[compatibility packet](../.landmark/evidence/project-require-once-compatibility.json).
Slice B remains a plan for one bounded project-native vertical. No Slice B
implementation, native execution, or bootstrap-stage transition is admitted.
The fixture-specific S0 evidence is indexed in
[`project-native-s0-observations.json`](../.landmark/evidence/project-native-s0-observations.json);
the governing boundary remains
[`PROJECT_NATIVE_COMPILATION_SDD.md`](PROJECT_NATIVE_COMPILATION_SDD.md).

## Goal and limits

Compile the same two-unit user program from an immutable `ParsedSourceSnapshot`
through project-owned function binding, the existing scalar lowering/backend
seams, and a fresh native artifact:

```crystal
# lib/increment.cr
def increment(value : Int32) : Int32
  value + 1
end

# main.cr
require "./lib/increment"
increment(41)
```

The bounded result is integer `42`. The candidate must keep both source units,
their revisions, parse results, trees, arenas, and source origins distinct. A
candidate-only backend harness may print the root expression's value without
altering captured user sources; it is test behavior, not an S0 parity claim.
Do not rewrite or concatenate the user sources. This work does not admit `S1`,
change default parser wiring or CLI behavior, implement full Crystal/stdlib
compatibility, or close `S0 → S1 → S2 → S3`.

## Sequence and ownership

The require correction is a separate Slice A source change whose final focused,
full, and format receipts are indexed in the compatibility packet. Its isolated
commit remains a prerequisite before Slice B starts. This keeps
the observed language contract independently revertible and prevents
project-native work from hiding a cycle regression.

| Slice | Exact ownership | Required result |
| --- | --- | --- |
| A. Require-once compatibility slice | `src/adamas_v2/compiler/compile_session.cr`, `spec/frontend/compile_session_spec.cr`, `src/adamas_v2/semantic/project_nominal_input_validator.cr`, `spec/semantic/project_nominal_index_spec.cr`, and the focused mode in `tools/candidate/owner_static_method_gate.py` | Against the measured four-file graph, a local back-edge remains an ordered edge to its already captured target; it neither captures/parses the target again nor emits a terminal `Cycle` / `RequireCycle`. Session and nominal replay publish the ready graph in discovery order, with four unique captured/parsed units and the six encountered require edges retained in edge order. Missing, external, malformed, and over-budget guards stay effective. The API cycle enum cases remain unchanged. Commit and close the post-format gates for this slice before any files in Slice B. |
| B1. Project source ownership and inventory | New `project_source_origin.cr`, `project_function_inventory.cr`, `project_call_resolver.cr`; tests in `spec/native/project_native_compiler_spec.cr` and fixtures under `spec/native/fixtures/project_native_compiler/` | Validate each `CapturedUnit` against the exact parse result/tree in `ParsedSourceSnapshot`; sort by `discovery_ordinal`; inventory declarations by unit order then source position; resolve one admitted `increment(Int32) : Int32` across trees. |
| B2. Project lowering and immutable program | New `project_scalar_program.cr` and `project_scalar_lowering.cr` | Lower the root and each accepted body separately through `ScalarLowerer#lower_roots`, each with its owning revision/tree and a caller-origin-bound resolver. Publish one immutable project program containing the snapshot owner, qualified origins, root scalar tree, project function table, and each function's own scalar body tree. |
| B3. Project emission and native entry | New `project_scalar_emission_plan.cr`; narrow overloads in `llvm_scalar_backend.cr` and `native_slice.cr`; require new modules in dependency order from `src/adamas_v2.cr`; add the `project-native` mode to `tools/candidate/owner_static_method_gate.py` | Validate project refs and every cross-tree target before deriving deterministic internal helper symbols; emit the project functions and root through the current LLVM scalar emission path. The `NativeSliceCompiler` snapshot overload reuses its existing toolchain verification, fresh staging directory, and atomic publication path. Preserve same-unit `ScalarProgram`, `ScalarProgramLowerer`, `ScalarEmissionPlan`, and compile behavior. No multi-unit CLI is added. |

Slice A's RED and GREEN use the measured four-file require topology: `root` requires
`a`, repeats `a`, then requires `b`; `a` requires `c`, `c` back-edges to `a`,
and `b` requires the already included `c`. Keep the original S0 fixture bytes
unchanged. Its top-level `puts` sources and `A`, `C`, `B`, `ROOT` output trace
are Pin-only evidence; the candidate parser test uses these separate,
parser-admitted source bodies, where string literals are non-I/O markers:

```crystal
root.cr:
require "./a"
require "./a"
require "./b"
"ROOT"

a.cr:
"A"
require "./c"

c.cr:
"C"
require "./a"

b.cr:
"B"
require "./c"
```

Assert all four parse results are `Complete` before checking cycle behavior.
Then assert the six retained edge encounters in depth-first/authored order
(`root→a`, `a→c`, `c→a`, repeated `root→a`, `root→b`, `b→c`), four captured
units and four parser calls. Make no candidate runtime or output-order claim.
The snapshot must be `ReadyForSemanticPhase`; replaying that same immutable
snapshot through the nominal validator must return `ProjectNominalIndexed`.
Assert discovery ordinals, captured revisions/digests, and budget accounting
remain valid; mutate backing files after capture and prove the snapshot retains
the original bytes. The compatibility packet preserves the baseline RED,
earlier pre-format GREEN receipts, failed-format discriminator, and final
receipts. The final focused gate records 47 examples, the dynamic 78-spec full
gate records 1,207 examples, and the exact four-path format gate passes. They
bind the 2,367-input snapshot
`bb4bbdaad682e899cbd3adbc1e93a9d464daa907bd0ac1f8729ce46db1e17505` at
precommit HEAD `2a23a0bdf439b453838ce5f0551ce3144c192de3`; the packet records the
five changed source/spec/tool hashes. This verifies only the measured local
capture and nominal replay profile, not candidate runtime order, multi-unit
native execution, or S1. Existing missing-target, path, capture, depth,
edge-count, byte-budget, and snapshot-stability guards remain required.

The candidate slice may temporarily return a structured unsupported result for
overloads, duplicate signatures, helper initialization, or other unadmitted
forms. It must not report these as Crystal language errors. The S0 duplicate
fixture specifically observes later same-signature replacement and dispatch
between `Int32` and `String`; those remain future candidate capability work,
not removed language behavior.

## Project representation and lowering constraints

The current seams have concrete limits that the project types must respect:

- `ParsedSourceSnapshot` exposes a `ProjectSourceSnapshot` and parses keyed by
  `SourceUnitKey`; `CapturedUnit` supplies the exact `SourceRevision`, digest,
  and `discovery_ordinal`. `FrontendSingleUnitParserPort#parse(revision,
  budget)` is the parser used by `CompileSession`. The project compiler
  consumes that ready snapshot and its exact parse results; it does not read
  source paths or reparse units.
- `ScalarLowerer#lower_roots(tree, roots, span, parameters, call_resolver,
  budget, nominal_method_index)` lowers only refs resolved by that one tree and
  checks the tree revision. `ScalarCallResolver#resolve(name, argument_count,
  span)` returns `ScalarResolvedCall`, whose target is a `FunctionRef` and
  whose parameter/result types are checked by the scalar lowerer. Bind one
  resolver to the current `ProjectSourceOrigin` for each root/body lowering;
  never pass a foreign unit's `NodeRef` or `SourceSpan` to it.
- `ScalarProgramLowerer` inventories one syntax tree and constructs a
  `ScalarProgram`; `ScalarProgram.validate!` requires its main tree and every
  function body to share one `SourceRevision` and the definitions to live in
  that one tree. `ScalarEmissionPlan` is bound to that exact `ScalarProgram`.
  Do not widen these single-unit contracts or use those containers as the
  multi-unit representation.
- The existing function-body orchestration is `ScalarProgramLowerer` in
  `src/adamas_v2/native/scalar_function_lowering.cr`: it extracts typed
  `ScalarParameter`s, binds a `ScalarCallResolver`, calls
  `ScalarLowerer#lower_roots`, and publishes `ScalarFunction`s into one local
  table. It has no public cross-unit body-lowering API. Slice B keeps that
  class unchanged and reuses `ScalarParameter`, the scalar type checks, and
  `ScalarLowerer#lower_roots`; the project coordinator supplies only the
  project-specific inventory, reachability/table publication, and per-origin
  resolver needed across several trees.
- `FunctionProgramOwner.issue` plus contiguous `FunctionRef(owner, slot)` is
  the existing owner-checked call-reference lane. The project inventory owns
  one fresh owner and assigns refs in deterministic discovery/source order;
  `ScalarCallTarget` carries those refs unchanged. The project program and
  project emission plan validate owner and slot before table access, as
  `ScalarProgram.resolve` and `ScalarEmissionPlan.resolve` do today.
- `ScalarFunction` has no unit origin and `ScalarProgram` assumes one tree, so
  use a small project function record pairing its `FunctionRef`, qualified
  declaration origin, typed parameters/result, and body `ScalarTree`. Keep
  responsibilities separate: `ProjectSourceOrigin` validates source ownership;
  `ProjectFunctionInventory` owns ordered declaration/signature candidates;
  `ProjectCallResolver` binds a call within one caller origin; the project
  lowering coordinator assembles lowered records; `ProjectScalarProgram`
  validates immutable cross-unit associations; `ProjectScalarEmissionPlan`
  validates targets and assigns backend-only symbols. No one program class
  owns path resolution, source inventory, call binding, body lowering, and LLVM
  text emission.
- The project lowerer may use `ScalarProgramLowerer` as the single-unit
  reference for signature/type/parameter checks, but it must not publish its
  one-tree `ScalarProgram` for a cross-unit project. Project functions and the
  root are independently lowered by `ScalarLowerer` with `ScalarParameter`
  inputs; each result tree retains its own revision and arena.
- Among existing integration files, Slice B modifies only
  `src/adamas_v2/native/llvm_scalar_backend.cr`,
  `src/adamas_v2/native/native_slice.cr`, `src/adamas_v2.cr`, and
  `tools/candidate/owner_static_method_gate.py`. The compiler capture and
  scalar contracts in `src/adamas_v2/compiler/compile_session.cr`,
  `src/adamas_v2/compiler/compile_session_types.cr`,
  `src/adamas_v2/compiler/source_provider.cr`,
  `src/adamas_v2/compiler/frontend_single_unit_parser_port.cr`, and
  `src/adamas_v2/native/scalar_ir.cr`,
  `src/adamas_v2/native/scalar_call_target.cr`,
  `src/adamas_v2/native/scalar_program.cr`,
  `src/adamas_v2/native/scalar_lowering.cr`,
  `src/adamas_v2/native/scalar_function_lowering.cr`, and
  `src/adamas_v2/native/scalar_emission_plan.cr` are read-only inputs to this
  slice. Add
  aggregator requires only after these dependencies are available; load the
  project emission plan before the backend and the snapshot overload after the
  project lowering types.
- Add a project-program entry to the existing private `ScalarLLVMEmitter` /
  `LLVMScalarBackend` path. Keep `ScalarEmissionPlan` bound to
  `ScalarProgram`; the project overload consumes only
  `ProjectScalarEmissionPlan`, which returns the same validated
  `ScalarEmissionEntry` shape. Derive symbols such as `adamas_project_fn0`
  only after source, owner, signature, argument, and result validation. The
  existing LLVM `main`/harness wrapper and `NativeToolchain` manifest remain
  authoritative.
- Keep the new project records small and immutable. Preserve all declarations
  and unsupported candidate outcomes in inventory order; for this first
  vertical, accept only one unambiguous free-function signature with explicit
  scalar parameter/result and admitted scalar expressions. Duplicate
  signatures, overload selection, helper initialization, and side effects
  return structured temporary candidate refusal, never claims about Crystal
  language legality.
- Do not concatenate file bytes, synthesize a combined syntax tree, reparse a
  merged source, erase `require` ownership, or publish an executable after a
  failed capture, parse, bind, lower, or backend step. Publish from a fresh
  staging directory only after backend success, using the existing atomic
  staging/rename pattern in `NativeSliceCompiler`.

## RED, bounded verification, and adversary checks

Slice A's include-once assertions were run red and then green through the
owner-static gate, and its final focused/full/format gates pass at the recorded
source bindings. The compatibility packet preserves the earlier failed-format
discriminator. Close the isolated Slice A commit before the separate bridge.
For Slice B, add a
focused native integration spec that captures both fixture
files through `CompileSession` and `FrontendSingleUnitParserPort`, then asks the
project lowering/compiler seam to emit and run a fresh artifact. Its RED must
assert the intended successful result: a ready project program, a published
fresh artifact, and `VALUE 42\n`, exit 0, and empty stderr through the
candidate's existing harness. Initially provide only the typed result surface
and a temporary `CrossUnitCallBindingUnavailable` implementation; the success
assertion must fail because the candidate refuses the supported cross-unit
binding, rather than treating that refusal as the expected RED. Keep any
no-artifact assertion for a structured refusal as a separate safety control
over an unsupported input. The refusal is a temporary candidate capability
result, not a Crystal language diagnostic. Implement the binding and rerun the
same success test against the same captured source bytes; no Oracle-only
`puts` is inserted into the user source.

Do not run Crystal directly from an ad-hoc shell or inherit the caller's
environment. Add the two narrow spec selections to
`tools/candidate/owner_static_method_gate.py` and use its existing preflight /
run lifecycle, canonical source/toolchain closure, no-clobber label, private
environment, output capture, and process-group cleanup. The gate is invoked
with the fixed isolated Python interpreter and exactly these forms (the
compatibility mode selects the two existing compatibility specs; the later
project-native mode selects those plus the new integration spec):

```sh
/opt/homebrew/Caskroom/miniconda/base/bin/python3.12 -I -B tools/candidate/owner_static_method_gate.py --mode project-native-compat --label owner-static-project-native-compat-20261007-01 --preflight
/opt/homebrew/Caskroom/miniconda/base/bin/python3.12 -I -B tools/candidate/owner_static_method_gate.py --mode project-native-compat --label owner-static-project-native-compat-20261007-01 --run
/opt/homebrew/Caskroom/miniconda/base/bin/python3.12 -I -B tools/candidate/owner_static_method_gate.py --mode project-native-compat --label owner-static-project-native-compat-20261007-02 --preflight
/opt/homebrew/Caskroom/miniconda/base/bin/python3.12 -I -B tools/candidate/owner_static_method_gate.py --mode project-native-compat --label owner-static-project-native-compat-20261007-02 --run
/opt/homebrew/Caskroom/miniconda/base/bin/python3.12 -I -B tools/candidate/owner_static_method_gate.py --mode project-native --label owner-static-project-native-20261007-01 --preflight
/opt/homebrew/Caskroom/miniconda/base/bin/python3.12 -I -B tools/candidate/owner_static_method_gate.py --mode project-native --label owner-static-project-native-20261007-01 --run
/opt/homebrew/Caskroom/miniconda/base/bin/python3.12 -I -B tools/candidate/owner_static_method_gate.py --mode project-native --label owner-static-project-native-20261007-02 --preflight
/opt/homebrew/Caskroom/miniconda/base/bin/python3.12 -I -B tools/candidate/owner_static_method_gate.py --mode project-native --label owner-static-project-native-20261007-02 --run
/opt/homebrew/Caskroom/miniconda/base/bin/python3.12 -I -B tools/candidate/owner_static_method_gate.py --mode format --label owner-static-format-20261007-01 --run --path src/adamas_v2/compiler/compile_session.cr --path src/adamas_v2/compiler/compile_session_types.cr --path src/adamas_v2/semantic/project_nominal_input_validator.cr --path src/adamas_v2/native/project_source_origin.cr --path src/adamas_v2/native/project_function_inventory.cr --path src/adamas_v2/native/project_call_resolver.cr --path src/adamas_v2/native/project_scalar_program.cr --path src/adamas_v2/native/project_scalar_lowering.cr --path src/adamas_v2/native/project_scalar_emission_plan.cr --path src/adamas_v2/native/llvm_scalar_backend.cr --path src/adamas_v2/native/native_slice.cr --path src/adamas_v2.cr --path spec/frontend/compile_session_spec.cr --path spec/semantic/project_nominal_index_spec.cr --path spec/native/project_native_compiler_spec.cr
/opt/homebrew/Caskroom/miniconda/base/bin/python3.12 -I -B tools/candidate/owner_static_method_gate.py --mode full --label owner-static-full-20261007-01 --preflight
/opt/homebrew/Caskroom/miniconda/base/bin/python3.12 -I -B tools/candidate/owner_static_method_gate.py --mode full --label owner-static-full-20261007-01 --run
```

The Slice A compatibility labels already present in the gate run root are
consumed and their RED/GREEN records are indexed in the compatibility packet.
The Slice B labels below are planning examples only. Before any new run, choose
fresh labels, preflight the exact input set, and never rerun a consumed label.

The preflight must report the exact derived Crystal argv, fixed toolchain
identity, source closure, HEAD, and an absent fresh run destination. Its
matching `--run` must revalidate the closure/HEAD before and after the child,
create fresh private `HOME`, `TMPDIR`, and Crystal cache directories, and
launch only with the gate's allowlisted `PATH`, `CRYSTAL_PATH`, SDK and tool
environment (no ambient environment inheritance). The existing gate enforces
a 120-second whole-run deadline, at most 115 seconds for the child plus a
five-second sealing reserve, a 1 MiB combined raw-output cap, and process-group
termination. Formatting uses the same gate's `--mode format` with repeated
explicit repository `.cr` `--path` arguments; it is not a direct compiler
command. Keep each label fresh and preserve every run receipt.

Before claiming S0 parity, capture a fresh pinned observation of the exact
expression-only user sources and compile those same source bytes with the
candidate. Any Oracle-only value-reporting wrapper must have its own path,
hash, and source ownership record; it must preserve the original require graph
and cannot replace, flatten, or modify the user program. Compare acceptance,
normalized result `42`, exit status, stderr, and source diagnostic ownership.
If a wrapper cannot observe the result without changing the user sources,
report parity as open.

The focused spec must also prove:

- a required helper call binds across two independently parsed trees and
  emits the expected value;
- changing backing files after capture does not change the compiled snapshot;
- source revisions, tree revisions, arenas, unit keys, digests, and project
  owner remain paired, and cross-unit same-slot references are rejected;
- source-order perturbation cannot change binding through hash iteration;
- duplicate/overload and unsupported-side-effect inputs return explicit
  unsupported outcomes rather than false Crystal diagnostics;
- missing require, wrong arity, incompatible argument type, stale snapshot,
  and backend failure publish no executable;
- repeated and cyclic requires preserve pinned once-only DFS order while
  keeping edge ownership and budgets valid (asserted and committed in Slice A
  before the bridge).

For a runtime claim that the executable uses Adamas rather than hidden Crystal
delegation, instrument the compiler and resulting program and include a
positive control that detects upstream Crystal invocation. Source inspection
alone is insufficient. The current bounded S0 execution counted 17 direct
process groups under its cap; linker/debug tools launched inside a build group
were not separately capped or proven absent, so it is not that runtime proof.

## Rollback and completion boundary

Rollback of Slice B removes only its project origin/inventory/resolver,
program/lowering/emission/compiler files, integration spec/fixtures, and
narrow backend/aggregator/gate integration. Slice A is a separately reviewed
compatibility commit and remains independently revertible; do not silently
fold it into or revert it with the bridge. If new pinned evidence contradicts
the cycle observation, refresh and review Slice A before changing it.
Retain the existing `CompileSession`, nominal index, and single-unit native
slice. Completion of this plan would demonstrate one executable composition
from captured revisions through qualified bindings, scalar lowering, and the
existing native backend. It would not establish full S0 parity, `S1`, standard
library compatibility, or any bootstrap transition.
