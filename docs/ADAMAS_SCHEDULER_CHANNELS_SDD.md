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
| Channel(T), Task | One index into this invocation's permanent identity table |
| Tuple, static array, value struct | Concatenated field layouts |
| Enum with optional payloads, union, T? | One tag and space for the largest alternative, zero padded |

Numeric transport and equality cover more types than arithmetic. Checked
arithmetic and ordered comparisons operate on Int32. String operations
are limited to literal transport and equality. A dynamic string, mutable
class, general Array, Slice, pointer, borrowed descriptor, recursive inline
value or unknown representation has no safe copy rule here. A descriptor
can still move at spawn in both scheduler profiles. A task or channel
index can only originate in this run. The C boundary accepts Int32 and
exclusive descriptor slots. Task results remain Int32.

A struct supplies a single empty initializer with typed instance field
parameters. Closed generic instantiations substitute their own arguments.
A typed `getter field : T` or a typed method that reads one stored field
must agree with the initializer. Tuples support `Tuple(T, U)` and `{T, U}`.
A `StaticArray(T, N).new(value)` evaluates the fill once. Indices are
constant and checked. Enum tags follow declaration order. Guarded match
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
  before committing. A parked task owns its copied message or fallback.
  Receiving a full FIFO copies the old head before a blocked sender can
  reuse the slot. Cancellation removes all registrations with one state
  change. Timeouts copy the entire fallback.
- Each task has 64 local words including temporaries and another 64 words
  for one pending transfer. A value can occupy at most 64 words. A frame
  may run out earlier if several live values overlap. The compiler rejects
  overlarge or recursive layouts and bounds type and pattern analysis.
- The 64 channel identities share 4096 FIFO words. Each creation reserves
  `capacity * width` for the rest of the invocation. Rendezvous costs zero
  FIFO words. Overflow reports LIMIT before publishing a handle. There is
  no dynamic fallback. The run structure has a 65536-byte compile-time
  upper bound. This excludes helper frames, the step's 64-word packing
  buffer and the caller's own stack usage.

## Scope of no alloc

Any root or worker marked `no alloc` requires a proof for the **whole
scheduled invocation**, including other workers, nested spawns, dead
source branches, cancellation, deadlock and error paths. An unknown
effect or an object that falls outside the checks below fails before
publication. The compiler trusts the sealed frontend, its generated
runtime, the manifested toolchain and the arm64 Darwin ABI.

1. The compiler classifies effects on the sealed single-unit tree.
   Existing failure, exception, contract and cleanup checks keep their own
   routes. Only the checked declarations receive project macro admission.
   A source call to a host function by name receives no exemption.
2. The [runtime](../src/adamas_v2/native/scheduler/runtime.c) keeps queues,
   frames, pending values, descriptor ownership, poll arrays and byte
   buffers in bounded automatic storage. Only the operations present in
   the lowered program enable host code. The compiler propagates read and
   write requirements from named workers back to the corresponding
   argument slots until stable. Anonymous tasks inherit frame offsets.
   The runtime validates the whole batch before transfer.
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
4. The [object check](../src/adamas_v2/native/scheduler/object_proof.cr)
   requires one expected export and bounds the code, constants and compact
   unwind records of a thin arm64 Darwin relocatable. Each kernel helper
   that survives optimization must contain one `svc #0x80` and its exact
   adjacent selector and argument or error instructions. A branch or
   relocation into this sequence, an unexpected exception instruction,
   indirect transfer other than return, or any external function fails
   the check.
5. The sole undefined symbol is `___stack_chk_guard`, read as data through
   paired GOT relocations. Each protected function needs initial and
   checking loads and a direct zero-addend failure edge. The seven
   small kernel entries use `noinline` and `optnone` so a specialized
   timer-only poll cannot reuse a cached canary across the trap.
   The backend adds one [internal failure target](../src/adamas_v2/native/scheduler/kernel.cr)
   before running LLVM. The object check requires that local
   `___stack_chk_fail` to be a terminal `brk #1` with no frame. This keeps
   compiler-generated canary checks and removes the external reporting
   routine. Corruption traps instead of invoking libc diagnostics.

### Darwin kernel calls and trust boundary

The [private runtime](../src/adamas_v2/native/scheduler/kernel.h) targets
`aarch64-apple-darwin25.6.0` only. A different target fails the proof.
These are XNU implementation interfaces. A deployment must match this
kernel ABI. There is no runtime OS-version check or libc fallback.
Ordinary scheduled programs keep their existing libc calls.

| Lowered operation | Allowed selectors in x16 |
| --- | --- |
| Channels, joins, yields, literal zero timeouts | None on their own |
| Nonzero or dynamic durations | Continuous time −4, timebase −89, poll 417 |
| Descriptor admission and cleanup | F_GETFL 406, poll 417, close 399 |
| Byte transfer | Read 396 and/or write 397 as used |

The [BSD entries](https://github.com/apple-oss-distributions/xnu/blob/xnu-12377.121.6/bsd/kern/syscalls.master#L590-L626)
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

The [heap witness](../spec/native/fixtures/hosted_scheduler/heap_probe.c)
links a [test-only interposer](../spec/native/fixtures/hosted_scheduler/heap_observe.c).
It counts calls through public allocator, typed and zone APIs during the
first and subsequent invocations. Direct allocation, libc duplication,
zone allocation and a replacement clock that allocates must each trigger
the counters outside the measured interval. The replacement clock must
never run inside an invocation. The measured program writes a marker,
waits for partial pipe input and runs real channel deadlines. The suite also covers EOF,
truncation and rejected ownership transfer. A positive count fails the
test. Zero observed calls are empirical evidence for those paths. Private
allocator calls and direct VM operations can evade these hooks.

Recheck after changing the source classifier, layouts, runtime, IR
spelling, object generator, optimizer, manifest, SDK, operating system
or final host bindings. Reassess the platform assumptions on every
target change.
