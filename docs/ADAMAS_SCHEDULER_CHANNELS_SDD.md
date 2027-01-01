# Typed scheduled messages and allocation closure

The [hosted scheduler](ADAMAS_SCHEDULER_SDD.md) transfers one complete
value of T at a time. A step can suspend during the evaluation of an
argument, while waiting to send, or after evaluating a receive fallback.
The runtime must never retain a pointer to a temporary from an earlier
step. A type error or an unproved allocation promise prevents publication.

## Which values can cross a channel?

The [layout builder](../src/adamas_v2/native/scheduler/payloads.cr)
interns closed types per invocation of the compiler. The same type is
required for a worker parameter, a channel element, every choice arm
and its fallback. Two distinct structs with identical fields remain
distinct. A simple root alias denotes the underlying type.

| Value | Representation in 32-bit words |
| --- | --- |
| Int32, UInt8, UInt32, Bool, Char, Nil | One word |
| Int64, UInt64 | Low and high words |
| Finite Float32, Float64 | One or two words, with a canonical zero for equality |
| String | One ID per distinct decoded plain literal in the unit |
| Channel(T), Task, Task(E) | One index valid for its owning scope or the invocation |
| Tuple, static array, value struct | Concatenated field layouts |
| Enum with optional payloads, union, T? | One tag and space for the largest alternative, zero padded |

Numeric transport and equality cover more types than arithmetic. Checked
arithmetic and ordered comparisons operate on Int32. String operations
are limited to literal transport and equality. A dynamic string, mutable
class, general Array, Slice, pointer, borrowed descriptor, recursive inline
value or unknown representation has no safe copy rule here. A
[borrowed byte slice](ADAMAS_SCHEDULER_SDD.md#borrowed-byte-slices)
can pass between synchronous helpers on one task. It cannot enter a
message. A descriptor can still move at spawn in both scheduler profiles.
A task or channel index can only originate in this run. The C boundary
accepts Int32 and exclusive descriptor slots. [Named workers](ADAMAS_SCHEDULER_SDD.md#typed-worker-results)
can return self-contained values and retain typed errors for each joiner.
The explicit channel element types `Task` and `Task(E)` still require an
Int32 success. Only the one-word handle crosses such a channel, with
the error type included in the static channel identity.

A struct supplies a single empty initializer with typed instance field
parameters. Closed generic instantiations substitute their own arguments.
An [exported template](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#g6b-exported-generic-value-structs)
retains its defining module across direct imports and aliases. Its
concrete arguments and resulting layout must be self-contained, even
when an argument occupies no field.
A [move-only specialization](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#g6d-multiple-owners-and-field-moves)
can transfer one field or the complete set of owned buffers to a named
worker in the single-file allocating profile. Its frame words alone
cannot transfer ownership, so it cannot enter a channel or a worker result.
A typed `getter field : T` or a typed method that reads one stored field
must agree with the initializer. Tuples support `Tuple(T, U)` and `{T, U}`.
A `StaticArray(T, N).new(value)` evaluates the fill once. A stored
`T[N]` or `StaticArray(T, N)` binds a struct's length parameter. The
[checked layout](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#g6a-staticarray-specializations)
supplies the element count for `.size` and the stride for projection.
Indices are constant and checked, except for checked dynamic access to
settlement rows. A handle-bearing array retains its group restriction.
The private word layout cannot substitute for a packed byte buffer.
Enum tags follow declaration order. Guarded match
arms contribute no unconditional coverage. Nested variant and Bool fields
participate in exhaustiveness checks. Bindings are read-only.

Unions are flattened and ordered by canonical type name. A member is
injected with its tag at a typed boundary. A direct `is_a?` or `nil?`
test on a local makes a single proven alternative available as a read-only
view in the corresponding `if` or `unless` arm. A sent nil has a selected
arm. A timeout or drained `receive_or(nil)` leaves `Channel.selected` at -1.

## Transfer invariant and bounds

- The compiler reserves live scratch words through each consuming step.
  A multiword assignment packs the entire value before writing the target.
  A spawn copies the parent frame and installs all typed arguments before
  the child can run. This also covers overlapping field permutations.
- The [channel runtime](../src/adamas_v2/native/scheduler/channels.c)
  checks type identity and width on every send and every receive arm
  before committing. A negative type tag identifies a layout that can
  carry handles, recursively through fields, variants and unions. Only
  the declaring group can send that layout into a channel. A parked
  task owns its copied message or fallback.
  Receiving a full FIFO copies the old head before a blocked sender can
  reuse the slot. Cancellation removes all registrations with one state
  change. Timeouts copy the entire fallback.
- Each task has 64 local words including temporaries and another 64 words
  for one pending transfer. A value can occupy at most 64 words. A frame
  may run out earlier if several live values overlap. The compiler rejects
  overlarge or recursive layouts and bounds type and pattern analysis.
- A [first-success race](ADAMAS_SCHEDULER_SDD.md#first-successful-result)
  uses the waiting task's existing eight channel indices, count, destination
  and width. On completion, a task can reuse its channel wait ticket for
  the monotonic completion order. Ticket exhaustion reports LIMIT before
  wraparound. A 64-bit mask identifies losing roots for the bounded
  cancellation walk. No task or run fields are added.
- [Ordered settlement](ADAMAS_SCHEDULER_SDD.md#ordered-task-settlement)
  evaluates task handles once, checks membership and parks on one live
  child at a time. All children can progress while the collector waits.
  Completion and cancellation both wake the collector to recheck the
  batch. Only terminal results are copied into bounded frame storage.
  The collector reuses the join index. No additional per-task storage
  is required.
- A [completion cursor](ADAMAS_SCHEDULER_SDD.md#results-in-completion-order)
  stores one count and one handle per input position in the existing
  frame. Delivered positions become zero, which is never a child ID.
  Each read scans the remaining IDs for the earliest terminal ticket.
  A delivered event costs one index word plus a settlement row. A parked
  owner reuses the join index for the cursor base and the arm count for
  the list length. The wake check reads IDs directly from the frame,
  so the eight channel arms do not limit the list. Both checks take
  linear time in the original list length. A cancellation walk issues
  tickets in creation order and completes cleanup even on ticket exhaustion.
  There are no additional task or run fields.
- A [continuation](ADAMAS_SCHEDULER_SDD.md#nested-continuations) occupies
  one ordinary task slot. Its entry step reuses the same wait state and
  join index as settlement. Before executing the block it checks the
  source's group and parent, then binds a successful result, forwards
  the typed error or cancels the waiting task. A skipped block still
  releases its captured descriptors. The compiler checks all block bodies,
  including those behind an already stopped source.
- The 64 channel identities and [read buffers](ADAMAS_SCHEDULER_SDD.md#reading-a-block)
  share 4096 words. Each FIFO reserves `capacity * width` words at the
  low end until its [owning scope](ADAMAS_SCHEDULER_SDD.md#structured-task-scopes)
  or the run ends. Rendezvous costs zero words. Each active buffer reserves
  `ceil(capacity / 4)` words at the high end. Four 4096-byte buffers or one
  16,384-byte buffer fit alongside rendezvous channels. Both allocation
  orders check the gap and report LIMIT on overflow. Task exit and
  cancellation release the buffer.
  The [runtime](../src/adamas_v2/native/scheduler/runtime.c) moves younger
  buffers up in reverse word order, rebases their task offsets and leaves
  low-end FIFO compaction independent. No pool pointer survives suspension.
  There is no heap fallback. The run structure has a 65536-byte compile-time
  upper bound. This excludes helper frames, the step's 64-word packing
  buffer and the caller's own stack usage.

## Scope of no alloc

Any root or worker marked `no alloc` requires a proof for the **whole
scheduled invocation**, including other workers, nested spawns, dead
source branches, cancellation, deadlock and error paths. An unknown
effect or an object that falls outside the checks below fails before
publication. The compiler trusts the sealed frontend, its generated
runtime, the manifested toolchain and the selected kernel ABI.

1. The compiler classifies effects on the sealed single-unit tree.
   For a scheduled program, the compiler checks every worker's failure
   signature and body, including failure operands and recovery arms.
   Other exception, contract and cleanup checks keep their own routes.
   Only the checked declarations receive project macro admission.
   A source call to a host function by name receives no exemption.
   For [async workers](ADAMAS_SCHEDULER_SDD.md#async-workers) the
   [syntax validator](../src/adamas_v2/frontend/syntax_tree_validator.cr)
   authenticates both opener tokens and the direct root declaration.
   The [scheduler](../src/adamas_v2/native/scheduler/expressions.cr)
   uses the existing worker launch, argument copy and descriptor move.
   Even an uncalled async worker is checked. The native compiler rejects
   any async declaration that would fall through to a scalar route.
   [Immediate await elision](ADAMAS_SCHEDULER_SDD.md#eliding-immediate-awaits)
   runs only after ordinary lowering has checked every worker, argument
   and frame. It can replace the dispatcher cases without changing
   source admission, the host effect set or the public ABI. The final
   dispatcher goes through the same IR and object checks below.
   [Private awaits in parallel workers](ADAMAS_SCHEDULER_SDD.md#private-awaits-in-parallel-workers)
   reserve IDs and track outstanding completions in fixed arrays within
   the same 65,536-byte run budget.
   [Private typed awaits](ADAMAS_SCHEDULER_SDD.md#private-typed-awaits)
   keep the ID and observation metadata in the existing task table.
   Only the caller's bounded frame and the reserved error buffer carry
   payloads. No new host effect is admitted.
2. The [runtime](../src/adamas_v2/native/scheduler/runtime.c) keeps queues,
   frames, pending values, descriptor ownership, poll arrays and byte
   buffers in bounded automatic storage. Only the operations present in
   the lowered program enable host code. The compiler propagates read and
   write requirements from named workers back to the corresponding
   argument slots until stable. Anonymous tasks inherit frame offsets.
   The runtime validates the whole batch before transfer. Block input
   uses the existing read direction, admission checks, poll and close
   paths. Only `ad_read_progress` issues the read. No new kernel helper
   or external symbol is needed.
   [Mixed listeners](ADAMAS_SCHEDULER_SDD.md#listening-to-multiple-sources)
   use up to two ordered watches per descriptor, one per direction. Only one
   task can own each of the 64 descriptors. Each readiness bit belongs to
   a parked arm and sampling it does not perform a byte transfer. The
   source descriptions reuse each task's pending-message storage. The
   65,536-byte bound on `ad_run` still applies. Poll arrays are separate
   bounded automatic storage. A readiness-only program must declare
   which descriptor directions it watches. On both Linux and Darwin the
   IR check distinguishes a poll with a descriptor list from a timer-only
   wait with a null pointer and zero count. The [persistent reactor](ADAMAS_SCHEDULER_SDD.md#persistent-readiness-queues)
   adds bounded registration tags and automatic event arrays. Only a
   transfer or descriptor listener admits the queue helpers. Creation,
   changes, waits and cleanup have separate caller checks. Kernel
   resource allocation falls outside the user-space heap contract.
3. The [backend](../src/adamas_v2/native/scheduler/backend.cr) requests
   `-fstack-protector-all`, disables builtin substitution and jump tables,
   and checks the generated LLVM IR before optimization. The
   [IR check](../src/adamas_v2/native/scheduler/host_effects.cr) requires
   `sspreq` on each function, permits only internal calls and checked
   arithmetic intrinsics, and binds every kernel operation to a private
   helper, specific callers and argument shapes. Only the matching inline
   assembly template can appear there, with fixed registers, side effects,
   condition codes and a memory clobber. The observed helper set bounds
   the final object even when optimization eliminates a dead path.
4. On Darwin the [object check](../src/adamas_v2/native/scheduler/object_proof.cr)
   requires one expected export and bounds the code, constants and compact
   unwind records of a thin arm64 Darwin relocatable. Each kernel helper
   that survives optimization must contain one `svc #0x80` and its exact
   adjacent selector and argument or error instructions. A branch or
   relocation into this sequence, an unexpected exception instruction,
   indirect transfer other than return, or any external function fails
   the check.
5. On Darwin the sole undefined symbol is `___stack_chk_guard`, read as data through
   paired GOT relocations. Each protected function needs initial and
   checking loads and a direct zero-addend failure edge. The seven
   small kernel entries use `noinline` and `optnone` so a specialized
   timer-only poll cannot reuse a cached canary across the trap.
   The backend adds one [internal failure target](../src/adamas_v2/native/scheduler/kernel.cr)
   before running LLVM. The object check requires that local
   `___stack_chk_fail` to be a terminal `brk #1` with no frame. This keeps
   compiler-generated canary checks and removes the external reporting
   routine. Corruption traps instead of invoking libc diagnostics.

### Scripted execution

The [replay profile](ADAMAS_SCHEDULER_SDD.md#repeatable-schedules)
replaces the kernel adapter at compile time. It keeps the sealed source
checks, ready queue, transfer and cancellation paths, protected IR and
final object verification. The admitted kernel helper set is empty even
for a source program containing timers or descriptor operations. The
[adapter](../src/adamas_v2/native/scheduler/replay.h) uses a caller-owned
fixed script and trace plus a pointer and EOF bitmap inside the bounded
run. There are no host callbacks. An event or trace overflow cannot
switch to a heap allocation or to native I/O.

The [publication probes](../spec/native/adamas_scheduler_linux_spec.cr)
inject an otherwise unused allocation directly into the polling, byte
transfer and dispatch helpers before optimization. The Darwin client
also checks the replay object for zero kernel transitions and measures
heap calls around actual invocations. Refresh these checks after changing
the adapter, runtime, target or toolchain.

### Darwin kernel calls and trust boundary

The [private runtime](../src/adamas_v2/native/scheduler/kernel.h) targets
`aarch64-apple-darwin25.6.0` in the Darwin profile. The manifest declares
the ABI. It cannot attest the kernel version of a future host.
These are XNU implementation interfaces. A deployment must match this
kernel ABI. There is no runtime OS-version check or libc fallback.
Ordinary scheduled programs use libc for the corresponding calls.

| Lowered operation | Allowed selectors in x16 |
| --- | --- |
| Channels, joins, yields, literal zero timeouts | None on their own |
| Nonzero or dynamic durations | Continuous time −4, timebase −89, poll 417 |
| Descriptor admission, fallback and cleanup | F_GETFL 406, poll 417, close 399 |
| Descriptor waits | kqueue 362, kevent64 369 |
| Byte transfer | Read 396 and/or write 397 as used |

The [Darwin wait entry](https://github.com/apple-oss-distributions/xnu/blob/main/bsd/kern/syscalls.master#L534)
uses the [48-byte event](https://github.com/apple-oss-distributions/xnu/blob/main/bsd/sys/event.h)
with eight-byte alignment, a 64-bit tag and two zeroed extension words
on input. Static assertions pin the layout, the 16-byte timespec and
`KEVENT_FLAG_IMMEDIATE == 1`. The seven arguments occupy x0 through x6.
Updates pass one change, no output, zero flags and a null timeout.
Waits pass no changes and a bounded result array. For a zero budget
x5 holds the immediate flag and x6 is null. Other waits pass zero
flags and either a finite timespec or a null pointer for no deadline.
The pre-optimization proof pins these call shapes, then checks the
entire argument setup through the seven fixed-register assembly inputs.
A different Clang lowering requires revalidation. The final object
must use the admitted selector and the checked carry sequence.

The [read, write, poll, flags and close entries](https://github.com/apple-oss-distributions/xnu/blob/xnu-12377.121.6/bsd/kern/syscalls.master#L590-L626)
are the non-cancelling variants. The flags query fixes x1 to F_GETFL (3)
and x2 to zero. On a [BSD error](https://github.com/apple-oss-distributions/xnu/blob/xnu-12377.121.6/bsd/dev/arm/systemcalls.c#L496-L529)
the kernel sets carry and returns a positive error number in x0. An
immediate conditional negation distinguishes failure from a positive byte
count. The scheduler handles the result locally and reports errors through
the result record. It neither consults nor sets thread-local `errno`.
These operations supply no pthread cancellation point. Scheduler task
cancellation still closes owned descriptors.

The [continuous clock](https://github.com/apple-oss-distributions/xnu/blob/xnu-12377.121.6/osfmk/arm64/sleh.c#L2743-L2803)
and [timebase](https://github.com/apple-oss-distributions/xnu/blob/xnu-12377.121.6/osfmk/kern/syscall_sw.c#L198-L204)
are Mach traps with direct results. The first timed wait fetches the
scale into the zeroed run. To convert ticks, divide by the denominator
first, scale the quotient and the remainder separately, and check the
sum before multiplying. The remainder and numerator are both at most
32 bits. An invalid ratio, zero sample or unrepresentable result reports
CLOCK with EIO. Absolute deadlines include system sleep, as with the
previous raw clock. A relative poll can still delay dispatch after wake.
Ordinary deadlines retain `CLOCK_MONOTONIC`.

The allocation guarantee spans compiler-generated execution from the
scheduler entry through these kernel transitions, including ordinary
error paths and task cancellation. No libc function implementation is
assumed allocation-free. The trusted base includes the sealed compiler,
generated runtime, manifested toolchain, normal link semantics, a valid
initialized canary and the specified XNU ABI. Process startup, loader
work, the host and its signal handlers, asynchronous thread cancellation,
kernel memory and the optional separate printing driver are outside that
boundary. The caller supplies sufficient stack and exclusive descriptors.
These checks apply to the generated object. They do not establish safety
of arbitrary machine code, a modified linked image or a future OS release.

### Linux x86-64 and AArch64 proof boundary

The Linux profiles accept a closed, single-unit Adamas scheduler with
`no alloc` on the root or any worker. Only the LP64 little-endian triples
`x86_64-unknown-linux-gnu` and `aarch64-unknown-linux-gnu` qualify. The
compiler retains aggregate source-effect admission. Crystal macro lookup,
a pinned Crystal source environment, other native lanes and ordinary
Linux scheduler builds are outside these profiles.

The acceptance test requires both a protected, freestanding LLVM module
and a checked ELF relocatable. Removing a guard check, adding a foreign
call or changing a syscall selector must prevent publication. Both modes
must execute real I/O, channel waits and deadlines on both Linux ABIs.
Startup, signal handlers, host bindings and memory used by the kernel
remain outside the invocation. Any ABI, compiler or object change
requires rerunning the checks on the intended targets.

The [runtime](../src/adamas_v2/native/scheduler/linux_kernel.h) uses the
[x86-64](https://github.com/torvalds/linux/blob/v6.12/arch/x86/entry/syscalls/syscall_64.tbl)
and [AArch64](https://github.com/torvalds/linux/blob/v6.12/include/uapi/asm-generic/unistd.h)
Linux syscall tables. The IR verifier checks immediate selectors, register
constraints, fixed arguments, callers and the exact set of helpers implied
by the source. The machine verifier checks the corresponding instructions
in each helper. No kernel entries are needed for untimed channel traffic.

| Operation | x86-64 `syscall` in EAX | arm64 `svc #0` in X8 |
| --- | ---: | ---: |
| read | 0 | 63 |
| write | 1 | 64 |
| close | 3 | 57 |
| fcntl with F_GETFL | 72 | 25 |
| ppoll with a null signal mask | 271 | 73 |
| epoll_create1 with EPOLL_CLOEXEC | 291 | 20 |
| epoll_ctl | 233 | 21 |
| epoll_pwait with null mask and 8-byte signal set size | 281 | 22 |
| clock_gettime with CLOCK_BOOTTIME | 228 | 113 |

The private epoll event uses the Linux UAPI layout. The x86-64
structure is packed to 12 bytes with the tag at offset 4. The arm64
structure occupies 16 bytes with the tag at offset 8. The guest kernel
probe places the final complete record against a protected page and
checks registration, tag replacement, readiness and removal.

Kernel errors arrive as negative values. The runtime converts them into
positive Linux errno values in the result without consulting thread-local
errno. It refuses O_PATH and checks nonblocking access before ownership
transfer. Each [ppoll](https://github.com/torvalds/linux/blob/v6.12/fs/select.c)
gets a fresh relative timeout or a null pointer for indefinite waits.
After EINTR the scheduler recomputes remaining time against the absolute
[boot-time clock](https://github.com/torvalds/linux/blob/v6.12/include/uapi/linux/time.h).
Deadlines include suspend time. A relative kernel wait can delay dispatch
after resume. File operations still follow the host's SIGPIPE policy.

The [backend](../src/adamas_v2/native/scheduler/linux_backend.cr) compiles
embedded C with only the pinned freestanding stdint.h, no target sysroot,
no builtin calls, no jump tables and stack protection on every function.
Release runs the LLVM O2 pipeline. Both modes constrain machine scheduling
and common subexpression elimination to preserve distinct guard loads and
a checkable instruction order. For Linux AArch64 `no alloc` programs with
`Task.first_success`, the [dispatcher declaration](../src/adamas_v2/native/scheduler/types.h)
also disables tail calls on `ad_step`. LLVM 22 otherwise shares a stack
comparison across distant exits in the large
[first-success fixture](../spec/native/fixtures/hosted_scheduler/first_success.adm).
The [publication test](../spec/native/adamas_scheduler_linux_spec.cr)
requires the same stack protection and proof as every other export. The
[ELF verifier](../src/adamas_v2/native/scheduler/elf_proof.cr) checks the
relocatable before either export or static linking. It parses ELF sections,
symbols, relocations and instruction boundaries, matches objdump bytes
against the object, and checks direct control flow, kernel templates,
stack checks on return paths and a local terminal failure instruction.
Only recognized data and arithmetic instructions or padding may fall
through without a separate control-flow check. New code generation
patterns require review before the verifier accepts them.
The verifier is specific to this compiler pipeline. It trusts the compiler
and decoder and does not attest arbitrary machine code or a host relink.

| Host contract | x86-64 | arm64 |
| --- | --- | --- |
| Initialized canary | per-thread FS + 40 | global `__stack_chk_guard` data |
| Permitted undefined symbols | none | only `__stack_chk_guard` |
| Local stack failure | `ud2` | `brk #1` |

The C host provides a stable initialized guard and a compatible ABI.
The freestanding header probes cover C11, C23 and C++20. Without a target
libc inventory, the caller must also avoid symbol and macro conflicts
with its actual host. The [static executable](../src/adamas_v2/native/scheduler/linux_start.S)
has its own entry with no CRT. It seeds the canary from
[AT_RANDOM](https://github.com/torvalds/linux/blob/v6.12/include/uapi/linux/auxvec.h),
sets the x86 thread base using
[ARCH_SET_FS](https://github.com/torvalds/linux/blob/v6.12/arch/x86/include/uapi/asm/prctl.h)
and traps on failed setup. Startup, exit and optional test printing
are separate from the checked object. The linker and normal relocation
semantics remain trusted. The executable check requires a static ELF
with an executable entry, a non-executable stack and no writable code.

#### Building and testing the Linux profiles

The checked-in [x86-64](../tools/native/linux-x86_64.json) and
[arm64](../tools/native/linux-aarch64.json) manifests describe the macOS
cross-build host. They pin LLVM 22.1.8, LLD 23.1.8, the resource header,
selected tool libraries and the frontend oracle manifest. Other hosts
need equivalent locally verified paths and hashes. Build the CLI with the
project's pinned Crystal compiler, then select the matching pair explicitly.

```sh
arch=x86_64  # or aarch64
target="$arch-unknown-linux-gnu"
manifest="$PWD/tools/native/linux-$arch.json"
root="$PWD/spec/native/fixtures/hosted_scheduler"
./adamas-v2 --experimental-adamas --project-root "$root" \
  --source "$root/heap_probe.adm" --target "$target" --mode release \
  --toolchain-manifest "$manifest" --output-dir "$PWD/linux-export"

tools/native/test_linux_scheduler.sh --cli "$PWD/adamas-v2" \
  --manifest "$manifest" --target "$target" --mode release \
  --cc "zig cc -target $arch-linux-musl -static" --nm /path/to/llvm-nm \
  --out "$PWD/witness-$arch" --compile-only
```

Use a fresh output directory for each architecture and mode. Copy the
witness directory and script to matching Linux, then run
`bash test_linux_scheduler.sh --run-only --out /path/to/witness`.
Alternatively run every executable in its `bin` directory under the
matching Linux kernel. The C client in this example uses static musl.
The generated object has no libc function dependency. The suite includes
real partial I/O, cancellation, ownership, deadlines, guard mutation and
ABI probes. Linker wrappers count allocator and libc calls and deliberately
exercise the counters outside the measured intervals. They provide path
evidence alongside the compiler checks.

The test executable deliberately changes a live canary in a child process
and requires the generated local trap. Only the test signal handler that
changes the guard and the test constructor that initializes it can return
across a guard change, so those two client functions omit stack checks.
No scheduler function receives this exemption. The test driver and
startup code are outside the checked invocation.

## Reproduction

Run `crystal spec spec/native/adamas_scheduler*_spec.cr` using the pinned
compiler and a verified native toolchain manifest. The hosted tests link
real clients in debug and release and independently inspect undefined
symbols. The [fixtures](../spec/native/fixtures/hosted_scheduler) exercise
generic structs and FIFO replacement (`messages`), guarded nested variants
(`variants`), numeric and literal transport (`words`), aliases and optional
values (`unions`), task forwarding and self-join rejection (`handles`),
pool exhaustion and failure recovery (`pool`), real timeouts (`expiry`),
and selecting a multiword result after two partial descriptor reads
(`typed_race` with the same C client as `race`).
The [host tests](../spec/native/adamas_scheduler_host_effects_spec.cr)
inspect the exact selector list in disassembly as well as the sole
undefined data symbol. They exercise elapsed time, full-pipe cancellation
(`pressure`), duplex sockets, broken pipes and failed admission. A client
changes a test-owned canary during a real wait and must observe SIGTRAP.
Ordinary builds retain the scripted libc tests for short writes, readiness
races and injected failures. The [kernel probe](../spec/native/fixtures/hosted_scheduler/kernel_probe.c)
checks the actual helpers against the host clocks, a wide arithmetic
oracle, interrupted poll, untouched errno and buffers next to a protected
page, including intentional EFAULT cases. The object tests mutate guard
loads, failure edges, branch targets, relocations and trap instructions.

The `timeline`, `settled`, `continuations`,
[`completions`](../spec/native/fixtures/hosted_scheduler/completions.c),
[`awaiting`](../spec/native/fixtures/hosted_scheduler/awaiting.c),
[`listening`](../spec/native/fixtures/hosted_scheduler/listening.c),
[`multiplex`](../spec/native/fixtures/hosted_scheduler/multiplex.c),
[`regions`](../spec/native/fixtures/hosted_scheduler/regions.c),
[`elision`](../spec/native/fixtures/hosted_scheduler/elision.c),
[`parallel_await`](../spec/native/fixtures/hosted_scheduler/parallel_await.c),
[`typed_elision`](../spec/native/fixtures/hosted_scheduler/typed_elision.c) and
[`read_into`](../spec/native/fixtures/hosted_scheduler/read_into.c)
clients each link a native export and its replay counterpart. Each
invocation checks the allocation and release counters. The [publication tests](../spec/native/adamas_scheduler_linux_spec.cr)
also insert a call to `malloc` inside the unoptimized LLVM bodies of the
replay helpers, batch collector, continuation step, cursor registration,
next delivery, wake check, child validation and row copy. For
[`await`](ADAMAS_SCHEDULER_SDD.md#awaiting-a-task) the tests inject into
`ad_join`, `ad_observe_join` and `ad_finish_error`. The parallel chain
adds `ad_hold_await`, `ad_available_id`, `ad_finish_await` and `ad_step`.
The typed chain checks `ad_hold_typed_await`, `ad_fail_await`,
`ad_observe_join`, `ad_finish_await` and `ad_step` on its own dispatcher.
Block input checks `ad_buffer_init`, `ad_buffer_get`, `ad_buffer_release`,
`ad_read_into`, `ad_read_progress` and `ad_replay_read_into`.
For [private reads](ADAMAS_SCHEDULER_SDD.md#checked-private-buffer-reads)
the checked load is already inline in `ad_span` before optimization.
A [guarded loop](ADAMAS_SCHEDULER_SDD.md#guarding-a-private-read-loop)
can also load directly inside that same function. The Linux test
requires both forms, injects `malloc` into their containing function
and checks that ordinary dispatch still calls the validated slot
helper. The range proof grants no exception to the allocation checks.
[Local turns](ADAMAS_SCHEDULER_SDD.md#continuing-local-turns) add
`ad_local_allowed`, `ad_local_next` and the profiled `ad_profile_dispatch`.
Each injected call must prevent publication with `NoAllocUnproven`. For
[`listen`](ADAMAS_SCHEDULER_SDD.md#listening-to-channel-events) they cover
`ad_step`, `ad_recv`, `ad_receive_closed` and `ad_expire`. The mixed case
adds `ad_mux_arm`, `ad_mux_wait`, `ad_mux_scan`, `ad_mux_schedule`,
`ad_watch_io` and `ad_poll`. The [watch-only test](../spec/native/adamas_scheduler_multiplex_spec.cr)
also checks the five Darwin selectors for admission, readiness and cleanup
and reads back the untouched byte from a duplicate descriptor. The
[Linux IR checks](../spec/native/adamas_scheduler_linux_ir_spec.cr)
reject a descriptor poll without a declared watch or transfer, and
reject swapping the descriptor and timer-only argument shapes.
The [profile client](../spec/native/fixtures/hosted_scheduler/profile.c)
exercises the instrumented native export. It checks that the two slots
are visited on each scheduler poll while the reader is parked, and that
ready input and EOF need only descriptor admission. Run it separately
with `--case profile` or as part of the full Linux suite.
For the async collector, allocation mutations cover `ad_spawn`,
`ad_scope_enter`, `ad_scope_leave`, `ad_scope_release` and `ad_scope_abort`.
Each allocation mutation must report `NoAllocUnproven` for the affected
helper and leave no published files. The tests also compare AArch64
release objects and headers for `await` versus `.join` and for
overlapping async calls versus explicit `spawn` in native and replay builds.
For the serial chain the tests inspect the body of `ad_step` before O2.
Checked multiplication and addition remain. Only the native direct-await
version omits both `ad_spawn` and `ad_join`. A separate mutation inserts
`malloc` in that reduced body and requires rejection before publication.
The explicit-task and direct-await replay objects must be byte-identical.
For the parallel chain the pre-O2 dispatcher must keep two public launches
and joins. Two private calls reserve IDs in place of their spawn and join
pairs. The paired client checks cancellation between the private calls
and the full replay dispatch counts.

The [heap witness](../spec/native/fixtures/hosted_scheduler/heap_probe.c)
links a [test-only interposer](../spec/native/fixtures/hosted_scheduler/heap_observe.c).
It counts calls through public allocator, typed and zone APIs during the
first and subsequent invocations. Direct allocation, libc duplication,
zone allocation and a replacement clock that allocates must each trigger
the counters outside the measured interval. The replacement clock must
never run inside an invocation. Before writing a marker, the
[measured program](../spec/native/fixtures/hosted_scheduler/heap_probe.adm)
runs 80 scopes with a buffered channel, a joining parent and a waiting
child. It cancels the subtree and reuses storage on each round. Each
scope then races a blocked receiver against a plain result and joins
a worker that propagates a typed race through `try`. One contender
forwards a nested join and the other always fails. The first round
checks success. The next 79 check distinct first-argument error payloads
when both fail. The program then waits for partial input and runs real channel
deadlines. The suite also covers EOF, truncation and rejected ownership
transfer. A positive count fails the test. Zero observed calls are
empirical evidence for those paths. Private allocator calls and direct
VM operations can evade these hooks.

Recheck after changing the source classifier, layouts, runtime, IR
spelling, object generator, optimizer, manifest, SDK, operating system
or final host bindings. Reassess the platform assumptions on every
target change.
