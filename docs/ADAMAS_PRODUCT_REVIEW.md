# Adamas as a systems language

Product review on 2026-12-29, based on the task branch at `89e965dd`.
The priorities below are proposals. The [A/A study](FRONTIER_SDD.md#region-aa)
records the measurements. No compiler or runtime behavior changed.

[Step 67](FRONTIER_SDD.md#typed-worker-values) subsequently added typed
worker results and bounded reads. The measurements and counterexamples
below describe the earlier revision.

## What would make a developer choose it?

A practical first product is a concurrent component that a team can ship
inside an existing service. A developer writes ordinary structured code,
declares the resource boundaries that matter and gets a typed outcome for
each operation. A reviewer can inspect what the compiler established and
replay a failure without recreating the original network timing.

There is a working nucleus. [One scope](ADAMAS_SCHEDULER_SDD.md#ordered-task-settlement)
can run several readers, wait in input order or process completions, and
represent typed failures and cancellation separately. The [backend](../src/adamas_v2/native/scheduler/backend.cr)
checks the scheduled no-allocation path in LLVM IR and checks the emitted
[Darwin object](../src/adamas_v2/native/scheduler/object_proof.cr).
[Linux](../src/adamas_v2/native/scheduler/linux_backend.cr) has its own
ELF checks. These are checks on a trusted pipeline and a restricted export.
The C host, kernel, TLS provider and arbitrary foreign code are outside it.

In ordinary code the [hybrid memory design](MEMORY_SDD.md) can save users
from manually choosing storage in some cases. A previous [constant graph](../tools/benchmarks/graph_lifetime/README.md)
took 70.260 ns with counted heap storage, 2.086 ns with proved stack
placement and folding, and 2.092 ns in Rust. The latter ranges overlap.
The [field tests](../tools/benchmarks/field_access/README.md) found no
consistent lead. Removing entire allocations and exposing ordinary code to
LLVM is worth investigating on dynamic data. A general speed advantage
remains unproven. Preserve automatic fallback for ordinary code. When a
user explicitly asks for `no alloc`, losing the proof must stop publication.

## Where a second application breaks the illusion

The current scheduled profile accepts a single unit and uses a single
cooperative thread. Its [storage](../src/adamas_v2/native/scheduler/types.h)
allows 64 task identities including the root, 64 local words per task and
a shared 4,096-word pool. The [64 KiB check](../src/adamas_v2/native/scheduler/runtime.c)
covers the run structure alone. It gives no bound on total stack usage,
latency or progress. Simultaneous I/O does not imply CPU parallelism.

Three small edits to the [monitor](../tools/benchmarks/region_state_select/monitor.adm)
expose composition gaps. The control reproduced the original release object.
The pinned CLI refused each edit separately.

| Developer intent | Observed result | What a useful interface should provide |
| --- | --- | --- |
| Return the incident count and open flag as a pair | [Worker signatures](../src/adamas_v2/native/scheduler/program.cr) require Int32. The sample packs the two fields arithmetically. | A bounded value that survives await, match and settlement, with visible layout costs. Keep ABI encoding at the boundary. |
| Read at most the remaining frame length | [The call](../src/adamas_v2/native/scheduler/read_buffer.cr) accepts one local buffer. | A checked, noncopying way to bound the next read and preserve the unread suffix. |
| Add `no raise` to the fallible `no alloc` async worker | The diagnostic cites an incompatible async unit and spans the worker. | Point to the offending clause and explain the supported combination. The [scalar guarantee](ADAMAS_NO_RAISE_SDD.md) allows traps and typed failures. |

The first two restrictions interact. A useful decoder must preserve both
the message boundary and its structured result. Try this held-out input
with the original release hosts. Ask for one sample per feed, send 199 on
all four and append a suffix to the first feed before dispatch. Inspect
the first row and the bytes left on the parent's copy of that socket.

| Suffix | Adamas, capacity 256 | Adamas, capacity 1, and C, Go, Rust at width 256 |
| --- | --- | --- |
| Empty | 0 | 0 |
| 200, 200, 200 | 3, suffix consumed | 0, suffix intact |
| 252 | 120, suffix consumed | 0, suffix intact |

The monitor documents its one-report assumption. [Block reads](ADAMAS_SCHEDULER_SDD.md#reading-a-block)
may use the whole capacity. The result is correct under that contract.
A framed reader can already retain excess bytes itself, use an exact
one-to-three-byte operation for a small header or reduce the buffer size.
A bounded read would remove that bookkeeping when the record length is
known. Limiting only the scan after reading would still lose the suffix.

## What to learn from the alternatives

These are reference designs. The A/A window timed only the dedicated C,
Go and Rust/Tokio implementations. It gives no C++ or Zig ranking.

| Reference | The bar it sets | A test Adamas should pass |
| --- | --- | --- |
| C and [libuv](https://docs.libuv.org/en/v1.x/design.html) | A direct loop controls the work explicitly. libuv offers portable event-driven I/O. | Export a small component with clear descriptor ownership. Compare against both a focused loop and a version with equivalent cancellation and cleanup. |
| C++ and [Boost.Asio](https://www.boost.org/doc/libs/latest/doc/html/boost_asio/overview/composition/parallel_group.html) | Experimental parallel groups already compose waits and cancel remaining operations. | Change from collecting every outcome to a deadline or first success without rewriting lifetime management. Check losing side effects. |
| Rust, [Tokio](https://docs.rs/tokio/latest/tokio/task/struct.JoinSet.html) and [Embassy](https://docs.embassy.dev/embassy-executor/) | Tokio returns tasks in completion order. Embassy can statically allocate tasks. | Show where every buffer may live across suspension, and diagnose its first illegal escape at the source. Zero heap alone cannot distinguish Adamas. |
| Go and [errgroup](https://pkg.go.dev/golang.org/x/sync/errgroup) | The caller can bound active goroutines in a group. | Take a runtime list of regions, bound outstanding work, and retain every partial result without spelling out each region. |
| [Zig](https://ziglang.org/documentation/master/#Memory) | Allocating interfaces conventionally accept an explicit allocator. | Make inferred placement and forced allocation as easy to inspect as an explicit parameter. Report the call path and bytes where provable. |

## Proposed order of work

1. **Ship one coherent path through the language.** Start with a
   length-prefixed regional collector over persistent local connections.
   Decode split headers and coalesced frames. Preserve the second message
   even when its first byte is invalid. Carry a typed record through a
   worker, a separate decoder unit and an ordered report. Allow the first
   completion to update progress. Include deadlines, partial failure,
   cancellation during a read and reuse after scope exit. Start with a
   fixed fan-out, then try 32 configurable regions with at most eight
   active. Treat this as a target application. Keep AWS credentials,
   remote calls and TLS out of the first test.
2. **Make the guarantees usable.** From a clean checkout, offer a short
   path to run, test, replay and inspect the example. Use the same value,
   ownership and effect rules in synchronous and scheduled functions.
   Keep Crystal compatibility tests separate while sharing type and effect
   facts. Explain where a proof stops, which call introduces an allocation,
   and what contributes to task, buffer and stack budgets. Distinguish
   static bounds, configured limits and runtime high-water marks. Time a
   newcomer's first successful run, diagnosis of an escaping buffer and
   change from four to eight feeds. Count workarounds and handwritten
   lifecycle code. No developer study has been run yet.
3. **Optimize the most expensive remaining work.** Compare a direct loop
   and a contract-matched implementation separately. Attribute CPU, bytes
   copied, allocation count, system calls, peak memory and p99 at fixed
   offered load. Include backpressure and partial reads. Keep exact FIFO,
   cancellation, first observable error and cleanup as differential checks.
   Retest the object proof with an injected allocation. Look first for
   avoidable copies, repeated admission or setup, and state that need not
   cross a suspension. Use representative dynamic input and a second
   unseen application before adopting a compiler transformation.

A serious counterargument is that SIMD could improve an expensive classifier
even if the last register change was too small to resolve. The A/A data
cannot decide that question. Reopen it if profiles on both applications
identify the same hot kernel and a bounded implementation improves full
request cost outside the observed variability. If the main difficulty is
expressing an ordinary data type or keeping a buffer alive, fix that first.
If a developer can write and change the equivalent program more easily
elsewhere with the same guarantees and measured resource costs, revisit
the product premise.
