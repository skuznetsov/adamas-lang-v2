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
declaration named `defer` or `own` keeps ordinary call semantics.
Calls in a class follow the existing receiver rules. The Crystal
profile is unchanged.

Register at most one `defer` or one owned cursor per function. Registration
inside branches and loops, implicit destructors and indirect cleanup calls
are outside this profile. The compiler checks the target and its callees
for both [`no alloc` and `no raise`](ADAMAS_NO_RAISE_SDD.md) when requested.

`defer` discards the ordinary result and rejects a target with a `fails`
clause. Its guarantee covers just the registered invocation. The caller
can still call the function separately.

## Owned cursor and fallible close

In a typed scalar `def`, bind an acquisition to a fresh local, then
register the read and close operations immediately. For example, in the
[hosted cursor](../spec/native/fixtures/hosted_owned_cursor/cursor.adm)
the following lines register the obligation and request the first item.

```adm
h = try acquire(slot, mode)
own(h, try read_frame(slot, h), try close_frame(slot, h), Combined::Both)
first = try read_frame(slot, h)
```

Only acquisition runs on the first line. The two calls inside `own`
describe the operations and capture their arguments. Neither runs
during registration. A failed acquisition leaves no obligation. Use
`try` to propagate the outcome of an operation or `match` to inspect it.

- Acquisition returns `Int32 fails E`. Both operations accept that handle,
  optionally preceded by the same `BorrowedInt32` parameter.
- The pull result is a distinct enum with an `Item` carrying fields and a
  unit `End`. Close returns `Int32 fails C`. The owner and pull declare
  `fails E | C | Combined`. The raw reader can produce only work failures
  from `E`. The wider pull signature accommodates completion and replay.
- The last argument names the sole variant of a separate enum containing
  two enum fields in order, for example
  `Both(primary : ReadError, cleanup : CloseError)`. The compiler takes
  tags and field widths from those declarations.
- The [checker](../src/adamas_v2/native/scalar_owned.cr) rejects copying,
  reassigning or returning the handle, changing the registered arguments,
  calling the raw adapters outside a registration, and reentering an
  owner from an active operation. Both adapters contribute call edges
  even when the body never explicitly pulls or closes.

Exhaustion, a failed pull, an explicit close, a bare `break` in a
`while` body containing the registered pull, and leaving the function
all attempt close if still open. A failed close prevents a successful
return or loop continuation. The same rule applies on fallthrough and
before checking postconditions.

| Work outcome | Close succeeds | Close fails with c |
|---|---|---|
| Success | Original result or requested exit | c |
| Failure e | e | `Combined::Both(e, c)` |

The [emitter](../src/adamas_v2/native/llvm_scalar_owned.cr) keeps separate
per-invocation storage for the terminal pull and close outcomes. A later
pull returns the recorded error or `End`. Another close returns its own
saved value or error. Neither repeats the underlying operation. A prior
item is a value and remains usable. On scope exit a recorded close fault
can accompany a new processing failure, but is never appended twice.
A failed close leaves physical release unconfirmed. Traps do not unwind.

This profile checks one synchronous local obligation. It cannot establish
the uniqueness of an external integer descriptor or prevent an adapter
from misrepresenting an external effect. The [C and C++ client](../spec/native/fixtures/hosted_owned_cursor/witness.c)
selects synthetic read and close failures independently. In the dual
failure case the trace is 1234 (open, item, failed read, close). Adamas
checks both payloads, 202 and 303, before returning the primary status
`-202` to C. The short-read case models one available unit out of two.
The example does not perform operating-system I/O or extend the C ABI.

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
crystal spec spec/native/scope_cleanup_spec.cr spec/native/borrowed_int32_spec.cr \
  spec/native/scope_cleanup_hosted_spec.cr spec/native/adamas_frame_cleanup_spec.cr \
  spec/native/adamas_descriptor_stream_spec.cr spec/native/adamas_pending_stream_spec.cr
```

## Owned descriptor streams

On hosted ARM64 macOS the synchronous Adamas export accepts a writable C
`int32_t *` slot. One `own` cursor takes exclusive ownership of the
descriptor. A negative input stays unchanged and fails acquisition.
Every nonnegative input, including zero, moves into
the cursor and the slot becomes -1 before the first read. The caller
must own the descriptor and exclude concurrent access to it and the
slot. A stale positive number can still produce an OS error. Null retains
the existing pre-entry trap. A trap or process termination does not unwind.

The [stream example](../spec/native/fixtures/hosted_owned_fd/stream.adm)
uses three typed adapters. Each contains a single expression and has
no contract guards. The compiler checks the definitions, error variants,
receiver and every registered call. It rejects a simulated implementation
paired with a system adapter, an unregistered operation, a copied handle
or a direct load or store of the transfer slot.

```adm
def take(slot : BorrowedInt32) : Int32 fails ReadError
  try slot.take_fd(ReadError::Invalid)
end

def pull(fd : Int32) : Step fails ReadError | CloseError | Combined
  try fd.read_bytes(ReadError::Short, ReadError::Io)
end

def release(fd : Int32) : Int32 fails CloseError
  try fd.close_fd(CloseError::Io)
end

# Inside the owning function
h = try take(slot)
own(h, try pull(h), try release(h), Combined::Both)
```

The width comes from the declared `Item` fields. Each of 1 to 64 fields
holds an Int32 in 0 through 255, in wire order. A pull reads at most one
record so an early return leaves the rest of the stream untouched.
Positive short reads advance the offset. EINTR retries only the
missing suffix. Zero bytes at a record boundary produce `End`,
zero after progress gives `Short(available)`, and other errors including
EAGAIN give `Io(errno, available)`. No view of the local buffer escapes.
Close runs once, even when it reports EINTR. The existing cursor caches
the terminal result and can retain both the primary and cleanup errors.
No external allocation or exception contract is assumed for libSystem.

The [byte-at-a-time decoder](../spec/native/fixtures/hosted_owned_fd/frames.adm)
uses `Item(byte : Int32)` to process a sequence of u16be kind and length
pairs followed by exactly that many payload bytes. It distinguishes a
truncated header from a truncated payload. Only the checksum and parsing
state survive between pulls. This example makes one syscall per byte.
The two-byte example returns a checked Int32 sum and can overflow on
a long stream. Neither example defines a stable C error encoding.

The [native spec](../spec/native/adamas_descriptor_stream_spec.cr) links
the generated object to [C11 and C++17 clients](../spec/native/fixtures/hosted_owned_fd/witness.c).
A child waits for the first byte to drain before writing the rest.
The client checks the slot and adjacent guards, the unread suffix via
a duplicate, and the original descriptor with `fcntl`. A
[separate executable](../spec/native/fixtures/hosted_owned_fd/interruptions.c)
supplies scripted read and close functions. It checks the requested
offset after interruption, both errors after a valid record, and a
descriptor number replaced with `dup2` before close reports EINTR.
The fixture objects import only `_read`, `_close` and `___error`.
Recheck these assumptions when changing the target, SDK, layout or
emitter. The external calls do not carry `no alloc` or `no raise` proofs.

### Resumable descriptor input on hosted Darwin arm64

The [resumable example](../spec/native/fixtures/hosted_pending_fd/stream.adm)
uses `try fd.await_bytes(ReadError::Short, ReadError::Io)` in the private
reader. The declared record, typed failures and ordinary cleanup follow
the synchronous rules. EAGAIN or EWOULDBLOCK suspends the pull and returns
control to the caller. EINTR retries only the missing suffix. The
[generated event loop](#native-event-loop-for-resumable-readers) schedules
several readers with one read attempt each per round. A host with its own
readiness mechanism can still drive one state directly. That entry point
drains complete records until suspension, exit or error.

#### Manual host protocol

Opting into `await_bytes` changes the generated C signature. Recompile the
host against the matching generated header. For the example, the interface
is equivalent to the following use of `scalar_export.h`.

```c
struct pump_state state = {{0}};
int32_t slot = fd, result;
int32_t status = pump(&state, PUMP_START, &slot, &result);
/* On PUMP_PENDING, keep state alive and arrange a readiness notification.
   On readiness, execute the next line once and inspect status again. */
if (status == PUMP_PENDING && ready_to_read(fd))
    status = pump(&state, PUMP_RESUME, NULL, &result);
/* When abandoning a pending operation, consume its ownership. */
if (status == PUMP_PENDING && cancelled())
    status = pump(&state, PUMP_CANCEL, NULL, &result);
```

Here `ready_to_read` and `cancelled` stand for host decisions. The
[pipe client](../spec/native/fixtures/hosted_pending_fd/witness.c) uses
`poll` and interleaves two independent states. Keep the numeric fd only
for readiness observation after transfer. Never read, close, reuse or
change flags through an alias. Use a pipe or socket with nonblocking
semantics. Checking O_NONBLOCK alone does not bound regular file I/O.

| Result | Effect |
| --- | --- |
| `DONE` (0) | Terminal. `out` is the ordinary exported result, including mapped typed failures. A negative slot remains unchanged and follows the typed acquisition failure path. |
| `PENDING` (1) | The original slot has become -1. The descriptor, prefix and owner locals remain live. No close, terminal handler or output store ran. |
| `CANCELLED` (2) | Terminal. Close succeeded and `out` is zero. |
| `INVALID` (-1) | Invalid action, arguments or state. No change to ownership or output. |
| `CLOSE_FAILED` (-2) | Terminal cancellation. `out` is errno. Even an interrupted close is never retried. |
| `NOT_NONBLOCKING` (-3) | F_GETFL failed or the descriptor lacks nonblocking read access. START leaves the slot untouched. RESUME retains the pending operation, which can still be cancelled. |

Use a fresh zeroed state for START. Keep it exclusive at a stable address
through terminal completion. Supply disjoint, aligned, valid storage.
RESUME and CANCEL take a null slot and require an active state. No pointer
to an earlier slot or output is retained. The address check refuses a copy
at a different address. It cannot protect against deliberate mutation,
restoring stale bytes at the original address or concurrent access by C.
The opaque size and layout are specific to the compiled program.
Cancellation marks the state terminal before calling close. Typed work
and close failures on ordinary completion still flow through the declared
combined variant. As in the synchronous profile, traps terminate execution
outside the cleanup protocol.

#### Compiler boundary

[ScalarPendingPlan](../src/adamas_v2/native/scalar_pending.cr) checks one
direct exported match on a fallible owner with a single transfer slot,
one immediate `while true` after registration and one leading
`match try` on the owned reader in that loop. No other invocation may
enter the owner or reader. The export and owner must be free of contracts.
The transfer slot is forwarded directly and used once. Entry on resume
skips setup and acquisition, reloads the handle and proceeds to the pull.
The state holds a phase, its own address, prefix length, 1 to 64 bytes
of record storage rounded up to whole words, and aligned scalar locals.
Only a live, open pull may suspend. Terminal cursor caches and call
scratch therefore remain invocation-local. The internal fourth i2 status
bypasses typed handlers and cleanup until the reader resumes or is cancelled.

The [native spec](../spec/native/adamas_pending_stream_spec.cr) exercises
the C11 and C++17 clients, all frame truncation points with a socket
suspended after every byte, and a 64-byte record split at byte 63. A
[scripted client](../spec/native/fixtures/hosted_pending_fd/interruptions.c)
checks exact read offsets and call counts, repeated EAGAIN, both errors
after suspension and reentrant cancellation after descriptor reuse.
The two entry points share the same opaque state layout and checked
dispatch. The read budget lives on the stack for one invocation.

### Native event loop for resumable readers

On hosted Darwin arm64 the compiler emits a companion `<export>_run`
function into the same object as the `await_bytes` reader. The
[example](../spec/native/fixtures/hosted_pending_fd/stream.adm) exports
`pump`. This C11 host starts two independent instances. Both inputs must
be distinct, exclusively owned, nonblocking pipe or socket descriptors.

```c
struct pump_task tasks[2] = {0};
tasks[0].slot = fd_a;
tasks[1].slot = fd_b;
int32_t status = pump_run(tasks, 2, -1);
```

The generated code waits in `poll`, resumes ready readers, and removes
each completed watch. A host can use a positive timeout, inspect progress
and pass the **same array** back. Keep each task at a stable address until
terminal. Only zero a fresh task, then set its slot. Descriptor zero is
valid. No pointer to host storage is kept outside the task after return.

| `timeout_ms` | Behavior |
| --- | --- |
| `-1` | Run until every task is terminal or the driver encounters an error. |
| `0` | Register new readers and perform at most one nonblocking poll round. An interrupted poll returns `PENDING`. |
| Positive | Use one monotonic deadline from entry, including registration, ready rounds and interrupted waits. Round remaining time up to milliseconds. |

A round offers **one read syscall per ready task** in array order. A
partial read, EINTR or EAGAIN consumes that turn. A completed record runs
its Adamas handler before the next pull yields. POLLHUP and POLLERR also
drive the reader so buffered bytes are processed before EOF. A deadline
is checked between rounds. It cannot preempt a handler or bound ordinary
file I/O. No callback runs on a separate thread.

#### Ownership and outcomes

The bound is `1..PUMP_MAX_TASKS` (64). Admission checks the entire array
before any transfer, including the phase, active state address, prefix
bounds, nonblocking read access and duplicate nonnegative numbers across new
and active tasks. A separate zero-time poll probes only fresh nonnegative
descriptors before transfer. It retries EINTR. An error returns
`PUMP_POLL_FAILED` with the original errno, or EBADF for POLLNVAL.
All slots remain with their current owners. A negative input follows the ordinary typed acquisition
failure path. A valid transfer replaces its slot with -1. Pending results
remain untouched. Completed entries retain their status and result across
later calls, even if their former descriptor numbers are reused.

| Driver return | What the host should do |
| --- | --- |
| `PUMP_DONE` | Inspect each task. All are terminal. An individual `PUMP_DONE` carries the Adamas result, including any mapped typed failure. |
| `PUMP_PENDING` | Pass the array back to continue or cancel outstanding readers. |
| `PUMP_INVALID` | Correct the array, count, state or timeout. Admission refused the batch without transferring any new slot. |
| `PUMP_NOT_NONBLOCKING` | A flag check failed. Preflight transfers nothing. A failed recheck during dispatch preserves the pending task and any earlier progress. |
| `PUMP_POLL_FAILED` or `PUMP_CLOCK_FAILED` | Inspect errno and the slots. A failed initial clock sample precedes transfer. After admission, pending tasks still own their descriptors. Retry or cancel them. |

If the kernel reports POLLNVAL after transfer, that task becomes terminal with
`PUMP_DESCRIPTOR_LOST` and result EBADF. The driver never reads or closes
that number again and continues the other tasks. The host must still
protect the descriptors against outside close, reuse and flag changes.
A reused number alone cannot identify a file.

To abandon unfinished work after a run, cancel each pending task, including
those after a failed close. The result of cancellation is zero or errno.
Both `PUMP_CANCELLED` and `PUMP_CLOSE_FAILED` are terminal.

```c
for (int i = 0; i < 2; ++i) {
    struct pump_task *t = &tasks[i];
    if (t->status == PUMP_PENDING)
        t->status = pump(&t->state, PUMP_CANCEL, NULL, &t->result);
}
```

#### Boundary and checks

The loop is a hosted I/O driver. Its Adamas source keeps one statically
checked suspension site. This driver cannot wait on channels or mix
different exports. The separate [cooperative scheduler](ADAMAS_SCHEDULER_SDD.md)
shares a ready queue between spawned tasks, channel waits, timers and
owned nonblocking readers. It keeps the pump ABI intact.

The [event loop spec](../spec/native/adamas_event_loop_spec.cr) covers
64 live pipes, descriptor zero, a blocking producer, socket frame
truncation at every byte, hot and idle readers, interrupted waits,
clock and poll failures, invalidated watches, and descriptor replacement
after failed closes. The [emitter](../src/adamas_v2/native/llvm_scalar_event_loop.cr)
uses a fixed 64-entry stack watch array. The fixture objects import only
`_read`, `_close`, `___error`, `_fcntl`, `_poll` and
`_clock_gettime_nsec_np`. The external calls carry no `no alloc` or
`no raise` proof. Re-run the loop, manual and synchronous descriptor
specs after compiler, ABI, SDK or target changes.
