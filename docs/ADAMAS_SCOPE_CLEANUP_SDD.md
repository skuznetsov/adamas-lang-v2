# Function-scope cleanup in experimental Adamas

A concrete scalar function can register one call with
`defer(release(handle))`. Reaching the statement captures the argument
values. Exiting the function normally or through a typed failure invokes
that call exactly once. A failed acquisition can leave before registration.

```adm
enum Problem
  Open
  Read
end

def acquire(mode : Int32) : Int32 fails Problem
  if mode == 0
    fail => Problem::Open
  end
  7
end

def release(h : Int32) : Int32
  requires(h == 7)
  0
end

def work(mode : Int32) : Int32 fails Problem no alloc no raise
  ensures(result == 42)
  h = try acquire(mode)
  defer(release(h))
  h = 8
  if mode == 1
    return 42
  end
  fail => Problem::Read
end

handle(work(1), on(Problem::Open, -1), on(Problem::Read, -2))
```

The example uses a value as a stand-in for a handle. Mode zero bypasses
registration, mode one returns 42, and any other mode reports a read
failure. Both exits after registration pass 7 to `release`.

## Ordering and scope

1. Evaluate preconditions and execute the body in source order. Register
   a direct call as a standalone statement at function level. Its arguments
   may be local reads, including parameters, or integer and Boolean
   literals. Capture a borrowed Int32 slot by its address. A byte view,
   unread remainder or staged frame output cannot be captured.
2. Evaluate the exit operand once. A failed `try` propagates its original
   error, including fields. A locally recovered failure continues execution.
3. Invoke the registered function on fallthrough, explicit `return value`,
   direct `fail =>`, and propagated failure, including short byte reads.
   Each invocation owns its registration. Nested calls finish from the
   innermost out.
4. Only on success, check [postconditions](ADAMAS_USER_CONTRACTS_SDD.md)
   and publish the staged result. Overflow and contract violations do not
   unwind. A trap before release skips it. A trap inside release prevents
   publication. A postcondition trap occurs after release.

The opt-in scalar project path admits concrete top-level `def` and `fun`
bodies. Write `return` and its operand on one line with separating space.
The experimental source profile requires a single file. A top-level
declaration named `defer` keeps ordinary call semantics. The Crystal
profile is unchanged.
Registrations in branches or loops, repeated registrations, implicit
destructors, indirect calls and fallible cleanup are outside this profile.
The compiler checks the deferred target and its callees for both
[`no alloc` and `no raise`](ADAMAS_NO_RAISE_SDD.md) when requested.
It discards the ordinary result of the deferred call.

The guarantee covers the registered invocation. An ordinary integer does
not confer exclusive ownership of an OS handle. A program can still call
the same function separately. An
[owned cursor](ADAMAS_LANGUAGE_EVOLUTION_SDD.md#failure-on-closing-an-owned-frame-cursor)
will need a distinct close obligation and storage for both the work and
close errors. A target with a `fails` clause is rejected here so neither
error can disappear silently.

## Observable C boundary

The [hosted example](../spec/native/fixtures/hosted_scope_cleanup/hosted_scope_cleanup.adm)
borrows one writable `int32_t` through a leading `BorrowedInt32`
parameter. The remaining C parameters may be Int32 or UInt64. The result
is Int32. The caller must provide initialized, aligned, exclusively
accessible storage for the duration of the call. Null traps before entry.
The compiler cannot validate the lifetime of a non-null C pointer.
A helper may receive the slot by forwarding the parameter. No alias
assignment, duplicate parameter, return, pointer arithmetic or conversion
is admitted. Volatile `load()` and `store(value)` observe the slot without
providing atomicity or synchronization.

The [C and C++ client](../spec/native/fixtures/hosted_scope_cleanup/witness.c)
checks the result independently from an event trace in the slot. The
digits 1, 2, 4 and 3 record acquisition, operand entry, inner release and
outer release. Normal completion records 123, a failed acquisition 1,
nested completion 1243, and a checked overflow in the operand 12.
Shared memory lets the parent observe the trace after a child traps.
Duplicate or missing events change the expected trace.

Run with the project's pinned Crystal and native manifest.

```sh
crystal spec spec/native/scope_cleanup_spec.cr spec/native/borrowed_int32_spec.cr spec/native/scope_cleanup_hosted_spec.cr
```
