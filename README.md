# adamas_v2

Adamas v2 is an experimental systems language with Crystal-inspired syntax.
The compiler is written in Crystal today. The [language design](docs/ADAMAS_LANGUAGE_DESIGN_SDD.md)
sets out the independent `.adm` language, a bounded Crystal 1.21.1 input
profile and the path to a compiler written in Adamas. See [FEATURES.md](FEATURES.md)
for the current frontend, semantic and native execution limits. No self-hosted
compiler stage has been established.

## Installation

Use Crystal 1.21.1 and install the project's Shards dependencies with `shards install`.

## Usage

This is a compiler development project, not a general-purpose Crystal compiler. Check [FEATURES.md](FEATURES.md) before relying on a syntax or runtime capability; behavior outside the recorded slices remains unsupported or unverified.

### Local Adamas modules

With `--experimental-adamas`, use `import "./digits"` to call typed
`export def` functions from `digits.adm`. Ordinary `def` helpers stay
private to the file. The [two-file example](spec/native/fixtures/adamas_modules/main.adm)
exports one C entry whose `no alloc` check follows calls into both files.
See [how to build it and what is supported](docs/FRONTIER_SDD.md#multi-file-adamas-modules).

A scheduled [reader](spec/native/fixtures/hosted_scheduler/module_scanner/main.adm)
can pass `buffer.slice(0, count)` to a synchronous
[scanner](spec/native/fixtures/hosted_scheduler/module_scanner/scanner.adm)
in another file. The call transfers an offset and a length. The input
stays in the reader's task. See the [borrow rules](docs/FRONTIER_SDD.md#borrowed-slices-across-modules).

The [three-file decoder](spec/native/fixtures/hosted_scheduler/module_reports/main.adm)
imports a [helper](spec/native/fixtures/hosted_scheduler/module_reports/decoder.adm)
and its [value types](spec/native/fixtures/hosted_scheduler/module_reports/types.adm).
The worker uses `try decode_pair(...)` to return a `Report` or propagate a
`PacketError`. See the [export and no-alloc checks](docs/FRONTIER_SDD.md#exported-value-types-and-errors).

The [four-file version](spec/native/fixtures/hosted_scheduler/module_async/main.adm)
moves the [worker](spec/native/fixtures/hosted_scheduler/module_async/worker.adm)
behind `export async def`. Inside `scope`, calling `packets(feed)` transfers
the descriptor and starts one task. Use `match await` to handle its result.
See [worker imports and ownership](docs/FRONTIER_SDD.md#exported-async-workers).

The [four-stream reader](spec/native/fixtures/hosted_scheduler/exact_regions.adm)
uses `try await feed.read_exactly_into(buffer, n)` for the header and
payload. A short frame or a connection reset becomes one typed error in
`Task.all_settled`. The other streams can finish. See
[exact input](docs/ADAMAS_SCHEDULER_SDD.md#reading-exactly-n-bytes) and
[scripted I/O faults](docs/ADAMAS_SCHEDULER_SDD.md#repeatable-schedules).

When a frame needs a runtime-sized allocation, use
`bytes = try await feed.read_exactly(n)` or `match await feed.read(limit)`
in a hosted macOS ARM64 program. The [owned buffer](docs/ADAMAS_SCHEDULER_SDD.md#owning-a-byte-buffer)
supports the same checked slices. [Move it into a worker](spec/native/fixtures/hosted_scheduler/owned_transfer.adm)
with `bytes.move` or let the block release it. Keep the `_into` forms
with fixed storage for `no alloc` and replay.

The [stream writer](spec/native/fixtures/hosted_scheduler/write_all.adm)
sends a borrowed byte range with `match await sink.write_all(view)`.
A short write resumes from the remaining suffix. On failure,
`WriteError::Failed(code, sent)` tells the caller how much of this
view was accepted. See [output and cancellation](docs/ADAMAS_SCHEDULER_SDD.md#writing-a-complete-view).

The [big-endian decoder](spec/native/fixtures/hosted_scheduler/shared_decoder/decoder.adm)
accepts the same read-only `Bytes` view from a
[C caller](spec/native/fixtures/hosted_scheduler/shared_decoder/from_c.adm)
or an [async read](spec/native/fixtures/hosted_scheduler/shared_decoder/from_stream.adm).
It returns a word, flags a negative offset or reports the caller's
chosen error for a short field. See [borrowed input and lifetime](docs/ADAMAS_SCHEDULER_SDD.md#decoding-a-c-borrow-or-a-stream).

In the [three-file arithmetic example](spec/native/fixtures/hosted_scheduler/module_await/main.adm),
both imports have a private `leaf`. The compiler follows each declaration
to its own file and removes all five immediate launches. In the
[struct example](spec/native/fixtures/hosted_scheduler/module_record_await/main.adm),
two imported workers return three-word records. The compiler keeps
the sibling task and both error observations. See
[when imported awaits can be elided](docs/FRONTIER_SDD.md#awaiting-struct-results-across-modules).

For a caller without an OS, the [freestanding ELF profile](docs/FRONTIER_SDD.md#freestanding-elf-exports)
builds a checked `no alloc` export and C header for AArch64 or x86-64.
The caller supplies the stack, startup code and final link.

On Apple Silicon, run `tools/native/test_arm64_guest.sh` to build and
boot the [minimal ARM64 kernel](docs/FRONTIER_SDD.md#arm64-guest-kernel).
It checks the linked ELF against the proved Adamas code and exercises
two tasks, a channel and typed errors through Hypervisor.framework.
Four additional VMs trigger [synchronous exceptions](docs/FRONTIER_SDD.md#arm64-synchronous-exceptions)
and check the Adamas fault classification against hardware registers.
Each fault ends its VM. Five more VMs each issue two EL1
[supervisor calls](docs/FRONTIER_SDD.md#arm64-supervisor-calls-and-return)
and check both returns through `eret`, including the registers, flags and
stacks. Use `--verify-only` to check the image without starting a VM.

### Explain a scheduled program

Build the CLI with Crystal 1.21.1. The following example uses the
[record workers](spec/native/fixtures/hosted_scheduler/module_record_await/main.adm)
and the pinned Darwin ARM64 manifest from the
[local build setup](docs/FRONTIER_SDD.md#multi-file-adamas-modules).

```sh
crystal build bin/adamas-v2.cr -o adamas
export ADAMAS_TOOLCHAIN_MANIFEST="$ADAMAS_TEST_TOOLCHAIN_MANIFEST"
project=spec/native/fixtures/hosted_scheduler/module_record_await
./adamas explain main.adm --project-root "$project" --mode release
./adamas explain main.adm --project-root "$project" --mode release --scheduler-replay --json
```

Look for `await worker` at `main.adm:13:11`. In the native build the
parent runs the child in its own frame. The four `await side` sites keep
their task handle. Replay keeps all six waits. The report also shows the
target's fixed scheduler storage, the largest frame assigned by the
compiler and the checks behind `no alloc`. It compiles privately and
never runs your program. See the [report fields and cross-target example](docs/FRONTIER_SDD.md#explaining-scheduled-programs).

To [compare builds](docs/FRONTIER_SDD.md#comparing-scheduled-builds),
select a scheduler variant for one program or supply two versions
under the project root.

```sh
./adamas explain --diff main.adm --project-root "$project" --mode release --scheduler-replay
./adamas explain --diff before/main.adm after/main.adm --json
```

In the first example, replay retains two calls that native scheduling
elides. The four handle waits stay unchanged. Read memory deltas as
after minus before. A failed build returns its diagnostic and side
without a partial comparison.

### Check scheduler budgets in CI

Use the same project and manifest as above. This command requires the
whole scheduled invocation to prove `no alloc`, at least two fully elided
await sites and a fixed scheduler layout of at most 1,384 bytes on Darwin ARM64.

```sh
./adamas explain --check main.adm --project-root "$project" --mode release \
  --max-run-bytes 1384 --max-frame-words 22 --min-elided-awaits 2 --require-no-alloc
```

With two versions, the command automatically checks that previously
elided calls stay optimized and a proved `no alloc` contract survives.
Add absolute limits to constrain the candidate.

```sh
./adamas explain --check before/main.adm after/main.adm --max-run-bytes 65536 --json
```

Exit 0 passes, 3 reports every violated rule, 1 indicates a build or
baseline refusal and 2 means invalid arguments. Use `--require-no-alloc` to insist
on proof even when the baseline never requested it. See the
[CI rules and JSON fields](docs/FRONTIER_SDD.md#checking-scheduled-builds-in-ci)
for copy counts, ambiguous edits and the scope of memory measurements.

For a scheduled program that owns buffers, cap their combined live
capacity and the sum of that capacity with `ad_run`. This Darwin ARM64
[example](spec/native/fixtures/hosted_scheduler/heap_peak.adm) moves a
37-byte buffer to a child and acquires 19 more bytes while the child
waits. A later seven-byte allocation reuses the budget.

```sh
./adamas explain --check heap_peak.adm --project-root spec/native/fixtures/hosted_scheduler \
  --mode release --max-heap-bytes 56 --max-total-bytes 65536 --json
```

A limit of 55 fails. An unknown peak fails either requested rule with
`HeapPeakUnknown`. [These bounds](docs/FRONTIER_SDD.md#live-byte-buffer-budgets)
exclude allocator overhead and other process memory. A zero-byte
estimate alone cannot establish `no alloc`.

### Encode a string or copy bytes

Use `text.encode_into(dst)` for UTF-8 or `data.copy_into(dst)` for an
initialized byte array or tuple. Both replace the readable prefix of
a task-local destination. Match the byte count or propagate
`BufferError::TooSmall(required)` with `try`. A failed replacement
writes no bytes and leaves the readable prefix empty.

```crystal
fun packet() : Int32 no alloc
  dst = StaticArray(UInt8, 4).uninitialized
  match "hé".encode_into(dst)
  when ok(n) then n
  when BufferError::TooSmall(required) then 0 - required
  end
end
```

To obtain a new owner, match `text.encode` or `data.copy` instead.
They return a move-only `ByteBuffer` or an `AllocationError`.
[Compare the two forms](docs/ADAMAS_STDLIB_SDD.md#encoding-text-and-copying-bytes)
with the executable examples below. The first checks the whole
invocation. The second budgets a 9-byte UTF-8 owner and a concurrent
3-byte binary copy on macOS ARM64.

```sh
project=spec/native/fixtures/hosted_scheduler
./adamas explain --check pair_into.adm --project-root "$project" --require-no-alloc --max-heap-bytes 0
./adamas explain --check heap_peak_pairs.adm --project-root "$project" --max-heap-bytes 12 --json
```

### Format a number or string

An `Int32` needs at most 11 bytes, including the sign. The result
of `format_into` is the number of bytes written. A short destination
reports the required size and exposes no readable bytes.

```crystal
fun decimal(n : Int32) : Int32 no alloc
  dst = StaticArray(UInt8, 11).uninitialized
  match format_into(dst, n)
  when ok(written) then written
  when BufferError::TooSmall(required) then 0 - required
  end
end
```

For an independent owner, match `format(n)` on hosted macOS ARM64.
The value `-42` requests three bytes. An allocation failure reports
`AllocationError::OutOfMemory(3)`. Both calls also accept
[finite scheduled floats and UTF-8 strings](docs/ADAMAS_STDLIB_SDD.md#formatting-numbers-and-strings).
Check the fixed-storage example and the peak of a cancelled owner
followed by a smaller request with these commands.

```sh
project=spec/native/fixtures/hosted_scheduler
./adamas explain --check format_into.adm --project-root "$project" --mode release --require-no-alloc --max-heap-bytes 0
./adamas explain --check heap_peak_format_cancel.adm --project-root "$project" --mode release --max-heap-bytes 20
```

### Parse a decimal field

Use `parse_int` for `Int32` or `parse_float` for `Float64`. Both read a
`String` or `Slice(UInt8)` directly. This C entry accepts port numbers
from 1 through 65535. It reserves zero for invalid input.

```crystal
fun port(input : BorrowedBytes) : Int32 no alloc
  match parse_int(input.slice)
  when ok(n)
    if n >= 1 && n <= 65535
      n
    else
      0
    end
  else 0
  end
end
```

Inside a `fails ParseError` helper, use `try parse_float(text)` to
keep the typed error and its byte offset. See the [grammar and byte offsets](docs/ADAMAS_STDLIB_SDD.md#parsing-decimal-numbers)
and the [stream example](spec/native/fixtures/hosted_scheduler/parse_stream.adm).

```sh
project=spec/native/fixtures/hosted_scheduler
./adamas explain --check parse_borrowed.adm --project-root "$project" --mode release --require-no-alloc --max-heap-bytes 0
```

### Read fields and lines in place

This example counts the fields in comma-separated records. It accepts
empty fields and treats every comma as a separator, including commas
inside quotes. Use a CSV parser for quoted or escaped records.

```crystal
fun count_fields(input : BorrowedBytes) : Int32 no alloc
  count = 0
  input.slice.lines.each do |line|
    line.split(44_u8).each do |field|
      count += 1
    end
  end
  count
end
```

The input `"a,,b\r\nc,\n"` has five fields. Each `field` is a
read-only `Slice(UInt8)`. You can call `parse_int(field)` directly.
See the [empty-field and line rules](docs/ADAMAS_STDLIB_SDD.md#iterating-fields-and-lines)
and the [single-read example](spec/native/fixtures/hosted_scheduler/split_stream.adm).

```sh
project=spec/native/fixtures/hosted_scheduler
./adamas explain --check split_stream.adm --project-root "$project" --mode release --require-no-alloc --max-heap-bytes 0
```

### Read records across buffer refills

A single read can end in the middle of a line, even between CR and LF.
In a worker with `fails RecordError`, count complete lines like this.

```crystal
buffer = StaticArray(UInt8, 256).uninitialized
count = 0
try await feed.each_line(buffer) do |line|
  count += 1
end
```

The block gets a read-only byte view. A final unterminated line counts
once. Payloads over 256 bytes return a typed `RecordError::TooLong(256)`
in this example. Choose up to 16,384 bytes per buffer within the
[shared pool budget](docs/ADAMAS_SCHEDULER_CHANNELS_SDD.md#transfer-invariant-and-bounds).
For NUL-delimited data use
`try await feed.each_record(buffer, 0_u8) do |record|`.
See the [streaming contract](docs/ADAMAS_STDLIB_SDD.md#streaming-records)
and [complete worker and caller](spec/native/fixtures/hosted_scheduler/record_stream.adm).

```sh
project=spec/native/fixtures/hosted_scheduler
./adamas explain --check record_stream.adm --project-root "$project" --mode release --require-no-alloc --max-heap-bytes 0
```

To skip a header without losing prefetched lines, save the
[position](docs/ADAMAS_STDLIB_SDD.md#resuming-a-stream-after-break).
Pass it once to the next loop on the same descriptor and buffer.

```crystal
pos = try await feed.each_line(buffer) do |header|
  break
end
try await feed.each_line(buffer, pos) do |line|
  count += 1
end
```

### Read quoted CSV fields

A worker with `fails CsvError` can process one validated row at a time.
Escaped quotes decode in place. A line break inside quotes stays in the field.

```crystal
buffer = StaticArray(UInt8, 1024).uninitialized
fields = 0
try await feed.each_csv_row(buffer) do |row|
  row.each do |field|
    fields += 1
  end
end
```

See the [CSV rules and error offsets](docs/ADAMAS_STDLIB_SDD.md#streaming-csv)
and the [complete no-alloc example](spec/native/fixtures/hosted_scheduler/csv_stream.adm).

### Process a record larger than the buffer

Use `each_line_fragment(buffer)` or `each_record_fragment(buffer, 0_u8)`
with `|part, last|`. For CSV the block receives decoded bytes and two
completion flags. This worker counts the rows in a stream even when a
single quoted field spans thousands of reads.

```crystal
async def count_rows(feed : BorrowedInt32) : Int32 fails CsvError no alloc
  buffer = StaticArray(UInt8, 256).uninitialized
  rows = 0
  try await feed.each_csv_fragment(buffer) do |part, field_end, row_end|
    if row_end
      rows += 1
    end
  end
  rows
end
```

A final fragment can be empty. Use the flags to commit results. A later
error can invalidate a partially processed row. To pause inside a field,
bind the loop result and pass it once to the same method. See the
[fragment contract](docs/ADAMAS_STDLIB_SDD.md#record-and-csv-fragments)
and [resume example](spec/native/fixtures/hosted_scheduler/csv_fragments.adm).

```sh
project=spec/native/fixtures/hosted_scheduler
./adamas explain --check long_fragments.adm --project-root "$project" --mode release --require-no-alloc --max-heap-bytes 0
```

### Keep a scheduler baseline in Git

Save a known-good build once, then commit `scheduler.json` with the
project. In CI, run only the last command. It compiles the current
sources once and checks them against the saved decisions and proof.

```sh
project=spec/native/fixtures/hosted_scheduler/module_record_await
./adamas explain --baseline scheduler.json main.adm --project-root "$project" --mode release
./adamas explain --check --baseline scheduler.json main.adm --project-root "$project" \
  --mode release --max-run-bytes 65536 --require-no-alloc --json
```

Use `--diff` in place of `--check` and omit the rules to inspect changes.
Both commands leave the baseline untouched. Saving refuses to overwrite
an existing file. To update it, generate a separate file and review the
changes before replacing the tracked copy. Keep the same target, build
mode, scheduler variant, project-relative source path and entry name.
See [baseline format and diagnostics](docs/FRONTIER_SDD.md#saving-scheduler-baselines).

### Find out why an await still launches a task

`--suggest` shows where the compiler stopped, what to inspect and
which changes could affect concurrency or error handling. A saved
handle, for example, may already be running alongside other work.
Moving its launch to the await could serialize the two operations.

```sh
project=spec/native/fixtures/hosted_scheduler/module_record_await
./adamas explain --suggest main.adm --project-root "$project" --mode release
./adamas explain --suggest main.adm --project-root "$project" --mode release --scheduler-replay --json
```

The second command also compiles the native variant privately. In this
Darwin ARM64 example two calls become private. The [static layout](docs/FRONTIER_SDD.md#static-scheduler-storage)
shrinks from 1,424 bytes in replay to 1,384 in native code.
`comparison.run_bytes_saved` is 40, of which 32 bytes come from the task
array. A successful direct launch in replay copies 92 bytes of locals.
That copy cost is separate from the space reserved for the run.
See [suggestion codes and measurement limits](docs/FRONTIER_SDD.md#suggestions-for-retained-awaits).

### Reduce the peak of live buffers

```sh
project=spec/native/fixtures/hosted_scheduler
./adamas explain --suggest heap_peak_dead_owner.adm --project-root "$project" --mode release
```

In this example the parent has already saved the value it needs from
a 37-byte buffer. Replacing its `yield_now()` with `bytes.release` keeps
the same scheduler turn and frees the buffer before a child requests
19 bytes. The live payload bound falls from 56 to 37 bytes. The compiler
rechecks a private copy and leaves the source unchanged.

With `--json`, see `heap_advice.suggestions` for checked exchanges and
`heap_advice.review_required` for edits that can change scheduling.
The check assumes the same inputs, external events and allocation
outcomes. Freeing memory sooner could make a failing allocation succeed.
Each estimate compares one alternative with the original. Apply one,
then rerun `--suggest` and [check the new budget](docs/FRONTIER_SDD.md#reducing-the-live-buffer-peak).

### Experimental hybrid ownership

On the pinned arm64 macOS target, set `native_instance_runtime.profile_id`
to `bdwgc-8.2.12-hybrid-arc-v1` in a private copy of the toolchain
manifest and pass its path to the CLI with `--toolchain-manifest`. Keep the
oracle layout and all tool and collector pins intact. The tracked manifest
continues to use the scanned GC profile.

For [proved local owners and joined borrows](docs/MEMORY_SDD.md#counted-local-ownership-and-joined-borrows),
`--mode debug` keeps ARC and AtomicARC counts. `--mode release` removes
the counters and their header. Both preserve checked allocation and free
at the last use. If the compiler cannot prove ownership for the whole
program, it retains the collector. Invalid manifests still fail compilation.
Both hybrid profiles allow main to update Int32 fields through aliases
before or after a joined read. Reference fields on the owned heap must
remain immutable.

The separate `bdwgc-8.2.12-hybrid-stack-v1` profile lets release builds
place [closed graphs in main](docs/MEMORY_SDD.md#bounded-main-stack-placement)
on the stack. It permits skipping heap requests and their failure checks
for up to 4096 bytes of aligned object storage. This includes self links and
cycles formed by direct or recursive reference setters. One reader may borrow the
graph while main waits for it to finish. Immutable graphs that exceed the cap
can still qualify for the owned heap. Debug keeps counts where possible.
Graphs that require stack placement, including
cycles, stay on the collector when stack placement is unavailable.
The cap excludes other frame data. Stack exhaustion follows the host OS.

For [method-local graphs](docs/MEMORY_SDD.md#bounded-method-stack-placement),
the same limit covers main plus the largest set of temporary objects that
can exist at once. If a method with temporaries [calls another](spec/native/fixtures/instance-stack-nested-calls/main.cr),
both sets count. Calls can reuse this capacity when only Int32 results leave
the method. The temporary objects can have [other classes](spec/native/fixtures/instance-stack-other-class/main.cr)
than their creator. Links between fresh locals can form cycles, change
conditionally, [join different classes](spec/native/fixtures/instance-stack-linked-classes/main.cr)
and [start in a constructor](spec/native/fixtures/instance-stack-built-graphs/main.cr). A temporary may also borrow a caller object,
[through a constructor or a setter](spec/native/fixtures/instance-stack-borrowed-links/main.cr), and
read a scalar through that link. It cannot publish a temporary address
back to its caller. Main can still call methods that return `self` or
their argument. A [factory](docs/MEMORY_SDD.md#caller-owned-factory-results)
can build a graph directly in main and return a node selected by nested
conditions. Its fields may use
computed Int32 arguments, references to objects already live in main
and a self link. [Setters](spec/native/fixtures/instance-stack-factory-links/main.cr)
can store the same references. The graph can [join several classes](spec/native/fixtures/instance-stack-factory-graphs/main.cr),
but the result has the class of the receiver. The factory can also
[call methods with temporaries](spec/native/fixtures/instance-stack-factory-calls/main.cr).
An Int32 method can [call a factory](spec/native/fixtures/instance-stack-method-factories/main.cr)
too and keeps the graph until it returns. Factories can
[call each other](spec/native/fixtures/instance-stack-nested-factories/main.cr)
without recursion.
Methods can [pass on](spec/native/fixtures/instance-stack-forwarded-arguments/main.cr)
their Int32 parameters to the methods that they call, or
[compute an argument](spec/native/fixtures/instance-stack-computed-arguments/main.cr)
from them. Constructors in methods
[take such arguments](spec/native/fixtures/instance-stack-constructor-arguments/main.cr) too.
Saved getter results keep the original object even if a later argument
replaces the field.
Each invocation reserves separate storage for every fresh node, including
unselected nodes, for as long as main runs. A joined thread may read a
returned object.

## Development

Run the full suite with `python3 scripts/test.py`. On POSIX, the launcher
checks native crash-report cleanup before running the Crystal specs.
On macOS arm64, after the Crystal specs pass, it builds the Adamas CLI with the same
Crystal executable and runs the hosted frame C/C++ control. The control
exercises Adamas debug and release and reports its own result. A failed
step makes the launcher exit with that step's status.

Pass Crystal arguments after `--` to run only Crystal specs. For example,
`python3 scripts/test.py -- spec/frontend/source_closure_candidate_tree_io_spec.cr`
runs one spec file. The launcher prints its commands and requires Crystal
1.21.1. It uses the repository's pinned oracle by default. Select another
executable of the same version with `--crystal PATH`.

Per-run `HOME`, temporary files, and Crystal caches live in a private
directory under `.cache/test-runs` by default. Use `--temp-root DIR` or
`ADAMAS_TEST_ROOT` to choose a different parent.

Native specs select the tracked toolchain manifest by default. For a host-specific
copy, pass `--toolchain-manifest PATH` or set `ADAMAS_TEST_TOOLCHAIN_MANIFEST`
to an absolute path. Preserve the `tools/native/toolchain-manifest.json` and
`tools/oracle/oracle-manifest.json` layout in the private directory so the
native verifier can resolve its pinned oracle. The launcher reports the manifest
path and SHA-256. Native compilation still verifies the chosen manifest's pins.

For the separate arm64 macOS [AddressSanitizer control](docs/MEMORY_SDD.md#ownership-sanitizer-control),
set `ADAMAS_CRYSTAL` to the pinned binary, then run
`python3 -B scripts/check_native_instance_ownership.py`. It honors
`ADAMAS_TEST_TOOLCHAIN_MANIFEST`. It runs every release product in the
script's `CASES` table, checks instrumented copies of their LLVM IR, and
requires detection of each deliberately invalid access. This control runs separately from `scripts/test.py`.

For formatting, use the same pinned Crystal executable shown by the launcher, for example `<pinned-crystal> tool format --check path/to/file.cr`.

Run the Python tests with `python3 -B -m unittest discover -s scripts -p '*_test.py'`.
This includes the native crash-report cleanup test and the launcher tests, which
use a fake Crystal executable to cover version checks, argument forwarding,
exit statuses, and scratch cleanup on success, failure, or interruption.
Set `ADAMAS_TEST_ROOT` to choose the launcher tests' scratch parent. The default
is `.cache/test-launcher-tests`.

Follow the [successive compiler replacements](docs/ADAMAS_LANGUAGE_DESIGN_SDD.md#bootstrap-by-successive-replacement)
and the separate [Crystal bootstrap gates](docs/BOOTSTRAP_SDD.md).
The [Case visibility evidence packet](.landmark/evidence/case-when-visibility-method.json)
records the bounded grammar work.

## Contributing

1. Fork the repository.
2. Create a feature branch (`git checkout -b my-new-feature`).
3. Commit the change with its relevant tests and documentation.
4. Push the branch and open a pull request.

## Contributors

- Sergey Kuznetsov - creator and maintainer
