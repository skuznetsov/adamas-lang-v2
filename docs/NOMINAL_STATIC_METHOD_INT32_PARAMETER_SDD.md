# One typed `Int32` parameter on a nominal static method

**Status:** `VERIFIED` within the measured typed-parameter native slice below.
The claim is precommit and expires when any bound source, compiler, stdlib, or
toolchain input changes; postcommit execution is not claimed.
**Previous frontier:** one direct public `self` method on a captured root
class, with an explicit `Int32` result and zero parameters, can be called from
the root unit across one captured helper `require`.

## Problem and exact witness

The next native cross-unit slice should carry one explicitly typed positional
`Int32` parameter through source authentication, method indexing, call
resolution, scalar lowering, project validation, and emission. The existing
free-function parameter route does not establish this method route: it
authenticates `Parameter` nodes, while this method signature must authenticate
`MethodParameter` nodes. Before this slice, the local nominal index and project
resolver required zero method parameters and zero call arguments;
receiver-call lowering also published no operands.

The primary positive public API witness is exactly two source units:

```crystal
# main.cr
require "./lib/candidate"
Counter.answer(41)

# lib/candidate.cr
class Counter
  def self.answer(value : Int32) : Int32
    value + 1
  end
end
```

The compile harness executes the produced program with stdout exactly
`VALUE 42\n` and empty stderr. Before implementation, the public
compile-and-execute assertion was RED: the method index refused parameterized
methods with `UnsupportedSyntax` before artifact publication. The pinned-S0
run observed that refusal at method-index admission (`method must be explicit
self, zero-argument, and have one body`); the retained RED receipt and streams
bind that historical measurement. Keep the existing zero-argument
`Counter.answer()` execution as an unchanged regression.

## Admitted and rejected surface

Admit only one direct public `def self.name(value : Int32) : Int32` method in a
unique direct root helper class, reached from the root unit through the current
one-helper project profile. The call is one direct, parenthesized receiver
call with one positional `Int32` argument. Its value may be produced by an
already-supported scalar expression; the focused suite includes both
`input = 40; Counter.answer(input + 1)` and a root `increment(40)` helper call
inside the argument. These exercise existing local/arithmetic lowering and
reachable free-function closure; they do not add a new call-graph route. The
method body may use that parameter within the existing scalar-expression
subset. Preserve the separate nominal static method reference lane; do not
turn this into a free-function call.

Keep unsupported: zero or two call arguments for a one-parameter method, a
wrong-typed argument, non-`Int32` parameter types, untyped/defaulted/named/splat
or multiple parameters, generic parameter types, overloads, wrong or ambiguous
owners, implicit dispatch, constructors, instance methods, and transitive
helper-body calls. Preserve the existing generic-parameter guard: a generic
restriction such as `Array(Int32)` remains `UnsupportedSyntax` at the whole
method definition span. A simple `Bool` path reaches the native type gate and
returns `InvalidType` at the `Bool` span. The cross-unit root named-argument
control is refused by the parser before a tree is built; its diagnostic span
contains the colon. This is a tree-free parse refusal, not a native lowering
result. The native `ReceiverMethodNamedCallNativeGuard.make` fixture must use
an otherwise admissible `Int32` result so it reaches `ScalarLowerer#lower_call`,
which rejects the `build(value: value)` `NamedArgument` with
`named call arguments are outside the native scalar lowering slice` at that
owning call span. The native fixture separately retains its
no-output/no-temporary-artifact assertion. Retain owner, result-type,
duplicate-method, and existing zero-argument guards.

This is not general method dispatch, general type checking, overload
resolution, generic support, ProjectHIR inventory expansion, arbitrary call
lowering, full Crystal compatibility, or bootstrap completion. A single
`Bool` parameter, defaults, multiple parameters, and overloads are guard-only
future slices requiring separate falsifiers.

## Source and transport invariants

1. Extract parameters in source order from the exact `MethodParameter` child
   nodes of the authenticated method signature. For this slice require exactly
   one node whose name, name span, `Int32` type child, and `NodeRef` all resolve
   in that method's exact source revision and arena. Reject foreign arenas,
   copied nodes, missing/reordered types, and a free-function `Parameter`
   substituted for a method parameter. At call sites, rebind each lowered
   argument operand to the corresponding authenticated source argument by
   exact source span and type; matching only the scalar value is insufficient.
2. Retain the canonical ordered parameter type(s) in the immutable nominal
   method record alongside its owner proof, signature/body refs, result type,
   and scalar body. `ScalarParameter.syntax_ref` remains the exact source
   reference; do not replace it with a spelling-only or source-ref sidecar.
3. Local and project call resolvers authenticate the exact source receiver,
   method name, and ordered call arguments. They check arity against the
   canonical record and return its parameter types while preserving the
   `NominalStaticMethodRef` target lane.
4. Lower call arguments in order, check each value type, and attach the
   operands to the call node. Program validators compare the exact source
   argument sequence against the canonical ordered method parameters. The
   project inventory, scalar emission plan (`project_scalar_emission_plan.cr`),
   and emission entry must preserve and compare the same canonical signature;
   none may collapse a parameterized method back to the old empty vector.
   LLVM's existing argument/type checks remain defense in depth, not the
   source-ownership proof.
5. The method body parameter slot and its reads must use the exact authenticated
   parameter name/type/reference. Charge budget for new copied parameter facts
   and per-call argument materialization without double-charging source nodes.

## Falsifiers and stop rules

The focused public test first records the parameterized witness as RED, then
must pass after implementation with the exact output above. The unchanged
zero-argument witness must remain green. Fail closed on zero/two arguments,
wrong `Bool` argument, a `Bool` parameter, untyped/defaulted/multiple/generic
parameters, named/splat arguments, duplicate overloads, and wrong owner; no
native output or temporary output artifact may be published on refusal.

Add adversarial checks that a foreign-arena or copied `MethodParameter`, a
copied or foreign source call, and a changed canonical parameter binding are
rejected by the existing constructors/validators before publication. The
highest-risk falsifier is a valid-looking argument whose source ref or type
does not bind to the canonical `MethodParameter` sequence. In particular, the
argument-rebinding attack uses `41; Counter.answer(41)` and replaces only the
call's child with the earlier same-arena `Int32` literal. Its node index is
before the call, so the public nested-reference preflight must succeed; both
program validation and emission validation must then reject it specifically
for the source argument span. This avoids treating a forward-reference refusal
as evidence of argument-source binding.
A separate forged `ScalarParameter` must use a foreign-arena parameter ref
while retaining the valid issuer, owner, method, body, type, and other canonical
metadata, so that it tests parameter provenance rather than issuer rejection.
A generic `Array(Int32)` parameter control must obtain `OwnerContextIssued`
before `NominalStaticMethodIndex.build` preserves the existing whole-method
`UnsupportedSyntax` guard; it must not pass through an unavailable owner
context. The simple `Bool` path control must reach the native type gate and
assert `InvalidType` at the `Bool` span. The tree-free root named-argument
control must assert a nil tree, the owning source revision, and a diagnostic
span containing the colon. The native named-call fixture must give
`ReceiverMethodNamedCallNativeGuard.make` an `Int32` result, then assert
`UnsupportedSyntax` with the exact lower-call message and source range of
`build(value: value)` before asserting that output publication did not occur;
otherwise an earlier result-type refusal could satisfy the test vacuously.
Parser-level untyped, defaulted,
and splat receiver parameters must remain tree-free. An emission-entry mutation
changes only the ordered parameter-type vector while preserving reference,
body, symbol, result, and transport slot, and must be rejected by the nominal
emission validator. Include a positive local-plus-arithmetic call argument so
the admitted existing scalar expression path is exercised.
A passing execution without those ownership checks is insufficient.

The bounded run uses the pinned Crystal 1.21.1 S0 binary and matching stdlib
source with task-owned HOME, temp, and cache under the external run root
`/Volumes/Nata's Data/MLData/adamas-v2/nominal-int32-parameter-20261017-01`.
Record exact source/spec hashes and actual streams around each supervised run.
The DoD is:

1. With pinned S0 and its matching stdlib, run `tool format --check` over the
   exact changed Crystal source/spec paths (the eleven approved production
   files and four owned/authorized spec files), then run the seven focused
   specs: the three nominal-method specs, `spec/native/scalar_call_target_spec.cr`,
   `spec/native/scalar_emission_plan_spec.cr`,
   `spec/native/native_slice_spec.cr`, and
   `spec/native/receiver_method_named_call_guard_spec.cr`.
2. On the same frozen source bytes, run the full pinned `crystal spec` suite;
   bound each command to 300 seconds and retain actual stdout, stderr, exit,
   receipt, and input hashes under the task-owned external root.
3. Require the public witness to execute with stdout exactly `VALUE 42\n` and
   empty stderr, the existing zero-argument witness to remain green, and every
   negative case to refuse before output or temporary native artifact
   publication. The canonical-source and argument-rebinding attacks must be
   rejected by the validators they target.

Rollback is one revert of the exact feature commit containing the approved
production modules, four authorized native specs, this SDD, the compact
evidence packet, and the bounded `FEATURES.md` / `LANDMARKS.md` entries;
`spec/native/native_slice_spec.cr` is included in focused verification but is
not owned for edits. Unrelated dirty files remain untouched. Stop and reopen
the design if a source argument is
accepted after rebinding to a different same-typed literal, a foreign
`MethodParameter` becomes canonical, or a refusal publishes an artifact. This
does not claim S0-to-S3 bootstrap.

## Ownership and implementation seal

The implementation owner is `/root/nominal_scalar_param_design`. Test and
spec ownership is limited to:

- `spec/native/project_nominal_static_method_cross_unit_spec.cr`
- `spec/native/nominal_static_method_index_spec.cr`
- `spec/native/project_nominal_static_method_inventory_spec.cr`
- `spec/native/receiver_method_named_call_guard_spec.cr`

The authorized production touch points are `nominal_static_method_index.cr`,
`project_nominal_static_method_call_resolver.cr`,
`project_nominal_static_method_emission_validator.cr`,
`project_nominal_static_method_inventory.cr`,
`project_nominal_static_method_program_validator.cr`,
`project_scalar_emission_plan.cr`, `project_scalar_lowering.cr`,
`project_scalar_program.cr`, `scalar_emission_plan.cr`, `scalar_lowering.cr`,
and `scalar_program.cr`. The owner must confirm the exact source-node
constructors and keep any additional production changes outside this slice.

## Verified evidence and remaining boundary

The pinned Crystal 1.21.1 public witness compiles and executes across the two
captured units with stdout exactly `VALUE 42\n` and empty stderr. The unchanged
zero-argument witness remains covered. Focused positives also cover a local
plus arithmetic argument and the existing free-function call inside the
nominal argument; these exercise existing scalar expression and reachable
free-function routes, not a new call-graph rule.

V11 ran the pinned `tool format --check` on the eleven production and four
owned/authorized spec paths, the seven-spec focused command, then full
`crystal spec`, each with a 300-second bound. Results were format exit 0,
focused 97 examples / 0 failures / 0 errors / 0 pending, and full 1,940
examples / 0 failures / 0 errors / 0 pending. All three gates used the same
522-input snapshot SHA-256
`63b09daa1c422dce7a7695b09da2d627150548cf4ab5e4ec3cdd8a6aaf010a9f`; the
summary is at
`/Volumes/Nata's Data/MLData/adamas-v2/nominal-int32-parameter-20261017-01/verification-v11/reports/verification-summary.json`
(SHA-256 `41227dd708b87af3725cd4d8ebc530e06acd020feb6f867b406d461c86ea3b71`).
The pinned compiler was Crystal 1.21.1 at the recorded oracle path, SHA-256
`0fbbf5525be2735361d085caddab74fb4bf81d64f76eb99d9d137ff106dcb3b8`, with
its matching source stdlib. Receipts bind complete streams and natural exits;
the format streams were empty, and the focused/full stderr contained only the
same existing warning. Root independently audited the frozen input manifest,
toolchain inputs, receipts, and actual stdout/stderr bytes.

The earlier V9 full-suite result (two failures) and V10 focused result (one
failure) remain preserved as regression history, not as current failures.
The final index implementation restores `UnsupportedSyntax` for non-Path
parameter restriction shapes, preserving the generic-parameter boundary; its
spec expects that diagnostic at the whole method definition. The named-call
fixture's result type and source-span assertions were corrected so it reaches
the intended lower-call guard. A simple `Bool` restriction remains
`InvalidType` at its type span, and named arguments are refused at their
measured parser or lower-call boundary as described above.

Root's adversary verdict is **ROBUST only within the measured parser,
provenance, native-refusal, no-publication, and bounded full-suite scope**.
The highest-risk source-binding attacks use a same-typed earlier literal with
a successful reference preflight, and a foreign-arena method parameter while
preserving the other canonical method facts. The named-call refusal is checked
at the `build(value: value)` owning span before publication. This evidence
does not establish producer/V5 validation, general overload or dispatch
semantics, general type checking or inference, arbitrary call expressions,
full Crystal or stdlib compatibility, performance, LSP, or any S0-to-S3
bootstrap stage. Refresh the gates if a bound source, compiler, stdlib, native
tool, SDK, toolchain manifest, runner, or relevant execution environment
changes.
