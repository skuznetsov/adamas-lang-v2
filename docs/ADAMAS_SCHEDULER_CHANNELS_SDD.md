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
can still move at spawn in the ordinary I/O profile. A task or channel
index can only originate in this run. The C boundary accepts Int32 and,
outside the closed proof, descriptor slots. Task results remain Int32.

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

Any root or worker marked `no alloc` requires a closed implementation of
the **whole scheduled invocation**, including other worker bodies, nested
spawns, dead source branches, cancellation, deadlock and error paths.

1. The compiler classifies effects on the sealed single-unit tree. Existing
   failure, exception, contract and cleanup checks retain their own routes.
   The scheduler admits only understood expressions, layouts and workers.
   Project macro admission recognizes only the exact checked declaration
   nodes on the same tree. Unknown code cannot acquire this exemption.
2. The [runtime](../src/adamas_v2/native/scheduler/runtime.c) stores all
   queues, frames, values and identities in fixed automatic storage.
   Indefinite channel waits, joins, yields and literal zero timeouts need
   no host calls. A nonzero or dynamic timeout, real clock, descriptor or
   opaque call prevents this proof. The ordinary scheduler retains these
   I/O and timing operations where supported.
3. The [backend](../src/adamas_v2/native/scheduler/backend.cr) specializes
   out the host paths and compiles freestanding C without builtins, jump
   tables or the stack protector for this object only. The stack protector
   would import the host guard and failure handler. This tradeoff keeps the
   object self-contained. Fixed array bounds and runtime index validation
   remain required. The ordinary hosted path retains the toolchain defaults.
4. After LLVM code generation and before publication, the
   [object check](../src/adamas_v2/native/scheduler/object_proof.cr)
   requires a thin arm64 Darwin relocatable with one expected export, zero
   imports and only admitted code, constants and unwind metadata. It checks
   table ranges, symbols, relocations and direct branch destinations. It
   rejects indirect control transfers other than ordinary returns, exception
   instructions, unsupported sections and unrecognized object forms.

This is a compiler guarantee under the trusted frontend, generated C
runtime, manifested toolchain and target ABI. The object check supplements
source and storage checks. It cannot establish the semantics of arbitrary
machine code. The host, loader, executable startup and optional printing
driver are outside the invocation. The guarantee covers heap allocation.
It does not ensure sufficient caller stack, progress, success or absence
of resource limits.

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
The object tests also feed imported, indirect, malformed and misrelocated
objects to the checker. Recheck after changing the source classifier,
layouts, runtime, object generator, optimizer, manifest or target ABI.
