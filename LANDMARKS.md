# Adamas v2 landmarks

## Active goal

Build an independent Adamas language and a compiler written in Adamas. The [language design](docs/ADAMAS_LANGUAGE_DESIGN_SDD.md) sets the target, the bounded Crystal input profile and the proposed `B → A1 → A2 → A3` transition. Preserve the [legacy S-stage gates](docs/BOOTSTRAP_SDD.md) for their original inputs. The current pin is upstream commit [`73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef`](https://github.com/crystal-lang/crystal/tree/73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef). No bootstrap stage or full-language capability is currently admitted. References below to a full-compatibility goal or an active S ladder record the original Crystal track. The active operation authority is local-only; no push, remote history change, or publication is authorized.

## Closed ownership and joined borrows, 2026-12-23

The [hybrid profile](docs/MEMORY_SDD.md#counted-local-ownership-and-joined-borrows)
uses ARC for closed objects and AtomicARC for a receiver published
to a joined worker. Both operands of a [forwarding method](spec/native/native_instance_arc_forwarding_spec.cr)
stay live through the call. Only the returned origin follows the borrow.
The [CLI](spec/cli/native_instance_ownership_cli_spec.cr) keeps counters
in debug and requests elision in release. A dominating owner through the
last use or join lets the emitter omit the counts, prefix and collector
dependency. The tracked manifest still selects GC.

For [immutable reference edges built in main](spec/native/native_instance_ownership_graph_spec.cr),
every strong field targets an earlier construction. Propagate last uses
backwards in construction order, then drop holders before children.
The [product control](spec/native/native_instance_arc_graph_spec.cr)
reads a shared child after both holders die and guards against early
release. The [joined graph control](spec/native/native_instance_arc_joined_graph_spec.cr)
distinguishes capturing a getter result in main from borrowing a child
inside the worker. Only the capture needs atomic counting. All incoming
edges to it must use that family even when their holders die before
publication. Keep the worker's result IDs separate from main and
propagate the capture's last use through the graph until join.
Reference mutation, cycles and unknown effects preclude the counted heap proof.

The [Rust comparison](tools/benchmarks/field_access/README.md) found
identical arm64 instructions for the field read and wrapping addition.
The measured hot and shuffled workloads establish no speed advantage.

The [bounded stack profile](docs/MEMORY_SDD.md#bounded-main-stack-placement)
permits release builds to skip heap requests for a proved main-frame graph
within 4096 aligned bytes. Check the whole capacity before admitting
[self links or direct reference updates](spec/native/native_instance_stack_graph_spec.cr).
A [cycle in main](spec/native/native_instance_stack_graph_product_spec.cr)
shares a single frame lifetime. Replacing an edge through an alias must
preserve previously borrowed values. The frame proof has no drop schedule.
Outside that frame, cycles still use the collector.

One [scoped reader](spec/native/native_instance_stack_joined_product_spec.cr)
may borrow the graph through a getter after rewiring. Keep all frame objects
live until main returns. Only a successful join permits reading the worker
result. [Inject both failure statuses](spec/native/native_instance_stack_join_failure_spec.cr)
when changing the thread boundary or the emitter.
The [captured object may be a factory result](spec/native/native_instance_stack_joined_factory_product_spec.cr).
Check the worker's getter by the field's declared class. Recheck if a
worker may allocate or write.

The frame proof relies on declared field types and one lifetime in main.
It never tracks which object a field holds, so
[recursive setters](spec/native/native_instance_stack_recursive_product_spec.cr)
need no bound on depth. Recheck if a store may change a field's type or
an object may die before main returns.

[Int32 updates](spec/native/native_instance_stack_update_product_spec.cr)
through receiver aliases preserve checked and wrapping addition.
On the [owned heap](spec/native/native_instance_heap_update_product_spec.cr)
they leave all ownership edges unchanged. Main may write before creation
or after join. A worker write must still fail source validation.
[Conditional updates](spec/native/native_instance_conditional_update_product_spec.cr)
preserve the same ownership edges in both arms. Recheck a discarded
overflowing call, its untaken counterpart and all three nested paths
through two aliases when changing the scalar proof or emitter.

[Method-local objects](docs/MEMORY_SDD.md#bounded-method-stack-placement)
can share the budget with main when no callee can retain a reference.
Charge the largest aligned footprint of any chain of nested calls.
[Check two sites and two methods](spec/native/native_instance_method_stack_spec.cr)
and [trap even for a discarded result](spec/native/native_instance_method_stack_product_spec.cr).
Match a scalar leaf by its exact declaration and inventory. Calls in main
and in a method can lower it separately before the program seals one body.
For [local graphs](spec/native/native_instance_method_graph_product_spec.cr),
check each initializer against its literal, fresh receiver or typed
formal. A reference formal can end a getter path for a scalar read.
Keep every setter receiver and source fresh in this invocation, including
both arms of every choice. [Reverse a store into a same-class caller](spec/native/native_instance_method_graph_spec.cr)
to check that the borrow stays one-way. Returning a private node,
publishing it or passing the combined cap invalidates private placement.
Main may [forward its own references](spec/native/native_instance_stack_forwarding_product_spec.cr)
alongside such methods. Recheck this if a private object can become an
operand of a forwarding call.
A private object can have [another class](spec/native/native_instance_stack_other_class_product_spec.cr)
than its creator. Size it by its own class. The frame-limit example admits
one object too many if it uses the creator's size. A setter can
[link two classes](spec/native/native_instance_stack_linked_classes_product_spec.cr).
Check the argument and both arms of a choice against the class of the
field, not of the receiver. A constructor can
[take an earlier private object](spec/native/native_instance_stack_built_graphs_product_spec.cr)
under the same rule, also in a factory. A setter can
[store the reference parameter](spec/native/native_instance_stack_borrowed_links_product_spec.cr)
of an Int32 method in a private object, also in an arm of a choice.
A factory can [create other classes](spec/native/native_instance_stack_factory_graphs_product_spec.cr),
but every return arm must have the receiver's class. Round each output slot
by its own class. It can also
[call an allocating Int32 method](spec/native/native_instance_stack_factory_calls_product_spec.cr).
Loans of released roots must then cover the nested slots as well.
An Int32 method can [call a factory](spec/native/native_instance_stack_method_factories_product_spec.cr)
and owns every object of that call. Give each call its own root slots for
those objects. If two calls share them, a collection loses the first
result. Recheck when a call can be conditional or repeated.
A factory can [call another one](spec/native/native_instance_stack_nested_factories_product_spec.cr)
and leaves the objects of all levels to its caller. Count the whole range
in the caller's storage, frame, roots and loans, not only the objects that
the factory constructs. Recheck when it can return a nested result.
A nested scalar call can [pass on an Int32 parameter](spec/native/native_instance_stack_forwarded_arguments_product_spec.cr)
or [a sum](spec/native/native_instance_stack_computed_arguments_product_spec.cr).
A leaf that compares a field with such an argument gives no fixed cut. If
the optimizer takes one, a later linked read returns a stale value. The
caller computes the sum even if the callee ignores it, so an overflow still
traps. A constructor can [take a sum](spec/native/native_instance_stack_constructor_arguments_product_spec.cr) too.
The method computes it even if the optimizer removes the object or nothing
reads the field. Recheck when an argument can read a field.
A method with private objects can [call another one](spec/native/native_instance_stack_nested_calls_product_spec.cr).
Give the callee root slots after the caller's own and check that a slot
range covers the widest callee. If the ranges overlap, a collection in the
callee loses the caller's objects. Recheck when an allocating method can
read its receiver's fields or return a reference to a nested caller.

[Single-object factories](docs/MEMORY_SDD.md#caller-owned-factory-results)
can initialize Int32 fields, a self link and references to other main-frame
objects in a separate caller slot per result. A self link must point to
the output address. Map other edges through their exact parameter IDs.
The [argument-order case](spec/native/fixtures/instance-bridge-factory-inline-references/main.cr)
reads a child, replaces the link and constructs another child in the same
argument list. The first argument must keep the earlier identity. A getter
saved before a [rewire](spec/native/fixtures/instance-caller-self/main.cr)
keeps the original identity across a second call.
Substituting the first same-class argument for the third in the emitter
changes the mixed result. Making this substitution only in the proof
forces the [different-layout case](spec/native/fixtures/instance-caller-nominal/main.cr)
back to GC when it checks the reader's receiver class. Keep both
[product checks](spec/native/native_instance_caller_arguments_product_spec.cr).
Charge every output to main before accepting any frame-only method.
[Keep the first result live across the second call](spec/native/native_instance_caller_frame_product_spec.cr).
Routing both calls to one address changes the first answer from 12 to 38.
Recheck the internal parameter list alongside private scalar methods, the
combined cap and the collector fallback after any change to the call ABI.

[Graph factories](docs/MEMORY_SDD.md#graph-factories) pass every fresh
site of every invocation separately and return a selected pointer into
main. Charge even unselected sites. For two two-site calls and two main
objects, counting only returned sites gives 32 bytes instead of 48.
The [product controls](spec/native/native_instance_caller_graph_product_spec.cr)
keep the first graph live across the second call. Swapping return arms
in the independent factories changes the second output from 12 to 15.
Reusing the first call's slots changes it to 72. Recheck if allocation
order, selected result identity or alias handling changes.

The [ownership sanitizer control](docs/MEMORY_SDD.md#ownership-sanitizer-control)
executes thirty-six release products and their instrumented pre-O2 modules.
Recheck sensitivity with a shared heap child after its holders die,
a stack self link, an update after a read, and a method object's first
field initialization after poisoning the header's granule.
Poison a factory's self link after initialization and require an eight-byte
read failure in main.
Poison a captured factory result and require the failure on the worker thread.
Poison a holder before a recursive call and require the failure in the store
that only the tail call reaches.
An intentionally published local must trip ASan after the method returns.
Replacing it with the live caller receiver must preserve normal output.
Require separate instrumentation of the store even when its address was
already checked on a load. Race freedom and leaks require separate evidence.

A single arena retained stores through interior
pointers at O2. Separate entry allocas let LLVM fold the [shared graph](spec/native/native_instance_stack_product_spec.cr)
to the result 55. The [four-way comparison](tools/benchmarks/graph_lifetime/README.md)
on the M2 Max measured 70.260 ns counted, 65.548 ns elided on the heap,
2.086 ns with stack placement and 2.092 ns in Rust per constant graph
including the common sink. The last two ranges overlap. Recheck the
optimized bitcode and both heap controls on changes to placement or LLVM.
Runtime-dependent graphs and publication costs remain separate questions.

The [product control](spec/native/native_instance_arc_product_spec.cr)
inspects the unmodified release bitcode handed to `llc`. With LLVM 22.1.8,
call-site-only `nobuiltin` lost the allocation failure trap after O2 on
the synchronous fixture. Interposing the test allocator masked the loss.
Keep the attribute on the allocator declarations and recheck both paths
when changing the toolchain, allocator, admission proof or thread boundary.

## Product compatibility and bootstrap entry

The [product matrix](spec/native/product_compatibility_spec.cr) exercises
local compound assignments across files and through a C caller. It also
checks that unused typed failures preserve graph selection while invalid
failure bodies and their dependencies still prevent publication.
The [bootstrap entry controls](docs/BOOTSTRAP_SDD.md#local-product-entry-and-pinned-dependency-controls)
separate discovery limits, unresolved external sources and the native
readiness rule for a captured standard library. Replay them before
attributing bootstrap progress to a larger source budget.

## Checked scalar C call ABI, 2026-12-04

A closed integer C export graph returns each scalar directly and traps
at the checked operation that overflows. This includes private Boolean
helpers. Typed failures, borrowed bytes, frame output, and the executable
harness use their own status conventions.
[Native scalar C contract](docs/ADAMAS_LANGUAGE_EVOLUTION_IMPLEMENTATION_PLAN.md#scalar-c-overflow-boundary).

The size and timing measurements use this self-recursive C export.

```crystal
fun adamas_fib(n : Int32) : Int32
  if n < 2
    n
  else
    adamas_fib(n - 1) + adamas_fib(n - 2)
  end
end
```

On Apple M2 Max with LLVM 22.1.8 and the manifested macOS arm64 target,
the release object shrank from 576 bytes on `8bf7d5b` to 432 bytes on
`df6ae26`. Moving the recursion to a `def fib` helper with the same body
and forwarding from `fun adamas_fib` produced 576 and 472 bytes, respectively.
The C header was identical across all four builds.

The Clang comparison uses the same direct export in `fib.c`.

```c
#include <stdint.h>
int32_t adamas_fib(int32_t n) {
    if (n < 2) return n;
    return adamas_fib(n - 1) + adamas_fib(n - 2);
}
```

The timing client in `host.c` measures a single invocation and prints
elapsed milliseconds.

```c
#include <inttypes.h>
#include <stdint.h>
#include <stdio.h>
#include <time.h>
#include "scalar_export.h"

int main(void) {
    struct timespec before, after;
    if (clock_gettime(CLOCK_MONOTONIC, &before) != 0) return 2;
    int32_t result = adamas_fib(40);
    if (clock_gettime(CLOCK_MONOTONIC, &after) != 0) return 2;
    if (result != INT32_C(102334155)) {
        fprintf(stderr, "wrong fib result: %" PRId32 "\n", result);
        return 1;
    }
    printf("%.6f\n", (after.tv_sec - before.tv_sec) * 1000.0 +
                      (after.tv_nsec - before.tv_nsec) / 1000000.0);
    return 0;
}
```

Build the Adamas export in release mode. Use the manifested Clang, target,
SDK, and minimum macOS version to compile `fib.c` with
`-O2 -ftrapv -fno-lto` and again with `-fomit-frame-pointer` added.
Compile `host.c` once with `-O2 -fno-lto` and the directory containing
the published `scalar_export.h` on the include path. Link the same host
object against each implementation object separately with the manifested
linker arguments and `-fno-lto`.

The initial `fib(40)` medians were 579.2 ms on `8bf7d5b`, 378.1 ms on
`df6ae26`, and 378.6 ms with Clang `-O2 -ftrapv` using its default
frame-pointer policy. A repeat on the same host included both Clang variants.

| Build | Median (ms) | Range (ms) |
| --- | ---: | ---: |
| Adamas release `8bf7d5b` | 560.4 | 558.1–565.3 |
| Adamas release `df6ae26` | 364.7 | 356.3–369.5 |
| Clang `-O2 -ftrapv` | 364.8 | 357.4–371.0 |
| Clang `-O2 -ftrapv -fomit-frame-pointer` | 362.0 | 354.0–364.7 |

Each run used one warmup per build and 11 interleaved samples timed by the
same separately compiled C host. Every call returned `102334155`.
The default Clang build establishes a frame using `add x29, sp, #0x10`
and has 16 instructions. The Adamas direct-return build and Clang with
`-fomit-frame-pointer` each have 15 instructions and carry `x29` through
the recursive calls. Unwinding by the `x29` chain alone can skip those
recursive frames. Refresh the comparison if the target, LLVM pipeline,
checked arithmetic, call ABI, or frame-pointer policy changes.

## Tagged-union optimization baseline, 2026-12-03

Pinned Crystal executes the explicit-widening and merged `Int32 | Bool`
probes, both of which reduce to the literal output `11` under LLVM 22.1.8
O2. The scalar export probe still depends on its runtime argument after
O2, with a sign test in place of the union tag comparison. Adamas lowers
the runtime probe as a private `Int32 | Bool` local in an opted-in scalar
C library. At `22cfced`, the native runtime and checked-payload probes
also lose their tag tests after O2. The checked-payload probe retains its
trap. Explicit widening in the same library scope supplies an exact
`UnionWrap` producer. The C client checks the exact match and miss in
debug and release. Future runtime claims require a work difference that
survives the fixed LLVM pipeline and a timing positive control.
[Baseline, gates, and refresh conditions](docs/OPTIMIZATION_SDD.md#native-baseline-and-entry-gate).

For a reload across a call, first try passing complete memory-effect
facts to LLVM. The pinned O2 probe removes the reload for a separately
linked reader. A writer mislabeled as read-only fails the runtime
control. Revalidate a changed call against its resulting targets before
publishing an edit.
[Attribute proof and replay](docs/OPTIMIZATION_SDD.md#llvm-argument-memory-attributes)
and [editor contract](docs/MEMORY_SDD.md#analysis-and-publication-boundary).

The internal exact-tag pilot folds two tests before LLVM on the widened
fixture. Direct handoff, the empty schedule, and the pilot publish identical
release objects. The folded export preserves the checked call and the C
overflow trap. LLVM already folds the exact SSA tag query. Keep this as a
scheduler pilot with direct handoff as the default.
[Pilot scope and replay](docs/OPTIMIZATION_SDD.md#exact-union-tag-pilot).

The native instance compiler lowers exact owner reference returns from
`self` or one argument. The caller uses the returned pointer as an SSA
operand. The same call sites print 12 twice or 38 twice depending on which
formal the body returns, in agreement with pinned Crystal. A shadow query
derives receiver origins from the call operands and sealed return operation.
It counts each transfer even when its edge is cached. The spec runs the
query at the backend handoff and compares the actual input to `llvm-as`
with and without the query. A metadata control demonstrates sensitivity
to changes at that boundary. Refresh the checks if the source binding,
typed call/return IR, or native emitter changes.
[Handoff spec](spec/native/native_instance_product_integration_spec.cr) and
[hybrid memory contract](docs/MEMORY_SDD.md#first-bounded-memory-slice).

Main-program escape stays `Unknown` in the report. The pinned arm64 macOS
collector requires registration of mapped caller slots outside static
roots and scans static caller slots automatically. The control checks
both at `-O0` and `-O2`. Collection after the second store clears the first
weak link if its static slot was skipped or reused. Explicit registration
of the compiler's static table is defensive on this target.
The product control checks the emitted table in debug and release. After
the program thread exits, a forced collection preserves both watched
objects without explicit registration. Removing the first store or
redirecting the second clears the first weak link. At each allocation,
the product control checks every prior slot for a non-null, distinct
reference and confirms the first slot's identity. Delaying either store,
temporarily storing the table's address in the first slot, or temporarily
duplicating the first pointer in the second slot fails at the affected
allocation boundary and preserves both objects after join.

The native instance compiler now also lowers a method that binds
`::Owner.new(value)` to a fresh local and returns it. Each allocating
invocation writes into a distinct caller slot. An intervening main
construction exercises allocation order across both slot sets. The
emitted product agrees with pinned Crystal in debug and release. On the
pinned collector, a delayed handoff and temporarily wrong pointers at the
prior root or handoff fail at their respective boundaries even when the
objects survive.
Clearing the first result slot after its last use clears its weak link
after the program thread exits. Replay the controls when the method
ABI, root layout, target, or collector changes.

The local counterpart returns `fresh.bump(1)` as `::Int32` and uses a
distinct process root per invocation. A demand-scoped shadow query
derives `NoEscape(method scope)` from the receiver use in the sealed
scalar leaf and `Escapes(caller)` from the reference return. Both emitted
programs match pinned Crystal in debug and release. Enabling the report
preserves the assembler input. The query exposes the callee dependency
and returns `Unknown` if its operation budget runs out before the return.
Replay both decisions and the budget check when the admitted operations
or the seal change.

The [sealed method IR](src/adamas_v2/semantic/project_native_instance_ir.cr)
separates `Allocate` from `InitializeField`. The first operation retains
the checked heap request, caller root and class header. Only the second
supplies the initializer dependency and the source field-write witness.
Escape coverage takes seven operations in the single-addition local form and three in
the returned form. The [IR tests](spec/native/project_native_instance_program_spec.cr)
reject missing, reordered or misdirected stores. The local form also
observes the nested leaf's read on the fresh receiver.
The returned form can prove absence of a read within its own scope. A
budget cut preserves observed witnesses and leaves unvisited effects
unknown. The report carries source handles for the field and receiver
and dependencies on the exact initializer and leaf. The observed
debug assembler input is identical with reporting on and off. Across
the split, the input to `llvm-as` matched `cbc5bfe` byte for byte on the
stack trial, interleaved locals, method allocation and retention fixtures.
Replay these checks when the method seal, field operations, budget
accounting or emitter changes. The memory publication contract still
governs allocation and reclamation.
[Collector spec](spec/native/native_instance_gc_roots_spec.cr),
[product control](spec/native/native_instance_product_integration_spec.cr),
[method allocation contract](docs/MEMORY_SDD.md#first-returned-method-allocation),
[escape discriminator](docs/MEMORY_SDD.md#first-reference-flow-and-escape-inputs),
and [field effects](docs/MEMORY_SDD.md#shadow-field-effects-from-method-ir).

The [local field forwarding pilot](docs/OPTIMIZATION_SDD.md#local-field-forwarding)
uses the [ordered access witnesses](docs/MEMORY_SDD.md#local-field-forwarding-proof)
only for the Int32 fields of a fresh object consumed by an adjacent scalar call.
In the [mixed fixture](spec/native/fixtures/instance-bridge-stack-trial/main.cr)
the local calls use their stored SSA values. The shared leaf still reads
returned objects. Refusing heap requests 2 and 5 traps before the first
and second local outputs respectively. Dropping only the forwarded store
passes the output check but fails the pre-call IR comparison.
On Darwin arm64 with LLVM 22.1.8, direct and empty assembler inputs matched
the `9f20077` emitter on the same plan. Forwarding changed the debug
object. All three release objects were byte-identical. Keep direct emission
as the default and replay the product and object checks if the admitted
leaf, observer model, allocation ABI or LLVM pipeline changes.

The [sequence fixture](spec/native/fixtures/instance-bridge-field-sequence/main.cr)
tracks four reads through two overwrites. The first two use the initializer
and the others use the first and second writes respectively. Only the
local call is specialized. The shared receiver retains its updated field
across calls. All three emission paths print 16, 10, 18 and 20 in debug
and release, matching pinned Crystal. Reusing the initializer for every
read gives 10, 10, 18 and 14. Omitting the forwarded writes or storing
the initializer again preserves stdout but fails the assembler-input
checks. The [schedule tests](spec/native/project_native_instance_program_spec.cr)
require both proofs through the caller return and pin the fallback from
64 to 65 operations. Recheck the mapping, actual stores, overflow traps
and allocation prefix when the method seal or effect model changes.

The [two-field fixture](spec/native/fixtures/instance-bridge-multi-field/main.cr)
alternates overwrites on one fresh receiver. A per-allocation table
keeps the latest definition of each declared field. Making every field
follow the last write changes both local results from 43 to 49. The
[product checks](spec/native/native_instance_product_integration_spec.cr)
also compare the six store destinations and values before LLVM and
exercise null traps on both local heap requests. The three release
objects matched byte for byte on Darwin arm64 with LLVM 22.1.8.

The [branch fixture](spec/native/fixtures/instance-bridge-field-join/main.cr)
joins two fields after one explicit `if/else` and one after the next.
Forwarding emits three live scalar phis and no field loads in the
allocating method. Shared calls still read and write the object.
Dropping the first merge for the second field and using its initializer
instead changes the second result from -2 to -8. A nested control also
checks an arm that leaves a field untouched and a checked add that
changes the predecessor block. All three release objects were identical
on Darwin arm64 with LLVM 22.1.8. Keep the schedule opt-in. Replay the
[product checks](spec/native/native_instance_product_integration_spec.cr)
after changes to branch lowering, operator binding, allocation or the
LLVM pipeline.

The [call sequence](spec/native/fixtures/instance-bridge-field-calls/main.cr)
tracks a fresh receiver through two calls to the same branching method,
a straight-line overwrite and a final read. The [schedule](src/adamas_v2/native/native_instance_optimization.cr)
keys each definition by invocation and operation. If only the next call
reads a joined field, its phi still belongs to the preceding call.
Ignoring the unbranched overwrite changes 13 and -4 to 9 and -8.
Exhausting either analysis budget leaves the whole chain direct.
All three release objects matched on Darwin arm64 with LLVM 22.1.8.
Replay the [IR](spec/native/project_native_instance_program_spec.cr) and
[product](spec/native/native_instance_product_integration_spec.cr) checks
when call admission, field effects or emission change. Keep forwarding
opt-in.

The [local alias fixture](spec/native/fixtures/instance-bridge-field-alias/main.cr)
alternates calls through the original name, a direct alias and an alias
of that alias. [Lowering and validation](src/adamas_v2/semantic/project_native_instance_ir.cr)
each check prior bindings before treating a receiver as the one fresh
allocation. The four calls share receiver 2 and retain distinct results
3 through 6. A forged binding to `self` must fail validation even when
those IDs look correct. Revisit this proof before supporting rebinding,
reference joins or nested calls.

For [interleaved groups](spec/native/fixtures/instance-bridge-live-groups/main.cr),
identify the object by its allocation SSA ID and the field by its
declaration. Calls also consume IDs, so a slot offset must use allocation
order. The [schedule](src/adamas_v2/native/native_instance_optimization.cr)
resumes the selected object's field state and requires complete per-object
escape facts and a complete ordered access trace for the whole method.
Keep forwarding opt-in and retain every allocation and caller root.
The [IR checks](spec/native/project_native_instance_program_spec.cr)
reject crossed receivers and overlapping root ranges. In the
[product checks](spec/native/native_instance_product_integration_spec.cr)
compare pinned output and physical write addresses separately. Routing
all writes to the first object can preserve stdout. Mixing the two
definition maps instead gave 27 and 16 in place of 15 and -6. Recheck
after changes to source binding, allocation order, field witnesses,
branch merging, budgets or root emission.

For [redundant local stores](docs/OPTIMIZATION_SDD.md#redundant-local-field-stores),
select `ElideLocalStores` internally. The [schedule](src/adamas_v2/native/native_instance_optimization.cr)
tracks which writes reach each allocation or normal exit separately
from which values feed reads. Key a write by call and leaf operation.
Follow both arms of a join even when it needs no phi. Keep scalar
evaluation in place. An independent overwrite after a checked sum
leaves the overflow trap as the only observable use of that sum.
The [product checks](spec/native/native_instance_product_integration_spec.cr)
remove four, two and zero branch stores as allocation boundaries
separate the two steps from their overwrites. The single-object
release code matched direct emission on LLVM 22.1.8. Recheck after
changes to escape or effect proofs, allocation boundaries, branch
merges, checked arithmetic or the backend.

For [scalar replacement](docs/OPTIMIZATION_SDD.md#scalar-replacement-of-local-fields),
select `ScalarReplaceLocalFields` internally. Require a complete proof
for all local allocations and Int32 field accesses in the method.
The [schedule](src/adamas_v2/native/native_instance_optimization.cr)
keeps SSA values per object and field until the next allocation or
normal return. A writeback alone can make nested phis live. The default
runtime retains heap requests, null traps, roots and headers. The two-counter
caller needs five payload stores instead of eight with store elimination.
The [C observer](spec/native/fixtures/instance-bridge-live-groups/root_order.c)
checks the fields directly. Dropping either update of the first counter
failed before request three or four, even though later reads use SSA.
Recheck the [product controls](spec/native/native_instance_product_integration_spec.cr)
before adding observers, GC points or recoverable exits.
Keep direct emission as the default.

[Virtual scalar locals](docs/OPTIMIZATION_SDD.md#eliminating-local-scalar-allocations)
require internal SROA and the experimental scalar or graph profile. The complete proof
covers all allocations in an Int32-only method. Retire entire caller
slot ranges together. The [GC probe](spec/native/fixtures/instance-bridge-stack-trial/virtual_roots.c)
distinguishes four surviving requests from six, including a different
stdout prefix on refusal of request four. Recheck every slot, the
overflow trap and the strict profile after changes to the observer
set, runtime contract or hidden root argument.

[Closed local graphs](docs/OPTIMIZATION_SDD.md#eliminating-closed-local-graphs)
also require `bdwgc-8.2.12-virtual-graph-locals-v1`. Track allocation
identity through cycles and shared targets. Check even unread strong
edges. A formal, an observer or incomplete coverage keeps the whole
method physical. In the two-call [product probe](spec/native/native_instance_product_integration_spec.cr)
ten virtual requests leave three physical roots. Recheck the
[collector control](spec/native/fixtures/instance-bridge-local-graphs/retired_graph_roots.c),
checked path reads and fallback after changes to the graph, ABI or GC.

[Partial graph SROA](docs/OPTIMIZATION_SDD.md#partial-virtualization-of-returned-graphs)
requires `bdwgc-8.2.12-partial-graph-locals-v1`. Keep all historical
targets reachable from every possible result of the sealed return.
The [root plan](src/adamas_v2/native/project_native_instance_emission_plan.cr)
uses constructor order, since calls consume SSA IDs too. Pass the first
surviving root of the call but load the result from its own compacted
slot. The [product checks](spec/native/native_instance_product_integration_spec.cr)
move the returned node behind a virtual and a physical predecessor, then
test a last node with all five predecessors virtual. A [two-constructor
factory](spec/native/fixtures/instance-bridge-selected-factory/main.cr)
also distinguishes self and argument forwarding by receiver. Reject a proposed
split if a physical store could point at a virtual object. The
[two-call fixture](spec/native/fixtures/instance-bridge-partial-graphs/main.cr)
keeps seven of thirteen roots. After thread exit the [GC probe](spec/native/fixtures/instance-bridge-partial-graphs/partial_graph_roots.c)
distinguishes retention via links alone from loss after cutting the edge.
For a terminal `if/else` or `unless/else`,
[lowering](src/adamas_v2/semantic/project_native_instance_ir.cr)
binds each leaf to a fresh local and [emission](src/adamas_v2/native/llvm_native_instance_emitter.cr)
selects the address of a surviving slot per call. Never assign the first
leaf's identity to a dynamic result. The same-cycle case keeps seven
slots, the disjoint cycles keep eleven, and a four-leaf choice tests
reloads through eliminated forwarding calls. Exhausting either analysis
budget keeps all thirteen slots in the two-call test.

[Conditional getter forwarding](src/adamas_v2/semantic/project_native_instance_choice_flow.cr)
uses the slot chosen by each invocation. The single-origin query stays
unresolved. Replay strong writes in order and save the projection at the
read. The same-cycle test removes six getter calls and checks seven
surviving roots after collection. The disjoint case removes nine and
distinguishes a saved value from a read after rewiring.
The [independent factory graph](spec/native/fixtures/instance-bridge-independent-factories/main.cr)
reuses allocation ordinals across calls. Follow the producer at each
level. The [product test](spec/native/native_instance_product_integration_spec.cr)
reverses both levels, removes seven of nine getters and keeps two
potentially stale reads after a write through an alias. The
[emitter](src/adamas_v2/native/llvm_native_instance_emitter.cr) shares
four address comparisons across six selections, down from ten selections.
Reuse the two holder selections and both nested cycle selections by
operation and ordered SSA operands. Publish the new expressions only
after the full getter resolves. Recheck dominance if main gains joins.
Keep loads separate across the intervening collection.
Forwarding alone keeps thirteen roots. With partial placement, the
[GC probe](spec/native/fixtures/instance-bridge-independent-factories/choice_roots.c)
checks eleven survivors and detects loss of the isolated final node
when its slot is cleared. Check the
[limits](docs/OPTIMIZATION_SDD.md#strong-reference-field-forwarding)
and per-use reloads after any change to aliasing or root compaction.

[Repeated targets](spec/native/fixtures/instance-bridge-repeated-choice/main.cr)
need at most one pointer selection per distinct non-default slot expression
at each getter projection. Check all original arms before grouping. The
six three-way getters use six selections instead of twelve. Making their
two field mappings identical reduces that to three across a collection.
The [scattered five-arm test](spec/native/project_native_instance_program_spec.cr)
shares one disjunction across four reads. Its three distinct selections
guard against dropping either target from the key, even when all objects
hold the same integer. Inside a factory,
fold identical pointer operands while retaining the strong setter and
the distinct outer choice. Rerun the [GC probe](docs/MEMORY_SDD.md#strong-reference-fields-and-shadow-retention)
when changing slot identity or lifetime. These counts measure LLVM input.
Recheck both modes and the [partition tests](spec/native/project_native_instance_program_spec.cr)
when changing the escape walk, field trace, ABI, GC or placement rules.

[Inverse choices](spec/native/fixtures/instance-bridge-inverted-choice/main.cr)
share six getter selections instead of nine across three factory calls.
Only exchange the innermost two groups where all other keys are masked.
A global complement would misroute a third key. Keep the first available
definition stable across reads in either order. Recheck the
[grouped case](spec/native/project_native_instance_program_spec.cr)
and [fourteen-root control](spec/native/native_instance_product_integration_spec.cr)
if grouping, dominance or physical slot projection changes.

[Nested factory guards](spec/native/fixtures/instance-bridge-nested-guards/main.cr)
reuse the same immutable Int32 comparison along one path. Normalize
`unless` by swapping arms, then forget the comparison at its introducing
join. The [setter tests](spec/native/project_native_instance_program_spec.cr)
reduce three selects to zero while keeping one strong store. Losing
the reset across siblings yielded two selects where four are required.
The [product control](spec/native/native_instance_product_integration_spec.cr)
reduces three return selects to one before LLVM and checks fourteen
roots, including the unselectable objects. Recheck on changes to
guard identity, method arguments, placement or slot lifetime.

For [different thresholds](spec/native/fixtures/instance-bridge-threshold-guards/main.cr),
share the signed interval rule between field analysis and pointer selection.
Keep bounds local to one formal on the current path. Starting the true
arm from the false arm's narrowed range dropped a required select in
both [setter controls](spec/native/project_native_instance_program_spec.cr).
Restoring the parent range reduces five setter selects to three and
four factory selects to two before LLVM. Reserve each validated guard
at its first choice and emit it only for a surviving pointer or scalar
select under field forwarding. This removes the factory comparison at
15 while keeping 10 and 20. Ignoring scalar uses in a virtual graph
left an undefined predicate at `llvm-as`. The
[product control](spec/native/native_instance_product_integration_spec.cr)
checks 26 physical roots, including the six unselectable `d` objects.
Returning the first slot while keeping the correct selects failed the
output comparison with pinned Crystal. Recheck when changing comparison
semantics, traversal order or rooting.

At an [adjacent range join](spec/native/fixtures/instance-bridge-equivalent-guards/main.cr),
keep each child select pending until checking the parent cut. Both
sides of 15 return the current call's B throughout `(10, 20]`. On the
remaining inputs the tests at 10, 15 and 20 agree. Against `84dea52`,
all three forwarding modes drop from three selects and comparisons
to two of each before LLVM. [Tests](spec/native/project_native_instance_program_spec.cr)
caught mixing formals and ignoring different middle objects with equal
payloads. The [product probe](spec/native/native_instance_product_integration_spec.cr)
checks 30 roots. A discarded fourth root failed before allocation seven.
Recheck when changing comparison semantics, field identity or root layout.

For [nested ranges](spec/native/fixtures/instance-bridge-propagated-ranges/main.cr),
carry both endpoint identities through up to 31 pending cuts on one
parameter. At a redundant join, only the lowest interval of the upper
subtree inherits the lower result. Dropping that operand kept the right
instruction counts but printed 34 instead of 45. The
[budget test](spec/native/project_native_instance_program_spec.cr)
caught a depth-only limit on two arms with 32 cuts in total.
Against `63f6963`, [the factory](spec/native/native_instance_product_integration_spec.cr)
drops from six comparisons and six pointer selects to four of each before
LLVM in all three forwarding modes. Direct and empty IR matched on
seven inputs. Thirteen calls and two main objects keep 54 physical roots.
Recheck on changes to comparison order, operand identity, limits or
root layout. No runtime speedup is inferred.

For [repeated field reads](docs/OPTIMIZATION_SDD.md#choosing-a-scalar-at-a-read),
track every allocation and field read along each path, even when two
paths share one selected Int32. Drop affected paths on unconditional
writes through any alias, suspend them on conditional writes and clear
all on allocation. Match ordered definitions only within one selector.
Across link stores require the same getter path.
The [plan tests](spec/native/project_native_instance_program_spec.cr)
catch a change from x to y with identical leaves and a write visible
only in a later map. Ignoring map order in the
[two-input example](spec/native/fixtures/instance-bridge-reordered-maps/main.cr)
printed 25 instead of 35 for (23, -4) and 35 instead of 25 for (-1, 87).
Count all retained definitions against 32, even
when an unrelated setter shrinks the next vector from 32 to 16.

Against `b3e38c0`, [independent writes](spec/native/fixtures/instance-bridge-selective-writes/main.cr)
drop from four scalar selects to two before LLVM in internal SROA.
The [product tests](spec/native/native_instance_product_integration_spec.cr)
keep four checked additions and trap on a discarded read after an alias
update. The [GC observer](spec/native/fixtures/instance-bridge-local-choice/root_order.c)
checks the updated holder and both children across forced collection
before request five. Omitting the holder writeback exposed 10 instead
of 11 before collection. Recheck on changes to getter purity, straight-line
evaluation, field witnesses, map order or root layout.

Against `da43bbe`, the [guarded write](spec/native/fixtures/instance-bridge-guarded-write/main.cr)
needs one scalar select instead of two before LLVM in internal SROA.
Compare the original and fresh selections on every feasible signed range,
then replace the dependency set even when the selected value is unchanged.
Stop after 4096 visits per method and keep a fresh selection on uncertainty.
Moving the setter threshold from 10 to 11 must print 52 instead of 22
at input 11. The [scalar case](spec/native/fixtures/instance-bridge-guarded-write/scalar.cr)
must still trap on overflow. The [observer](spec/native/fixtures/instance-bridge-guarded-write/observe.c)
checks six live roots across collection and the updated physical link
on the path that never reads it. Recheck on changes to guard provenance,
selector construction, access traces or root layout.

Against `3bb10c4`, [compensating writes](spec/native/fixtures/instance-bridge-compensating-writes/main.cr)
need two scalar selects instead of three before LLVM in internal SROA.
An intervening read must keep its own checked add and can still overflow.
Keep suspended versions in the same 32-definition table and share 4096
comparison visits per method. Revalidate against the actual producer,
then trace dependencies through the current holders. In the
[product checks](spec/native/native_instance_product_integration_spec.cr),
moving only the final cut to 11 must print 53 instead of 23 at 11.
Recheck both modes on changes to selector equivalence, field witnesses,
allocation boundaries or root layout.

Against `8b6cc46`, [partial restoration](spec/native/fixtures/instance-bridge-partial-restoration/main.cr)
needs five scalar selects instead of seven before LLVM in internal SROA.
The final read joins two earlier scalar inputs at 11. In the shifted
compensating write above, four selects become three. Cover all incoming
ranges at a shared child and charge the existing 4096 visits per method.
Recheck the [paired cuts](spec/native/project_native_instance_program_spec.cr)
and [product cases](spec/native/native_instance_product_integration_spec.cr)
on changes to selector order, ranges, barriers or root layout. Preserve
the complete access trace and checked adds. The shifted case must retain
six physical roots across collection and start a fresh read afterwards.

Against `1f5fffa`, [disjoint ranges](spec/native/fixtures/instance-bridge-disjoint-ranges/main.cr)
allow internal SROA to use five scalar selects instead of six before LLVM.
The old interval hull included the gap where the link changed. Preserve
each path's bounds together and require one earlier scalar to match them
all. Shifting the first cut to 11 must keep six selects. The
[proof cases](spec/native/project_native_instance_program_spec.cr) reject
mixing two producers across three ranges and skipping a shared visit
in the 4096-visit budget. Recheck these and the
[physical observer](spec/native/native_instance_product_integration_spec.cr)
when changing selector normalization, budget accounting, barriers or roots.

Against `c2b2b95`, [a shared choice](spec/native/fixtures/instance-bridge-proof-reuse/main.cr)
needs 31 visits instead of 36 for partial reuse in internal SROA.
Both incoming ranges imply `x > 0`. Remember only the bounds needed to
prove equality for this producer and node. Keep every original path for
propagation. The [budget checks](spec/native/project_native_instance_program_spec.cr)
require a spare visit to publish, charge extra misses and reject a cut
shifted by one. The [physical observer](spec/native/native_instance_product_integration_spec.cr)
checks six roots and the changed link in the gap. Rebuild all four
choices after allocation. Recheck on changes to signed cuts, comparison
order, budget accounting or GC barriers.

Against `115ae27`, [joint coverage](spec/native/fixtures/instance-bridge-proof-coverage/main.cr)
uses 58 visits instead of 68 for partial reuse in internal SROA. Two
proofs for one producer and node cover a third path. Subtract only
the intersection and check every remaining region within the same
4096 visits per method. Order can affect whether the search fits.
The [budget checks](spec/native/project_native_instance_program_spec.cr)
require 59 visits to publish once and 117 twice. A one-value gap must
print 22 on the first call. Treating two partial matches as sufficient
printed 1. The [product checks](spec/native/native_instance_product_integration_spec.cr)
observe six roots across collection and rebuild seven scalar choices
after allocation. Recheck on changes to proof order, signed intervals,
budget accounting, allocation barriers or root layout.

Against `e7889e9`, [four paths](spec/native/fixtures/instance-bridge-proof-order/main.cr)
to one selection take 140 visits instead of 142 for partial reuse.
Subtract the proof leaving the fewest slabs and rescore on each slab.
Keep earlier proofs available. In the [geometry test](spec/native/native_instance_projection_coverage_spec.cr)
all 182 placements of two halves among twelve strips finish in 15
probes. The previous order exhausted 4096 in 26 placements. This is a
local heuristic. On the integer square `1..3` with proofs in order
`x > 1 && y == 1`, `y > 1`, `x > 1`, `x == 1`, the cost rose from eight
probes to nine. Recheck on changes to tie order, bounds or the visit cap.

The [product tests](spec/native/native_instance_product_integration_spec.cr)
check the second read against Crystal before adding a collection.
Accepting any two intersections returned 17 instead of 32 in the gap.
With collection, check all six roots and the physical link, then rebuild
all twelve choices. Recheck on changes to allocation barriers or roots.

At `b81217c` one owner and six physical allocations per call expanded
`9*n*n` volatile instructions around `n` calls. The [emitter](src/adamas_v2/native/llvm_native_instance_emitter.cr)
at `78a9f33` shares [root walks](docs/MEMORY_SDD.md#bounded-root-maintenance-in-llvm-ir)
above eight slots. For the proof-order fixture with scalar replacement,
use a single main printing `owner.local(x, y, (x + q + y) % 2, q)` for
`x = -1,0,1,10,11,16`, `y = 1,2`, `q = 0,1,10,11,20,21,25,26,27`
in that nesting order. ProductCompiler input to llvm-as fell from
106,275 lines (6,772,933 bytes) to 1,568 (117,842 bytes). The debug
and release executables matched all 108 Crystal 1.21.1 results. LLVM
22.1.8 at O2 and O3 kept two loops and 213 calls. With only the first
call the emitted IR was byte-identical to `b81217c`.
The number of executed root accesses under v1 is unchanged and
outside the projection visit budget. Recheck the [scaling test](spec/native/project_native_instance_program_spec.cr)
and the [GC trace](spec/native/fixtures/instance-root-walk.c) on changes
to placement, root policy, emission or the LLVM toolchain.

The shipped [v2 policy](docs/MEMORY_SDD.md#selective-root-maintenance)
publishes each physical allocation once. On prefixes of 6, 18 and 108
calls from the same grid, instrumenting every volatile pointer load and
store in ProductCompiler's assembler input counted 368, 3,044 and
105,734 accesses under v1. Under v2 the counts were 43, 127 and 757.
For this fixture each call adds six publications and one receiver
load. The total including the owner falls from `9*n*n + 7*n + 2` to
`7*n + 1` for `n` calls.
At 108 calls, 649 stores published the owner and six objects per call,
and 108 loads read the owner. Debug and release matched pinned Crystal.
With LLVM 22.1.8 at O2 the 213 prefix-walk calls disappeared. Seven
allocation sites and seven trap sites remained in both modules.
The counters exclude collector internals. Recheck on changes to the
collector build, physical slot ownership, use lowering or root lifetime.

The opt-in [v3 last-use policy](docs/MEMORY_SDD.md#last-use-of-native-roots)
clears a physical slot once after its last proven use on main's normal
path. On the same 6, 18 and 108 calls, a test-only observer counted
non-null slots after every volatile root access in ProductCompiler's
assembler input. Peaks fell from 37, 109 and 649 under v2 to 7 in
each v3 run. At exit v3 had zero occupied slots. Both modes matched
pinned Crystal. The 108-call run added 649 clears to 649 publications
and 108 loads. Capacity and registration stayed unchanged. These counts
measure root retention, with no timing or resident-memory claim.
Recheck on changes to reference flow, placement, publication or GC.

The opt-in [v4 layout](docs/MEMORY_SDD.md#reuse-of-retired-root-slots)
assigns a cleared slot to a later allocation only after the consuming
instruction has finished. On the same 6, 18 and 108 calls the registered
table shrank from 37, 109 and 649 slots under v3 to 7 in each v4 run.
At 108 calls that is 5,192 to 56 bytes of pointer storage on arm64.
The ProductCompiler observer still counted 649 publications, 108 loads,
649 clears, peak occupancy 7 and final occupancy 0. Both modes matched
pinned Crystal. This measures table capacity only. The [GC control](spec/native/fixtures/instance-root-reuse.c)
checks successive owners across collections and weak links after worker
exit. Recheck on changes to lifetime proofs, physical projection or GC.

The opt-in [v5 graph policy](docs/MEMORY_SDD.md#directed-graph-root-lifetimes)
retires an overwritten target after its last use. In the four-object
[ProductCompiler test](spec/native/native_instance_product_integration_spec.cr)
this reduced table capacity from four v4 slots to three. Keeping the old
getter result live still requires four. The [GC observer](spec/native/fixtures/instance-graph-lifetime.c)
checks slot identity across forced collections and weak links after worker
exit. In a second graph a saved descendant survived two overwrites and
reuse of its former owner's slot with direct emission and partial SROA.
These controls measure root retention and capacity. Recheck on changes
to reference transfers, physical projection, lifetime observers or GC.

For dynamic factory returns the same [v5 replay](src/adamas_v2/native/native_instance_graph_lifetime.cr)
keeps all possible return slots and propagates their directed field edges.
An ambiguous store can leave each candidate untouched. Replacing every
candidate's edge retired a needed root at instruction 8 instead of 11 in
the [saved-owner test](spec/native/project_native_instance_program_spec.cr).
The 4,096-visit budget spans all calls and final propagation. On the
two-owner control 60 successive writes fit and 61 restored the full v4
schedule. The [product probe](spec/native/fixtures/instance-choice-lifetime.c)
checks root identities before later allocations, reuse and weak links
after worker exit. Across both runtime choices in debug and release, the
physical table shrank from 9 to 7 slots for direct emission and from 7 to
6 with partial SROA. Neither case proves immediate collection of an
unselected arm. Recheck on changes to choice lowering, field effects,
the visit budget, slot packing or collector policy.

The opt-in [v6 branch policy](docs/MEMORY_SDD.md#runtime-retirement-of-unselected-factory-roots)
snapshots the reachable fresh objects for each possible factory result.
At return, the actual slot address selects which exclusive roots to clear.
Only static deadlines permit slot reuse. In the [collector probe](spec/native/fixtures/instance-choice-lifetime.c)
the disjoint case held three roots instead of five before the next
allocation, with unchanged v5 capacity. The shared case kept four roots,
including a child saved across an overwrite and its descendant. Both
choices ran with direct and partial SROA emission in debug and release.
Omitting the clears left two extra roots before the getter. Reversing
the guard also lost the selected pair. Clearing common descendants passed
the disjoint cases and failed the shared probe on both missing roots.
Exhausting the shared 4,096-visit budget discards the whole graph schedule.
Recheck on new escape paths, changed field effects, return ABI, slot packing
or collector policy.

The opt-in [v7 policy](docs/MEMORY_SDD.md#dynamic-reuse-of-branch-slots)
lets a main constructor borrow a cleared slot from one earlier factory.
Every possible result needs a free donor reserved through the borrower's
last use. The [collector probe](spec/native/fixtures/instance-dynamic-reuse.c)
observed eight allocations in six slots instead of eight for both choices,
direct and partial SROA, debug and release. It checked live identities
across forced collections and weak links after worker exit. Reversing a
borrower's incoming addresses failed at publication. Omitting borrower
retirement failed before the old static cleanup could mask it.
The 4,096-visit limit still covers replay and loan search together.
Recheck on changes to fresh-object stores, call returns, projection,
packing, deadlines or collector policy.

The opt-in [v8 policy](docs/MEMORY_SDD.md#reusing-a-cleared-range-in-a-later-factory)
lets a later factory publish into a cleared range. Each possible return
of the earlier factory must supply consecutive slots for all surviving
allocations, with a sufficient deadline for each slot. Check contiguity
again after packing. A borrowed range cannot lend through another choice.
Exhausting the shared 4,096 visits still falls back to v4.
The [collector probe](spec/native/fixtures/instance-factory-reuse.c)
observed seven allocations in five slots instead of seven on both arms
with direct and partial SROA emission in debug and release. Reversing
the base failed at publication. With two dynamic choices, all four paths
passed in release with partial SROA. Suppressing the second branch clear
left an extra root at the first read. Recheck on changes to projection,
callee publication order, choice forwarding, lifetime or collector policy.

The opt-in [v9 policy](docs/MEMORY_SDD.md#relending-a-range-through-dynamic-factories)
keeps the original reservation while each factory lends a cleared
subrange. Prove contiguous offsets on every arm of the immediate lender
before using them in the next call. The [collector probe](spec/native/fixtures/instance-chain-reuse.c)
observed eight allocations in five slots (v8 used six) on all four paths
in direct debug and partial SROA release. A wrong second-hop address and
a missing clear both failed. Ten independent 8/4/2/1 chains used 81 slots
and 70 address phis with 140 inputs.

At `be4692b`, 26 such chains needed 4,030 visits and 27 fell back to v4.
The [indexed search](docs/MEMORY_SDD.md#searching-cleared-root-ranges)
used 2,080 visits for 26 and 4,080 for 51 (357 loans). At 52 the whole
schedule fell back to v4. These are analysis visits on this input family.
The [planner tests](spec/native/project_native_instance_program_spec.cr)
also cover 48 expired lenders, 65 simultaneous loans and conflicting
width and deadline bounds. Reopening the last borrowed slot gave nine
allocations in five slots on all four paths in direct debug and partial
SROA release. The probe checked the live ancestor and sibling during
forced collection. Recheck on changes to projection, ordering, budget,
packing, callee ABI or GC.

The [root planning benchmark](tools/benchmarks/README.md#measurements)
compared `be4692b` and `96fac66` on the same source graphs and checked
matching layouts before comparing times. At 241 slots on M2 Max, four
isolated free slots per wide arm gave 359.4 → 310.7 µs for Direct planning
and 416.9 → 338.6 KiB allocated. Timing ranges overlapped for contiguous
slots and pairs. The last admitted group counts rose from 26/20/16 to
51/59/66 for contiguous runs, pairs and singletons. Keep v4 fallback out
of v9 timing comparisons. Recheck after workload, budget, toolchain,
collector or planner changes.

The opt-in [v10 policy](docs/MEMORY_SDD.md#preserving-completed-root-loans)
keeps completed ranges only after full graph replay. Stop the search at
the first unpaid visit and pack the entire suffix statically. With 4,096
visits, [the three first v9 fallback cases](tools/benchmarks/README.md#completed-ranges-under-the-same-cap)
now use 438/733/951 physical slots instead of 781/901/1006. At 72 groups
even replay exceeds the cap. The [product probe](spec/native/native_instance_product_integration_spec.cr)
re-emitted the sealed plan with 47 visits, one short of the final loan.
All four choices kept the two earlier loans and used a sixth static slot
in direct debug and partial SROA release under forced GC. Redirecting the
last allocation into a live borrowed slot failed the address check.
Recheck on lifetime, budget, projection, packing, ABI or collector changes.

The opt-in [v11 policy](docs/MEMORY_SDD.md#independent-root-components)
partitions by all historical strong edges before spending one shared
replay budget. Keep exact deadlines and branch clears only for completed
components. Mixed plans use static packing without loans. At 72 groups
the [three workloads](tools/benchmarks/README.md#component-replay)
retain 215 of 216 branch schedules at 4,096 visits. The chain under v10
retained none. Both chain tables still use 1,081 slots. In a separate
[dead allocation case](spec/native/project_native_instance_program_spec.cr),
one precise deadline permits static reuse and reduces eight slots to seven.
The [product control](spec/native/fixtures/instance-component-lifetime.c)
checked both components under forced GC for all four choices in Direct
debug and partial SROA release. Removing the first component's clears
left a discarded graph rooted at the next allocation. Recheck on changes
to reference transfers, budgets, projection, packing or GC.

The opt-in [v12 policy](docs/MEMORY_SDD.md#loans-between-proved-components)
allows proved components to exchange dynamic slots using only the visits
left by replay. An interrupted component cannot lend or borrow, even if
a later store connected an earlier allocation or SROA removed its first slot.
In the [irregular planner case](spec/native/project_native_instance_program_spec.cr),
replay spent 4,081 of 4,096 visits. A four-slot loan reduced the Direct
table from 1,080 to 1,076 slots. It first fits at 4,092 visits. The
[uniform controls](tools/benchmarks/README.md#component-replay) at 72
and 128 groups retained v11 layouts. With a test budget of 25 visits,
the [product probe](spec/native/fixtures/instance-proved-reuse.c) checked
all four choices under forced GC in Direct debug and partial SROA release.
The table shrank from eight slots to seven. Swapping the borrowed address
to the live arm failed the slot check. Recheck after changes to partitioning,
budgets, projection, packing, the collector or the root ABI.

The opt-in [v13 policy](docs/MEMORY_SDD.md#reserving-root-search-visits)
reserves unspent search visits once a lower bound rules out full replay.
Price each eligible lender using the narrowest later request after SROA.
Ignoring width cost an entire branch proof for no loan in the
[two-pick control](spec/native/project_native_instance_program_spec.cr).
Under the same 4,096-visit cap the [release probe](tools/benchmarks/README.md#budgeted-component-replay)
matched v12 layouts at 71 groups. At 128 groups it reduced the chain
table from 1,921 to 1,663 slots. The number of exact branch schedules
fell from 215 to 170. At 24 visits the
[product control](spec/native/fixtures/instance-proved-reuse.c) reduced
eight slots to seven under forced collection on all four choices in
Direct debug and partial SROA release. Recheck after changes to sealed
choices, charging, projection, deadlines, packing or GC.

The opt-in [v14 policy](docs/MEMORY_SDD.md#pricing-borrower-lifetimes)
pairs each projected request width with a lower bound on the borrower's
last use. The [index](src/adamas_v2/native/native_instance_root_loan_requests.cr)
filters reservations only. Exact replay still distinguishes a getter
returning self from one returning another object. In the
[460-pick control](spec/native/project_native_instance_program_spec.cr)
the only singleton outlives all donors. With 4,096 visits v14 proves
372 branch schedules against 256 under v13. Both retain 922 slots and
make zero loans. All 15 [eligible workload comparisons](tools/benchmarks/README.md#budgeted-component-replay)
preserved the v13 layout. The [forced collection control](spec/native/fixtures/instance-proved-reuse.c)
checks two conditional retirements instead of one at 30 visits and
preserves the seven-slot loan at 24. Recheck after changes to forwarding,
projected return origins, charging, root lifetimes or the collector.

The opt-in [v15 policy](docs/MEMORY_SDD.md#pricing-contiguous-donor-runs)
prices each width using deadlines from contiguous projected runs on every
arm. In the [striped control](spec/native/project_native_instance_program_spec.cr)
v14 reserved seven visits per lender for a pair that could never fit.
At 4,096 visits v15 proves 240 branch schedules against 170, with zero
loans in both. A contiguous pair still lends at 35 visits, as does a
pair separated by a virtual object at 37. All 15 [singleton controls](tools/benchmarks/README.md#budgeted-component-replay)
matched v14. At 32 visits the [forced GC control](spec/native/fixtures/instance-proved-reuse.c)
observes the second retirement before the wide call in Direct debug and
partial SROA release. Recheck after changes to arm order, projection,
request deadlines, visit accounting or root publication.

The opt-in [v16 policy](docs/MEMORY_SDD.md#pricing-individual-slot-lifetimes)
compares individual donor deadlines to the same projected request on
every arm. It falls back to v15 pricing when the comparison allowance
runs out. The [saved-child control](spec/native/project_native_instance_program_spec.cr)
completes 178 branch schedules against 136 at 4,096 visits. Neither
layout borrows. At 34 visits [ProductCompiler](spec/native/native_instance_product_integration_spec.cr)
retires the second unselected alternative before the next allocation.
The [forced GC observer](spec/native/fixtures/instance-proved-reuse.c)
still sees the saved child and rejects a missing clear. The 24-visit
loan retains identical IR. Recheck after changes to origin mapping,
projection, direct-use replay, budgeting or publication.

For physical [mixed locals](spec/native/fixtures/instance-bridge-mixed-locals/main.cr),
consume the entire field trace, including each strong edge. Keep pointer
stores eager and defer only Int32 stores. The final initializer self
edge names the new object. An external edge names the exact typed
argument. Substituting the method receiver or dropping either edge
still printed the right numbers but the [physical observer](spec/native/fixtures/instance-bridge-mixed-locals/root_order.c)
rejected all four debug mutations. Recheck both modes on changes to
initializer binding, reference handling or root layout. Pointer edges
still preclude stack placement.

For [linked scalar reads](docs/OPTIMIZATION_SDD.md#reading-scalars-through-a-local-reference-field),
key each link by the fresh allocation and exact field. A self link
sees the current SSA value. For an argument, keep the checked call on
that argument, even for a discarded result. The [product checks](spec/native/native_instance_product_integration_spec.cr)
caught a wrong receiver by output (16 and 32 instead of 38 and 72),
a missing discarded read by lost overflow, and a wrong physical link
before the sixth request. Recheck both schedules when changing these
calls, escape or field witnesses, root layout or GC observation points.

For [local graphs](docs/OPTIMIZATION_SDD.md#graphs-of-local-objects),
keep each strong store and replay the current edge for each source
getter before selecting the final child's scalar definition. The
[fixture](spec/native/fixtures/instance-bridge-local-graphs/main.cr)
reads from `b`, `b`, then `c` across updates and a new cycle. Substituting
the holder's scalar state changed 34 to 14. Skipping discarded checked
arithmetic lost the overflow trap. The
[physical observer](spec/native/fixtures/instance-bridge-local-graphs/root_order.c)
caught an omitted root after request three and missing setter calls
by a wrong pointer after request four.
Recheck the [product controls](spec/native/native_instance_product_integration_spec.cr)
when changing alias resolution, effect order, root lifetime or emission.
This opt-in schedule preserves heap allocation and root slots.

The [multi-hop fixture](spec/native/fixtures/instance-bridge-local-paths/main.cr)
visits `c → b → a → b` before rewiring and `a → c → d` afterwards.
Count every getter occurrence, including repeated visits. Withhold the
whole method's substitutions if either proof is incomplete. A 17-hop
cycle kept direct IR at the default budget and selected the alias update
with 94 operations available. Using the original holder's field map for
the two-hop read changed 41 to 11. Omitting the intermediate root for
`c` failed the observer after request four. Recheck these controls when
changing getter purity, path identity, proof accounting or GC boundaries.

For [conditional local links](docs/OPTIMIZATION_SDD.md#conditional-local-links),
keep the strong setter and use its guard for both complete paths through
the local graph. Only the selected scalar reaches checked arithmetic.
Reversing the scalar inputs changed 24 to 35 in the
[product test](spec/native/native_instance_product_integration_spec.cr).
Forcing only the stored pointer to the else child left the scalar
selection intact. The [C observer](spec/native/fixtures/instance-bridge-local-choice/root_order.c)
caught the wrong link after the fourth request. Using `>=` instead of
`>` failed there on zero. Omitting the unselected child's root failed
at request four. A budget cut after a setter store must preserve its
witness even if the literal return is still uncovered. Recheck both
arms when changing source binding, alias writes, proof budgets, getter
purity or GC boundaries.

For [sequential and nested choices](docs/OPTIMIZATION_SDD.md#bounded-reference-states),
partition the same immutable Int32 input at distinct signed thresholds.
Keep every hop of a projected read in one interval. In the stress tests,
24 guards needed five maps and 32 distinct cuts needed 33. The latter
method stays direct at the default budget. In the
[seven-guard fixture](spec/native/fixtures/instance-bridge-local-branches/main.cr),
the proof needs 104 operations. With 103 in either query, withhold the
entire method's replacements. A separate release probe prefixed 32
more setter choices at thresholds -16 through 15. The method body
then matched direct LLVM IR and the same seven-root observer passed.
Reversing scalar selection on the original changed 55 to 24 at zero.
Independently, a wrong nested pointer failed the
[C observer](spec/native/fixtures/instance-bridge-local-branches/root_order.c)
after request six and a missing unselected root failed after request
three. All 195 previous instance-bridge IR samples (39 programs across
five schedules) matched `cd663fd` byte for byte. Recheck the bound,
physical links and checked leaf when changing guard admission, link
provenance, proof accounting or collector boundaries.

For [independent link guards](docs/OPTIMIZATION_SDD.md#independent-inputs),
`4ff4f61` split a Cartesian product, retaining obsolete distinctions and
counting cuts even in impossible arms. The
[transfer](src/adamas_v2/semantic/project_native_instance_link_states.cr)
now intersects ranges on each immutable formal before visiting a child.
Share complete allocation-and-field maps while keeping every feasible
selection path. The [proof tests](spec/native/project_native_instance_program_spec.cr)
distinguish two maps from nine raw cells after repeated overwrites.
Both 33 distinct maps and 33 paths to two maps exhaust the budget.
Keep the separate limits of 4,096 transfer visits and depth 64.
A boundary probe replayed the first binary guard 819 times, costing
3 + 818 × 5 visits. A definite overwrite consumed the final three.
The next choice failed without publishing a partial map. Authenticate
and charge even the unreachable setter arms.

The [product tests](spec/native/native_instance_product_integration_spec.cr)
admit a 48-combination history with overwritten links and compare
64 distinct combinations against the complete direct method. The
disconnected case must return 21, 31, 31, 21. Reversing scalar select
operands yielded four 21s. The
[C observer](spec/native/fixtures/instance-bridge-local-independent/root_order.c)
checks physical links and roots independently of scalar results. Its
36-region case keeps all thirteen setters and seven allocations.
Changing the setter to store self failed after request 7 while
the observed scalar was still 10. At `4ff4f61` a missing root in
slot 2 failed after request 3.

LLVM 22.1.8 verified all 225 modules from 45 fixture projects across
five schedules. Compared with `4ff4f61`, all Direct inputs and 224 of
225 inputs overall matched byte for byte. Only the [independent
fixture](spec/native/fixtures/instance-bridge-local-independent/main.cr)
changed its scalar select and OR order under SROA. Recheck after changes
to guard identity, map equality, path ordering, proof limits, allocation
order, slot ownership or the toolchain.

For [scalar choices at a read](docs/OPTIMIZATION_SDD.md#choosing-a-scalar-at-a-read),
`268046a` used a separate upper-bound predicate for each later path,
even if only an unrelated holder changed. Match every map's evidence
before reducing the selector to the live definitions at that read.
A store through an alias invalidates reuse across reads. The
[product cases](spec/native/native_instance_product_integration_spec.cr)
detect retaining redundant choices, emitting the shared z decision
twice and reversing high and low. Of 225 assembler inputs from the
same 45 projects and five schedules, only the independent fixture
under scalar replacement changed. LLVM 22.1.8 verified both sets.
In a separate generated probe, 24 three-input methods varied nested
tests, setter order and overwrites. With cuts at 0 and 1, all 27 triples
from {0, 1, 2} per method matched direct code and a separate evaluation
of the link choices after O2. All 24 replacements removed the getters.

In a temporary probe on the
[three-input fixture](spec/native/fixtures/instance-bridge-local-shared-select/main.cr),
adapt the [observer](spec/native/fixtures/instance-bridge-local-independent/root_order.c)
to 57 roots (one owner and eight groups of seven). Check each group's
first link against b, b, c, c, c, d, c, d respectively. The first hub
links to itself and the second to c for positive y or d otherwise.
Swapping just the second hub's pointer operands preserved all eight
scalar answers but failed the link check at object 6 after request 7
in both debug and release. Retest when changing link or root emission.
The two measured release methods each lost three arm64 instructions.
Runtime measurements did not establish a speedup. Keep SROA opt-in.

For [strong reference fields](docs/OPTIMIZATION_SDD.md#strong-reference-field-forwarding),
replay the sealed invocations in order and snapshot each getter at its
call site. The constructor witness stays historical. In the
[two-holder fixture](spec/native/fixtures/instance-bridge-field-flow/main.cr),
the four getters select logical children 0, 1, 0, 0 in physical slots
0, 2, 0, 0. Keeping the old child after the first store gave 12 and 13
instead of 38 and 39. Bypassing the construction slot map gave 91 and 92.
Count shared getter evidence once per query. Recheck the
[product controls](spec/native/native_instance_product_integration_spec.cr)
after changes to call effects, alias resolution, proof budgets, root
lifetime or slot mapping. Forwarding remains opt-in and preserves writes,
allocations and roots.

The shadow stack-placement query combines the sealed method allocation's
escape and field effects with exact measured layout. The fully covered
local Int32 leaf closes source observability and typed pointer edges.
The return and independent budget cuts keep observability open. Source
finalizers, implicit base contributions, and joined-thread and foreign
boundaries each give an observability witness. Pinned Crystal's LLVM IR
registers the finalizer of a constructed `Counter`. The layout query
distinguishes that scalar record from a constructed holder with one
strong field at byte offset 8 on Darwin arm64.
At the backend handoff, debug assembler input is identical with the
query enabled and disabled. Both local and returned forms match pinned
Crystal in debug and release. Three mutations that omitted the other
class's finalizer, omitted foreign retention, or erased the pointer map
failed at their corresponding assertions. The pinned full suite passed
5334 examples and the hosted C/C++ frame control. Root transitions and
allocation failure still need a placement contract. Replay the controls
after changes to method admission, observer reachability, target layout,
or the collector.
[Placement contract](docs/MEMORY_SDD.md#shadow-check-for-stack-placement).

The mixed native instance control trials a stack ABI at the real
assembler handoff. Two calls to one local scalar method move to an
aligned callee stack record. Their slots leave the process root table,
which compacts from six entries to four. Both reference returns keep
their caller-root handoffs. The test checks the live root prefix before
forced collection at the third allocation and all four root identities
after the worker exits. A late handoff, a wrong root during collection,
and a dropped root each have a distinct failure. A separate mutation
that skips the in-worker collection fails the boundary check. The
stack trial and ordinary heap baseline match pinned Crystal in debug and
release. A forced null at the heap site's allocation traps before the
first result. The ordinary compiler still uses the heap, and the shadow
report names root transitions, allocation failure, and collector entry
as open obligations. The pinned suite passed 5335 examples and the
hosted C/C++ frame control. Replay the control after changes to root
slots, the return ABI, placement effects, or the pinned collector.
[Product control](spec/native/native_instance_product_integration_spec.cr)
and [placement contract](docs/MEMORY_SDD.md#shadow-check-for-stack-placement).

The mixed trial also checks that every unassigned root slot is null
at each allocation boundary. A transient stack pointer in slot 3
fails before allocation 2 even though the subsequent heap handoff
overwrites it and every root survives the post-worker collection.
The pinned Boehm 8.2.12 probe observes collection within a successful
eight-byte allocation and a null result under a 2 MiB heap cap at both
C optimization levels. Removing the cap and disabling collection fail
with distinct diagnoses. The generated product traps on a forced null
at the same eight-byte allocation site. Ordinary placement retains
both effects. The pinned full suite passed 5336 examples and the hosted
C/C++ frame control. Recheck the controls when the record size, runtime
profile, collector, or caller root layout changes.
[Collector probe](spec/native/native_instance_gc_roots_spec.cr) and
[allocation contract](docs/MEMORY_SDD.md#allocation-effects-before-stack-placement).

The shadow placement assessment now projects caller root slots from the
exact sealed plan. The mixed product trial consumes that projection at
the assembler handoff. It retires original slots 1 and 4 and preserves
the allocation order of the other four slots. Using invocation result
IDs as physical slots or issuing a projection after an escape budget cut
fails the corresponding product assertion. The query withholds the
projection for returned allocations, incomplete field coverage,
finalizers, and thread and foreign boundaries. Ordinary compilation uses
checked heap allocation and caller roots. The full test launcher passed
5336 examples and the hosted frame control in debug and release. Replay
the control after changing slot numbering, placement eligibility, or the
caller ABI.
[Placement report](src/adamas_v2/native/project_native_instance_placement_analysis.cr)
and [product control](spec/native/native_instance_product_integration_spec.cr).

A standalone variant of the pinned allocation probe initialized and
read each record. It compared retaining every static slot with clearing
each slot after the read. Across three runs per mode at both `-O0` and
`-O2`, under the same 2 MiB cap, retaining the slots returned null on
request 119297 or 119553. Clearing them completed all 262144 requests.
These counts apply to that probe. An unchanged allocation call and null
check alone cannot establish that changing root lifetime preserves
later exhaustion behavior. Repeat if the runtime or collector changes.
[Allocation contract](docs/MEMORY_SDD.md#allocation-effects-before-stack-placement).

The mixed product control clears the two local heap roots after their
last scalar use at the assembler handoff. The baseline and the
experiment keep six slots and six checked heap allocations, and both
match pinned Crystal in debug and release. After the worker exits and
collection runs, both local weak links clear and the other four root
identities survive. Delaying the second clear fails before allocation
six. An extra static root fails the weak-link check with the six slots
in their expected state. Forcing null at the second local call still
traps after the first printed result. These controls establish a change
in reachability for the pinned collector. The ordinary profile keeps
its heap allocation and root lifetime. The pinned test launcher passed
5337 examples and the hosted C/C++ frame control in debug and release.
Replay after changes to slot lifetime, the call ABI, record layout, or
the collector.
[Product control](spec/native/native_instance_product_integration_spec.cr)
and [allocation contract](docs/MEMORY_SDD.md#allocation-effects-before-stack-placement).

The issued scanned-instance profile requires process-lifetime caller
roots, a null trap before initialization, and possible collector entry.
The shadow analysis derives its open runtime obligations from those
effects. The production plan requires the emitter's exact effect set
even when source facts allow a local root projection. The product spec
rejects each missing effect and an unknown additional effect.
Removing the check and weakening it to subset coverage each fail that
spec. Omitting collector entry from the issued facts in an archive
probe produced a backend refusal without an artifact in both debug and
release. The pinned test launcher passed 5338 examples and the hosted
C/C++ frame control in debug and release. Recheck if the runtime
profile, allocator, or emitter changes.
[Runtime facts](src/adamas_v2/native/native_instance_runtime_facts.cr)
and [allocation contract](docs/MEMORY_SDD.md#allocation-effects-before-stack-placement).

The native instance plan checks each root owner in allocation order
before emission and before shadow placement. A same-size swap between a
local call and a reference return previously passed the count check.
The [plan tests](spec/native/project_native_instance_program_spec.cr)
reject that swap at both boundaries and keep interleaved, same-named
methods on different classes separate. Recheck when adding allocating
instructions or changing the one-slot-per-allocation policy.

The instrumented mixed-instance product keeps checked heap allocations
and caller roots while the local scalar leaf reads a stack copy. On
the pinned Darwin arm64 profile, changing only that copy at leaf entry
shifts the first two results from 14 and 18 to 114 and 118 in debug
and release. Redirecting the actual field load to the heap restores
the original values even though the observer still sees a stack
receiver. The remaining results stay 12, 38 and 24. Null allocation
still traps before the first or second local result. This distinguishes
the source of the load under instrumentation. Allocation removal and
production stack placement remain open. Replay with changes to the
leaf ABI, field layout, root policy or runtime effects.
[Product probe](spec/native/native_instance_product_integration_spec.cr)
and [scope](docs/MEMORY_SDD.md#allocation-effects-before-stack-placement).

The same mixed program issues six checked heap requests. Projecting
both local records onto the stack and omitting their requests leaves
four. All successful runs match pinned Crystal, but refusing request
four traps after one printed result in the original and two in the
projection. Request six can no longer fail. Retaining both checked
requests alongside the stack records restores both failure prefixes.
The [counting host](spec/native/fixtures/instance-bridge-stack-trial/heap_request_count.c)
injects failures by ordinal in debug and release. It does not predict
natural exhaustion or establish GC equivalence. Recheck when changing
allocation order, the null trap, or the placement contract.

A top-level native construction can store an earlier object in an
immutable nominal reference field. The sealed field write and a direct
field-return call let the shadow query recover the retained allocation.
Two source aliases select different `Counter` instances and agree with
pinned Crystal in debug and release. Reporting preserves the bytes
supplied to `llvm-as`. The collector control clears the direct roots,
waits for the GC-managed worker to exit, and collects. Only the counter
held by the scanned object survives. The same generated code loses that
counter when the harness uses atomic allocation for the holder. Replay
the controls after changes to reference binding, LLVM layout, rooting,
or the pinned collector. The pinned full suite passed 5316 examples and
the C/C++ frame control. Skipping the exact constructor-local check made
the forged same-type operand spec fail.
[Retention contract](docs/MEMORY_SDD.md#strong-reference-fields-and-shadow-retention).

The pinned Darwin arm64 native instance path lowers a joined `::Thread.new`
region from a Crystal source file. Two same-type captures yield 12 or 38
as in pinned Crystal. The `ThreadShared` shadow query identifies the exact
selected construction, carries the worker-call and join source handles,
and preserves the bytes supplied to `llvm-as`. A synchronous replacement
fails the worker-thread check, and a deferred start distinguishes a load
moved ahead of join. Suppressing the publication edge fails the exact
receiver assertion. The pinned suite passed 5319 examples and the C/C++
frame control. The program keeps the captured object in its
process-lifetime root table. Replay the controls after changes to source
binding, the pthread ABI, root policy, or the collector. Placement and
reclamation remain behind the memory publication contract.
[Publication contract](docs/MEMORY_SDD.md#joined-thread-publication).

The [joined graph fixture](spec/native/fixtures/instance-bridge-thread-graph/main.cr)
publishes a node and evaluates a reference getter on the worker. The
[shadow escape query](src/adamas_v2/semantic/project_native_instance_escape_analysis.cr)
uses the field snapshot at creation. Only `b` is captured directly,
while `b`, `a` and both of their payloads escape to that worker. An alias
store before creation redirects the reachable cycle. The same store after
join leaves the result unchanged. The worker reads 37 and returns 38,
or reads 71 and returns 72 when capturing the self-linked node instead.
Both outputs match pinned Crystal in debug and release. A synchronous
replacement trips the C thread check at the getter. The analysis leaves
assembler input and GC placement unchanged. Recheck the
[graph and budget cases](spec/native/project_native_instance_program_spec.cr)
and [worker controls](spec/native/native_instance_product_integration_spec.cr)
when reference replay, worker admission or method emission changes.

The [main getter fixture](spec/native/fixtures/instance-bridge-thread-capture/main.cr)
overwrites both the original node link and the final payload field
before starting a worker. Publishing the saved payload yields 38.
Publishing the saved node instead yields 12 through the worker getter.
Both match pinned Crystal in debug and release. Substituting a different
same-type payload at emission yields 72 and fails the output comparison.
The [escape facts](docs/MEMORY_SDD.md#joined-thread-publication) keep
the capture's getter and store evidence separate from the live field path.
Missing evidence blocks negative conclusions. Recheck the capture and
budget specs after changes to reference replay, main and worker value
IDs, source binding or context emission. Roots and placement are unchanged.

The [forwarding fixture](spec/native/fixtures/instance-bridge-thread-forward/main.cr)
keeps the same two getters and three calls to `pick`. Changing its return
from `self` to the argument changes the worker result from 12 to 38 in
pinned Crystal and ProductCompiler debug and release. Only two calls to
`pick` and one getter contribute to each history. The unselected result of
`fresh(71)` keeps its caller root. Selecting it through either operand of
`pick` or through a stored field yields 72.

The [invocation fixture](spec/native/fixtures/instance-bridge-invocation-identity/main.cr)
calls the same factory twice. The two results have logical IDs 2 and 3
but physical root slots 1 and 2. The worker gets the second result,
directly or through `pick`, `item` and the earlier `replace`. A subsequent
store of the first result cannot redirect the saved reference.
[Reference replay](src/adamas_v2/semantic/project_native_instance_reference_flow.cr)
records the factory call as a new origin. Strong edges at the joined
worker and foreign slot boundaries can also reach such an origin.
In the main-only variant the opt-in getter optimizer snapshots the
second, first and restored second results from slots 2, 1 and 2.
Here `pick` returns `self`. In debug and release the opt-in schedule
reuses its receiver after evaluating both operands. Joined threads and
foreign retention still disable reference forwarding.
The [mixed factory](spec/native/fixtures/instance-bridge-factory-fields/main.cr)
adds one reference parameter, a literal tag and an initializer self link.
Each call owns a distinct slot. The six forwarded reference getters keep
the saved child and distinguish the new object from its factory receiver.
The [product test](spec/native/native_instance_product_integration_spec.cr)
counts five heap requests and refuses each factory request separately.
The [independent arguments](spec/native/fixtures/instance-bridge-factory-arguments/main.cr)
extend returned factories to multiple reference parameters. Preserve
three distinct positions when following a field through construction.
The initializer selects a constructor argument, its sealed operand selects
a factory formal, and the invocation supplies the actual reference.
Two arguments of the same class may swap positions or share an object.
The [forwarding control](docs/OPTIMIZATION_SDD.md#strong-reference-field-forwarding)
checks nine substitutions and preserves all seven caller roots.
The [memory contract](docs/MEMORY_SDD.md#first-returned-method-allocation)
keeps scalar field reads, allocation effects and GC roots explicit.
Recheck the [identity and budget cases](spec/native/project_native_instance_program_spec.cr)
and [product comparisons](spec/native/native_instance_product_integration_spec.cr)
after changes to the method seal, invocation order, field history,
publication analysis or root mapping.

The [mixed-argument fixture](spec/native/fixtures/instance-bridge-factory-mixed-arguments/main.cr)
interleaves `::Int32` and reference parameters. Keep every source
position when resolving a field, even though only references contribute
retention edges. The result type distinguishes a fresh factory from a
reference store with a trailing counter. The [GC control](docs/MEMORY_SDD.md#first-returned-method-allocation)
checks eight root identities across collections and rejects a misplaced
result slot before the next allocation. The opt-in [forwarding pass](docs/OPTIMIZATION_SDD.md#strong-reference-field-forwarding)
eliminates eight getter loads at O2 on Darwin arm64. Recheck after
changes to argument ordering, reference flow, emission or the toolchain.

Main can supply [computed Int32 arguments](spec/native/fixtures/instance-bridge-factory-computed-arguments/main.cr)
to fresh factories. Emit the existing receiver calls and checked sums
once in source order and consume their scalar SSA IDs at the call.
The [product tests](spec/native/native_instance_product_integration_spec.cr)
distinguish argument order from constructor order and arithmetic traps
from allocation refusal. Recheck the [root sequence](docs/MEMORY_SDD.md#first-returned-method-allocation)
and [getter substitutions](docs/OPTIMIZATION_SDD.md#strong-reference-field-forwarding)
after changes to main instruction ordering, operand types or GC policy.

Fresh factories in main accept [inline reference arguments](spec/native/fixtures/instance-bridge-factory-inline-references/main.cr)
from direct field getters and other fresh factories.
A nested result must match the exact source call even when an earlier
result satisfies the type and ordering constraints. The [product tests](spec/native/native_instance_product_integration_spec.cr)
check the getter snapshot across an aliased write, two sibling results,
[all nine GC slots](docs/MEMORY_SDD.md#first-returned-method-allocation)
and the call trace on allocation refusal. Recheck these and the
[shadow publication facts](spec/native/project_native_instance_program_spec.cr)
after changes to operand validation, getter forwarding or root lifetimes.

Native main [receiver chains](spec/native/fixtures/instance-bridge-chained-receivers/main.cr)
start at a local and can continue through fresh factories, direct
reference getters and [methods that return the receiver or its sole
same-class argument](spec/native/fixtures/instance-bridge-forwarded-receivers/main.cr).
Both operands run even when only one supplies the result. The reference
flow follows the selected operand through the return to its origin.
Every fresh object keeps its own root, including a discarded argument.
Here `pick` returns the argument. The [opt-in schedule](src/adamas_v2/native/native_instance_optimization.cr)
reads the formal selected by the validated method body. The
[emitter](src/adamas_v2/native/llvm_native_instance_emitter.cr) removes
four `keep` and five `pick` calls from this fixture, retaining both
operands' evaluation and all nine roots. The [product tests](spec/native/native_instance_product_integration_spec.cr)
check the exact assembler input and overflow in either discarded operand.
The [program validator](src/adamas_v2/semantic/project_native_instance_program.cr)
binds each receiver to its exact earlier source call. A stale result of
the same type must fail validation even when the last argument is correct.
Recheck [getter snapshots](docs/OPTIMIZATION_SDD.md#strong-reference-field-forwarding)
and [root publication](docs/MEMORY_SDD.md#first-returned-method-allocation)
when changing the call order, reference flow or root policy. The receiver
allocation must precede effects in the next call's arguments.

The Darwin arm64 native instance compiler lowers one source-owned
`ForeignSlot` region. Its shadow report traces both objects exposed to
foreign calls and the exact object retained in a private pthread key
between the store and deletion. The source-owned call witnesses travel
with the facts. Two alias choices agree with pinned Crystal in debug and
release, and the shadow observer preserves the bytes supplied to
`llvm-as`. Returning success without storing the pointer stops the
program before its next source statement. Substituting a same-type root
in the sealed instruction is rejected. The ordinary process root table
protects both objects throughout the region. Allocation policy remains
behind the memory publication contract. The pinned `scripts/test.py`
run passed 5323 examples and the C/C++ frame control. The targeted specs
caught accepting a TLS key outside its lifetime, dropping an alias from
the sealed root order, and reporting retention for the borrowed object.
Replay the controls after changes to source binding, the runtime ABI,
the root policy, or the collector.
[Foreign reference contract](docs/MEMORY_SDD.md#first-foreign-reference-boundary).

The native instance [escape query](src/adamas_v2/semantic/project_native_instance_escape_analysis.cr)
follows the strong fields reachable from the stored address in that
private TLS key. The [product fixture](spec/native/fixtures/instance-bridge-foreign-graph/main.cr)
selects `Envelope → Holder → second` after an alias store. The original
child and the one written after deletion stay outside this path.
Only the envelope's address is stored in C. The product matches pinned
Crystal in debug and release and observing the facts preserves the
assembler input. The [semantic controls](spec/native/project_native_instance_program_spec.cr)
catch dropping transitive edges, using the final field state, accepting
a different capture, and inferring absence after invalidation or budget
exhaustion. Recheck after changes to field effects or the sealed region.
`NoEscape` here covers only this destination. General main-program escape
and storage placement stay open.
[Strong-field escape contract](docs/MEMORY_SDD.md#escape-through-strong-fields).

A [branching product](spec/native/fixtures/instance-bridge-foreign-branch/main.cr)
retains a pair of holders through that key. Both children are reachable
without having their own addresses stored in C. The
[reference flow](src/adamas_v2/semantic/project_native_instance_reference_flow.cr)
keeps each constructor argument with its own field and tracks alias
writes per slot. The escape query charges shared descendants once and
records a shortest path, breaking ties in field declaration order.
The controls include a diamond, repeated arguments, a shorter third
edge and an unresolved sibling. A guarded write may hide one branch
while another still has a proven path. Recheck after changes to field
order, nominal layout, replay or the TLS lifetime. Mixed scalar and
reference records and general heap placement remain outside this scope.

A main-program constructor can end with one fresh `@link = self` field.
It records the receiver as formal zero, after any reference arguments.
The [cycle fixture](spec/native/fixtures/instance-bridge-foreign-cycle/main.cr)
uses later stores to form a mutual pair alongside a separate self-link.
The [foreign escape query](src/adamas_v2/semantic/project_native_instance_escape_analysis.cr)
marks the TLS seed on enqueue and keeps its path empty. Each reachable
object costs one expansion. Recheck the source edges and the one-hop
and two-hop reads after changes to constructors, field replay or graph
traversal. Losing a back edge can preserve the entire reachable set.
The [zero-argument case](spec/native/fixtures/instance-bridge-foreign-self/main.cr)
checks that each receiver is rooted before its self write. Reclamation
of cycles and placement changes remain open.

The Darwin arm64 native instance compiler admits a sealed
`(Reference, Int32) -> Int32` method with an optional strong field store
and either a literal result or a guarded same-receiver tail call. The
shadow query reports may-retain from a source-owned store, keeps an
unresolved recursive edge at `Unknown`, and proves `NoEscape` for a
completely covered acyclic non-retaining path. The generated program
matches pinned Crystal in debug and release. The shadow observer
preserves the bytes supplied to `llvm-as`. The controls catch a dropped
field store and a recursive
`NoEscape` proof. The pinned `scripts/test.py` run passed 5326 examples and
the C/C++ frame control. The executable uses the scanned collector and
process-lifetime roots. Replay the controls after changes to source
binding, the reachable method catalog, or the collector and root policy.
[Recursive reference contract](docs/MEMORY_SDD.md#first-recursive-reference-retention-query).

The Darwin arm64 hosted export keeps call-scoped borrows in the ABI
captured from the exact root declaration. The C header and LLVM wrapper
share the read-only `BorrowedBytes` and staged `FrameOutput` roles.
Substituting a same-signature helper fails the public wrapper's
callee check. Returning either handle from a reachable helper is
rejected before publication. The pinned `scripts/test.py` run passed
5329 examples and the C/C++ frame control. The separate borrowed-bytes
control passed in debug and release. Five representative exports had
byte-identical headers and objects in both modes against the preceding
compiler. Replay the controls after changes to source binding, ABI
transport, or frame staging.
[Borrow contract](docs/MEMORY_SDD.md#call-scoped-c-export-borrows).

In the sealed Darwin arm64 `ForeignSlot` region, a private `pthread_key_t`
can be read before storing an object and is consumed by successful
`pthread_key_delete`. Later reads, writes, repeated deletion, and
copies are rejected at the key. The addressed GC objects keep their
existing roots. The debug and release C probe observes the exact key
through the real POSIX calls and detects deletion replaced by success.
A forged empty-read witness is rejected even when it names the same
callee and key. The pinned launcher passed 5331 examples and the hosted
C/C++ frame control. Replay these checks after source-binding or runtime
ABI changes.
[Consuming call contract](docs/MEMORY_SDD.md#first-consuming-foreign-call).

The language frontier queues declared `FrameError`, numeric statuses in
the C export contract, and the hosted frame cleanup control.
[Language frontier](docs/ADAMAS_LANGUAGE_EVOLUTION_SDD.md#typed-failure-and-propagation).

## Source profile boundary, 2026-11-28

An opted-in isolated `.adm` root carries its source profile from capture to parse and semantic sealing. Crystal retains its own profile even when opt-in is set. Treat the profile as part of parse identity for future caches. V4 and V5 reject experimental parses. [P1 contract and checked cases](docs/ADAMAS_LANGUAGE_EVOLUTION_IMPLEMENTATION_PLAN.md#p1-select-the-profile-per-source-unit).

## Scalar membership, 2026-11-28

P2 adds `in` for signed `Int32` literal ranges and lists in the opt-in `.adm`
profile. Keep the `case` subject boundary and one left operand in the typed
IR. Range bounds and list entries are authenticated against the source.
[Contract](docs/ADAMAS_LANGUAGE_EVOLUTION_SDD.md#scalar-membership) and
[verification and refresh conditions](docs/ADAMAS_LANGUAGE_EVOLUTION_IMPLEMENTATION_PLAN.md#p2-scalar-membership).

## Negated scalar membership, 2026-11-29

Opted-in `.adm` uses contextual `not in` for the complement of scalar
membership. The parser recognizes the same-line pair before treating
`not` as a command argument. The syntax tree and scalar IR authenticate
the polarity against the source. Both polarities use one left evaluation.
The native CLI passed 16 conditions each in debug and release, and the
flipped expectation trapped. The Crystal differential outcomes and the
parse statuses of all 324 compiler units matched the prior frontier.
[Contract](docs/ADAMAS_LANGUAGE_EVOLUTION_SDD.md#negated-membership) and
[verification and refresh conditions](docs/ADAMAS_LANGUAGE_EVOLUTION_IMPLEMENTATION_PLAN.md#negated-membership).

## Shared selector predicate syntax, 2026-11-28

P3 parses the two single-symbol Crystal spellings in both profiles. The
predicate has a dedicated source-owned receiver and symbol.
[Contract](docs/ADAMAS_LANGUAGE_EVOLUTION_SDD.md#selector-predicate-syntax)
and [verification and refresh conditions](docs/ADAMAS_LANGUAGE_EVOLUTION_IMPLEMENTATION_PLAN.md#p3-selector-refinement-and-the-remaining-english-relations).

## Closed-union selector refinement, 2026-11-29

P3 propagates closed sets of source-owned struct types through `if` and
Boolean short-circuiting. A write replaces the local's type set. Method
existence includes private definitions. A call checks visibility and
applicability for each surviving type. Keep the prelude guard bound to its
measured profile and refuse unresolved declaration effects.
[Contract](docs/ADAMAS_LANGUAGE_EVOLUTION_SDD.md#selector-refinement) and
[verification and refresh conditions](docs/ADAMAS_LANGUAGE_EVOLUTION_IMPLEMENTATION_PLAN.md#closed-union-selector-refinement).

## Experimental all-of selector lists, 2026-11-29

`value.responds_to? [:fly, :land]` uses one receiver partition. The false
state retains each type missing any listed selector. Preserve the authored
symbol spans and guard the list at the public Crystal tree boundary.
The pinned regression passed 4,389 examples, with unchanged outputs for
385 Crystal fixtures and unchanged parse statuses for 323 compiler units.
Scalar lowering and frozen V4/V5 projection refuse the experimental form.
Use private external scratch for checks and remove owned temporary files
and caches when the checks finish. Keep the linked evidence.
[Contract](docs/ADAMAS_LANGUAGE_EVOLUTION_SDD.md#all-of-selector-list) and
[verification and refresh conditions](docs/ADAMAS_LANGUAGE_EVOLUTION_IMPLEMENTATION_PLAN.md#all-of-selector-list).

## Experimental word conjunction and disjunction, 2026-11-29

In opted-in `.adm`, contextual `and` and `or` use the symbolic precedence
tiers and Boolean selector flow. Source indexes recognize those words as
operators only at infix offsets authenticated by an `And` or `Or` node.
That boundary preserves name positions and lets prefix expressions and
nested blocks acquire their proper owners. The pinned regression passed
4,399 examples. The 385 Crystal differential outcomes and the parse statuses
of all 323 prior compiler sources are preserved. Native lowering and frozen
V4/V5 still refuse the measured forms.
[Contract](docs/ADAMAS_LANGUAGE_EVOLUTION_SDD.md#word-conjunction-and-disjunction)
and [verification and refresh conditions](docs/ADAMAS_LANGUAGE_EVOLUTION_IMPLEMENTATION_PLAN.md#word-conjunction-and-disjunction).

The source-revision formatter rewrites authenticated symbolic sites to
`and` or `or` after a reparse preserves the tree and lexical binding
roles and a second pass proposes no edits. Crystal 1.21.1 passed 130 focused
examples and four supplementary probes, including a renamed-local control.
[Verification and refresh conditions](docs/ADAMAS_LANGUAGE_EVOLUTION_IMPLEMENTATION_PLAN.md#boolean-rewrite-verification).
The readability guard retains symbolic operators exposed in command
arguments. Grouped expressions and assignment values still normalize.
The same focused suite passed 132 examples with the new boundary cases.
The guard also retains symbols in all ungrouped ternary operands. A
grouped operand still normalizes alongside protected operands in the
same revision. The expanded focused suite passed 149 examples with
Crystal 1.21.1.
Compound assignment values and range endpoints now use the same guard.
The expanded 205-example suite covers grouping, index delimiters, and
the unsupported modifier `rescue` control. [Precedence rationale](docs/ADAMAS_LANGUAGE_EVOLUTION_SDD.md#canonical-formatting).

## Explicit scalar type binders, 2026-11-29

Opted-in `.adm` admits `def same(left: type T, right: T) -> T` for a
direct public root definition. Project both input binders and Crystal
`forall` to declaration-owned formal ordinals. Check a demanded direct
return against its rigid formal before using `Int32` or `Bool`
substitutions. The focused suite passed 48 examples and exercised an
executable that returned `7`. The 385 Crystal differential outcomes and
all 324 prior compiler-source parse outcomes were preserved at that slice.
[Contract](docs/ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#three-ways-to-express-a-generic-signature)
and [verification and refresh conditions](docs/ADAMAS_LANGUAGE_EVOLUTION_IMPLEMENTATION_PLAN.md#explicit-scalar-binder-verification).

## Nested type binders, 2026-11-29

Direct public root signatures in opted-in `.adm` retain declaration-owned
formals inside either Array spelling and unary arrow callback restrictions.
Check the names in input order, including the callback output, before
checking the outer result. Nested restrictions retain their ordered
formal handles and fail scalar matching before native publication.
The G3 matcher below checks these Array restrictions on typed facts.
[Contract, evidence, and refresh conditions](docs/ADAMAS_LANGUAGE_EVOLUTION_IMPLEMENTATION_PLAN.md#nested-g2-type-syntax).

## Adamas definition result diagnostic, 2026-11-29

The shared header parser diagnoses separated `or` immediately after a
result type on the same line in opted-in `.adm`. The Crystal input
retains its body call. In `.adm`, a newline or semicolon introduces an
explicit body call and `|` spells the existing type union.
[Contract, evidence, and refresh conditions](docs/ADAMAS_LANGUAGE_EVOLUTION_IMPLEMENTATION_PLAN.md#definition-result-type-boundary).

## Invariant Array matching in typed HIR, 2026-11-29

In an isolated `.adm` root, checked argument facts fix formals through
invariant Array applications before bare arguments are checked. The
refused `append(dogs, animal)` records the fixed formal, required subtype,
and both argument spans. Fact arrival order preserves the explanation.
Applicability here rests on the caller's expression-to-type association.
Scalar body checking and native publication use their existing gates.
Crystal 1.21.1 passed 47 focused examples and 4,989 unfiltered examples.
The S0 census kept all prior source units and added no diagnostics.
[Contract](docs/ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#how-a-call-determines-its-type)
and [verification and refresh conditions](docs/ADAMAS_LANGUAGE_EVOLUTION_IMPLEMENTATION_PLAN.md#g3-verification).

## Explicit-status hosted decoder control, 2026-11-29

The pinned Crystal object and independently compiled C main pass the
same ten cases at `-O0` and `-O2`, including four short headers and
the 1,500-byte payload claim with 10 bytes available. The one-byte
shortfall case detects an off-by-one relaxation that passed all nine
previous cases. The nominal byte-unit swap fails type checking. The next
native stage is a bounded borrowed byte view with nominal offset and
count. The first native frame then uses the fixed C layout with explicit
status and output parameters. Typed propagation is qualified on the
same call chain afterwards.
[Contract, evidence, and refresh conditions](docs/ADAMAS_LANGUAGE_EVOLUTION_IMPLEMENTATION_PLAN.md#hosted-decoder-through-the-c-abi).

## Hosted scalar C export, 2026-11-29

The opted-in Adamas profile accepts one root `fun` whose parameters
and result are individually `Int32` or `UInt64`. It publishes an
ARM64 macOS object and a C/C++ header together. The declaration supplies
the public symbol and maps these types to `int32_t` and `uint64_t`.
The opted-in scalar path short-circuits
`Bool` operands for both spellings inside ordinary programs and exports.
It uses the existing conditional initialization guard for right operands.
[Boolean checks and refresh conditions](docs/ADAMAS_LANGUAGE_EVOLUTION_IMPLEMENTATION_PLAN.md#native-boolean-short-circuiting).

The same native path accepts prefix `!` on `Bool` and prefix `unless`
with a `Bool` condition and two arms of the same supported scalar type.
Nine focused examples ran on Crystal 1.21.1, and the C and C++ export
callers passed in debug and release. Reversing the condition failed
that caller's success case.
[Negation checks and refresh conditions](docs/ADAMAS_LANGUAGE_EVOLUTION_IMPLEMENTATION_PLAN.md#native-boolean-negation).

After native negation the unfiltered suite passed 5,047 examples on
Crystal 1.21.1. A separate focused run passed the strengthened
single-evaluation check. All 385 whole-AST differential outcomes matched
the earlier baseline, including the two existing gaps. The generated
artifacts passed the C and C++ checks in debug and release. The C caller
observed a silent `SIGTRAP` through the nested call and the selected
Boolean operands. The runs used `--toolchain-manifest` with the observed
host linker-shim hash. The private manifest's SHA-256 was
`98a5d6e871a3b5d7745e883d551f1914f90ae7dc270eb07af7696c9436669db2`.
[C caller, evidence, and refresh conditions](docs/ADAMAS_LANGUAGE_EVOLUTION_IMPLEMENTATION_PLAN.md#scalar-c-overflow-boundary).

The unsigned scalar gate passes in debug and release through generated
objects and headers. The C client observes exact results across bit 63
and traps for addition overflow, subtraction underflow, and a forced
extent-guard subtraction. Removing the extent guard trips the success
case, and narrowing the C return type trips the signature assertion.
The unfiltered Crystal 1.21.1 suite passed 5,052 examples, and all 385
whole-AST outcomes matched the prior baseline.
[UInt64 contract, evidence, and refresh conditions](docs/ADAMAS_LANGUAGE_EVOLUTION_IMPLEMENTATION_PLAN.md#checked-uint64-at-the-c-boundary).

Hosted export validation checks installed standard headers and the
generated declaration in C11, GNU C17, C23, C++17, C++20, and C++23.
It also checks symbols exposed by the manifested macOS `libSystem`
stub. The product control refuses all 14 conflicting names at their
source spans before publication in debug and release. An independent
client accepted a neutral generated header in all six dialects.
Clients own the namespaces of their other libraries.
[Name checks and refresh conditions](docs/ADAMAS_LANGUAGE_EVOLUTION_IMPLEMENTATION_PLAN.md#scalar-c-overflow-boundary).

## Borrowed byte input at the hosted C boundary

An opted-in ARM64 macOS export accepts one zero-based `BorrowedBytes`
view as its first parameter. Its generated C prototype expands the view
to `const uint8_t *` and `uint64_t` and carries the read result as
`uint32_t`. Helpers can pass the view within the call. Nominal
`ByteOffset` and `ByteCount` arithmetic uses checked unsigned carriers.

The product gate linked independent C and C++ clients in debug and
release and refused seven invalid sources before publication. In the
emitted IR, admitting one remaining byte faulted on a protected page,
removing the extent comparison changed the result past the declared end,
and removing the null check faulted on a null input. The unmodified
object passed all three controls in both modes. A separate C call
observed a silent `SIGTRAP` on checked count subtraction underflow.
The pinned Crystal 1.21.1 suite passed 5,054 examples. All 385 whole-AST
outcomes matched the previous baseline, including both existing gaps.

[Contract, gate, and refresh conditions](docs/ADAMAS_LANGUAGE_EVOLUTION_IMPLEMENTATION_PLAN.md#borrowed-byte-input-and-nominal-arithmetic).

## Native hosted frame C ABI

An opted-in `.adm` project exports the fixed signature with `BorrowedBytes`
and `FrameOutput` parameters and a `FrameStatus` result. The generated
header exposes four stable numeric statuses and an eight-byte result.
C output changes only when the call returns `Ok` after staging both fields.

The product gate passed the ten C cases shared with the Crystal reference
and a separate C++ caller in debug and release. The native objects exposed
only the export and had no unresolved references. Invalid signatures and
mistyped staged fields left no artifacts. The one-byte length relaxation
was detected, and an authored `Ok` without staging trapped.

In both modes a checked underflow in a helper trapped after staging
without modifying the shared C buffer. The caller detected a substitute
that wrote before trapping. The pinned Crystal 1.21.1 suite passed 5,055
examples. All 385 whole-AST outcomes match the preceding baseline,
including two existing unsupported gaps. The same call chain will
exercise typed failure and propagation.
[Contract, gate, and refresh conditions](docs/ADAMAS_LANGUAGE_EVOLUTION_IMPLEMENTATION_PLAN.md#native-frame-export-with-fixed-result-layout).

## Adamas propagation prefix syntax

Opted-in `.adm` expressions recognize `try read()` and `try(read())` as
propagation around the same operand. The operand starts on the same line.
Selectors, indexes, and a call's own block bind inside the operand.
Binary operators bind outside the prefix. Explicit receiver methods named
`try` follow the ordinary call grammar.

The opening group in `try(read())` encloses the full operand. An external
selector or index after this group is rejected. Use `try(read().value)`
to propagate after accessing a member and `(try read()).value` to access
a member of the success value. The ambiguous parse and a constructed
tree carrying the same operand failed their new checks on the previous
parser. Both prefix specs now pass all 21 examples under Crystal 1.21.1,
and the 385 whole-AST comparison outcomes match that parser's baseline.

The initial prefix admission at `b3b28d1` switched `try(41)` from a
call to a declared `def try` to a propagation expression. The CLI reports
propagation at its source span and leaves the output directory absent for
either spelling in standalone code and a hosted C export, in debug and
release. Constant short-circuit controls with `false and try(41)` and
`true or try(41)` also refuse at the prefix. At that revision the native
frame C and C++ gate passed in both modes and the pinned Crystal 1.21.1
suite passed 5,075 examples.

Refresh these gates after changes to expression grammar, source ownership,
profile selection, or native publication.
[Contract and checks](docs/ADAMAS_LANGUAGE_EVOLUTION_IMPLEMENTATION_PLAN.md#propagation-prefix-syntax).

At `9f71bf4`, native lowering emits private callables with separate
success, failure and overflow outcomes for concrete `Int32` and `Bool`
error channels. The machine test supplies its own LLVM entry and
distinguishes equal-valued success and error payloads. An authored root
refuses both a call without `try` and a `try` without an enclosing channel.
Refresh the witness if call admission or the private outcome convention
changes. The hosted gate requires running the frame call chain from C
and C++ against the published object and header. Resource cleanup still
needs the caller-owned slot and a separate event trace.
[Native failure gate](docs/ADAMAS_LANGUAGE_EVOLUTION_IMPLEMENTATION_PLAN.md#typed-failure-and-lowering).

## Typed-call continuation, 2026-10-25

The catalog, passive typed-call algebra, method-owned forall matcher, primitive authority (`cde5608`), and conditional body checker (`b6d46c3`) are committed. The exact `b6d46c3` unfiltered gate passed 4,054 examples with zero failures/errors/pending. Root checked all 2,693 safe Git/worktree/run inputs and raw results; the verdict is ROBUST within regression execution only. [Contract, receipts, refresh triggers, and retained counterexample](docs/COLD_TYPED_CALL_DEMAND_SDD.md#integrated-regression-gate-and-next-falsifier-2026-10-25).

The native macro-admission guard now refuses `record`/`debugger` collisions before ordinary fallback across both public overloads and native lanes, with exact source binding and ordered source/default-parent lookup. Focused 119 and unfiltered 4,080 examples passed with zero failures/errors/pending; root inspected raw logs, unchanged modified-source inputs, and the owner/parent counterexamples. Verdict ROBUST within this guard and regression scope. [Contract and evidence](docs/NATIVE_MACRO_ADMISSION_SDD.md). Macro expansion and primitive-authority composition remain open; revalidate after source/profile/lookup changes.

Return pointer: compose source-derived actual types and the existing internal leaves into a cold demand owner. Next executable falsifier: compile `identity(7_i32)` through a method-owned `forall T` function and execute native `VALUE 7`, preserving an ordinary typed positive control and refusing inconsistent repeated type bindings or unknown argument types. Do not infer actual types from caller-supplied keys, publish an unfinished recursive demand, or treat a whole body traversal as one bounded work unit. All bootstrap stages remain open.

Standing authority remains local implementation, tests, and atomic commits, with heavy work delegated to Luna Max and root reviewing evidence. Keep temporary builds/caches on `/opt/mldata_ssd/`; delete released owned runtime and source copies after guards, retaining compact evidence. Preserve the four protected user paths without content access. Revalidate on source/profile/input changes; no push or legacy-checkout edits are authorized.

## Current parser-capture and IsA status, 2026-10-24

V50 remains the accepted CompileSession preservation baseline. The newer V51 and V52 comparisons are RED against V50: both retain prior URI order but lose the changed `yield_statement_parser.cr` Complete status. V52 preserves every V51 Complete status and reaches the second IsA predicate in the same whole file. Rerun preservation after resolving that regression; neither parser tests nor capture counts establish source closure or S1. Refresh capture evidence on source, runner, comparison-policy, or Pin changes.

## IsA shared expression validation, 2026-10-24

**VERIFIED within bounded parser, source/shape ownership, and regression scope; root adversary verdict ROBUST within those bounds.** The IsA-specific ancestry validator and its require are removed. Shared expression/statement validators authenticate actual parent slots, including visibility-wrapped methods and nested postfix controls; bounded receiver forms, recursive type shape, source geometry, parentage, reachability, revision, and arena checks remain. The complete frozen Yield parser fixture is now Complete with both predicates. A rehomed source-keyword forgery still rejects through the shared control validator. This supersedes the earlier narrow IsA owner corridor, without establishing semantic type narrowing or native support.

Root independently ran the pinned suite on filtered base `0ae0a16baf682e6aec8f19c41c2f1d468f1ced1d` plus nine exact overlays and one authenticated deletion: 2,605 effective files, 241 `src/bin` files. Full-01 passed 3,873 examples with zero failures/errors/pending; format-all-01 checked eight paths with unchanged hashes. Manifest SHA-256 is `1af7c6ecef4a465a94cc30492109b9d4970a69c795e7aad54ab71ab6a3dc66d3`; root's [post-run audit](</opt/mldata_ssd/adamas-v2/common-is-a-root-validation-20261024-05/root-post-execution-audit.json>) has SHA-256 `5d5d3a8898ecbbb83d5667972291fa3854b09394d577b9e5b138487783f9a52d`. Earlier full-04's one obsolete private-method ternary refusal expectation remains recorded as RED; the corrected expectation preserves direct-self owner validation. See [scope, receipts, and falsifiers](docs/COMPOSITIONAL_GRAMMAR_SDD.md#isa-without-an-ancestry-allowlist-2026-10-24). Refresh on affected source/spec/fixture, validator, runner, or Pin changes. The next required signal is fresh V50/V51 preservation, with the deleted Unsupported validator recorded as an explicit source retirement. Source closure and S1/S2/S3 remain open.

## Typed-local declarations in common expression positions, 2026-10-24

**VERIFIED within the bounded parser syntax, source ownership/layout, lexical binding order, regression, and fail-closed native-refusal scope; the root post-run input/cleanup audit passed; the root adversary verdict was ROBUST within the tested slice.** The common grammar authenticates the target, recursive type, optional initializer, ordered children and source gaps across measured expression and body contexts. A separate Pin/candidate-v2 literal probe classified later references as `Var` after declarations in array items, tuple items, hash keys and hash values. This is syntax/binding evidence, not type checking.

Earlier focused snapshot Focus-05 passed 320 examples; format-02 checked 43 exact Crystal files; full-02 passed 3,862 examples with zero failures/errors/pending. The run used filtered base HEAD `070e376fad7be9cc0e4717546fea258eb6619d78` plus 44 frozen overlays: 2,599 base files and 2,604 effective inputs. The effective manifest SHA-256 is `0ac93acd26f87f37fe331861e3f16543077dddb8f3cb7a6f13e2707361f2fc95`; the overlay map SHA-256 is `9593514fd12865a6c619531eeebe4a70039c6abc2c1ac1df162d76e6d5526789`. Full, format, focus and post-run audit receipts are recorded in [FEATURES.md](FEATURES.md). Full-01's 9 failures and 3 errors exposed a named-Yield regression, postfix `break`/`next` delimiter consumption, contextual-name `type : Int32 = 1` source reconciliation, and stale host/diagnostic expectations. The retry repairs those issues and updates obsolete expectations while retaining source-authenticated forged-getter rejection. Refresh after parser, source-index, ownership/binding, spec, pin, or input-map changes. No type inference/checking, native typed-local execution, full-source compatibility or AST parity, source closure, or S1/S2/S3 bootstrap is established.

## Yield in common expressions, 2026-10-24

**VERIFIED within the bounded parser, exact source/shape and Proc-binding, regression, and native-refusal scope; root's independent audit returned ROBUST.** Bare Yield and immediately adjacent parenthesized positional arguments use the common expression grammar. Exact keyword/header/end spans, ordered children, and one-to-one source-token pairing remain authenticated. Measured composition includes postfix `if`/`unless`, spaced infix operators, and prefix `if` within a parenthesized argument; command-form Yield arguments remain outside the slice. The native consumer parses root and selected require-backed helper cases, then refuses with no artifact.

The current focus passed 67 examples; the root-audited full-02 passed 3,817 examples with zero failures/errors/pending across 2,599 unchanged inputs, and format-all-02 checked 15 Crystal files. The [focused stdout](</opt/mldata_ssd/adamas-v2/common-yield-final-focus-20261024-01/run-04/stdout.log>) has SHA-256 `e6be42977bd90de50b757733540291df595e3f3e14ddc28117aec8b6f9577d14`; the [full receipt](</opt/mldata_ssd/adamas-v2/common-yield-expression-integration-20261024-02/runs/full-02/receipt.json>) has SHA-256 `b6665233512962a6e0cde65cbfc34ca47629b18f82a021de9ab6eeda48ce4e4a`, and the [format receipt](</opt/mldata_ssd/adamas-v2/common-yield-expression-integration-20261024-02/format-all-02/receipt.json>) has SHA-256 `8135ed93d3fa10ccde500d25456b5c47c7b551005f6808ad2545b08dc57eb842`. See the [current contract](docs/BEGIN_ENSURE_YIELD_SDD.md#current-yield-expression-contract). Native Yield lowering remains `UnsupportedSyntax` with no artifact in the measured root and selected-helper cases. The next shared-grammar frontier is typed-local declarations across ordinary expression positions; no callback runtime, full Crystal compatibility, source closure, or S1/S2/S3 bootstrap is established.

## Accepted V50 parser-capture baseline (2026-10-24; V52 is the latest attempt)

At `0bfd00780e4db1a54ae332b4b21533e26ada3192`, the root-audited filtered snapshot contains 2,599 files and a separate 241-entry source map. CompileSession captures 230 units (223 local, seven pinned): 132 Complete / 98 Unsupported / 0 Rejected, Stable / closure Rejected / NotReady. All 223 V49 paths and all 127 prior Complete units survive; two unchanged local units advance, and seven units are newly discovered (three Complete, four Unsupported). V49's earlier V48 comparison failure remains historical: BeginRescue ownership is restored; IsA ownership remains Unsupported. No product/native compilation or S1 is established.

Root independently recomputed source/log hashes, all surviving status/issue/diagnostic comparisons, and full diagnostic-array deltas; all five stages returned zero, owned process groups were absent, and runtime directories were removed with zero remaining `.bc/.o`. The [root audit](</opt/mldata_ssd/adamas-v2/external-parameter-source-capture-v50-20261024-01/root-post-execution-audit.json>) has SHA-256 `a5d66b4850ef7bbfa10d2e0e411b6617bacccfcf84fd1de7e4ae57cd307de96d`; the [bootstrap SDD](docs/BOOTSTRAP_SDD.md#current-parser-capture-2026-10-24) records raw receipts, scope, preservation falsifier, and refresh triggers. ROBUST applies to this accepted V50 capture only. V51 and V52 are RED comparisons recorded below; resolve the whole-file regression and rerun preservation before advancing the capture claim. The existing real CLI gate remains separate and must retain its pinned-source guard.

## V51 parser-capture preservation RED (2026-10-24; not accepted)

At `494cb19d003a2d05bc1b5fe584996acce60568bc`, the bounded capture has 231 units: 140 Complete / 91 Unsupported / 0 Rejected, Stable / closure Rejected / NotReady. All 230 prior URIs and their order remain, but only 131/132 prior Complete statuses survive. The sole Complete→Unsupported regression is the changed `src/adamas_v2/frontend/yield_statement_parser.cr` IsA diagnostic at `[3912,3935)`; no unchanged-byte Complete regression was observed. The comparator refused the failed preservation receipt. The [probe report](</opt/mldata_ssd/adamas-v2/external-parameter-source-capture-v51-20261024-01/capture-01/probe-report.json>) and [receipt](</opt/mldata_ssd/adamas-v2/external-parameter-source-capture-v51-20261024-01/capture-01/receipt.json>) preserve the attempt; the [root RED integrity audit](</opt/mldata_ssd/adamas-v2/typed-local-v51-report-compare-20261024-01/root-v51-red-integrity-audit.json>) has SHA-256 `126e0126820c20d142272fcc15c75c3d9f2bdce6bc02f4e858ce82a9577754ca`. This is a failed preservation comparison, not a new accepted capture. Re-run only after the changed-source regression is addressed; no source-closure or S1 result follows from the counts.

## V52 parser-capture preservation RED (2026-10-24; not accepted)

At `0ae0a16baf682e6aec8f19c41c2f1d468f1ced1d`, the bounded capture remains 231 units: 140 Complete / 91 Unsupported / 0 Rejected, Stable / closure Rejected / NotReady. The V51 comparison passes, while V50 still loses the changed whole `yield_statement_parser.cr` at the second IsA predicate, `[4674,4706)`, inside `private def command_argument_after?`. The earlier predicate at `[3912,3935)` is no longer the first refusal. This refutes whole-file closure by the preceding narrow postfix-owner patch.

Root independently checked all raw-stage streams, source-map identities, URI order and status comparisons, unchanged Pin, absent owned process groups, and removed runtime caches. The [identity audit](</opt/mldata_ssd/adamas-v2/external-parameter-source-capture-v52-20261024-01/root-v52-identity-audit.json>) has SHA-256 `0efef298b3bb050c91a4c7bdb177b31e41e43e0a3ec72d0f8a740f33a6848527`; the [report](</opt/mldata_ssd/adamas-v2/external-parameter-source-capture-v52-20261024-01/capture-01/probe-report.json>) is a RED observation, not a replacement baseline. General expression-parent validation and a fresh whole-file preservation comparison are the next falsifiers. Refresh on the bound inputs, parser, comparator, or Pin changing; no S1 is established.

## Ordinary If in callable bodies, 2026-10-24

**VERIFIED within the bounded callable inventory/native graph; root verdict ROBUST.** The collector enters body mode at the exact function/method body and records ordinary `if` condition/arm calls under the same enclosing callable and source identity. It scans all recorded bodies; reachable graph lowering alone chooses which bodies to demand and checks both arms before publication. Root/module/class conditionals and other opaque controls retain their barriers. Native fixtures produce `VALUE 4200` and `VALUE 4300`; an unused unresolved body leaves another entry executable as `VALUE 42`. An unresolved call or invalid type in an untaken selected arm refuses without an artifact.

Focused verification passed 42 examples. The root-audited joint gate used filtered `dd12caae0994a92c83a3b73bc79ecdf2587daf22` plus ten Case/callable-If overlays: full-03 passed 3,805 examples with zero failures/errors/pending, all 2,599 inputs and Pin were unchanged, and format-03 passed all eight changed Crystal files. Logs, owned process groups, and SSD runtime cleanup were checked. The [contract](docs/COMMON_PROJECT_CALL_GRAPH_SDD.md) retains exact receipt hashes and the earlier gates. Refresh after inventory/graph/lowerer/backend/spec/Pin changes. Other control families, complete source closure, and S1/S2/S3 remain open.

## Common Case empty arms, 2026-10-24

**VERIFIED within measured shared grammar, local delimiter/source ownership, and regression scope; root verdict ROBUST.** Empty `WhenBody` anchors at the exact next ordered delimiter; empty `ElseArm` owns only its exact keyword. The parent authenticates the complete gap, including optional source-owned `then`; multiline `then` reuses ordinary body traversal. Focused fixtures cover method-body/nested cases, forged anchors, omitted conditions/ends, and preservation of nonempty bodies. Historical Case owner corridors are superseded by common expression routing; no Case execution or new full-AST parity is claimed.

The joint Case/callable-If snapshot was filtered `dd12caae0994a92c83a3b73bc79ecdf2587daf22` plus ten reviewed overlays. Full-03 passed 3,805 examples with zero failures/errors/pending over 2,599 unchanged inputs; format-03 passed all eight changed Crystal files. Root checked raw logs, exact source/Pin hashes, absent owned process groups, and SSD cache cleanup. The [contract](docs/CASE_WHEN_SDD.md) records commands, receipt hashes, the earlier stale-message assertion, and scope limits. Refresh on bound source/spec/Pin changes; bootstrap remains open.

## Checked callable-result elaboration, 2026-10-24

**VERIFIED within the bounded common native graph; root's independent audit returned ROBUST.** Callables with absolute `::Int32` formals may omit their result annotation. The existing scalar lowerer checks each selected body, propagates actual `Int32`/`Bool` results, and enforces explicit annotations without guessed recursive results or a second emitter. Bool callable results use checked `i1` storage/load; the root result remains `Int32`. Shared active-lowering accounting refuses the measured 64-callable deep source at 512 active lower nodes through both the builder and `NativeSliceCompiler`, without output/staging artifacts, and unwinds for reuse. An ordinary 64-callable chain still executes as `VALUE 1`; the separate 64-active-demand cap remains. The retained unguarded source produced a stack overflow, so neither general stack safety nor recursive inference is admitted.

Pinned Crystal 1.21.1 full-final-guard-01 passed 3,780 examples with zero failures/errors/pending on filtered `c3f2fc6516a97fb481a8bb2baf638a6d41c790ce` plus the final 11 overlays; all 2,597 inputs and the pinned binary were unchanged. All ten changed Crystal files passed formatting; root checked raw logs, source hashes, process-group absence, and removed SSD runtime caches. The [full receipt](</opt/mldata_ssd/adamas-v2/semantic-call-elaboration-depth-guard-root-validation-20261024-01/runs/full-final-guard-01/receipt.json>) has SHA-256 `9cbce36ea74c2d9ec3c3d1b88d894be8b4d204f22adb4019e7c05a99dc27c83c`; the [format receipt](</opt/mldata_ssd/adamas-v2/semantic-call-elaboration-depth-guard-root-validation-20261024-01/format-final-guard-01/receipt.json>) has SHA-256 `57b5782b2c8ab2be9e0272685122c28d4c534d36d953d579c2f4288da51c7c8a`. The [SDD](docs/COMMON_PROJECT_CALL_GRAPH_SDD.md) records the contract and historical checkpoints. Refresh after graph/index, source bridge, lowering/budget, native dispatch/backend, spec, input-set, or pin changes. Conditional-source reconciliation, general type inference/dispatch, source closure, and S1/S2/S3 bootstrap remain open.

## Common Begin expression composition, 2026-10-24

**VERIFIED within the bounded parser, source-ownership, Proc-binding, and regression scope.** `begin` uses the caller's expression context and continuation, shared body/clause parsing, exact source intervals, and existing Proc binding checks. Pair05 recorded 22 Complete/Pin-accepted, 6 Unsupported/Pin-accepted, and 2 Rejected/Pin-syntax-error rows; it is parser-status evidence, not AST parity. Root-audited retry02 passed 3,746 examples with zero failures, errors, or pending; the exact 22-file format check passed. Root review is ROBUST within this tested scope. The earlier full-01 failure is retained as historical evidence of four stale expectations, corrected in retry02. The [common exception SDD](docs/COMMON_EXCEPTION_HANDLER_SDD.md#begin-as-a-common-expression-atom) records the bound receipts and input lineage. This does not establish exception runtime semantics, native execution, source closure, or S1/bootstrap.

## Canonical lexical static-call owners, 2026-10-24

A separate lexical nominal query authenticates the exact source and namespace snapshot, ascends canonical parent slots only while the first segment is absent, and binds the first found prefix without outer fallback for a missing tail or method. The common typed native graph now admits public direct self methods in nongeneric classes under ordinary module namespaces, including reopened declarations across captured required files; same-basename classes retain distinct canonical slots. Unsupported declaration-body statements refuse before artifact publication. Root independently passed 146 relevant semantic/native examples and ten-file formatting on filtered `6c25011` plus the 11 frozen lexical overlays, with stable inputs/pin and removed private SSD runtime. Review is ROBUST within this bounded lookup/execution/refusal scope. The [SDD](docs/COMMON_PROJECT_CALL_GRAPH_SDD.md) links the receipts and refresh triggers; leading-absolute receiver parsing, general inference/dispatch, source closure, and all bootstrap stages remain open.

## Typed Proc do/end delimiters, 2026-10-24

The Proc parser shares statement and binding scopes across braces and measured `do/end` bodies. Exact keyword boundaries, nested terminators, following outer statements, and parameter/local scope restoration are checked. Root independently passed the nine-spec gate (198 examples) and four-file format check on filtered `f568e2b` plus four reviewed Crystal overlays; all 2,596 declared inputs were stable and owned SSD runtime caches were removed. Root adversary review is ROBUST within this parser/source-shape slice. Direct Proc-body `If` and implicit Proc rescue remain Unsupported in the measured controls. [SDD and exact receipts](docs/PROC_LITERAL_SDD.md#bounded-frontier-doend-proc-body-delimiters). Refresh after relevant grammar, validator, fixture, launcher, or pin changes; native Proc execution, full compatibility, and bootstrap remain open.

## Common-expression Proc owner placements, 2026-10-24

**VERIFIED within the measured syntax, source-ownership, binding, and regression scope; root's independent audit returned ROBUST.** Authenticated expression ancestry covers measured typed Proc placements as call receiver, named-argument value, conditional branch, method `return` payload, and Proc body containing Begin/rescue; root `FunctionDef`/`FunctionBody` ownership and source-ordered binding remain checked. Focus-03 passed 140 examples; format-all-03 passed six affected Crystal files; full-03 passed 3,769 examples with zero failures/errors/pending. The integrated filtered `788b289` snapshot has seven overlays across 2,597 inputs; full-02 exposed five stale positional-Proc expectations, now corrected with source-backed positive assertions. Native Proc execution, arbitrary owner coverage, full Crystal compatibility, and bootstrap remain open. See the [current Proc SDD status](docs/PROC_LITERAL_SDD.md#current-frontier-common-proc-expression-ownership); refresh after grammar, owner/binding, spec, source-map, or pinned-toolchain changes.

## Whole-root AST differential command, 2026-10-20

`scripts/run_whole_ast_differential.py --crystal <pinned-binary> --temp-root <external-owned-directory>` rebuilds Pin and candidate probes and compares their actual roots on 15 authenticated vendored fixtures. The first live durable run returned 15 matches with 31 Python contract/policy checks, stable 203-file candidate inputs, and guarded cleanup of all 67 MB of private runtime products. Pin commit/tree metadata is a declaration distinct from observed executable/source hashes. The [contract](tools/oracle/whole_ast_differential/contract.md) defines the closed projection and exit codes; [grouping evidence](docs/MULTILINE_GROUP_EXPRESSION_SDD.md#verification) identifies the exact run and root audit. Rerun on any source, fixture, adapter, comparator, toolchain, or runner change. A match is scoped syntax evidence and does not admit semantics, general compatibility, source closure, or bootstrap.

## Multiline common expression grouping, 2026-10-20

The common parenthesized-expression production now consumes LF/CRLF and complete comments around its one child. A 15-fixture whole-root AST differential against pinned Crystal exposed the previous multiline If group as the only Unsupported gap; the fresh differential now matches all 15. The full suite passed 2,932 examples with no failures/errors/pending, stable declared inputs, and cleaned external scratch. Root's source-layout/negative-test review is ROBUST within this grouping slice. The [SDD](docs/MULTILINE_GROUP_EXPRESSION_SDD.md) records the initial failing positive, two migrated legacy expectations, exact fresh receipts/hashes, and refresh triggers. This does not update source closure or admit semantics, lowering, or bootstrap. Refresh on grouping/trivia/validator or oracle/projection changes.

## Local execution storage, 2026-10-16

The local `.cache` symlink targets `/opt/mldata_ssd/adamas-v2/cache-20261016-8a16db57` on a filesystem separate from the repository. Use a fresh physically resolved execution root there for each new supervised operation, with owned `HOME`, `TMPDIR`, `TMP`, `TEMP`, and `CRYSTAL_CACHE_DIR`. After natural exit, full stream EOF, child reaping, and process-group absence, remove task-owned generated caches and unneeded `.bc`, `.o`, and debug files; retain compact receipts and required current tools, and record removals in a cleanup manifest. The primary duplicate was deleted after root compared all files and authenticated the external build/run receipts. Historical receipt bytes were preserved and do not attest fresh runs at the new paths. See [storage and toolchain details](docs/ORACLE_PLAN.md#local-storage-and-toolchain-observation-2026-10-16).

The bounded pinned Crystal 1.21.1 oracle profile has been recovered and verified with an immutable Crystal 1.22.0 seed, versioned LLVM 22.1.8 linkage, clean `--verify`, and unchanged lexer/parser fixtures. This closes the local oracle-toolchain drift obligation only; it does not establish any Adamas bootstrap stage or full Crystal language/stdlib compatibility. The umbrella goal remains active, and this recovery does not move the confirmed `self` result-annotation frontier. Cache-target, compiler/toolchain, or guard changes require fresh path and runtime checks.

## Shared root and nominal definition headers (2026-10-23; VERIFIED within bounded scope)

Root and nominal definitions use source-authenticated shared header parsing. The legacy fully typed root profile retains `FunctionDef`; other represented root forms use root-owned `MethodDef`. Visibility wrappers and owner checks preserve the root/nominal boundary, and defaults bind in source order. The bounded typed-alias contract remains receiver-free and nominal, with immutable external-label metadata, separate internal identifier/`@ivar` binding, and role-specific uniqueness. These are syntax/projection contracts only.

Pair-05 compared 199 fixtures: 87 `Complete` matched Pin acceptance, 30 `Rejected` matched Pin syntax exceptions, and 82 remained `Unsupported` (52 Pin-accepted); no case raised or incorrectly completed Pin-invalid syntax. The separate typed-header probe covered 47 observation IDs over 45 source forms with no classification or contract discrepancy. Causal-12 passed 601 examples across 21 selectors; Full-05 passed 3,588 examples; Format-07 passed the exact 28-path check. The selected 851-entry gate map covers `.cr` sources/specs, the test launcher, and Pin only, not non-CR environment/schema resources. Full-05 predates the three-trailing-comma spec-only formatting edit; Causal-12 and Format-07 include it, and their map differs from Full-05 only at `source_span_parser_spec.cr`. Full-04’s one stale nested-class refusal expectation was resolved by a paired Pin/candidate observation and a spec-only diagnostic assertion correction.

The final paired three-case separator discriminator was accepted by Pin and projected by the candidate as `FunctionDef` with the expected signature, formal, and declaration name `copy` in all three cases; it had no tree, issue, or contract failures. The [root comparison](</opt/mldata_ssd/adamas-v2/typed-root-separator-paired-probe-20261023-01/root-comparison.json>) records candidate result SHA-256 `e16e580b57b5dd07b2da816466cfc182dc35070ba009386eae664e32721ffabd` and Pin result SHA-256 `3143bdddd9648f6fe2b2997d2545498e901f33f7a2e9888e4a09bd8c5a327d8d`. Root adversary review is ROBUST within these measured parser and regression boundaries. These results do not establish full Crystal compatibility, full AST parity, source closure, native support, or bootstrap. V42-02 captured 215 CompileSession-reachable units (97 `Complete`, 118 `Unsupported`, 0 `Rejected`), preserving all 91 prior `Complete` units and advancing six with no new `Rejected`; its 225-entry source map authenticates inputs but does not imply all 225 were captured. A clean detached checkout reproduced the 3,588-example suite at commit `04d51377750599d003519d6e3f70acd9774f1b8d`. This remains bounded parser-capture and exact-commit regression evidence: the capture is `Stable` / closure `Rejected` / `NotReady`, parse-only, with no full compatibility, source-closure, native, or bootstrap claim. See the [current SDD, boundary, DoD, evidence links, and falsifiers](docs/COMMON_DEFINITION_GRAMMAR_SDD.md), including the [V42-02 report](</opt/mldata_ssd/adamas-v2/external-parameter-source-capture-v42-20261023-02/capture-01/probe-report.json>), [capture audit](</opt/mldata_ssd/adamas-v2/external-parameter-source-capture-v42-20261023-02/capture-01/root-audit.json>), [clean-suite receipt](</opt/mldata_ssd/adamas-v2/common-header-clean-commit-gate-20261023-01/runs/run-20261023T190950Z-59393/receipt.json>), and [clean-suite audit](</opt/mldata_ssd/adamas-v2/common-header-clean-commit-gate-20261023-01/runs/run-20261023T190950Z-59393/root-audit.json>).

## Receiver-qualified method formals and defaults (2026-10-23; VERIFIED within bounded scope)

Receiver-qualified nominal methods use the ordinary `MethodParameter` and `MethodSignature` projection for measured typed and untyped formals, typed external labels, and source-ordered defaults, including multiline forms and supported visibility wrappers. Parsing a default precedes binding its own formal; earlier formals are visible in later defaults, but own and later names are not prebound. Existing validators authenticate parameter/default spans, metadata, source revision, and nominal or visibility-wrapped ownership. Instance-variable receiver formals, special slots, and `SelfType` formals remain tree-free `Unsupported` where the current projection/owner contract does not represent them.

The focused gate passed 201 examples; the final full suite passed 3,683 examples with zero failures/errors/pending on commit `ff43227b1a119588fd85cc3d199d80e9d5cb025f` plus 13 reviewed Crystal overlays over 2,577 unchanged inputs. The exact 13-file pinned format check passed with no input changes. In the original 10-row Crystal 1.21.1 Pin pair, all forms were accepted; the candidate completed nine and retained the instance-variable receiver formal as tree-free `Unsupported`. Root review is ROBUST within this measured parser, projection, source-owner, and regression scope. This does not establish default evaluation, type/name resolution, native execution, full Crystal compatibility, source closure, or bootstrap. Refresh after parser, validator, spec, fixture/source, or pinned-oracle changes. See the [SDD](docs/COMMON_DEFINITION_GRAMMAR_SDD.md#receiver-qualified-formals-and-defaults-2026-10-23-verified-bounded-slice), [focused receipt](</opt/mldata_ssd/adamas-v2/common-receiver-default-triage-repair-20261023-01/runs/focused-final-04/receipt.json>), [full receipt](</opt/mldata_ssd/adamas-v2/common-receiver-default-triage-repair-20261023-01/runs/full-final-repair-01/receipt.json>), [format receipt](</opt/mldata_ssd/adamas-v2/common-receiver-default-triage-repair-20261023-01/root-format-final-01/receipt.json>), and [Pin pair](</opt/mldata_ssd/adamas-v2/common-receiver-default-baseline-20261023-02/run-02/result.json>).

## Common control-transfer expressions (2026-10-23; VERIFIED within bounded scope)

Return, Break, and Next use shared expression parsing with source-authenticated
spans and sibling separators. The ReturnWhile ancestry-policy rejection has
been removed; root callable ownership remains independently authenticated, and
the Proc-literal owner refusal remains. The bounded full suite passed 3,622
examples with no failures/errors/pending. In a 33-row Pin comparison, candidate
status was 24 `Complete`, 6 `Rejected`, and 3 `Unsupported` against 26 Pin
accepts and 7 syntax exceptions; every candidate Complete was Pin-accepted.
Pin accepted both targeted sources as Crystal `Def` declarations, including
one same-line legacy typed-root form; the candidate retained the corresponding
root `FunctionDef` and ordinary `MethodDef` projections. The paired probe's
inherited `semantic_scope` label is stale; its rows measure declarations, not
Return/Begin/Yield. These checks do not establish full Crystal compatibility,
full AST parity, transfer legality, native execution, source closure, or
bootstrap. See the [SDD and bounded receipts](docs/COMMON_CONTROL_EXPRESSION_SDD.md),
[full-suite receipt](</opt/mldata_ssd/adamas-v2/functiondef-root-owner-gap-repair-20261023-01/runs/run-20261023T223606Z-35782/receipt.json>),
[33-row comparison](</opt/mldata_ssd/adamas-v2/functiondef-root-owner-gap-repair-20261023-01/paired-after-gap-01/run-01/result.json>),
and [declaration controls](</opt/mldata_ssd/adamas-v2/functiondef-root-owner-gap-repair-20261023-01/same-line-method-compat-20261023-01/run-01/result.json>).

V45 at commit `2104fabd18c4e459fe52ba2d741f5b4d3909e520` captured the same 215 CompileSession URIs as V44: 111 `Complete`, 104 `Unsupported`, 0 parse-status `Rejected`, Stable / closure Rejected / NotReady. All 99 prior Complete units were preserved and 12 Unsupported units advanced, with no regressions or URI changes ([V45 report](</Volumes/Nata's Data/MLData/adamas-v2/external-parameter-source-capture-v45-20261023-01/capture-01/probe-report.json>)). This is parse-only evidence and does not establish source closure, native execution, or bootstrap.

V46 at source commit `fd10d6a184273325ad503b9ca743e2516fb2f954` captured 218 CompileSession URI units (119 `Complete`, 99 `Unsupported`, 0 parse-status `Rejected`), preserving all 215 V45 URIs and all 111 prior `Complete` units. Six prior `Unsupported` units advanced and three URIs were added, with no regressions. The separate 228-entry `src/bin` source map is an input authenticator, not the capture denominator. Root audit was ROBUST within this parse-only preservation scope; source closure, full AST parity, native execution, and bootstrap remain open ([V46 report](</opt/mldata_ssd/adamas-v2/external-parameter-source-capture-v46-20261023-01/capture-01/probe-report.json>), [receipt](</opt/mldata_ssd/adamas-v2/external-parameter-source-capture-v46-20261023-01/capture-01/receipt.json>), [cleanup](</opt/mldata_ssd/adamas-v2/external-parameter-source-capture-v46-20261023-01/capture-01/cleanup.json>), [root audit](</opt/mldata_ssd/adamas-v2/external-parameter-source-capture-v46-20261023-01/capture-01/root-audit.json>)).

## Ordinary `self` expression value (2026-10-23; VERIFIED within bounded scope)

Ordinary expression `self` is a source-authenticated `Var("self")`; method-header `MethodSelfReceiver` and type-context `SelfType` retain their separate roles. The 15-row Pin comparison, six-row shape comparison, and two-row receiver control establish only the measured parser and source-span boundaries. Scalar lowering refuses this Var with `UnsupportedSyntax` before local lookup, and the native regression checks for no executable or staging output. Pin-positive `self : Int32 = 1` and Proc-body `self` remain candidate `Unsupported`; `value : Self = self` is a different, Pin-accepted form.

Focused-149 and full-3,632 passed on detached base `70630ceaa87eb912ada642373bc3ce801b562c4c` plus 11 overlays; commit `6f1a9dc` (ReturnWhile ownership changes) was not included. See the [compositional SDD](docs/COMPOSITIONAL_GRAMMAR_SDD.md#ordinary-self-as-an-expression-value), [15-row result](</opt/mldata_ssd/adamas-v2/self-value-atom-20261023-01/run-02/result.json>), [six-row result](</opt/mldata_ssd/adamas-v2/self-value-six-failure-shapes-20261023-01/revision-02/run-02/result.json>), [receiver control](</opt/mldata_ssd/adamas-v2/self-value-six-failure-shapes-20261023-01/revision-04/run-02/result.json>), and [full-suite receipt](</opt/mldata_ssd/adamas-v2/self-value-six-failure-shapes-20261023-01/proposal-01/gate/tools/runs/run-20261023T225640Z-24483/receipt.json>). Refresh on parser/lowerer/spec/fixture or Pin changes. This does not add name or type resolution, native execution, full Crystal compatibility, source closure, or bootstrap.

## Common logical tiers and IsA expression ownership (2026-10-23; VERIFIED within bounded scope)

The shared logical tiers preserve the measured Pin precedence and left
association, with source-backed checks for operand side, grouping, and
forged reassociation. Direct control-transfer nodes on value-demanding left
operands and ungrouped range compositions remain rejected. Intermediate
ordinary-expression ancestry for IsAPredicate uses shared structural
validation rather than a per-kind list; specialized body-owner constraints
and bounded receiver/type forms remain. The measured nested If/aggregate,
named-argument value, and typed-local initializer routes retain source,
revision, child-order, and owner validation. Typed-local validation uses the
shared ordinary-expression family plus its established wrapper forms.
GenericApplication remains a separate refused boundary.

Focused-08 passed 36 examples; Format-01 passed pinned crystal tool format
--check on the exact seven changed Crystal files with unchanged hashes
([format receipt](</opt/mldata_ssd/adamas-v2/common-logical-expression-repair-20261023-01/runs/final-format-01/receipt.json>), SHA-256 9c66dd1eb2c2eac50f58247510646e332bf1412181d49867a884e8d6ac8fa697); Full-03 passed 3,655 with zero failures, errors,
or pending examples on the filtered commit-9975ed5 workspace plus seven
overlays. The 2,572 declared inputs were unchanged. Root review was ROBUST
within the measured parser/source-owner/regression scope. V45 is the
prior capture at commit 2104fabd18c4e459fe52ba2d741f5b4d3909e520 and was not rerun for this slice. No type
semantics, runtime/native execution, full Crystal compatibility, source
closure, or bootstrap is claimed. Refresh after parser, validator, spec,
fixture/source, or pinned-oracle changes. See the [compositional grammar SDD](docs/COMPOSITIONAL_GRAMMAR_SDD.md#common-logical-tiers-and-isa-expression-ownership),
[focused receipt](</opt/mldata_ssd/adamas-v2/common-logical-expression-repair-20261023-01/runs/focused-08/receipt.json>), and
[full receipt](</opt/mldata_ssd/adamas-v2/common-logical-expression-repair-20261023-01/runs/full-03/receipt.json>).

## Current bounded parser boundary (2026-10-22; VERIFIED within scope)

The common definition header work is tracked separately in the [2026-10-23
bounded VERIFIED landmark](#shared-root-and-nominal-definition-headers-2026-10-23-verified-within-bounded-scope).
This 2026-10-22 base checkpoint preserves the historical typed-root
`FunctionDef` and untyped-root `MethodDef` distinction; its old gate counts do
not verify the current header expansion. The contextual-name and structural
owner evidence below retains its own bounded scope.

The common multi-assignment increment admits flat two-or-more local targets in
direct file-root and MethodBody statement slots, including measured private and
protected wrappers. Full-02 passed 3,152 examples and Format-02 checked 25 paths.
WholeAST-02 compared 202 rows (161 matches, 24 distinct both-refused, 16
incomparable, one unsupported gap) with no AST mismatch; its controlled exit 1
records those scoped nonmatches. Root review was ROBUST within measured parser,
source-integrity, native-refusal, and selected-AST scope. A fresh source capture
was Stable / Rejected / NotReady at 197 units (64 Complete / 133 Unsupported / 0
Rejected), with 133 untruncated diagnostics. All 63 prior Complete units
survived; one existing validator advanced to Complete, and the three new
MultiAssign modules remain Unsupported. The independent audit verified 211
source hashes, 197 unit bytes, 10 logs, and five successful stages; runtime was
absent and owned cleanup removed 44,885,860 bytes. This does not establish full
source closure, runtime/native execution, full Crystal compatibility, or
S1/bootstrap. See the [Capture-01 report](</opt/mldata_ssd/adamas-v2/multi-assignment-source-capture-20261022-01/capture-01/probe-report.json>), [receipt](</opt/mldata_ssd/adamas-v2/multi-assignment-source-capture-20261022-01/capture-01/receipt.json>), and [root audit](</opt/mldata_ssd/adamas-v2/multi-assignment-source-capture-20261022-01/capture-01/root-audit.json>).

Common empty typed-array values are **VERIFIED within the measured parser,
source-ownership, and selected projection scope** in the
[SDD](docs/COMMON_ARRAY_VALUE_SDD.md). Empty arrays compose in measured shared
binary/logical, grouped, ternary, range-endpoint, Case-subject, and index-
argument positions. Grouping preserves the value/type distinction: a grouped
typed-empty array can be an index receiver, while an ungrouped suffix such as
`[] of Int32[0]` remains type syntax; direct ArrayLiteral postfix receivers
remain refused. Nonempty typed arrays and splats remain Unsupported, and the
known malformed-colon diagnostic-classification difference remains. This is
syntax and selected-projection evidence, not array execution or source closure.

The common call-block entry now passes the measured root, control-body,
assignment-RHS, free-function, and nominal-method `do ... end` forms; the
previous `CallBlockBody`-stops-at-`do` note is stale. The audited v27 capture is
Stable / Rejected / NotReady at 197 units (66 Complete / 131 Unsupported / 0
Rejected). All 64 v26 Complete units survived; the empty typed-array and hash
parser units advanced to Complete. In that capture, the first local boundary
was the plural index argument in `memory.write(bytes[cursor, width])`; the
first Pin boundary was `@counter += 1` in `sync/mutex.cr`. The retained v27 receipt's
`source_hash_scope` prose is stale; root authenticated the actual frozen
211-file source map and unchanged Pin record. See the
[v27 report](</opt/mldata_ssd/adamas-v2/common-call-block-source-capture-20261022-01/capture-01/probe-report.json>).
This remains incomplete source coverage and adds no native execution, full
Crystal compatibility, or S1/bootstrap claim. Refresh on source, profile,
driver, or pinned-input changes.

The preceding contextual-name increment's operator-named parameter mismatch is
repaired. The
`operator-composition-red-01` regression first reproduced the source-index
error; the final adversary covers 24 operator × contextual-parameter
combinations. Focused-07 passed 162 examples, Format-08 checked four paths,
and Full-03 passed 3,125 examples with zero failures/errors/pending. The final
174-row AST comparison recorded 137 normalized matches, 20 distinct
both-refused outcomes, 16 incomparable rows, one `unsupported_gap`, and no AST
mismatch; 70 comparator self-tests passed. Root review was ROBUST within the
admitted parser roles.

That contextual-name source capture is Stable / Rejected / NotReady at 194 units (63
Complete / 131 Unsupported / 0 Rejected), with 131 untruncated diagnostics.
All 60 prior Complete units survived with no removals; two prior Unsupported
units and the new contextual-name helper advanced to Complete. The earlier
Full-02, AST-7ma75, and 193-unit capture predate the operator repair and are
historical only. This result is not full source closure, ProductCompiler/native
support, full Crystal compatibility, or S1/bootstrap evidence. See the
[contextual-name SDD](docs/CONTEXTUAL_NAME_GRAMMAR_SDD.md), [Focused-07](</opt/mldata_ssd/adamas-v2/contextual-name-gates-20261022-01/focused-07/result.json>), [Full-03 result](</opt/mldata_ssd/adamas-v2/contextual-name-gates-20261022-01/full-03/result.json>), [Full-03 audit](</opt/mldata_ssd/adamas-v2/contextual-name-gates-20261022-01/full-03/root-audit.json>), [Format-08](</opt/mldata_ssd/adamas-v2/contextual-name-gates-20261022-01/format-08/result.json>), [final AST receipt](</opt/mldata_ssd/adamas-v2/whole-ast-diff-ct1rfrlv/receipt.json>), and [source-capture audit](</opt/mldata_ssd/adamas-v2/contextual-name-source-capture-20261022-01/capture-01/root-audit.json>).

**Historical common-range gate evidence (2026-10-20; the 2,985-example and 190-unit census is superseded by the current boundary above):** Common range grammar was **VERIFIED within measured parser, source-integrity,
selected whole-root Pin comparison, and downstream-refusal scope**. The full
suite passed 2,985 examples with zero failures/errors/pending; focus passed 204,
and formatting passed 35 paths. The differential matched 64/72 roots with zero
comparable mismatches, one Unsupported gap, five incomparable roots, and two
distinct refusals. It omits source offsets and establishes no semantics.

The common range production replaces the exclusive-index mode and syntax-owner
restrictions, preserves exact source/Nop/precedence guards, and composes through
the shared expression grammar. Root checks and bounded adversarial review were
ROBUST within this scope. The fresh source capture is Stable / Rejected /
NotReady at 190 units (53 Complete / 137 Unsupported), with four newly Complete
files and no prior Complete loss; the net two-file reduction is consolidation.
Public V5 transport remains at its pre-existing fail-closed source-drift boundary.
No source closure, native range execution, or S1/bootstrap is claimed. See the
[range SDD and evidence](docs/COMMON_RANGE_GRAMMAR_SDD.md).

Common string interpolation remains verified within its earlier measured scope;
its historical gate and limitations are preserved in the
[interpolation SDD](docs/COMMON_STRING_INTERPOLATION_SDD.md).

The common explicit and implicit exception-handler grammar is **VERIFIED within
the bounded syntax, source-ownership, and immutable-tree refusal scope**.
Focused/full/format gates passed, and AST06 matched 81 of 92 normalized roots
with no comparable mismatches; its exit 1 reflects the declared gap,
incomparable rows, and refusals. The earlier source-capture packet05 preserved
every formerly Complete unit in its own snapshot; its independent audit
verified provenance/source binding, no-loss, and cleanup. Packet03's prefix-Not
runtime crash and packet04's failed harness verdict remain historical and are
not counted as green evidence. See [the handler SDD](docs/COMMON_EXCEPTION_HANDLER_SDD.md)
for that scope and its limits.

Common call-attached block composition is **VERIFIED within the measured
parser, source-ownership/binding, regression, and selected whole-root
AST-projection scope**. Parser characterization covers five host forms: root,
control-body, assignment-RHS, free-function, and nominal-method. The pinned
unfiltered suite passed 3,196 examples with zero failures/errors/pending in
run `20261022T183748Z-f5992bf7`. WholeAST225 recorded 177 matches, 26
both-refused outcomes, 20 incomparable rows, and two gaps. Its five targeted
fixture sources are the existing Array do-body fixture plus four appended
entry controls (root-if, assignment, `helper()`, and `helper(1)`); all five now
match. All 221 prior Pin records and 172 prior matching candidate records were
preserved. Root's independent audit was ROBUST within the declared full/AST
checks, with no runtime process. Brace blocks, named-call combinations, and
control-body positions outside the measured forms remain bounded by their
existing narrow contracts. This does not establish full-source parity, block
execution/type checking, native support, general Crystal/stdlib compatibility,
or bootstrap. The immutable v26 capture remains Stable / Rejected / NotReady at
197 units (64 Complete / 133 Unsupported / 0 Rejected) because its
root-partition guard rejects a Pin-rooted unit; the v27 rooted census is
pending under the existing private external-SSD temporary-directory authority.
S0 → S1 → S2 → S3 remains the active objective and no S1 exists yet. See
[FEATURES.md](FEATURES.md) and the
[common call-block grammar SDD](docs/COMMON_CALL_BLOCK_GRAMMAR_SDD.md).

Logical-OR continuation is **VERIFIED only within the bounded parser and
source-ownership scope**: an expression may continue after `||`, while
receiver-shorthand blocks retain their authenticated binary-operand owner.
The five-path format check, focused eight-spec gate (96 examples), and full
Adamas v2 repository spec suite under pinned Crystal 1.21.1 (1,973 examples)
passed on the bound inputs; root review was ROBUST within these guards and
regressions. An independently authenticated status-only first-issue census
covered 176 tracked `src/**/*.cr` and `bin/*.cr` files (175 core, one CLI;
1,992,728 bytes) under default `ParseBudget`: 27 Complete, 148 Unsupported,
1 Rejected, 0 budget failures, and 0 exceptions. Six unchanged-source rows
advanced beyond their prior OR-related first issue; all remain
`UnsupportedSyntax`. This is not full-source parsing, require resolution,
stdlib closure, runtime OR semantics, or bootstrap
([SDD](docs/LOGICAL_OR_CONTINUATION_SDD.md),
[evidence](.landmark/evidence/logical-or-continuation.json)).

Typed method block parameters are **VERIFIED within the parser and existing
fail-closed guard boundary**: receiver-free nominal methods may end their
signature with one named, typed `&name` formal using the measured Proc Path
forms, with source-owned spans and body-local binding. The 12-path formatter,
four focused specs (55 examples), and full Adamas v2 repository suite under
pinned Crystal 1.21.1 (1,986 examples) passed; HIR/native checks preserve the
existing owner refusals. This adds no callback semantics, projection, type
checking, native execution, or bootstrap ([SDD](docs/TYPED_METHOD_BLOCK_PARAMETER_SDD.md),
[evidence](.landmark/evidence/typed-method-block-parameter.json)).

Anonymous typed method block formals and the measured wildcard Proc output
are **VERIFIED within the parser, source-owner, refusal, and regression scope**.
The candidate stores anonymous name/name-span as nil/nil with no binding, and
authenticates a one-byte `WildcardType` only in the zero-input Proc output
slot. Pin measured empty-string anonymous argument names, nil zero-input
ProcNotation inputs, and a locationless `Crystal::Underscore`; these are
selected AST observations, not full parity. GREEN06 passed formatting on 15
paths, focused 9 specs / 192 examples, and the full 190-spec / 2,332-example
suite, all with zero failures/errors/pending; root's adversary verdict is
ROBUST within those boundaries. The full run used the combined worktree at
HEAD `8f21ba5d97fdc3b3b3315f4fd1dfe213e1958332`, also containing the concurrent
index-range slice; its 396-row repository manifest
`b72090eb1ced82b8119d25108070acbfb5aec25147a0da6ad9b780e61648501d` was
unchanged. Pin matrix SHA-256 is
`e4f2d4ab871a890d524fe42aa33ff0eb7d2599ec7bb129c44faf2b3e5e305003`; full
report SHA-256 is
`5a0e11ee850cf470d5835025e6d2ed230c3d3c37da9ddf35fff9ac6705e723e7` and full
receipt SHA-256 is
`f2eb318de048f877121c32bf1f42ee0fb552f9f2d1f402b8caa11dc54ff042a3`.
Candidate projection/Pin normalization, HIR/native callback behavior, method
resolution, `yield`, type checking, runtime execution, full Crystal
compatibility, and bootstrap remain unclaimed. Refresh on bound source/spec,
declared-input, runner, or pinned-compiler changes ([SDD](docs/BLOCK_PARAMETER_SDD.md)).

The post-commit per-file parser census supersedes the earlier 176-file status
totals above: 177 `src/**/*.cr` files and one tracked `bin/**/*.cr` file
(178 total; 2,015,768 bytes) yielded 27 Complete, 150 Unsupported, 1 Rejected,
and no budget failures or exceptions under default `ParseBudget`. The prior
176 paths retained their statuses; 170 were byte-identical, nine first-issue
locations advanced, and the two added typed-block parser helpers remain
Unsupported. This is a status-only Parser census, not dependency or stdlib
closure, HIR/native support, or bootstrap ([evidence](.landmark/evidence/typed-method-block-parser-frontier.json)).
In that historical census, the sole Rejected issue was the lowercase `path` key in `NamedTuple(path: String,...)`
at `src/adamas_v2/cli/compile_command.cr` bytes [785,789); the CLI `bin` row
stops earlier at its module-body command assignment before the lambda.

Named generic type arguments are **VERIFIED within the bounded parser, source
ownership, and existing consumer-refusal scope**. All-named `GenericType`
arguments preserve source order and recursively reuse the admitted type grammar;
key source bytes and decoded spelling are authenticated. The focused gate passed
95 examples and the full Adamas v2 repository spec suite under pinned Crystal 1.21.1
passed 2,005 examples, with root audit
`dee5400c…d483`. This does not admit named `GenericApplication` roots, change
projection schemas, resolve generic names, or claim native lowering/bootstrap.
The retained runner, reports, and external build scratch are under
`/opt/mldata_ssd/adamas-v2/named-type-arguments-20261017-01/`; repository
`.cache` remains an external symlink to `/opt/mldata_ssd/adamas-v2/cache-20261016-8a16db57`.

The post-commit per-file Parser census at `2be695444c24a05d55e4567d931473121740a6a8`
is **VERIFIED only for its 180 tracked Crystal source files** (179 `src/**/*.cr`
and one `bin/**/*.cr`, 2,032,088 bytes): 28 Complete, 152 Unsupported, and no
Rejected, budget-exceeded, or exception rows under default `ParseBudget`. Against
the prior 178-file census, 168 shared paths were byte-identical and ten changed;
the two added named-type helpers are one Complete and one Unsupported. On the
identical shared paths, `compile_command.cr` moved from its earlier `UnexpectedToken`
at `[785,789)` to a later `UnsupportedSyntax` at `[1177,8402)`. This is per-file
status and first-issue movement, not require/stdlib closure, full AST parity,
HIR/native support, or an `S0 → S1 → S2 → S3` bootstrap claim ([evidence](.landmark/evidence/named-type-argument-parser-frontier.json)).
The bounded nominal/module-body ordinary-statement slice is VERIFIED within its
measured parser/ownership/typed-guard and existing Project HIR refusal scope:
the focused gate passed 162 examples, the full tracked suite passed 2,023
examples across 167 paths, and the exact 12-path formatter check passed. It
adds ordered local assignment/read validation for the admitted ordinary-
expression family while preserving the HIR refusal. The compiler entrypoint
source row in `bin/adamas-v2.cr` remains Unsupported at its richer command RHS;
the CLI parses `options.source`. This does not establish full Crystal
compatibility or an S0 → S1 → S2 → S3 bootstrap; no S1 stage exists, and this
task's authority remains local-only ([SDD](docs/NOMINAL_BODY_STATEMENT_SDD.md),
[evidence](.landmark/evidence/nominal-body-statements.json)).

The separate owner-qualified static-method vertical is **VERIFIED within its
bounded native slice**: fresh non-generic root classes, one direct public
zero-argument `self.<name> : Int32` method per owner, no explicit superclass
or class-body effects, and method bodies admitted by both the nominal method
parser and scalar lowerer. It preserves the historical syntax-only Path-call
row while adding explicitly owner-qualified execution. The [evidence
packet](.landmark/evidence/owner-static-method-native.json) records the exact
gate scope and refresh boundary.

The bare method keyword separator is **VERIFIED only** for the existing
receiver-free nominal method-header corridor, with typed ordinary or typed
`@ivar` parameters on both sides of one source-authentic `*,` marker. The
source tree validates marker placement and suffix default ordering. The
candidate graph-v3 source-binding guard passed separately from the two selected
Pin AST comparisons, which used the source-span projector with the explicit
`method-keyword-separator-v1` profile. The archived graph-v2 checker and the
pre-opt-in source-span tuple each refuse marker-bearing trees. Focused109 and
full98-spec/1,405-example gates, two bounded Pin comparisons, the v3 guard, and
the adapter guard passed. The 14-path format check excluded the immutable
multiline typed-ivar oracle fixture to preserve its byte-exact captured source.
This slice adds no keyword-call binding, type checking, native lowering,
full-source parity, or bootstrap support ([SDD](docs/METHOD_KEYWORD_SEPARATOR_SDD.md),
[evidence](.landmark/evidence/method-keyword-separator-syntax.json)).

The historical compiler-internal Project HIR call-binding baseline is **VERIFIED only** for
cold, source-owned facts from exactly two captured units with one root
`require "./lib"` and one root-level parenthesized receiver call. It preserves
typed `Found`, `Unknown`, `Absent`, and `InvalidReference` outcomes, binds an
explicit result annotation's nominal identity, and keeps the body as an owned
syntax handle; it does not typecheck or infer that body. Format16, the 13-example
focused gate, and the 85-spec / 1,317-example public suite passed on one stable
2,411-input snapshot based on HEAD `2638d7cada89a525f250ef7322e1428e36366b2b`.
Root's adversary review is ROBUST only within these bounded source facts and
regression controls. The receipts do not establish arbitrary require handling,
general resolution, typechecking, lowering, runtime, or bootstrap; the gate
closure also excludes the SDD, plan, and schema files, which the packet binds
separately ([Project HIR packet](.landmark/evidence/project-hir-call-binding.json)). The [captured-closure successor](docs/PROJECT_HIR_CLOSURE_SDD.md) below records the current bounded inventory scope.

The original cross-unit nominal static-method baseline is **VERIFIED only within its measured two-unit profile**: one root `require "./lib/candidate"`, one parenthesized root receiver call, and one fresh helper class with one direct public zero-argument `self.<name> : Int32` method. Its `42`, `43`, `44`, mixed `84`, and sparse unused-function-slot controls passed. This remains a historical baseline; the helper-body-call result below is the current scope. General type checking, arbitrary require topology, full compatibility, performance, LSP, and bootstrap remain open ([baseline SDD](docs/PROJECT_NOMINAL_STATIC_METHOD_EXECUTION_SDD.md), [baseline evidence packet](.landmark/evidence/project-nominal-static-method-execution.json)).

The one-parameter increment remains **VERIFIED as a preserved baseline** for
one explicit `Int32` parameter and `Int32` result on the same captured route.
`Counter.answer(41)` produced exactly `VALUE 42\n`; V11 gates and the measured
source-provenance, argument-rebinding, parameter-type, named-call-refusal, and
no-publication checks remain in its [SDD](docs/NOMINAL_STATIC_METHOD_INT32_PARAMETER_SDD.md)
and [evidence packet](.landmark/evidence/nominal-static-method-int32-parameter.json).
The helper-body-call increment below is the current cross-unit scope and
preserves this baseline.

The current helper-body-call increment is **VERIFIED only within this bounded
profile**: exactly two units and one require edge; the root defines no classes;
each eligible helper is a unique direct nongeneric root class with one direct
public `self` method, an explicit `Int32` result, and zero or one explicit
positional `Int32` parameter. Owners may mix arities and share a method
name/signature. Same-unit owner-qualified helper calls are authenticated and
transitive; cycles anywhere in the helper unit are refused, including
unreachable cycles. The forward-call witness executed as `VALUE 42\n`, and the
three-hop zero-argument chain as `VALUE 46\n`. V5 format12, focused10 (193
examples), and full (1,961 examples) passed on one stable 543-input precommit
snapshot. Root's verdict is **ROBUST within the measured source/scalar edge
binding, cycle refusal, reachability, phase-local budget, execution, and refusal
guards**. The lowerer and emission-plan budgets are phase-local; backend
per-target resolution remains separately budgeted. Charged quadratic
`authenticate_entry!` work remains, and no end-to-end budget or performance,
general dispatch, full compatibility, or bootstrap claim is made ([SDD](docs/NOMINAL_STATIC_METHOD_HELPER_CALL_SDD.md), [evidence](.landmark/evidence/helper-body-calls.json)).

Raw character literals are **VERIFIED only** for the measured unescaped-scalar parser corridor, leaf/source-owner guards, strict current graph-v2 reader guard, and one selected full-AST fixture. The ASCII `CharacterProbe` comparison matched all seven pinned ClassDef nodes to twelve source-span candidate references. The parser admits raw LF and lone CR as a scalar; projection refuses those values, and valid Crystal escape spellings remain outside this projection. The full06 suite passed 95 specs / 1,384 examples on its separate stable 2,431-input precommit snapshot at HEAD `8d0712ba5dde02485bf9349f3eece5a82b6f2b28`. The graph-v2 guard passed, but no fresh current compiler-closure graph capture ran; the historical 118-member source-only inventory for Adamas v2 (static local-require manifest schema `adamas-v2-static-literal-local-require-closure/v1`) is stale and the direct fixture is outside it. This adds no Char typing, `.ord`, native Char execution, compiler-source-corpus AST parity, full Crystal compatibility, or S1/bootstrap ([SDD](docs/CHARACTER_LITERAL_SDD.md), [evidence packet](.landmark/evidence/raw-character-literal-syntax.json)).

Direct-self Case/When is **VERIFIED only** for subject-bearing Case statements in the bounded, unwrapped `def self.name` route, with nested Case in When/Else bodies. The Case-specific `valid_for_case?` policy is stricter than the preserved IsA signature policy. Focus09 passed 105 examples; full09 passed 100 specs / 1,417 examples; format39 checked 17 paths. One selected Crystal 1.21.1 full-AST fixture matched 23 nodes / 38 candidate references, and six source/AST mutations were rejected. Receiver-root controls and visibility wrappers are outside this historical unwrapped profile; a bounded visibility-wrapped inline-arm extension is tracked separately. Call-block bodies and Case semantics, type checking, lowering, runtime, corpus-wide AST parity, general compatibility, and bootstrap remain open. The post-marker all-member capture stopped at order 20 after the prefix Not index stopped at a raw character literal. `method_keyword_separator_shape_validator.cr` was the throwing source, but its shape check was not the cause; no current all-member candidate result or index was published. A historical 122-member source-only census exists, but predates these parser changes and is not a current all-member result ([direct-self SDD](docs/DIRECT_SELF_CASE_SDD.md), [receiver-free baseline SDD](docs/CASE_WHEN_SDD.md), [receiver-free baseline evidence](.landmark/evidence/case-when-syntax.json), [receiver-free control SDD](docs/CASE_WHEN_CONTROL_SDD.md), [direct-self evidence](.landmark/evidence/direct-self-case-syntax.json), [visibility-wrapped extension](docs/VISIBILITY_SELF_CASE_INLINE_SDD.md), [extension evidence](.landmark/evidence/visibility-self-case-inline.json)).

Case/When in visibility-wrapped receiver-free methods is **VERIFIED within the bounded syntax, source-owner, wire, and regression scope**. Regression05 passed all six gates: nine-path Crystal format, the frozen 133-file suite (1,647 examples, 0 failures/errors/pending), and four Python loader/wire controls; the root physical post-audit verified all 3,043 prepared/before/after bindings (9,129 physical rows, 101,922,468 bytes) unchanged at canonical SHA-256 `4ef4800b1de822b32104b6b7e7c33ef284e223b53c89a59ca4eac2a0c07fd16f`. The current owner guard refuses the previously accepted synthetic `PathSegment.name` rename; this does not imply that the parser emitted the forged node. No Pin AST parity, Case semantics/lowering/runtime, full Crystal compatibility, or S1/bootstrap closure is established ([SDD](docs/CASE_WHEN_VISIBILITY_SDD.md), [evidence](.landmark/evidence/case-when-visibility-method.json)). The completed Enum closure and next Alias frontier are recorded immediately below; return afterward to the ordered S1 frontier in [BOOTSTRAP_SDD](docs/BOOTSTRAP_SDD.md).

The source revision/span/node-owner foundation, bounded lexer and expression parser, manifested native scalar slice, scalar control-flow increments 1–2, primitive comparison-chain increment 3, typed-function increment 4, source-unit string/require syntax, nominal declaration syntax, one-unit and project-scoped nominal indexes, parser ownership extraction, whole-unit SourceSpan syntax, the behavior-neutral SyntaxTree validator extraction, the bounded ClassVariable syntax prerequisite, bounded decimal `_u64` syntax, receiver-qualified nominal method syntax, receiver-qualified instance-variable read syntax, receiver-free no-parentheses typed Path-result signature spans, same-line nominal typed parameter defaults, same-line untyped nominal method parameters, parenthesized nominal method-header LF continuations, measured multiline typed nominal method parameters, explicit-receiver NilPredicate syntax, bounded generic type application in direct receiver-free nominal method signatures and direct nominal stored fields/getters, bounded Generic types on nominal IVar parameters, and bounded Union/Grouped type syntax are admitted only at their evidence-packet scopes in `.landmark/evidence/`. Source-unit syntax covers plain one-line strings and source-ordered top-level `require` nodes without resolution or loading. Nominal syntax covers the enumerated module/class/struct/enum forms, structured paths, plain generic parameters, and private/protected wrappers; it performs no semantic resolution or native lowering ([nominal syntax evidence](.landmark/evidence/nominal-declarations.json)). The legacy nominal index inventories ordered contributions from one `Complete ParseResult` and answers exact direct-namespace queries, retaining scoped `Unknown` for unresolved closure ([one-unit evidence](.landmark/evidence/nominal-index.json)). The project nominal index builds an immutable, budgeted inventory over a structurally validated snapshot of the admitted local-require profile, replays declarations at their source-ordered require positions, and answers exact qualified nominal-path queries across captured units. A miss is `AbsentWithinCapturedProjectInventory`; `TypeContext` remains `Unknown`. This is not general name/type resolution, filesystem recapture, or proof of global Crystal absence ([project evidence](.landmark/evidence/project-nominal-index.json)). The pre-edit Stage B targeted RED and the two fixture-driven focused10 failures remain preserved as superseded attempts in that packet; passing Stage B preservation and focused11 receipts supersede those checks. The parser extraction is verified only as an ownership split preserving the admitted profiles, not as expanded grammar or complete modularity ([parser-modularity evidence](.landmark/evidence/parser-modularity.json)). The SourceSpan increment parses one unchanged 1,299-byte source unit and matches all 125 normalized pin nodes; it remains syntax-only ([SourceSpan syntax evidence](.landmark/evidence/source-span-syntax.json)). The SyntaxTree extraction preserves the public tree API, validation order, and exercised malformed-tree guards without widening grammar ([evidence](.landmark/evidence/syntax-tree-validator.json)). Comparison chains cover only primitive Int32/Bool edges on the manifested target; mixed Bool/Int32 chains remain unsupported. Typed functions cover top-level explicitly typed Int32/Bool definitions and parenthesized direct calls at the same bounded profile. These slices do not establish full Crystal compatibility, a general parser or resolver, LSP readiness, complete stdlib coverage, or bootstrap.

Visibility-wrapped direct receiver methods are **VERIFIED only** for the measured six private/protected `def self.name` additions, three selected controls, exact owner/source guards, and nine pin/candidate AST pairs (70 pin nodes). The 24-row status matrix is 9 Complete / 12 Unsupported / 3 Rejected; receiver-free multiline guards remain tree-free Unsupported. The fresh 58-source result is status-only and parity remains open ([SDD](docs/VISIBILITY_RECEIVER_METHOD_SDD.md), [plan](docs/VISIBILITY_RECEIVER_METHOD_IMPLEMENTATION_PLAN.md), [evidence](.landmark/evidence/visibility-receiver-method-syntax.json)).

Direct nominal constant-assignment syntax is **VERIFIED only** for its measured parser, direct nominal owner and visibility routes, checked RHS and binding scope, 22 exact selected AST projections (140 pin nodes), 40-row status matrix, source guards, and native fail-closed result ([SDD](docs/NOMINAL_CONSTANT_SDD.md), [plan](docs/NOMINAL_CONSTANT_IMPLEMENTATION_PLAN.md), [evidence](.landmark/evidence/nominal-constant-member-syntax.json)). Its historical 56-source closure is status-only; the historical 57-source census is 4 Complete / 53 Unsupported, and full-source AST parity remains open. No constant evaluation, macros, resolution, runtime behavior, ABI, or bootstrap is claimed.

Visibility-method instance-variable assignment is **VERIFIED only** for the four measured direct method-body routes, seven preserved Complete controls, the 19-row 11 Complete / 8 Unsupported matrix, and 11 selected exact pin-AST pairs (110 nodes / 823 source bytes), alongside focused/full Crystal tests and the native fail-closed guard ([SDD](docs/METHOD_IVAR_ASSIGNMENT_SDD.md), [plan](docs/METHOD_IVAR_ASSIGNMENT_IMPLEMENTATION_PLAN.md), [evidence](.landmark/evidence/method-ivar-assignment-syntax.json)). Whole-source AST parity and arbitrary-wire authenticity remain open. This adds no field lookup, assignment evaluation, native lowering, runtime behavior, or bootstrap.

Generic types on nominal IVar parameters are **VERIFIED only** for nested positional Generic restrictions on direct receiver-free nominal `@ivar` parameters, exact parameter-owner/default guards, four normalized candidate/pin AST pairs (56 pin nodes / 66 candidate references / 328 source bytes), and the listed Crystal gates. The 18-row status capture is 4 Complete / 14 Unsupported; all seven selected production witnesses advanced past their Generic annotation and stopped at later Unsupported barriers. The five synthetic `Assign(InstanceVar, Var)` forms are reconstructed in the normalized pin projection, and the selected native consumer remains fail-closed. Projection successor checks, focused/guard, relevant/full suite, format, and fresh 57-source status gates passed ([SDD](docs/GENERIC_IVAR_PARAMETER_SDD.md), [plan](docs/GENERIC_IVAR_PARAMETER_IMPLEMENTATION_PLAN.md), [evidence](.landmark/evidence/generic-ivar-parameter-syntax.json)). This does not establish Generic type resolution or runtime behavior, arbitrary-wire authenticity, full-source AST parity, full Crystal/stdlib compatibility, or `S0 → S1 → S2 → S3` bootstrap.

Union and grouped type syntax is **VERIFIED only** within the measured four-owner matrix, exact parser/shape/ownership guards, projection, selector preservation, suite, and historical 57-source status comparison ([SDD](docs/UNION_TYPE_SYNTAX_SDD.md), [plan](docs/UNION_TYPE_SYNTAX_IMPLEMENTATION_PLAN.md), [evidence](.landmark/evidence/union-type-syntax.json)). Fourteen pin fixtures (133 nodes / 750 source bytes) support 16 fixture/alias projections; the 17th Complete wire is production-witness status only. The 38-row result is 17 Complete / 17 Unsupported / 4 Rejected. Result/property/stored-field/cast/receiver/private/default/Self widening, type checking, runtime, whole-source AST parity, and bootstrap remain outside.


The **historical parameterless** call-attached `do ... end` baseline is **VERIFIED only at its bounded method-body syntax, normalized projection, preservation, and fail-closed consumer scope** in the [block SDD](docs/CALL_ATTACHED_BLOCK_SDD.md) and [evidence packet](.landmark/evidence/call-attached-block-syntax.json). That earlier packet predates the separately verified block-parameter support in the [block-parameter SDD](docs/BLOCK_PARAMETER_SDD.md) and [evidence packet](.landmark/evidence/block-parameter-syntax.json). Its scope does not establish runtime capture/effects, curly blocks, native execution, or general block compatibility.

The direct childless implicit-call `do` form is **VERIFIED syntax-only** within the bounded parser and ownership checks in the [statement grammar SDD](docs/STATEMENT_GRAMMAR_COMPOSITION_SDD.md), [implementation plan](docs/STATEMENT_GRAMMAR_COMPOSITION_IMPLEMENTATION_PLAN.md), and [evidence packet](.landmark/evidence/direct-implicit-call-block-syntax.json). The admitted statement is an already classified unbound zero-argument `CallForm::Implicit` in a typed receiver-free nominal method body, including exact private/protected method wrappers; a bound `Var` is not promoted by block lookahead. At final pre-commit verification, FULL12 passed 1,264 examples on 81 dynamic specs and FORMAT13 passed the exact nine-path formatter on the same stable 2,400-input snapshot. The source-keyed `loop do` regression only requires parsing beyond the old `do` span `[1427,1429)` and allows a later tree-free `Unsupported` result. No new all105 capture or full-AST comparison was run after this parser change, so the matrix below is historical and requires refresh. This does not establish full Crystal syntax, AST parity, runtime behavior, native execution, or bootstrap.

Class-variable `+=`, `-=`, and `*=` in the exact receiver-call block statement slots are **VERIFIED only** for the bounded parser, owner validation, 13-fixture full-AST projection, 103-row SourceSpan preservation, public 43-row nominal CLI transition, native fail-closed guards, and suite at their recorded scope ([SDD](docs/CLASS_VARIABLE_CALL_BLOCK_SDD.md), [plan](docs/CLASS_VARIABLE_CALL_BLOCK_IMPLEMENTATION_PLAN.md), [evidence packet](.landmark/evidence/class-variable-call-block-syntax.json)). Its earlier 50-member capture had 493,493 bytes / 54 local edges / 7 external edges / 5 names; it is historical and is not the current closure. This does not establish whole-source AST parity, update semantics, native execution, or bootstrap.

Receiver-qualified instance-variable reads are **VERIFIED only at the bounded nominal method-body syntax, exact pinned AST projection, tree-shape/source-layout guards, focused/full spec, preservation, and fail-closed scalar-lowering scope** in the [receiver-read SDD](docs/RECEIVER_IVAR_READ_SDD.md), [plan](docs/RECEIVER_IVAR_READ_IMPLEMENTATION_PLAN.md), and [evidence packet](.landmark/evidence/receiver-ivar-read-syntax.json). Repeated reads and existing method suffixes after a read are admitted; this does not add field lookup, runtime access, or native lowering. The correlated adversary verdict is ROBUST within its reported attack scope; root separately authenticated source/record bindings and final gates. Full AST parity, whole-source compatibility, and S0–S3 remain open.
Postfix index reads are **VERIFIED only** for one nonempty `receiver[index]` or immediately safe `receiver[index]?` expression in the measured nominal-method corridor, exact 12 selected AST pairs (141 pin nodes / 226 candidate references), layout/selector guards, seven historical Generic IVar and CallWithBlock preservation pairs, focused 109 / full 781 examples, format, and direct native fail-closed behavior ([SDD](docs/POSTFIX_INDEX_READ_SDD.md), [plan](docs/POSTFIX_INDEX_READ_IMPLEMENTATION_PLAN.md), [evidence](.landmark/evidence/postfix-index-read-syntax.json)). Current 58-source status is 6 Complete / 51 Unsupported / 1 Rejected; whole-source AST parity, index semantics, runtime, and bootstrap remain open.

Indexed assignment is **VERIFIED only within its bounded syntax, owner, full-AST, preservation, native-refusal, and suite scope** ([SDD](docs/INDEXED_WRITE_SDD.md), [plan](docs/INDEXED_WRITE_IMPLEMENTATION_PLAN.md), [packet](.landmark/evidence/indexed-write-syntax.json)). The direct and one-call-block writes plus the complete 1,368-byte `RawByteRange` module match 164 Pin nodes; this is one selected whole-file parity result, not corpus-wide parity. Existing `[]`/`[]?` projection remains preserved. Index resolution, write semantics, runtime, full Crystal/stdlib compatibility, and `S0 → S1 → S2 → S3` remain open.

Same-line defaults are **VERIFIED only for the existing parenthesized nominal typed method and instance-variable parameter slots**, the captured NilLiteral expression path, exact projection of 21 captured pin ASTs, preservation, and exercised fail-closed consumers ([typed-default SDD](docs/TYPED_PARAMETER_DEFAULTS_SDD.md), [plan](docs/TYPED_PARAMETER_DEFAULTS_IMPLEMENTATION_PLAN.md), [evidence](.landmark/evidence/typed-parameter-defaults.json)). This adds syntax, not default evaluation or type checking; top-level typed scalar parameters and multiline compositions remain outside that historical packet's scope; the measured typed-header continuation slice is recorded separately ([SDD](docs/MULTILINE_TYPED_PARAMETER_SDD.md), [plan](docs/MULTILINE_TYPED_PARAMETER_IMPLEMENTATION_PLAN.md), [evidence](.landmark/evidence/multiline-typed-parameter-syntax.json)). The correlated adversary verdict is ROBUST within the fixture, projection, and validated-producer guard scope, with root-authenticated records. It does not establish arbitrary-wire authentication, whole-source compatibility, or bootstrap.

Same-line untyped parameters are **VERIFIED only** in parenthesized, receiver-free nominal method signatures, including required, defaulted, and mixed typed/untyped lists with exact projection and preserved syntax bindings ([SDD](docs/UNTYPED_METHOD_PARAMETER_SDD.md), [plan](docs/UNTYPED_METHOD_PARAMETER_IMPLEMENTATION_PLAN.md), [evidence](.landmark/evidence/untyped-method-parameters.json)). This is syntax support, not inference, default evaluation, type checking, or runtime behavior. Top-level, receiver-qualified, `@ivar`, external/keyword/splat, no-parentheses, and multiline parameter forms remain outside the slice.

Explicit-receiver `nil?` syntax is **VERIFIED only** for the admitted nominal method-expression receiver paths, measured dot trivia, and immediately adjacent empty parentheses. Twenty-four eligible full-AST fixtures (206 pin nodes) match; three pin-accepted out-of-slice contexts remain tree-free `Unsupported`. Bare `nil??` remains tree-free `Unsupported`. At the ternary boundary, adjacent `value.nil?? true : false` is an ordinary Call named `nil?` plus Ternary; spaced `value.nil? ? true : false` is NilPredicate plus Ternary ([NilPredicate SDD](docs/NIL_PREDICATE_SDD.md), [ternary packet](.landmark/evidence/ternary-expression-syntax.json)). This adds no Nil semantics, runtime, or bootstrap.

## Current frontier and return pointer

The current parser increment is the shared scalar-assignment entry, VERIFIED
within characterized preservation and selected AST-comparison scope. Migrated
`ParserRun` statement, `if`, `while`, and `case` paths use the common
`PlainAssignmentParser` production; the nominal-member local/CVar initializer
compatibility facade remains. Focused 10 and full 3,162 passed with zero
failures/errors/pending; Format-04 checked four paths unchanged. WholeAST-202
recorded 161 matches, 24 both-refused, 16 incomparable, one gap, and no AST
mismatch; all 202 prior row outcomes were preserved (controlled exit 1). Root
review was ROBUST within this scope. The prior 197-unit capture (64 Complete /
133 Unsupported) is historical after these parser inputs changed; no new
source-closure or S1/bootstrap result follows. Typed-array value composition
is now admitted only within the bounded scope in the
[common array-value SDD](docs/COMMON_ARRAY_VALUE_SDD.md). See also the
[scalar-entry SDD](docs/COMPOSITIONAL_GRAMMAR_SDD.md#shared-scalar-assignment-entry).

The common prefix-loop syntax and ownership slice is **VERIFIED within the measured parser, source-shape, transfer-owner, and refusal scope**. One shared parser backs the existing `while` hosts and admits the measured `until`, empty-body, nested-loop, and callback-contained forms while preserving the Proc reset guard. Format26 passed with no changed paths, Focus49 passed 817 examples, and Full04 passed 3,094 examples, all with zero failures/errors/pending. The fresh 149-row normalized whole-root comparison recorded 125 matches, 16 distinct refusals, seven incomparable roots, and one unsupported projection gap; its appended 27 rows contributed 18 matches, six refusals, and three gaps. The original 122 fixture bytes, manifest rows, Pin statuses, row outcomes, and mapped known shapes were preserved. The earlier v7 27-row policy result and the historical 122-row result remain historical; the latter's candidate-source certificate predates the receiver-op classification guard. Source-capture retry02 measured 192 units: 60 `Complete`, 132 `Unsupported`, 0 `Rejected`, preserving all 60 prior `Complete` units (including the 58-unit baseline). The census remains `Stable / Rejected / NotReady` because 132 units remain Unsupported. Retry01's compound-assignment classification regression in `compile_session.cr` is preserved as historical evidence and was recovered in retry02. `Until` still fails closed in scalar lowering; no runtime, general Crystal compatibility, or S0–S3 bootstrap is claimed. The next syntax frontier is the proposed common `def` SDD; no implementation is claimed there. See the [common prefix-loop SDD](docs/COMMON_PREFIX_LOOP_GRAMMAR_SDD.md).

Context-independent receiver shorthand and named-call grammar is **VERIFIED
within the measured parser, source-ownership, immutable-tree, and refusal scope**
([SDD](docs/COMPOSITIONAL_GRAMMAR_SDD.md#context-independent-receiver-shorthand-and-named-call-grammar)).
Parenthesized direct and receiver calls accept a final adjacent `&.` block after
positional or named prefixes; nested calls use the same grammar. Focus-10 passed
25 examples, the unfiltered suite passed 2,664 with zero failures/errors/pending,
and the exact 33-path format check passed. The direct capture is Stable / Rejected
/ NotReady at 188 units (46 Complete / 142 Unsupported). Six surviving files
advanced from Unsupported to Complete; one obsolete Unsupported validator was
removed separately, with no surviving regressions. Root review was ROBUST within
the tested boundaries. Historical failed REDs remain failures and are superseded
by the corrected focus and full gates, not counted as passes.

The public-tree binding limitation remains open. `::Configure` Proc context is
still Unsupported; native semantics, general Crystal compatibility, normalized
Pin AST parity and S0–S3 bootstrap remain open. Refresh this evidence after parser,
validator, source, fixture, launcher or pinned compiler changes. Common plain
assignment grammar is **VERIFIED within the measured syntax,
source-association, refusal, and regression scope**. Focus-08 passed 739
examples, Full-03 passed 2,739 with no failures, errors, or pending examples,
and Format-07 passed the exact 42-path check. Capture-05 is Stable / NotReady /
Rejected at 190 units (46 Complete / 144 Unsupported / 0 Rejected); no surviving
prior Complete unit regressed, and one prior Unsupported parser unit advanced. The
valid receiver-property setter remains tree-free Unsupported. Capture-04's
setter misclassification is retained as a failed historical gate, not a current
result. See the [assignment SDD](docs/COMMON_ASSIGNMENT_GRAMMAR_SDD.md) for
exact gate lineage and source-association limits. This slice adds no assignment
evaluation, native/wire support, full Crystal compatibility, or bootstrap
evidence.

Common Case expression grammar is **VERIFIED within the measured syntax,
local source-role, refusal, and regression scope**. Case uses the common atom
and statement sequence paths; local Case/When source checks and independent
MethodDef, class-variable, and loop-transfer guards remain. Full-03 passed
2,831 examples with zero failures/errors/pending, including the migrated
legacy checks and four Assign-value source-boundary regressions. Authentic
Case/scalar statement-list forgeries were RED before the single-expression
role guard and are now rejected; unchanged rebased and grouped controls pass.
The measured adversary verdict is ROBUST within that scope. Format-04 passed
35 paths. Capture-03 remains Stable / NotReady / Rejected at 190 units
(46 Complete / 144 Unsupported / 0 Rejected), without Complete regressions or
S1 evidence. Its original runner exited one on a stale cleanup path guard;
the immutable capture receipt and separate audited cleanup recovery are
retained. Full input audit: `85598572c862cbf87ebe869448609ba9a1f81625dd2f67881371c2c48b823ea1`.
See the [Case SDD](docs/COMMON_CASE_GRAMMAR_SDD.md) for command, lineage,
recovery evidence, decay trigger, and remaining token-coverage limits.

Common If/Unless grammar is **VERIFIED within measured syntax, source ownership,
refusal, and regression scope** at base HEAD `40a0e03` plus the audited feature
bytes. One prefix parser composes ordinary conditions and arm statement
sequences; three assignment-RHS parser/owner modules were retired. Source-linked
elsif/end checks, the single-expression Assign boundary, real transfer context,
and narrow Proc projection remain independent guards. Focus08 passed 650
examples, Format06 checked 34 paths, and unfiltered Full02 passed 2,924 examples
with zero failures/errors/pending. Full root audit:
`6f76d80eea8a707a7a6e6c0610067984952d1dc737775a5b18306d8b0447dc3d`.
Capture02 observed Stable / Rejected / NotReady: 189 units, 47 Complete and
142 Unsupported. All surviving prior Complete units were retained; only
`block_parameter_metadata.cr` advanced Unsupported to Complete. The roster
adds two helpers and retires three Unsupported modules. Capture root audit:
`e3b94b489265cf437cff2fae12457aeddb82d0a8bc71f7543faa239bb5938ea6`.
Owned runtime cleanup removed 2,180 files, including all 1,088 `.bc` and 1,088
`.o`; retained reports and receipts are unchanged. See the [conditional
SDD](docs/COMMON_IF_GRAMMAR_SDD.md) for exact DoD, falsifiers and lineage.
Root adversary review was ROBUST within the measured source/context guards;
the proposed `<<-` heredoc scanner witness cannot reach sealing because its
opener is Unsupported. Full literal compatibility is unproven. Next, build a
strict normalized-AST differential harness, then widen shared grammar using
actual capture frontiers. Parser, validator, fixture, profile, runner, or tool
changes decay dependent results and require the affected gate to be refreshed.
Semantics, native/wire support, full Crystal compatibility, and bootstrap remain
open; no S1 was produced.

Common nonempty array elements are **VERIFIED only within the parser,
source-ownership, immutable-tree adversary, and native/V4/V5 refusal scope**
([SDD](docs/COMPOSITIONAL_GRAMMAR_SDD.md#common-nonempty-array-elements)).
Focus-06 passed 225 examples and Full-02 passed 2,592 examples with zero
failures, errors, or pending; Format-04 passed the exact 26-path check. The full
gate used pinned Crystal 1.21.1 commit
`73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef`, binary SHA-256
`0fbbf5525be2735361d085caddab74fb4bf81d64f76eb99d9d137ff106dcb3b8`; the
exact command and run hashes are recorded in the SDD. Root review was
**ROBUST within this local syntax/source-provenance and refusal scope**. The
direct capture remains Stable / Rejected / NotReady at 186 units (38 Complete,
148 Unsupported). Relative to the prior 183-unit capture, only three modules
were added and all prior statuses stayed unchanged; this is not an existing
source-closure gain. The pinned raw probe used 24 fixtures and recorded 20 ASTs
and four syntax exceptions (receipt
`650e98a6717e2c4680a4f582884d2c2e93d0eeab1bd5300227bc23f5ce13351a`); this is
syntax classification, not normalized AST parity. Native output and frozen
wire projection remain refused for the new kind. The capture's five owned
runtime directories were removed after ownership/process/open-file checks:
2,294 files / 43,723,497 logical bytes, including 1,145 `.bc` and 1,145 `.o`
files. Evidence is tied to the recorded repository, fixtures, runner and
compiler bytes; changes to these inputs require the relevant gates and capture
to be rerun. This slice adds no allocation, element typing, runtime, general
Crystal compatibility, or S0–S3 bootstrap claim.

Common nonempty hash expressions are **VERIFIED within measured syntax,
source ownership, immutable-tree adversary and native/V4/V5 refusal scope**.
The focused gate passed 390 examples, Format-03 passed 33 exact Crystal paths,
and Full-02 passed 2,633 examples with zero failures/errors/pending. Root review
was ROBUST within this scope. The implementation appends
`NonemptyHashLiteral` with flat ordered key/value expression children; the
existing typed-empty `HashLiteral` ordinal and two-TYPE-child contract remain
unchanged. Capture-01 is Stable / Rejected / NotReady at 189 units (40 Complete
/ 149 Unsupported); three parser modules were added, but all 186 prior unit
statuses remain unchanged, so this is module discovery rather than an
existing-source closure gain. Native lowering and frozen V4/V5 consumers return
typed tree-free refusals. Hash semantics, native execution, normalized Pin AST
parity, general Crystal compatibility and S0–S3 bootstrap remain open. The
[Hash SDD](docs/COMPOSITIONAL_GRAMMAR_SDD.md#common-nonempty-hash-expressions)
records gate hashes, source-capture evidence and scope. The next frontier is
unified `&.` shorthand composition; its fresh Pin matrix is not yet measured,
and the 25 source-capture first diagnostics do not predict later barriers.

Ordinary tuple literal support is **VERIFIED within the bounded parser/source-owner, two selected Pin comparisons, tuple-selected projection, private V5 wire, and regression scope**. The focused parser/source-owner gate passed 12 examples; selected Pin parity passed for `pin_values` (31 nodes / 44 candidate refs) and the exact `LexerKeywords` source (68 / 71). Prefix, typed-hash, macro, and CRLF controls remain parser/ownership evidence rather than Pin parity. The refreshed 82-kind V5 map preserves the prior 81 kind ordinals and appends `TupleLiteral`; its loader reported one positive, 35 typed refusals, and zero unexpected outcomes. The current Parser plus unmodified `MemberSerializer` emitted a 19,397-byte artifact accepted by `publicwire.validate_artifact_bytes` with seven tuple rows and 44 nodes; wrong epoch and foreign child controls refused. That wire probe is scoped to `private_probe_only`, without `VerifiedView` or `CaptureRunner` provenance. Six final-commit-input Python gates passed after a one-byte EOF normalization whose AST with locations and compiled code are equal. The 153-spec Crystal 1.21.1 roster passed 1,868 examples on unchanged Crystal inputs. Root rehashed the 1,365-row final-commit manifest with zero mismatches. Tuple runtime/indexing/typing/lowering, broader Pin composition, whole-file compatibility, and S0–S3 bootstrap remain open. The evidence packet records both manifest identities and gate-specific source scope. See the [tuple SDD](docs/TUPLE_LITERAL_SDD.md) and [evidence packet](.landmark/evidence/tuple-literal.json).

The earlier receiver-free nominal `: self` slice and its original zero-parameter receiver coverage are documented as historical in [the prior SDD](docs/SELF_RESULT_TYPE_SDD.md); the parameterized receiver-method slice superseded that frontier. That slice passed focused (108 examples), native fail-closed, and full public (154 specs / 1,882 examples) gates; the -02 replay matched seven full ASTs (61 Pin nodes), rejected seven guard mutants, and root review was ROBUST within its bounded scope. Its 169-source inventory and `LexScanCandidate.token` barrier at `[10574,10575)` are historical. The current source frontier is the grouped receiver-shorthand corridor described below. This work establishes no Self semantics/native code generation, full-source compatibility, or S1 progress. See the [current SDD](docs/RECEIVER_SELF_RESULT_TYPE_SDD.md), [historical SDD](docs/SELF_RESULT_TYPE_SDD.md), [Pin projection verifier](</Volumes/Nata's Data/MLData/adamas-v2/receiver-self-result-type-projection-20261016-02/reports/verification.json>), and [artifact replay lineage](</Volumes/Nata's Data/MLData/adamas-v2/receiver-self-result-type-projection-20261016-02/reports/artifact-replay-lineage.json>).

Visibility-wrapped direct-self Case with inline arms is **VERIFIED only within its bounded parser, owner/source-span/selector, selected fixture-root projection, and regression scope**. Capture4 matched all 46 Pin nodes (11 `When`), accounted for all 74 candidate references, and passed 14 scoped refusals; the seven focused specs passed 57 examples and the refreshed V5 loader check passed. Separate runs passed the 14-step prefix, four profile comparisons (242 rows / 169 AST), the real Parser/MemberSerializer Range wire check, two-path formatting, and the same 152-spec suite (1,856 examples, zero failures/errors/pending) on the root-audited 1,573-row snapshot `bb6f7d5a…2ffa43cb`. The root review is **ROBUST within this bounded scope**. The extracted method fixture does not establish full-root parity for its original enclosing private module; at that historical measurement the next source issue was byte 4780, superseded for the current source by the tuple-literal frontier above. Case semantics, type checking, native lowering/runtime, general Crystal compatibility, and S0–S3 remain open. See the [SDD](docs/VISIBILITY_SELF_CASE_INLINE_SDD.md) and [evidence packet](.landmark/evidence/visibility-self-case-inline.json).

Method-statement If/elsif is **VERIFIED only** within the bounded parser/ownership, selected projection, strict-v4 transport, and native-refusal slice. Each nonterminal If links directly through child 2 to the next If, and genuine members share a final `end` independently authenticated from source. Five retained Pin comparisons passed: four chain cases and an ordinary lexical-lookalike control with zero chain facts. Assignment-in-elsif and Case-in-elsif remain candidate-only controls without Pin parity; the scalar lowerer refuses every sealed chain member. The [SDD](docs/METHOD_ELSIF_SDD.md), [implementation plan](docs/METHOD_ELSIF_IMPLEMENTATION_PLAN.md), and [evidence packet](.landmark/evidence/method-elsif.json) bind the claim. No chain runtime or whole-source compatibility is claimed.

The H7ba current-v4 source census, verified view, candidate capture, and strict replay are **VERIFIED only for historical clean committed HEAD `7ba9324d74a6599d4d6e240a63c83484e6bf9644`** under static source-profile v2. The literal local-require census found 128 members / 1,348,897 source bytes and 178 edges (159 local, 19 external), with no unresolved inputs, cycles, or unreachable members. Capture published 128 artifacts. Strict replay validated the expected publication/index and all member artifacts; parse statuses are `Complete` 21 / `Unsupported` 107 and projection statuses are `Complete` 21 / `NotAttempted` 107. Every operation retained a stable input snapshot and the same clean HEAD before/after. Publication `Complete` means transport publication only; it does not mean all members parsed or projected, and this chain establishes no whole-source Pin AST parity, semantics, typing, runtime, or bootstrap. The [H7ba corpus packet](.landmark/evidence/current-v4-corpus-7ba9324.json) indexes the source census, three operation receipts, and independent review. Earlier [H4fe](.landmark/evidence/current-v4-corpus-4fe1f31.json), [H9e62e](.landmark/evidence/current-v4-corpus-9e62e.json), and [d0313](.landmark/evidence/current-v4-corpus-d0313.json) packets preserve their named historical runs; the [Capture lifecycle packet](.landmark/evidence/current-v4-capture-directory-lifecycle.json) retains the earlier H10d7 pre-parse refusal and gate-owned directory fix. H7ba remains a historical snapshot; the fresh H391 census, view, capture, and replay are recorded below.

At H7ba, root independently rehashed all 128 live source/member artifacts and recomputed all 107 first issues: every row is parse `UnsupportedSyntax`, with zero projection failures. The seven unchanged Break/Next source witnesses’ movement to later first barriers was measured at H4fe and is preserved as historical context at H7ba; they remain `Unsupported`. H7ba does not claim fresh movement for these witnesses or whole-file parser completion. The unchanged Decimal UInt64 source stopped at `elsif` outside the SourceSpan control slice, `[2386,2391)` (line 62, column 9), whereas H4fe recorded `//` at `[1717,2746)`. This was a moved barrier, not a newly completed file. The root review was ROBUST only for static inventory, publication, strict replay, and source-keyed first-issue extraction. The fresh H391 current-v4 chain below supersedes H7ba only for its named HEAD and measured scope. Binary floor division is **VERIFIED within the bounded syntax, source-authenticated current-v4 validation, four selected Pin full-AST fixtures, and native fail-closed refusal**. Its precommit verification is tied to working-tree bytes based on HEAD `90d64cc3da71432a1ce2350475cc6db997e6cf50`: 22 focused and 1,519 full examples passed, the exact 18-path format gate passed, and four Pin trees matched 87 nodes / 103 candidate references. The H7ba matrix includes these bytes only in static inventory and does not extend the feature tests. Native `//` remains refused before execution; division semantics, general compatibility, and S1/bootstrap remain open ([SDD](docs/FLOOR_DIVISION_SDD.md), [plan](docs/FLOOR_DIVISION_IMPLEMENTATION_PLAN.md), [evidence](.landmark/evidence/floor-division-syntax.json)).

Static capacity v2 is **VERIFIED for one bound integration fixture and production-tool snapshot** ([SDD](docs/CURRENT_V4_STATIC_PROFILE_CAPACITY_SDD.md), [plan](docs/CURRENT_V4_STATIC_PROFILE_CAPACITY_IMPLEMENTATION_PLAN.md), [evidence](.landmark/evidence/current-v4-static-profile-capacity.json)). Historically both the static source-profile and current-v4 capture roster caps were 128; v1 remains 128, while source-profile v2 and the current-v4 capture roster now allow 256. Starting from the authenticated 127-member graph, the fixture reaches 128, 129, 256, and 257 members by extending the unbound tracked parser-port entry file with literal requires to tiny tracked leaves. The matrix accepts v1/128, rejects v1/129, accepts v2/129 and v2/256, then rejects v2/257. Actual Crystal CaptureRunner runs at 128/v1, 129/v2, and 256/v2 each passed strict replay over every artifact; the 256-member run contains 257 files including its index. The run preserved the 25 schema-bound source bytes and v1-v3 map bytes. The tested checkout itself remained at 127 closure members at HEAD `1ff9a4804d0d430e7e1f1cc3ae2b7afb2c6464dd`; this fixture does not claim a 256-member current corpus, additional parser capability, or S1 completion. All other source-size, aggregate-size, edge, view/index, artifact/run, output, census, and child-time limits remain unchanged. The v2 census-input allowance of 320 is separate from the 256-member closure bound.

The capacity proof is state-bound to the frozen source baseline and the exact production-tool hashes in its packet. Changes to any bound source, schema map, tool, or pinned Crystal/toolchain bytes decay the result and require a fresh run. The fixture's `Complete` parse rows come from generated comment-only leaves; they are empty-input syntax observations, not parser-compatibility evidence. The broader Crystal → S1 → S2 → S3 goal remains open.

The Proc-literal frontier is **VERIFIED in separate bounded scopes**. Historical evidence covers typed same-line bodies, the named `ParenthesizedDirect` callback route, one selected Pin observation, and one single-expression graph-v4 artifact accepted by the strict reader. The current parser admits empty and ordered braced bodies with source-authenticated binding/capture checks, a direct typed Proc statement in ordinary module/class/struct bodies, and one brace `CallWithBlock` only as a complete Proc-body expression or complete plain-local-assignment RHS. The brace-call-block extension passed the 25-path format gate plus a one-path supplemental check, focused (13 specs / 213 examples), and full (169 specs / 2,136 examples) gates; root's adversary review was ROBUST within this bounded parser/binding/owner scope. The balanced line-comment rebind falsifier exposed and closed a child/brace-boundary gap in the earlier ordered-body slice. Current bodies are not covered by the historical serializer or Pin observation. At the brace-call-block checkpoint (historical), the product CLI had passed the `options.pinned_profile.try` brace and stopped at the Begin/rescue assignment RHS; the current Proc Begin/rescue result is recorded below. Native Proc execution, type semantics, full Crystal compatibility, and S1/bootstrap remain open. See the [Proc syntax SDD](docs/PROC_LITERAL_SDD.md), [brace-call-block SDD](docs/PROC_BODY_CALL_BLOCK_SDD.md), and [evidence packet](.landmark/evidence/proc-literal-syntax.json).

The Proc-owned Begin/rescue assignment-RHS slice is **VERIFIED only within its bounded parser, exact owner/source, ordered binding, and typed-refusal scope**. It admits `BeginRescue` only as the complete RHS of a direct Proc-body plain-local assignment; the exact protected named call and rescue arms are source-authenticated, rescue binders follow the measured arm order, and legacy method/callback Return-only ownership remains enforced. The pinned format+focused gate passed 13 specs / 229 examples; the full suite passed 170 specs / 2,148 examples, with zero failures, errors, or pending; root audited 544 repository and 7 tool inputs unchanged. The actual product CLI now passes the former Begin/rescue refusal only at parser scope, then returns `ParseFailure` (`source suffix is outside the parser slice`) over `[941,1465)`, beginning at the numeric literal in the `max_file_bytes` argument inside `CompileSessionBudget.new`. The generic diagnostic does not localize the next grammar cause; native compilation was not reached and no output was produced. This is not type/runtime, native, wire, whole-source compatibility, or S1/bootstrap evidence. See the [Begin/rescue Proc SDD](docs/PROC_BODY_BEGIN_RESCUE_SDD.md).

Historically, the focused four-spec run passed 28 examples; the full public suite passed 105 specs / 1,449 examples; the exact format roster passed 20 paths. Pin 1.21.1 captured one selected fixture as a 48-node `Crystal::ModuleDef` AST with three ProcLiteral nodes. The selected serializer probe emitted 25,053 bytes, and reader03 accepted it with 29 bounded controls. The reader’s synthetic member identity is transport-only.

No Proc type checking, runtime/native execution, candidate AST equality, all-member Pin parity, full-source parity, full Crystal compatibility, LSP/performance, or S1/bootstrap result is established. The broader Crystal → S1 → S2 → S3 goal remains open.

Historical source-census sequence: d0313 (126 members), H9e62e (127), H4fe (128), H7ba (128), then H391 (130); each packet remains evidence for its named HEAD. At clean HEAD `391d0eeb1fd1616bbf941613802672acebbbf952`, the H391 chain passed its static v2 census, verified view, full candidate capture, strict replay, and offline source-keyed review. It recorded 130 members / 1,397,397 bytes / 182 edges (161 local, 21 external), with 130 artifacts published and 22 `Complete` / 108 `Unsupported` parses, plus 22 `Complete` / 108 `NotAttempted` projections. H391 is a historical inventory/publication/status snapshot, not Pin AST parity, semantics, runtime, full compatibility, or bootstrap. Its packet and then-recorded comparisons remain available in the [H391 corpus packet](.landmark/evidence/current-v4-corpus-391d0ee.json); the latest measured source snapshot is described separately below. No S1 stage or receipt exists; the genuine `S0 → S1 → S2 → S3` goal remains open.

At historical source HEAD `a1ebed912d7483f1dfe771e0ffd220c641617581`, root accepted the current-v4 census, view, capture, strict replay, and offline review as **ROBUST within inventory, publication, replay-status, and source-comparison scope**. The static census contains 134 members / 1,437,275 source bytes / 187 edges (165 local, 22 external); all 134 artifacts were published, with 21 `Complete` / 113 `Unsupported` parses and 21 `Complete` / 113 `NotAttempted` projections. Root rehashed every live member against the manifest and confirmed the exact named HEAD and stable operation inputs. Against H391, the 123 shared exact path+byte-count+SHA keys show no parse/projection transitions (20 Complete/Complete and 103 Unsupported/NotAttempted). The H391-only seven keys split 2 Complete/Complete and 5 Unsupported/NotAttempted; the current-only eleven split 1 and 10 (seven changed path versions and four new paths). Thus the aggregate 22/108 to 21/113 change comes from changed/new cohorts; no unchanged key lost Complete. The changed `syntax_tree.cr` comma issue is an Unsupported changed-source observation, not evidence of a global or semantic regression. The unchanged `decimal_int64_literal.cr` key remains Unsupported/NotAttempted while its first issue moved from `{` `[1892,1893)` (line 45, column 114) to assignment-RHS `if` `[2484,2486)` (line 60, column 15); the `syntax_tree.cr` comma at `[631,632)` is changed-source evolution. A separate comparison with the PrefixNot raw manifest at HEAD `0113bf4c349ad919824adbec0938030d1280873a` found 11 added / 23 changed / 0 removed source paths, +170,073 source bytes, and edge-count deltas of +11 local / +3 external. Its serialized-row Counter has 8 shared, 165 PrefixNot-only, and 179 current-only rows; those rows include source line/order and do not establish logical-edge identity. Source-key counts are 23 PrefixNot-only and 34 current-only. The bounded DecimalInt64 assignment-RHS prefix-If slice was implemented and verified later; that result is recorded separately and does not refresh this historical census or change the whole-file DecimalInt64 Unsupported/NotAttempted status. The preceding receiver-brace feature’s three selected Pin pairs and its 1,569-example full Adamas v2 repository spec roster under pinned Crystal 1.21.1 (`/Users/sergey/Projects/Adamas/adamas_v2/.cache/oracle/crystal-73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/source/.build/crystal spec`, cwd `/Users/sergey/Projects/Adamas/adamas_v2`; tested feature worktree based on committed HEAD `ac9ec98bce5c814591c80ec25453dae79f907ea6`; input snapshot SHA-256 `8620a951f24ebc1018a9e36a98deb1ad815ade2d16285c915f602ed5a5a9dbfd`) support that syntax slice only, not this census; this is not the upstream Crystal/stdlib suite. See the [current corpus packet](.landmark/evidence/current-v4-corpus-a1ebed9.json) and its root-acceptance summary; documentation-only descendants may retain the named snapshot but do not refresh it to a later source HEAD. This census does not establish whole-source Pin AST parity, all-source parser support, semantics, native/runtime, full Crystal/stdlib closure, or S1/bootstrap.

At named clean committed source HEAD `64d17bd14aab3f53bb0694330b6eb09913e9d9e4`, a fresh bounded current-v4 census recorded 137 source members / 1,503,791 bytes / 192 edges (168 local, 24 external), followed by verified view, full 137-artifact capture, strict replay, and source-keyed comparison. Replay recorded 22 `Complete` / 115 `Unsupported` parses and 22 `Complete` / 115 `NotAttempted` projections. Root verified the bound source and operation hashes, stable inputs, and every captured member. Comparing exact `(path, byte count, SHA-256)` keys, current H64 shares 127 keys with historical A1 and 119 with historical H391; parse and projection transitions were tracked separately. Only the unchanged 2,961-byte `decimal_int64_literal.cr` key (`d7ca04516315aa4537ccec13c064dc13d00662cfa6dd6875c0c7571bf6baeb88`) advances: H391 first stopped at `{` `[1892,1893)`, A1 at `if` `[2484,2486)`, and H64 is `Complete` / `Complete` with no first stop. This is a whole-file parser/projection status observation, not Pin AST parity. The H64 census is an independent source snapshot; later native-spec or documentation commits do not retag it. H391 and A1 remain historical named baselines. This evidence does not establish whole-source Pin AST parity, all-source parser support, semantics, runtime, full Crystal/stdlib compatibility, or S1/bootstrap. See the [H64 corpus packet](.landmark/evidence/current-v4-corpus-64d17bd.json).

**Bounded assignment-RHS prefix `if` value — VERIFIED within the measured syntax and gate scope.** A complete explicit-else prefix `if` is admitted as the whole RHS of a simple local assignment only in the authenticated direct-self nominal `ClassDef`/`ModuleDef` `MethodBody` route; whole-arm nested If is supported. Historical root and typed-`FunctionDef` generic compatibility remains separate and receives no feature membership. C03 matched two retained full-AST Pin pairs (33 Pin nodes / 46 candidate references), exercised strict-v4 omission/retagging and selector refusal, preserved three wire-only controls, passed old-elsif comparison across five Pin fixtures, and passed the dynamically enumerated 124-spec Adamas v2 suite (1,593 examples; 0 failures, errors, or pending). Root raw-audited all five streams and the stable 3,191-input snapshot (canonical SHA-256 `39e618a6019f7b797336a68da4bec3a3ad62632fe8e95e5b9c913f9ce1da831e`) as **ROBUST within this bounded scope**. The documentation-only closure followed that run. Mixed assignment-plus-elsif remains wire-only; the two Pin fixtures are the only new Pin pairs. Canonical candidate `Var` uses exact local name and whole span with absent/null `name_span`; this is distinct from Call/Def authored name-span fields. C03 did not refresh a whole-source census or admit the entire DecimalInt64 file; the later H64 census separately records `decimal_int64_literal.cr` as `Complete` / `Complete` without Pin AST parity. C03 establishes no HIR/native/runtime behavior, S1, or bootstrap sufficiency. See [SDD](docs/ASSIGNMENT_RHS_IF_SDD.md), [plan](docs/ASSIGNMENT_RHS_IF_IMPLEMENTATION_PLAN.md), and [evidence](.landmark/evidence/assignment-rhs-if-syntax.json).

A separate owner-static native packet records one debug LLVM execution of a direct-self nominal method: the `true` arm returns 11, the `false` arm returns 40, and the Int32-zero arm returns 2; expected stdout is `VALUE 53` followed by LF. The permanent focused spec run had 27 examples, 0 failures/errors/pending, and the one-file formatting gate passed. This does not establish DecimalInt64/Int64 native execution, broader native semantics, whole-language runtime, full compatibility, S1/bootstrap, or refresh the H64 census; see [native runtime evidence](.landmark/evidence/assignment-rhs-if-native-runtime.json).

Parenthesized identifier-key named-call arguments are **VERIFIED within the bounded source syntax, ownership, final-v5 wire-domain, and refusal scope** in the [source-syntax packet](.landmark/evidence/named-call-arguments-source-syntax.json). The admitted parser route is `ExpressionParser`'s parenthesized direct/receiver calls in receiver-free nominal method bodies, including nested calls through those expression slots; independent byte-derived ownership requires source order, exact spans, unique keys, and a final named suffix. Root direct calls and `TopLevelPathReceiverCallParser` remain deferred. Native lowering refuses named calls before positional lowering. The focused Crystal gate passed 41 examples, the exact 17-path check-only format gate passed, and the dynamically enumerated public suite passed 129 specs / 1,619 examples with zero failures, errors, or pending. Those Crystal gates ran against stable inputs based on HEAD `86d52a97c813d6b60787b5a676ab69bd2622c0dd`; the full run bound 3,006 inputs / 100,924,504 bytes. A later root byte-equivalence audit matched all 394 current `src`/`spec` Crystal files to that full-gate snapshot. The audit covers Crystal source only; Python projection and schema-map gates have separate epochs. Root's adversary review was **ROBUST within the declared parser ownership, fail-closed native/domain, and synthetic wire-falsifier scope**.

The final v5 syntax-node domain appends `NamedArgument` after the frozen 75-kind v4 domain. The source-byte wire guard and final-v5 loader passed their bounded controls. The portable seven-file fixture package is recorded by manifest SHA-256 `88f7408a867e1b7607f3056f2cbaa80167c14733f8bf0fba035af7c0a326f731`; the active/legacy selector-route checker passed at HEAD `67c92418b5df80e0296eaa3a9b1d2d0392e8f692`, and its portable relocation/tamper gate refused a one-byte whitespace change to a fixed-digest artifact. Root-audited execution-11 matched complete source-byte-authenticated direct/receiver fixture roots against immutable Pin roots (13/13 and 17/17 objects). The artifacts were emitted by the actual Parser and MemberSerializer under held fixture transport identities; they were not produced by a VerifiedView or CaptureRunner. Projection equality covers only these exact held layouts; receiver trivia beyond the exact-dot mapping remains outside the verified subset and needs a future falsifier. The historical current-v5 census/view used runner package version 4 with the CURRENT V5 schema route (not candidate-schema v4), based on the same committed HEAD: 141 members / 1,562,290 source bytes / 199 edges. The v4 receipt status `CAPTURED_PENDING_PIN_COMPARISON` applies only to its captured member-97 candidate; at that capture epoch it did not classify all 141 members. The historical 141-member whole-roster current-v5 census/capture at HEAD `1bf1b5756c856e49a1f6de9eeb2bb924284879db` published and classified all 141 rows: 22 parse/projection Complete and 119 Unsupported/NotAttempted. Its 1,562,417 source bytes and status boundary are recorded in the [current-v5 corpus packet](.landmark/evidence/current-v5-corpus-1bf1b57.json); this does not establish all-member Pin parity, since the 119 unsupported sources have no complete parse tree to compare. Separately, nominal-control package v3 compared that v4-produced member-97 candidate (`nominal_index.cr`) with a fresh 66-object Pin root (`Equal`; 81 candidate references, 1,455 consumed source roles, zero unconsumed roles). Receipt: `/private/tmp/adamas-v2-nominal-pin-control-20261011-03/execution-03/result.json`, SHA-256 `972b95440b4b46302d5bc2e92c96df8f2ae80984051400b571a649be64c8af37`; 4,304 input bindings / 178,146,994 bytes. The physical before/after-files snapshot SHA-256 is `213a397b82e5049b448b0c51a376ed9b1f88490a7644b3f05c90294190616e2c`; the canonical prepared-payload SHA-256 is `1e1f410986135ba8b538323d53c1d9e2598fa2c7ff17c7375691485f90704aa9`. This verifies the bounded commit-2 projection/authority DoD only. A full-roster Pin comparison is a separate later gate; whole-roster parity, runtime binding, full Crystal/stdlib compatibility, native named-call execution, and S1/bootstrap remain open. See the [projection evidence packet](.landmark/evidence/named-call-arguments-projection.json).

At the same historical source-production HEAD, the whole-roster run index published `decimal_uint64_literal.cr` as member 6, with candidate parse/projection Complete. A separate probe at tooling HEAD `c2ac9a66b9414a7930d55049a16857d89244b44f` emitted a fresh 280-object Pin root for the same source bytes, but active V5 normalization returned `Unsupported` / `ConstructorMappingNotImplemented` for `EnumDef`, with no candidate tree; comparison was **NotAttempted**. This is a mapper-frontier refusal, not member-6 parity or current-after-later-edits corpus coverage. The source and tooling epochs, authenticated artifacts, and root audit are recorded in the [member-6 probe packet](.landmark/evidence/named-call-member6-pin-probe.json).

At HEAD `a6fa092c5febe7aa6c9ee374cd8173bc148426a9`, the public EnumDef integration gate passed for the authenticated selected component in `decimal_uint64_literal.cr`. It matched the full-graph EnumDef subtree to the pinned Crystal 1.21.1 subtree and exercised source profile/owner, Arg-member/end-location, and exact node-owned role-count controls. The root post-audit verified all 5,169 prepared/before/after physical rows (1,723 bindings per snapshot; 59,488,529 bytes; canonical SHA-256 `e11905549cddfc45cf64c55a73afbd7b1083912df47d868e980f64ccafbd9130`) and the raw result/receipts; verdict **ROBUST within this selected-component scope**. The earlier member-6 `Unsupported` / `NotAttempted` result remains historical. Full-member normalization, whole-Enum omission, Enum semantics/lowering/runtime, general compatibility, and S1/bootstrap remain open ([SDD](docs/ENUM_DEF_PIN_NORMALIZATION_SDD.md), [evidence](.landmark/evidence/enum-def-pin-normalization.json)). The selected two-fixture TypeAlias mapping now has its own bounded Pin-projection record; broader Alias coverage remains open.

At tested source state based on HEAD `9377730246908376880fceaed66859fd7c299a81`, the selected TypeAlias mapper changes in `type_mapping.py` and `constructor_mapping.py` matched both captured full ModuleDef members and Alias components to Crystal 1.21.1 Pin ASTs, with complete role accounting. The seven-child Python gate passed; root independently re-read 2,982 bindings across 2,808 files (75,858,557 bytes), checked raw receipts and process/cache cleanup, and confirmed prepared/before/after snapshots were byte-equal. The verdict is **ROBUST within these two fixtures and their declared owner, source, wire, and helper-only falsifier profile**. General Alias mapping, broader Pin parity, runtime semantics, full Crystal compatibility, and S1/bootstrap remain open. The escaped-Char prerequisite is now verified within its bounded syntax scope. The post-Char Begin/Rescue probe below did not establish its controls; the selected Alias epoch checks do not establish broader Alias parity. The active S0→S1→S2→S3 goal remains open. See the [Alias Pin-projection SDD](docs/TYPE_ALIAS_PIN_PROJECTION_SDD.md) and [evidence packet](.landmark/evidence/type-alias-pin-projection.json).

Named calls in attached block bodies are **VERIFIED within the measured syntax, source-ownership refusal, and regression scope**. The final gate passed 39 focused examples and 1,713 examples across 141 specs; five current-map candidate/Pin captured pairs passed the wire/source guard, and 28 generic-valid source/owner mutations were refused. This is not a current-map full candidate-to-Pin equality claim. The selected 14-role comparison is historical to its earlier source/map epoch. Native/runtime behavior, general Crystal compatibility, and S0-S3 remain open. See the [SDD](docs/ATTACHED_BLOCK_NAMED_CALL_SDD.md) and [evidence packet](.landmark/evidence/attached-block-named-call-syntax.json).

Begin/Rescue bounded syntax, source ownership, and V5 transport are **VERIFIED within the recorded scope** for the frozen source roster, successor map, fixtures, and checks. The parser admits the direct receiver-free method-body route and exact assignment-RHS route inside its measured receiver-call block owner. The source validator inventories every real lexical `begin`, verifies exact family tags and spans in both directions, and refuses unsupported owners or malformed family trees. The ordinary CaptureRunner test runs all four frozen fixture members with no member-order override, checks a Complete index, four Published artifacts, exact identity/digest/tree/span bindings, and the positive/control family distributions. The companion identity guard test refuses predecessor, all-zero, and all-f identities before output emission. Its VerifiedView is helper-built from fixture-local synthetic inputs; these tests do not establish `prepare_verified_view.py` or production-census provenance. Final gate -04 passed all 14 steps, 60 focused examples, and the full 143-spec / 1,732-example roster with zero failures/errors/pending. Root independently audited the 14 receipts, streams, argv/cwd/timeouts, process cleanup, source snapshot, roster, and map, and returned ROBUST for this bounded claim. The 128 KiB coverage audit is separate from the unchanged 64 KiB captured-member source limit. This does not claim Pin AST equality, exception runtime behavior, native lowering, full production-file support, or S1/bootstrap. See the [SDD](docs/BEGIN_RESCUE_EXPRESSION_SDD.md), [plan](docs/BEGIN_RESCUE_EXPRESSION_IMPLEMENTATION_PLAN.md), and [evidence packet](.landmark/evidence/begin-rescue-bounded-syntax-v5.json). The older direct-wire decoder guard remains historical: it was VERIFIED only for refusal of caller-added BeginRescue, RescueArm, and RescueTypeList with the held TypeAlias positive and declared Alias regressions; its root verdict was ROBUST only within that direct-wire scope. At clean HEAD `8aeffc9837959e6cb9c486e9de905e0955b6e4c1`, an earlier unchanged-fixture probe classified controls as `CONTROLS_NOT_ESTABLISHED`; the later attached-block named-call diagnostic established both controls as Complete and both positives as tree-free Unsupported at Begin spans `[661,666)` and `[1215,1220)` (4 examples, 2 failures, 0 errors/pending). That was a parser RED, not Begin support. See also the historical [wire-guard SDD](docs/BEGIN_RESCUE_WIRE_GUARD_SDD.md), [wire evidence](.landmark/evidence/begin-rescue-wire-guard.json), [named-call/RED snapshot](.landmark/evidence/attached-block-named-call-syntax.json), and [post-shift evidence](.landmark/evidence/begin-rescue-source-frontier-post-shift.json).

**Begin/Rescue module and postmodule corpus — VERIFIED within separate historical bounded scopes.** Gate -12 passed its 14 module steps (73 focused examples; 143 specs / 1,732 examples); the parser was 64,237 bytes under the 65,536-byte cap and its then-current V5 map was 80 kinds / 62 bindings. These are module-epoch counts, not RangeLiteral verification. Separately, the root-audited V5 full-roster capture at clean source HEAD `ff13f85354dfb3f990e9619b1a871ebf50ae0e8c` published 150 artifacts: 22 parse/projection Complete and 128 Unsupported/NotAttempted. Both official child receipts passed and root returned `ROBUST_WITHIN_DECLARED_SCOPE`; the outer adapter exit 2 remains failed. The 141-member packet is historical. The separate four-fixture scalar/range probe is the historical pre-implementation frontier observation. The product self-source probe is census-03-bound; the capture is census-04-bound. That historical CLI probe predates the explicit product-CLI profile wiring verified separately below; recursive source closure remains open. See [module evidence](.landmark/evidence/begin-rescue-body-module-v5.json) and [postmodule packet](.landmark/evidence/postmodule-self-source-corpus-v5.json).

**Exclusive variable-bounded index-read syntax — VERIFIED within bounded syntax, source-ownership, represented-transport, and regression scope.** At precommit HEAD `8a9f1d82ba01b98fca504756906f367f411d0920`, final06 passed focused 142/0/0/0, exact format across 26 changed Crystal paths, and all 144 dynamic specs / 1,762/0/0/0. Root audited 17/17 children, outer RUN exit 0, and unchanged prepared/before/after inputs (`ROBUST_WITHIN_BOUNDED_RANGE_AND_REGRESSION_SCOPE`). Earlier final01–05 failures remain separately indexed. This proves only the bounded ordinary Var-receiver exclusive index-read syntax and represented V5 transport; it establishes no general Range semantics, native/runtime lowering, source-omission detection, RangeLiteral Pin parity, full-source support, or any S1 capability. Candidate-17 consumption in the bounded programmatic CompileSession pinned-require path is verified below. The broader bootstrap goal remains open; the paired dirty-source observation below is not a corpus refresh, and no whole-own-compiler coverage claim is admitted. See [SDD](docs/EXCLUSIVE_INDEX_RANGE_SDD.md), [plan](docs/EXCLUSIVE_INDEX_RANGE_IMPLEMENTATION_PLAN.md), and [range packet](.landmark/evidence/exclusive-index-range-syntax.json).

**Historical two-file full-parser observation (not OpAssign support).** Compared with the historical core-root capture first issue at `+=` `[3415,11744)`, a paired full-file probe at dirty worktree bytes based on HEAD `e73064dbec1b2ee4a9256f120448b6233ec26f4d` reports the public parser first stopping at `return` inside `while` (`[3540,3546)`). The direct-assignment control stops at the corresponding `return` (`[3556,3562)`); the original third `+=` at `[3588,3590)` is after that refusal. Pinned Crystal 1.21.1 accepts both complete `ModuleDef` files (three versus zero OpAssign nodes), so this pair does not isolate OpAssign. This is an observation, not OpAssign support or a corpus/full-source result; the next discriminator must separate OpAssign from the shared Return-in-while barrier. See the [source](src/adamas_v2/frontend/lex_scan_candidate.cr) and [probe packet](.landmark/evidence/lex-scan-real-file-parser-discriminator.json).

Candidate-17 pinned Crystal candidate expansion is **VERIFIED only** at precommit HEAD `b433f729fa8da3a9b26606307b7459b09c7eec32` for pure ordered expansion of non-wildcard bare literals, caller-supplied inventory-state resolution, and first-present target-root ordering. Gate -02 passed the exact three-file format check, 17 focused examples, and all 145 dynamic spec files / 1,779 examples with zero failures, errors, or pending; prepared/before/after inputs matched, and root review was ROBUST within the declared scope. The helper itself performs no filesystem access, authority decoding, source capture, or CompileSession resolution; its bounded programmatic consumer is separately verified below. No standard-library source closure, parser semantics, native/runtime support, full-source compatibility, or S1 capability is established. See [SDD](docs/PINNED_CRYSTAL_CANDIDATE_EXPANSION_SDD.md) and [evidence](.landmark/evidence/pinned-crystal-candidate-expansion.json).

**Programmatic pinned Crystal bare-require consumer — VERIFIED within one lock-bound profile and bounded discovery/capture/readiness scope.** At the tested dirty worktree state based on HEAD `417782c659d60f9d972504e9c55b6753c78160eb`, the environment and consumer focus gates passed (12 and 58 examples), root separately passed the pinned formatter on 16 changed/new Crystal paths, and the root-audited dynamic suite passed 146 specs / 1,799 examples with zero failures, errors, or pending. The positive selects and captures the exact 2,647-byte Crystal 1.21.1 `sync/mutex.cr` source; shared origins/budgets and the semantic/native readiness firewall are covered. Root returned ROBUST within that scope after checking all 1,215 source/spec bindings and unchanged before/after inputs. This entry records a programmatic CompileSession consumer; the separate explicit product-CLI profile discovery result is stated immediately below. It does not establish pinned-body semantics/native execution, atomic no-follow filesystem behavior, recursive stdlib closure, full Crystal support, or S1. The historical ff13 150-member corpus counts are not current coverage, and the 1,799 regression examples are not a language-coverage denominator. The broader S0→S1→S2→S3 goal remains active. Next signal: a fresh own-source parse/frontier measurement; no whole-own-compiler coverage claim is admitted. See the [consumer SDD](docs/PINNED_STDLIB_REQUIRE_CONSUMER_SDD.md) and [evidence](.landmark/evidence/pinned-stdlib-require-consumer.json).

**Pinned Crystal product-CLI profile discovery — VERIFIED within the explicit three-path tuple, product-locked target, refusal/no-fallback boundary, and actual-binary scope.** At tested dirty source bytes based on HEAD 4ac0715f8f4657ccb2f0d2e2764941d7d70dc2e5, the 58-example focus, exact five-path Crystal format check, 147-spec / 1,806-example dynamic suite, and actual product-binary matrix passed. Default local compilation and a valid-but-unused profile both produced silent successful native programs. Missing and malformed authority, partial tuple, wrong profile target, and selected sync/mutex produced no executable; selected source was diagnosed at its absolute pinned path/range as ParseFailure rather than UnknownExternalDependency. The gate reused the hash-bound product binary after a prior build; its successful product children used a scoped exact-PATH adapter, so no universal PATH/compiler-delegation claim follows. Root audited the raw streams and stable input snapshots and returned ROBUST within this scope. This is explicit source discovery only: profile presence adds no readiness, actual pinned participation remains NotReady and outside native compilation, authority inventory completeness remains pending independent review, and no pinned-body semantics, recursive closure, whole-own-compiler coverage, full Crystal compatibility, or S1 is established. The 4,452-row / 20-external-row gate snapshot (3,935 files) was stable before/after; the evidence packet records five exact code/spec hashes, baseline RED separately from new behavior, raw gate receipts, the null convenience-field limitation, and refresh triggers. See the [CLI discovery SDD](docs/PINNED_CRYSTAL_CLI_DISCOVERY_SDD.md) and [evidence packet](.landmark/evidence/pinned-crystal-cli-discovery.json).

Binary left-shift operator-call syntax is **VERIFIED within the measured syntax, source-owned current-V5 wire guard, native refusal, and Adamas v2 regression scope**. The 14-step gate passed, including 43 focused examples, 8 tree-validation examples, 2 unchanged source-replay examples, and 1,692 examples across 139 Adamas v2 spec files under pinned Crystal 1.21.1. Pin-only observations establish the selected precedence and grouping forms; three selected class-method graphs compare equal. A generic-valid two-token pruning attack is refused by the source-owner guard. This does not establish shift runtime, general grammar or semantics, whole-source Pin parity, full Crystal compatibility, or S0-S3 bootstrap. The unchanged-fixture Begin diagnostic above remains historical; the current return pointer is the bounded Begin/Rescue syntax and transport result in [the evidence packet](.landmark/evidence/begin-rescue-bounded-syntax-v5.json). See [SDD](docs/LEFT_SHIFT_CALL_SYNTAX_SDD.md) and [evidence](.landmark/evidence/binary-left-shift-syntax.json).

The escaped character-literal slice is **VERIFIED only** for eleven ordinary escapes, exact decoded-value and quote-inclusive source-span checks, six tested malformed forms, selected source-index consumers, current-V5 checks, and the integrated Adamas v2 regression roster. The focused gate passed 42 examples, the seven-child Python gate passed, and the 135-spec Adamas v2 suite under pinned Crystal passed 1,670 examples with zero failures, errors, or pending examples. Escaped-Char Pin parity, Unicode character escapes, Char typing/runtime/native semantics, general Crystal compatibility, and S0-S3 remain open. The older post-Char Begin probe stopped before Begin on `components << path_value`; binary shift syntax has since cleared that measured prerequisite. The unchanged-fixture Begin diagnostic remains historical; the current return pointer is the bounded Begin/Rescue syntax and transport result in [the evidence packet](.landmark/evidence/begin-rescue-bounded-syntax-v5.json). See [source-frontier evidence](.landmark/evidence/attached-block-named-call-syntax.json), [historical post-Char evidence](.landmark/evidence/begin-rescue-source-frontier-post-char.json), [escaped-character SDD](docs/ESCAPED_CHAR_SDD.md), and [escaped-character evidence packet](.landmark/evidence/escaped-char-literal-syntax.json).

The paired loop-transfer source-index correction recognizes the bounded same-line modifier predecessors `break`, `next`, `true`, `false`, `nil`, and source-index-only `self`, while preserving parser refusal for `self`. Its child checks and refreshed direct/receiver epoch-2 fixture roots passed within their declared scope. The Green2 aggregate result remains **FAIL**: the runner's stdout-line expectation was stale, although all five child processes passed. That fixture/map epoch did not classify or compare the full roster. The separate 141-member census is a historical publication/status epoch; the distinct 150-member postmodule capture is recorded in [its packet](.landmark/evidence/postmodule-self-source-corpus-v5.json). Runtime named-call behavior and S1/bootstrap remain open. See the [loop-transfer source-index packet](.landmark/evidence/named-call-loop-transfer-source-index.json).

The separate [Pin-oracle packet](.landmark/evidence/named-call-arguments-oracle.json) remains **VERIFIED only within its emitter scope**: five selected Pin-only captures contain 48 nodes, including ten `NamedArgument` nodes, and the reusable six-case emitter regression passed twice with 114 nodes per run. That emitter-only packet does not itself establish candidate parser admission or source-bound candidate/Pin parity; the separate two-fixture comparison and current-census status are stated above. The explicit Phase 1 v4/v5 schema bridge is also historical and **VERIFIED only within** its closed identity/routing controls and one source-authenticated old-form parity pair: 81 candidate references match the complete 66-node Pin AST/location payload at base HEAD `08c59f143f0aa9f0c2e49213f2856043444fc0da`. Its provisional v5 map and captures precede the named-domain reseal and are not current evidence; see the [Phase 1 evidence packet](.landmark/evidence/candidate-schema-v5-phase1.json). Neither historical packet establishes current named-call capture, runtime, full compatibility, or S1/bootstrap.

Decimal `_i64` literals are **VERIFIED within the bounded syntax, source validation, selected Pin projection, preservation, and native-refusal scope** in the [SDD](docs/DECIMAL_I64_LITERAL_SDD.md), [implementation record](docs/DECIMAL_I64_LITERAL_IMPLEMENTATION_PLAN.md), and [evidence packet](.landmark/evidence/decimal-i64-literal.json). The focused parser gate passed 126 examples, the full suite passed 1,474, two selected Pin AST fixtures matched 30 nodes, refreshed v4 wire validation passed, and native lowering refused `_i64` before Int32 conversion while preserving `42`. Root's adversary verdict is ROBUST only for that declared scope. The H7ba 128-member chain is a separate static-source inventory/publication measurement, not an additional `_i64` behavior test. Native I64 execution, full-language compatibility, whole-corpus AST parity, and S1/bootstrap remain open.

Method-body `while` is **VERIFIED within the bounded parser, selected Pin AST, and existing owner-static native corridor** at recorded precommit working-tree bytes based on HEAD `d8948c2f7bea8395f9b0944e0d2e168612b4749a`. The focused parser/native set passed 194 examples, the full suite passed 1,461, three selected Pin pairs matched 55 nodes, three AST mutations and nine scope refusals passed, and a 12-case public boundary probe passed. Four owner-static executions produced `VALUE 3`, `VALUE 2`, `VALUE 7`, and `VALUE 6`; a value-required method tail ending in While remains a typed refusal without an artifact. The evidence packet indexes independent records and exact source bindings: [SDD](docs/METHOD_WHILE_SDD.md), [implementation record](docs/METHOD_WHILE_IMPLEMENTATION_PLAN.md), [packet](.landmark/evidence/method-while.json).

The admitted syntax is statement-position While after newline or semicolon, including a same-line semicolon-separated body, in ordinary method control contexts. Existing top-level/function routes are preserved. The original While-only slice excludes callback ancestry, expression-position loops, and Return, while the separate Return-in-While extension is recorded below. The Break/Next slice below admits only its listed statement routes. Ordinary method locals and updates work in the tested corridor, while new locals introduced inside control-flow bodies remain unsupported. This establishes no general method code generation, all-Crystal compatibility, whole-corpus AST parity, LSP, performance, or bootstrap; no `S1` result exists. The H7ba current-v4 matrix includes these source bytes as static inventory, but its parser statuses do not validate these behavior slices or extend their tests. The separate decimal `_i64` slice has its own bounded verification record above.


Return in ordinary method While bodies, including the explicit ordinary IndexRead projection mode, is **VERIFIED within its bounded parser/source-owner/full-root Pin scope** at the precommit working-tree bytes recorded in [the Return/While SDD](docs/RETURN_WHILE_SDD.md). Gate20 passed the 112-example focus, seven positive full-root Pin comparisons and one expected root refusal (247 projected nodes / 9 Return nodes / 10 ordinary IndexReads), plus the 1,852-example full suite with zero failures, errors, or pending. Root audited all receipts and stable before/after source snapshots as ROBUST within scope. This does not establish native Return lowering/execution, general IndexRead semantics, full-source parity, or S0-S3 bootstrap. The packet records the source state and refresh boundary: [Return/While evidence](.landmark/evidence/return-while-syntax.json).

The fresh V5 core-root census at committed HEAD `ae5c16fd1d8b510beef1312fa223425f3dafbfd0` is **VERIFIED only within bounded literal/local-require inventory, tracked-source reconciliation, official VerifiedView/CaptureRunner publication, and per-member status scope**. Its `src/adamas_v2.cr` closure contains 164 members / 1,837,945 source bytes / 207 local and 35 external edges across five names, with no unresolved inputs or cycles; all 167 tracked `src` files were reconciled. All 164 artifacts were published: 22 parse `Complete`, 142 `Unsupported`; projection was 22 `Complete`, 142 `NotAttempted`. The first actual `Unsupported` is `src/adamas_v2/frontend/lex_scan_candidate.cr`, `case` at byte span `[3739,3743)` inside `private def self.decoded_simple_escape` in `CharacterLiteralSourceShape`. The method also uses inline `when … then` arms and same-line `else nil`, a separate layout gap; admitting the private-self wrapper alone will not make it parse. The proposed next frontier is [METHOD_CASE_FRONTIER_SDD_DRAFT.md](.cache/task-support/method-case-frontier-20261014-01/METHOD_CASE_FRONTIER_SDD_DRAFT.md); no new production `Case` change has been made. This is not a grammar percentage, all-source parse/Pin parity, semantic or native support, whole-compiler coverage, or S1/bootstrap. The [current census packet](.landmark/evidence/current-core-source-capture-ae5c16f.json) indexes the receipts and outputs. The run's owned environments were empty after cleanup, and a post-run repository scan found no `.bc`/`.o` files; those are observations of this run/state only.

Break/Next is **VERIFIED only within bounded statement syntax, four selected Pin full-AST comparisons, strict current-v4 transport, and two valued native refusals**. The parser preserves its existing optional-expression subset, while the Pin projector authenticates only measured `NumberLiteral` values and source/owner ancestry. The four comparisons cover a bare transfer, one whitespace-separated value, postfix If, and callback `Not`/If (37 Pin nodes); candidate-only owner positives are not Pin parity. The full suite passed 1,497 examples and integrated root run-02 passed all five checks on 273 stable inputs after the one-byte helper newline correction. Root's adversary verdict is **ROBUST within that scope**. The evidence packet records the tested pre-documentation source state based on `c3b170128406187081851f038890b7962a7dd79b`. The H7ba static matrix is separate status evidence and does not establish transfer-target legality or execution; later source/tool changes need a fresh chain for later current-corpus claims. Loop-target legality, control-flow execution, broad optional-value projection, general lowering, whole-source parity, and S1/bootstrap remain open.

### Historical frontier notes

Typed local declarations in receiver-free nominal method bodies are now
**VERIFIED within the bounded syntax and fail-closed guard slice**: format16,
focused13 passed 146 examples, and the dynamically discovered public suite
passed 89 specs / 1,337 examples on one stable 2,417-row input snapshot based
at HEAD `6944813e8dd21d2cb9f27e44d4b7cffba15463b9`. See the [typed-local
SDD](docs/TYPED_LOCAL_DECLARATION_SDD.md), [plan](docs/TYPED_LOCAL_DECLARATION_IMPLEMENTATION_PLAN.md),
and [evidence packet](.landmark/evidence/typed-local-declaration.json). This
does not establish type checking, native typed-local execution, Pin parity,
whole-file completion, or bootstrap.

At clean HEAD `6b8db13bcc142e1271a5f5d2db3518425ba1068b`, the fresh core
static inventory is **VERIFIED only** for 160 literal/local-require members
(1,801,563 bytes; 203 local and 34 external edges; no unresolved inputs or
cycles). Root reconciled it against all 162 tracked `src/**/*.cr` files and
the separate `bin/adamas-v2.cr` entrypoint; exactly two CLI modules are outside
the core require closure. The follow-on V5 measurement **FAILED before roster
or parse** because its validator expects stale `src/adamas_v2.cr` digest
`75d7c658…`, while current bytes hash to `486ade8b…`. The earlier -01 attempt
is a separate failure before any child (`AttributeError`), not this failure.
Root returned **ROBUST only within the census, roster, and stale-binding
diagnosis scope**; see the [current inventory packet](.landmark/evidence/current-own-source-inventory-6b8db13.json).

The current V5 root source-binding refresh is **VERIFIED only** for its active
root binding, closed identity-consumer roster, bounded epoch-12 fixtures, and
declared loader/wire/projection/spec/format guards. The implementation ran in
a dirty worktree based on HEAD `79a35526b9bc609c005f81b4e0197c617ea3dca5`; the
clean expected-RED baseline predates the edits. Gate-03 passed all 11 checks on
identical 3,092-row inputs; the focused Crystal run passed 8 examples and
format passed. Root audited the raw receipts/streams and returned **ROBUST
within the declared scope**. Gate-01 and Gate-02 remain retained failures:
Gate-01 caught two incorrect epoch-11 `preserved_from` labels for Pin bytes
copied from epoch 10; Gate-02 caught strict receipt path handling in the
checker. No fresh Pin child or parity, updated whole-source parse/capture,
HIR/native expansion, full-suite rerun, actual-bin source closure, or S1 result
is claimed. See the [refresh SDD](docs/CURRENT_V5_SOURCE_BINDING_REFRESH_SDD.md)
and [evidence packet](.landmark/evidence/current-v5-source-binding-refresh-79a3552.json).

The separately authorized core-root measurement is **VERIFIED only** at clean
HEAD `9d962c80d0ebf32e986bb827ca578496cfc037cf` for the 160-member
`src/adamas_v2.cr` closure, full tracked-source roster reconciliation, official
V5 VerifiedView/CaptureRunner publication, and wire replay. The manifest has
1,801,563 source bytes, 203 local and 34 external edges across five names, and
no unresolved inputs or cycles. All 160 artifacts were published; parse status
is 22 `Complete` / 138 `Unsupported`, and projection status is 22 `Complete` /
138 `NotAttempted`. The tracked roster has 162 `src` files; exactly the two
CLI modules listed in the packet are outside the core manifest, and
`bin/adamas-v2.cr` is separately inventoried outside the capture. The first
actual Unsupported is order 8 `lex_scan_candidate.cr`, `UnsupportedSyntax`
`[3415,11744)`; cause triage remains open. Root audited all 4,279 physical
inputs and stable before/after bindings, then returned **ROBUST only within the
core-root census, roster, capture, and status scope**. See the [refresh and
capture SDD](docs/CURRENT_V5_SOURCE_BINDING_REFRESH_SDD.md) and [core capture
packet](.landmark/evidence/current-core-source-capture-9d962c8.json).

The actual product CLI source-closure/capture profile remains **PROPOSED**;
the separately verified explicit pinned-profile CLI discovery does not
establish it. This core measurement also does not establish all-162-source or
actual-bin parsing, AST parity, semantics, whole-own-compiler coverage, or
recursive stdlib support. The full pinned Crystal 1.21.1 → S1 → S2 → S3 goal
remains active with no S1 stage or receipt.

The bounded ternary syntax slice remains **VERIFIED only** at its measured syntax, guards, seven selected Pin-tree comparisons, preservation gates, and native fail-closed refusal ([SDD](docs/TERNARY_EXPRESSION_SDD.md), [plan](docs/TERNARY_EXPRESSION_IMPLEMENTATION_PLAN.md), [packet](.landmark/evidence/ternary-expression-syntax.json)). Slice A require-once compatibility is **VERIFIED only** for four unique captured/parsed units and six ordered require edges followed by nominal replay; its packet establishes no candidate runtime/output order or multi-unit native execution. B1 project source ownership and inventory is **VERIFIED only** for the measured source seal, ordered captured top-level function candidates, and caller-bound unique supported scalar resolution ([SDD](docs/PROJECT_NATIVE_COMPILATION_SDD.md), [plan](docs/PROJECT_NATIVE_COMPILATION_IMPLEMENTATION_PLAN.md), [packet](.landmark/evidence/project-function-inventory.json)).
B2 project scalar lowering is **VERIFIED only** for source-only issuance of an immutable lower-only program from the prebuilt B1 seal and inventory, including closure-wide admission, source-qualified refs, sparse reached bodies, call binding, exact-class shared-budget accounting, and fail-closed publication. Focused09 passed 18 examples before a whitespace-only format adjustment; the final full04 passed 79 specs / 1,225 examples and format05 passed the exact five-path check with zero output on the same stable 2,395-input snapshot `52e380a6e07451b66eccb356e376c62b7a92ba4b4d9bc2fc34bc280500a5d72b` at precommit HEAD `62db494`. See the [B2 packet](.landmark/evidence/project-scalar-lowering.json) for bound receipts and source/fixture hashes.
The initial ready-program RED01 and budget-subclass RED08 are preserved; focused09 rejects the subclass before budget calls. Root's static source review refuted public arbitrary raw-tree publication after identifying a forged `1 + 2 * 3` association that could represent 9 rather than 7. This is not an arbitrary-IR semantic-equivalence proof. B2 establishes no native emission or execution, runtime require order or cycle semantics, value `42`, full Crystal 1.21.1/stdlib compatibility, or S1.
B3 project emission is **VERIFIED only** for the internal `ParsedSourceSnapshot` API and measured scalar profile: the exact two-unit increment witness and a separate candidate-only sparse-nested runtime guard pass in the manifested macOS arm64 debug profile. Focused04 passed 26 examples; the final dynamic full06 passed 79 specs / 1,233 examples and format07 passed the exact seven-path check on the same stable 2,398-input snapshot. Pin accepted the exact expression-only 40/53-byte pair with empty output; its separately owned 56-byte value harness emitted `VALUE 42\n`, so this is not same-source stdout parity. The candidate artifact returned 42, and four same-policy process-launch controls were denied as expected. The [B3 packet](.landmark/evidence/project-native-emission.json) binds the observations, current source/fixture hashes, gate receipts, and historical failures. No multi-unit CLI, release-mode project runtime, general require initialization order, cycle execution, broad graph execution, full Crystal compatibility, or S1 is established. Full Crystal 1.21.1 and standard-library compatibility and `S0 → S1 → S2 → S3` remain open; no S1 stage or receipt exists. Authority remains local repository work: do not push or edit the legacy checkout.

Direct-self Generic method annotations are **VERIFIED syntax only** for ordinary typed parameter restrictions and the final explicit result on source-authentic `def self.name` methods in the final ClassDef/ModuleDef NominalBody. Format20 checked the exact 14 `.cr` paths; focused parser/owner21 passed 149 examples, native refusal19 passed 38 examples, and bounded public14 passed 83 specs / 1,287 examples on the tested working-tree bytes over base HEAD `5f30e9e52c963c6c75a512feae608c662c33fa49`. Generic composition remains `None`; forged owner/slot/source and excluded union/group forms remain refused. The evidence packet records the tested bytes and gate receipts. No Pin parity, type/name resolution, specialization, Generic native execution, whole-source parity, LSP performance, full Crystal/stdlib compatibility, or bootstrap is claimed. The two new reachable source modules require a fresh 107-member census after the atomic commit; it has not run ([SDD](docs/RECEIVER_GENERIC_ANNOTATION_SDD.md), [plan](docs/RECEIVER_GENERIC_ANNOTATION_IMPLEMENTATION_PLAN.md), [packet](.landmark/evidence/receiver-generic-annotation.json)).

Generic applications in value expressions are **VERIFIED within the bounded parser/owner, native-refusal, selected raw-schema-1 projection, and regression scope**, separate from the annotation-only `GenericType` slice above. `GenericApplication` has the same payload shape while the validator distinguishes expression roots from type children. Eighteen selected complete Pin ASTs match (199 nodes) under the explicit `generic-value-v1` selector; two additional default-mode controls match, and 21 checker guards pass. The pinned focused gate passed 29 examples, the full suite passed 1,926 examples with zero failures/errors/pending, and the exact format gate passed. Four legacy projection CLIs pass. The fifth frozen block-parameter CLI failed at relocated artifact-path authentication; current-producer freshness remains unverified; a separately labeled retained-only replay matched seven held full Pin roots (80 nodes) and passed its scoped wire/context guards, without validating current production inputs or the 2,252 snapshot-member paths. Index-read projection composition, parameter-bearing-block metadata, generic semantics/lowering, whole-source completion, and bootstrap remain open. Corrected current own-source status is 27 `Complete` / 1 `Rejected` / 144 `Unsupported` over 172 rows (fixed baseline: 26 / 1 / 142 over 169). Fourteen actual constructor first-issue sites moved later, but all fourteen whole-source rows remain `Unsupported`; the earlier “17” heuristic was invalid and unrecovered. See the [SDD](docs/GENERIC_VALUE_EXPRESSION_SDD.md), [evidence packet](.landmark/evidence/generic-value-expression-syntax.json), and corrected raw-status reconciliation at `/opt/mldata_ssd/adamas-v2/generic-value-own-source-frontier-20261016-01/reports/corrected-raw-status-reconciliation-20261016-01.md`.

The preceding generic-value projection/frontier record is historical and does not validate this initializer refactor. The ordinary local/ivar rule authenticates the exact `Assign` RHS edge and `Var`/`InstanceVar` target; generic `@@items` remains tree-free `Unsupported`. Focused tests (116 examples), three-path format, and the 310-selector implemented suite (3,549 examples, zero failures/errors/pending) passed; the suite excludes exactly `spec/semantic/project_declaration_inventory_spec.cr` and `spec/frontend/common_definition_header_spec.cr`. The full receipt records Pin identity and cleanup; report and selector receipts are linked from the [current initializer SDD](docs/GENERIC_VALUE_EXPRESSION_SDD.md#current-initializer-edge-validation-2026-10-23). Bound-input, Pin, runner, or roster changes decay this evidence. No current Pin projection parity, semantics/lowering, whole-source completion, native support, or bootstrap is established.

Checkpoint10 is a historical all-105 source-frontier census at source baseline HEAD `a9785fef8013a812cbd5f13c63b93e28d49601e5`; it is not current-source evidence after the receiver-Generic source change. Root authenticated 105 SourceKey-paired rows: candidate parse 15 `Complete` / 89 `Unsupported` / 1 `Rejected`; projection 15 / 90 `NotAttempted`; normalization 3 `Complete` / 12 `Unsupported` / 90 `NotAttempted`; comparison 3 `Equal` / 102 `NotAttempted` / 0 `Mismatch`. Twenty-five control groups passed 132 assertions. Four unchanged-SourceKey rows advanced beyond prior `do` spans, but all remain `Unsupported`; order59 remains rejected at the typed-proc arrow in `expression_parser.cr:[1662,1663)`. Three Equal full graphs are `src/adamas_v2.cr` (97 Pin objects), `src/adamas_v2/frontend/raw_byte_range.cr` (130), and `src/adamas_v2/semantic/nominal_index.cr` (66). The [checkpoint10 SDD](docs/SOURCE_CLOSURE_ALL105_SDD.md) and [evidence packet](.landmark/evidence/source-closure-all105-checkpoint10.json) bind this result. It does not establish all-15/all-105 parity, semantics, typechecking, runtime, performance, full Crystal/stdlib compatibility, or bootstrap; no S1 exists.

Checkpoint09d is a **historical pre-feature source baseline**, not current-source evidence after the receiver-parenthesized-call block parser change. Root authenticated the successful 105-row run at source baseline HEAD `70c91b203bd852e6ec21c2c81f39cb696e0a7489`, bound to the runtime/schema guard bytes present for that run; all `.cr` source bytes matched that HEAD. The later documentation commit is not the execution baseline. Fresh manifest10 contains 105 local members, 122 local edges, and 17 external edges across five names (139 total edges), with 1,110,174 source bytes. The 105 SourceKey-paired rows have candidate parse 15 Complete / 89 Unsupported / 1 Rejected, projection 15 Complete / 90 NotAttempted, normalization 3 Complete / 12 Unsupported / 90 NotAttempted, and comparison 3 Equal / 102 NotAttempted / 0 Mismatch. All Pin rows were accepted/projected; the equal full graphs are `src/adamas_v2.cr` (97 Pin objects), `src/adamas_v2/frontend/raw_byte_range.cr` (130), and `src/adamas_v2/semantic/nominal_index.cr` (66). The sole candidate rejection is a typed-proc arrow at `expression_parser.cr:[1662,1663)`, accepted by Pin; it records a candidate syntax gap, not invalid Crystal source. Twenty-five control groups passed 132 assertions. Root's verdict is **ROBUST within that matrix and those three graph pairs**; no all-15/all-105 parity, typechecking, full Crystal or standard-library compatibility, runtime behavior, or bootstrap is established. The [09d SDD](docs/SOURCE_CLOSURE_ALL105_SDD.md), [evidence packet](.landmark/evidence/source-closure-all105-checkpoint09d.json), and ignored [curated retention index](.cache/oracle/verification/source-closure-all105/checkpoint09d-20261008/retention-index.json) bind the lineage, controls, receipts, retained source guards, and decay conditions.

Failed 09b and 09c attempts stopped before matrix generation on fixture-binding mistakes: 09b mixed current manifest10 caller values into a frozen manifest06 lineage fixture; 09c expected stale Pin count 1,854 where authenticated preflight declared 1,870. The fixtures were corrected without weakening production v1 validation; 09c still rejects count mutations. False post-check flags mean checks were not reached, not that drift was observed. The receiver-parenthesized-call-block parser change has its own bounded packet and is not folded into 09d. Checkpoint08 and retry04 remain historical: checkpoint08 used baseline HEAD `1dc5f8ae9e5a15eddee5e00a2ed0812a64dc0a16`, manifest09, and the earlier source snapshot; retry04's two-pair result used manifest06 and is retained under its existing packet. Neither historical result should be presented as the current-source result.

**Continuation:** Checkpoint10 supersedes 09d for the current source-frontier census; 09d remains a historical pre-feature baseline. A change to any bound source, capture, receipt, validator, normalizer, comparator, mapper, runner, or input snapshot decays checkpoint10 and requires a fresh measured run. The receiver-parenthesized-call-block syntax slice and its 132 focused / 35 native / 1,274-example public gates remain separately scoped evidence. The four moved first issues do not predict a higher `Complete` count. Full Crystal 1.21.1/standard-library compatibility and `S0 → S1 → S2 → S3` remain open; no S1 stage or receipt exists.

**Historical pre-ternary base and decoder context:** The verified base remains the owner-qualified static-method slice
([SDD](docs/OWNER_STATIC_METHOD_SDD.md), [plan](docs/OWNER_STATIC_METHOD_IMPLEMENTATION_PLAN.md),
[packet](.landmark/evidence/owner-static-method-native.json)). Its shared
nominal method-body `+`, `-`, and `*` extension is **VERIFIED within its
measured bounded profile**: the focused 146-example gate, explicit 55-spec
public roster (965 examples), exact 10-path format check, and 25 exact Pin AST
pairs (210 nodes / 309 candidate references) passed. The authenticated
preservation receipt passed all six children, all 14 raw-stream hashes, and
the current three helper hashes; root also rechecked 69 captured production
sources and 523 source/spec entries in each full and focused gate record. The
five-row Path preservation comparison covers historical frozen wires against
the reviewed current helper, not current source-manifest qualification.
At the pre-parameter baseline, a two-file unchanged-source witness exposed two
distinct `do` routes: the decoder block was inside a postfix `unless` condition,
before expression-parser statement-level block attachment; the
`raw_byte_range.cr` block was an ordinary call statement needing parameter
parsing/binding. Pin accepted 276 and 128 nodes, while candidate parsing stopped
tree-free at `do` `[1178,1180)` and `|index|` `[957,1368)`. This was not closure
census or AST parity. The measured decimal `digits.identifier` scanner boundary
is also VERIFIED at its token and byte-coverage scope. See the [decoder
vertical SDD](docs/DECIMAL_LITERAL_VERTICAL_SDD.md); the wider decoder vertical
remains IN_PROGRESS/PROPOSED.

**Historical active-continuation record — full-source and bootstrap frontier at its predecessor state.** All measurements in the retained continuation below belong to earlier frontiers; the current return pointer is above. The full Crystal
1.21.1 bootstrap goal remains active; no S1 stage is claimed. Call-block
parameter parsing, source-owned metadata validation, direct postfix-condition
attachment, and the new AST projection are **VERIFIED within the bounded
syntax/projection scope**. Candidate capture02 matched seven trees/80 Pin
nodes; wire, disabled-context, wrapper-laundering, and header attacks passed.
Compatibility04 preserved the 1,926-byte parameterless wire and refused
parameter metadata under the legacy schema. Final run03 passed 119 focused
examples, the exact 15-file format check, and the dynamic 56-spec public suite
(991 examples), with 2,251 bound inputs stable. See the [block-parameter
SDD](docs/BLOCK_PARAMETER_SDD.md), [implementation
plan](docs/BLOCK_PARAMETER_IMPLEMENTATION_PLAN.md), and [evidence
packet](.landmark/evidence/block-parameter-syntax.json) for exact record
identities.

The whole-source03 result remains historical status-only evidence:
the decoder stops at `next` `[1613,1617)`, and `raw_byte_range.cr` at index
assignment `=` `[986,987)`, both tree-free `Unsupported`. A later input rehash
found one changed file, the block-parameter spec after its formatter
correction; the other 83 inputs, including production parser/driver and both
witnesses, matched the whole-source03 snapshot. Do not infer prefix acceptance,
full-source AST parity, decoder/raw-byte-range completion, execution, or
bootstrap. See the [whole-source03 record](.cache/oracle/verification/call-attached-block/block-parameter-whole-source/runs/block-parameter-whole-source-20261006-03/record.json).

The initial indexed-assignment RED at pre-implementation HEAD is historical:
16 focused examples produced two expected positive failures at the existing
read/write guard. The current bounded implementation and evidence are recorded
in the [indexed-write SDD](docs/INDEXED_WRITE_SDD.md), [plan](docs/INDEXED_WRITE_IMPLEMENTATION_PLAN.md),
and [packet](.landmark/evidence/indexed-write-syntax.json). Whole-source03
remains historical status-only evidence at `=` `[986,987)` in RawByteRange and
`next` `[1613,1617)` in the decimal decoder; indexed-write run06 now supplies
one complete RawByteRange AST comparison. No decoder completion, runtime,
full Crystal/stdlib compatibility, or bootstrap result follows. No S1 build or
receipt exists. Source, parser, or projector changes stale these scoped
observations; refresh with the relevant exact-source capture and gates.

The current indexed-assignment slice is **VERIFIED within its bounded syntax,
owner, AST-projection, preservation, native-refusal, and suite scope**; see its
[SDD](docs/INDEXED_WRITE_SDD.md), [plan](docs/INDEXED_WRITE_IMPLEMENTATION_PLAN.md),
and [evidence packet](.landmark/evidence/indexed-write-syntax.json). The bounded
local source-capture and parse session is now **VERIFIED** at its recorded
precommit source and profile scope ([SDD](docs/COMPILE_SESSION_SDD.md),
[implementation plan](docs/COMPILE_SESSION_IMPLEMENTATION_PLAN.md),
[evidence](.landmark/evidence/compile-session-source-capture.json)). Its source
census covers 79 members, 83 local edges, and 11 external edges across five
names; it does not establish whole-source AST parity. The project-scoped nominal inventory and exact cross-unit path query are
**VERIFIED only within their bounded structural, ownership, ordering, query,
budget, legacy-preservation, and recorded-suite scope** ([SDD](docs/PROJECT_NOMINAL_SDD.md),
[plan](docs/PROJECT_NOMINAL_IMPLEMENTATION_PLAN.md),
[evidence packet](.landmark/evidence/project-nominal-index.json)). It does not
add project-wide name/type resolution. The earlier aggregate ProductCompiler
CLI packet is a historical **FAIL** ([packet](.landmark/evidence/product-compiler-cli.json));
it is not current verification. The reconstructed run-05 below is **VERIFIED
only** for its fixed-manifest CLI-plumbing scope. It exercised nine stages on frozen source
`0bfd00780e4db1a54ae332b4b21533e26ada3192`: CLI build succeeded; the PATH
shim baseline returned 97 and remained unchanged after CLI compilation; the
supported two-file compile and silent run succeeded; root and dependency
`puts` were refused as `UnresolvedImplicitCall`; a missing project root was
refused as `ProjectRootUnavailable`; and checked-overflow compilation
succeeded while execution ended with `-5` (`SIGTRAP`). The positive run
emitted no output and records `value_claim: null`, so this establishes CLI
plumbing only, not an arithmetic value. All three refusals produced no output
or staging. The lifecycle audit records unchanged inputs, absent owned process
groups, clear `lsof`, and an empty owned runtime. Earlier failed preflights
remain historical; run-05 is the reconstructed successful gate. See the [run-05 receipt](</opt/mldata_ssd/adamas-v2/product-compiler-cli-refresh-20261024-01/runs/run-05/receipt.json>)
(SHA-256 `8dc10ec909746d9e0fcde103e03f2176a1588d508e095ce342024c7fbfced60f`),
[root output audit](</opt/mldata_ssd/adamas-v2/product-compiler-cli-refresh-20261024-01/root-run-05-output-audit.json>)
(SHA-256 `e64e9c2fe00dfd7c1975eb1b6af86e301e7ffb9ba0bffbf9741b21783cc70468`),
and [root lifecycle audit](</opt/mldata_ssd/adamas-v2/product-compiler-cli-refresh-20261024-01/root-run-05-lifecycle-audit.json>)
(SHA-256 `a40da10a9bfa37ec640297a705b3640d7dd60ec8983f319657a1d2422e52fd17`).
General-purpose CLI/project semantics, full Crystal compatibility, and S1
remain open.

The bounded typed first-order function slice is **VERIFIED** on the manifested profile ([evidence](.landmark/evidence/scalar-functions.json)); the comparison-chain predecessor remains admitted at its separate bounded scope ([evidence](.landmark/evidence/comparison-normalization.json)). Function support is limited to top-level definitions with explicit Int32/Bool parameters and results, direct parenthesized calls, and the admitted scalar/control grammar. The comparison implementation follows the pinned receiver-spine rewrite, checks every operand and edge statically, preserves pair order and lazy evaluation, rereads plain variable middles, materializes other supported middles according to source kind, and keeps parentheses opaque to spine collection. Neither result establishes overload or general Crystal semantics.

The bounded plain-string and top-level `require` syntax increment is **VERIFIED** ([evidence](.landmark/evidence/source-unit.json)); the parser syntax itself does not resolve or load required files. The original bounded Compile Session source-capture/parse profile remains **VERIFIED only at its historical recorded scope** ([evidence](.landmark/evidence/compile-session-source-capture.json)); Slice A require-once behavior is a separate current VERIFIED transition limited to the measured four-unit/six-edge graph and nominal replay, with final focused/full/format records in its [packet](.landmark/evidence/project-require-once-compatibility.json). It does not establish runtime order, multi-unit native execution, or general Crystal compatibility. The bounded nominal declaration syntax increment is **VERIFIED** at its 28-row parser profile ([evidence](.landmark/evidence/nominal-declarations.json)); declaration nodes remain syntax-only. The one-unit nominal index is **VERIFIED** only for a complete in-process tree and exact direct-namespace queries; wider closure remains Unknown ([evidence](.landmark/evidence/nominal-index.json)). The project nominal index is separately **VERIFIED only** over the admitted captured local-require profile, with exact cross-unit nominal-path lookup and scoped absence; it does not change the legacy API or imply general name/type resolution ([evidence](.landmark/evidence/project-nominal-index.json)). The parser ownership and SyntaxTree validator extractions are verified only for their recorded preservation scopes ([parser-modularity](.landmark/evidence/parser-modularity.json), [SyntaxTree](.landmark/evidence/syntax-tree-validator.json)). Whole-unit `SourceSpan` syntax matches 125 normalized pin nodes for one unchanged 1,299-byte unit ([evidence](.landmark/evidence/source-span-syntax.json)).

The ClassVariable prerequisite remains scoped to its syntax packet ([evidence](.landmark/evidence/class-variable-syntax.json)). The ClassVariable compound-assignment increment is **VERIFIED** only for direct nominal `+=`, `-=`, `*=`, the bounded ordinary method-body corridors in its contract, exact SourceSpan projections, preserved profiles, and fail-closed consumers ([SDD](docs/CLASS_VARIABLE_OP_ASSIGN_SDD.md), [plan](docs/CLASS_VARIABLE_OP_ASSIGN_IMPLEMENTATION_PLAN.md), [evidence](.landmark/evidence/class-variable-op-assignment.json)). It adds syntax, not update semantics, native lowering, or whole-file compatibility. That packet's source probe belongs to its earlier measured input closure and is not the current frontier. At the earlier operator-method closure, the 2,628-byte `source_revision.cr` result was `Unsupported/UnsupportedSyntax [1550,2628)`, no tree/root, and no prefix inference; byte 1550 was `&&` at line 62, column 44. That result is historical, not the current frontier. The bounded decimal `_u64`, receiver-method, and no-parentheses signature increments remain limited to their respective evidence packets. Full Crystal/stdlib semantic and runtime closure, LSP readiness, and S0–S3 bootstrap remain open.


**VERIFIED — bounded local bound-variable compound-assignment syntax and selected projection.** The admitted targets are already-bound local `Var` nodes with `+=`, `-=`, and `*=` in the eight finite contexts in the [SDD](docs/LOCAL_OP_ASSIGN_SDD.md); the 633-byte fixture has 15 nodes (+8/−4/×3). The root-authenticated 22-case/46-child ternary probe found six Pin syntax errors aligned with tree-free candidate `Rejected` results and 16 accepted controls with trees from both parsers; false-arm diagnostic text differs and no full-AST parity was measured. The fresh V15 gate at HEAD `a1fbb45e471638493ddf90d0eee9179fc9a81a79` passed 15/15 direct-child-supervised steps, focused 345 examples, and the dynamic 149-spec suite (1,826 examples, 0 failures/errors/pending). Its `source-span-function-if-while-v1` projection matched 15 OpAssign nodes (95 projected Pin nodes / 108 candidate references), with 25 implicit-Block adversarial refusals, six selector refusals, 13 selected-child-fact refusals, and Pin-independence control. Root audited 15 receipts/30 raw streams, stable prepared/current physical inputs (5,451 rows / 4,921 unique files), and 11 native pins plus `xcrun` pre/post; its verdict is ROBUST only within this bounded syntax/wire/projection/native-refusal/regression scope. This does not establish OpAssign update semantics, native OpAssign execution, general Crystal/stdlib compatibility, corpus-wide/full-source parity, or bootstrap. See the [evidence packet](.landmark/evidence/local-op-assignment-syntax.json).

Operator-named nominal methods and exact `self` restrictions on ordinary named method parameters are **VERIFIED** only at the bounded parser, projection, preservation, and fail-closed consumer scope in the [SDD](docs/OPERATOR_METHOD_SDD.md), [plan](docs/OPERATOR_METHOD_IMPLEMENTATION_PLAN.md), and [evidence packet](.landmark/evidence/operator-method-syntax.json). At the operator-method closure the source probe stopped at `&&` byte 1550; that observation is historical. The later logical-And increment is **VERIFIED** only for nominal/method syntax, exact SourceSpan projection, preserved profiles, and fail-closed guards ([SDD](docs/LOGICAL_AND_SDD.md), [plan](docs/LOGICAL_AND_IMPLEMENTATION_PLAN.md), [evidence](.landmark/evidence/logical-and-syntax.json)). The earlier schema-1 closure inventory reported an eager `UnsupportedSyntax [2594,2628)` observation for `source_revision.cr`; it is now separate from the current Gate A Parser result `UnsupportedSyntax [366,368)`. Neither result establishes full ordered pin-AST parity or whole-source support. Preserve the full Crystal 1.21.1 and `S0 → S1 → S2 → S3` objective.

## Refresh conditions

Refresh source and differential evidence if the pinned Crystal source, compiler artifact, stdlib closure, target, or toolchain changes. Recheck the relevant evidence packets against source hashes before widening an admitted slice. Refresh Adamas migration evidence when an input profile, interface, manifest or runtime changes. Keep claims within the tested slice.

### Earlier Crystal implementation notes

The source evidence below retains its original scope. The [active goal](#active-goal) supersedes the older product objectives.

The parser ownership extraction is VERIFIED only at its packet scope. Whole-unit `SourceSpan` syntax is VERIFIED only at its recorded 125-node normalized projection and bounded consumer guards; it grants no semantic or compiler authority. The `SyntaxTree` validator extraction is VERIFIED only for behavior preservation at its recorded input hashes and adversary scope ([evidence](.landmark/evidence/syntax-tree-validator.json)). The ClassVariable prerequisite and compound-assignment syntax increment are each VERIFIED only at their respective packet scopes ([prerequisite](.landmark/evidence/class-variable-syntax.json), [compound assignment](.landmark/evidence/class-variable-op-assignment.json)); the latter does not admit update semantics or native lowering. Bounded decimal `_u64` syntax remains scoped to its packet ([evidence](.landmark/evidence/decimal-uint64-syntax.json)). Continue toward complete compiler/stdlib semantic and runtime closure under the unchanged full Crystal 1.21.1 goal and the `S0 → S1 → S2 → S3` gates. Keep the legacy nominal index scoped to one captured unit. The separate project index consumes a validated supplied snapshot and preserves inline require order without loading files; its miss is only `AbsentWithinCapturedProjectInventory`, while `TypeContext` remains Unknown.

The multiline explicit-call-argument and nominal block-`if` increments are **VERIFIED within their bounded syntax, projection, preservation, and gate scopes** ([multiline SDD](docs/MULTILINE_CALL_ARGUMENT_SDD.md), [plan](docs/MULTILINE_CALL_ARGUMENT_IMPLEMENTATION_PLAN.md); [assignment SDD](docs/NOMINAL_IF_ASSIGNMENT_SDD.md), [plan](docs/NOMINAL_IF_ASSIGNMENT_IMPLEMENTATION_PLAN.md); [evidence packet](.landmark/evidence/nominal-index-full-source-syntax.json)). Focused run 10 passed 132/0/0/0 with 97 stable bindings, including all 85 production files; exact ten-path format run 11 passed; dynamic full run 05 passed 1,075/0/0/0 across 61 public specs with 2,229 stable inputs. These records bind the precommit code snapshot at HEAD `d516e1ac9fdd8b9e2733d5e63a9b7912274ae4ec` and the recorded working-tree input hashes. The unchanged `src/adamas_v2/semantic/nominal_index.cr` is 1,091 bytes (SHA-256 `1d270964860d45772a268a222b824770156f5bdc998ba59256b336e8ea94aea4`); a Complete candidate matched its entire ordered 66-node Pin AST with 81 candidate references ([capture, SHA-256 `0cf6103cde5e96c70ed759e00fa5318957c9eff58f88182b86e5a4b3c2c196be`](.cache/oracle/verification/multiline-call/source-span-full-file-candidate/runs/source-span-full-file-root-20261006-03/record.json), [comparison receipt, SHA-256 `5c21e73b994c2d2e5f89f62207ef0995aac3d0ed9cefe78b52e3c11ea344f6d5`](.cache/oracle/verification/multiline-call/source-span-full-file-candidate/runs/source-span-full-file-root-20261006-03/comparison-receipt.json)). The captured project-nominal-source-v1 census is historical and status-only: Pin accepted all 85 files and the candidate recorded 8 Complete / 75 Unsupported / 2 Rejected; full projection and parity remain open for the census rows. Its 85-member closure is 897,263 bytes (89 local edges, 11 external edges, 5 external names). The census first reports a typed-proc `->` barrier in `expression_parser.cr` at `[1228,1229)`; `scalar_call_target.cr` also rejects valid `is_a?` type-test syntax, which needs an `IsA` representation rather than a generic Call. The census's legacy nominal-index visitor count of 64 is not the full-AST denominator; the separate comparison above covers all 66 nodes. The failed full run 04 (1,073 examples / 3 stale explicit-else expectation failures) is retained as historical and superseded by run 05. The current ordinary block-If preservation matrix is 6 Complete / 7 Unsupported / 1 Rejected; the older 14-row Case-control matrix remains historical at 5 / 8 / 1, with the no-else preservation route unchanged. Full Crystal 1.21.1/stdlib compatibility, broader parser and corpus parity, semantic/type resolution, lowering/runtime, LSP, memory management, and `S0 → S1 → S2 → S3` remain open; no S1 stage or receipt exists.

Prefix unary `!` is **VERIFIED within the measured syntax, source/owner validation, fail-closed native refusal, and selected projection scope**. Focused03 passed 102/0/0/0; format02 passed the exact 21-path check; full06 passed 1,095/0/0/0 across 63 specs. Selected comparison run07 matched complete Pin ClassDefs for ParentSlot (17 nodes / 24 candidate references), direct-leading `Not(CallWithBlock) + 1` (14 / 21), and unchanged no-Not `nominal_index.cr` (66 / 81); the offline adversary checker passed 30 cases. The narrow legacy saved-wire check preserved seven exact pairs (80 Pin nodes) without the new Block selector. Native lowering refuses Not without a scalar tree. Runtime/truthiness/type semantics, general compatibility, corpus-wide AST parity, LSP, and S0–S3 remain open. See the [SDD](docs/UNARY_NOT_SDD.md), [plan](docs/UNARY_NOT_IMPLEMENTATION_PLAN.md), and [evidence packet](.landmark/evidence/unary-not-syntax.json).

The raw-character scanner regression is **VERIFIED within the parser-index and regression-test scope**. Before the fix, the source index stopped at the opening apostrophe in a valid raw character token and never reached a later prefix `!`; it did not treat a `!` inside the literal as an operator. RED03 recorded 410 examples / 1 failure, and focused05 passed 411 examples on the exact current feature source/spec bytes. Format40 checked those two paths, and full10 passed 100 specs / 1,419 examples; format/full share a stable 2,446-input snapshot at HEAD `14bd86c2cd20182119f24bc46095a29c5627875d`. The full pass preserves regressions but does not establish `.ord` evaluation, character execution, native Char support, broader language compatibility, or bootstrap. See the [focused evidence packet](.landmark/evidence/prefix-not-raw-character-regression.json).

Visibility-wrapped receiver-free multiline nominal signatures are **VERIFIED within the measured syntax, source/owner guards, selected full-AST projection, preservation, and native-refusal scope**. Focused03 passed 161/0/0/0, format04 checked the exact 14-path roster, and full01 passed 1,100/0/0/0 across 65 specs. Comparison02 and an independent frozen root repetition matched all 28 selected Pin ASTs (442 nodes / 558 candidate references); six legacy direct-owner result pairs (56 nodes / 78 references) and 33 constructor statements are preserved. The final root guard receipt records 59 stable bindings and a scoped ROBUST verdict. Initial comparison01 and the four empty-body `Nop.location` mismatches remain historical RED evidence. All five unchanged whole-production witnesses remain `Unsupported` after their headers, so full-file behavior/parity remains open; see the [evidence packet](.landmark/evidence/visibility-multiline-signature-syntax.json).

The full Crystal 1.21.1 / S0 → S3 objective remains active; no S1 stage or receipt exists. The bounded empty typed-hash slice is **VERIFIED only at its recorded syntax, consumer, selected projection, preservation, and test-gate scope** ([SDD](docs/EMPTY_TYPED_HASH_SDD.md), [plan](docs/EMPTY_TYPED_HASH_IMPLEMENTATION_PLAN.md), [evidence](.landmark/evidence/empty-typed-hash-syntax.json)). Its historical status-only and selected-tree boundaries remain as recorded in its packet; no whole-module Hash AST parity, Hash typing/runtime, general compatibility, or bootstrap progress is claimed. The empty typed-array slice is **VERIFIED only within its measured syntax, source/owner/consumer guards, selected full-AST projection, preservation, and test-gate scope** ([SDD](docs/EMPTY_TYPED_ARRAY_SDD.md), [plan](docs/EMPTY_TYPED_ARRAY_IMPLEMENTATION_PLAN.md), [evidence](.landmark/evidence/empty-typed-array-syntax.json)). Focused run06 passed 59 examples, full run04 passed 1,155 examples across 71 specs, and format07 passed the exact 24-path roster. All three selected complete Pin trees match: 7, 70, and 61 Pin nodes with 14, 64, and 102 candidate references. Integrated offline checks passed four commands over 55 stable inputs; the prior owner-plan offline02 record is historical after helper changes. The 35-row status-only run10 is historical at 28 Complete / 6 Unsupported / 1 Rejected; the later IsA status-only run11 is the current frontier and moves `nominal_inventory.cr` to `UnsupportedSyntax` at ternary `?` `[4154,11450)`, still without a tree. `WhenHeader`, runtime Array semantics, whole-production AST parity, general Crystal compatibility, and bootstrap remain open.

The earlier typed-default full-source capture at predecessor HEAD `355daab47d221545af2928c997e9efeb520d8202` is historical: its literal local production `require` closure had 47 members / 472,489 bytes / 51 local edges / 7 external edges across 5 names (closure SHA-256 `137e1f60715eb31b18a169c1776ec94e78c41d85b8fb649e04cbd63162461c0a`). The NilPredicate candidate snapshot at predecessor HEAD `429e76c3a9b45642744a99f872ec282e06042061` had 48 members / 480,885 bytes / 52 local edges / 7 external edges across 5 names; the pin accepted all 48 and candidate statuses were 1 `Complete`, 46 `Unsupported`, and 1 `Rejected` (closure SHA-256 `d9208370e6991768e86bf7d973e0859201a73364533c9c60c15f75db69809d5e`). This is a bounded status capture, not whole-closure AST parity ([baseline](docs/SOURCE_CLOSURE_BASELINE.md), [NilPredicate evidence](.landmark/evidence/nil-predicate-syntax.json)). The typed-default first-demand rows and earlier closure inventories remain historical at their own source bytes. At the predecessor NilableCast snapshot the closure had 49 members / 490,956 bytes / 53 local edges / 7 external edges across 5 names; pin status is Accepted for all 49 and candidate status is 1 `Complete`, 48 `Unsupported` (closure SHA-256 `7437a441a66a1c8d715a2bf87d0c088bdb33e0556ead55b56c3148076cae95c6`). That historical snapshot measured a local-edge increase 52→53 and a member ceiling increase 48→49; the later class-variable block capture added one dedicated source member and moved the ceiling to 50, while other caps remain fixed. Full-closure projection remains open ([baseline](docs/SOURCE_CLOSURE_BASELINE.md), [packet](.landmark/evidence/nilable-cast-syntax.json)). Preserve the full Crystal 1.21.1 `S0 → S1 → S2 → S3` objective.

The shared scanner/cursor precursor remains **VERIFIED at its earlier bounded cursor and preservation scope** ([cursor precursor evidence](.landmark/evidence/contextual-cursor-precursor.json)); its 75 focused/226 full-suite examples, 11 profiles, Python 24, and 37 unchanged rows belong to that historical capture. Gate A now verifies that the default Parser consumes private Legacy events on demand for valid UTF-8, preserves global invalid-UTF-8 priority, and leaves standalone `Lexer.lex` eager ([Gate A evidence](.landmark/evidence/contextual-cursor-gate-a.json)). That packet's guarded 44-row capture compares eager inventories and pin rows across 36 adjacent same-hash members; it does not establish full-source AST parity.

The NilPredicate syntax checkpoint is locally committed at `1a2eeea580380fd99235b43fe84f2be4838c0376`; separate nominal expected-status maintenance is committed at `cacf913d8e9d8d8ee7f044621189dc4a46a50d3d`. Preserve the earlier failed nominal comparison as historical evidence. The fresh nominal reclassification record `.cache/oracle/verification/nil-predicate-integration/runs/nil-predicate-nominal-reclass-20261002-02/record.json` (SHA-256 `307b85a32bba448f128b6fa4702a9cf92f97430c15786e1f283d182a4a72d62b`) records 43 pin checks and 24 exact AST comparisons over 105 stable inputs, binding all 48 production sources and all 11 pinned syntax entry/dependency files.

**Historical postfix-index-read closure:** The predecessor `postfix-index-read-source-v1` result contained 58 pin-accepted sources / 626,276 bytes / 43,966 maximum member bytes, with 62 local edges and 7 external edges across 5 names. Candidate status was 6 Complete / 51 Unsupported / 1 Rejected; the physical manifest SHA-256 was `33bdc94d090cb4d988fe0b379081f57f76f51fb380c0d8e1e74add05fa74a77f`, internal identity `9bb1bff54d7ab0d8357e2b087e03cdf65a91cf8c5b9438602139060c85cc1e2f`, and closure identity `5325d6c01c226f38feaa9b65512989c4b2ed73ff350d3bcdfdf4378ff3b8bbb9`. Its first NodeRef barrier at `[596,600)` is historical; receiver-method admission now advances past that header.

**Historical visibility-receiver-method source closure:** The fresh `visibility-receiver-method-source-v1` closure contains 58 pin-accepted sources / 630,561 bytes / 43,966 maximum member bytes, with 62 local edges and 7 external edges across 5 names. Candidate status is 6 Complete / 51 Unsupported / 1 Rejected, preserving the six prior Complete paths; all full-source AST parity and full-projection fields remain open. Manifest file SHA-256 is `69143d40e5ae354316db67e456faf5da4650c3a991092a0daf2a8c673a49cf0d`, embedded manifest identity `4375df28efd3fd8895c9a513084f8d865b1c62e528ceff6fe807c5c9fdc3d445`, closure identity `9d7a5ac6bc3f6ba62e7c6114864db58c9277ec1ba4a55f1c81314adff3ddd638`, and result SHA-256 `2871764910f41a1feb287830c9b7ff89ebac9336c7fc9c8f91585503cc1a6c2a` ([visibility receiver evidence](.landmark/evidence/visibility-receiver-method-syntax.json)). `src/adamas_v2/frontend/node_ref.cr` remains tree-free Unsupported at the `+=` operator in `@@next_nonce += 1_u64`, bytes `[770,772)`, with unchanged SHA-256 `82096e23a9b2ad396467ef1a5953e2e4d1f14ef6a36c19146f146b3d689b8fa8`; this class-variable `OpAssign` is admitted only as a method statement or local-assignment RHS. `nominal_prefix_resolver.cr` remains Rejected at `[783,789)` with “expected a method name after .”. The next pin corpus is PROPOSED and unmeasured; this status does not admit another implementation slice. Keep full Crystal/stdlib compatibility and `S0 → S1 → S2 → S3` open.

**Historical whole-source frontier:** The earlier visibility-receiver-class-variable-source-v1 status-only comparison contained 59 Pin-accepted sources / 636,343 bytes. Candidate status was 7 Complete / 52 Unsupported / 0 Rejected; all full-source AST parity and projection fields were open. Manifest file SHA-256 1cff7937c68c6a29f2f84451bc801506365399edca934677a7862d017adf04a4, embedded identity 4415727da3e0a52df81c4c104fe9e8b15e2c84097089206f7cd9e5e2e8803034, closure SHA-256 2dee7ad13acb5100760d4a6e67536a788d1e9101dc12e28cea48184137f4d2db, and result SHA-256 ae693db8ee89eb283bef9cc35704feaf79bf36e4740e667140265aa9d37454a9 remain historical evidence. The witness nominal_prefix_resolver.cr advanced from Rejected to Unsupported at [790,791); node_ref.cr was Complete by status only. This snapshot is superseded by the current receiver-shorthand closure below.

**Previous syntax slice:** Visibility-wrapped `self` ClassVariable `OpAssign` is **VERIFIED for bounded syntax and selected projection only**. The Adamas v2 explicit 45-file public-spec roster passed 825 examples with pinned Crystal 1.21.1; focused/owner (62), native fail-closed (33), 12-file format, and closure-harness (47) gates passed. Pin accepted 17/17 inputs; seven selected AST pairs match exactly (84 Pin nodes / 125 candidate references), ten projector falsifiers and owner-certificate identity checks pass, and the legacy selector preserves its denial (nine pairs / 70 nodes). The exact two-statement `issue_nonce` AST remains guard-only. That increment's 59-source status snapshot was 7 Complete / 51 Unsupported / 1 Rejected; it is historical and is superseded by the historical keyword-member census above and the current receiver-shorthand census below. Root's adversary assessment is ROBUST within the stated boundary. Update semantics, native OpAssign support, full-source parity, full Crystal/stdlib compatibility, runtime, and bootstrap remain open ([SDD](docs/VISIBILITY_RECEIVER_CLASS_VARIABLE_SDD.md), [plan](docs/VISIBILITY_RECEIVER_CLASS_VARIABLE_IMPLEMENTATION_PLAN.md), [evidence packet](.landmark/evidence/visibility-receiver-class-variable-op-assignment.json)).

**Historical verified syntax slice — receiver shorthand block:** **VERIFIED for bounded syntax and selected projection.** The admitted form is the sole parenthesized receiver-call argument in direct method-body expression/assignment slots under an unwrapped `def name` header. The original 0ad8 report records 11 selected Pin ASTs (205 nodes), two Complete controls, and owner/source/marker/placeholder/allocator/selector falsifiers. The current recheck against the pre-change HEAD candidate matches eight of those historical Pin ASTs and retains three `NamedCallSourceIndexUnavailable` refusals unchanged from that baseline; it does not reconfirm all 11 original candidate pairs. Focused (33), native fail-closed (36), exact 16-file format, and Adamas v2's explicit 48-file public-spec roster (865 examples) passed with pinned Crystal 1.21.1 in the original report. At that captured source state, the 61-source status-only closure is 7 Complete / 54 Unsupported / 0 Rejected; `nominal_prefix_resolver.cr` stops at `[914,921)` (`private`) with no AST. This historical status result is not whole-source parity and is superseded by the later private-abstract source census. That qualification bound precommit HEAD `0ad8e2cbfbc8cfc4a7e8b076c5325476f0415060`; refresh closure and affected checker evidence after commit because HEAD/worktree identity is part of validation. Semantics, native execution, full Crystal/stdlib compatibility, runtime, and `S0 → S1 → S2 → S3` remain open ([SDD](docs/RECEIVER_SHORTHAND_BLOCK_SDD.md), [plan](docs/RECEIVER_SHORTHAND_BLOCK_IMPLEMENTATION_PLAN.md), [evidence packet](.landmark/evidence/receiver-shorthand-block-syntax.json)).

**Current verified slice — grouped receiver shorthand:** The implementation extends the source-owned `&.` corridor through exact source-validated grouping and both operand slots of the 14 Pin-measured operators. The LF-gap forged-tree falsifier reproduced at `[74,75)`: the parser refused the LF, while the pre-repair owner validator accepted a rebound tree; the narrowed validator now rejects that tree. Final formatting/focused gates passed (96 examples), the public suite passed 1,893 examples across 156 specs, and the 169-source inventory returned 24 `Complete`, 144 `Unsupported`, and 1 `Rejected` with no driver errors. The final explicit-opt-in projection reports 61 exact full-AST matches and 15 rejected mutants. Root independently audited the checker output and found the result ROBUST within the bounded syntax/AST corridor; CRLF/comment correspondence outside executed cases remains untested. `LexScanCandidate.token` remains tree-free Unsupported at receiver-method named key `trivia_kind`, `[9630,9641)`; receiver-method named arguments remain outside the parser slice. The inventory is status-only, not whole-source parity; no native lowering/execution, full Crystal/stdlib compatibility, or `S0 → S1 → S2 → S3` claim is made ([current SDD](docs/GROUPED_RECEIVER_SHORTHAND_SDD.md), [projection report](</opt/mldata_ssd/adamas-v2/receiver-shorthand-binary-final-20261016-01/reports/projection-report-final.json>)).

**Current verified syntax slice — parenthesized receiver-call `do ... end` blocks:** A call with `CallForm::ReceiverParenthesized` may own the existing `CallWithBlock` wrapper with exactly `[Call, Block]` children and source-owned call, block, and wrapper spans. The focused five-spec parser/ownership selection passed 132 examples; the native slice passed 35 while explicitly refusing block lowering as `Unsupported`; pinned format checked the exact six changed `.cr` paths; and the dynamic Adamas v2 public roster passed 1,274 examples across 82 specs. Focused and native selections used a disclosed private adapter that changed only the owner selection tuple and registered its own input path; this is not canned-owner-CLI evidence. The separate root adversary review is **ROBUST only within the bounded syntax/owner/source/grant guards, explicit native refusal, and measured regression scope**. No fresh all-105 status measurement has run after this parser change; four prior source-key frontiers are regression witnesses, not a completion forecast. No whole-source AST parity, normalizer parity, block execution, runtime, general Crystal/stdlib compatibility, or bootstrap is claimed. Checkpoint09d remains the historical pre-feature source baseline ([SDD](docs/RECEIVER_PARENTHESIZED_CALL_BLOCK_SDD.md), [plan](docs/RECEIVER_PARENTHESIZED_CALL_BLOCK_IMPLEMENTATION_PLAN.md), [evidence packet](.landmark/evidence/receiver-parenthesized-call-block-syntax.json)).

**Current verified syntax slice — assignment-root same-line brace call blocks:** A source-authenticated `ParenthesizedDirect` call with one ordered argument may own a one-parameter brace `Block` with one same-line Call body, only as the root RHS of a simple local assignment directly inside an admitted receiver or childless-implicit `do/end` body under a nominal method owner. The private grant and immutable tree validator bind the assignment, enclosing block, MethodBody, and nominal MethodDef; the parser's brace lexer context is scoped and restored. Format14 checked 18 exact `.cr` paths, focused owner11 passed 190 examples, native owner12 passed 65 with inner `CallWithBlock`/`Block` lowering explicitly refused, and full02 passed 1,304 examples across 84 specs. Root's review was **ROBUST only for this bounded syntax, ownership, refusal, and regression scope**. Full01's legacy do/end diagnostic mismatch remains indexed as the falsifier that caused the conditional diagnostic fix; full02 passes. Manifest12 and checkpoint10 are pre-feature observations, not a current census. Whole-file completion, Pin parity, typechecking, execution, general Crystal/stdlib compatibility, and S0–S3 remain open ([SDD](docs/SOURCE_CLOSURE_BRACE_CALL_BLOCK_SDD.md), [plan](docs/SOURCE_CLOSURE_BRACE_CALL_BLOCK_PLAN.md), [evidence](.landmark/evidence/brace-call-block-syntax.json)).

**Current verified syntax slice — receiver-brace postfix control conditions:** A source-authenticated receiver-call brace block may be the complete condition of postfix `if`/`unless` in the measured nominal `MethodBody` statement routes. Its wrapper retains `[Call, Block]`, one simple parameter, and one same-line expression body; the source/owner validators bind the authored control, receiver, header, parameter, body, braces, and ancestry. Three retained Pin full-AST pairs matched (69 Pin nodes / 93 candidate references). The integrated execution passed 18/18 steps on the tested feature worktree containing the receiver-brace implementation and based on committed HEAD `ac9ec98bce5c814591c80ec25453dae79f907ea6`; the tested input snapshot was `8620a951f24ebc1018a9e36a98deb1ad815ade2d16285c915f602ed5a5a9dbfd`, with 2,859 bound inputs and 36 retained streams. Focused receiver-brace/elsif sets passed 20/29 examples, the full Adamas v2 repository spec roster under pinned Crystal 1.21.1 passed 1,569 examples with zero failures/errors/pending, and the case-preservation matrix remained 11 Complete / 13 Unsupported / 2 Rejected. The checker rejected 49 public artifact mutations plus a distinct 22-node synthetic caller-bound shorthand case. Root independently verified 37 source bindings, v1-v3 byte identity, and unchanged current-v4 non-coverage fields, domains, and caps; its review is **ROBUST only within this bounded syntax, selected projection, ownership, strict-wire, and refusal scope**. This is not a fresh source census or whole-source AST parity; the synthetic envelope is not verifier-produced corpus provenance. Native lowering and runtime execution remain unsupported, and full Crystal/stdlib compatibility and `S0 → S1 → S2 → S3` remain open.

**Current verified syntax slice — visibility-wrapped abstract nominal declarations:** Private/protected abstract `ClassDef` declarations and direct controls are verified only for the measured top-level/nested, struct, generic-`T`, superclass, and trivia compositions. The checker matched 18 selected Pin ASTs (75 nodes / 107 candidate refs) and rejected 26 source, owner, flag, trivia, order, selector, and projection attacks. Focused specs (40), native fail-closed guards (37), and exact four-file formatting passed. The Adamas v2 48-file child reported 883/0/0/0; its wrapper exited 1 against a stale 885 expectation, reconciled as 865 prior examples +17 nominal examples +1 native example. The captured precommit 61-source status-only census at HEAD `801b07701f6c432608e0f7c8c5d7417f710bfc33` recorded Pin 61 Accepted and candidate 7 Complete / 54 Unsupported / 0 Rejected; resolver witness UnsupportedSyntax `[1638,4724)` had no AST. A fresh strict current manifest is required after commit before using this capture as current-source qualification. The selected comparison does not establish whole-source parity. Abstract semantics, native execution, full Crystal/stdlib compatibility, runtime, and `S0 → S1 → S2 → S3` remain open ([SDD](docs/PRIVATE_ABSTRACT_NOMINAL_SDD.md), [plan](docs/PRIVATE_ABSTRACT_NOMINAL_IMPLEMENTATION_PLAN.md), [evidence](.landmark/evidence/private-abstract-nominal-syntax.json)).

**Current verified syntax slice — top-level Path receiver calls:** A simple relative single-segment `Path.member(...)` call is admitted in top-level expression-statement operands and composes with the existing scalar arithmetic grammar. Five exact Pin AST pairs (55 Pin nodes / 90 candidate references) matched; focused (17), exact four-file format, and the explicit 49-file Adamas v2 public-spec roster (900 examples) passed. The selected AST fixture covers zero arguments and one numeric argument; wrong-owner, missing-method, and wrong-arity forms are syntax controls only. A standalone `Left.answer()` source parses, while scalar lowering and native compilation fail closed without output. This does not establish semantic owner lookup, method binding, native execution, whole-source AST parity, full Crystal/stdlib compatibility, runtime, or bootstrap. The capture's 62-source manifest is bound to precommit HEAD `3969e1e9b6ef5dd0adf9058c3a33ec38d93a94a8`; it is historical input qualification, not a source-status result. Refresh and validate a current manifest after the atomic commit; preserve the old AST evidence under its original manifest ([SDD](docs/TOP_LEVEL_PATH_RECEIVER_CALL_SDD.md), [plan](docs/TOP_LEVEL_PATH_RECEIVER_CALL_IMPLEMENTATION_PLAN.md), [evidence](.landmark/evidence/top-level-path-receiver-call-syntax.json)).


**Historical verified syntax slice — `is_a?` predicate:** The bounded IsA parser, source/owner guards, fail-closed native refusal, and six selected complete-AST comparisons are **VERIFIED within rows 27–32**. Focused04 passed 29 examples, format10 checked 19 compiled paths, full07 passed 1,182 examples across 75 specs, and parity02 matched all six Pin ClassDefs (199 nodes / 298 candidate references); its projection checker passed 88 controls. The fixed-35 status-only run11 is historical: `nominal_inventory.cr` stopped at ternary `?` [4154,11450). The later measured ternary slice is current and is linked below. No whole-source parity, runtime type narrowing, general Crystal compatibility, LSP, or `S0 → S1 → S2 → S3` completion was claimed ([IsA SDD](docs/IS_A_PREDICATE_SDD.md), [plan](docs/IS_A_PREDICATE_IMPLEMENTATION_PLAN.md), [evidence](.landmark/evidence/is-a-predicate-syntax.json)).

**Current verified syntax slice — ternary expressions:** Seven selected Pin trees match exactly (206 nodes / 281 candidate references); the 81-example focused gate, 1,204-example/78-spec public suite, and exact 23-path format gate pass. Native lowering refuses Ternary with its authenticated span and no artifacts. Fixed-35 status run12 is status-only (28 Complete / 7 Unsupported / 0 Rejected): only `nominal_inventory.cr` advances to `begin` at [4927,4932), and all five production roots remain tree-free. This is not whole-production AST parity, runtime support, general Crystal 1.21.1 compatibility, or S0–S3 completion ([SDD](docs/TERNARY_EXPRESSION_SDD.md), [plan](docs/TERNARY_EXPRESSION_IMPLEMENTATION_PLAN.md), [evidence](.landmark/evidence/ternary-expression-syntax.json)).

**Current verified syntax slice — receiver-free nominal method result unions:** Flat ordered unions of direct Path arms are admitted in the final result slot of measured receiver-free nominal methods, including class, module, struct, and private visibility routes. The combined focused frontend/native gates passed 77 examples, and the public suite passed 1,905 examples across 157 spec files. Four unique Pin ASTs match exactly (71 nodes). The fresh 38-row capture is 17 `Complete` / 17 `Unsupported` / 4 `Rejected`: the 17 `Complete` rows comprise 16 regular expected rows plus the separately tracked production-source witness. A private Path-result control matches actual-HEAD projector AST/ref output; it does not claim Pin equality because the existing numeric-node field mismatch is outside this slice. Receiver-method named-key support is the next frontier; native execution, type semantics, whole-source parity, general Crystal compatibility, and bootstrap remain open. Evidence is scoped to the frozen source/spec/checker/fixture inputs and pinned compiler profile; refresh the focused, public, and projection gates when any of those inputs change ([SDD](docs/NOMINAL_METHOD_RESULT_UNION_SDD.md), [projection evidence](</Volumes/Nata's Data/MLData/adamas-v2/union-method-result-preservation-20261016-07/final-checker-evidence.json>)).

**Current verified syntax slice — named calls in nominal receiver methods:** The parser admits parenthesized identifier-key calls in the measured direct `def self.name` body routes for class, module, struct, private, and protected owners, with typed live positional parameters and explicit `: self`; a separate semicolon-line probe also parsed Complete. Ten selected raw-schema1 full-root Pin AST comparisons matched (118 Pin nodes), and the selector/source-owner falsifiers passed. Three constant-key, string-key, and command-style controls remain tree-free Unsupported. The focused gate passed 15 examples, the dynamically discovered public suite passed 1,914 examples across 159 specs, and the native guard confirmed `UnsupportedSyntax` with no output or staging while preserving an existing destination marker. The 169-source status inventory is 26 Complete / 1 Rejected / 142 Unsupported; the 38-row regression inventory is 17 Complete / 4 Rejected / 17 Unsupported. `lex_scan_candidate.cr` became Complete in the candidate capture, but the Pin full-AST emitter stops at unimplemented `Crystal::EnumDef` serialization, so this is not whole-file AST parity. The raw-schema1 fixture projection does not claim V5 VerifiedView/CaptureRunner provenance. A separate V5 source-closure checker still stops before projection because the clean-HEAD `syntax_tree_validator.cr` hash (`4a2433ef6072b44852ce5f5d62accc4605e406f7d09232551a753f9bdee80dda`) differs from its stale binding; no V5 source-closure claim is made. Root's adversary verdict is ROBUST within direct-self frontend ownership and the declared raw-schema1 projection scope. Native lowering/execution, method semantics, full-source parity, general Crystal/stdlib compatibility, and bootstrap remain open ([evidence packet](.landmark/evidence/receiver-method-named-call-syntax.json), [source freeze](</opt/mldata_ssd/adamas-v2/receiver-named-method-call-20261016-01/reports/receiver-named-final-source-freeze-20261016.json>), [cleanup manifest](</opt/mldata_ssd/adamas-v2/receiver-named-method-call-20261016-01/reports/cleanup-manifest.json>)).

**Current verified separator extension — decimal `_i64`:** One underscore strictly between decimal digits is admitted in the explicit `_i64` family; normalized signed text removes separators, and checked Int64 bounds, source span, Decimal payload, and token edges remain enforced. The focused gate passed 164 examples; projection checked 12 positive/control rows, 20 semantic refusals, 9 boundary refusals, and 3 preservation controls; the candidate matrix matched 16/16 semantic rows; the exact 170-spec roster passed 2,150 examples with 0 failures/errors/pending. The native guard refuses `_i64` before Int32 narrowing while preserving `42`; root's adversary verdict is ROBUST within this frontend/projection/native-refusal scope. The unchanged product CLI still refuses bare `20_000` at `bin/adamas-v2.cr` bytes `[1037,1465)`, before native output. This is not native Int64 execution, full-source/full-language compatibility, or S1/bootstrap. See [full-run record](</opt/mldata_ssd/adamas-v2/typed-integer-literals-20261017-01/verification-01/runs/green-20261017T193419.645498Z/reports/final-summary.json>), [candidate matrix](</opt/mldata_ssd/adamas-v2/typed-integer-literals-20261017-01/verification-01/runs/candidate-20261017T193346.235557Z/reports/candidate-matrix.json>), and [product CLI result](</Volumes/Nata's Data/MLData/adamas-v2/proc-body-begin-rescue-20261017-01/oracle-review-01/product-cli-probe/runs/product-cli-20261017T192903.152083Z/reports/product-cli-result.json>). Relevant source/tool changes decay these results and require affected gates to be refreshed.

**Current verified slice — bare signed decimal integer literals:** Complete canonical contiguous or grouped signed decimal tokens through Int64 preserve authored sign and exact source span, normalize by removing separators, and project `i32` or `i64` by signed magnitude. The focused gate passed 316 examples across 15 spec files; bare projection passed 16 positive, 36 refusal, 17 boundary-control, and 2 suffix-control rows. The exact 170 tracked-spec baseline plus two new specs (172 files) passed 2,185 examples with zero failures/errors/pending. The 31-row candidate matrix was independently audited; its v7 raw output is byte-identical to the audited v6 matrix. Root's review is **ROBUST only for the bounded frontend/projection/native-Int32 and pre-output wide-refusal scope**. At the earlier capture the actual CLI refused at `bin/adamas-v2.cr` `[103,1417)` in the enclosing receiver-parenthesized call-form guard; this is now historical because the nominal receiver-call slice below passes that boundary. The earlier `_i64` bare-`20_000` barrier `[1037,1465)` is also historical. The focused, candidate, and full v7 runs share repository-input-manifest SHA-256 `07aa4cbdb314629ce8feaa6367061ebd9cb779caa7f7028576c312094402e6df` for 1,177 declared repository inputs; eight tool inputs were bound separately by a stable tool manifest. These are declared input rosters, not a complete process-read closure. See the [full-run receipt](</opt/mldata_ssd/adamas-v2/bare-decimal-literals-20261017-01/verification-01/runs-gc-v7/green-20261017T205531.913008Z/steps/full-spec-roster/step-result.json>) (SHA-256 `65dbaaf56c87f74205185426c47ef7eb16d1eef8752f8e9d820daa0d32cf6185`), [candidate audit](</opt/mldata_ssd/adamas-v2/bare-decimal-literals-20261017-01/verification-01/root-candidate31-semantic-audit.json>) (SHA-256 `ddf572355a50a9817694fc3a7d6cd0c9f3b057ee09bb8ba0e9c21b98120e93e9`), [actual CLI result](</opt/mldata_ssd/adamas-v2/bare-decimal-literals-20261017-01/verification-01/product-cli-probe-adapted-01/runs/product-cli-20261017T205517.992229Z/reports/product-cli-result.json>), and [final root review](</opt/mldata_ssd/adamas-v2/bare-decimal-literals-20261017-01/verification-01/root-final-bare-decimal-review.json>) (SHA-256 `bd52b781d2bd2bfa9b9addb2e1b4ca335d17df8f86717169e43e6125914493e4`). Relevant scanner/parser/decoder/source-layout/native-guard/projection/test/tool or pinned-compiler changes decay the affected evidence and require gate refresh. Native `i64` execution, semantic type inference, whole-source AST parity, full Crystal/stdlib compatibility, and S1/bootstrap remain open ([SDD](docs/BARE_DECIMAL_LITERAL_SDD.md), [implementation record](docs/BARE_DECIMAL_LITERAL_IMPLEMENTATION_PLAN.md)).

**Historical verified syntax slice — nominal receiver call on assignment RHS (superseded for ordinary expressions below):** The bounded parser admits a relative Path receiver-parenthesized call exactly as a local-assignment RHS directly in a module/class/struct body, including one narrowly owned named Proc argument. V7 formatting passed for seven production paths plus the focused spec; the focused spec passed 12 examples, and the exact 173-spec roster passed 2,197 examples (0 failures/errors/pending). Root's final review is ROBUST within exercised syntax, source geometry, and preserved-guard cases. The unchanged actual CLI passes the earlier `[103,1417)` boundary and then refuses with ParseFailure at `bin/adamas-v2.cr` `[1426,1459)`, line 42, column 8, on `command.run(ARGV, STDOUT, STDERR)`; native compilation is not reached and no native output files are produced. The two span-forgery controls use existing method-context positional-Proc donors; the class-under-block concern was static-only. The 1,307-input declared superset is not a complete process-read closure. See the [focused receipt](</opt/mldata_ssd/adamas-v2/nominal-receiver-call-rhs-20261017-01/verification-07/runs-gc-v1/green-20261017T215721.506360Z/steps/focused-spec/step-result.json>) (`06be332b0841ec673e189fe18b135df8d18d13e3fca7c5e611ff5479f78a73ef`), [full receipt](</opt/mldata_ssd/adamas-v2/nominal-receiver-call-rhs-20261017-01/verification-07/runs-gc-v1/green-20261017T215745.218947Z/steps/full-spec-roster/step-result.json>) (`0f18a276442ab44f43fa3f42f3860a34b00dedd5756e6ce610de7b411f1999ff`), [actual CLI receipt](</opt/mldata_ssd/adamas-v2/nominal-receiver-call-rhs-20261017-01/verification-07/runs-gc-v1/product-cli-20261017T221822.861373Z/steps/product-cli/step-result.json>) and [raw stdout](</opt/mldata_ssd/adamas-v2/nominal-receiver-call-rhs-20261017-01/verification-07/runs-gc-v1/product-cli-20261017T221822.861373Z/steps/product-cli/stdout.bin>) (SHA-256 `e546008411c84379e54e49ede27b7590f7963e7c5a0a11e103a8ec762218db40`), and [root review](</opt/mldata_ssd/adamas-v2/nominal-receiver-call-rhs-20261017-01/verification-07/root-final-nominal-review.json>) (SHA-256 `27472b28247c9a60a59838089dd295390ec0cf96190e2da8884a523432f11fcf`). No call semantics, native behavior, Pin AST parity, full Crystal compatibility, or S1/bootstrap is claimed. Relevant source, spec, verifier, declared-input, or pinned-compiler changes decay this result and require affected gates to be refreshed.


**Historical nominal-expression boundary:** Recursive parenthesized receiver calls and relative Path atoms passed the nominal-body ordinary-expression walk, including initialized local receivers and the CLI-shaped `exit(command.run(ARGV, STDOUT, STDERR))` fixture. The 19-example focused gate, 74-example combined focus, six-path formatter, and literal 174-spec / 2,208-example full suite passed with zero failures/errors/pending. Root review was ROBUST only for that syntax admission and exercised guard preservation. Frozen product/spec bytes were rechecked at base HEAD `8d39d0018545ff246d6458d3ba356edf323c7133`; 552 declared source/test/config rows plus seven tool rows were not a complete process-read closure. That unchanged CLI capture refused with `ProcLiteral is outside an admitted expression owner` at `[131,133)`, the callback arrow on line 5. The Proc-body named-call entry below records the later owner-route extension. See [SDD](docs/NOMINAL_RECEIVER_EXPRESSION_SDD.md), [historical full receipt](</opt/mldata_ssd/adamas-v2/closure-verification-20261018-01/runs/green-20261018T010410.973492Z/steps/full-spec/step-result.json>), and [historical CLI refusal](</opt/mldata_ssd/adamas-v2/closure-verification-20261018-01/runs/product-cli-20261018T010704.539839Z/steps/product-cli/stdout.bin>).

**Temporary-storage boundary (2026-10-18):** Project `.cache` resolves to `/Volumes/Nata's Data/MLData/adamas-v2/cache-20261016-8a16db57` under logical `/opt/mldata_ssd/adamas-v2/`. Verification HOME/TMPDIR/TMP/TEMP/CRYSTAL_CACHE_DIR are external too. Remove only task-owned completed per-run home/tmp/compiler-cache roots, including generated `.bc`/`.o`, after child reap, stream EOF, absent process group and open-handle checks; retain raw streams, receipts, inputs and runners. The nominal-expression/HIR focused-run cleanup removed 385,338,402 logical bytes in 26,686 files, almost all `.bc`/`.o`, while preserving its retained evidence ([receipt](</opt/mldata_ssd/adamas-v2/cleanup-receipt-nominal-variable-call-project-hir-20261018.json>)). The final format/spec/CLI environments subsequently removed another 205,157,692 logical bytes in 12,257 files; their 47 retained evidence files matched before/after ([receipt](</opt/mldata_ssd/adamas-v2/closure-verification-env-cleanup-receipt-20261018.json>)). The primary SSD had 312 GiB free at observation; this is free space, not measured space reclaimed by those cleanups. Recheck mounts and actual free space before new large runs.


**Current Project HIR inventory boundary:** The already authenticated captured local closure may contribute multiple units and requires, including dependency requires, without the earlier exact two-unit/one-path/one-call limits. Multiple direct public zero-argument `self` methods and zero/multiple supported root calls are admitted. Inventory order uses `(workspace_id, uri, resolution_root_id)` then declaration order; binding order uses root AST order. Construction rejects duplicate signature keys, dependency calls, unsupported owners/members/arity, and invalid capture/nominal authority. Result identity remains annotation-only and bodies remain owned syntax handles. The 20-example focused gate, combined six-path format/74-example focus, and literal 174-spec / 2,208-example full suite passed. Root review is ROBUST within this declaration-fact and annotation-binding scope, including capture validation and hash/equality consistency; same-lineage worker review is correlated. Final product/spec bytes match the combined frozen source state at base `8d39d0018545ff246d6458d3ba356edf323c7133`; docs were updated after those runs. Refresh affected gates on HIR, capture, nominal-index, bound source/spec, runner, or toolchain changes. Its CLI observation refusing the ProcLiteral at `[131,133)` is historical; the later Proc-body named-call entry below is the current frontend slice. General inference, generic specialization, HIR/MIR lowering, native consumers, memory/ABI, LSP, and S1 remain open ([current SDD](docs/PROJECT_HIR_CLOSURE_SDD.md), [focused receipt](</opt/mldata_ssd/adamas-v2/project-hir-closure-20261018-01/reports/project-hir-green-04.json>), [full receipt](</opt/mldata_ssd/adamas-v2/closure-verification-20261018-01/runs/green-20261018T010410.973492Z/steps/full-spec/step-result.json>)).

**Current Proc-body named-call boundary (2026-10-18):** Direct and receiver-parenthesized named calls, including receiver chains with relative `Path` receivers, are admitted only in an authenticated ordinary typed Proc body. Source bytes reconstruct complete calls and arguments; exact slots, spans, order, occurrences, owners, and local bindings remain checked. Focused verification passed 169 examples; the final full roster passed 2,219 examples across 175 unique specs with zero failures/errors/pending. Root review is ROBUST within this exercised syntax and owner-guard scope. These runs used base HEAD `c97c5096c64a76b66269f99d8dbc5257a6e7a6a5` with the declared feature worktree bytes; the 554 repository and seven tool before/after input manifests stayed stable and are not a complete process-read closure ([repository inputs](</opt/mldata_ssd/adamas-v2/proc-body-named-call-20261018-01/final-verification/runs/green-20261018T014105.699427Z/inputs/repo-inputs-after.json>), [tool inputs](</opt/mldata_ssd/adamas-v2/proc-body-named-call-20261018-01/final-verification/runs/green-20261018T014105.699427Z/inputs/tool-inputs-after.json>)). In the fresh unchanged product CLI capture, the entry source passed root-unit parsing; the default local-only profile (`max_units=8`, `max_require_edges=16`, no pinned profile) then stopped source-closure discovery on two unresolved `sync/mutex` dependencies, seven source-unit-budget refusals, and one require-edge-budget refusal. Native compilation was not reached and no native output files were produced. This does not establish call semantics, type checking, native behavior, full Crystal/stdlib compatibility, or S1/bootstrap. Refresh affected format/focused/full/CLI gates after changes to the parser, source index, owner validators, Proc binding, declared inputs, verifier, or compiler toolchain. See the [SDD](docs/PROC_BODY_NAMED_CALL_SDD.md), [focused receipt](</opt/mldata_ssd/adamas-v2/proc-body-named-call-20261018-01/verification-03/runs/green-20261018T013741.703438Z/steps/focused-specs/step-result.json>), [full receipt](</opt/mldata_ssd/adamas-v2/proc-body-named-call-20261018-01/final-verification/runs/green-20261018T014105.699427Z/steps/full-spec/step-result.json>), and [actual CLI receipt](</opt/mldata_ssd/adamas-v2/proc-body-named-call-20261018-01/final-verification/runs/product-cli-20261018T014335.817476Z/steps/product-cli/step-result.json>).

**Proc-body run cleanup (2026-10-18):** Two root-audited cleanup receipts removed 18,017 files totaling 291,305,395 logical bytes from task-owned environments; retained evidence inventories remained unchanged. The first receipt records a post-delete strict inventory-reporting error after all 12 guarded targets were removed; the second cleanup completed normally. See [cleanup v1](</opt/mldata_ssd/adamas-v2/proc-body-named-call-20261018-01/cleanup-v1/recovery-receipt.json>) (SHA-256 `3a5258bcde3bb4c5324384003a70ec090facf4ceec4c52ad4112ad89aefe8176`) and [cleanup v2](</opt/mldata_ssd/adamas-v2/proc-body-named-call-20261018-01/cleanup-v2/receipt.json>) (SHA-256 `6291830ed548d3ae8dcf664c29ddc839f097ebe6ac565bc1d5df0d3159de80f6`).

**Current CompileSession diagnostic boundary (2026-10-18):** At commit `a85c84d`, direct CompileSession diagnostics loaded pinned Crystal 1.21.1. Parse budget remained `128/20000/256`; finite closure caps were 4,096 units, 8,192 edges, depth 4,096, 512 KiB/file, and 32 MiB total. Result: `Stable / Rejected / NotReady`, 174 units/174 parses, 27 Complete/147 Unsupported, and 172 local + 2 pinned observed edges resolved. Discovery follows only Complete parsed units: this is not full reachable closure, grammar coverage, ProductCompiler/native verification, or S1. First local diagnostic: `decimal_integer_digits.cr` `[814,2402)`; first pinned diagnostic: `sync/mutex.cr` `[544,551)`. Root audited 191 repo inputs, five tool inputs, and the probe as stable; this declared set is not complete process-read closure. The `-01` attempt failed at probe-wrapper import before target observation. See [raw stdout](</opt/mldata_ssd/adamas-v2/source-closure-frontier-20261018-02/runs/compile-session-20261018T021152.867055Z/steps/compile-session-probe/stdout.bin>) and [step receipt](</opt/mldata_ssd/adamas-v2/source-closure-frontier-20261018-02/runs/compile-session-20261018T021152.867055Z/steps/compile-session-probe/step-result.json>).

**Source-closure diagnostic cleanup (2026-10-18):** Guarded `-02` cleanup removed 2,234 generated files / 30,663,077 logical bytes (1,116 `.bc`, 1,116 `.o`) and preserved 15 evidence files. See the [cleanup receipt](</opt/mldata_ssd/adamas-v2/source-closure-frontier-20261018-02/cleanup-v1/receipt.json>). The full `S0 → S1 → S2 → S3` objective remains active; this diagnostic does not advance it to S1.

**Decimal UInt8 syntax (2026-10-18):** Explicit decimal `_u8` preserves range, spelling, span, and a distinct kind; native lowering refuses it. Five focused examples, 19 projection controls, three Pin AST comparisons, twelve-path formatting, and the 176-spec / 2,224-example suite pass. Root review is ROBUST within these exercised boundaries. The related tuple test now authenticates source markers instead of a stale absolute offset. The [SDD](docs/DECIMAL_UINT8_LITERAL_SDD.md) links raw receipts and decay conditions. Frozen V5 capture support, native UInt8, and S1 remain open. Next: apply and verify the external Case-in-While draft at `/opt/mldata_ssd/adamas-v2/case-when-while-body-20261018-01/pending/while_body.patch` after this atomic commit; its earlier RED is retained. Do not overwrite the UInt8 parser changes with the shadow parser.

**UInt8 verification cleanup (2026-10-18):** Seven completed environments were removed: 14,494 files / 271,916,654 logical bytes, including 7,242 `.bc` and 7,242 `.o`. Root authenticated the [receipt](</opt/mldata_ssd/adamas-v2/decimal-u8-final-verification-20261018-03/cleanup-v1/cleanup-receipt.json>), absent roots, and all 46 retained evidence hashes. An empty unreceipted preflight environment remains. Logical byte totals are not measured physical space reclaimed.

**Case in an ordinary method While body (2026-10-18):** A direct Case statement is admitted in a While body only for the authenticated receiver-free nominal method route. This composes with a nested Case in an outer Case arm's If body; generic While → If → Case remains unsupported. Direct While edges require a Case child, with no inherited Case-arm grant for arbitrary descendants. Verification-11 RED14 exposed the nested composition error; Verification-12 passed six-path formatting and the focused Case plus loop-transfer gate (46 examples: 15 Case, 31 controls). Final verification-02 passed six-path formatting and all 177 explicit specs (2,239 examples, 0 failures/errors/pending) at base HEAD `55d01a9076fd812be07fc4717d19728087e466c8`. Its 203 declared repository inputs were unchanged; this is not a complete process-read closure. This is syntax/ownership evidence only, not arbitrary forged-tree rejection, Pin AST parity, Case semantics, native execution, full Crystal compatibility, or S1/bootstrap. See [SDD](docs/CASE_WHEN_WHILE_BODY_SDD.md), [RED14 receipt](</opt/mldata_ssd/adamas-v2/case-when-while-body-20261018-01/verification-11-red/steps/nested-composition-red/step-result.json>), [focused receipt](</opt/mldata_ssd/adamas-v2/case-when-while-body-20261018-01/verification-12-green/steps/focused-specs/step-result.json>), [full receipt](</Volumes/Nata's Data/MLData/adamas-v2/case-when-while-final-verification-20261018-02/steps/full-spec/step-result.json>) (SHA-256 `5210ef82adb0e4eb11389c87d8c076f646b5967f0140d4a3c59ce153bde7da2f`), and [gate report](</Volumes/Nata's Data/MLData/adamas-v2/case-when-while-final-verification-20261018-02/reports/final-gate.json>) (SHA-256 `54bd59985436455ae049697a8e7e2cb04f5c78db6700e068c959f7eb5b02bc48`). Relevant parser, owner validator, spec, declared-input, verifier, or compiler changes decay this result and require affected gates to be refreshed.

**CompileSession source-closure frontier after Case-in-While (2026-10-18):** At feature commit `392df3c1c47c87b898ade3677f11e213ea511318`, the fresh direct CompileSession probe was `Stable / Rejected / NotReady`: 175 observed units parsed, 28 Complete and 147 Unsupported; 173 local and two pinned edges resolved. Discovery followed only Complete units; ProductCompiler/native was not invoked. The first local unsupported range is `decimal_uint8_literal.cr` `[1514,1515)`, the dot in `when .malformed?`; the first pinned range is `sync/mutex.cr` `[544,551)`, `include Lockable`. Root rechecked the 192 declared repository and five tool inputs; that roster is not a complete process-read closure. See [probe report](</opt/mldata_ssd/adamas-v2/source-closure-frontier-20261018-03/runs/compile-session-20261018T034543.226380Z/reports/probe-report.json>) (SHA-256 `a9e3ff156b83a13776b1d3c9a6778f9e5954086ce82735870cfb0fc6b20c85c7`), [step receipt](</opt/mldata_ssd/adamas-v2/source-closure-frontier-20261018-03/runs/compile-session-20261018T034543.226380Z/steps/compile-session-probe/step-result.json>) (SHA-256 `3ae2773edb72b31c43e21bb8683cd1dc1744c931a1c9155cadad5cd34e3ac49a`), and [raw stdout](</opt/mldata_ssd/adamas-v2/source-closure-frontier-20261018-03/runs/compile-session-20261018T034543.226380Z/steps/compile-session-probe/stdout.bin>) (SHA-256 `6d1cd5f851cf3f36bcb053fc12e09486f5a57441b0aeb3dd495fad9c6131f06e`). Next, test Crystal implicit-receiver predicates in `when` while retaining the pinned `include Lockable` barrier. This is a bounded diagnostic, not full closure, grammar coverage, Pin AST parity, or S1; parser/source or toolchain changes require a fresh probe.

**When implicit receiver syntax (2026-10-18):** Ordinary root selectors and positional parenthesized arguments in subject-bearing When conditions use a dedicated zero-width dot marker with exact Call → WhenHeader → WhenArm → Case ownership. Named arguments remain Unsupported because their existing index requires a source-owned receiver span; specialized forms, chains, tuple subjects, V5 representation, and native Case semantics are not added. Seven-path formatting, 8 focused examples, 82 preservation examples, and all 178 explicit specs / 2,247 examples pass (0 failures/errors/pending) at base `9d92ee7503546b9bb8870403dc8a215f26f5f091` plus the frozen feature bytes. Root authenticated raw outputs/lifecycle and 206 declared input hashes; this is not process-read closure. Root adversary verdict: ROBUST within the exercised parser/source-shape/direct-owner/scalar-refusal scope. See [SDD](docs/WHEN_IMPLICIT_RECEIVER_SDD.md) and [full receipt](</opt/mldata_ssd/adamas-v2/when-implicit-receiver-final-verification-20261018-01/steps/full-spec/step-result.json>) (SHA-256 `909fe75d2d544e42b34ef618dfc611dd4f3203811b1987db67b7c5add65d2fbf`). Parser/owner/span/spec/toolchain changes require affected checks to be refreshed. The -03 source frontier is historical; the post-commit -04 result below supersedes the prepared diagnostic step. No S1 exists; the S0 → S1 → S2 → S3 goal remains active.

**CompileSession source-closure frontier after When implicit receiver (2026-10-18):** At feature commit `1206e47165aab6f9141a1e9f367f70c31e42a2e2`, the one-shot direct CompileSession capture was `Stable / Rejected / NotReady`: 175 observed units (29 Complete, 146 Unsupported), with 173 local and two pinned require edges resolved. Discovery follows Complete units only; this is not the full reachable closure, a grammar-coverage percentage, ProductCompiler/native evidence, or S1. Relative to -03, `decimal_uint8_literal.cr` changed from Unsupported to Complete. The first reported local diagnostic is the assignment-RHS `if` in `decimal_int64_literal.cr` `[1865,1867)`; the first pinned diagnostic remains `sync/mutex.cr` `[544,551)`, `include Lockable`. The `128/20000/256` parse limits and `4096`-unit, `8192`-edge, `4096`-depth, `512 KiB`-file, and `32 MiB` aggregate caps are unchanged. Root audited all 193 declared repository rows, five tool rows, and the probe as unchanged; the 189-file `src/bin` inventory and these declared inputs are not a complete process-read closure. ProductCompiler and native compilation were not invoked. See the [probe report](</Volumes/Nata's Data/MLData/adamas-v2/source-closure-frontier-20261018-04/runs/compile-session-20261018T042905.491955Z/reports/probe-report.json>) (SHA-256 `5278a86b2b0a584474fd0fbf793ba030c5f494e33c7c1b635fdb2d13e346bc6a`), [step receipt](</Volumes/Nata's Data/MLData/adamas-v2/source-closure-frontier-20261018-04/runs/compile-session-20261018T042905.491955Z/steps/compile-session-probe/step-result.json>) (SHA-256 `c065f4ae82c7cbe8b1901dd7ed6e75cc3a8c8c453d11b4956738bd9a1254cf4a`), [raw stdout](</Volumes/Nata's Data/MLData/adamas-v2/source-closure-frontier-20261018-04/runs/compile-session-20261018T042905.491955Z/steps/compile-session-probe/stdout.bin>) (SHA-256 `21714a2b07dae153941a1a7bcd37d2df21f71c8b7a6ec062c9563a3b0131f4b9`), and [raw stderr](</Volumes/Nata's Data/MLData/adamas-v2/source-closure-frontier-20261018-04/runs/compile-session-20261018T042905.491955Z/steps/compile-session-probe/stderr.bin>) (SHA-256 `0ea1331ee0496a6ddd3c7193705423e588e44bc9ec8d582ee42bca89da254677`). The supervisor-guarded cleanup removed the sole run environment: 2,240 files / 30,787,461 logical bytes; see [cleanup receipt](</Volumes/Nata's Data/MLData/adamas-v2/source-closure-frontier-20261018-04/runs/compile-session-20261018T042905.491955Z/reports/cleanup-receipt.json>) (SHA-256 `64f9328f0b584b5e2c4193a024f0b23780ba413b74ccee3883d4326d24d533c3`). These are logical file bytes, not measured physical space reclaimed. The preceding full-gate cleanup removed 5,629 files / 111,239,922 logical bytes (2,813 `.bc`, 2,813 `.o`) and retained 13 evidence hashes; see [cleanup receipt](</opt/mldata_ssd/adamas-v2/when-implicit-receiver-final-verification-20261018-01/cleanup/environment-cleanup.json>) (SHA-256 `24dcd1067cbd62bccd1c9ce894ee2d20f0278893216cd082ec37ea5ccb6a183f`). Refresh this diagnostic after parser/source, pinned-toolchain, CLI-budget, or declared-input changes; the S0 → S1 → S2 → S3 goal remains active. That proposed Case-arm RHS-If probe was completed; the following entry records its measured parser progress and the remaining frontier.

**Case-arm assignment-RHS `if` and CompileSession frontier (2026-10-18):** The bounded parser/owner slice admits a complete assignment-RHS value-`if` as a direct WhenBody/final ElseArm statement through exact repeated Case-arm edges ending in the existing authenticated direct-self nominal method. The 55-example focused gate, six-path formatting, and all 179 literal specs / 2,252 examples passed with zero failures/errors/pending; root adversary review was ROBUST within the exercised parser, source/owner forgery, and preserved-guard scope. The fresh CompileSession capture advanced the unchanged `decimal_int64_literal.cr` unit from Unsupported `[1865,1867)` to Complete. It remained `Stable / Rejected / NotReady`: 176 units (30 Complete / 146 Unsupported), 174 local + 2 pinned require edges resolved, and 64 of 146 diagnostics retained (`truncated=true`). The child exited naturally in 6,560 ms; it was reaped, streams reached EOF, and process group 47445 was absent. ProductCompiler/native was not invoked. Root audited 194 declared repository rows, five tool rows, and the captured unit identities; this is not complete process-read closure. See the [Case-arm RHS-If SDD](docs/CASE_ARM_ASSIGNMENT_RHS_IF_SDD.md), [focused receipt](</opt/mldata_ssd/adamas-v2/case-arm-assignment-rhs-if-20261018-01/verification-retry-02/steps/green-focused-spec/step-result.json>) (SHA-256 `6366a252469e70fd5eaa67d3e274ec9c893291ea9bb637052f07b02ee0361a7d`), [full receipt](</opt/mldata_ssd/adamas-v2/case-arm-assignment-rhs-if-20261018-01/verification-retry-02/steps/full-spec/step-result.json>) (SHA-256 `99c92ab83c22e29eff34eb9131c5bdefdf4f22645b8f5e0e31547b81f96b71d7`), [CompileSession report](</Volumes/Nata's Data/MLData/adamas-v2/source-closure-frontier-20261018-05/runs/compile-session-20261018T051448.456931Z/reports/probe-report.json>) (SHA-256 `06fbb9debaf734c9794ce70a831d5a7ac3d8e033a8f0a7f356f9261926ea5306`), [step receipt](</Volumes/Nata's Data/MLData/adamas-v2/source-closure-frontier-20261018-05/runs/compile-session-20261018T051448.456931Z/steps/compile-session-probe/step-result.json>) (SHA-256 `48200ff59525cb9c39b1b44bc52253a98bbfd589e341c751fc4853119536c9b2`), and [raw stdout](</Volumes/Nata's Data/MLData/adamas-v2/source-closure-frontier-20261018-05/runs/compile-session-20261018T051448.456931Z/steps/compile-session-probe/stdout.bin>) (84,039 bytes; SHA-256 `46b4084b6b5ba94eba6d052651e248295c1c52625f41d96355f4367d96461e46`). The new helper remains Unsupported at `[979,981)`; the first reported local diagnostic is now `lex_item.cr` `[729,734)`, and pinned `sync/mutex.cr` `[544,551)` (`include Lockable`) remains unsupported. This advances one parser unit only: no Case semantics/native support, Pin AST parity for this fixture, total source closure, ProductCompiler, V5, or S1/bootstrap is established. Parser/source, declared-input, verifier, or toolchain changes require the affected gates and probe to be refreshed.

**Parenthesized receiverless `super(...)` and CompileSession frontier (2026-10-18):** At base HEAD `40ebddf2cf99b3ef84974b1a6e0fe89203ae32b0` plus the frozen feature source/spec bytes, the bounded slice admits explicit parenthesized `super()` and positional arguments only as the sole complete expression of an unwrapped receiver-free method directly owned by a class or module. Formatting, the 102-example focused gate, and the 2,274-example full suite passed (zero failures/errors/pending); root's adversary verdict is ROBUST within the exercised parser, source/owner, receiver-preservation, and selected native-guard scope. The native route refuses the selected receiverless call before resolver lookup; no `super` runtime semantics are established. The 382 declared gate inputs were stable, not a complete process-read closure. The independent CompileSession capture was `Stable / Rejected / NotReady`: 177 observed units (30 Complete / 147 Unsupported), 175 local and two pinned require edges resolved. Compared with -05, all 176 common unit statuses are unchanged, one unit was added, and none removed. `lex_item.cr` remains Unsupported, while its first diagnostic moved from `super` `[729,734)` in -05 to the union-type `|` `[1846,1847)` in -06; pinned `sync/mutex.cr` `[544,551)` (`include Lockable`) remains the first pinned barrier. ProductCompiler/native was not invoked; this is not full source closure, grammar coverage, Pin AST parity, or S1. See the [SDD](docs/PARENTHESIZED_SUPER_SDD.md), [full receipt](</opt/mldata_ssd/adamas-v2/parenthesized-super-20261018-01/verification-green-06/steps/full-spec/step-result.json>) (SHA-256 `2658acbcea243a82a2cead0a729876a280c220ed8aa0622ae6548c7a18fe467e`), [CompileSession report](</Volumes/Nata's Data/MLData/adamas-v2/source-closure-frontier-20261018-06/runs/compile-session-20261018T125838.820936Z/reports/probe-report.json>) (SHA-256 `f084be0a65e459bb6c53ed451ef461f1d99bf469c0b7ffed017db0ad6c5eec78`), [probe receipt](</Volumes/Nata's Data/MLData/adamas-v2/source-closure-frontier-20261018-06/runs/compile-session-20261018T125838.820936Z/steps/compile-session-probe/step-result.json>) (SHA-256 `92c7312330e8493528f7a3ebc0c4a2ede5e85053a8cabcd292db8e91330f2eba`), and [probe stdout](</Volumes/Nata's Data/MLData/adamas-v2/source-closure-frontier-20261018-06/runs/compile-session-20261018T125838.820936Z/steps/compile-session-probe/stdout.bin>) (SHA-256 `17c4f844be505ac462541bd0b2af2efddfe7e3fa86b0f2e711ccb91c34f80f86`). Refresh these claims after source, parser, toolchain, or declared-input changes. The S0 → S1 → S2 → S3 goal remains active; S1 is not established.

**Stored-field flat Path union and CompileSession frontier (2026-10-18):** At base HEAD `e208ae32393cbe8c5512fb333e95d5b1bc80acee` plus frozen feature bytes bound by the [385-row declared input manifest](</opt/mldata_ssd/adamas-v2/stored-field-union-20261018-01/verification-green-06/inputs/full-spec.json>), direct nominal instance-variable fields admit flat ordered unions of two or more `Path` arms with source ownership checks. Focus: 101 examples / five specs; format: nine paths; full gate: 184 specs / 2,287 examples, zero failures/errors/pending. Root review was ROBUST for parser/public-AST scope; getter and measured `@ivar`-parameter routes remain. No semantics, layout, native, full-compatibility, or S1/bootstrap claim. See the [SDD](docs/STORED_FIELD_UNION_SDD.md).

CompileSession probe -07: `Stable / Rejected / NotReady`; 178 units (30 Complete / 148 Unsupported), 176 local + two pinned edges. All 177 common statuses remain unchanged from -06. `lex_item.cr` stays Unsupported; its diagnostic moved from the union pipe `[1846,1847)` to `[2854,2855)` (“while condition must be followed by a control separator”). `stored_field_union_owner_validator.cr` is Unsupported at `[2176,2181)`; the first pinned barrier is `sync/mutex.cr` `[544,551)` (`include Lockable`, line 18). Root rehashed 203 declared repository + five tool inputs; this is not process-read closure. See the [report](</Volumes/Nata's Data/MLData/adamas-v2/source-closure-frontier-20261018-07/runs/compile-session-20261018T142505.314162Z/reports/probe-report.json>) (SHA-256 `7209936354b44e1593c049f70688a0984aefa7167e37f19749039af4e387e586`), [receipt](</Volumes/Nata's Data/MLData/adamas-v2/source-closure-frontier-20261018-07/runs/compile-session-20261018T142505.314162Z/steps/compile-session-probe/step-result.json>) (SHA-256 `00b5cf5997f4601824c9cd0d71ed4cf19c629ad57ac7be022be5f366deb33591`), and [stdout](</Volumes/Nata's Data/MLData/adamas-v2/source-closure-frontier-20261018-07/runs/compile-session-20261018T142505.314162Z/steps/compile-session-probe/stdout.bin>) (SHA-256 `0196c2db3537e5cfcee51312dab1f01968eede0050efdee01b674f7a1911b01f`). This is not full closure or grammar coverage. The S0 → S1 → S2 → S3 goal remains active; the next falsifier is a bounded `include`-Path case at this pinned site, guided by the [include-member research note](</opt/mldata_ssd/adamas-v2/include-member-research-20261018-01/research-note.md>), without claiming mixin semantics. Refresh these observations after parser, source, declared-input, or toolchain changes.

**Direct nominal `include Path` and CompileSession probe -08 (2026-10-18):** At base HEAD `9ffdf2f1fc4fc188bbb4771a407991e7c9272414` plus the frozen Include feature bytes, direct `ClassDef`/`ModuleDef` body members admit one source-owned simple, qualified, or absolute `Path`; repeated Includes preserve order. The 13-example feature addition passed 13-path formatting, a 71-example focused gate, and the full 187-spec / 2,300-example gate with zero failures, errors, or pending examples. Root review was ROBUST within the bounded parser, immediate represented-owner, V5 rejection, and HIR/native refusal scope. V5 preserves parser `Complete` while returning `Rejected` with no candidate tree. This adds no mixin resolution, type/layout semantics, native Include execution, or complete source-closure evidence.

CompileSession probe -08 was `Stable / Rejected / NotReady`: 180 units (30 Complete / 150 Unsupported), with 178 local and two pinned edges resolved. All 178 common unit statuses were unchanged from -07; two new helper units were observed. The first pinned diagnostic advanced from `sync/mutex.cr` `[544,551)` (`include Lockable`) to the `:checked` default in `initialize` (reported range `[596,2647)` on line 20); this is a reported location, not a proven cause. The local `lex_item.cr` diagnostic remains at `[2854,2855)`, the `=` in `while current = node` on line 92. Root audited 205 declared repository rows and all 180 observed unit bytes; this is not process-read closure. See the [report](</opt/mldata_ssd/adamas-v2/source-closure-frontier-20261018-08/runs/compile-session-20261018T151829.386488Z/reports/probe-report.json>) (SHA-256 `7848164ef427c6df12a962d20943b8ec0934ac88b57380e14187c38fbeecd24e`), [receipt](</opt/mldata_ssd/adamas-v2/source-closure-frontier-20261018-08/runs/compile-session-20261018T151829.386488Z/steps/compile-session-probe/step-result.json>) (SHA-256 `e1737e17a8006593753fde2194105b916ebb4267fc826ab5b9cad939440d0f55`), and [stdout](</opt/mldata_ssd/adamas-v2/source-closure-frontier-20261018-08/runs/compile-session-20261018T151829.386488Z/steps/compile-session-probe/stdout.bin>) (SHA-256 `c2d7fefee1d2f57d68ccf35c37105809a261927ea54fe6ef2c07577f8e782816`). Next, isolate the `:checked` default as a bounded parser falsifier. The S0 → S1 → S2 → S3 goal remains active; this is not evidence of successful S1/bootstrap. Refresh after relevant parser, source, declared-input, or toolchain changes.

**Bare ASCII SymbolLiteral and CompileSession probe -09 (2026-10-18):** At base HEAD `3c567f1127b7a8dba89fb9c9d5928836af90631d` plus the frozen feature source/spec bytes, the bounded slice admits bare ASCII `:name` atoms in the measured nominal/method expression positions. The focused gate passed 69 examples across eight specs, formatting passed 34 paths, and the full gate passed 2,319 examples across 190 specs with zero failures, errors, or pending. The 395-row declared repository manifest was stable; it is not complete process-read closure. V5 serialization and selected `ScalarLowerer` entry points refuse the leaf. This establishes no symbol semantics, type inference, HIR-body refusal, native execution, full Crystal compatibility, or S1/bootstrap. See the [SDD](docs/SYMBOL_LITERAL_SDD.md), [full report](</opt/mldata_ssd/adamas-v2/symbol-literal-20261018-01/verification-green-06/reports/full-spec.json>) (SHA-256 `731378bb37f3bc61c344864706afa006d2cf4c4498f152cf875830c0c13d09c4`), and [full receipt](</opt/mldata_ssd/adamas-v2/symbol-literal-20261018-01/verification-green-06/steps/full-spec/step-result.json>) (SHA-256 `8a8c9e292520d1ea871a4977da72eec2b584f1f59bf16314718624780144f072`).

CompileSession probe -09 was `Stable / Rejected / NotReady`: 182 units (31 Complete / 151 Unsupported), 180 local and two pinned edges resolved; 151 diagnostics were reported, 64 retained, with truncation. All 180 common unit statuses were unchanged from -08; two new units were observed, one `Complete` and one `Unsupported`. The first pinned diagnostic is `sync/mutex.cr` line 28, the colon at `[847,848)` in `def synchronize(& : -> _)`; the prior `:checked` default site is no longer first. The first local diagnostic is `symbol_literal_source_shape.cr` line 36, source-suffix refusal at `[1677,2746)`; this location does not establish a cause. Root audited 207 declared repository rows, five tool rows, and the observed unit bytes; this is not full closure or grammar coverage, and ProductCompiler/native was not invoked. The next falsifiers are the anonymous block parameter and the source-suffix boundary, each in a separate bounded slice. See the [report](</opt/mldata_ssd/adamas-v2/source-closure-frontier-20261018-09/runs/compile-session-20261018T172701.152197Z/reports/probe-report.json>) (SHA-256 `0ec6dd0f9ee28c1132b2d36222a7ea2711a55de1b8d0979a647d6fa0a1c8351b`), [receipt](</opt/mldata_ssd/adamas-v2/source-closure-frontier-20261018-09/runs/compile-session-20261018T172701.152197Z/steps/compile-session-probe/step-result.json>) (SHA-256 `0e94e6dcc77824f0df584d04f95e08198d3c2ec5664db4cd9e5d967f05342fe6`), and [stdout](</opt/mldata_ssd/adamas-v2/source-closure-frontier-20261018-09/runs/compile-session-20261018T172701.152197Z/steps/compile-session-probe/stdout.bin>) (SHA-256 `7a9f6fc31102ec1105050f727180dec7cc4b8095dda6eb40b9ff81f858f51311`). The S0 → S1 → S2 → S3 goal remains active; refresh these observations after relevant parser, source, declared-input, or toolchain changes.

Root review returned ROBUST only for the enumerated syntax, expression-position, source-leaf, and fail-closed consumer checks; unmeasured parser reachability and symbol semantics remain open. GREEN06 cleanup confirmed all three owned environment roots absent and all 16 retained evidence hashes matching; this records logical cleanup state, not physical space reclaimed.

**Measured arithmetic exclusive-index endpoint extension (2026-10-18):** On the joint worktree based on HEAD `8f21ba5` with both feature deltas, the bounded parser admits lower `Var + integer` and upper `Var - integer` endpoints, plus a direct method-body tuple whose direct ordinary Call member reaches an IndexRead through its arguments. A scoped scanner decision preserves Legacy token classification outside range parsing; endpoint variables remain source-bound. The range-only RED (29 examples, 2 failures) exposed whitespace-only gaps accepted by immutable validation after same-length source rebasing; the final owner guard requires an actual LF, CRLF, or semicolon in the checked statement gaps. Focus passed 192 examples across nine specs, format15 passed, and the full suite passed 2,332 examples across 190 specs with zero failures/errors/pending. Root review was ROBUST within measured endpoint spelling, delimiter, owner/binding, separator, and regression scope. The [declared-input manifest file](</opt/mldata_ssd/adamas-v2/next-frontier-oracles-20261018-01/verification-green-06/inputs/full-spec.json>) has SHA-256 `a4a02849288f0ddd5990bc6099eed38e6a150ac6678a5d9adc3cdfc7d5fdd451`; the full report records digest `b72090eb1ced82b8119d25108070acbfb5aec25147a0da6ad9b780e61648501d` for its 396-row repository-input array. The [full report](</opt/mldata_ssd/adamas-v2/next-frontier-oracles-20261018-01/verification-green-06/reports/full-spec.json>) is SHA-256 `5a0e11ee850cf470d5835025e6d2ed230c3d3c37da9ddf35fff9ac6705e723e7`, and the [full receipt](</opt/mldata_ssd/adamas-v2/next-frontier-oracles-20261018-01/verification-green-06/steps/full-spec/step-result.json>) is SHA-256 `f2eb318de048f877121c32bf1f42ee0fb552f9f2d1f402b8caa11dc54ff042a3`. The [Pin matrix](</opt/mldata_ssd/adamas-v2/next-frontier-oracles-20261018-01/reports/pin-frontier-matrix.json>) (SHA-256 `e4f2d4ab871a890d524fe42aa33ff0eb7d2599ec7bb129c44faf2b3e5e305003`) records eight accepted upstream range forms; parenthesized endpoints remain deferred. This establishes syntax/source ownership, not range evaluation, native execution, or S1. No post-range CompileSession probe was run, so this does not advance the source-closure frontier. Refresh the affected gates after parser, scanner, owner, declared-input, or toolchain changes; the S0 → S1 → S2 → S3 goal remains active. See the [extension SDD](docs/POSTFIX_INDEX_READ_SDD.md#exclusive-range-endpoint-extension) and the [prior Var-to-Var SDD](docs/EXCLUSIVE_INDEX_RANGE_SDD.md).

**CompileSession source-closure probe -10 (2026-10-18):** At base HEAD `879f9f4903d5a88ba2fa2c324aa57705ea1a9e78`, the bounded probe returned `Stable / Rejected / NotReady` for 183 observed units (31 Complete, 152 Unsupported), with 181 local and two pinned edges resolved; 64 of 152 diagnostics were retained, with truncation. All 182 common unit statuses matched -09; one new `exclusive_index_range_endpoint_shape.cr` unit was Unsupported, with no removed units. The first pinned diagnostic moved to `sync/mutex.cr` line 31, `yield` `[886,891)`; the first local diagnostic moved to `symbol_literal_source_shape.cr` line 23, `break` `[1145,1150)`. These locations identify candidate test frontiers, not causes. Root audited 214 declared repository rows, five tool rows, and all observed unit bytes; this is not whole-source closure. ProductCompiler/native was not invoked, and S1 is not established. Next falsifiers are bounded bare `yield` plus `begin`/`ensure` in `Mutex#synchronize`, and local `break` reachability, as separate slices. See the [report](</opt/mldata_ssd/adamas-v2/source-closure-frontier-20261018-10/runs/compile-session-20261018T190741.884200Z/reports/probe-report.json>) (SHA-256 `16f2bceffe4106d9fb13246daad077294731b6e18daac7bbe658fa12a7f0e71d`), [receipt](</opt/mldata_ssd/adamas-v2/source-closure-frontier-20261018-10/runs/compile-session-20261018T190741.884200Z/steps/compile-session-probe/step-result.json>) (SHA-256 `7157ab22422404d7d440664b77d57cf4edc4c8d1395be3b4f6df6f303dfd8653`), and [stdout](</opt/mldata_ssd/adamas-v2/source-closure-frontier-20261018-10/runs/compile-session-20261018T190741.884200Z/steps/compile-session-probe/stdout.bin>) (SHA-256 `3a36192113615f17bd8cf02e85eac210510eb8c90a9472aa02e1e76486639af9`). Refresh after relevant parser, source, declared-input, or toolchain changes; the S0 → S1 → S2 → S3 goal remains active.

**Direct method-body `begin`/`ensure` and bare `yield` (2026-10-18):** At base HEAD `1163ddc6d13c558d8d8ee0417c14e029b743181c` plus the frozen feature worktree inputs, formatting passed on 19 Crystal files, focus passed 49 examples, and the full suite passed 191 specs / 2,351 examples, all with zero failures, errors, or pending examples. The declared 401-row input digest is `7d66f385eacf8931a1fa40e54da12e34085726b238bac98447968539488125ec`; it is an input census, not process-read closure. Root's adversary review was ROBUST only for the bounded parser/source/shape/owner slice. The [full report](</opt/mldata_ssd/adamas-v2/begin-ensure-yield-20261018-01/verification-green-03/reports/full-spec.json>) (SHA-256 `deefb427b2e19d2fd26c760caccb062e2dd079bdc64c4ef8ac77742853729384`) and [receipt](</opt/mldata_ssd/adamas-v2/begin-ensure-yield-20261018-01/verification-green-03/steps/full-spec/step-result.json>) (SHA-256 `80563833d1e91ecb19e253fce26a6035b7e9728b21720c95d3c60130935a269c`) bind the run. An earlier full run's sole failure was an expected-header diagnostic mismatch corrected in the spec; production refusal did not change. This establishes no callback invocation, cleanup execution, HIR/native admission, full Crystal support, or S1. Source-closure probe -11 remains pending; no new CompileSession result is claimed. Refresh after relevant parser, source-owner, declared-input, or toolchain changes; the S0 → S1 → S2 → S3 goal remains active. See the [SDD](docs/BEGIN_ENSURE_YIELD_SDD.md).

**CompileSession source-closure probe -11 (2026-10-18):** At feature HEAD `79a0682da5343814f0a51976bf86e58a512a2698`, the bounded probe returned `Stable / Rejected / NotReady` for 187 observed units (32 Complete, 155 Unsupported), with 185 local and two pinned edges resolved; 64 of 155 diagnostics were retained, with truncation. All 183 common unit statuses matched -10, none were removed, and four units were newly observed: `yield_statement_parser.cr` was Complete while the begin-family parser and two ensure validators were Unsupported. The first pinned diagnostic moved to `sync/mutex.cr` line 43, the suffix beginning `@counter += 1` `[1191,2647)`; the first local diagnostic remains `symbol_literal_source_shape.cr` line 23, `break` `[1145,1150)`. These are frontiers, not established causes, and Mutex is not Complete. Root audited 218 declared repository inputs, five tool rows, all observed unit bytes, and a freshly absent process group; this is not whole-source closure. ProductCompiler/native was not invoked, and S1 is not established. Next falsifiers are minimal reductions of the `Mutex#lock` suffix and local Module/tuple-return While/If break ownership. See the [report](</opt/mldata_ssd/adamas-v2/source-closure-frontier-20261018-11/runs/compile-session-20261018T204721.701478Z/reports/probe-report.json>) (SHA-256 `7521b27c1b3a6cee21922e2352277e8c53c3084f82b65e2a1d1ff03d8c21449c`), [receipt](</opt/mldata_ssd/adamas-v2/source-closure-frontier-20261018-11/runs/compile-session-20261018T204721.701478Z/steps/compile-session-probe/step-result.json>) (SHA-256 `8c7eaa8a6ba67863ea3783a970268f636ed3aac2b6517d04cd4ac2d23308dfb8`), and [stdout](</opt/mldata_ssd/adamas-v2/source-closure-frontier-20261018-11/runs/compile-session-20261018T204721.701478Z/steps/compile-session-probe/stdout.bin>) (SHA-256 `a8621b6efde6e88c6d377a068ab93068a21e54dd35cf23c3af35749f2fa0bfef`). Refresh after relevant parser, source, declared-input, or toolchain changes; the S0 → S1 → S2 → S3 goal remains active.

**Direct-self While Break/Next ownership (2026-10-18):** On base HEAD `627b4ec` plus the frozen feature source/spec inputs, the bounded direct-self `while` route passed six focused specs (67 examples), the exact-path format gate, and the full 192-spec suite (2,370 examples; 0 failures/errors/pending). It admits existing Break/Next under an already parsed direct `def self.name` owned by a class or module, through the While body, tested If/Unless statement bodies, and ordered statement sequences. Receiver-free, static, Case, and callback routes remain unchanged; ScalarLowerer still refuses Break/Next. The 403 declared inputs were stable, not a process-read closure. Root review was ROBUST within exercised syntax/source-owner guards and preservation controls. The [SDD](docs/DIRECT_SELF_WHILE_TRANSFER_SDD.md) links the full report and receipt. No transfer semantics, native execution, whole-source compatibility, or S1/bootstrap is established; refresh after parser, owner, input, or toolchain changes.

**CompileSession source-closure probe -12 (2026-10-18):** At the measured feature input state, the bounded probe returned `Stable / Rejected / NotReady` for 188 units (32 Complete, 156 Unsupported), with 186 local and two pinned edges resolved; all 187 common units retained their statuses and one helper was newly observed Unsupported. The first emitted local diagnostic moved within `symbol_literal_source_shape.cr` from Break `[1145,1150)` to Return `[1061,1071)`; this is a diagnostic-order observation, not a cause or whole-file status improvement. The first pinned issue remains `sync/mutex.cr` `[1191,2647)`, beginning `@counter += 1`. No ProductCompiler/native compiler ran, and this is not full source closure or S1. The next local falsifier is a minimal reduction of Return inside direct-self While; Mutex ivar op-assignment remains an independent frontier. Root audited 220 repository inputs, five tool inputs, all 188 observed unit bytes, natural exit/EOF/reap, and fresh process-group absence. See the [report](</opt/mldata_ssd/adamas-v2/source-closure-frontier-20261018-12/runs/compile-session-20261018T214950.299566Z/reports/probe-report.json>) (SHA-256 `f1d62e702f2e00a62b904f0d0dd664f42c113c7c27ded32e7eddad3c0baedee4`), [receipt](</opt/mldata_ssd/adamas-v2/source-closure-frontier-20261018-12/runs/compile-session-20261018T214950.299566Z/steps/compile-session-probe/step-result.json>) (SHA-256 `82007ee2e908576c1f8190a003ce8a6f2c75f51fcd1176260a937d95e77120d0`), and [stdout](</opt/mldata_ssd/adamas-v2/source-closure-frontier-20261018-12/runs/compile-session-20261018T214950.299566Z/steps/compile-session-probe/stdout.bin>) (SHA-256 `1d836cd3178769460337c9dbe1adbe3a3204ab3a4c8b1c1581fbb33144cb462a`). Refresh after relevant parser/source, declared-input, or toolchain changes; the S0 → S1 → S2 → S3 goal remains active.

**Postfix Return in While bodies (2026-10-18):** At base HEAD `aad4fc05beec4440f25afb4f7b87bad4ad9b1611` plus frozen feature inputs, the bounded parser/source-owner slice admits postfix `if`/`unless` body edges through the existing ReturnWhile walk without changing Return owner or signature policy. The baseline matrix distinguished this missing body edge from signature policy: direct Return remained Complete, while selected postfix Returns were Unsupported. Root's adversary review was ROBUST within source-edge, existing-owner, preservation, public-tree forgery, and selected `ScalarLowerer.lower_roots` refusal scope. Six Crystal paths passed format; the eight-spec focus passed 73 examples, and the full suite passed 2,376 examples across 194 specs with zero failures/errors/pending. The [full report](</opt/mldata_ssd/adamas-v2/direct-self-return-while-20261018-01/verification-green-03/reports/full-spec.json>) (SHA-256 `d1131d1507a13ce50b0d47ce3b505fe58f5cce51829a5b00d8881e99939579db`) and [receipt](</opt/mldata_ssd/adamas-v2/direct-self-return-while-20261018-01/verification-green-03/steps/full-spec/step-result.json>) (SHA-256 `118093ede43e6cdcadd6017f2493c367527737e7e39b3fb6a204b5b66f55b3e2`) bind the gate. Probe13 is a separate bounded CompileSession diagnostic: 189 units (33 Complete, 156 Unsupported), 187 local and two pinned edges resolved. Of 188 common units, the Return unit advanced Unsupported→Complete and the other 187 statuses were unchanged; one added helper is Unsupported `[1968,1969)`, leaving the aggregate Unsupported count at 156. The first local diagnostic is `lex_item.cr` line 92 `[2854,2855)`, `=` in `while current = node`; the pinned `sync/mutex.cr` diagnostic `[1191,2647)` beginning `@counter += 1` is unchanged. These are next-falsifier locations, not causes or source-closure proof. No Return execution, ProductCompiler/native execution, Pin parity, or S1 is established. Reduce the `while current = node` frontier next; Mutex ivar op-assignment remains independent. Refresh after relevant parser, owner, source-input, or toolchain changes; the S0→S1→S2→S3 goal remains active. See the [SDD](docs/POSTFIX_RETURN_WHILE_SDD.md), [baseline matrix](</opt/mldata_ssd/adamas-v2/direct-self-return-while-20261018-01/runs/return-while-matrix-20261018T215933.596605Z/reports/matrix-report.json>), [Probe13 report](</opt/mldata_ssd/adamas-v2/source-closure-frontier-20261018-13/runs/compile-session-20261018T221526.211787Z/reports/probe-report.json>) (SHA-256 `03ef317158643e3860ea9b8d81b52c430a6d688fcef553059ac35ae6804c96ea`), and [receipt](</opt/mldata_ssd/adamas-v2/source-closure-frontier-20261018-13/runs/compile-session-20261018T221526.211787Z/steps/compile-session-probe/step-result.json>) (SHA-256 `21b96b61260f999356b703d92058b69bd70dc8dcec0fcd2940346f682b1477cc`).

**Plain local assignment in While conditions (2026-10-18):** At baseline HEAD `fedecc43e94c06af1cfe9e6754729445f9d6240b` plus frozen feature inputs, the bounded parser/source-binding/owner slice passed the eight-spec focus (90 examples), five-path formatting, and the full 196-spec suite (2,387 examples; zero failures/errors/pending). Root review was ROBUST within the exercised new/pre-bound local, source-forgery, preservation, and refusal controls. The full report and receipt are [here](</opt/mldata_ssd/adamas-v2/while-condition-assignment-20261018-01/verification-green-02/reports/full-spec.json>) (SHA-256 `68bb97405690abbd2c0f266240fba505c18e672fb1593cf392e8449f4f307cd3`) and [here](</opt/mldata_ssd/adamas-v2/while-condition-assignment-20261018-01/verification-green-02/steps/full-spec/step-result.json>) (SHA-256 `9fdc87f725958f59198decee45e810a8df35785e1ba755aab965c4b2eda78a4b`). CompileSession Probe14 remained `Stable / Rejected / NotReady`: all 189 unit statuses matched Probe13 (33 Complete / 156 Unsupported). The first local diagnostic moved from `lex_item.cr`'s `=` in `while current = node` to `case` in `item = case candidate.event_kind` `[3964,3968)`; the first pinned diagnostic remains the `sync/mutex.cr` suffix `[1191,2647)`. Diagnostics in `lex_item.cr` and `lexer_legacy_policy.cr` advanced beyond `=`, though their bytes were unchanged. The third range change was source-span drift in edited `begin_rescue_body_parser.cr`, not a capability transition; all 189 unit statuses remained unchanged. Root audited 221 repository and five tool inputs for Probe14, and 408 declared gate inputs for the full run; these are explicit input sets, not process-read closure. See the [Probe14 report](</opt/mldata_ssd/adamas-v2/source-closure-frontier-20261018-14/runs/compile-session-20261018T225242.032326Z/reports/probe-report.json>) (SHA-256 `deb18acf88448603988544fbd5f3a245882f841e7ae0dfdbcfd82e671d587adb`) and [receipt](</opt/mldata_ssd/adamas-v2/source-closure-frontier-20261018-14/runs/compile-session-20261018T225242.032326Z/steps/compile-session-probe/step-result.json>) (SHA-256 `eedda2c23e48c31a1f53e5d10aeeae79fbef42989fae7b61250fb7812d021eda`). This syntax slice adds no assignment evaluation, typing, native execution, or S1/bootstrap evidence. The next diagnostic frontier is the local `case` site; the pinned Mutex suffix remains separate. Refresh after relevant parser, assignment-source, declared-input, or toolchain changes; the S0 → S1 → S2 → S3 goal remains active.

**Assignment-RHS `case` (2026-10-19):** At precommit HEAD `30c41da` plus GREEN06's frozen 409 repository and 5 tool input pins, the bounded parser/AST/source-owner/binding/refusal/regression slice is VERIFIED; root's adversary review returned ROBUST within that scope. It admits ordinary statement-form `case` only as the whole RHS of an already supported simple-local method assignment, including the existing callback assignment route; standalone callback Cases and nested expression slots remain outside. GREEN06 passed formatting on 9 paths, focus (109 examples / 11 specs), and the full suite (2,397 examples / 197 specs), all with zero failures/errors/pending; reports and receipts are linked in the [SDD](docs/ASSIGNMENT_RHS_CASE_SDD.md). GREEN04 had two incorrect expected refusal statuses (the parser returned Complete); GREEN05 had one positive fixture-kind expectation error. Both were corrected in specs without production changes. No Case evaluation, typing, HIR/native support, or S1/bootstrap evidence is claimed.

CompileSession Probe15, at the input state based on HEAD `30c41da`, remained `Stable / Rejected / NotReady`: 189 units (33 Complete / 156 Unsupported), 187 local and two pinned edges resolved, with 64 diagnostics retained. On unchanged `lex_item.cr`, the first local diagnostic moved from the Case at `[3964,3968)` to a brace block at `[5496,5497)`; diagnostics also advanced in unchanged `named_call_argument_parser` and `project_hir_method_inventory`. The Case-owner diagnostic offset shifted in edited source, not evidence of a capability transition. These are diagnostic-order observations only; the next falsifier is a bounded reduction of the brace-block site. Probe15 used 222 declared repository inputs and five tool inputs, and its roster omitted two subsequently edited expectation-only specs. See the [report](</opt/mldata_ssd/adamas-v2/source-closure-frontier-20261018-15/runs/compile-session-20261019T030529.049538Z/reports/probe-report.json>) (SHA-256 `2f603680454637e136d87e6358315024263bc1d96719c4dfaa5128526ebdd437`) and [receipt](</opt/mldata_ssd/adamas-v2/source-closure-frontier-20261018-15/runs/compile-session-20261019T030529.049538Z/steps/compile-session-probe/step-result.json>) (SHA-256 `0d9b197386e2c4dca889cf8ca55f9805a1f2423175bb1b2a8031935d712843b6`). This is not whole-source closure or S1 evidence. Generated scratch/cache/temp stays under `/opt/mldata_ssd`; the repository `.cache` symlink resolves there on a different filesystem. Preserve compact reports and receipts; after receipt review, completed `.bc`/`.o` caches are disposable, with no broad `/private/tmp` or `~/.cache` cleanup.

**Direct MethodBody brace CallWithBlock (2026-10-19):** At base HEAD `35411be` plus the frozen 413-row declared input set, the bounded parser/AST/source-owner/binding/refusal slice is VERIFIED; adversary review was ROBUST within the exercised scope. The route admits one complete brace call-block statement in an authenticated receiver-free nominal method body, including the tested private visibility wrapper. GREEN04 passed format on 15 paths, focus (2 specs / 56 examples), and full (198 specs / 2,410 examples), all without failures, errors, or pending examples. The [SDD](docs/METHOD_BODY_BRACE_CALL_BLOCK_SDD.md), [full report](</opt/mldata_ssd/adamas-v2/method-body-brace-call-block-20261018-01/verification-green-04/reports/full-spec.json>) (SHA-256 `815629422fb87ea663e73ba059162f5bd87eea52d009c751e68f1e070449c62b`), and [receipt](</opt/mldata_ssd/adamas-v2/method-body-brace-call-block-20261018-01/verification-green-04/steps/full-spec/step-result.json>) (SHA-256 `48bd7f587a766750db87e03626719ed0a4f1b3aac1b6a31d34d7e89cd7f277f6`) bind the gate. This establishes no block execution/capture, typing, native support, Pin AST parity, or S1/bootstrap capability.

CompileSession Probe16 remained `Stable / Rejected / NotReady`, diagnostic-only: 192 units (33 Complete, 159 Unsupported), 190 local and two pinned require edges resolved; all 189 common statuses were unchanged and the three new helper units were Unsupported. Its first local diagnostic, `lex_item.cr` `[6170,6193)` at `IsA`, is only a next-falsifier pointer. The proposed next check is a direct nominal method containing `components << path_value` followed by `eof.is_a?(RawByteRange)`, with fake predicate text under `<<-TAG`/`<<-'TAG'` and a malformed-prefix public-tree forgery; this remains unimplemented. See the [Probe16 report](</opt/mldata_ssd/adamas-v2/source-closure-frontier-20261018-16/runs/compile-session-20261019T035825.241878Z/reports/probe-report.json>) (SHA-256 `4b44c6fed66b1fa4a6dc0d0813230bbc62587d17aa50989def2061909db2d172`) and [receipt](</opt/mldata_ssd/adamas-v2/source-closure-frontier-20261018-16/runs/compile-session-20261019T035825.241878Z/steps/compile-session-probe/step-result.json>) (SHA-256 `069fdd8888d6605887c909bda5ec07619c20f48a4b27cc477893b5880cccc37a`). It is not whole-source closure or S1 evidence. Refresh relevant gates after parser, owner, binding, declared-input, or toolchain changes. Generated scratch/cache/temp belongs under `/opt/mldata_ssd`; the repository `.cache` symlink resolves there on another filesystem. After receipt review, completed `.bc`/`.o` caches are disposable; retain reports/receipts and avoid broad `/private/tmp` or `~/.cache` cleanup. The S0 → S1 → S2 → S3 goal remains active.

## Common index argument grammar (v28 historical snapshot, 2026-10-22)

The existing `IndexAccessParser` now carries ordered zero-or-more expression
arguments; `IndexReadParser` publishes the receiver followed by every argument.
Safe and ordinary reads retain separate forms and names. Pin rejects compact
`bytes[]?`; separated empty-safe forms parse and compare successfully. The
compact prediction was refuted by the first 241-row integrated run and corrected
with a parser/source-tree falsifier before the final gates. Scalar indexed
writes retain exactly one index; the frozen Python consumers are unchanged.

The focused gate passed 95 examples and the unfiltered pinned Crystal 1.21.1
suite passed 3,211 with zero failures/errors/pending and stable input maps. The
final 248-row whole-root differential records 194 matches, 29 distinct refusals,
23 incomparable rows and two historical unsupported gaps, with no comparable
AST mismatch. All 177 prior matching entire Pin/candidate records and all 225
prior comparison outcomes survived; the 225 Pin JSONL rows are a byte-identical
prefix. Root independently checked raw logs, live input hashes and owned cleanup
and returned ROBUST within this syntax/source-integrity/projection scope.

[Scope and exact gate references](docs/COMMON_INDEX_ARGUMENTS_SDD.md).
[Whole-AST receipt](</opt/mldata_ssd/adamas-v2/common-index-arguments-248/whole-ast-final-01/whole-ast-diff-hgaz_3ur/receipt.json>)
has SHA-256 `b60013334af847b2aff29ababffcb127c775154b57c8e1e7cbb37b11e6edd215`;
[root audit](</opt/mldata_ssd/adamas-v2/common-index-arguments-248/whole-ast-final-01/whole-ast-diff-hgaz_3ur/root-audit.json>)
has SHA-256 `6ac4905bdd7038f85e3ff6860ac81c61d1a739a9f406e43ec6d5d8b5ad8ba0fc`.
The test identity is the recorded working-tree map at anchor `2be35f3`, not
that commit alone. The v28 source-capture follow-up is Stable / Rejected / NotReady
at 197 units (66 Complete / 131 Unsupported / 0 Rejected), preserving all 66
Complete units from v27. The next recorded source boundary is
`lex_string_interpolation_frame.cr` `[9257,9261)`, in a module-self while/next
form; it is a diagnostic pointer, not an established cause. See the
[v28 report](</opt/mldata_ssd/adamas-v2/common-call-block-source-capture-20261022-02/capture-02/probe-report.json>).
This is no semantic/native indexing, full Crystal compatibility or S1 claim.
Refresh the affected gates when covered production, specs, oracle/fixtures or
Pin bytes change. The subsequent compound-assignment frontier is recorded
below; it reuses the existing assignment-target carrier and does not eagerly
desugar receiver or index effects.

## Common compound-assignment grammar (2026-10-22)

The shared parser admits `+=`, `-=`, and `*=` for measured local Var,
instance-variable, class-variable, and ordinary IndexRead targets within their
existing syntax and ownership corridors. Source-layout and tree validators
authenticate target/operator/value structure. Native lowering refuses
nonlocal targets before lowering the RHS. This establishes bounded syntax and
refusal behavior only; update semantics and runtime support for nonlocal
targets remain unimplemented.

The pinned focused gate passed 515 examples; the unfiltered suite passed 3,245
with zero failures/errors/pending, and the exact 36-path format check passed.
WholeAST-03 compared 281 rows (216 matches, 38 both-refused, 25 incomparable,
two unsupported gaps) with no comparable mismatch; the prior 275-row prefix
was preserved.

The v29 source capture is Stable / Rejected / NotReady at 199 units (69
Complete / 130 Unsupported / 0 Rejected). It preserves all 197 v28 units and
all 66 prior Complete units; two Unsupported units advanced and two units were
added. The capture's original pinned-record equality guard **failed** because
the mutex diagnostic span moved with the parser. A separate bounded offline
audit accepted that parser-dependent diagnostic movement while checking the
Pin identity/provenance and prior-unit preservation; it does not replace or
rewrite the failed capture. See the [grammar contract](docs/COMMON_OP_ASSIGNMENT_GRAMMAR_SDD.md),
[v29 report](</opt/mldata_ssd/adamas-v2/common-op-assignment-source-capture-20261022-01/capture-01/probe-report.json>),
[failed receipt](</opt/mldata_ssd/adamas-v2/common-op-assignment-source-capture-20261022-01/capture-01/receipt.json>), and
[offline audit result](</Volumes/Nata's Data/MLData/adamas-v2/common-op-assignment-source-capture-20261022-01/offline-audit-01/result.json>)
(SHA-256 `2c82d0768743f5e396de514ca7a1fb3fe92d64e537325236b5cf5a7f057828d6`).
The next local Unsupported diagnostic is `lex_string_interpolation_frame.cr`
`[9257,9261)`, a pointer rather than an established cause. This is not source
closure, native execution, or S1/bootstrap evidence.

## Common compound-assignment grammar update (2026-10-23)

The shared token production now covers the measured 17 compound-assignment
spellings while retaining existing target, binding, and source-owner checks.
The pinned full suite passed 3,648 examples with zero failures/errors/pending.
The 35-row comparison had 29 Complete rows matching bounded OpAssign shape,
4 Rejected rows, and 2 Unsupported property-call targets. The 7-row slash
comparison had 2 Complete local `/=` rows, 1 Rejected command-call spelling,
and 4 tree-free Unsupported regex-prefix rows accepted by Pin. These results
are parser/refusal evidence only; the latest source census predates this
expansion, and no nonlocal execution or bootstrap claim follows.

Evidence: [current SDD](docs/COMMON_OP_ASSIGNMENT_GRAMMAR_SDD.md#current-17-operator-verification-2026-10-23), [full-suite receipt](</opt/mldata_ssd/adamas-v2/common-op-assignment-stale-expectations-repair-20261023-01/gate-02/tools/runs/run-20261023T233000Z-36996/receipt.json>), [35-row result](</opt/mldata_ssd/adamas-v2/common-op-assignment-regex-discriminators-20261023-01/pair-35-followup-02/run-02/result.json>), [7-row result](</opt/mldata_ssd/adamas-v2/common-op-assignment-regex-discriminators-20261023-01/regex-seven-followup-02/run-02/result.json>), and [tested-source manifest](</opt/mldata_ssd/adamas-v2/common-op-assignment-regex-discriminators-20261023-01/final-docs-draft-01/final-tested-manifest.json>).

## Common Break/Next grammar (2026-10-22; bounded syntax verified)

**VERIFIED within bounded syntax, source-role, regression, format, and selected
AST-projection scope.** Format62 passed; Focus49 passed 635 examples and Full4
passed 3,308 examples, each with zero failures, errors, or pending. The shared transfer
atom composes in expression grammar; entry guards and immutable source-role
checks enforce measured no-control boundaries. Physical consumed extents
remain separate from raw AST spans. The finish-time loop-destination gate is
removed, and IndexRead lookup follows the actual argument NodeRef. Signed
number/carrier policy follows measured Pin09/10 source shapes; Pin11 confirms
six nested If/root-do Next trees. Candidate spans remain source-bounded despite
Pin's `break() +1` location extending past source. Numeric `.@value` scanner
admission and AST-boundary correction are implemented. Pin-admitted `.@_value`,
`.@Upper`, and direct `2.nil?` remain candidate Unsupported. Native handling
remains whole-node typed Unsupported with no partial artifact.

WholeAST305 compared 305 rows: 230 match, 44 both-refused, 29 incomparable,
and 2 known Unsupported outcomes, with zero comparable mismatches. The raw Pin
input was byte-identical; the 24 added rows were 14 match, 6 both-refused, and
4 incomparable. The comparator honestly retains exit 1 / status different;
this is not whole-corpus AST parity. Its receipt is
[WholeAST305](</Volumes/Nata's Data/MLData/adamas-v2/common-break-next-entry-20261022-01/whole-ast-305-prepared-temp/whole-ast-diff-x3_bgefo/receipt.json>)
(SHA-256 `aed8a836844c74216319acd1270f9669c0c01d2c21ea7c69775b464481c58337`);
90 Python checks passed. The root-audited v30 capture is Stable / Rejected /
NotReady across 213 live `.cr` sources in `src`/`bin` (tools separately
frozen). Its 200 unique
parse-start rows are 72 Complete / 128 Unsupported / 0 Rejected; all 69 prior
Complete units remain Complete, and `local_require_discovery.cr` advanced from
Unsupported to Complete. Two deleted helpers and three new modules account
for the roster change. This is not source closure. See the [v30 report](</opt/mldata_ssd/adamas-v2/common-break-next-source-capture-20261022-01/capture-01/probe-report.json>)
(SHA-256 `e3fb21181d0d7a25cc0b42fc114a55e0d5f0a3f37aa3130a7bac400579075dfa`)
and [receipt](</opt/mldata_ssd/adamas-v2/common-break-next-source-capture-20261022-01/capture-01/receipt.json>)
(SHA-256 `4ae8cceb655a4a0f066386dbc2795bfc4eb9c7dcf57fa6975e2fe8dd4d3b10dd`).

The earlier REDs exposed missing entry/source-role guards and an IndexRead
argument-NodeRef defect. A first full attempt stopped before examples on stale
CaseWhenOwnershipValidator spec constructor calls; later adversary checks
replaced obsolete loop-destination expectations and corrected a test that
assumed While had `end_span` (the source-authenticated While shape stores the
ending token in its source index and leaves that metadata nil). These failures
are retained as lineage, not current status. Common CallWithBlock expression
syntax was measured in a separate subsequent slice; see its SDD and evidence
section below. That result does not alter this historical Break/Next snapshot.
See the [current SDD](docs/COMMON_BREAK_NEXT_GRAMMAR_SDD.md),
[Focus49](</Volumes/Nata's Data/MLData/adamas-v2/common-break-next-entry-20261022-01/runs/20261023T015516Z-2b16d975/result.json>)
(SHA-256 `f843cefe517d13bf99b56d6a086ed84e29c91b991f0607881dabfa171db524f1`),
[Format62](</opt/mldata_ssd/adamas-v2/common-break-next-entry-20261022-01/sequence-runs/format62-focused49-20261023T015515Z-37156f56/format-result.json>)
(SHA-256 `7ac021c10568e9b2c9cfcdc3e6d581295401c744bce6ee0890fdf1ceacb16ec4`),
and [Full4](</Volumes/Nata's Data/MLData/adamas-v2/common-break-next-entry-20261022-01/runs/20261023T015733Z-248b2636/result.json>)
(SHA-256 `6c6ede0ebe3b26da9283e039d3d3e1c87bf39937d6d1dafc68de9b8763c2e266`).
This establishes no runtime behavior, transfer destination legality, full
Crystal compatibility, source closure, or bootstrap. Refresh after relevant
parser, validator, spec, fixture, oracle, or Pin changes.

## Common CallWithBlock expression syntax (2026-10-23; bounded syntax verified)

**VERIFIED within bounded parser, source-integrity, regression, format,
diagnostic-capture, and selected normalized-AST scope.** Measured public forms
include boolean-RHS and command-`do` attachment, grouping, nested bodies, Case
subjects, block-wrapped index receivers, collection values, interpolation, and
the typed method-default shape. Specialized postfix/control routes remain
guard-only where the public parser reports typed `Unsupported`, even when Pin
parses the form and an authentic synthetic tree passes immutable validation.

The full suite passed 3,330 examples with no failures, errors, or pending;
Format-31 checked 31 paths. WholeAST-322 recorded 244 matches, 44 both-refused,
32 incomparable, two known-Unsupported gaps, and zero comparable mismatches;
all 305 prior outcomes and the raw Pin prefix were preserved, with 92 checks
passing. The 17 added rows include three incomparable projector cases (two
named-argument cases and one indexed write). The v31 diagnostic capture is
Stable / closure Rejected / NotReady at
202 units (85 Complete / 117 Unsupported / 0 Rejected); all 72 prior Complete
units were preserved, 13 prior Unsupported units advanced, none were removed,
and two additions remain Unsupported. This is not source closure, native
execution, or S1/bootstrap evidence. The WholeAST controlled result retains
exit 1 / status different. Recursive do-boundary validation cost remains
unmeasured.

See [SDD](docs/COMMON_CALL_BLOCK_EXPRESSION_SDD.md), [full result](</opt/mldata_ssd/adamas-v2/common-call-block-gates-20261023-01/full-root-02/stdout.log>), [WholeAST-322 receipt](</opt/mldata_ssd/adamas-v2/common-call-block-oracle-gates-20261023-01/whole-ast-322-01/whole-ast-diff-2srsqphc/receipt.json>), [WholeAST audit](</opt/mldata_ssd/adamas-v2/common-call-block-oracle-gates-20261023-01/whole-ast-322-01/root-audit-322.json>), [v31 report](</opt/mldata_ssd/adamas-v2/common-call-block-source-capture-20261023-01/capture-01/probe-report.json>), and [v31 audit](</opt/mldata_ssd/adamas-v2/common-call-block-source-capture-20261023-01/root-audit-v31.json>).

## Method-block Proc output delimiter LF (2026-10-23; bounded syntax verified)

In measured receiver-free nominal methods, named or anonymous block formals may put LF after a completed Path-only Proc output and before `)`; formal, Proc, and Path spans stop at Path. Focused 7, Format-03, and full 3,337/0/0/0 passed.

v32 is Stable / closure Rejected / NotReady (202 units: 85 Complete, 117 Unsupported, 0 Rejected). All 85 prior Complete and the same 202-URI set were preserved; seven former LF diagnostics advanced, with no units added or removed. Other hosts and tested LF-before-close layouts remain Unsupported; no native, source-closure, or S1/bootstrap claim.

## Historical local multi-assignment in authenticated control bodies (2026-10-23)

**VERIFIED within bounded parser, source-authenticated membership, regression, and selected
WholeAST scope.** Root and receiver-free method bodies admit local-only `MultiAssign`
as direct statements in prefix `if`/`unless` branches and `while`/`until` bodies.
Focused-03 passed 30 examples; the full suite passed 3,359 with no failures, errors,
or pending; Format-12 passed on the 12 nonfixture parser/spec Crystal paths.
WholeAST-328 had zero comparable mismatches and
preserved all 322 prior records. Source-capture v33 is Stable / closure Rejected /
readiness NotReady at 205 units (86 Complete, 119 Unsupported, 0 Rejected); it
preserved all 85 prior Complete units and all 202 prior URIs, removed none, and
added three Unsupported modules, while one existing validator advanced to Complete.
At this checkpoint, Case/rescue/Begin, CallBlock, expression slots, mixed
targets, native behavior, and bootstrap remained outside the claim. See the
[SDD](docs/COMMON_STATEMENT_MEMBERSHIP_SDD.md),
[focused result](</opt/mldata_ssd/adamas-v2/common-call-block-gates-20261023-01/multi-assignment-control-body-focused-03/result.json>),
[full result](</opt/mldata_ssd/adamas-v2/common-call-block-gates-20261023-01/multi-assignment-control-body-full-01/result.json>),
[WholeAST receipt](</opt/mldata_ssd/adamas-v2/multi-assignment-control-body-wholeast-328/whole-ast-diff-p0c7p482/receipt.json>),
and [v33 source-capture report](</opt/mldata_ssd/adamas-v2/common-statement-membership-source-capture-20261023-01/capture-01/probe-report.json>).

## Mixed local and instance-variable multi-assignment (2026-10-23)

**VERIFIED** within bounded parser, binding/source-integrity, regression, selected WholeAST, and v34 inventory scope. WholeAST-331: 253 match, 44 both-refused, 32 incomparable, two known gaps, zero comparable mismatches; all three added rows matched. V34: 87 Complete / 118 Unsupported / 0 Rejected, preserving all 205 prior URIs and 86 prior Complete units; no units were added or removed, and `syntax_tree.cr` advanced to Complete. The capture remains NotReady, not source closure. The next mutex frontier is postfix `if` `[2189,2191)`. No runtime-order, native, or S1/bootstrap claim. See [SDD and gates](docs/COMMON_MULTI_ASSIGN_GRAMMAR_SDD.md), [WholeAST receipt](</opt/mldata_ssd/adamas-v2/multi-assignment-mixed-target-wholeast-331-20261023-01/whole-ast-diff-s2g837r0/receipt.json>), and [v34 report](</opt/mldata_ssd/adamas-v2/mixed-multi-assignment-source-capture-20261023-01/capture-01/probe-report.json>).

## Postfix If/Unless around MultiAssign (2026-10-23)

**VERIFIED** within bounded parser, statement-membership, binding, regression, native-refusal, full-suite, selected normalized-AST, and v35 source-inventory scope. Focused-03 passed 89 examples; Full-01 passed 3,399 with zero failures/errors/pending; Format-08 passed eight changed Crystal paths. Pin measured 16 accepted and five refused rows. An authenticated direct If/Unless statement can own its then-branch MultiAssign; expression slots and postfix loops remain closed. WholeAST-340 had 261 matches, 44 both-refused, 33 incomparable, two known gaps, and zero comparable mismatches, preserving the 331-row result records and raw Pin/candidate prefixes. V35 preserved all 205 prior URIs and 87 Complete units (87 Complete / 118 Unsupported / 0 Rejected), with no status changes. No runtime, native-lowering, source-closure, or bootstrap claim. See [SDD](docs/COMMON_MULTI_ASSIGN_GRAMMAR_SDD.md), [focused result](</opt/mldata_ssd/adamas-v2/common-call-block-gates-20261023-01/postfix-multiassign-focused-03/result.json>), [full result](</opt/mldata_ssd/adamas-v2/common-call-block-gates-20261023-01/full-postfix-multiassign-01/result.json>), [WholeAST-340 receipt](</Volumes/Nata's Data/MLData/adamas-v2/postfix-multi-assignment-wholeast-340-20261023-01/whole-ast-diff-hd0siiz2/receipt.json>), and [v35 report](</opt/mldata_ssd/adamas-v2/postfix-multi-assignment-source-capture-20261023-01/capture-01/probe-report.json>). Rollback only postfix-specific changes to mixed-target parent `a4fdd3be3d431714026e86bd6efb168bb4c5b436`.

## Receiver command positional arguments (2026-10-23; measured bounded slice)

**VERIFIED within the measured parser, source-ownership, binding, regression,
native-refusal, and selected v12 projection scope.** The source-only
`ReceiverCommandArguments` form keeps child 0 as receiver and later children
as ordered positional arguments. Pin observations cover nested bare/receiver
calls, signed argument versus subtraction, postfix controls, and distinct
brace/do owners. The transfer-tail adversary was ROBUST for two measured forms:
`receiver.foo 1 + break(2) do ... end` and `consume 1 + break(2) do ... end`.
Pin assigns each block to the outer receiver/implicit call, and public plus
integrity tests verify the consumed-end boundary. The dedicated gate passed 23
examples; Full-03 passed 3,425 with zero failures/errors/pending and 829
unchanged inputs; Format-04 checked 13 paths.

WholeAST-v12 classified 366 rows with controlled exit 1: 283 match, 45
both-refused, 36 incomparable, two unsupported gaps, and zero AST mismatches.
All 364 prior result rows were preserved. Two appended transfer-tail rows
remain incomparable because nested binary `+` / Operator calls are outside the
v12 projection; raw Pin AST and frontend tests independently verify their
measured block ownership. This is not full Pin/candidate parity.

The fresh parse-only capture is Stable / closure Rejected / NotReady at 205
units (87 Complete / 118 Unsupported / 0 Rejected), preserving all 205 URIs
and 87 prior Complete units. Its first diagnostic is `sync/mutex.cr` line 89,
`[2337,2346)`, exactly `pointerof`; the diagnostic text says “same-line method
body syntax is outside the SourceSpan slice”. The measured cause is still
PointerOf command-argument composition, not a general same-line method-body
feature. The capture did not invoke native compilation or the product
compiler. No semantic execution, HIR/native expansion, source closure, or
S1/bootstrap capability is claimed.

Focused-01's direct-do failure, Focused-02's Proc fixture failure, Full-01's
obsolete refusal expectations, and the two transfer-tail REDs remain recorded
as failures; each was corrected before the passing gates. See the
[SDD](docs/COMPOSITIONAL_GRAMMAR_SDD.md#receiver-command-positional-arguments),
[transfer-tail result](</opt/mldata_ssd/adamas-v2/common-call-block-gates-20261023-01/receiver-transfer-tail-green-01/result.json>),
[Full-03](</opt/mldata_ssd/adamas-v2/common-call-block-gates-20261023-01/receiver-command-full-03/result.json>),
[format record](</opt/mldata_ssd/adamas-v2/receiver-command-root-close-20261023-01/format-check-04.json>),
[WholeAST-366 receipt](</opt/mldata_ssd/adamas-v2/receiver-command-wholeast-366-20261023-01/whole-ast-diff-785b4mwc/receipt.json>),
[root WholeAST audit](</opt/mldata_ssd/adamas-v2/receiver-command-root-close-20261023-01/root-final-wholeast366-audit.json>),
[fresh capture receipt](</opt/mldata_ssd/adamas-v2/receiver-command-extent-source-capture-20261023-01/capture-01/receipt.json>),
and [root capture audit](</opt/mldata_ssd/adamas-v2/receiver-command-root-close-20261023-01/root-final-source-capture-audit.json>).

## PointerOf unary operand syntax (2026-10-23; bounded slice)

**VERIFIED** for the measured parser, immutable-tree/source guards, native refusal, regression suite, selected normalized-AST projection, and v38 source inventory. The full suite passed 3,454 examples; Format-03 checked 14 paths. WholeAST-v13 classified 385 rows (296 matches, 47 both-refused, 38 incomparable, four unsupported gaps, zero comparable mismatches), preserving the prior 366 result rows. V38 is Stable / closure Rejected / NotReady at 206 units (88 Complete / 118 Unsupported / 0 Rejected), preserving all v37 URIs and statuses. The first mutex diagnostic remains the macro-control range `[2596,2647)`.

The measured `pointerof(local : Int32)` form remains Pin-valid but candidate-rejected at the type annotation colon `[16,17)` with `ExpectedRightParen`. Direct `pointerof(self)` is Rejected; grouped `self` and Return/Yield operands remain Unsupported. This slice does not establish PointerOf lowering, addressability semantics, full source closure, or S1/bootstrap support. See the [PointerOf SDD](docs/POINTEROF_EXPRESSION_SDD.md), [full-suite audit](</opt/mldata_ssd/adamas-v2/pointerof-root-close-20261023-01/root-final-suite-audit-01.json>), [format record](</opt/mldata_ssd/adamas-v2/pointerof-root-close-20261023-01/format-03.json>), [WholeAST-v13 audit](</opt/mldata_ssd/adamas-v2/pointerof-root-close-20261023-01/root-final-wholeast385-audit-01.json>), and [v38 capture audit](</opt/mldata_ssd/adamas-v2/pointerof-root-close-20261023-01/root-v38-source-capture-audit-01.json>).

## Common macro-expression wrappers (2026-10-23; bounded slice verified)

**VERIFIED within the bounded parser, source-ownership, native-refusal, regression, AST-preservation, and source-inventory scope; adversary review ROBUST.** Focus-08, Full-04, and Format-05 are root-audited green, with unchanged test inputs. WholeAST-385 preservation, the four-row projection refusal guard, and the V40 source-inventory capture passed their declared checks. The V40 observer itself is Stable / closure Rejected / NotReady. The wider compiler/bootstrap objective remains IN PROGRESS; macro evaluation, native macro generation or execution, full source closure, and S1/bootstrap remain outside this slice.

The parser represents `{% expression-or-sequence %}` control wrappers and `{{ one-expression }}` output wrappers using shared expression grammar, immutable macro-name mode, existing assignment bindings, and scanner-authenticated source intervals. Wrapper shape validation is narrow; a node wholly contained in a matched macro body must have the exact wrapper ancestor. This does not provide general full-source coverage and does not constrain caller-selected lower-level roots. The marker index is distinct from parser completion: after valid-UTF-8 validation, absence of both exact opener byte pairs (`{{` and `{%`) proves an empty marker inventory. If either pair is present anywhere, a complete typed ParserDemand scan is required and may complete or refuse; incomplete scans fail closed and do not imply absence.

Focus-08 passed 252 examples with zero failures/errors/pending; Full-04 passed 3,501 with zero failures/errors/pending; Format-05 checked 31 Crystal paths with rc=0. All 841 test inputs were unchanged. WholeAST-385 preserved all 385 baseline result-row objects in the independent offline replay; categories were 296 `match`, 47 `both_refused_distinctly`, 38 `incomparable`, and 4 `unsupported_gap`, with 112 self-tests and 16 raw-stream size/hash checks passed. The runner checked process-group liveness during execution, but its receipt does not serialize historical process-group IDs or false probe outcomes; do not treat this as a durable per-group attestation. The four-row projection guard checked 233 live-input rows, six raw logs, and an exact four-record replay; an in-memory ordinary-number mutation from 1 to 2 was rejected with `ordinary number payload mismatch`. Root audit reports the bounded preservation and projection-refusal scope as ROBUST. See [Focus-08](</opt/mldata_ssd/adamas-v2/common-call-block-gates-20261023-01/macro-expression-focus-08/result.json>) (SHA-256 `e0edafe07a978f58e7e9a4a65b7f8429b174d4f38d3244d73bf4465fab689c24`), [Full-04](</opt/mldata_ssd/adamas-v2/common-call-block-gates-20261023-01/macro-expression-full-04/result.json>) (SHA-256 `e85c01b522820e969f785f0a3d471713c329629b8e91e08c61946e8eadd29ba7`), [Format-05](</opt/mldata_ssd/adamas-v2/common-call-block-gates-20261023-01/macro-expression-format-check-05/result.json>) (SHA-256 `6dd2532d25ef86e76251843939fb671060874062db85faa448acda38d88b5f5b`), [WholeAST-385 receipt](</opt/mldata_ssd/adamas-v2/common-macro-wholeast385-20261023-02/whole-ast-diff-key4zhej/receipt.json>) (SHA-256 `c9b2c33c12c701e87426f5940ad688ec9e01a88d52da671ed0c700118325526c`), [projection receipt](</opt/mldata_ssd/adamas-v2/macro-projection-guard-20261023-02/receipt.json>) (SHA-256 `de867b9a4362f7674eb6cfd7ba0180aaf7ca7e2a5d80f4a11bea4578572acedd`), and [root audit](</opt/mldata_ssd/adamas-v2/common-macro-root-close-20261023-01/root-wholeast-projection-audit-01.json>) (SHA-256 `c5dc5f3f691972319a84dfd2ba6dcc2bb4c387e23b61d3cc676afb4ff172e0d4`).

V39's RED receipt is retained at [V39 receipt](</opt/mldata_ssd/adamas-v2/common-macro-source-capture-v39-20261023-01/capture-01/receipt.json>) (SHA-256 `37c5674089a2ca2bec2235b1bf57abd310c8f4bfe6bd060e40c60e23aafa2ebe`). Root traced it to executable `self` atoms in new private helper source; explicit constructors removed them. The seven-example live-source regression gate moved from one failing assertion to zero failures; the associated source assertion advanced from Unsupported to Complete. V40 now uses frozen source map bc11d408fdcf09c0d499a4bdda0b6365893eab5b8f3b3066ae3621672805de8e over 222 `src/bin` files at base HEAD fb5b1b8c1bd55df7950bdd5b1d434c663dbd1661. It reports Stable / closure Rejected / NotReady at 214 units (91 Complete / 123 Unsupported / 0 Rejected), preserves all 206 prior URIs and all 88 prior Complete units, and has `sync/mutex.cr` as its only prior status change (now Complete). Four new macro helpers are Unsupported; `sync/errors.cr` and `sync/type.cr` are Complete; `sync/lockable.cr` and `sync/mu.cr` are Unsupported. See [V40 report](</opt/mldata_ssd/adamas-v2/common-macro-source-capture-v40-20261023-01/capture-01/probe-report.json>) (SHA-256 `ba49d21ebe74f3b59c3912b5c6b61f76d2ac14b142f09af198c05bd6dd8ee65d`), [receipt](</opt/mldata_ssd/adamas-v2/common-macro-source-capture-v40-20261023-01/capture-01/receipt.json>) (SHA-256 `4b82d972f32d22d5c76c56c71711914e2ca2e2c4130254ac36f540d6583e0a5e`), and [root audit](</opt/mldata_ssd/adamas-v2/common-macro-root-close-20261023-01/root-v40-source-audit-01.json>) (SHA-256 `157c6ee82e612eca67fc678f00cb7102f6aa3df8293c54dfc355c77fa1a6c125`). The next parser frontier is `set.cr` Include `Enumerable(T)` at `[787,788)`, not the first global diagnostic.

The public `Lexer.lex` returns typed `Unsupported`; the whole-AST observer returns typed `ProjectionUnsupported` with the new kinds unmapped and no partial artifact. The generic legacy AST adapter may take its unhandled-kind exception path; no typed-behavior claim is made for it. The native consumer refuses the whole wrapper. Macro expansion/evaluation, native macro execution/lowering, full source closure, full Crystal compatibility, and S0–S3 bootstrap are not established. See the [SDD](docs/COMMON_MACRO_EXPRESSION_SDD.md).

## Direct nominal Include `Path` and `GenericType` (2026-10-23; bounded syntax verified)

**VERIFIED within the bounded parser, source-owned tree-integrity, regression, formatting, and parse-only inventory scope.** One `Path` or adjacent `GenericType` target is admitted as a direct member of the final `NominalBody` of a `ClassDef` or `ModuleDef`; recursive type arguments reuse the existing grammar. The nine-spec focus passed 54 examples, Format-01 checked nine paths, and Full-01 passed 3,507 examples with zero failures/errors/pending on 843 unchanged inputs.

Root-audited V41 is Stable / closure Rejected / NotReady at 214 units (91 Complete / 123 Unsupported / 0 Rejected), preserving all 214 V40 URIs and all 91 prior Complete units. In `set.cr`, the frontier advanced from Include `[787,788)` to the external/internal keyword-only parameter with instance-variable binding, `protected def initialize(*, using_hash @hash : Hash(T, Nil))`, at `[1172,1182)`. The capture is parse-only and does not establish source closure. Include has no target resolution, mixin, type, HIR, or native semantics; full Crystal compatibility and S1/bootstrap remain open. See the [SDD](docs/INCLUDE_MEMBER_SDD.md), [focused result](</opt/mldata_ssd/adamas-v2/common-call-block-gates-20261023-01/include-generic-focused-01/result.json>), [full result](</opt/mldata_ssd/adamas-v2/common-call-block-gates-20261023-01/include-generic-full-01/result.json>), [format result](</opt/mldata_ssd/adamas-v2/common-call-block-gates-20261023-01/include-generic-format-check-01/result.json>), and [V41 report](</opt/mldata_ssd/adamas-v2/include-generic-source-capture-v41-20261023-01/capture-01/probe-report.json>).

## Typed external/internal method-parameter aliases (2026-10-23; bounded syntax verified)

**VERIFIED within the bounded parser, source-authenticated immutable-tree, binding, focused/full regression, and format scope.** The admitted form is a typed external/internal alias on a receiver-free nominal `MethodDef`, with identifier or instance-variable internal binding, before or after a bare `*`, and with typed defaults. The immutable `ExternalParameterNameMetadata` records the exact external identifier and source span; `name`/`name_span` remain the internal binding identity. Defaults and method bodies resolve the internal name. Guards reject equal-name ambiguity, repeated internal names, repeated external labels (including collisions with ordinary implicit labels), malformed external/internal layouts, foreign or clipped spans, metadata on the wrong node kind, and aliases without the required nominal method owner. A tested distinct cross-role collision (one alias external label matching another parameter's internal name) remains valid.

Untyped aliases, root-owned aliases, explicit `self`-receiver aliases, and quoted external labels remain Unsupported. The missing-space-before-colon adversary is rejected by the current parser; that boundary is source-derived from Pin's `parse_def_param`/`parse_param_name` logic and was not one of the 18 paired fixtures. The 18-case Crystal 1.21.1 Pin pair records parser outcomes, not feature parity: the candidate observer predates this implementation, and its Pin tree observer stops at the protected visibility modifier, so it does not establish a normalized `Set` method/argument tree. The pair report is [here](</opt/mldata_ssd/adamas-v2/external-parameter-next-frontier-20261023-01/reports/external-parameter-pair-report-02.json>) (SHA-256 `197a02aecc09b31bba1c6d61241cb26a103d0577c7729c4df87705cbe2dc4deb`).

Focus-02 passed 59 examples; Full-01 passed 3,542 examples with zero failures/errors/pending; Format-02 checked 13 Crystal paths. The source state was based on HEAD `f82de9a619d94a2e8f3e99927da6c1b2bb4dd36d` plus nine production-source changes. V42's frozen 222-file source map is SHA-256 `5d8856ecd8a896d4a43e6ecdd6f85e2b9b3443d33cdd19ab3a1bc621db2d0a51`. Its parse-only capture is Stable / closure Rejected / NotReady at 214 units (91 Complete / 123 Unsupported / 0 Rejected), with 123 untruncated diagnostics; all 214 prior URIs/statuses and all 91 prior Complete units were preserved. Five diagnostic arrays changed; the `set.cr` frontier moved from the alias at `[1172,1182)` to the receiver-qualified method result restriction at `[1320,1321)`. The capture did not invoke the product compiler or native compiler. It does not establish source closure, HIR/native support, or S1/bootstrap.

Evidence: [formal-name extension](docs/COMMON_DEFINITION_GRAMMAR_SDD.md#externalinternal-formal-name-extension), [focused result](</opt/mldata_ssd/adamas-v2/common-call-block-gates-20261023-01/external-parameter-alias-focused-02/result.json>) (SHA-256 `00a6771450b400f87d931683439b35d021503c7c6ba690908d8635132747a16a`), [full result](</opt/mldata_ssd/adamas-v2/common-call-block-gates-20261023-01/external-parameter-alias-full-01/result.json>) (SHA-256 `eac3ff5add4406c59005218ed15fd3a5f99309e882dd9b0612e320fca4da1092`), [format result](</opt/mldata_ssd/adamas-v2/common-call-block-gates-20261023-01/external-parameter-alias-format-check-02/result.json>) (SHA-256 `405d04860f1daa44c0a91170df069fa2d69dede04b8ec6c6279e4182575ea34a`), [V42 report](</opt/mldata_ssd/adamas-v2/external-parameter-source-capture-v42-20261023-01/capture-01/probe-report.json>) (SHA-256 `e38343dd82cd044d46660cf49e0b1b8bd7f0044b5adea2f9cc9c55cabd954053`), [V42 receipt](</opt/mldata_ssd/adamas-v2/external-parameter-source-capture-v42-20261023-01/capture-01/receipt.json>) (SHA-256 `f86e3a09767ee47bbeecd5db23bb78a608a6f5389c35c41c11478721df36a797`), [V42 cleanup record](</opt/mldata_ssd/adamas-v2/external-parameter-source-capture-v42-20261023-01/capture-01/cleanup.json>) (SHA-256 `3f9338b715ede975d6f1567a8a964606def1045306b4b2cf2cec28fd6b6868be`).
Refresh this evidence after parser/source/oracle-profile or owner/lowering contract changes; the next frontier is paired discriminators for shared method-signature, generic-expression, and statement-owner gaps, not a Set-specific exception.

## Source-ordered declaration inventory (2026-10-23; bounded implementation)

`ProjectDeclarationInventory` now exposes source-ordered root and nominal declaration facts from a successful captured HIR snapshot. The additive view preserves canonical owner and receiver categories, visibility, generic/raw syntax handles, separate full-source ordinals, and `Complete`/`Partial(UnknownSet)` coverage. The existing nominal/require ordinals and scalar/native consumers remain unchanged. This inventory classifies source only: it does not resolve names or overloads, bind or infer generics, lower bodies, or compile native code.

The focused `declaration-inventory-barriers-green-04` gate passed 7 examples with zero failures/errors/pending on 850 unchanged inputs ([result](</opt/mldata_ssd/adamas-v2/common-call-block-gates-20261023-01/declaration-inventory-barriers-green-04/result.json>), SHA-256 `520586f2d04485a6bee01e1c44bac599c6331785f75df21386c8b4e95914f08f`; input-map SHA-256 `6c2f6088fbfd1f607a86d70767d4b8a3b49bbb6b10692bca0a4db62e3daf8e95`). The exact eight-path formatter check passed with unchanged inputs ([result](</opt/mldata_ssd/adamas-v2/common-call-block-gates-20261023-01/declaration-inventory-format-check-03/result.json>), SHA-256 `b18908537ce82cddc9c58c9e2f6a9c103311c65dc7d45cce5bb1de661cf5f0df`). An earlier broad invocation accidentally included a trailing `.` and ran 3,567 examples with nine failures in the pending shared-header spec (`spec/frontend/common_definition_header_spec.cr`); it is not full-suite-green evidence. This result does not establish full source closure, native support, or S1/bootstrap. See the [bounded inventory SDD](docs/SEMANTIC_SDD.md#initial-source-declaration-inventory-slice-implemented-bounded-facts-only).

## Base-aware integer literal parser boundary (2026-10-23)

**VERIFIED within the bounded parser/payload, source-authenticated tree, invalid-input refusal, regression, and formatting scope.** The parser admits lowercase `0x` inference across I32/I64/U64 boundaries and decimal/lowercase-hex `_i32`/`_u32`, preserving authored spelling, normalized value, literal kind, and source span. The paired 32-row result is 20 Complete / 11 Rejected / 1 Unsupported; the remaining `0X30` divergence is explicitly outside the lowercase admission boundary. Focused verification passed 72 examples, the integrated suite passed 3,663, and format checked 11 Crystal files. The new literal kinds remain native-fail-closed, with no UInt32 ABI representation. This does not establish complete decoder AST parity or execution, full Crystal compatibility, or bootstrap. See the [SDD](docs/DECIMAL_LITERAL_VERTICAL_SDD.md), [focused receipt](</opt/mldata_ssd/adamas-v2/numeric-literal-radix-integrated-20261023-02/runs/focused-numeric-02/receipt.json>), [full-suite receipt](</opt/mldata_ssd/adamas-v2/numeric-literal-radix-integrated-20261023-02/runs/full-numeric-02/receipt.json>), [format result](</opt/mldata_ssd/adamas-v2/numeric-literal-radix-integrated-20261023-02/runs/format-numeric-02/result.json>), and [Pin matrix](</opt/mldata_ssd/adamas-v2/common-numeric-literal-discriminator-20261023-01/run-04/result.json>).


## Same-walk source call-site facts (2026-10-23; syntax-only)

The existing captured-source walk records one invocation fact per supported call site and seals it through the same require/reopening order as declarations. `CallWithBlock` is one outer invocation; ordered raw children are retained without assigning receiver or argument roles. Declaration-scope sites preserve their exact `UnexpandedHook` barrier; non-declaration scans claim no barrier. Facts are snapshot-qualified syntax provenance only and do not resolve calls, classify runtime versus macro behavior, or discharge unknown coverage. The focused contract passed 2 examples ([result](</opt/mldata_ssd/adamas-v2/project-callsite-facts-20261023-01/run-13/result.json>), SHA-256 `22fefc1547cd6741bb91bc4021391b037bdb9c7ecb50465aa5df3820ed54f622`); the exact eight-path format check passed with unchanged inputs, and the filtered full suite passed 3,685 examples with zero failures/errors/pending on base HEAD `fd10d6a` plus eight source overlays (2,580 inputs unchanged). Evidence: [full receipt](</opt/mldata_ssd/adamas-v2/project-callsite-facts-20261023-01/final-validation-02/runs/full-02/receipt.json>) (SHA-256 `226ab62dacff3ddd9384ee4665e1904b2f189bc85c6146f85271f30fd8a7ebb8`), [format result](</opt/mldata_ssd/adamas-v2/project-callsite-facts-20261023-01/final-validation-02/call-site-facts-format-check-02/result.json>) (SHA-256 `76ddd30e99d3d31d661a8968770861061c6daaf280af0dcecd2c19378306a7ea`). These checks do not establish call resolution, native lowering, source closure, or S1/bootstrap.

## Exact native/HIR source bridge (2026-10-23; reference conversion)

`ProjectHirNativeSourceBridge` retains one native source seal and the HIR snapshot captured from that seal's exact parsed snapshot. Native refs and HIR handles round-trip only through both retained owners and the identical captured tree; foreign seals, recaptured HIR handles, and stale revisions refuse. A two-unit required-child test round-trips root and child declarations through one retained inventory. The filtered full suite passed 3,689 examples with zero failures/errors/pending on base `fd10d6a` plus eight call-site-fact and two bridge source overlays over 2,582 unchanged inputs ([receipt](</opt/mldata_ssd/adamas-v2/project-hir-native-source-bridge-integrated-fd10d6-20261023-01/runs/full-01/receipt.json>), SHA-256 `82a83c0670dae76123f72d82b4a5cca155a31e04a2eac256dd41024d4074c1a5); the exact ten-path format check passed ([result](</opt/mldata_ssd/adamas-v2/project-hir-native-source-bridge-integrated-fd10d6-20261023-01/native-source-bridge-format-check-01/result.json>), SHA-256 `377a055d3f36422bf035c12ef09520e6d87baa00fdf9412bd96bf23cbf218490). This is a source-reference bridge only, not call resolution, native execution, source closure, or bootstrap ([SDD](docs/SEMANTIC_SDD.md#exact-nativehir-source-bridge-verified-reference-conversion-only)).

## Bounded typed callable declaration query (2026-10-23; signature selection only)

`ProjectCallableIndex` selects an exact captured declaration signature for a root call under explicit `Int32`/`Bool` argument-type demand inputs. Its bounded candidate profile is a direct public static method on a direct root class with supported absolute `::Int32`/`::Bool` annotations. `Found` certifies declaration selection and returns the declared result type; it does not infer arguments or typecheck the selected body. Known exact type mismatch is `Absent`; unresolved type/owner lookup, unsupported same-name candidates, or any remaining declaration hook/barrier is `Unknown`. Later identical supported signatures win by captured source order. This is not a general call resolver, generic binder, native lowerer, source-closure result, or S1/bootstrap evidence.

The full suite passed 3,676 examples with zero failures/errors/pending on base HEAD `6a4745d9ada6dc3a3f9f907c4f233c06b1e1d0e3` plus nine tested Crystal-source overlays over 2,577 stable inputs ([receipt](</opt/mldata_ssd/adamas-v2/typed-callable-index-final-20261023-01/runs/full-02/receipt.json>), SHA-256 `ec6969a7591195c9e26e2b1601a084e5db93886cb85e469cda33096521d6fecd`). The exact nine-path format check passed ([result](</opt/mldata_ssd/adamas-v2/typed-callable-index-final-20261023-01/typed-callable-index-format-check-03/result.json>)). The next consumer must obtain argument types from checked lowering, validate bodies, and preserve all unresolved call/hook barriers. Refresh this evidence if the index contract, its source-capture inputs, or its bounded type profile changes.

## Source-owned TypeAlias declarations (2026-10-23; bounded parser scope)

One shared TypeAlias production admits direct root, module, class, and struct declarations, including abstract classes. Authored private/protected visibility is retained as a `VisibilityModifier` parent; this is syntax structure only. Method/conditional aliases and enum aliases remain tree-free `Unsupported` in the candidate, with the Pin boundary measured on four controls. Semantic alias facts remain `Unknown`, with no resolution or capability grant. The integrated suite passed 3,694 examples with zero failures/errors/pending; the exact 13-file pinned formatter passed. Root review is ROBUST within this bounded parser and source-owner scope. See [SDD](docs/COMMON_DEFINITION_GRAMMAR_SDD.md#source-owned-typealias-declarations-2026-10-23-verified-bounded-slice), [full receipt](</opt/mldata_ssd/adamas-v2/common-alias-visibility-repair-20261023-01/final-validation-01/runs/full-01/receipt.json>), [format receipt](</opt/mldata_ssd/adamas-v2/common-alias-visibility-repair-20261023-01/final-validation-01/format-02/receipt.json>) (SHA-256 `2596bcf286edb0eee69673d3c153c35851a621755d894a31f1cbcace8d91331a`), and [Pin controls](</opt/mldata_ssd/adamas-v2/common-alias-owner-boundary-controls-20261023-01/run-03/result.json>). Refresh after parser, validator, spec, fixture, or pinned-oracle changes; this is not type-resolution, native, source-closure, or bootstrap evidence.

## Source-call-site batch selection and reconciliation (2026-10-23; bounded semantic scope)

`ProjectCallableBatchSession` selects declarations at exact inventory-issued call sites under supplied scalar argument types, records exact ordered-child witnesses for `Int32 + Int32 -> Int32`, `Int32 * Int32 -> Int32`, and `Int32 > Int32 -> Bool`, and reconciles each declaration hook with its disposition. It retains all other hook/non-call barriers and rejects conflicting demands and foreign or stale sites. A successful session preserves raw inventory coverage as `Partial`; it does not validate callable bodies, infer actual argument types, publish a native graph, or establish source closure/bootstrap.

The integrated full-03 gate passed 3,701 examples with zero failures/errors/pending on 2,586 unchanged inputs using pinned Crystal 1.21.1. Its six changed source paths are `src/adamas_v2.cr`, `src/adamas_v2/semantic/project_callable_index.cr`, `src/adamas_v2/semantic/project_callable_batch_types.cr`, `src/adamas_v2/semantic/project_callable_batch_session.cr`, `spec/semantic/project_callable_index_spec.cr`, and `spec/semantic/project_callable_batch_session_spec.cr`; `project_callable_index_types.cr` was unchanged. The receipt records source state `cdb1d55b4a91878f596d977ed9ca8af8fee5d48c+typed-call-batch-overlay-06-require-order-01` ([receipt](</opt/mldata_ssd/adamas-v2/typed-call-batch-20261023-02/runs/full-03/receipt.json>), SHA-256 `b5a3978ce066d2e00a881e0df2f335989aaeeef7208d917691735554b21850d0`; [stdout](</opt/mldata_ssd/adamas-v2/typed-call-batch-20261023-02/runs/full-03/stdout.log>), SHA-256 `8689c1469f4f793bbcf4dbdb22db61d58bc322331af13541bc757abfe45fb7b1`; [exact six-path format result](</opt/mldata_ssd/adamas-v2/typed-call-batch-20261023-02/typed-call-batch-format-check-03/result.json>), SHA-256 `5c07a7b7729437eb80eae803fc094998b78f2521c4042c338eaecbf304eefdda`). This evidence expires when the callable index/session, source inventory, or tests change. See the [semantic SDD](docs/SEMANTIC_SDD.md#source-call-site-batch-selection-and-reconciliation-implemented-bounded-evidence-only).

## Union type continuation after `|` (2026-10-23; bounded parser scope)

The shared type parser now admits newline, comment-plus-newline, and blank-line trivia immediately after `|` in the measured alias and typed-signature contexts, preserving ordered arms and source spans. Newline before the pipe, a missing right arm, and a semicolon after the pipe remain tree-free candidate refusals. The nine-row Pin pair completed six accepted layouts and three refusal controls; the pre-pipe refusal classification differs from Pin. Focused-07 passed 85 examples, the exact five-file format check passed, and the integrated full suite passed 3,708 examples with zero failures/errors/pending on 2,586 stable inputs. Root review is ROBUST within this syntax/source-span scope, not general Crystal compatibility or semantic/native support. See the [SDD](docs/COMMON_DEFINITION_GRAMMAR_SDD.md#union-pipe-continuation-2026-10-23-verified-bounded-slice), [Pin pair](</opt/mldata_ssd/adamas-v2/common-union-trivia-repair-20261023-01/pair-current-02/run-02/result.json>), [format receipt](</opt/mldata_ssd/adamas-v2/common-union-trivia-repair-20261023-01/final-validation-01/format-01/receipt.json>), and [full receipt](</opt/mldata_ssd/adamas-v2/common-union-trivia-repair-20261023-01/final-validation-01/runs/full-01/receipt.json>). Refresh after changes to the shared type parser, source layout, validators, fixtures, or pinned oracle.

## Common project native call graph (2026-10-24; bounded execution)

One checked root expression and one source-qualified worklist now compose free-function and direct-root public static-method calls over the retained HIR/source bridge. Actual argument and body-result checks precede shared batch reconciliation and publication. The strict signature profile requires absolute `::Int32`; cycles, ambiguous families, missing targets, and type mismatches have no-artifact refusal controls. Runtime witnesses emitted `VALUE 22065` and `VALUE 436`; the separate foreign-HIR control checks snapshot rejection only.

The filtered full gate passed 3,719 examples with zero failures/errors/pending at `14afd94b486725b90b4520d52a070423eb60c6ec` plus 14 reviewed source/spec overlays; all 2,595 inputs and pinned Crystal 1.21.1 remained unchanged. The exact 14-file format gate passed. Root review is ROBUST within this graph/refusal scope. See the [SDD](docs/COMMON_PROJECT_CALL_GRAPH_SDD.md) and [full receipt](</opt/mldata_ssd/adamas-v2/common-project-call-graph-20261024-root-validation-01/runs/full-02/receipt.json>) (SHA-256 `23e7fc8f0ca764d82dcf441bf14a8db0cb9fc6fbff48bf1abee73127c0b222c8`). Refresh after source bridge/index, graph, lowering, dispatch, backend, spec, pin, or input-set changes. Nested lexical owners, general inference/dispatch, source closure, and S1/S2/S3 bootstrap remain open.

## Recursive `is_a?` type operands (2026-10-24; bounded parser syntax)

**VERIFIED within the recursive syntax, source-owned tree, regression, formatting, and integrated-suite scope.** The dedicated IsA type position reuses recursive Path, GenericType, GroupedType, UnionType, and NilableType grammar; NamedTypeArgument is admitted only as a direct generic child. Pin accepts `value.is_a?(Box(path: String))`, and the regression asserts the exact IsAPredicate → GenericType → NamedTypeArgument → Path structure, ordered edges, and source spans. Focus passed 70 examples, the exact 29-path format check passed, and the integrated full suite passed 3,754 examples with zero failures/errors/pending on 2,596 unchanged inputs, at base `bf3c631c308386ca653b5d0d3df854d7ec0aa8bf` plus 29 reviewed Crystal-source overlays. Full receipt: [full-03](</opt/mldata_ssd/adamas-v2/common-is-a-root-validation-20261024-03/runs/full-03/receipt.json>) (SHA-256 `b3d3e5ede0c645838c4784b6c61e94d43d3fd83987742ab24f1cdd82a88f81f6`); format receipt: [all-29](</opt/mldata_ssd/adamas-v2/common-is-a-root-validation-20261024-03/format-all-03/receipt.json>) (SHA-256 `27b1fccfc050c50d0e9052dd9610e98719c7295ca7bfe473b44143bc0f05ff80`). The earlier full-01 stopped before tests on a Crystal code-generation ICE, fixed by explicitly typing the worklist as `Tuple(NodeRef, Bool)`; full-02 exposed a stale expected-Unsupported assertion for the Pin-accepted named argument, corrected with a source/shape assertion. This does not establish named-type resolution, runtime narrowing, native IsA execution, source closure, or S1/bootstrap. Refresh after relevant parser, validator, fixture, pinned-toolchain, or input-map changes; roll back the recursive admission if the source/shape checks or Pin-aligned tests regress.

## IsA postfix owner-preservation follow-up (2026-10-24; bounded parser/source-ownership scope)

**VERIFIED within the tested source-authenticated owner route, source-shape guard, formatting, and integrated-suite scope; root review was ROBUST within this slice.** The route preserves direct postfix condition→Block→common CallWithBlock ownership, including mixed And/Or and multistatement bodies. Postfix control nested inside another statement in a do/end block remains Unsupported. A source-shape forgery guard rejects shifted ownership. The first owner check rejected the adjacent `break(1) unless ...is_a?(...)` preservation fixture because the Break node excludes the consumed `)`; reusing the existing consumed-extent source fact repairs that case. The default raw-span path remains unchanged.

The bounded focus passed 46 examples; formatting passed for the exact four-path set; full passed 3,871 examples with zero failures/errors/pending on 2,605 unchanged inputs, at base `494cb19` plus five frozen overlays. The root post-run audit is [recorded here](</opt/mldata_ssd/adamas-v2/common-typed-local-expression-integration-20261024-03/root-post-execution-audit.json>) with SHA-256 `dd5a4fddef9abbee5d78b302829120c965c1f0c58c79950800105afb2bf47dce`.

This is parser/source-ownership evidence only; it establishes no type resolution, runtime narrowing, native IsA execution, source closure, or S1/bootstrap. Refresh after relevant parser, source-edge, ownership validator, fixture, pinned-toolchain, or input-map changes.

## Postfix continuation after completed call blocks (2026-10-24; bounded parser verified)

The expression parser resumes its shared postfix pass after a completed `do ... end` attachment, allowing measured suffixes and alternating suffix/block chains. The existing attachment parser continues to authenticate the block and its source spans. The repeat loop uses the committed cursor position for progress; a lookahead-producing `current_item` check had caused the first full attempt to regress floor-division parsing.

The filtered full-03 gate passed 3,788 examples with zero failures, errors, or pending on 2,598 unchanged inputs based on `24ae3c6` plus four reviewed postfix overlays. Format-03 passed for all three checked files, with hashes unchanged. Full-02's sole failure was a test assertion against `NumberLiteral.name`; the corrected regression checks node kind and `value`. See the [SDD](docs/COMMON_CALL_BLOCK_GRAMMAR_SDD.md#postfix-continuation-after-completed-doend-blocks), [full receipt](</opt/mldata_ssd/adamas-v2/common-block-postfix-cursor-progress-final-validation-20261024-02/runs/full-03/receipt.json>), and [format receipt](</opt/mldata_ssd/adamas-v2/common-block-postfix-cursor-progress-final-validation-20261024-02/format-03/receipt.json>). This is bounded parser evidence, not general Crystal, runtime, native, source-closure, or bootstrap evidence. Refresh after relevant parser, cursor, attachment-validator, spec, or pinned-oracle changes.

## Common unary tilde syntax (2026-10-24; bounded parser)

**VERIFIED** within the measured parser/source-shape, native-refusal, format,
full-suite, and input-preservation scope. Prefix `~` composes as a recursive
one-child operator Call; receiver `.~` uses existing source-authenticated call
forms. `=~`/`!~`, binary `~`, forged Calls, transfer operands, and native
complement lowering remain closed. The focused 15-example gate and exact
nine-path format check passed; the full gate passed 3,888 examples with zero
failures/errors/pending on 2,607 unchanged inputs. This is selected AST-shape
evidence, not whole-source AST parity, source closure, or bootstrap evidence.
See the [SDD](docs/COMPOSITIONAL_GRAMMAR_SDD.md#common-unary-tilde-2026-10-24-bounded-syntax-verified),
[full receipt](</Volumes/Nata's Data/MLData/adamas-v2/common-unary-tilde-full-validation-20261024-01/runs/full-01/receipt.json>),
[root audit](</Volumes/Nata's Data/MLData/adamas-v2/common-unary-tilde-full-validation-20261024-01/root-post-execution-audit.json>),
[manifest](</Volumes/Nata's Data/MLData/adamas-v2/common-unary-tilde-full-validation-20261024-01/effective-input-manifest.json>),
and [V53 parser-capture boundary](docs/BOOTSTRAP_SDD.md#current-parser-capture-2026-10-24).
