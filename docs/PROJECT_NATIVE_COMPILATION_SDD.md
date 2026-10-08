# Project-Native Compilation Frontier SDD

**Status: B1 VERIFIED only within its measured source-ownership, ordered
top-level inventory, and caller-bound scalar-resolution profile; B2/B3 remain
PROPOSED.** The remaining proposal covers project lowering and native entry
from an already captured and parsed source closure. B1 admits no lowering,
emission, runtime behavior, CLI change, or bootstrap result. Its exact code,
fixture, gate, and receipt bindings are indexed in the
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
signature. Project body lowering and emission from that multi-unit binding
remain unimplemented.

## Proposed vertical

The eventual end-to-end B2/B3 falsifier is a two-unit local-require program.
B1 first establishes source ownership and a bounded free-function inventory;
it does not lower, emit, or execute this program. The helper contains a single
typed scalar declaration; the root requires that helper and calls it:

```crystal
# lib/increment.cr
def increment(value : Int32) : Int32
  value + 1
end

# main.cr
require "./lib/increment"
increment(41)
```

The candidate must capture and parse both exact revisions, bind the root call
to the helper definition, lower the body and root expression, emit a fresh
native artifact, and execute to integer value `42`. The helper has no
executable top-level statements, so this candidate slice does not implement
general required-unit initialization. The observed S0 increment fixture did
add `puts "VALUE #{increment(41)}"` to its root file to expose the value; it is
not byte-identical to the user program above and does not establish same-source
candidate parity. Keep that S0 observation and any value-reporting wrapper
separately bound; never flatten the closure or rewrite the user's source to
match a harness. The existing native test harness prints tagged output
such as `VALUE 42\n` ([llvm_scalar_backend.cr:671-707](../src/adamas_v2/native/llvm_scalar_backend.cr));
the oracle comparison must normalize this test harness result to the integer
value. It must compare compile acceptance, process status, value, stderr, and
diagnostic range where applicable against pinned Crystal 1.21.1 (`S0`). It must
not claim byte-identical stdout between different test wrappers.

## Ownership-preserving project model

Add a project semantic layer over `ParsedSourceSnapshot`; do not concatenate
unit bytes, synthesize a combined syntax tree, or reuse a `NodeRef` in another
unit's arena.

- Seal a fresh project identity from the ready snapshot. Preserve each
  `CapturedUnit` key, discovery ordinal, revision, content digest, and its
  exact `ParseResult`/`SyntaxTree`. Validate that the parse map, unit key,
  revision identity, tree revision, and captured digest still agree before
  semantic work and before publishing IR.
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

Pin the following failures to `S0` acceptance, diagnostics, ranges, and phase:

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

The eventual executable B2/B3 vertical is limited to one stable local-require closure with a root
unit, one declaration-only helper unit, unique top-level free-function names,
explicit positional scalar parameters/results already supported by the native
slice, and an exact positional call whose body and arguments use admitted
scalar expressions. It does not claim overload resolution, generics, macros,
nominal method lookup, arbitrary top-level initialization, external/stdlib
linking, FFI, closures, dynamic dispatch, or broad language compatibility.
Those are future capability increments, not permanent language exclusions.
The bounded S0 cycle behavior is a compatibility obligation even though it is
outside the initial declaration-only native slice. Slice A covers measured
include-once capture and nominal replay only; runtime output order and
multi-unit native execution remain open.

## Verification and rollback

B1 passed its focused gate (7 examples), the dynamic full gate (79 specs,
1,214 examples), and the exact four-path format check. All three receipts bind
the same 2,384-input snapshot at precommit HEAD
`880285a294532f7da9be3e908292adb2dc9f2ca9`; the evidence packet records the
five source/spec/tool files and 13 fixtures. There was no B1 RED attempt and no
formatter mutation. These checks establish only source ownership, ordered
inventory, and bounded call-binding behavior; the requirements below apply to
the future executable B2/B3 vertical.

The bounded S0 probes have fixed the fixture-specific require order and
once-only behavior, helper visibility, tested duplicate/overload behavior, and
missing/arity/type diagnostic locations. Before implementation, the remaining
comparison is a fresh candidate observation of the expression-only user
program above against the pinned oracle using the same captured source bytes.
Any wrapper used only to expose the S0 value must be separately identified,
hashed, and kept outside the user's source ownership; compare the normalized
integer result `42`, exit status, stderr, and diagnostics without claiming
identical raw stdout or changing/flattening the source closure.

The implementation DoD requires focused tests for the success path and each
admitted failure above, repeated/cyclic require replay, plus existing
CompileSession, scalar-function, and native-slice specs. Add hostile checks for
same-slot references from another arena/project, mutated or stale source
snapshots, declaration-order perturbation, and call bindings whose
target/signature does not match the owned declaration. Run the exact scoped
Crystal format check, focused specs, and current full suite; run the pinned `S0`
differential on the same captured source bytes. For the executable claim,
place a process monitor around compiler and generated program, with a positive
control for upstream-Crystal invocation. Source grep alone cannot establish
runtime absence of hidden delegation.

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
