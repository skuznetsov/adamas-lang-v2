# A checked no-raise contract for Adamas

In an experimental `.adm` file, `no raise` promises that the function and
its callees cannot unwind through the caller. The compiler checks the
promise before publishing native code in both debug and release. An
ordinary return, a typed failure and a trap are compatible with the
promise. It gives no guarantee of success, termination or allocation
behavior.

```adm
enum ReadError
  Bad(code : Int32)
end

def read(x : Int32) : Int32 fails ReadError no raise
  if x > 0
    x
  else
    fail => ReadError::Bad(7)
  end
end

def forward(x : Int32) : Int32 fails ReadError no alloc no raise
  try read(x)
end

def checked(x : Int32) : Int32 no raise
  match forward(x)
  when ok(value) then value
  when ReadError::Bad(code) then code
  end
end

checked(35) + checked(0)
```

The result is 42. The second call returns an error value, propagates it
through `try` and binds its payload in `match`. No exception is thrown.
The allocation check on `forward` follows the unannotated allocation
behavior of `read` independently of both no-raise checks.

## Source and proof boundary

Enable `--experimental-adamas`. After an explicit result type, write the
optional clauses `fails E`, `no alloc`, `no raise` in that order on the
same line. Each clause can appear once. Only root functions can declare
`fails`. A body-bearing C export or a public method of a concrete class
can use either or both effect clauses. The effect words are contextual.
The Crystal profile keeps its own grammar.

The [frontend](../src/adamas_v2/frontend/adamas_failure_syntax.cr)
authenticates each marker against the original bytes, signature and owner.
The [inventory](../src/adamas_v2/native/project_function_inventory.cr)
keeps separate source references and spans. The
[scalar checker](../src/adamas_v2/native/project_scalar_effect_check.cr)
starts from every marked function, including unused ones. Each effect
has its own roots, visited set and diagnostic path. The two checks may
share a lowered body. Only operations known to satisfy both promises
belong in their common list of primitives.

A call must resolve to an exact, checked body. The traversal covers
branches before optimization, recursive components, failure payloads,
propagation, recovery, guards and match arms. The
[publication validator](../src/adamas_v2/native/project_scalar_program.cr)
checks the signature, bodies and call targets again before emission.
Changes to a helper require a fresh proof. A separate generic or qualified
entry can coexist with the concrete checked functions. It cannot call
them through an unchecked specialization.

In a single file with immutable objects, the
[mixed stack plan](../src/adamas_v2/native/mixed_stack_plan.cr) checks
the exact receiver, argument types and every reachable method and
function. This plan independently bounds live field storage and admits
only operations satisfying both effects. Its existing restrictions on
recursion, field types, C exports and typed failure channels still apply.
A `no raise` marker alone never licenses stack placement on the scalar
C export path. The general instance runtime, mutable receivers, indirect
calls and foreign calls without a checked effect summary remain outside
the proof.

## Diagnostics and runtime behavior

```adm
lib LibC
  fun abs(x : Int32) : Int32
end

def helper(x : Int32) : Int32
  LibC.abs(x)
end

def root(x : Int32) : Int32 no raise
  helper(x)
end

0
```

The compiler reports `NoRaiseUnproven` at `LibC.abs(x)` with the path
`root -> helper` and publishes no output. The declaration supplies no
evidence about unwinding. The diagnostic makes no claim that this
particular foreign function throws.

The [scalar emitter](../src/adamas_v2/native/llvm_scalar_backend.cr)
returns an overflow status to an internal caller. The scalar test harness
reports `OVERFLOW`. Product entry points and direct or status-mapped
C exports trap on checked overflow. A violated
[user contract](ADAMAS_USER_CONTRACTS_SDD.md) also traps. A mapped
`export_result` returns its declared error status and leaves the caller's
output untouched on failure. The C caller and harness lie outside the
promised body.

A [deferred call](ADAMAS_SCOPE_CLEANUP_SDD.md) contributes an ordinary
callee edge to both effect checks. An
[owned cursor](ADAMAS_SCOPE_CLEANUP_SDD.md#owned-cursor-and-fallible-close)
contributes acquisition, pull and close edges, including implicit close
on exit. Captured arguments, staged results and the two recorded
outcomes use local storage. Combining typed failures requires no unwinding.
A trap does not trigger an unwind through the registration.

The [descriptor stream](ADAMAS_SCOPE_CLEANUP_SDD.md#owned-descriptor-streams)
transfers the slot with local instructions. Its read and close adapters
call Darwin `read`, `close` and the thread-local errno accessor. Neither
effect has been established for these external edges. A promise on an
adapter or any caller reaching it fails at the unproven operation. The
[descriptor tests](../spec/native/adamas_descriptor_stream_spec.cr)
check both refusals and inspect the object imports independently.

The current profile has no general exception runtime. The proof depends
on the operation semantics above. Before introducing a raising overflow
helper, cleanup, callback or other runtime edge, require evidence that
the chosen lowering cannot unwind or reject that path. Do not assert
LLVM `nounwind` to obtain this property.

## Regression checks

Run the following with the project's pinned Crystal and native toolchain.

```sh
crystal spec spec/frontend/adamas_no_raise_syntax_spec.cr \
  spec/native/no_raise_contract_spec.cr spec/native/no_alloc_inventory_spec.cr \
  spec/native/no_alloc_contract_spec.cr spec/native/product_compatibility_spec.cr
```

The tests inspect original source spans, dropped and substituted markers,
unreachable helpers, an otherwise executable mutable method, typed returns
and traps, generated IR, and C and C++ clients of a status-mapped export.

The [hosted frame control](../scripts/run_hosted_native_frame_control.py)
runs a [decoder with both promises](../spec/native/fixtures/hosted_native_frame/frame.adm)
from C and C++. A [second export](../spec/native/fixtures/hosted_native_frame/overflow_after_stage.adm)
promises only `no raise`. Nested overflow after staging output must trap
without changing the caller's buffer. Replacing the operation with an
unknown call must fail at that call and report all three functions.
