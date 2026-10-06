# Owner-qualified static method implementation plan

**Status: VERIFIED within the bounded native slice.** This plan records the
completed direct static-method vertical and its remaining compatibility
frontier. It does not claim general Crystal method resolution or bootstrap.

## Admitted slice and authority

A complete source unit may contain fresh non-generic class owners with one
direct public `self.<name>` method each, explicit `Int32` result, zero
parameters, no explicit superclass, no class-body effects, and method bodies
accepted by both the nominal method parser and scalar lowerer. The verified
owner slice remains bounded to its recorded method-body grammar. The shared
nominal-expression implementation adds `+`, `-`, and `*` inside those bodies;
this extension is VERIFIED at its measured scope after the focused 146-example
gate, explicit 55-spec public roster (965 examples), exact 10-path format
check, 25 exact Pin AST pairs (210 nodes / 309 candidate references), current
input hash rechecks, and authenticated preservation checks passed. One selected
AST row remains tree-free Unsupported. Operators beyond that set remain open.
Owner-qualified misses never fall back to global functions.

The compiler-issued fixed-profile context certificate binds the actual
`ParseResult`, revision, tree, and nominal snapshot. The whole-unit nominal
index validates every class and member before partition. Methods retain a
distinct ref and call-target lane from top-level `FunctionRef`; the program
validates both lanes, and a deterministic emission plan assigns globally
unique backend symbols. The 124-name root profile includes aliases as
freshness collisions even when alias targets are unresolved. Missing or
mismatched authority fails closed.

## Implemented surfaces

- Context/profile: `src/adamas_v2/semantic/owner_context_profile.cr`,
  `owner_context_certificate.cr`, and
  `src/adamas_v2/semantic/profiles/owner_context_default_v1.json`.
- Source-owned method table: `src/adamas_v2/native/nominal_static_method_index.cr`
  and `nominal_static_method_ref.cr`.
- Typed calls and program validation: `scalar_call_target.cr`, `scalar_ir.cr`,
  and `scalar_program.cr`.
- Lowering/orchestration/publication: `scalar_lowering.cr`,
  `scalar_function_lowering.cr`, and `native_slice.cr`.
- Global backend transport: `scalar_emission_plan.cr` and
  `llvm_scalar_backend.cr`.
- Focused coverage: owner-context, nominal-index, call-target, emission-plan,
  owner-static-method, and existing function-slice specs.

No method is fabricated as a top-level `FunctionDef`. Whole-unit class-body
effects are rejected before any class declaration is removed from executable
roots. Foreign, stale, wrong-lane, or out-of-bounds references fail before
publication.

## Executed definition of done

The **historical base owner-method gate, before the arithmetic extension**,
was run at source base `08831db8a7f582c995bfddc451dd949fb0088bd0`. Its
authenticated final gate
`95ae19b6be58e8fb51bd4f5649a8e7a232f5a454831ad7a9f8cdc896f22ca591`
completed with stable inputs and no timeout or output-cap event:

- Focused owner/function roster: 39 examples, zero failures/errors/pending;
  record SHA-256 `6b3596daa4db2c4eebbfab98a23f33057c0f8a8f2c4f22cf70f30ccac5a32739`.
- Exact-path format check: 18 Crystal paths, no changes or output; record
  SHA-256 `e604767a8eac758fd3d57ad3da97f982a1ba9c1a379f4ec516d207397ff50380`.
- Explicit sorted public roster: 54 specs, 947 examples, zero
  failures/errors/pending; child and wrapper exited zero. Roster SHA-256
  `4d05df84f1e929e455b5c13a78486a2594c82900f9c8f6df1fd808b95976ca78`,
  record SHA-256 `a7988305218f1e56a9bea1b91913b421b1487aae606b4ac77b62c9d339617662`.
- Runtime/adversary: Debug and Release covered `42`, noncommutative `61`,
  weighted/repeated and mixed function/method calls, and checked overflow.
  Root's review rejected foreign-owner/ref, copied-plan/program-binding,
  class-effect, and cross-lane slot-zero attacks. Verdict: **ROBUST within
  this exact slice**.

The bounded carrier uses a 115-second child timeout inside a 120-second whole
run with a five-second postprocessing reserve and 1 MiB combined raw-output
cap. The full captured input snapshot had 2,173 stable entries. Detailed raw
records remain in `.cache/oracle/verification/owner-static-method/test-gate/`;
the compact index is [the evidence packet](../.landmark/evidence/owner-static-method-native.json).

## Preserved guards and residual risk

The earlier native RED (five positive execution cases unsupported; eight
fail-closed guards passed) is preserved as historical evidence. Current
negative coverage rejects builtin/prelude owner collisions such as eligible
`String.answer : Int32`, unclassified class-body effects before partition,
wrong/foreign refs, cross-lane slot reuse, and integer overflow. A renamed and
permuted third owner demonstrates that dispatch does not depend on two names
or fixed source order.

`new`, same-owner macro/Def ambiguity, unsupported semantic profiles, missing
or ambiguous owners/methods, and incomplete lookup stay fail-closed. General
overloads, inheritance misses, generics, macros, implicit calls, constructors,
object layout, and operators beyond bounded method-body `+`, `-`, and `*`
remain open, as do full Crystal/stdlib compatibility and all bootstrap stages.
The broader decoder/raw-range vertical remains IN_PROGRESS/PROPOSED: full-file
AST parity and unchanged-decoder execution have not been established. This result establishes
no bootstrap stage; it is a prerequisite toward the unchanged
`S0 → S1 → S2 → S3` goal.

## Rollback and refresh

The implementation rollback point is the reviewed syntax-only base
`08831db8a7f582c995bfddc451dd949fb0088bd0`. Revert only this feature's exact
source/spec/doc paths if a future failure requires rollback; do not reset
unrelated work. Any change to source, specs, profile data, compiler/toolchain,
target, environment, or admitted grammar invalidates dependent evidence and
requires the affected gates to be refreshed. Historical captures retain their
original identities and must not be relabeled as current.
