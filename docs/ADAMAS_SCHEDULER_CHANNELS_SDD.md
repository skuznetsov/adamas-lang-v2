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
   `-fstack-protector-all` and disables builtin substitution and jump
   tables for this profile. The [IR check](../src/adamas_v2/native/scheduler/host_effects.cr)
   requires LLVM `sspreq` on every definition. It checks direct calls,
   their generated callers, argument shapes, the Darwin command and clock
   constants before optimization. The downstream import set comes from
   calls actually observed in this IR. An optimizer can remove calls.
4. The [object check](../src/adamas_v2/native/scheduler/object_proof.cr)
   requires one expected export and bounds the code, constants and compact
   unwind records of a thin arm64 Darwin relocatable. Each function in
   the emitted symbol table needs initial and checking canary loads and
   a direct failure edge. Only matching GOT page and load relocations
   with the expected register chain can reference the guard. A host
   function requires a direct zero-addend branch in executable text.
   Weak, common, unused or unaccounted imports, indirect transfers other
   than ordinary returns, traps and unsupported object forms fail the check.

### Darwin calls and trust boundary

| Lowered operation | Permitted external dependencies |
| --- | --- |
| Every protected object | `__stack_chk_guard` as data and `__stack_chk_fail` on corruption |
| Channels, joins, yields, literal zero timeouts | No additional dependencies |
| Nonzero or dynamic durations | `clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)`, `poll`, `__error` |
| Descriptor admission and cleanup | `fcntl(fd, F_GETFL, 0)`, `poll`, `close`, `__error` |
| Byte transfer | `read` and/or `write` according to the operations used |

The table uses C names. Darwin adds a leading underscore in the object.
The explicit zero supplies the integer consumed by the
[Darwin fcntl wrapper](https://github.com/apple-oss-distributions/xnu/blob/main/libsyscall/wrappers/cancelable/fcntl-base.c#L31-L83).
For protected deadlines the [Darwin raw clock path](https://github.com/apple-oss-distributions/Libc/blob/main/gen/clock_gettime.c#L71-L126)
uses continuous Mach time and the timebase conversion, avoiding the
wall-clock and boot-time fallback. Ordinary deadlines retain
`CLOCK_MONOTONIC`. Neither profile mixes clock domains within a run.

The static guarantee covers the generated object. Extending it through
system calls assumes the platform implementations of these specific
operations use no user heap during normal execution, including ordinary
error returns. The caller must provide an initialized host with ordinary
bindings, stable descriptors and sufficient stack. Loader binding, process
startup, arbitrary replacements or callbacks, signal handlers, pthread
cancellation, kernel memory, and the [fatal stack corruption handler](https://github.com/apple-oss-distributions/Libc/blob/main/sys/OpenBSD/stack_protector.c)
are outside the guarantee. Scheduler task cancellation is covered.
The optional printing driver is a separate translation unit. These
checks do not prove arbitrary machine code or libSystem implementations.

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
also check actual elapsed time, full-pipe cancellation (`pressure`),
partial writes and duplex sockets (`writing`), interrupted polling, invalid
watches, close-once reuse and rejected admission. The object tests mutate
guard loads, branch targets, import attributes and relocation kinds.
One test client supplies its own guard and failure handler. It changes
the test canary during a clock call and succeeds only if control reaches
the failure handler before the scheduler returns.

The [heap witness](../spec/native/fixtures/hosted_scheduler/heap_probe.c)
links a [test-only interposer](../spec/native/fixtures/hosted_scheduler/heap_observe.c).
It counts calls through public allocator, typed and zone APIs during the
first and subsequent invocations. Direct allocation, libc duplication
and zone allocation must each trigger the counters outside the measured
interval. The measured program writes a marker, waits for partial pipe
input and runs real channel deadlines. The suite also covers EOF,
truncation and rejected ownership transfer. A positive count fails the
test. Zero observed calls are empirical evidence for those paths. Private
allocator calls and direct VM operations can evade these hooks.

Recheck after changing the source classifier, layouts, runtime, IR
spelling, object generator, optimizer, manifest, SDK, operating system
or final host bindings. Reassess the platform assumptions on every
target change.
