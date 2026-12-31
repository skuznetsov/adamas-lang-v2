# Adamas standard library design

**P0 review · 2026-12-31.** [Typed exact input](ADAMAS_SCHEDULER_SDD.md#reading-exactly-n-bytes)
and replay faults are implemented for the scheduler. A broken stream can
now fail one worker while the collector keeps the other three results.
The [shared decoder](FRONTIER_SDD.md#one-checked-byte-decoder) now takes
input from a C caller or a scheduled stream.
[Complete writes](ADAMAS_SCHEDULER_SDD.md#writing-a-complete-view)
drain a task's initialized view. [Owned reads](ADAMAS_SCHEDULER_SDD.md#owning-a-byte-buffer)
pair with both input operations on hosted macOS ARM64.
Apply the
[language rules](ADAMAS_LANGUAGE_DESIGN_SDD.md) and
[hybrid memory model](MEMORY_SDD.md) to both borrowed and owned forms.

## Record and CSV fragments

**Step 95 · 2026-12-31.** Use a fragment loop when a logical record or
field can exceed the fixed buffer. The buffer bounds each borrowed view.
No record-length limit or growing allocation is needed.

| Operation after `try await feed.` | Block arguments | Completion |
| --- | --- | --- |
| `each_line_fragment(buffer)` | `part, last` | LF, CRLF or the end of a nonempty unterminated line |
| `each_record_fragment(buffer, separator)` | `part, last` | The given UInt8 separator or the end of a nonempty tail |
| `each_csv_fragment(buffer)` | `part, field_end, row_end` | A decoded field ends at an external comma or row boundary. Every row end also ends a field. |

Consume `part`, a read-only `Slice(UInt8)`, **before** acting on the Bool
flags. A final part can be empty, for example at EOF after the last
window, at a split CRLF or for an empty field. Empty input emits nothing.
Read sizes can change the partition. They preserve the concatenated
bytes and the order of boundaries. A fragment can split a UTF-8 sequence.
The [record](#streaming-records) and [CSV](#streaming-csv) rules for
delimiters, quoting, escapes and trailing fields still apply.

```crystal
async def count_fields(feed : BorrowedInt32) : Int32 fails CsvError no alloc
  buffer = StaticArray(UInt8, 128).uninitialized
  fields = 0
  pos = try await feed.each_csv_fragment(buffer) do |part, field_end, row_end|
    if field_end
      fields += 1
    end
    break
  end
  try await feed.each_csv_fragment(buffer, pos) do |part, field_end, row_end|
    if field_end
      fields += 1
    end
  end
  fields
end
```

The saved `FragmentPosition` resumes **after the last delivered
fragment**, even inside a quoted field or between a pair of quotes.
Its five words retain the next index, parser state, diagnostic count,
framing separator and initialized extent. Resume with the same method,
descriptor, task and buffer. For raw records use
`each_record_fragment(buffer, pos)`. The original separator is already
saved. The [single-use and invalidation rules](#resuming-a-stream-after-break)
apply. A whole-record position can start a fragment loop at a known
boundary. A fragment position cannot switch framing. An unbound early
exit discards buffered input.

The loops reuse `RecordError` or `CsvError` and never raise `TooLong`.
`Failed(code, got)` counts raw bytes of the current record, including
a pending CR. CSV `Invalid` and `Unclosed` offsets use raw row bytes.
Diagnostic counts saturate at 2,147,483,647. Scanning continues and the
counter resets at the next record. User counters still follow their
declared arithmetic limits.

A syntax or read error can follow a delivered prefix. No final flag is
issued for an unfinished unit. A completed CSV field can belong to a
row that fails later. Defer row-level effects until `row_end` or use
`each_csv_row` when complete validation before the first callback is
required. The runtime cannot roll back side effects of earlier callbacks.

## Resuming a stream after break

**Step 93 · 2026-12-31.** Bind the result if another loop needs the
unread part of a nonblocking stream. This worker skips a CSV header
and counts the remaining rows, including rows already in the buffer.

```crystal
async def count_data(feed : BorrowedInt32) : Int32 fails CsvError no alloc
  buffer = StaticArray(UInt8, 1024).uninitialized
  rows = 0
  pos = try await feed.each_csv_row(buffer) do |header|
    break
  end
  try await feed.each_csv_row(buffer, pos) do |row|
    rows += 1
  end
  rows
end
```

The optional final argument is accepted by `each_line(buffer, pos)`,
`each_record(buffer, separator, pos)` and `each_csv_row(buffer, pos)`.
A position is at the next **record** boundary, even if a CSV row was
only partially inspected. The next loop can choose different framing.
At EOF, resuming yields nothing. Without an assignment, early exit
still discards read-ahead.

A `RecordPosition` is an opaque, single-use local. Its two frame words
identify the next byte and the initialized extent in the existing
buffer. No suffix copy, seek or heap allocation occurs when saving.
`buffer.slice` stays empty between loops. A resumed loop may bind a new
position to a fresh name. See the [mixed-framing example](../spec/native/fixtures/hosted_scheduler/record_position.adm).

Keep the same task, descriptor and fixed buffer. The compiler rejects
copying, returning or capturing a position, reusing it inside a nested
loop, or resuming after another read on the descriptor or a write into
the buffer. This check is conservative across branches. Suspension and
pool relocation are allowed. A pointer or numeric file offset cannot be
substituted for a position.

## Streaming CSV

**Step 92 · 2026-12-31.** Use `each_csv_row` when delimiters or newlines
can occur inside fields. The worker below accepts decimal fields with
or without surrounding quotes. Its caller can distinguish malformed
rows, read errors and invalid numbers.

```crystal
async def sum_csv(feed : BorrowedInt32) : Int32 fails (CsvError | ParseError) no alloc
  buffer = StaticArray(UInt8, 256).uninitialized
  total = 0
  try await feed.each_csv_row(buffer) do |row|
    row.each do |field|
      total += try parse_int(field)
    end
  end
  total
end
```

- Comma separates fields. A quote may open only at the start of a field.
  Inside quotes, `""` decodes to one quote. Commas, CR and LF are data.
  After a closing quote only comma, LF, CRLF or EOF is valid.
- LF and CRLF terminate an unquoted row. Empty input yields no rows.
  A blank line has one empty field. A trailing comma adds an empty field.
  A final complete row without a terminator is delivered once.
- The reader validates the entire row before entering the block.
  `row.each` advances a single cursor before each yield. After an inner
  `break`, another `row.each` resumes at the next field. A field is a
  read-only `Slice(UInt8)` over the same task-local storage. Decoding
  doubled quotes compacts only that field. Neither binding can escape.
- The byte limit includes raw quotes, escapes, commas and embedded line
  breaks. It excludes the outer terminator. No character conversion,
  header handling, whitespace trimming or column-count checks are implied.

| Failure | Meaning |
| --- | --- |
| `CsvError::TooLong(limit)` | The raw row exceeds the buffer. |
| `CsvError::Failed(code, got)` | An I/O error occurred after `got` raw bytes in this row, including any pending CR. |
| `CsvError::Invalid(offset)` | Invalid quote, byte after a closing quote, or lone CR outside quotes. |
| `CsvError::Unclosed(offset)` | EOF while inside a quoted field. |

Offsets count bytes from zero at the start of the current logical row.
The EOF offset equals its raw length. See the [complete example](../spec/native/fixtures/hosted_scheduler/csv_resume.adm)
and [implementation checks](FRONTIER_SDD.md#streaming-csv).

## Streaming records

**Step 91 · 2026-12-31.** Use an awaited block when a record can span
several reads from a nonblocking pipe or stream socket. This worker
sums nonempty decimal lines. Its caller can match input failures and
parse failures separately.

```crystal
async def sum_lines(feed : BorrowedInt32) : Int32 fails (RecordError | ParseError) no alloc
  buffer = StaticArray(UInt8, 256).uninitialized
  total = 0
  try await feed.each_line(buffer) do |line|
    if line.size == 0
      next
    end
    total += try parse_int(line)
  end
  total
end
```

The buffer is a task-local `StaticArray(UInt8, N).uninitialized` with
literal capacity 1 through 16,384. The limit applies to one payload,
excluding its terminator. A stream can contain any number of records.

**Step 94.** Fixed buffers and channel queues [share 4096 words](ADAMAS_SCHEDULER_CHANNELS_SDD.md#transfer-invariant-and-bounds)
per scheduler run. Each buffer reserves `ceil(N / 4)` words. A single
16 KiB buffer uses the entire pool. Two 8 KiB buffers can coexist with
rendezvous channels. Admission reports `LIMIT` if a reservation cannot
fit, independently of the typed `TooLong` error for a record larger
than an admitted buffer. Use `adamas explain` to inspect the actual
pool and run sizes. A saved position preserves read-ahead across whole
records. It cannot extend a contiguous record beyond the buffer.

| Operation | Terminator | Example input | Yielded byte views |
| --- | --- | --- | --- |
| `try await feed.each_line(buffer)` | LF or CRLF | `"a\r\n\nb\r"` | `"a"`, `""`, `"b\r"` |
| `try await feed.each_record(buffer, 0_u8)` | One raw `UInt8` | `"\0a\0\0"` | `""`, `"a"`, `""` |

Both statements take a single `do |record| ... end` block. The raw
separator is evaluated once. Only line mode strips a CR immediately
before LF. Empty input yields nothing. Each terminator completes one
record, including an empty one. EOF yields a nonempty unterminated
tail once. There is no decoding or quoting.

The block borrows a read-only `Slice(UInt8)` until it exits. It can
suspend, parse fields in place or call a synchronous helper. The
compiler rejects escaping the view, accessing the reserved buffer or
reading from the same descriptor inside the block. `next` continues
with the next record. [Save a position](#resuming-a-stream-after-break)
to keep read-ahead after a `break`. Without a binding the loop discards
any prefetched suffix. Use [limited reads](ADAMAS_SCHEDULER_SDD.md#reading-a-block)
if another reader needs the underlying descriptor at an exact byte.
The visible initialized length is zero after the loop.

- `RecordError::TooLong(limit)` stops the worker when a payload exceeds
  capacity. A payload exactly at the limit may still end with CRLF.
- `RecordError::Failed(code, got)` reports the I/O error and bytes in
  the current incomplete record, including a pending CR. No partial
  record reaches the block on failure. Cancellation and descriptor loss
  retain their usual scheduler behavior.

The [stream reader](../spec/native/fixtures/hosted_scheduler/record_stream.adm)
shows exhaustive error matching. The [field parser](../spec/native/fixtures/hosted_scheduler/record_resume.adm)
combines nested loops, suspension and `try parse_int`. Both use the
[fixed-storage implementation](FRONTIER_SDD.md#streaming-records).

## Iterating fields and lines

**Step 90 · 2026-12-31.** Use `view.split(separator).each do |field|`
or `view.lines.each do |line|` with an explicit `end`. The receiver is
a `Slice(UInt8)` such as `buffer.slice(0, n)`. The separator is a
`UInt8` value, for example `44_u8` for comma or `0_u8` for NUL.
Both expressions are evaluated once before the first iteration.

| Input bytes | `split(44_u8)` | `lines` |
| --- | --- | --- |
| `""` | `[""]` | `[]` |
| `",a,,"` | `["", "a", "", ""]` | `[",a,,"]` |
| `"a\r\n\nb\r"` | `["a\r\n\nb\r"]` | `["a", "", "b\r"]` |
| `"a\n"` | `["a\n"]` | `["a"]` |

The table shows yield order. No array or string is constructed. LF
ends a line and consumes a single immediately preceding CR within
that line. All other bytes are data. The final unterminated line is
visible. Neither operation reads beyond the given extent, refills the
buffer, decodes UTF-8 or interprets quotes. For input that spans several
reads, use [streaming records](#streaming-records).

Each block receives one read-only view. Nest the loops or pass the
view to a synchronous helper. `next` and `break` target the nearest
loop, and `return` exits the enclosing function. A scheduled body can
suspend while the loan stays live. A synchronous helper cannot suspend.
The block cannot transfer the view to another task, return it, move or
release its owner, or replace the initialized prefix. An outer loan
remains live after the inner loop ends. `try parse_int(field)` reports
the byte offset relative to that field.

The cursor and yielded view use four frame words. `split` snapshots
one additional word for the separator. Temporaries and the body have
their own frame costs. Scanning to the next separator takes one
scheduler turn, so a long field can delay cancellation. The
[stream fixture](../spec/native/fixtures/hosted_scheduler/split_stream.adm)
exercises nested iteration across a park and a pool move. The
[proof and tests](FRONTIER_SDD.md#iterating-borrowed-byte-fields-and-lines)
cover fixed storage. Iteration over an existing `ByteBuffer` adds no
allocation, but creating the owner still counts toward the heap budget.

## Parsing decimal numbers

**Step 89 · 2026-12-30.** Both operations consume one whole scheduled
`String` or `Slice(UInt8)` and return a scalar. Use `match` or propagate
the result with `try` in a `fails ParseError` helper or worker.

| Call | Success type | Accepted ASCII decimal syntax |
| --- | --- | --- |
| `parse_int(input)` | `Int32` | `[+-]?[0-9]+` |
| `parse_float(input)` | `Float64` | `[+-]?[0-9]+(\.[0-9]+)?([eE][+-]?[0-9]+)?` |

Leading zeroes are allowed. Whitespace, embedded NUL, separators,
base prefixes, non-ASCII digits, NaN and infinity are invalid. The
parser checks syntax before reporting a range error. Both calls use
the same exhaustive error type. Each offset counts bytes from the
start of the supplied view, even inside a larger buffer.

| Error | Offset |
| --- | --- |
| `ParseError::Invalid(i)` | First unexpected byte, or the input length for a missing digit. `"1e+"` gives 3. |
| `ParseError::Overflow(i)` | First digit beyond the signed integer limit, or the input length if rounding the float would give infinity. |
| `ParseError::Underflow(i)` | Input length when a nonzero decimal rounds to zero. Only `parse_float` produces this case. |

Float conversion rounds to nearest with ties to even. Subnormals are
valid. For example, `"5e-324"` gives the smallest positive binary64
value and `"1e-324"` gives `Underflow(6)`. Both signs of exact zero
produce the scheduler's canonical positive zero, which formats as `"0.0"`.

The call reads the initialized bytes in place. It never changes their
extent, retains a pointer, adds a terminator or creates a string copy.
A view of an existing `ByteBuffer` is valid while its owner is live.
The owner's allocation still counts towards the whole-program effect.
A malformed view remains a bounds or lifetime error. No parsing error
can turn an invalid view into a readable one.

Parsing is synchronous. A very long borrowed field can delay another
task until the next scheduling point. Use explicit field lengths for
stream protocols. [The stream example](../spec/native/fixtures/hosted_scheduler/parse_stream.adm)
handles a truncated read separately from a complete but malformed field
and reuses the input buffer for output.

## Formatting numbers and strings

**Step 88 · 2026-12-30.** Use one value per call in a scheduled
program. The pair produces the same UTF-8 bytes without a terminator.
There is no template language, padding, locale or implicit conversion
of other types.

| Value | Output | Maximum bytes for an indirect value |
| --- | --- | --- |
| `Int32`, `Int64` | Signed decimal, minus sign only for negatives | 11, 20 |
| `UInt8`, `UInt32`, `UInt64` | Unsigned decimal, including `"0"` | 3, 10, 20 |
| `Float32`, `Float64` | Shortest round-trip spelling at the declared precision, both zeroes become `"0.0"` | 24 for runtime binary64 input, otherwise the longest spelling of that type in the lowered program |
| `String` | Same decoded bytes as `text.encode` | Longest decoded string in the lowered program |

For example, `255_u8` produces the three digits `255`. To preserve a
single raw byte, use `copy_into` on an initialized byte array or tuple.
For a closed set of float literals the compiler prepares spellings with
the pinned Crystal formatter. When `parse_float` is present, the runtime
can format any finite binary64 value. An indirect `Float64` then has a
24-byte bound. Direct literals retain their exact lengths. Revisit both
the conversion and the bound when adding new sources of float bits.

- `format_into(dst, value)` replaces a task-local fixed buffer or a live,
  exclusively held `ByteBuffer`. Match the count or propagate with
  `try`. On `BufferError::TooSmall(required)` the readable size becomes
  zero and the backing bytes stay untouched. The operation never grows
  storage. A fixed destination can pass the whole-run `no alloc` check.
- `format(value)` requests a move-only `ByteBuffer` on hosted macOS
  ARM64. It requests the actual output length, with a minimum capacity
  of one for empty text. Match or propagate
  `AllocationError::OutOfMemory(requested)`. Even a constant value
  requires allocation and is rejected under `no alloc`.

The value may read the old prefix or suspend. Complete that evaluation
once, recheck the destination and publish the replacement in one turn.
A move or outstanding view can make the destination invalid.
[`adamas explain`](FRONTIER_SDD.md#formatting-one-value) reports exact
literal lengths, conservative bounds for indirect values, the failure
type and any owned capacity. A zero-byte output can cost one heap byte.

## Encoding text and copying bytes

**Step 87 · 2026-12-30.** Both synchronous pairs use the same checked
write in a scheduled invocation. The caller controls storage through
the method name. A full destination never grows automatically.

| Input | Bounded destination | Independent owner |
| --- | --- | --- |
| Scheduled `String` | `text.encode_into(dst)` | `text.encode` |
| Initialized `StaticArray(UInt8, N)` or all-`UInt8` tuple | `data.copy_into(dst)` | `data.copy` |

The first pair emits the scheduled string's decoded UTF-8 bytes without
a terminator. The second preserves arbitrary byte values including NUL
and 255. The existing 64-word value and frame limits apply to the
source. A channel can supply a value without borrowing the destination.

Use `StaticArray(UInt8, N).uninitialized` for 1 through 16,384 bytes of
task-local storage or pass an existing live `ByteBuffer` on hosted
macOS ARM64. Both expose `size`, `capacity`, checked indexing and
`slice`. The fixed form is eligible for a whole-invocation `no alloc`
proof. Reusing an owner adds no allocation to its creation cost.

A task's existing `Bytes` view holds only an offset and
length into its sole backing store. Reject such a source and reject
writes during a loan. Two independent addressable stores in one task
would require a different representation.

- Match the bounded result or use `try` in a fallible worker. Success
  returns the initialized byte count. `BufferError::TooSmall(required)`
  writes nothing and invalidates the previous prefix. The old tail must
  be inaccessible even after an empty or shorter write.
- The allocating form returns a move-only `ByteBuffer` or an
  `AllocationError`. Empty output uses one byte of capacity and exposes
  zero readable bytes. This preserves the positive-capacity invariant
  for moves and release. Reject both allocating forms under `no alloc`.
- `adamas explain` lists each operation's source, output byte bound,
  allocation effect and error type. A literal has an exact byte count.
  For an indirect string the bound is the longest decoded literal in
  the final dispatcher. This can include unrelated text. The live heap
  bound charges only requests reached from the entry. See the
  [measurement and proof cases](FRONTIER_SDD.md#encoding-strings-and-copying-byte-values).

## Design review

- **Astra** proposed separating transfer from decoding and making the
  destination and lifetime visible. The short-prefix experiment below
  shows why partial and exact transfers need different names.
- **Neon** challenged implementing the two adapters separately. A shared
  decoder must pass both source paths. An output buffer needs a distinct
  initialized prefix, invalidated on refill. A partial read that returns
  zero on EOF should never require a caller to handle an unreachable
  `End` failure as well.
- **Opus** challenged the order of work. A transport error in the packed reader
  aborts all four tasks even with `Task.all_settled`. He proposed typed
  exact reads first, then the common view and decoder, then complete
  writes. A pinned Crystal test also challenged reuse of the `Slice` name.

**Review decision.** Prioritize local I/O failures.
Design the view, transfer of ownership and writable destination together.
Keep the first implementation on the existing task-owned buffer. Do not
freeze new language spellings or numeric promotion rules in this review.

## Four regions and one broken stream

At `0f8805a1`, a native Darwin ARM64 client ran the unchanged
[regional collector](../spec/native/fixtures/hosted_scheduler/framed_regions.adm).
Three feeds received `00 05 C8 C8 C8 00 00`. Rotate the fourth condition
over all four slots. All 40 calls across debug and release agreed.
Each call consumed the four descriptor slots and reported no cleanup error.

| Affected feed | Packed reader at `0f8805a1` | Exact input contract |
| --- | --- | --- |
| Whole frame | Four reports | Same reports in input order |
| EOF before the header | Three reports and `EarlyEof` | Match `End` and map it in the worker |
| EOF after one header byte | Entire run stops with `SHORT`, detail 1 | Three reports and `Truncated(1)` |
| TCP peer reset before data | Entire run stops with `IO`, detail `ECONNRESET` | Three reports and `Failed(code, 0)` |
| EOF after the header and two payload bytes | Three reports and `EarlyEof` | Preserve the three reports and the progress of the affected read |

The [runtime](../src/adamas_v2/native/scheduler/runtime.c) calls `ad_fail`
on a partial packed header or a system read error. This ends the run before
settlement can collect task outcomes. The payload loop checks a zero
count and explicitly fails the worker instead. The [single-descriptor
example](../spec/native/fixtures/hosted_pending_fd/stream.adm) already
uses typed transport errors. The [replay control](../spec/native/fixtures/hosted_scheduler/framed_regions.c)
covers the three EOF positions in every slot. At that revision [replay](../src/adamas_v2/native/scheduler/replay.h)
supported bytes and EOF only. The reset required a native loopback TCP
probe with abortive close.

With the pinned toolchain and native test manifest, run
`crystal spec spec/native/adamas_scheduler_value_contract_spec.cr`.
All six examples passed on Darwin ARM64. The replay client checks all
twelve combinations of slot and EOF position in debug and release,
including descriptor cleanup and heap counters.

The [exact collector](../spec/native/fixtures/hosted_scheduler/exact_regions.adm)
now reads each header and body separately. Its [client](../spec/native/fixtures/hosted_scheduler/exact_regions.c)
rotates three EOF positions, a real TCP reset and two invalid lengths
through all four slots. The worker validates the wire length before
calling the reader. Zero and 257 produce `FrameError::InvalidLength`.
Each case preserves the other three reports in input order. Replay injects
a fault before or after the first header byte and checks FIFO wakeup
order, the consumed events, virtual time and the entire repeated trace.

## What exists today

The reviewed tree at `e1a3e099` contains 109 tracked `.adm` files under
native fixtures and one benchmark. These include refusal inputs. There is
no separately shipped Adamas source library in that snapshot. The
[pinned Crystal source loader](PINNED_STDLIB_REQUIRE_CONSUMER_SDD.md)
belongs to the migration track. Some familiar methods are compiler
operations with different implementations in different execution paths.

| Surface | Evidence | Decision to test |
| --- | --- | --- |
| Tasks and channels | [Task lifetime](ADAMAS_SCHEDULER_SDD.md#task-lifetime-and-wait-semantics), [regional collector](../spec/native/fixtures/hosted_scheduler/framed_regions.adm) | Keep `Task.first_success`, `all_settled` and `as_completed` distinct. Keep `then`, `send`, `receive`, `join`, `cancel` and `close`. Document ordering, propagation and the lifetime of losers beside each operation. |
| Time and selection | `sleep_ms` carries units. `send_for` and `join_for` take bare milliseconds. Another receive overwrites `Channel.selected`. | Prefer typed durations for new timed methods. Return the arm with its value or a distinct timeout or closure. Test a legal message equal to the fallback, followed by a second receive. |
| Resource ownership | A [cleanup slot](../spec/native/fixtures/hosted_scope_cleanup/hosted_scope_cleanup.adm) has `load` and `store`. A [descriptor slot](ADAMAS_SCHEDULER_SDD.md#descriptor-ownership) also spells its type `BorrowedInt32`. | Keep the C slot borrow at admission. Give an accepted descriptor a distinct move-only type, provisionally `IO::Stream`. Check failed admission, transfer, cancellation, single close and cleanup failure. |
| Storage and views | [Task buffer](../src/adamas_v2/native/scheduler/read_buffer.cr) and [slice](../src/adamas_v2/native/scheduler/byte_slices.cr) have different initialization and capture rules. | Keep `size`, `slice(offset, count)` and `[i]` on initialized views. Expose `capacity` on storage. Never present uninitialized capacity as a readable slice. |
| Binary numbers | [Offset read](../spec/native/fixtures/hosted_borrowed_bytes/export.adm), [prefix consumption](../spec/native/fixtures/hosted_native_frame/frame.adm) and [manual decoding](../spec/native/fixtures/hosted_scheduler/module_reports/decoder.adm) exist today. | Prefer `bytes.u16_be(at, error)` for pure decoding and `take_u16_be` for a value and remainder. Reserve `read` for I/O in new APIs. Keep byte order explicit. |
| Stream operations | [`await_bytes` and `await_write`](ADAMAS_SCHEDULER_SDD.md#byte-transfers) encode width and byte order. [`await read_into`](ADAMAS_SCHEDULER_SDD.md#reading-a-block) transfers a prefix. | Use `await` at the call site for new asynchronous operations. Specify transfer, exact completion and decoding separately. Keep current spellings until migration tests cover their special semantics. |
| Search and text | The [scanner](../spec/native/fixtures/hosted_scheduler/module_scanner/scanner.adm) searches for LF or NUL by hand. | Add byte search with explicit absence, including a set of delimiters. Test embedded NUL and a match at index zero. Validate UTF-8 separately from byte operations. |

The manual `* 256 +` pattern occurs in five tracked `.adm` files, including
[owned](../spec/native/fixtures/hosted_owned_fd/stream.adm) and
[pending](../spec/native/fixtures/hosted_pending_fd/stream.adm) descriptor
examples. These are related fixtures. Their count measures duplication
in this tree, without implying five independent user workloads.

## How to name a pair

Use a shared verb for the same operation. `_into` starts at offset zero of
a bounded destination and reports the initialized prefix. Append through
an explicit writer or cursor. `_from` names a source view. `exactly` is a
completion promise. Views borrow. Owned results carry their own lifetime.
Prefer `?` for predicates and plain names such as `index_of` for optional
values. Check the declared effects even when a name suggests a cost.
A small scalar result needs no allocating twin.

| Caller supplies storage or borrows input | Returns owned storage | Contract to hold constant |
| --- | --- | --- |
| `await src.read_into(dst)` | `await src.read(limit)` | One available prefix, byte count and clean EOF. The existing bounded call returns zero on clean EOF. |
| `try await src.read_exactly_into(buffer, n)` | `await src.read_exactly(n)` | Accumulate up to exactly `n` without consuming the next record. Preserve EOF, partial progress and I/O errors. |
| `format_into(dst, value)` | `format(value)` | Same UTF-8 output. A short destination reports the required byte count and has no readable prefix. |
| `text.encode_into(dst)` | `text.encode` | Same UTF-8 bytes and literal decoding. |
| `data.copy_into(dst)` | `data.copy` | Copy initialized byte values in order, without text validation. |
| `map_into(dst, input)` | `map(input)` | Same evaluation order, typed failures and number of callback calls. Include the callback in the effect check. |

The scheduled calls use a task-owned buffer. `read_into(buffer, limit)`
allows the caller to omit the limit. `read_exactly_into(buffer, n)`
requires a count and an explicit `match` or `try`. Both expose the written
prefix through the owner. A future write-only subrange could carry its
own bound. A returned view requires a proven lifetime tied to its owner.
The first two rows support allocating reads via `match await` or `try await`.
Mapping and general-purpose destination views remain proposals.

An owned wrapper must specify allocation failure, release and handling of
partial data. Never silently grow borrowed storage or switch to the heap
inside `no alloc`. Include callback effects in each instantiation.
A write from an existing view needs no owned twin. Distinguish a partial
`write_from` from a draining `write_all(bytes)`.

## First implementation experiment

1. **Typed exact input and replay faults, implemented in Step 81.**
   For `1 <= n <= capacity`, `read_exactly_into(buffer, n)` returns `n` or
   an `ExactReadError`. `End` means EOF before data, `Truncated(got)`
   means EOF after a prefix and `Failed(code, got)` records a target
   errno and the progress of this call. Only `0...got` remains readable
   after partial failure. The next byte after success stays in the stream.
   Invalid counts, lost descriptors, owner violations, clock, reactor
   and cleanup failures retain run-wide handling. A future fallible
   partial read can return zero at EOF and needs only `Failed(code)`.

   The [tests](../spec/native/adamas_scheduler_exact_read_spec.cr)
   exercise live borrows, moved descriptors, a stream cancelled between
   bytes, a parked prefix moved by pool compaction and unobserved worker
   failures. A previous complete frame cannot make stale bytes readable.
   [Replay](../spec/native/adamas_scheduler_replay_spec.cr) injects
   `READ_ERROR` and `WRITE_ERROR` on a matching transfer only. Script
   EOF explicitly after a reset if the next read should return zero.
   A one-shot fault can also be followed by data. Errno values belong
   to the target. Legacy `read_into`, `await_bytes` and `await_write` retain their original
   contracts. A legacy run-wide failure takes precedence even if the
   scheduler has already queued a typed result in the same batch.
   The [frontier](FRONTIER_SDD.md#typed-exact-input) records
   the scope of the allocation and compatibility checks.

2. **One checked decoder, implemented as a relative import in Step 82.**
   The [same function](../spec/native/fixtures/hosted_scheduler/shared_decoder/decoder.adm)
   takes `Bytes`, a nominal `ByteOffset` and a caller-supplied `DecodeError`.
   It returns the full unsigned word as an `Int32`. Negative offsets
   yield `InvalidOffset` independently of the selected field. The choice
   between `Header` and `Body` belongs to this fixture. Before stabilizing
   the library API, test a decoder-owned short-input error carrying the
   missing count and let applications attach their own field names.
   The [adapters](ADAMAS_SCHEDULER_SDD.md#decoding-a-c-borrow-or-a-stream)
   supply an initialized C range or the actual prefix after an exact read.
   `Bytes` names the existing read-only view in synchronous parameters.
   Passing a `ByteCount` with an identical field layout fails type checking.
   The two-word view carries only an offset and a length. At this entry
   `(NULL, 0)` represents empty input, just like a non-null zero-length
   range. The [legacy scalar example](../spec/native/fixtures/hosted_borrowed_bytes/export.adm)
   explicitly tests `null?` before decoding and retains that distinction.
   A `Bytes` helper sees only an initialized extent.

   A versioned standard module root still needs the capture, identity and
   effect checks of [local imports](FRONTIER_SDD.md#multi-file-adamas-modules).
   Reject shadowing, path escape, drift and unbounded expansion. Defer
   `take_u16_be` until the checker ties a returned remainder to the input.
   A writable destination needs its own initialization and lifetime rules.

3. **Complete writes, implemented in Step 83.** `try await sink.write_all(bytes)`
   returns the full size or propagates `WriteError::Failed(code, sent)`.
   Use `match await` for local recovery. A failed transfer leaves the view
   intact. A protocol that allows retry can send `bytes.slice(sent)`.
   The host maintains nonblocking mode and owns `SIGPIPE` handling.
   Cancellation closes the descriptor and can leave a visible prefix.

   Two design questions remain. A local enum such as
   [this WriteError](../spec/native/fixtures/hosted_scheduler/typed_pipe.adm)
   shadows the intrinsic. Test a qualified spelling against both declarations
   before introducing a standard namespace. A portable closed-peer
   classification should preserve the exact target errno and distinguish
   broken pipe from reset. The current API exposes that code directly.

4. **Owned wrappers.** [Paired readers](../spec/native/adamas_scheduler_owned_io_spec.cr)
   compare the initialized bytes and unread suffix across identical short
   partitions. Allocation failure leaves the stream untouched. A typed
   exact-read failure retains the count and releases partial storage.
   [Lifetime checks](../spec/native/adamas_scheduler_owned_lifetime_spec.cr)
   cover cancellation, worker transfer, failed admission and slot reuse.
   [Heap budgets](FRONTIER_SDD.md#live-byte-buffer-budgets) account for
   simultaneous requested capacities separately from `ad_run`. Any new
   owning API must expose its allocation and release points to this check.

### Why revisit the view name

On pinned Crystal 1.21.1, `part = Slice[1_u8, 2_u8]` allows mutation,
`part[-1]` returns 2 and `part[0] * 256 + part[1]` raises `OverflowError`.
Explicitly widening the first operand produces 258. The scheduled
[view](../src/adamas_v2/native/scheduler/byte_slices.cr) is read-only,
rejects negative indices and currently widens byte loads to `Int32`.
A new name makes that difference visible. The proposed element and word
types are `UInt8` and `UInt16`. Decide explicit widening versus lossless
mixed arithmetic in the language design before changing the current
`Int32` and C-side `UInt32` results. Preserve the full 0–65,535 range.

### What a helper can express

At `0f8805a1` a two-file Darwin ARM64 release probe imported this helper
with `import "./decoder"`. The caller awaited one read into an eight-byte
task buffer, then passed `buffer.slice` and an `Int32` offset. The −1
sentinel belongs only to the probe. Use typed truncation in the library.

```crystal
export def read_u16_be(bytes : Slice(UInt8), offset : Int32) : Int32 no alloc
  if offset < 0 || offset > bytes.size - 2
    return -1
  end
  bytes[offset] * 256 + bytes[offset + 1]
end
```

The native report proved `no alloc`. Replay matched 224 cases using a
prefix of length 0–3 from `[19, high, low]`, eight words (0, 1, 2, 255,
256, 32768, 65280 and 65535) and seven offsets (both `Int32` extremes,
−1, 0, 1, 2 and 3). This covers the scheduled adapter only.

| Change to the probe | Observed refusal | Missing capability |
| --- | --- | --- |
| Return `Tuple(Int32, Slice(UInt8))` | `NoAllocUnproven` for the slice layout | Result borrow tied to input lifetime |
| Give an async worker a `Slice(UInt8)` parameter | `InvalidType` | Keep this escape closed in the first version |
| Use `import "std/decoder"` even with the file present | `UnsupportedRequire` | Standard source root and module identity |

### Partial reads as a control

The [packet reader](../spec/native/fixtures/hosted_scheduler/module_reports/main.adm)
rejects a positive prefix shorter than four. With `01 02 03 04` ready at
once, the observed result is 1,030. With one byte ready now and three a
millisecond later, it returns −1 for `Truncated(1)`, leaving the next three
bytes unread. This follows the current short-read contract. Changing
`read_into` in place would change working programs.

The [replay client](../spec/native/fixtures/hosted_scheduler/slice_reports.c)
exercises all eight partitions, valid and invalid final bytes and both
observation paths. The [exact input control](../spec/native/fixtures/hosted_scheduler/exact_prefix.c)
uses the same four-byte format. All eight partitions of `01 02 03 04`
must decode as 1,030. All eight partitions ending in `FF` must report
−255. The test checks that a fifth byte stays unread and that EOF or
a fault at every shorter prefix publishes precisely the initialized range.

```sh
crystal spec spec/native/adamas_scheduler_exact_read_spec.cr
crystal spec spec/native/adamas_scheduler_slice_contract_spec.cr \
  spec/native/adamas_scheduler_module_type_clients_spec.cr \
  spec/native/adamas_scheduler_module_async_clients_spec.cr
```

The three legacy fixture suites passed 38 examples on Darwin ARM64 in this
review. The short-prefix control runs in debug and release against the
single-file, imported type and imported worker forms, with heap counters.
This establishes the existing behavior only. Recheck after any reader,
replay, descriptor, decoder or ownership change.

## Migration and remaining gaps

Retire each legacy spelling only after its callers have a checked rewrite
and the replacement matches the relevant result, EOF, error, cleanup,
proof and replay observations. Preserve `await_bytes` and `await_write`
width and byte order. For `BorrowedInt32` migrate only descriptor uses.
For `Channel.selected` first test nested receives and rotation with a
tagged result. Avoid permanent aliases for two different behaviors.

| Family | First useful test |
| --- | --- |
| Text, numbers and formatting | Distinguish `byte_size` from scalar count on multibyte text. Parse bounded integers, report the bad byte or overflow, then format into an exact and a one-byte-short destination. |
| Collections and iteration | Give `Array` and `Hash` consistent lookup and absence rules. Check a present zero, a missing key and a stored optional value. Reject hidden growth and escaping iterators in the borrowed path. |
| Builders and writers | Specify `size`, `capacity` and `remaining` in the same units. Test append at the limit, retry after failure, and a write that overlaps its source. |
| Streams, files and sockets | Share transfer names where short I/O has the same meaning. Exercise resource movement and exactly-once cleanup on failure and cancellation. Keep file position and socket shutdown explicit. |
| Time and deadlines | Separate a monotonic deadline from a relative duration and a wall-clock timestamp. Check timeout ties with scripted I/O and with virtual time. |
| Library imports and external calls | Resolve a versioned module explicitly. Refuse unknown lifetime or allocation effects at a checked boundary. |
| Documentation and diagnostics | Compile every accepted example and keep a failing example for each lifetime, capacity and effect rule. Show a migration with unchanged observable behavior. |

For each family compare behavior, names, required conversions, diagnostics,
heap traffic, fixed bytes, copies and throughput at equal work. Check
`explain --diff` for changed await decisions. The current
[lowering gate](../src/adamas_v2/native/scheduler/program.cr) can retain
awaits when synchronous helpers are present. Verify source, IR and object
proofs on the bounded path and count heap activity in native clients.
Revisit the pairing if the two forms disagree on shared outcomes or the
common core changes FIFO, observation turns, cancellation or lifetimes.
