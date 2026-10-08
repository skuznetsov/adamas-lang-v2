# Project-Native Compilation Frontier SDD

**Status: B1 VERIFIED only within its measured source-ownership, ordered
top-level inventory, and caller-bound scalar-resolution profile; B2 is
VERIFIED only within the source-only lower-only issuer profile and recorded
focused/full/format gates. B3 is VERIFIED only for the internal
`ParsedSourceSnapshot` project API and measured admitted scalar profile:
focused04 passed 26 examples, and the post-format dynamic full and exact
seven-path format gates passed 79 specs / 1,233 examples at their recorded
bindings. It includes the exact two-unit increment witness and a separate
candidate-only sparse-nested runtime guard. The standalone observation used
the manifested macOS arm64 debug profile and a candidate-only value harness.
It does not add a multi-unit CLI, release-mode project runtime, or broad graph
execution. Exact bindings and receipts are indexed in the
[project-native emission packet](../.landmark/evidence/project-native-emission.json).
B1 admits no lowering, emission, runtime behavior, CLI change, or bootstrap
result. Its exact code, fixture, gate, and
receipt bindings are indexed in the
[project-function inventory packet](../.landmark/evidence/project-function-inventory.json).
The repository goal remains full Crystal 1.21.1 and standard-library
compatibility followed by `S0 → S1 → S2 → S3`, as defined in
[BOOTSTRAP_SDD.md](BOOTSTRAP_SDD.md).

Six bounded pinned-Crystal observations now inform this proposal; their exact
input, pin, and receipt bindings are indexed in
[`project-native-s0-observations.json`](../.landmark/evidence/project-native-s0-observations.json).
They constrain this vertical but do not admit `S1`, claim broad Crystal
compatibility, or establish candidate parity.

## Problem and current boundary

`CompileSession` accepts a caller-supplied `SourceProvider`,
`SingleUnitParserPort`, and budget. It captures each source revision, parses
that exact revision, records local-require edges, and publishes a
`ParsedSourceSnapshot` as ready only when the captured local-profile closure is
stable and every captured unit has a complete parse
([compile_session.cr:15-25, 28-68, 403-407](../src/adamas_v2/compiler/compile_session.cr);
[compile_session_types.cr:158-203, 205-294](../src/adamas_v2/compiler/compile_session_types.cr)).
The ready state means that input is available to semantic work; it does not
mean names, types, calls, or code generation are complete.

The existing semantic project index validates the parsed snapshot and seals a
nominal declaration inventory, but ordinary type-path lookup is explicitly
`Unknown` ([project_nominal_index.cr:8-48](../src/adamas_v2/semantic/project_nominal_index.cr);
[project_nominal_query.cr:91-114](../src/adamas_v2/semantic/project_nominal_query.cr)).
The native slice starts again from one `SourceRevision`, parses one tree, and
lowers that tree ([native_slice.cr:28-75](../src/adamas_v2/native/native_slice.cr)).
`ScalarProgram` and its function records validate one revision and one source
tree, including each definition reference
([scalar_program.cr:99-157, 172-229](../src/adamas_v2/native/scalar_program.cr)).
`ScalarProgramLowerer` indexes top-level functions in that same tree and its
resolver binds local name, arity, and scalar types
([scalar_function_lowering.cr:10-18, 80-190](../src/adamas_v2/native/scalar_function_lowering.cr)).
B1 now seals source ownership, inventories captured top-level free-function
candidates, and binds a caller to a unique explicitly supported scalar
signature. B2 lowers and publishes a bounded lower-only program from that multi-unit
binding. B3 now emits and executes within the measured internal project API
and scalar profile described below.

## Verified B2 boundary and measured B3 vertical

B2 is VERIFIED only as a lower-only step over a ready
`ParsedSourceSnapshot`: it publishes an immutable project scalar program
with source-qualified root and reachable function trees, but no executable.
The first B3 execution witness remains the
two-unit local-require program below. B1 establishes source ownership and the
full captured free-function inventory; it does not lower or execute either
step. The helper contains a single typed scalar declaration; the root requires
that helper and calls it:

```crystal
# lib/increment.cr
def increment(value : Int32) : Int32
  value + 1
end

# main.cr
require "./lib/increment"
increment(41)
```

B2 must authenticate the root and ordered require graph, validate the complete
closure inventory, and bind each static call to an exact owned declaration
before it publishes the immutable lower-only program. The first B3 witness
must preserve both captured source revisions and emit a fresh native artifact.
The initial B3 execution claim is limited to this witness and integer value
`42` until broader behavior is measured; the compiler remains generic within
the admitted scalar profile. Its helper has no executable top-level
statements, so it does not implement general required-unit initialization or
runtime order for arbitrary graphs. Lowering a bounded graph with no dependency
effects, including a declaration-only require cycle, proves neither runtime
initialization order nor cycle execution semantics.

The Pin expression-only observation accepts the exact 40-byte root and
53-byte helper with exit 0 and empty output. Pin's separate 56-byte
harness-owned root, with the same helper and require edge, emits `VALUE 42\n`;
these are distinct observations, not same-source stdout parity. The candidate
compiled the exact 40/53-byte pair through the internal project API, published
a fresh artifact, and the candidate-only value harness returned integer 42.
The separate `sparse-nested` candidate guard checks original inventory slots
`[0,1,2]`, reachable slots `[1,2]`, dense backend slots `[0,1]`, nested calls,
and `VALUE 42\n`; it has no Pin parity claim. Neither witness establishes
runtime initialization order for arbitrary required units or cycles.
The measured standalone path is debug-only under the manifested macOS arm64
profile. No release-mode project run, multi-unit CLI, stdlib linking, or broad
graph execution is admitted.

## Ownership-preserving project model

Add a project semantic layer over `ParsedSourceSnapshot`; do not concatenate
unit bytes, synthesize a combined syntax tree, or reuse a `NodeRef` in another
unit's arena.

- Extend the existing project source seal with the exact validated
  `ParsedSourceSnapshot`, root key, and ordered resolved require edges. Preserve
  each `CapturedUnit` key, discovery ordinal, revision, content digest, and its
  exact `ParseResult`/`SyntaxTree`. Validate that the parse map, unit key,
  revision identity, tree revision, and captured digest still agree before
  semantic work and before publishing IR. This narrow B2 extension belongs in
  `project_source_origin.cr`; it does not create another graph validator.
- Represent every syntax origin with a qualified reference containing the
  project identity, `SourceUnitKey`, `SourceRevision` identity, `ArenaId`, and
  `NodeRef`. Resolve it only through that unit's owning parse tree, using the
  existing validate-before-index pattern from
  [project_nominal_query.cr:43-57](../src/adamas_v2/semantic/project_nominal_query.cr).
  A same-number node reference from another tree or another project is
  foreign.
- Build a declaration inventory before lowering bodies. Each declaration
  fact retains its qualified definition/name/signature spans and parsed
  parameter/result syntax. Use an explicit lookup result (`Unknown`, absent
  within a complete inventory, one candidate, or multiple candidates); never
  let hash iteration order choose a winner.
- Bind each call site to an opaque, project-owned function ID and retain the
  source-qualified call site, target declaration, selected signature, and
  argument/result types. Recheck project owner and slot at every lookup, as
  `FunctionRef` does for a single program
  ([scalar_call_target.cr:6-68](../src/adamas_v2/native/scalar_call_target.cr)).
- Reuse scalar expression/body lowering where its input remains one unit's
  tree, but replace the same-tree-only call lookup at a narrow resolver seam.
  Publish a separate immutable project scalar program that contains qualified
  origins and project-owned call IDs. Do not weaken `ScalarProgram`'s current
  same-revision/same-tree validation to force multiple source units through
  it.
- Seal a project emission plan against that exact project program. Map
  project-owned function IDs to deterministic backend transport symbols only
  after all reachable definitions and calls validate. Keep source names and
  source-unit paths out of backend authority. The current backend emits
  callable bodies as internal LLVM functions and owns the external `main`
  wrapper ([llvm_scalar_backend.cr:243-260, 654-707](../src/adamas_v2/native/llvm_scalar_backend.cr));
  project helper functions must remain internal unless a separate ABI design
  explicitly admits exports.

This boundary should compose with later declaration kinds and semantic facts:
qualified source origins, a sealed project owner, declaration/signature facts,
typed call bindings, and a backend-only emission map are reusable primitives.
The initial vertical is not a name-based special case for `increment`.

### B1 source ownership and inventory contract

B1 seals source ownership before it inventories declarations. The implementation
adds `ProjectSourceOwner`, `ProjectSourceOrigins.seal(parsed,
budget : ProjectNominalIndexBudget)`, one per-unit `Origin`, and a
`ProjectSourceRef` carrying the seal owner, unit key, source revision, arena
identity, and node reference. The seal must call the existing private
`ProjectNominalInputValidator.validate` in the same `AdamasV2` namespace. That
validator already checks bounded capture/parse correspondence, require-edge
geometry, root reachability and order, digests, node/event limits, and depth.
Reuse its validated input read-only; do not route through
`ProjectNominalIndexBuilder` or nominal registration, and do not create a
second project-graph validator.

Resolve a `ProjectSourceRef` by checking the project seal owner first, then its
unit, revision, arena, and slot against that unit's exact parse tree. Two
independently sealed owners over the same parsed tree must reject one
another's references. Build deterministic origins by unit discovery ordinal
and authored node/source order; these IDs are stable inventory order only,
not Crystal's future duplicate-declaration precedence. The inventory records
all captured top-level free-function candidates in that order, preserves
same-name candidates, and distinguishes `Unknown`,
`AbsentWithinCapturedTopLevelFreeFunctions`, `Unique`, and `Multiple` without
choosing a winner by hash order. It owns a `FunctionProgramOwner`; every
function reference validates that owner and its slot before table access.

`ProjectCallResolver` is bound to a caller `Origin` and rejects a caller from
another seal at construction. It may bind only one unique candidate whose
parameter and result types are explicit and supported scalar types. A missing
name or wrong-arity diagnostic for a call in the root remains qualified to
the root revision. `Multiple`, unsupported signatures, and lookup states
outside the bounded inventory remain explicit candidate-unsupported or
unknown outcomes; they never select a candidate or masquerade as a Crystal
language error. B1 stops at source-qualified inventory and call-binding facts:
no body lowering, native artifact, runtime value `42`, or `S1` result belongs
to its claim.

### B2 lower-only project program contract

B2 is **VERIFIED only within the source-only lower-only issuer and current
focused/full/format evidence below**. It consumes the prebuilt immutable B1
source seal and function inventory. The implementation retains the exact
validated `ParsedSourceSnapshot`,
root, and complete ordered resolved-require edge array in that sealed input;
keep B1's public seal/inventory APIs unchanged. The global edge ordinals
represent DFS encounter order; unit `discovery_ordinal` is a separate
ordering axis and must not be substituted for edge order. Match each authored
`Require` node by literal and source span to its exact consumer unit
key/revision and resolution/target in that unit's original ordered edge
subsequence. Any derived unit filter must preserve authored per-consumer
order and refuse unmatched, missing, duplicated, or mismatched entries while
retaining the full original edge array. Publication checks these exact
retained associations; it does not reread source paths. Consume the already
validated B1 result; do not reparse sources or create another graph validator.

The temporary B2 profile admits only bounded validated local graphs whose
top-level declarations are free functions and validated `Require`s.
Function names across **all** captured top-level free-function candidates
must be unique, and every signature must explicitly use supported `Int32` or
`Bool` parameter and result types. Distinct overload signatures are refused
too. The inventory retains duplicate and unsupported facts, but B2 refuses
the project rather than choosing a candidate or silently dropping a fact.
Perform this closure-wide admission eagerly, before lowering the root or
following reachability, so an unused duplicate or unsupported signature also
refuses.
The root may also contain already-admitted scalar statements. Dependency units
may contain only free-function declarations and validated `Require`s;
non-function declarations and executable helper statements are refused.

Lowering is not execution. The lower-only representation may consume any
bounded validated local graph in this profile, including declaration-only
require cycles. Keep the complete inventory's `FunctionRef` owner and slots
stable when only reachable bodies are lowered; sparse body records remain
keyed by those original refs. Any later emitter assigns separate contiguous
transport slots and must not renumber the inventory. A deterministic work
queue follows static calls in source order, marks each function ref reached
before enqueueing it, validates every call site against its exact caller
origin, target ref, arity, and supported argument/result types, and
lowers/publishes each reached body at most once. Repeated and recursive calls
still validate and consume per-call budget.

`ScalarLowerer` erases the `ProjectCallResolutionError` subtype at its current
seam. B2 must retain the owning call-site `Origin` and optional exact
`ProjectCallResolutionFailureKind` through a project resolver adapter or
equivalent state. The surfaced `NativeDiagnostic` remains the underlying
scalar diagnostic; this does not claim complete Crystal diagnostic semantics
and must not require changing shared scalar-lowering code.

Raw-tree public construction is outside the publication boundary. A public
`ProjectScalarProgram.lower(origins, inventory, exact_root, budget)` creates
the exact private lowering engine internally, obtains a private unpublishable
draft, validates it, and only then privately constructs the program;
`ProjectScalarProgramLowerer.lower` is a thin facade. Do not expose a factory
that accepts arbitrary `ScalarTree`s, root refs, or body maps. Source-span
matching alone is not semantic provenance: root source inspection found that
a raw-tree publish path could publish a forged association for `1 + 2 * 3`
corresponding to `9` rather than `7`. This refutes that public issuer route,
not issuer-controlled normal lowering. The validator checks structure,
ownership, and admission invariants of the issuer-created draft; it is not an
independent semantic-equivalence proof for arbitrary raw IR. A separate
precedence regression parses `1 + 2 * 3` through the source-only issuer and
checks the normal lowering shape (`AddChecked` with a `MultiplyChecked` right
child). That selected source witness does not establish semantic preservation
for arbitrary caller-supplied IR.

One existing `ScalarCompileBudget` instance covers B2 work over the already
sealed B1 inputs: B2 admission, visits and copies, publication validation,
every emitted scalar node, every static call, each first-reached function
record, and each published body. The injected budget must be exactly
`ScalarCompileBudget`; reject subclasses before constructing the lowering
engine or invoking any budget method, so overridden no-op charging cannot
bypass accounting. Keep the existing budget API unchanged. Charge work before
large derived allocations where feasible; no per-unit or per-function reset is
allowed. It does not retroactively charge completed capture, parse, seal
validation, or B1 inventory construction. Any exhausted budget, owner/ref/signature mismatch,
bad graph filter,
unsupported declaration, duplicate name, or lowering failure returns a
structured refusal and publishes no partial program. Publish the immutable
`ProjectScalarProgram` only after the selected root, reached bodies, and
cross-unit call bindings validate. This proves a bounded representation, not
the runtime initialization order of a cyclic or multi-unit program.

## Evaluation, errors, and immutable inputs

The project compiler accepts only a snapshot whose readiness is
`ReadyForSemanticPhase`; missing, rejected, changed-during-capture, and
over-budget outcomes propagate without semantic publication. Slice A now
resolves active local-require back-edges to their already captured target for
the measured four-unit/six-edge graph, preserving every ordered edge encounter
without another capture/parse or a terminal `Cycle` / `RequireCycle`. Focused
(47 examples), dynamic full (78 specs / 1,207 examples), and exact four-path
format gates passed at the recorded dirty source bindings; the RED and
historical formatter delta are indexed with them in the
[require-once compatibility packet](../.landmark/evidence/project-require-once-compatibility.json).
This does not establish arbitrary require-graph behavior, candidate runtime
order, or multi-unit native execution. Recheck that every local-require edge targets a unit in the same captured
snapshot. Preserve authored root statement order and each
`LocalRequireEdge.ordinal` / unit `discovery_ordinal`; never derive execution or
declaration precedence from a `Hash` traversal. The first native vertical may
remain limited to a declaration-only helper and refuse or report unknown for
unsupported required-unit side effects; it must not silently discard them.

## Bounded S0 observations

The six fixture outcomes and primary-source anchors are recorded in the linked
evidence packet. Within those exact fixture bytes, pinned Crystal 1.21.1
establishes:

- A top-level free function in a required helper is visible to the root call;
  the wrapped increment fixture builds and prints `VALUE 42`. Its root source
  contains `puts`, so this is a cross-unit observation, not parity for the
  expression-only user program shown above.
- Requires execute in depth-first encounter order and each file is included
  once. A repeated root require and a back-edge in `root → a → c → a` terminate;
  the fixture prints `A`, `C`, `B`, `ROOT` in that order.
  This printed trace is Pin-only evidence from those exact fixture bytes. The
  candidate cycle test uses separate top-level string-literal body markers
  admitted by the current parser and asserts parse/capture/edge/replay state,
  not candidate runtime or output order. The bounded candidate capture/replay assertions are indexed in the require-once compatibility packet; the Pin print trace remains Pin-only evidence.
- In the tested two-file declaration sequence, a later identical
  `replace(Int32)` definition supplies the result `2`; distinct
  `choose(Int32)` and `choose(String)` definitions dispatch to `10` and `20`.
  This pins the tested duplicate/overload behavior only; the first candidate
  slice may refuse overloads as a temporary capability boundary.
- The captured missing-require, wrong-arity, and wrong-argument-type cases
  fail during build with pinned diagnostics at `main.cr:1:1`, `main.cr:2:15`,
  and `main.cr:2:20`, respectively. Exact streams and hashes are in the packet.

These observations do not settle nested-directory or module visibility,
external or standard-library resolution, overload ambiguity and general
strictness, scalar conversions, arbitrary initialization effects, ABI/linkage,
or all diagnostic phases. No observation here admits `S1` or claims the
full-language contract.

These cases remain open oracle questions before any broader B3 parity claim.
B2 preserves exact inventory facts and refuses unsupported/duplicate entries;
that candidate refusal does not establish Crystal's acceptance, precedence,
diagnostics, ranges, or phase:

- duplicate declarations and overload sets: preserve encounter order and
  implement Crystal-compatible selection, or reject the narrow vertical as
  temporarily unsupported; never silently choose the first candidate. The S0
  fixture above specifically observes later identical-signature replacement
  and two distinct scalar overloads;
- absent target in a complete inventory versus unknown target in an incomplete
  snapshot; the latter must not become a false unresolved-name diagnostic;
- wrong arity, incompatible argument type, incompatible result use, and
  unsupported signature forms;
- missing, external, unsupported, or over-budget `require` closure. A local
  repeated/cyclic require is not an S0 failure; it must be represented as an
  already-included back-edge in the captured project model;
- stale/mismatched parse result, revision, unit, tree, arena, digest, project
  identity, call-site owner, declaration owner, or project function ID.

Compilation consumes the immutable captured revisions, not a reread of paths.
Changing a file after capture cannot splice new bytes into an old snapshot. A
request for current disk contents must start a new `CompileSession`; a parse
result from the old snapshot cannot be paired with new captures. Failures
publish diagnostics with the owning unit, revision, phase, and validated
source range, and publish no executable.

## Admission boundary

B2's lower-only profile accepts a bounded validated local graph with unique
top-level free-function names and explicit supported `Int32`/`Bool` signatures
across the full captured closure. This closure-wide check is eager: an unused
duplicate or unsupported signature refuses the project before reachability
lowering. The root may contain admitted scalar statements; each dependency
unit is limited to free-function declarations and validated `Require`s.
Duplicate or unsupported inventory entries remain preserved as facts. B2 may
lower declaration-only require cycles, but it makes no runtime
initialization-order claim. B3's initial executable claim is narrower: the
exact two-unit `increment(Int32) : Int32` witness shown above, with a
declaration-only helper and one admitted root call, until broader execution is
measured separately.

Neither slice claims overload resolution, generics, macros, nominal method
lookup, arbitrary top-level initialization, external/stdlib linking, FFI,
closures, dynamic dispatch, or broad language compatibility. These are future
capability increments, not permanent language exclusions. Slice A covers
measured include-once capture and nominal replay only; runtime output order
and general multi-unit native execution remain open.

## Verification and rollback

B1 passed its focused gate (7 examples), the dynamic full gate (79 specs,
1,214 examples), and the exact four-path format check. All three receipts bind
the same 2,384-input snapshot at precommit HEAD
`880285a294532f7da9be3e908292adb2dc9f2ca9`; the evidence packet records the
five source/spec/tool files and 13 fixtures. There was no B1 RED attempt and no
formatter mutation. These checks establish only source ownership, ordered
inventory, and bounded call-binding behavior; the requirements below describe
the verified lower-only B2 boundary and the separately measured B3 slice.

The bounded S0 probes have fixed the fixture-specific require order and
once-only behavior, helper visibility, tested duplicate/overload behavior, and
missing/arity/type diagnostic locations. B2's success DoD is focused
publication of a ready immutable lower-only program from the exact captured
source graph, plus the closure-wide admission, ownership, order, budget, and
no-partial-publication falsifiers. It does not emit or execute code.

The initial B2 semantic RED has run as
`owner-static-project-native-b2-20261008-01`: 8 examples, with all 7 existing
B1 examples passing and the B2 ready-program success assertion failing at
`spec/native/project_native_compiler_spec.cr:546`. Its record is
`89e2dea2b98117f6f574d7ad7347448019d845fa4c06af271e7ce57a6be625d5`; the
2,386-input snapshot is
`7b333fb4e97538160fb480ac8f7b9b4d26b3515fd649b497f3649c685e74edb2` at
`62db494`. This is the intended lower-only capability RED, not a B2 GREEN or
evidence of native output, runtime order, or bootstrap progress.

The focused implementation run
`owner-static-project-native-b2-20261008-07` passed 17 examples with no
failures, errors, or pending examples at the same precommit HEAD
`62db49485853ae6fc322356ed477aa69c0971ef5`. Its 2,395 bound inputs were stable
at snapshot `fb9600c09951462b04fdfb9d1659cee90414ef24b71903f8aacdf931fd9ebde2`;
record SHA is
`ec4f1c7185c84f3c16e464f8e0324a9260958a9f91c860db5ecfa4458726438b`. A later
adversarial test found that a subclass of `ScalarCompileBudget` could override
charging and bypass the aggregate bound: budget RED08 passed 18 examples with
one expected-false assertion failing because the no-op subclass was accepted.
RED08 is record
`4da897ff48395697739ee49d2c094672c554d787405ddfb85bd425eefe9d87ec` on stable
snapshot `88ecc6cde7497451b56bae6dc6a028c55bed554d2412cb6f02f4bea173db353e`
at HEAD `62db494`. Focused09 then passed 18 examples with no failures, errors,
or pending examples at HEAD `62db49485853ae6fc322356ed477aa69c0971ef5`, stable
2,395-input snapshot `9bddce484b18507dcfcde0366d33b55c7f8db3a42d52a60ed1b501668625d558`;
record SHA `2dfef0fe05ff4187875fe1436628f3c273919b4aeb7b05679a4361e740fb1617`.
Its regression checks both direct issuer and facade rejection before invoking
accounting. The focused runs alone do not establish semantic equivalence for
arbitrary IR, native emission, or execution; B2's scoped VERIFIED status also
depends on the final full and exact-path format gates below. An earlier format attempt failed only on formatting in
`project_scalar_program.cr`. The final exact five-path format gate passed with
zero output on the stable 2,395-input snapshot
`52e380a6e07451b66eccb356e376c62b7a92ba4b4d9bc2fc34bc280500a5d72b` at HEAD
`62db49485853ae6fc322356ed477aa69c0971ef5`; record SHA
`c17330cabed188812b87a6f8a0c50e7360bd6b3dfb8601571fe079a29fd7e7d4` and
preflight SHA `5feeea5971957f7b9af1e176b665030bd34eada2b327f785b91667f0d9219d14`.
The final dynamic full gate passed 79 specs and 1,225 examples with no
failures, errors, pending examples, timeout, or output cap at the same stable
2,395-input snapshot and HEAD. Record SHA is
`25b5f1fb0c0a70267c2aa08e0ac97c73d9d901c22b94da5af21e7f27986e9270`,
preflight SHA `4665cc73515449975c4fbab75ced2ab3f9c36b042f302ff976b57e2ea0874eb6`,
and elapsed time was 62.43 seconds. Focused09 predates the whitespace-only
format adjustment; the final full gate includes the same 18 project-lowering
examples on the post-format source bytes. Root adversary review was ROBUST
within the source-only issuer and lower-only scope: raw-tree publication was
refuted, the no-op budget subclass was rejected before charging, and no
partial program is published on tested failures. These gates establish neither
arbitrary-IR semantic equivalence nor native execution, runtime require order,
value `42`, full Crystal compatibility, or `S1`.
The compact lineage and measured source/fixture bindings are indexed in the
[B2 scalar-lowering packet](../.landmark/evidence/project-scalar-lowering.json).
Intermediate stale preflights, compile failures, and the corrected executed
failure are preserved there as history, not promoted to passing evidence.

B3's final focused, full, and format gates and its standalone candidate
observation are recorded in the [emission packet](../.landmark/evidence/project-native-emission.json).
The observation compiled two captured units and one require edge, then ran the
fresh artifact to `VALUE 42\n`, exit 0, empty stderr. Under the same declared
process policy, attempts to launch pinned Crystal, an identical Crystal copy,
the shell, and Python each failed with the expected path-bearing `execvp`
denial (exit 71). This supports the observed boundary for these commands and
this manifested profile; it is not a general platform or no-delegation proof.
Earlier sandbox feasibility failures and the first observation's incomplete
denial sequence remain separately labeled history in the packet.

The next frontier is parser qualification and full normalized AST comparison
over the actual product require closure, followed by semantic and runtime
closure. Historical literal/header-local source counts are not a current
stdlib or bootstrap census. Refresh the actual product source set and its
bindings before drawing broader conclusions.

Static inspection currently finds `Process.run` in the native toolchain/backend
for manifest-selected LLVM/assembler/linker operations
([llvm_scalar_backend.cr:88-116, 803](../src/adamas_v2/native/llvm_scalar_backend.cr));
the inspected Adamas source does not itself launch a Crystal compiler. This is
not a runtime no-delegation proof. The current
[`native_slice_cli.cr`](../tools/candidate/native_slice_cli.cr) reads one
source path and invokes `NativeSliceCompiler`; it is not a project compiler
CLI. Do not extend or describe that CLI as multi-unit until the project API
and its end-to-end behavior are independently verified.

Rollback is to remove the project semantic/program/emission bridge and its
tests while retaining the existing `CompileSession`, nominal index, and
single-unit `NativeSliceCompiler` unchanged. This vertical changes no
`CompileSession` default, parser capability, public ABI, dependency, lockfile,
or bootstrap-stage status.

## Open questions and strongest risk

The largest risk is binding a call to a plausible but wrong declaration because
unit order, visibility, overload rules, or target ABI was inferred from the
candidate rather than measured against `S0`. The source-unit qualified owner
and sealed call-binding certificate are the primary falsifiers; if they cannot
prove the exact source/target/signature relation, compilation must stop.

Before widening the vertical, resolve with pinned-source evidence: require
search/visibility semantics across nested directories and modules; top-level
effects beyond the measured stdout fixture; overload ambiguity and general
strictness; compatible scalar type and implicit conversion rules; private
symbol/linkage behavior; and the observable candidate/S0 wrapper contract. A
passing two-unit scalar vertical would establish only one executable
composition through captured sources, project binding, typed scalar lowering,
and native emission. It would not admit `S1`, satisfy full Crystal
compatibility, or close any `S0 → S1 → S2 → S3` gate.
