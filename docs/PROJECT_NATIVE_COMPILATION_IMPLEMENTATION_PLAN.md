# Project-Native Compilation Implementation Plan

**Status: B1 VERIFIED only within the measured source-owner, ordered
top-level function inventory, and caller-bound scalar-resolution profile;
B2 is VERIFIED only within the source-only lower-only issuer profile and
recorded gates. B3 is VERIFIED only within the measured internal
`ParsedSourceSnapshot` API and admitted scalar profile: focused04 passed 26
examples, and the post-format full and exact seven-path format gates passed
79 specs / 1,233 examples at their recorded bindings. The exact two-unit
increment witness and a separate candidate-only sparse-nested runtime guard
passed in the manifested macOS arm64 debug profile. The [B3 evidence
packet](../.landmark/evidence/project-native-emission.json) binds sources,
fixtures, gates, Pin observations, and the standalone observation.**
Slice A's require-once behavior is **VERIFIED only**
for the measured four-unit/six-edge capture and nominal replay. Final focused
(47 examples), dynamic full (78 specs / 1,207 examples), and exact four-path
format gates passed at the recorded source bindings; the RED and historical
formatter delta are indexed in the
[compatibility packet](../.landmark/evidence/project-require-once-compatibility.json).
B1's exact bindings and receipts are in the
[project-function inventory packet](../.landmark/evidence/project-function-inventory.json).
B2 lower-only project publication is VERIFIED at its bounded issuer profile;
native emission, execution, and bootstrap-stage transitions remain open.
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
The implementation has two separate success gates: B2 publishes a ready
lower-only project program, while B3 emits and executes the exact two-unit
witness. Do not combine their REDs or count a compile error as either result.
Do not rewrite or concatenate the user sources. This work does not admit `S1`,
change default parser wiring or CLI behavior, implement full Crystal/stdlib
compatibility, or close `S0 → S1 → S2 → S3`.

## Sequence and ownership

Slice A remains separately scoped by its require-once compatibility packet.
B1's source ownership and inventory work does not change require execution
order or admit candidate runtime behavior; preserve the Slice A guards and
evidence as B2/B3 proceed.

| Slice | Exact ownership | Required result |
| --- | --- | --- |
| A. Require-once compatibility slice | `src/adamas_v2/compiler/compile_session.cr`, `spec/frontend/compile_session_spec.cr`, `src/adamas_v2/semantic/project_nominal_input_validator.cr`, `spec/semantic/project_nominal_index_spec.cr`, and the focused mode in `tools/candidate/owner_static_method_gate.py` | Against the measured four-file graph, a local back-edge remains an ordered edge to its already captured target; it neither captures/parses the target again nor emits a terminal `Cycle` / `RequireCycle`. Session and nominal replay publish the ready graph in discovery order, with four unique captured/parsed units and the six encountered require edges retained in edge order. Missing, external, malformed, and over-budget guards stay effective. The API cycle enum cases remain unchanged. Commit and close the post-format gates for this slice before any files in Slice B. |
| B1. Project source ownership and inventory | New `project_source_origin.cr`, `project_function_inventory.cr`, `project_call_resolver.cr`; tests in `spec/native/project_native_compiler_spec.cr` and fixtures under `spec/native/fixtures/project_native_compiler/` | **VERIFIED** for the measured seal, ordered captured top-level candidate inventory, and caller-bound unique explicit scalar resolution. B1 passed focused (7 examples), dynamic full (79 specs / 1,214 examples), and exact four-path format gates on one stable 2,384-input snapshot. It does not lower, emit, or execute code; see the [evidence packet](../.landmark/evidence/project-function-inventory.json). |
| B2. Project lowering and immutable program | New `project_scalar_program.cr` and `project_scalar_lowering.cr`; retain the B1 snapshot/root/edge facts internally in `project_source_origin.cr` without changing B1 public APIs | **VERIFIED only** for source-only issuance of a bounded immutable lower-only project program from the sealed B1 inputs, with closure-wide admission, source-qualified refs, sparse reached bodies, call binding, one exact-class shared budget, and fail-closed publication. The post-format dynamic full gate passed 79 specs / 1,225 examples and the exact five-path format gate passed on the same stable 2,395-input snapshot; the full roster includes the 18 B2 examples. Focused09 passed before a whitespace-only formatter adjustment. Root adversary review was ROBUST within this scope. This proves no arbitrary-IR semantic equivalence, native emission, runtime value `42`, runtime require order, or S1. See the [B2 evidence packet](../.landmark/evidence/project-scalar-lowering.json). |
| B3. Project emission and native entry | New `project_scalar_emission_plan.cr`; narrow overloads in `llvm_scalar_backend.cr` and `native_slice.cr`; require new modules in dependency order from `src/adamas_v2.cr`; add the internal `project-native` mode to `tools/candidate/owner_static_method_gate.py` | **VERIFIED only** for the internal `ParsedSourceSnapshot` API in the measured scalar profile. The compiler is generic within that profile; it does not special-case witness names, sources, or counts. It validates project refs and cross-tree targets, then maps stable sparse source `FunctionRef`s to separate contiguous backend transport slots and deterministic internal helper symbols. It reuses LLVM emission, toolchain verification, fresh staging, and atomic publication. The exact two-unit increment witness and separate candidate-only sparse-nested guard both produced `VALUE 42\n`; only the increment source pair has the separate Pin acceptance observation. The standalone witness used the manifested macOS arm64 debug profile and candidate-only value harness. No multi-unit CLI, release-mode project runtime, general require initialization order, cycle execution, broad graph execution, or S1 is included. See the [B3 packet](../.landmark/evidence/project-native-emission.json). Preserve same-unit `ScalarProgram`, `ScalarProgramLowerer`, `ScalarEmissionPlan`, and compile behavior. |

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

For B2, duplicate names or unsupported signatures anywhere in the captured
free-function inventory are eager structured candidate refusals, even when a
definition is unreachable. Dependency-unit initialization and other
unadmitted forms are also refused rather than reported as Crystal language
errors. The S0 duplicate fixture observes later same-signature replacement
and dispatch between `Int32` and `String`; B2's temporary restriction does not
change that language behavior or claim compatible diagnostics.

## B1 source ownership and inventory contract

`ProjectSourceOrigins.seal(parsed, budget : ProjectNominalIndexBudget)` is the
only B1 entrance from `ParsedSourceSnapshot`. It must invoke the existing
private `ProjectNominalInputValidator.validate` from the same `AdamasV2`
namespace, consume its validated result read-only, and propagate unavailable
or rejected outcomes. That path already authenticates bounded capture/parse
correspondence, edge geometry, root reachability and order, digests,
node/event limits, and depth. Do not call `ProjectNominalIndexBuilder` or
nominal registration, and do not duplicate the graph validator.

The sealed `ProjectSourceOwner` owns per-unit `Origin` records and
`ProjectSourceRef`s. A ref carries owner, unit key, revision identity,
`ArenaId`, and `NodeRef`. Resolve it by validating owner first, then unit,
revision, arena, and slot against that unit's exact tree. Independently sealing
the same `ParsedSourceSnapshot` creates distinct owners; either seal must
reject the other's refs. Keep exposed maps, candidate lists, and other
collections defensive so caller mutation cannot change a sealed result.

Assign stable inventory order by captured-unit `discovery_ordinal`, then
authored node/source order inside each exact tree. This order assigns IDs only;
it is not a prediction of Crystal's duplicate-declaration precedence. The
`ProjectFunctionInventory` preserves every same-name top-level free-function
candidate in that order, owns a fresh `FunctionProgramOwner`, and returns the
explicit states `Unknown`, `AbsentWithinCapturedTopLevelFreeFunctions`,
`Unique`, or `Multiple`. A `FunctionRef` must validate its owner and slot before
inventory access. `Unknown` must not be collapsed into an absence result, and
`Multiple` must not pick a hash- or order-based winner.

`ProjectCallResolver` binds one caller `Origin` at construction and rejects a
foreign-seal caller. It returns a binding only for a unique candidate with an
explicit supported scalar parameter/result signature and matching arity.
Missing-name and wrong-arity spans stay in the caller unit's revision;
ambiguity and unsupported signatures return explicit unsupported outcomes,
not Crystal language diagnostics. B1 exercised the real 40-byte root / 53-byte
helper `increment(Int32) : Int32` inventory and binding without lowering or
execution; malformed graph and parse inputs; same-tree foreign-seal and
foreign-revision refs; a foreign caller; invalid function owners and slots;
stable IDs under reversed map construction; preserved identical and distinct
duplicate candidates with ambiguous-resolution refusal; defensive
collections; and nominal-registration conflict handling that only seals and
inventories the input. The focused gate passed 7 examples, the dynamic full
gate passed 1,214 examples across 79 specifications, and the exact four-path
format check passed. The receipts bind all 2,384 inputs stably at precommit
HEAD `880285a294532f7da9be3e908292adb2dc9f2ca9`; no RED was attempted and
formatting was check-only. B1 establishes ownership and binding only; it does
not claim runtime value `42`, a native artifact, or `S1`.

## Project representation and lowering constraints

### B2 entry conditions

The B2 contract is **VERIFIED only within the measured lower-only issuer
profile and gates below**. B2 consumes the prebuilt
immutable B1 source seal and function inventory. Retain the exact validated
`ParsedSourceSnapshot`, root, and complete ordered resolved-require edge array
inside that same seal, without changing B1's public APIs. Reuse
`ProjectNominalInputValidator.validate` once; do not reparse or add a graph
validator. Global edge ordinals are DFS encounter order, distinct from unit
discovery ordinals. For each unit, match authored `Require` nodes to that
unit's original ordered edge subsequence by literal, source span, exact
consumer key/revision, resolution, and target. Preserve authored
per-consumer order and the full original edge array. Reject unmatched,
missing, duplicated, or mismatched associations; publish from retained
associations without rereading source paths.

B2 eagerly requires unique names and explicit supported `Int32` or `Bool`
parameter/result types across **all** captured top-level free-function
candidates. Preserve duplicate and unsupported inventory facts, but refuse
the project even when such a candidate is unreachable. The root may contain
admitted scalar statements; dependency units may contain only free functions
and validated Requires. Other declarations and executable helper statements
are structured unsupported outcomes, not Crystal language diagnostics.

Keep the complete inventory's `FunctionRef` owner and slots stable when only a
sparse reachable subset has lowered bodies; any later emission assigns
separate contiguous transport slots. One existing `ScalarCompileBudget`
covers B2 work over the already sealed B1 inputs: B2 admission, graph/inventory
visits and copies, publication validation, emitted scalar nodes, every static
call, each first-reached function record, and each published body. The injected
budget must be exactly `ScalarCompileBudget`; reject subclasses before creating
the lowering engine or invoking any budget method, so overridden no-op charging
cannot bypass the aggregate bound. Keep the existing budget API unchanged.
Charge work before large derived allocations where feasible. It does not
retroactively charge completed capture, parse, seal validation, or B1 inventory construction.
A deterministic source-order work queue marks a ref reached before enqueueing it,
validates exact caller origin, target ref, signature, arity, argument and
result types, and publishes each body at most once. Repeated and recursive
calls still consume per-call budget. Preserve the owning call-site origin and
optional exact `ProjectCallResolutionFailureKind` through a B2 resolver
adapter/state because `ScalarLowerer` erases that subtype; retain its
underlying `NativeDiagnostic` without claiming full Crystal diagnostic
semantics. Publish an immutable project program only after all source,
graph, inventory, call, and budget checks pass; no partial program escapes.

Do not expose a public publisher that accepts arbitrary `ScalarTree`s, root
references, or body maps. The approved issuer is
`ProjectScalarProgram.lower(origins, inventory, exact_root, budget)`: it creates
the exact private lowering engine, obtains a private unpublishable draft,
validates that draft, and privately constructs the immutable program.
`ProjectScalarProgramLowerer.lower` is a thin facade over that issuer. Root
static source inspection refuted a raw-tree public route: a caller could
publish a forged association for parsed `1 + 2 * 3` corresponding to `9` rather
than `7`; matching spans alone do not establish semantic provenance. This
rejects that issuer route,
not issuer-controlled normal lowering.

B2 lower-only representation may consume a bounded validated local graph,
including declaration-only require cycles. This establishes neither runtime
initialization order nor cycle execution behavior. B3's initial execution
claim remains the exact two-unit increment witness until separately measured.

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
  and unsupported candidate outcomes in inventory order. B2 eagerly refuses
  duplicate names or unsupported signatures across the full captured
  top-level free-function inventory, including unreachable candidates; it
  does not choose a winner or assert Crystal language legality. B3 initially
  has an execution claim only for the measured two-unit typed increment
  witness until broader behavior is measured; the compiler remains generic
  within the admitted scalar profile. Helper initialization and other side
  effects remain unsupported in this profile.
- Do not concatenate file bytes, synthesize a combined syntax tree, reparse a
  merged source, erase `require` ownership, or publish an executable after a
  failed capture, parse, bind, lower, or backend step. Publish from a fresh
  staging directory only after backend success, using the existing atomic
  staging/rename pattern in `NativeSliceCompiler`.

## RED, bounded verification, and adversary checks

Keep the lower-only B2 result and executable B3 result as separate gates. The
initial B2 semantic RED ran as
`owner-static-project-native-b2-20261008-01`: 8 examples, with all 7 existing
B1 examples passing and the ready-program success assertion failing at
`spec/native/project_native_compiler_spec.cr:546`. Record SHA is
`89e2dea2b98117f6f574d7ad7347448019d845fa4c06af271e7ce57a6be625d5`; it binds
the stable 2,386-input snapshot
`7b333fb4e97538160fb480ac8f7b9b4d26b3515fd649b497f3649c685e74edb2` at HEAD
`62db494`. This is the B2 capability RED only. Focused run
`owner-static-project-native-b2-20261008-07` later passed 17 examples with no
failures, errors, or pending examples at HEAD
`62db49485853ae6fc322356ed477aa69c0971ef5`; its 2,395 inputs were stable at
snapshot `fb9600c09951462b04fdfb9d1659cee90414ef24b71903f8aacdf931fd9ebde2`,
record SHA `ec4f1c7185c84f3c16e464f8e0324a9260958a9f91c860db5ecfa4458726438b`.
This is historical focused evidence for the lower-only source issuer. Budget
RED08 later found a `ScalarCompileBudget` subclass could override charging and
bypass the aggregate bound; focused07 did not cover that discriminator.
Focused09 then passed 18 examples, including rejection at both direct issuer
and facade; record SHA `2dfef0fe05ff4187875fe1436628f3c273919b4aeb7b05679a4361e740fb1617`,
stable 2,395-input snapshot `9bddce484b18507dcfcde0366d33b55c7f8db3a42d52a60ed1b501668625d558`
at HEAD `62db49485853ae6fc322356ed477aa69c0971ef5`. This run does not emit or
execute code. Format04 failed only on `project_scalar_program.cr` formatting.
The final exact five-path format gate passed with zero output on the stable
2,395-input snapshot `52e380a6e07451b66eccb356e376c62b7a92ba4b4d9bc2fc34bc280500a5d72b`
at HEAD `62db49485853ae6fc322356ed477aa69c0971ef5`; record SHA
`c17330cabed188812b87a6f8a0c50e7360bd6b3dfb8601571fe079a29fd7e7d4`,
preflight SHA `5feeea5971957f7b9af1e176b665030bd34eada2b327f785b91667f0d9219d14`.
The post-format dynamic full gate passed 79 specs and 1,225 examples with no
failures, errors, or pending examples on the same stable 2,395-input snapshot
`52e380a6e07451b66eccb356e376c62b7a92ba4b4d9bc2fc34bc280500a5d72b` at HEAD
`62db49485853ae6fc322356ed477aa69c0971ef5`; record SHA
`25b5f1fb0c0a70267c2aa08e0ac97c73d9d901c22b94da5af21e7f27986e9270`,
preflight SHA `4665cc73515449975c4fbab75ced2ab3f9c36b042f302ff976b57e2ea0874eb6`.
The exact five-path format gate also passed at that snapshot; record SHA
`c17330cabed188812b87a6f8a0c50e7360bd6b3dfb8601571fe079a29fd7e7d4` and
preflight SHA `5feeea5971957f7b9af1e176b665030bd34eada2b327f785b91667f0d9219d14`.
The full roster contains the same 18 B2 project-lowering examples; focused09
is preserved as the focused-mode pass before the whitespace-only format
adjustment. Stale focused preflights 02/04, compile-failure attempts 03/05,
the executed failure06, and format04 remain historical lineage, not
successful gates; their record and preflight identities are indexed in the
[B2 evidence packet](../.landmark/evidence/project-scalar-lowering.json).
A missing-symbol compiler error or parser/compile failure is not a valid B2
RED.

B2 adversary cases must distinguish:

- require-filter coverage and exact literal, span, consumer key/revision,
  resolution, target, and authored per-consumer order, while retaining global
  DFS edge ordinals separately from unit discovery order;
- foreign project/unit/revision/arena/slot refs, mismatched function owner,
  caller, declaration, signature, or call site;
- closure-wide duplicate names and unsupported signatures, including unused
  candidates, plus helper initialization or other unsupported dependency
  declarations;
- stable full-inventory `FunctionRef` slots with sparse reachable body
  records and separate later transport slots;
- recursive and repeated calls, deterministic source-order traversal, one
  publication per body, and shared-budget exhaustion across graph/inventory
  work, emitted nodes, every call, reached records, validation visits, and
  published bodies;
- structured refusal with no partially published program, preserving the
  owning call-site origin and optional `ProjectCallResolutionFailureKind`
  alongside the underlying `NativeDiagnostic`.

B3's exact-source Pin observation and candidate run remain distinct
observations: Pin accepts the 40-byte root plus 53-byte helper with empty
output, while a separately owned 56-byte Pin value harness emits
`VALUE 42\n`. The candidate compiles the exact 40/53-byte pair and a separate
candidate-only harness observes 42. This is not same-source stdout parity.
The sparse-nested runtime guard separately checks that original inventory
slots `[0,1,2]` map only reachable refs `[1,2]` to dense transport slots
`[0,1]`, and that nested calls return 42; it has no Pin comparison.

The final focused04 gate passed 26 examples, the dynamic full06 gate passed
79 specs / 1,233 examples, and format07 passed the exact seven `.cr` paths
with empty output. Full06 and format07 share the stable 2,398-input snapshot
`f4f29c9c1cf30dd9aee4d0e2afaa7a3427e79e8591343213a08ee62474294e47` at
precommit HEAD `3c8588f8eefa9e141508ce53959b40d8bb7b55b3`; focused04 has its own
stable recorded snapshot. The standalone project compile accepted two units
and one edge and published a fresh artifact; its candidate harness exited 0
with `VALUE 42\n` and empty stderr. Four same-policy attempts (pinned Crystal,
an identical copy, shell, Python) each received the expected path-bearing
`execvp` denial, exit 71. This is evidence for these controls under the
manifested macOS arm64 debug policy, not a universal no-delegation proof.
Earlier REDs, compile failures, a formatting failure, and an initial
incomplete denial run remain historical in the [B3 packet](../.landmark/evidence/project-native-emission.json).

The standalone path is internal API only: no multi-unit CLI or release-mode
project runtime was added. The execution claim does not extend to arbitrary
require graphs, required-unit initialization order, runtime cycles, or broad
Crystal behavior. The next frontier is parser qualification and complete
normalized AST comparison over the actual product require closure, followed
by semantic and runtime closure. Full Crystal 1.21.1/stdlib compatibility
and `S0 → S1 → S2 → S3` remain open; no S1 receipt exists.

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
