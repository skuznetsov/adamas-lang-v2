# Owner-qualified static method implementation plan

**Status: PROPOSED.** The implementation gate is closed until the v3 inherited
context capture has strict consumer validation and a source-backed sufficiency
argument, and the pinned non-macro `Path.member(...)` dispatch trace is complete.
The current compiler must continue returning `Unknown`/`Unsupported` for owner
calls. This plan covers one native vertical, not full Crystal compatibility.

## Risk and rollback

Risk is **CAUTION**: this changes name binding, executable roots, typed call
references, and emitted symbols. Keep each authority in a small module and
preserve the current function-only path. Roll back only the owner-method paths
and this plan to the reviewed syntax-only base `0cdbb8f`; do not reset or remove
later user work. The no-commit boundary applies to the future native
implementation; this proposed design document may be committed independently.

## First gate: context certificate

Before production changes, finish strict validation of the v3 inherited-table
capture and establish from pinned source which lookup layers apply to this
exact local hit. In the two measured `Left`/`Right` chains, inherited Hook
tables were null/unallocated, while `Object.class` had 21 registered macros.
The empty baseline has no source-owned receiver chain. Those rows do not prove
future owners safe, and strict v3 consumption is still pending.

The pinned lookup rules narrow the needed proof. A direct exact local ordinary
Def signature returns before inherited ordinary methods are considered. Macro
lookup checks a same-metaclass macro before the local Def sentinel; absent a
same-owner applicable macro, that sentinel stops inherited macro search. The
whole-class source guard must establish that the owner has the authenticated
direct Def and no same-owner macro or unclassified class effect. Inherited
creation hooks follow the superclass chain. The dispatch precedence is
source-verified, but a same-owner macro/Def collision is not measured; the
admitted source guard must reject it. Therefore this positive local-hit slice
does not require a general ancestor-method or mixin resolver when the
source-backed exact-cover/sentinel path applies. Root freshness still needs a
complete relevant root name/kind census, the applicable default-parent and
hook authority, and strict consumption of the v3 table observation. Any
reachable lookup branch not cut off by that local hit must be represented or
remain `Unknown`. If any required fact cannot be established, keep that owner
resolution `Unknown`; do not fall back to a global function or call Pin during
candidate compilation.

The current profile may describe only the authenticated pinned default
environment and compiler-owned logical source origin. Its candidate-issued
certificate must bind the source revision/tree; Pin binary and source
fingerprint; semantic build/prelude inputs and relevant invocation options;
prelude/source graph and profile schema; root names and kinds; the default
parent and applicable macro/hook facts; and the private filename layer. The
native backend target, debug/release mode, and harness/output ABI are separate
backend configuration facts. The profile may be reused across those backend
modes only where their semantic neutrality is established; otherwise the
affected combination remains `Unknown`. SDK/environment values belong in the
certificate only when they affect the authenticated semantic inputs, and
unrecorded semantic-affecting configuration remains `Unknown`. A missing,
stale, colliding, or configuration-mismatched fact also returns `Unknown`.
This is one profile toward the full Crystal/stdlib goal, not a fixed owner
catalogue or a general alias/type resolver.

## Existing consumers and first falsifier

The bounded inventory command was:

```sh
rg -n 'class ScalarProgramLowerer|struct FunctionRef|class ScalarProgram|enum ScalarNodeKind|class ScalarResolvedCall|def resolve\(|def lower_call|@adamas_fn|class LLVMScalarBackend|class NativeSliceCompiler|FunctionDef' \
  src/adamas_v2/native/{scalar_function_lowering.cr,scalar_program.cr,scalar_ir.cr,scalar_lowering.cr,llvm_scalar_backend.cr,native_slice.cr} \
  spec/native/function_slice_spec.cr
```

It found the current resolver and top-level partition in
`scalar_function_lowering.cr`, table and call validation in
`scalar_program.cr`/`scalar_ir.cr`, call lowering in `scalar_lowering.cr`,
both declaration and call symbols in `llvm_scalar_backend.cr`, the publish
boundary in `native_slice.cr`, and existing ref attacks in
`function_slice_spec.cr`. Function LLVM symbols are currently
`@adamas_fn{FunctionRef.slot}`; reusing a local slot number for methods would
alias symbols.

Before the first production edit, add a failing test to
`spec/native/owner_static_method_spec.cr`: the already-parsed two-owner source
must currently fail closed with no output artifact, then eventually execute
with `VALUE 42`. The earliest independent falsifiers are:

- a class with an otherwise eligible `Int32` method reopening `String`;
- an unclassified class-body assignment/call that must not disappear during
  partition;
- a function ref and method ref both at local slot zero, plus foreign-owner,
  foreign-program, and wrong-lane refs;
- a same-owner macro/Def collision and `self.new`, which remain guard-only
  until their dispatch evidence is complete.

Do not infer semantic errors from syntax-complete wrong-owner, missing-method,
or wrong-arity calls. Syntax completion is not method resolution evidence.

## Bounded implementation steps

1. **Context authority —** add
   `src/adamas_v2/semantic/owner_context_profile.cr` for immutable profile
   identity and `src/adamas_v2/semantic/owner_context_certificate.cr` for a
   candidate-issued, revision/configuration-bound certificate. Keep profile
   data separate from source registration. Strictly consume the measured
   inherited-table result; establish the root name/kind freshness and the
   exact local-hit macro/Def sentinel conditions; reject filename-private
   collisions and any source effect not represented by the profile. Do not
   require unrelated ancestor method enumeration after an authenticated exact
   local hit. No name blacklist or Pin runtime call. Verify stale
   source/semantic-config/profile identities return `Unknown`.

2. **Whole-unit validation and method records —** add
   `src/adamas_v2/native/nominal_static_method_index.cr`. Before partitioning,
   validate every top-level `ClassDef` and member; reject reopenings,
   wrappers, explicit parents, unsupported class-body effects, extra or
   ineligible methods, and any unaccounted root. Build immutable records and
   `NominalStaticMethodRef`s from source-owned owner/method paths, refs, and
   spans. All declarations in the admitted family are validated even when a
   call is unreachable; no class body may be erased before that pass.

3. **Typed call target —** add
   `src/adamas_v2/native/scalar_call_target.cr` with a tagged sum for existing
   `FunctionRef` and the new nominal-method ref. Update
   `ScalarResolvedCall`, `ScalarCallResolver`, `ScalarNode`, `ScalarTree`
   validation and `ScalarProgram` resolution to carry and validate the correct
   lane. Keep function table ownership and its current foreign-ref checks;
   method refs must have their own owner/slot validation and source-definition
   join. Reuse `ScalarLowerer` for the selected zero-argument `Int32` body.

4. **Orchestration and partition —** update
   `ScalarProgramLowerer` to obtain the context certificate, run complete
   source validation, then partition eligible top-level functions and nominal
   methods. Keep this class as orchestration; table construction, certificate
   checks, and body lowering remain in their modules. Preserve the current
   fail-closed path when a certificate or classification is incomplete.

5. **Global backend transport —** add
   `src/adamas_v2/native/scalar_emission_plan.cr`, assigning deterministic,
   globally unique backend symbols to the tagged call targets. Update
   `LLVMScalarBackend` to declare and call through that plan, never through a
   table-local slot alone. Keep existing function-only symbol behavior where
   possible and verify function/method slot-zero cannot collide.

Wire new modules in `src/adamas_v2.cr` only when their consumers land. Add the
focused spec file; keep existing `spec/native/function_slice_spec.cr` as the
function-lane regression suite. Avoid unrelated IR cleanup.

## Definition of done

Use a small bounded carrier at
`tools/candidate/owner_static_method_gate.py`, implemented as part of this
slice. It must reuse the authenticated Pin/toolchain manifest and the
repository's `tools/candidate/compare_native_slice.py` process-ownership and
environment helpers; it is not an existing runner today. The carrier invokes
argv arrays directly, persists exact raw stdout and stderr, enforces a
120-second child timeout and 1 MiB combined-output cap, and records the fixed
environment, toolchain identities, exact test roster, and before/after hashes
of every source/tool/fixture input. Any changed input invalidates that child
result. A different timeout or output cap needs separate review rather than
silent widening.

The focused child argv is the repository's pinned compiler followed by:

```text
spec spec/native/owner_static_method_spec.cr spec/native/function_slice_spec.cr
```

The focused suite must pass, including a native runtime result of `VALUE 42`,
no artifacts for rejected inputs, and preservation of all existing function
tests. Next, invoke the pinned formatter with `tool format` and the exact
changed Crystal paths through the same bounded carrier; record the expected
formatting edits, then freeze the post-format source hashes for test runs.
Finally enumerate the public roster with
`rg --files spec -g '*_spec.cr' | sort`, pass that explicit sorted list as
argv to the pinned compiler's `spec` command, and record the full roster and
hashes. Do not invoke a bare `crystal spec`. Focused, format, and full children
must each have stable before/after inputs (except the formatter's explicitly
recorded output paths).

Adversarial coverage must also show: a renamed/permuted third fresh owner
resolves without a fixed count or spelling; an eligible `String.answer :
Int32` reopening is rejected by owner authority; unsupported class effects
reject before partition; absent or ambiguous owner methods never fall back to
global functions; method and function refs at slot zero resolve only in their
own tables and receive distinct emitted symbols; foreign refs fail; and the
existing direct-function, overflow, laziness, type, and artifact-preservation
regressions still pass. Keep `new`, same-owner macro/Def ambiguity, unsupported
profiles, and any incomplete ambient lookup as `Unknown` until separately
measured and modeled.

The first failure to watch for is cross-lane slot reuse silently calling the
wrong body. The mixed slot-zero test must fail before backend execution if the
typed target or emission plan is forged. Any failed gate keeps the feature
`IN_PROGRESS`; it does not authorize weakening the source/context certificate.
Native runtime success for this slice does not claim general method lookup or
stdlib compatibility, and does not establish any stage of `S0 → S1 → S2 → S3`.
It is a prerequisite toward the unchanged bootstrap goal.
