# Adamas Compiler + LSP Frontier SDD

The [Adamas Language Design SDD](ADAMAS_LANGUAGE_DESIGN_SDD.md) defines
the independent language, bounded Crystal migration profile and proposed
[Adamas bootstrap](ADAMAS_LANGUAGE_DESIGN_SDD.md#bootstrap-by-successive-replacement).
The first migration test pairs a lexer predicate with a held-out scanner
operation. The existing S-stage gates apply to the Crystal track only.
Historical full-compatibility goals below describe their original track.
The first [multi-file Adamas modules](#multi-file-adamas-modules) give the
bootstrap a way to split implementation files without global name lookup.

## Adamas product priorities

| Priority | Direction | Evidence for the next decision |
| --- | --- | --- |
| P0 | [`adamas explain`](#explaining-scheduled-programs) for memory, effects and optimization choices | Compare target layout, retained awaits and allocation proof across changes. Current reports cover scheduled programs. Expand effect explanations as new library operations land. |
| P0 | [Standard library review and paired APIs](ADAMAS_STDLIB_SDD.md) | [Exact input](#typed-exact-input) isolates stream failures. The [shared decoder](#one-checked-byte-decoder) consumes C and scheduled input. [Complete output](#complete-writes-from-a-borrowed-view) drains a view. [Owned reads](#checked-ownership-of-stream-bytes) pair with fixed-storage input. [Heap budgets](#live-byte-buffer-budgets) account for parallel owners. [Encoding and copying](#encoding-strings-and-copying-byte-values) pair caller storage with owned results. [Formatting](#formatting-one-value) applies both contracts to numbers and strings. [Decimal parsing](#parsing-decimal-numbers) consumes text or a borrowed view in place. [Field and line iteration](#iterating-borrowed-byte-fields-and-lines) yields scoped views from a complete input range. [Streaming records](#streaming-records) span multiple reads. [Streaming CSV](#streaming-csv) respects quoted row boundaries. [Fragments](#processing-unbounded-records-in-fragments) decouple record length from buffer capacity. |
| P1 | Checked `derive` and code generation | Show expanded code, source locations, imported dependencies and inferred effects. Refuse a hidden allocation under `no alloc`. |
| P1 | Executable guide for AI agents | Compile and run the documented examples, and check the expected diagnostics of invalid examples. |
| P1 | External libraries with effect contracts | Exercise a declared ABI, lifetime and effect boundary, including an unknown or incompatible dependency. |
| P2 | Complete demonstration application | Combine multiple modules, concurrent requests, typed failures, streaming I/O and CI budgets in one end-to-end task. |

## ARM64 guest kernel

On Apple Silicon the [runner](../tools/native/test_arm64_guest.sh) builds a
standalone ARM64 ELF, checks the linked instructions and runs sixteen fresh
single-vCPU guests under [Hypervisor.framework](https://developer.apple.com/documentation/Hypervisor).
Seven runs exercise the kernel. Four deliberately cause
[synchronous exceptions](#arm64-synchronous-exceptions) and require a
separate diagnostic exit. Five more check two consecutive
[supervisor calls](#arm64-supervisor-calls-and-return) each. Only the
complete set reports `booted`.

Use a Mac with `kern.hv_support=1`, the pinned LLVM tools, LLD 23.1.8
and the macOS SDK from the hosted manifest. The runner finds Crystal
1.21.1 in the main checkout's oracle cache. To use another pinned
checkout, set `ADAMAS_CRYSTAL` to its `source/.build/crystal` executable.

```sh
tools/native/test_arm64_guest.sh
tools/native/test_arm64_guest.sh --verify-only --output kernel.elf
tools/native/test_arm64_guest.sh --check-elf kernel.elf
```

Only `--output` keeps a file and it requires a new path. Verification
alone reports `verified` with empty `exits`, `faults` and `services`. `--check-elf`
compares the supplied bytes with a fresh proof before using them. Each
run discards its private build tree, signed host and compiler caches.

### ARM64 supervisor calls and return

**Step 124 · 2027-01-01.** A single EL1h test thread issues two
supervisor calls. The [service](../tools/native/arm64_guest/svc.adm)
is a third freestanding Adamas export. It takes an immediate and an
`Int32` argument and returns a checked `Int32`. The first call increments
the argument. The second doubles the first result. For example, a seed
of `20` produces `21` and then `42`. Only x0 changes on return, with
the result sign-extended to 64 bits.

| SVC address | ESR_EL1 | ELR_EL1 | SPSR_EL1 | First instruction after return |
| --- | --- | --- | --- | --- |
| `0x40190` | `0x56001234` | `0x40194` | `0x600003c5` | `hvc #0xadd` |
| `0x4019c` | `0x56009234` | `0x401a0` | `0x900003c5` | `hvc #0xade` |

Slot 4 selects the emergency stack before using memory. For EC `0x15`
the [assembly bridge](../tools/native/arm64_guest/start.S) keeps a
288-byte frame with 16 bytes for the result and padding, the 31
interrupted general registers and the three exception registers above.
The bridge owns the service allowlist. It rejects unknown numbers and
requires the complete tuple to match one row before calling Adamas.
A nonzero status, detail or cleanup, or drift in ELR or SPSR, takes the terminal
`hvc #0xadf` path. The bridge restores x1–x30 and releases the frame.
[ERET](https://developer.arm.com/-/media/Arm%20Developer%20Community/PDF/Learn%20the%20Architecture/Exception%20model.pdf#page=14)
uses the original ELR and SPSR. Advancing ELR by four would skip the
first instruction after the call.

At each HVC the [host](../tools/native/arm64_guest/hypervisor.c)
reads the saved frame before reuse. It checks all 31 saved and live
general registers against the original inputs and the expected results.
After the first checkpoint passes, the host resumes the same vCPU
without changing its registers. Both calls share a five-second deadline.
The second comparison flips all four NZCV bits. DAIF stays
masked, the caller's stack stays at `0x7fff0` with two live canaries and
the emergency stack returns to `0x60000`. Use the captured exception
registers for the report, since post-return ELR and SPSR are not evidence
of their pre-return values. Publish a result only after both checkpoints
and teardown succeed.

The five cases cover positive, negative, zero-result and both boundary
inputs. The probe with seed `-1` returns zero twice, so checking arithmetic
alone cannot detect a missing second call. The stale frame still holds
the original x0 and fails the second check. Both calls stay at EL1.
User mode, interrupt delivery, arbitrary call sites and a general
system call interface remain outside this profile. Only the checked
startup region can issue SVC. The compiler still rejects traps in
freestanding exports.

### ARM64 synchronous exceptions

**Step 123 · 2027-01-01.** An alignment fault can leave the interrupted
stack unusable. The [entry stub](../tools/native/arm64_guest/start.S)
sets `SP_EL0` to `0x60000`, installs `VBAR_EL1=0x40800` and sets
`SP_EL1` to `0x80000`. Both stacks have independent 64 KiB RW/NX
mappings with unmapped gaps. Boot with the seed in `w0` and
`w15=0`. Fault probes set `w15` to 1–4. The SVC test uses 5. The vCPU starts at
EL1h with the MMU off, interrupts masked, alignment checks on and
FP/SIMD trapped.

Of the 16 [Arm exception vectors](https://developer.arm.com/-/media/Arm%20Developer%20Community/PDF/Learn%20the%20Architecture/Exception%20model.pdf#page=16),
only slot 4 at `0x40a00` enters the dispatcher. For exceptions other
than SVC, it unwinds its scratch space on the emergency stack and
restores the original stack selection. The terminal handler reads the
interrupted SP without dereferencing it, switches back to `SP_EL0` and captures
`ESR_EL1`, `ELR_EL1`, `FAR_EL1` and `SPSR_EL1`. A second synchronous
exception after the switch enters slot 0 and stops. The other slots
also stop with distinct `hvc #(0xb00 + slot)` syndromes. The host
rejects each of them.

The [Adamas decoder](../tools/native/arm64_guest/fault.adm) matches a
`CpuFault` and returns an integer tag through the checked export ABI.
The exception class (EC) and, for data aborts, the fault status (DFSC)
are its only inputs. The host's probe selector never enters the decoder.
Zero means unclassified and fails every probe. EC zero identifies the
known `udf` probe here. It does not generally identify an instruction.

| Probe | Adamas result | Observed ESR_EL1 | ELR_EL1 | Interrupted SP |
| --- | --- | --- | --- | --- |
| `udf #0` | `UndefinedInstruction` | `0x02000000` | `0x40080` | `0x80000` |
| `fmov s0, wzr` | `FloatingPointTrap` | `0x1fe00000` | `0x40088` | `0x80000` |
| Load with misaligned SP | `StackAlignment` | `0x9a000000` | `0x40094` | `0x7fff8` |
| Unaligned 64-bit store | `DataAlignment` | `0x96000061` | `0x400a4` | `0x80000` |

The [host](../tools/native/arm64_guest/hypervisor.c) initializes the
exception registers with nonzero values, then checks the captured
64-bit values against the vCPU's [system registers](https://developer.apple.com/documentation/Hypervisor/hv_sys_reg_t).
It checks the saved x0, x25–x29, both stacks, exception level, vector
base and return PC. The remaining general registers are expendable.
The [runner](../tools/native/arm64_guest/host.cr) checks
the expected class, instruction length and saved EL1h state. Only the
data probe gives `fault_far` an address interpretation. It requires a
write, alignment DFSC, valid FAR and address `0x7fff1`. Ignore the raw
register when `far_valid` is false.

The outer `esr` describes the HVC. A successful diagnostic uses
`hvc #0xadb` at EL1t, post-HVC PC `0x40148` and host exit code 2.
Only explicit self-tests accept this outcome. An unexpected exception
during a kernel run fails the run even if the decoder recognizes it.
A stage-2 abort such as writing RX code exits directly to the host,
which reports the guest physical address. None of these faults can resume.

### From source to the last instruction

1. The [builder](../tools/native/arm64_guest/image.cr) explains and
   exports `kernel_main`, `fault_main` and `svc_main`, each from its own captured
   source snapshot under the [freestanding profile](#freestanding-elf-exports).
   Require explicit `no alloc`, zero heap, no kernel helpers and the
   exact input, status and result ABI. Check source, LLVM IR and machine
   code. Retain each checked object's single relocation-free `.text`
   section with the named entry at offset zero.
2. [Link](../tools/native/arm64_guest/kernel.ld) the startup and all three
   objects using only the LLD pin from the Linux manifest. Check the
   sectionless AArch64 ELF64
   `ET_EXEC` header and sole RX `PT_LOAD` at file offset `0x4000`,
   entry and physical address `0x40000`. Check equal file and memory
   sizes, zero padding and every byte of the 4 KiB startup and vector
   region against an independent encoding. Compute all three call targets
   from the checked input lengths. Compare all three linked bodies to
   their retained bytes. Strip only LLD's known zero-filled unmapped
   trailer. No guest loader, libc or fixups run.
3. Pass exactly the checked segment over a private pipe to a temporary
   locally signed host. Map one 16 KiB RX page with zero tail and the
   two stacks. Poison both stacks and the unused input bits. Require
   the expected HVC, diagnostic or kernel result, preserved registers
   and clean teardown. Wrong exits and a five-second timeout fail.

The reference ELF has 30,424 bytes, including 14,040 RX bytes (4,096
startup and vectors, 6,080 kernel, 2,240 decoder and 1,624 service). Its SHA-256 is
`a26de58d8d0e3da4ad1368927937a9193ef2eabb2082befe134af83ba2419f93`.
The digest identifies this build. Acceptance requires fresh verification.
The three `ad_run` layouts measure 520, 232 and 224 bytes respectively, each
with zero heap. The allocation proof covers guest entry through the
terminal HVC under the pinned compiler, ABI and trusted host transport.
It excludes the compiler and host. Mapped stack capacity gives no
static bound on total call depth.

### Kernel workload and alignment regression

**Step 122 · 2027-01-01.** [kernel_main](../tools/native/arm64_guest/main.adm)
yields to a worker, sends a seed on an unbuffered channel and observes
its typed result with `match await`. For nonnegative inputs it returns
`2 * seed + 2`. For negative inputs it consumes the `BootFault::BadSeed`
payload and adds one. The last two cases exercise overflow in the parent
and worker separately. With the Step 123 vectors installed, all seven
cases require `hvc #0xada`, post-HVC PC `0x40040`, EL1h, restored SP,
unchanged exception registers and x19–x29, expected status and value,
and zero detail and cleanup.

The first EL1 run faulted at `0x400bc` with `ESR_EL1=0x96000061`
and `FAR_EL1=0x7ffa4`. LLVM combined zeroing two adjacent 32-bit
fields of `ad_run` (`pool_used` at 492 and `error` at 496) into one
unaligned `str xzr`. The compiler now requires strict alignment for
bare AArch64. The aligned stores passed all seven boots. The object
check alone missed the fault. The original 22,504-byte pre-vector ELF
had SHA-256 `0b34683489bf0ee39d81284a3a1d75fdcabbb4cdba3a8875301f1dc55e4ee5a0`.

### Rechecking the guest

Rerun after changes to the guest, lowering, toolchain, startup, linker,
verifier or VM host. Use the repository test launcher with the pinned
Crystal executable (`--crystal PATH` in a worktree without the oracle).

```sh
ADAMAS_TEST_HYPERVISOR=1 python3 -B scripts/test.py -- \
  spec/native/arm64_guest_spec.cr \
  spec/native/adamas_scheduler_freestanding_spec.cr \
  spec/native/adamas_scheduler_freestanding_elf_spec.cr
```

The [guest specs](../spec/native/arm64_guest_spec.cr) exercise both
source and ABI contracts, 941 single-byte ELF mutations and wrong file
lengths without a VM. The opt-in test adds the sixteen boots and tests
the host independently with altered code and pipe lengths. A second
`udf` at the decoder entry produced slot 0's `0x5a000b00` exit with
PC `0x40804`. Direct branches to all 15 refusal slots test their stop
instructions only. Removing a fault probe must hit its own `hvc #0xadc`.
SVC tests reject a mismatched immediate, site or saved flags, changed
return state, nonzero result metadata, missing ERET and nested SVC.
Separate mutations corrupt each live register, truncate a negative
result or leave the emergency frame on the stack. Overflow must stop
in the failing service with status 8. Both positive and negative overflow
in the second call are tested after a valid first checkpoint.

A fault before vector installation, guard violations, writes to code
and execution on either stack must fail separately in the host.
Withhold the image on a regression and retain the object-only path
until the failed gate passes.

## Freestanding ELF exports

**Step 121 · 2027-01-01.** A caller with a stack and no operating
system can call one named Adamas `fun` with an explicit `no alloc`
contract. The same checked invocation ABI covers an integer leaf, a
bounded `BorrowedBytes` view and a closed graph of tasks. The
[record workers](../spec/native/fixtures/hosted_scheduler/module_record_await/main.adm)
exercise four source files, a channel, a sibling and typed errors.
The compiler emits only `scalar_export.o` and `scalar_export.h`.
Use the generated status and result declarations, including the
caller's obligations for borrowed storage.

With the pinned Crystal 1.21.1 checkout and LLVM 22.1.8 tools, run
from the repository root. Choose `aarch64` or `x86_64` and a fresh
output directory. The manifests pin the build host's tools and
freestanding integer header. They require no target libc or linker.

```sh
crystal build bin/adamas-v2.cr -o adamas
project=spec/native/fixtures/hosted_scheduler/module_record_await
arch=aarch64
target="$arch-unknown-none-elf"
manifest="tools/native/freestanding-$arch.json"
./adamas --experimental-adamas --project-root "$project" --source main.adm \
  --target "$target" --toolchain-manifest "$manifest" --mode release \
  --output-dir "out-$arch"
./adamas explain --check main.adm --project-root "$project" --mode release \
  --target "$target" --toolchain-manifest "$manifest" \
  --require-no-alloc --max-heap-bytes 0 --json
```

For this example both targets report six awaits, two elisions,
1,384 bytes for `ad_run`, zero heap payload and no kernel helpers.
The static run layout excludes other call frames and register spills.
Budget the complete stack separately.

1. **Source.** Require a sealed invocation with a root promise.
   Reject allocation, descriptors, I/O, timers, replay, profiling and
   hosted harnesses. Keep ordinary scheduling, cancellation and
   error observation within the invocation. No scalar fallback.
2. **IR.** Inspect every definition before optimization for the exact
   target, general-register features, `nounwind` and `noredzone`.
   Bare AArch64 also emits `-mstrict-align` and requires the LLVM
   feature `+strict-align` on every definition. Callers must align SP
   to 16 bytes, respect each argument's ABI alignment and allow
   clobbering x18. A platform reserving x18 needs a separate profile.
   Admit only checked arithmetic intrinsics, known literals and
   direct internal calls. Exclude inline assembly and host helpers.
   This profile disables the hosted stack protector. The caller
   must provide an aligned, sufficiently large stack and its protection.
3. **Machine code.** [Clang's freestanding mode](https://clang.llvm.org/docs/UsersManual.html#freestanding-builds)
   can still introduce memory helper calls. Check the final ELF64
   relocatable object with the pinned disassembler before publishing
   an export or reporting a proof. Require a single public entry,
   closed relocations, covered instructions and direct control flow.
   Reject imports, system calls, TLS, stack guards, FP/SIMD registers
   and unsupported encodings. On x86-64 also reject visible negative
   stack-pointer displacements. The general red-zone guarantee relies
   on the pinned code generator honoring [`noredzone`](https://llvm.org/docs/LangRef.html#function-attributes).

The proof covers the compiler-generated invocation in this object.
It trusts the pinned toolchain and the caller's ABI preconditions.
It cannot certify arbitrary machine code, the final link, a boot
path, interrupt safety or a kernel module. A guest image needs its
own startup, link and execution checks.

After any change to lowering, runtime, flags, tools or object checks,
rerun both targets and the [pipeline](../spec/native/adamas_scheduler_freestanding_spec.cr),
[ELF](../spec/native/adamas_scheduler_freestanding_elf_spec.cr) and
[CLI](../spec/cli/explain_check_spec.cr) specs. An unused allocation
before optimization or a helper introduced during code generation
must prevent both publication and a successful explanation.

## Stored Boolean origins

**Step 120 · 2027-01-01.** [G6t](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#g6t-stored-boolean-origins)
lets a stored test constrain later uses of a named loan. The current
path can also determine the stored flag. A source write removes the
link while retaining the sampled value. The
[probes](ADAMAS_LANGUAGE_EVOLUTION_IMPLEMENTATION_PLAN.md#g6t-verification)
cover both directions, shadowing, cancellation, repeat edges,
bounded expansion, task-local writes, CSV replay, owner cleanup and
Linux publication. Repeat after changes to scalar tests, binding
identity, control flow or loan indexing.

## Relations between locals

**Step 119 · 2027-01-01.** [G6s](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#g6s-relations-between-locals)
uses comparisons between unknown locals to rule out impossible reads
of a named slice or struct loan. Copies preserve the old value across
reassignment. Joins admit all outcomes on continuing paths. The
[probes](ADAMAS_LANGUAGE_EVOLUTION_IMPLEMENTATION_PLAN.md#g6s-verification)
cover 144 comparison pairs and 216 chains with controls, repeated
tests, cancellation, shadowing, owner cleanup, CSV replay and Linux
publication. Refresh after changes to comparisons, copying, bindings,
control flow or loan indexing.

## Branch facts in loan analysis

**Step 118 · 2027-01-01.** [G6r](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#g6r-branch-facts-in-loan-analysis)
lets a branch constrain an otherwise unknown local. A later impossible
read no longer prevents a refill or an owner transfer. Signed bounds
cover all continuing arms. A write or a possible cancellation can
invalidate the proof. [Probes](ADAMAS_LANGUAGE_EVOLUTION_IMPLEMENTATION_PLAN.md#g6r-verification)
pair 216 comparisons with controls and cover short-circuit order,
union tags, loops, match bindings, owner cleanup, CSV replay and Linux
publication. Repeat after changes to scalar semantics, bindings,
control flow or loan indexing.

## Known local values in loan analysis

**Step 117 · 2027-01-01.** [G6q](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#g6q-known-local-values-in-loan-analysis)
lets known local values rule out later reads of a named slice or
struct loan. Continuing paths must agree. Repeated writes and
cancellation can invalidate a value before a later read.
[Probes](ADAMAS_LANGUAGE_EVOLUTION_IMPLEMENTATION_PLAN.md#g6q-verification)
pair 300 branch cases with controls and cover contextual outcome
names, loop entry, listener delivery, child tasks, CSV replay, owner
replacement and Linux object publication. Repeat when changing
writes, bindings, scalar evaluation or control flow.

## Reachable loan uses

**Step 116 · 2027-01-01.** [G6p](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#g6p-reachable-loan-uses)
allows a buffer refill or owner replacement when the remaining reads
are unreachable. A possible earlier jump still protects its destination.
[Probes](ADAMAS_LANGUAGE_EVOLUTION_IMPLEMENTATION_PLAN.md#g6p-verification)
pair 300 programs with write-free controls and cover short-circuit
evaluation, scalar matches, listener delivery, CSV replay, typed
failure, owner cleanup and Linux object publication. Repeat when
changing expression order, control flow or loan indexing.

## Last uses across task scope exits

**Step 115 · 2027-01-01.** [G6o](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#g6o-last-uses-across-task-scope-exits)
allows buffer and owner reuse before a final task scope when its
exits cannot reach another read. An earlier cancellation may bypass
a return. An inner scope catches its own cancellations. [Probes](ADAMAS_LANGUAGE_EVOLUTION_IMPLEMENTATION_PLAN.md#g6o-verification)
pair 500 control-flow cases with write-free controls and cover
typed failures, owner replacement, listener delivery, CSV replay and
Linux object publication. Repeat when changing scope exits, loop
targets, block dispatch or loan indexing.

## Loans under shadowing

**Step 114 · 2027-01-01.** [G6n](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#g6n-loans-under-shadowing)
allows a buffer refill or owner transfer when only an inner binding
uses the old name. Real reads after the block and on control transfers
still protect the original owner. [Probes](ADAMAS_LANGUAGE_EVOLUTION_IMPLEMENTATION_PLAN.md#g6n-verification)
cover 108 combinations of nested bindings and aliases, task outcomes,
event delivery, CSV replay and Linux object publication. Recheck when
changing patterns, block parameters, jumps or storage reuse.

## Last uses in nested loops

**Step 113 · 2027-01-01.** [G6m](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#g6m-last-uses-in-nested-loops)
allows a refill or move after a final read even if an inner iterator
or listener repeats. The compiler tracks the nearest loop and task
scope separately and keeps every explicit exit when all branches
transfer control. [Probes](ADAMAS_LANGUAGE_EVOLUTION_IMPLEMENTATION_PLAN.md#g6m-verification)
distinguish reuse of the same slot from a fresh loan on each iteration,
check 500 combinations of arm exits and later reads, and cover CSV
replay and Linux object publication. Repeat when changing control flow, block dispatch or loans.

## Restoring a nested field after conditional moves

**Step 112 · 2027-01-01.** [G6l](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#g6l-conditional-restoration-of-nested-structures)
allows one assignment to `wrap.item` after different arms consume
different fields inside it. A move of `wrap` still blocks that write.
Replacing the child invalidates proofs that used its fields and
preserves disjoint sibling proofs. [Probes](ADAMAS_LANGUAGE_EVOLUTION_IMPLEMENTATION_PLAN.md#g6l-verification)
check 1,458 nested programs, survivor order, failed staging, parked
cancellation, loan conflicts and heap bounds. Repeat when changing
layout, joins, field access, publication or cleanup.

## Restoring a structure after conditional moves

**Step 111 · 2026-12-31.** [G6k](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#g6k-whole-structure-initialization-after-conditional-moves)
lets one assignment restore a local after different `if` or `match`
arms move different fields. An intact alternative still blocks the
write. A separate refill can remove the last guaranteed vacancy.
[Probes](ADAMAS_LANGUAGE_EVOLUTION_IMPLEMENTATION_PLAN.md#g6k-verification)
compare the join with concrete paths and check guarded drop order,
failed staging, cancellation and heap bounds. Recheck on changes to
join edges, slot reservations, descendant writes or publication.

## Reinitializing a local owning structure

**Step 110 · 2026-12-31.** [G6j](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#g6j-reinitializing-a-local-owning-structure)
lets a task restore an owning local or worker parameter after a partial
or whole move or release. The original binding keeps its scope.
A previous generation can remain live in another local or worker.
[Probes](ADAMAS_LANGUAGE_EVOLUTION_IMPLEMENTATION_PLAN.md#g6j-verification)
check independent scalar data, descriptor identity, survivor drop order,
interrupted reads, loop repeats and heap bounds. Recheck when changing
binding lookup, loans, cleanup, worker handoff or memory accounting.

## Reinitializing an owning subtree

**Step 109 · 2026-12-31.** [G6i](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#g6i-reinitializing-an-owning-subtree)
allows `wrap.item = fresh.move` or a complete constructor after moving
or releasing part of `wrap.item`. A whole move updates the drop order
in one step. After successful evaluation, drop only old survivors in
reverse registration order and install the new descriptors and metadata
together. [Probes](ADAMAS_LANGUAGE_EVOLUTION_IMPLEMENTATION_PLAN.md#g6i-verification)
cover cancellation during extraction and I/O, failed operands,
registration order, sibling loans and overlapping heap capacities.
Recheck on changes to projection identity, storage, handoff or cleanup.

## Reinitializing a moved field

**Step 108 · 2026-12-31.** [G6h](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#g6h-reinitializing-a-moved-field)
permits `pair.left = try ByteBuffer.new(n)` or `pair.left = tmp.move`
after every continuing path vacates the same leaf. Keep the old payload
alive under its new owner, restore the field for every repeat and
drop each generation in reverse registration order. The
[probes](ADAMAS_LANGUAGE_EVOLUTION_IMPLEMENTATION_PLAN.md#g6h-verification)
cover failed and interrupted initialization, swaps, scope exits and
larger second-iteration heap peaks. Recheck when storage identity,
destination passing, heap snapshots or cleanup order changes.

## Ownership across loops and scopes

**Step 107 · 2026-12-31.** [G6g](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#g6g-ownership-across-loops-and-scopes)
allows transfers of outer buffers and owning fields on loop exits and
in nested task scopes. Check each repeat against the ordered entry owners.
Join breaks with possible exhaustion, and cancellation with normal scope
exit. The [probes](ADAMAS_LANGUAGE_EVOLUTION_IMPLEMENTATION_PLAN.md#g6g-verification)
compare free order, interrupted allocations, child handoff, loan conflicts
and slot reuse. Recheck on changes to jumps, owner identity, accounting
or cleanup. [G6h](#reinitializing-a-moved-field) adds field initialization.

## Conditional moves at branch joins

**Step 106 · 2026-12-31.** [G6f](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#g6f-conditional-moves-and-drop-at-joins)
allows a scheduled arm to move or release an outer buffer or struct
field in the same loop iteration and task scope. A use after the join
requires ownership on every continuing path. A possible owner keeps
its slot and heap charge until guarded cleanup. The
[probes](ADAMAS_LANGUAGE_EVOLUTION_IMPLEMENTATION_PLAN.md#g6f-verification)
compare native free order, typed exits, loan conflicts, worker handoff
and slot reuse. Recheck after changes to control flow, storage identity,
heap accounting or teardown. [G6g](#ownership-across-loops-and-scopes) extends the exit rules.

## Inferred loan ends

**Step 105 · 2026-12-31.** [G6e](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#g6e-inferred-loan-ends)
lets a task reuse a buffer after the final use of its slices and
named struct loans. A helper or a suspended write keeps its inputs
live until it completes. The [probes](ADAMAS_LANGUAGE_EVOLUTION_IMPLEMENTATION_PLAN.md#g6e-verification)
cover alternate arms, loop exits, cancellation, stale reads after slot
reuse and the allocation proof for a refill after an imported helper.
This changes compile-time admission and heap advice. It adds no runtime
drop or scheduling point. Recheck when aliases, jumps or consumers change.

## Multiple owners and field moves

**Step 104 · 2026-12-31.** [G6d](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#g6d-multiple-owners-and-field-moves)
tracks each owned field and its byte views independently. Reading
`p.right` through a slice leaves `p.left.move` legal. A later failure
during construction drops only initialized leaves in reverse order.
The heap bound includes retained siblings across worker handoff.
The [probes](ADAMAS_LANGUAGE_EVOLUTION_IMPLEMENTATION_PLAN.md#g6d-verification)
compare native free order and field identity. Recheck after changes
to specialization, loans, admission, heap accounting or teardown.

## Move-only generic structs

**Step 103 · 2026-12-31.** A hosted task can wrap one owned
`ByteBuffer` in a [generic struct](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#g6c-move-only-generic-structs),
read it through a lexical loan and move the complete wrapper into a
fresh binding or a named worker. The source dies at the move. The
task retains the cleanup obligation while later arguments run and
until worker admission succeeds. The [verification probes](ADAMAS_LANGUAGE_EVOLUTION_IMPLEMENTATION_PLAN.md#g6c-verification)
check partial initialization, failed launches, cancellation, loop
exits, slot reuse, heap peaks and rejection under `no alloc`.
This first owning profile is single-file and allocating. Module
exports and channel messages keep their existing copy requirements.
Recheck on changes to layout, evaluation order, cleanup or task admission.

## Exported generic value structs

**Step 102 · 2026-12-31.** [G6b](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#g6b-exported-generic-value-structs)
lets direct importers share a value such as `Batch(Int32, 2)` across
helpers, workers and channels. At `1f899459` a blanket guard rejected
generic exports. Two unrelated files declaring `Box(T)` and `Box(U)`
also collided during project registration. The [index](PROJECT_NOMINAL_SDD.md#adamas-module-registration)
now keeps file ownership through replay. The scheduler checks the open
interface in its declaring module, substitutes caller arguments and
checks the concrete layout before reuse. Exported values exclude scoped
handles, borrowed views and buffer owners. The
[verification probes](ADAMAS_LANGUAGE_EVOLUTION_IMPLEMENTATION_PLAN.md#g6b-verification)
cover changed dependencies, copy boundaries, typed failures, native
and replay execution and Linux object proofs. Recheck when changing
imports, layout or ownership rules. [G6c](#move-only-generic-structs)
covers a single-file owning specialization.

## Static array specializations

**Step 101 · 2026-12-31.** [G6a](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#g6a-staticarray-specializations)
keeps an invariant element and constant length in local HIR. A scheduled
struct can bind a length through a stored field such as `StaticArray(T, N)`.
The [tile](../spec/native/fixtures/hosted_scheduler/static_tile.adm)
uses two extents and a channel receive as its fill. Each specialization
checks the word budget, copy and scope rules and the target's private
carrier. An initialized `UInt8` element occupies one word. A task-local
read buffer retains its packed byte representation and cannot be copied.
Re-run the [G6a checks](ADAMAS_LANGUAGE_EVOLUTION_IMPLEMENTATION_PLAN.md#g6a-verification)
when changing declaration identity, storage, transport or target layout.
[G6b](#exported-generic-value-structs) extends this to imported value templates.

## Private generic signatures

**Step 100 · 2026-12-31.** [G5](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#g5-private-declaration-inference)
derives `T -> T` for a direct private parameter return in one Adamas
source. At `1be365b0` the matcher returned unknown for a direct integer
call. The [declaration test](../spec/semantic/adamas_private_generic_signature_spec.cr)
now compares the normalized signature before and after caller edits.
The [native graph](../spec/native/adamas_generic_scalar_spec.cr)
executes `Int32` and `Bool` instances through one rigid generic caller.
A constant, an operation or recursion requires annotations even without
a caller. Inference remains closed to imported declarations, aggregate
execution and effect-bearing entry points. Re-run [G5](ADAMAS_LANGUAGE_EVOLUTION_IMPLEMENTATION_PLAN.md#g5-verification)
after changing source capture, visibility, specialization or scalar publication.

## Named generic constraints

**Step 99 · 2026-12-31.** [G4d](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#g4d-named-constraints)
checks a single `where T is Comparable` in local HIR. At `9c0fd701`
the header failed to parse and abstract methods were inventory barriers.
A local view now accounts for direct abstract methods while leaving
global coverage unchanged. The [matcher](../spec/semantic/adamas_named_constraint_spec.cr)
keeps the same ordinary helper for two conformers and records each
owner's implementation of the selected contract operation separately.
Direct conformance requires a single source contribution. Native
publication, inherited dispatch and imported implementations remain
outside the proof. Recheck [G4d](ADAMAS_LANGUAGE_EVOLUTION_IMPLEMENTATION_PLAN.md#g4d-verification)
after changes to declaration ownership, method resolution or native selection.

## Contextual generic callbacks

**Step 98 · 2026-12-31.** [G4c](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#g4c-contextual-callbacks)
checks direct unary callbacks in one captured `.adm` root. At `2c503685`
a typed Proc could introduce a binder but could not supply the result
of a generic call. The [local matcher](../spec/semantic/adamas_generic_callback_spec.cr)
now follows `g.call(f.call(x))` even when the consumer is written first.
It requires one synchronous invocation of each callback and permits
captures of live scalar parameters in a direct caller. A type fact for
a helper call cannot prove that the helper obeys `no alloc`.

The [product checks](../spec/native/adamas_generic_scalar_spec.cr) locate
an invalid argument or report the inferred signature at a direct call.
Native execution of generic callbacks remains unsupported. Repeat the
[G4c checks](ADAMAS_LANGUAGE_EVOLUTION_IMPLEMENTATION_PLAN.md#g4c-verification)
after changes to source ownership, effects, binding order or native selection.

## Contextual generic literals

**Step 97 · 2026-12-31.** [G4b](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#g4b-contextual-literals)
checks integer and array literals in a single captured Adamas root.
At `9af7f12a` the parser required `of` for `[]` and the matcher needed
pretyped arguments. In the [local checks](../spec/semantic/adamas_generic_constraints_spec.cr),
`same([], [1])` infers `Array(Int32)` in either order. A late input
holds the call pending. A declared `-> Array(T)` can use an invariant
expected result to fill a missing binding. A bare `-> T` cannot.

The [product cases](../spec/native/adamas_generic_scalar_spec.cr)
distinguish the annotation required for `same([], [])` from the
range error on `300` in `same(300, 1_u8)`. The scalar graph still
requires checked `Int32` or `Bool` bindings. Composite execution,
ownership, general effects and overload ranking require further work.
Recheck the [G4b cases](ADAMAS_LANGUAGE_EVOLUTION_IMPLEMENTATION_PLAN.md#g4b-verification)
when changing source ownership, literal decoding, candidate matching,
macro checks or graph admission.

## Rigid scalar generic calls

**Step 96 · 2026-12-31.** The first [G4a implementation](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#g4a-rigid-scalar-composition)
checks generic calls inside an explicit scalar `.adm` definition. At
`895db467` a bare parameter could be returned but `same(x, x)` was refused.
Checking only concrete specializations would hide the error in
`same(x, 1_i32)` when every consumer passed `Int32`. The
[declaration checker](../src/adamas_v2/semantic/project_hir/adamas_scalar_generic_body.cr)
uses the enclosing declaration and formal ordinal before native demand
traversal. In the selected graph, uncalled explicit root generics also
get checked. Unsupported composite signatures and cyclic dependencies
refuse publication even without a caller. The cold checker keeps the
inner calls pending. The native builder must reconcile each instance,
authenticate macros and check the callee bodies.
Publication independently verifies the ordered calls and their targets.

[Product tests](../spec/native/adamas_generic_scalar_spec.cr) exercise a
single body at `Bool` and `Int32` with a repeated `Int32` demand, exact
conflict spans and refused publication. The
[semantic tests](../spec/semantic/project_hir/project_hir_typed_body_checker_spec.cr)
distinguish a rigid outer variable from another declaration's formal
and a second instance from a contradictory demand. The profile remains
one result expression with direct, unique scalar callees. Generic imports,
callbacks, ownership, allocation effects and recursive execution each
need separate evidence.

## Processing unbounded records in fragments

**Step 95 · 2026-12-31.** At `6b2622c5` a whole-row reader had to
retain every byte before yielding. [Fragment loops](ADAMAS_STDLIB_SDD.md#record-and-csv-fragments)
now lend one fixed window at a time. The [scanner](../src/adamas_v2/native/scheduler/fragments.c)
shares [CSV transitions](../src/adamas_v2/native/scheduler/csv.c) with
the whole-row reader. It carries a pending CR or quote across refills.
Even with one byte of storage a displaced byte survives a loan and a
saved position. A completion flag is the earliest point to commit a
unit. Whole-row validation remains available.

The [partition tests](../spec/native/adamas_scheduler_fragments_spec.cr)
compare native pipes and deterministic replay with complete-input
oracles at 1, 2, 5 and 12 bytes. They resume after the first fragment
and check cancellation, pool relocation and late errors. The
[large-input witness](../spec/native/fixtures/hosted_scheduler/long_fragments.c)
checks each byte of 1,052,672-byte payloads through 257 bytes. Its
Darwin arm64 release worker reports 1,096 run bytes including a
260-byte pool, zero requested heap bytes and source, IR and object
proofs. The [offset stress case](../spec/native/fixtures/hosted_scheduler/fragment_offset.c)
sends 2 GiB plus five bytes through a pipe and expects the final
invalid quote to report the saturated Int32 offset.

```sh
ADAMAS_TEST_GIB_STREAM=1 crystal spec spec/native/adamas_scheduler_fragments_spec.cr
crystal spec spec/native/adamas_scheduler_linux_spec.cr --example streaming
crystal spec spec/cli/explain_heap_spec.cr
```

Refresh these checks after changing the scanner, frame layout or
lowering. Reject a change if any partition loses bytes, any incomplete
unit gets a final flag, or a hidden allocator injected into the scanner,
refill or position helpers reaches publication. The Linux tests inspect
cross-compiled objects and reject poisoned IR. Execution evidence here
is for macOS ARM64.

## Fixed buffers up to the shared pool size

**Step 94 · 2026-12-31.** At `10fa2720` the compiler rejected a
16,384-byte read buffer even in a worker with all 4096 pool words
available. The compiler now derives the byte bound from the pool
budget. The runtime checks against the generated pool size and still
checks the free gap on admission. The run size assertion, FIFO budget,
per-task storage and typed overflow behavior are unchanged.

The [capacity probe](../spec/native/fixtures/hosted_scheduler/csv_capacity.c)
covers a quoted multiline row after a saved header, the first oversized
byte and simultaneous FIFO demand in both reservation orders. The
[storage tests](../spec/native/adamas_scheduler_storage_spec.cr) verify
word rounding. Refresh both tests and the Linux object proof on changes
to pool sizing, input helpers or the scheduler layout. The release
Darwin arm64 [example](../spec/native/fixtures/hosted_scheduler/csv_capacity.adm)
reports 17,224 run bytes including a 16,384-byte pool and zero heap
bytes with `explain --check --require-no-alloc --max-heap-bytes 0`.
This is the layout of that program. Larger logical records still
require incremental consumption or different backing storage.

## Resuming after a record boundary

**Step 93 · 2026-12-31.** At `c57ce815`, a record loop zeroes its
initialized length on exit. A descriptor may already have advanced
past later records. A seek offset alone cannot resume a pipe or socket.
Bind the result of a loop to an optional single-use position and pass
it as the final argument of the next loop. Retain the unread offset
and initialized extent in the frame. Keep the bytes in the same buffer.

The [packet probe](../spec/native/fixtures/hosted_scheduler/record_position.c)
covers a single prefetched packet, quoted fields across refills, an
exhausted position and a read fault after resume. Replay forbids an
input event after EOF. The [loan checks](../spec/native/adamas_scheduler_position_spec.cr)
move the pool while a position is live and reject copying, capturing,
nested replay and stale use after a competing read or buffer overwrite.
Refresh both checks when changing buffer writers or control flow.
The compiler invalidates across branches conservatively. No extra
scheduler field, seek, new I/O operation or runtime ticket is required.
See the [API](ADAMAS_STDLIB_SDD.md#resuming-a-stream-after-break).

## Streaming CSV

**Step 92 · 2026-12-31.** At `5f7410c2` a newline inside quotes
ended a line and a quoted comma started another field. Use
`try await feed.each_csv_row(buffer) do |row|` with a single-pass
`row.each do |field|` cursor over decoded, borrowed bytes. Validate
the complete logical row before running user code. Accept comma,
doubled quotes, LF and CRLF, preserving newlines inside quotes. Reject
malformed quoting and lone CR outside quotes. Bound raw row size by
the caller's fixed buffer, excluding the terminator.

The reader stores the quote state across refills in the existing
four-word record outcome. The field cursor decodes doubled quotes in
place after validation. The [whole-input oracle](../spec/native/fixtures/hosted_scheduler/csv_stream.c)
compares every partition through four bytes over five symbols and
longer targeted examples at capacities 1, 5 and 12. The [scheduler
fixture](../spec/native/fixtures/hosted_scheduler/csv_resume.c) challenges
cancellation, relocation, typed failures and partial delivery. Refresh
these checks on changes to scanning, loan scope or frame layout. Require
the [Linux proof tests](../spec/native/adamas_scheduler_linux_spec.cr)
to reject an allocation injected into each of the three CSV helpers.
The [public contract](ADAMAS_STDLIB_SDD.md#streaming-csv) covers the
accepted dialect and error offsets.

## Streaming records

**Step 91 · 2026-12-31.** At `ae02bc69`, applying `lines` separately
to successive `read_into` prefixes could expose an incomplete record or
split CRLF into two boundaries. The [awaited record loops](ADAMAS_STDLIB_SDD.md#streaming-records)
now deliver one scoped `Slice(UInt8)` per record. The block can suspend
or parse fields in place. `RecordError` distinguishes overflow from a
read failure with partial progress. The loop consumes read-ahead, so
an early exit can discard bytes already fetched from the descriptor.

[Lowering](../src/adamas_v2/native/scheduler/records.cr) reserves the
fixed buffer and read access to the descriptor for the loop, freezes
the separator and reuses the normal typed `try` and block exits. The
[runtime](../src/adamas_v2/native/scheduler/runtime.c) shares
`ad_read_into`, readiness and replay. It scans fresh bytes once, yields
complete records by offset and moves only an unfinished suffix before
refilling. A full buffer uses one byte of existing read scratch to
distinguish a delimiter, EOF and overflow. A pending CR is encoded in
the progress count without extending the addressable buffer. No pointer
survives a wait or pool relocation. Each read attempt still issues at
most one syscall, and no extra task is launched.

The [whole-input oracle](../spec/native/fixtures/hosted_scheduler/record_stream.c)
compares native pipes and every replay partition for 340 nonempty
sequences up to four bytes over NUL, CR, LF and A, plus explicit
boundary and fault cases at capacities 1 and 5.
[Resume tests](../spec/native/fixtures/hosted_scheduler/record_resume.c)
check FIFO start order, cancellation with a live or pending record,
pool moves, unobserved failures and consumption of replay events.
[Contract tests](../spec/native/adamas_scheduler_records_spec.cr)
reject escaping loans and competing reads. The
[CLI check](../spec/cli/explain_heap_spec.cr) requires zero heap bytes
and source, IR and object proof. The
[Linux publication tests](../spec/native/adamas_scheduler_linux_spec.cr)
check AArch64 and x86-64 objects and reject an injected allocation in
either record delivery or refill before publication on AArch64.
Recheck these gates after changing the read state, payload layout or
loan lifetime.

## Iterating borrowed byte fields and lines

**Step 90 · 2026-12-31.** At `7ece7a61` a borrowed byte decoder could
parse a single field, but `input.slice.lines.each` could not enter
scheduled lowering by itself. The [two loops](ADAMAS_STDLIB_SDD.md#iterating-fields-and-lines)
now consume a single `Slice(UInt8)`. Split preserves all empty fields.
Lines strip LF and CRLF and keep bare CR. The view and the `UInt8`
separator are evaluated once. No iterator or result collection escapes.

[Lowering](../src/adamas_v2/native/scheduler/byte_slices.cr) snapshots
the remaining extent, binds each read-only result to its task and keeps
the loan active through separator evaluation and the whole block.
A [shared block handler](../src/adamas_v2/native/scheduler/program.cr)
restores local bindings and uses the existing loop exits and scope
unwinding. A synchronous helper still checks every statement in the
block for scheduler effects. The [runtime](../src/adamas_v2/native/scheduler/runtime.c)
resolves the initialized range on each scan using the same checks as
decimal parsing. Only offset and length survive a park or pool move.
A private length of `-1` distinguishes exhaustion from a final empty
field without adding one to a maximal end offset. Scanning a single
field takes one turn. Large fields can delay the next cancellation point.

The [C oracle](../spec/native/fixtures/hosted_scheduler/split_borrowed.c)
checks 781 inputs of length zero through four over five bytes in
three modes, plus null input, bad subranges and a guard page.
[Native and replay clients](../spec/native/fixtures/hosted_scheduler/split_stream.c)
compare results, error observation, cleanup and heap counters while a
sibling's cancellation compacts the pool. The [contract tests](../spec/native/adamas_scheduler_split_contract_spec.cr)
cover nested exits, imports, typed failures and rejected escapes.
[CLI checks](../spec/cli/explain_heap_spec.cr) require a zero heap
budget and the source, IR and object proof. [Linux tests](../spec/native/adamas_scheduler_linux_spec.cr)
inspect AArch64 and x86-64 ELF objects and reject an injected allocation
in `ad_slice_next` before publication in both AArch64 paths. Rerun
these tests after changes to the frame representation, pool movement,
lowering or LLVM. Runtime witnesses here run on macOS ARM64. Linux
coverage is cross-compilation and artifact inspection.

## Parsing decimal numbers

**Step 89 · 2026-12-30.** At `c1fc4e36` a plain `parse_int("42")`
export could not enter scheduled lowering. [Both parsers](ADAMAS_STDLIB_SDD.md#parsing-decimal-numbers)
now return typed outcomes for one complete decimal field. A directly
visible function of the same name retains its original meaning and ABI.
A synchronous slice helper can propagate `ParseError` locally or across
an explicit import. A worker can propagate the same failure through
`await`. Parsing adds no suspension or task. Large borrowed fields take
linear time in one turn, so cancellation waits until a scheduling point.

[Lowering](../src/adamas_v2/native/scheduler/parse.cr) resolves a slice
against its owner's initialized extent or selects immutable bytes by
the scheduled string ID. The pointer exists only during the call.
[The decimal reader](../src/adamas_v2/native/scheduler/parse.c) validates
every byte before reporting range failure. It accumulates an unsigned
magnitude for `Int32` and an exact scaled integer for `Float64`. At
most 768 significant decimal digits plus a nonzero-tail flag suffice.
A dyadic rounding boundary with a negative binary exponent has an odd
coefficient below 2^54 and denominator at most 2^1075. Its decimal
coefficient is below `2^54 * 5^1075 < 10^768`. Larger integral boundaries
need at most 309 digits. A discarded nonzero suffix can only change
a tie. Keep the [fixed limb capacity](../src/adamas_v2/native/scheduler/float_math.c)
and this argument together if the precision or exponent range changes.

The [runtime formatter](../src/adamas_v2/native/scheduler/float_output.c)
uses exact rounding intervals when input can produce new binary64
values. It stops at the shortest decimal that rounds back and breaks
ties to even. The longest spelling, `-1.7976931348623157e+308`, needs
24 bytes. The [CLI checks](../spec/cli/explain_heap_spec.cr) accept
that budget for `format(parsed)` and reject 23. The parser itself has
no buffer allocation site. Its fixed numeric temporaries live on the C
stack, outside the reported `ad_run` and heap payload bounds.

Both IR profiles [validate each constant](../src/adamas_v2/native/scheduler/parse_literals.cr)
against the exact decoded bytes and its single address use in the string
dispatcher. Recheck the generated IR and object on toolchain changes.
Linux x86-64 places each literal at the start of its own read-only
section to preserve the existing relocation check. On Linux AArch64 a
tail call could leave a second return without a local canary check.
The two dispatch helpers disable tail calls on that target under
`no alloc`. The ELF instruction and import rules stay unchanged.

The [contract tests](../spec/native/adamas_scheduler_parse_contract_spec.cr)
cover a read-only view next to an inaccessible page, exact midpoints
and a late digit beyond the retained precision, moved owners, invalid
loans, mismatched failure types, allocation attempts under `no alloc`
and changes to literal IR.
[Native input and replay](../spec/native/fixtures/hosted_scheduler/parse_stream.c)
distinguish a truncated read from malformed text and check heap counters
while reusing the same storage for output. The [Linux tests](../spec/native/adamas_scheduler_linux_spec.cr)
cross-compile for AArch64 and x86-64 and inspect the published objects.
Run the hosted clients on macOS ARM64. Cross-compilation alone does
not establish Linux runtime behavior.

## Formatting one value

**Step 88 · 2026-12-30.** At `a890d3ca`, the scheduler recognized
encoding and binary copies but could not lower a plain `format_into`
export. The [formatting pair](ADAMAS_STDLIB_SDD.md#formatting-numbers-and-strings)
shares their capacity, ownership and typed error checks. Directly
visible declarations retain their meaning. The first spelling-only
dispatch intercepted a scalar module import and refused its dependency.
The [module test](../spec/native/adamas_module_spec.cr) checks that the
original scalar C signature survives imports of both names.

The [lowering](../src/adamas_v2/native/scheduler/format.cr) widens
signed words before converting to unsigned magnitude. The
[runtime](../src/adamas_v2/native/scheduler/runtime.c) counts decimal
digits before writing them backwards in the checked destination.
This covers the minimum signed value without negating a signed integer.
Strings use the UTF-8 encoder. For a closed literal domain, each
finite float spelling is keyed by precision and canonical bits. Code
size grows with distinct spellings. [Step 89](#parsing-decimal-numbers)
extends the formatter to runtime binary64 inputs. Recheck the emitted
bytes when changing the pinned compiler.

The [native clients](../spec/native/adamas_scheduler_format_spec.cr)
check byte values, exact capacities, empty output and retry after an
injected allocation failure. They inspect initialized storage before
free to distinguish a cleared prefix from a partial write. Cancelling
during operand evaluation must leave the previous bytes intact or
make zero allocation requests for a pending owner. The
[contract tests](../spec/native/adamas_scheduler_format_contract_spec.cr)
exercise live loans, a moved destination, propagation, dormant allocation,
signed zero, adjacent float values and the smallest positive Float64.
The [heap probe](../spec/native/fixtures/hosted_scheduler/heap_peak_format_cancel.adm)
cancels a 20-byte owner before a three-byte request. Its predicted
and measured peaks are 20 bytes, including when the second request
fails. Both paths end with zero live payload on hosted macOS ARM64.

The [CLI cases](../spec/cli/explain_heap_spec.cr) check that a runtime
`Int32` passes an 11-byte heap budget and fails at ten. The literal
`-42` needs three. Resolve each indirect string or float bound after
all workers are lowered. Cross-check saved owned operations against
the charged capacity, including the one-byte minimum. An allocation
under `no alloc` is still a source error. Fixed storage goes through
the existing source, IR and object gates. The
[Linux cases](../spec/native/adamas_scheduler_linux_spec.cr) publish
AArch64 and x86-64 release objects and check their ELF symbols.
This is cross-compilation evidence only.

## Encoding strings and copying byte values

**Step 87 · 2026-12-30.** At `80466d2a`, a plain `encode_into` export
could not enter scheduled lowering. The parser also treated
`BufferError::TooSmall(required)` as a generic type. The
[paired APIs](ADAMAS_STDLIB_SDD.md#encoding-text-and-copying-bytes)
now share a capacity check. The [lowering](../src/adamas_v2/native/scheduler/buffer_pairs.cr)
emits numeric byte stores and publishes the new length in the same turn.
The receiver can suspend. Evaluate it before checking the destination.
A short buffer reports the required byte count, with zero readable bytes
and no partial write. [Native clients](../spec/native/adamas_scheduler_buffer_pairs_spec.cr)
exercise both storage modes, including forced allocation failure.
[Contract cases](../spec/native/adamas_scheduler_buffer_pair_contract_spec.cr)
challenge moves during receiver evaluation, loans, capture, stale bytes,
nominal error types and propagation through a worker. The
[late string case](../spec/native/fixtures/hosted_scheduler/pair_late.adm)
first fills eight bytes, then awaits one or nine bytes. The short value
replaces the prefix. The longer value yields `TooSmall(9)`, clears
both visible lengths and makes the old second byte inaccessible.

The [heap witness](../spec/native/adamas_scheduler_heap_peak_spec.cr)
counts requested payload bytes on macOS ARM64 in debug and release.
A [moved nine-byte owner](../spec/native/fixtures/hosted_scheduler/heap_peak_pairs.adm)
live alongside a three-byte copy reaches 12 bytes. Failing the copy
returns the typed request size and peaks at nine. In the
[cancellation case](../spec/native/fixtures/hosted_scheduler/heap_peak_pair_cancel.adm)
the cancelled worker releases nine bytes before a two-byte request.
The peak stays at nine. Each run ends with zero live payload.

The [CLI cases](../spec/cli/explain_heap_spec.cr) exercise `buffer_operations`
in text, JSON, budgets, comparisons, suggestions and saved baselines.
Resolve indirect strings after lowering all workers. Use the maximum
decoded length even if the longer value appears in a later worker.
A fresh checksum cannot reconcile a missing or mismatched allocation
with an owned operation. Uncalled workers incur no heap charge.
Replacing an owner with caller storage changes the failure type, so
`--suggest` does not present that change as semantics-preserving.

The [Linux release cases](../spec/native/adamas_scheduler_linux_spec.cr)
cross-compile a 4096-byte UTF-8 replacement and a binary copy for AArch64
and x86-64. Both pass the existing IR and ELF checks. A conditional
result pack had produced an unrecognized AArch64 `cmlt` instruction.
An explicit short-buffer return keeps the verifier unchanged. Recheck
the emitted objects when changing the stores or the toolchain. The
generated code grows with the decoded literal bytes.

## Reducing the live buffer peak

**Step 86 · 2026-12-30.** At `b6d427ef`, `--suggest` explained
retained awaits and static storage. The [example](../spec/native/fixtures/hosted_scheduler/heap_peak_dead_owner.adm)
has a 56-byte live payload bound. Earlier release can help only if
the buffer is no longer needed, the release is legal and no other
peak dominates. Keep the existing await rows and the ordinary v1
report intact.

```sh
project=spec/native/fixtures/hosted_scheduler
./adamas explain --suggest heap_peak_dead_owner.adm --project-root "$project" --mode release --json
```

The [lowering](../src/adamas_v2/native/scheduler/heap_advice.cr)
records an opportunity in the owning statement list before a child
launch. Later uses, nested references and loans invalidate it. A move
ends the old binding. A subsequent opportunity must name the new owner.
Only a resolved buffer operation counts as an explicit release. A worker
named `release` can take ownership through `release(bytes.move)`.
The [CLI](../src/adamas_v2/cli/explain_heap_advice.cr) applies AST byte
spans to the captured standalone file. Each trial starts with the same
original bytes and passes normal compilation for the selected target
and mode. Discard a failed trial, changed capture, changed entry,
transfer count or layout, missing bound or non-improving whole-run
estimate. No user code runs and the source stays untouched.

- **Checked release.** Replace a standalone `yield_now()` with the
  dead owner's `release`. If there was an explicit release later,
  replace it with a yield in the same trial. Require the same number
  of dispatcher cases, the same successor at each exchange and
  identical code at every other PC. Allocating programs use the
  [unfused dispatcher](../src/adamas_v2/native/scheduler/backend.cr).
  This preserves FIFO turns, cancellation points and failure observation
  for the same inputs, I/O readiness, timer events and allocation outcomes.
  Earlier release can turn an allocation failure into success. The check
  gives no guarantee about elapsed time, allocator behavior or RSS.
- **Review required.** Inserting or moving a release can change turns.
  Even replacing a yield in a non-tail block can remove the automatic
  release at block exit. A scope around a loop body can lower the
  repeated-launch bound by draining each iteration. It can also serialize
  work, recycle slots sooner or change admission, cancellation and failure
  timing. Suppress this trial for channel dependencies, early exits,
  cancellation, descriptor I/O, timers or observable task failures and
  group operations. A child waiting for a send after the loop would
  otherwise block the enclosing drain.
- **Reading the result.** `heap_advice.suggestions` and
  `heap_advice.review_required` are separate. Each row reports original
  locations, payload bounds, their difference in `estimated_savings_bytes`,
  unchanged `run_bytes` and both total bounds. The estimates are
  reductions in [upper bounds](#live-byte-buffer-budgets). Alternatives
  can overlap. Never add them. A second 56-byte peak masks the example's
  reduction completely. An unknown capacity gives `status: unknown`
  and no estimate. Check at most six trials, prioritizing existing
  yields. `partial` marks truncated search. `blocked` records hazards or
  incomparable trials. Empty advice does not establish optimality.
  Zero payload alone cannot establish `no alloc`.

The [CLI tests](../spec/cli/explain_suggest_spec.cr) apply the edit
and compare the report with an ordinary build. The [native client](../spec/native/adamas_scheduler_heap_peak_spec.cr)
must observe 56 → 37 requested bytes, identical result 56 and no leaks
in debug and release on Darwin ARM64. When the second allocation fails,
both runs must report 18 from the child's `OutOfMemory(19)` branch and
release the parent's 37 bytes. Recheck after changes to ownership,
runtime cleanup, dispatcher generation or heap analysis. Suspend checked
advice if a turn changes outside the permitted exchange.

```sh
crystal spec spec/cli/compile_command_spec.cr spec/cli/explain_suggest_spec.cr \
  spec/native/adamas_scheduler_heap_analysis_spec.cr spec/native/adamas_scheduler_heap_peak_spec.cr
```

## Live byte buffer budgets

**Step 85 · 2026-12-30.** At `a463d690`, explaining `owned_transfer`
reported 62,832 bytes for `ad_run` on Darwin ARM64. A live child could
still hold two bytes when the parent acquired another five. Keep
`--max-run-bytes` stable. Bound the live requested payload separately
with `--max-heap-bytes` and its sum with `ad_run` with `--max-total-bytes`.
A move changes the owner once. A failed admission leaves the caller
responsible. An unbounded input must never turn into a zero-byte pass.
Check the bound against overlapping allocation lifetimes and a later
serial allocation before accepting it as a CI gate.

The [analysis](../src/adamas_v2/native/scheduler/heap_analysis.cr) follows
allocation, launch, wait and scope boundaries in the selected lowering.
Resolve literal capacities through immutable locals, worker arguments
and inline captures. Analyze each invocation of a worker with its own
arguments. Charge requests for `ByteBuffer.new`, `read` and `read_exactly`
at full capacity even during suspension. A failed allocation adds no
live bytes. A failed read releases its storage before publishing the error.

- Maximize across sequential allocations. Since [G6d](#multiple-owners-and-field-moves),
  sum the capacities of live leaves in the same task, including pending
  constructor fields. Add potentially overlapping child peaks. Passing
  an owner moves that charge to the child. A local rename makes no new
  request.
- An unconditional untimed join on a known launch retires its owner.
  Preserve possible unscoped descendants until the enclosing group
  drains. Conditional waits, aliases, branches and independent child
  maxima can make the bound conservative. For a launch that can survive
  a loop iteration, multiply task capacity by owner slots per task and
  the largest resolved request. A draining scope per iteration or a join
  immediately after launch can reuse storage. A `next` before a later wait
  can skip it.
- JSON `memory.heap_peak_bytes` and `memory.total_peak_bytes` are
  inclusive upper bounds. `memory.heap` gives the reason, static
  inter-task transfer count (one per leaf per launch site) and source
  locations with the largest request per allocation site. Multi-owner
  reports include `memory.heap.owner_slots` per task. A missing field
  means one, preserving single-owner baselines. Both peaks are null for
  an unresolved size or an exhausted task analysis budget. Stop beyond depth 64 or
  65,536 events including body entries. A truncated report labels
  its site list as potentially incomplete. `--check` fails either
  requested dynamic limit with `HeapPeakUnknown`. Static limits remain
  usable. A zero bound is independent of the source, IR and object
  checks behind `--require-no-alloc`.
- The bound covers requested live payload bytes in one scheduler
  invocation. Exclude allocator metadata, fragmentation, other stack
  frames, concurrent host calls and kernel storage.
  [The gated client](../spec/native/fixtures/hosted_scheduler/heap_peak.adm)
  holds 37 bytes in a child alongside 19 in the parent, then uses seven
  after both releases. The [native witness](../spec/native/adamas_scheduler_heap_peak_spec.cr)
  compares the 56-byte bound with observed requests and frees. Refresh
  after changing ownership, scheduler lifetimes or allocation lowering.

Run the following with the pinned Darwin toolchain. The debug and
release clients must each see three allocations, three frees, no live
bytes on return and the same 56-byte peak as the compiler. The CLI
must accept equality, fail one byte below it, and keep a legacy v1
baseline with no heap fields distinct from a known zero.

```sh
crystal spec spec/native/adamas_scheduler_heap_analysis_spec.cr \
  spec/native/adamas_scheduler_heap_peak_spec.cr spec/cli/explain_heap_spec.cr
```

## Checked ownership of stream bytes

**Step 84 · 2026-12-30.** At `6a52fb46` a relay matching
`AllocationError` on `await feed.read_exactly(n)` failed to parse.
[Owned stream input](ADAMAS_SCHEDULER_SDD.md#owning-a-byte-buffer)
adds `ByteBuffer.new(n)`, `await feed.read(limit)` and
`await feed.read_exactly(n)` on standalone hosted macOS ARM64.
The success arm can lend initialized bytes to the same checked decoder
and writer as the fixed-storage route. `try` propagates typed failures.

- [Ownership checks](../src/adamas_v2/native/scheduler/owned_buffer.cr)
  track each live owner in a task. A local move changes the binding.
  A [worker handoff](../spec/native/fixtures/hosted_scheduler/owned_transfer.adm)
  commits after successful admission in the same step. Failed admission
  leaves the source task responsible. A live loan prevents consumption.
  Argument order matters. Lowering an index or transfer bound can move
  the owner, so check it again before emitting the access.
- The [runtime](../src/adamas_v2/native/scheduler/runtime.c) keeps the
  pointer in the allocating task. Reuse the existing descriptor waits,
  FIFO wake, cancellation and error observation paths. Drop storage on
  block exit or task cleanup. An allocating read frees partial storage
  before publishing an error. A caller using `read_exactly_into` keeps
  the initialized prefix. Invalid sizes and injected allocation failures
  consume no input. The [paired clients](../spec/native/adamas_scheduler_owned_io_spec.cr)
  compare two-byte partitions, output and unread suffixes.
- The [contract](../spec/native/adamas_scheduler_owned_contract_spec.cr)
  rejects copying, capture, double release and moves under live views.
  The [lifetime witnesses](../spec/native/adamas_scheduler_owned_lifetime_spec.cr)
  count allocations and releases on cancelled reads and writes, bounds
  failures, observed and unobserved worker errors, parent OOM with
  live child storage, exhaustion of all 64 slots and 70 successive child
  launches. Run the three specs with
  `crystal spec spec/native/adamas_scheduler_owned_*_spec.cr`.
- Against `6a52fb46`, Darwin headers and objects matched byte for byte
  for `write_all`, `exact_regions`, `shared_decoder/from_stream`,
  `write_move` and `typed_pipe` in debug and release, native and replay.
  `write_all` and `exact_regions` also passed all 24 compile checks
  across Darwin ARM64 and Linux ARM64 and x86-64 in those modes.
  Repeat after changes to layout, dispatch, target toolchain or I/O.
  Linux evidence covers compilation only.

A `no alloc` promise anywhere in the invocation excludes these allocations.
The same restriction applies to modules, Linux and replay. Even importing
a `no alloc` decoder such as `u16_be` into an allocating root is deferred
because every multi-file program requires the whole-run proof. `explain`
identifies the allocating awaits and their error sets. Its static
`run_bytes` excludes dynamic payloads. [Heap budgets](#live-byte-buffer-budgets) cover
simultaneous owners, failed admission and ownership transfer.

## Complete writes from a borrowed view

**Step 83 · 2026-12-30.** At `1e5d14ac` the scheduler accepted
packed writes of one to three bytes. It could not send an initialized
view or match the built-in `WriteError::Failed(code, sent)`.
[Complete writes](ADAMAS_SCHEDULER_SDD.md#writing-a-complete-view)
now accept `match await sink.write_all(bytes)` and `try await`.
Success returns the full view length. Failure reports the target errno
and the prefix accepted during this call. The host keeps descriptors
nonblocking and chooses the `SIGPIPE` policy.

- The [compiler](../src/adamas_v2/native/scheduler/read_buffer.cr)
  rechecks ownership after lowering the slice bounds. The
  [runtime](../src/adamas_v2/native/scheduler/runtime.c) reuses transfer
  fields for offset, length and progress. Every retry resolves the current
  buffer address. A terminal outcome wakes the task once through the FIFO.
  Empty output issues no write and consumes no replay event.
- The [C client](../spec/native/fixtures/hosted_scheduler/write_all.c)
  checks a 4096-byte transfer, all 16 partitions of a five-byte subview,
  faults and mismatches at each prefix. The [two-module test](../spec/native/fixtures/hosted_scheduler/write_move.c)
  moves a parked writer's buffer after a byte, then resumes, cancels or
  delivers a fault. Overlapping storage makes a stale pointer observable.
  The [contract tests](../spec/native/adamas_scheduler_write_contract_spec.cr)
  cover suffix retry, distinct error domains, the host signal policy and
  both slot orders with a fatal short read in the same readiness batch.
  The [native pressure test](../spec/native/adamas_scheduler_write_all_spec.cr)
  fills a pipe, closes its reader from another task and checks the reactor
  wake and typed `EPIPE` after the first attempt would block. A separate
  libc test forces a short write, `EINTR` and zero progress. It checks
  the exact suffix on each retry and terminates with `Failed(EIO, 2)`.
- [Matched frames](../spec/native/adamas_scheduler_explain_spec.cr) with
  14 words on Darwin ARM64 measured 240 bytes per task and 16 bytes in
  the pool for both exact input and complete output. `ad_run` measured
  408 bytes native and 376 in replay. Recheck on layout or lowering changes.
- [Single-file](../spec/native/fixtures/hosted_scheduler/write_all.adm)
  and [imported](../spec/native/fixtures/hosted_scheduler/write_move/main.adm)
  programs passed source, IR and object checks in debug and release,
  native and replay, on Darwin ARM64 and Linux ARM64 and x86-64.
  Execution and heap observation covered Darwin ARM64. The Linux checks
  included [four IR mutations](../spec/native/adamas_scheduler_linux_spec.cr)
  and a separate late `malloc` import in the ARM64 object. Each mutation
  prevented publication. Repeat these checks when the proof boundary changes.

[Step 84](#checked-ownership-of-stream-bytes) tests checked allocation,
move and destruction against the borrowed API on the same inputs.

## One checked byte decoder

**Step 82 · 2026-12-30.** At `6b7aed02` a synchronous value module
refused a C entry and the scheduled decoder required `Slice(UInt8)`.
A [single relative import](../spec/native/fixtures/hosted_scheduler/shared_decoder/decoder.adm)
now implements `u16_be` for [C input](../spec/native/fixtures/hosted_scheduler/shared_decoder/from_c.adm)
and a [stream prefix](../spec/native/fixtures/hosted_scheduler/shared_decoder/from_stream.adm).
The example distinguishes a negative offset from a short field.
Offset and count records stay distinct.
See [admission and lifetime](ADAMAS_SCHEDULER_SDD.md#decoding-a-c-borrow-or-a-stream).

- The compiler accepts `Bytes` as a synchronous parameter and keeps the
  owner-relative two-word representation. The C entry stores one read-only
  base pointer for the call. Scheduled reads resolve the task's current
  buffer after pool movement. The FIFO, cancellation, typed observation
  and descriptor cleanup paths are unchanged.
- [Contract tests](../spec/native/adamas_scheduler_decoder_contract_spec.cr)
  challenge view escape, mutable access, a second buffer, misleading
  type names, a hidden allocation and offsets outside a smaller parent.
- The [Darwin client](../spec/native/fixtures/hosted_scheduler/shared_decoder/parity.c)
  compares both adapters and replay with an independent integer oracle
  over four prefix lengths, seven offsets and two field errors. It checks
  all four partitions of a three-byte read, transport failure, a guard
  page and heap counters. The C path reads all 65,536 words at two
  offsets and the last full word of an `Int32::MAX`-byte input with
  every preceding page inaccessible. Reusing a result record exposed
  ambiguous `INVALID` statuses. The new C entry returns `INVALID_ARGUMENT`
  before execution, so a caller can identify stale fields from status alone.
- Darwin ARM64 release `explain` reported `ad_run` sizes of 432 bytes
  for C, 472 for the stream and 448 for replay. Each used 24 frame
  words and a four-byte pool. The C pool is the runtime minimum. The
  input is external and does not scale that reservation. These are
  target-specific layout measurements. Total stack usage is outside this report.
- The [Linux IR checks](../spec/native/adamas_scheduler_linux_spec.cr)
  require checked loads, exclude bulk copies and inject `malloc` into
  `ad_slice_get` before optimization. All three paths refused publication.
  Replacing a final ELF import with `malloc` after code generation also
  failed for both native entries in both modes. The 18 builds cover
  debug and release on Darwin ARM64 and Linux AArch64 and x86-64.
  Linux evidence covers object generation only.
- The previous scalar borrowed export and three scheduler controls
  (`module_reports`, `module_async` and `exact_regions.adm`) retained
  identical headers and objects across 14 Darwin comparisons against
  `6b7aed02`. Refresh on changes to the view, ABI, scheduler or toolchain.

**Follow-up for synchronous decoding.** On Darwin ARM64 the release
`host_word` object still contains `ad_execute` and `ad_step`. LLVM 22.1.8
`llvm-objdump -d --no-show-raw-insn` showed 1,433 instructions across
the object. The older scalar example has 16 including `ldrh` and `rev16`.
The contracts and ABIs differ. These static counts say nothing about
relative latency. Test direct lowering for proven non-suspending helpers
against the same admission, error, view and allocation checks. Look for
no `ad_run` in the host entry and one proven range check per word. Keep
the scheduler's observation points when called from a task.

The [standard library plan](ADAMAS_STDLIB_SDD.md#first-implementation-experiment)
keeps a versioned import root, returned remainders, writable destinations
and owned buffers separate. Next test a complete write from a live view,
including suspension, cancellation and a failure after a prefix.

## Typed exact input

**Step 81 · 2026-12-30.** At `97ecfed8` the [packed header](ADAMAS_STDLIB_SDD.md#four-regions-and-one-broken-stream)
could end a four-stream run on SHORT or IO before `Task.all_settled`
collected its three healthy siblings. The [new worker](../spec/native/fixtures/hosted_scheduler/exact_regions.adm)
uses `try await feed.read_exactly_into(buffer, n)` for each field and checks
the wire length before starting the body. [Match directly](ADAMAS_SCHEDULER_SDD.md#reading-exactly-n-bytes)
to recover locally. The built-in `ExactReadError` distinguishes `End`,
`Truncated(got)` and `Failed(code, got)`. The latter carries the target errno.

- Each attempt re-resolves the buffer in the movable pool and reads at
  most the outstanding count. It retains no address across suspension.
  The buffered mode reuses the idle packed accumulator. Publication
  writes the entire four-word outcome and the new readable extent
  before a single FIFO wakeup. The direct read has no child. A worker
  that propagates an error still requires observation.
- [Replay faults](ADAMAS_SCHEDULER_SDD.md#repeatable-schedules) are
  one-shot events in the existing descriptor and direction queue.
  An error behind ready bytes waits for a separate transfer. Readiness
  and cancellation cannot consume it. Only explicit EOF persists.
  A legacy SHORT in either order of a shared poll batch still ends
  the run. Lost ownership, invalid bounds and reactor errors remain
  run-wide. Existing writes retain their host signal requirements.
- [Controls](../spec/native/adamas_scheduler_exact_read_spec.cr) cover
  the 16 valid and invalid packet partitions, partial EOF and faults,
  a retained prefix during [compaction](../spec/native/fixtures/hosted_scheduler/exact_compact/main.adm),
  cancellation, ignored failures and a hidden enum namesake. The
  [regional client](../spec/native/fixtures/hosted_scheduler/exact_regions.c)
  rotates native TCP reset, EOF and bad lengths. Replay reverses the
  event order, compares complete traces and checks the event masks.
  Heap observers cover both paths on Darwin ARM64.

With the pinned compiler and native test manifest, run

```sh
crystal spec spec/native/adamas_scheduler_exact_read_spec.cr \
  spec/native/adamas_scheduler_replay_spec.cr spec/cli/explain_spec.cr
crystal spec spec/native/adamas_scheduler_linux_spec.cr --example "on the exact input path"
```

The allocation checks reject an opaque failure arm, injected `malloc`
calls in native and replay IR, and an unproved import in a final
Linux ARM64 object. The latter probe replaced the stack guard import
after code generation in debug and release. Clean controls published.
The four fixtures build in native and replay modes for Darwin ARM64
and Linux ARM64 and x86-64, in debug and release. Linux evidence is
cross-compilation and object verification only.

For `exact_regions.adm` on Darwin ARM64, native release `explain`
reports 3,400 bytes of static `ad_run` storage, including five 424-byte
task slots and 1,024 pool bytes. The peak assigned frame is 35 words.
Checking the saved baseline with `--require-no-alloc` passes. Adding
`--max-run-bytes 3399` exits 3 with `MemoryLimitExceeded`. These sizes
exclude host and kernel memory.

Compared with Step 80 on Darwin ARM64, `framed_regions`, `timeline` and
`read_into` retained identical `explain` JSON in all 12 configurations
and byte-identical native release objects. Two native debug objects
changed. Replay headers add two constants and replay code changes.
Recheck after changes to transfer state, result layout, pool movement,
dispatch, admission or allocation verification. Revert Step 81 as one
change. The [next experiment](ADAMAS_STDLIB_SDD.md#first-implementation-experiment)
uses one checked decoder for borrowed C bytes and scheduled input.

## Scheduled programs

The [experimental Adamas task frontier](#experimental-adamas-task-frontier)
tracks structured concurrency independently of the compiler bootstrap.
[Immediate await elision across modules](#await-elision-across-modules)
covers directly [imported async workers](#exported-async-workers) with
`Int32` or [struct results](#awaiting-struct-results-across-modules).
[Explain](#explaining-scheduled-programs) shows which calls were elided.
[Compare builds](#comparing-scheduled-builds) to see changes in decisions,
fixed memory and the allocation proof. [Check CI limits](#checking-scheduled-builds-in-ci)
to enforce budgets and preserve existing guarantees. [Save a baseline](#saving-scheduler-baselines)
to check a new build without retaining a previous source tree.
[Inspect retained awaits](#suggestions-for-retained-awaits) for advice and memory estimates.
The [static scheduler layout](#static-scheduler-storage) bounds private storage after lowering.
Task-local input uses [typed task results and bounded reads](#typed-worker-values).
The scheduler supports lexical task scopes, typed worker failures, first-success races,
scripted replay, ordered settlement, nested continuations, results in
completion order, [scoped async workers](ADAMAS_SCHEDULER_SDD.md#async-workers),
`await` and [typed event handlers](#typed-event-handling). The current
example collects overlapping regional requests while a handler awaits
a child. [Immediate await elision](ADAMAS_SCHEDULER_SDD.md#eliding-immediate-awaits)
covers bounded serial computations, [private chains in parallel
workers](ADAMAS_SCHEDULER_SDD.md#private-awaits-in-parallel-workers)
and [typed error chains](ADAMAS_SCHEDULER_SDD.md#private-typed-awaits).
Replay, timers, pending I/O and multiplexed listeners keep the full scheduler.
[Block input](ADAMAS_SCHEDULER_SDD.md#reading-a-block) lets each reader
await a short or full byte prefix in task-local storage.
[Local turns](ADAMAS_SCHEDULER_SDD.md#continuing-local-turns) can share
one dispatcher entry while preserving the FIFO order of runnable tasks.
[Adaptive quanta](ADAMAS_SCHEDULER_SDD.md#adaptive-execution-quantum)
group independent turns across two to four runnable tasks.
[Direct transitions](ADAMAS_SCHEDULER_SDD.md#direct-transitions-within-a-quantum)
select the starting instruction once per private span.
The [span entry study](#span-entry-cost) measures saved registers and
stack space against the observed mix of PCs, budgets and rollbacks.
[Short trial admission](#short-fifo) returns to FIFO before checkpointing
when any lane has fewer than two possible private turns.
[Compact PC classification](#compact-pc) separates unconditional
decisions from mixed exits that need a frame predicate.
[Batch admission](#batch-poll) checks every descriptor in a valid
export with one zero-time poll before ownership changes.
A [persistent reactor](#persistent-reactor) reuses kernel subscriptions
across waits within the same export. A [validated private prefix](#io-sampling)
can share one nonblocking sample while a single task is runnable.
The [I/O cost study](#io-cost) separates raw readiness from useful
progress and measures watch gathering and kernel waits.
[Immediate Darwin sampling](#io-immediate) uses `kevent64` and isolates
the effect of request timing on a four-socket workload.
[Last-reader parking](#io-parking) separates a failed read, kernel
waiting, the first dispatch and the last enqueue in a group.
[Fixed wake batches](#io-wake) separate successful reads, event
decoding and FIFO publication after kernel return.
[Read attempts](#io-retry) separate a first EAGAIN from the successful
retry for the same byte and measure how often each path occurs.
[Send to reply](#io-latency) compares the first wait return, reply
writes and client observations for the same group of ready sockets.
[Client receive policy](#io-client) measures how bounded reads change
client CPU, reply latency and the timing of an unchanged server.
[Client time budgets](#io-budget) compare clock spin, probes on idle
streams and early reads of replies under a common deadline.
[Spin and independent timers](#io-timer) match the actual delay
before the first receive poll and check the effect of client sleep.
[Background CPU load](#io-load) compares server wake-up and validation
at matched delays before poll, including recovery after unloading.
[Matched CPU budgets](#io-cpu-match) compare nine and twelve workers
at equal rates and in separate fixed-duration accounting intervals.
[Worker wake frequency](#io-wake-rate) tests when long replies cross
100 µs at matched background CPU rates and amounts.
[Worker wake alignment](#io-wake-phase) compares common and staggered
deadlines at matched CPU use and measured timed-return rates.
[Worker group size](#io-wake-groups) tests simultaneous deadlines
with sends scheduled independently of preceding replies.
[Spacing two groups of six](#io-wake-offset) tests offsets between
worker deadlines at fixed CPU credit and request times.
[Worker completion and poll](#io-wake-finish) shows why ordering
wait returns cannot establish that the first group has finished.
[First returns with and without traffic](#io-wake-grid) tests
the spacing of two worker groups in 10 µs steps.
[Worker period at equal CPU share](#io-wake-period) compares 1, 2 and
3 ms with and without traffic while screening for competing builds.
[Direct work inside coroutines](#region-straight) compares the full
regional monitor with C, Go and Rust/Tokio.
[Four successful reads](#region-volume) separates fixed report cost
from the cost of increasing each feed from 1 to 256 bytes.
[Report order and branch predictability](#region-branches) compares
repetition and rotation with the same inputs at every call position.
[Predicated coroutine state updates](#region-state-select) measures
selects and register promotion on both repeated and rotating reports.
[Exact turns and counter dependencies](#region-turn-cost) separates
step accounting from the running high and low counts.
[Branch-preserving register promotion](#region-branch-registers) tests
keeping the incident count and active flag in registers.
[Two identical executables](#region-aa) calibrate the comparison before
further changes to the monitor. See the [product review](ADAMAS_PRODUCT_REVIEW.md).
[Run initialization](ADAMAS_SCHEDULER_SDD.md#initializing-run-storage)
leaves unused storage untouched when a write precedes every read.
The [read-width study](#read-width-study) separates socket reads,
scalar classification and work discarded by the scheduler.
[Shorter quanta](#quantum-rollback) retain equal successful prefixes
when a peer reaches a visible operation early.
[Successful quanta](#successful-quanta) share one checkpoint per task
across up to 256 complete FIFO rounds.
[Private loops](#private-instruction-cost) can share a budget check
after a taken backedge or on the [first iteration](#first-read-iteration)
of a proven buffer loop. A [short entry](#short-read-entry) can
share a check over just the header and its first byte.
[Frame updates](#frame-updates) publish the next instruction when
a private span stops. [Loop locals](#loop-local-writes) defer selected
scalar writes until the next guarded turn, handoff or failure.
[Private buffer reads](#private-buffer-reads) allow a checked byte to
stay in a loop local until the same boundary.
A [guarded prefix](#loop-prefix-proof) can cover repeated loads when
the compiler proves the loop preserves the range.
[Private checkpoints](#private-checkpoints) bound speculative stores.
[Regional checkpoints](#regional-checkpoints) select a smaller interval
when no private path crosses the cut. A [guarded increment](#index-increment)
can reuse the strict loop test for the current index. A proven byte
load can [skip its error test](#proven-load-poll) and reuse the
byte offset computed on entry.

**Status:** PROPOSED architecture; the source-revision/span/node-owner foundation, historical bounded lexer baseline, bounded expression-parser slices, native scalar arithmetic slice, scalar control-flow increments 1–2, primitive comparison-chain increment 3, typed-function increment 4, bounded source-unit syntax, syntax-only nominal declaration profile, one-unit and project-scoped nominal indexes, parser ownership extraction, whole-unit SourceSpan syntax, behavior-neutral SyntaxTree validator extraction, bounded ClassVariable compound-assignment syntax, bounded decimal `_u64` syntax, receiver-qualified nominal method syntax, the receiver-free no-parentheses typed Path-result MethodSignature correction, bounded logical `&&` expression syntax, bounded call-attached `do ... end` block syntax, receiver-qualified instance-variable read syntax, same-line typed parameter defaults, same-line untyped nominal method parameters, parenthesized nominal method-header LF continuations, bounded optional-final-comma nominal method parameter lists, measured multiline typed nominal method parameters composed with same-line defaults and typed @ivar parameters, bounded explicit-receiver NilPredicate syntax, bounded NilableCast syntax, bounded generic type application in direct receiver-free nominal method signatures plus direct nominal stored fields and typed getters, direct nominal constant-assignment syntax, bounded Union/Grouped type syntax, visibility-method IVar assignment syntax, recursively nested Generic restrictions on direct nominal @ivar parameters, postfix index-read syntax, measured multiline parenthesized call-argument syntax, and nominal method-body block-`if` assignment-condition/explicit-`else` syntax are admitted only at their recorded evidence scopes below. The shared Path/nilable type parser is VERIFIED only within its bounded syntax, validated-producer projection, preservation, and fail-closed consumer scope ([packet](../.landmark/evidence/shared-type-parser.json)). Same-line defaults are VERIFIED only in the existing parenthesized nominal typed method/instance-variable parameter slots, with exact captured projection and exercised guards; they add no default evaluation or type checking ([SDD](TYPED_PARAMETER_DEFAULTS_SDD.md), [plan](TYPED_PARAMETER_DEFAULTS_IMPLEMENTATION_PLAN.md), [packet](../.landmark/evidence/typed-parameter-defaults.json)). The explicit-receiver NilPredicate slice is VERIFIED only for its measured postfix grammar, exact eligible fixture projection, malformed-input/schema guards, and fail-closed native consumers ([SDD](NIL_PREDICATE_SDD.md), [plan](NIL_PREDICATE_IMPLEMENTATION_PLAN.md), [packet](../.landmark/evidence/nil-predicate-syntax.json)); it adds neither type semantics nor predicate execution. Source-unit parser syntax covers plain one-line strings and source-ordered top-level `require`; that parser does no resolution or loading. The separate [Compile Session](COMPILE_SESSION_SDD.md) original local-require capture/parse profile remains VERIFIED only at its historical source/API/gate scope ([plan](COMPILE_SESSION_IMPLEMENTATION_PLAN.md), [evidence](../.landmark/evidence/compile-session-source-capture.json)); Slice A require-once cycle behavior is tracked separately at the current frontier below. Compile Session does not resolve general names or types or enable a CLI or S1. The nominal profile covers only enumerated module/class/struct/enum syntax and preserves ordered declaration contributions without semantic resolution. The legacy nominal index inventories one complete captured tree and supports exact direct-namespace queries. The separate project index replays an admitted captured local-require graph in source order and supports exact cross-unit nominal-path queries; misses are scoped to `AbsentWithinCapturedProjectInventory`, while `TypeContext` remains Unknown. Neither is general name/type/method resolution. The parser extraction preserves the admitted profiles and is not complete parser modularity ([parser-modularity evidence](../.landmark/evidence/parser-modularity.json)). The SourceSpan increment matches all 125 normalized pin nodes for one unchanged 1,299-byte unit ([evidence](../.landmark/evidence/source-span-syntax.json)); it does not admit semantic resolution or code generation. The SyntaxTree extraction preserves the public API, validation order, and exercised malformed-tree guards without changing grammar ([evidence](../.landmark/evidence/syntax-tree-validator.json)). The bounded decimal `_u64` syntax increment preserves its distinct UInt64 payload kind and exact pin projection only at its [packet scope](../.landmark/evidence/decimal-uint64-syntax.json). The historical receiver-method slice admits only direct `def self.<identifier> : <Path|self>` nominal methods without parameters or parentheses, at its own [packet scope](../.landmark/evidence/receiver-method-syntax.json); parenthesized receiver-qualified forms are covered by the current [method-header packet](../.landmark/evidence/method-header-syntax.json). Receiver-qualified instance-variable reads admit only the documented postfix grammar, exact AST projection, and fail-closed consumer scope ([SDD](RECEIVER_IVAR_READ_SDD.md), [plan](RECEIVER_IVAR_READ_IMPLEMENTATION_PLAN.md), [evidence](../.landmark/evidence/receiver-ivar-read-syntax.json)). Comparison chains cover primitive Int32/Bool edges on the manifested target; mixed Bool/Int32 chains remain unsupported. Typed functions cover top-level explicitly typed Int32/Bool definitions and parenthesized direct calls in the admitted scalar/control grammar. No general Crystal parser, compiler, or LSP capability is design-sealed here.
**Current frontier:** B3 project emission is **VERIFIED only** for the internal `ParsedSourceSnapshot` API and measured scalar profile: the exact two-unit increment witness and a separate candidate-only sparse-nested runtime guard passed in the manifested macOS arm64 debug profile. Focused04 passed 26 examples; the final dynamic full06 passed 79 specs / 1,233 examples and format07 passed the exact seven-path check on their recorded stable input closures. Pin accepted the exact expression-only 40/53-byte pair with empty output; a separately owned 56-byte Pin value harness emitted `VALUE 42\n`, so this is not same-source stdout parity. The candidate artifact returned 42, and four same-policy process-launch controls received the expected denial. The [B3 evidence packet](../.landmark/evidence/project-native-emission.json) binds source and fixture bytes, gate receipts, raw observation results, and failure lineage. No multi-unit CLI, release-mode project runtime, general require initialization order, runtime cycle semantics, broad graph execution, full Crystal compatibility, or S1 is established. Next is parser qualification and full normalized AST comparison over the actual product require closure, followed by semantic and runtime closure. No S1 stage or receipt exists on the Crystal track.

**Prefix unary `!` status:** VERIFIED within the measured syntax, source/owner validation, fail-closed native refusal, and selected projection scope. Focused03 passed 102 examples; format02 passed the exact 21-path check; dynamic full06 passed 1,095 examples across 63 specs. Selected comparison run07 matched the complete ParentSlot (17-node), direct-leading block-plus (14-node), and unchanged no-Not nominal_index (66-node) Pin ClassDefs; the offline adversary checker passed 30 cases. Native lowering remains fail-closed and produces no scalar tree for Not. This does not establish runtime or truthiness/type semantics, general Crystal compatibility, corpus-wide AST parity, LSP, or bootstrap. See the [Unary Not SDD](UNARY_NOT_SDD.md), [plan](UNARY_NOT_IMPLEMENTATION_PLAN.md), and [evidence](../.landmark/evidence/unary-not-syntax.json).

**Historical Array status10 note:** That 35-row census was tree-free status evidence; the three selected Array fixture comparisons cover only their complete captured trees and do not establish production-file parity. The measured empty typed-Array syntax remains VERIFIED within its own packet scope. This status10 record is historical, superseded as the current source-frontier pointer by ternary run12 above. `WhenHeader`, runtime semantics, broader Crystal compatibility, and bootstrap remain open. Do not push, alter the legacy checkout, or terminate unrelated processes.

**Project nominal boundary:** The bounded project-scoped nominal inventory and exact cross-unit path query are **VERIFIED only within the recorded supplied-snapshot, owner, ordering, budget, query, and compatibility scope** ([Project Nominal SDD](PROJECT_NOMINAL_SDD.md), [implementation plan](PROJECT_NOMINAL_IMPLEMENTATION_PLAN.md), [evidence](../.landmark/evidence/project-nominal-index.json)). This does not add project-wide name or type resolution; `TypeContext` remains Unknown and absence is scoped to the captured project inventory.

The owner-qualified static-method vertical is **VERIFIED only** for fresh,
non-generic root class owners with one direct public zero-argument
`self.<name> : Int32` method, no explicit superclass or class-body effects,
and method bodies admitted by both the nominal method parser and scalar
lowerer. Explicit owner calls compose with top-level scalar arithmetic. See
the [SDD](OWNER_STATIC_METHOD_SDD.md), [plan](OWNER_STATIC_METHOD_IMPLEMENTATION_PLAN.md),
and [evidence packet](../.landmark/evidence/owner-static-method-native.json).
The indexed-write parser slice is closed at its recorded bounded scope. The
bounded [Compile Session](COMPILE_SESSION_SDD.md) is now VERIFIED for local
source capture and parsing within its measured profile. The project-scoped declaration inventory and one exact cross-unit nominal-path
query are implemented within the bounded profile cited above. Historical failure lineage (superseded, not current status): the pre-change diagnostic rejected an assignment condition at `=` bytes `[907,908)`; a control copy with `true` advanced to the explicit `else` bytes `[989,993)` ([diagnostic record](../.cache/oracle/verification/multiline-call/runs/multiline-call-diagnostic-20261006-02/record.json), SHA-256 `a7020dc0bf366bdaf2584e4797eb89a06c9cd7724ad3b0db868271ededa05ae3`). The failed full run 04 (1,073 examples, three stale explicit-else expectation failures) is also historical and superseded by run 05. Current status and scoped evidence are recorded above and in the [evidence packet](../.landmark/evidence/nominal-index-full-source-syntax.json).

Direct nominal constant assignment is **VERIFIED only** for the measured `Assign(Path, value)` forms in final ClassDef/ModuleDef nominal bodies, the exact private/protected assignment wrapper, checked RHS and binding behavior, 40-row status matrix, 22 selected exact AST projections (140 pin nodes), source/owner guards, and fail-closed native consumer ([SDD](NOMINAL_CONSTANT_SDD.md), [plan](NOMINAL_CONSTANT_IMPLEMENTATION_PLAN.md), [evidence](../.landmark/evidence/nominal-constant-member-syntax.json)). It does not add constant evaluation or general semantics. Its historical 56-source census was 3 Complete / 53 tree-free Unsupported; the historical 57-source census is 4 Complete / 53 Unsupported, and whole-source AST projection/parity remains open.

Visibility-method IVar assignment syntax is **VERIFIED only** for simple authored `@name = RHS` statements at four measured direct visibility-method entries: private `SourceRevision#initialize`, private and protected nominal methods, and a private module method. The 19-row matrix is 11 Complete / 8 Unsupported; the seven existing Complete controls remain Complete. The selected checker matched 11 pin rows (110 nodes / 823 source bytes); the 29-example focused spec, 28-example native fail-closed guard, and 754-example full suite pass. Whole-source AST parity and arbitrary-wire authenticity remain open; no field lookup, assignment evaluation, native lowering, runtime behavior, or bootstrap is implied ([SDD](METHOD_IVAR_ASSIGNMENT_SDD.md), [plan](METHOD_IVAR_ASSIGNMENT_IMPLEMENTATION_PLAN.md), [evidence](../.landmark/evidence/method-ivar-assignment-syntax.json)).
Postfix index reads are **VERIFIED only** for one nonempty `receiver[index]` or immediately safe `receiver[index]?` expression in the measured nominal-method corridor. Twelve selected AST pairs (141 pin nodes / 226 candidate references), source/layout/selector guards, seven historical Generic IVar and CallWithBlock pairs, focused 109 / full 781 specs, pinned formatting, and direct native fail-closed behavior passed ([SDD](POSTFIX_INDEX_READ_SDD.md), [plan](POSTFIX_INDEX_READ_IMPLEMENTATION_PLAN.md), [packet](../.landmark/evidence/postfix-index-read-syntax.json)). This does not establish whole-source AST parity, index semantics, runtime, or bootstrap.

Generic restrictions on nominal `@ivar` parameters are **VERIFIED only** for recursively nested positional Generic restrictions in direct receiver-free nominal methods under final ClassDef/ModuleDef bodies, per-parameter permission reset, exclusion of Generic-bearing defaults, and the four selected normalized AST projections (56 pin nodes, 66 candidate references, 328 source bytes). The slice's source/owner guards, native fail-closed consumer, focused/regression/full suites, and format result are scoped in its [SDD](GENERIC_IVAR_PARAMETER_SDD.md), [plan](GENERIC_IVAR_PARAMETER_IMPLEMENTATION_PLAN.md), and [evidence packet](../.landmark/evidence/generic-ivar-parameter-syntax.json). Whole-source AST parity, arbitrary-wire authenticity, Generic semantics, runtime behavior, and bootstrap remain open.

Union and grouped type syntax is **VERIFIED only** for the measured four-owner corridors and fail-closed boundaries in its [SDD](UNION_TYPE_SYNTAX_SDD.md), [plan](UNION_TYPE_SYNTAX_IMPLEMENTATION_PLAN.md), and [evidence packet](../.landmark/evidence/union-type-syntax.json). Fourteen immutable fixtures (133 pin nodes / 750 source bytes) support 16 exact fixture/alias projections; the 17th Complete wire records production-witness status only. The 38-row result is 17 Complete / 17 Unsupported / 4 Rejected. Its historical 57-source status census was 4 Complete / 53 Unsupported; full-source AST parity, type checking, runtime behavior, and bootstrap remain open.

Class-variable `+=`, `-=`, and `*=` in the exact receiver-call block statement slots are **VERIFIED only at their bounded parser, owner-validation, 13-fixture full-AST projection, preservation, native fail-closed, and suite scopes** ([SDD](CLASS_VARIABLE_CALL_BLOCK_SDD.md), [plan](CLASS_VARIABLE_CALL_BLOCK_IMPLEMENTATION_PLAN.md), [packet](../.landmark/evidence/class-variable-call-block-syntax.json)). Its earlier 50-member closure capture was 493,493 bytes with 54 local edges, 7 external edges, and 5 names; that capture is historical. It does not establish file completion, native execution, full compatibility, or bootstrap.
The same-line typed-default increment is **VERIFIED only for the existing nominal typed method/instance-variable parameter corridors**, the 21 captured full-AST fixtures (174 pin nodes / 282 candidate references), focused/full specs, preservation, and exercised fail-closed consumers ([SDD](TYPED_PARAMETER_DEFAULTS_SDD.md), [plan](TYPED_PARAMETER_DEFAULTS_IMPLEMENTATION_PLAN.md), [packet](../.landmark/evidence/typed-parameter-defaults.json)). Defaults are syntax-only; execution and type checking are not admitted. The separately measured multiline typed-parameter slice composes selected LF positions with same-line defaults under its own direct-owner and fixture scope ([SDD](MULTILINE_TYPED_PARAMETER_SDD.md), [plan](MULTILINE_TYPED_PARAMETER_IMPLEMENTATION_PLAN.md), [packet](../.landmark/evidence/multiline-typed-parameter-syntax.json)). The shared-type and typed-default packets do not establish arbitrary-wire authentication or general Crystal compatibility.

Same-line untyped parameters are **VERIFIED only** in parenthesized, receiver-free nominal method signatures, including required, defaulted, and mixed typed/untyped lists with exact compact and full SourceSpan projection, preservation, and fail-closed consumer guards ([SDD](UNTYPED_METHOD_PARAMETER_SDD.md), [plan](UNTYPED_METHOD_PARAMETER_IMPLEMENTATION_PLAN.md), [packet](../.landmark/evidence/untyped-method-parameters.json)). This adds syntax only: no inference, default evaluation, type checking, or runtime behavior. Top-level, receiver-qualified, `@ivar`, external/keyword/splat, no-parentheses, and multiline untyped parameter forms remain outside the slice; measured multiline typed forms are scoped separately in the [multiline typed-parameter packet](../.landmark/evidence/multiline-typed-parameter-syntax.json).

Generic type application in method signatures is **VERIFIED only** for direct receiver-free nominal method parameter restrictions and result types, including the ten measured full-AST forms, the exact 27-row generic schema route, owner/source-span guards, preserved legacy schema defaults, focused/full specs, and fail-closed native consumers ([SDD](GENERIC_TYPE_SYNTAX_SDD.md), [plan](GENERIC_TYPE_SYNTAX_IMPLEMENTATION_PLAN.md), [evidence](../.landmark/evidence/generic-type-syntax.json)). Its method-only field/getter exclusion is historical. The separate direct-owner slice is **VERIFIED only** for recursive Generic/Nilable types in exact stored-field and implicit typed-getter slots in final ClassDef/ModuleDef bodies, including struct/abstract ClassDef preservation and enclosing owner visibility wrappers. Its 39-row profile is 22 oracle / 12 Unsupported / 5 Rejected; its 18 full-AST fixtures contain eight owner forms and ten preserved method controls (157 pin nodes). Source/owner attacks reject, parser-created Generic roots remain rejected by native scalar lowering, and the v1 method-only/default 43-row behavior remains preserved ([owner SDD](GENERIC_ANNOTATION_OWNERS_SDD.md), [plan](GENERIC_ANNOTATION_OWNERS_IMPLEMENTATION_PLAN.md), [evidence](../.landmark/evidence/generic-annotation-owners.json)). The separate Generic IVar parameter slice is documented above; Generic-bearing defaults and other unmeasured Generic IVar owners remain outside this slice, alongside receiver-qualified results, casts, superclass/declaration slots, semantic resolution, specialization, runtime behavior, full-source AST parity, and bootstrap.

The optional-final-comma whole-source capture remains a historical predecessor at HEAD d64f43364aee636244eac02ebdcdac7cadf3c326; its 50-source status census and measured syntax scope are retained in its [packet](../.landmark/evidence/trailing-parameter-comma-syntax.json). The preceding multiline typed-parameter snapshot was based on dirty working-tree bytes at HEAD 9295bf8c8e1a676633192ab7f2381079c982567f: 50 sources / 523,233 bytes / largest member 40,880 bytes. The pin accepts all 50; candidate status is 2 Complete / 48 Unsupported. Against the optional-comma predecessor, candidate status and phase changed on one source each, first diagnostics on 7, source identities on 3, and pin outcomes on zero sources. All 50 whole-source AST projections and parity remain open. The multiline typed-parameter slice is VERIFIED only for its measured syntax, 33-row status matrix (22 Complete / 7 Unsupported / 4 Rejected), 50 fresh AST comparisons (436 pin nodes), focused/full Adamas v2 specs, formatting, preservation, and bounded closure scope ([SDD](MULTILINE_TYPED_PARAMETER_SDD.md), [plan](MULTILINE_TYPED_PARAMETER_IMPLEMENTATION_PLAN.md), [packet](../.landmark/evidence/multiline-typed-parameter-syntax.json)). Its typed-receiver plus LF-after-final-comma combination has no dedicated pin/AST row, and arbitrary-wire authenticity is unestablished. The direct Case/When predecessor remains verified only at its own packet scope. The Case-under-block-control slice remains **VERIFIED only** for the block If/Unless `then` corridor, exact owner path, 26-row matrix (10 Complete / 14 Unsupported / 2 Rejected), ten exact AST fixtures (228 pin nodes), focused/full Adamas v2 suites, formatter, owner/native guards, and this bounded closure ([SDD](CASE_WHEN_CONTROL_SDD.md), [plan](CASE_WHEN_CONTROL_IMPLEMENTATION_PLAN.md), [packet](../.landmark/evidence/case-when-control-syntax.json)). Its 52-source capture and the earlier Property barrier were observations at their historical source snapshots; they are superseded by the current 58-source status census below. Full Crystal/stdlib compatibility and the `S0 → S1 → S2 → S3` goal remain open.

The explicit-receiver `nil?` postfix remains **VERIFIED only** for the admitted nominal method-expression receiver paths, measured dot trivia, and immediately adjacent empty parentheses; 24 eligible full-AST fixtures (206 Pin nodes) match. Bare `nil??` remains tree-free `Unsupported`. At the ternary boundary, adjacent `value.nil?? true : false` is an ordinary Call named `nil?` plus Ternary, while spaced `value.nil? ? true : false` is NilPredicate plus Ternary. This does not add Nil semantics or execution ([NilPredicate packet](../.landmark/evidence/nil-predicate-syntax.json), [ternary packet](../.landmark/evidence/ternary-expression-syntax.json)).

Ternary expressions are **VERIFIED within the bounded syntax, source/shape/owner guards, seven exact selected Pin-tree comparisons (206 nodes / 281 candidate references), preservation gates, and native fail-closed refusal**. The 81-example focused gate, 1,204-example/78-spec public suite, and exact 23-path format gate pass. Fixed-35 status run12 is 28 Complete / 7 Unsupported / 0 Rejected; it moves only `nominal_inventory.cr` to `begin` at [4927, 4932), with all five production roots tree-free. This is selected whole-tree parity, not whole-production AST parity, general Crystal compatibility, or runtime support ([SDD](TERNARY_EXPRESSION_SDD.md), [plan](TERNARY_EXPRESSION_IMPLEMENTATION_PLAN.md), [packet](../.landmark/evidence/ternary-expression-syntax.json)).

The receiver `as?` cast slice is **VERIFIED only** for the measured nominal postfix grammar, 19 cast cases plus two controls with exact pinned AST projection (182 pin nodes / 301 candidate references), the recorded status and malformed-wire guards, fail-closed native consumer, preservation profiles, and scoped suite. Its predecessor 49-member closure capture was mostly unprojected (1 `Complete`, 48 `Unsupported`); this is not runtime cast support, general wire authentication, whole-source compatibility, or bootstrap ([SDD](NILABLE_CAST_SDD.md), [plan](NILABLE_CAST_IMPLEMENTATION_PLAN.md), [packet](../.landmark/evidence/nilable-cast-syntax.json)).

The earlier dirty typed-default candidate closure at predecessor HEAD `355daab47d221545af2928c997e9efeb520d8202` is historical: it contained 47 members / 472,489 bytes / 51 local edges / 7 external edges across 5 names; the pin accepted all 47 and candidate statuses were 1 `Complete`, 43 `Unsupported`, and 3 `Rejected` (closure SHA-256 `137e1f60715eb31b18a169c1776ec94e78c41d85b8fb649e04cbd63162461c0a`). The historical NilPredicate snapshot at predecessor HEAD `429e76c3a9b45642744a99f872ec282e06042061` contained 48 members / 480,885 bytes / 52 local edges / 7 external edges across 5 names; the pin accepted all 48, and candidate statuses were 1 `Complete`, 46 `Unsupported`, and 1 `Rejected` (closure SHA-256 `d9208370e6991768e86bf7d973e0859201a73364533c9c60c15f75db69809d5e`). This is a bounded status capture, not whole-closure AST parity; see the [closure baseline](SOURCE_CLOSURE_BASELINE.md) and [NilPredicate packet](../.landmark/evidence/nil-predicate-syntax.json). Those typed-default and NilPredicate counts are historical captures at their own source bytes. The predecessor NilableCast snapshot used a 49-member cap; its other source-byte, time, capture, sample, and parser limits were unchanged, as recorded in the [NilableCast evidence packet](../.landmark/evidence/nilable-cast-syntax.json).

The receiver-qualified instance-variable read increment remains **VERIFIED only at its documented syntax, projection, preservation, and fail-closed consumer scope** ([SDD](RECEIVER_IVAR_READ_SDD.md), [plan](RECEIVER_IVAR_READ_IMPLEMENTATION_PLAN.md), [evidence](../.landmark/evidence/receiver-ivar-read-syntax.json)); it does not establish lookup or whole-file support. Call-attached blocks and other bounded syntax/consumer slices remain scoped to their packets. Full ordered source AST parity, full standard-library closure, semantics/runtime behavior, LSP, and S0–S3 remain open.
**Earlier bounded syntax increment:** operator-named nominal methods plus exact `self` restrictions on ordinary named method parameters are **VERIFIED** only at their packet scope ([SDD](OPERATOR_METHOD_SDD.md), [plan](OPERATOR_METHOD_IMPLEMENTATION_PLAN.md), [evidence](../.landmark/evidence/operator-method-syntax.json)). Their source probe observed `&&` at byte 1550 before the logical-And increment and is historical, not the current whole-file frontier.

**Earlier logical-And syntax increment:** logical `&&` is **VERIFIED** only for nominal/method expression parsing, exact SourceSpan projection, preservation profiles, and fail-closed consumers/forgery guards ([SDD](LOGICAL_AND_SDD.md), [plan](LOGICAL_AND_IMPLEMENTATION_PLAN.md), [evidence](../.landmark/evidence/logical-and-syntax.json)). At the historical Gate A 44-member snapshot, the Parser stopped at `do` with `Unsupported/UnsupportedSyntax [366,368)`, no tree/root, and `prefix_acceptance_inferred=false`. The block slice subsequently admitted that method-body form; the historical 45-member source-closure Parser result at the block design snapshot was `Unsupported/UnsupportedSyntax [502,504)` at `+=`, with no tree, while the separate eager-lexer inventory remains `[2594,2628)` at the authored `[` in `@bytes[offset.to_i32]`. The source is 2,628 bytes with SHA-256 `76be7bc929b004b8a9c8e3d98c88bc35dd5a3c84da2d3bea8482cd867ab7959f`. The [Gate A packet](../.landmark/evidence/contextual-cursor-gate-a.json) records the historical 44-member capture; the [block packet](../.landmark/evidence/call-attached-block-syntax.json) records current bounded behavior. Full candidate AST projection and whole-source parsing remain open. Broader language support, semantics/runtime, LSP, and bootstrap remain open.

**Scope:** Compiler and language-server architecture. Compare admitted `.cr` features and library dependencies against official Crystal 1.21.1 at upstream commit `73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef`, the latest released version observed on 2026-09-29 ([official release list](https://crystal-lang.org/releases/), [upstream release](https://github.com/crystal-lang/crystal/releases/tag/1.21.1)). Keep 1.21.1 fixed during ordinary SDD edits; changing the upstream target requires an explicit re-pin and relevant compatibility differential refresh. The extension inventory remains open.

**Historical postfix-index whole-source Parser census:** The fresh `postfix-index-read-source-v1` closure contains 58 sources / 626,276 bytes / 43,966 maximum member bytes, 62 local edges, and 7 external edges across 5 names. All 58 are pin-accepted; candidate status is 6 Complete / 51 Unsupported / 1 Rejected. The physical manifest SHA-256 is `33bdc94d090cb4d988fe0b379081f57f76f51fb380c0d8e1e74add05fa74a77f`; internal manifest identity is `9bb1bff54d7ab0d8357e2b087e03cdf65a91cf8c5b9438602139060c85cc1e2f`, and closure identity is `5325d6c01c226f38feaa9b65512989c4b2ed73ff350d3bcdfdf4378ff3b8bbb9`. `source_revision.cr` and `syntax_tree.cr` are Complete by status only; full-source AST parity remains open. The first ordered Unsupported is `src/adamas_v2/frontend/node_ref.cr` (SHA-256 `82096e23a9b2ad396467ef1a5953e2e4d1f14ef6a36c19146f146b3d689b8fa8`) at `[596,600)`, with “receiver-qualified method is outside this nominal-member route”. `nominal_inventory.cr` remains Unsupported at `[2266,7155)`. `nominal_prefix_resolver.cr` is now Rejected at `[783,789)` with “expected a method name after .”; the same-hash predecessor stopped earlier at Unsupported, so this is a reached barrier rather than a regression claim. Earlier 57-source captures are historical. The postfix index-read slice is VERIFIED only within its measured syntax, 12 selected AST pairs, preservation, focused/full/format, and fail-closed consumer scope ([SDD](POSTFIX_INDEX_READ_SDD.md), [plan](POSTFIX_INDEX_READ_IMPLEMENTATION_PLAN.md), [packet](../.landmark/evidence/postfix-index-read-syntax.json)); it does not imply whole-source AST parity, indexing semantics, runtime, or bootstrap. Direct nominal constant assignment, Union/Grouped syntax, and the two IVar slices likewise remain limited to their evidence packets. Full Crystal/stdlib compatibility and the `S0 → S1 → S2 → S3` goal remain open.

**Historical whole-source Parser census (visibility-receiver-class-variable-source-v1):** This status-only closure contained 59 Pin-accepted sources / 636,119 bytes, 63 local edges, 7 external edges, and 5 names. Pin accepted all 59; candidate statuses were 7 Complete / 51 Unsupported / 1 Rejected. It preserved the six prior Complete paths and advanced `src/adamas_v2/frontend/node_ref.cr` to Complete by status only. The sole Rejected member was `src/adamas_v2/semantic/nominal_prefix_resolver.cr` `[783,789)` (`select`, expected a method name after `.`). Manifest file SHA-256 `6bf61c5e309ef1539b7d4bba5f074853776652522cd5008c4270a9159e12977d`, embedded identity `5ad7deccb38afc44451aea1f75cfe82fd7167e0d5c5f00e0c3edc0de5ad7b815`, closure SHA-256 `0cecb4b926e41d3c28a7121c16b0d8eef36b0e478a54f50e2e402e9f183ef475`, and result SHA-256 `67bd9d9a31d661c3887dd75512c7686757df7c5eadb0efba917086a29e563d93` remain historical evidence. This is status evidence only: all full-source AST parity fields remain open.

**Visibility-wrapped self ClassVariable OpAssign selected-projection gate:** The 17-row candidate capture reported 9 Complete / 8 Unsupported and captured eight ASTs / 155 candidate references. All seven eligible Pin/candidate AST pairs match exactly (84 Pin nodes / 125 candidate references); ten projector falsifiers and owner-certificate identity checks pass. Record SHA-256 `e6dd20e57c62d870412e33efc2a31d5d1799ef30322f63cf5cd8d770a09815aa`, raw stdout SHA-256 `2d55bb9043579bf744df9e97a3befd468e222f892b4712e36a57b308d681f78b`, with 95 inputs unchanged; checker SHA-256 `3da64defc8f6f39237fdb6f9a7304ea17605d90b09eba35523d85b614d1d35bd`. The exact `issue_nonce` witness (22 Pin nodes / 30 candidate references) is guard-only. The legacy visibility-receiver selector also passes nine exact pairs (70 Pin nodes), three omitted-selector controls, six old-guard denials, and six source/owner/body falsifiers while denying wrapped ClassVariable OpAssign; record SHA-256 `86aaf5694ff8d14e8bf51a912cde16b85b74eb8c0a9b26d937e42b6f7ce3e32b`, raw stdout SHA-256 `a87c8e2cc9958f7d2bcf53414324c44451ffa1ec2c91de6fa66d5869ef5a6f27`, with 20 inputs unchanged. The candidate capture used pre-format emitter SHA-256 `98afdf236f84687bb41b69c3f9b992519b5381839549728202591805c0e322ac`; a separate whitespace-only formatter gate passed and the current emitter is `590378b28c7b0ba0f411948963fbcdddd3c650584017f5dcf303c9f7498576a6` (record SHA-256 `c00b6e38e5448d5cc510c3d991c3bd3c50111f33ae8a30ae8842252875486a32`).

**Previous syntax increment (VERIFIED bounded scope):** Visibility-wrapped `self` ClassVariable `OpAssign` is admitted only in the measured direct statement, one-local-RHS, and receiver-call Block statement corridors under source-authentic private/protected methods in final ClassDef/ModuleDef bodies. The parser/owner, direct-node and whole-unit fail-closed, focused (62), native (33), 12-file format, Adamas v2 explicit 45-file public-spec roster (825), harness (47), Pin corpus (17/17 accepted), seven-pair projection, legacy preservation, and status-only closure gates passed. The independent adversary assessment is ROBUST within this boundary. Full-source AST parity, update semantics, native OpAssign support, full Crystal/stdlib compatibility, runtime, and bootstrap remain open.

**Previous syntax increment (VERIFIED bounded scope):** Contextual keyword-valued receiver members are admitted after an ordinary receiver dot for all 57 Pin-supported keyword spellings outside the five dedicated suffix dispatches. The existing Identifier path, bare-keyword behavior, member spans, and call forms remain guarded. Pin accepted 68/69 corpus rows; candidate GREEN completed all 57 ordinary spellings. The selected checker passed 64 exact pairs / 578 Pin nodes, with five non-Complete status/diagnostic guard rows; source/span/CallForm and Return falsifiers passed. Focused (76), native fail-closed (34), the explicit 46-file public-spec roster (830), and the exact three-file formatter gate passed. Its fresh 59-source status comparison was 7 Complete / 52 Unsupported / 0 Rejected with all full-source AST parity fields open. See the [SDD](KEYWORD_MEMBER_RECEIVER_SDD.md), [plan](KEYWORD_MEMBER_RECEIVER_IMPLEMENTATION_PLAN.md), and [evidence packet](../.landmark/evidence/keyword-member-receiver-syntax.json). Syntax only is admitted; semantics, runtime, native execution, and bootstrap remain open.

**Historical verified syntax increment — receiver shorthand block:** Receiver shorthand `&.` is admitted as the sole parenthesized receiver-call argument in direct method-body expression and assignment slots under unwrapped `def name` headers. Pin base/allocator corpora are preserved; the selected checker passed 11 exact AST pairs / 205 Pin nodes and two Complete controls, plus owner, source, marker, placeholder, allocator, selector, and dedicated-suffix falsifiers. Focused (33), native fail-closed (36), exact 16-file formatting, and Adamas v2's explicit 48-file public-spec roster (865 examples) passed with pinned Crystal 1.21.1. At that captured source state, the schema-2 61-source status-only comparison is 7 Complete / 54 Unsupported / 0 Rejected; Pin accepted all 61. The resolver witness then stopped at `src/adamas_v2/semantic/nominal_prefix_resolver.cr` (SHA-256 `79a18a5bf104ac6c115dfe6c58207188ce1948dbb2945e8928554f71861c9de2`), UnsupportedSyntax `[914,921)` at `private`; that member had no AST; the later private-abstract capture advanced this witness. Manifest/result and selected-checker evidence are indexed in the [SDD](RECEIVER_SHORTHAND_BLOCK_SDD.md), [implementation plan](RECEIVER_SHORTHAND_BLOCK_IMPLEMENTATION_PLAN.md), and [evidence packet](../.landmark/evidence/receiver-shorthand-block-syntax.json). That capture bound the precommit worktree at `0ad8e2cbfbc8cfc4a7e8b076c5325476f0415060`; it is not current-source qualification for the later private-abstract state. Whole-source parity, semantics, native execution, full Crystal/stdlib compatibility, runtime, and S0 → S1 → S2 → S3 remain open.
**Current syntax increment (VERIFIED bounded scope):** Visibility-wrapped private/protected abstract `ClassDef` declarations and direct controls cover the measured top-level and nested class/module/struct forms, generic parameter `T`, superclass edge, horizontal visibility-to-abstract gap, and same-line/LF/comment+LF/CRLF abstract-to-class gaps. The checker matched 18 full ASTs (75 Pin nodes / 107 candidate refs) and passed 26 integrated falsifiers. Focused specs (40), native fail-closed guards (37), and exact four-file format check passed. The Adamas v2 explicit 48-file public roster child produced 883/0/0/0, but the wrapper failed its stale expected count of 885; roster reconciliation is 865 +17 nominal examples +1 native example. The captured precommit status-only source closure at HEAD `801b07701f6c432608e0f7c8c5d7417f710bfc33` recorded Pin 61 Accepted and candidate 7 Complete / 54 Unsupported / 0 Rejected; resolver witness UnsupportedSyntax `[1638,4724)` had no AST. Requalify the manifest against current HEAD/worktree before treating this capture as current-source evidence. This does not establish whole-source AST parity, abstract semantics, native execution, runtime, full Crystal/stdlib compatibility, or `S0 → S1 → S2 → S3` ([SDD](PRIVATE_ABSTRACT_NOMINAL_SDD.md), [plan](PRIVATE_ABSTRACT_NOMINAL_IMPLEMENTATION_PLAN.md), [evidence](../.landmark/evidence/private-abstract-nominal-syntax.json)).

**Current syntax increment (VERIFIED bounded scope):** A simple relative single-segment `Path.member(...)` call is admitted in top-level expression-statement operands and composes with existing scalar arithmetic. Five exact Pin AST pairs (55 Pin nodes / 90 candidate references) matched; focused specs (17), exact four-file formatting, and the explicit 49-file Adamas v2 public roster (900 examples) passed. Projection measured zero arguments and one numeric argument only. Wrong-owner, missing-method, and wrong-arity cases are syntax-Complete controls, not semantic resolution. The standalone `Left.answer()` native guard parses, then scalar lowering and native compilation return Unsupported without producing output. The candidate evidence is bound to a precommit 62-source input manifest; this is selected AST evidence, not a source-status census or whole-source parity. Semantic owner lookup, method binding, runtime, broader native execution, complete Crystal/stdlib compatibility, and `S0 → S1 → S2 → S3` remain open ([SDD](TOP_LEVEL_PATH_RECEIVER_CALL_SDD.md), [plan](TOP_LEVEL_PATH_RECEIVER_CALL_IMPLEMENTATION_PLAN.md), [evidence](../.landmark/evidence/top-level-path-receiver-call-syntax.json)).

## Goal and problem

Confirmed product goals are a fast LSP, a hybrid memory stack using slab allocation, ARC, atomic ARC, and GC where appropriate, and Crystal-specific analyses/optimizations that automate lifetime/storage decisions while reducing compilation and LLVM optimization work. The product should be convenient and distinctive, with less manual ownership/lifetime work for users. Any ergonomic advantage over Rust's borrowing model needs representative measured examples and an explicit guarantee comparison. Runtime semantics, safety, ABI constraints, and performance must hold together. The upstream compatibility base is pinned above; which extensions to add remains open.

The current `adamas_v2` checkout has a verified source foundation, bounded lexer/parser slices, a manifested source-built Crystal 1.21.1 `S0` oracle, and bounded native scalar/control-flow slices, each limited to its evidence packet ([foundation](../.landmark/evidence/source-foundation.json), [historical lexer baseline](../.landmark/evidence/lexer-slice.json), [parser and current lexer prerequisites](../.landmark/evidence/parser-slice.json), [oracle tooling](../.landmark/evidence/oracle-slice.json), [native scalar](../.landmark/evidence/native-slice.json), [control flow](../.landmark/evidence/scalar-control.json)). The parser handles only its enumerated expression subset; the native CLI handles only the enumerated scalar slice. Neither establishes a general Crystal compiler or LSP. Checked signed arithmetic increment 2 is admitted only at its bounded profile scope ([packet](../.landmark/evidence/signed-arithmetic.json)). The old `../adamas` checkout inspected for source anchors is dirty/in-progress; its source excerpts are not clean-build or runtime evidence. Historical investigations below are bounded evidence, not claims about v2 or the current correctness of the old compiler.

| Legacy evidence | Bounded lesson |
|---|---|
| A historical reducer found generic placeholder/concrete identities, a 16-byte value struct first treated as an 8-byte owner slot, and a stale dependent layout. The same record says pre-lowering fixes shipped and experimentally rejects mid-lowering relayout, unfiltered forcing, and magic-base forcing. ([identity](../../adamas/docs/layout_freeze_proposal.md#L10), [incident](../../adamas/docs/layout_freeze_proposal.md#L37), [recorded fixes/rejections](../../adamas/docs/layout_freeze_proposal.md#L95)) | Preserve dependency-completion and publication boundaries; do not port a mechanism without a new falsifier. |
| Legacy HIR classifies union storage before MIR descriptors exist, while MIR later registers `ClassInfo.size` and `ivar.offset` for backend types. ([HIR path](../../adamas/src/compiler/hir/ast_to_hir.cr#L51551), [MIR handoff](../../adamas/src/compiler/mir/hir_to_mir.cr#L3461)) | Give representation facts one owner and explicit consumers per storage/call context. This source shape does not prove a present mismatch. |
| The legacy `MemoryStrategy::GC` allocation path uses a calloc wrapper plus a sentinel; explicit `GC_malloc` APIs also exist. Slab allocation uses size-class calloc/free and slab frame push/pop are empty stubs. HIR has separate thread-shared, FFI-exposed, cyclic, and mutable effects. ([allocation paths](../../adamas/src/compiler/mir/llvm_backend.cr#L19422), [slab path](../../adamas/src/compiler/mir/llvm_backend.cr#L7613), [effect kinds](../../adamas/src/compiler/hir/hir.cr#L92), [selector](../../adamas/src/compiler/mir/hir_to_mir.cr#L5519)) | A strategy name is not a reclamation guarantee. Separate placement, effects, lifetime, ownership operations, and reclamation, with explicit FFI/rooting and cross-domain cycle rules. |
| Legacy LSP replaces a file arena and marks dependents dirty, but its dirty reanalysis path returns stored diagnostics and clears the flags. `ExprId` is an arena-local index. ([edit/dependents](../../adamas/src/compiler/lsp/unified_project.cr#L749), [dirty analysis](../../adamas/src/compiler/lsp/unified_project.cr#L872), [ExprId](../../adamas/src/compiler/frontend/ast.cr#L24)) | Cross-file freshness and node ownership need behavioral falsifiers. These source excerpts alone do not prove a runtime failure. |
| The 2026 process review measured SDD/gate growth outpacing compiler behavior and recommended a compact current spec with behavioral falsifiers. ([verdict](../../adamas/docs/sdd_process_review_2026_07_03.md#L12), [process rules](../../adamas/docs/sdd_process_review_2026_07_03.md#L109)) | Keep this SDD short and current; measure behavior rather than paperwork. |

## Admitted, rejected, and guard-only

**Admitted now:** (1) The target-independent source foundation: copied revision-owned bytes and UTF-8 validity, opaque source-unit identity, half-open UTF-8-boundary byte spans, and arena-owned node-reference equality/hash plus owner-and-bounds validation ([packet](../.landmark/evidence/source-foundation.json)). (2) The historical bounded lexer baseline ([packet](../.landmark/evidence/lexer-slice.json)); current lexical prerequisites consumed by the parser are hash-bound and checked in the [parser packet](../.landmark/evidence/parser-slice.json). (3) The bounded expression parser, including its explicit Complete/Rejected/Unsupported/BudgetExceeded outcomes and parser-owned node/span checks ([plan](PARSER_SLICE_PLAN.md), [packet](../.landmark/evidence/parser-slice.json)). (4) The bounded native scalar arithmetic slice ([plan](NATIVE_SLICE_PLAN.md), [packet](../.landmark/evidence/native-slice.json)): parser-owned source input for the enumerated Nop/Int32/local-assignment/add/multiply subset, checked Int32 overflow, and a manifested arm64 macOS executable profile. Its fixtures establish only reachable values `0..Int32::MAX` and the declared target/toolchain. (5) Scalar control-flow increment 1 ([plan](SCALAR_CONTROL_PLAN.md), [packet](../.landmark/evidence/scalar-control.json)): Bool literals, same-type equality, Int32 comparisons, `if` with explicit `else`, `while`, truthiness for Bool and Int32, and exact-type mutation of prebound locals with checked Int32 arithmetic on that same manifested target. (6) The bounded source-unit syntax increment ([plan](FULL_SOURCE_FRONTEND_PLAN.md), [evidence](../.landmark/evidence/source-unit.json)): one-line UTF-8 double-quoted string bodies without escapes or interpolation, plus source-ordered top-level `require` nodes. It passes a 24-row pinned parser differential with 12 AST comparisons and keeps require syntax separate from resolution/loading. (7) The bounded nominal declaration syntax profile ([plan](NOMINAL_DECLARATIONS_PLAN.md), [evidence](../.landmark/evidence/nominal-declarations.json)): a 28-row pinned parser profile with 12 complete normalized AST comparisons, 11 valid-but-unsupported cases and 5 rejected cases. Its AST preserves structured paths, plain generic type parameters, declaration flags/end spans, source order, and visibility wrappers; it performs no semantic resolution or native lowering. These scoped results do not admit general Crystal grammar, semantic resolution, LSP, full code generation, memory management, general layout, or ABI capability. The bounded decimal `_u64` increment admits only `0_u64` or `[1-9](?:_?[0-9])*_u64`, with kind-preserving payload validation, exact source spelling/span, parser projection, and fail-closed native guards ([evidence](../.landmark/evidence/decimal-uint64-syntax.json)).

**Historical verified increment 2 checkpoint:** Checked signed arithmetic adds signed Int32 literals, unary `+`/`-`, and binary subtraction with checked overflow. A direct pinned run showed that the pre-guard candidate returned `true` for `true == false == false`, while Crystal returns `false`. At that increment-2 checkpoint, the scalar lowerer failed closed with `Unsupported` for an unparenthesized comparison whose left child was another comparison, while `ExpressionsParen` preserved grouped comparison behavior. Increment 3 superseded that guard for its admitted primitive subset. The then-current guard had kept valid chains outside the slice until the typed/backend representation preserved the pin's short-circuiting, left-to-right order, and distinction between complex middle expressions and plain-variable rereads. The prior full comparator run stopped at a fixture that incorrectly expected Crystal to reject valid `1 == 2 < 3`; the fixture expectation and the out-of-scope parenthesized-assignment candidate expectation were corrected without widening parser scope. Preserve `1 < 2 == true` as a separate pin-invalid case. The frozen parser differential passed 153 rows, including the signed leading-zero diagnostic-range bridge. On that hash-bound snapshot, the 89-fixture native differential passed in debug and release (178 case-mode checks, 284 candidate builds, 178 pinned product checks, and 134 harness checks); the separate 28-source corrected nesting/effect driver passed; and the scoped adversary review returned ROBUST for this profile. Increment 2 remains admitted only at its bounded scope ([plan](SCALAR_CONTROL_PLAN.md), [evidence packet](../.landmark/evidence/signed-arithmetic.json)); no compiler stage is admitted.

**Compatibility guard:** With extensions disabled, preserve Crystal 1.21.1 source-observable syntax, type, macro, runtime, and stdlib behavior. New behavior is additive and unambiguous; any extension that changes existing behavior must be explicitly gated/versioned. Differentially test the upstream corpus with extensions off, then test each extension and its fallback. Preserve supported platform C/FFI contracts; cross-compiler Crystal binary interoperability is a separate open contract. Internal LLVM IR or pass ordering need not match.

**Rejected as design shortcuts:** name strings as semantic identity; each phase independently guessing layout; incomplete editor facts entering batch code generation; changing layout after a consumer begins lowering; unknown escape treated as proof of non-escape; unknown effects treated as absent; placement conflated with reclamation; and a global freeze requiring unrelated or recursive declarations to finish before useful work.

**Guard-only future:** Fast incremental LSP, lifetime/effect analysis, slab/stack placement, ARC/atomic ARC/GC selection, Crystal-specific compile-time optimization, and reduced LLVM work are targets whose behavior must be demonstrated by slices. The shard's `crystal: ">= 1.21.0"` is not the compatibility pin. Pin platform/backend/LLVM targets before target-dependent implementation; keep the extension inventory open.

## Proposed design laws

1. **A source revision owns its syntax.** Parsing yields an AST with an explicit source-unit and revision owner. Node identity is valid only in that snapshot; consumers cannot retain bare node references across revisions. Cross-revision reuse needs a validated mapping and dependencies. A snapshot records version, completeness, and environment inputs.
2. **One canonical semantic identity, separate from display.** Types, declarations, generic instantiations, macro expansions, overload candidates, and resolved calls use structured identities derived from their defining declaration and canonical arguments. Display names are for diagnostics. Provisional and recursive references are explicit states, not duplicate concrete types.
3. **Worklists stop at a requested closure.** Generic instantiation and macro expansion use deterministic, deduplicated worklists with recorded inputs and dependency edges. Recursive reference declarations can use provisional identities without whole-program completion. A finite layout dependency must be complete before that layout is published. Unsupported cycles, unresolved calls, or exhausted budgets produce explicit incomplete/error results, never silently dropped demands.
4. **Facts are immutable once consumed.** Each semantic, layout, lifetime/effect, or backend artifact names its source snapshot and dependencies. A changed dependency invalidates affected descendants before republishing, or is completed before publication. Never mutate layout while a body/backend consumer is in progress. Invalidation is scoped; it is not a global rebuild by default.
5. **Semantic identity is not a storage layout.** The same type may have different legal representations for a field, argument, result, closure capture, or external ABI. Each context gets explicit size, alignment, offsets, calling representation, and required ownership operations. The backend consumes facts from the same snapshot; it does not reconstruct them from spellings. Permit recursive references where the selected ABI keeps storage finite; diagnose an unsized value-layout cycle.
6. **Placement, ownership, and reclamation are separate contracts.** Stack, slab, and heap describe placement/allocation. Borrowed, owned, copied, moved, and dropped describe value/lifetime operations. ARC, atomic ARC, and GC describe reclamation. These are separate axes, not one `MemoryStrategy` choice. Contracts preserve observable pointer/address identity and aliasing, define ownership transfer at ABI boundaries, and account for GC roots and cycles, including edges across ARC/GC domains. Atomic ARC is considered for references published across threads; its synchronization contract is open. Atomic reference counts do not by themselves make mutable object access race-free.
7. **Effects and escape facts are typed and independent.** Effect provenance may include thread sharing, FFI exposure/retention, cyclic reachability, mutation, and security/influence where required. Escape analysis answers whether a value outlives a scope; ownership answers what operations are required; neither is implied by effect provenance. Unknown escape cannot select stack and must use a specified safe fallback. Unknown effect/taint remains unknown and cannot be treated as absent or safe. FFI use must specify retention, root, and pinning behavior.
8. **CLI completeness differs from editor availability.** Batch compilation operates on a declared complete source/dependency closure and emits code only when required facts are complete. LSP snapshots tolerate incomplete source/dependencies and label partial results; they cannot feed batch codegen. Internally, each request captures a project-snapshot key covering the requested document, transitive dependencies, and environment, plus a request ID. A new request uses the current dependency snapshot; an uncanceled in-flight request may finish against its captured older snapshot. Do not invent response fields: ordinary Hover has no version field, and `publishDiagnostics.version` is optional and client-capability dependent. Use only supported protocol fields or negotiated extensions. Canceled requests still receive protocol responses; suppress obsolete publication side effects and clear old diagnostics with the protocol's empty-set behavior. ([Hover](https://github.com/microsoft/language-server-protocol/blob/gh-pages/_specifications/lsp/3.18/language/hover.md), [publishDiagnostics](https://github.com/microsoft/language-server-protocol/blob/gh-pages/_specifications/lsp/3.18/language/publishDiagnostics.md), [LSP 3.18 specification](https://github.com/microsoft/language-server-protocol/blob/gh-pages/_specifications/lsp/3.18/specification.md))
9. **Determinism compares normalized facts.** For identical pinned compiler inputs and a complete closure whose macro effects are captured/replayable, discovery order and cache warmness must not change canonical declaration/type identities, selected calls, layout/ABI facts, or diagnostics. Compare runtime results only with controlled program inputs, seeds, and schedules where applicable. Compatible but untracked external macro effects preserve Crystal semantics while remaining non-reproducible/non-cacheable; make no warm/cold identity claim for them. Do not compare session-local numeric IDs or raw source-version tokens across independent analyses.
10. **Measure compiler cost separately from program speed.** Track edit-to-diagnostics/hover latency, total compile time, LLVM optimization time, memory use, and generated-program runtime independently. Use pinned baselines and ablations to attribute gains to reuse, Crystal-specific passes, analyses, and memory paths. Less LLVM work alone is not a runtime win or novelty claim.

## Phase contracts

| Phase / owner | Required contract and handoff |
|---|---|
| Parse | Own syntax and spans for one immutable source revision; represent parse errors and partial input explicitly. |
| Resolve | Own canonical names/types/calls; worklists record pending, complete, and failed demands and dependencies. Preserve provisional recursive declarations until their required facts are ready. |
| Layout and ABI | Produce separate field, argument, result, capture, and external-boundary facts tied to the snapshot. Complete finite layout dependencies or invalidate dependents before publication. |
| Lifetime / effects / optimization | Return typed evidence, provenance, and unknown states. Ownership and reclamation plans match language/runtime and ABI contracts. Passes name consumed facts and preserve observable behavior. |
| Backend | Consume complete context-specific facts from one compatible snapshot. Never guess from names or accept editor-only partial results. One manifested arm64 macOS profile is admitted only for the native arithmetic and scalar control-flow fixtures; general LLVM lowering and target-independent backend behavior remain proposed. |
| LSP / CLI | LSP serves partial project snapshots keyed by document revisions, transitive dependencies, and environment; request ID and captured key stay internal unless a protocol capability exposes a version. It honors cancellation responses and prevents obsolete publications. CLI uses a complete declared closure; cache reuse requires matching dependency and environment keys. |

## Foundation result and next falsifiers

The source-revision/span/node-owner foundation, bounded lexer, bounded expression parser, native scalar arithmetic slice, and scalar control-flow increment 1 have scoped verification packets with commands, hashes, limits, and review scope ([foundation](../.landmark/evidence/source-foundation.json), [lexer](../.landmark/evidence/lexer-slice.json), [parser](../.landmark/evidence/parser-slice.json), [native scalar](../.landmark/evidence/native-slice.json), [scalar control flow](../.landmark/evidence/scalar-control.json)). Checked signed arithmetic increment 2 is included only at its recorded bounded scope in the admitted surface. None of these slices establishes complete Crystal compatibility, LSP, semantic resolution, general code generation, or bootstrap behavior.

**Later semantic/layout integration gate, after the parser and semantic identity boundaries:** generic value layout across an imported edit. On a pinned target, use syntax accepted by Crystal 1.21.1 in two source units: `lib` defines a generic value `Payload(T)` with one 8-byte field; `main` instantiates it, embeds it in an owner value, and uses that owner at a function argument and result boundary. Open both in LSP, then edit `lib` to add a second 8-byte field with a default or updated initializer so unchanged `main` remains valid upstream source, changing the concrete layout from 8 to 16 bytes while `main`'s document version stays unchanged. Require the dependent owner, field, argument, and result facts to refresh from the same project snapshot. Include a reference-recursive type to check that recursion does not force whole-program completion, then introduce invalid syntax in `lib` and repair it. Compare LSP facts with cold complete CLI analysis, compare in-scope language behavior with pinned upstream Crystal, and reverse discovery order. This remains a proposed semantic-identity, context-specific ABI, and transitive-invalidation seam; it does not switch allocator implementations.

**Unit falsifiers:** one generic instantiation reached by annotation and call demand gets one canonical identity; same-index foreign/replaced AST nodes fail owner checks; changing `lib` invalidates the dependent `main` type/layout/call facts despite its unchanged document version; field, argument, and result facts remain explicit even when equal; recursive reference declarations close without keeping the worklist open forever; unsupported finite-layout cycles fail with a diagnostic.

**End-to-end falsifiers:** edit `lib` while `main` remains open; a new dependent hover/diagnostic query must be analyzed from the changed project snapshot. A prior uncanceled request may complete against its captured snapshot as LSP permits; a canceled request still receives a response. Diagnostics use a version only when the client supports it, and an invalid dependency yields explicitly partial/error facts until repaired. Compare normalized type/layout/ABI facts with cold CLI analysis, then reverse discovery order. Do not compare session-local IDs or fabricate response version fields. A wrong-owner in-range expression ID is a semantic counterexample even when memory sanitizers see no invalid access.

**Later pressure fixtures:** after generic calls and union representation exist, add a callback whose result is dynamically `Int32 | Int64`; a legacy 8/1 script is only a candidate oracle because its default path uses direct literals and does not itself establish a dynamic union. Add shadow-only escape/effect and ownership-plan checks as a separate memory slice, with unknown cases forced to safe fallback. Neither fixture is required to prove allocator safety or performance in this first slice.

**Performance gate:** v2 has no LSP baseline yet. First use cold recomputation as the correctness reference, then measure edit-to-diagnostics/hover p50/p95 at a declared project size and compare cold versus warm reuse on the same host/corpus. Capture legacy/upstream compile baseline when targets are pinned. Measure compile and LLVM time only after those phases exist; measure runtime only after generated code and memory paths exist. Attribute gains with ablations. An explicitly partial editor result is valid when scoped and labeled; stale or falsely complete results fail.

## Risks and open contracts

- Preserve the Crystal 1.21.1 language/stdlib compatibility oracle; record source commit, stdlib revision, compiler artifact metadata, target platform, runtime/external ABI, and backend/LLVM version before executable comparison. Define the extension contract and keep new features gated when they would change existing behavior.
- Define concurrency/publication, GC root and cycle rules, ARC/atomic-ARC interoperation, and external retention/pinning before reclamation decisions.
- Specify observable pointer identity, aliasing, copy/move/borrow/drop, cleanup, and FFI behavior under the compatibility target; define conservative fallbacks for unknown escape/effects.
- Choose LSP dependency granularity, cache keys, partial-import diagnostics, cancellation/freshness policy, and an edit-latency budget from measured baseline.
- Measure whether automated effects/escape decisions reduce manual annotations and LLVM work without raising invalidation churn, memory retention, runtime cost, or diagnostic confusion. Ergonomic and performance advantages remain hypotheses.

## Entry gate before production implementation

The source-revision/span/node-owner foundation used the recorded development-host compiler artifact and makes no grammar, compatibility, target, LSP, ABI, or runtime claim. The Crystal 1.21.1 source/stdlib oracle is verified for the bounded lexer/parser/native slices; before widening grammar or running broader differentials, reverify the pin and compiler artifact. The native slice additionally pins one target, SDK, LLVM toolchain, and selected link inputs; this does not establish general layout/ABI or the full OS/dynamic-library closure. Before widening target-dependent behavior, pin the relevant platform, backend/LLVM, and runtime/collector artifacts. Before each wider slice, agree on its revision ownership, cross-file invalidation, partial-result, external-boundary, concurrency, and safe-fallback contracts; define the unit and staged end-to-end falsifiers; and name exact files and rollback state. Execute each test as its boundary is implemented. The initial frontend implementation has no v2 cold baseline to record in advance: after full-file parsing exists and passes its correctness suite, measure cold parse/recompute before enabling reuse or making performance claims. Tie each implementation slice to one behavioral falsifier. If testing reveals stale publication, mixed-snapshot layout, identity duplication, unsafe stack selection, or nondeterminism, stop widening the frontier and repair that boundary first.

## Multi-file Adamas modules

**Step 69 · 2026-12-30 · hosted ARM64 macOS.** Building on the
[language design](ADAMAS_LANGUAGE_DESIGN_SDD.md#bootstrap-by-successive-replacement)
recorded in `45081af3`, each opted-in `.adm` file has its own scope. The example
below has one visible Adamas function and one file-private helper.

```adamas
# digits.adm
def decimal_digit(byte : Int32) : Bool
  byte >= 48 and byte <= 57
end

export def hexadecimal_digit(byte : Int32) : Bool
  decimal_digit(byte) or (byte >= 65 and byte <= 70) or (byte >= 97 and byte <= 102)
end
```

```adamas
# main.adm
import "./digits"

fun adamas_hex_digit(byte : Int32) : Int32 no alloc
  if hexadecimal_digit(byte)
    1
  else
    0
  end
end
```

**Resolution.** `import` takes one plain relative string at file scope.
Write `./name` or `../name`, with optional subdirectories, ASCII letters,
digits, underscores and hyphens. The compiler adds `.adm`. It refuses
symlinks, escapes from the project root, more parent segments, explicit
extensions, wildcards and package searches. The [CLI](../bin/adamas-v2.cr)
keeps its existing limits of eight units, 16 edges, depth four and 65,536
aggregate source bytes. A duplicate direct edge or a cycle fails discovery.
Two paths to one shared leaf are valid. The [snapshot validator](../src/adamas_v2/semantic/project_nominal_input_validator.cr)
replays each edge against the authored directive, project boundary, profile,
revision and traversal order. Crystal `require` retains its own rules.

**Visibility.** A file sees all its own functions and the typed `export def`
declarations of its direct dependencies. Each body resolves in its defining
file. There is no implicit re-export, shadowing by import order or overload
selection. Two visible definitions of one name are an error even if unused.
The [inventory](../src/adamas_v2/native/project_function_inventory.cr)
keeps separate bindings per file. The legacy HIR lookup with a shared root
namespace declines module queries. Dependencies contain only imports and
typed free functions. The root may execute scalar code or publish one
integer C entry with `fun`. All Adamas helpers keep internal linkage.

**Allocation proof.** Check every function body, including unused private
definitions. From every `no alloc` declaration, follow the exact resolved
calls through unannotated helpers and untaken branches. A proof failure
names the call path and the offending source range. Publication and LLVM
emission recheck caller visibility and function identity against the sealed
snapshot. Any module project containing a promise also checks its generated
[Mach-O object](../src/adamas_v2/native/scheduler/object_proof.cr) before
linking or publishing. Require one expected external definition, no undefined
symbols, local direct control flow and checked relocations. The pinned LLVM
overflow trap (`brk #1`) is permitted. Debug unwind fixups must occur in
bounded subtractor/unsigned pairs from the frame section to local code.
The scheduler retains its own kernel and stack-protector rules.

The guarantee concerns Adamas heap use in the proved functions. It depends
on the pinned scalar lowering, target and tools. It excludes the compiler,
OS startup, C caller and the test-only `printf` driver. It gives no stack
bound or termination guarantee. Unsupported object shapes stop publication.
Recheck source binding, effects and object tests after changes to lookup,
lowering, code generation or the toolchain.

**Evidence.** Run the following with the pinned Crystal 1.21.1 environment
and `ADAMAS_TEST_TOOLCHAIN_MANIFEST` set to the hosted manifest.

```sh
crystal spec spec/frontend/adamas_module_syntax_spec.cr \
  spec/compiler/adamas_module_capture_spec.cr spec/native/adamas_module_spec.cr \
  spec/native/adamas_scheduler_object_proof_spec.cr
```

From the repository root, build the fixture with the product CLI on `PATH`.
Use a fresh output directory.

```sh
out="$(mktemp -d)/hex"
adamas-v2 --experimental-adamas --project-root "$PWD/spec/native/fixtures/adamas_modules" \
  --source main.adm --output-dir "$out" --mode release \
  --target aarch64-apple-darwin25.6.0 --toolchain-manifest "$ADAMAS_TEST_TOOLCHAIN_MANIFEST"
nm -g "$out/scalar_export.o"
```

The [two-file predicate](../spec/native/fixtures/adamas_modules/main.adm)
calls [digits.adm](../spec/native/fixtures/adamas_modules/digits.adm).
The [C control](../spec/native/fixtures/adamas_modules/check.c) checks all
256 byte values in debug and release. Both CLI builds exposed only
`_adamas_hex_digit` and had no undefined symbols. Inserting
`  Array(Int32).new` as the first line of `decimal_digit` refused both
builds at `digits.adm` bytes `[41, 57)`. No output directory was published.
The [native tests](../spec/native/adamas_module_spec.cr)
also run a four-file diamond in both import orders. A fresh capture of a
changed private leaf fails on `entry -> compute -> increment -> step` at
`Array(Int32).new`, even inside `if false`. The original snapshot still
returns 42. Removing `export`, redirecting a lowered call to another file's
same-named private function, corrupting an unwind pair and introducing an
external call in the generated object all fail at their respective checks.

The [next step](#borrowed-slices-across-modules) tests a scanner in a second
file. [Step 71](#exported-value-types-and-errors) adds cross-file typed
failures. [Step 72](#exported-async-workers) adds worker imports.
[Step 102](#exported-generic-value-structs) adds generic value structs.
Generic function exports, mixed `.cr` imports, separate compilation and
cached interface reuse remain open.
The two-file predicate establishes no self-hosted compiler stage.

## Borrowed slices across modules

**Step 70 · 2026-12-30.** At `f500f762` a scheduled reader importing a
typed `Slice(UInt8)` helper stopped with `UnsupportedSyntax` before
lowering. The [reader](../spec/native/fixtures/hosted_scheduler/module_scanner/main.adm)
now calls a [scanner](../spec/native/fixtures/hosted_scheduler/module_scanner/scanner.adm)
in another file. It hands off only the initialized prefix of one read.

```adamas
# main.adm
import "./scanner"

fun module_scanner(feed : BorrowedInt32, marker : Int32) : Int32 no alloc
  buffer = StaticArray(UInt8, 16).uninitialized
  count = await feed.read_into(buffer)
  scan_line_comment(buffer.slice(0, count), marker)
end
```

**Resolution and lifetime.** Every dependency function is a synchronous
`def` with at least one `Slice(UInt8)` parameter. Direct imports see only
`export def` declarations. A private function may share a name with a
function in a different scope. The [lowering](../src/adamas_v2/native/scheduler/synchronous_helpers.cr)
evaluates arguments in the caller and checks each body in its defining
tree. Scope construction checks the exact declaration against a direct
edge in the [sealed graph](../src/adamas_v2/native/project_source_origin.cr).
Recursion and visited-body checks use the arena and node index. Equal
spellings in two files do not share evidence.

The caller owns the bytes throughout the call. Each view passes a relative
offset and a length in two Int32 frame words. The [borrow rules](#borrowed-byte-slices)
cover temporary arguments, named locals, nested subslices and task capture.
A call copies no payload bytes. Pool compaction may still relocate the
owner's buffer. An access resolves its current location. The decoder
can return a value such as `Tuple(Int32, Bool)`. It cannot retain a view,
refill the buffer, start another task or suspend explicitly. A helper loop
uses the caller's FIFO turns and remains cancellable. The limits of 64
frame words and 256 static helper expansions apply across all files.

**Allocation proof.** The compiler lowers all bodies from one captured
project, including private helpers, untaken branches and unused definitions.
Unused helper bodies are checked in scratch space. Only expansions from
the entry or workers enter the scheduler. Every scheduled multi-file program
requires the [whole-run proof](ADAMAS_SCHEDULER_CHANNELS_SDD.md#scope-of-no-alloc),
even when only a dependency declares `no alloc`. The existing checks cover
generated IR before optimization and Mach-O or ELF before publication.
No runtime, ABI or external-call allowance changed.

**Falsifiers and reproduction.** With the pinned Crystal compiler and
host manifest from Step 69, run the following from the repository root.

```sh
crystal spec spec/native/adamas_scheduler_module*spec.cr spec/native/adamas_scheduler_linux_spec.cr
```

This command passed 170 examples. It was one of four partitions covering
all 44 `spec/native/adamas_scheduler*spec.cr` files, with 732 examples
passing in total. A separate run passed 595 frontend, CLI, semantic,
module, scalar and allocation checks.

- In the [capture and lifetime tests](../spec/native/adamas_scheduler_module_slice_spec.cr),
  editing a private body behind an unchanged export to allocate inside
  `if false` fails at `Array(Int32)` on `decode -> first -> step`.
  Returning the view and removing an export fail at their own source spans.
  No output directory appears. The original capture still compiles.
  The same suite checks two active functions with identical names,
  shared imports, illegal refills, pool movement, cancellation in the
  decoder and both observed and ignored typed worker failures.
- The [scanner tests](../spec/native/adamas_scheduler_module_scanner_spec.cr)
  compare nine fixed controls and 20 cases derived from the production
  [lexer](../src/adamas_v2/frontend/lex_scan_engine.cr). The scanner
  returns the byte offset of LF, NUL or EOF after a valid `#`. CR belongs
  to the comment. The lexer marks the suffix starting at NUL unsupported.
  Invalid marker positions return −1. Native and scripted Darwin ARM64
  clients in both modes agreed on results and cleanup. The heap observer
  saw no allocations or releases during the measured calls.
- The [Linux probes](../spec/native/adamas_scheduler_linux_spec.cr) inspect
  two nested calls over a 4096-byte input with scalar results. Generated C
  and pre-optimization AArch64 IR show two transfers of two words each.
  Injecting `malloc` into `ad_step` blocks publication in native and replay
  builds. The native control has no allocation promise in the root.
  A separate AArch64 release CLI control changed the undefined symbol
  `__stack_chk_guard` to `malloc` in the scanner object after `llc`.
  The same test tool without the change compiled both forms. The ELF
  check refused both changed objects with `unproved import malloc`.
- For a paired CLI check, replace the import in `main.adm` with the
  contents of `scanner.adm` and change `export def` to `def`. Compile
  both forms using the Step 69 command with the scanner directory,
  varying `--mode debug|release` and `--scheduler-replay`. For Linux
  select `tools/native/linux-<arch>.json` and `<arch>-unknown-linux-gnu`.
  Compare `scalar_export.o` and `scalar_export.h` with `cmp`. Both files
  were byte-identical in all 12 pairs across
  Darwin ARM64, Linux AArch64 and Linux x86-64 with the pinned tools.
  Linux evidence covers object generation and verification only.

In this slice, named types and typed failures stay with the workers and
the C entry in the root. [Step 71](#exported-value-types-and-errors)
moves value definitions and fallible helpers into dependencies.
Replay still requires an explicit `no alloc` entry. Multi-file
`--scheduler-profile` is refused until the map can identify each PC's
file and revision. Separate compilation, retained views and general
lexer migration remain open. Recheck the corpus, visibility, lifetime,
IR and object controls after changes to capture, lowering, runtime or
toolchain. Return to the single-file decoder if that evidence fails.

## Exported value types and errors

**Step 71 · 2026-12-30.** At `f86e2833`, moving the result and error
declarations out of the worker's file stopped at the first type export.
The three-file decoder now shares one typed interface. Its
[types](../spec/native/fixtures/hosted_scheduler/module_reports/types.adm)
define `export alias Count = Int32`, `export struct Report` and
`export enum PacketError`. The
[decoder](../spec/native/fixtures/hosted_scheduler/module_reports/decoder.adm)
imports `./types` and exposes this signature.

```adamas
export def decode_pair(left : Slice(UInt8), right : Slice(UInt8)) : Report fails PacketError no alloc
```

The [reader](../spec/native/fixtures/hosted_scheduler/module_reports/main.adm)
imports both `./decoder` and `./types`. Its worker uses
`fields = try decode_pair(packet.slice(0, 2), packet.slice(2))`.
The parent handles `ok(report)`, `PacketError::Truncated(n)` and
`PacketError::BadByte(code)` with `match await job`.

**Which declaration crosses the boundary?** Only an explicit
[file-level export](../src/adamas_v2/frontend/syntax_tree_validator.cr)
owned by the captured source is visible through a direct import.
Put imports before expressions that construct foreign variants. After
an import the Adamas parser treats a two-part expression call such as
`PacketError::BadByte(x)` as a variant candidate. Type positions keep
their type grammar. The [module resolver](../src/adamas_v2/native/scheduler/module_types.cr)
checks the exact owner and declaration in the sealed graph. It resolves
fields, aliases, signatures, constructors and patterns in their defining
file. A diamond shares a single declaration. Disjoint files can each
have a private `Point`. Equal names and layouts never merge those types,
including inside a tuple, union or task result.

A public signature or layout cannot name a private type. A caller must
see the exact declarations named in a function's signature, even for
`point().x` with no local type annotation. An explicit exported alias can
give another file's exported type a public name. It preserves identity
and grants no access to the original spelling. Ambiguous bindings,
implicit re-exports and reconstructed nested exports are refused.

**Representation and control flow.** The
[value layout checks](../src/adamas_v2/native/scheduler/payloads.cr)
accept concrete structs with typed initializers and checked readers,
implicitly tagged enums with optional payloads and transparent aliases.
Exported values must have finite, self-contained layouts. A borrowed
slice remains an input only. [Generic structs](#exported-generic-value-structs)
follow the same rule on each specialization. Reference classes and
embedded task or channel handles are outside this boundary.
A declared error set uses distinct enum declarations. Its payload fields
can name `Int32`, `Bool`, `UInt32`, `UInt64` or another such enum, up to 32
enum levels. Aliases cannot replace a declaration or a payload type in
that grammar. Single `Int32` and `Bool` failures retain their existing paths.

In a value module a [synchronous helper](../src/adamas_v2/native/scheduler/synchronous_helpers.cr)
can take ordinary values without a slice parameter. A fallible call
requires `try` or an exhaustive `match`. Success and failure both exit
the helper into a bounded, tagged result in the caller's task. Propagation
can widen a failure set while preserving the variant and payload. The
helper has no independent FIFO entry or error observer. The caller keeps
its usual step boundaries, cancellation, unobserved child failure rule,
64-word frame and 256-expansion limit still apply.

**Whole-invocation proof and controls.** The compiler checks the captured
definitions, including unused bodies, before publishing code. Every
value-module invocation selects the whole-run `no alloc` checks, even
without a written promise. The pre-optimization IR and emitted object
use the existing runtime allowlist. To repeat the checks with the
Step 69 host setup, run the following suites, partitioning as needed.

```sh
crystal spec spec/frontend/adamas_module_syntax_spec.cr \
  spec/native/adamas_scheduler_module*spec.cr spec/native/adamas_scheduler_linux_spec.cr
```

- [Syntax](../spec/frontend/adamas_module_syntax_spec.cr) and
  [type tests](../spec/native/adamas_scheduler_module_types_spec.cr)
  cover prefix forgery, private names, inferred access, duplicate imports
  of conflicting types, changed field and initializer effects, missing
  error arms, transitive propagation and nested payload depth. A changed
  capture fails at the offending file while the original still returns 42.
- [Darwin ARM64 clients](../spec/native/adamas_scheduler_module_type_clients_spec.cr)
  run debug and release, native and scripted. Empty input, complete pairs,
  truncation, a bad byte and ignored failures check value, status, detail,
  cleanup, descriptor closure and unchanged heap counters.
- [Linux object tests](../spec/native/adamas_scheduler_linux_spec.cr)
  cover x86-64 and AArch64, debug and release, native and replay. The
  native control removes all written `no alloc` clauses. Injecting
  `malloc` in `ad_step` before optimization refused both AArch64 release
  builds with `NoAllocUnproven`. In a separate CLI control a test wrapper
  changed the emitted ELF import `__stack_chk_guard` to `malloc` after
  `llc`. Both clean controls passed. Both altered objects were refused
  before publication.
- Repeat the Step 70 CLI comparison on `module_reports`. For the one-file
  form concatenate `types.adm`, `decoder.adm` and `main.adm` in that order,
  dropping import lines and retaining exports. All 12 pairs matched
  byte-for-byte for the object and C header and had identical disassembly
  with the pinned tools. Reversing the two direct imports also preserved
  the Darwin release object and header in both modes. Linux evidence
  covers object generation and verification only.

**Limits and rollback.** Use a top-level expression or the existing
scheduled C entry with scalar status/output ABI. A plain synchronous
`fun` is refused on this route. The ordinary scalar module path remains
separate. This example keeps the worker and C entry in the root.
[Step 72](#exported-async-workers) moves the worker. Replay needs an
explicit `no alloc` entry. Multi-file profile maps, separate compilation,
external record ABI and mixed-language imports remain open. Changes to
source capture, name binding, lowering, runtime or tools require repeating
the controls. If they disagree, keep the Step 70 types and failure handling
in the root and refuse the affected imports.

## Exported async workers

**Step 72 · 2026-12-30.** At `741f373296` a two-file reader stopped at
`def` in `export async def read_one_byte` (`ParseFailure` in the dependency,
bytes 13..16). The [reader](../spec/native/fixtures/hosted_scheduler/module_async/main.adm)
can now start a [worker](../spec/native/fixtures/hosted_scheduler/module_async/worker.adm)
from another file. The worker owns the input buffer, lends a prefix to
a synchronous [decoder](../spec/native/fixtures/hosted_scheduler/module_async/decoder.adm)
and returns a [Report or PacketError](../spec/native/fixtures/hosted_scheduler/module_async/types.adm).
A smaller complete example uses two files.

```adamas
# worker.adm
export async def read_one_byte(feed : BorrowedInt32) : Int32 no alloc
  feed.await_bytes(1)
end
```

```adamas
# main.adm
import "./worker"

fun read_one(feed : BorrowedInt32) : Int32 no alloc
  scope do
    await read_one_byte(feed)
  end
end
```

**Binding and task semantics.** The [frontend](../src/adamas_v2/frontend/syntax_tree_validator.cr)
authenticates both prefixes on a single file-level declaration in the
experimental profile. The [scheduler](../src/adamas_v2/native/scheduler/module_callables.cr)
registers each definition once, then binds exports across direct import
edges. A diamond shares an entry. It grants no transitive visibility.
Workers and synchronous helpers share the file's callable namespace.
Ambiguous imports are errors even when unused. Exported workers cannot
take over `await`, `scope` or `listen`. The sole C entry remains in the root.

The caller evaluates the arguments and must directly import the public
types named in the signature, even for an inferred task handle. The body uses
the defining file's imports and private declarations. A direct call with
parentheses starts one child of the current lexical task scope. Starting
it again with `spawn` is an error. A nested launch needs its own scope.
The existing FIFO, completion, cancellation and observation rules apply.
Use `try await` to propagate a failure or `match await` to handle it.
Leaving a failed child unobserved still affects the invocation status.

**Ownership.** A descriptor moves once at an unconditional launch. The
[caller](../src/adamas_v2/native/scheduler/expressions.cr) records an edge
from the exact callee declaration and formal word offset to the caller's
declaration and actual slot. The root has a distinct identity. Anonymous
blocks inherit offsets. Access requirements flow back to host admission
before any descriptor is consumed. A `Slice(UInt8)` stays in its owning
task and can cross a synchronous call only. Task results cannot contain
task or channel handles.

**Checks and reproduction.** With the Step 69 pinned setup, run

```sh
crystal spec spec/frontend/adamas_module_syntax_spec.cr spec/frontend/adamas_async_spec.cr \
  spec/native/adamas_scheduler_module_async*spec.cr
crystal spec spec/native/adamas_scheduler_linux_spec.cr
```

- [Scope and ownership tests](../spec/native/adamas_scheduler_module_async_spec.cr)
  exercise a diamond with typed success and failure, a removed export
  with a retained old capture, private and conflicting names, hidden
  signature types, double and conditional moves and unused bodies.
  Two private workers called `run` use the same offset after a two-word
  tuple. Passing reversed pipe ends fails without consuming either slot.
  The correct pair returns 42 and closes both. In an isolated release
  control, replacing declaration identity with the bare name in both
  access and forwarding keys changed the generated header from separate
  read and write requirements to read/write for both. The same client
  failed at the valid call (exit 5).
- [Darwin ARM64 clients](../spec/native/adamas_scheduler_module_async_clients_spec.cr)
  run debug and release, native and replay. The decoder checks values,
  error payloads, unobserved failures and cleanup. The [cancellation client](../spec/native/fixtures/hosted_scheduler/module_async/cancel_forward.c)
  waits for a marker from the inner worker before cancelling its parent.
  All three descriptor slots were consumed and closed. Replay consumed
  both scripted events and reported a closed mask of 7. Allocation and
  release counters stayed unchanged around each call.
- The whole-run `no alloc` checks include dormant workers, pre-optimization
  IR and the final object. The [Linux checks](../spec/native/adamas_scheduler_linux_spec.cr)
  remove all explicit promises for native builds. Injecting `malloc`
  in `ad_step` before optimization triggered `NoAllocUnproven` in both
  AArch64 release modes. A separate CLI control replaced the ELF import
  `__stack_chk_guard` with `malloc` after `llc`. Both clean objects passed
  and both altered objects were refused before publication.
- Repeat the Step 70 CLI comparison with `module_reports/main.adm` and
  `module_async/main.adm` as the two roots. All 12 pairs produced
  byte-identical headers and objects and identical disassembly with the
  pinned tools across Darwin ARM64, Linux AArch64 and Linux x86-64,
  debug and release, native and replay. Linux evidence covers generation
  and verification of objects only.

**Limits and rollback.** Compile the bounded graph in one capture.
Replay needs a named `no alloc` entry. This module route refuses
`--scheduler-profile`. [Step 73](#await-elision-across-modules) covers
immediate awaits. Separately compiled workers remain open. Repeat the
controls when capture, source ownership, binding, lowering, runtime or
tools change. If the controls disagree, keep workers in the root as
in [Step 71](#exported-value-types-and-errors) and refuse worker imports.

## Await elision across modules

**Step 73 · 2026-12-30.** At `a770385bdc` the compiler excluded every
multi-file project from immediate await elision. Splitting the [serial
example](../spec/native/fixtures/hosted_scheduler/module_await/main.adm)
across three files left five calls each to `ad_spawn` and `ad_join` in
the native dispatcher before LLVM optimization.

```crystal
import "./left"
import "./right"

fun combined(n : Int32, extra : Int32) : Int32 no alloc
  scope do
    first = await left(n)
    second = await right((await left(first)), extra + 1)
    first + second
  end
end
```

**Decision.** The [compiler](../src/adamas_v2/native/scheduler/await_elision.cr)
checks the complete captured project first, including unused declarations.
Resolve the launch and evaluate arguments in the caller. The callee's
file supplies its private names, imports and error constructors. The
declaration's arena and node identify its body, recursion stack and
entry. Two private workers named `leaf` can share a local node index.
Two imports of the same declaration share a single entry. Keep that
entry whenever any caller needs a real task.

The [serial proof](ADAMAS_SCHEDULER_SDD.md#eliding-immediate-awaits)
must cover all worker definitions. [Parallel chains](ADAMAS_SCHEDULER_SDD.md#private-awaits-in-parallel-workers)
reserve IDs and keep the child's FIFO position. [Typed chains](ADAMAS_SCHEDULER_SDD.md#private-typed-awaits)
retain the turn between completion and observation. Build the candidate
against the original captured trees and imports. Keep the checked
dispatcher if expansion exceeds a limit. Replay retains every turn.

**Reproduction.** Use the Step 69 pinned environment and run

```sh
crystal spec spec/native/adamas_scheduler_module_await_runtime_spec.cr \
  spec/native/adamas_scheduler_typed_observation_spec.cr \
  spec/native/adamas_scheduler_module_async_spec.cr
crystal spec spec/native/adamas_scheduler_linux_spec.cr
```

- The [serial client](../spec/native/fixtures/hosted_scheduler/module_await/combined.c)
  distinguishes the two private leaves and checks overflow in the unused
  argument. The [Linux IR checks](../spec/native/adamas_scheduler_linux_spec.cr)
  find zero native launches and joins, four checked additions and one
  checked multiplication. Replay retains all five launch and join sites.
  In the parallel variant, saving one private leaf's handle keeps its
  entry while the other leaf is inlined.
- [Split the existing applications](../spec/support/module_awaits.cr)
  at declaration boundaries. In Linux AArch64 release, the imported
  channel application went from four launch sites to two. The fallible
  application went from three to one and kept both error observations.
  Both generated the same `ad_step` IR as their single-file versions.
  Using the Step 70 CLI procedure, the two layouts produced byte-identical
  headers and native objects in all 12 pairs across Darwin ARM64, Linux
  AArch64 and Linux x86-64, debug and release. Linux evidence covers
  object generation and verification.
- [Darwin clients](../spec/native/adamas_scheduler_module_await_runtime_spec.cr)
  compare native execution with replay and check heap counters in both
  modes. The [cancellation test](../spec/native/adamas_scheduler_typed_observation_spec.cr)
  stops the parent after two, three or four yields. For both `try await`
  and `match await`, only the middle case reports `INVALID` with child ID
  2. The child has failed and its parent has yet to observe the failure.
  As a negative control, set `record->observed = 1` just after writing
  `failure_width` in `ad_fail_await` in an isolated runtime copy. Both
  release clients then returned `OK` and −1 after three yields. The
  Step 72 and Step 73 binaries both reported `INVALID` and ID 2.
- In an imported diamond a saved handle and two immediate typed calls
  use one launch and three observations. With 57 additional locals the
  original frame fits exactly and all three launches remain. The 58th
  local fails before optimization. A timer, a private `await` declaration
  and a recursive leaf retained ordinary scheduling in separate controls.
- **Whole-run no alloc.** Adding `opaque()` in a dormant worker or
  an unused argument failed with `NoAllocUnproven` in the original file.
  The Linux tests remove every explicit promise for native builds and
  inject `malloc` in `ad_step` before optimization. That also triggered
  `NoAllocUnproven`. Repeating the Step 72 object check on this serial
  example, replacing `__stack_chk_guard` with `malloc` after `llc` blocked
  publication in both Linux AArch64 modes. Both clean objects passed.
- With Step 72 as control, the [descriptor decoder](../spec/native/fixtures/hosted_scheduler/module_async/main.adm)
  retained identical native and replay headers and objects in both modes
  on all three targets. The serial example's replay products also matched.
  Its Darwin ARM64 release object shrank from 11,424 to 9,144 bytes.
  These measurements cover generated code size only.

**Limits and rollback.** Step 73 required `Int32` results. Step 74 below
extends this rule and retains the depth, frame and dispatcher bounds.
Projects with synchronous helpers, a shadowed
`await`, descriptor I/O, timers or multiplexed listeners retain ordinary
scheduling. Separate compilation and multi-file profile maps remain open.
Repeat these checks after changes to capture, binding, lowering, runtime
or toolchain. To disable cross-file elision, restore the module exclusion
in `SchedulerProgram#lower` and keep Step 72 worker imports.

## Awaiting struct results across modules

**Step 74 · 2026-12-30.** At `863937a875` both immediate await proofs
required an `Int32` result. A direct call returning a concrete struct
still launched a task even when the entire chain was private. The
[four-file example](../spec/native/fixtures/hosted_scheduler/module_record_await/main.adm)
starts a sibling, then awaits a [worker](../spec/native/fixtures/hosted_scheduler/module_record_await/worker.adm)
that converts a `Reading` into a `Summary` with `try await leaf(x)`.
The root recovers with `match await`. The sibling keeps its own task.

**Admission.** Lower the entire captured project first. Record the
identity of each checked construction and field read in its source tree.
A stored field called `receive` qualifies. A channel receive suspends
and retains its task. The [serial proof](../src/adamas_v2/native/scheduler/await_elision.cr)
can substitute a single expression with scalar parameters. For a
[private call](../src/adamas_v2/native/scheduler/typed_await.cr) keep the
child's ID, FIFO position, scope transitions and completion turn. One
declaration can have a saved handle, a direct private call and a call
inside a substituted expression. Preserve each use and its own bindings.

**Layout and observation.** Reserve all result words before the child's
scratch. Snapshot them together on completion. For a fallible worker,
reserve one tag plus the larger payload and leave the private ID in the
tag until observation. Pass both widths to `ad_observe_join`, which
clears the unused words. Infallible calls resume directly. The existing
runtime, C entry point and scheduler limits are unchanged.

**Reproduction.** Run the Step 73 commands above in the pinned environment.
The [Linux checks](../spec/native/adamas_scheduler_linux_spec.cr) inspect
`ad_step` before optimization. Counts are static call sites.

| [Project](../spec/support/module_awaits.cr) | Replay launches | Native launches | Additional check |
| --- | ---: | ---: | --- |
| Two private `Box` layouts and two private leaves | 5 | 0 | Four checked additions, one checked multiplication |
| Channel controller and nested record results | 4 | 2 | Two private completions, same FIFO events and cancellation |
| One-word `Flag` with early return | 1 | 0 | No failure observation |
| One worker used in three ways | 5 | 2 | The saved call retains a regular entry |
| [Typed chain](../spec/native/fixtures/hosted_scheduler/module_record_await/types.adm) | 3 | 1 | Two observations with success/error widths 3/2 and 3/6 |

- The [Darwin ARM64 clients](../spec/native/adamas_scheduler_module_await_runtime_spec.cr)
  compare native with replay in debug and release. The [typed client](../spec/native/fixtures/hosted_scheduler/module_record_await/combined.c)
  checks all fields, three failure variants, overflow before and after
  the inner completion, sibling order and unchanged allocation and free
  counters. In a scratch build, forcing the observed success width to
  one changed the release result for 7 from 2843 to 2807 with status
  still `OK`. Both Step 73 and Step 74 returned 2843.
- [Cancel after two, three or four yields](../spec/native/adamas_scheduler_typed_observation_spec.cr)
  with a three-word success and a two-word error. For both `try await`
  and `match await`, only the middle cut reports `INVALID` and child ID 2.
- In the frame test a 60-word struct, a tag, two parameters and one
  checked sum fit exactly. At 61 and 62 words the compiler restores the
  ordinary launch and join. At 63 the original caller itself exceeds
  64 words. At 64 even the tagged signature is too large.
- **Whole-run no alloc.** An unknown call inside a constructor or in an
  unused worker failed in the declaring file. The unannotated native
  project and annotated replay project passed the IR and object checks.
  Injecting `malloc` into `ad_step` before optimization stopped publication.
  Repeating the Step 72 final-object substitution on the typed project
  also produced `NoAllocUnproven` in both Linux AArch64 modes.
- With the Step 70 CLI procedure, flatten the typed example in dependency
  order, removing only imports and export markers. Its native header and
  object matched the split version in debug and release on Darwin ARM64,
  Linux AArch64 and Linux x86-64. Replay matched Step 73 byte for byte.
  The Darwin release object grew from 23,328 to 23,928 bytes. Linux
  evidence covers compilation and object checks. No timing claim follows.

**Limits and rollback.** Only checked by-value structs without task or
channel handles qualify. Parameters remain `Int32` or `Bool`. Unproved
operations retain ordinary scheduling. Replay keeps the full graph.
Recheck on changes to binding, layout, lowering, runtime or toolchain.
Restore Step 73 result eligibility and scalar expression rules to
disable this extension without changing module interfaces.

## Explaining scheduled programs

**Step 75 · 2026-12-30.** At `fd8f9510` the product command rejected
`explain`. A developer had to inspect generated code to distinguish an
elided call from a trial discarded under frame pressure. The
[command](../src/adamas_v2/cli/compile_command.cr) now compiles one
sealed Adamas scheduler project in a private temporary directory. It
never runs the application or publishes a header, object or executable.
It removes the stage on success and on refusal. Ordinary compilation
keeps its existing product and response formats.

**Reproduction.** In the Step 69 pinned environment, use a verified
manifest for the selected target. From the repository root run

```sh
crystal build bin/adamas-v2.cr -o adamas
project=spec/native/fixtures/hosted_scheduler/module_record_await
export ADAMAS_TOOLCHAIN_MANIFEST="$ADAMAS_TEST_TOOLCHAIN_MANIFEST"
./adamas explain main.adm --project-root "$project" --mode release
./adamas explain main.adm --project-root "$project" --mode release --scheduler-replay --json
./adamas explain "$project/main.adm" --mode release --json \
  --target aarch64-unknown-linux-gnu --toolchain-manifest tools/native/linux-aarch64.json
crystal spec spec/cli/explain_spec.cr spec/native/adamas_scheduler_explain_spec.cr \
  spec/native/adamas_scheduler_memory_layout_spec.cr spec/native/adamas_scheduler_linux_spec.cr
```

The default project root is the working directory. A positional file
or `--source FILE` selects the entry. The defaults are the pinned Darwin
target and debug mode. The explicit manifest option takes precedence
over the environment. Native, replay and single-file profile builds
have different runtime layouts. Select exactly the desired variant.
`--output-dir` is refused. Exit codes are 0 for an explanation, 1 for
a diagnostic and 2 for incorrect usage. With `--json`, a successful
v1 response has status `explained`. A refusal uses the compiler's
diagnostic envelope and carries no partial proof.

**Interpreting awaits.** Each row comes from a prefix `await` in the
[selected lowering](../src/adamas_v2/native/scheduler/explanation.cr),
including operands of `try` and `match`. Locations use the captured source,
one-based lines and byte columns, and zero-based half-open byte ranges.
JSON paths are canonical. Text uses the captured project root. A direct
call includes the worker declaration so two private functions called
`leaf` remain distinct. Count `instances` as static copies of one
site and decision in that lowering. Runtime hit counts require profiling.

| Decision | What happened |
| --- | --- |
| `serial` | The entire invocation passed the serial proof. The worker expression replaces its launch and join. |
| `private` | The parent runs the child in its frame and keeps the child's FIFO turn and cancellation identity. Fallible calls retain a separate observation turn. |
| `retained` | An existing handle or an ineligible immediate call uses ordinary scheduling. The reason can identify a global constraint or a rejected expansion. |
| `io` | A descriptor read can suspend without launching a worker. |

A serial trial and each private trial have separate site and frame data.
Only the chosen dispatcher supplies the report. A failed private trial
can explain only the operands it tried. In the [record example](../spec/native/fixtures/hosted_scheduler/module_record_await/main.adm),
native release reports two private calls and four retained waits on
`side`. The two result/error widths are 3/6 and 3/2 words. Replay keeps
all six waits. The [serial example](../spec/native/fixtures/hosted_scheduler/module_await/main.adm)
has five locations and six substituted instances, including the two
copies of the left worker's inner await.

**Memory.** A [separate translation unit](../src/adamas_v2/native/scheduler/memory_layout.cr)
includes the exact generated C under the same target flags. Read its
`sizeof` constants only if the LLVM triple and data layout match the
program. This also works for cross-compilation. Task slots and the
shared channel and read-buffer pool are already inside `ad_run`.
Frame words are compiler-assigned four-byte locals within a task.
Capture the maximum before lexical reuse, excluding discarded trials
and unused helper validation. These sizes describe fixed storage.
[Dynamic payload bounds](#live-byte-buffer-budgets) appear alongside them.
Live task counts, total stack use, process RSS and elapsed time remain
outside the report.

With [static storage](#static-scheduler-storage) on Darwin ARM64 release,
the record example uses 1,384 bytes for `ad_run`, including four task
slots of 304 bytes and a four-byte pool. The largest assigned frame uses
22 of 22 words. Separately, the
[profiled meter](../spec/native/fixtures/hosted_scheduler/profile.adm)
reports 528 bytes, matching the C client's `metrics.run_bytes`.
The [frame test](../spec/native/adamas_scheduler_explain_spec.cr) fits
a 60-word result in 64 words. At 61 the attempted allocation needs
65 words. The retained dispatcher peaks at 63.

**Allocation boundary.** The proof covers a scheduled invocation.
It does not cover compiler allocations, the caller or the kernel.
The ordinary source checks must accept the whole invocation. The
backend checks host effects on pre-optimization IR, then checks the
final Mach-O or ELF object. `ir_kernel_helpers` lists verified IR
transitions, independent of runtime counts. Both backend checks must
complete before `proved` is available. An unannotated Darwin program
can return `not_requested`. Linux requires the contract. An opaque
callee, a forbidden IR call or an unexpected object import refuses
the report, even if an earlier stage succeeded.

**Regression controls.** Use `module_await`, `module_record_await` and
`module_async` in both modes with native scheduling and replay. On
Darwin ARM64 and Linux AArch64 and x86-64 all 36 ordinary object/header
pairs matched Step 74 byte for byte. For the 24 Linux combinations
a test-only manifested `llc` wrapper copied the private object before
cleanup. Each copy matched ordinary compilation for the same inputs.

The [Linux tests](../spec/native/adamas_scheduler_linux_spec.cr) inject a
forbidden call into `ad_step` before optimization and corrupt the ELF
machine field after code generation. Both paths refuse an explanation.
In separate scratch builds, replacing the final AArch64 object’s guard
import with `malloc` or dropping the successful IR or object check
from the report also produced `NoAllocUnproven`. These tests cover
the compiler's proof handling and object checks, without running
Linux applications.

**Rollback.** Recheck after changes to source capture, lowering, the
scheduler ABI, toolchain flags or proof gates. Revert Step 75 as one
change. No scheduler ABI or user-source migration is required.

## Comparing scheduled builds

**Step 76 · 2026-12-30.** At `0aacafe4`, `explain --diff` exited 2.
Comparing two copies of the [single report](#explaining-scheduled-programs)
by line number can mistake a moved await for a missed optimization.
The command compares two successful private compilations without
running either program. Use the Step 75 setup and rebuild the CLI.

```sh
project=spec/native/fixtures/hosted_scheduler/module_record_await
./adamas explain --diff "$project/main.adm" --scheduler-replay --mode release
./adamas explain --diff before/main.adm after/main.adm --json
./adamas explain --diff spec/native/fixtures/hosted_scheduler/profile.adm --scheduler-profile
crystal spec spec/cli/explain_diff_spec.cr spec/cli/explain_spec.cr \
  spec/cli/compile_command_spec.cr spec/native/adamas_scheduler_explain_spec.cr \
  spec/native/adamas_scheduler_memory_layout_spec.cr
```

Two files under one project root share the target, mode, manifest and
scheduler flags. With one file, explicitly select replay or profile to
compare it against native scheduling. Profile retains its single-file
restriction. Use two positional paths for versions. The single-file
form also accepts `--source FILE`.

**Reading the comparison.** Text shows the changed sites and both
reasons. A JSON v1 comparison has status `compared`. Each of `before`
and `after` contains a full v1 explanation and its canonical entry path
in `source`. Each element of `awaits.sites` has a status and two arrays
of zero-based row indices into `before.awaits` and `after.awaits`. An
empty side means an addition or removal. This preserves multiple
decisions and counts of static copies at one span.

The [matcher](../src/adamas_v2/cli/explain_diff.cr) identifies the entry
by role and imports by path relative to the entry directory. Moving an
entry relative to a shared dependency can therefore produce an addition
and a removal for that dependency. Match on the enclosing callable name
and the SHA-256 digest of the captured await expression bytes.
Rewriting the expression or renaming the caller can produce a removal
and an addition. Compare the resolved declaration module, callee or
handle, decision, reason, copy count, result and error shapes.
Coordinates alone never count as a change.

Repeated expressions require unchanged enclosing source and matching
relative offsets. If several matches are possible, report one
`ambiguous` group with all affected rows and set `complete` to false.
Within that group, `group_changed` compares the facts with multiplicity,
ignoring order. Two identical waits becoming three is a confirmed change
even if individual occurrences cannot be paired. This field is null for
unambiguous sites.

The top-level `changed` is true for any confirmed difference in await
facts, memory sizes or proof coverage. With no difference it is false for
a complete comparison and null when matching is incomplete. Entry names,
variant labels and frame peak locations remain visible as context.

**Storage and proof.** Numeric values in `memory_delta` are after minus
before. Task slots and the pool are already inside `ad_run`. A frame
word is four bytes. [Buffer payloads](#live-byte-buffer-budgets) add
separate peak and total deltas, allocation site and transfer counts.
`heap_delta.status` is `comparable` for two known bounds, `unknown`
for an unresolved peak or `unavailable` for an older baseline without
heap facts. The latter two cases return null peak deltas and mark the
comparison incomplete. An absolute budget always uses the fresh candidate.
No heap budget is inferred from a saved report.

`no_alloc_delta` compares the contract, source unit count and verified
IR helper sets. Compare helpers only when both builds proved the
contract. Otherwise `helpers_comparable` is false and both helper deltas
are empty. Removing the promise on Darwin can change `proved` to
`not_requested`. The source, IR and object flags in each report
distinguish the two states. A failed proof refuses the comparison.

The [CLI](../src/adamas_v2/cli/compile_command.cr) checks the captured
root, unit paths, digests and import resolutions when comparing the
same live entry. Drift yields `SourceChanged`. To compare with an older
build, use a [saved baseline](#saving-scheduler-baselines). Ordinary
explanation JSON lacks site identities. Exit 0 means both explanations
succeeded. Exit 1 identifies the first failing `side` as `before` or
`after` and preserves the diagnostic without any partial report.
Invalid arguments exit 2 before compilation.

**Regression controls.** The [comparison tests](../spec/cli/explain_diff_spec.cr)
and [drift and split-row probes](../spec/cli/compile_command_spec.cr)
cover the CLI boundary. In debug and release, all 36 sides of 18
native-to-replay comparisons matched Step 75 JSON reports on Darwin
ARM64, Linux AArch64 and Linux x86-64. Linux checks used cross-compiled
objects. Each fixture gave the same deltas across targets. This table
predates [static storage](#static-scheduler-storage).

| Fixture | Changed await sites | Δ ad_run bytes | Δ peak words |
| --- | ---: | ---: | ---: |
| [Serial](../spec/native/fixtures/hosted_scheduler/module_await/main.adm) | 5 | +16 | +2 |
| [Typed records](../spec/native/fixtures/hosted_scheduler/module_record_await/main.adm) | 2 | −48 | +1 |
| [I/O](../spec/native/fixtures/hosted_scheduler/module_async/main.adm) | 0 | −24 | 0 |

The record case preserves four handle waits and both error observation
turns. In a scratch AArch64 test, changing an imported file between
captures refused the comparison. Replacing a guard import with `malloc`
in either final ELF object produced `NoAllocUnproven` for that side.
Recheck after changes to capture, site identity, layout or proof gates.
Revert Step 76 as one CLI change. The scheduler ABI is unchanged.

## Checking scheduled builds in CI

**Step 77 · 2026-12-30.** At `9d35baf1`, a successful comparison
exited 0 even when every optimized await became a task. Keep that
contract for ordinary comparisons. Opt into a separate CI decision with
`explain --check`. Use live sources and the same toolchain for both builds.

```sh
project=spec/native/fixtures/hosted_scheduler/module_record_await
./adamas explain --check "$project/main.adm" --mode release \
  --max-run-bytes 1384 --max-frame-words 22 --min-elided-awaits 2 --require-no-alloc
./adamas explain --check before/main.adm after/main.adm --json
./adamas explain --check --diff "$project/main.adm" --scheduler-replay --json
```

One file requires at least one explicit rule. Two positional files imply
a comparison. Adding `--diff` with one file compares native scheduling to
the selected replay or profile variant. Explicit rules always apply to
the candidate. Checked comparisons also protect the baseline automatically.

| Rule | Candidate value | Failure code |
| --- | --- | --- |
| `--max-run-bytes` | Complete `ad_run` layout, including task slots and pool | `MemoryLimitExceeded` |
| `--max-heap-bytes` | Peak live `ByteBuffer` payload | `MemoryLimitExceeded` or `HeapPeakUnknown` |
| `--max-total-bytes` | `ad_run` plus peak live payload | `MemoryLimitExceeded` or `HeapPeakUnknown` |
| `--max-task-bytes` | Size of one task slot | `MemoryLimitExceeded` |
| `--max-pool-bytes` | Shared pool inside `ad_run` | `MemoryLimitExceeded` |
| `--max-frame-words` | Largest assigned frame in four-byte words | `MemoryLimitExceeded` |
| `--min-elided-awaits` | Distinct source spans where every copy was elided | `TooFewElidedAwaits` |
| `--require-no-alloc` | Successful source, LLVM IR and final object checks | `NoAllocRequired` or `NoAllocLost` |

Limits are inclusive decimal integers. The heap and total rules accept
values up to 9,223,372,036,854,775,807. Other numeric rules accept up to
2,147,483,647. Zero is a real memory cap. The minimum site count must be
positive. Reject missing, duplicate or malformed rules before either
compilation. These checks do not measure RSS, allocation traffic or speed.

**Baseline guarantees.** Reuse [the comparison's site matching](#comparing-scheduled-builds).
For each span with a serial or private elision, require at least the
previous number of serial copies and total elided copies, with no
increase in retained copies at that span. This catches a serial call
becoming private, split decisions and a lost optimization offset by a
new one elsewhere. A mixed span still gets this protection even though
it contributes zero to the absolute minimum. An added handle wait or
I/O site costs no existing elision by itself.

* `AwaitElisionRegressed` identifies a weakened decision or copy count.
* `AwaitSiteUnmatched` covers a removed or rewritten protected call or
  a change of callee or declaring module. Review intentional edits before
  changing the baseline.
* `AwaitSiteAmbiguous` blocks an unprovable pairing even when the group
  has the same multiset of decisions. Ambiguity involving only previously
  unoptimized calls stays visible in the comparison.
* `NoAllocLost` covers `proved` becoming `not_requested`. Two unchecked
  builds can pass preservation alone. Require proof explicitly to
  prevent that. If a requested proof fails, compilation refuses the build.

**CI output.** The [checker](../src/adamas_v2/cli/explain_check.cr)
consumes the same typed explanations and captured sources as the normal
CLI. It never executes the program. A [saved baseline](#saving-scheduler-baselines)
can supply historical observations for the comparison. Exit 0
prints `PASS`, exit 3 prints `FAIL` with all violations. With `--json`,
schema version 1 has status `passed` or `failed`, policy settings,
`elided_awaits`, `violations` and the ordinary `explained` or `compared`
payload in `report`. Each violation has a code and message. Numeric
violations include `field`, `actual` and `limit`. Await violations carry a
zero-based `site` index into `report.awaits.sites`. Compiler refusals
(exit 1, including source drift or an unproved contract) and usage errors
(exit 2) retain their original diagnostics without a partial CI verdict.

**Regression controls.** Run the [product CLI tests](../spec/cli/explain_check_spec.cr)
and [split-row and argument tests](../spec/cli/compile_command_spec.cr)
with the pinned compiler and manifest.

```sh
crystal spec spec/cli/compile_command_spec.cr spec/cli/explain{,_check,_diff}_spec.cr \
  spec/native/adamas_scheduler_{explain,memory_layout}_spec.cr
```

Moving `yield_now()` between two workers kept one elided await on each
side. The minimum of one passed while the loss at `await first(1)`
failed. The serial fixture's six static copies counted as five sites.
For the record example above, replay shrank `ad_run` by 48 bytes but
increased the frame from 22 to 23 words and retained both private calls.
The four existing handle waits produced no violations.

In debug and release on Darwin ARM64 and Linux AArch64 and x86-64
(cross-compiled objects for Linux), 18 single builds passed at their
measured limits. For the same 18 native-to-replay comparisons, the
embedded reports matched Step 76. Each serial case reported five losses,
each record case two and each I/O case zero. In disposable AArch64 ELF
builds, changing an import to `malloc` on either side returned
`NoAllocUnproven` for that side. Editing an imported source between
captures returned `SourceChanged`. Both refused a policy verdict.

Recheck after changing capture, identity, compiler decisions, layout
or proof gates. Revert Step 77 as one CLI change. It changes neither
scheduler code generation nor runtime execution.

## Saving scheduler baselines

**Step 78 · 2026-12-30.** At `d09b3a0a`, checking a previous build
required its entire source tree. Ordinary explanation JSON omits the
expression and enclosing-body identity needed to match protected sites.
Keep a separate, versioned reference in the repository.

```sh
project=spec/native/fixtures/hosted_scheduler/module_record_await
./adamas explain --baseline scheduler.json main.adm --project-root "$project" --mode release
./adamas explain --diff --baseline scheduler.json main.adm --project-root "$project" --mode release
./adamas explain --check --baseline scheduler.json main.adm --project-root "$project" \
  --mode release --max-run-bytes 65536 --require-no-alloc --json
```

**Workflow.** Resolve the baseline path from the working directory
and the entry source from `--project-root`. Use exactly one current
source. The target triple, mode, native/profile/replay selection,
project-relative entry path and entry name must match. The checkout
itself can move. A saved replay or profile comparison compiles that
variant directly. The usual single-file profile restriction applies.

Save a trusted build once. Commit the generated file and review changes
to it with the same care as CI rules. The [writer](../src/adamas_v2/cli/explain_baseline.cr)
validates its own output, closes a private temporary file beside the
destination and creates a hard link at the requested path. The directory
must exist and support hard links. A local new file retains the temporary
file's private permissions. Git checkouts use ordinary tracked file
permissions. Existing paths, including symlinks, block publication.
For an intentional refresh, save under a new name, review the comparison
against the old file and replace it through version control. Rolling
back the tracked file restores the previous reference.

**Format and trust.** The `adamas.scheduler.baseline` v1 JSON contains
a relative `source`, a portable explanation in `report` and one identity
per distinct await location, in first-row order. Store the enclosing
callable's name, the relative byte offset and SHA-256 digests of the
expression and enclosing body. Use the unit digest when there is no
enclosing callable. Derive row groups from locations on both sides.
This keeps split decisions and detects edits to repeated calls without
saving code, absolute checkout paths, timestamps or compiler sessions.
Names, types, line numbers and relative paths remain visible.

The final `sha256` covers compact JSON of the preceding fields in writer
order. Keep the generated formatting. The reader accepts LF or CRLF
and requires a regular file of at most 16 MiB. It checks the kind,
version, layout, decisions, identities and canonical round trip,
rejecting duplicate keys, inconsistent proof fields and checksum drift.
The checksum detects accidental changes. Anyone who can replace the
baseline can regenerate it. Git review establishes which build to trust.
Compiler versions and toolchain paths can change between measurements.

**CI behavior.** Both `--diff` and `--check` only read the saved file.
They compile the current sources once. A historical report supplies
only the left side of the [comparison](#comparing-scheduled-builds).
The candidate must pass its own compilation and any requested source,
LLVM IR and final object checks. Without extra rules, `--check` protects
existing elisions and a proved contract under the [live CI rules](#checking-scheduled-builds-in-ci).
Memory deltas remain informational until an explicit limit applies.
Use `--require-no-alloc` to require proof even for an unchecked baseline.

* Saving with `--json` returns `baseline_saved`, `path` and `sha256`.
  Comparisons show project-relative paths and `baseline_sha256` in
  `before`. The live `after` retains its canonical paths. Checks wrap
  that comparison in `report`. Exit 0 means success and 3 means a failed rule.
* Exit 1 refuses a missing or unreadable file (`BaselineUnavailable`),
  malformed data (`InvalidBaseline`) or incompatible build
  (`BaselineMismatch`) on side `before`. A candidate compiler refusal
  identifies `after`. Neither yields a partial comparison or verdict.
  Saving can also return `OutputExists` or `BaselineWriteFailed`.
* Exit 2 rejects invalid combinations before compiling, including two
  sources with `--baseline` or policy flags without `--check`.

**Regression controls.** Run the [baseline tests](../spec/cli/explain_baseline_spec.cr)
and [callback probes](../spec/cli/compile_command_spec.cr) with the
pinned compiler and manifest.

```sh
crystal spec spec/cli/compile_command_spec.cr spec/cli/explain{,_baseline,_check,_diff}_spec.cr \
  spec/native/adamas_scheduler_{explain,memory_layout}_spec.cr
```

The relocation test saves a reference, deletes the temporary original
and checks the surviving candidate. Moving `yield_now()`
between calls preserves the total elision count while losing one
protected site. Editing repeated awaits fails even with identical
decision counts. The memory test uses one unchanged build at its exact
size and one byte below it. Removing `no alloc` can shrink the layout,
so the old size alone cannot establish a limit violation.

Across Darwin ARM64 and cross-compiled Linux AArch64 and x86-64, debug
and release, 18 comparisons agreed with live Step 77 decisions, copy
counts, memory and proof deltas and violation codes. Adding a suspension
lost five serial sites or two private sites depending on the fixture.
Shifting the I/O example preserved its guarantees. In disposable Linux
AArch64 objects, an injected `malloc` import produced `NoAllocUnproven`
on both save and check, leaving the reference untouched. Two concurrent
writers produced one complete file and one refusal. On each target,
release headers and objects for the record fixture matched Step 77
byte for byte in native and replay modes. In Darwin ARM64 debug builds,
all 61 scheduler examples saved and checked against themselves. Of
these, 46 proved `no alloc` and 15 did not request it.

Recheck when the explanation schema, matcher, layout or proof gates
change. Version any incompatible encoding or site semantics. Revert
Step 78 as one CLI change to return to two live sources. Generated
programs and runtime scheduling are unchanged.

## Suggestions for retained awaits

**Step 79 · 2026-12-30.** At `a55247b7`, the CLI refused `--suggest`
with exit 2. A retained await has a reason, but counting launches alone
cannot predict the size of the resulting scheduler. For example, the
[record fixture](../spec/native/fixtures/hosted_scheduler/module_record_await/main.adm)
elides two calls in native mode and still needs 48 more bytes than replay.

```sh
project=spec/native/fixtures/hosted_scheduler/module_record_await
./adamas explain --suggest main.adm --project-root "$project" --mode release
./adamas explain --suggest main.adm --project-root "$project" --mode release --scheduler-replay --json
```

For owned buffers see [peak memory suggestions](#reducing-the-live-buffer-peak).

**Advice and evidence.** Pass one live source and the usual build
options. The [CLI](../src/adamas_v2/cli/explain_suggest.cr) compiles
privately. It never runs the program or edits its source. Exit 0 gives
advice, including an empty list when everything eligible was elided.
Exit 2 rejects combinations with `--diff`, `--check`, `--baseline`,
policy flags or a second source before compilation.

Normal target and variant admission still applies. For example, an
unchecked entry can receive `NoAllocRequired` in a native Darwin build.
[Linux](../src/adamas_v2/native/native_slice.cr) requires a closed
`no alloc` scheduler and [replay and profile](../src/adamas_v2/native/scheduler/program.cr)
require a named `no alloc` export. Use the compiler diagnostic when the
requested variant itself cannot be built.

JSON v1 has `status: "suggested"` and embeds the unchanged
[explanation](#explaining-scheduled-programs) under `report`.
Each `suggestions[].row` indexes one retained entry in `report.awaits`
from zero. A source position can have several lowering decisions.
Keep the row index, declaration, static copy count and separate error
observation flag. Elided calls and direct I/O remain visible only in the
report. In particular, `await socket.read_into(buffer)` does not spawn a
child.

The [lowering](../src/adamas_v2/native/scheduler/explanation.cr)
records the actual gate, independently of the historical v1 reason.
The primary `code`, `reason`, `recommendation` and optional
`blocker_location` identify what to inspect. `additional_blockers`
holds other observed gates. A nested operation may point into an
imported worker. Trial evidence follows the operand and its source
arena across successful sibling rebuilds. A gate can prevent a later
trial from running, so this list cannot promise that removing one
blocker will enable an optimization.

| Gate | What to check |
| --- | --- |
| `ExistingHandle`, `IndirectOperand` | Check launch order, overlap and cancellation before considering a direct call. |
| `ParallelEntry` | Check independent launches. Private scalar substitution in a parallel project requires an enclosing worker. |
| `Replay`, `NoAllocRequired` | Preserve trace tests and prove the whole invocation before expecting native elision. |
| `SynchronousHelpers`, `ShadowedAwait` | Check project-wide helpers and the binding of contextual `await`. |
| `DescriptorIO`, `Timer`, `EventListener` | Keep readiness, timeouts and event ordering observable. |
| `WorkerBody`, `TypedOperation`, `TypedArguments`, `TypedResult` | Inspect the rejected expression or signature. Preserve effects and the complete error domain. |
| `FrameLimit`, `CaseLimit`, `DispatcherGrowth`, `MaterializedWorker` | Inspect live words, duplicated code and independent calls before expanding a worker. |
| `ExpansionDepth`, `LaunchLimit`, `ScopeLimit`, `RecursiveChain` | Keep explicit boundaries where the compiler cannot bound expansion. |
| `UnprovedChain` | No more specific witness survived. Check for independent work or suspension. |

**Memory interpretation.** The [task array](../src/adamas_v2/native/scheduler/types.h)
stays fixed when its capacity and layout are unchanged.
`memory.fixed_task_array_savings_bytes` is zero under that assumption.
A successful [ad_spawn](../src/adamas_v2/native/scheduler/runtime.c)
copies `AD_LOCALS` 32-bit words. `memory.frame_copy_bytes_per_launch`
uses four bytes per physical frame word, e.g. 23 × 4 = 92 for the
record example in replay. Only direct worker rows carry a conditional
`avoidable_copy_bytes_per_launch`. Handles and indirect operands report
`null`. Static instances cannot predict dynamic launch counts. Avoiding
that copy measures neither peak residency nor the net memory traffic of
the replacement. An optimized child can still reserve a cancellation ID.
`memory.run_bytes_saved` is always `null` for uncompiled source edits.
Use [a live comparison](#comparing-scheduled-builds) to check a rewrite.

**Comparing replay with native.** Native and profile requests compile once and
return `comparison: null`. With `--scheduler-replay`, also compile the
native variant for the same entry, target and mode. Require matching
captured units, content digests and import edges, and both whole-program
`no alloc` proofs through the final object. `comparison.status` is then
`measured`, with the native v1 report under `comparison.native`.
Each suggestion's `native_rows` lists matching native row indices,
decisions and any remaining blockers by exact source span. A missing
match provides no evidence of elision.

`comparison.run_bytes_saved`, `task_array_bytes_saved` and `frame_words_saved`
subtract native from replay. The array term compares `task_capacity × task_bytes`
on each side. It is part of the run delta. Negative savings mean growth.
These differences cover the layout and assigned words for the entire build,
including replay bookkeeping. They cannot be attributed to one site.
A smaller frame can coexist with a larger `ad_run`.

A primary refusal or drift between source captures returns exit 1
without suggestions. Drift reports `SourceChanged` on side `after`.
If only the optional native compilation is refused or either proof is
absent, the primary report survives with `comparison.status` set to
`unavailable` and a code. No secondary report or deltas are published,
and `native_rows` stays null. Eligibility, FIFO, cancellation and
typed observation rules are unchanged.

**Regression controls.** Run the [CLI examples](../spec/cli/explain_suggest_spec.cr),
[capture and refusal probes](../spec/cli/compile_command_spec.cr) and
[lowering controls](../spec/native/adamas_scheduler_explain_spec.cr)
with the pinned compiler and toolchain manifest.

```sh
crystal spec spec/cli/compile_command_spec.cr spec/cli/explain{,_baseline,_check,_diff,_suggest}_spec.cr \
  spec/native/adamas_scheduler_{explain,memory_layout}_spec.cr
crystal spec spec/native/adamas_scheduler_{await_elision,module_await_runtime,typed_observation,profile}_spec.cr
```

A `yield_now()` added to the imported leaf must identify that leaf for
both typed callers. A sibling that can still be optimized must preserve
both the typed and serial reasons for the blocked worker. A timer shared
by replay and native should print once. The frame test accepts an
expanded 64-word frame and reports `FrameLimit` for 65 words. Changing
an import between builds must reject the comparison even when the
new source fails to parse. A disposable object with an injected
`malloc` import must refuse the primary proof or withhold all secondary
measurements, depending on which compilation produced it.

**Measured against Step 78 before static storage.** All 18 debug and release comparisons on
Darwin ARM64 and cross-compiled Linux AArch64 and x86-64 agreed with
the earlier live `--diff` reports and the following signed savings.

| Program | Native decisions of interest | `ad_run` bytes saved | Largest frame words saved |
| --- | --- | ---: | ---: |
| `module_await` | Five serial sites | 16 | 2 |
| `module_record_await` | Two private sites, four handle waits | −48 | 1 |
| `module_async` | One handle wait, no elision | −24 | 0 |

The last row shows that the variant alone can change layout. On Darwin
ARM64, all 61 debug reports matched the previous saved v1 reports after
path normalization. Regenerating 22 baseline files, including every
example with await rows, produced identical bytes. For the three programs
above, all 36 pairs of headers and objects matched Step 78 byte for byte
across the three targets, two build modes and native and replay variants.

Recheck these conclusions when task layout, spawn copying, proof gates,
eligibility or source identity changes. Revert Step 79 as one change to
remove live suggestions and retain the v1 explanation and baseline tools.

## Static scheduler storage

**Step 80 · 2026-12-30.** At `e1a3e099`, even a serial export reserved 64 task
records with two 64-word arrays each, 64 channels and a 4,096-word pool.
Size the private run of a closed `no alloc` invocation from its selected
dispatcher. Keep language limits, ABI, FIFO, cancellation, observation turns
and the source, LLVM and final-object proof unchanged. A smaller buffer that
introduces an earlier limit error, drops a held ID or truncates a payload
invalidates the bound. Restore the old storage constants on unproved paths.

**Bound.** The [lowering pass](../src/adamas_v2/native/scheduler/run_storage.cr)
records actual creations in the selected dispatcher. Count the root, each
spawn, continuation and reserved private ID, including implicit scopes.
An inline block contributes to its enclosing body. Expand each named
worker edge once per occurrence, counting both sides of a branch. Ignore
slot recycling for this bound. A loop includes its condition and handlers.
Repeated resource creation restores that resource's limit. A repeated
launch, reachable cycle or more than 64 activations restores all cumulative
limits because the descendants may repeat too. Unused helper validation
and discarded elision trials cannot contribute storage.

Track scopes independently of tasks. Charge each channel its width times
its literal capacity, or 64 elements for a dynamic capacity. Add one word
per four bytes of read storage, rounding each buffer up. Use the entry
descriptor count and check all 64 transfer bits. The shared task width
covers assigned locals, packed and parked payloads, continuation tags
and the 40-word multiplex scratch area when needed. C11 arrays have at
least one element. A zero-demand pool therefore occupies four bytes.
Open programs and standalone runtime builds retain the original maxima.

**Target and contract.** Emit private [C capacities](../src/adamas_v2/native/scheduler/types.h)
before compiling the runtime. The [target layout probe](../src/adamas_v2/native/scheduler/memory_layout.cr)
reads `sizeof(ad_run)` from the same generated source, including padding.
The 65,536-byte ceiling remains in force. This computes a static reservation.
It does not estimate peak live tasks, total stack, RSS or throughput.

| Release example | Previous native bytes | Current native bytes | Current replay bytes | Replay minus native, task array only |
| --- | ---: | ---: | ---: | ---: |
| [Serial](../spec/native/fixtures/hosted_scheduler/module_await/main.adm) | 60,736 | 296 | 1,512 | 1,120 |
| [Typed records](../spec/native/fixtures/hosted_scheduler/module_record_await/main.adm) | 61,312 | 1,384 | 1,424 | 32 |
| [Descriptor I/O](../spec/native/fixtures/hosted_scheduler/module_async/main.adm) | 62,320 | 4,968 | 4,944 | 0 |

All 18 debug and release variant comparisons agreed on Darwin ARM64
and cross-compiled Linux AArch64 and x86-64. The 36 exported headers
matched `e1a3e099` byte for byte. Objects changed. In 61 Darwin debug
examples the normalized v1 reports agreed with the Step 78 baselines
outside the five physical layout fields. All 46 proved examples shrank.
The 15 without an allocation contract kept their sizes. In a Darwin
release replay of [packet decoding](../spec/native/fixtures/hosted_scheduler/module_reports/main.adm),
all eight partitions of four bytes, with valid or invalid final byte
and observed or unobserved errors, matched the old status, cleanup,
event bitmaps, value on success and full task, PC and time sequence.

**Checks.** With the pinned toolchain and native test manifest run

```sh
crystal spec spec/native/adamas_scheduler_storage_spec.cr spec/native/adamas_scheduler_explain_spec.cr
crystal spec spec/cli/explain_suggest_spec.cr spec/cli/explain_check_spec.cr
```

The [storage cases](../spec/native/adamas_scheduler_storage_spec.cr)
exercise repeated worker edges, a launch in a loop condition, literal
and dynamic channels, a five-byte buffer, a 64-word unused payload and
the original limit on the 64th unscoped launch. The record example passes the [CI check](#checking-scheduled-builds-in-ci)
at 1,384 bytes and exits 3 at 1,383, also with a Step 79 baseline.
A changed import invalidates the pair. A forbidden final ELF import
still refuses the primary proof or withholds the optional comparison.

Recheck bounds and traces when adding a creation site, loop form, packed
payload, implicit scope, descriptor or await transformation. Revert Step 80
as a unit to restore the original physical layout and suggestion fields.

## Experimental Adamas task frontier

The opt-in `.adm` scheduler has a separate execution track from the
Crystal bootstrap. Its baseline at `abf811a4` retained every task identity
for a whole invocation. A root exhausted the table after 63 sequential
spawn/join pairs. Cancelling a parent could leave a blocked child alive.

1. **Structured lifetime and bounded reuse (verified for the cases below).**
   [Lexical scopes](ADAMAS_SCHEDULER_SDD.md#structured-task-scopes)
   wait for descendants on fallthrough and cancel them on early exit.
   Cleanup precedes task, channel and FIFO reuse. The
   [scope suite](../spec/native/adamas_scheduler_scope_spec.cr) exercises
   1,024 sequential scopes in one invocation, LIMIT within one full scope,
   repeat joins, handle escape guards, a blocked grandchild, a surviving
   sibling, interleaved FIFOs and a recycled child below its parent in
   slot order. The 64 task slots include the root.
   [Reproduce the checks](ADAMAS_SCHEDULER_SDD.md#reproduction) on Darwin
   arm64 and with the [Linux driver](../tools/native/test_linux_scheduler.sh).
   The five Linux clients passed in debug and release under QEMU on
   x86-64 and AArch64. Darwin used a local manifest matching the installed
   linker. The [whole-run no alloc checks](ADAMAS_SCHEDULER_CHANNELS_SDD.md#scope-of-no-alloc)
   still cover the generated IR and optimized object. The heap probes
   observed no allocator calls on the measured paths. A missing stack
   check or unknown effect blocks publication.
2. **Typed worker results (verified for the cases below).** At
   `0a1d8d5d` the scheduler excluded `fails`. The
   [typed join suite](../spec/native/adamas_scheduler_failure_spec.cr)
   now compares a direct call with `spawn` and `match job.join` in debug
   and release. Success, a unit error and a payload error agree.
   [Typed workers](ADAMAS_SCHEDULER_SDD.md#typed-worker-failures) can
   forward compatible error sets via `try job.join`, including an exit
   with a blocked sibling. Repeated and simultaneous joiners see the same
   error. An unobserved completed error reports INVALID before its slot
   disappears. Cancellation, overflow and descriptor cleanup retain
   their own run-wide semantics. The C result ABI is unchanged.
   The Linux driver cases `typed_join`, `typed_pipe` and `heap_probe`
   passed in both modes under QEMU on x86-64 and AArch64. The pipe client
   reads through EOF after a worker fails. Both the Darwin and Linux
   [allocation probes](ADAMAS_SCHEDULER_CHANNELS_SDD.md#scope-of-no-alloc)
   exercised nested success and error propagation with slot reuse and
   observed no allocator calls in the measured intervals. On Darwin the
   local manifest changed only the installed linker's hash. The IR and
   object gates still apply. Timed fallible joins, anonymous
   failure declarations and public C error payloads remain outside this step.
3. **First successful result (verified for the cases below).** At
   `cc46e245` the scheduler rejected `Task.first_success`. The
   [operation](ADAMAS_SCHEDULER_SDD.md#first-successful-result) accepts
   two to eight distinct direct children of one type in the current scope.
   The dispatcher orders successful completions, including prior results.
   A declared failure leaves pending tasks eligible. If all fail, the
   first argument supplies the original typed error via `match` or `try`.
   Cancellation reaches losing subtrees before the caller resumes. Close
   failures and external cancellation retain their run-wide statuses.
   The [race suite](../spec/native/adamas_scheduler_first_success_spec.cr)
   covers nested races, both completion orders, a surviving sibling,
   descendants of completed tasks and descriptor reuse after a failed
   close. Two real pipe readers exercise EOF, a zero byte and a permanently
   waiting loser. Cancellation cannot restore a consumed prefix.
   All 35 [Linux driver](../tools/native/test_linux_scheduler.sh) clients
   passed in debug and release under QEMU on x86-64 and AArch64.
   Darwin arm64 used a local manifest matching the installed linker.
   The [heap probes](ADAMAS_SCHEDULER_CHANNELS_SDD.md#reproduction)
   observed no allocator calls during the measured invocations with 80
   rounds of reuse. The [Linux publication tests](../spec/native/adamas_scheduler_linux_spec.cr)
   reject injected allocations in registration, winner selection and
   ticket assignment before optimization. The IR and object checks
   retain their existing admission rules.
4. **Repeatable schedules.** The [replay profile](ADAMAS_SCHEDULER_SDD.md#repeatable-schedules)
   compiles the same scheduled `no alloc` export with an empty kernel helper
   set. The [timeline client](../spec/native/fixtures/hosted_scheduler/timeline.c)
   compares native pipes with scripted readiness and checks repeated traces
   on Darwin arm64 and Linux x86-64 and AArch64 under QEMU. The
   [deadline test](../spec/native/adamas_scheduler_replay_spec.cr)
   enumerates eleven arrival times around one timeout. Other schedules
   are sampled. The IR guard rejects injected allocations before publication.
5. **Ordered task settlement.** [Task.all_settled](ADAMAS_SCHEDULER_SDD.md#ordered-task-settlement)
   collects success, typed failure and cancellation in input order. The
   [region simulation](../spec/native/fixtures/hosted_scheduler/settled.adm)
   takes 7 virtual milliseconds for concurrent requests versus 15 for serial
   waits with the same ordered results. The [tests](../spec/native/adamas_scheduler_settlement_spec.cr)
   cover dynamic indexing, scope checks, cancellation during a wait and
   repeated collection. The publication guard also checks an allocation
   inserted into the collector before optimization.
6. **Nested continuations.** At `39bd78db` the scheduler refused a task's
   `.then` block as an unknown effect. [Task.then](ADAMAS_SCHEDULER_SDD.md#nested-continuations)
   now returns a scoped task. The [nested example](../spec/native/fixtures/hosted_scheduler/continuations.adm)
   runs both service queries and another callback before the slow region
   finishes. The same value arrives after 20 virtual milliseconds with
   immediate registration, 29 with a global wait and 36 with serial joins.
   The [continuation tests](../spec/native/adamas_scheduler_continuation_spec.cr)
   check direct chains, captured values, typed propagation and skipped I/O
   on error and cancellation. Three input bytes arriving at 0 through 7 ms
   give 512 schedules. All must finish at the later of the independent
   sibling and the nested callback. The publication test rejects allocation
   in the entry step.
7. **Results in completion order.** At `d54b3b18` the scheduler rejected
   `Task.as_completed`. The [scoped cursor](ADAMAS_SCHEDULER_SDD.md#results-in-completion-order)
   returns one indexed settlement per input position. A typed failure or
   an explicit cancellation can arrive before success. The
   [channel example](../spec/native/fixtures/hosted_scheduler/completions.adm)
   requires the consumer to process the first result before the last
   task can finish. The [tests](../spec/native/adamas_scheduler_completion_spec.cr)
   cover prior completions, copies, repeated positions, unobserved failures
   and 80 rounds of slot reuse. Across 64 replay schedules, three
   milliseconds of work after the first delivery gave a finish time of
   `max(first arrival + 3 ms, last arrival)`.
   On Darwin a real pipe pair succeeded in both orders with the second
   byte written by the consumer of the first. The Darwin test manifest
   changed only the installed linker's hash. The [publication tests](../spec/native/adamas_scheduler_linux_spec.cr)
   inject allocations into registration, notification, selection and the
   two shared settlement helpers. The [heap client](../spec/native/fixtures/hosted_scheduler/completions.c)
   observed no allocation or release through the measured APIs in native
   and replay invocations. The Linux driver passed all 39 clients under
   QEMU on x86-64 and AArch64 in debug and release. The eight completion
   objects have no undefined calls. Only AArch64 imports stack guard data.
8. **Await existing tasks.** At `3ccaa6eb` a scheduled `no alloc` program
   parsed `await job` and then rejected it as an unverified call.
   [Await](ADAMAS_SCHEDULER_SDD.md#awaiting-a-task), `match await` and
   `try await` now share the untimed join path. The [tests](../spec/native/adamas_scheduler_await_spec.cr)
   check one receive across two suspensions, typed propagation in a
   continuation, multiple observers, cancellation, reuse and pipe EOF.
   In the [paired example](../spec/native/fixtures/hosted_scheduler/awaiting.adm)
   waiting before the second launch takes 10 virtual milliseconds.
   Launching both tasks first takes 7. Both calls return 94.
   For this example the object and header matched the earlier `.join`
   build byte for byte across Darwin arm64 and Linux x86-64 and AArch64,
   debug and release, native and replay. The Darwin test manifest changed
   only the installed linker's hash. The [publication tests](../spec/native/adamas_scheduler_linux_spec.cr)
   reject an injected allocation in each of the wait, observation and
   error completion helpers. The [heap client](../spec/native/fixtures/hosted_scheduler/awaiting.c)
   observed no allocation or release through the measured APIs. All 40
   Linux clients passed under QEMU on x86-64 and AArch64 in both modes.
9. **Async workers.** At `f64679f7` the parser refused `async def`.
   [Root declarations](ADAMAS_SCHEDULER_SDD.md#async-workers) now carry a
   success type and optional error domain. A direct call inside a lexical
   `scope do` starts one child immediately and returns its handle. The
   [frontend tests](../spec/frontend/adamas_async_spec.cr) cover both
   declaration shapes, a stripped prefix and ordinary uses of `async`.
   Calls without a scope, double spawning and scalar fallback fail closed.
   In the timing and regional examples, direct calls produced identical
   objects and headers to explicit `spawn` at `f64679f7` in all 24 pairs
   across Darwin arm64 and Linux x86-64 and AArch64, debug and release,
   native and replay. Darwin used a local manifest differing only in
   the installed linker's digest.
10. **Composition.** One [replay test](../spec/native/adamas_scheduler_async_spec.cr)
    races three async requests, forwards the winner through `.then`
    and `try await`, and sends a channel update. A listener consumes
    completions in order 2, 1 before `Task.all_settled` reads them in
    input order. Replay ends at 5 ms with the 30 ms loser cancelled.
    A separate test starts a descriptor read in an earlier argument.
    Propagating a later argument's error cancels the reader and closes
    its descriptor. A byte read before propagation stays consumed.
    An unobserved sibling failure still makes the run `INVALID`.
11. **Serial task elision.** At `34f1b8c1` both direct awaits in the
    [serial loop](../spec/native/fixtures/hosted_scheduler/elision.adm)
    launched and joined children. After ordinary lowering the
    [compiler](../src/adamas_v2/native/scheduler/await_elision.cr) can
    now compute both checked `Int32` expressions in the native caller.
    The [bounds](ADAMAS_SCHEDULER_SDD.md#eliding-immediate-awaits) include
    task slots, scopes, fresh loop ownership and frame space. The
    [tests](../spec/native/adamas_scheduler_await_elision_spec.cr)
    preserve unused argument errors, overflow and the 64th child limit.
    The [publication tests](../spec/native/adamas_scheduler_linux_spec.cr)
    see neither spawn nor join in the reduced dispatcher before O2.
    Injecting `malloc` into it still blocks publication. An early version
    overflowed the compiler stack on 63 workers with 42 parenthesized
    groups each. Checking the combined depth before expansion keeps this
    case on the original dispatcher. Both compilers return 42. The same
    chain without the extra groups still elides all 63 children.

    Against a build of `34f1b8c1`, only the six native serial objects
    changed in 48 pairs across Darwin arm64 and Linux x86-64 and AArch64,
    debug and release, native and replay. All headers, replay objects and
    controls (regional collector, retained loop and frame overflow on
    expansion) matched byte for byte. The Darwin release serial object
    shrank from 10,128 to 8,280 bytes using a local manifest differing
    only in the installed linker's digest. The [paired client](../spec/native/fixtures/hosted_scheduler/elision.c)
    checks the full replay trace and observed no allocation or release
    through the measured APIs. All 44 Linux clients passed under QEMU
    on both architectures in both modes. Recheck the [whole-run proof](ADAMAS_SCHEDULER_CHANNELS_SDD.md#reproduction)
    after changes to lowering, task or scope bounds, effects or tools.
12. **Private awaits in parallel workers.** Compiling the
    [channel example](../spec/native/fixtures/hosted_scheduler/parallel_await.adm)
    with `2fab468d` launched a worker and a controller, then two more
    tasks along the worker's private call chain.
    The [native dispatcher](ADAMAS_SCHEDULER_SDD.md#private-awaits-in-parallel-workers)
    now uses the worker's frame for the two checked scalar calls.
    It preserves the FIFO turns other tasks can observe. The private
    IDs remain reserved to lexical release. The [boundary tests](../spec/native/adamas_scheduler_parallel_limits_spec.cr)
    cover saturation, reuse across 96 scopes and the cancellation ID
    of a later task. The [runtime test](../spec/native/fixtures/hosted_scheduler/scope_state.c)
    covers a recycled failure frame and exhaustion of completion
    tickets during cancellation.

    [Paired runs](../spec/native/adamas_scheduler_await_elision_spec.cr)
    compare first-success races, cursor order, cancellation and overflow
    with replay. The [channel client](../spec/native/fixtures/hosted_scheduler/parallel_await.c)
    checks normal order and cancellation between the two private calls.
    Replay retains all 261 normal or 205 cancelled dispatches over four
    iterations. The [publication tests](../spec/native/adamas_scheduler_linux_spec.cr)
    keep two public launches and joins in a two-worker example and
    remove two private pairs before O2. Injecting `malloc` in the ID
    search, reservation, completion or dispatcher blocked publication
    with `NoAllocUnproven`. The native and replay counters observed no
    allocations or releases through the measured APIs. All 45 Linux
    clients passed under QEMU on x86-64 and AArch64 in both modes.

    Across 72 paired builds against `2fab468d`, all headers and all
    36 replay objects matched exactly. Targets were Darwin arm64 and Linux
    x86-64 and AArch64, debug and release. Only 12 native objects changed
    (the channel example and a two-worker loop). The serial example,
    regional collector, timed loop and frame-pressure control matched
    byte for byte. Darwin used a local manifest differing only in the
    installed linker digest. Recheck the [whole-run proof](ADAMAS_SCHEDULER_CHANNELS_SDD.md#reproduction)
    if FIFO wake order, worker entry, join, cancellation, group lifetime,
    lowering, bounds, effects or tools change.
13. **Private typed awaits.** The [typed example](../spec/native/fixtures/hosted_scheduler/typed_elision.adm)
    starts a sibling and awaits a fallible worker that uses `try await`
    internally. Both private calls can now run in the caller's frame.
    The [typed lowering](ADAMAS_SCHEDULER_SDD.md#private-typed-awaits)
    preserves checked argument order, independent local bindings,
    nominal widening and scope unwinding. Each private completion
    retains its original ID and a separate observation turn.

    In the [cancellation tests](../spec/native/adamas_scheduler_typed_observation_spec.cr)
    an unconditional failure follows the child's entry jump. Cancelling
    the parent after two or four yields gives a cancelled row. After
    three yields the child has failed and the parent has yet to read
    its error. Both `try await` and `match await` then report
    `INVALID` with child ID 2. The [publication tests](../spec/native/adamas_scheduler_linux_spec.cr)
    check the removal of both launches and joins before O2, the two
    surviving observation calls and refusal of injected `malloc` in
    reservation, completion, failure, observation and dispatch.
    [Native and replay clients](../spec/native/fixtures/hosted_scheduler/typed_elision.c)
    cover success, payload errors, sibling delivery and overflow.
    Their allocation and release counters stayed at zero through the
    measured APIs. All 46 Linux clients passed under QEMU on x86-64
    and AArch64 in both modes.

    Across 84 paired builds against `37f55ea3`, all C headers and all
    42 replay objects matched exactly. Targets were Darwin arm64 and
    Linux x86-64 and AArch64, debug and release. The typed example
    and a two-worker loop changed 12 native objects. The other 30
    matched exactly, including timed and frame-pressure controls.
    Darwin used a local manifest differing only in the installed
    linker digest. Recheck the [whole-run proof](ADAMAS_SCHEDULER_CHANNELS_SDD.md#reproduction)
    if effect admission, lowering, FIFO order, scope release, failure
    observation, scheduler bounds or tools change.

14. **Bounded block input.** At `7607c1e0` a standalone reader failed
    with `NoAllocUnproven` at the buffer declaration. The
    [block reader](ADAMAS_SCHEDULER_SDD.md#reading-a-block) now accepts
    `n = await socket.read_into(buffer)`. One fresh task-local
    `StaticArray(UInt8, N).uninitialized` holds [1–16,384 bytes](#fixed-buffers-up-to-the-shared-pool-size). A short
    read completes immediately. Zero means EOF. Only indices in the
    latest prefix `0...n` are valid. Replay consumes the ready prefix
    and leaves a following EOF or future byte for the next attempt.

    The binding uses no scalar frame words and the count uses one.
    Buffers and channel FIFOs grow from opposite ends of the same
    4096-word pool. Completion and cancellation reclaim the reservation
    and update moved offsets. No pointer into the pool survives a wait.
    The 64 KiB run bound holds. The reader uses `ad_read_progress`
    and the existing `ad_sys_read` boundary without adding a verifier
    exception or a child task. The [bounds tests](../spec/native/adamas_scheduler_buffer_bounds_spec.cr)
    check 4097 bytes on a nonblocking socket, a stale tail, pressure in
    both reservation orders, relocation during cancellation, the last
    scalar slot and reuse across 96 scopes.

    [Publication tests](../spec/native/adamas_scheduler_linux_spec.cr)
    refused injected `malloc` before optimization in six helpers.
    Allocation and release counters stayed unchanged around the
    [native and replay calls](../spec/native/fixtures/hosted_scheduler/read_into.c)
    in debug and release. All 47 Linux clients passed under QEMU on
    x86-64 and AArch64 in both modes. Against `7607c1e0`, 72 pairs of
    objects and C headers for programs without block reads matched
    byte for byte across both Linux targets and Darwin arm64, native
    and replay, debug and release. Darwin used a local manifest differing
    only in the installed linker digest. Recheck the
    [whole-run proof](ADAMAS_SCHEDULER_CHANNELS_SDD.md#reproduction)
    after changes to ownership, bounds, lowering, replay, runtime or tools.

    On an M2 Max the four-region monitor read four prefilled Unix
    streams of 256 bytes each in 626.01 µs per report with byte reads
    and 351.66 µs with block reads. Go with one logical processor took
    13.28 µs and current-thread Rust/Tokio took 12.96 µs with block
    reads. These are medians of 20 round medians, 24 measured reports
    per round. All six reader variants agreed on 960 reports across
    both sizes (16 and 256 bytes). This comparison excludes network
    latency. In a separate replay of four ready 16-byte healthy feeds,
    64 single-byte transfers became four block transfers, but dispatcher
    steps fell only from 1005 to 981. Measure the per-byte dispatch cost
    next. Any optimization must preserve cancellation, event order and
    the whole-run allocation proof. Remeasure if the workload, hardware,
    toolchain or generated code changes.

15. **Native execution counters.** The [compiler option](ADAMAS_SCHEDULER_SDD.md#profiling-native-execution)
    `--experimental-adamas --scheduler-profile` produces a separate
    native export with caller-owned, saturating counters. A bounded
    histogram maps dispatches to source lines after await lowering.
    Counts include task lifecycle, queue traffic, transfers and polls.
    The optional JSON writer runs in the host after the export returns.
    The whole-run allocation proof covers the instrumented export
    and ends before formatting. [Admission tests](../spec/native/adamas_scheduler_profile_admission_spec.cr)
    require a named scheduled `no alloc` export and refuse replay.
    [Native tests](../spec/native/adamas_scheduler_profile_spec.cr)
    check partial results, cancellation, elision, source mapping and
    heap activity. The [pipe client](../spec/native/fixtures/hosted_scheduler/profile.c)
    exercises ready EOF, retry, repeated calls and alias rejection.
    [Publication tests](../spec/native/adamas_scheduler_linux_spec.cr)
    refused an injected allocation in the counter helper. All 48 clients
    passed in Linux QEMU on x86-64 and AArch64 in debug and release.
    With profiling off, 72 pairs of objects and headers matched
    `3c399fba` byte for byte across both Linux targets and Darwin arm64,
    both modes, native and replay. Darwin used a local manifest differing
    only in the installed linker digest.

    In the four-region monitor, four ready 256-byte streams of value 10
    caused 1,024 reads, 14,445 dispatches and 72,181 task-slot visits
    during I/O watch construction. The four admission polls were the only
    kernel polls. Each additional byte took 14 dispatches across tested
    sizes of 1, 16, 64 and 256 bytes per region. The line containing
    `Task.all_settled` accounted for six dispatches. Block reads reduced
    read calls to four while leaving 13,461 dispatches. These are
    frequencies on a fixed input. Measure latency separately.

    On a shared M2 Max, ordinary release builds reading four prefilled
    256-byte Unix streams of mixed samples took 621.69 µs per report in
    Adamas, 300.21 µs in Go with one logical processor and 435.41 µs
    in current-thread Rust/Tokio. With block reads the medians were
    347.43, 12.18 and 12.98 µs respectively. Each figure is the median
    of 24 round medians with 24 measured calls per round. The Adamas
    counters added 23% in byte mode and 32% in block mode by median
    paired ratio, excluding formatting. The two Adamas builds in each
    mode and the other readers matched the oracle on 1,152 measured
    inputs across both sizes, including the earlier 960.

    In a separate test, group four 256-byte streams A through D as
    AAAA, BBBB, CCCC, DDDD or as ABCD, BCDA, CDAB, DABC. Each reader
    processes each stream once across four calls. On identical binaries
    the mixed grouping cost Adamas an extra 170.79 µs per byte-mode
    report and 163.65 µs per block-mode report by median paired
    difference, slower in all 24 rounds. In the first profiled quartet
    every worker site had identical aggregate hits. Only the parent
    settlement site differed, with eight fewer hits for mixed streams.
    This isolates sensitivity to the interleaved paths. A hardware
    branch prediction explanation remains untested.

    Separate constant-input classifiers took 13,425 steps each. Keeping
    an unused read path enabled 67,081 slot visits and added a paired
    57.95 µs. Code layout can contribute to this difference. Two early
    refusals bracketing the ordinary 61,248-byte run clear differed by
    18.65 µs including pointer checks. These controls overlap.

16. **Skip empty I/O scans.** A [64-bit mask](ADAMAS_SCHEDULER_SDD.md#skipping-empty-io-watch-lists)
    records the tasks parked on transfers or descriptor readiness.
    When the mask is empty the scheduler skips the watch-list scan.
    It still sleeps for a pending timer if nothing is ready. With any
    waiter it preserves the original task and arm order. The [tests](../spec/native/adamas_scheduler_poll_skip_spec.cr)
    cover timer-only waits, listener rotation, cancellation, slot reuse,
    a surviving reader and a partial read in slot 63. The compiler
    refused an allocation injected into `ad_watch_io`. All 48 Linux
    clients passed under QEMU on x86-64 and AArch64 in debug and release.
    Darwin arm64 used a local manifest with the installed linker digest.

    Compared with `c8b1e48b`, the same four ready 256-byte streams of
    value 10 now cause zero watch-list visits in both modes, down from
    72,181 and 67,261. The run frame grew by eight bytes. Every other
    profile counter and source-site count matched at lengths 1, 16, 64
    and 256. In 1,024 replays with simultaneous and delayed input, early
    EOF and invalid samples, all 427,687 dispatches matched by task,
    program counter and virtual time. The observed native calls had
    no heap traffic with or without profiling.

    The fresh comparison used the same shared M2 Max and mixed inputs
    as step 15. Each round included both ordinary Adamas versions, Go
    and Rust/Tokio at both read widths in balanced order. All eight
    variants matched the oracle on 1,152 measured inputs. The following
    medians are in µs per four-region report for 256 bytes per stream.
    The last column is the median of the 24 within-round changes from
    the earlier Adamas build. Both modes improved in all 24 rounds.

    | Read width | Adamas before | Adamas after | Go | Rust/Tokio | Paired change |
    | --- | ---: | ---: | ---: | ---: | ---: |
    | Byte | 626.04 | 543.44 | 300.35 | 420.29 | −12.85% |
    | Block | 347.11 | 274.65 | 12.48 | 12.14 | −21.19% |

    In the fixed classifier control, the paired cost of including an
    unused read branch fell from 56.95 to 6.07 µs. Code layout can
    also affect this difference. The block reader still makes 13,461
    dispatches for four reads on the fixed streams. Next measure the
    cost of transitions between local computations. Reduce those
    transitions only where event order, fairness, cancellation, checked
    failures and the [whole-run proof](ADAMAS_SCHEDULER_CHANNELS_SDD.md#reproduction)
    survive. Recheck after changes to lowering, runtime layout, effects,
    workload, hardware or toolchain.

17. **Local scheduler transitions.** The [dispatcher](ADAMAS_SCHEDULER_SDD.md#continuing-local-turns)
    can follow a local edge without returning to the outer scheduler.
    A lone task continues directly. With peers, each step rotates the
    FIFO just as a wake followed by a pop would. Replay, timers,
    multiplexed listeners and active I/O watches keep the full loop.
    Explicit yields, effects and checked errors remain boundaries.
    In a profile, subtract `fused_steps` from `dispatches` to count
    entries from the outer loop. Rebuild profiled callers with the
    matching header. Ordinary result layouts and run sizes were stable.
    Each of the two Darwin monitor objects grew by 1,592 bytes.

    The baseline was `14f2fc71`. On the shared M2 Max, a single task
    computed `total += i * 3 + 7` for 8,192 iterations with one initial
    yield. Adding 0, 1, 2, 4 or 8 yields per iteration gave a marginal
    cost of 15.58 ns before and 16.85 ns after. These are medians
    of 24 within-round slopes, including the generated code around an
    explicit cooperative yield. They do not estimate kernel context
    switches. With no extra yields, the loop took 978.73 and 217.25 µs,
    respectively. Both versions executed 65,542 logical turns. Outer
    entries fell to two.

    With four preloaded 256-byte streams of value 10, outer entries
    fell from 14,445 to 1,052 for byte reads and from 13,461 to 36 for
    block reads. Logical counters and site hits matched at lengths
    1, 16, 64 and 256. A separate trace of the native path matched the
    running task, program counter and ready queue on all 2,452,738 turns
    of 679 reports per reader. Both replay objects were byte-identical
    to the baseline. All 427,687 dispatches matched across 1,024 replays.

    Repeating the balanced study from step 16, all eight release variants
    matched the oracle on 1,152 measured reports each. The table gives
    µs per mixed four-region report. The last column compares the two
    Adamas versions within each of 24 rounds, then takes the median.

    | Bytes per stream | Read width | Adamas before | Adamas after | Go | Rust/Tokio | Paired change |
    | ---: | --- | ---: | ---: | ---: | ---: | ---: |
    | 16 | Byte | 84.53 | 80.07 | 40.77 | 41.48 | −3.31% |
    | 16 | Block | 57.36 | 54.33 | 11.12 | 12.34 | −5.09% |
    | 256 | Byte | 578.97 | 567.29 | 315.55 | 438.95 | −3.81% |
    | 256 | Block | 298.38 | 257.33 | 13.27 | 13.23 | −9.31% |

    At 256 bytes per stream the candidate was faster in 21 of 24 byte
    rounds and all 24 block rounds. In two fixed classifier controls
    with four concurrent tasks and no reads, the median paired savings
    were 0.90 and 1.36 ns per avoided outer entry. Each turn still
    rotates the ready queue. The corresponding saving in the solo loop
    was 11.61 ns. These figures include code layout and other compiler
    effects. Multiplying the cost of an explicit yield by the number
    of fused turns would overstate the expected gain.

    The [whole-run checks](ADAMAS_SCHEDULER_CHANNELS_SDD.md#reproduction)
    refused injected allocations in both local-turn helpers and the
    dispatch counter. Ordinary and profiled exports had no observed
    heap traffic. All 48 Linux clients passed in debug and release on
    x86-64 and AArch64 under QEMU. Darwin used a local manifest with
    the installed linker digest.

    **Motivation for step 18.** A separate C experiment
    allowed up to 32 consecutive turns per task. Both readers matched
    the expected reports for 679 cases and four delayed inputs each.
    Against a FIFO copy built with the same Apple Clang -O2 flags,
    the 32-turn copy reduced paired latency by 27.76% for byte reads
    and 60.83% for block reads at 4 × 256 bytes. This comparison covers
    only the two recompiled C copies. In the [shared-channel example](../spec/native/adamas_scheduler_local_steps_spec.cr)
    both schedules returned `[1, 2]` from `Task.all_settled` while the
    channel changed from `[2, 1]` to `[1, 2]`. A collector alone cannot
    establish independence. Step 18 preserves intermediate effects,
    competing errors, cancellation and progress by restricting which
    turns can move. The unchecked 32-turn policy is outside the
    admitted compiler and its allocation proof.
    Recheck after changes to lowering, runtime, workload, hardware or
    toolchain.

18. **Independent local turns and adaptive quanta.** The
    [compiler and runtime](ADAMAS_SCHEDULER_SDD.md#adaptive-execution-quantum)
    prove independence for a prefix of each task. An annotated scope
    or a promise from the caller is unnecessary. The compiler selects
    operations that update one frame and can only read stable data.
    The dispatcher checks the entire ready set, including the running
    task. Two to four distinct runnable tasks can each take the same
    number of local turns. A full group permits the limit to grow
    from 8 to 16 and then 32. In this original implementation only
    the first task could shorten a group. A shorter peer or checked
    failure restored the touched frames and error state before FIFO
    execution resumed. [Step 22](#quantum-rollback) revises the
    shorter-peer case. Replay,
    timers, multiplexed listeners and active I/O watches retain the
    previous policy.

    The [channel and error cases](../spec/native/adamas_scheduler_local_steps_spec.cr)
    check message order even when settlement results match. Separate
    tests cover cancellation and the first visible failure. For the regional
    monitor, the logical task, program counter and queue matched step 17
    across 2,452,738 turns. This comparison reconstructs committed
    groups in round order from separate instrumented builds. Another
    1,024 scripted replays matched over 427,687 dispatches. Ordinary
    and profiled exports showed zero heap calls in 679 reports and
    four stalled-input cases per reader. The [allocation tests](../spec/native/adamas_scheduler_linux_spec.cr)
    rejected a `malloc` injected into each of the three new helpers.
    All 49 Linux clients passed in debug and release under x86-64 and
    AArch64 QEMU. The two readers also passed 16 Linux object checks
    across both targets, modes and profile settings.

    The table uses the same local four-socket workload as step 17.
    The baseline was rebuilt from `42205f06`. Both Adamas builds and
    the Go and Rust controls ran in balanced order on a shared M2 Max
    with the installed Darwin linker digest in a local manifest.
    Each time is the median of 24 round medians in microseconds per
    report. Each percentage is the median of within-round changes.

    | Bytes per stream | Read | Step 17 | Adaptive | Go | Rust/Tokio | Paired change |
    |---:|---|---:|---:|---:|---:|---:|
    | 16 | Byte | 54.52 | 52.54 | 24.71 | 25.40 | −4.71% |
    | 16 | Block | 38.78 | 28.90 | 7.82 | 7.24 | −25.65% |
    | 256 | Byte | 526.38 | 498.94 | 300.02 | 400.71 | −5.48% |
    | 256 | Block | 248.81 | 70.09 | 11.39 | 10.41 | −71.84% |

    At 256 bytes both readers improved in all 24 rounds. With separate
    fixed inputs, the byte reader grouped 13,308 turns in 1,023 groups
    with a maximum quantum of eight. The block reader grouped 13,352
    turns in 109 groups with a maximum of 32. Prior counters, including
    site visits, `fused_steps` and `run_bytes`, stayed identical.
    There were still 1,024 versus four read attempts and 1,052 versus
    36 outer entries. Two four-task controls with no reads saved 38.86
    and 25.71 µs per report in paired medians. These measurements
    include effects of code generation and layout.

    Ordinary byte and block objects grew by 3,752 and 3,992 bytes.
    Temporary checkpoints take 1,088 stack bytes, or 1,600 with
    profiling. Rebuild profiled callers for `quantum_steps`,
    `quantum_batches` and `max_quantum`. The ordinary ABI is unchanged.
    Recheck equivalence and cost after changes to lowering, runtime,
    toolchain, hardware or workload. Next isolate per-case dispatch
    within private arithmetic and the remaining per-byte I/O cost.

19. **Direct branches within independent work.** Step 18 still ran
    a program-counter switch on each private turn. The [generated
    dispatcher](ADAMAS_SCHEDULER_SDD.md#direct-transitions-within-a-quantum)
    now selects the entry once per span and follows direct branches
    to known private successors. Every target checks the budget and
    first error. Effects, checkpoints and the FIFO policy are unchanged.

    With four streams of 256 bytes of value 10, instrumented byte
    reads took 4,106 selections instead of 14,381. Block reads took
    444 instead of 13,382. These counts include aborted attempts.
    The initial selector load moved outside the cycles in both arm64
    release objects. The two readers still made 1,024 and four read
    attempts respectively. All existing profile counters and site
    visits matched. The ordinary objects grew by 2,272 and 2,240 bytes.
    Both public interfaces and the replay objects were byte-identical.

    The [loop test](../spec/native/adamas_scheduler_local_steps_spec.cr)
    checks skipped overflows and turn counts across 97 bounds. A
    separate ASan/UBSan comparison of both readers covered 62,040
    synthetic entry, budget and frame combinations, including 4,834
    checked failures. The run state, trace prefix and turn count
    matched. Native FIFO traces matched across 2,452,738 logical
    turns, and 1,024 scripted replays matched over 427,687 dispatches.
    The [allocation checks](../spec/native/adamas_scheduler_linux_spec.cr)
    rejected an injected `malloc` in each quantum helper. Ordinary and
    profiled exports showed zero heap calls across 679 reports and
    four stalled cases per reader. All 49 Linux clients passed under
    x86-64 and AArch64 QEMU in debug and release. The monitors passed
    all 16 Linux object checks across targets, modes and profile settings.

    The four-socket study reran `3a541a71` alongside the new compiler,
    Go and Rust/Tokio on a shared M2 Max with the installed Darwin
    linker digest in a local manifest. Times are microseconds per
    report, using the median of 24 round medians. Paired changes use
    the median of within-round percentages against step 18.

    | Bytes per stream | Read | Step 18 | Direct | Go | Rust/Tokio | Paired change |
    |---:|---|---:|---:|---:|---:|---:|
    | 16 | Byte | 53.00 | 50.96 | 25.56 | 25.64 | −3.22% |
    | 16 | Block | 29.31 | 27.91 | 8.31 | 7.47 | −4.82% |
    | 256 | Byte | 498.58 | 473.41 | 300.36 | 401.15 | −4.81% |
    | 256 | Block | 70.57 | 49.02 | 11.52 | 11.06 | −30.61% |

    Both readers improved in 23 rounds at 16 bytes and all 24 at
    256 bytes. Two controls with no read attempts saved 25.83 and
    25.66 µs in paired medians. Code generation and layout also
    affect these comparisons. Recheck after changes to lowering,
    runtime, toolchain, host or workload. Next measure the fixed
    cost of clearing the run frame separately from descriptor setup,
    cleanup and per-byte I/O.

20. **Initialize scheduler storage before first use.** At `bca77bc4`
    the ordinary `no alloc` entry cleared the entire `ad_run` with
    volatile byte stores. The [initialization rules](ADAMAS_SCHEDULER_SDD.md#initializing-run-storage)
    now cover the root, optional controls, task reuse, inert await
    records, rejection and cleanup. Compaction still needs every word
    of a scoped FIFO or read buffer defined at reservation time. Repeated
    large reservations can therefore incur extra work.

    On a shared M2 Max, a separate C diagnostic compared the two entry
    routines in the same executable on hot storage. Each of 24 rounds
    ran 1,024 iterations per routine and an empty loop in balanced order.
    Median entry time fell from 18.506 to 0.203 µs for byte reads and
    from 18.887 to 0.207 µs for block reads. The empty control took
    0.00037 µs. A second diagnostic toggled an extra full clear in the
    same executable before normal initialization. It added 18.69–19.97 µs
    per report across the four workloads below.

    For four streams of 256 bytes of value 10, separate instrumented
    builds counted bytes passed to `ad_zero`. This excludes scalar stores.

    | Read | Frame bytes | Entry before → after | Whole call before → after |
    |---|---:|---:|---:|
    | Byte | 61,256 | 61,256 → 640 | 61,304 → 2,224 |
    | Block | 62,280 | 62,280 → 656 | 62,328 → 3,328 |

    The ordinary release study interleaved both compilers, Go and
    Rust/Tokio on four nonblocking local socket pairs. It used the
    installed Darwin linker digest in a local manifest. Each time is
    the median of 24 round medians in µs per report. Changes are paired
    within each round against step 19. All 9,216 timed calls matched the
    independent result model. The new version was faster in all 24
    rounds of each comparison. The two controls without reads saved
    18.00 and 18.06 µs in paired medians.

    | Bytes per stream | Read | Step 19 | Selective | Go | Rust/Tokio | Paired change |
    |---:|---|---:|---:|---:|---:|---:|
    | 16 | Byte | 53.84 | 33.30 | 24.64 | 29.57 | −34.65% |
    | 16 | Block | 27.42 | 9.65 | 7.60 | 7.60 | −65.77% |
    | 256 | Byte | 471.52 | 453.08 | 299.00 | 399.53 | −4.01% |
    | 256 | Block | 52.32 | 33.46 | 11.15 | 10.47 | −34.49% |

    The [dirty-frame fixture](../spec/native/fixtures/hosted_scheduler/scope_state.c)
    rejected nine mutations under ASan/UBSan. Poisoned native frames
    matched the baseline across 2,452,738 logical turns. Scripted replay
    matched across 427,687 dispatches. All ten headers, profile counts
    and site visits matched. The ordinary arm64 objects grew by 112 and
    264 bytes. The [allocation tests](../spec/native/adamas_scheduler_linux_spec.cr)
    rejected injected heap calls. Observers recorded zero heap calls in
    ordinary and profiled exports over 679 reports and four stalled
    cases per reader. All 16 Linux monitor object checks passed, as did
    49 clients on each of x86-64 and AArch64 QEMU in debug and release.

    Timing includes changes in code layout and remains host dependent.
    Recheck after changes to the runtime, lowering, toolchain or workload.
    Next vary read width at fixed total input and separate the cost of
    each read from per-sample classification and scheduling.

<a id="read-width-study"></a>

21. **Isolate per-byte work.** At `8dc9af19` the regional monitor
    processed four prefilled nonblocking socket pairs of 256 bytes each.
    Every width used `await feed.read_into(buffer)`, including width 1.
    Step 20's byte reader used `await_bytes(1)`, so those two rows are
    different programs. Widths 3, 24 and 255 exercise short final reads.
    The drain keeps the four readers, EOF handling, settlement and close,
    but only counts the bytes. The timed inputs contain no invalid values.

    The table reports median round times in µs per 1,024-byte report on
    a shared M2 Max, macOS 26.7.3. Each of 24 rounds discarded four warmups
    and took the median of 24 reports per mode. Width and round pairs were
    shuffled. Each mode occupied each position six times. All 27,648 timed
    calls matched a run-length oracle and left no unread bytes. Go 1.27.5
    ran with one logical processor and Rust 1.100.1 used Tokio 1.55.1 on
    the current thread. The Adamas build used the installed linker digest
    in a local Darwin manifest.

    | Width | Reads | Adamas | Go | Rust/Tokio | Drain | Added ns/byte | Read saving µs |
    |---:|---:|---:|---:|---:|---:|---:|---:|
    | 1 | 1,024 | 492.40 | 295.16 | 440.00 | 300.15 | 187.41 | 248.70 |
    | 2 | 512 | 296.02 | 154.12 | 214.54 | 150.62 | 142.45 | 120.53 |
    | 3 | 344 | 230.58 | 106.68 | 145.66 | 105.66 | 121.95 | 80.29 |
    | 4 | 256 | 194.57 | 85.36 | 106.32 | 80.29 | 112.60 | 58.92 |
    | 8 | 128 | 122.43 | 47.77 | 51.30 | 46.32 | 75.20 | 29.16 |
    | 16 | 64 | 77.85 | 29.56 | 33.97 | 29.67 | 48.16 | 15.99 |
    | 24 | 44 | 64.27 | 25.51 | 27.93 | 21.38 | 41.58 | 10.60 |
    | 32 | 32 | 55.52 | 21.01 | 22.62 | 17.51 | 35.95 | 7.80 |
    | 64 | 16 | 43.46 | 16.76 | 16.62 | 12.68 | 28.23 | 4.16 |
    | 128 | 8 | 38.95 | 14.62 | 13.73 | 9.64 | 28.63 | 2.15 |
    | 255 | 8 | 38.35 | 14.38 | 15.06 | 10.58 | 26.70 | 2.53 |
    | 256 | 4 | 35.92 | 12.64 | 12.51 | 9.09 | 25.72 | 1.24 |

    * **Added work** is the median paired difference between monitor and
      drain round medians divided by 1,024. It includes byte processing,
      scheduling and code layout. At width 256 the middle half of rounds
      spanned 22.01–27.37 ns/byte. The monitor made 34 outer scheduler
      entries against 36 for drain, yet committed 14,644 logical turns
      against 121. Entry counts alone cannot explain the difference.
    * **Read saving** comes from a separate diagnostic. One executable
      per width switched between a real socket read and a copy from memory.
      It retained descriptor admission, scheduling and close. Matched
      traces agreed on worker and instruction order, read lengths, byte
      hashes and closes across 48 cases. The difference includes copy,
      readiness and code generation effects. At width 256 copying won in
      22 of 24 rounds. This measures a path substitution, with no claim
      about the intrinsic latency of a syscall.
    * **Computation** in a separate native scalar `no alloc` classifier
      took 2.97 ns/byte against 4.74 for Go and 2.26 for Rust. All three
      used an equivalent five-state machine with eight bytes per call,
      including traversal, call overhead and assembly of the report.
      A second diagnostic reconnected the emitted worker's checked
      operations with direct C branches over memory slices. This loop took
      3.99 → 3.42 ns/byte at widths 1 → 256. Go took 4.56 → 3.78 and Rust
      2.15 → 1.79. These controls omit socket calls and task scheduling.
      Their times cannot be subtracted from the release to price scheduling.
    * **Discarded work** is invisible in the committed-turn profile.
      An untimed counter in [the quantum loop](../src/adamas_v2/native/scheduler/quantum.c)
      matched the release profile's outer entries, committed batches and
      committed quantum steps for 288 reports. Median discarded trial steps
      fell from 8,475 to 84. Checkpoint and restore loops copied 319,552
      and 31,616 local words respectively at the two widths. These are
      source-level counts. They establish neither physical memory traffic
      nor elapsed time.

    Separate probes for the first measured input of each round agreed on
    the number of API reads across all three languages. Adamas profiles
    recorded zero retries and blocking polls. The ordinary and profiled
    monitor and drain passed 48 Darwin release and 192 Linux object checks
    (x86-64 and AArch64, debug and release). Darwin heap observers with a
    positive control recorded no allocation or release in the checked
    exports across 680–682 cases per width plus four delayed peers.
    The [negative tests](../spec/native/adamas_scheduler_linux_spec.cr)
    refused allocations inserted into six read helpers and a profile
    counter. The guarantee excludes rewritten diagnostics, host code
    and other languages. The width sweep makes no Linux runtime claim.

    Recheck after a change to lowering, scheduling, host, inputs or
    toolchain. Next measure how often a shorter common span can replace
    a rollback, and how much checkpoint traffic is necessary. Preserve
    FIFO order, the first visible failure, cancellation and the complete
    allocation proof before changing release execution.

<a id="quantum-rollback"></a>

22. **Keep the common private prefix.** At `686d94eb` a shorter peer
    discarded the whole trial, even if all tasks had completed several
    independent turns. The [quantum loop](../src/adamas_v2/native/scheduler/quantum.c)
    now lowers the limit as it visits the ring. It restores and reruns
    only the lanes preceding the last reduction, once each, from their
    original checkpoints. A prefix shorter than two turns, a checked
    failure or a failed rerun restores every touched frame and the
    incoming error detail. The [equivalence argument](ADAMAS_SCHEDULER_SDD.md#adaptive-execution-quantum)
    still requires a complete ready ring and excludes observable effects
    from every speculative span. The 8 → 16 → 32 growth rule, stack
    array and public profile schema are unchanged.

    The step 21 monitor, toolchains, host and timing protocol were reused.
    Both Adamas releases ran afresh with Go and Rust in balanced positions
    on the same inputs. Times are µs per 1,024-byte report. **Saved** is
    the median of 24 paired round reductions in elapsed time. **Wins**
    counts faster candidate rounds. **Toggle** measures the same rule
    switched off and on inside a separate executable per width. **Skip**
    estimates the cost in µs of all failed trials in the original
    scheduler in another diagnostic.

    | Bytes | Before | Adamas | Go | Rust/Tokio | Saved | Wins | Toggle | Skip µs |
    |---:|---:|---:|---:|---:|---:|---:|---:|---:|
    | 1 | 504.86 | 413.06 | 302.83 | 399.55 | 18.29% | 24/24 | 13.85% | 20.53 |
    | 2 | 302.08 | 232.33 | 152.90 | 200.29 | 23.59% | 24/24 | 17.71% | 14.14 |
    | 3 | 232.98 | 168.00 | 105.81 | 136.24 | 27.99% | 24/24 | 20.70% | 10.97 |
    | 4 | 197.27 | 134.04 | 81.20 | 97.66 | 31.45% | 24/24 | 24.79% | 9.17 |
    | 8 | 121.64 | 83.23 | 46.32 | 47.55 | 32.20% | 24/24 | 24.87% | 4.94 |
    | 16 | 74.76 | 56.01 | 29.30 | 30.45 | 24.62% | 24/24 | 18.99% | 2.54 |
    | 24 | 61.15 | 48.14 | 23.93 | 23.52 | 21.02% | 24/24 | 15.32% | 1.81 |
    | 32 | 52.23 | 43.70 | 20.12 | 19.78 | 16.47% | 24/24 | 12.19% | 1.42 |
    | 64 | 40.63 | 35.89 | 15.81 | 14.84 | 11.36% | 24/24 | 8.14% | 0.39 |
    | 128 | 34.24 | 32.07 | 13.89 | 12.49 | 7.14% | 22/24 | 4.87% | 0.44 |
    | 255 | 34.23 | 32.34 | 14.04 | 13.35 | 4.67% | 23/24 | 2.83% | 0.22 |
    | 256 | 30.98 | 30.21 | 11.92 | 11.58 | 2.01% | 16/24 | 2.45% | 0.18 |

    * **Rollback cost.** An untimed capture identified failing attempts
      for each input. Two paths in one instrumented binary consumed the
      decision stream. One performed every trial, the other skipped only
      the failed ones. Successful groups, reports, socket suffixes, FIFO
      events and trial entry states agreed in the audit. At one byte the
      median paired saving was 20.53 µs per report. Summed differences
      divided by failed trials gave 31.8 ns per failure (95% seed
      bootstrap interval 30.6–33.1 ns). The estimate includes speculation,
      restoration, checks and branch effects. Calibration against plain
      C shifted time by −22.06 µs even after warmup. These deltas cannot
      be subtracted from release times. At 256 bytes the A/A difference
      exceeded the skip effect and the added-work control was negative.
    * **Work.** On the first timed input of each round at width 1,
      median full rollbacks fell from 645.5 to 217.5. Surplus span steps
      fell from 8,475 to 6,789 including repeated prefixes. Logical turns
      outside quanta fell from 10,061 to 2,797.5. The tradeoff is more
      checkpoint copying, from 319,552 to 343,680 Int32 words per report
      at source level. Median outer scheduler entries stayed at 1,054.
      These counters came from separate untimed runs. The toggle audit
      reproduced all eleven counters for both policies on 288 inputs.
    * **Scope.** Switching only the shorter-peer branch reduced time in
      every paired round at widths 1 and 8. The separate release binaries
      showed larger reductions. Code generation and layout can contribute
      to that difference. At width 256 the median report had only five
      full rollbacks before the change. The middle half of release savings
      spanned −0.77% to +4.70%. This preloaded workload says little about
      network wait time.

    A fresh rebuild and second 24-round run reproduced all monitor objects,
    profiles, work counts and FIFO traces. Release savings were 18.15%
    at width 1, 30.91% at 8 and 3.61% at 256. The width 1 skip estimate
    was 21.09 µs per report. Go led Adamas at all widths in both runs.
    Rust led at widths 2–256. At width 1 the ordering reversed on repeat
    (Adamas 402.30 µs, Rust 437.06 µs), so neither led consistently.

    All 27,648 timed release reports per run matched the oracle. Profiles agreed
    on logical dispatches, enqueues, sites and I/O. Instrumented copies
    agreed with ordinary FIFO on 493,713 turns over 2,256 cases, including
    cancellation before overflow, competing failures and typed results.
    Skipping restoration deliberately broke that comparison. The
    [ring fixture](../spec/native/fixtures/hosted_scheduler/local_steps.c)
    also forces a write followed by failure on the final rerun.

    All 240 ordinary and profiled objects passed the compiler checks
    and import audits across both revisions. Darwin heap observers with
    a positive control saw no allocation or release in the exports.
    The [Linux guard](../spec/native/adamas_scheduler_linux_spec.cr)
    rejected injected allocation in the restore helper. All 49 scheduler
    clients passed under x86-64 and AArch64 Linux QEMU in debug and
    release. The allocation guarantee excludes diagnostics, host code
    and other languages. Linux timings were not measured.

    Recheck with changes to span lowering, scheduling, toolchain, input
    or host. At wide reads most steps already commit. Next compare the
    cost of successful spans with equivalent straight-line worker code,
    holding FIFO boundaries, checked operations and buffer bounds fixed.

<a id="successful-quanta"></a>

23. **Amortize successful private spans.** The [runtime](../src/adamas_v2/native/scheduler/quantum.c)
    now starts at 32 turns per task and doubles only on a full group,
    up to 256. The previous 8–32 policy in `f59ab366` repeatedly
    checkpointed the same frames on long private paths. Admission,
    rollback and the [equal-round proof](ADAMAS_SCHEDULER_SDD.md#adaptive-execution-quantum)
    are unchanged. Ordinary checkpoint storage stays at 1,088 bytes.
    Profile builds spend 3,584 extra stack bytes on traces.

    On an Apple M2 Max, capture the first full four-task group for each
    limit from each of 24 inputs at read width 256. Replay the same
    entry state using one group or consecutive groups of 32, with one
    ring admission in both cases. Compare every final PC and frame.
    Median nanoseconds for 24 batches of 16 hot copies per input were
    135.95 vs 154.90 at 64, 243.71 vs 297.15 at 128 and 460.29 vs
    583.60 at 256. The paired savings at 256 were 21.47% over 1,024
    turns, with 24/24 wins. Giving the span its final length and omitting
    checkpoints saved a paired 8.19 ns there. Median absolute A/A
    difference was 0.70 ns. This diagnostic includes control flow and
    code layout. It cannot isolate a copy instruction or predict release
    latency by subtraction. Both arms still execute the generated spans.

    Release medians in µs per report, four preloaded local socket pairs
    of 256 bytes each. Go used one processor and Rust used single-thread
    Tokio. Each series rotated four arms over 24 rounds of 24 measured
    calls after four warmups. Savings are medians of paired reductions
    within rounds. The repeat reused the binaries and inputs.

    | Read bytes | Previous | New | Go | Rust | Saved | Repeat saved |
    | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
    | 1 | 400.51 | 390.08 | 296.64 | 407.06 | 2.45% | 3.13% |
    | 8 | 84.57 | 76.80 | 45.82 | 50.77 | 9.20% | 9.44% |
    | 32 | 46.02 | 38.95 | 21.46 | 22.00 | 15.48% | 14.81% |
    | 256 | 34.17 | 24.72 | 12.07 | 12.22 | 26.80% | 28.65% |

    Both runs improved at all 12 tested widths. Go led throughout.
    Adamas led Rust only at width 1. A separate four-policy experiment
    switched settings within one executable per width. Raising the start
    with the cap fixed at 32 saved 3.19% at width 1 and 0.66% at 256.
    Raising the cap with the start fixed at 32 gave −0.02% and 29.52%
    respectively. These paired estimates have different denominators.

    At width 256 the first measured input of each round had median
    committed groups 121 → 22, copied Int32 words 31,680 → 6,464 and
    unchanged medians of 14,526 committed turns and 34 dispatcher entries.
    Longer trials can waste work. Median discarded turns rose from 80.5
    to 175 at width 256 and from 6,789 to 11,715.5 at width 1.

    Both sets of 27,648 release reports agreed with the oracle. All 288
    matched profiles preserved logical counters and site hits. Comparisons
    against ordinary dispatch agreed over 1,596,741 FIFO turns in 2,880
    cases including cancellation, typed failures and competing errors.
    Unfair dispatch and broken restoration were detected. The [ring
    fixture](../spec/native/fixtures/hosted_scheduler/local_steps.c) also
    fails the final replay of a 255-turn prefix after 224 committed turns.

    All 240 production and profile objects across both revisions passed
    the compiler and import checks. Darwin arm64 heap observers with
    positive controls saw no allocation or release in the Adamas exports.
    All 49 Linux clients passed under x86-64 and AArch64 QEMU in debug
    and release. Darwin used a local manifest matching the installed
    linker. The allocation claim excludes hosts, diagnostics, Go and Rust.
    Timing covers this shared Darwin host with ready data. Recheck on
    changes to lowering, scheduling, tools, workload or host.

    Next measure whether a short first probe can avoid repeated work
    on uneven inputs without losing the savings on long private spans.
    Keep the same FIFO, error and allocation guards. Step 24 takes
    the straight-line worker comparison first.

<a id="private-instruction-cost"></a>

24. **Share a budget check across repeated local instructions.**
    In `b0bf5ca6` the private dispatcher already selected an entry
    once per span. It still tested the remaining budget before every
    instruction. The [new lowering](ADAMAS_SCHEDULER_SDD.md#sharing-a-budget-check-across-local-turns)
    checks the longest forward path on a taken backedge. A short
    remainder keeps individual checks. Both copies use the same
    actions, charge actual turns and stop on the first checked error.
    Queue admission, checkpointing, replay and the 32–256 policy stay
    unchanged. The regional monitor used a bound of 19 turns and a
    second copy of 30 of its 75 private cases.

    Compare the two emitted spans and a direct checked C loop in one
    Apple Clang 21 `-O2` executable on an M2 Max. Each starts at PC 61
    in a captured regional reader frame with a ten-byte final chunk.
    The direct loop preserves the turn count, checked arithmetic, buffer
    access, temporaries and exit state. It only handles complete slices.
    The generated spans must also support intermediate stops. Each of
    24 rounds rotated the order of three arms on 16 inputs and repeated
    them in reverse, with 24 batches of 32 slices per observation.
    Frame setup, validation, I/O and scheduling were outside the clock.

    | Local worker | Median ns/byte | Paired time vs direct | Median absolute A/A gap, ns/byte |
    | --- | ---: | ---: | ---: |
    | Previous span | 6.538 | 3.53× | 0.076 |
    | Shared check | 4.288 | 2.33× | 0.055 |
    | Direct C | 1.826 | 1.00× | 0.037 |

    The paired reduction was 34.29% with 383/384 wins. This measures
    a bounded in-memory loop under a diagnostic compiler. Code layout,
    control flow and the stronger stopping contract all affect the gap.
    Do not subtract these costs from production timings.

    Release medians in µs per ordered report, using four ready local
    socket pairs of 256 bytes each on macOS 26.7.3. Width one also uses
    `read_into`. Go 1.27.5 used one processor and Rust 1.100.1 used
    single-thread Tokio 1.55.1. Two series each covered 12 widths and
    27,648 timed calls. Each arm had four warmups and 24 timed calls
    per round. Times are medians of 24 balanced round medians. Savings
    are medians of paired reductions. The repeat reused binaries and
    inputs. The last column comes from separate untimed copies and
    counts the fraction of executed private turns using the shared
    check, including discarded and replayed work.

    | Read bytes | Previous | New | Go | Rust | Saved | Repeat saved | Shared check |
    | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
    | 1 | 401.58 | 400.24 | 300.69 | 413.90 | 0.12% | -0.96% | 6.41% |
    | 2 | 216.38 | 218.11 | 153.97 | 199.52 | -0.88% | -0.95% | 15.97% |
    | 3 | 155.84 | 157.81 | 105.07 | 142.12 | -0.86% | -0.75% | 19.82% |
    | 4 | 123.40 | 124.52 | 82.74 | 102.77 | -1.37% | -1.25% | 22.65% |
    | 8 | 74.60 | 75.47 | 46.76 | 48.10 | -0.45% | -0.25% | 40.94% |
    | 16 | 50.01 | 49.19 | 29.92 | 29.27 | 0.02% | -0.42% | 62.21% |
    | 24 | 40.72 | 40.57 | 24.23 | 23.51 | 0.75% | -1.19% | 68.07% |
    | 32 | 36.08 | 35.01 | 20.83 | 19.91 | 3.03% | 1.81% | 76.86% |
    | 64 | 28.13 | 27.11 | 16.14 | 15.70 | 5.11% | 1.67% | 83.39% |
    | 128 | 24.24 | 22.96 | 14.05 | 13.04 | 6.25% | 4.50% | 87.53% |
    | 255 | 24.09 | 23.09 | 14.17 | 12.98 | 4.73% | 6.13% | 89.32% |
    | 256 | 22.26 | 21.26 | 12.65 | 11.93 | 7.20% | 5.12% | 90.08% |

    Both series improved at the measured widths from 32 to 256.
    Widths 2, 3, 4 and 8 regressed in both series. At one byte a
    taken backedge can lead straight to the end of the chunk. More
    backedges alone do not predict a speedup. Darwin release `__text`
    grew by 1,164 bytes at every width, from 21,736 to 22,900 bytes at
    256. The growth and extra branches are possible costs on short
    paths. No isolated cause for those regressions was established.

    The direct worker matched both spans on 128 captured frames at
    four lengths under nine conditions and on every byte in three
    transition states. With ASan and UBSan, 483,160 full states at
    budgets 0–256 matched repeated single turns from the previous
    compiler. A deliberately short guard ran 26 turns at limit 14.
    The checker rejected it and a changed classification threshold.
    Ordinary and optimized dispatch agreed on 1,678,959 FIFO turns in
    2,922 cases covering cancellation, typed failures, checked faults,
    shortening and restoration. The comparison detected unfair
    dispatch and broken restoration. All 288 paired monitor profiles
    matched, including physical counters and site visits.

    Both versions passed the existing [allocation proof](ADAMAS_SCHEDULER_CHANNELS_SDD.md#scope-of-no-alloc)
    and import checks on 240 ordinary and profile objects combined.
    Heap observers with positive controls detected no allocation or
    release inside the Adamas exports. All 49 Linux clients passed
    under x86-64 and AArch64 QEMU in debug and release. The local
    Darwin manifest matched the installed linker's digest. The proof
    excludes hosts, diagnostic copies, Go and Rust. Timings cover one
    shared Darwin host with ready inputs. Recheck after changes to the
    compiler, scheduler, toolchain, workload or machine.

    Next isolate the cost of updating the resumable frame on local
    paths. Test delaying a store only where every stopping point,
    checked failure, trace and rollback observes the original state.
    Keep short-read latency and code size as counterchecks.

<a id="frame-updates"></a>

25. **Publish the next instruction at the end of a private span.**
    In `fba8d178` every private turn wrote the task's program counter
    (PC). The next turn checked the first error even after a jump or
    copy. The [new lowering](ADAMAS_SCHEDULER_SDD.md#publishing-the-resume-point)
    keeps the PC local until a nonempty span stops. It checks for a
    pending error on entry and checks each operation that can fail
    immediately after executing it. Both dispatchers render the same
    branch or operation. Suspension, cancellation, typed errors, FIFO
    order, checkpoints and quantum lengths keep their existing rules.

    At 256-byte read capacity, replaying the Darwin LLVM 22.1.8 pipeline
    on the captured C reproduced the original and new machine text byte
    for byte. Separate untimed copies counted executed stores after O2.
    The medians below use the same 24 full inputs as the profile check.
    They cover `ad_span`, including retries, and exclude callees and
    checkpoint restoration. Count local words in units of 32 bits.
    Row medians need not add up. LLVM can merge or split machine stores.

    | Measurement | Previous | New |
    | --- | ---: | ---: |
    | PC stores per report | 14,686.5 | 94 |
    | Local words written per report | 6,880.5 | 6,263.5 |
    | All observed frame stores per report | 21,566.5 | 6,357 |
    | Direct PC store sites in ARM64 code | 88 | 1 |
    | Darwin release text, bytes | 22,900 | 21,568 |

    Static sites use the task base register and a constant offset.
    That count excludes aliases. Text shrank by 1,332 bytes at all 12
    widths. Dynamic PC stores fell on every full input.

    Measure the two changes separately at 256 bytes. Start with
    the previous generated C. Applying both changes must reproduce
    the candidate source byte for byte. Build all four versions through
    the same LLVM pipeline. Each ran 48 balanced rounds using the same
    24 input groups twice. Each round has four warmups and 24 timed
    calls per version. These are complete reports on ready sockets.

    | Change | Median µs | Paired time saved | Wins vs previous |
    | --- | ---: | ---: | ---: |
    | Previous | 19.64 | — | — |
    | Delay the PC write | 18.33 | 6.43% | 41/48 |
    | Check only entry and fallible operations | 18.07 | 7.90% | 41/48 |
    | Both | 17.47 | 11.23% | 39/48 |

    Adding only the delayed write to the revised error checks saved
    another 3.55% in paired rounds. Adding the revised checks to the
    delayed write saved 5.02%. Both affect the generated branches,
    register use and layout. The percentages are not additive and
    do not establish a cycle cost per store.

    Repeat the bounded ten-byte comparison from step 24 using
    frames captured from the baseline monitor. In one Apple Clang 21
    diagnostic binary the previous span took 4.294 ns/byte, the new
    span 2.447 and direct C 1.817. The new span saved a paired 43.13% in this loop
    (384/384 wins). The direct loop only supports complete slices.
    It cannot replace a resumable span at arbitrary turn limits.

    In two separate release series on a shared M2 Max running macOS
    26.7.3, each report consumed four ready local streams of 256 bytes
    each. Go 1.27.5 used one processor and Rust 1.100.1 used single-thread
    Tokio 1.55.1. The repeat reused the binaries and inputs. Each series
    measured 27,648 calls over 12 widths and four arms. Times in µs
    are medians of 24 balanced round medians with four warmups and
    24 measured calls per arm. Savings use paired round reductions.

    | Read B | Previous | New | Go | Rust | Saved | Repeat saved |
    | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
    | 1 | 400.79 | 393.98 | 301.47 | 398.35 | 1.21% | 1.68% |
    | 2 | 217.34 | 211.91 | 152.93 | 198.47 | 2.42% | 1.66% |
    | 3 | 158.28 | 154.35 | 105.55 | 139.25 | 3.40% | 2.28% |
    | 4 | 123.45 | 119.85 | 80.69 | 96.72 | 2.71% | 3.37% |
    | 8 | 77.00 | 71.93 | 46.41 | 47.96 | 4.56% | 4.47% |
    | 16 | 49.49 | 46.44 | 29.44 | 30.31 | 6.24% | 6.19% |
    | 24 | 40.58 | 38.07 | 23.98 | 23.98 | 7.34% | 6.54% |
    | 32 | 35.46 | 32.33 | 19.84 | 19.90 | 7.76% | 8.82% |
    | 64 | 25.88 | 23.94 | 16.34 | 14.42 | 9.46% | 9.89% |
    | 128 | 22.96 | 20.45 | 13.93 | 13.26 | 11.09% | 11.35% |
    | 255 | 21.73 | 20.19 | 13.07 | 12.11 | 9.09% | 11.13% |
    | 256 | 20.15 | 17.91 | 11.59 | 11.58 | 11.74% | 12.05% |

    Both series improved at every measured width. At one byte the
    monitor still needed 1,024 reads per report. Adamas took slightly
    less time than Rust there in both series. Go remained faster at
    all widths and Rust at every other width. At 256 bytes the median
    read count was four. The new version won 22/24 paired rounds in
    the first series and 21/24 in the repeat, yet still took about
    1.55 times as long as Go in both. These results cover ready local
    streams on one shared machine with background activity.

    ASan and UBSan checked 718,572 full stop states against single
    turns of the previous span at limits 0–256. Missing the entry guard
    allowed a turn after an earlier error. Removing the read or overflow
    check let the next operation run, changing PC 63 to 64 or 69 to 70.
    Corrupting a saved PC, a local word or the classification threshold
    also failed. The FIFO comparison matched 1,678,959 turns in 2,922
    cases, including cancellation, typed failure, competing faults,
    shorter checkpoints and restoration. It rejected unfair dispatch
    and skipped restoration.

    All 288 pairs of monitor profiles matched, including site hits
    and physical counters. The [allocation proof](ADAMAS_SCHEDULER_CHANNELS_SDD.md#scope-of-no-alloc)
    and import audits covered 240 ordinary and profiled objects for
    both compilers. Darwin observers with positive controls detected
    no heap allocation or release in the exports. All 49 Linux clients
    passed under x86-64 and AArch64 QEMU in debug and release. Only
    the installed linker digest differed in the local Darwin manifest.
    Hosts, diagnostics, Go and Rust are outside the Adamas proof.

    Local writes remained the largest part of the observed frame traffic.

<a id="loop-local-writes"></a>

26. **Defer scalar frame writes inside repeated private loops.**
    In `aef860f0` the PC was already local, but the monitor repeatedly
    wrote the same four words before the scheduler could observe them.
    The [new lowering](ADAMAS_SCHEDULER_SDD.md#deferring-loop-local-writes)
    selects repeated scalar destinations from the graph. It pins indirect
    and aggregate destinations, shares the mapping across nested backedges
    and restores the complete frame before a guarded turn, checked failure
    or handoff. It keeps the FIFO policy, 32–256 turn budgets, cancellation
    boundaries, trace, ABI and checkpoint format.

    For the same 24 full inputs at read capacity 256, both Darwin arm64
    release text sections reproduced byte for byte through LLVM 22.1.8.
    Untimed instrumentation after O2 counted executed 32-bit word writes
    in `ad_span`, including retries. The inclusive rows also cover
    `ad_buffer_get` and `ad_copy` called from that span. Neither scope
    includes checkpoint restoration. Machine instructions can merge
    or split writes. Independent medians need not add up.

    | Median per report | Previous | New |
    | --- | ---: | ---: |
    | Bad streak, slot 4 | 1,037 | 172 |
    | Good streak, slot 5 | 1,037 | 172 |
    | Byte index, slot 8 | 1,040 | 177 |
    | Arithmetic and branch scratch, slot 10 | 2,995.5 | 417 |
    | Direct local words | 6,263.5 | 1,093 |
    | Local words including both helpers | 7,295.5 | 2,124 |
    | PC writes | 94 | 94 |

    Direct local writes fell on all 24 full inputs, by 82.55% at the
    median. With both helpers the reduction was 70.89%. Buffer reads
    still wrote a median of 1,032 words. At the same capacity, truncating
    the first input to one byte per stream increased direct writes from
    59 to 63. An early exit can publish unchanged words. The Darwin
    text section grew by four bytes at each measured capacity.

    In a separate Apple Clang build, both generated spans processed
    the same ten-byte slices as a checked direct C worker. The median
    ns/byte was 2.330 before, 2.222 after and 1.747 for direct C.
    The paired saving was 4.38% over 384 blocks with 383 wins. Median
    absolute differences between mirrored repetitions were 0.016–0.017
    ns/byte. This test excludes scheduling, socket calls and frame
    preparation. Direct C has no arbitrary intermediate stop obligation.

    Repeat the [regional monitor](#read-width-study) on a shared M2 Max,
    macOS 26.7.3, four ready socket pairs with 256 bytes each. All arms
    use the same inputs at each read capacity. Go 1.27.5 uses `GOMAXPROCS=1`,
    Rust 1.100.1 uses Tokio 1.55.1 on one thread. Each series has
    27,648 timed reports across four arms and 12 capacities. Times in
    µs are medians of 24 round medians in the first series. Savings are
    median paired reductions in elapsed time, with negative values for
    regressions. The repeat reused the same binaries and inputs.

    | Read B | Previous | Adamas | Go | Rust | Saved | Repeat |
    | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
    | 1 | 381.85 | 383.36 | 293.10 | 388.70 | -0.41% | -0.17% |
    | 2 | 208.46 | 208.24 | 150.93 | 204.08 | -0.12% | -0.25% |
    | 3 | 150.43 | 150.50 | 106.15 | 135.03 | ≈0% | -0.12% |
    | 4 | 119.97 | 119.61 | 82.06 | 101.50 | -0.05% | -0.05% |
    | 8 | 74.03 | 74.51 | 43.58 | 50.64 | -0.48% | -0.29% |
    | 16 | 49.43 | 49.59 | 33.62 | 33.33 | -0.27% | -0.15% |
    | 24 | 41.11 | 41.16 | 21.90 | 26.07 | ≈0% | ≈0% |
    | 32 | 35.61 | 35.56 | 19.97 | 21.81 | 0.26% | 0.61% |
    | 64 | 26.97 | 26.52 | 13.75 | 16.28 | 1.66% | 1.23% |
    | 128 | 22.24 | 21.89 | 14.42 | 13.49 | 1.45% | 1.68% |
    | 255 | 21.93 | 21.58 | 14.50 | 13.48 | 1.67% | 1.80% |
    | 256 | 18.89 | 18.71 | 12.93 | 11.98 | 1.05% | 0.78% |

    Both series show a small benefit at 32–256 bytes. At 256 bytes the
    new version won 20/24 and 19/24 rounds, yet still took 1.45 times
    as long as Go and 1.56 times as long as Rust in the first series.
    At 1–16 bytes the measured penalty reached 0.48%. At one byte
    Adamas remained slightly faster than Rust, with 1,024 reads per
    report. Go led at every width. A separate generated-C experiment
    tested the loop condition before loading the four words. It gained
    less than 0.1% at one byte and lost time at 8, 16, 64 and 256 in
    both trials. Keep the simpler entry. These are local observations,
    sensitive to host load, compiler layout and workload.

    ASan and UBSan checked 718,572 complete states at budgets 0–256.
    Separate tests covered 78,642 arbitrary entries, 1,799 focused fast
    cases and six rollback trials. Suppressing the index write on a short
    tail or the destination write on a fault broke equivalence. The
    tests also rejected missing error guards, stale locals, unfair
    dispatch and omitted rollback. All 1,678,959 FIFO turns in 2,922
    cases and all 288 profile pairs matched, including cancellation,
    typed failures, competing faults, retries and logical site counts.

    The [allocation proof](ADAMAS_SCHEDULER_CHANNELS_SDD.md#scope-of-no-alloc)
    and import audits passed for all 240 ordinary and profiled Adamas
    objects across both compilers. Darwin heap observers with positive
    controls recorded no allocation or release inside the exports.
    The local Darwin manifest changed only the installed linker digest.
    All 49 Linux clients passed on x86-64 and AArch64 under QEMU in
    debug and release. Hosts, diagnostics, Go and Rust are outside the
    proof. Repeat the checks after changes to the lowering, runtime,
    tools, benchmark or machine.

    Next isolate the cost of the checked buffer read and its indirect
    destination. Preserve the exact failed-read state, per-turn counters
    and fault ordering. Use short reads as a regression control.

<a id="private-buffer-reads"></a>

27. **Inline checked private buffer reads and keep the byte local.**
    Compared with `5b314969`, [private turns](ADAMAS_SCHEDULER_SDD.md#checked-private-buffer-reads)
    expose the destination as a literal operand. The existing loop
    pass can now promote it. Each load checks the actual read prefix.
    On failure the previous value survives, the turn counts and the
    signed index reaches the same error boundary. Ordinary dispatch
    still validates the destination slot. Range copies stay pinned.

    In the 256-byte [monitor](#read-width-study) the old Darwin arm64
    helper already used a constant store offset. The two call sites
    in the optimized private span still paid for an out-of-line call
    with its own stack protection. Both sites disappeared. Across 24
    full inputs the median number of calls from that span fell from
    1,032 to zero. Counting only direct local writes gives a misleading
    increase from 1,093 to 1,257.5 words. Including helper writes gives
    2,124 to 1,257.5, down 40.80%. Median PC writes stayed at 94.
    These are executed 32-bit word writes in instrumented optimized IR,
    including retries and excluding checkpoint restoration. They do
    not count retired machine instructions. Both uninstrumented text
    sections matched the production objects. Code size grew by 188
    bytes at every width.

    Two separate 48-round trials at 256 bytes compared four generated
    C variants. The first and third reproduced the release endpoints.
    Savings below are paired reductions against the preceding row.
    Counts include helpers. All per-slot counts agreed within each
    pair with the same publication policy on the 24 full inputs.

    | Read path | Median words | First µs | Saved | Repeat saved |
    | --- | ---: | ---: | ---: | ---: |
    | Previous helper | 2,124 | 17.33 | — | — |
    | Inline, write to frame | 2,124 | 16.33 | 6.24% | 4.65% |
    | Inline, keep local | 1,257.5 | 15.95 | 2.58% | 2.15% |
    | Check once at loop entry | 1,257.5 | 15.44 | 2.73% | 2.84% |

    The last row is diagnostic only. This specific loop checks a
    nonnegative starting index and a limit inside the live prefix at
    entry, with a checked fallback. Its only backedge increments the
    index with overflow checking. The base, prefix and limit stay
    fixed. This compiler version had no proof of those conditions.
    [Step 28](#loop-prefix-proof) implements a bounded proof.
    The comparisons include changes in code layout and optimization.
    They cannot isolate a branch instruction or an exact call cost.

    In a separate Apple Clang comparison of hot ten-byte slices,
    the old span, new span and direct C worker took 2.300, 2.270 and
    1.801 ns/byte. The worker retained the old checked helper and
    handles complete slices only. The paired saving was 1.16% with
    294 wins in 384 blocks. The absolute difference is close to the
    0.026–0.030 ns/byte median gaps between mirrored repetitions.
    This test excludes sockets, scheduling and frame preparation.

    Repeat the four-reader comparison on a shared M2 Max running
    macOS 26.7.3. Each socket pair had 256 bytes ready. Go 1.27.5
    used one processor and Rust 1.100.1 used Tokio 1.55.1 on one
    thread. Each series timed 27,648 reports in 24 balanced rounds
    per width. Times in µs are medians of first-series round medians.
    Savings use within-round ratios against the previous compiler.
    The repeat reused the same inputs and binaries.

    | Read B | Previous | Adamas | Go | Rust | Saved | Repeat |
    | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
    | 1 | 400.56 | 400.58 | 302.45 | 406.69 | 0.38% | 0.05% |
    | 2 | 217.78 | 214.80 | 154.95 | 206.07 | 1.09% | 0.30% |
    | 3 | 153.42 | 152.27 | 106.79 | 137.48 | 0.96% | 0.44% |
    | 4 | 122.37 | 121.72 | 85.42 | 99.42 | 0.28% | 1.75% |
    | 8 | 73.04 | 71.80 | 46.96 | 48.11 | 1.53% | 1.76% |
    | 16 | 47.93 | 47.57 | 29.30 | 30.05 | 2.91% | 2.32% |
    | 24 | 37.94 | 35.78 | 23.89 | 23.01 | 4.82% | 3.95% |
    | 32 | 31.27 | 30.08 | 20.96 | 19.68 | 4.39% | 5.20% |
    | 64 | 24.33 | 22.34 | 15.64 | 14.88 | 6.15% | 5.82% |
    | 128 | 20.64 | 18.70 | 14.32 | 12.76 | 7.88% | 6.15% |
    | 255 | 21.02 | 19.29 | 14.36 | 14.10 | 9.36% | 6.62% |
    | 256 | 17.64 | 16.40 | 12.60 | 11.81 | 6.68% | 8.28% |

    At 256 bytes the new compiler won 19/24 and 21/24 rounds.
    The monitor still took 1.30 times as long as Go and 1.39 times
    as long as Rust in the first series. At one byte it performed
    1,024 reads and won only 13/24 and 12/24 rounds against the
    baseline. There is no clear improvement there. Results depend
    on host load, code placement and the workload.

    ASan and UBSan matched 718,572 complete states at budgets 0–256,
    plus 78,642 arbitrary entries, 1,799 focused loop cases, seven
    rollback trials, 11,808 prefix comparisons and 729 destination
    cases. Controls detected a clobbered byte, an incorrect index,
    a read into reserved but unfilled space and a store into the
    live index. All 1,870,335 FIFO turns in 3,882 cases and all 288
    paired profiles matched, including cancellation, typed failures,
    competing errors and retry counts.

    Both compilers passed the [allocation checks](ADAMAS_SCHEDULER_CHANNELS_SDD.md#scope-of-no-alloc)
    and import audits for 240 Adamas objects in total. The new
    [negative test](../spec/native/adamas_scheduler_linux_spec.cr)
    inserted `malloc` in the pre-optimization span and blocked
    publication. Darwin heap observers with positive controls saw
    no allocations or frees inside the exports. The local manifest
    changed only the installed linker digest. All 49 Linux clients
    passed under QEMU on x86-64 and AArch64 in debug and release.
    Diagnostics, hosts, Go and Rust remain outside the proof. Repeat
    the checks after changes to lowering, runtime, tools or workload.

    Next test a compiler proof of the read prefix across a private
    loop. Reject a changing bound, buffer refill, signed wraparound
    or a side entry that bypasses the guard. Keep the checked fallback
    and compare short reads, all stop states and full report latency.

<a id="loop-prefix-proof"></a>

28. **Prove the live read prefix on entry to a private loop.**
    The [compiler](../src/adamas_v2/native/scheduler/prefix.cr)
    now checks the loop edges, scalar operands and write sets. A direct
    load requires a strict signed comparison, a matching first read,
    an invariant upper bound and a nonnegative index preserved by
    checked unit increments. A fast predecessor from another loop
    could bypass the guard. Such a loop keeps the checked load.
    A failed [entry check](ADAMAS_SCHEDULER_SDD.md#guarding-a-private-read-loop)
    resumes the ordinary header. It cannot report a fault before the
    offending byte is actually requested.

    The generated 256-byte monitor matched the previous experimental
    C variant byte for byte. The only changes from `38328c19` in
    that generated file were the entry guard and the first load in the
    fast loop. Darwin release text grew from 21,760 to 21,776 bytes.
    Optimized IR instrumentation found identical frame traffic on all
    24 full inputs, including retries. Median writes were 94 program
    counters and 1,257.5 local words per report.

    An untimed copy counted attempts, including speculative work,
    on 24 inputs per width. Each capture first reproduced the timed
    object. At 256 bytes, 22,425 of 24,787 loads used the proof after
    1,685 entry checks. At one byte, 12,663 entry checks covered zero
    direct loads. In that build the first iteration ran on the checked
    path, and a backedge could reach a loop that was already finished.

    The [refusal tests](../spec/native/adamas_scheduler_linux_spec.cr)
    cover non-strict comparisons, another index, decrement, mutation
    on one arm, a changing bound, refill and an incoming fast edge.
    The [hosted test](../spec/native/adamas_scheduler_buffer_bounds_spec.cr)
    also checks an empty negative range and partial prefixes. Across
    9,822 cases, all 2,191,398 FIFO turns matched ordinary execution,
    including cancellation, typed outcomes and competing errors.
    A new 5,940-case subset observed direct reads, checked failures
    and an early break before an invalid upper bound. ASan and UBSan
    matched 718,572 states at budgets 0–256, 78,642 arbitrary entries,
    2,056 range cases, seven rollbacks, 11,808 checked reads and 729
    destination cases. Twelve deliberate faults were detected.

    Both versions passed the [allocation and import checks](ADAMAS_SCHEDULER_CHANNELS_SDD.md#scope-of-no-alloc)
    for 240 Adamas objects in total. An injected pre-optimization
    `malloc` in the guarded span blocked publication. The Darwin heap
    observer with a positive control saw no allocations or frees inside
    either export. All 288 paired profiles matched. All 49 Linux clients
    passed on x86-64 and AArch64 under QEMU in debug and release.
    The local Darwin manifest used the installed linker digest. The
    host, diagnostics, Go and Rust remain outside the allocation proof.

    For the isolated comparison, replay complete ten-byte slices from
    captured frames using Apple Clang 21. With setup, sockets and the
    scheduler outside the clock, the previous span took 2.166 ns/byte,
    the guarded span 1.942 and the direct C worker 1.885. The median
    paired reduction was 9.76% with 370 wins in 384 blocks. The direct
    worker only accepts complete slices. These times cannot be
    subtracted from the full release timings.

    Release medians in µs per report on a shared Apple M2 Max, macOS
    26.7.3. Four preloaded local socket pairs carry 256 bytes each.
    Vary only the read capacity. Go 1.27.5 uses one processor and Rust
    1.100.1 uses Tokio 1.55.1 on one thread. Each series contains
    27,648 timed reports in 24 balanced rounds per width. Times are
    medians of round medians for the first series. Savings are the
    median of paired reductions versus the previous compiler in each
    series. The repeat reused the binaries and inputs.

    | Read B | Previous | Adamas | Go | Rust | Saved | Repeat |
    | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
    | 1 | 382.45 | 382.42 | 292.80 | 423.69 | -0.01% | -0.05% |
    | 2 | 207.92 | 207.09 | 150.76 | 195.70 | 0.48% | 0.39% |
    | 3 | 149.98 | 149.85 | 104.73 | 136.00 | 0.09% | 0.15% |
    | 4 | 119.28 | 118.98 | 82.47 | 101.38 | 0.12% | 0.04% |
    | 8 | 73.24 | 73.28 | 43.46 | 50.57 | -0.09% | 0.04% |
    | 16 | 48.33 | 48.15 | 33.46 | 33.46 | 0.43% | 0.58% |
    | 24 | 39.93 | 39.62 | 22.26 | 26.06 | 0.78% | 0.63% |
    | 32 | 34.10 | 33.85 | 20.06 | 21.78 | 0.70% | 0.94% |
    | 64 | 24.96 | 24.48 | 13.81 | 16.36 | 1.75% | 2.02% |
    | 128 | 19.97 | 18.99 | 14.33 | 13.53 | 2.58% | 2.21% |
    | 255 | 18.96 | 18.70 | 14.39 | 13.54 | 1.76% | 1.75% |
    | 256 | 17.70 | 17.56 | 12.53 | 12.02 | 0.82% | 1.53% |

    The largest paired reductions were at 128 bytes, with 21/24 and
    20/24 wins. At 256 bytes, the two series gave 15/24 and 17/24
    wins. This smaller effect was below the earlier diagnostic estimate.
    In the first series at 256, Adamas took 1.40 times as long as Go
    and 1.46 times as long as Rust. One-byte reads showed no improvement.
    Repeat after changes to the lowering, runtime, toolchain, workload
    or host. These local sockets do not measure network latency.

    [Step 29](#private-checkpoints) measures and bounds the checkpoint
    copy on both short and long spans.

<a id="private-checkpoints"></a>

29. **Bound private checkpoints.** The [compiler](../src/adamas_v2/native/scheduler/backend.cr)
    takes one interval covering all private writes in the program.
    The [scheduler](../src/adamas_v2/native/scheduler/quantum.c) saves
    the PC and that interval before each trial. Any other word is
    unchanged on success, shortening or failure. The
    [proof](ADAMAS_SCHEDULER_SDD.md#private-checkpoints) includes
    aggregate copies, loop exits and destinations written before an
    error. The [regression](../spec/native/adamas_scheduler_linux_spec.cr)
    checks an empty interval, a checked destination after a join and
    a tuple ending at word 63.

    Compared with `9f3da691`, the four-feed monitor saves words 2–28
    instead of 0–63. Each save or restore moves 108 local bytes, down
    from 256. The four ordinary checkpoint slots occupy 480 bytes,
    down from 1,088. This excludes the rest of the stack. Darwin
    release text grew by 52 bytes at every width. An untimed probe
    first reproduced each timed object and then counted every save
    and restore, including retries. Both counts matched for all 288
    paired inputs. For 24 reports with one-byte reads, 80,151 saves
    and 23,395 restores copied 11,182,968 local bytes, down from
    26,507,776.
    At 256 bytes, 2,189 saves and 218 restores copied 259,956 bytes,
    down from 616,192. These are logical bytes, excluding the PC.

    Across 13,350 cases all 4,072,491 FIFO turns matched ordinary
    dispatch, including cancellation, typed outcomes and competing
    errors. ASan and UBSan checked 777 captured-code cases, including
    720 faults, 480 in later lanes and 144 after earlier commits.
    In 360 cases the test overwrote every saved word before rollback.
    The tests caught all four mutations that shifted or shortened
    a save or a restore.

    The [no-allocation checks](ADAMAS_SCHEDULER_CHANNELS_SDD.md#scope-of-no-alloc)
    and import audits passed for 240 Adamas objects across both versions.
    Injecting `malloc` into the span, group or restore helper blocked
    publication. The Darwin observer detected a positive control and
    no allocation or free inside the measured exports. All 288 matched
    profiles agreed. The local Darwin manifest used the installed
    linker digest. Hosts, diagnostic builds, Go and Rust are outside
    this proof. The 42-file regression run passed 692 examples.
    Under load, the first x86-64 debug QEMU run failed the real-time
    deadline test. That object was byte-identical across compilers.
    An unchanged rerun passed all 49 clients for both Linux targets
    in debug and release. The cause of the first failure is unconfirmed.

    In 96 paired trials on four hot frames, one save took 4.772 ns
    per task before and 2.040 ns after. Saving and immediately restoring
    took 8.172 and 6.268 ns. Both changes won 96/96 pairs. A separate
    test replayed one four-task group from the same captured state for
    each version.
    The clock includes admission, checkpointing and private work.
    The first row starts with a limit of 32 and commits two turns per
    task. Later rows reach their limits. Compare within a row because
    each length starts from different states. These diagnostics exclude
    I/O and cannot be subtracted from the release timings.

    | Turns per task | Previous ns | New ns | Paired saving | Wins |
    | ---: | ---: | ---: | ---: | ---: |
    | 2 | 41.46 | 30.74 | 25.90% | 24/24 |
    | 32 | 64.39 | 59.67 | 7.18% | 24/24 |
    | 64 | 74.52 | 72.22 | 3.71% | 24/24 |
    | 128 | 100.62 | 98.43 | 2.13% | 23/24 |
    | 256 | 166.59 | 163.31 | 1.11% | 23/24 |

    Release medians in µs per report on a shared Apple M2 Max running
    macOS 26.7.3. Each of four preloaded socket pairs carries 256 bytes.
    Go 1.27.5 uses one processor. Rust 1.100.1 uses Tokio 1.55.1 on one
    thread. Each series timed 27,648 reports in 24 balanced rounds per
    width. Times are medians of the first series' round medians.
    Savings use the median paired reduction within each series, which
    can differ in sign from the change in separate medians. The repeat
    reused the same binaries and inputs.

    | Read B | Previous | Adamas | Go | Rust | Saved | Repeat |
    | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
    | 1 | 387.56 | 387.33 | 298.80 | 405.61 | 0.43% | 0.36% |
    | 2 | 210.34 | 209.45 | 152.80 | 202.67 | 0.68% | 0.97% |
    | 3 | 149.96 | 149.72 | 105.80 | 136.21 | 0.60% | 0.49% |
    | 4 | 120.17 | 120.04 | 82.48 | 100.33 | 0.56% | 0.37% |
    | 8 | 71.98 | 71.11 | 45.36 | 47.80 | 0.22% | 0.76% |
    | 16 | 46.73 | 47.64 | 29.21 | 33.17 | 0.89% | 0.45% |
    | 24 | 37.22 | 35.61 | 22.81 | 22.84 | 1.08% | 0.58% |
    | 32 | 30.03 | 31.77 | 20.00 | 21.74 | -0.25% | 0.64% |
    | 64 | 23.32 | 22.98 | 15.12 | 15.86 | 0.45% | 1.19% |
    | 128 | 18.62 | 18.20 | 13.36 | 12.86 | 0.84% | 0.81% |
    | 255 | 18.61 | 18.34 | 13.57 | 13.17 | -0.50% | 0.70% |
    | 256 | 17.20 | 16.95 | 11.61 | 11.99 | 0.58% | 0.19% |

    Ten widths had positive paired medians in both series. At 32 and
    255 bytes the direction changed. At 256 bytes only 13 of 24 pairs
    favored the new version in each series. In the first series Adamas
    took 1.46 times as long as Go and 1.41 times as long as Rust there.
    The smaller copy is repeatable in isolation. A uniform release
    speedup is unproven.
    Repeat after changes to lowering, runtime, toolchain, host or
    workload. The ready sockets do not measure network latency.

    [Step 30](#regional-checkpoints) measures the remaining local
    copy cost by entry PC.

<a id="regional-checkpoints"></a>

30. **Select private checkpoints by entry PC.** The
    [analysis](../src/adamas_v2/native/scheduler/checkpoints.cr)
    tries a single cut through the final program. Neither branch of a
    private transition may cross it in either direction. Include all
    shared loop publications at every fast entry. Keep the whole
    interval unless both sides shrink. The
    [runtime](../src/adamas_v2/native/scheduler/quantum.c) uses the
    saved PC for both copies. The [proof](ADAMAS_SCHEDULER_SDD.md#private-checkpoints)
    covers visible exits, failure destinations, retries and cycles.
    The [regression](../spec/native/adamas_scheduler_linux_spec.cr)
    distinguishes a legal cut, a crossing jump and a shared loop flush.
    On 10,000 synthetic graphs the emitted intervals matched exhaustive
    enumeration of private cuts, with 936 splits and 9,064 fallbacks.

    Relative to `42274dea` the four-feed monitor splits at PC 49.
    Readers save slots 2–10, the coordinator 5–28, previously 2–28
    for both. The coordinator can change only slots within 21–28,
    but the analysis retains even self copies at slots 5–20.
    Four unprofiled checkpoint slots occupy 448 bytes instead of 480.
    Darwin release text grew by 92 bytes at all 12 widths.

    A separate traversal of the generated C followed every private
    successor up to a visible boundary or failure. PC 49 can change
    seven words before reaching read 55, exit 95 or a failure. PC 61
    reaches a cycle. Across 288 matched inputs, 259,417 of 291,978
    copies started at PCs with nine possible destinations. At 2,138
    copies no local could change. There were 232,803 saves and 59,175
    restores, including retries. Per-input selector counts matched
    the independent PC histograms. Local payload fell from 31,533,624
    to 10,614,888 bytes (66.34%). A separate interval for every PC
    would predict 9,695,176 bytes before accounting for selection.
    These sums exclude PCs, padding and cache traffic.

    All 5,461,336 logical FIFO turns across 16,878 cases agreed with
    ordinary dispatch, including cancellation, typed outcomes and
    competing errors. The split fixture covered both ranges, shortened
    trials and overflow. ASan and UBSan checked 805 full-state cases,
    including 298 mixed cases and 36 faults after earlier commits.
    Ten mutations of the copy bounds, mappings and selectors were
    detected. The 42-file run passed 693 examples and the five
    profile tests passed. All 49 clients passed under QEMU on both
    Linux targets in debug and release.

    The compiler's [allocation checks](ADAMAS_SCHEDULER_CHANNELS_SDD.md#scope-of-no-alloc)
    and import audits covered 240 objects across both versions.
    Injected `malloc` in the span, group or restore helper blocked
    publication. The Darwin heap observer detected its positive control
    and no allocation or release inside the checked exports. All 288
    paired profiles agreed. Only the installed linker digest changed
    in the local Darwin manifest. Hosts, diagnostics, Go and Rust are
    outside the allocation proof.

    Across 96 pairs on four hot synthetic frames, saving one reader
    took 1.978 ns before and 1.119 ns after. Saving and immediately
    restoring it took 6.233 and 2.722 ns. A diagnostic fixed nine-word
    copy with the same layout took 0.859 ns per save. Selection and
    code generation together cost a paired 0.273 ns against that control.
    Saving a coordinator **regressed** from 1.982 to 2.417 ns in all
    96 pairs. Alternating the two kinds took 1.979 and 1.618 ns.
    There were only 864 coordinator-range saves among 232,803 here.
    The tradeoff may reverse on workloads dominated by that range.

    In a separate replay, copying both ranges forward let LLVM 22
    merge the tails into indexed loads and stores on arm64. Reversing
    only the low-PC save left two 16-byte copies and a four-byte copy
    at constant offsets for the readers. The table compares each
    variant with its own baseline on the same 24 inputs at width 256.
    Times in ns cover a four-task group including admission, copying
    and computation. Two turns result from shortening a limit of 32.
    Each row starts from different states. These diagnostic times
    cannot be subtracted from the full monitor timings.

    | Turns per task | Previous ns | New ns | Saved | Wins | Both forward, saved |
    | ---: | ---: | ---: | ---: | ---: | ---: |
    | 2 | 31.80 | 27.63 | 12.90% | 24/24 | 3.47% |
    | 32 | 60.71 | 58.35 | 4.13% | 24/24 | 1.23% |
    | 64 | 72.19 | 71.21 | 1.37% | 23/24 | -1.94% |
    | 128 | 100.59 | 99.63 | 0.80% | 23/24 | -1.39% |
    | 256 | 167.54 | 165.46 | 0.51% | 22/24 | -0.93% |

    Release time in µs per report on a shared Apple M2 Max running
    macOS 26.7.3. Each of four ready socket pairs carries 256 bytes.
    All capacities use `read_into`, including one byte. Go 1.27.5 uses
    one processor. Rust 1.100.1 uses Tokio 1.55.1 on one thread.
    Each series timed 27,648 reports in 24 balanced rounds per width.
    Times are medians of round medians from the first series. Savings
    are median paired reductions within each series. The repeat reused
    the same binaries and inputs.

    | Read B | Previous | Adamas | Go | Rust | Saved | Repeat |
    | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
    | 1 | 386.86 | 381.17 | 299.76 | 399.58 | 1.57% | 1.47% |
    | 2 | 208.23 | 204.34 | 151.07 | 205.35 | 1.34% | 1.32% |
    | 3 | 150.67 | 148.52 | 105.66 | 144.69 | 1.34% | 1.24% |
    | 4 | 119.02 | 117.93 | 80.96 | 102.06 | 1.82% | 1.89% |
    | 8 | 73.12 | 72.16 | 45.18 | 51.00 | 1.80% | 1.81% |
    | 16 | 47.76 | 47.64 | 29.47 | 33.27 | 0.80% | 1.20% |
    | 24 | 39.30 | 38.91 | 22.12 | 26.41 | 1.01% | 1.44% |
    | 32 | 33.64 | 33.14 | 19.20 | 22.09 | 1.43% | 1.23% |
    | 64 | 24.27 | 23.96 | 14.53 | 16.40 | 0.87% | 0.86% |
    | 128 | 18.95 | 18.79 | 12.46 | 13.54 | 0.73% | 0.41% |
    | 255 | 18.95 | 18.40 | 12.92 | 13.55 | 1.53% | 0.17% |
    | 256 | 17.32 | 17.17 | 11.36 | 12.08 | 0.44% | 1.07% |

    All 12 paired medians improved in both series. The smallest
    repeat gain at 255 bytes won only 13 of 24 pairs. At 256 bytes
    the new version won 15 and 18 pairs and took 1.51 times as long
    as Go and 1.42 times as long as Rust in the first series.
    These measurements do not establish a speedup for every program,
    host or toolchain. Repeat after changes to any of them. Ready
    sockets exclude network latency.

    At 256 bytes a median report commits 14,526 turns in 22 groups
    and enters the dispatcher 34 times. [Step 31](#index-increment)
    measures the work inside these spans.

<a id="index-increment"></a>

31. **Bound the next index increment.** The [loop proof](ADAMAS_SCHEDULER_SDD.md#proving-the-index-increment)
    covers the single literal index advance after a guarded byte
    load. The [emitter](../src/adamas_v2/native/scheduler/backend.cr)
    keeps the temporary and the assignment on their original turns.
    The ordinary dispatcher, direct resumptions and failed guards all
    retain the checked addition. The [regressions](../spec/native/adamas_scheduler_linux_spec.cr)
    include two advances, a changed bound, another loop using the
    same slot, and injection of an allocator into the private body.

    Against `71b89baf`, the width-256 monitor changes only the fast
    copy of PC 87. Replacing the overflow intrinsic by a plain
    addition while keeping the error test produced a byte-identical
    Darwin release object. LLVM 22 already folded the overflow check.
    Omitting the subsequent error test as well removes a load and
    conditional branch on that path. The full private function shrinks
    from 1,145 to 1,140 instructions. Both objects still contain 16
    conditional branches on the overflow flag in that function.

    The [direct worker](#private-instruction-cost) now implements a
    checked tail that can pause after any individual turn. A separate
    diagnostic compiled the prior span, plain addition alone, both
    changes and two hand-written workers together. On 16 sampled
    frames, six lengths, fault variants and side entries, all budgets
    from 0 through 256 gave 1,143,136 matching comparisons of turns,
    runtime and checkpoint state in each of optimized and sanitized
    builds. This control measures private computation before any
    scheduler rollback or I/O.

    A second ASan/UBSan check compared the generated spans with
    single-turn execution across 449 fixtures, including all 75
    private starting PCs and signed extremes. All 115,393 budget
    comparisons and 5,808 pairs of short retries matched. An unchecked
    ordinary entry at PC 87 triggered the expected signed overflow at
    Int32 maximum in a deliberately broken build. Separately, 16,878
    scheduler cases matched all 5,461,336 FIFO turns, including
    cancellation, shortened trials and competing errors.

    The scalar control took 0.310 ns per element with an unbounded
    checked addition. With an explicit range test the checked and
    proven forms took 0.464 and 0.463 ns. Both bounded loops already
    compiled to a plain add after the comparison. These figures
    include loads, stores and loop control. Adding a new range test
    solely for this rewrite has no demonstrated benefit.

    The private diagnostic below reports ns per logical turn with
    Clang 22 at O2. Each budget uses 16 captured inputs in 30
    balanced rounds. Each pair averages two measurements per arm
    in reverse order. Savings compare the previous and new generated
    spans within the 480 pairs. The middle arm changes only the add.
    Both direct C workers use the checked tail.

    | Budget | Previous | Add only | New | Direct checked | Direct proven | Saved | Wins |
    | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
    | 16 | 0.5189 | 0.5254 | 0.5289 | 1.6970 | 1.6955 | -0.33% | 224 |
    | 32 | 0.3755 | 0.3831 | 0.3831 | 0.9010 | 0.8995 | -1.23% | 192 |
    | 64 | 0.2285 | 0.2310 | 0.2226 | 0.3950 | 0.3925 | 2.81% | 391 |
    | 128 | 0.1738 | 0.1742 | 0.1670 | 0.3236 | 0.3238 | 3.95% | 419 |
    | 255 | 0.1449 | 0.1453 | 0.1336 | 0.1972 | 0.2012 | 6.62% | 455 |
    | 256 | 0.1467 | 0.1461 | 0.1334 | 0.2013 | 0.2041 | 6.73% | 458 |

    At 256 turns, changing only the addition cost 0.28% more in the
    diagnostic. Removing the error test as well saved 6.73% against
    the previous span. The larger median absolute difference between
    repeated timings of the same generated arm was 0.0051 ns per
    turn. Short budgets showed no consistent benefit. The isolated
    binary has different code placement and a different compilation
    pipeline from the release object. These costs cannot be subtracted
    from whole-report time.

    In separate untimed builds at width 256, 22,425 of 24,819 index
    advances took the fast path across 24 inputs, including discarded
    work. The checked span handled 2,347 and the dispatcher handled
    47. At width 1 none of 41,500 advances reached the fast copy.
    The Darwin text section shrank by 20 bytes at every width.

    All 240 ordinary and profiled Adamas objects across both versions
    passed the allocation proof and import checks. The Darwin heap
    observer saw no allocation or release inside the exports. All
    82,290 control reports matched the oracle, including delayed
    peers. The two versions matched every profile field on 24 inputs
    per width. The regression run passed 694 Crystal examples and
    five profile tests. Each Linux guest ran 49 clients successfully
    on x86-64 and arm64 in both debug and release. The allocation
    guarantee covers the Adamas exports only.

    The release comparison used the same four ready sockets, host
    and language versions as Step 30. Each series timed 27,648
    reports with the same inputs and binaries. At 256 bytes all
    four programs took about twice as long in the first series as in
    the second. We retained both and took two further series. Times
    in µs are medians of four series medians. Savings are the median
    of 96 paired reductions per width, so their sign can differ from
    the change in separate medians. Wins count positive pairs.
    Repeated rounds share inputs and order.

    | Read B | Previous | Adamas | Go | Rust | Saved | Wins |
    | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
    | 1 | 389.72 | 387.63 | 302.23 | 404.93 | 0.27% | 62 |
    | 2 | 209.65 | 207.36 | 153.83 | 203.05 | 0.14% | 54 |
    | 3 | 148.87 | 149.49 | 105.94 | 138.90 | 0.08% | 49 |
    | 4 | 116.03 | 117.91 | 80.81 | 98.77 | -0.49% | 36 |
    | 8 | 71.16 | 71.31 | 46.90 | 50.12 | -0.17% | 43 |
    | 16 | 46.04 | 44.55 | 29.09 | 32.05 | 0.25% | 51 |
    | 24 | 36.29 | 37.53 | 23.39 | 25.65 | -0.30% | 43 |
    | 32 | 30.62 | 30.27 | 20.48 | 21.24 | 0.08% | 50 |
    | 64 | 22.38 | 23.15 | 15.50 | 16.35 | 0.13% | 51 |
    | 128 | 18.52 | 18.55 | 13.58 | 13.48 | 0.61% | 54 |
    | 255 | 18.08 | 18.57 | 13.69 | 12.97 | -0.05% | 44 |
    | 256 | 16.90 | 17.10 | 11.79 | 12.15 | 0.13% | 50 |

    At width 256 the four paired estimates were 0.21%, -0.12%,
    0.01% and 0.95%. The middle half of all paired reductions
    ranged from -2.18% to 3.19%. Adamas took 1.45 times as long
    as Go and 1.41 times as long as Rust by the aggregate times.
    Widths 4 and 24 slowed slightly in all four series. Even the
    one-byte control moved by 0.27% overall. The shorter path and
    the isolated gain at long budgets are supported. A general
    report speedup is unproven. Recheck after changes to lowering,
    scheduling, fixture, target, toolchain or host conditions.

<a id="proven-load-poll"></a>

32. **Skip the error test after a proven byte load and compute the
    offset on entry.** A private span rejects a pending error and
    exits on every failing edge. The [guarded byte read](ADAMAS_SCHEDULER_SDD.md#guarding-a-private-read-loop)
    cannot set an error. The [emitter](../src/adamas_v2/native/scheduler/backend.cr)
    now selects the action and its error behavior together. Only
    this read and the previously proven increment skip their tests.
    The nonempty entry computes a byte offset within the live pool
    reservation. An empty loop never needs a base. Retry, refill or
    relocation requires a fresh entry. No new frame state, allocator,
    turn, profile event or scheduling decision is needed.

    **First experiment.** Against `476c794a`, removing just the poll
    at fast PC 62 deletes one generated C line. Both rebuilt Darwin
    arm64 objects at width 256 matched the LLVM 22 release objects
    byte for byte. The sequence `ldrb, mov, ldr, cbnz, cmp` became
    `ldrb, cmp`. The private function went from 1,140 to 1,113
    instructions, including layout and register changes elsewhere.
    In a separate Clang O2 diagnostic at 256 turns, hand-written C
    saved 2.21% by skipping the poll. Generated code lost 0.18%
    while a repeat of the same baseline moved by 0.66%. That build
    branched directly on a register after the load. Its instructions
    differed from release, so we checked the actual release code.

    **Second experiment.** The fast copy still loaded and scaled
    `read_base` on every trip. Computing that offset once per entry
    as well as dropping the poll produced a 1,104-instruction span
    with all 16 overflow branches. A stack reload remains. Across
    all widths the Darwin text section shrank by 144 bytes against
    the baseline, compared with 108 for removing only the poll.
    The C experiment and the final compiler produced byte-identical
    release objects at width 256 (`7ea39f6f8b71`).

    For each experiment we exposed the private symbols, required
    identical text bytes to their respective release objects before
    linking, then reversed link order. Each layout passed 1,143,136
    full-state comparisons at budgets 0 through 256. At each measured
    budget we paired 16 frames with all 24 permutations of two calls
    per version, then mirrored each order. These are 384 pairs per
    layout, excluding the scheduler, checkpoints and I/O. Positive
    savings mean less time. The poll column gives the first experiment's
    savings. Times in ns per logical turn and wins refer to the
    combined change against its own baseline.

    | Turns | Linked first | Poll % | Previous | Both | Both % | Wins |
    | ---: | --- | ---: | ---: | ---: | ---: | ---: |
    | 16 | Previous | -0.32 | 0.4984 | 0.5035 | -0.70 | 142 |
    | 16 | Candidate | -0.36 | 0.5019 | 0.5086 | -1.30 | 118 |
    | 64 | Previous | -0.73 | 0.2128 | 0.2136 | 0.40 | 226 |
    | 64 | Candidate | -0.01 | 0.2134 | 0.2157 | 0.00 | 194 |
    | 255 | Previous | -1.19 | 0.1482 | 0.1364 | 3.92 | 276 |
    | 255 | Candidate | -0.36 | 0.1446 | 0.1392 | 1.28 | 233 |
    | 256 | Previous | -1.06 | 0.1480 | 0.1368 | 3.37 | 276 |
    | 256 | Candidate | -0.34 | 0.1453 | 0.1388 | 1.53 | 242 |

    Skipping the test alone lost time in both layouts at 255 and
    256 turns. The combined change saved time in both. At 256 turns
    repeated calls to identical functions moved by at most 0.14%
    in the paired medians. The 16-turn control cannot reach this
    fast loop and slowed in both layouts. Moving code has costs
    outside the changed path. These experiments used separate runs,
    so subtracting columns cannot isolate the cost of the offset.

    **Checks.** The [compiler regressions](../spec/native/adamas_scheduler_linux_spec.cr)
    require the helper and immediate exit on ordinary resumption
    and a second unproven read in the same fast loop. ASan/UBSan
    covered 449 fixtures, 115,393 budget comparisons, 5,808 paired
    retries, relocation with poisoned old bytes and an empty refill.
    A mutant missing the ordinary poll preserved error 5 and detail
    `INT32_MIN` but advanced two turns instead of one, stopping at
    PC 64 instead of 63. The state comparison rejected it.
    The eight scheduler suites matched 5,610,076 FIFO turns in
    18,174 cases including cancellation, error precedence and
    rollback. The second read in the mixed loop ran 150 successful
    and 300 failing attempts, including discarded trials.

    Each comparison passed 82,290 control reports including delayed
    peers. All 240 ordinary and profiled Adamas objects per comparison
    passed allocation and import checks on Darwin arm64 and Linux
    x86-64 and arm64. The host observer recorded no allocation or
    release inside the exports. This contract covers only Adamas
    exports. The final run passed 694 Crystal examples, five profile
    tests and 49 Linux clients on both architectures in debug and
    release. All scheduler profile fields and read path counts matched.
    Of 24,787 attempted reads at width 256, 22,425 used the fast loop,
    2,336 the checked span and 26 the dispatcher. At one byte none
    of the 31,732 attempts reached the fast copy.

    **Whole reports.** On the same shared M2 Max with four ready
    sockets, each experiment timed four series of 27,648 reports.
    Inputs and language sources matched. Each experiment used its own
    fixed binaries. Times in µs are medians of four series medians.
    Savings are medians of 96 paired reductions at each width. Repeated
    rounds share inputs. The last column shows the first experiment.
    All other columns cover the final compiler against its own baseline,
    Go 1.27.5 on one processor and Rust 1.100.1 with single-threaded
    Tokio 1.55.1.

    | Read B | Previous | Adamas | Go | Rust | Saved % | Wins | Poll only % |
    | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
    | 1 | 387.56 | 387.78 | 301.05 | 412.27 | -0.17 | 44 | -0.29 |
    | 2 | 207.19 | 207.83 | 153.03 | 201.70 | -0.82 | 34 | -0.41 |
    | 3 | 148.78 | 149.91 | 105.77 | 138.36 | -0.65 | 41 | -0.51 |
    | 4 | 117.51 | 118.09 | 82.98 | 101.06 | -0.29 | 42 | 0.20 |
    | 8 | 71.75 | 71.18 | 48.28 | 49.09 | -0.50 | 39 | -0.09 |
    | 16 | 45.39 | 45.10 | 29.55 | 30.35 | -0.10 | 47 | -0.09 |
    | 24 | 37.69 | 36.56 | 24.62 | 25.62 | 0.23 | 54 | 0.16 |
    | 32 | 30.65 | 30.29 | 20.95 | 21.40 | 0.28 | 52 | -0.27 |
    | 64 | 23.15 | 22.99 | 16.23 | 16.08 | 1.25 | 56 | -0.93 |
    | 128 | 19.08 | 18.52 | 13.67 | 13.54 | 2.37 | 63 | -0.60 |
    | 255 | 18.68 | 18.45 | 13.57 | 13.60 | 1.24 | 58 | -0.85 |
    | 256 | 17.10 | 16.95 | 12.79 | 12.20 | 0.79 | 50 | -0.77 |

    The combined change saved time in all four series at widths
    64, 128 and 255. It lost time in all four at widths 2 and 8.
    At 256 the four estimates were 1.02%, 0.94%, -0.66% and 0.59%.
    Only 50 of 96 pairs improved. The middle half ranged from -4.39%
    to 4.31%. Adamas took 1.33 times as long as Go and 1.39 times
    as long as Rust at that width. Background measurement activity
    resumed during the run. Retain the smaller loop and measured
    long-span gain without claiming a general latency improvement.
    Refresh after changes to lowering, layout, workload, target,
    toolchain or host conditions.

    At one byte, 30,842 attempts ran in the ordinary span and none
    reached the fast load. The first visit preceded the only edge
    into the guarded copy. At the backedge the buffer was empty.

    <a id="first-read-iteration"></a>

33. **Guard the first read iteration.** Compared with `47f9d236`, the
    [emitter](../src/adamas_v2/native/scheduler/backend.cr) can enter
    the existing fast copy from an ordinary predecessor or on resume
    at a proven read header. It requires the backedge's longest-path
    budget and a fresh prefix check. A short budget or bad prefix
    reaches the per-turn check with the original frame and budget.
    Resuming at a read still calls the checked helper. The
    [entry rules](ADAMAS_SCHEDULER_SDD.md#guarding-a-private-read-loop)
    reuse the existing checkpoint, cancellation and error paths.

    **Stopping states.** At widths 1 and 256, ASan and UBSan runs
    compared 518 fixtures at every budget from 0 through 256, plus
    5,808 retry pairs per width. The longest trip needs 19 turns.
    A mutant admitting 18 consumed 19, reaching the next header
    instead of stopping at PC 89. The same mutant also failed when
    entering from the preceding instruction. Eight differential
    suites matched 5,610,076 FIFO turns in 18,174 cases, including
    rollback, cancellation and first errors. Both versions matched
    all profile fields. The 82,290 control reports included early EOF,
    typed errors and delayed peers. All 240 regular and profiled
    Adamas objects passed allocation and import checks across Darwin
    arm64 release and Linux x86-64 and arm64 debug and release.
    The Darwin observer saw no allocation or release inside the
    exports. The gate also passed 694 Crystal examples, five profile
    tests and 49 Linux clients in each target and mode combination.

    **Loads retained after replay.** On 24 preloaded inputs at each
    width, instrumentation counted each trial separately, then counted
    only the final successful spans and ordinary dispatches. At one
    byte, 4,645 of 31,732 attempted loads took the direct path.
    Only 254 of 24,576 committed loads did. Another 20,600 reached the
    header with 2 to 18 turns left, 2,832 resumed at the read, and
    890 ran in the dispatcher. At four bytes, the direct share rose
    from 16.87% to 28.04%. At 256 bytes it rose from 90.54% to 91.10%.
    Both versions made four admission polls and zero readiness polls
    per preloaded report. These inputs do not measure a waiting backend.

    **Darwin arm64.** For one low byte with 32 turns left, the linked
    path from the header to the loop exit branch inclusive shrank
    from 94 to 52 instructions. With 14 turns it grew from 94 to 98.
    In the long loop, ordinary low/high, opening and closing paths
    took 28/31/43/32 instructions against 29/30/43/32 previously,
    18/16/20/21 in Go and 15/15/21/18 in Rust. These are selected
    branch paths. They do not count cycles. Object text grew by four
    bytes at every width.

    A separate one-byte test exposed the two release span functions
    after reproducing both objects and checking identical text before
    relocation. It timed header resumes with equal frame setup, four
    byte/state cases and both link orders. Across 768 mirrored pairs
    per budget and order, the median saving at 19 turns was 19.98%
    and 20.60%. At 14 turns it was -2.70% and -2.72%. The absolute
    median changes for same-function controls stayed below 0.1%.

    **Whole reports.** Four balanced series on a shared M2 Max timed
    110,592 reports, each reading four ready 256-byte socket streams.
    Times in µs are medians of the four series medians. Savings use
    the median of 96 paired percentage reductions, so their sign can
    differ from the change between separate medians. Rounds reuse
    inputs. Go 1.27.5 used one processor and Rust 1.100.1 used the
    current-thread runtime of Tokio 1.55.1.

    | Read B | Previous | Adamas | Go | Rust | Saved % | Wins / 96 |
    | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
    | 1 | 382.72 | 384.07 | 298.24 | 404.13 | -0.48 | 30 |
    | 2 | 207.10 | 207.31 | 153.23 | 207.28 | -0.15 | 40 |
    | 3 | 149.22 | 150.15 | 106.05 | 138.03 | -0.42 | 23 |
    | 4 | 118.35 | 118.38 | 80.19 | 100.36 | 0.11 | 53 |
    | 8 | 72.88 | 72.76 | 45.42 | 51.54 | -0.04 | 44 |
    | 16 | 48.14 | 47.92 | 28.28 | 34.17 | 0.28 | 57 |
    | 24 | 39.65 | 39.61 | 22.28 | 27.45 | 0.21 | 55 |
    | 32 | 33.65 | 33.76 | 19.22 | 23.09 | -0.15 | 43 |
    | 64 | 25.07 | 25.07 | 14.54 | 16.33 | 0.08 | 53 |
    | 128 | 19.07 | 18.93 | 12.48 | 14.20 | 0.22 | 51 |
    | 255 | 18.77 | 18.59 | 12.33 | 14.20 | 0.38 | 54 |
    | 256 | 16.79 | 17.12 | 11.05 | 12.61 | 0.41 | 50 |

    At widths 1 and 3 every series lost time. No width gained in
    all four series. Keep the proven first entry for its measured
    local gain. Whole-report latency remains open. Next test a
    shorter path that checks the budget again after the header and
    load. Reject any change to the stopping state, even one turn.
    Refresh on changes to lowering, runtime, target, layout, workload
    or host conditions.

    <a id="short-read-entry"></a>

34. **Short private read entry.** Compared with `d551509e`, the
    [emitter](../src/adamas_v2/native/scheduler/backend.cr) now handles
    a proven loop header and its first load together when the remaining
    budget cannot cover a full trip. Require two turns and a true comparison
    within the initialized prefix. Charge both sites, store the byte in
    the frame and check the budget before the successor. The
    [entry rules](ADAMAS_SCHEDULER_SDD.md#guarding-a-private-read-loop)
    keep the ordinary path for a single remaining turn, failed bounds
    and an interior resume. The full loop threshold stays at 19 for
    the regional monitor. No checkpoint, ABI or queue layout changed.

    **Stopping states.** At widths 1 and 256, ASan and UBSan compared
    each version with single-turn execution at all budgets from 0 to
    256. Each width and mode covered 550 fixtures, 141,350 budget
    comparisons and 29,070 retry pairs. A separate profile run with
    private counters compared 340,367 calls per width, including
    speculative spans. It checked the trace prefix and untouched
    suffix. Mutants admitting the load with one turn left or charging
    only one turn both failed at the header and its predecessor.

    Eight suites matched all 5,610,076 FIFO turns across 18,174 cases,
    including cancellation, rollback, a failing second read and competing
    errors. All 82,290 controls agreed with the oracle. Profiles agreed
    on every field. Both builds passed the no-allocation and import
    checks on all 240 regular and profiled objects across Darwin arm64
    release and Linux x86-64 and arm64 debug and release. Darwin heap
    observers saw no allocation or release inside the Adamas exports.
    The regression run passed 694 Crystal examples, five profile tests
    and 49 Linux clients in each of four target and mode combinations.

    **Committed loads.** On 24 inputs at one byte per read, 21,992
    of 31,732 attempts took the short path. After rollback and replay,
    it accounted for 20,600 of 24,576 loads. Another 254 used the full
    loop, 2,832 resumed at the checked read and 890 ran in the dispatcher.
    The combined direct share rose from 1.03% to 84.86% at one byte,
    from 28.04% to 69.17% at four and from 91.10% to 92.68% at 256.
    Counts of full-loop and dispatcher loads stayed identical at every
    width. Of the short entries, 2,622 exhausted the budget on the load
    itself at width one.

    **Linked Darwin arm64 code.** With one low byte and no active
    incident, count from the header through the taken budget branch.
    At two turns the path to the stop before PC 63 shrank from 27 to
    23 instructions. At eight turns it fell from 60 to 56 before PC 82.
    Check the retired turn count in `w19` as well as branch targets.
    Stopping before the low counter increment would count only five
    turns. With 14 and 32 turns, arrival at the loop exit took 96
    and 52 instructions against 98 and 52. Go and Rust have no such
    turn budget. Their one-byte paths to loop exit took 20 and 15
    instructions with different starting conditions.

    At width 256, steady low/high, opening and closing paths took
    28/33/43/32 instructions against 28/31/43/32 previously, 18/16/20/21
    in Go and 15/15/21/18 in Rust. The high path gained a branch and
    two instructions. Object text grew by 64 bytes at every width.
    These are selected static paths, with no cycle or frequency claim.

    **Isolated span.** The one-byte harness reproduced the release
    objects and verified identical text after exposing both span
    symbols. Each link order agreed on all 1,028 byte-state and
    budget combinations. For each budget and link order it timed
    768 mirrored pairs across four states with equal frame setup.
    Positive values below mean less time. The absolute median change
    in same-function controls stayed below 0.01%.

    | Turns left | Previous linked first, saved % | Candidate linked first, saved % |
    | ---: | ---: | ---: |
    | 2 | 0.00 | 3.59 |
    | 8 | 3.16 | 3.16 |
    | 14 | 1.17 | 2.74 |
    | 18 | -2.43 | -0.85 |
    | 19 | 0.00 | 0.00 |
    | 32 | 0.00 | 0.00 |

    **Whole reports.** Four balanced series timed 110,592 reports
    on a shared M2 Max while other builds were active. Each report
    covered four ready socket streams of 256 bytes each. Median times
    in µs use the median of four series medians. Savings use the median
    of 96 paired percentage reductions per width. They can differ in
    sign from a comparison of separate medians. Rounds reuse inputs.
    Go 1.27.5 used one processor and Rust 1.100.1 used Tokio 1.55.1
    on one thread. The matched preloaded profiles recorded four
    admission polls and zero readiness polls per report.

    | Read B | Previous | Adamas | Go | Rust | Saved % | Wins / 96 |
    | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
    | 1 | 393.36 | 392.26 | 303.61 | 423.35 | -0.18 | 40 |
    | 2 | 210.14 | 211.47 | 156.11 | 211.74 | -0.51 | 32 |
    | 3 | 151.90 | 152.41 | 105.75 | 137.83 | -0.14 | 44 |
    | 4 | 119.45 | 119.25 | 82.42 | 98.87 | 0.00 | 48 |
    | 8 | 71.30 | 72.71 | 46.79 | 48.55 | -0.36 | 41 |
    | 16 | 45.86 | 44.80 | 29.62 | 30.28 | -0.05 | 45 |
    | 24 | 35.40 | 35.75 | 23.72 | 25.53 | -0.11 | 46 |
    | 32 | 29.94 | 29.64 | 20.71 | 19.71 | -0.36 | 40 |
    | 64 | 22.34 | 22.70 | 16.09 | 15.54 | -0.82 | 36 |
    | 128 | 18.00 | 18.33 | 13.33 | 13.41 | -0.71 | 40 |
    | 255 | 18.41 | 18.31 | 13.93 | 13.03 | -0.43 | 43 |
    | 256 | 16.41 | 16.41 | 12.42 | 11.85 | 0.18 | 51 |

    **Decision.** Keep the short entry for its local gain at eight
    and fourteen turns. At eight turns the isolated median fell from
    5.41 to 5.22 ns in both link orders. The change at eighteen turns
    went the other way. Whole reports at one and two bytes lost time
    in all four series. At one byte, the series medians of paired
    savings were -0.08%, -0.28%, -0.37% and -0.41%. The middle half
    of the 96 paired savings spanned -1.16% to +0.72%. Only width 256
    gained in every series. There is no general latency win.

    The one-byte profile still made 1,024 reads with a median of
    1,054 outer scheduler entries and 777 quantum batches. On the
    selected PC 61 route the span prologue and initial dispatch still
    took 34 instructions before reaching the header. Next count actual
    span entries by PC, including retries, and measure that selection
    cost before specializing frequent resumes. Refresh these results
    after changes to lowering, runtime, toolchain, layout, workload
    or host conditions.

35. **Select the read continuation before the private switch.**
    Count calls to `ad_span` by entry PC. Keep primary attempts,
    shortened retries and retained calls separate. A failed group
    still paid for selection. A full round can even probe a visible
    PC and take the default. A site hit inside the span does not
    constitute another entry.

    Compared with `c9ce3875`, change only the integer selection
    described in the [scheduler design](ADAMAS_SCHEDULER_SDD.md#direct-transitions-within-a-quantum).
    Reject the change if it alters a budget stop, individual FIFO
    turn, rollback, cancellation, error, profile or allocation proof.
    Check the linked compare tree against actual entry frequencies.
    Charge the added miss path and report whole-workload time
    separately. The original switch is the rollback.

    **Frequency.** Instrumented copies of both release sources counted
    every call in the same 576 ready reports per width. They checked
    the actual entry PC against the saved PC, classified the call at
    its caller and retained only the last attempt for each committed
    lane. Per-input vectors matched across all 6,912 pairs. The first
    24 reports per width (one per round) also matched the production
    profile's batch and step counts. No counters entered the timed
    binaries or the profile ABI.

    Of 6,686,720 entries, 5,588,115 were initial attempts and 1,098,605
    were retries. Only 5,295,080 calls contributed to committed rounds.
    The 5,088 visible defaults took zero turns. PC 56, the continuation
    after the read, received 1,328,909 calls. At width one it received
    547,490, including 30,192 retries. The loop header at PC 61 received
    164,846. At width 256 the leading PC was the byte load at PC 62
    with 4,172 calls. PC 56 received 2,304. These integers identify
    this workload only. The compiler uses a typed lowering fact.

    **Linked ARM64.** The one-byte entry for PC 56 changed from
    20 prologue and 14 selection instructions to 18 and 2. A plain
    equality branch sufficed. Hinting the switch with
    `__builtin_expect` in a separate LLVM 22.1.8 probe reproduced the
    original object. Each measured binary matched the complete linked
    span bytes of its arm at width 1 or 256. Walk the no-error path
    through each integer comparison until the first selected operation
    or default, counting the additional work on misses. Weight those
    instructions by entry frequency. The figures below include the
    prologue and exclude the selected operation.

    | Read B | Entries | Retries | PC 56 share | Previous | Candidate |
    | ---: | ---: | ---: | ---: | ---: | ---: |
    | 1 | 2,351,622 | 417,971 | 23.28% | 33.50 | 30.85 |
    | 2 | 1,281,895 | 237,927 | 21.94% | 33.60 | 31.07 |
    | 3 | 940,323 | 166,201 | 20.17% | 33.64 | 31.35 |
    | 4 | 762,455 | 125,461 | 18.56% | 33.66 | 31.60 |
    | 8 | 454,805 | 64,021 | 15.62% | 33.68 | 32.05 |
    | 16 | 259,434 | 32,036 | 13.72% | 33.69 | 32.33 |
    | 24 | 202,784 | 22,334 | 12.05% | 33.69 | 32.58 |
    | 32 | 150,693 | 16,146 | 11.83% | 33.68 | 32.61 |
    | 64 | 97,074 | 7,967 | 9.25% | 33.67 | 32.99 |
    | 128 | 69,521 | 3,717 | 6.53% | 33.65 | 33.38 |
    | 255 | 61,899 | 3,277 | 6.95% | 33.63 | 33.31 |
    | 256 | 54,215 | 1,547 | 4.25% | 33.63 | 33.72 |

    The pilot used 279,803 entries to choose the continuation. On the
    remaining 6,406,917 entries the mean moved from 33.59 to 31.38.
    Across all inputs the selector alone moved from 13.59 to 13.38.
    Most of the combined reduction came from the shorter prologue.
    The selector alone cost more from width eight onward. At width
    256 the extra selection cost exceeded the prologue saving.
    Object text grew by 252 bytes at every width.

    With a 32-turn budget and one inactive low byte, starting at PC
    56 took 106 then 90 instructions to arrive at PC 90. Three turns
    precede the loop, leaving 16 at the backedge and forcing the
    ordinary exit. Starting at PC 61 left 19 and took 86 then 84
    instructions including entry. The comparable byte-loop excerpts
    in Go and Rust took 20 and 15 instructions, excluding task entry.
    At width 256, from a byte load up to the next load, the selected
    paths were as follows. Their lengths do not measure cycles.

    | State | Previous | Candidate | Go | Rust |
    | --- | ---: | ---: | ---: | ---: |
    | Low | 28 | 27 | 18 | 15 |
    | High | 33 | 32 | 16 | 15 |
    | Opens | 43 | 40 | 20 | 21 |
    | Closes | 32 | 31 | 21 | 18 |

    **Isolated entry.** Expose both release spans with identical
    object text to their respective originals. Resume at PC 56 with
    one available byte. Both link orders agreed on 1,028 combinations
    of four byte states and budgets 0 through 256. Each cell below
    uses 768 mirrored pairs, rotating all 24 permutations of two
    calls to each version. Each timed block includes equal setup
    stores and 4,096 resumes. Absolute median changes in same-version
    controls stayed below 0.08%. Positive savings mean less time.

    | Turns left | Previous linked first, saved % | Candidate linked first, saved % |
    | ---: | ---: | ---: |
    | 1 | -0.41 | -0.61 |
    | 3 | 6.75 | 10.33 |
    | 5 | 14.07 | 12.48 |
    | 11 | 13.71 | 13.68 |
    | 17 | 11.04 | 10.22 |
    | 32 | 10.49 | 10.42 |

    At 32 turns the medians fell from 7.36 to 6.58 ns and from 7.37
    to 6.60 ns. A one-turn stop did slightly worse in both orders.
    These calls include the body and return, have predictable entry
    and exclude I/O. The results cannot price a mixed stream of PCs.

    **Whole reports.** Four balanced series timed 110,592 reports
    on a shared M2 Max under background load. Each program processed
    four ready sockets of 256 bytes each. Each width and program used
    24 rounds per series, with four warmups and 24 timed calls per
    round. Series reused inputs. The clock includes launch through
    settlement and cleanup. Go 1.27.5 used one processor and Rust
    1.100.1 used Tokio 1.55.1 on one thread. The matched preloaded
    profiles recorded four admission polls and zero readiness polls.

    Times in µs are medians of four series medians of round medians.
    Savings are the median of the 96 paired percentage reductions
    in round medians per width. These estimators need not agree.

    | Read B | Previous | Adamas | Go | Rust | Saved % | Wins / 96 |
    | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
    | 1 | 388.27 | 390.13 | 300.41 | 422.23 | -0.10 | 43 |
    | 2 | 208.98 | 209.31 | 153.48 | 200.61 | -0.16 | 44 |
    | 3 | 150.77 | 151.00 | 105.58 | 138.88 | -0.01 | 48 |
    | 4 | 118.98 | 119.34 | 80.31 | 101.64 | -0.48 | 40 |
    | 8 | 73.30 | 73.30 | 45.41 | 51.86 | 0.26 | 58 |
    | 16 | 48.28 | 47.90 | 28.68 | 34.35 | 0.58 | 62 |
    | 24 | 38.98 | 38.22 | 22.49 | 27.20 | 0.57 | 66 |
    | 32 | 33.71 | 33.67 | 19.40 | 23.23 | 0.80 | 72 |
    | 64 | 24.58 | 24.57 | 14.97 | 16.65 | 1.75 | 73 |
    | 128 | 20.30 | 18.82 | 12.36 | 14.30 | 4.32 | 74 |
    | 255 | 19.03 | 18.61 | 12.79 | 14.28 | 2.48 | 64 |
    | 256 | 17.05 | 16.92 | 11.43 | 12.71 | 1.57 | 65 |

    **Checks.** The new [lowering regression](../spec/native/adamas_scheduler_linux_spec.cr)
    requires one direct entry in ordinary and profiled code and
    refuses two reads, a visible successor and an unproved bound.
    All 695 Crystal examples, five profile tests and 196 Linux QEMU
    client runs passed. The 240 plain and profiled Adamas objects
    across Darwin and Linux passed the allocation and import checks.
    Injecting a call to `malloc` in `ad_span` still prevented
    publication. Darwin heap observers saw no allocation or release
    inside the Adamas exports. This contract covers neither Go nor Rust.

    All 82,290 control reports and 288 matched profile pairs passed.
    Against one-turn dispatch, 18,174 cases agreed across 5,610,076
    FIFO turns, including cancellation, rollback and competing errors.
    ASan and UBSan checked 141,350 state and budget pairs per mode
    at each of widths 1 and 256. The trace check covered 340,377
    calls per width. Redirecting either PC 56 or 57 to its neighbour
    failed the state comparison, as did four budget mutations.

    **Decision.** Keep the single guarded comparison for its local
    gain. There was no consistent whole-report gain at widths 1 to 4.
    At one byte, the four paired series medians were -0.06%, +0.03%,
    -0.13% and -0.43%. The middle half of the pairs spanned -0.80%
    to +0.46%. At every tested width from 8 through 256 all four
    series had positive medians. At 256 the middle half still spanned
    -2.22% to +2.82%. The changed loop layout and the higher mean
    entry cost at 256 prevent attributing those gains to selection
    alone. The host and reused inputs limit generalization.

    Next measure the joint distribution of entry PC, remaining
    budget and committed or discarded work. Replay that mix to
    separate span setup and return costs from the first few turns
    before changing the prologue. Preserve the stack protector and
    all stop and rollback checks. Refresh after lowering, runtime,
    toolchain, code layout, workload or host changes.

<a id="span-entry-cost"></a>

36. **Reduce the private span prologue.** Against `7a0c31b3`, the
    [private lowering](ADAMAS_SCHEDULER_SDD.md#direct-transitions-within-a-quantum)
    omits a multiword snapshot only when every source word is the
    corresponding destination operand. It keeps the charged turn,
    successor, trace, pinned words and write mask. Partially matching
    sources, permutations and the ordinary dispatcher keep the copy.
    Private checked arithmetic requests call-site inlining of the
    existing sticky failure helper. The stack protector, overflow
    checks, rollback, publication ABI and allocation proof are unchanged.

    **Joint census.** Separate untimed builds recorded the entry PC,
    actual limit passed to each call, first attempt or retry, returned
    turns, final disposition and error flag. The probe waited for a
    commit or rollback before classifying any call. Across 576 inputs
    at each of 12 widths, both versions matched every per-input cell
    and multiplicity, including 42 entry PCs and all 255 limits from
    2 through 256. The marginal counts matched the separate PC probe.
    The joint histograms discard order. The FIFO tests check it separately.

    | Read B | Calls | Budget 32 | Budget 256 | Replaced | Rolled back | Triggered rollback |
    | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
    | 1 | 2,351,622 | 518,330 | 0 | 417,971 | 133,988 | 67,645 |
    | 4 | 762,455 | 279,333 | 0 | 125,461 | 25,268 | 12,566 |
    | 16 | 259,434 | 86,212 | 681 | 32,036 | 8,134 | 4,079 |
    | 32 | 150,693 | 44,376 | 4,620 | 16,146 | 5,443 | 2,748 |
    | 64 | 97,074 | 23,379 | 20,736 | 7,967 | 4,395 | 2,203 |
    | 256 | 54,215 | 7,541 | 30,509 | 1,547 | 3,600 | 1,807 |
    | All twelve | 6,686,720 | 1,844,031 | 121,181 | 1,098,605 | 293,035 | 147,408 |

    Of 5,295,080 retained calls, 4,196,475 succeeded on the first
    attempt. The other 1,098,605 were shorter retries. Their displaced
    originals executed 25,804,001 turns. The 293,035 calls in failed
    groups executed another 2,066,472 turns, including 145,627 calls
    discarded because of a later lane. The committed 1,329,930 groups
    retired 109,630,337 turns. No span reported an error in this corpus.
    Exactly one call per failed group returned fewer than two turns.
    The read-loop test at PC 54 accounted for 120,520 of those 147,408
    calls, including 65,767 of 67,645 at one byte.

    **Isolate the frame changes.** The private identity after
    `all_settled` copied twelve words via a 64-word buffer. PC 12
    registered no private entries, yet the buffer affected every
    call. Recompiling the one-byte export with each change separately
    under LLVM 22.1.8 and `-fstack-protector-all` gives these sizes.
    Both endpoint objects reproduced the release hashes.

    | Variant | Frame B | Saved pairs | Prologue instructions | Object text B |
    | --- | ---: | ---: | ---: | ---: |
    | Previous | 384 | 6 | 18 | 22,064 |
    | Skip identity only | 112 | 6 | 18 | 22,024 |
    | Inline failure only | 336 | 4 | 16 | 21,756 |
    | Both | 80 | 4 | 16 | 21,716 |

    The linked Darwin arm64 span shrank from 4,736 to 4,388 bytes
    at every width. Both ends dropped two register pairs. Matched
    saves and restores include FP/LR. The guard moved from SP+272
    to SP+8 and is checked before return. The successful epilogue
    including `ret` went from 14 to 12 instructions. Frequency-weighted
    entry through selection went from 31.3831 to 29.3830 instructions.
    Selection alone barely changed, from 13.3831 to 13.3830.

    **Linked paths.** For a one-byte read, the PC 56 entry through a
    three-turn stop at PC 61 takes 56 then 53 instructions up to but
    excluding `ret`. At 32 turns, reaching PC 90 from PC 56 takes
    90 then 88. At 256 bytes, the following paths run from a byte
    load to just before the next load. They exclude calls to read,
    scheduler entry and the final iteration. These are static path
    lengths for the stated branches, not cycle measurements.

    | Byte transition | Previous | Adamas | Go | Rust |
    | --- | ---: | ---: | ---: | ---: |
    | Low, inactive | 27 | 26 | 18 | 15 |
    | High, active | 32 | 29 | 16 | 15 |
    | Open incident | 40 | 38 | 20 | 21 |
    | Close incident | 31 | 29 | 21 | 18 |

    **Mixed replay.** Capture the first timed input per round, preserving
    call order, frame words, live prefix, PC and actual budget. This
    gives 97,871 calls at one byte and 2,254 at 256 bytes. At each call
    compare both release spans with the original scheduler result.
    The reassembled object text matches byte for byte before relocation.
    Mirror the four arms (two copies of each function) in two link
    orders. Each cap and order uses 144 paired blocks including the
    same setup stores. Zero is a synthetic entry and return control.
    One and three cap each individual limit. Full preserves the
    original limit. Timings exclude I/O and queue operations.

    | Read B | Cap | Previous linked first, saved % | Candidate linked first, saved % |
    | ---: | ---: | ---: | ---: |
    | 1 | 0 | 3.45 | 4.34 |
    | 1 | 1 | 1.67 | 3.41 |
    | 1 | 3 | 1.44 | 0.10 |
    | 1 | Full | 0.11 | 1.08 |
    | 256 | 0 | 2.61 | 1.71 |
    | 256 | 1 | 2.50 | 2.33 |
    | 256 | 3 | 2.39 | 1.89 |
    | 256 | Full | 8.96 | 8.88 |

    At one byte, full replay moved from 20.67 to 20.53 ns in the
    first order. The largest absolute same-function median change
    across the two orders was 1.37%, larger than either paired saving.
    The predictable PC 56 control with just one turn saved 11.86%
    and 11.88%. It substantially overstates the mixed result.
    At 256 bytes, full replay moved from 29.75 to 27.15 ns in the
    first order. The same-function medians stayed within 0.07%.
    The wider loop body changed too. Its gain exceeds the entry and
    return control and cannot be attributed to the prologue alone.

    **Whole reports.** Four balanced series used the same inputs across
    programs and series, four ready sockets of 256 bytes, 24 rounds per
    width and four warmups before 24 measured calls. The 110,592 reports
    include task launch through settlement and cleanup, excluding feed
    preparation and socket setup. The matched profiles recorded four
    admission polls and zero readiness polls. Go 1.27.5 used one
    processor and Rust 1.100.1 used Tokio 1.55.1 on one thread.
    Times in µs are medians of four series medians of round medians
    on a shared M2 Max. Savings are median paired percentage reductions
    over 96 matched rounds and can differ from ratios of the time columns.

    | Read B | Previous | Adamas | Go | Rust | Saved % | Wins / 96 |
    | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
    | 1 | 391.54 | 391.38 | 302.71 | 407.78 | 0.07 | 51 |
    | 2 | 210.94 | 210.14 | 153.81 | 203.98 | -0.14 | 45 |
    | 3 | 151.16 | 150.25 | 106.31 | 139.18 | 0.26 | 55 |
    | 4 | 119.19 | 119.07 | 81.84 | 101.15 | 0.51 | 60 |
    | 8 | 71.76 | 71.35 | 47.32 | 50.49 | 0.24 | 53 |
    | 16 | 45.41 | 46.18 | 30.08 | 30.59 | 0.51 | 55 |
    | 24 | 35.87 | 36.05 | 24.08 | 24.23 | 0.12 | 51 |
    | 32 | 30.93 | 29.68 | 21.07 | 20.91 | 0.11 | 49 |
    | 64 | 22.72 | 21.51 | 16.23 | 16.16 | 1.19 | 56 |
    | 128 | 18.77 | 18.58 | 14.25 | 13.83 | 1.53 | 58 |
    | 255 | 18.70 | 17.77 | 14.07 | 13.45 | 1.25 | 58 |
    | 256 | 16.66 | 16.02 | 12.79 | 12.63 | 2.14 | 58 |

    **Checks.** All 696 Crystal examples, five profile tests and 196
    QEMU clients passed across the test suites. The Linux matrix ran
    49 clients per architecture and mode on x86-64 and arm64 in debug
    and release. All 240 ordinary and profiled Adamas objects passed
    the allocation and import checks. An injected allocation in
    `ad_span` still blocked publication. The Darwin observers saw zero
    allocations and releases inside the exports. The contract applies
    only to Adamas. All 82,290 controls and 288 profile pairs matched.

    One-turn dispatch agreed across 18,174 cases and 5,610,076 FIFO
    turns, including cancellation and competing errors. ASan and UBSan
    checked 142,378 budget cases per mode at each of widths 1 and 256.
    Full state comparisons totalled 2,676,328 and each profiled width
    matched 355,388 shadow calls. Clobbering a PC 12 slot, changing
    either PC 56 or 57 dispatch target and four budget mutations each
    failed the comparison. The [compiler test](../spec/native/adamas_scheduler_linux_spec.cr)
    also requires exact snapshots for swapped and partially matching words.

    **Decision.** Keep the smaller protected frame and shorter return.
    At one byte the middle half of the paired changes spanned -1.43%
    to +1.02%, providing no clear whole-report gain. At 256 bytes it
    spanned -3.78% to +6.24%. The four series medians were +2.70%,
    +1.05%, -2.20% and +4.05%. Treat the end-to-end gain as tentative.
    Recheck after changes to lowering, runtime, toolchain, linked layout,
    host or workload. Both edits can be reverted together.

    Next test whether an inexpensive, side-effect-free entry check
    can prove that a lane must reach a visible operation in fewer
    than two turns. Count avoided checkpoints and discarded peer
    work against the added checks on successful groups. Preserve the
    original FIFO fallback and error order without predicting I/O.

<a id="short-fifo"></a>

37. **Bypass provably short trials.** Against `4ff1b746`, the
    [compiler](../src/adamas_v2/native/scheduler/backend.cr) derives
    eligibility from the final private edge map. A visible PC has zero
    private turns. A private action with no private successor can take
    at most one. If only one branch is private, a pure predicate can
    select it from the current frame. A pending short-circuit store
    makes that predicate unavailable. Uncertain cases keep the trial.

    The [runtime](../src/adamas_v2/native/scheduler/quantum.c) checks
    the running task and every eligible peer before the first checkpoint.
    A single rejection leaves the FIFO to execute the current turn.
    Recheck all lanes after a full commit, including a repeated group
    at the cap. The first version checked only on entry and the
    [wrapped-ring test](../spec/native/fixtures/hosted_scheduler/local_steps.c)
    caught another trial immediately after 32 committed rounds.
    The test also requires a real trial with exactly two turns left.
    The [equivalence argument](ADAMAS_SCHEDULER_SDD.md#adaptive-execution-quantum)
    covers cancellation, checked failures and accounting at this boundary.

    **Work removed.** Replay all 6,912 region inputs per build in
    separate untimed processes. Record each attempted lane with its
    entry PC, limit, position, return, error and final disposition.
    Count a failed group once, at the first failing lane. Charge every
    previously touched lane to that rollback. Group by initial versus
    subsequent trial before combining counts across budget doublings.

    For this workload, 147,408 groups rolled back before the change
    and none afterwards. Of these, 137,577 were initial trials and
    9,831 followed a full commit. A single turn at PC 54 before a
    read accounted for 120,520 rejections, 40,907 in the current
    task and 79,613 in a peer. The ordinary dispatcher still executes
    that turn. A general program can still roll back on a checked
    error or an unresolved exit.

    | Region reader, all widths | Before | After |
    | --- | ---: | ---: |
    | Saved lane checkpoints | 5,588,115 | 5,295,080 |
    | Restored lane checkpoints | 1,391,640 | 1,098,605 |
    | Frame words saved | 50,604,075 | 47,655,720 |
    | Frame words restored | 12,835,800 | 9,887,445 |
    | Turns in failed groups | 2,066,472 | 0 |
    | Replays at a shorter limit | 1,098,605 | 1,098,605 |
    | Committed groups | 1,329,930 | 1,329,930 |
    | Committed private turns | 109,630,337 | 109,630,337 |

    The ordered retained and replayed call signatures and outcomes
    match per input. At one byte the guard avoids 67,645 rollbacks
    and 779,022 speculative turns. At 256 bytes it avoids only 1,807
    and 11,239 respectively. A separate sample of 24 reports per
    width has identical committed byte paths. The one-byte sample
    avoids 676 speculative loads and the 256-byte sample avoids one.

    **Cost of admission.** Reassemble the one-byte release objects
    with a public label for `ad_quanta`. Check the original object hash
    and identical instruction bytes before relocation. Call both
    versions in two link orders, with mirrored permutations including
    two labels per function. Each row uses 192 paired blocks per order
    over four synthetic hot tasks and includes identical setup stores.
    Times below use the baseline linked first. Positive percentages
    mean less time with the new guard.

    | Four-task entry | Before ns | After ns | Saved % | Reverse order saved % |
    | --- | ---: | ---: | ---: | ---: |
    | Visible read in current task | 6.35 | 6.36 | -0.44 | -0.56 |
    | Current task one step from read | 18.71 | 6.47 | +65.02 | +65.04 |
    | Last peer one step from read | 46.16 | 13.50 | +70.37 | +72.89 |
    | All process one byte | 41.63 | 41.72 | -0.39 | -0.33 |
    | All exit the read loop in three turns | 29.90 | 30.32 | -2.00 | -0.99 |
    | All have exactly two turns | 27.77 | 28.66 | -3.23 | -3.25 |

    The largest absolute median shift between labels for the same
    function was under 0.08%. Short rejection saves work, especially
    when the last peer would invalidate the earlier lanes. Successful
    groups pay for the test. These isolated cases do not model the
    actual mix of admissions, cache state or system calls.

    **Linked Darwin arm64.** With one ready peer, both tasks at PC 54
    and the current index below the input length, the old one-byte
    caller takes 133 instructions. Add two private-PC checks of 29,
    one span of 54 and a restore of 44 for 289. The new caller takes
    40 plus 31 in the predicate for 71. Both include the call to
    `ad_local_allowed` and exclude its common body. The predicate
    uses two frame loads, `cmp` and `cset ge` to reject this case.
    It remains out of line with a stack canary. The caller reserves
    496 bytes after its 96-byte register save, up from 480.
    Release `__text` grows by 232 bytes at every width.

    With a 256-byte read, follow one byte load up to but excluding
    the next. For a low byte, high byte, opening and closing an
    incident the two Adamas builds take 26/29/38/29 instructions.
    Go takes 18/16/20/21 and Rust 15/15/21/18. The admission change
    leaves this inner work intact. Static path lengths do not measure
    cycles or explain the entire latency difference.

    **Complete reports.** Apple M2 Max, Darwin arm64, four ready local
    sockets with 256 bytes each. Go 1.27.5 uses `GOMAXPROCS=1` and
    Rust 1.100.1 uses Tokio 1.55.1 on one thread. Each of four series
    contains 24 balanced rounds per width. After four warm calls per
    arm, each round contributes the median of 24 reports. Times in µs
    are medians of the four series medians. Savings use the median
    of 96 paired relative changes. Wins count positive pairs. All
    110,592 timed results matched the oracle.

    | Read B | Before | Adamas | Go | Rust | Saved % | Middle half % | Wins |
    | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
    | 1 | 387.99 | 382.69 | 300.32 | 431.72 | +1.27 | -0.44 to +2.30 | 70 |
    | 2 | 207.85 | 206.47 | 153.33 | 214.17 | +0.91 | -0.36 to +1.91 | 66 |
    | 3 | 150.18 | 149.39 | 106.64 | 142.74 | +0.56 | -0.96 to +1.71 | 60 |
    | 4 | 120.14 | 119.26 | 83.52 | 106.25 | +0.76 | -1.16 to +2.32 | 59 |
    | 8 | 72.13 | 72.13 | 47.20 | 49.37 | -0.08 | -2.61 to +2.02 | 47 |
    | 16 | 46.06 | 46.81 | 29.71 | 31.74 | -0.48 | -6.44 to +2.33 | 45 |
    | 24 | 38.52 | 38.32 | 25.75 | 26.31 | -0.96 | -4.37 to +2.02 | 36 |
    | 32 | 31.79 | 32.46 | 20.50 | 22.70 | -0.51 | -4.97 to +2.61 | 40 |
    | 64 | 23.16 | 23.41 | 15.92 | 16.27 | -1.22 | -6.07 to +3.63 | 37 |
    | 128 | 18.62 | 18.59 | 13.91 | 14.43 | -2.01 | -8.54 to +3.57 | 35 |
    | 255 | 18.45 | 18.60 | 14.24 | 13.92 | -0.32 | -5.25 to +4.66 | 44 |
    | 256 | 16.17 | 16.51 | 12.73 | 12.32 | -1.10 | -7.75 to +5.52 | 37 |

    **Checks.** All 697 Crystal examples, five profile tests and 196
    Linux QEMU clients passed. The latter cover 49 clients in debug
    and release on x86-64 and arm64. The publication and import checks
    covered 240 ordinary and profiled objects including Linux allocation
    certificates. An injected allocation in `ad_may_span` was rejected.
    The Darwin heap observer saw no allocations or releases in the
    Adamas exports. All 82,290 controls and 288 profile pairs matched.
    The allocation contract applies only to Adamas.

    Across 18,174 cases and 5,610,076 FIFO turns the one-turn reference
    agreed with both builds, including first error, cancellation,
    detail and cleanup. All exported metrics matched between like
    builds. In 2,032 precedence cases the probes inside discarded
    trials saw 2,401 speculative failures fall to 1,694 and 1,439 short
    returns fall to 10. Shortenings stayed at 741. An unfair FIFO and
    a broken restore were both detected. ASan and UBSan covered
    both endpoint widths with profiling off and on. Each configuration
    checked 5,820 predicate cases and 249 paired states. Flipping a
    guard, writing during admission or breaking rollback detail caused
    rejection.

    **Decision.** Keep the proven bypass. At one byte the four paired
    series saved 1.94%, 1.21%, 1.16% and 0.98%. At 256 bytes they lost
    0.65%, 1.05%, 0.72% and 3.60%. The middle halves span zero for
    every width. The saved work is repeatable on these inputs. The
    net effect on latency depends on width and shared host load.
    Recheck after changes to lowering, runtime, linked layout, toolchain,
    machine or workload. Revert the guard and its edge metadata together.

    Next measure the cost of classifying lanes on successful groups.
    Compare the out-of-line test with a compact generated classification
    for unconditional entries and a separate branch for mixed exits.
    Require the same rejected groups, FIFO trace and allocation proof.
    Keep the byte-reader gain only if the wider cases also hold up.

<a id="compact-pc"></a>

38. **Classify quantum admission by PC.** The compiler at `d3e08b93`
    emitted one switch over every eligible PC. Even an unconditional
    success could call a protected helper for the current task, each
    ready peer and every recheck at a quantum limit. The new classifier
    packs 64 final PCs per block into two disjoint integer masks.
    It checks unsigned bounds first and shifts only by the low six bits.
    A direct bit admits a trial. A mixed bit selects the unchanged
    frame predicate. Remaining PCs reject. A pending short-circuit
    store is never evaluated early. No task field, counter, extra
    scheduler turn or rollback policy changes.

    Request inlining at the three call sites only. Both helpers remain
    visible to the effect checker before optimization. A byte table
    was refused as an unexpected global reference on Darwin and Linux.
    The immediate masks need no new proof rule. In Darwin debug builds
    of `scoped` and `typed_join`, LLVM 22 reused the entry canary in
    the new leaf predicate. The object check refused both. Disable
    machine instruction scheduling for Darwin debug scheduler objects
    with `no alloc` to retain separate entry and exit loads. Keep the
    existing object checks and the release pipeline.

    **Observed decisions.** An untimed copy recorded 5,880,790 calls
    in 6,912 reports per compiler. The current task accounts for
    1,475,356 calls, peers for 3,760,886 and rechecks for 644,548.
    Direct admission accounts for 5,178,846 calls (88.1%). Mixed
    predicates accepted 389,854 and rejected 124,922. The remaining
    187,168 rejected statically. Each input matched on the count and
    SHA-256 of ordered decisions, histogram, report and committed work.
    Separate probes agreed on attempted and retained loads at all widths.

    Both versions committed 109,630,337 turns in 1,329,930 groups.
    Of those groups, 592,600 repeated no tasks, 377,395 repeated one,
    358,595 repeated two and 1,340 repeated three. Thus 737,330 groups
    (55.4%) repeated at least one earlier task, for 1,098,605 repeated
    tasks in total. Dividing the latter by the group count gives the
    mean of 0.826 repeated tasks per group.

    The width matters. For 576 reports, one-byte reads required
    2,076,880 admission decisions. Of 450,685 groups, 282,968 replayed
    at least one task (62.8%). With 256-byte reads only 56,973
    decisions were needed, including 37,299 budget rechecks. Of
    12,703 groups, 995 replayed a task (7.8%). The potential saving
    from a faster classifier is correspondingly smaller per report.

    **Linked ARM64.** At width one the three call
    sites to `ad_may_span` have disappeared. The inlined test uses
    an unsigned comparison, immediate masks, a variable shift and
    a bit test. Only mixed cases call `ad_mixed_span`. The
    `ad_quanta` stack frame remains 592 bytes. The Darwin object
    text grew by 108 bytes at every width, from 21,948 to 22,056
    at one byte and 21,960 to 22,068 at 256 bytes.

    Start at `ad_quanta` with one ready peer, no pending error and
    local execution allowed. Count the call to `ad_local_allowed`
    but omit its identical body. Include the complete admission
    predicate in call order. For PC 56 after a read and PC 93 before
    final arithmetic the current-task check takes 56 instructions
    before and 38 after. Stop before examining the peer. At PC 54
    with unread input the check rejects. Counting through return
    to FIFO it takes 71 before and 93 after. The mixed test pays
    for both masks and a protected call. The direct test avoids
    that call. These paths exclude the cost of executing a group.

    At 256 bytes the number of instructions between consecutive
    byte loads stays at 26/29/38/29 in both Adamas builds for low,
    high, opening and closing an incident. Go takes 18/16/20/21
    and Rust 15/15/21/18. Each path includes the first load and
    excludes the next one. No syscall or scheduler admission lies
    inside these paths. These are instruction counts on selected
    feasible paths. They give neither cycles nor path frequencies.

    **Isolated entry costs.** Expose the one-byte release
    `ad_quanta` by renaming its symbol and checking the reassembled
    text. Include identical four-task setup in each arm. Use both link
    orders, two byte classes, 24 rounds and four mirrored blocks per
    round and class. Each order gives 192 pairs per state. Two labels
    per implementation give an A/A control. The absolute median A/A
    differences were below 0.08%. Compare the entire state of all 12
    inputs before timing. These calls include the trial and commit
    whenever they occur. The synthetic repeated states have different
    frequencies and branch histories from complete reports.

    | Four-task state | Before ns | After ns | Saved % | Reverse link saved % |
    | --- | ---: | ---: | ---: | ---: |
    | Visible read on current task | 6.26 | 5.89 | +5.71 | +5.65 |
    | Mixed reject on current task | 6.29 | 6.42 | -1.97 | -1.87 |
    | Mixed reject on last peer | 12.32 | 10.49 | +14.81 | +14.93 |
    | Successful byte processing | 42.30 | 39.04 | +7.81 | +7.87 |
    | Three turns from mixed PC 54 | 30.32 | 33.43 | -10.00 | -9.98 |
    | Two turns from direct PC 93 | 28.69 | 25.43 | +11.46 | +11.46 |

    **Complete reports.** Four ready local sockets supply 256 bytes
    each on an Apple M2 Max running Darwin arm64. Go 1.27.5 uses
    `go build`, four goroutines and a buffered channel under
    `GOMAXPROCS=1`. Rust 1.100.1 uses a normal release build and
    Tokio 1.55.1 with four futures in one `join!` on one thread.
    Both receive the width at runtime. Adamas specializes it at
    compile time. All three use the same classification rules.
    Only Adamas has the FIFO reference and allocation obligations here.

    Each of four series contains 24 balanced rounds at each width.
    After four warm calls per arm take the median of 24 timed calls.
    All 110,592 timed reports matched the oracle. Times in µs are
    medians of the four series medians. Savings and quartiles are
    computed over 96 paired round changes relative to the old time.
    A win means a positive paired saving.

    | Read B | Before | Adamas | Go | Rust | Saved % | P25 % | P75 % | Wins |
    | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
    | 1 | 382.53 | 383.74 | 301.19 | 415.45 | -0.21 | -1.47 | +0.82 | 42 |
    | 2 | 206.32 | 206.35 | 153.80 | 199.74 | -0.10 | -1.18 | +1.59 | 46 |
    | 3 | 147.79 | 148.88 | 105.15 | 137.15 | -0.21 | -1.46 | +1.33 | 41 |
    | 4 | 117.07 | 116.59 | 81.45 | 98.69 | +0.30 | -1.16 | +1.63 | 59 |
    | 8 | 70.54 | 70.39 | 46.26 | 48.58 | +0.31 | -1.34 | +2.94 | 52 |
    | 16 | 44.33 | 43.86 | 29.52 | 30.40 | +0.23 | -2.55 | +3.97 | 54 |
    | 24 | 35.41 | 35.94 | 23.32 | 23.50 | +0.44 | -3.32 | +2.04 | 56 |
    | 32 | 30.31 | 30.49 | 20.17 | 20.86 | -0.14 | -3.04 | +2.22 | 44 |
    | 64 | 21.95 | 22.26 | 15.43 | 15.74 | +0.01 | -4.94 | +5.55 | 48 |
    | 128 | 17.41 | 17.50 | 13.90 | 13.15 | +0.12 | -3.26 | +2.59 | 49 |
    | 255 | 17.59 | 17.89 | 13.88 | 13.76 | -0.34 | -5.59 | +2.45 | 45 |
    | 256 | 16.27 | 16.21 | 12.37 | 12.13 | +1.30 | -4.58 | +4.74 | 56 |

    **Reach outside the reader.** Compare the Linux release objects
    from the guest suite on x86-64 and arm64. The same 11 of 47
    function exports changed on both targets, including `cascade`,
    `parallel_await`, `pipeline`, `quantum` and `typed_join`.
    The remaining 36 and all 12 additional replay exports were
    byte-identical. Export headers matched throughout. The other two
    clients are the C kernel probe and the standalone program. Object
    equality measures code generation. Timings require separate runs.

    Three arithmetic programs without sockets all returned
    `11 + 5 * n`. For each shape and n in 1, 16, 128 and 1,024,
    alternate ABBA and BAAB over 48 paired blocks. Check each complete
    export and measure scheduler counts on separate profile builds.
    At 1,024 iterations the single-task binaries were identical and
    used no groups. The two private loops committed 27 groups. Two
    loops yielding on every iteration committed 1,024 groups.
    Counts and results matched on both sides.

    | 1,024 iterations | Before ns | After ns | Saved % | Middle half % | Wins / 48 |
    | --- | ---: | ---: | ---: | ---: | ---: |
    | Solo control | 7275.7 | 7273.7 | -0.02 | -0.13 to +0.20 | 23 |
    | Two loops | 2010.4 | 1991.8 | +0.97 | +0.59 to +1.36 | 46 |
    | Two yielding loops | 38028.6 | 35362.6 | +7.04 | +6.63 to +7.43 | 48 |

    The yielding pair saved 1.67%, 4.80%, 6.76% and 7.04% as n
    increased. This demonstrates transfer to another admission-heavy
    loop on this machine. It gives no general application speedup.

    **Checks.** The one-turn reference matched 18,174 cases and
    5,610,076 FIFO turns including cancellation, competing failures,
    observed errors and cleanup. All public counters agreed. The
    2,032 precedence cases retained all 741 shortenings, 1,694
    speculative errors and 10 short returns. Unfair scheduling and
    damaged rollback were detected. ASan and UBSan covered widths
    1 and 256 with profiling off and on. Each configuration matched
    2,355 decisions, including invalid PCs and mixed branch boundaries,
    249 paired states and all 72 span calls. An incorrect PC 57 decision
    and a preflight write each failed the differential check.

    All 699 Crystal examples, five profile tests and 196 Linux QEMU
    clients passed. QEMU ran 49 clients per architecture and mode
    (x86-64 and arm64, debug and release). The Darwin suite used the
    local manifest for the installed linker. The publication and
    import checks covered 240 ordinary and profiled objects. Injecting
    an allocation into either admission helper failed publication.
    The Darwin heap observer saw zero allocations and releases inside
    the Adamas exports. All 82,290 controls and 288 profile pairs
    matched. This allocation contract covers the Adamas exports only.

    **Decision.** Keep the classifier for frequent direct admissions.
    The two independent arithmetic loops and the isolated direct
    commits benefited. A successful mixed exit at PC 54 became more
    expensive in both link orders. The socket workload has no clear
    overall gain. At one byte the four paired medians were -0.10%,
    -0.03%, -0.69% and -0.21%. At 256 bytes they were +1.36%,
    +1.29%, +0.72% and +1.80%. Every width's middle half includes
    zero. Recheck after changes to code generation, toolchain,
    machine, layout or workload. Revert the masks, inlining requests
    and Darwin debug adjustment together to restore the old path.

    **Follow-up.** The next experiment isolates the four zero-time
    descriptor admission polls in `ad_execute` and checks error precedence
    when a later slot fails validation.

<a id="batch-poll"></a>

39. **Batch the descriptor admission poll.** At `6a1d3664` the regional
    monitor entered the kernel four times for flags and four times
    for admission polls. All four sockets already held their input.
    Ordinary scheduler polls after admission were zero. The new
    [admission contract](ADAMAS_SCHEDULER_SDD.md#batch-admission)
    keeps the four flag checks and issues one poll for the full set.
    This applies to a descriptor-bearing export independently of
    worker code, read width, local fusion and quantum selection.

    The only successful admission poll site takes the static descriptor
    count from the exported signature. Both target validators require
    that literal and timeout zero. The helper for a rejected prefix
    takes one watch at a time and cannot run for a single-slot export.
    It preserves earlier watch errors before reporting the first
    local validation failure. Every retry clears all returned events.
    Only a successful check of the entire set permits transfer.
    An aggregate syscall failure remains visible as `AD_IO`. Failed
    calls do not specify per-watch results. As with any syscall count
    change, resource exhaustion or an injected error on the Nth syscall
    need not occur at the same point.

    **Controls.** The old code failed the new two-slot interposition and
    profile checks in both modes. The four-slot regression includes
    a scalar parameter, a later blocking descriptor, an earlier invalid
    watch, dirty results after interruption and rejection of the final
    watch. A subsequent successful call must still read all original
    data. Both target checks reject substituted or dynamic counts and
    nonzero or dynamic timeouts. An injected allocation in either
    `ad_execute` or `ad_reject_prefix` prevented publication.

    The 42-file suite and focused supplements passed 703 distinct
    Crystal examples. Five Python tests and 196 Linux QEMU clients
    passed (49 per architecture and mode). Darwin used a local manifest
    for the installed linker. Publication and import checks covered 240
    ordinary and profiled objects. The Darwin heap observer saw zero
    allocations and releases inside the tested Adamas exports. All
    82,290 control reports matched, including delayed feeds. The 288
    preloaded profile pairs differed only in `admission_polls` (4 to 1).
    The run remained 62,288 bytes. Eight differential checks matched
    18,174 cases and 5,610,076 FIFO turns. The precedence suite retained
    all 741 shortenings, 1,694 speculative errors and 10 short returns.
    The byte-path diagnostic matched across all widths. The allocation
    contract is limited to the checked Adamas exports.

    **Timing.** Apple M2 Max, Darwin arm64 release. Feed four preloaded
    sockets of 256 bytes each. Include the per-report setup, reads,
    computation, completion and close. Exclude the harness's input
    preparation. Go 1.27.5 used one P and four goroutines. Rust 1.100.1
    joined four futures on Tokio 1.55.1's current thread. Adamas
    specialized its buffer width. Go and Rust took it at runtime.
    Four series covered 12 widths and 110,592 timed reports. Each
    cell in microseconds is the median of four series medians, each
    over 24 balanced rounds with four warm and 24 timed calls per
    implementation. Compute savings separately from the 96 paired
    round medians as `100 * (before - after) / before`. Positive values
    mean less elapsed time. The middle half measures dispersion.

    | Bytes | Before µs | After µs | Go µs | Rust µs | Saved % | Middle half % | Faster / 96 |
    | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
    | 1 | 380.19 | 374.10 | 299.43 | 407.32 | 1.06 | 0.42 to 2.21 | 81 |
    | 2 | 205.48 | 204.12 | 152.01 | 203.85 | 0.78 | -0.37 to 1.70 | 66 |
    | 3 | 148.26 | 147.49 | 105.47 | 138.37 | 0.76 | -0.25 to 1.59 | 68 |
    | 4 | 117.32 | 115.54 | 81.53 | 101.95 | 0.90 | 0.11 to 3.01 | 73 |
    | 8 | 71.46 | 70.19 | 45.62 | 50.61 | 1.83 | 0.87 to 3.11 | 84 |
    | 16 | 46.52 | 45.64 | 28.38 | 33.40 | 2.19 | 0.14 to 4.07 | 73 |
    | 24 | 37.10 | 37.06 | 24.26 | 25.32 | 2.50 | 0.57 to 4.65 | 76 |
    | 32 | 32.42 | 30.75 | 20.52 | 21.89 | 3.51 | 1.81 to 5.28 | 80 |
    | 64 | 23.25 | 22.02 | 15.32 | 15.85 | 5.44 | 3.90 to 7.93 | 84 |
    | 128 | 17.91 | 16.98 | 12.51 | 13.55 | 4.70 | 2.16 to 8.18 | 78 |
    | 255 | 17.67 | 17.11 | 12.52 | 13.60 | 4.36 | 1.30 to 7.86 | 78 |
    | 256 | 16.34 | 15.63 | 12.11 | 12.03 | 5.73 | 2.46 to 7.27 | 87 |

    **Attribution.** A separate diagnostic returned immediately after
    admission in the captured runtime. It checked ownership, restored
    the four slots and reused the same socket pairs. Across 24 balanced
    rounds of 1,024 calls per arm, the median paired saving with all
    four sockets ready was 1.01 µs (35.55%) and 1.04 µs (36.01%) in
    reverse link order. Empty sockets saved 24.30 and 25.01 µs. The
    diagnostic has its own code layout and call wrapper. Its absolute
    difference cannot be subtracted from a complete report.

    In linked Darwin arm64 code at width 1 the old `bl _ad_sys_poll`
    followed `mov w1, #1` inside a four-trip loop. The new successful
    path leaves that loop before setting `w1 = 4` and `w2 = 0`.
    Four halfword tests precede the first ownership store. Count
    executed calls separately from cold retry and rejection sites.
    Object text grew by 404 bytes at every width.

    The successful linked path from entry to the store of `nfds`,
    including helpers and excluding kernel bodies, went from 996
    instructions to 873. Four flag syscalls remained. At width 256 the
    low, high, open and close paths between byte loads retained 26,
    29, 38 and 29 instructions in both Adamas builds. Go used 18, 16,
    20 and 21. Rust used 15, 15, 21 and 18. These static paths exclude
    reads and scheduling. They do not measure cycles.

    A separate ASan and UBSan harness passed 15 admission cases on
    each captured C body with mockable host calls. Negative controls
    detected the old poll count, stale events after interruption and
    a skipped earlier error. The harness disables private syscall
    wrappers. The object and heap checks above cover the real exports.

    **Event queues.** A separate Darwin API probe covered 4, 16 and
    64 valid sockets with zero, one or all ready. At four ready sockets
    one poll took 1.04 µs. Creating a kqueue, registering and checking
    all watches in one kevent call and closing the queue took 1.55 µs.
    A previously registered queue took 0.38 µs. With one ready socket
    out of 64 the respective times were 10.21, 11.67 and 0.26 µs.
    Each median covers 24 balanced rounds of 128 zero-time probes.
    This is host API evidence. It excludes queue maintenance on the
    persistent path and does not measure Linux epoll. The preloaded
    monitor performed no later scheduler polls. A persistent backend
    needs a separate long-lived workload with repeated waits, changing
    registrations, cancellations, descriptor reuse, FIFO tie-breaking
    and a new kernel-effect proof on each target.

    **Decision.** Keep batched admission. All four series favored it
    at every width, though the middle half crosses zero at widths 2
    and 3. Recheck after changing the toolchain, host, workload or
    emitted layout. Revert the admission code and both effect checks
    together to restore singleton probes.

    Next test the byte loop on its own. Branch directly on checked
    arithmetic failure, promote read-only frame words or hoist a budget
    check only for proven prefixes. Preserve identity turns and compare
    low and high bytes plus both incident transitions. Measure the
    ready `read_into` path separately. Finally consider executing
    private work ahead and publishing at the original FIFO turn only
    with a proof covering cancellation, slot reuse, intervening I/O,
    profiles and first failure. A high replay count alone cannot
    justify moving a visible boundary.

<a id="persistent-reactor"></a>

40. **Reuse readiness subscriptions across waits.** At `fc1016f0` the
    runtime handed the current watch set to poll on every scheduler
    sample. The ready-input monitor in step 39 never exercised that
    path. The [reactor contract](ADAMAS_SCHEDULER_SDD.md#persistent-readiness-queues)
    addresses repeated parks in a single live export. It keeps batched
    admission and creates the queue only on demand. Linux uses epoll
    and Darwin uses kqueue. A timer without watches, a replay and
    an immediate transfer need no queue.

    **Risk and falsifier.** Kernel order can disagree with FIFO order.
    A delayed event can target a descriptor whose owner has changed.
    Fold tagged events into direction masks and consult the original
    task and arm order. Retire a watch before cancellation or transfer.
    Stale tags must leave the replacement asleep. A duplicated event
    must never cause two transfers. Preserve the first failure and
    report cleanup separately even if closing the queue fails. The
    [fault probe](../spec/native/fixtures/hosted_scheduler/reactor_state.c)
    runs these cases on the real scheduler with a scripted Darwin
    boundary. Reversing dispatch, accepting stale tags and skipping
    retirement each break a distinct assertion under ASan and UBSan.

    **Effect boundary.** The generated export has fixed-size storage.
    A watch-bearing run gains 32 bytes and eight per descriptor, within
    the existing 65,536-byte cap. Kernel memory and one queue descriptor
    are additional resources. Exhaustion remains observable. Require
    matching header and object for profiles. The six queue counters
    follow the old fields. See the [ABI checks](ADAMAS_SCHEDULER_CHANNELS_SDD.md#darwin-kernel-calls-and-trust-boundary)
    and [profile contract](ADAMAS_SCHEDULER_SDD.md#profiling-native-execution).
    Check syscall selectors, arguments and callers in compiler-owned IR
    and verify the machine entry templates in Mach-O and ELF. Keep the
    short AArch64 Linux readiness scatter scalar for `no alloc` so the
    proof needs no new SIMD instruction classes.

    **Correctness.** Across four groups, 43 spec files covering the scheduler,
    allocation checks and CLI passed 715 examples in total. A focused
    rerun after the Darwin ABI and caller checks passed 108 examples,
    including a new rejection test for an injected allocation in each
    of seven reactor helpers. Six collector tests passed. Linux x86-64 and
    AArch64 each ran 51 clients in debug and release under QEMU
    (204 passes). The [kernel probe](../spec/native/fixtures/hosted_scheduler/linux/kernel_probe.c)
    exercises ADD, MOD, DEL and an event buffer against a protected
    page. A regular-file client checks fallback. The [native listener test](../spec/native/adamas_scheduler_multiplex_spec.cr)
    parks 126 directions on 63 socketpairs, with one queue, 252 filter
    changes and no fallback. The [socket handoff](../spec/native/fixtures/hosted_scheduler/reactor.c)
    needs two registration changes for up to 128 successive parks
    while a duplicate descriptor stays open.

    The eight step 39 differential suites matched 18,174 cases and
    5,610,076 task, PC and FIFO turns against `fc1016f0`. Compare
    common counters after checking the 40-byte run-size increase
    in one-descriptor fixtures. Broken FIFO and checkpoint restore
    controls still fail. These preloaded fixtures check scheduler
    semantics. Live kernel ordering is covered separately by scripted
    batches, socketpairs, failure and cancellation clients.

    **Long-lived connections.** On an Apple M2 Max running macOS
    26.7.3, one invocation served 128 one-byte request/reply exchanges
    per Unix socketpair. The peer varied each request and checked every
    response, aggregate and EOF. Sparse traffic drains one connection
    before driving the next. The other workload sends one request on
    every connection before collecting the replies for that round.
    The timed interval starts after host startup and socket creation.
    It includes work inside the call, including waits and cleanup.
    Go 1.27.5 used GOMAXPROCS=1. Rust 1.100.1 used Tokio 1.55.1 on
    its current-thread runtime. Adamas used the same local Darwin
    manifest with Clang 22.1.8 for both builds. The 12 ordinary and
    profiled Adamas objects imported only the stack guard. The host
    observed no allocator activity inside the exports.

    Three blocks per shape covered every permutation of the four
    programs once per block. The 1,440 timed calls checked 1,511,424
    responses. Values are whole-call medians in ms over 72 trials.
    The last column compares the new median with the previous one.

    | Sockets and traffic | Old poll | Reactor | Go | Rust / Tokio | Change |
    | --- | ---: | ---: | ---: | ---: | ---: |
    | 1 | 1.221 | 1.138 | 1.116 | 1.150 | −6.8% |
    | 4 sparse | 62.213 | 55.595 | 4.429 | 4.480 | −10.6% |
    | 4 all | 2.037 | 2.204 | 1.786 | 1.211 | +8.2% |
    | 16 sparse | 344.788 | 230.606 | 18.055 | 17.781 | −33.1% |
    | 16 all | 14.464 | 15.874 | 4.499 | 4.210 | +9.8% |

    At 16 sparse sockets the reactor won 72 of 72 pairs. The three
    block changes were −33.4%, −33.3% and −32.3%. Its p95 was 236.601
    ms versus 366.016 ms for poll. At 16 sockets driven together it
    won 3 pairs and regressed in every block. The single-socket result
    changed sign between blocks. Treat it as inconclusive. The shared
    host, local sockets and message size limit transfer. QEMU provides
    Linux correctness evidence only.

    **Why the gap survives.** In three separate 16-socket sparse
    profiles the median run made 30 filter changes, 33,295 queue
    waits and 565,337 task-slot inspections. Only 127 waits permitted
    sleeping. The old build made 33,296 polls and inspected 565,354
    slots. Both executed 35,443 dispatches and retried 142 reads.
    Keeping subscriptions reduces kernel registration work while the
    scheduler continues sampling between local steps. These counters
    identify frequency. They do not attribute elapsed time to a
    particular instruction or syscall.

    In the linked 16-socket Darwin executables, `ad_poll` grew from
    165 to 189 instructions. The new `ad_reactor_wait` spans 266,
    with a 52-instruction `kevent` wrapper versus 37 for `poll`.
    Static lengths include guards and failure paths. The Adamas
    wrappers issue `svc #0x80`. Go registers two changes together
    in `netpollopen`, then waits separately via its libSystem
    trampolines. Tokio uses Mio's separate registration, poll and
    wake paths. Both Linux release objects contain the three epoll
    transitions listed in the ABI contract.

    **Decision.** Keep the persistent backend for repeated waits.
    Retain the mixed result as a regression target. Next isolate
    zero-time sample frequency from the cost of gathering watches
    and applying a batch. Demand the same task and arm order, first
    failure and cancellation boundaries under interleaved arrivals
    before skipping a sample. Repeat sparse and full traffic together.
    Remeasure after scheduler, toolchain, host or workload changes.
    Roll back the queue, compiler checks, counters and matching headers
    together to recover the step 39 poll path.

<a id="io-sampling"></a>

41. **Share a nonblocking sample across private turns.** At `b4b8cce6`
    a parked reader forced a kernel wait at every local turn. A persistent
    registration alone did not change that frequency. The [sampling
    contract](ADAMAS_SCHEDULER_SDD.md#validating-a-private-prefix-with-io-waiters)
    permits one open reactor and one runnable head to validate 2–16
    frame-local turns at once. Keep that head in place while sampling.
    A successful observation with no matching active events commits the
    prefix. All returned events must decode against current registrations.
    On any uncertainty restore the private frame, retaining the ordinary
    sample, transfers, errors and FIFO wakes. A speculative failure instead
    restores the frame and error detail before the ordinary sample.
    Replay, timers, listeners and competing ready tasks keep their cadence.

    **Falsifier.** Always return to arbitration at a visible exit. In an
    instrumented pipe client the child held one byte of a two-byte read.
    The validating wait ran with 87 committed turns. With EOF injected at
    turn 103, after 16 private turns and just before cancellation, both
    schedulers reported `AD_SHORT` with detail 1. Reusing the validation
    removed the observation at 103 and returned 37 successfully. This
    mutant changed 32 outcome tuples. The trigger is a logical boundary.
    EOF already buffered at the earlier wait would cause rollback.
    The [state probe](../spec/native/fixtures/hosted_scheduler/io_sampling_state.c)
    pins that second observation, partial transfers, error precedence,
    wrapped FIFO order and stale events. It passed ASan and UBSan and
    rejected six faulty variants.

    **Order and allocation.** Eight preloaded differential programs
    matched 18,174 cases and 5,610,076 task/PC/FIFO turns. The pipe client
    also matched 61 empty schedules and 2,368 controlled arrivals with
    243,704 turns, including 1,123 short reads, 553 overflows and 96
    cancellations. These compare readiness at shared logical boundaries.
    They do not reproduce arbitrary wall-clock races or transient readiness
    between samples. The [empty pipe case](../spec/native/adamas_scheduler_poll_skip_spec.cr)
    adds 160 logical dispatches and enqueues with ten additional samples.
    The stack checkpoint reuses the proven frame ranges. No runtime
    allocator, import exception, ABI field or kernel capability was added.
    Darwin and Linux IR guards reject injected allocation in the sampling
    and checkpoint helpers. The 44 scheduler spec files passed 719 examples.
    QEMU ran 51 clients in debug and release on each of Linux x86-64 and
    AArch64, including the private-loop reactor client, for 204 passes.
    Kernel queue memory remains outside the user-space `no alloc` claim.

    **Long-lived sockets.** The same Apple M2 Max served 128 one-byte
    request/reply turns on each Unix socketpair. Sparse drives one socket
    to completion at a time. All drives every socket each round. The table
    gives median whole-call milliseconds across 72 unprofiled trials per
    cell in three balanced blocks. The common peer verified 1,511,424
    responses, 11,808 EOF checks, traces and sums in 1,440 calls. Both
    Adamas builds used the same Darwin manifest with the installed linker
    hash. Go used one P and Tokio used a current-thread runtime. The timed
    call excludes peer setup. Go wraps descriptors and Tokio sets their
    mode inside it. Adamas sets their mode beforehand.

    | Sockets and traffic | Step 40 | Step 41 | Go | Rust / Tokio | Change |
    | --- | ---: | ---: | ---: | ---: | ---: |
    | 1 | 1.134 | 1.122 | 1.130 | 1.140 | −1.1% |
    | 4 sparse | 56.016 | 16.507 | 4.514 | 4.509 | −70.5% |
    | 4 all | 2.153 | 2.180 | 1.891 | 1.239 | +1.2% |
    | 16 sparse | 231.916 | 71.112 | 18.015 | 17.674 | −69.3% |
    | 16 all | 16.084 | 16.064 | 4.752 | 4.298 | −0.1% |

    Step 41 won 71/72 sparse pairs at four sockets and 72/72 at sixteen.
    In the latter case the three blocks changed by −69.6%, −69.5% and
    −69.2%. Whole-call p95 fell from 238.915 to 75.675 ms. The other
    shapes won 35, 34 and 38 pairs respectively. No consistent material
    gain appeared under simultaneous traffic or on one socket.

    Three separate diagnostic pairs per shape matched logical counters,
    sites and run size. At sixteen sparse sockets the median nonblocking
    count fell from 33,168 to 8,032, slot inspections from 565,337 to
    138,025 and total reactor waits from 33,295 to 8,159. Both arms
    recorded 127 blocking waits, 30 registration changes, 142 read retries,
    35,443 dispatches and a 60,912-byte run. At four sparse sockets the
    nonblocking count fell from 6,531 to 1,581. At sixteen driven together
    it moved from 1,940 to 1,898. The remaining sparse gap to Go and
    Tokio is about fourfold. These profiles cannot price an individual
    syscall or assign the entire speedup to it.

    **Assembly and decision.** In the linked 16-socket Darwin hosts the
    new 63-instruction `ad_io_turns` checkpoints on the stack, passes 16
    to `ad_span`, tests the `ad_poll` result and restores on rejection.
    The validation and ordinary poll sites are mutually exclusive.
    `ad_execute` grew from 492 to 498 instructions, `ad_reactor_wait` from
    266 to 280 and `ad_poll` shrank from 189 to 186. The 52-instruction
    `kevent` wrapper still issues `svc #0x80`. Go separates registration
    and wait via libSystem. Tokio uses Mio registration and polling.
    Static lengths include cold paths. Linux release objects show epoll
    create, control and wait. QEMU supplies correctness evidence only.

    Keep the bounded single-head optimization. Next measure how many
    remaining samples at visible exits carry active events and separate
    watch gathering from kernel time. Keep the partial-EOF counterexample
    as a guard. Remeasure after changes to scheduler, code generation,
    toolchain, host or traffic. Omitting `AD_IO_SPAN` recovers per-turn
    sampling. Revert the feature together to restore the step 40 backend.

<a id="io-cost"></a>

42. **Measure which I/O samples advance work.** At `9ffbf05c` a raw
    kernel event could belong to a retained registration with no waiter.
    Counting records as progress would also conflate a multi-event batch
    with multiple samples. The [profile extension](ADAMAS_SCHEDULER_SDD.md#classifying-a-nonblocking-io-sample)
    counts each zero-time scheduler wait once per outcome. Useful means
    a partial transfer, a wake, listener readiness for arbitration, or a
    failure during that wait. Progress and failure in one call count once.
    An active transfer that returns would-block is not progress. A stale
    record cannot certify an inactive batch. Count prefix validation
    separately because an empty sample can certify private work.

    **Measured utility.** Five profiled calls per case, each with 128
    one-byte exchanges per Unix socketpair. Pool numerators and matching
    denominators. Exclude registration changes, admission and blocking
    requests. No interrupts or errors occurred in these successful calls.

    | Traffic | Zero-time waits | Positive batches | Dormant only | Useful | Useful ordinary / ordinary | Prefix commits / validations |
    | --- | ---: | ---: | ---: | ---: | ---: | ---: |
    | 1 | 0 | 0 | 0 | n/a | 0 / 0 | 0 / 0 |
    | 4 sparse | 7,905 | 2,583 | 2,568 | 15 (0.19%) | 0 / 4,080 | 3,810 / 3,825 |
    | 4 all | 725 | 650 | 0 | 650 (89.66%) | 645 / 715 | 5 / 10 |
    | 16 sparse | 40,160 | 18,153 | 18,078 | 75 (0.19%) | 0 / 21,045 | 19,040 / 19,115 |
    | 16 all | 9,224 | 4,413 | 1,746 | 2,667 (28.91%) | 2,667 / 9,224 | 0 / 0 |

    With sixteen sparse connections, 45.2% of samples returned records.
    Only 75 advanced I/O, all during prefix validation. Successful
    validations committed 144,719 logical turns. Each ordinary boundary
    still has to preserve the step 41 partial-EOF witness. The sparse
    peer drives one socket to completion at a time. Driving all sockets
    each round changes the conclusion even at the same connection count.

    **Cost on Darwin arm64.** A separate diagnostic captured emitted C,
    checked the original object against the unprofiled release and
    bracketed the watch loop and zero-time wait separately. Subtract
    adjacent timestamp cost within each run and take the median of nine
    run means. On sixteen sparse sockets the loop visited 16.92 slots
    per sample and took about 16 ns. The raw wait took 13.80 μs on empty
    returns and 5.37 μs on positive returns. At sixteen active sockets
    the corresponding estimates were 20 ns, 13.82 μs and 2.35 μs.
    These intervals include descheduling. The loop excludes registration
    and the wait excludes event processing. Small loop estimates approach
    clock resolution. Avoid adding them to uninstrumented medians.

    A second probe extracted the gathering loop with the actual task
    layout and both direction masks. Across 20 paired batches of 8,192
    calls, subtracting a noinline call control gave 11.6 ns for 17 slots
    with one watch and 24.6 ns with 15 watches. The isolated Darwin
    wrapper with 15 registered pipes took 12.34 μs with no data and
    0.79 μs with all 15 readable. Idle pipes here return zero records.
    Dormant positive batches in the profile instead come from retained
    registrations that have data but no corresponding current waiter.

    **Timeout control.** Apple's [kqueue manual](https://github.com/apple-oss-distributions/xnu/blob/main/bsd/man/man2/kqueue.2)
    specifies two ways to request an immediate poll. With sixteen socket
    registrations, no data and 12 balanced trials of 1,024 calls, the
    median elapsed cost per call was 12,113 ns for `kevent` with a zero
    timespec, 12,110 ns for `kevent64` with the same timespec and 179 ns
    for `kevent64` with `KEVENT_FLAG_IMMEDIATE`. With one socket readable
    throughout, the measurements were 246, 245 and 229 ns. Changing the
    record format alone did not reproduce the difference.

    A separate diagnostic port of the captured C used the same executable,
    conversions and libSystem `kevent64` calls on both arms. Only zero
    waits selected a different timeout form. In 36 alternating pairs,
    then 36 with reversed order, median paired time changed by −72.9%
    and −72.2% on sixteen sparse sockets, −63.5% and −64.8% on sixteen
    driven together, and −70.8% and −70.9% on four sparse sockets.
    Four driven together regressed by 9.7% and 5.3%. All six 12-pair
    blocks in that case regressed. The one-socket control has no
    zero-time waits. The two diagnostic series passed 755,712 byte and
    5,904 EOF checks. This port is outside the sealed compiler path.
    A faster return can change when readiness becomes visible.

    **Whole calls.** Two complete series on an Apple M2 Max, macOS
    26.7.3. Each cell gives the first and second medians in milliseconds.
    Each series used 72 unprofiled calls per cell in three balanced
    24-order blocks. The same peer checked 3,022,848 responses, aggregate
    sums, traces and 23,616 EOFs across the 2,880 timed calls. As in
    step 41, Go used one P and Tokio one current-thread runtime. Go wraps
    descriptors and Tokio sets their mode inside the timed region.
    Adamas sets their mode beforehand. Both Adamas compilers used one
    local Darwin manifest differing only in the installed linker hash.

    | Traffic | Step 41 | Step 42 | Go 1.27.5 | Rust 1.100.1 / Tokio 1.55.1 |
    | --- | ---: | ---: | ---: | ---: |
    | 1 | 1.629 / 1.175 | 1.739 / 1.166 | 1.842 / 1.190 | 1.532 / 1.153 |
    | 4 sparse | 19.318 / 16.680 | 18.636 / 16.745 | 6.162 / 4.542 | 5.851 / 4.570 |
    | 4 all | 2.732 / 2.140 | 2.663 / 2.194 | 3.119 / 1.949 | 2.161 / 1.257 |
    | 16 sparse | 83.960 / 71.825 | 84.290 / 72.351 | 23.228 / 18.058 | 21.218 / 17.858 |
    | 16 all | 19.447 / 16.217 | 19.444 / 16.344 | 8.206 / 4.974 | 7.241 / 4.417 |

    Background load varied. The two Adamas arms had byte-identical
    unprofiled objects and linked hosts at all three widths. Their
    differences measure variation. In a separate nine-run observer
    study at sixteen sparse sockets, Go requested a median 2,047
    zero-time `kevent` waits and Tokio 16. With all sixteen driven
    together they requested 793 and 2. Adamas recorded 8,032 and 1,880.
    The Go and Tokio counts include runtime housekeeping across the
    whole process. The Adamas counts cover one export. A positive kernel
    result alone cannot identify task progress in another runtime.

    **Assembly.** In the linked 16-socket Darwin executable, the
    186-instruction `ad_poll` checks the waiter mask, then walks task
    states with a 632-byte stride. The 280-instruction `ad_reactor_wait`
    zeroes the timespec with `stp xzr, xzr` and passes its address for
    immediate samples. The 52-instruction `ad_sys_kevent` selects 363
    and executes `svc #0x80`. Go's `runtime.netpoll` (232 instructions)
    reaches libSystem through the kevent trampoline. Tokio uses Mio's
    `Poll::poll` (52) and separate registration (84). These lengths
    include cold paths and measure different units of work. The Linux
    release objects still contain epoll create, control and wait.

    **Checks and decision.** The ordinary schedule, capabilities and ABI
    stay unchanged. The extra 96 bytes belong to the caller's profiled
    result. The compiler profile adds no clock reads or allocator imports.
    Darwin and Linux LLVM guards rejected injected allocation in the
    sample helper. The 44 scheduler spec files passed 720 examples and
    the reader passed 13 tests. QEMU passed 51 clients in debug and
    release on each of x86-64 and AArch64. The strengthened Linux
    listener also passed all four modes with a required nonzero count
    of immediate fallback polls. Eight differential programs matched
    18,174 cases and 5,610,076 FIFO turns. A further 61 empty schedules
    and 2,368 controlled arrivals matched, including 1,123 short reads,
    553 overflows and 96 cancellations. The ASan/UBSan state probe
    rejected ten faulty variants. These checks cover user-space work,
    excluding kernel memory, external diagnostics and host formatting.

    Keep the current observation boundaries. Next test a sealed Darwin
    immediate wait with explicit ABI, effect and object checks. Require
    the partial-EOF witness, stale registrations, first-error precedence
    and four active sockets as controls before adopting it. Recheck on
    changes to backend, host, toolchain or traffic. Linux timing remains
    open. Revert the profile group and reader together to roll back.

<a id="io-immediate"></a>

43. **Request immediate Darwin readiness explicitly.** At `2347dd1f`,
    step 42 identified a costly empty poll and a four-socket slowdown
    in a diagnostic port. The [reactor](../src/adamas_v2/native/scheduler/reactor.c)
    now uses one wide ABI for changes, finite waits, indefinite waits
    and samples. Only a zero budget sets `KEVENT_FLAG_IMMEDIATE` with
    no timespec. A finite wait passes a timespec and no flags. An
    indefinite wait passes neither. Changes use one input and no output.
    The [XNU entry](https://github.com/apple-oss-distributions/xnu/blob/main/bsd/kern/syscalls.master#L534)
    takes flags before timeout. Ordinary code calls libSystem. The
    [closed path](ADAMAS_SCHEDULER_CHANNELS_SDD.md#darwin-kernel-calls-and-trust-boundary)
    uses selector 369 with seven fixed registers. Linux retains epoll.

    **Safety boundary.** Pin the SDK record size, alignment, offsets,
    flag value and timespec layout. Preserve all 64 tag bits and zero
    the two extension fields on updates. At maximum width the automatic
    event array grows from 4,096 to 6,144 bytes outside the unchanged
    65,536-byte run limit. The former register check accepted swapped
    assembly inputs of the same LLVM type. Verify the argument setup
    from all seven parameters to the trap, including zero extension
    of flags, then validate selector, trap and error normalization in
    Mach-O. Reject other lowerings pending review. All twelve normal
    and profiled Darwin objects imported only stack guard data. The
    allocation and release observer stayed quiet across host calls.
    The guarantee covers the user-space export. It excludes kernel
    allocations, the caller and diagnostic instrumentation.

    **Three timed series.** Same persistent Unix socketpair workload as
    step 42 on an Apple M2 Max, macOS 26.7.3. Each row gives medians
    in milliseconds for a complete call. Series A and B ran back to
    back. C repeated the same binaries under lower observed host load
    after the scheduler suite. Each cell covers 72 unprofiled calls
    in three blocks, each covering all 24 host orders. A socket
    exchanges one byte each way per turn, 128 turns in all. Sparse
    traffic drives each connection to completion in turn. Lockstep
    traffic waits for every reply before sending the next round.
    The peer verified 4,534,272 responses, sums, traces and 35,424
    EOFs in 4,320 calls. The last column compares the medians.

    | Traffic | Run | Step 42 | Step 43 | Go | Rust / Tokio | Change |
    | --- | --- | ---: | ---: | ---: | ---: | ---: |
    | 1 | A | 1.266 | 1.074 | 1.444 | 1.141 | −15.2% |
    | 1 | B | 1.507 | 1.283 | 1.600 | 1.682 | −14.9% |
    | 1 | C | 1.132 | 1.145 | 1.115 | 1.158 | +1.2% |
    | 4 sparse | A | 17.800 | 5.112 | 5.037 | 5.363 | −71.3% |
    | 4 sparse | B | 18.460 | 6.206 | 5.865 | 6.387 | −66.4% |
    | 4 sparse | C | 16.515 | 4.853 | 4.464 | 4.496 | −70.6% |
    | 4 lockstep | A | 2.073 | 2.273 | 2.504 | 1.421 | +9.7% |
    | 4 lockstep | B | 2.230 | 2.516 | 2.738 | 2.058 | +12.8% |
    | 4 lockstep | C | 2.145 | 2.288 | 1.781 | 1.256 | +6.7% |
    | 16 sparse | A | 80.794 | 23.931 | 19.690 | 20.524 | −70.4% |
    | 16 sparse | B | 81.936 | 24.741 | 22.822 | 21.941 | −69.8% |
    | 16 sparse | C | 71.190 | 19.456 | 17.699 | 17.511 | −72.7% |
    | 16 lockstep | A | 17.362 | 6.065 | 5.361 | 5.072 | −65.1% |
    | 16 lockstep | B | 17.527 | 7.595 | 5.686 | 6.351 | −56.7% |
    | 16 lockstep | C | 16.200 | 5.766 | 4.746 | 4.313 | −64.4% |

    Both compilers used the same local Darwin manifest with only
    the installed linker hash changed. Go 1.27.5 used one P and
    Rust 1.100.1 used Tokio 1.55.1 on a current thread. Go wraps
    descriptors and Tokio configures them inside the timer. Adamas
    sets their mode before timing. The one-socket control made no
    immediate reactor calls. Its median paired changes were −4.8%,
    +0.7% and +0.1%. No consistent benefit there.

    **Four-socket regression.** With a barrier the median paired
    changes were +9.4%, +10.6% and +6.7%, positive in all nine
    blocks and both orders of the two Adamas hosts in every series.
    Step 43 won 69 of 216 pairs. The p95 rose from 2.809 to 3.999 ms,
    5.168 to 6.575 ms and 3.142 to 3.629 ms. Five separate profiles
    per version showed productive immediate samples falling from
    635/719 (88.3%) to 21/2,035 (1.0%). Median retryable reads rose
    from 131 to 508 for 512 replies. Waits allowed to block rose from
    zero to 127. A blocking-capable call need not have slept.

    The peer queues the first four bytes in advance. A fast empty
    sample can let the other readers reach their next read before the
    peer sends the next round. All four can then park. With 127
    subsequent rounds this accounts for 508 failed reads. A slower
    check can observe the next round and let peers read directly.
    With four registrations an empty direct `kevent64` call took
    12,097 ns with a zero timespec and 177 ns with the immediate flag.
    With one readable socket the figures were 248 and 232 ns. Each
    median covers 12 batches of 1,024 calls with balanced API order.

    **Change the peer pacing.** A diagnostic switched only the zero
    wait form in one executable per mode. With the barrier, 16 profiles
    per arm showed a rise from 131 to 508 median EAGAINs and from
    zero to 126 waits with all four readers parked. Median EINTR
    stayed at zero. Across 24 unprofiled ABBA or BAAB groups the
    median paired time change was +1.4% with mixed signs by block.
    Refilling each socket after its own reply gave −25.4% (24 wins).
    Keeping four requests in flight per socket gave −8.1% (18 wins).
    Both had zero median four-reader waits despite more EAGAINs.
    Preloading every request prevented all polling. The initial
    alternating test still showed a 22% time gap in that control.
    Equal-length environment settings and balanced ordering reduced
    it to 0.2%. These controls show the parking mechanism. They leave
    the precise share of elapsed time due to parking unresolved.

    **Assembly and cross-checks.** With 4 and 16 sockets the linked
    wait shrank from 280 to 279 instructions. The former zero-time
    path used `stp xzr, xzr` and passed a stack address. The new
    `cmp w4, #0` and `cset w5, eq` select the flag. This workload
    has no finite timer, so LLVM specializes the timeout to null
    inside the wrapper. It loads x6, selects 369, executes
    `svc #0x80` and conditionally negates x0 on carry. The protected
    wrapper grew from 52 to 57 instructions. Go's 232-instruction
    `runtime.netpoll` reaches libSystem through its trampoline.
    Tokio uses Mio's poll and registration functions (52 and 84
    instructions). These static lengths cover different work. In
    nine separate whole-process observations on four lockstep sockets
    Go requested a median 222 zero-time kevent calls and Tokio one.
    These counts include runtime housekeeping.

    **Verification and decision.** The 44 scheduler spec files passed
    720 examples. The reader passed 13 tests and processed all 50
    long profiles. Before the final Darwin-only IR guard,
    debug and release QEMU each passed 51 clients on x86-64 and
    AArch64. All twelve Darwin study objects were identical across
    that guard change. Eight preloaded suites and controlled arrivals
    matched 20,542 inputs and 5,853,780 FIFO turns, plus 61 empty
    calibrations. Arrivals included 1,123 short reads, 553 overflows
    and 96 cancellations. EOF on a partial word immediately before
    cancellation still reports SHORT with detail 1. Reusing an earlier
    sample incorrectly returned success. The ASan/UBSan state probe
    rejected twelve faulty variants. Direct probes exercised a page
    boundary, high tag bits, EBADF, EFAULT and finite waits at both
    optimization levels.

    Keep every sample boundary and ordered wake pass. Given the same
    arrivals the traces match. Live batches can differ. Do not select
    a policy by socket count. Next measure the cost of parking the
    final reader and resuming a ready batch under controlled peer
    delays. Require the partial-word counterexample, unchanged error
    priority and both sparse and lockstep controls before changing
    policy. Recheck on compiler, SDK, kernel, workload or hardware
    changes. Revert the Darwin entry, verifier and fixtures together
    to roll back. Linux performance remains unmeasured.

<a id="io-parking"></a>

44. **Measure the last reader and the first wake batch.** This study
    keeps `83e2c27d` and its FIFO policy unchanged. On an Apple M2 Max
    with macOS 26.7.3, a failed final read through entry to an
    indefinite wait took about 0.25–0.29 µs for four sockets. Most of
    that interval was the read. The much larger interval inside the
    wait includes time when the sender has yet to issue a request.

    **Workload.** Reuse the step 43 binaries with 1, 4 or 16 persistent
    Unix stream socket pairs. Prime the first round. After receiving
    every reply, the peer spins for a target interval and sends one
    byte per socket in order. Measure from the end of the actual pause,
    before the first writable check, to the last verified reply. This
    includes peer work and socket I/O. Each call contributes the mean
    of 127 such exchanges after priming. Each cell below is the median
    of 24 normal calls, one per permutation of the four hosts. The
    confirmation series C used the same binaries as A and B. All
    5,472 calls across 19 scenarios checked 4,902,912 replies, the
    returned sums, wire transcripts and 38,304 EOFs.

    | Sockets | Pause µs | Step 42 | Step 43 | Go | Rust / Tokio |
    | ---: | ---: | ---: | ---: | ---: | ---: |
    | 1 | 32 | 8.63 | 8.93 | 12.15 | 10.74 |
    | 4 | 0 | 17.30 | 19.64 | 15.99 | 11.01 |
    | 4 | 2 | 17.71 | 19.40 | 18.52 | 16.86 |
    | 4 | 8 | 15.68 | 21.22 | 20.16 | 23.08 |
    | 4 | 32 | 15.74 | 19.70 | 25.82 | 22.49 |
    | 4 | 128 | 19.84 | 21.43 | 27.35 | 23.83 |
    | 16 | 32 | 100.83 | 48.13 | 53.89 | 39.79 |

    Times are µs per exchange in C. Go 1.27.5 used one P, Rust
    1.100.1 used Tokio 1.55.1 on the current thread. The peer clock
    omits setup. Whole-call timings include descriptor setup in Go
    and Tokio. Adamas sets nonblocking mode before its timer. Host
    load varied substantially. At four sockets and zero delay the
    step 43, Go and Tokio times were 22.07, 16.39 and 11.10 µs in A,
    then 38.33, 44.34 and 41.30 µs in B. At 32 µs the step 43 median
    paired time change against step 42 was +26%, +15% and +21% in
    A, B and C. With four sparse sockets the corresponding changes
    in whole-call time were −69%, −63% and −70%. Live pacing matters.

    **Phase boundaries.** Capture each unprofiled C translation and
    reproduce its exact release object before inserting clocks in
    separate diagnostics. Time the last failed read with the ready
    queue empty, publication of its waiter bit, entry to and return
    from [the indefinite call](../src/adamas_v2/native/scheduler/reactor.c),
    each successful read enqueue and the first subsequent FIFO pop.
    Match the first wait with all readers parked for the same round
    by completed byte counts and per-socket timestamps. Exclude later
    partial waits from the first batch. Record their effect on the
    last enqueue. Each duration is the median of 12 within-run medians
    in µs. A row has at most 1,524 eligible waits.

    | Readers | Pause µs | Read through entry | Inside wait | Return to first dispatch | Return to last enqueue | Whole first batch |
    | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
    | 1 | 32 | 0.27 | 38.27 | 0.46 | 0.46 | 1,524/1,524 |
    | 4 | 0 | 0.27 | 13.04 | 1.69 | 1.71 | 1,374/1,521 |
    | 4 | 2 | 0.27 | 13.94 | 1.63 | 1.67 | 1,262/1,519 |
    | 4 | 8 | 0.29 | 22.00 | 1.92 | 2.12 | 1,286/1,523 |
    | 4 | 32 | 0.25 | 43.71 | 1.56 | 1.60 | 1,188/1,524 |
    | 4 | 128 | 0.25 | 141.75 | 1.69 | 1.79 | 1,173/1,524 |
    | 16 | 32 | 0.29 | 46.01 | 3.63 | 11.52 | 42/1,522 |

    The four-reader interval from EAGAIN to kernel entry measured
    about one clock tick (42 ns). Its components are unresolved.
    In all 1,524 four-reader samples at 32 µs, entry preceded the
    first send. Bracketing that send with the shared monotonic clock
    put the median interval from within the send to wait return
    between 5.08 and 6.08 µs. This includes kernel and scheduling
    work. A blocking-capable call alone cannot establish sleep.
    Removing the per-read clocks changed the complete-batch share
    from 78% to 91% here. Both probes measured 1.56 µs to first
    dispatch. Live batch percentages are diagnostic observations.

    **Controls.** After the 32 µs pause, delaying sockets 2–4 by
    another 32 µs made 1,515 of 1,522 first batches singletons.
    The first dispatch took 0.85 µs after return, the last enqueue
    35.46 µs. The lighter probe saw 1,516 singletons in 1,522 waits.
    In a separate control, hold kernel entry back by 128 µs and
    accept only complete batches whose final send had already
    returned. From wait return to first dispatch the lighter probe
    measured 0.79, 3.02 and 9.90 µs at 1, 4 and 16 readers. These
    include decoding, reads and enqueues. The deliberate hold changes
    execution conditions and is outside that interval. Preloading
    all requests produced zero waits. Of 190 separate profiles, the
    four-reader zero-delay medians showed 0 and 127 blocking calls
    for steps 42 and 43 respectively. At 128 µs they were 124 and 127.
    Parking frequency alone does not explain the time difference.

    **Linked arm64 and correctness.** Adamas selects the immediate
    flag with `cset w5, eq`. For this indefinite wait x5 and x6 are
    zero at `svc #0x80` with selector 369. The failed read reaches
    `ad_watch_io`, which publishes the waiter bit with `orr`. A
    completed read reaches `ad_wake`, clears the bit with `bic` and
    appends the task to the bounded ring. Go reaches `gopark` from
    `netpollblock` and uses `netpollready` and `injectglist`.
    Tokio's current-thread driver reaches Mio's
    `kevent` and dispatches registered wakers. Static call paths
    identify different handoffs. Only the common exchange is timed
    across languages.

    The installed linker digest was the only local manifest change.
    All twelve normal and profiled exports retained the `no alloc`
    contract and imported only stack guard data. Heap observers
    recorded no allocation or release during exports. The separate
    heap probe passed its positive controls and 24 calls. The claim
    excludes host code, kernel memory and diagnostic builds. Three
    matched suites agreed on 1,840,445 FIFO turns, including 2,368
    controlled arrivals with 1,123 short reads, 553 overflows and
    96 cancellations. Reusing a previous sample before an effect
    changed 32 result tuples, including a partial EOF reported as
    success. The sanitizer probe rejected twelve faulty variants.
    Three direct probes passed at both O0 and O2, as did 13
    profile-reader tests.

    Retain each observation boundary and ordered wake pass. Next
    separate the cost of re-reading a ready descriptor from event
    decoding and queue publication at fixed batch size. Hold time
    outside the kernel constant and retain split, sparse, preloaded
    and partial-EOF controls. Refresh after a change to the compiler,
    SDK, kernel, hardware or traffic. Linux timings remain open.

<a id="io-wake"></a>

45. **Separate reads, event decoding and FIFO publication.** On the
    step 43 scheduler at `06462396`, successful one-byte reads account
    for about 90–92% of the measured pass from the return of
    `kevent64` through the last enqueue of a complete batch. This is
    a phase measurement on a shared Apple M2 Max running macOS 26.7.3.
    The full request also includes sending, waiting, dispatch, reply
    computation, writing and peer validation.

    **Fix the returned group.** Use the same persistent Unix stream
    pairs as step 44. The diagnostic delays entry to the indefinite
    wait by 128 µs. Exclude the delay and the wait. Match the first
    common wait to a peer round by completed transfers. Require the
    last send to finish by kernel entry, the FIFO to start empty, N
    watched readers, N raw events, N successful one-byte reads with
    the expected bytes and N ordered publications with all waiter bits
    cleared. Check the first pop. The detailed probe retained 2,027,
    2,024 and 1,978 batches at widths 1, 4 and 16 out of 2,032 possible
    rounds per width. Preloading every request produced zero waits.
    Splitting four sends after socket one by 32 µs produced 2,022
    singleton first batches in 2,031 common waits.

    | Readers | Reads µs | Decode ns | Publish ns | Reads as % of pass | Outer clocks only µs |
    | ---: | ---: | ---: | ---: | ---: | ---: |
    | 1 | 0.761 | 8 | 3 | 89.7 | 0.740 |
    | 4 | 2.698 | 17 | 12 | 91.9 | 2.730 |
    | 16 | 9.570 | 42 | 28 | 92.4 | 9.985 |

    Times are per group. For each phase, subtract the matching
    empty-clock mean from the live mean within each of 16 run pairs,
    then take the median. The share divides the adjusted read sum
    by the corresponding detailed pass before aggregation. That pass
    includes traversal, result handling, instrumentation and other
    bookkeeping. Its medians were 0.851, 2.937 and 10.390 µs.
    The outer-only column comes from separate calls. These estimates
    cannot be summed to recover an uninstrumented release latency.

    [Decode](../src/adamas_v2/native/scheduler/reactor.c) includes
    tag, descriptor, direction and error checks and scattering the
    ready masks. Its live interval also includes diagnostic stores.
    The [read](../src/adamas_v2/native/scheduler/runtime.c) bracket
    covers the successful retry with argument setup and wrapper.
    Publication covers `ad_wake`, including the state check, waiter bit,
    deadline, ring write and ready count. The clock step is about
    42 ns. Some individual paired differences for small groups were
    negative. Use two controls for the scale of the short operations.

    | Readers | Read at one position per round, 128 / 256 µs hold, µs per group | Repeated decode ns | Repeated publish ns |
    | ---: | ---: | ---: | ---: |
    | 1 | 0.69 / 0.72 | 4.9 | 1.8 |
    | 4 | 2.92 / 2.49 | 10.8 | 5.3 |
    | 16 | 9.99 / 9.90 | 35.0 | 19.9 |

    Rotate one bracket across positions and sum paired position means
    per run. A 64 µs pilot left just 29 qualifying groups in one
    16-reader run, below the existing minimum of 50. Restart the
    complete sensitivity series at 128 and 256 µs. For sub-tick work,
    copy the first qualifying event records, watches, tags, ring head,
    slots and waiter mask. After the export, replay the generated
    decoder suffix and `ad_wake` on private state with matched reset
    and empty-call loops. At 8,192 iterations the table reports
    median per-group differences. At 1,024 the four-reader estimates
    were 11.9 and 5.5 ns. Warm copies bound the interpretation to
    repeated work. They do not reproduce live cache or kernel behavior.

    **Release comparison.** Each cell is the median of 48 call means
    over 127 exchanges after priming, in µs. Two series each used all
    24 permutations. Go 1.27.5 used one P. Rust 1.100.1 used Tokio
    1.55.1 on the current thread. The one-minute load ranged from
    9.16 to 14.55. The ordinary peer waits 32 µs, starts timing before
    the first writable check and ends after validating every response.
    In the resume control the peer confirms its own child is stopped,
    sends all bytes and times from issuing `SIGCONT` through the last
    verified reply. This includes rescheduling and excludes the sends.

    | Peer interval | Readers | Step 42 | Adamas | Go | Rust / Tokio |
    | --- | ---: | ---: | ---: | ---: | ---: |
    | Ordinary | 1 | 8.88 | 8.97 | 12.26 | 11.00 |
    | Ordinary | 4 | 15.63 | 20.34 | 25.35 | 22.90 |
    | Ordinary | 16 | 99.92 | 48.72 | 55.41 | 40.26 |
    | Resume | 1 | 9.48 | 9.35 | 11.35 | 10.35 |
    | Resume | 4 | 15.70 | 17.51 | 22.03 | 18.77 |
    | Resume | 16 | 97.47 | 39.87 | 48.53 | 33.36 |

    Controlling submissions cannot force a kernel batch. At 16
    readers the light diagnostic saw 49 complete first returns in
    2,032 common waits under the resume control, and 31 in 2,031
    with ordinary traffic. Neither comparison attributes internal
    Go or Tokio costs. At four readers with zero pause the current
    Adamas, Go and Tokio times were 19.93, 15.84 and 10.57 µs. With
    a second 32 µs gap after socket one they were 61.97, 52.60 and
    53.10 µs including that gap. Ranking depends on arrival shape.

    **Linked arm64 and guards.** Adamas checks the low six tag bits
    and generation, writes ready flags with `strh`, walks slots and
    calls `ad_sys_read` (selector 396). The success path reaches
    `ad_wake`, clears a bit with `bic` and updates the bounded ring.
    At four readers, remove instruction addresses and number local
    branch targets in the linked disassembly. The step 42 and step 43
    bodies of `ad_sys_read`, `ad_read_progress`, `ad_wake` and
    `ad_poll` match. The body of `ad_reactor_wait` differs. Matching
    instructions can still execute with different frequencies.
    Go separates netpoll readiness from the descriptor read loop.
    Tokio dispatches readiness through registered wakers and reaches
    a Mio read from the polled stream. The 18 diagnostic binaries
    retained the relevant operations, including both work and empty
    calls in the repetition loops.

    All 2,112 release calls checked 1,818,624 replies, sums, wire
    transcripts and 14,208 EOFs. Separate runs covered 176 profiles,
    416 phase calls and 192 rotating probes. The validator rejected
    19 malformed records and excluded a full group when its last
    send crossed the entry boundary. All twelve release and profile
    objects and headers reproduced byte for byte with only the
    installed linker digest updated locally. The worker and root
    retained `no alloc`. Only stack guard data was imported. Export
    heap counters stayed flat and a separate 24-call heap probe
    passed its positive controls. This excludes hosts, diagnostic
    builds, kernel memory and other runtimes.

    The three controlled suites matched 1,840,445 FIFO turns,
    including 1,123 short reads, 553 overflows and 96 cancellations
    in the arrival suite. Reusing a sample across an effect changed
    32 outcomes, including a partial EOF becoming success. The
    sanitizer harness rejected twelve faulty variants.

    Keep the ordered pass and every observation boundary. Successful
    reads are required to obtain the bytes. This study does not
    explain the entire four-reader regression. A useful next test
    separates the first failed read from the successful transfer at
    equal byte counts and varies bytes per ready socket under the
    same arrival controls. Keep partial EOF, cancellation and competing
    errors in that comparison. Refresh after changes to the scheduler,
    compiler, SDK, kernel, machine or traffic.

<a id="io-retry"></a>

46. **Price the first EAGAIN and its successful retry.** On four
    persistent Unix stream sockets the first attempt cost Adamas
    251 ns and the successful retry cost 409 ns. The first call
    accounted for 37.4% of the two timed intervals. Waiting for
    readiness, rescheduling and FIFO publication are outside both.
    The scheduler remains at step 43. This is a measurement on a
    shared M2 Max running macOS 26.7.3 at checkout `11a21032`.

    **Match the byte.** Send 128 deterministic request bytes per
    socket and check 128 one-byte replies. Prime 16 requests before
    launch. Then send 1, 4 or 16 bytes per socket every time the
    previous group drains, with a 32 µs pause before each group.
    Workers still read and reply one byte at a time. For each of
    16 repetitions, keep the same socket and byte ordinal only if
    all three runtimes and their adjacent-clock controls recorded
    exactly EAGAIN followed by the expected byte. Subtract the empty
    mean from each live mean before taking medians. A first hit,
    interruption or extra attempt cannot enter that pair. Keep
    denominators for the other paths. Diagnostics can affect arrivals.

    | Four sockets, 1 B per send | EAGAIN ns | Retry ns | Pair ns | Preloaded hit ns |
    | --- | ---: | ---: | ---: | ---: |
    | Adamas | 251 | 409 | 658 | 355 |
    | Go 1.27.5, one P | 314 | 762 | 1,077 | 340 |
    | Rust 1.100.1, Tokio 1.55.1, current thread | 336 | 527 | 847 | 369 |

    All 7,168 possible pairs matched here. Aggregate each column
    independently. Timing only one role per Adamas run gave 244 ns
    for EAGAIN and 415 ns for the retry. Preloading all 128 requests
    before launch produced zero misses. The last column uses that
    separate control with the same 16-byte warm-up. It does not
    estimate a saving from skipping a call.

    **Change the send size at fixed volume.** With four sockets,
    Adamas incurred 100, 25 and 6.25 misses per 100 delivered bytes
    at 1, 4 and 16 bytes per send. Miss work fell from 251 to 67
    to 16 ns per byte. Successful calls, including direct hits, cost
    409, 399 and 390 ns per byte. Each case delivered 448 measured
    bytes. Larger sends also reduce peer calls and barriers.

    **Ordinary hosts.** The peer times each burst from before its
    first writable check through its last verified reply. Exclude
    the pause, sum the active intervals and divide by 112 logical
    rounds. One round carries a byte in each direction per socket.
    These are median µs per round across two independently shuffled
    series of all 24 host orders. They include overlapping work.

    | Sockets | B per send | Step 42 | Adamas | Go | Rust / Tokio |
    | ---: | ---: | ---: | ---: | ---: | ---: |
    | 1 | 1 | 7.61 | 7.39 | 10.01 | 10.11 |
    | 4 | 1 | 13.91 | 17.07 | 21.21 | 20.96 |
    | 4 | 4 | 7.79 | 8.33 | 11.51 | 9.99 |
    | 4 | 16 | 4.73 | 5.03 | 7.74 | 7.94 |
    | 16 | 1 | 93.97 | 45.50 | 50.22 | 35.17 |
    | 16 | 4 | 77.36 | 23.17 | 34.83 | 33.58 |
    | 16 | 16 | 62.92 | 17.24 | 29.75 | 30.50 |

    **Challenge the four-reader explanation.** At 32 µs the
    ordinary Adamas medians moved from 14.75 to 18.10 µs between
    series. Step 42 measured 13.05 and 13.99. Removing the pause
    reversed their order between series. With a 128 µs pause, the
    profile medians were 446 vs 448 retries in both series. Step 42
    still took 16.12 vs 17.47 µs and 16.56 vs 18.61 µs. On 7,127
    paired ordinals shared by both versions and both clock modes,
    step 42 spent 724 ns in the two calls vs 612 ns today. The
    measured read costs and retry counts alone do not explain the
    regression. Delaying sockets 2–4 by another 32 µs yielded 48.65
    vs 58.87 µs including that delay. At 16 readers with single-byte
    sends, Tokio completed rounds faster despite similar read-pair
    costs (749 ns vs 735 ns). The order reversed for larger sends.

    **Linked arm64.** Adamas calls Darwin `read_nocancel` through
    selector 396 and tests −35 with `cmn`. A pending read can
    register a watch and re-enter the same progress routine from the
    ordered poll pass. Step 42 and step 43 have matching normalized
    read, progress, poll and wake instructions at four sockets.
    Their wait routines differ. Go's `syscall.read` uses its runtime
    bridge and checks errno 35. Tokio reaches the standard Unix
    stream through Mio, calls `recv` with flags zero and maps errors
    before updating readiness. The literal 0x23 in that update masks
    readiness bits. The probes time different synchronous wrappers.
    Linked diagnostic disassembly confirmed clock placement.

    **Checks.** The 2,496 ordinary calls checked 1,941,504 replies,
    sums, transcripts and 15,168 EOFs. Separate runs covered 208
    profiles and 1,664 diagnostics. The trace checker rejected 30
    corruptions and kept interruptions and repeated misses outside
    the primary estimate. Twelve normal and profiled objects and
    headers reproduced byte for byte with only the installed linker
    digest updated locally. Worker and root retained `no alloc`.
    Only stack guard data was imported. Export heap counters stayed
    flat and the 24-call heap probe passed its positive controls.
    Hosts, diagnostic builds, kernel memory and other runtimes are
    outside this guarantee.

    Three controlled suites matched 1,840,445 FIFO turns. The arrival
    suite included 1,123 short reads, 553 overflows and 96 cancellations.
    Reusing an observation across an effect changed 32 outcomes,
    including a partial EOF becoming success. Twelve sanitizer
    mutations were rejected. Keep the first read and every observation
    boundary. Next compare both versions from the first peer send
    through wait return, first reply and last reply at matched waiter
    and returned group sizes. Retain the split-send control and the
    same byte oracle. Refresh after scheduler, compiler, SDK, kernel,
    hardware or traffic changes. Linux timings remain open.

<a id="io-latency"></a>

47. **Measure send to reply at equal wake groups.** On four
    persistent Unix streams, Adamas reached its last successful
    write in 8.292 µs vs 8.250 µs at step 42. The larger difference
    came between that write and the client's first successful
    receive, 4.375 vs 2.833 µs. Keep the scheduler unchanged.

    **Match the first return.** Use the step 42 and 43 binaries
    from the Darwin study on an M2 Max. Run all 24 host orders in
    each of two series. Prime 16 of 128 single-byte exchanges per
    socket. After a 128 µs pause, check writability once and send
    four requests consecutively. Start the clock just before the
    first send. Match by series, repetition and exchange ordinal.
    Require a wait entered after the previous last write and before
    this send, with all four reads pending. The first positive
    return must contain exactly the same four read events before
    the first reply. Never substitute a later complete return.

    The table shows cumulative median µs on 5,060 of 5,376 aligned
    exchanges. The wait clock follows the system call wrapper and
    precedes event decoding. Write clocks follow successful writes.
    The peer polls all sockets, reads ready descriptors in index
    order and checks all four bytes.

    | Host | Wait exit | First write | Last write | First receive | All checked |
    | --- | ---: | ---: | ---: | ---: | ---: |
    | Step 42 | 4.458 | 6.917 | 8.250 | 11.125 | 12.333 |
    | Adamas | 4.583 | 7.042 | 8.292 | 12.708 | 13.875 |
    | Go 1.27.5, one P | 4.875 | 8.125 | 12.584 | 14.292 | 17.208 |
    | Rust 1.100.1, Tokio 1.55.1, current thread | 4.875 | 6.833 | 11.021 | 15.458 | 17.208 |

    All stamps use the Mach absolute timebase. Adamas verifies
    actual read watches. Go and Tokio track pending application
    reads. Neither a pending read nor a blocking-capable wait proves
    sleep. The write boundaries include different wrapper costs.
    The peer can observe a byte before its writer records success.

    **Locate the gap.** Measure intervals within each exchange.
    From last write to final check, step 42 took 4.041 µs vs 5.542
    at step 43. This interval grew in 42 of 48 paired calls. From first
    receive to final check the medians were 1.208 and 1.209 µs.
    Requiring all sends to have returned before wait exit kept
    5,055 matches and the same last-write-to-check medians. With
    per-socket writable checks and ordered reads, both versions
    wrote last at 9.833 µs on 3,752 matched groups. The interval
    after that write was 5.583 vs 7.250 µs.

    **Challenge the timing explanation.** When the client finished
    checking the previous group, the server had already entered the
    next wait in 5,022 of 5,059 observations at step 43 vs one at
    step 42. In 5,115 three-way Adamas matches,
    sampling with a zero timespec on the same `kevent64` interface
    moved wait entry from 2.125 to 42.917 µs after the preceding
    write. The interval from last write to final check fell from
    5.542 to 4.000 µs.

    In a separate diagnostic, keep immediate sampling and spin for
    0, 2, 5, 10 or 40 µs before the next infinite wait. Add the
    zero-timespec control and require two adjacent full groups in
    all six runs. Of 5,328 pairs, 4,835 qualified. With a 40 µs
    spin the next entry came at 41.875 µs vs 43.375 µs for the
    zero timespec. The client interval after the write grew to
    8.167 µs vs 5.417 without spinning and 4.042 with the zero
    timespec. Spinning changes CPU competition and failed to
    reproduce the benefit. Kernel scheduling remains unresolved.

    **Change the traffic.** Send to socket 0, wait another 32 µs
    and send to the other three. In 1,722 matches where only socket
    0 returned first, Adamas wrote first at 9.208 µs vs 32.542 at
    step 42 and last at 51.292 vs 51.250 µs. Go and Tokio wrote
    last at 42.833 and 46.042 µs. Later wake groups may differ.

    Ordinary hosts have no internal timing hooks. These medians of
    48 call means cover all 112 measured exchanges per call from
    first send to final check in µs, including any split delay.

    | Sockets | Pause µs | Sends | Step 42 | Adamas | Go | Rust / Tokio |
    | ---: | ---: | --- | ---: | ---: | ---: | ---: |
    | 4 | 128 | Consecutive | 13.13 | 14.62 | 18.26 | 17.43 |
    | 4 | 128 | Split | 49.56 | 58.26 | 47.12 | 51.23 |
    | 16 | 32 | Consecutive | 92.66 | 37.42 | 38.08 | 34.31 |
    | 16 | 512 | Consecutive | 37.65 | 38.84 | 39.24 | 35.81 |

    **Linked arm64.** Step 42 uses selector 363 and step 43 uses
    369. Only immediate samples pass flag 1. Blocking waits pass
    zero. The four-reader read, poll, wake and write wrappers
    match after address normalization. Both write progress bodies
    have 168 instructions. Six relocated loads refer to identical
    constants. Go reaches `kevent` through the runtime libc bridge
    and writes through the poll descriptor. Tokio uses Mio's
    `kevent` and the Unix stream's `send`. Diagnostic disassembly
    confirms the clock positions. It cannot reveal kernel policy.

    **Checks and scope.** The 2,880 ordinary calls across 13 cases
    checked 2,580,480 replies and 20,160 EOFs including the private
    control. Twelve ordinary and profiled objects and headers
    reproduced byte for byte. Worker and root retain `no alloc`.
    Only stack guard data was imported. Export heap counts stayed
    flat and the separate 24-call probe passed positive controls.
    This covers the exercised Adamas exports. It excludes observer
    code, host setup, kernel memory and the other runtimes.

    Controlled tests matched 1,840,445 FIFO turns, including arrival
    cases with 1,123 short reads, 553 overflows and 96 cancellations.
    Reusing a sample across an effect changed 32 outcomes, including
    partial EOF becoming success. All 12 sanitizer mutations were
    rejected. Preserve observation boundaries. Matching favors
    coalesced arrivals. With fewer probes under different load,
    the small last-write difference changed sign between series.
    Next hold the server fixed and compare client poll with
    bounded nonblocking receives. Refresh after compiler, scheduler,
    OS, hardware, probe or traffic changes. Linux timing remains open.

<a id="io-client"></a>

48. **Change only the client's receive policy.** Four persistent
    Unix streams, a 128 µs pause and consecutive sends reproduced
    the step 47 gap. With the same Adamas binary, bounded reads
    moved the client's first receive earlier and the server's last
    write later. Keep `poll` as the reference client. These data
    do not justify a scheduler change or a universal spin limit.

    **Fix the server.** Pin each step 47 executable by hash and
    start fresh socket pairs per call. One linked client either
    polls before reading or makes up to 1, 4, 16 or 64 sweeps.
    Each sweep tries `recv(MSG_DONTWAIT)` once per unread socket
    in index order. A success retires that socket for the round.
    An interrupt spends a probe. EOF and hard errors fail the
    exchange. Poll the remainder after the cap. A sixth policy
    switches to poll after the first success or 64 sweeps.

    Prime 16 of 128 one-byte exchanges per stream. Rotate the six
    clients through every position twice per series in two shuffled
    series. Include all fallbacks. The primary comparison below
    uses medians of 24 call means in µs from the first send to all
    four replies checked. Δ is the median of paired differences,
    capped minus poll. Wins count faster pairs. CPU uses separate
    runs of the same servers and measures the client thread from
    the writable check through validation, excluding the pause.

    | Server | Poll | Cap 64 | Δ | Wins | Poll CPU | Cap 64 CPU |
    | --- | ---: | ---: | ---: | ---: | ---: | ---: |
    | Step 42 | 12.474 | 12.431 | +0.173 | 10 | 7.623 | 13.642 |
    | Adamas | 13.832 | 12.826 | −0.898 | 18 | 7.876 | 13.885 |
    | Go 1.27.5, one P | 17.190 | 15.939 | −1.370 | 21 | 11.577 | 17.235 |
    | Rust 1.100.1, Tokio 1.55.1, current thread | 16.872 | 14.695 | −2.092 | 22 | 10.914 | 15.304 |

    **Test the cap.** Adamas improved in both series by paired
    medians of 1.204 and 0.741 µs. The client spent more CPU in
    all 24 pairs. It averaged 28.164 unsuccessful probes per
    exchange and reached poll in 6 of 2,688 exchanges. The median
    was eight sweeps. Round p95 went from 20.208 to 20.625 µs.
    A cap of four took 19.622 µs. It still needed poll before
    the first byte in 2,487 exchanges and to finish one more.
    Sixteen took 12.697 µs. Probing only until the first byte
    took 14.176 µs and lost 20 of 24 pairs.

    **Inspect the interaction.** In separate traces apply the
    step 47 first-return rule to both clients and all four servers
    at the same exchange ordinal. Of 2,688 groups, 2,630 matched.
    In every match all sends had returned by wait exit. The table
    gives median µs from first send. Gap is first receive minus
    last successful write stamp within each exchange.

    | Server | Client | Wait exit | First write | Last write | First receive | Gap |
    | --- | --- | ---: | ---: | ---: | ---: | ---: |
    | Adamas | Poll | 4.209 | 6.584 | 7.875 | 12.209 | +4.292 |
    | Adamas | Cap 64 | 7.333 | 10.292 | 11.750 | 11.000 | −0.709 |
    | Go | Poll | 4.500 | 7.625 | 12.083 | 13.625 | +1.583 |
    | Go | Cap 64 | 7.333 | 10.250 | 15.209 | 10.875 | −4.333 |
    | Rust / Tokio | Poll | 4.625 | 6.500 | 10.792 | 15.209 | +4.584 |
    | Rust / Tokio | Cap 64 | 7.333 | 9.167 | 13.916 | 9.833 | −3.917 |

    For Adamas the first receive preceded the last write stamp
    in 2,628 matches with probes and none with poll. The byte
    can be visible before its write is stamped. Wait exit and last
    write moved later in all 24 paired calls. Starting at the end
    of the sends, wait exit still moved from 2.083 to 5.208 µs.
    The gap medians held in 2,619 matches without fallback and
    in 2,629 where both Adamas clients read the same socket first.

    Across 2,571 groups matched for all six clients and four
    servers, Adamas wait exit was already at 7.708 µs with four
    sweeps vs 4.209 for poll and 7.333 for 64 sweeps. The small
    budget combines later server progress with frequent fallback.

    In 2,625 separate matches, compare the zero-timespec control
    with one extra diagnostic binary spinning 0, 100 or 2,000 ns
    before the next infinite wait. With poll, gaps were +2.708,
    +4.292, +4.459 and +7.000 µs. With probes they were −0.666,
    −0.667, −0.667 and −0.708 µs. The client changes the observed
    server timing. These differences cannot price a poll wakeup
    in isolation or establish a Darwin scheduling mechanism.

    **Change the traffic.** With a 32 µs pause and one socket,
    Adamas took 6.528 µs with poll and 8.585 with cap 64, losing
    21 pairs with probes. On 16 sockets the same policies took
    37.022 and 28.723 µs for Adamas, 36.415 and 34.090 for Go,
    34.214 and 30.891 for Tokio. With four split sends after
    128 µs, Go led at 45.050 and 42.896 µs vs 57.925 and 51.150
    for Adamas. The extra 32 µs between sends counts here.

    **Linked arm64 and checks.** The same `recv` stub takes
    `w3 = 0x80` during probes and zero after `poll`. The loop
    checks errno 35, skips retired sockets and tests the cap.
    Adamas retains Darwin selectors 369 for `kevent64` and
    396/397 for reads and writes. Go reaches `kevent` through
    the runtime bridge and writes via `FD.Write`. Tokio uses
    Mio's `kevent` and Unix stream `send`. Clock boundaries and
    the pending-read distinction from step 47 still apply.

    The 4,608 ordinary calls across seven scenarios including
    controls checked 3,907,584 replies and 30,528 EOFs. Thirteen
    client cases passed at O0, O2 and under ASan/UBSan. Twelve
    generated objects and headers reproduced byte for byte with
    the pinned CLIs. Root and worker retain `no alloc`. Only the
    stack guard was imported. Export heap counters stayed flat,
    including a separate 24-call check with positive controls.
    Controlled tests matched 1,840,445 FIFO turns, 96 cancellations,
    1,123 short reads and 553 overflows. All 12 deliberate runtime
    mutations were rejected. This covers the tested Adamas exports
    and logical boundaries. It excludes client and host setup,
    kernel memory, other runtimes and untested wall-clock races.

    Next compare the same client time budget spent waiting in
    user space, probing an unrelated idle socket or reading the
    actual replies. Check server wait exit and client CPU again.
    Refresh after changes to traffic, instrumentation, compiler,
    scheduler, OS or hardware. Timings cover macOS 26.7.3 on an
    M2 Max. Linux remains open.

<a id="io-budget"></a>

49. **Give the client a common deadline.** In the step 48
    workload, spinning on the clock alone reproduced the large
    shift in server wait exit. Neither a receive syscall nor a
    shared descriptor was necessary. Keeping the client runnable
    and delaying its first blocking poll still move together.
    Keep immediate poll as the reference. No server path changed.

    **Fix the comparison.** Use the same linked client, a fixed
    executable per server and fresh Unix streams per call. After
    the last send returns, either spin, probe one unrelated empty
    stream, rotate over N unrelated empty streams or read the real
    replies. Create all N extra pairs in every policy and require
    EAGAIN before and after the run. Use one-byte nonblocking
    receives. Retire each successful socket. Stop launching probes
    when the clock reaches 500 ns before the deadline. Spin out
    the balance, then poll unresolved sockets. If all replies arrive
    directly, stamp validation before padding and charge the full
    window separately. Keep overruns and every fallback.

    The primary case uses four streams, consecutive sends, a
    128 µs pause and an 8 µs budget. Poll now is a separate
    zero-budget reference. Rotate all five policies through all
    positions twice in each of two shuffled series. Prime 16 of
    128 exchanges. Times below are medians of 20 call means in µs
    from first send through reply validation. CPU uses separate
    client-thread runs from the writable check through validation
    and padding. Both exclude the pause.

    | Server | Poll now | Spin | Idle × 1 | Idle × N | Replies | Poll CPU | Replies CPU |
    | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
    | Step 42 | 11.771 | 13.863 | 14.101 | 13.996 | 14.266 | 7.384 | 15.057 |
    | Adamas | 13.085 | 14.057 | 14.034 | 14.085 | 13.909 | 7.513 | 15.101 |
    | Go 1.27.5, one P | 16.694 | 16.809 | 16.809 | 16.745 | 17.552 | 11.395 | 17.974 |
    | Rust 1.100.1, Tokio 1.55.1, current thread | 15.628 | 14.911 | 14.974 | 14.866 | 14.667 | 10.937 | 15.678 |

    With Adamas, active reads took 0.865 µs longer than immediate
    poll by paired median, losing 16 of 20 pairs. Against spin,
    the change was −0.123 µs with 11 wins. Its sign reversed
    between series (−0.203 and +0.096 µs). Against one idle
    stream it was −0.077 µs. All 122 fully direct exchanges came
    in the second series, 82 in one call. The other 2,118 needed
    poll, including 187 after partial success. CPU for spin and
    the two idle controls was 15.029, 15.105 and 15.055 µs.
    Reading replies used more CPU than poll in all 20 pairs on
    each server. Equal deadlines do not imply equal CPU work.

    **Locate the shift.** Apply the step 47 first-return rule in
    separate traces at the same series, repetition and ordinal.
    Require all four reads pending and exactly those four events
    on the first positive return across all 20 combinations.
    Never replace a split with a later full return. Of 2,240 groups,
    2,151 matched. The table gives median µs from the return of
    the last send to the server wait exit stamp. The last two
    columns use the same origin for the final write stamp.

    | Server | Poll now | Spin | Idle × 1 | Idle × N | Replies | Last write, poll | Last write, replies |
    | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
    | Step 42 | 1.958 | 5.083 | 5.083 | 5.083 | 5.042 | 5.583 | 9.667 |
    | Adamas | 1.958 | 5.125 | 5.167 | 5.125 | 5.125 | 5.584 | 9.834 |
    | Go | 2.250 | 5.125 | 5.125 | 5.125 | 5.083 | 9.625 | 12.875 |
    | Rust / Tokio | 2.250 | 5.083 | 5.125 | 5.083 | 5.125 | 8.292 | 11.375 |

    With Adamas, wait exit moved later than immediate poll in
    19 of 20 pairs with spin and all 20 with active reads. The
    median within-call shifts were +3.073 and +3.146 µs. All five
    Adamas exit medians held in 2,101 groups with sends completed
    by exit and every window within 125 ns of its target. In 809
    matches every probing client saw only EAGAIN. At 4 µs this
    stricter miss test retained 2,018 groups. Adamas wait exit
    measured 2.000 µs with poll and 5.208, 5.208, 5.209 and
    5.208 µs with the four active policies. A small residual
    difference between policies remains possible. Group matching
    favors coalesced events. The step 47 clock boundaries and
    distinction between read watches and application reads apply.

    **Check for a proportional delay.** As a sensitivity check,
    hold the same 1,903 ordinals across all five budgets and
    all 20 server and client combinations. With pure spin for
    2, 4, 8, 12 and 16 µs, Adamas exit after sends measured
    5.584, 5.209, 5.125, 5.208 and 5.167 µs. At 16 µs the
    server exited before the client deadline in 1,902 cases.
    The server need not wait for the client to enter poll.
    In the primary matches the interval from wait exit to final
    write also grew from 3.583 µs with poll to 4.541 with spin
    and 4.666 with active reads.

    **Change the budget and traffic.** On four streams, Adamas
    still polled in all 2,240 exchanges at both 2 and 4 µs.
    At 12 µs only 46 needed poll. Validation took 12.567 µs vs
    13.081 with poll, winning 17 pairs. The harness added a
    median 1.625 µs of artificial spin after validation across
    rounds. With that padding the client remained occupied for
    14.194 µs and lost 17 pairs. CPU was 15.462 vs 7.585 µs.
    At 16 µs, validation took 12.250 µs and padded time reached
    18.139 µs. A shorter time to the last byte need not increase
    throughput under a fixed budget.

    At an 8 µs budget and 32 µs pause, one Adamas stream took
    7.055 µs with poll and 9.391 with active reads. On 16 streams
    those times were 36.791 and 31.802 µs despite zero direct
    bytes in both series. Spin alone took 32.046 µs. Go took
    38.194 and 36.334 µs with poll and active reads, Tokio
    34.176 and 32.346 µs. With four split sends Go led at
    43.673 and 41.633 µs vs 57.340 and 57.113 for Adamas.

    **Linked arm64 and checks.** Two conditional selects feed
    one `recv` call at `0x1000021f0` with `w3 = 0x80`. After
    `poll` the same stub takes zero flags. The spin loop reads
    Mach time and scales ticks via `___udivti3`. A separate LLDB
    sample reached a counter read with selector 3. The kernel
    fallback exists. Adamas uses selector 369 for `kevent64`
    vs 363 in step 42. Go brackets `runtime.kevent` with clock
    calls. Tokio's Mio path includes return handling. These
    instructions cannot establish a kernel scheduling decision.

    Across 3,600 ordinary, 2,000 traced and 1,200 client CPU calls,
    the harness checked 3,942,400 replies and 30,800 EOFs.
    Nineteen client cases passed at O0, O2 and under ASan/UBSan.
    Both Adamas functions retain `no alloc`. The pinned CLIs
    reproduced 12 objects and headers byte for byte. Only stack
    guard data was imported. Export allocation and release counts
    stayed flat, with a separate 24-call check and positive controls.
    Controlled runs matched 1,840,445 FIFO turns with 96 cancelled,
    1,123 short and 553 overflow outcomes in the arrival tests.
    All 12 runtime mutations were rejected. Coverage is limited to
    the tested exports and logical boundaries. Client, host setup,
    kernel memory, other runtimes and untested races are outside it.

    Next compare spin with a timed blocking wait unrelated to
    the sockets before the same receive poll. Match actual elapsed
    windows and report oversleep and CPU. This can test whether
    staying runnable matters when poll entry is equally delayed.
    Refresh after changes to compiler, scheduler, instrumentation,
    traffic, OS or hardware. Timings cover one shared M2 Max on
    macOS 26.7.3. Linux remains open.

<a id="io-timer"></a>

50. **Match the actual delay before poll.** On this Darwin host,
    an independent client timer reproduced an earlier server
    wait return without touching the reply sockets. The effect
    varied with the run. Most of the difference fell inside the
    client's waiting interval. Keep immediate poll as the default
    comparison. No compiler, scheduler or server change follows.

    **Measure elapsed time.** Keep the step 49
    linked servers and traffic. From the final send return, wait
    on an absolute `mach_wait_until` deadline or spin until the
    recorded elapsed interval expires. The deadline uses ceiling
    conversion at 125/3 ns per tick. Check time after an abort
    or early wake. Both clients take the same last clock sample
    before their first receive poll. This estimates user-space
    delay up to the final conversion and branch.

    In each shuffled cell run timer, replay spin, prior spin,
    fresh timer. Both spins consume the first timer's entire
    112-round delay vector. Alternate immediate poll before and
    after that quartet. Prime 16 of 128 exchanges on fresh Unix
    stream pairs per call. Match the same server, workload,
    repetition and ordinal within 42 ns. Keep overruns. Trace
    pairs also require the earliest positive return on each side
    to satisfy step 47's full-set rule. Never replace a split
    with a later full return. Keep trace, ordinary and thread
    CPU runs separate. Report medians over matched rounds.
    Compute Δ as the median of per-call median paired changes,
    timer minus spin. Marginal medians need not subtract to Δ.

    **The first two series disagreed.** At four streams, a
    128 µs pause and an 8 µs request, Adamas wait exit relative
    to the last send shifted by +0.218 µs in the first series
    (5/10 calls earlier) and −3.646 in the second (9/10).
    One-minute load samples during tracing were 17.1–18.7 and
    9.5–10.1 respectively. Concurrent builds were visible in
    the first series. Unfiltered ordinary timer p50/p95 reached
    14.958/251.250 and 11.875/16.916 µs respectively. Preserve
    both series. Their difference alone cannot establish cause.

    Pooled Adamas results use both original series. Times are
    in µs. Delay and validation come from ordinary calls. Exit
    uses the instrumented server, measured from the final send
    return. CPU covers the writable check through validation and
    excludes the pause. Reverse compares the prior spin against
    a fresh timer, with much lower same-ordinal support. At
    8 µs only 79 reverse trace pairs survived.

    | Target | Delay T | Delay S | Exit pairs | Exit Δ | Reverse Δ | Validation Δ | CPU T | CPU S |
    | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
    | 2 | 5.458 | 5.458 | 2,046 | −3.271 | −3.458 | −6.708 | 11.375 | 16.791 |
    | 4 | 8.709 | 8.709 | 2,036 | −2.031 | −3.833 | −1.041 | 8.417 | 18.458 |
    | 8 | 12.334 | 12.375 | 2,031 | −1.239 | −3.885 | −0.396 | 8.208 | 22.000 |
    | 12 | 17.167 | 17.208 | 2,034 | −3.562 | −3.458 | −0.323 | 8.041 | 27.875 |
    | 16 | 22.209 | 22.209 | 2,075 | −3.708 | −3.625 | −0.115 | 8.333 | 33.000 |

    **Replicate separately.** At 8 µs, keep the first timer and
    its replay spin. Add an independent trio of immediate poll,
    a spin driven by frozen second-series timer vectors, and a
    new timer. Cycle ten vectors over twelve repetitions. Run
    each of the six trio orders twice per server.
    Alternate the fresh pair before and after the trio. This
    follow-up ran at sampled loads of 7.7–8.2. Its 720 calls
    remain separate from the original 7,600.

    The tables show the fresh pair in the follow-up. T denotes
    timer and S denotes spin. Validation starts at the first
    send. Poll now is a separate immediate reference. Go 1.27.5
    uses one P. Rust 1.100.1 uses Tokio 1.55.1 on one thread.

    | Server | Exit pairs | Exit T | Exit S | Exit Δ | Poll now | Validation T | Validation S | Validation Δ |
    | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
    | Step 42 | 1,320 | 1.500 | 5.625 | −4.062 | 12.458 | 17.250 | 17.875 | −0.479 |
    | Adamas | 1,332 | 1.542 | 5.583 | −4.021 | 14.458 | 17.166 | 17.625 | −0.354 |
    | Go | 1,330 | 1.625 | 5.542 | −4.000 | 17.292 | 17.708 | 18.958 | −1.083 |
    | Rust / Tokio | 1,308 | 1.541 | 5.459 | −3.688 | 17.666 | 17.542 | 18.209 | −0.605 |

    | Server | Client CPU T | Client CPU S | CPU Δ |
    | --- | ---: | ---: | ---: |
    | Step 42 | 7.583 | 18.875 | −11.250 |
    | Adamas | 7.500 | 18.833 | −11.302 |
    | Go | 8.375 | 20.250 | −11.771 |
    | Rust / Tokio | 8.083 | 19.333 | −11.260 |

    Adamas ordinary delays were both 11.875 µs. In the trace
    runs they were 11.834 and 11.875. In 1,325 of 1,332 pairs
    both servers exited before the shorter delay elapsed.
    Even the 950 exact-nanosecond matches gave 1.541 and 5.584 µs
    at exit. The client's later poll cannot explain an earlier
    exit on these rounds. Independent spin retained only 78 pairs
    at the same ordinal, with 10/11 nonempty calls favoring the
    timer. Matching sorted delays within calls without reuse
    sacrificed ordinal identity but kept 719 pairs. All 12 call
    medians favored the timer, with −3.907 µs when the timer ran
    first and −3.604 when it ran last. Conditioning on realized
    delay and a full return can select favorable schedules.

    In the replication, immediate poll gave a later unpaired
    Adamas exit stamp (2.250 µs) but earlier validation than
    the timer. In the second original series, all four server
    writes preceded or coincided with poll entry in 93.7% of
    timer rounds and 88.0% of spin rounds in the matched trace.
    The fixed delay can hide a substantial server-side shift.

    **Linked arm64 and correctness.** The client calls the Mach
    timer at `0x10000207c`. A separate debugger sample showed
    `x16 = -90` and `svc #0x80`. The clock loop at `0x1000020a0`
    scales ticks through `___udivti3`. Both paths reach the same
    `poll` at `0x1000020d4`. Adamas uses `kevent64` selector 369
    vs 363 for step 42. Go reaches `runtime.kevent` from netpoll.
    Tokio reaches `kevent` through Mio. Socket-free calibration
    at 8 µs charged 1.006 µs of thread CPU for 12.196 µs elapsed
    per timer wait. Even expired deadlines showed switches.
    Neither this control nor assembly proves any individual
    deschedule, a particular kernel policy or a general speedup.

    The 8,320 calls checked 4,720,640 replies and 36,880 EOFs.
    Both Adamas workload functions retain `no alloc`. Pinned
    compilers reproduced 12 release objects and headers byte for
    byte with only stack guard data imported. Export allocation
    and release counters stayed flat, including the separate
    24-call probe with positive controls. Controlled execution
    matched 1,840,445 FIFO turns, including arrival tests with
    96 cancellations, 1,123 short and 553 overflow outcomes.
    All 12 runtime mutations were rejected. Sixteen client
    cases passed at O0, O2 and under ASan/UBSan. This covers the
    tested exports and logical boundaries. Host setup, client,
    other runtimes, kernel memory and untested races remain out
    of scope.

    Next vary background CPU contention under controlled load
    while matching actual delay and holding the server fixed.
    Track the immediate-poll gap between steps 42 and 43
    separately from the timer effect. Refresh on any change to
    compiler, runtime, instrumentation, traffic, OS or hardware.
    These timings cover one shared M2 Max on macOS 26.7.3.

<a id="io-load"></a>

51. **Vary runnable CPU work at equal client delay.** On this
    shared M2 Max, nine additional workers delayed the typical
    Adamas wait exit. Twelve moved it earlier. Both raised the
    time to validate the replies. The two loads consumed nearly
    the same background CPU time. A single utilization number
    cannot predict the result. Keep the scheduler unchanged.

    **Control the load.** Reuse step 50's linked binaries, four
    Unix streams, 128 µs pause, 16 priming rounds and 112 measured
    rounds per call. In each of three sets of four repetitions,
    bracket four loads with zero added workers. Balance load
    positions and transitions within each set. Shuffle server and
    measurement order across repetitions and hold both fixed
    within each repetition. Balance the order of immediate poll,
    fixed spin and the timer/replay pair. Measure trace, ordinary
    and client CPU separately. Zero includes other machine work.

    Added CPU is the sum of worker thread CPU divided by wall
    time. Busy includes all processes, scaled to twelve logical
    CPUs. Both are medians over the twelve windows per setting.
    Worker and process readings differed by at most 0.017 CPU.
    Start and stop overhead occupied less than 1% of each
    measured window. No CPU affinity or frequency control.

    **Match the first poll.** Spin for 12 µs after the last send
    return. Keep an ordinal only if the six actual pre-poll
    intervals span at most 42 ns and all six earliest positive
    returns pass step 47's full-set rule. Keep negative offsets.
    Adamas retained 1,133 of 1,344 ordinals. Delay p50 was 12 µs
    throughout. Times below are µs. Exit and last write start at
    the last send return. From first starts at first send entry
    and ends at exit. Δ is the median of per-repetition median
    paired changes in exit against opening zero. Later counts
    positive repetitions. Column levels are marginal medians
    except where marked p95.

    | Workers | Added CPU | Busy | Exit | Exit p95 | Δ | Later | From first | Last write |
    | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
    | 0 | 0.00 | 5.79 | 5.542 | 7.125 | 0.000 | 0/12 | 7.791 | 9.875 |
    | 3 | 2.99 | 8.92 | 5.875 | 12.042 | +0.448 | 8/12 | 8.583 | 10.541 |
    | 6 | 5.95 | 11.48 | 8.208 | 20.167 | +1.781 | 10/12 | 11.459 | 23.458 |
    | 9 | 8.10 | 12.00 | 16.458 | 248.167 | +10.812 | 11/12 | 21.209 | 23.875 |
    | 12 | 8.00 | 12.00 | 1.417 | 18.125 | −3.594 | 2/12 | 6.541 | 8.583 |
    | 0 after | 0.00 | 5.86 | 5.500 | 7.583 | −0.458 | 4/12 | 7.625 | 9.916 |

    All three sets agreed on the signs at nine and twelve. With
    exact nanosecond equality (1,118 ordinals), Δ was +10.802
    and −3.563. Without a time filter (1,226), it was +10.812
    and −3.573. Dropping repetition zero, which overlapped a
    final file status check, gave +10.999 and −3.416. Measuring
    from first send reduced the twelve-worker change to −1.115.
    The send span itself grew from 2.292 to 4.667 µs.

    **Challenge the comparison across servers.** At nine workers
    the first return met the full-set rule in 1,334 Adamas
    rounds, 754 Go, 504 Tokio and 359 step 42 out of 1,344 each.
    Go had 349 immediate returns and 195 late entries. Tokio had
    827 returns classified as other events. Step 42 had 956
    immediate returns. A comparison restricted to full returns
    selects substantially different populations.

    As a follow-up, match the delay across **all four servers
    and all six windows** within 42 ns, with no wait filter.
    W is first server write return from last send return in
    990 shared trace ordinals. V is validation from first send
    in 981 shared ordinary ordinals. Numbers after W and V are
    worker counts. After is closing zero. Go 1.27.5 uses one P.
    Rust 1.100.1 runs Tokio 1.55.1 on one thread.

    | Server | W0 | W9 | W12 | V0 | V9 | V12 | After | V9 p95 | V12 p95 |
    | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
    | Adamas | 8.500 | 21.291 | 6.084 | 17.791 | 38.333 | 25.208 | 17.583 | 606.709 | 106.292 |
    | Go | 8.667 | 20.105 | 6.250 | 20.500 | 28.542 | 26.000 | 19.042 | 692.417 | 80.958 |
    | Rust / Tokio | 7.250 | 20.333 | 4.125 | 18.417 | 38.875 | 25.042 | 18.291 | 168.750 | 63.625 |
    | Step 42 | 8.208 | 21.438 | 6.146 | 17.792 | 35.458 | 23.584 | 17.916 | 733.959 | 56.500 |

    Nine workers delayed the first write on every server.
    Twelve moved it earlier, yet ordinary validation stayed
    slower than opening zero on all four. Go had the shortest
    median validation with nine workers, Tokio the shortest
    p95. Server writes and ordinary validation use different
    executions. Do not subtract them to infer client cost.

    **Repeat the timer comparison.** At each load request 8 µs
    on an independent timer and replay the measured vector by
    ordinal in a subsequent spin. Require both earliest full
    returns and at most 42 ns actual delay difference. T and S
    give Adamas median exits from the last send. Δ compares
    timer minus spin, Earlier counts negative repetitions.
    Delay p95 includes all timer trace rounds. Poll Δ separately
    compares step 43 minus step 42 ordinary validation by ordinal
    with immediate poll and no added delay.

    | Workers | Pairs | T | S | Δ | Earlier | Delay p95 | Poll Δ |
    | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
    | 0 | 1,337 | 1.584 | 5.292 | −3.625 | 12/12 | 16.250 | +1.438 |
    | 3 | 1,329 | 1.667 | 6.208 | −4.448 | 12/12 | 18.333 | +2.021 |
    | 6 | 1,298 | 3.708 | 7.584 | −2.813 | 7/12 | 37.292 | −0.605 |
    | 9 | 1,265 | 3.583 | 22.791 | −16.844 | 10/12 | 1010.541 | +0.115 |
    | 12 | 1,181 | 1.625 | 1.458 | −0.021 | 6/12 | 51.209 | +0.052 |
    | 0 after | 1,318 | 1.667 | 5.625 | −3.875 | 11/12 | 16.459 | +0.042 |

    The pooled timer advantage nearly vanished at twelve and
    returned after unloading. The sets disagreed at six and
    twelve. At twelve the paired changes by set were +0.021,
    −2.876 and −0.021 µs. At nine, only 31.6% of pairs had both exits
    by the shorter delay. The large difference includes rounds
    where poll could affect the server. Matching timer to timer
    against opening zero retained just 6 ordinals at nine and
    22 at twelve. Sorting within repetitions without reuse kept
    132 and 345, giving +0.365 and −0.417 µs while sacrificing
    ordinal identity. These sparse subsets cannot establish a
    timer-only load curve. The immediate-poll gap also changed
    between opening and closing zero. Paired validation shifted
    by −1.469 µs for step 43 and −0.021 for step 42.

    **Linked arm64 and checks.** The separate worker runs 8,192
    dependent iterations of `madd` and `eor` with `lsr #23`
    between acquire loads. Step 50's timer and spin still reach
    the same client poll at `0x1000020d4`. Adamas uses selector
    369 vs 363 for step 42. The normalized read, read-progress
    and write bodies matched. Go uses `runtime.kevent` and Tokio
    calls `kevent` through Mio. These are user-space timestamps
    around the calls. They cannot identify a kernel scheduling
    decision, a core class or the exact instant of readiness.

    All 3,456 calls checked 1,769,472 replies and 13,824 EOFs.
    The pinned compilers reproduced 12 release objects and headers
    byte for byte with only stack guard data imported. Both
    workload functions retain `no alloc`. The observed exports
    kept allocation and release counters flat. A separate heap
    probe passed positive controls and 24 calls. Controlled runs
    matched 1,840,445 FIFO turns including 96 cancellations,
    1,123 short and 553 overflow outcomes. All 12 runtime mutants
    were rejected. Sixteen client cases passed at O0, O2 and
    under ASan/UBSan. This scope excludes host setup, diagnostic
    builds, other runtimes, kernel allocation and untested races.

    Next separate runnable thread count from consumed CPU time
    with equal measured CPU budgets at nine and twelve workers.
    Keep the two zero controls and the common write sample.
    Refresh on compiler, runtime, instrumentation, traffic, OS
    or hardware changes. This run used macOS 26.7.3 on one host.

<a id="io-cpu-match"></a>

52. **Compare nine and twelve workers at matched CPU budgets.**
    At six CPU on this M2 Max, twelve workers did not give a
    consistent improvement in Adamas wait exit. The sign changed
    with the refill period. Keep the runtime unchanged. The
    near-saturation comparison needs more matched repetitions.

    **Separate the rate from the number of workers.** Reuse
    step 51's linked servers and client, four Unix streams, a
    128 µs pause, 16 priming and 112 measured groups. Alternate
    a 12 µs spin before poll with immediate poll. Use separate
    runs for wait and write stamps, ordinary validation and
    client CPU. In four sets of four repetitions, bracket four
    adjacent 9/12 pairs with zero added workers. Balance policy
    positions, transitions and worker order. Keep the shuffled
    job list identical within each repetition.

    One CPU means a second of summed worker thread CPU per wall
    second. Stagger absolute refill boundaries and carry credit
    across stalls. Match both rates within 0.05 CPU of target
    and of each other. Require agreement with the process clock
    within 0.05 and start/stop edges below 2% of wall time.
    Keep all assigned results separately. Match the same ordinal
    within 42 ns of actual pre-poll delay. Apply step 47's
    earliest full-return rule on both sides. Keep negative
    offsets. Both primary median delays were 12 µs.

    Times are µs. The first column gives target CPU and period
    in ms. A and B mean nine and twelve workers, or opening
    and closing zero. CPU and exit levels are medians. Exit
    starts at the last send return. Δ is the median across
    repetitions of within-repetition median paired changes,
    B minus A. Earlier counts negative repetitions. From first
    moves the origin of Δ to the first send entry.

    | CPU / ms | Reps | CPU A | CPU B | Pairs | Exit A | Exit B | Δ | Earlier | From first |
    | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
    | 6 / 0.5 | 15 | 5.999 | 5.998 | 1,617 | 8.708 | 9.667 | +2.334 | 6/15 | +1.542 |
    | 6 / 2 | 14 | 5.997 | 5.995 | 1,493 | 9.125 | 8.083 | −0.646 | 7/14 | −0.500 |
    | 7.5 / 0.5 | 6 | 7.496 | 7.498 | 641 | 16.167 | 3.250 | −9.709 | 5/6 | −7.958 |
    | Free | 16 | 7.991 | 8.170 | 1,612 | 2.792 | 1.334 | −0.250 | 11/16 | −0.385 |
    | Zero | 16 | 0.000 | 0.000 | 1,763 | 5.208 | 5.292 | +0.271 | 7/16 | +0.125 |

    **Test the direction.** The primary rate gap had a median
    of 0.00078 CPU and a maximum of 0.01306. The thread sum
    and process rate differed by less than 0.001 CPU. Exit
    changed by −2.833, +0.625, +2.791 and +3.313 µs across the
    four sets. The 13 repetitions shared by both six-CPU
    policies gave +0.166 and −1.458 µs. With 2 ms refills
    the two worker orders disagreed, +0.167 and −1.543 µs.

    The following checks use the primary 0.5 ms period at
    six CPU. Invocation additionally requires the process rate
    during each complete client call to be within 0.25 CPU of
    target and of its counterpart. Assigned keeps every window.
    Immediate poll removes the spin and the delay filter.

    | Check | Reps | Pairs | Exit A | Exit B | Δ | 9 first Δ | 12 first Δ |
    | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
    | CPU gap ≤ 0.01 | 14 | 1,508 | 8.667 | 9.708 | +2.396 | +5.208 | +2.334 |
    | Invocation | 14 | 1,509 | 8.583 | 10.125 | +2.396 | +5.208 | +2.334 |
    | Exact delay | 15 | 1,610 | 8.708 | 9.688 | +2.459 | +2.708 | +2.459 |
    | Any delay | 15 | 1,654 | 8.708 | 9.667 | +2.333 | +2.917 | +2.333 |
    | All assigned | 16 | 1,721 | 8.833 | 9.459 | +1.250 | +2.687 | +0.625 |
    | Immediate poll | 15 | 1,645 | 8.333 | 6.834 | +0.291 | −0.896 | +0.291 |

    Unregulated workers had a median absolute gap of 0.504 CPU.
    Only one pair matched within 0.10 CPU. The large difference
    between step 51's unregulated medians did not repeat here.
    At 7.5 CPU just six pairs qualified, two with nine first.
    The apparent gain is exploratory. Including all sixteen
    assigned pairs gave −3.042 µs at this setting.

    **Compare the same ordinals across servers.** At six CPU
    with 0.5 ms refills, the selected wait samples retained
    1,617 Adamas, 1,382 Go, 1,435 Tokio and 894 step 42 pairs.
    For the cross-server comparison require all eight actual
    delays to fit within 42 ns without a wait filter. W is the
    first server write return from final send return in 1,527
    shared trace pairs. V is ordinary validation from first
    send entry in 1,510 shared pairs. Levels are p50 unless
    marked. Go 1.27.5 uses one P. Rust 1.100.1 uses Tokio
    1.55.1 on one thread.

    | Server | W9 | W12 | W Δ | V9 | V12 | V Δ | V9 p95 | V12 p95 |
    | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
    | Adamas | 22.417 | 22.625 | +2.896 | 43.417 | 35.459 | −2.521 | 133.500 | 125.458 |
    | Go | 22.417 | 21.500 | −0.145 | 47.792 | 53.042 | +5.771 | 87.792 | 174.292 |
    | Rust / Tokio | 16.917 | 19.375 | +3.250 | 40.437 | 32.542 | −1.792 | 134.083 | 89.208 |
    | Step 42 | 21.417 | 20.375 | −1.416 | 36.688 | 33.750 | −1.584 | 98.167 | 119.875 |

    Adamas wrote later in 11 of 15 repetitions and finished
    validation earlier in 12. Subtracting times from these
    distinct executions would not isolate client cost.
    At 2 ms the validation p95 rose on all four servers.
    Adamas went from 189.417 to 531.000 µs. Its wait exit p95
    went from 55.334 to 95.916 µs at 0.5 ms and from 148.166
    to 296.250 µs at 2 ms. Median host busy was 11.31–11.48
    of twelve CPUs across the four paced six-CPU settings.
    Median worker wait requests per second rose from 17,073
    to 23,147 at 0.5 ms and from 4,431 to 5,878 at 2 ms.
    These counts do not measure actual context switches.

    **Match absolute CPU time as well.** Only four of fifteen
    primary pairs agreed within 2% on total background process
    CPU per unpadded Adamas trace invocation. Matching on
    duration can select on the outcome. Run three new sets of
    four balanced repetitions at six CPU. Give each
    call 90 ms, retaining worker pressure after validation
    until the next boundary. Measure all 112 groups even on
    overrun. Exclude the pad from latency. Keep the original
    window and active invocation rate checks. Require each
    interval within 2% of 90 ms, process CPU within 2% of
    540 ms per slot and summed thread CPU within 2% of 4.32 s
    per eight-call window. For both CPU amounts the larger
    side may exceed the smaller by at most 2%.

    These are selected wait exits by server and refill period
    in ms. Samples with fewer than eight repetitions or just
    one worker order are exploratory. The event populations
    differ. Compare each server to itself across counts.

    | Period | Server | Reps | Pairs | Exit 9 | Exit 12 | Δ | 9 p95 | 12 p95 |
    | --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
    | 0.5 | Adamas | 10 | 1,086 | 8.896 | 8.708 | −1.021 | 57.750 | 70.500 |
    | 0.5 | Go | 8 | 760 | 8.230 | 7.542 | −1.437 | 28.709 | 29.291 |
    | 0.5 | Rust / Tokio | 10 | 1,050 | 7.541 | 7.417 | −0.709 | 24.334 | 27.000 |
    | 0.5 | Step 42 | 10 | 846 | 7.229 | 7.500 | +0.177 | 18.875 | 31.750 |
    | 2 | Adamas | 7 | 755 | 7.958 | 8.083 | +0.146 | 18.959 | 44.250 |
    | 2 | Go | 7 | 533 | 6.917 | 7.250 | +0.021 | 22.750 | 29.542 |
    | 2 | Rust / Tokio | 6 | 601 | 6.292 | 6.750 | +0.146 | 16.833 | 25.209 |
    | 2 | Step 42 | 8 | 652 | 6.230 | 6.583 | +0.167 | 17.333 | 17.209 |

    At 0.5 ms, the ten retained Adamas pairs split evenly
    by order. Median slot CPU was 541.417 and 541.610 ms,
    maximum pair gap 1.562%. Median active rates were 6.0005
    and 6.0003 CPU. Seven exits moved earlier by repetition.
    Both orders gave negative medians. Including all twelve
    gave −0.813 µs. Median host busy fell to 10.60 and 10.70
    CPUs. The padding also changes the spacing between jobs.
    The reversal cannot be attributed to charge matching alone.

    The first write also changed sign, −2.198 µs in 824
    shared pairs over eight repetitions. Ordinary validation
    gave +0.041 µs in 737 pairs over just seven repetitions.
    At 2 ms only four shared write and three validation
    repetitions survived. The broad validation tail increase
    from the main run remains unconfirmed. The Adamas wait
    p95 rose in both 0.5 ms runs, despite opposite median
    changes. Worker wait requests rose from 17,915 to 23,918
    per second in the fixed 0.5 ms comparison.

    **Challenge the pooled tail.** In a follow-up, remove each
    repetition in turn. The pooled 0.5 ms Adamas wait p95
    difference stayed positive in the main run, but ranged
    from −17.292 to +45.833 µs in the fixed run. Only five
    of ten fixed repetitions had a higher p95. The common
    first-write p95 increased on all four servers in the fixed
    run. For Adamas it moved from 44.917 to 92.375 µs with
    8 versus 36 writes past 100 µs out of 824. Its pooled
    increase survived every single omission, yet only four
    of eight repetitions had a higher p95. A few bursts can
    move the pooled result without a typical slowdown.

    **Linked arm64.** Both sides execute the same binaries.
    Adamas loads 369 into `x16` at `0x100003ee4` and enters
    `kevent64` with `svc #0x80`. Step 42 loads 363. Normalized
    read, read-progress, write syscall and wake bodies match
    across the two Adamas versions. The complete reactor wait
    differs. Go branches to `runtime.kevent.abi0` and Tokio
    reaches `kevent` via Mio. The client reaches the same poll
    at `0x1000020d4`. Only the pressure process adds the CPU
    clock check after 8,192 dependent `madd` and `eor` steps
    and the conditional `mach_wait_until` at `0x100000c8c`.
    The wait timestamp follows the call in user space. It
    cannot isolate wake-up in the kernel or name a core class.

    **Safety and replay.** Across both captures, all 4,224
    calls checked 2,162,688 replies and 16,896 EOFs. The pinned
    compilers reproduced twelve release objects and headers
    byte for byte. Both functions keep `no alloc`. The only
    unresolved import was stack guard data. Observed Adamas
    exports kept allocation and release counters flat. Heap
    controls and 24 probe calls passed. Controlled comparisons
    matched 1,840,445 FIFO turns including 96 cancellations,
    1,123 short and 553 overflow outcomes. Twelve runtime
    mutants were rejected. Sixteen client cases passed at O0,
    O2 and under ASan/UBSan. These checks exclude host setup,
    diagnostic heap use, kernel allocation, other runtimes and
    untested interleavings.

    Separate parsers reproduced 443 main and 32 fixed-duration
    cells from raw clocks, including budget decisions, ordinal
    support, paired medians and tails. Next hold the rate and
    duration fixed while varying the timing of worker wake-ups
    and measuring the tail by repetition. Refresh on changes to
    the compiler, runtime, client, probes, traffic, OS or host.
    This evidence covers macOS 26.7.3 on a shared M2 Max.

<a id="io-wake-rate"></a>

53. **Locate long replies while changing the period of background work.**
    With twelve workers, 112 of 123 long Adamas writes in the
    first capture and 103 of 113 in the confirmation had
    already crossed 100 µs at the full wait return. The
    direction of the difference between refill periods reversed
    in both worker counts. Keep the runtime unchanged.

    **Intervention.** On the same shared M2 Max, hold the worker
    count at twelve, then check nine separately. Use staggered
    0.5, 1 and 2 ms refill periods and six CPU of summed worker
    time. In each of four sets, shuffle all six period orders
    once per worker count. Balance which count starts. Hold the
    shuffled eight-job order fixed within a repetition. Use the
    same four linked servers and separate trace and ordinary
    jobs. Prime 16 groups, measure 112 on four persistent Unix
    streams, pause 128 µs between groups and spin 12 µs before
    receive poll. Keep overruns. Pad each slot to 120 ms after
    validation. Run one separate confirmation with a new order
    seed after sparse support in the first capture. Keep both.

    Require the window rates within 0.05 CPU of six and each
    other, process agreement within 0.05 and edges below 2%.
    Match summed thread CPU to 5.76 s per window and process
    CPU to 720 ms per slot within 2% of target and a maximum
    ratio of 1.02 across periods. Bound slot duration within 2%
    and pre-padding invocation rates within 0.25 CPU of six
    and each other. Match the same group ordinal within 42 ns
    of actual client delay. Other builds competed for CPU.
    Selection can depend on the outcome. Retain the assigned
    groups separately, including windows below six CPU.

    **Count timed returns.** A worker records a successful
    `mach_wait_until` entered before its deadline and returning
    at or after it, with at least 20 µs more wall than thread
    CPU time inside the clock bracket. Check 50 µs separately.
    An expired deadline can still produce a context switch.
    Neither switch counts nor calls alone measure timer wakes.
    The period changes burst length as well as wake frequency.

    **Adamas first write.** Each pair below gives 0.5 / 2 ms.
    Returns/s is the median qualifying rate during the 112
    measured groups. CPU ms is median background process charge
    per slot. Count first write returns strictly above the given
    threshold from the last send return, regardless of wait
    shape. At exit counts the long writes already past 100 µs
    at the first full blocking return. Keep signed offsets.
    Fewer than eight repetitions or one order is sparse.

    | Run | Workers | Reps | Pairs | Returns/s | CPU ms | >100 µs | >250 µs | At exit |
    | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
    | 1 | 12 | 7 | 765 | 23,742 / 5,957 | 721.743 / 721.524 | 71 / 52 | 9 / 19 | 65 / 47 |
    | 1 | 9 | 10 | 1,083 | 17,855 / 4,437 | 721.524 / 721.197 | 59 / 90 | 21 / 38 | 52 / 82 |
    | 2 | 12 | 6 | 653 | 22,053 / 5,953 | 722.045 / 720.696 | 45 / 68 | 9 / 39 | 37 / 66 |
    | 2 | 9 | 5 | 547 | 17,917 / 4,493 | 721.509 / 721.996 | 31 / 8 | 11 / 2 | 28 / 7 |

    At twelve workers the higher frequency had 19 more
    long writes in the first capture and 23 fewer in the
    second. Across single omissions the difference per 1,000
    ranged from +9.09 to +50.38 and from −66.18 to +29.41. In
    the confirmation one 2 ms repetition supplied 44 of 68 long
    writes, including 14 in a row. Removing it left 40 versus
    24. It also supplied 35 of 39 over 250 µs. At that
    threshold each capture could change direction on one
    omission.

    All 123 and 113 long writes at twelve workers followed a
    full first return. Among them the interval from wait exit
    to first write itself exceeded 100 µs zero times and once.
    Its medians were 6.291 / 6.604 µs and 6.750 / 8.271 µs. At
    nine workers 134 of 149 and 35 of 39 long writes were
    already over threshold at exit.

    The middle period changes admission. Across common triples
    at twelve workers, median returns/s during measured groups
    were 23,938 / 11,943 / 5,954 then 21,487 / 11,963 / 5,961.
    Long writes numbered 21 / 35 / 35 in 328 triples then 36 /
    57 / 58 in 543. Only three and five repetitions survived.
    The higher 50 µs pause threshold also separated
    whole-window rates. On all assigned groups the second
    capture gave fewer measured returns at 0.5 than 1 ms. A
    worker behind on credit can skip a sleep.

    **Selection can reverse the result.** Without CPU or client
    delay filters, each period has 2,688 groups in 24 repetitions.
    At 0.5 / 1 / 2 ms the twelve-worker counts above 100 µs were
    260 / 290 / 344, then 158 / 405 / 293. At nine workers they
    were 483 / 465 / 483, then 237 / 213 / 257. In the first
    twelve-worker capture, omitting any one repetition left
    fewer long writes at 0.5 ms than at 2 ms before filtering
    and more after filtering. The unfiltered comparison includes
    unequal CPU budgets.

    **Before the send.** As an exploratory check, count worker
    returns in the preceding 100 µs of the pause. Within each
    repetition with both outcomes, subtract the mean before
    other writes from the mean before long writes. At twelve
    workers the median differences were +0.10 / −0.29 returns,
    then −0.10 / −0.19. A consistent surge did not precede the
    long replies in this interval. The count cannot identify
    runnable threads or concurrent work after the send.

    **Shared first-write sample.** Intersect CPU and delay
    limits across all four servers at both endpoint periods.
    Each cell counts writes over 100 µs at 0.5 / 2 ms with the
    same denominator in that row.

    | Run | Workers | Reps | Pairs | Adamas | Go | Rust / Tokio | Step 42 |
    | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
    | 1 | 12 | 3 | 303 | 16 / 6 | 15 / 20 | 8 / 9 | 29 / 1 |
    | 1 | 9 | 3 | 301 | 9 / 26 | 2 / 27 | 3 / 18 | 2 / 40 |
    | 2 | 12 | 5 | 507 | 33 / 55 | 45 / 32 | 15 / 33 | 55 / 10 |
    | 2 | 9 | 2 | 205 | 7 / 0 | 25 / 3 | 0 / 42 | 0 / 8 |

    The shared sample is sparse throughout. In the second run
    at twelve workers, 51 of 55 long Step 42 writes at 0.5 ms
    followed an immediate check. Go and Tokio also more often
    lack a full first event. Restricting comparisons to full
    returns selects different work. In separate ordinary Adamas
    jobs at twelve workers, validation from first send crossed
    100 µs in 126 / 173 of 867 pairs then 105 / 58 of 550.
    Client-visible delays also changed direction. No stable
    server ranking follows.

    **Linked arm64.** The server binaries are identical across
    periods. Adamas loads 369 into `x16` at `0x100003ee4` and
    enters `kevent64` with `svc #0x80`. Step 42 uses 363 for
    `kevent`. Go calls `runtime.kevent.abi0` from netpoll and
    Rust/Tokio reaches `kevent` via Mio. The client calls poll
    at `0x1000020d4`. The pressure loop uses 8,192 dependent
    `madd` and `eor` steps per batch and conditionally calls
    `mach_wait_until` at `0x100000dd4` between clock reads.
    The user-space exit stamp includes any time waiting to
    resume before the stamp. It cannot isolate kernel latency.

    **Safety and scope.** In 288 windows, 2,304 calls checked
    1,179,648 replies and 9,216 EOFs. Both Adamas functions
    keep `no alloc`. Pinned compilers reproduced twelve release
    objects and headers byte for byte with only stack guard
    data unresolved. Around observed exports the heap counters
    stayed flat. Interposition controls and 24 probe calls
    passed. Controlled tests matched 1,840,445 FIFO turns,
    including 96 cancellations, 1,123 short and 553 overflow
    outcomes. Twelve runtime mutants were rejected. These
    checks exclude host setup, diagnostics, foreign runtimes,
    kernel memory and untested interleavings.

    Two parsers checked the raw clocks, CPU selection,
    quantiles, counts, runs and all single omissions across 168
    views per capture. The experiment covers a shared M2 Max on
    macOS 26.7.3. Refresh for compiler, runtime, client, probe,
    workload, OS or hardware changes. Next hold period, worker
    count and CPU fixed on an isolated host. Compare aligned
    with staggered deadlines and measure how often workers
    return together before each send.

<a id="io-wake-phase"></a>

54. **Compare common and staggered background deadlines.**
    In both captures, synchronizing twelve workers increased
    the share of Adamas first writes over 100 µs from below
    0.1% to about 8%. Every admitted repetition agreed. Go
    and Tokio also had more long writes with common deadlines.
    Keep the runtime unchanged. This intervention changes both
    wake timing and instantaneous competition for CPU.

    **Match the rate first.** At six CPU, two pilot pairs gave
    4,455 / 5,856 and 3,980 / 5,957 qualifying returns/s.
    Exclude these unequal-frequency pilots. Use three CPU in
    both arms. Each worker earns 0.5 ms of CPU per 2 ms period,
    carrying credit across preemption. Publish one epoch per
    process. Use offset zero for all workers or space deadlines
    by floor(worker index × 2 ms / 12). Log successful waits
    entered before their deadline and returning at or after it
    with at least 20 µs of wall time beyond thread CPU time.
    Check the deadline grid, entry, return and CPU delta for
    every recorded wait.

    **Design.** Run two separate captures on a shared M2 Max
    with macOS 26.7.3. Each has four sets of eight pairs, four
    in each order. Shuffle the start offset in 250 µs steps
    and the eight jobs within a launch. Keep both assignments
    fixed within a pair. Reuse Step 53 servers, four persistent
    streams, 16 warmup and 112 measured groups, 128 µs pauses
    and 12 µs spin before receive poll. Preserve every overrun.
    Match actual pre-poll delays within 42 ns at the same group
    ordinal. Compare ordinary and traced jobs separately.

    Require summed thread CPU rates and target three within
    a range of 0.05, process agreement within 0.05 and edges
    under 2%. Require 2.88 s of thread CPU per window and
    360 ms of process CPU per 120 ms slot within 2%, amounts
    within a factor of 1.02 across modes and slot lengths
    within 2% of target. Bound pre-padding invocation rates
    and target three within 0.25. Require window return rates
    and target 6,000/s within 120/s. In the first 14 ms from
    the first measured pause, require counts and target 84
    within four. This fixed interval includes seven periods
    regardless of reply duration.

    **Adamas first write.** Pairs below give aligned / staggered.
    CPU ms and returns/s are median slot charge and window rate.
    Peak is the median maximum number of distinct workers
    returning in a sliding 50 µs interval in the 14 ms sample.
    Count all first writes from the final client send return
    regardless of the first event. Retain signed intervals.

    | Run | Reps | Pairs | CPU ms | Returns/s | Peak | >100 µs | p95 µs |
    | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
    | 1 | 31 | 3,459 | 360.280 / 360.622 | 5,993.5 / 5,994.8 | 7 / 1 | 280 / 1 | 347.2 / 19.1 |
    | 2 | 28 | 3,120 | 360.432 / 360.943 | 5,994.2 / 5,990.6 | 7 / 3 | 244 / 2 | 289.5 / 21.9 |

    In the aligned sample the median share of timed returns
    with at least three other workers within ±50 µs was 67.9%
    then 60.0%. Both staggered medians were zero. The peak
    difference exceeded the required two workers in both
    captures. Across the entire request sequence the median
    return rates were 5,911 / 6,009 then 5,974 / 5,997 per
    second. CPU time does not fix the amount of arithmetic.
    Median background batches per second fell from about 234k
    to 221k with alignment, while involuntary switches rose.

    **Sensitivity.** The 100 µs count rose in 31 of 31 and
    28 of 28 matched repetitions, in both launch orders.
    Omitting any one repetition left 78.9–83.1 and 76.1–79.1
    extra long writes per 1,000. Above 250 µs the counts were
    262 / 0 and 196 / 1. The median first write stayed near
    9–11 µs. All 3,584 assigned groups per mode gave 291 / 1
    then 289 / 2 over 100 µs. With exactly seven timed returns
    per worker in both 14 ms samples, the counts were 214 / 1
    of 2,676 and 126 / 1 of 1,562. Separately requiring
    full-sequence rates and target within 300/s left 221 / 1
    of 2,791 and 208 / 1 of 2,674. In ordinary jobs from first
    send to client validation, 327 / 1 of 3,452 and 298 / 11
    of 3,236 exceeded 100 µs.

    **Where the delay accumulated.** All 280 and 244 aligned
    long writes followed a full first blocking return. Of
    those, 276 and 242 had already crossed 100 µs at that
    return. Median time from the return to the first write
    was 6.458 and 6.646 µs. This user-space timestamp includes
    any delay in resuming the thread before the sample.
    Kernel service and scheduling delay remain unresolved.

    **Send phase.** In aligned runs with at least four worker
    returns in the 100 µs before the first send, 166 of 288
    and 93 of 220 groups had long writes. With none, 45 of
    3,036 and 72 of 2,692 did. Send times were uneven. In the
    500–750 µs bin of the 2 ms period the first capture had
    only 24 aligned sends versus 444 staggered. Each group
    waits for its predecessor. Long replies can shift later
    sends. An exploratory check retaining only same-ordinal
    sends within 50 µs of the same circular phase still gave
    18 / 0 of 178 and 10 / 0 of 124. Exposure is observational.

    **Shared first-write sample.** Intersect CPU, qualifying
    rates and delay limits across all four servers, then count
    first writes over 100 µs at the same ordinals.

    | Run | Reps | Pairs | Adamas | Go | Rust / Tokio | Step 42 |
    | --- | ---: | ---: | ---: | ---: | ---: | ---: |
    | 1 | 29 | 3,184 | 259 / 1 | 196 / 3 | 253 / 5 | 161 / 1 |
    | 2 | 26 | 2,849 | 223 / 2 | 110 / 2 | 209 / 3 | 84 / 0 |

    The aligned nearby shares for Adamas, Go and Tokio were
    67.9%, 46.4%, 69.0% then 58.8%, 44.0%, 60.7%. Matching
    these three servers within ten percentage points and two
    peak workers in both modes left just two and four runs.
    Go had fewer long writes in the table and experienced
    weaker clustering. The shared sample supports no language
    ranking. Step 42 also saw weaker clustering and 66 of 161
    then 35 of 84 aligned long writes followed immediate checks.

    **Linked arm64.** Identical binaries serve both modes.
    Adamas loads 369 into `x16` at `0x100003ee4` and executes
    `svc #0x80` for `kevent64`. Step 42 uses 363. Go 1.27.5
    with one P reaches `runtime.kevent.abi0`. Rust 1.100.1
    with single-thread Tokio 1.55.1 reaches `kevent` through
    Mio. The background loop performs 8,192 dependent `madd`
    and `eor` steps per batch and calls `mach_wait_until` at
    `0x100001014` when it exhausts its credit.

    Two parsers agreed on paired latency statistics across
    eight samples, three outcomes and four servers in each
    capture. A separate sliding-window calculation reproduced
    the distinct-worker peaks and nearby shares.

    **Safety and scope.** Across 128 windows and 1,024 calls,
    524,288 replies and 4,096 EOF checks passed. Both Adamas
    exports retain `no alloc`. Pinned compilers reproduced
    twelve release objects and headers byte for byte with
    only stack guard data unresolved. Export heap counters
    stayed flat. Observer controls and 24 probe calls passed.
    Controlled checks matched 1,840,445 FIFO turns including
    96 cancellations, 1,123 short and 553 overflow outcomes.
    All twelve runtime mutants were rejected. This leaves
    setup, kernel memory, foreign runtimes and untested
    interleavings outside the allocation and semantic checks.

    Recheck for any compiler, runtime, workload, instrumentation,
    OS or hardware change. The host was shared. Next vary the
    number of workers per simultaneous group at the same worker
    count, period and measured CPU. Test whether the tail first
    appears at a particular group size with scheduled send times
    independent of preceding replies.

<a id="io-wake-groups"></a>

55. **Vary the number of workers with a common deadline.**
    The clearest increase in slow first writes occurred
    between six and twelve in the paired comparisons.
    The six-size study did not establish a threshold.
    Keep scheduler policy unchanged.

    **Separate sending from validation.** On the Step 54
    host, schedule 112 groups spaced 375 µs apart after
    16 warmups on four streams. A sender thread checks
    writability and performs four nonblocking sends. Keep
    every absolute deadline, including after a late send.
    A second thread validates in order and aims to poll
    12 µs after the fourth send. Withholding replies allowed
    all 112 measured sends before the first receive at three
    starting phases. The extra runnable client thread and
    fixed schedule change the load relative to Step 54.

    **Change only the grouping within a repetition.** Keep
    twelve workers, 500 µs of CPU credit per worker per 2 ms
    and a total budget of three CPU seconds per second.
    Spread 12/g deadlines evenly for group size g. Count
    a wait if it starts before its deadline, returns at or
    after it and lasts at least 20 µs longer than the CPU
    time it consumes. Use three randomized Williams
    squares per capture. Each size
    occupies each position once per square and precedes
    each other size once. Fix the eight-job order and send
    offset within a repetition. Every job targets each of
    sixteen 125 µs phase bins seven times.

    Keep the Step 54 CPU gates on whole windows, padded
    slots and active jobs. Bound the range of window rates
    including 6,000/s by 120/s. Bound counts in the first
    40 ms including 240 by a range of ten. Match across all
    six sizes. Count first writes strictly over 100 µs from
    the fourth send return. Keep signed offsets, delayed
    sends, earlier unfinished requests and every wait shape.

    **Before reading the latency results**, require at least
    eight matched repetitions in each of two captures. A
    qualifying size adds at least ten slow writes per 1,000
    versus one, with an increase in at least three quarters
    of repetitions. Require positive differences in both
    orders, after omitting any one repetition, across all
    assignments and at every larger tested size.

    **Admission.** Exclude an interrupted 39-window attempt
    after a missing client CPU record. Move that diagnostic
    after child exit and restart both schedules. In the first
    complete pair, the rate gate alone excluded 13 and 16 of
    18 repetitions. External work overlapped the runs. Before
    computing latencies, freeze a separate repeat of both
    schedules with pre-launch host screening. The four-minute
    allowance expired before the first row passed. Keep
    all rows, with no further retries or pooling. This was
    a shared machine throughout.

    **Adamas.** Counts are slow first writes per size. A dash
    means no matched sample. N counts request groups per size.

    | Capture | Rows | N per size | 1 | 2 | 3 | 4 | 6 | 12 |
    | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
    | Original 1 | 1 | 112 | 0 | 0 | 0 | 0 | 1 | 19 |
    | Original 2 | 0 | 0 | – | – | – | – | – | – |
    | Repeat 1 | 5 | 560 | 4 | 7 | 1 | 58 | 30 | 124 |
    | Repeat 2 | 9 | 1,008 | 1 | 3 | 4 | 2 | 35 | 135 |

    Neither pair met the minimum in both captures. In the
    repeat, all 58 slow writes at four in the first capture
    came from one repetition. Six exceeded one in only 2/5
    and 3/9 repetitions. Twelve exceeded one in 5/5 and 9/9.
    Across all 18 assignments per capture, the counts at
    one, six and twelve were 244, 181 and 490 in the first
    repeat and 64, 61 and 297 in the second, each of 2,016.

    **Pairwise controls.** Match sizes 1 and 12 separately
    for each server. Counts below give slow first writes
    at 1 → 12 and the denominator for each size. These
    comparisons can retain rows excluded by a third size.

    | Capture | Adamas | Go | Rust / Tokio | Step 42 |
    | --- | ---: | ---: | ---: | ---: |
    | Original 1 | 11 → 146 of 672 | 25 → 178 of 784 | 5 → 107 of 672 | 18 → 160 of 672 |
    | Original 2 | 14 → 92 of 224 | 5 → 17 of 224 | 32 → 90 of 224 | 18 → 54 of 224 |
    | Repeat 1 | 6 → 236 of 1,120 | 22 → 199 of 1,120 | 2 → 201 of 1,120 | 31 → 242 of 1,120 |
    | Repeat 2 | 1 → 222 of 1,568 | 21 → 215 of 1,232 | 7 → 233 of 1,680 | 8 → 220 of 1,680 |

    In the repeat at twelve, 194 of 236 and 215 of 222
    slow Adamas writes had an attributable first blocking
    return covering all four streams. At that return,
    191 and 207 had already crossed 100 µs. The median
    remaining time to the first write was 6.69 and 6.38 µs
    for those full returns. In the other 42 and seven cases
    a previous group still had writes outstanding when the
    next send began. Keep these cases in the denominator.

    **Adjacent sizes.** Match each Adamas pair separately.
    Count repetitions with more slow writes at the larger
    size. Changes of support prevent adding these contrasts.

    | Sizes | Repeat 1 | Rows up | Repeat 2 | Rows up |
    | --- | ---: | ---: | ---: | ---: |
    | 1 → 2 | 57 → 15 of 1,344 | 3 / 12 | 1 → 3 of 1,568 | 1 / 14 |
    | 2 → 3 | 11 → 4 of 1,568 | 2 / 14 | 3 → 10 of 1,456 | 2 / 13 |
    | 3 → 4 | 5 → 78 of 1,344 | 2 / 12 | 12 → 6 of 1,568 | 4 / 14 |
    | 4 → 6 | 80 → 83 of 1,344 | 7 / 12 | 11 → 43 of 1,680 | 5 / 15 |
    | 6 → 12 | 85 → 226 of 1,120 | 10 / 10 | 42 → 227 of 1,568 | 12 / 14 |

    The rise at 6 → 12 was 12.59 and 11.80 percentage
    points. It survived both launch orders and deletion
    of any one repetition. Median latency fell from 16.52
    to 12.00 µs and from 13.58 to 11.25 µs while p95 rose
    from 186.79 to 429.17 µs and from 42.33 to 301.79 µs.
    Restricting both sizes to the same ordinals sent within
    25 µs of schedule with prior validation complete by the
    deadline gave 61 → 161 of 968 and 35 → 205 of 1,474.
    Matching actual pre-poll delay within 42 ns instead
    gave 57 → 153 of 960 and 36 → 203 of 1,475.

    Go rose from 44 to 246 of 1,344 and from seven to 236
    of 1,344. Tokio rose from 72 to 275 of 1,456 and from
    29 to 250 of 1,792. Separate admissions and unequal
    burst exposure preclude ranking implementations.

    Across those four Adamas cells the median slot charge
    stayed within 360.0–360.7 ms and the median return rate
    within 5,989–5,992/s. The median peak in 50 µs rose
    from six to eight in both captures. The mean number of
    workers within ±50 µs including self went from 3.84 to
    4.04 and from 4.87 to 4.17. A common deadline does not
    imply twelve simultaneous returns. Host activity and
    receiver CPU also varied. These comparisons cannot
    isolate contention on the server from client effects.

    **Counterexample.** In Original 2, keeping every
    assignment reversed the Adamas contrast at 6 → 12
    (885 → 781 of 2,016). Median timed returns dropped
    from 5,618 to 4,516/s. No capture admitted an all-six
    row with exactly twenty returns for every worker.
    The paired result is conditional on comparable rates.

    **Linked arm64.** The same binaries serve every group.
    Adamas loads 369 into `x16` at `0x100003ee4` before
    `svc #0x80` for `kevent64`. Step 42 loads 363.
    Go 1.27.5 with one P calls `runtime.kevent.abi0`.
    Rust 1.100.1 with single-thread Tokio 1.55.1 uses
    Mio and `kevent`. The client launches `_send_grid`
    separately from `_receive_group`. Each pressure worker
    uses the same 8,192-step arithmetic loop and timed wait.
    These paths cannot separate kernel time from scheduling.

    **Safety and reproduction.** Across 432 complete windows,
    3,456 jobs checked 1,769,472 replies including warmups
    and 13,824 EOFs. Two parsers reconstructed the latency
    cells. A separate check reproduced worker histograms
    and peaks. Both Adamas exports retain `no alloc`.
    Pinned compilers reproduced twelve objects and headers
    byte for byte with only stack guard data unresolved.
    Heap counters stayed flat. Observer controls and 24
    probe calls passed. Controlled checks matched 1,840,445
    FIFO turns with 96 cancellations, 1,123 short and 553
    overflow outcomes. Error precedence matched and all
    twelve runtime mutations were rejected. Host setup,
    kernel memory, foreign runtimes and other interleavings
    are outside these checks.

    Refresh the measurements after changes to the toolchain,
    runtime, workload, instrumentation, OS or hardware.
    Next, vary the offset between two groups of six from
    zero to 1 ms at the same CPU and return rates. Compare
    actual overlap and first blocking returns by send phase.

<a id="io-wake-offset"></a>

56. **Separate two groups of six at fixed CPU credit.**
    On the Step 55 open-loop client, 500 µs was the first
    tested offset with a sustained reduction in slow Adamas
    writes in both repeat captures. At 750 µs the two groups'
    return intervals almost stopped overlapping. The first
    pair of captures lacked support. This result is local to
    the repeated workload on a shared M2 Max, macOS 26.7.3.
    It supplies no OS cutoff or new scheduler default.

    **Assignment and decision.** Give each of twelve workers
    500 µs of CPU credit every 2 ms. Schedule six at phase
    zero and six at the indicated offset. Keep the client,
    four persistent Unix streams and linked servers fixed.
    After 16 warmups, issue 112 groups on absolute deadlines
    375 µs apart. The receiver targets 12 µs before polling
    after the fourth send. Each of the 18 repetitions uses
    the same job order and initial send phase for six
    launches. Three randomized Williams squares per capture
    balance positions and directed adjacencies. Keep signed
    times, missed send deadlines and overlapping requests.

    Apply the Step 55 gates per compared set, including
    worker CPU, elapsed time, a range of 120/s including
    6,000 qualified timed returns/s and a range of ten
    including 240 returns in the first 40 ms. Before reading
    latency, require at least eight matched repetitions per
    capture, at least ten fewer slow writes per 1,000 than
    at zero and improvement in at least 75% of repetitions.
    Require a reduction in both launch orders, after every
    single omission and across all assignments. Both
    captures must pass at that offset and all larger tested
    offsets. The unit of replication is the six-launch row.

    **Support.** The original runs overlapped unrelated
    compilation. Median rates fell to 3,380 and 2,283/s
    with 11.76 and 11.93 busy CPUs. Before latency analysis
    the rate check alone had already ruled out the required
    support at zero. Keep both captures. Run one separate
    pair with identical seeds and a 240 s aggregate budget
    for screening before each row. The screen passed for
    18 and two rows before that budget expired. Median
    rates were 5,992 and 5,993/s. No pooling or retries.

    Rate misses count individual windows outside 6,000 ±
    120/s out of 108. Six-way rows pass all gates together
    for traced Adamas. The final six columns count first
    write returns strictly over 100 µs from fourth send
    return among all 2,016 groups per offset in µs.

    | Capture | Rate misses | Six-way rows | 0 | 125 | 250 | 500 | 750 | 1000 |
    | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
    | Original 1 | 95 | 0 | 523 | 559 | 521 | 615 | 450 | 540 |
    | Original 2 | 106 | 0 | 873 | 592 | 830 | 793 | 715 | 660 |
    | Repeat 1 | 11 | 2 | 395 | 335 | 445 | 329 | 110 | 93 |
    | Repeat 2 | 4 | 7 | 386 | 485 | 369 | 260 | 80 | 127 |

    **Pairwise Adamas results.** Each row compares zero
    with the indicated offset on its own matched repetitions.
    The denominator applies to each side. The full six-way
    comparison had fewer than eight rows in each capture.

    | Offset (µs) | Repeat 1 | Rows improved | Repeat 2 | Rows improved |
    | --- | ---: | ---: | ---: | ---: |
    | 125 | 266 → 263 of 1,344 | 7 / 12 | 319 → 341 of 1,680 | 4 / 15 |
    | 250 | 275 → 303 of 1,344 | 5 / 12 | 312 → 298 of 1,568 | 6 / 14 |
    | 500 | 258 → 189 of 1,344 | 9 / 12 | 273 → 187 of 1,344 | 9 / 12 |
    | 750 | 267 → 56 of 1,344 | 11 / 12 | 299 → 44 of 1,568 | 13 / 14 |
    | 1000 | 268 → 36 of 1,344 | 11 / 12 | 329 → 64 of 1,680 | 14 / 15 |

    At 500 µs the slow share fell by 5.13 and 6.40 percentage
    points. The p95 fell from 406.50 to 300.58 µs and from
    405.92 to 309.71 µs. Removing any one row left reductions
    of 3.81–6.66 and 3.98–7.39 points. Counting from the
    scheduled send instead gave 269 → 194 and 287 → 195
    slow writes. Restricting to paired sends within 25 µs
    of schedule with prior validation complete by deadline
    gave 181 → 107 of 1,131 and 190 → 109 of 1,128.
    Matching actual pre-poll delay within 42 ns gave
    183 → 109 of 1,144 and 184 → 112 of 1,131.

    **Where the delay remained.** At the 500 µs offset,
    168 of 189 and 157 of 187 slow writes followed sends
    in the first 500 µs after the second group's deadline.
    Only three in each capture fell in the corresponding
    interval after the first deadline. The counts agree
    using scheduled and actual send phases. In the second
    interval, 165 and 156 had an attributable first blocking
    return covering all four streams. Of those, 158 and
    153 had already crossed 100 µs by that return. These
    timestamps include any wait for a CPU.

    The median difference between group return medians
    within complete cycles was 480.58 and 479.27 µs.
    The two groups' first-to-last return intervals still
    intersected in 173/239 and 172/240 complete cycles.
    In the separate zero versus 750 µs comparison, actual
    gaps reached 750.45 and 750.37 µs with only 1/240
    and 0/280 intersections. At 500 µs, 41.33% and 40.21%
    of returns had a worker from the other group within
    ±50 µs. At 750 µs this fell to 0.14% and 0.06%.
    The adjacent 500 → 750 comparison gave 180 → 81 of
    1,232 and 201 → 41 of 1,456 slow writes. Going from
    750 to 1,000 reversed direction across captures
    (83 → 46 of 1,344 and 29 → 73 of 1,680).

    **Comparison and counterexamples.** Below, compare zero
    with 1,000 µs, admitting each server separately.
    A dash means no eligible repetition.

    | Capture | Adamas | Go | Rust / Tokio | Step 42 |
    | --- | ---: | ---: | ---: | ---: |
    | Original 1 | – | 28 → 1 of 112 | 16 → 1 of 112 | 17 → 1 of 112 |
    | Original 2 | – | – | – | – |
    | Repeat 1 | 268 → 36 of 1,344 | 268 → 36 of 1,456 | 267 → 63 of 1,232 | 295 → 77 of 1,680 |
    | Repeat 2 | 329 → 64 of 1,680 | 288 → 57 of 1,568 | 258 → 61 of 1,344 | 300 → 11 of 1,680 |

    On the rows shared by all four servers at zero versus
    500 µs, Adamas gave 165 → 136, Go 187 → 103 and Tokio
    200 → 114 of 1,008. The second repeat gave 114 → 73,
    100 → 56 and 107 → 77 of 560. Separate jobs and
    different exposure preclude ranking languages. In
    Original 1 the unfiltered Adamas count rose at 500 µs.
    Even within the repeat, matching both client CPU rates
    within 0.10 left 104 → 94 and 151 → 130 slow writes.
    Also matching child involuntary switches within twenty
    left only three and five rows (40 → 41 and 83 → 62).
    Switches and client CPU can themselves be outcomes.

    From scheduled send to full validation on ordinary
    Adamas jobs, zero → 500 gave 259 → 198 of 1,344 and
    476 → 248 of 1,792. But 500 → 750 gave 203 → 269 of
    1,344 and 216 → 73 of 1,568. In Repeat 1 a single
    row went from 14 to 91, with 52 of 91 already slow
    by poll entry. Omitting it reverses that increase.
    Retain the row. A first-write gain alone cannot predict
    when the client finishes validating all four replies.

    **Linked code and checks.** The same linked arm64 paths
    served every offset. Adamas used direct `kevent64`
    (`x16 = 369`, `svc #0x80`), Step 42 used 363, Go 1.27.5
    with one P called `runtime.kevent.abi0` and Rust 1.100.1
    with single-thread Tokio 1.55.1 used Mio's `kevent`.
    The worker used the 8,192-step loop and `mach_wait_until`.
    Disassembly identifies paths without pricing kernel time.

    Across 432 windows and 3,456 jobs, check 1,769,472
    replies including warmups and 13,824 EOFs. Two parsers
    reconstructed the latency cells. Pinned compilers
    reproduced twelve `no alloc` objects and headers with
    only stack guard data unresolved. Heap observer controls
    and 24 measured calls passed. Controlled runs matched
    1,840,445 FIFO turns, including 96 cancellations, 1,123
    short and 553 overflow outcomes. Error precedence held
    and all twelve runtime mutations were rejected. These
    checks exclude host setup, kernel allocations, foreign
    runtimes and untested interleavings.

    Recheck after changes to the workload, toolchain,
    instrumentation, runtime, OS or hardware. Next, vary
    the gap between 500 and 750 µs. Record when each group
    finishes its CPU work as well as when it returns, and
    separate delay before client poll from time in poll.

<a id="io-wake-finish"></a>

57. **Distinguish wait returns, completed CPU work and client poll.**
    A 750 µs offset separated the two groups' return times in
    every complete matched Adamas trace cycle against 500 µs.
    The first group finished its work before the second returned
    in only 65% and 63% of those cycles. No tested offset passed
    both captures for sustained separation, fewer slow writes
    or fewer slow validations. Keep the scheduler unchanged.

    **Experiment.** On a shared 12-core M2 Max running macOS
    26.7.3, keep Step 56's four persistent streams, 375 µs
    send grid, 12 µs client poll target and two groups of six
    workers. Each worker accrues 500 µs CPU per 2 ms period.
    Change only B's phase within a row. Use three randomized
    six-row Williams squares per capture, seeds 570029 and
    570731. Keep the job order and starting phase fixed within
    each row. Exclude the pilot. Count all 112 scheduled groups
    per job, including late sends and outstanding replies.

    Log the existing clock observation after each CPU credit
    check that leads to a wait. Store it after the wait, including
    unqualified attempts. Pair a qualified return at deadline d
    with the next recorded credit completion targeting exactly
    d + 2 ms. Start twenty cycles with the period containing
    the first scheduled send. Require both observations from
    all twelve workers. A span can include time off CPU.

    **Admission.** Retain Step 56's window, slot, active CPU
    and qualified return gates. The 240 s preflight allowance
    expired before the second row. Only one of 36 rows passed
    the two-sample host screen. Keep every assignment. In
    captures 1 and 2, 14 and 56 of 108 windows individually
    missed 6,000 qualified returns/s by more than 120/s.
    Only two traced Adamas rows per capture matched across
    all six offsets. Match each pair and endpoint separately.

    Below, compare 500 µs with each listed offset. Count
    durations strictly over 100 µs from fourth send return
    to first server write return in traced jobs and from due
    time to complete validation in ordinary jobs. Improved
    rows refer to writes. The cycle column counts last A
    finish by first B return, complete cycles and all cycles
    at the listed offset on the paired trace rows.

    | Capture | Offset µs | Traced writes | Improved rows | A done / complete / all | Ordinary validations |
    | --- | ---: | ---: | ---: | ---: | ---: |
    | 1 | 550 | 155 → 92 / 1120 | 8 / 10 | 69 / 200 / 200 | 247 → 150 / 1456 |
    | 1 | 600 | 85 → 19 / 896 | 8 / 8 | 105 / 160 / 160 | 190 → 95 / 1120 |
    | 1 | 650 | 190 → 123 / 1456 | 10 / 13 | 145 / 255 / 260 | 247 → 120 / 1456 |
    | 1 | 700 | 153 → 44 / 1232 | 9 / 11 | 164 / 220 / 220 | 248 → 117 / 1456 |
    | 1 | 750 | 154 → 107 / 1344 | 8 / 12 | 154 / 238 / 240 | 196 → 146 / 1120 |
    | 2 | 550 | 80 → 26 / 672 | 6 / 6 | 35 / 120 / 120 | 150 → 152 / 896 |
    | 2 | 600 | 37 → 20 / 336 | 3 / 3 | 30 / 60 / 60 | 102 → 72 / 672 |
    | 2 | 650 | 68 → 28 / 560 | 5 / 5 | 74 / 100 / 100 | 103 → 67 / 672 |
    | 2 | 700 | 58 → 20 / 448 | 4 / 4 | 56 / 80 / 80 | 103 → 72 / 672 |
    | 2 | 750 | 68 → 44 / 560 | 3 / 5 | 63 / 100 / 100 | 76 → 42 / 560 |

    A reduction requires eight or more rows, at least 75%
    improved and at least ten fewer crossings per 1,000 groups.
    Both launch orders, every single-row omission and the full
    assignment must improve. Separation requires eight rows,
    at least 95% complete cycles and at least 95% clear among
    them. Require both captures and every higher tested offset.
    At 750 µs just 8 of 12 and 3 of 5 rows improved on writes.
    Median write latency rose from 11.4 to 18.4 and 12.2 to
    21.9 µs while p95 fell from 282 to 167 and 279 to 155 µs.
    In the first capture even the two six-way rows reversed
    the paired count direction at 500 → 750, from 14 to 16.

    **Where the spacing changed.** In the 500 → 550 pairs,
    median lateness of the first B return rose from 20 to 484
    and 29 to 472 µs. The row median rose in all 10 and all 6
    matched repetitions. Every B pre-call timestamp preceded
    its deadline by at least 100 µs in the complete cycles.
    The first A return was already late by 412 and 376 µs
    at 500, then by 475 µs in both captures at 550. Median
    first-to-first spacing within a cycle therefore moved
    from 145 to 559 and 201 to 551 µs. This exploratory
    observation cannot separate timer delivery, preemption
    and dispatch delay.

    At 750 µs, all A workers returned by the first B return
    in 238/238 and 100/100 complete cycles. In none of them
    had all A workers finished by B's scheduled deadline.
    First B returned a median 456 and 452 µs late. The median
    interval from last A finish to first B return was +90 and
    +97 µs, but p05 was −347 and −381 µs. Counting both
    missing cycles against separation gives 154/240 and 63/100.

    **Four-server intersection.** Require the same rows for all
    four servers within each endpoint at 500 → 750 µs. The jobs
    ran separately. The second capture has four shared rows per
    endpoint. These counts cannot establish a language ranking.

    | Capture | Endpoint | Groups each | Adamas 43 | Go | Rust / Tokio | Adamas 42 |
    | --- | --- | ---: | ---: | ---: | ---: | ---: |
    | 1 | write | 1120 | 109 → 79 | 62 → 33 | 112 → 15 | 45 → 40 |
    | 1 | validation | 1008 | 182 → 133 | 115 → 29 | 154 → 42 | 88 → 42 |
    | 2 | write | 448 | 46 → 41 | 16 → 8 | 37 → 22 | 31 → 12 |
    | 2 | validation | 448 | 54 → 15 | 48 → 20 | 56 → 16 | 35 → 7 |

    **Client timeline.** On the ordinary Adamas rows matched
    at 500 → 750, assign each slow validation once to the first
    observation past 100 µs from the scheduled send. Remainder
    includes further polls, reads and validation.

    | Capture | Offset µs | First send | Fourth return | Poll entry | Poll return | Remainder | Total |
    | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
    | 1 | 500 | 0 | 0 | 33 | 161 | 2 | 196 |
    | 1 | 750 | 1 | 0 | 27 | 113 | 5 | 146 |
    | 2 | 500 | 0 | 0 | 8 | 67 | 1 | 76 |
    | 2 | 750 | 1 | 0 | 4 | 36 | 1 | 42 |

    In capture 1 the first poll's p95 fell from 355 to 190 µs
    and pre-poll delay p95 from 17.9 to 12.4 µs. Yet one launch
    order added 12.5 slow validations per 1,000. In the worst
    matched row, 18 → 54 validations were slow, 1 → 24 by poll
    entry. In capture 2 ordinary validation improved on matched
    rows, all in one order. Across all assignments it worsened
    from 609 to 802 of 2,016, including 315 → 522 already slow
    by poll entry. Even the first five rows with no busy compiler
    in their preflight sample had 66 → 108 slow validations.
    Of those, 3 → 101 were already slow by poll entry while
    63 → 7 first crossed during the poll. Those five rows
    differ from the five admitted rows. A preflight sample
    cannot account for activity throughout a job.

    **Linked code and checks.** Same Step 43 Darwin arm64
    `kevent64` path (`x16 = 369`, `svc #0x80`) and Step 42
    `kevent` control (363). Go 1.27.5 used one P and
    `runtime.kevent.abi0`. Rust 1.100.1 with single-thread
    Tokio 1.55.1 used Mio's `kevent`. The pressure worker
    kept the 8,192-step loop and `mach_wait_until`. Linked
    assembly verified the clock and log order. No instruction
    cost follows from these static checks.

    Two decoders checked 216 windows, 1,728 jobs, 193,536
    measured timelines and both endpoint populations. Native
    jobs validated 884,736 replies including warmups and 6,912
    EOFs. Pinned compilers reproduced twelve `no alloc` objects
    and headers with only stack guard data unresolved. Heap
    observer controls and 24 measured calls passed. Controlled
    runs matched 1,840,445 FIFO turns with 96 cancellations,
    1,123 short and 553 overflow outcomes. Error precedence,
    sanitizer checks and rejection of twelve runtime mutations
    held. Coverage excludes host setup, kernel allocation,
    foreign runtimes and untested interleavings.

    Recheck after changes to binaries, workload, clocks,
    toolchain, machine or OS. Next, resolve the 500 to 550 µs
    transition in 10 µs steps and compare with the same workers
    without socket traffic. Check whether first-return spacing
    still changes abruptly before attributing it to the reactor.

<a id="io-wake-grid"></a>

58. **Probe the 500–550 µs interval with and without socket
    traffic.** The first capture did not reproduce the large Step
    57 change. The second had at most one joint match per contrast
    against 500 µs. The location of a threshold and the role of
    traffic remain unresolved.

    **Control.** Keep Step 57's twelve workers, CPU credit,
    qualified waits and finish observations. Change only the
    worker's accepted offsets to 500 through 550 µs by 10 µs.
    On the same shared Darwin arm64 host, run two schedules
    (580029 and 580731), each with three randomized six-row
    Williams squares. In each row keep slot order and starting
    jitter fixed. Pair each traffic window with an adjacent
    window using a fresh worker process and no workload sockets,
    client or server. Run the control first in nine of eighteen
    rows per schedule. Its controller uses pipes and sleeps.
    Only traffic windows run the four long-lived Unix streams.
    Worker CPU is the matching target. Total CPU can differ.

    In each 120 ms slot, use the A period containing the first
    scheduled send or the corresponding control anchor. For
    control, add the row jitter to the first A deadline at
    least 8 ms after the opening mark. Require all twelve
    qualified returns and their next credit observations to
    complete a cycle. Return timestamps do not identify the
    kernel wake instant. Use the traced Step 43 job and its
    corresponding control position as the primary comparison.

    The pre-row host screen passed 17 of 18 times in the
    first capture. Its 240 s allowance expired before the
    last row. All eighteen rows of capture 2 started with
    competing Crystal compiler activity. In capture 2, 102
    traffic and 98 control windows out of 108 each missed
    6,000 qualified returns/s by more than 120/s. Two
    traffic windows had no wait attempts. Keep their service
    results in assigned counts only. Median anchor offsets
    from opening marks were 10.5 and 9.1 ms with traffic
    and without in capture 1, then 19.2 and 9.0 ms in
    capture 2. Slot position does not ensure equal timing.

    **Observed levels.** For each group take the first return
    relative to its own deadline. Spacing measures first A
    return to first B return within each cycle. Times below
    are medians of available row medians in µs before matching.
    T and C denote traffic and control. Each has 360 scheduled
    cycles per cell.

    | Capture | Offset µs | Traffic A / B late | Spacing | Control A / B late | Spacing | Cycles T / C |
    | --- | ---: | ---: | ---: | ---: | ---: | ---: |
    | 1 | 500 | 273.9 / 292.5 | 512.5 | 292.6 / 300.3 | 505.2 | 326 / 318 |
    | 1 | 510 | 268.0 / 288.1 | 515.6 | 287.6 / 295.1 | 515.8 | 309 / 317 |
    | 1 | 520 | 276.1 / 293.2 | 524.9 | 295.9 / 295.3 | 521.3 | 298 / 311 |
    | 1 | 530 | 243.5 / 275.4 | 548.9 | 271.5 / 277.3 | 535.7 | 301 / 334 |
    | 1 | 540 | 264.2 / 261.4 | 547.2 | 292.3 / 297.1 | 544.6 | 277 / 320 |
    | 1 | 550 | 269.5 / 288.4 | 553.4 | 287.4 / 292.8 | 555.1 | 293 / 287 |
    | 2 | 500 | 189.0 / 312.9 | 616.6 | 224.5 / 275.8 | 527.3 | 65 / 171 |
    | 2 | 510 | 172.6 / 308.4 | 671.2 | 174.4 / 274.6 | 561.3 | 66 / 121 |
    | 2 | 520 | 226.1 / 269.4 | 559.1 | 186.9 / 225.5 | 588.1 | 98 / 137 |
    | 2 | 530 | 130.1 / 234.8 | 610.1 | 195.4 / 260.2 | 570.9 | 64 / 116 |
    | 2 | 540 | 175.9 / 215.4 | 602.8 | 176.7 / 226.8 | 554.4 | 80 / 116 |
    | 2 | 550 | 170.8 / 264.2 | 652.9 | 233.7 / 280.1 | 568.8 | 71 / 116 |

    **Paired changes.** Subtract the scheduled offset from
    observed spacing within each cycle. Take each slot median
    and subtract its 500 µs counterpart within the same row.
    Report median changes in µs. The difference column uses
    within-row changes. Keep both arms on identical rows.
    Require Step 57's worker CPU, rate, duration and count
    limits jointly over the four windows and slots, plus at
    least 19 of 20 complete cycles in every slot. Show all
    available changes and the matched comparison omitting
    the first two cycles as separate sensitivity checks.

    | Capture | Offset µs | Rows | Traffic Δ | Control Δ | Paired ΔT−ΔC | All ΔT / ΔC | Skip two ΔT / ΔC |
    | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
    | 1 | 510 | 6 | -3.9 | -2.5 | -2.2 | -1.3 / -1.3 | -8.2 / -2.3 |
    | 1 | 520 | 9 | -8.2 | -2.8 | -13.0 | -3.6 / -3.9 | -7.5 / -3.1 |
    | 1 | 530 | 2 | -39.9 | -1.4 | -38.5 | -2.0 / -1.1 | -35.0 / -1.3 |
    | 1 | 540 | 9 | -7.2 | 0.6 | -4.5 | -2.4 / -0.9 | -9.0 / 0.1 |
    | 1 | 550 | 5 | -9.7 | -0.2 | -12.8 | -5.7 / 0.1 | -9.7 / -2.0 |
    | 2 | 510 | 0 | – | – | – | 52.3 / 65.5 | – / – |
    | 2 | 520 | 0 | – | – | – | -10.0 / 1.5 | – / – |
    | 2 | 530 | 1 | 49.2 | 9.0 | 40.2 | 64.6 / 9.0 | 69.1 / 6.8 |
    | 2 | 540 | 0 | – | – | – | -31.1 / 3.6 | – / – |
    | 2 | 550 | 0 | – | – | – | 76.4 / 2.6 | – / – |

    A large shift requires eight rows, a median change of at
    least +200 µs and at least 75% above +100 µs. Both offset
    orders, both traffic orders, every single-row omission
    and all available assignments must have positive medians.
    Require both captures at this and all higher tested
    offsets. These are practical criteria for the Step 57
    observation. They do not establish equivalence or a
    threshold outside this range.

    In capture 1 no matched row exceeded +100 µs in either arm for
    any comparison against 500. For 500 → 550, all six B pre-call
    timestamps were at least 100 µs early in all 400 complete
    cycles on the five joint rows. A finished by first B return in
    0 → 34 of 100 traffic cycles and 0 → 49 of 100 control cycles.
    Using Step 57's traffic-only admission and pooled cycle
    medians on eight rows, B was already 299 µs late at 500, then
    288 µs late at 550. Previously it was 20 → 484 and 29 → 472
    µs. The starting condition itself did not recur.

    **Service.** Compare 500 → 550 µs on the intersection
    of passing repetitions across four servers and on all
    assigned rows. Use two traffic windows per comparison with
    all 112 scheduled groups including overlaps. Counts are
    strictly above 100 µs from fourth send return to first
    server write return in traced jobs or from due time to
    validation of all four replies in ordinary jobs.

    | Capture | Endpoint | Rows | Groups each | Adamas 43 | Go | Rust / Tokio | Adamas 42 |
    | --- | --- | --- | ---: | ---: | ---: | ---: | ---: |
    | 1 | write | Common | 896 | 113 → 70 | 63 → 74 | 95 → 80 | 57 → 36 |
    | 1 | write | Assigned | 2016 | 412 → 494 | 318 → 473 | 390 → 375 | 474 → 322 |
    | 1 | validation | Common | 672 | 106 → 32 | 98 → 61 | 78 → 71 | 115 → 37 |
    | 1 | validation | Assigned | 2016 | 550 → 549 | 737 → 586 | 704 → 735 | 620 → 498 |
    | 2 | write | Common | 0 | – | – | – | – |
    | 2 | write | Assigned | 2016 | 663 → 673 | 497 → 583 | 621 → 555 | 790 → 623 |
    | 2 | validation | Common | 112 | 10 → 12 | 70 → 55 | 22 → 12 | 6 → 18 |
    | 2 | validation | Assigned | 2016 | 875 → 939 | 1025 → 1034 | 1141 → 933 | 1045 → 909 |

    In capture 1 the change in Adamas slow writes reversed with
    the population, from 113 → 70 on common rows to 412 → 494 over
    all assignments. No offset passed the Step 57 reduction rule
    for either endpoint across both captures. The second capture
    shared no write rows and one validation row. These counts
    cannot rank the languages.

    **Checks.** Linked ARM64 shows Step 43's direct
    `kevent64` (`x16 = 369`, `svc #0x80`) and Step 42's
    `kevent` (363). Go 1.27.5 with one P calls
    `runtime.kevent.abi0`. Rust 1.100.1 with single-thread
    Tokio 1.55.1 uses Mio and `kevent`. All offsets used the
    same executables. The 313-instruction worker body retained
    its 8,192-step loop and `mach_wait_until`. Static paths
    establish neither timer delivery nor instruction cost.

    Separate decoders checked 216 traffic and 216 control
    windows, 1,728 jobs, 1,728 control slots and 193,536
    measured timelines. Native checks covered 884,736 replies
    including warmups and 6,912 EOFs. The pinned compilers
    reproduced twelve `no alloc` objects and headers with only
    stack guard data unresolved. Heap observer controls and
    24 measured calls passed. Controlled cases matched
    1,840,445 FIFO turns, including input tests with 96
    cancellations, 1,123 short reads and 553 overflows.
    Error precedence, sanitizers and rejection of twelve
    runtime mutations held. This evidence excludes host
    setup, foreign runtimes, kernel allocations and untested
    interleavings. No compiler or scheduler changes.

    Refresh after changes to the binaries, clocks, machine,
    OS, toolchain or protocol. Next, isolate the starting
    condition. On a quiet host repeat 500 and 550 µs with fixed
    launch phase and vary the period while retaining the CPU
    fraction. Check both groups' first-return lateness before
    attributing the spacing to the reactor.

<a id="io-wake-period"></a>

59. **Vary the worker period at fixed CPU share, excluding
    observed builds.** At about three cores of worker CPU, the
    second group returned later at 3 ms than at 1 ms in both
    schedules, including without socket traffic. This is an
    exploratory result. Too few complete cycles survived the
    primary test. No server showed a reproducible change in the
    rate of responses over 100 µs under the stated rule.

    **Design.** Keep the Step 58 pressure loop, twelve threads
    in two groups of six and 25% cumulative CPU credit per
    thread. Set the period to 1, 2 or 3 ms and the A-to-B
    deadline spacing to 500 or 550 µs. This changes the CPU
    budget per cycle to 250, 500 or 750 µs. At 1 ms and
    550 µs the interval from B to the next A is only 450 µs.
    At 3 ms the A budget exceeds both spacings. Equal CPU
    share cannot separate frequency, burst length and overlap.

    On the same Darwin arm64 host, run two randomized schedules
    (590029, 590731), each containing two balanced six-row
    Williams squares. Within a row run all six combinations
    once. Keep the order of the eight server and instrumentation
    positions fixed within a row. Each combination has adjacent
    traffic (T) and silent (S) launches with fresh workers.
    S goes first in six of twelve rows per schedule. It has
    no workload sockets, client or server. Its positions use
    timers and controller pipes. Each launch has eight 120 ms
    slots, including padding.

    T uses four persistent Unix streams per job, 16 warmups,
    then 112 groups at 375 µs intervals with 12 µs before poll.
    Align the first measured send to the next 6 ms boundary
    relative to the worker epoch. S takes the first such boundary
    at least 8 ms after its opening mark. The 42 ms interval
    contains 42, 21 or 14 A deadlines and the same number of B
    deadlines. All four servers use the same client. Planned
    sends visit 8, 16 or 8 phases respectively. Epoch residues
    modulo the period and 1 ms are recorded. Absolute host
    clock phase and actual send times can still vary.

    **Build exclusion.** Coordinate a build pause with Neon.
    Require two clean process snapshots before starting a row
    and check throughout, including after the last launch.
    Blocked 110 starts. Replaced nine whole rows after detecting
    builds and one after a sampling gap over 200 ms. Reused each
    original assignment. Across the 24 accepted rows, 4,146
    snapshots found no matching build. The longest gap was
    168.701 ms. Short or unrecognized builds could escape
    detection. Median total CPU use across conditions was 11.08
    to 11.97 of 12 cores on this shared host, including the
    workers. Their own medians were 2.996 to 2.999 cores.

    **Worker measurements.** Retain Step 58's successful waits
    entered before their deadline, returning no earlier than due
    with wall minus thread CPU time of at least 20 µs. Compare
    observed rates with 12,000, 6,000 or 4,000 returns/s. Do
    not require equal rates across different periods. A complete
    cycle requires all twelve returns and each first subsequent
    CPU credit check targeting exactly the next deadline.
    Full percentages pool the eight observation intervals per
    launch. Other columns are medians across twelve launches.

    | Run | Gap µs | Period ms | Cores T / S | Qualified/s T / S | Timely % T / S | First A / B µs T | First A / B µs S | Full % T / S |
    | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
    | 1 | 500 | 1 | 2.999 / 2.999 | 10675 / 11454 | 7.9 / 8.7 | 109.3 / 111.2 | 107.6 / 107.7 | 61.1 / 85.3 |
    | 1 | 500 | 2 | 2.998 / 2.998 | 5344 / 5655 | 1.7 / 1.8 | 203.5 / 309.5 | 205.5 / 273.4 | 47.9 / 80.9 |
    | 1 | 500 | 3 | 2.997 / 2.997 | 3256 / 3885 | 2.2 / 1.8 | 284.7 / 783.9 | 281.4 / 577.1 | 42.6 / 72.4 |
    | 1 | 550 | 1 | 2.998 / 2.999 | 10081 / 11264 | 7.6 / 7.4 | 120.8 / 110.9 | 114.2 / 110.5 | 45.5 / 76.3 |
    | 1 | 550 | 2 | 2.997 / 2.998 | 5078 / 5721 | 2.1 / 1.6 | 216.9 / 283.7 | 206.0 / 244.4 | 33.3 / 76.1 |
    | 1 | 550 | 3 | 2.998 / 2.998 | 3701 / 3900 | 2.5 / 1.2 | 277.8 / 610.3 | 300.9 / 555.8 | 52.9 / 80.9 |
    | 2 | 500 | 1 | 2.998 / 2.998 | 7941 / 9930 | 3.9 / 6.4 | 167.8 / 172.0 | 114.5 / 116.2 | 27.4 / 59.8 |
    | 2 | 500 | 2 | 2.998 / 2.997 | 4444 / 5407 | 1.5 / 1.9 | 226.4 / 498.5 | 201.3 / 303.3 | 27.7 / 62.2 |
    | 2 | 500 | 3 | 2.997 / 2.998 | 3430 / 3655 | 2.0 / 2.2 | 286.3 / 747.6 | 284.3 / 611.7 | 27.5 / 57.0 |
    | 2 | 550 | 1 | 2.998 / 2.998 | 9747 / 10361 | 6.1 / 7.2 | 148.0 / 137.2 | 128.3 / 113.8 | 38.2 / 58.9 |
    | 2 | 550 | 2 | 2.998 / 2.997 | 5226 / 5534 | 1.8 / 2.0 | 202.3 / 296.0 | 201.0 / 288.2 | 39.3 / 61.9 |
    | 2 | 550 | 3 | 2.997 / 2.996 | 3535 / 3488 | 2.0 / 1.4 | 305.7 / 631.6 | 287.8 / 716.3 | 35.3 / 54.0 |

    **Primary test.** Compare two periods within the same row
    using the traced Step 43 position and its silent counterpart.
    For each cycle subtract A first-return lateness from B
    first-return lateness, each measured from its own deadline.
    Take slot medians and then median paired changes. Also
    compare each group's lateness separately. Require at least
    90% complete cycles per slot with all four launches and
    slots passing the CPU gates together.

    For every comparison, require 2.88 s of total thread CPU
    within 2% and max/min ≤1.02. The range of worker rates
    including three cores must be ≤0.05, each process rate
    within 0.05 of its workers and launch edges below 2%.
    For slot comparisons require durations within 2% of 120 ms
    and process CPU within 2% of 360 ms, max/min charge ≤1.02
    and active rate range including three cores ≤0.25.

    A large change requires at least eight matched rows and
    an absolute median of 50 µs or more in each schedule.
    Require at least 75% of rows in that direction, concordant
    signs for both period orders, both control orders, every
    single-row omission, the assigned result and both schedules.
    These are practical thresholds. Only 0–1 rows in the first
    schedule and 1–2 in the second met the joint rule for each
    period comparison. Neither the relative spacing of the
    groups nor its stability can be inferred from these samples.

    **Exploratory coverage.** Early logs showed fewer qualified
    returns under load. In a separate analysis count every
    scheduled worker deadline between the first opening and
    final closing marks, including padding. Timely means a
    qualified return within 100 µs. A missed or unqualified
    return contributes zero. The first A and B columns above
    use the earliest observed return per group, conditional
    on at least one such return, with medians within launches
    first. Match the two launches by the window CPU gates
    separately for T and S. Report median paired changes in
    percentage points (pp) and µs. Keep all assignments visible.

    | Run | Gap µs | Period ms | Primary n | CPU n T / S | Timely Δ pp T / S | All Δ pp T / S | First B Δ µs T / S |
    | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
    | 1 | 500 | 2 → 1 | 0 | 8 / 10 | +5.7 / +6.5 | +5.7 / +6.8 | -195.2 / -164.7 |
    | 1 | 500 | 2 → 3 | 0 | 7 / 8 | +1.2 / +0.5 | +0.5 / +0.5 | +287.1 / +328.6 |
    | 1 | 500 | 1 → 3 | 0 | 9 / 10 | -5.4 / -6.5 | -5.3 / -6.5 | +621.4 / +459.1 |
    | 1 | 550 | 2 → 1 | 0 | 9 / 11 | +5.8 / +5.4 | +5.6 / +5.4 | -149.1 / -130.2 |
    | 1 | 550 | 2 → 3 | 0 | 9 / 10 | +0.8 / -0.4 | +0.7 / -0.4 | +306.5 / +285.8 |
    | 1 | 550 | 1 → 3 | 1 | 11 / 10 | -5.1 / -5.5 | -5.0 / -5.9 | +488.9 / +421.1 |
    | 2 | 500 | 2 → 1 | 1 | 9 / 6 | +2.8 / +4.7 | +2.4 / +4.3 | -166.2 / -169.5 |
    | 2 | 500 | 2 → 3 | 1 | 9 / 8 | +0.3 / +0.1 | +0.2 / -0.5 | +298.0 / +262.9 |
    | 2 | 500 | 1 → 3 | 1 | 11 / 6 | -2.3 / -4.4 | -2.3 / -4.1 | +507.3 / +508.4 |
    | 2 | 550 | 2 → 1 | 2 | 11 / 9 | +4.1 / +5.3 | +4.2 / +5.3 | -140.2 / -149.2 |
    | 2 | 550 | 2 → 3 | 1 | 9 / 8 | +0.1 / -0.5 | -0.2 / -0.5 | +293.8 / +377.1 |
    | 2 | 550 | 1 → 3 | 1 | 10 / 8 | -3.9 / -6.2 | -4.1 / -5.4 | +479.7 / +527.9 |

    For 1 → 3 ms, first B lateness rose in all 41 matched
    traffic comparisons and all 34 silent comparisons. These
    counts reuse rows. Median paired increases were 479.7–621.4
    µs with traffic and 421.1–527.9 µs without. First A moved by
    125.8–178.3 and 160.0–188.7 µs respectively. One of the 48
    assigned traffic comparisons for B did not increase. The
    timely share fell in all eight matched summaries.

    In a post-hoc sensitivity check, give every entirely missing
    B group infinite lateness at 1 ms and zero at 3 ms. The
    smallest median paired increase was still 420.8 µs for CPU
    matches and 404.9 µs for all assignments. This only bounds
    the influence of absent groups. It cannot recover an earlier
    unqualified return in a partly observed group. These are
    user-space wait returns. They do not identify when the
    kernel made a thread runnable.

    **Service.** Use separate two-launch, two-slot CPU matches
    for each server without a cycle completeness gate. Shared
    rows are the four-way intersection. Count groups strictly
    over 100 µs for 1 → 3 ms, with 112 groups per row per
    endpoint and period. Write measures signed time from the
    fourth send return to the first traced server write return.
    Validation runs ordinary binaries and measures planned send
    to completion of all four response checks. Keep overlaps
    and negative write deltas. A dash means no rows.

    | Run | Gap µs | Endpoint | Rows | Adamas 43 | Go | Rust / Tokio | Adamas 42 |
    | --- | ---: | --- | --- | ---: | ---: | ---: | ---: |
    | 1 | 500 | write | shared 5 | 272 → 166 | 252 → 135 | 253 → 219 | 265 → 255 |
    | 1 | 500 | write | all 12 | 621 → 420 | 684 → 395 | 535 → 524 | 531 → 429 |
    | 1 | 500 | validation | shared 2 | 168 → 118 | 95 → 100 | 61 → 124 | 80 → 88 |
    | 1 | 500 | validation | all 12 | 747 → 609 | 610 → 743 | 691 → 787 | 774 → 675 |
    | 1 | 550 | write | shared 6 | 262 → 339 | 63 → 239 | 83 → 267 | 196 → 306 |
    | 1 | 550 | write | all 12 | 532 → 626 | 319 → 596 | 206 → 635 | 316 → 591 |
    | 1 | 550 | validation | shared 8 | 521 → 569 | 374 → 458 | 553 → 537 | 342 → 496 |
    | 1 | 550 | validation | all 12 | 678 → 800 | 660 → 716 | 683 → 773 | 530 → 689 |
    | 2 | 500 | write | shared 3 | 2 → 38 | 10 → 9 | 14 → 63 | 79 → 62 |
    | 2 | 500 | write | all 12 | 215 → 446 | 285 → 357 | 325 → 396 | 390 → 306 |
    | 2 | 500 | validation | shared 2 | 56 → 21 | 6 → 32 | 10 → 125 | 17 → 11 |
    | 2 | 500 | validation | all 12 | 547 → 545 | 440 → 545 | 480 → 624 | 437 → 272 |
    | 2 | 550 | write | shared 5 | 88 → 188 | 180 → 44 | 69 → 102 | 184 → 172 |
    | 2 | 550 | write | all 12 | 346 → 412 | 487 → 320 | 330 → 198 | 356 → 517 |
    | 2 | 550 | validation | shared 6 | 304 → 119 | 208 → 49 | 196 → 215 | 189 → 188 |
    | 2 | 550 | validation | all 12 | 667 → 355 | 453 → 281 | 388 → 322 | 366 → 316 |

    Apply the same direction and replication tests to the median
    paired change in counts per 1,000 groups, using a magnitude
    threshold of 10 per 1,000 and per-server CPU matches. None
    of the nine contrasts passed for either endpoint on any
    server. At 550 µs, shared validation counts for Adamas 43
    and Go rose in the first schedule and fell in the second.
    Rust moved in the opposite direction in each. Pooling the
    schedules would hide this reversal. No ranking or reactor
    policy follows.

    **Code and checks.** Linked ARM64 paths in the supplied
    servers retain Step 43's direct `kevent64` (x16 = 369,
    `svc #0x80`), Step 42's `kevent` (363), Go's
    `runtime.kevent.abi0` and Rust/Tokio's Mio `kevent`.
    After normalizing addresses the pressure worker retains
    all 313 Step 58 instructions, its 8,192-step arithmetic
    loop and `mach_wait_until`. The client's common-grid
    division changes. Static code cannot establish wake cost.

    The two decoders checked 144 traffic and 144 silent windows,
    1,152 server jobs and 129,024 measured groups. Native
    controls checked 589,824 responses including warmups and
    4,608 EOFs. Twelve pinned Adamas objects and headers rebuilt
    identically with only stack guard data unresolved. Heap
    controls and 24 observed calls passed. Matched 1,840,445
    FIFO turns, including input cases with 96 cancellations,
    1,123 short reads and 553 overflows. Error precedence,
    sanitizers and rejection of twelve mutations held. The
    `no alloc` claim remains scoped to the checked Adamas
    exports and paths. It excludes host setup, foreign runtimes,
    kernel memory and other interleavings. No compiler or
    scheduler changes.

    Refresh on changes to host, OS, clocks, binaries, workload,
    toolchain or matching rules. Repeat the same schedules on an
    otherwise idle host. Check whether complete-cycle coverage
    recovers and the shift in B survives before changing the
    reactor.

<a id="region-straight"></a>

60. **Measure direct computation inside the regional monitor.**
    **Keep the current compiler.** A hand-written private scan
    saved 3.02% of full-report time in the first schedule and
    cost 0.71% in the second at 256-byte reads. The decision
    rule required at least 15% savings twice, the same direction
    by order and transfer to another width. Both results fell
    below the 5% stopping threshold. No production changes.

    **Application.** At `32a06d13`, four concurrent workers each
    receive 256 bytes on a fresh nonblocking Unix stream. Three
    consecutive readings at or above 200 open an incident. Two
    below 200 close it. Values above 251 and premature EOF yield
    distinct failures. Collect all four outcomes in input order
    with `Task.all_settled` and fold them into a report. Use one
    unchanged Adamas program for both builds at each width.
    Replace just the private loop starting at PC 61 in a scratch
    compiler before its LLVM effect and object checks. Carry the
    incident count and open flag locally, publish on every exit,
    preserve checked arithmetic, emit the original profile PCs
    and fall back below the 19-turn budget for one full byte.

    C uses stack state, one nonblocking read per pending feed
    per sweep and poll only after no progress. Go uses four
    goroutines and one P. Rust uses four futures and Tokio
    join on the current thread. All timed calls include setup
    inside the running application, reads, incident processing,
    result collection and closes. Exclude host startup, socket
    creation, preloading and printing. The C host has no general
    scheduler contract. The comparison covers valid ready input,
    with delayed and failed feeds checked separately.

    **Matched runs.** Apple M2 Max, macOS 26.7.3, Apple Clang
    21.0.0, Go 1.27.5 and Rust 1.100.1. Two independent schedules
    each run 20 paired rounds per width. Each ten rounds balance
    positions and ordered adjacent hosts twice. The five hosts
    receive identical inputs for four warmups and 24 measured
    reports per round. Retain all 19,200 measured calls. No
    build names appeared in 353 process snapshots, maximum gap
    150.914 ms. Brief builds and other load can escape this check.

    Pooled median µs per 1 KiB report, 960 calls per cell.
    The last two columns show direct-loop savings in each
    schedule. Compute the percentage from paired round medians
    before taking the median across rounds.

    | Read B | Current | Direct | C | Go | Rust/Tokio | Run 1 | Run 2 |
    | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
    | 1 | 1090.46 | 1102.58 | 724.65 | 844.96 | 1056.19 | −0.89% | −0.95% |
    | 16 | 119.08 | 119.71 | 57.67 | 81.00 | 81.46 | +0.06% | +0.11% |
    | 64 | 55.92 | 55.63 | 24.46 | 43.06 | 41.17 | −0.89% | +0.18% |
    | 256 | 39.31 | 38.73 | 16.33 | 33.63 | 30.88 | +3.02% | −0.71% |

    At 256 B the direct loop won 15/20 and 10/20 rounds. When
    current ran first versus second, run 1 saved 2.51% versus
    3.32% and run 2 saved −2.57% versus 2.13%. Against current
    Adamas, C saved 57.68%, Go 13.37% and Rust 20.90% across
    paired rounds. None of these gaps isolates scheduler cost.

    The following columns use 256 B. Use nearest ranks for tails
    and divide all measured bytes by all measured time. Report
    median process CPU ms and peak RSS MiB from wait4 separately.
    Each process includes startup, parsing, output and all 28
    calls. Linked code sizes include different runtime libraries.

    | Host | p95 µs | p99 µs | MiB/s | CPU ms | RSS MiB | __text B |
    | --- | ---: | ---: | ---: | ---: | ---: | ---: |
    | Current | 46.08 | 91.33 | 24.16 | 6.562 | 1.406 | 26,840 |
    | Direct | 42.96 | 129.83 | 24.22 | 6.611 | 1.406 | 27,092 |
    | C | 18.79 | 37.71 | 50.79 | 5.844 | 1.359 | 1,364 |
    | Go | 42.25 | 110.83 | 26.72 | 9.977 | 4.242 | 679,156 |
    | Rust/Tokio | 36.29 | 70.54 | 29.35 | 6.880 | 1.797 | 318,120 |

    **Reach and machine code.** Separate diagnostic builds
    counted only fast loads retained at a complete FIFO commit.
    Both versions matched on 3,840 reports. Median committed
    bytes out of 1,024 were 8, 684, 878 and 932 at 1, 16, 64
    and 256 B. At 256 B the median was 939 attempted loads,
    22 committed groups and 88 private spans. The primary
    result cannot be explained by rare entry. The 1 B control
    barely exercises this loop.

    The linked ARM64 scheduler calls `ad_span` from `ad_quanta`.
    Its separate 16-turn I/O probe cannot enter a 19-turn loop.
    The ready path goes from `ad_read_into` to `ad_read_progress`
    and the Darwin read wrapper. The existing fast loop loads
    by index. The direct build uses a post-increment byte load.
    The C program calls read via a stub, Go calls os.File.Read
    and the Rust future calls Tokio UnixStream poll_read.

    Count instructions along four continuing paths from the
    byte load up to, but excluding, the next byte load. Low and
    high keep an incident closed. Open is the third high byte.
    Close is the second low byte while active. Exclude the last
    byte, invalid data, overflow, reads, entry and exit. These
    static paths measure neither cycles nor branch frequency.

    | Linked host, 256 B | Low | High | Open | Close |
    | --- | ---: | ---: | ---: | ---: |
    | Current | 26 | 29 | 38 | 29 |
    | Direct | 22 | 26 | 30 | 26 |
    | C | 15 | 13 | 18 | 15 |
    | Go | 18 | 18 | 20 | 21 |
    | Rust/Tokio | 15 | 15 | 21 | 18 |

    **Safety and replay.** Both builds at widths 1, 3, 16, 64,
    255 and 256 passed the ordinary and profile compiler checks.
    All 24 objects and headers reproduced byte for byte with
    source capture. The generated programs differed only in the
    private loop. Each object imported only stack guard data.
    An injected malloc in that loop failed the LLVM effect check
    before publication in both modes. Heap observer controls
    detected intentional allocation and release outside the
    export and saw neither across 17,028 observed calls. These
    bounds exclude kernel memory, host setup, instrumented test
    copies, foreign runtimes and untested paths.

    Across 11 host variants, 46,563 preloaded and 264 delayed
    reports matched an independent run-length model. Each delay
    withheld one feed until the other three closed. All four
    profile variants matched per input. For 4,233 preloaded
    cases, diagnostic copies matched the single-turn dispatcher
    on 10,612,469 task, PC and FIFO records. An unfair dispatcher
    diverged. Under ASan and UBSan, 630,784 private trials at
    budgets 1 through 256 matched the full run state and restored
    frames, including overflow and invalid-input exits. All seven
    faulty variants were detected. Separate scheduler fixtures
    retained 1,840,445 FIFO turns, 96 cancellations, stored-error
    priority and rejection of twelve mutations. The application
    itself does not request cancellation.

    The external `region-straight.zip` packet includes the source
    substitution, controls, raw ordered calls, ARM64 excerpts
    and two analysis readers. Refresh on compiler, target,
    toolchain, workload or scheduling changes. Before another
    rewrite, separate fixed per-report cost from per-byte work
    at a fixed read count. Vary the valid input length within
    one 256 B read per feed and verify the actual read counts.
    Reopen private-loop work only if it explains a material
    share of the full-report gap.

<a id="region-volume"></a>

61. **Four successful reads at every length from 1 to 256 B.**
    Keep the five linked Step 60 executables at width 256.
    Vary the number of valid samples `n` in each of four ready
    Unix streams. On the M2 Max with macOS 26.7.3 the current
    Adamas median grew by 3.5425 µs over 1,020 additional bytes.
    Its small-report latency was below Go and Tokio. Both
    finished ahead at the largest size. C led at every size.

    **What stays fixed.** Time a full report inside the running
    process, including admission, task or feed setup, reads,
    incident tracking, ordered collection and descriptor closes.
    Exclude launch, preload, printing and the parent's final
    release of the receive sockets. Each feed has exactly `n`
    bytes and a closed writer. Adamas requests 256 B throughout.
    C, Go and Rust request `n`. Rust uses `recv`. Go runs with
    one P and Tokio with a single runtime thread. C processes
    the four feeds in a loop and has no task scheduler.

    Check every result against an independent run-length oracle
    and every stream for complete drain. Calibrate Darwin
    `ru_msgrcv` across five hosts, three lengths and three read
    widths. At 256 B per feed, 28 reports charged 112, 448 and
    28,672 receives at widths 256, 64 and 1. In each accepted
    child, four nonempty streams per report and exactly 272
    charges for 68 reports require one success per stream.
    EOF and EAGAIN can go uncharged. In separate checks of all
    lengths, C, Go and Rust each made one imported read or recv
    per feed. Each Adamas profile recorded four reads, one
    admission poll and no retry, EOF or reactor wait on each
    of 1,024 reports. Release timing alone cannot count retries.

    **Design.** Two randomized schedules of 20 paired rounds
    balance the five hosts. In each of four passes, partition
    the lengths into eight panels of 16 complementary pairs.
    Run each panel forward and backward on different prefix
    families. This keeps both endpoints in the same process.
    Across 6,400 accepted children, retain 409,600 measurements
    after 25,600 warmups, with 320 observations per host and
    length. Repeat one entire round after detecting a Crystal
    build. The 656 accepted process snapshots were at most
    126.583 ms apart. Brief interference can escape the screen.

    **Fixed and incremental costs.** Report pooled endpoint
    medians in µs. Fit `T = a + b × 4n` to even-length medians
    by least squares. The last column divides the observed
    endpoint difference by 1,020 B. Both rates use ns per byte
    across all four feeds.

    | Host | 1 B/feed | 256 B/feed | a µs | b ns/B | Endpoint ns/B |
    | --- | ---: | ---: | ---: | ---: | ---: |
    | Current | 6.7915 | 10.3340 | 6.8107 | 2.9966 | 3.4730 |
    | Direct | 6.7080 | 10.2290 | 6.8066 | 2.9269 | 3.4520 |
    | C | 1.8750 | 4.6875 | 1.9221 | 2.6890 | 2.7574 |
    | Go | 8.1045 | 10.0835 | 7.9718 | 1.9253 | 1.9402 |
    | Rust/Tokio | 7.2080 | 8.9160 | 7.1690 | 1.4394 | 1.6745 |

    The intercept estimates the whole fixed part by extrapolation.
    A zero-length request changes the work. Each rate includes
    copies, control flow and scheduling. On 128 held-out odd
    lengths, all hosts passed the preselected 5% median and 10%
    p95 absolute percentage error limits in each schedule. The
    worst values were 2.07% and 6.58%. Current pooled errors
    were 1.34% and 2.72%. Its slope over even lengths 128–256
    rose to 3.45 ns/B and its separate intercepts were 7.64 and
    6.45 µs. Keep the approximation local to this experiment.

    **Paired comparisons.** Take medians within each round,
    subtract the alternative from Current, then summarize the
    40 paired differences. Growth is the change in that gap.
    Summarize each column separately. Positive values favor the
    alternative. Savings and wins use 256 B per feed.

    | Alternative | Gap 1 µs | Gap 256 µs | Growth µs | Saved % | Wins |
    | --- | ---: | ---: | ---: | ---: | ---: |
    | Direct | 0.010 | 0.219 | 0.198 | 2.22 | 28 |
    | C | 4.781 | 5.521 | 0.605 | 54.43 | 40 |
    | Go | -0.979 | 0.417 | 1.489 | 4.42 | 27 |
    | Rust/Tokio | -0.396 | 1.438 | 1.813 | 14.71 | 39 |

    Across 4,000 resamples of paired rounds the descriptive 95%
    savings intervals were 0.56–3.90% for Direct, 53.64–54.87%
    for C, 1.19–6.23% for Go and 13.16–16.90% for Tokio. Go's
    first schedule crossed zero. The gap to Tokio grew in all
    40 rounds. Most of the C gap was present at four bytes.
    Direct saved 2.40% and 2.05% separately. Both miss the 5%
    threshold for changing the compiler.

    **Linked ARM64.** Recheck all 20 Step 60 byte paths against
    the same binaries. The current low, high, open and close
    paths take 26, 29, 38 and 29 instructions. Direct takes 22,
    26, 30 and 26. At 256 B the median committed fast path
    covers 928 of 1,024 bytes, up from zero at 1 B. Median
    committed groups grow from 4 to 21.5. The entry calls
    `ad_init`, which clears 656 B for the root. Four overlap
    checks precede `ad_execute`. It checks descriptor flags
    per feed and polls the group before ownership transfer.
    C omits that admission contract. Instruction counts alone
    cannot assign cycles to these differences.

    **Checks and limits.** Both variants matched a one-turn
    reference on 3,115,903 task, PC and FIFO turns in 936
    reports. An unfair dispatcher diverged. Both diagnostic
    exports passed 292 cases each, including ordered EOF and
    invalid-data pairs and delayed feeds. Separate scheduler
    fixtures matched 1,840,445 FIFO turns, 96 cancellations and
    stored-error priority. Twelve faulty mutations failed. The
    monitor itself never requests cancellation. Ordinary and
    profile objects and headers reproduced byte for byte for
    both variants. Injecting malloc failed both compiler checks
    before publication. Positive heap controls fired and 3,760
    observed exports showed no allocation or release. This
    scope excludes host setup, the kernel and foreign runtimes.

    **Sensitivity and decision.** Replaying the older 4 + 24
    layout on the unchanged current executable yielded 13.625 µs
    versus the historical 39.3125 µs. In a separate 4 + 64
    control, the same full-size calls at matched positions took
    8.7915 µs among full reports and 9.7915 µs among mixed
    lengths. Conditions and input layout matter. Draw no speedup
    claim across experiments. The external `region-volume.zip`
    contains the schedules, ordered observations, controls,
    linked ASM and replay scripts. Refresh on host, toolchain,
    runtime, workload or panel changes. Keep production unchanged.
    Next vary incident transitions at fixed lengths and reads
    to test how much of the growing gap to Tokio and Go depends
    on input predictability. Test the fixed gap to C separately
    by adding equivalent admission checks to the C control.

<a id="region-branches"></a>

62. **Report order and branch predictability at four reads.**
    At 5daf0edb, reuse all five Step 61 release images on the
    Apple M2 Max with macOS 26.7.3. Keep four ready Unix streams,
    each with 256 valid bytes. Rotating reports in place of
    repeating one added 3.00 µs to Current in paired rounds.
    Its extra cost relative to both Go and Tokio was about
    1.71 µs. This measures sensitivity to input history. No
    hardware branch-miss counter was collected.

    **Match the data.** In each of two schedules, build a bank
    of 60 reports. For each stream repeat high runs of lengths
    1, 1, 2, 3 interleaved with low runs of lengths 2, 2, 2, 3
    sixteen times. Shuffle the lists separately per lane while
    keeping the final 3, 3 pair. Every stream has 112 bytes of
    value 200, 144 of value 199, 64 runs of each class, 16
    incident opens and 16 closes. Use a second bank per schedule
    with the original nine valid values and unrestricted runs.

    Each child repeats one report or rotates through the bank.
    Across 60 rounds, a randomized cyclic assignment gives both
    modes exactly the same 60 inputs at every call position,
    including the eight warmups. Balance host position and
    directed adjacency in blocks of ten rounds. Balance the
    eight conditions per host in blocks of eight across the
    full run. The four additional conditions are constant 199,
    constant 200, the regular motif and its rotation by zero
    to three complete run pairs across the four streams.

    **Clock and controls.** Keep Step 61's in-process clock,
    including reads, incident tracking, ordered collection and
    closes. Exclude preparation, launch, output and final parent
    release. Check every result and drain. Across 4,800 children,
    288,000 measured calls and 38,400 warmups charged 1,305,600
    successful receives. All 45 Darwin calibrations matched
    before and after. No build appeared in 623 process samples.
    Sampling can miss other activity. EOF and EAGAIN can go
    uncharged. Separate traces of the 244 unique reports gave
    976 reads each for C and Go and 976 receives for Tokio.
    Both Adamas profiles had four reads and one admission poll
    per report with no retry, EOF or reactor wait.

    **Paired results.** Times are µs per full report. Repeat
    and rotate are pooled p50 values over 7,200 calls each.
    Within a round subtract the repeated child median from
    the rotating child median. Take medians of the differences
    and of the percentages relative to each repeated median
    separately. Count strictly positive differences out of 120.

    | Matched runs | Repeat | Rotate | Paired | Change % | Slower |
    | --- | ---: | ---: | ---: | ---: | ---: |
    | Current | 8.708 | 11.584 | 3.0005 | 35.54 | 119 |
    | Direct | 8.583 | 11.417 | 2.9273 | 34.90 | 119 |
    | C | 4.583 | 4.667 | 0.0413 | 0.93 | 68 |
    | Go | 9.125 | 10.292 | 1.2505 | 14.69 | 109 |
    | Rust/Tokio | 8.125 | 9.417 | 1.2910 | 16.11 | 115 |

    | Nine values | Repeat | Rotate | Paired | Change % | Slower |
    | --- | ---: | ---: | ---: | ---: | ---: |
    | Current | 8.833 | 13.541 | 4.7608 | 56.19 | 120 |
    | Direct | 8.583 | 13.333 | 4.7078 | 56.35 | 120 |
    | C | 4.625 | 5.459 | 0.8120 | 17.31 | 109 |
    | Go | 9.041 | 11.583 | 2.4375 | 28.24 | 119 |
    | Rust/Tokio | 8.209 | 10.542 | 2.4170 | 30.99 | 118 |

    For matched runs, Current rose 35.66% and 35.26% by
    schedule. Its descriptive 95% interval from 4,000 paired
    round resamples was 2.917–3.083 µs. Matching by report ID
    gave 2.958 µs. Splitting by condition order gave 2.948 and
    3.073 µs. Shifting the regular motif between lanes gave
    a paired median of zero. All except C cleared 5% in both
    schedules with a positive pooled interval on matched runs.
    All five cleared it on the nine-value bank. Adjacent rounds
    can share load.

    Take Current's penalty minus each peer's within each round.
    On matched runs the 95% intervals were 1.594–1.813 µs for
    Go and 1.584–1.833 µs for Tokio. With nine values the
    corresponding median excesses were 2.312 and 2.334 µs.
    Both directions held separately. Direct's advantage was
    inconclusive on both banks. In separate Adamas profiles
    even the per-site counts agreed across the structured
    reports, with 14,869 dispatches, 20 groups and 80 spans.
    Fast coverage varied from 926 to 945 of 1,024 bytes among
    shuffled reports. The exact bank match balances this too.

    **Linked ARM64 and C control.** All five images branch at
    200. Four use `b.lo` and Tokio uses `b.ls` against 199.
    Current and Go branch on state and run length. Tokio uses
    `ccmp` and `b.ne`. C and Direct use selects on the low
    path. Direct cuts a continuing high path from 29 to 26
    instructions while retaining most of the order cost.

    In a separate 120-round crossover, Clang kept the threshold
    branch after replacing the C state branches with selects.
    Computing the class as `(value + 56u) >> 8` and multiplying
    run counts by predicates left only the invalid-byte and
    loop branches. Recheck all three C builds on 924 reports
    and four delayed cases. Repeat two rounds hit by builds.
    In 86,400 measured calls, nine-value penalties were 0.782,
    0.323 and -0.010 µs for original, selects and arithmetic.
    The paired reduction from original to arithmetic was
    0.855 µs (0.666–1.041). Arithmetic cost an extra 0.729 µs
    on repeats. Its rotating advantage interval touched zero.
    On matched runs the reduction interval crossed zero. This
    substitution changes dependencies and layout as well as
    branches. It cannot isolate a miss cost or predict a gain
    in Adamas.

    **Safety and decision.** Both Adamas variants matched
    4,815,720 one-turn reference task, PC and FIFO records on
    924 reports. An unfair dispatcher diverged. Each diagnostic
    export passed 292 cases including typed invalid bytes,
    ordered EOF pairs, cleanup and delayed feeds. Separate
    scheduler fixtures matched 1,840,445 FIFO turns, including
    96 cancellations and stored-error priority. Twelve faulty
    mutations failed. The application never requests cancellation.
    Both ordinary and profiled objects and headers reproduced
    byte for byte. Injecting malloc blocked publication in both
    modes. Positive observer controls fired and 3,712 monitored
    exports showed zero allocations or releases. The proof scope
    excludes host setup, foreign runtimes and the kernel.

    Keep production unchanged. The external `region-branches.zip`
    includes both designs, all attempts, results, linked ASM
    and replay checks. Refresh on changes to host, toolchain,
    binary, panel order or input distribution. Next isolate
    conditional state updates inside the private Adamas loop
    with exact logical turns, checked arithmetic and error
    boundaries. Measure repeat and rotation together. Reject a
    trade that simply moves the cost onto predictable inputs.

<a id="region-state-select"></a>

63. **Predicated coroutine state updates at four reads.**
    At 169f0aa3, replace the threshold and state choices in the
    private loop with checked arithmetic and conditional selects.
    Keep the normal compiler unchanged. Both candidates exceeded
    the 3% slowdown limit on predictable reports. The reproducible
    compiler changes, application and fallback checks live in
    [the experiment](../tools/benchmarks/region_state_select/README.md).

    **What changed.** Select recognizes two opposite runs in a
    lowered conditional. Only the chosen counter increments. It
    resets the other, uses the original flag test and a literal run
    threshold to compute a transition, then adds zero or one to
    the tally. The flag changes before a possible tally fault.
    The matcher requires distinct locals, the exact writes and
    checked edges, a single scratch slot and the full forward graph
    in the reserved private copy. The ordinary short-budget path
    remains intact. Profiling replays the original PC sequence
    and both modes charge short-circuit and branch turns exactly.
    Registers also promotes the flag and tally within the existing
    eight-word cap without displacing ordinary candidates or
    admitting pinned words.

    **Same-window comparison with Registers.** On Apple M2 Max,
    macOS 26.7.3, use the full Step 62 export and the same ready
    local streams. Each report has four reads of 256 bytes.
    The two-value bank keeps run lengths and state counts fixed.
    The nine-value bank is the application distribution. In each
    schedule, repeated and rotating panels match the input
    multiset at every call position. Periodic and staggered
    panels and the two constant inputs provide extra controls.

    Each five-host table reports individual call p50 in µs.
    Savings use Current minus the candidate, divided by Current
    within each round, then the median across rounds. Positive
    means faster. The interval covers the paired difference in
    µs from 4,000 whole-round bootstrap resamples. Every panel
    has 7,200 timed calls per host across two schedules. Each
    child also runs eight warmups. Compare within each table.

    | Input | Current | Registers | C | Go | Tokio | Saved | 95% CI in µs |
    | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
    | Repeat 2 | 9.42 | 10.33 | 5.29 | 9.88 | 8.88 | -10.39% | -1.12 to -0.77 |
    | Rotate 2 | 12.25 | 12.21 | 5.29 | 10.92 | 10.21 | +0.95% | -0.10 to +0.40 |
    | Repeat 9 | 9.38 | 10.46 | 5.29 | 9.92 | 8.83 | -12.52% | -1.27 to -0.98 |
    | Rotate 9 | 14.04 | 12.88 | 6.08 | 12.33 | 11.29 | +8.18% | +1.00 to +1.33 |
    | Periodic | 9.17 | 10.33 | 5.38 | 9.75 | 8.71 | -10.83% | -1.23 to -0.84 |
    | Staggered | 9.25 | 10.46 | 5.38 | 9.75 | 8.71 | -13.00% | -1.33 to -1.06 |
    | All low | 9.25 | 10.46 | 4.79 | 9.54 | 8.75 | -14.86% | -1.54 to -1.20 |
    | All high | 9.25 | 10.40 | 4.54 | 9.58 | 8.75 | -13.86% | -1.44 to -1.03 |

    Registers saved 8.18% on nine-value rotation (8.25% and
    7.82% by schedule) and was still slower than C, Go and
    Tokio there. Two-value rotation saved 0.95% with an interval
    crossing zero. Repetition cost 10.39% and 12.52%. The rule
    required at least 5% savings on both rotations in each
    schedule, positive pooled paired intervals and no slowdown
    over 3% on either repetition, periodic or staggered input
    in either schedule. The predictable-input guard failed
    in both schedules for both candidates.

    **Initial five-host run with Select.** The register change
    was absent here. Select slowed two-value rotation by 5.74%
    and improved nine-value rotation by 4.35%. Both repetitions
    became materially slower.

    | Input | Current | Select | C | Go | Tokio | Saved | 95% CI in µs |
    | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
    | Repeat 2 | 9.17 | 10.81 | 5.17 | 9.50 | 8.50 | -18.13% | -1.98 to -1.44 |
    | Rotate 2 | 11.96 | 12.79 | 5.25 | 10.71 | 10.00 | -5.74% | -0.97 to -0.56 |
    | Repeat 9 | 9.33 | 10.83 | 5.25 | 9.75 | 8.54 | -16.49% | -1.69 to -1.29 |
    | Rotate 9 | 14.04 | 13.42 | 5.88 | 12.08 | 11.00 | +4.35% | +0.37 to +0.80 |
    | Periodic | 9.29 | 10.83 | 5.25 | 9.50 | 8.54 | -17.47% | -1.81 to -1.40 |
    | Staggered | 9.17 | 10.75 | 5.25 | 9.42 | 8.75 | -18.43% | -1.98 to -1.25 |
    | All low | 8.96 | 10.83 | 4.54 | 9.21 | 8.62 | -20.55% | -2.02 to -1.65 |
    | All high | 8.83 | 11.04 | 4.50 | 9.12 | 8.71 | -22.60% | -2.31 to -1.77 |

    **Isolate register traffic.** Between the two five-host
    runs, rotate only the three Adamas builds in a separate
    crossover. Times here are medians of round medians in µs.
    The last two columns give paired savings for Registers
    against each reference. The comparison motivated the
    follow-up on the same inputs. It is not a fresh holdout.

    | Input | Current | Select | Registers | vs Current | vs Select |
    | --- | ---: | ---: | ---: | ---: | ---: |
    | Repeat 2 | 9.12 | 10.98 | 10.47 | -13.79% | +4.90% |
    | Rotate 2 | 12.30 | 13.01 | 12.23 | +1.72% | +6.37% |
    | Repeat 9 | 9.24 | 10.96 | 10.50 | -11.66% | +5.34% |
    | Rotate 9 | 14.19 | 13.83 | 12.82 | +9.38% | +7.31% |
    | Periodic | 9.15 | 11.21 | 10.41 | -13.26% | +6.28% |
    | Staggered | 9.17 | 11.04 | 10.27 | -12.17% | +7.38% |
    | All low | 9.05 | 10.82 | 10.46 | -14.82% | +4.97% |
    | All high | 8.77 | 11.07 | 10.21 | -15.72% | +5.86% |

    Against Current, Registers saved 1.33 µs on nine-value
    rotation (95% interval 1.08 to 1.54). The two-value interval
    included zero (−0.10 to +0.33 µs). Moving the two locals
    into registers improved Select on every panel, including
    7.31% on nine-value rotation. That improvement alone could
    not cover the extra work on predictable input.

    **Linked ARM64.** Current has a threshold branch at
    `0x100003830` and conditional state jumps. Select replaces
    the decisions with predicates and six `csel` instructions.
    Its hot loop still has an `ldp` and two `str` operations on
    the frame. In Registers, `0x100003838..0x1000038d8` has one
    byte load, six selects and no other data load or store.
    Bounds, invalid input, two signed overflow exits and the
    budget back edge remain. C uses a threshold branch and a
    select on one transition. Go and Tokio retain threshold
    and state jumps. This is linked code shape on one target.
    No hardware branch-miss counter was collected.

    **Guards.** Reproduce ordinary and profiled headers and
    objects for Select at widths 1, 3, 16, 64, 255 and 256.
    The width-256 source delta is confined to the reserved
    block at PC 67. A changed condition and a renamed, moved
    graph with different thresholds still convert. Eleven
    near misses keep byte-identical generated C. On each
    candidate and profile mode compare 466,944 private states
    and rollbacks under ASan and UBSan. Include all bytes,
    budgets 1 through 256, extreme active and inactive counters,
    tally overflow, invalid input, pending I/O and cancellation.
    All seven mutation controls per candidate were detected.

    Each candidate matched 4,815,720 single-step FIFO turns
    across 924 reports. A further 285 parent cancellation races
    matched 2,253,880 turns across all four execution paths.
    Of 182 cases that entered the converted block, 111 cancelled
    and 71 exposed the typed byte error. Entry includes tentative
    work. Current and Select also matched the independent result,
    error detail and cleanup oracle on 292 cases including EOF.
    The no-alloc checks cover ordinary and profiled exports,
    stack-guard-only object imports and 3,712 monitored calls
    per comparison including 16 delayed calls. An injected
    `malloc` failed before object publication for each candidate
    in each mode. The scope excludes the harness, other
    runtimes and kernel memory.

    **Collection.** Accept 120 rounds per window, 748,800 timed
    calls across all three. Retain 0, 117 and 78 rejected
    attempts in chronological order. Of these 195 attempts,
    194 saw a competing build and one failed sampling. Never
    reject on latency. Check all ordered results, input digests
    and four receive charges per call. Repeat the 45 initial
    and 15 follow-up receive calibrations after their runs.
    The offline checker initially traversed a fixed host order.
    Replaying in recorded schedule order validated both sets
    of child time windows without changing a timing record.

    The packet `region-state-select.zip` retains all attempts,
    source changes, six native captures, linked excerpts,
    receipts and replay tools. Refresh on compiler, workload,
    hardware or timing changes. Before revisiting adoption,
    isolate the cost of exact turn accounting and the serial
    counter dependency. Keep the same two rotation banks and
    the predictable-input guard.

<a id="region-turn-cost"></a>

64. **Exact scheduler turns and run-counter dependencies.**
    At a103e7d8, the less expensive turn expression saves
    0.177 to 0.209 µs per report on the four main inputs
    relative to Step 63 Registers. Independently updating
    the counters gives no reliable additional gain on those
    inputs. Retain the current compiler. The
    [isolated compiler builds](../tools/benchmarks/region_state_select/README.md#separate-turn-accounting-from-run-counter-dependencies)
    preserve the original quantum, error and cancellation
    boundaries.

    **Full application.** Run Current, Registers (Base), each
    single change (Turn or Run), the combination (Both), C,
    Go and Rust/Tokio in the same window. Use Apple M2 Max,
    macOS 26.7.3, four ready streams, four reads of 256 bytes
    and one ordered result. Values are per-call medians in µs.
    Lower is faster. Repetition and rotation use the same input
    multiset at each call position. Only the two-value bank
    fixes run histograms and state counts across reports.

    | Input | Current | Base | Turn | Run | Both | C | Go | Tokio |
    | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
    | Repeat 2 | 10.21 | 11.29 | 11.12 | 11.54 | 11.12 | 5.25 | 10.75 | 9.46 |
    | Rotate 2 | 13.92 | 13.62 | 13.42 | 13.75 | 13.42 | 5.33 | 12.12 | 10.96 |
    | Repeat 9 | 10.25 | 11.50 | 11.17 | 11.58 | 11.21 | 5.25 | 10.62 | 9.50 |
    | Rotate 9 | 16.17 | 14.46 | 14.29 | 14.58 | 14.17 | 6.25 | 13.67 | 12.46 |
    | Periodic | 10.17 | 11.46 | 11.08 | 11.50 | 11.08 | 5.29 | 10.38 | 9.46 |
    | Staggered | 10.21 | 11.46 | 11.17 | 11.50 | 11.04 | 5.25 | 10.58 | 9.46 |
    | All low | 9.83 | 11.50 | 11.25 | 11.46 | 11.08 | 4.79 | 10.25 | 9.29 |
    | All high | 9.92 | 11.50 | 11.29 | 11.58 | 11.12 | 4.67 | 10.17 | 9.29 |

    **Paired savings.** Compare the medians within each round
    before taking the median of differences. Positive values
    mean time saved in µs. Brackets give 95% percentile
    intervals from 4,000 whole-round bootstrap samples. The
    third column of effects tests Run with Turn already present.

    | Input | Base minus Turn | Base minus Run | Turn minus Both |
    | --- | ---: | ---: | ---: |
    | Repeat 2 | +0.188 [+0.126, +0.260] | -0.042 [-0.104, +0.000] | +0.011 [-0.021, +0.062] |
    | Rotate 2 | +0.177 [+0.145, +0.209] | -0.114 [-0.166, -0.062] | +0.031 [-0.021, +0.083] |
    | Repeat 9 | +0.209 [+0.146, +0.271] | -0.062 [-0.124, +0.000] | +0.011 [-0.042, +0.041] |
    | Rotate 9 | +0.207 [+0.126, +0.271] | -0.104 [-0.177, -0.042] | +0.011 [-0.042, +0.073] |

    On both rotations Run alone cost time. With Turn already
    present, all four intervals for the additional change
    cross zero. Both saved 12.14% against Current on nine-value
    rotation but only 3.41% on two-value rotation (3.74% and
    3.16% in the two schedules). It lost 10.20% and 9.49% on
    repetition. All candidates miss the Step 63 rule of at least
    5% savings on each rotation in both schedules with positive
    pooled intervals and at most 3% loss on each repetition,
    periodic and staggered input in either schedule. Percentages
    are paired medians, so they can differ from ratios of
    the table entries.

    **Linked ARM64.** Base selects one counter, checks the add
    and redistributes the result. Turn combines the successful
    charge with a variable shift at `0x1000038a4`. The guard
    still compares remaining steps against 18 every iteration.
    Run produces two independent `csinc` results at offsets
    `0x3858` and `0x385c`, then another `csinc` for the
    selected increment. Only the selected minimum signals
    overflow. The register moves, comparison and error branch
    remain. Base, Turn, Run and Both contain 41, 39, 44 and 42
    instructions respectively from the input bound through
    the back edge. Each has one byte load and no other data
    access on that path. Current, C, Go and Tokio retain class
    branches at offsets `0x3830`, `0x6e4`, `0xa65fc` and
    `0x64c0`. Static shape alone cannot attribute cycles.

    **Arithmetic control.** In a separate C loop use the
    same 60 report IDs per cell, 32 passes per batch, four
    warmup rounds and 120 paired rounds. No attempt failed
    the build screen. Every arm reads the same packed word
    with one 32-bit load per original byte. The low byte
    holds the input. The upper half holds the exact length
    of the current high or low run. Live computes that length
    from the input. Oracle uses the upper half. Each arm
    computes the flag, incident count and a running checksum.
    Only this diagnostic permits omitting the logical tally.

    The first four numeric columns give median ns per original
    byte. The last two give paired median costs. Tally compares
    Live with and without accounting. Run compares Live with
    Oracle while retaining accounting. Positive costs mean
    slower. Each effect stays positive in both 60-round
    schedules, including its 95% bootstrap interval.

    | Input | Live + tally | Live | Oracle + tally | Oracle | Tally cost | Run cost |
    | --- | ---: | ---: | ---: | ---: | ---: | ---: |
    | Repeat 2 | 2.298 | 1.763 | 2.153 | 1.720 | +0.528 | +0.130 |
    | Rotate 2 | 2.301 | 1.783 | 2.162 | 1.722 | +0.514 | +0.131 |
    | Repeat 9 | 2.296 | 1.758 | 2.162 | 1.722 | +0.522 | +0.118 |
    | Rotate 9 | 2.306 | 1.777 | 2.177 | 1.716 | +0.516 | +0.122 |

    With a precomputed prefix, tally cost falls to 0.430–0.445
    ns per byte. Without the tally the run cost falls to
    0.031–0.052 ns per byte. The effects depend on one another.
    Clang 23.1.8 emits 39, 29, 34 and 24 instructions in table
    order. Each loop branches only on its back edge. All four
    load a word at stride four after an initial build narrowed
    the Live loads to bytes. Oracle uses `lsr` in place of
    incrementing counters. A corrupted prefix changed only the
    lookup result. The common checksum, packed inputs, working
    sets and generated instructions differ from the application.
    These costs exclude scheduling, budget checks, fault paths
    and I/O. Do not subtract them from report times.

    **Controls.** Only the generated update between PC 67 and
    PC 68 changed relative to Base. In the original switch the
    path from PC 67 up to PC 87 costs 6, 7, 8, 9 or 12 steps.
    Both exact formulas matched all 1,815,405 visits across
    249,856 bytes. Before a run fault both charge two steps.
    Before a tally fault both stop at the same shorter prefix.
    Under ASan and UBSan each variant matched Current on
    466,944 states and rollbacks in each mode with budgets
    1 through 256, every byte, active and inactive overflows,
    pending I/O and cancellation. Compare the profiled trace
    over 27,784,373 steps per variant and the ordinary and
    profiled step count, PC, error, detail and eleven local
    words byte for byte. Dropping a rise charge left the
    returned count at 52 and moved the stop from PC 61 to 91.
    The test caught that change, a false inactive overflow,
    an extra tally fault step and a profile-only PC mutation.

    Against one-turn FIFO, 924 reports matched on 4,815,720
    dispatches for all five Adamas images. The unfair queue
    control diverged. All profile fields matched Step 63,
    including 87 EOF cases. The 285 cancellation races matched
    on 2,253,880 turns, with 111 cancellation and 71 typed
    failure cases entering the transformed path in each
    experimental image. A separate 292-case oracle checked
    status, value, detail and cleanup including delayed input.
    For both modes the compiler proof passed, the only object
    import was the stack guard and the heap observer saw zero
    allocations. Six injected heap calls failed the proof before
    publication. This boundary covers the checked Adamas export
    and scheduler. It excludes the harness, OS and peer runtimes.

    **Collection.** Verify 24 receive calibrations before and
    after the application run. Balance positions and ordered
    adjacency over all 120 rounds. Keep one attempt rejected
    for a competing build. The two 60-round schedules delivered
    460,800 timed reports plus 61,440 warmups. Check outcomes,
    consumption, all 2,088,960 receive charges, elapsed-time
    windows and input order. Recompute the paired summaries
    from the raw attempts. The `region-turn-cost.zip` packet
    retains the data, linked excerpts, negative controls and
    replay scripts. Refresh on any compiler, workload, binary,
    protocol or host change.

    **Next discriminator.** Current still loads the active flag
    from the coroutine frame on both class paths at offsets
    `0x3844` and `0x3898`. Isolate register promotion of the flag
    and tally while retaining those class branches. Require
    proven initialization and exact writeback at each exit,
    including rollback and faults. Check for removed loads and
    new spills before timing. Step 63 tested this promotion
    only alongside predication.

<a id="region-branch-registers"></a>

65. **Keep the branches and promote conditional writes.**
    Keep Current as the default. The
    [isolated build](../tools/benchmarks/region_state_select/README.md#keep-the-branches-and-promote-conditional-writes)
    starts from df434b55 with the same compiler as 169f0aa3.
    Step 63 combined promotion with predication. Here every
    source branch and the existing step accounting remain.
    Only two words change placement on this monitor.

    **Full application.** Apple M2 Max, macOS 26.7.3, four
    concurrent tasks with four ready local streams and four
    successful 256-byte reads per ordered report. Compare the
    same release hosts as Step 63 with one new candidate in
    the same window. The first five numeric columns give per-call
    medians in µs. Savings compare Current with Registers within
    each round. Positive means faster. The final column gives
    the median paired saving and 95% bootstrap interval in µs.

    | Input | Current | Registers | C | Go | Tokio | Saved | Paired µs [95% CI] |
    | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
    | Repeat 2 | 8.42 | 8.38 | 4.46 | 8.88 | 7.96 | +0.96% | +0.083 [-0.042, +0.188] |
    | Rotate 2 | 11.46 | 11.46 | 4.50 | 10.29 | 9.33 | +0.00% | +0.000 [-0.104, +0.136] |
    | Repeat 9 | 8.46 | 8.46 | 4.42 | 9.00 | 8.04 | +0.10% | +0.011 [-0.073, +0.083] |
    | Rotate 9 | 13.38 | 13.29 | 5.25 | 11.54 | 10.46 | +0.64% | +0.083 [-0.031, +0.208] |
    | Periodic | 8.42 | 8.38 | 4.46 | 8.96 | 8.00 | +0.99% | +0.083 [+0.000, +0.187] |
    | Staggered | 8.50 | 8.38 | 4.46 | 9.08 | 7.92 | +0.89% | +0.073 [-0.062, +0.230] |
    | All low | 8.25 | 8.25 | 4.04 | 8.92 | 7.83 | +0.00% | +0.000 [-0.062, +0.104] |
    | All high | 8.25 | 8.29 | 3.96 | 8.75 | 7.96 | -0.53% | -0.042 [-0.145, +0.042] |

    Both banks repeat one shuffled report or rotate 60. Each
    call position receives the same multiset across rounds.
    Only the 199/200 bank also fixes run histograms and state
    counts across reports. Periodic and staggered streams
    preserve those counts. Uniform inputs expose class-specific
    costs but change the run structure.

    | Input | First 60 | Last 60 |
    | --- | ---: | ---: |
    | Repeat 2 | +0.00% | +1.16% |
    | Rotate 2 | +0.72% | -0.26% |
    | Repeat 9 | +0.76% | -0.90% |
    | Rotate 9 | +0.31% | +0.81% |
    | Periodic | +0.50% | +1.51% |
    | Staggered | +0.48% | +1.44% |
    | All low | -0.13% | +0.00% |
    | All high | +0.00% | -0.92% |

    **Decision.** Neither rotation reached the required 5%
    saving in either schedule. Pooled 95% intervals for savings
    were [−1.05%, +1.17%] and [−0.32%, +1.56%]. All four
    primary comparisons changed sign with relative host order.
    Running Current first gave +0.94% and +1.87% on rotation.
    Running Registers first gave −0.94% and −0.77%. This split
    is descriptive. It does not identify a cause. Both repeats,
    periodic and staggered met the 3% slowdown limit.

    **Linked ARM64.** Include both backward paths and the
    budget comparison. Current spans offsets `0x37f0..0x38d8`
    and Registers `0x3800..0x38d8` (end exclusive), with 58
    and 54 static instructions. Neither spills to the stack.
    Current loads the flag at `0x3844` or `0x3898` and accesses
    the tally at `0x3868` and `0x387c` on opening. Registers
    loads both at `0x3788`, tests the flag in `w10`, increments
    the count from `w11` and writes the pair back at `0x390c`,
    `0x3de0` or `0x3e34`. No frame access remains in the
    recurring region. It still loads a byte and checks the
    scheduler error. The machine code retains the class branch
    (`b.lo` at `0x383c`), state branches and three checked
    additions. C and Go use `b.lo` at `0x6e4` and `0xa65fc`.
    Tokio uses `b.ls` at `0x64c0`.

    Following a valid byte from the length test through the
    budget branch gives 26 → 24 instructions on a low byte
    while inactive, 27 → 29 on a high byte while active,
    38 → 35 on opening and 29 → 28 on closing. The high path
    gained register moves and arithmetic despite losing frame
    traffic. These path lengths do not measure cycles, branch
    misses or the cost of a load in isolation.

    **Compiler boundary.** At a single eligible header, union
    writes on paths returning to it. Exclude every pinned word,
    including aliases on side exits. Keep the existing set
    when more than eight words would be live or a second
    header exists. The original words remain in the union.
    `ad_init` zeroes the root and `ad_spawn` copies all parent
    locals into fresh and reused slots. These facts justify
    a load even if the write is skipped. A different slot
    initialization contract reopens this proof.

    The monitor adds slots 2 and 3 to 4, 5, 8, 9 and 10. Undoing
    just their declarations, loads, substitutions and stores
    recovers byte-identical C in both modes, including dispatch,
    trace and checkpoint bounds. Publish both before short
    budgets, before refill and at the shared flush. Test 100
    mask combinations including bit 63 and pins on side exits.
    The original, relocated and eight-word cases change objects
    without ABI drift. Nine words and nested headers recover
    identical objects in both modes.

    **Observable behavior.** ASan and UBSan checks cover
    466,944 states and restorations per mode, 27,784,373 traced
    turns and 28,016,640 identical bytes of ordinary and
    profiled results. All 16 entry or writeback mutations
    failed. Dropping the flag at incident overflow preserved
    the error, PC 76 and all 16 steps on the witness. The
    correct frame still has the maximum tally, active flag 1,
    high count 3 and low count 0. Move that failing lane through
    all four positions of a wrapped FIFO. The real `ad_quanta`
    restores the entire run and publishes no speculative
    profile charges in either build or mode.

    All 924 reports matched the reference over 4,815,720
    FIFO turns and preserved every profile field. The unfair
    queue mutant failed. All 249,856 byte charges matched
    the original single-step paths. The original 285 races
    have a second loop and exercise fallback. A straight-line
    delay keeps the scan eligible. All 440 additional races
    matched the one-turn reference over 3,421,527 turns.
    The targeted child committed the promoted update before
    cancellation in 72 cases and before typed failure in four.
    Count only writes in committed traces, excluding retries.
    Another 292 cases per image checked status, error
    details, order and cleanup, including delayed feeds.

    Both candidate objects import only the stack guard.
    Injecting `malloc` into the loop entry fails the
    compiler proof before publication in both modes. The
    no-allocation claim covers the checked Adamas export and
    scheduler, excluding the harness, OS and peer runtimes.

    **Collection.** Check 15 receive calibrations before and
    after timing. Balance five host positions and ordered
    adjacency within each schedule. Keep eight warmups and
    60 measured calls in every cell, for 288,000 timed reports,
    38,400 warmups and 1,305,600 receive charges. Build
    activity rejected 117 attempts, 116 before measurements
    and one during collection. A 253.90 s gap followed round
    107. Rotate 9 saved 0.33% before it and 8.51% in the last
    13 rounds. Retain both segments. No timing cut was applied.
    Check outputs, drained sockets and receipt hashes. Resample
    whole rounds 4,000 times per estimate. The independent
    reduction uses the earlier generator and a separate outcome
    oracle. The `region-branch-registers.zip` packet retains raw
    attempts, captures, linked code and replay checks. Refresh
    on compiler, target, binary, workload or protocol changes.

    **Next discriminator.** Run the same binary in both
    Adamas positions under the same crossover. Measure the
    order effect and the spread of paired differences before
    interpreting another sub-percent change.

<a id="region-aa"></a>

66. **Calibrate the monitor with two identical executables.**
    Pause SIMD. The [language review](ADAMAS_PRODUCT_REVIEW.md)
    proposes checking whether applications can use the existing
    guarantees together before tuning this loop further.

    On the same M2 Max, macOS 26.7.3, keep the Step 65 inputs,
    C, Go and Rust/Tokio hosts, screen and crossover. Use two
    separate copies of Current with identical bytes, checked before
    and after timing. The source tree under `src/` at `89e965dd`
    matches `169f0aa3`. All 120 rounds passed the sampled build
    screen. Retain 288,000 measured and 38,400 warmup reports.
    Each report reads four preloaded 256-byte streams. Exclude
    socket creation, preloading, host startup and printing.
    C uses a dedicated loop. The scheduler contracts differ.

    Pooled call medians in µs. The last column estimates the median
    paired percentage saved by A2 over A1 using round medians,
    with a 95% interval from 4,000 whole-round bootstrap draws.

    | Input | A1 | A2 | C | Go | Tokio | Saved % [95% CI] |
    | --- | ---: | ---: | ---: | ---: | ---: | ---: |
    | Repeat 2 | 8.917 | 8.958 | 5.000 | 9.584 | 8.458 | -0.62 [-3.49, +1.26] |
    | Rotate 2 | 12.125 | 11.958 | 4.917 | 10.709 | 9.791 | +0.95 [-1.45, +1.88] |
    | Repeat 9 | 9.083 | 8.875 | 4.916 | 9.459 | 8.666 | +0.61 [-1.00, +2.80] |
    | Rotate 9 | 13.834 | 13.709 | 5.708 | 11.959 | 10.959 | +0.88 [-0.71, +2.12] |
    | Periodic | 9.041 | 9.042 | 4.917 | 9.292 | 8.584 | -1.33 [-2.41, +0.79] |
    | Staggered | 9.041 | 8.917 | 4.959 | 9.375 | 8.500 | +0.98 [-1.27, +2.38] |
    | Low | 8.708 | 8.750 | 4.541 | 9.250 | 8.417 | +0.11 [-1.11, +1.42] |
    | High | 8.792 | 8.834 | 4.458 | 9.167 | 8.542 | -0.12 [-1.59, +2.08] |

    All eight pooled intervals contain zero. At Repeat 2, A1 first
    vs A2 first gave −2.63% vs +1.09%. Rotate 2 gave +0.95% vs
    +0.89%. Rotate 9 gave +1.54% vs +0.79%, with pooled p99 of
    27.042 vs 18.875 µs. The Step 65 order reversal did not repeat
    consistently. Neither a correction factor nor a universal noise
    bound follows from this window. The earlier +0.64% is unresolved.

    The linked ARM64 excerpts of `ad_span` match. All four
    implementations branch on validity and class. Static instructions
    alone cannot explain the elapsed gap. No runtime change or new
    cancellation proof was needed for the identical binaries.

    The external `region-aa.zip` holds raw data, pins, assembly,
    order diagnostics, both reductions and the separate framing
    probes. Run `sh replay.sh` after extraction for offline checks.
    The legacy label `registers` means A2 throughout this capture.
    SHA-256 `ca62ecdc7e1ca52ef2d5a2eb3330e2312a65920532a43f778e1b4842049a0dbd`.
    Refresh on source, target, toolchain, workload or protocol change.

<a id="typed-worker-values"></a>

67. **Typed task results and bounded block reads.** The
    [product review](ADAMAS_PRODUCT_REVIEW.md) found two obstacles to a
    framed reader. A worker could only return Int32. Three high samples
    or a malformed byte after a one-sample report changed the first
    answer because a block read could consume the next record.

    [Named workers](ADAMAS_SCHEDULER_SDD.md#typed-worker-results) now
    return self-contained scheduler values. An inferred handle preserves
    both types through joins, continuations, races, ordered settlement,
    completion cursors and listeners. A finished task reuses idle message
    storage for a multiword value or failure. Tagged rows clear unused
    words. Timed joins snapshot a typed fallback in the destination.
    The existing FIFO and cancellation paths still control resumption.
    Waking a joiner alone never observes a failure. The
    [dirty-frame checks](../spec/native/fixtures/hosted_scheduler/scope_state.c)
    exercise this distinction, both cancellation tags and adjacent words.

    [Block reads](ADAMAS_SCHEDULER_SDD.md#reading-a-block) accept
    `await feed.read_into(buffer, limit)`. The Int32 limit is evaluated
    once and retained across retries. Values outside `1..capacity`
    report INVALID before the block read consumes input. Omitting the
    limit requests the full capacity. Only the latest prefix is readable.
    The [reader](../spec/native/fixtures/hosted_scheduler/framed_regions.adm)
    consumes a two-byte length and returns a typed report or error for
    each of four streams. The [client](../spec/native/fixtures/hosted_scheduler/framed_regions.c)
    issues two calls on the same streams. The first reports four clean
    regions. The second finds a threshold crossing over a 256-byte
    boundary, an invalid byte, a recovered incident and a premature EOF.
    Replay also splits the header and checks the exact consumption mask.

    On Darwin arm64, `crystal spec spec/native/adamas_scheduler*spec.cr`
    with the test toolchain manifest covered 653 examples across 39 files
    in four partitions. Debug and release native and replay clients
    checked the protected exports with a heap observer. The
    [Linux suite](../spec/native/adamas_scheduler_linux_spec.cr)
    cross-compiled the same reader and checked ELF objects for x86-64
    and AArch64 in both modes. It also rejected injected allocations
    in the new result helpers. LLVM 22 initially put a stack guard outside
    the AArch64 verifier's local window. Disabling tail calls in
    `ad_copy_success` on that protected target restored the proof without
    relaxing the verifier. Linux execution remains untested here.
    Recheck when lowering, runtime, proof, target or toolchain changes.

    The C result and anonymous worker remain Int32. Handles with other
    success types have no explicit parameter or channel spelling yet.
    The 64-word frame, by-value layout checks and 65,536-byte run bound
    remain in force. No task, channel, descriptor or local read buffer may
    escape inside a result. Check explicit handle types and multi-unit
    decoding separately before widening this contract.

<a id="borrowed-byte-slices"></a>

68. **Borrowed byte slices and direct helper calls.** A separately named
    decoder can now read the initialized part of a task-local input
    buffer. [Slice(UInt8)](ADAMAS_SCHEDULER_SDD.md#borrowed-byte-slices)
    has two frame words, a buffer-relative offset and a byte count.
    Passing the view through nested synchronous calls copies only these
    words. Each index resolves the owner's current pool location. Pool
    compaction itself can still move bytes. The checked access stays
    outside the whole-buffer loop optimization, whose bound would not
    establish that an index lies inside a narrower view.

    The [loan analysis](../src/adamas_v2/native/scheduler/loan_liveness.cr)
    keeps a named borrow through its last use, including uses after
    shadowing. A temporary protects the remaining call arguments or
    index operands. Replacement reads and writes conflict with live
    views. Task or continuation capture, message transfer, result
    escape and aggregate storage are rejected. Uncalled
    helpers are checked too. Direct helpers have ordinary FIFO turns on
    their caller's task. They cannot start work, suspend explicitly or
    declare typed failures. The 64-word frame and 65,536-byte run bound
    remain unchanged. At most 256 static helper expansions are admitted.
    [Step 70](#borrowed-slices-across-modules) extends these checks to
    several files compiled in one capture. [Step 71](#exported-value-types-and-errors)
    admits typed failures in synchronous value-module helpers. A separately
    compiled decoder would need lifetime and effect evidence at the
    unit boundary.

    The [decoder](../spec/native/fixtures/hosted_scheduler/slice_reports.adm)
    reads two fields from one prefix, returns a tuple and lets its worker
    report truncated input or a bad byte. Both handled and ignored errors
    have executable checks. The [relocation test](../spec/native/fixtures/hosted_scheduler/slice_move.adm)
    parks a younger borrower, then finishes or cancels the older owner.
    A second case cancels the borrower while its helper loops. Replay
    checks alternating FIFO turns with the parent. Allowing that same
    loop to finish exposes the deliberately invalid index at its end.
    The [dirty-state test](../spec/native/fixtures/hosted_scheduler/scope_state.c)
    makes the old address and the live byte disagree. The
    [range tests](../spec/native/fixtures/hosted_scheduler/slice_reader.c)
    cover empty ranges, EOF, parent bounds and extreme Int32 operands.

    On Darwin arm64, `crystal spec spec/native/adamas_scheduler*spec.cr`
    with the test toolchain manifest covered 694 examples in 42 files
    across four partitions. Debug and release clients ran native and
    scripted replay under the heap observer. The dirty-state probe also
    passed AddressSanitizer and UndefinedBehaviorSanitizer.

    The [Linux checks](../spec/native/adamas_scheduler_linux_spec.cr)
    found two transfers of two words each for nested calls over a
    4096-byte buffer in generated C and pre-optimization IR. Injecting
    `malloc` into either `ad_slice_make` or `ad_slice_get` stopped
    publication. The decoder passed ELF verification on x86-64 and
    AArch64 in debug and release, both native and replay. Linux execution
    remains untested here. In x86-64 release replay, LLVM 22 originally
    checked the stack guard before an ordinary call to `ad_slice_make`
    with stacked arguments. Preventing tail calls to this helper on that
    protected target moved the guard check after the call. The ELF
    verifier is unchanged.

    Recheck lifetime, FIFO, cancellation, error observation and allocation
    when lowering, runtime, proof, target or toolchain changes. Withdraw
    the affected surface if a reference escapes or a proof fails.

A task starts at `spawn` or a direct async call. Waiting immediately
after each launch serializes the workflow. Starting all requests before
collecting their results lets their I/O overlap. A continuation can start
from a single completion. A cursor lets one consumer act on each result
while its siblings keep running. The scheduler uses one cooperative
thread. The regional example simulates requests without contacting AWS.

[Blood's scoped tasks](https://github.com/anomalyco/blood/blob/10acb26197433c0ee026513ee20d3ae390881d56/docs/guide/concurrency.md#scoped-tasks)
and [nested races](https://github.com/anomalyco/blood/blob/10acb26197433c0ee026513ee20d3ae390881d56/examples/easyracer/src/scenario11.blood)
supply comparison cases. Each stage needs its own Adamas witnesses.
Recheck after changes to task lowering, ownership, runtime, target or
toolchain. Windows remains paused.

### Typed event handling

1. **One channel.** At `6290342b` the parser accepted the blocks and
   the scheduler rejected `listen` as an unverified expression. A
   [listener](ADAMAS_SCHEDULER_SDD.md#listening-to-channel-events) now
   uses the existing receive queue and task frame. Write
   `listen events do ... end` and give every handler its own block,
   e.g. `on Scan::Page do |region, count| ... end`. Cover the entire
   enum or handle the complete value with `on message do |event|`.
   The optional `on idle_ms(3) do ... end` measures each wait for input.
   A closed channel drains its buffer and exits without a timeout event.
   The [tests](../spec/native/adamas_scheduler_listen_spec.cr) check
   expiry ties, cancellation, nested exits, a payload retained through
   `await` and the 64-word frame boundary. The
   [two-producer example](../spec/native/fixtures/hosted_scheduler/listening.adm)
   delivers five events in order. Replay runs four idle handlers in
   14 virtual milliseconds. The [heap client](../spec/native/fixtures/hosted_scheduler/listening.c)
   observed no allocations or releases through the measured APIs in
   native and replay builds. All 41 Linux clients passed under QEMU on
   x86-64 and AArch64 in debug and release. Darwin arm64 used a local
   manifest with only the installed linker's digest changed. The twelve
   listener objects across the three targets have no undefined calls.
   AArch64 imports only stack guard data. Recheck the
   [whole-run proof](ADAMAS_SCHEDULER_CHANNELS_SDD.md#reproduction)
   after changes to lowering, waiter state, clocks or toolchains.
2. **Multiple sources.** At `60a38d51` the scheduler required one
   channel. A [mixed listener](ADAMAS_SCHEDULER_SDD.md#listening-to-multiple-sources)
   now accepts one to eight explicit `on ... do ... end` handlers
   for typed channels, child tasks, completion cursors, timers and I/O
   readiness. Each turn delivers one event. Selection rotates past the
   last non-idle winner. `idle_ms` preserves that position and `every_ms`
   coalesces missed ticks without shifting phase. Losing sources retain
   their messages, cursor positions, unread bytes and unobserved errors.
   The [source tests](../spec/native/adamas_scheduler_multiplex_sources_spec.cr)
   check delivery and retirement. The [replay tests](../spec/native/adamas_scheduler_multiplex_spec.cr)
   cover 1,000 arrival schedules and 126 simultaneous I/O watches.
   The [mixed example](../spec/native/fixtures/hosted_scheduler/multiplex.adm)
   shares the existing 64-word task frame and the 65,536-byte scheduler
   state bound. The [heap client](../spec/native/fixtures/hosted_scheduler/multiplex.c)
   measured zero allocations and releases through the observed APIs in
   native and replay calls. All 42 clients passed under QEMU on Linux
   x86-64 and AArch64 in debug and release. Darwin arm64 used the local
   linker digest as above. Across the three targets none of the twelve
   mixed listener objects imports a function. The [Linux IR tests](../spec/native/adamas_scheduler_linux_ir_spec.cr)
   reject an undeclared watch. The [publication tests](../spec/native/adamas_scheduler_linux_spec.cr)
   inject `malloc` in five additional wait, dispatch and poll helpers.
   Recheck the [whole-run proof](ADAMAS_SCHEDULER_CHANNELS_SDD.md#reproduction)
   after changes to arbitration, frame layout, host effects or toolchains.
3. **Composition.** The [regional collector](../spec/native/fixtures/hosted_scheduler/regions.adm)
   combines a typed progress channel, three async requests and a
   completion cursor. A handler awaits another child that talks to an
   explicit producer. In [replay](ADAMAS_SCHEDULER_SDD.md#collecting-regions-as-they-finish)
   East finishes at 1 ms, South fails during enrichment and North
   finishes at 8 ms. The [client](../spec/native/fixtures/hosted_scheduler/regions.c)
   observed no allocation or release through the measured APIs. All 43
   clients passed under QEMU on Linux x86-64 and AArch64 in both modes.
   The [handler tests](../spec/native/adamas_scheduler_async_composition_spec.cr)
   cancel a suspended listener and its reader, then exercise 80 native
   per-event scopes. Replay completes 40 events and stops at its separate
   1,024-step trace bound on 80. The [publication tests](../spec/native/adamas_scheduler_linux_spec.cr)
   refuse injected allocations in launch and four scope helpers.
   Recheck the [whole-run proof](ADAMAS_SCHEDULER_CHANNELS_SDD.md#reproduction)
   after changes to syntax ownership, scheduling, effects or toolchains.

## Next documentation references

The opt-in `.adm` profile and proposed disk-backed reuse are in the
[Adamas Language Evolution Frontier SDD](ADAMAS_LANGUAGE_EVOLUTION_SDD.md).
The [lessons from other languages](ADAMAS_LANGUAGE_EVOLUTION_SDD.md#lessons-from-other-languages)
give concrete failure cases for the proposed contracts.
The [local generic inference SDD](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md)
defines the language and solver proposal. The
[implementation plan](ADAMAS_LANGUAGE_EVOLUTION_IMPLEMENTATION_PLAN.md)
lists ordered gates and scoped rollback for the design slices. The `.adm`
result annotation guard, G3 invariant HIR matching,
[G4a scalar composition](#rigid-scalar-generic-calls),
[G4b contextual literals](#contextual-generic-literals),
[G4c contextual callbacks](#contextual-generic-callbacks),
[G4d named constraints](#named-generic-constraints),
[G5 private inference](#private-generic-signatures),
[G6a static arrays](#static-array-specializations),
[G6b generic value exports](#exported-generic-value-structs),
[G6c move-only structs](#move-only-generic-structs),
[G6d field moves](#multiple-owners-and-field-moves),
[G6e inferred loan ends](#inferred-loan-ends),
[G6f conditional moves](#conditional-moves-at-branch-joins),
[G6g ownership across loops and scopes](#ownership-across-loops-and-scopes),
[G6h field reinitialization](#reinitializing-a-moved-field),
[G6i subtree reinitialization](#reinitializing-an-owning-subtree),
[G6j local reinitialization](#reinitializing-a-local-owning-structure),
[G6k restoration after conditional moves](#restoring-a-structure-after-conditional-moves),
[G6l nested restoration](#restoring-a-nested-field-after-conditional-moves),
[G6m last uses in nested loops](#last-uses-in-nested-loops),
[G6n loans under shadowing](#loans-under-shadowing),
[G6o last uses across task scope exits](#last-uses-across-task-scope-exits),
[G6p reachable loan uses](#reachable-loan-uses),
[G6q known local values in loan analysis](#known-local-values-in-loan-analysis),
[G6r branch facts in loan analysis](#branch-facts-in-loan-analysis),
[G6s relations between locals](#relations-between-locals) and
[G6t stored Boolean origins](#stored-boolean-origins)
are implemented within their stated profiles.

Detailed parser, source-revision, project-snapshot, and LSP lifecycle boundary: [Frontend and Project Snapshot SDD](FRONTEND_SDD.md) (PROPOSED; no capability admitted).

The original bounded local source-capture and parse session is VERIFIED at its recorded precommit source state and local-require profile; see the [Product Compile Session SDD](COMPILE_SESSION_SDD.md), [implementation plan](COMPILE_SESSION_IMPLEMENTATION_PLAN.md), and [historical source-capture packet](../.landmark/evidence/compile-session-source-capture.json). Slice A's separate once-only back-edge behavior is VERIFIED only for the measured four-unit/six-edge capture and nominal replay, with final focused/full/format receipts indexed in the [compatibility packet](../.landmark/evidence/project-require-once-compatibility.json). This does not admit a product CLI, project-wide semantic resolution, candidate runtime order, multi-unit native execution, full Crystal compatibility, or an S1 capability.

Self-hosting stage definitions, pinned manifests, per-generation falsifiers, and claim limits: [Self-Hosting Bootstrap SDD](BOOTSTRAP_SDD.md) (PROPOSED; no bootstrap stage admitted).

Detailed semantic identity, name/call resolution, demand solving, inference, macro event ordering, and semantic publication boundary: [Semantic Kernel SDD](SEMANTIC_SDD.md) (PROPOSED; no capability admitted).

Detailed target-dependent layout, context-specific storage and call ABI facts, representation-profile dependency, and backend handoff: [Layout and ABI Facts SDD](LAYOUT_ABI_SDD.md) (PROPOSED; no capability admitted).

Detailed effect/escape/ownership facts, independent placement/reclamation/tracing axes, and hybrid-memory compatibility falsifiers: [Effects, Escape, and Hybrid Memory SDD](MEMORY_SDD.md) (PROPOSED; no capability admitted).

Execution plan and scoped outcome for the target-independent revision/span/owner foundation: [First Slice Plan](FIRST_SLICE_PLAN.md) (executed at the packet's bounded scope; later gates remain proposed).

Plan and falsifiers for the bounded expression parser: [Parser Slice Plan](PARSER_SLICE_PLAN.md) (executed at the packet's bounded scope; full grammar remains unadmitted).

Plan and evidence for the bounded native scalar executable slice: [First Native Scalar Slice Plan](NATIVE_SLICE_PLAN.md) (executed on its manifested arm64 macOS profile; full compiler compatibility remains unadmitted).

Plan and evidence for Bool, comparison, branch, loop, signed arithmetic, and comparison-chain lowering: [Scalar Control-Flow Plan](SCALAR_CONTROL_PLAN.md) (increments 1, 2, and bounded increment 3 admitted only at their packet scopes; full compatibility remains unadmitted).

Verified bounded receiver-spine comparison-chain semantics and native implementation: [Comparison Normalization SDD](COMPARISON_NORMALIZATION_SDD.md), [Comparison Normalization Plan](COMPARISON_NORMALIZATION_PLAN.md), and [evidence packet](../.landmark/evidence/comparison-normalization.json) (primitive Int32/Bool subset on the manifested profile; mixed Bool/Int32 remains Unsupported).

Verified bounded top-level typed-function parser/native slice: [Scalar Functions SDD](SCALAR_FUNCTIONS_SDD.md), [plan](SCALAR_FUNCTIONS_PLAN.md), and [evidence packet](../.landmark/evidence/scalar-functions.json) (explicit Int32/Bool signatures and direct parenthesized calls on the manifested profile; no public ABI or full-language claim).

Crystal-specific optimization and pass-pipeline contract, with separate compile-time, LLVM-work, and generated-runtime hypotheses: [Optimization and Pass Pipeline SDD](OPTIMIZATION_SDD.md) (PROPOSED; no optimization capability admitted).

The source foundation and bounded parser/native slices, ClassVariable syntax increments, decimal `_u64`, receiver-method syntax, no-parentheses signature correction, logical-And syntax, and call-attached block syntax are admitted only at their evidence-packet scopes. These scopes do not admit full Crystal compatibility, general semantics, LSP, or bootstrap. The ClassVariable OpAssign packet records its own earlier 208-example suite and seven exact SourceSpan comparisons; it is not the current whole-source classifier. The current logical-And result and its bounded checks are recorded in [its packet](../.landmark/evidence/logical-and-syntax.json); the current bounded block result is recorded in [its packet](../.landmark/evidence/call-attached-block-syntax.json). Preserve the pinned reference and report Crystal coverage and Adamas self-hosting separately. Broader grammar, semantic/runtime closure and bootstrap remain open. Do not create a dated diary or a parallel process ledger.
