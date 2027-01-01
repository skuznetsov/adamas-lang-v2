# Cooperative Adamas tasks and channels

The experimental compiler can run a scheduled `.adm` root as a program or
export one blocking C entry point on Darwin arm64. The root may import
[synchronous byte slice helpers](#borrowed-byte-slices). The
[Linux x86-64 and AArch64 profiles](ADAMAS_SCHEDULER_CHANNELS_SDD.md#linux-x86-64-and-aarch64-proof-boundary)
support these two forms for scheduled `no alloc` programs. Tasks within an
invocation share one scheduler thread. A channel operation, a timer, a
join and nonblocking I/O all suspend through the same ready queue.
Programs never need to drive the event loop themselves.

## A producer and a consumer

```crystal
def produce(ch : Channel(Int32), count : Int32) : Int32
  i = 0
  while i < count
    ch.send(i)
    i += 1
  end
  ch.close
  i
end

fun total(count : Int32) : Int32
  ch = Channel(Int32).new(1)
  worker = spawn produce(ch, count)
  sum = 0
  while true
    value = ch.receive_or(-1)
    if value == -1
      break
    end
    sum += value
  end
  worker.join
  sum
end
```

Here the producer only sends nonnegative values, so the consumer can
reserve `-1` for the end of the stream. In general, every Int32 can be
sent. Inspect `Channel.selected` immediately after a receive to distinguish
a fallback from a message with the same value.

A standalone program can use a block instead of a named worker.

```crystal
ch = Channel(Int32).new
worker = spawn do
  ch.send(21)
  ch.send(21)
end
ch.receive + ch.receive
```

The root produces 42. A standalone executable exits with the run status.
The test harness prints the value on success. To return a value to a C
or C++ caller, use a `fun` entry point as in the first example.

## Typed messages

A channel carries one exact value type. The compiler derives its layout
recursively, including fields of user-defined structs, enum payloads,
tuples, static arrays, unions, optional values and run-local handles.
For instance, this worker sends a tagged value and can suspend without
retaining a pointer into its caller's frame.

```crystal
enum Event
  Finished
  Data(value : Int32, valid : Bool)
end

fun example(x : Int32) : Int32 no alloc
  ch = Channel(Event).new
  producer = spawn do
    ch.send(Event::Data(x, x > 0))
  end
  event = ch.receive
  producer.join
  match event
  when Event::Data(n, true) if n > 0
    n
  when Event::Data(_, _)
    0
  when Event::Finished
    -1
  end
end
```

Here `no alloc` covers the root, child, suspended message, join and
scheduler runtime through its direct kernel calls on the selected ABI.
Descriptor I/O and real deadlines require no calls to libc.
A hosted caller must supply the initialized stack canary as data. See the
[message layouts and proof boundary](ADAMAS_SCHEDULER_CHANNELS_SDD.md)
for the exact admitted types, limits and checks.

## Listening to channel events

A listener waits for one message, runs one handler in the current task
and repeats. Each handler and the listener itself have their own
`do ... end` pair. Indentation has no effect on their boundaries.

```crystal
enum Scan
  Page(region : Int32, count : Int32)
  Done
end

fun count_pages(wanted : Int32) : Int32 no alloc
  scope do
    events = Channel(Scan).new
    producer = spawn do
      events.send(Scan::Page(1, 42))
      events.send(Scan::Done)
      0
    end
    total = 0
    listen events do
      on Scan::Page do |region, count|
        if region == wanted
          total += count
        end
      end
      on Scan::Done do
        break
      end
      on idle_ms(1000) do
        return -1
      end
    end
    total + producer.join
  end
end
```

- Cover each enum variant once. Parameters follow the declared payload
  order, are read-only and belong only to that block. Use `_` to discard
  a field. For the entire value of any supported `Channel(T)`, write one
  `on message do |value| ... end` instead of the variant handlers. Use a
  nested `match` for further tests. The optional idle block takes no
  parameters. A worker or export named `listen` disables the intrinsic.
  The other header names are contextual inside the listener.
- The channel expression and optional interval are evaluated once on
  entry. The interval must be a positive Int32. Nonpositive literals
  fail compilation and a nonpositive dynamic value returns `INVALID`
  before the first receive. A fresh idle deadline starts every time
  the receiver parks. Continuous inactivity can trigger repeated calls.
  A suspended handler has no idle timer. In replay, a producer that
  wakes at the receive deadline cannot undo that expiry. Its message
  is still eligible for the next receive.
- Queued messages drain in FIFO order. Closing an empty channel ends
  the listener, including one already parked. Closure never invokes
  the idle handler or invents a payload. As for a single receive,
  `Channel.selected` is 0 on delivery and -1 on timeout or drained close.
  A later receive in the same task can change it.
- `next` waits again and `break` leaves the listener. They target the
  innermost loop and unwind only the scopes crossed. `return` exits
  the enclosing task. A handler may suspend at `await` or a channel
  operation. Producers still obey channel capacity while it runs.
  To start concurrent work, use `spawn` or a [scoped async call](#async-workers).
  A listener creates no implicit task or subscription and leaves an open
  channel open.

The [lowering](../src/adamas_v2/native/scheduler/listener.cr) reserves
one channel word, one word for an optional interval and one typed receive
slot in the existing 64-word task frame. Handler parameters refer to the
received fields until the next iteration. The [whole-invocation proof](ADAMAS_SCHEDULER_CHANNELS_SDD.md#scope-of-no-alloc)
includes every handler, the operands, close and timer paths. The ordinary
receiver and the listener share the waiter queue and cancellation rules.

## Listening to multiple sources

Use `listen do` when each handler names its own source. Each `on`
has its own `do ... end`, just like the single-channel form. This
example accumulates updates and task results until a byte, EOF or a
deadline ends the loop.

```crystal
fun collect_until_input(source : BorrowedInt32) : Int32 no alloc
  scope do
    updates = Channel(Int32).new(1)
    updates.send(7)
    updates.close
    job = spawn do
      sleep_ms(2)
      11
    end
    total = 0

    listen do
      on receive(updates) do |value|
        total += value
      end
      on completed(job) do |result|
        match result
        when ok(value) then total += value
        when cancelled then return -2
        end
      end
      on readable(source) do
        byte = source.await_bytes(1)
        if byte >= 0
          total += byte
        end
        break
      end
      on after_ms(50) do
        break
      end
    end
    total
  end
end
```

With one replay byte of 24 at 3 ms, the total is 42. If that byte arrives
at 51 ms the listener exits at 50 ms with 18 and leaves the byte untouched.
At exactly 50 ms, the next position after the completed job is the read
watch, so the byte wins.

| Handler | Delivery and lifetime |
| --- | --- |
| `on receive(ch) do \|value\|` | Receive one typed value. Use `match` to unpack an enum. Drain queued values before retiring a closed channel. Channels can have different element types. |
| `on completed(job) do \|result\|` | Deliver one typed [settlement](#ordered-task-settlement) for a direct child of the current scope. Retire this arm after delivery. |
| `on completed(cursor) do \|index, result\|` | Advance a named `Task.as_completed` cursor by one position in completion order. Retire it when empty. |
| `on after_ms(n) do` | Fire once, relative to the first wait. |
| `on every_ms(n) do` | Keep the original phase. Coalesce any missed periods into one delivery and schedule the next future tick. |
| `on idle_ms(n) do` | Restart the interval on each wait. Run only when no other source is ready. At most one idle arm is allowed and it requires another source. |
| `on readable(fd) do`, `on writable(fd) do` | Watch an owned descriptor for level-triggered readiness, including hangup and error. Transfer bytes explicitly with `await_bytes`, [`await fd.read_into(buffer)`](#reading-a-block) or `await_write`. |

A listener accepts one to eight arms including idle. The compiler checks
parameter types and arity and evaluates source operands once, left to right.
A cursor uses its original local storage. Duplicate channel handles, direct
jobs, cursor variables or equal directions on the same descriptor fail with
`INVALID` before selection. One descriptor may be watched in both directions.
The positive Int32 interval rule also applies to `after_ms` and `every_ms`.

- Each wait has one ticket. An arriving sender can complete a parked
  receive directly in FIFO order. For sources already ready at a scheduler
  check, the first selection starts in declaration order. Each subsequent
  search begins just after the previous non-idle winner, wrapping around.
  An idle handler preserves the next source's turn. Each listener has
  its own position, independent of `Channel.select`.
  `Channel.selected` gives the zero-based handler index on channel
  delivery and -1 on other deliveries or drain.
- The [scheduler](../src/adamas_v2/native/scheduler/multiplex.c) first
  checks local readiness and the nearest deadline. It samples all
  descriptors without blocking when any task can progress, then chooses
  one winner. Losing sources keep their messages, cursor positions, bytes
  and unobserved failures. A sleeping child must still run to publish its
  outcome after its sleep expires.
- Handlers run serially in the listening task. A handler may suspend.
  Timers do not interrupt it. `next` waits again and `break` leaves the
  listener without cancelling children. The listener also exits when all
  finite sources retire and no periodic timer or descriptor watch remains.
  A persistent watch needs a way to consume the readiness or leave.
  EOF stays readable, including in replay. Ignoring a ready descriptor
  can keep the task runnable and prevent virtual time from advancing.
- The [lowering](../src/adamas_v2/native/scheduler/multiplex.cr) reserves
  one rotation word, one word per channel or direct job, three per timer
  and space for the widest delivery in the existing 64-word frame.
  Descriptor and cursor references use existing locals. The wait reuses
  message scratch for arm descriptions. Cancellation removes all watches
  with the task state change. No callback list or helper task is created.

## Structured task scopes

```crystal
fun rounds(n : Int32) : Int32 no alloc
  total = 0
  while total < n
    scope do
      ch = Channel(Int32).new(1)
      spawn do
        ch.send(1)
      end
      total += ch.receive
    end
  end
  total
end
```

A `scope do ... end` statement owns tasks and channels created in the
block, including those created by spawned blocks and named workers.
On fallthrough the owner waits for all descendants, including children
of already completed tasks. It then releases their slots and FIFO storage.
A blocked descendant can still cause DEADLOCK. The owner can use
`scope.cancel` to stop all members of its innermost lexical scope and
continue immediately after the block. A return, break or next cancels
only the scopes the jump exits. A loop local to a scope keeps that scope.

Cancelling a scoped task reaches its scoped descendants even after the
target has produced a result. Completed results remain joinable until
scope exit. A stopped joiner inside the same cascade cannot fail the run.
Cancelling an unscoped task also unwinds scopes it owns. An unrelated
sibling and a caller's enclosing scope keep their own lifetimes.

Scope locals are lexical. The compiler rejects writes of handle-bearing
values to bindings outside the innermost scope, including aggregate and
union values. Handles can be snapshotted by a child or passed to a worker.
A send of a type containing a Task or Channel requires the destination
channel to belong to the sender's current scope, checked before transfer
(INVALID on mismatch). This conservative rule includes inactive variants.
It prevents an older channel retaining an index across reclamation.
An ordinary scalar message can still cross a scope boundary.

A scope in tail position can produce the declared result after draining its members.
The block is not a general value expression. A typed tail that exits via
`scope.cancel` lacks a result and is rejected. Inside an anonymous child
a captured task can be cancelled, but the enclosing owner's lexical
`scope.cancel` is unavailable. A new scope inside the child is independent
of the owner's local control flow. Descriptor transfers retain the existing
unconditional-spawn rule, including inside scopes nested in loops.

The [runtime](../src/adamas_v2/native/scheduler/runtime.c) records birth
group, current group and parent separately. It walks tasks in creation
order, so a recycled slot below its parent still participates in the
cascade. This bounded walk needs no recursive calls. It clears the whole
victim set before checking surviving joiners. Scope release removes dead
ready entries and retains the order of runnable siblings. It also compacts
surviving FIFOs in buffer order. No task retains a pool pointer across a
step. A spawned task in a fresh or reused slot gets all parent locals and a
[reset of all remaining fields](#initializing-run-storage) before it can run.

## Typed worker results

A named worker returns a self-contained value. For example, a decoder
can return a count and a flag without encoding both in a single integer.

```crystal
def gated_value(gate : Channel(Int32)) : Tuple(Int32, Bool) no alloc
  word = gate.receive
  return {word, true}
end
```

In the [observer example](../spec/native/fixtures/hosted_scheduler/value_observers.adm)
a waiting sibling, a continuation, a listener and a late join all receive
their own copies. The [four-stream reader](../spec/native/fixtures/hosted_scheduler/framed_regions.adm)
returns a `Report` struct or a `FeedError`. Its caller can match each row
of `Task.all_settled` and read `report.incidents` and `report.active`.

- Named `def` and `async def` workers use the existing
  [by-value layouts](ADAMAS_SCHEDULER_CHANNELS_SDD.md). The result must
  fit the task frame. A result cannot contain handles, a descriptor or
  a task-local read buffer, even inside an aggregate.
- The compiler infers both success and failure types at launch. The
  spelling `Task` still means an Int32 success, and `Task(E)` adds a
  failure domain to that Int32. Handles with other success types can
  be bound locally and captured. They have no explicit parameter or
  channel type spelling yet. Anonymous tasks and the C export keep
  their Int32 result.
- Joins, races, settlement, completion cursors and listeners use the
  declared type. A batch requires identical success and failure types,
  even when the layouts have equal size. A continuation preserves both.
  Immediate-await elision remains restricted to Int32 results.

## Typed worker failures

A named worker can declare a recoverable error. The handle carries its
error type until the caller matches or propagates the result.

```crystal
enum DecodeError
  Invalid
  Bad(code : Int32)
end

def decode(x : Int32) : Int32 fails DecodeError no alloc
  if x == -1
    fail => DecodeError::Invalid
  end
  if x < 0
    fail => DecodeError::Bad(x)
  end
  x + 1
end

def forward(x : Int32) : Int32 fails DecodeError
  job = spawn decode(x)
  try job.join
end

fun example(x : Int32) : Int32 no alloc
  job = spawn forward(x)
  match job.join
  when ok(value) then value
  when DecodeError::Invalid then 17
  when DecodeError::Bad(code) then code
  end
end
```

For inputs 41, -1 and -73 this export returns OK with values 42, 17 and
-73. The last two values are the caller's recovery policy. The worker
retains a tagged failure even when its payload equals a possible success.

- A worker's `fails` clause accepts Int32,
  Bool or a set of distinct declared error enums with implicit ordinals
  and bounded scalar or nested enum payloads. The
  [declared domain checker](../src/adamas_v2/native/declared_failure_domain.cr)
  checks user declarations. Scheduled workers may also admit the built-in
  [`ExactReadError`](#reading-exactly-n-bytes) and
  [`WriteError`](#writing-a-complete-view), alone or in an enum set.
  The compiler checks each written arm before layout normalization. Handles cannot escape in an
  error. For Int32 success, `Task(E)` retains the error type even inside a
  channel or captured aggregate. A plain `Task` cannot erase that type.
- Match a fallible join directly. Cover success with `ok` or `ok(value)`
  and all errors with patterns or a final `else`. A guarded arm alone
  cannot establish coverage. Bindings are read-only. A bare fallible spawn,
  a bare fallible join and a timed fallible join are rejected.
- Inside a fallible named worker or a [fallible continuation](#nested-continuations),
  `try job.join` yields the success value or propagates the error.
  The receiving task must admit every possible
  source error. Widening an enum set preserves the owner and variant,
  remaps the set tag and clears padding. Propagation cancels the scopes
  exited by the worker and releases owned descriptors before waking
  joiners. Ordinary `spawn do` blocks and the C entry cannot propagate a failure.
- Every waiting or later joiner sees the same result until scope exit.
  A completed error must be observed by a join, a first-success race,
  a completed collection or a continuation that forwards the error.
  Otherwise scope release or final cleanup reports INVALID with the task
  index in `detail`, preserving any earlier run failure. Cancelling an
  already completed task leaves its result intact. Joining a stopped task,
  overflow, legacy I/O errors and cleanup failures retain their run-wide statuses.

The [lowering](../src/adamas_v2/native/scheduler/failures.cr) keeps a
private tag followed by space for the larger of the success and error
payloads. It clears unused words before exposing a tagged value. A
finished worker retains a one-word success in its scalar slot and reuses
its idle message storage for a wider success or a typed error. Waking a
joiner preserves the separate step that observes a failure. Cancellation
before that step can still leave a failure unobserved.

Every build checks the 65,536-byte limit on `ad_run`. The 64-word frame
limit includes live locals, the outcome tag, payload and temporaries.
The exported result layout and status numbers are unchanged.

## Async workers

An `async def` declares a success type and optionally a `fails` domain.
A direct call evaluates its arguments and immediately schedules one
child in the current `scope`. The caller receives a typed task handle.
Use [await](#awaiting-a-task) where the value is needed.
A direct call has the same observable behavior and [no alloc checks](ADAMAS_SCHEDULER_CHANNELS_SDD.md#scope-of-no-alloc)
as an explicit `spawn` of an ordinary worker. The compiler can
[remove intermediate tasks](#eliding-immediate-awaits) in a serial
computation or [inside a parallel worker](#private-awaits-in-parallel-workers).

```crystal
async def fetch(pages : Int32, delay_ms : Int32) : Int32 no alloc
  sleep_ms(delay_ms)
  pages
end

fun collect() : Int32 no alloc
  scope do
    north = fetch(17, 7)
    east = fetch(23, 3)
    first = await north
    second = await east
    first + second
  end
end
```

This takes 7 virtual milliseconds. Writing `first = await fetch(17, 7)`
followed by `second = await fetch(23, 3)` takes 10. Both return 40.
A call can also appear in `match await fetch(...)` or `try await fetch(...)`
when the worker declares an error domain.

- The experimental profile recognizes `async def` and `export async def`
  at file scope with spaces or tabs between tokens. An ordinary local or
  function can still be named `async`. An async worker cannot be a C
  entry. Even workers that never suspend require scheduler lowering.
- [Exported workers](FRONTIER_SDD.md#exported-async-workers) are visible
  to direct importers. Import the types named in their signatures too.
  Each body resolves private names and imports in its own file. A shared
  worker has one entry across a diamond when a caller needs a task.
  [Immediate awaits across modules](FRONTIER_SDD.md#await-elision-across-modules)
  can remove private launches under the same FIFO, cancellation and
  observation rules as local calls.
- Use parentheses at the call site. A direct launch requires a lexical
  `scope do ... end` in that task. An event handler can use its enclosing
  scope. A named worker, spawned block or continuation needs its own
  scope to launch further async children. Use `spawn name(...)` for an
  ordinary worker. Applying `spawn` to an async call is an error.
- Arguments run left to right. If an earlier argument launches a task,
  it can run while a later argument waits. An early failure unwinds
  those children. The enclosing call starts only after all arguments
  succeed. The normal [descriptor transfer rules](#descriptor-ownership)
  apply. A descriptor cannot move conditionally from a handler.
- Scope exit reclaims completed children. For a long stream, put a
  scope **inside** the handler to reuse slots on each event. Holding
  one outer scope retains all its completed children, even after a
  successful wait. The limit is 64 tasks including the root.

### Collecting regions as they finish

The [regional collector](../spec/native/fixtures/hosted_scheduler/regions.adm)
uses three simulated requests. Each sends a typed progress event, then
succeeds or fails. The listener receives progress and consumes a
`Task.as_completed` cursor. Its East handler awaits an async worker that
exchanges messages with a producer launched by `spawn do`.

| Virtual time | What happens |
| --- | --- |
| 0 ms | North, East and South start before the first wait. |
| 1 ms | East finishes. Its handler requests enrichment and suspends. |
| 3 ms | South sends progress and fails with `FetchError::Denied(17)`. |
| 6 ms | The producer replies. The handler resumes and the listener can deliver the queued events. |
| 8 ms | North finishes. All three outcomes and all progress reports have been collected. |

Only one handler runs at a time in this listener. The producer and other
requests keep running. An unbuffered send to the suspended listener would
wait until it listens again. The progress channel here holds three events.
The [client](../spec/native/fixtures/hosted_scheduler/regions.c) requires
the exact replay order and accepts host clock ties in native execution.

### Eliding immediate awaits

In the [serial example](../spec/native/fixtures/hosted_scheduler/elision.adm)
each iteration awaits a worker that itself awaits a second worker.

```crystal
async def leaf(value : Int32) : Int32 no alloc
  value * 3 + 2
end

async def nested(offset : Int32, seed : Int32) : Int32 no alloc
  scope do
    (await leaf(seed - offset)) * offset + seed
  end
end
```

A native call to `await nested(index + value, value)` can compute both
results in the caller's frame. The same checked arithmetic runs in the
same order. Every argument still runs once, including unused arguments.
The caller still enters and leaves its own lexical scope. No intermediate
task needs a queue entry, frame copy or join.

The [compiler](../src/adamas_v2/native/scheduler/await_elision.cr) first
lowers the complete program normally. Only a checked native `no alloc`
invocation qualifies. The serial proof covers the whole unit.

In a captured project the caller's file resolves the launch and supplies
the arguments. Follow the resolved declaration into its own file for
both proof and code generation. Use its arena and node as its identity,
including for recursion checks. Count all definitions across the project,
including private workers. Repeated imports of one definition count once.
A declaration shadowing `await` in any file or a synchronous helper
anywhere in the project prevents elision.

- Every task launch must be a directly awaited async call. All workers
  must be accounted for, including any that could enable completion
  tracking. Workers take `Int32` or `Bool` parameters, have no typed
  failure and return an `Int32` or a [by-value struct](#struct-results)
  from a single expression, optionally inside one scope. Their call graph
  must be acyclic. The root takes only `Int32` parameters and can also
  use local assignments, branches, loops and early returns.
- Stored handles, other runnable tasks, channels, clocks, descriptor
  transfers, I/O and cancellation keep the original dispatcher. With
  none of these present there is no observer of a removed scheduling
  step. Overflow still stops execution at the first failing operation.
- Count the expanded launches, including nested arguments and both arms
  of a branch. Allow at most 63 children plus the root and at most 64
  scopes. A loop may repeat a launch only inside a scope entered on
  that iteration. An outer scope would retain each completed task and
  the 64th child would fail with `LIMIT`. Entering another loop requires
  a fresh proof for its own iterations.
- Limit the depth of the combined expression to the default syntax
  tree budget (256). Checking each worker in isolation would miss a
  deeply nested expression formed by following otherwise shallow calls.
  Keep the original code if expansion exceeds that depth, needs more
  than 64 frame words or increases the number of dispatcher cases.
  Original diagnostics always take precedence.

Replay always keeps the original scheduler. Task IDs, program counters
and the step limit are observable. The [paired client](../spec/native/fixtures/hosted_scheduler/elision.c)
checks every step for 0, 3 and 4 iterations. At 96 iterations the native
call succeeds and replay stops at its usual 1,024-step limit.

### Private awaits in parallel workers

The [channel example](../spec/native/fixtures/hosted_scheduler/parallel_await.adm)
runs a worker and a controller concurrently. Both keep their own task
IDs and frames. The worker awaits two private calls on the way from its
first channel message to its second.

```crystal
async def chain_worker(events : Channel(Int32), value : Int32) : Int32 no alloc
  events.send(1)
  scope do
    result = await middle(value)
    events.send(3)
    result
  end
end
```

Here `middle` immediately awaits `leaf`. The controller receives `1`,
can cancel the worker, then sends `2`. On the normal path the remaining
messages are `2`, `3` and the worker returns 17 for input 5. Cancellation
leaves only `2` and the batch reports a cancelled row. Simply doing all
the arithmetic at the call site could move a send, an overflow or a
completion ahead of a competing cancellation.

The [compiler](../src/adamas_v2/native/scheduler/await_elision.cr)
selects direct `await f(...)` sites in named workers, spawn blocks and
continuations after ordinary lowering has checked the whole unit. A
private scalar call has no escaping handle or typed failure. Its arguments
and single `Int32` expression pass the scalar check above, including
nested direct awaits, checked arithmetic and an optional lexical scope.
A stored call of the same function in any file retains the normal entry.
The compiler scans each syntax tree with a separate depth table, then
rebuilds the candidate from the original capture and its import graph.
In a parallel program, infallible `Int32` calls in the root retain
their tasks. Private struct calls can use a fresh child frame there.
The compiler keeps the original dispatcher if a combined frame would
exceed 64 words or the candidate would add more than 64 cases. An
expansion must fit the same depth and launch bounds as a serial chain.

**FIFO order.** A named launch appends the child and then its parent to
the ready queue. Older entries run first. The child's mandatory entry
jump requeues it, then the adjacent parent parks on an untimed join.
That join changes no other task's readiness. The reduced dispatcher
requeues the worker in the child's position and retains the entry jump.
Every argument, scope transition, checked operation and completion keeps
its turn relative to competitors. On completion the worker resumes at
the tail, where the join would have woken it. The same argument applies
at each nested launch. The optimization requires a native `no alloc`
unit without timers, descriptor I/O or multiplexed listeners. Those
features can observe an extra scheduler pass. Replay still records the
full dispatch sequence.

**Limits and cancellation.** The [runtime](../src/adamas_v2/native/scheduler/runtime.c)
reserves the lowest available ID until the enclosing scope releases it,
including after successful completion. A byte per ID identifies the
owning group. No frame is initialized or copied for that ID, and it
never enters the ready queue or waiter lists. The physical task array
remains fixed. Cancelling the worker stops the whole computation and
releases its nested groups. Races and cursors still charge each private
completion to the monotonic ticket counter. With cursors a second byte
per worker records unfinished private calls for atomic cancellation.
The order among observable completions is unchanged. A full task table,
exhausted ticket counter or full scope table still produces `LIMIT`.

### Private typed awaits

The [typed example](../spec/native/fixtures/hosted_scheduler/typed_elision.adm)
starts a sibling, then uses `match await forward(x)`. Inside `forward`,
`try await leaf(x)` propagates a narrower error into a wider domain.
Either call can succeed or fail. The sibling waits for a message from
the selected arm and remains joinable after the private scope closes.

The [compiler](../src/adamas_v2/native/scheduler/typed_await.cr) can
remove both launches in a root or a parallel worker. This uses the
same FIFO argument, native effect restrictions, depth bounds and
dispatcher size limit as private scalar awaits. Each admitted callee
takes only `Int32` or `Bool` parameters. Its body can use checked
operations, local bindings, branches, guards, lexical scopes, returns,
typed failures and further direct private typed awaits. A recursive
edge, an independent launch, a stored task, a channel operation or
another suspension in the callee defeats this proof. The same function
can still have a normal entry for other callers.

Arguments run once from left to right in the caller. A failed `try`
can therefore skip later arguments and the launch itself. The outcome
occupies fresh caller words. Child parameters and scratch start above
that range in the same physical frame. The compiler gives the child
its own locals, pattern bindings, failure type and lexical scope stack.
The original [failure lowering](../src/adamas_v2/native/scheduler/failures.cr)
remaps nominal tags and clears padding when widening an error. A normal
tail drains the child's scopes one turn at a time. Early return and
failure abort only its own scopes. Every exit resumes the caller at
one observation step. Frame overflow discards the candidate.

**Completion and observation.** The [runtime](../src/adamas_v2/native/scheduler/runtime.c)
reserves the lowest available task ID in creation order. The private
ID cannot escape. Its inert `AD_DONE` record has zero failure width
and a cleared observation bit, even after slot reuse. It never joins
a wait list, increments group liveness or runs on the queue. The owner
carries its outstanding work and completion ticket as above. Until
observation the outcome tag word stores this ID. Success writes the
entire result starting in the next word. Failure writes the original
payload and width in the reserved record.

The next turn executes the ordinary `ad_observe_join`. Only this
turn marks an error observed. Cancellation before failure leaves no
error. Cancellation between failure and observation exposes
`INVALID` with the child's ID at scope release. After observation the
caller can catch or propagate the error. A propagated error belongs
to its new producer and can itself be left unobserved. The existing
creation-order scan still selects the first unobserved failure in a
group. The original task table, 64-word frame limit and
[whole-run allocation proof](ADAMAS_SCHEDULER_CHANNELS_SDD.md#reproduction)
apply to the optimized dispatcher.

### Struct results

A [worker returning a struct](../spec/native/fixtures/hosted_scheduler/module_record_await/worker.adm)
uses the original nominal type, including its declaring module. Only
non-indexed records free of task and channel handles qualify. The
ordinary [expression lowering](../src/adamas_v2/native/scheduler/expressions.cr)
records each resolved constructor and stored getter by source node.
Check their operands recursively. A receiver with the same spelling
can still be a channel, task or descriptor operation.

A single expression can use the serial substitution rules above.
Otherwise a direct private call can use the child frame even without
siblings or a failure domain. A fallible result occupies one tag plus
the maximum of the success and error widths. An infallible result
occupies exactly its own width. Child temporaries start above that
range. On completion, snapshot all fields before reusing any scratch.
An infallible completion resumes the caller directly. A fallible one
keeps the separate observation turn and supplies the original widths
for padding. See the [frame and cancellation controls](FRONTIER_SDD.md#awaiting-struct-results-across-modules).

## Awaiting a task

In a scheduled `.adm` program, `await task` has the same behavior as
`task.join`. The launch site determines which operations can overlap.
This example uses the `plain` worker from the [timing test](../spec/native/fixtures/hosted_scheduler/awaiting.adm).

```crystal
scope do
  left = spawn plain(17, 7)
  right = spawn plain(23, 3)
  x = await left
  y = await right
  x + y
end
```

Both timers can run while the caller waits for `left`. Replay advances
7 ms. Moving `x = await left` above the second launch takes 10 ms. The
result is 40 in both cases. Waiting again reads the stored result until
the owning scope ends. Waiting for one task leaves its siblings running.

For a fallible task, use the [typed worker rules](#typed-worker-failures).
The two functions below use the same `decode` and `DecodeError` as above.

```crystal
def increment(x : Int32) : Int32 fails DecodeError no alloc
  job = spawn decode(x)
  n = try await job
  n + 1
end

fun recovered(x : Int32) : Int32 no alloc
  job = spawn increment(x)
  match await job
  when ok(n) then n
  when DecodeError::Invalid then 17
  when DecodeError::Bad(code) then code
  end
end
```

- For task waits, `await` accepts one handle. Its operand is evaluated once, even
  when both receiving a handle and waiting for it suspend the caller.
  For example, `match await handles.receive` consumes one message.
  The operand can also launch a child or register a continuation.
- Awaiting an infallible task yields its declared result. For a fallible
  task, `match await` must cover
  success and all errors. A fallible worker or continuation can use
  `try await` when its declared domain admits every error. A cancelled
  task, overflow and cleanup failures keep their run-wide statuses.
  Use `task.join_for(ms, fallback)` for a timed wait on a plain task.
- This is an ordinary direct call in the parser. Write `await(a) + b`
  or `(await a) + b` to add to the result. The spelling `await a + b`
  passes the entire sum as the operand. A worker or export named
  `await` disables the intrinsic in that program. Locals keep their
  ordinary meaning. Match guards must remain pure.
- The [lowering](../src/adamas_v2/native/scheduler/expressions.cr)
  uses the same wait and error observation steps as untimed join.
  Awaiting adds no task, callback, queue, or ABI field. The
  [whole-invocation proof](ADAMAS_SCHEDULER_CHANNELS_SDD.md#scope-of-no-alloc)
  checks the operand, the worker and every recovery arm.
- [Block input](#reading-a-block) is a separate operand form. It suspends
  the current reader directly and creates no task handle.

## First successful result

Use `Task.first_success` to wait for the first successful completion of
two to eight distinct tasks. For example, the worker below uses `decode`
from the preceding example. With `x == -1`, the primary reports
`DecodeError::Invalid` and the backup supplies 42.

```crystal
def choose(x : Int32) : Int32 fails DecodeError
  scope do
    primary = spawn decode(x)
    backup = spawn decode(41)
    try Task.first_success(primary, backup)
  end
end
```

- Call it inside a lexical task scope. All handles must have the same
  type and refer to direct children spawned by the caller in that scope.
  The compiler checks arity and types. The runtime checks identity, parent
  and group before cancelling anything. Aliases of a single task,
  grandchildren and tasks from another scope report INVALID.
- A race returns the winner’s declared value. For fallible tasks use an exhaustive
  `match` or a compatible `try`, just as for a fallible join. Each
  completed contender's declared error counts as observed. If they all
  fail, the first argument supplies its original typed error, regardless
  of completion order. A pending contender can still succeed. There is no
  implicit timeout, so a race can block or report DEADLOCK.
- The single dispatcher orders completions, including successes that
  preceded registration. Even when several descriptors are ready together,
  the first task to finish successfully wins. A zero result is a success.
- Before resuming the caller, the scheduler cancels the other contenders'
  live subtrees in one traversal, including descendants of completed
  losers. If all fail, it cancels all their remaining descendants. The
  winner's descendants and unrelated siblings retain their ordinary
  lifetimes. Completed results remain joinable until scope exit.
  Unobserved errors outside the contender set still report INVALID,
  including errors in a cancelled subtree.
- An externally stopped contender or a surviving joiner of a stopped
  loser reports CANCELLED. A failed descriptor close reports CLOSE and
  suppresses the result. Existing run errors take precedence. Cancellation
  cannot restore bytes already read or undo a write.

## Ordered task settlement

Launch independent requests before waiting for them. The
[regional query example](../spec/native/fixtures/hosted_scheduler/settled.adm)
uses three simulated requests. Their delays are 7, 3 and 5 ms. The second
request fails first. The following loop still visits the regions in launch
order because that is the order supplied in `tasks`.

```crystal
tasks = {first, second, third}
results = Task.all_settled(tasks)
i = 0
total = 0
while i < results.size
  match results[i]
  when ok(value) then total += value
  when RegionError::Unavailable(region, code) then total -= code
  when cancelled then total -= 1
  end
  i += 1
end
```

Within `scope`, pass a nonempty tuple, a fixed array of task handles or
positional arguments such as `Task.all_settled(first, second, third)`.
Supply direct children of the current scope with the same task type,
including the exact success type and error domain. Repeated handles repeat the row.
A cancellation before or during collection is a `cancelled` row. Other
tasks keep running. A scheduler error such as a failed close still ends
the invocation. Collecting observes every typed failure in the batch.

Input order describes the returned rows. It imposes no dependency on
when a sibling may start. Conversely, collecting in input order does
not establish that siblings are independent. In the [channel test](../spec/native/adamas_scheduler_local_steps_spec.cr)
the first task computes before sending and the second sends immediately.
The result values are `[1, 2]` while the shared channel delivers `[2, 1]`.
Giving one sender a longer uninterrupted turn can reverse those messages.
A collector cannot retroactively select a scheduling policy for tasks
that already started.

The result is a fixed-size, by-value array. Match a successful row with
`ok(value)`, a failure with its typed pattern or `error(reason)`, and a
stopped task with `cancelled`. Plain tasks have only success and cancellation.
The index must be an Int32. An invalid literal fails compilation. A dynamic
index outside the array returns INVALID with the index in detail. Each row
takes one tag word plus space for the larger of the success and failure
payloads. The array and live locals must fit in the existing 64-word frame.

## Results in completion order

Use `Task.as_completed` when the first answer can start useful work while
other requests are still in flight. For example, keep the same three
regional requests as above and record their original indices as they
finish. With the simulated delays the indices arrive in order 1, 2, 0.

```crystal
pending = Task.as_completed({first, second, third})
order = 0
total = 0
while pending.remaining > 0
  entry = pending.next
  order = order * 10 + entry.index
  match entry.result
  when ok(value) then total += value
  when RegionError::Unavailable(region, code) then total -= code
  when cancelled then total -= 1
  end
end
```

The constructor accepts the same nonempty, homogeneous task lists as
[`Task.all_settled`](#ordered-task-settlement). It snapshots the handles
without waiting. Call `.next` on a named cursor in the owning scope.
It waits only until one undelivered position has a terminal result.
The event holds a zero-based input index and a by-value settlement.
A failure or cancellation can arrive first. Reading never cancels a sibling.

The scheduler records each transition to success, failure or cancellation,
including before registration and while the reader is busy. The earliest
undelivered transition wins. Equal clock readings follow scheduler order.
Repeated handles share one transition and yield their positions in input
order. Each cursor delivers each position once. Copying a cursor copies
its current position set. The two copies advance independently without
restarting any task.

`.remaining` counts all undelivered positions, including those already
ready. Reading past zero reports INVALID with the original input count in
detail. A cursor carries task handles and cannot leave its scope. Both
registration and delivery check the direct parent and active scope.
Only delivery observes the corresponding typed failure. If the consumer
stops early, ordinary scope exit still drains the children and reports
any unobserved failure. Explicit early exits retain the usual
[scope cancellation rules](#structured-task-scopes).

The [channel example](../spec/native/fixtures/hosted_scheduler/completions.adm)
can finish only if the caller receives the failed request before releasing
the blocked request. A separate explicit cancellation produces the middle
event. The [storage bounds](ADAMAS_SCHEDULER_CHANNELS_SDD.md#transfer-invariant-and-bounds)
apply to the cursor, returned event and all live temporaries.

## Nested continuations

Use `.join` to wait here. Use `.then` to register work that can start as
soon as one dependency succeeds. The caller can continue launching tasks.
Each call returns a task, so callbacks can be chained directly. When
`job` produces 10, the three steps below produce 14, 42 and 43. Only the
last `.join` suspends the caller. An error or cancellation skips all
remaining success callbacks.

```crystal
job.then { |x| x + 4 }.then { |y| y * 3 }.then { |z| z + 1 }.join
```

A block can also open a new scope, launch independent requests and put
another callback on just one of them. Its result can feed a join, a race
or a batch.

```crystal
scope do
  fast = spawn service(10, 3, 0)
  slow = spawn service(100, 20, 0)
  downstream = fast.then do |value|
    scope do
      x = spawn service(value, 4, 1)
      y = spawn service(value, 7, 2)
      followed = y.then do |n|
        sleep_ms(2)
        n + value
      end
      x.join + followed.join
    end
  end
  slow.join + downstream.join
end
```

Here `service` waits the requested number of milliseconds and adds the
increment. The [executable version](../spec/native/fixtures/hosted_scheduler/continuations.adm)
uses `Task.all_settled` at both levels to handle cancellation explicitly.
The [client](../spec/native/fixtures/hosted_scheduler/continuations.c)
checks the same result of 133 under native execution and virtual time.

| Schedule | Work on the critical path | Virtual finish |
| --- | --- | ---: |
| Register callbacks immediately | max(20, 3 + max(4, 7 + 2)) | 20 ms |
| Wait for both regions before registering | max(20, 3) + max(4, 7 + 2) | 29 ms |
| Launch each request after the last join | 3 + 20 + 4 + 7 + 2 | 36 ms |

In the first schedule the fast region starts two independent requests at
3 ms. They finish at 7 and 10 ms. The nested callback completes at 12 ms.
The slow region continues independently until 20 ms. Collecting its row
first does not delay either callback.

- Register on a direct child of the current lexical scope. The callback
  takes one parameter of the success type and returns that type. It runs as a new
  sibling on the same FIFO queue, even if the source already completed.
  Each registration consumes one task slot. Open an inner `scope` for a
  nested group and finish it before returning the result.
- Registration copies local values and moves captured descriptors once,
  just like `spawn do`. The callback can suspend. There is no recursive
  dispatch on the completing task's stack and no detached callback.
- The failure domain is preserved. A typed failure skips the block and
  forwards the original payload. The final error still needs an observer.
  A callback may use `try child.join` with a compatible domain. An explicit
  `fail =>` belongs in a named worker with a declared `fails` clause.
- A stopped source stops its continuation without running the block.
  Collect it as `cancelled`. An ordinary join on a stopped continuation
  retains the run-wide CANCELLED rule. Cancelling a continuation does
  not cancel its source or observe a failure it never forwarded.

## Task lifetime and wait semantics

- `spawn do ... end` snapshots local values. Assignments in a child stay
  local. Copies of channel and task handles refer to the same run-local
  objects. `spawn produce(ch, n)` starts a declared `def` with typed
  arguments. Workers accept copyable message types and moved
  BorrowedInt32 descriptors.
  Named workers and exports produce the declared result through a final
  expression or explicit return. An empty arm of a final `match` cannot
  supply that result. An empty `spawn do` block or one ending with an effect
  such as `send` completes with zero. A local first bound inside a branch or loop stays
  in that scope. Initialize it before the branch to retain updates.
- `task.join` can be repeated. For plain tasks, `task.join_for(ms, fallback)`
  takes a fallback of the success type. Timeout returns its snapshot without
  cancelling the task. `task.cancel` is idempotent. Outside
  structured scopes it retains single-target semantics for unscoped children.
  Joining a cancelled task from a surviving task fails the run.
  A successful root return waits for every live
  task, including workers without a handle. The first run-wide failure
  stops the run and releases its descriptors.
- `yield_now()` hands control to the scheduler. `sleep_ms(ms)` waits for a
  monotonic deadline. All durations are nonnegative Int32 milliseconds.
  Zero permits an immediate transfer or a completed join, with no waiting.
  Fallback expressions are evaluated before the operation.
- `Channel(T).new` and `.new(0)` rendezvous directly. A capacity of
  1–64 adds a FIFO buffer. `ch.send(value)` waits for admission.
  `ch.send_for(value, ms)` returns a Bool. When it returns false the
  value is no longer available to any receiver. Waiting senders and
  receivers are served in registration order.
- `ch.close` is idempotent. Buffered values drain before a closed receive.
  An outstanding or subsequent send fails with CLOSED. `ch.receive` and
  `ch.receive_for(ms, fallback)` fail on drained closure.
  `ch.receive_or(fallback)` waits for a value or drained closure.
- `Channel.select(a, b)` and `Channel.select_for(ms, fallback, a, b)`
  receive from 1–8 distinct channels of the same type. Duplicate handles are rejected before
  consuming anything. A choice rotates its starting arm when multiple arms
  are ready, including closed arms. A selected drained arm fails with
  CLOSED. `Channel.selected` is per task, initially -1, then the zero-based
  arm of the last receive, or -1 on a timeout or closed fallback. An
  ordinary receive has arm zero. Only one arm can commit per operation.
  An intervening single receive leaves the rotation cursor intact.
  A separate send/receive `select` statement is outside this profile.

## Descriptor ownership

A `BorrowedInt32` parameter borrows the **slot** during admission. Its
content is a descriptor offered for transfer. The host supplies distinct,
valid, aligned, writable slots, disjoint from the result and with exclusive
access to each descriptor. Each descriptor must already have `O_NONBLOCK`
set and must admit a zero-time poll and every statically required direction.
A slot used for both directions requires read/write access. An unused slot
retains the readable default. Requirements propagate through child tasks,
including across recursive worker calls. The host must never close,
replace or change the flags of a transferred descriptor.

### Batch admission

The exported signature determines the number of descriptor slots. Scalar
parameters do not count. For a nonempty set the scheduler validates each
slot and its access flags, then issues one zero-time `poll` on Darwin or
`ppoll` on Linux. The watch array and checked slot pointers use bounded
automatic storage. The compiler checks the literal count and timeout in
the unoptimized IR separately from the scheduler's later waits. Zero
descriptors require no admission poll. Scripted replay uses its own plan.

The scheduler checks every returned watch for `POLLNVAL` before replacing
any caller slot with `-1`. Darwin can report this for an open device.
An invalid watch returns `AD_INVALID` with `EBADF`. A failed syscall
has no usable watch results. Clear every result and retry on `EINTR`,
otherwise return `AD_IO` with the kernel error. A system limit that
rejects the complete array is a batch error. Readiness, hangup and error
events leave the actual transfer outcome to the corresponding I/O operation.

If a later slot fails validation, first probe the already validated
prefix one descriptor at a time in slot order. An earlier watch error
takes precedence over the saved validation detail. A rejected call
leaves all slots and descriptors with the caller. The root starts
only after the entire transfer succeeds. No readiness observed during
admission enqueues a task or changes the order of later waits.

### Persistent readiness queues

The [reactor](../src/adamas_v2/native/scheduler/reactor.c) belongs to
one scheduler invocation. Admission is unchanged. The first parked
descriptor creates a queue. Immediate transfers, timer-only waits and
scripted replay need no queue. There is no global registry or polling
thread. A long-lived service keeps the invocation alive across requests.

* Linux uses level-triggered [epoll](https://man7.org/linux/man-pages/man7/epoll.7.html).
  One registration per descriptor combines the current read and write
  directions. Darwin uses one [kevent filter](https://developer.apple.com/library/archive/documentation/System/Conceptual/ManPages_iPhoneOS/man2/kqueue.2.html)
  per direction without `EV_CLEAR`. A direction change retags the set.
  Darwin updates and waits on a queue all use `kevent64`. A zero
  remaining budget, including an expired timer, requests
  [immediate polling](https://github.com/apple-oss-distributions/xnu/blob/main/bsd/man/man2/kqueue.2)
  with no timespec. A positive budget still uses a finite timeout.
  A wait without a deadline passes zero flags and a null timeout.
  Changing the time spent in the kernel can change the set of ready
  sockets at the next sample. The scheduler still observes every
  required boundary and resolves a given batch in the same order.
* Gather parked transfers and listener arms in task-slot and arm order.
  Reconcile changed subscriptions before reading the remaining timer
  budget. During zero-time checks an inactive descriptor can stay
  registered. Before sleeping on the queue remove dormant directions.
  Every result buffer holds all possible registrations, including dormant
  ones. A timer with no current I/O watches uses the existing null poll.
* Fold one kernel batch into two bit sets. A hangup, error readiness or
  end-of-stream hint permits a transfer attempt, including reads of bytes
  buffered before EOF. Only the original ordered watch pass may advance
  transfers or mark listener arms. A repeated readiness event cannot
  enqueue a task twice. The existing listener cursor arbitrates simultaneous
  sources. Actual arrival times can change which events share a batch.
* Each registration carries a 58-bit increasing serial and a six-bit
  descriptor index. Exhaustion reports `AD_LIMIT`. Compare against a
  currently registered tag before using it. A transfer of ownership or
  cancellation retires the registration before handing off or closing
  the descriptor, even if a host duplicate holds the file description
  open. No event identifies a recyclable task slot. The final sweep
  closes the remaining queue once after checking task observations and
  user descriptor cleanup. Never retry a failed close.
* A failed change can leave a partially updated set. Close that queue.
  An interruption returns to the scheduler to recompute readiness and
  deadlines. An interrupted wait can reuse the unchanged queue.
  On unsupported registration (`EPERM` from Linux or `ENOTSUP` from
  Darwin), use the ordered poll path for the rest of this invocation.
  An invalid owned number is lost. Other creation or I/O errors, including
  resource exhaustion, are observable through `AD_IO` and `detail`.
  Queue close errors follow the existing first-error and `cleanup` rule.

The run holds two masks, a serial, a queue number and one tag per
descriptor in the signature (32 + 8 × count bytes on the checked ABIs).
Only the tags of active registrations are initialized. The 65,536-byte
run cap still applies. Event buffers use separate bounded automatic
storage. The Darwin output array reserves two 48-byte events per
admitted descriptor, up to 6,144 bytes for 64 descriptors. This is
2,048 bytes more at full capacity than the former 32-byte layout.
The queue consumes a kernel descriptor and kernel memory.
The closed `no alloc` contract concerns user-space execution of the
generated export. See the [ABI checks](ADAMAS_SCHEDULER_CHANNELS_SDD.md#darwin-kernel-calls-and-trust-boundary)
and the [socket and adversarial tests](../spec/native/adamas_scheduler_reactor_spec.cr).

### Byte transfers

A task can call `slot.await_bytes(width)` repeatedly. Width is 1–3 bytes,
decoded as an unsigned big-endian Int32. Clean EOF returns -1. Truncation
reports SHORT with the number of bytes already consumed. EAGAIN parks the
reader with its partial prefix. Each dispatch reads at most the remaining
width. The [two-reader example](../spec/native/fixtures/hosted_scheduler/race.adm)
transfers one descriptor to a child and another through a second generation,
selects the first available message and cancels the waiting reader.

A task writes a big-endian word with `slot.await_write(value, width)`.
The Int32 value must fit the unsigned width of 1–3 bytes. Completion
returns the byte count. Invalid widths and out-of-range values fail with
INVALID before writing that word. After a short write the task retains
the remaining suffix. EAGAIN or EINTR returns control to the scheduler.
A full pipe can wait for POLLOUT while another task runs or cancels the
writer. Bytes already sent remain visible on cancellation or error.
The exported C prototype labels each slot with its required access.
The caller owns SIGPIPE policy. To receive IO with EPIPE on a broken
pipe the host must prevent the default signal termination. The scheduler
never changes process signal dispositions. See the [duplex example](../spec/native/fixtures/hosted_scheduler/writing.adm).

### Owning a byte buffer

For a standalone hosted program on macOS ARM64, choose the allocating
form when the required capacity is known only at run time. A worker can
propagate both input and output errors with `try`.

```crystal
async def forward(feed : BorrowedInt32, sink : BorrowedInt32, n : Int32) : Int32 fails (AllocationError | ExactReadError | WriteError)
  bytes = try await feed.read_exactly(n)
  try await sink.write_all(bytes.slice)
end
```

| Expression | Successful `ByteBuffer` | Additional I/O failures |
| --- | --- | --- |
| `ByteBuffer.new(n)` | Capacity `n`, initial size zero | None |
| `text.encode` | All UTF-8 bytes, capacity at least one even for empty text | None |
| `data.copy` | All bytes of an initialized byte array or tuple | None |
| `format(value)` | UTF-8 representation of a number or string, capacity at least one | None |
| `await feed.read(n)` | First available prefix up to `n` bytes, empty at clean EOF | `ReadError::Failed(code)` |
| `await feed.read_exactly(n)` | Exactly `n` initialized bytes | `ExactReadError::End`, `Truncated(got)` or `Failed(code, got)` |

Each operation checks a positive `Int32` size before allocation and reports
`AllocationError::InvalidSize(n)` or `AllocationError::OutOfMemory(n)`
before consuming input. A failed allocating read releases its storage
before publishing the error. To inspect a partial prefix, supply a buffer
to [`read_exactly_into`](#reading-exactly-n-bytes) instead. Both `_into`
calls also accept a live `ByteBuffer`. Their existing error rules apply.
The host still supplies nonblocking descriptors and owns `SIGPIPE` policy.

[String encoding and byte copying](ADAMAS_STDLIB_SDD.md#encoding-text-and-copying-bytes)
and [formatting](ADAMAS_STDLIB_SDD.md#formatting-numbers-and-strings)
also produce owners or replace the prefix of caller storage. Each
conversion and its prefix update occupy one scheduler turn. The
receiver or the value in `format_into(dst, value)` can suspend before
that turn. Recheck the destination after evaluating the input. No
pointer travels in a task word or survives a yield.

- Bind a fresh local with `try` or handle `match` with a separate,
  unguarded `when ok(bytes)`. Read `bytes.size` and `bytes.capacity`.
  Only the initialized prefix supports indexing, read-only slices,
  synchronous decoders and `write_all`. A live view excludes refill,
  move and release through its final use.
- `next_owner = bytes.move` renames the unique owner. Inside a scope,
  [`take(bias, bytes.move, gate, mode)`](../spec/native/fixtures/hosted_scheduler/owned_transfer.adm)
  transfers it to a named worker with one `ByteBuffer` parameter.
  The launch commits ownership after admission, before another task
  can run. Failed admission leaves cleanup with the parent. Neither
  move copies payload bytes. A consumed name cannot be used again.
- `bytes.release` ends ownership early. Otherwise the defining block,
  task completion, failure, cancellation or run teardown releases it.
  A worker can forward an owned parameter to another worker in a
  nested task scope. A task may use a
  static store or owned storage. Successive `try` bindings can own
  several independent buffers. An allocating `match` binds another
  buffer only in its successful arm. [G6d](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#g6d-multiple-owners-and-field-moves)
  permits moving a field or a whole generic struct. Direct reads and
  byte views require no `.borrow`. A view protects its own buffer
  through its last use. [G6f](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#g6f-conditional-moves-and-drop-at-joins)
  permits a move or release in an `if`, `unless` or `match` arm in
  the same task scope and loop iteration. Only a field still owned on
  every continuing path is usable afterward. A field retained on some
  paths reserves its slot for guarded cleanup. A move to an arm-local
  name makes the arm responsible for dropping it.
  [G6g](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#g6g-ownership-across-loops-and-scopes)
  admits a move across a scope or loop boundary. Normal and cancelled
  scope exits join independently. Each loop exit includes the possible
  zero-trip path and all breaks. A literal unconditional loop exits only
  by a jump. Each handler and each `next` must leave all outer owners
  in their entry state if execution can return to the loop head.
  [G6h](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#g6h-reinitializing-a-moved-field)
  allows filling a definitely vacant field with `pair.left = tmp.move`
  or `pair.left = try await feed.read_exactly(n)`. The field keeps its
  slot across iterations. An extracted local can require an additional
  descriptor. A failed read cannot publish a new owner. On each exit,
  drop only registered owners in reverse registration order.
  [G6i](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#g6i-reinitializing-an-owning-subtree)
  extends this to nested owning fields. A whole move changes the drop
  order in one dispatch. Constructor arguments can suspend and hand off
  fields. After the last argument succeeds, one dispatch drops just the
  old survivors, rehomes all new descriptors and writes the metadata.
  Cancellation before that step cleans up the actual registrations.
  [G6j](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#g6j-reinitializing-a-local-owning-structure)
  uses the same dispatch for a complete local replacement. A task
  can transfer an owner to a worker, then restore its own local while
  the worker still holds the old payloads. The original binding keeps
  its frame words and lexical scope. The worker has separate storage.
  [G6k](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#g6k-whole-structure-initialization-after-conditional-moves)
  permits one complete assignment after different branches transfer
  different fields. Every continuing path must leave a vacancy. The
  compiler keeps conditional slots for cleanup and charges their
  possible capacities. The existing drop mask visits only registered
  survivors, in reverse registration order, before publication.
  [G6l](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#g6l-conditional-restoration-of-nested-structures)
  checks this condition per nested destination. A moved parent blocks
  all descendant writes. Committing a child clears proofs that used
  its slots and leaves independent siblings untouched.
  [G6m](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#g6m-last-uses-in-nested-loops)
  binds `break` and `next` to the nearest loop, iterator or listener
  when computing loan ends. Only a nested task scope redirects
  `scope.cancel`. All arms of a listener still share its loop head.
  [G6n](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#g6n-loans-under-shadowing)
  distinguishes match and block bindings from an outer loan. An
  inner name can hide a view during a handler while the next delivery
  or a jump still needs the original bytes.
  [G6o](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#g6o-last-uses-across-task-scope-exits)
  follows final returns and loop jumps through task scopes. A local
  cancellation can bypass a return and resume after the scope. A
  nested scope catches its own cancellations. Explicit loop targets
  and the original cleanup sequence stay in force.
  [G6p](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#g6p-reachable-loan-uses)
  tracks the exits of reachable statements. A return can end a list
  with a dead suffix. It cannot erase an earlier cancellation, a
  sibling event handler or the zero-delivery path of an iterator.
  [G6q](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#g6q-known-local-values-in-loan-analysis)
  uses scalar facts at individual reads. An initial loop condition
  can prove zero iterations. Otherwise invalidate all body writes
  before the repeated test and all sibling handlers. A cancelling
  scope also invalidates its writes. Child assignments stay local.
  [G6r](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#g6r-branch-facts-in-loan-analysis)
  refines Boolean conditions and signed bounds on each branch and
  in a short-circuit operand. A loop body inherits its entering
  condition after invalidating writes. A break can reach the exit
  without failing that test. The scheduler emits the original tests.
  [G6s](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#g6s-relations-between-locals)
  follows comparisons between locals and their copies. A write
  invalidates both directions of each affected relation. A join
  admits every outcome from every continuing path.
  [G6t](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#g6t-stored-boolean-origins)
  tracks a saved Boolean condition per frame. Writes and binding
  changes invalidate dependent proofs. A join needs agreement on
  the defining occurrence. Only the analysis follows the link.
  Other tasks choose independently. Captures, copies, channel payloads,
  task results and C exports of the owner are outside this profile.
- [`adamas explain`](FRONTIER_SDD.md#explaining-scheduled-programs)
  reports the allocating read, its success type and its error union.
  `run_bytes` covers scheduler state. [Heap budgets](FRONTIER_SDD.md#live-byte-buffer-budgets)
  charge requested capacity through a read, a handoff and the new
  owner's lifetime. A short read can leave most of that storage unused.
  Use caller-supplied storage for `no alloc`, modules, Linux and replay.
  No allocating fallback is permitted when the fixed pool is exhausted.

### Writing a complete view

Use `write_all` to send an initialized read-only `Bytes` view from
the current task. A view can cover the entire input, a subrange or an
empty prefix. A task can read and write through the same duplex slot.

```crystal
async def echo(io : BorrowedInt32) : Int32 fails (WriteError | ExactReadError) no alloc
  buffer = StaticArray(UInt8, 2).uninitialized
  n = try await io.read_exactly_into(buffer, 2)
  try await io.write_all(buffer.slice(0, n))
end
```

- Use `try await` to propagate the error or `match await` to handle it.
  `ok(count)` always gives the full size of this view, including zero.
  An empty view checks ownership and bounds, then queues success without
  a write, readiness wait or replay event.
- `WriteError::Failed(code, sent)` records the target errno and the bytes
  accepted by the local write calls in **this invocation**. It says nothing
  about delivery to the remote application. A zero return with data left
  maps to `EIO` to prevent a no-progress loop. The read buffer retains its
  original initialized prefix. If the protocol permits retry, pass
  `view.slice(sent)` to send only the remaining bytes. A named view
  continues to exclude refill. A visible user-defined `WriteError`
  shadows the intrinsic and cannot authorize this operation.
- A short write, `EINTR`, `EAGAIN` or `EWOULDBLOCK` leaves the task
  parked. Each attempt resolves the checked offset from the current
  buffer base and writes at most once. Pool compaction can relocate the
  reservation between attempts. The task saves only an offset, length
  and progress in existing transfer fields. The transfer stores no
  extra pointer or second payload buffer. Each terminal outcome initializes four words
  before one FIFO wake. Propagating a worker failure retains the usual
  [observation rules](#typed-worker-failures).
- Cancellation closes the owned slot. A peer can still see some or all
  of the bytes. A cancelled settlement carries no count. Lost descriptors
  (`EBADF`), ownership or bounds violations, reactor and cleanup failures
  retain their run-wide status. A bad replay expectation yields INVALID
  with the event index even after earlier bytes matched.
- Keep `O_NONBLOCK` set for the whole call, including through any aliases
  of the open file description. The host owns `SIGPIPE` policy. With the
  default signal action a closed pipe can terminate the process before
  the task sees `EPIPE`. The export never changes that policy.

See the [native and replay client](../spec/native/fixtures/hosted_scheduler/write_all.c),
[parked writer](../spec/native/fixtures/hosted_scheduler/write_move/main.adm)
and [retry, mixed-batch and duplex tests](../spec/native/adamas_scheduler_write_contract_spec.cr).

### Reading a block

```crystal
fun sum_block(socket : BorrowedInt32) : Int32 no alloc
  buffer = StaticArray(UInt8, 4096).uninitialized
  n = await socket.read_into(buffer)
  total = 0
  i = 0
  while i < n
    total += buffer[i]
    i += 1
  end
  total
end
```

Use a nonblocking stream socket or pipe. The [compiler](../src/adamas_v2/native/scheduler/read_buffer.cr)
checks read access and moves the descriptor into its worker under the
usual ownership rules. Each attempt issues at most one read. EAGAIN,
EWOULDBLOCK or EINTR leaves the task parked. A positive count completes
the wait immediately, even for a single byte. Zero means EOF. Read errors,
lost descriptors and cancellation use the ordinary scheduler paths.

For records delimited by LF, CRLF or a single byte, use
[streaming records](ADAMAS_STDLIB_SDD.md#streaming-records). Their
awaited blocks reuse this read and readiness path. The task keeps
partial progress across waits and yields only complete payloads.
For larger payloads, [fragment loops](ADAMAS_STDLIB_SDD.md#record-and-csv-fragments)
use the same readiness, FIFO and cancellation paths. A refill resumes
at the scanner. Its nine frame words hold the outcome, completion flags
and parser state. Only buffer offsets survive a turn, so a live loan
can follow the task's buffer through pool compaction.

`await feed.read_into(buffer)` requests the full capacity. For a framed
stream use `await feed.read_into(buffer, limit)` to leave the next frame
on the stream. The [example](../spec/native/fixtures/hosted_scheduler/framed_regions.adm)
reads a two-byte length with `await_bytes(2)`, caps the remaining length
at 256 for each block and subtracts the actual count. A short read can
still require another iteration. An empty frame needs no block read.

The optional Int32 limit is evaluated once. Descriptor ownership must
still hold after evaluating it. A limit outside `1..capacity` reports
INVALID with that limit in `detail` before the block read consumes any
input. A parked read keeps its limit across retries. Only the returned
prefix becomes readable, in both native and replay execution.

A task can declare one such buffer in a fresh local. The literal capacity
is 1–16,384 bytes, subject to the [shared pool budget](ADAMAS_SCHEDULER_CHANNELS_SDD.md#transfer-invariant-and-bounds).
A maximum-size buffer leaves space only for zero-capacity channels
and tasks without additional pool storage. Smaller buffers reserve
only their rounded word count. The binding occupies no scalar frame
words. The read result occupies one. The buffer cannot be copied, captured, returned or
sent. A child may declare its own buffer. The binding is lexical. The
reservation lasts until the task finishes or is cancelled. Re-entering
the declaration in a loop reuses the storage and invalidates the previous
contents. An ordinary by-value static array retains its own typing and
indexing rules.

`n` is an Int32. `buffer[i]` takes an Int32 index and yields a byte
widened to Int32 (0–255). Only indices in `0...n` are readable after
the latest block read. Reads before input, after EOF or beyond a shorter
replacement prefix fail with INVALID and the offending index in detail.
Other tasks can run during processing. The [pool](ADAMAS_SCHEDULER_CHANNELS_SDD.md#transfer-invariant-and-bounds)
may move a live buffer between steps. A parked read holds only its
descriptor ID and task state.

### Reading exactly n bytes

Use `read_exactly_into` when the protocol requires a complete field.
This worker decodes a two-byte length. Its caller can handle a failed
stream without losing other tasks' results.

```crystal
async def read_length(feed : BorrowedInt32) : Int32 fails ExactReadError no alloc
  buffer = StaticArray(UInt8, 2).uninitialized
  n = try await feed.read_exactly_into(buffer, 2)
  buffer[0] * 256 + buffer[n - 1]
end
```

Use `match await feed.read_exactly_into(buffer, n)` for local recovery
or `try await` in a worker whose failure set includes `ExactReadError`.
Match success explicitly and cover the errors with patterns or `else`.

| Pattern | What happened | Readable bytes |
| --- | --- | --- |
| `ok(count)` | Read exactly `count == n` bytes. The next byte stays in the stream. | `0...n` |
| `ExactReadError::End` | EOF before the first byte of this call. | None |
| `ExactReadError::Truncated(got)` | EOF partway through this call. | `0...got` |
| `ExactReadError::Failed(code, got)` | A non-retry read error with target errno `code`. | `0...got`, possibly empty |

Both fields are `Int32`. Progress starts at zero on every call. After a
short frame the stream has already advanced by `got` bytes. Retrying the
whole field would lose its alignment. The [prefix test](../spec/native/fixtures/hosted_scheduler/exact_prefix.adm)
checks the remaining view after replacing an eight-byte buffer. A live
slice prevents a refill. A task cannot transfer the descriptor while
evaluating the count and then start a read on it.

The count must be an `Int32` in `1..capacity`. Out-of-range counts fail
with INVALID before any transfer. Check a length from the wire before
using it as a count. The [regional collector](../spec/native/fixtures/hosted_scheduler/exact_regions.adm)
turns zero and oversized frames into `FrameError::InvalidLength` so a bad
header affects only its own worker. Lost descriptors (`EBADF`) yield LOST
and are never closed by cleanup. Invalid ownership, reactor, clock and
cleanup failures retain their run-wide status. A plain `read_into` still
returns one available prefix and zero at EOF. Packed reads and writes
also keep their existing error behavior. A run-wide error can preempt
a queued typed handler in the same poll batch. A failed read gives no
assurance that a reply can be written. Avoid writing to a reset socket.
The host remains responsible for `SIGPIPE` handling.

Each attempt issues at most one nonblocking read for the remaining bytes.
Partial progress, `EAGAIN`, `EWOULDBLOCK` and `EINTR` leave the reader
parked. The [runtime](../src/adamas_v2/native/scheduler/runtime.c) resolves
the current pool offset again on every attempt. Termination publishes
the new readable length and four initialized outcome words, including
padding, then queues the task once. A direct operation creates no child
and needs no separate observation turn. A worker that propagates the
failure follows the usual [observation rules](#typed-worker-failures).
Cancellation releases a parked reader's storage and descriptor. It
cannot erase a completed worker error.

The [four-stream example](../spec/native/fixtures/hosted_scheduler/exact_regions.adm)
uses the operation twice per frame. The [module example](../spec/native/fixtures/hosted_scheduler/exact_compact/worker.adm)
combines `FrameError` with `ExactReadError`. The type is intrinsic to
scheduled Adamas. A visible user declaration of the same name shadows
it and cannot authorize an exact read.

### Borrowed byte slices

A synchronous decoder can take a read-only `Bytes` parameter. The
spelling `Slice(UInt8)` denotes the same view in this position. This
example sums exactly the bytes returned by a single read, including the
empty prefix at EOF.

```crystal
def sum(bytes : Slice(UInt8)) : Int32 no alloc
  total = 0
  i = 0
  while i < bytes.size
    total += bytes[i]
    i += 1
  end
  total
end

fun read_sum(feed : BorrowedInt32) : Int32 no alloc
  buffer = StaticArray(UInt8, 256).uninitialized
  n = await feed.read_into(buffer)
  view = buffer.slice(0, n)
  sum(view)
end
```

| Expression | Meaning |
| --- | --- |
| `buffer.slice` | The initialized prefix of the most recent read, initially empty |
| `buffer.slice(start)` | The suffix beginning at zero-based `start` |
| `buffer.slice(start, count)` | Exactly `count` bytes starting at `start` |
| `view.slice(start, count)` | A range relative to the view, with the same optional arguments |
| `view.size` | The view's length in bytes as Int32 |
| `view[i]` | A byte widened to Int32, from 0 through 255 |

Offsets, counts and indices are Int32. The end is a valid offset for an
empty range. It is never a valid index. An invalid range or index stops
the run with INVALID and the offending offset, count or index in
`detail`. A subslice cannot extend past its parent, even if that byte
exists in the backing buffer. The [runtime](../src/adamas_v2/native/scheduler/runtime.c)
checks the remaining length before adding offsets.

A [named view](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#g6e-inferred-loan-ends)
protects the buffer through its last use. Use a fresh local for each
view. After `n = sum(view)`, a new read can refill the same buffer if
no view of those bytes will be used again. A match binding that hides
a name cannot invalidate a later use of the outer view. A loop must
preserve views needed on the next iteration. A temporary passed to
`sum(buffer.slice)` ends at the call. Once an argument borrows the
buffer, later arguments cannot refill it, even across an `await`.
Both the [two-view decoder](../spec/native/fixtures/hosted_scheduler/slice_reports.adm)
and the [lifetime checks](../spec/native/adamas_scheduler_slice_contract_spec.cr)
illustrate these rules.

The [compiler](../src/adamas_v2/native/scheduler/synchronous_helpers.cr) lowers
a direct call to a synchronous `def` in the current file or an
[explicitly imported module](FRONTIER_SDD.md#borrowed-slices-across-modules). It
passes two frame words per view, an offset relative to the buffer and a
length. No input bytes are copied at a call. The helper can loop, call
other slice helpers and return a self-contained value. It runs on the
caller's task, with ordinary FIFO turns and cancellation points. It
cannot schedule other work, accept handles or descriptors, declare a
new read buffer or recurse. In a
[value module](FRONTIER_SDD.md#exported-value-types-and-errors) it can
declare `fails`. Its caller must match or propagate the tagged result.
Returning a failure leaves only the helper frame. If a worker propagates
it, the usual task observation and cleanup rules apply. All live slots must fit the
64-word task frame. The compiler bounds expansion at 256 helper bodies
per program, including checks of unused definitions. Programs declaring
a slice helper keep the regular scheduler for immediate awaits.

To move `sum` out of the example, put `export def sum` and its body in
`sums.adm`. Add `import "./sums"` before `fun read_sum` in the root.
The caller still writes `sum(view)`. In a slice-only graph each dependency
function takes a `Bytes` or `Slice(UInt8)`. A value module can export a concrete struct,
enum, alias or fallible helper and pass ordinary values without a slice.
An exported async worker can own a buffer in another module and call
these helpers synchronously. Its parameters cannot borrow a slice.
Keep the C entry in the root. Import the module defining each public
signature type directly. All files compile together with
the whole-run `no alloc` checks enabled. Replay requires an explicit
`no alloc` entry. The single-file `--scheduler-profile` source map
cannot represent imported instructions and is refused for this graph.

A view can survive a wait in the owning task. The shared pool can move
the bytes when another task exits. Each access resolves the owner's
current buffer location. A view cannot be written through, returned,
captured by a task or continuation, stored in an aggregate, sent over a
channel or passed across the C boundary. A slice parameter does not
make a general by-value `Slice` layout available.

### Decoding a C borrow or a stream

The [decoder module](../spec/native/fixtures/hosted_scheduler/shared_decoder/decoder.adm)
declares an offset record, two field errors and an invalid-offset error.
The same function runs
in the [synchronous C entry](../spec/native/fixtures/hosted_scheduler/shared_decoder/from_c.adm)
and the [stream entry](../spec/native/fixtures/hosted_scheduler/shared_decoder/from_stream.adm).

```crystal
export def u16_be(bytes : Bytes, position : ByteOffset, error : DecodeError) : Int32 fails DecodeError no alloc
  offset = position.value
  if offset < 0
    fail => DecodeError::InvalidOffset
  end
  if bytes.size < 2 || offset > bytes.size - 2
    fail => error
  end
  bytes[offset] * 256 + bytes[offset + 1]
end
```

The guards make `offset + 1` representable even for the largest
admitted input. Both byte loads widen to `Int32`. For a short field the
example caller selects `DecodeError::Header` or `DecodeError::Body`.
A negative offset always yields `InvalidOffset`. More input cannot fix it.
The caller must match or propagate failures. Only the fixture translates
these cases to −1, −2 and −4 for integer output. The stream uses the
actual prefix on EOF, including a zero-length view at `End`. A transport
failure takes a separate path (−3).

A synchronous module root can declare one leading `BorrowedBytes`,
followed by zero or more `Int32` parameters, with an explicit `: Int32 no alloc`
result. Its C header expands that first argument to `const uint8_t *`
and `uint64_t`. It returns a scheduler status and takes a final result
pointer. The older single-file scalar `UInt32` export keeps its direct
return ABI. Moving it to this module API requires an explicit signature
and C caller change. An import cannot silently switch the result ABI.

- The host lends readable, initialized bytes that remain stable for the
  call. The compiler cannot establish whether an arbitrary C address is
  mapped. A null pointer with zero length represents an empty view.
- Admission rejects a null nonempty input, a length above `Int32::MAX`,
  a wrapping address range, a missing or misaligned result pointer and
  overlap with the result. Only `INVALID_ARGUMENT` (−1) leaves the
  result untouched. Ignore all of its fields on that status. Every other
  return writes a fresh result. For example, a bad subrange during
  execution returns `INVALID` (5) with the offending value in `detail`.
  Read `value` only on `OK`.
- `input.slice` borrows the range. Each checked load resolves the
  offset against the call's base pointer. Only the two view words pass
  between functions. The call never retains the pointer, starts tasks,
  admits descriptors or suspends. Replay belongs to the stream entry.
  Host and stream share the same restrictions on view escape.

### Forward one word with a read timeout

```crystal
fun relay(source : BorrowedInt32, sink : BorrowedInt32, ms : Int32) : Int32 no alloc
  reader = spawn do
    source.await_bytes(2)
  end
  word = reader.join_for(ms, -2)
  if word < 0
    reader.cancel
    return word
  end
  sink.await_write(word, 2)
end
```

The worker owns the input. The root keeps the output and starts writing
only after receiving a complete word. A successful run returns 2 for a
forwarded word, -1 for clean EOF or -2 for a timed-out join. The explicit
cancel releases a pending reader. A timeout cannot put a consumed prefix
back into the stream. An incomplete word at EOF reports SHORT
through the C status. The deadline applies to the join. A blocked output
can still wait indefinitely. A timeout makes the task runnable and does
not promise a wall-clock upper bound on when it will next run.

### Descriptor lifetime

Using a captured slot for I/O in a block moves ownership at spawn. Supplying a
descriptor to a named worker also moves it. The compiler tracks descriptor
slots separately from values. It rejects duplicate moves, use after move,
copying into a local and transfers in conditional or repeated paths. A
child may transfer a descriptor it owns again. The runtime checks the
entire transfer mask before publishing the child. The last owner releases
each descriptor on completion, cancellation or failure. Ownership is
cleared before close, including on EINTR. A reported EBADF or POLLNVAL
invalidates the number without another close. An external close followed
by immediate reuse can evade detection and violates the host contract.

The existing [resumable reader and pump driver](ADAMAS_SCOPE_CLEANUP_SDD.md#native-event-loop-for-resumable-readers)
retain their independent ABI and typed error model. The scheduler uses
its own run-wide statuses. It does not drive host-owned pump states.

## Execution and ABI

The [compiler](../src/adamas_v2/native/scheduler/program.cr) selects the
experimental profile after source sealing and effect classification.
Checked declaration nodes are identified during lowering. The existing
project macro admission must pass before code generation. The compiler
lowers supported statements into numbered steps,
reserving scratch locations through the consuming instruction even when an
operand suspends. An operation installs its successor before parking.
The [runtime](../src/adamas_v2/native/scheduler/runtime.c) runs one step
per ready turn. A single task state and registration ticket cover every
arm of a [channel choice](../src/adamas_v2/native/scheduler/channels.c)
or a [mixed listener](#listening-to-multiple-sources).
Changing state removes all losing waits, including on cancellation.
A blocking wait requires both an empty runnable queue and no immediately
dispatchable listener. Interrupted waits
recompute the remaining absolute deadline. Due timers expire before the next
task can commit a send, including when a wait returns readiness at the deadline.
Ordinary waits due in one expiry pass enter the ready queue in task
creation order. Mixed listeners arbitrate their own timers alongside the
other ready sources after the readiness sample.
A relative wait can finish late after system sleep even though the protected
clock counts time asleep.

Each invocation starts with fresh queues, channels, timers and ownership
tables. A completed or failed invocation leaves no scheduler state for the
next call. The limits per run are 64 task identities including the root,
64 channels, 64 descriptors, 64 open scopes and a shared 4,096-word pool
for FIFO messages and read buffers. Each task can use up to 64 32-bit
words for locals including temporaries and 64 for a suspended message.
[Static scheduler storage](FRONTIER_SDD.md#static-scheduler-storage)
can reserve less stack space for a closed `no alloc` invocation when
the selected dispatcher proves a smaller bound. Unscoped identities last
until the run ends. Within a scope
even joined and stopped tasks occupy their slots until scope exit.
A full frame is a compiler diagnostic. Exceeding dynamic capacities
reports LIMIT. This is single-threaded cooperative concurrency with bounded
storage. There is no guarantee of termination for an infinite runnable
task or an idle external reader or writer without a deadline or cancellation path.

The [backend](../src/adamas_v2/native/scheduler/backend.cr) embeds the C11
runtime in the compiler and emits helpers and checked operations from
the sealed syntax tree. The manifested clang emits LLVM IR. The existing
LLVM verifier, optimization, code generation and staged publication paths
produce the executable or `scalar_export.h` and `scalar_export.o`.
There is no separately installed scheduler library. Darwin exports use the existing header
and system symbol probes. Linux checks the freestanding header and reserves
common host names. The integrator must check the final host namespace.
The runtime reserves `ad_` and the status prefix `AD`. The current profile supports typed
locals, checked Int32 addition, subtraction and multiplication, comparisons,
short-circuit Bool expressions, conditionals, loops and guarded enum matches.
General methods, shared mutable captures and cross-unit workers remain
outside this profile. The protected runtime uses direct XNU or Linux
kernel calls. Its [object checks and deployment assumptions](ADAMAS_SCHEDULER_CHANNELS_SDD.md)
apply to the scheduled `no alloc` invocation only.
Existing effect and contract checks retain precedence.

For `total`, the C caller passes an Int32 and a writable, aligned
`struct total_result *`. The function returns an Int32 status. Inspect
`out->value` only on TOTAL_OK. A null, misaligned or overlapping argument
can fail before writing the result. After admission, `detail` records the
first failure's context and `cleanup` the first close errno, even when a
different failure came first. Use those fields to inspect failures.
The protected kernel path leaves the calling thread's errno untouched.

Both profiles reserve status names that conflict with POSIX access modes. For example, the exports `f`, `r`, `w` and `x`
would generate `F_OK`, `R_OK`, `W_OK` and `X_OK`, which are access mode
macros in `<unistd.h>`. Use a different export name in such cases.

| Status suffix | Meaning |
| --- | --- |
| OK | The root succeeded and all completed worker errors were observed |
| DEADLOCK | Only internal waiters remain, with no timer or pending I/O |
| CLOSED | Send on a closed channel or unhandled drained receive |
| CANCELLED | A surviving join or first-success race observed cancellation |
| LIMIT | Channel capacity, FIFO storage or run identity limit exceeded |
| INVALID_ARGUMENT | Only the [synchronous byte entry](#decoding-a-c-borrow-or-a-stream) refused admission. The result is untouched. |
| INVALID | Invalid arguments, ownership, choice, width, duration, cross-scope handle send or an unobserved worker error |
| IO / CLOCK / CLOSE | System failure with errno in detail |
| SHORT | Partial word at EOF |
| OVERFLOW | Checked integer arithmetic overflow |
| LOST | A descriptor was reported invalid |

## Skipping empty I/O watch lists

A scheduled unit with reads, writes or descriptor readiness arms uses
one 64-bit mask in the run frame. Bit `i` means that task `i` is parked
on at least one I/O operation. A transfer first tries one nonblocking
operation. Only a transfer that stays parked needs a bit. A partial
word or retry retains it. A listener publishes one bit after validating
all its arms, even if several directions are watched. Wakeup clears
the bit for any winner, including a channel, completion or timer.
Teardown clears it on cancellation before the slot can be reused.

With a zero mask, runnable work or a locally ready listener proceeds
without building a watch list. A pending deadline with no runnable
work still waits with zero descriptors. With no deadline or possible
progress the scheduler reports `DEADLOCK`. A nonzero mask retains
the full scan in task and arm order at each sample. Runnable work
uses a zero timeout. Native code can [validate a private prefix](#validating-a-private-prefix-with-io-waiters)
with one sample. Replay retains each original boundary. The mask
does not change descriptor admission, dispatch order or the checks
for live tasks, deadlines and local listener sources.

The [poll tests](../spec/native/adamas_scheduler_poll_skip_spec.cr)
exercise the boundary between a real wait and an empty watch list.
The [pipe client](../spec/native/fixtures/hosted_scheduler/profile.c)
checks ready input, EOF and a blocked reader across repeated calls.

## Validating a private prefix with I/O waiters

In a native `no alloc` unit that already has a private span dispatcher,
the [scheduler](../src/adamas_v2/native/scheduler/runtime.c) can group
two to sixteen frame-local turns at a **single live ready head** while
other tasks wait for I/O. This requires an open reactor. Replay, timers
and multiplexed listeners are excluded at generation time. Multiple ready
entries, first use of the queue and ordinary poll fallback keep the
per-turn path. Blocking is still legal only with no local work.

1. Leave the head in the FIFO. The [trial](../src/adamas_v2/native/scheduler/quantum.c)
   saves the same PC and bounded frame range as the multi-task quantum.
   It cannot pop a task, change a registration, consume a byte, issue a
   ticket, observe a child or cross any other visible operation. On a
   short or failed trial restore the head and previous error detail
   before the ordinary sample. A later checked error must be rediscovered
   in FIFO order.
2. Take one real nonblocking sample. A successful empty result permits
   commit. A batch containing only fully decoded, current registrations
   without matching waiters is also empty for this decision. Stale tags,
   interrupts, unsupported registrations, wait failures and active events
   cannot authorize a commit. An attempted transfer counts as active even
   if it only appends a partial word or returns `EAGAIN`.
3. If validation fails, restore **only** the speculative frame. Keep the
   sample and its effects. Parked transfers use their own frames. Any
   wakes were appended behind the original head in task order. Do not
   repeat a transfer or clear a wait error. Dispatch normally if allowed.
4. Otherwise the successful private turns can all take effect at the
   empty observation. Each pop and wake would have returned the same
   single entry to the FIFO. Credit every logical turn and site, with one
   outer entry for the group. Re-enter arbitration before another group,
   a cancellation, a failure or any effect. Never cache a negative result.

This is a bounded change to **native sampling cadence**. It preserves
FIFO at observed readiness boundaries. A new arrival during a trial can
force rollback to its first turn. An arrival after commit is eligible at
the next sample. One empty observation cannot reconstruct transient past
readiness, a particular wall-clock race or a host programmed to inject
on the Nth system call. Deterministic plans still use the original
per-turn dispatcher. The bound is in logical turns, not elapsed time.

The [controlled host](../spec/native/fixtures/hosted_scheduler/io_sampling_state.c)
exercises rollback, wrapped FIFO order, partial reads, interrupts, stale
tags, dormant registrations and competing errors. The [socket client](../spec/native/fixtures/hosted_scheduler/reactor.c)
forces a private loop between a parked read and the write that wakes it.
The [cancellation client](../spec/native/adamas_scheduler_poll_skip_spec.cr)
checks slot reuse, logical site counts and the exact sample budget.

## Continuing local turns

The [lowering pass](../src/adamas_v2/native/scheduler/program.cr)
marks individual edges for local copies, checked integer arithmetic,
checked buffer loads, short-circuit expressions and jumps. A local edge
can update the running frame, its program counter and the first error.
It cannot change task membership, queue order, a registration or a
deadline. All unmarked operations return to the outer loop after their
turn. This includes `yield_now()`, spawn, cancellation, channel and
descriptor operations, settlement and completion.

The [dispatcher](../src/adamas_v2/native/scheduler/backend.cr) uses
these edges only in native `no alloc` units without timers or multiplexed
listeners. Replay keeps each dispatch and its original step limit. An
active I/O watch still disables these in-dispatch continuations.
A checked error exits before the next case. These
conditions leave no clock, input sample, trace entry or listener
decision between adjacent local turns. The current task establishes
liveness. The preceding dequeue left room to wake it.

* When alone, a wake immediately followed by a pop returns the same
  task and leaves an empty queue. Linear cases fall through directly.
  A branch selects the successor by its original program counter.
* For a single turn with peers, [`ad_local_next`](../src/adamas_v2/native/scheduler/runtime.c)
  appends the running task and pops the previous head. The length stays
  constant. The head runs one turn, even if that turn cancels the task
  just appended. A stale head or a full ring returns control to the
  outer loop. The final running task is the one that loop must wake.

The [ring test](../spec/native/fixtures/hosted_scheduler/local_steps.c)
compares the logical FIFO and every task state with an actual wake and
pop at all 64 starting positions and 64 permitted lengths. The
[execution tests](../spec/native/adamas_scheduler_local_steps_spec.cr)
pin yield counts and a cancellation that becomes overflow after one
extra parent iteration. [Allocation mutations](../spec/native/adamas_scheduler_linux_spec.cr)
exercise the new helpers before optimization. The run frame and ordinary
result ABI stay unchanged.

## Adaptive execution quantum

A group of tasks can be independent for part of a computation even
when their next actions contend for the same channel or descriptor.
The compiler uses the local edges above to generate a second switch
containing only those operations. It emits this switch for eligible
programs with a launch and a loop. Collecting the handles with
`Task.all_settled` provides no evidence of independence.

At dispatcher entry the [runtime](../src/adamas_v2/native/scheduler/quantum.c)
checks the running task and the entire ready ring. It accepts two to
four distinct tasks, all at marked program counters, with every queued
task still ready. A larger queue, a cancelled entry, a pending error
or an active I/O watch takes the existing path. The compiler excludes
replay, timers and multiplexed listeners before generating the switch.

[Admission](../src/adamas_v2/native/scheduler/backend.cr) uses the
final private edge map. A visible PC has zero private turns. An edge
whose successors are all visible has at most one, even if its checked
action could fail. For a branch with only one private successor, the
compiler can test the selected edge when the condition is a pure
expression of constants and current frame words. Effects and checked
computations that supply those words have their own earlier PCs.
A short-circuit branch that first stores its temporary has no such
entry predicate. If a private continuation is possible and the choice
is unknown, the trial still runs.

The [generated classifier](FRONTIER_SDD.md#compact-pc) packs each
block of 64 final PCs into two disjoint masks. A bit in the first
admits the trial without inspecting operands. A bit in the second
selects the original pure branch test. All other bits and omitted
blocks reject. The unsigned range check rejects negative and unknown
PCs before selecting a block. Only the low six bits select a bit
within it. No program-specific PC or width is built into this rule.

The masks are integer constants. Neither the task nor the run needs
storage for them. The three call sites request inlining of the
classifier while keeping both it and any mixed predicate helper
available to the pre-optimization allocation check. Inlining affects
cost only. The proof still checks the optimized object and its
imports before publication.

On Darwin, debug scheduler exports with `no alloc` disable LLVM
machine instruction scheduling. With the pinned toolchain the new
leaf predicate could reuse the entry canary at exit. The Mach-O
proof requires two distinct guard loads and a failure edge in each
protected function. Keep that check even if the toolchain changes.

One lane with fewer than two possible turns rules out a common prefix
of two. The guard reads each lane before any checkpoint or speculative
action. On rejection the ordinary dispatcher runs the current turn.
No trial error has to be recreated. A peer may still cancel the task
or fail before that checked action reaches the head of the FIFO.
After each full group the metrics and frames already reflect its
commit. Retest the new PCs and operands before attempting another
group, including at the 256-turn cap. A rejection there leaves all
earlier groups committed. The guard needs no additional task storage.

The first task tries up to 32 local turns. Each subsequent task
tries at most the shortest span seen so far. A local span stops before
an effect. The runtime records the last lane that reduced the limit.
For example, if four probes complete 32, 6, 4 and 4 turns, the common
prefix is four turns. Only the first two lanes restore their checkpoints
and run again. Both start from their original frames. The other two
lanes already hold the correct state.

A group commits only after every lane has completed the same prefix
of at least two successful turns. A span of zero or one turn, a checked
failure or a replay that misses the requested prefix length restores
every touched frame and the incoming error detail. The ordinary FIFO
then decides which effect or error occurs first. A short successful
group also hands control back to the ordinary dispatcher. Only full
groups double the limit from 32 to 64, 128 and finally 256. Further
full groups keep that cap. Each new admission starts at 32. No hint
survives an effect, cancellation, error or change to the ready ring.

The equivalence argument applies to each committed group separately.

1. Each successful transition writes only its own program counter and
   scalar frame. A checked buffer load can read only its initialized
   prefix. No operation here can move a buffer, write the pool, change
   task membership, issue a ticket, sample I/O or observe another task.
   Distinct tasks' successful transitions therefore commute.
2. Running each of `n` tasks for `q` turns reaches the state of `q`
   complete FIFO rounds. The same task is next and every peer has its
   original relative position. The physical ring can stay unchanged.
   An effect is executed only by the ordinary dispatcher. The equal
   prefix preserves the logical distance to cancellation and completion.
3. A trial may write a checked arithmetic destination before detecting
   overflow. A checkpoint includes the program counter and the
   [private write range](#private-checkpoints) of each touched task.
   Rollback also restores the first error and its detail. The original
   FIFO determines which error, if any, escapes.
   The original checkpoints survive until commit, including during
   prefix replay. No trial updates the caller's metrics. On commit the
   first dispatch has already been charged, and the running task's
   successor replaces it in the additional site counts. Only the final
   prefix of each lane's trace contributes to the profile.
4. Each reduction strictly decreases the common limit. All lanes before
   the last reduction ran longer than the final prefix. All later lanes
   ran exactly that prefix. By delaying restoration until the last probe,
   each lane executes at most twice per group. Determinism of the local
   transitions over unchanged inputs makes the shorter execution a
   prefix of the first one. No state prediction passes between groups.

Induction over committed groups preserves the same FIFO boundary at
the start of every trial, including consecutive groups at the cap.
A failed group leaves earlier commits intact. At most four lanes
commit at most 256 turns each, so `count * q` is at most 1,024.
The profiled span writes trace indices below its limit. Only entries
in `[0, q)` can be read after a commit.

The checkpoint array occupies at most 1,088 bytes on the supported
64-bit targets. Profile builds use at most 5,184 bytes including the
four bounded traces. This temporary stack storage is separate from
`ad_run` and compiler-generated locals. The task and export layouts
are unchanged.
The compiler still checks the whole invocation and final object. The
[Linux tests](../spec/native/adamas_scheduler_linux_spec.cr) inject a
forbidden allocation into each helper. The [two-loop client](../spec/native/fixtures/hosted_scheduler/quantum.c)
checks the range of quanta and observes heap calls. The
[ring test](../spec/native/fixtures/hosted_scheduler/local_steps.c)
covers consecutive reductions, a one-turn peer, failure on the final
replay of a 255-turn prefix, failure at each doubling and across successive
groups at the cap, duplicate entries and oversized groups. A [competing-error test](../spec/native/adamas_scheduler_local_steps_spec.cr)
changes one iteration to swap the first error between an invalid buffer
index and a checked overflow.

## Private checkpoints

The [checkpoint analysis](../src/adamas_v2/native/scheduler/checkpoints.cr)
starts with the smallest interval covering the 64-bit destination masks
of **all** private edges in the final program. This includes every task,
temporary, side entry and checked exit, even an exit after a join.
Interior holes cost a copy but require no runtime test. A program with
no private stores needs only a PC. C reserves one unused array element
in that case and both copy loops have zero iterations.

Checkpoint analysis conservatively includes every private PC as a
possible trial entry. A split at PC `p` is legal only when
every private-to-private edge has both endpoints below `p` or both
at or above it. This includes alternate branches and backedges.
A visible successor ends execution of the span before that operation.
A trial starting at a visible PC returns zero without writing a local.
Neither case needs a checkpoint covering the other side.

For each private edge record the larger endpoint at the smaller one,
keeping the maximum. At a prospective cut, the largest endpoint seen
strictly to its left must be smaller than the cut. This excludes
crossings in either direction, including cycles. Prefix and suffix
unions give the two constant intervals in a linear scan. At each fast
loop entry include **all** words the shared loop exit can flush, even
words promoted for a different loop. The emitter and analysis use the
same entry set and promoted words. Among legal cuts choose the first
minimizing the larger interval. Keep the original interval unless both
sides have stores and both shrink. This bounds stack storage without
assuming which task will run most often.

[Lowering](../src/adamas_v2/native/scheduler/program.cr) requires a
write mask for each private case. A jump has none. A short-circuit
store and its mask use the same destination. A multiword copy marks
every destination, including word 63 if reached. A checked operation
marks its output even when the operation can fail. Loop locals come
from these same masks, so every word they publish, including on a
partial exit, is covered. The set of words written on every backedge
alone would miss other entries and failing destinations.

For a single private turn every word outside the interval stays
unchanged. Composition preserves this property up to a stop or
failure. The [runtime](../src/adamas_v2/native/scheduler/quantum.c)
selects both copies using the **saved entry PC**, including after a
span has advanced to a visible PC on the other side. The fixed array
holds the larger interval. Its unused tail is never read. The original
snapshot survives shortening and replay. Restoring the
interval and PC therefore recovers the entire physical frame and entry PC,
including on a second failure. Error and detail still belong to the
group. The [Linux test](../spec/native/adamas_scheduler_linux_spec.cr)
checks an empty write set, a nonzero start and an aggregate at the
upper bound. It also distinguishes an eligible cut from a crossing
private jump and from loops sharing a full-width flush. Any new
private store or exit publication must extend the masks before it can
use this path.

## Direct transitions within a quantum

The [private dispatcher](../src/adamas_v2/native/scheduler/backend.cr)
selects a label by program counter once at the start of each `ad_span`
call. Subsequent turns follow ordinary C branches. No address is kept
in a task frame. A suspended task resumes through its original integer
program counter.

For a program with a proven byte-prefix loop, the compiler may test
the successor of a single `read_into` before the private switch.
The [read lowering](../src/adamas_v2/native/scheduler/read_buffer.cr)
records the next case after emitting the effect. A descriptor excludes
the current await-elision rewrites. Selection still requires an
existing linear private edge in the final program. This is a layout
hint. It does not associate the read with a particular loop or prove
anything about the result, buffer, queue or remaining budget.

The error check precedes selection. For the one peeled integer, the
old switch and the new equality branch select the same ordinary label,
including its budget check and trace. A linear edge cannot be a
conditional prefix header. Every other integer sees the original
mapping, including the zero-turn default. A full round can leave a
lane at a visible operation before another probe. Replays select from
the restored PC again. This changes no frame, checkpoint, queue,
proof allowlist or object import. Multiple reads, a non-linear or
non-private continuation, or missing prefix proofs leave the original
selector intact.

Two private lowering choices reduce the stack frame of the span.
For a multiword assignment, compare the ordered list of source words
with the canonical frame operands of the destination. Equality means
every operand is a plain read of its own slot. The private label can
omit the snapshot and copy. The label, budget check, trace, successor,
write mask and pinned range stay in place. The right-hand side has
already been lowered, so this cannot skip an effect. Any other operand,
including a permutation or a partially matching range, keeps the full
snapshot. The ordinary dispatcher keeps it even for an identity.

Private checked addition, subtraction and multiplication request
inlining of the call to `ad_fail` at the overflow site. The builtin
still writes the arithmetic result and reports overflow. The same
helper sets the first error and detail, and the existing stop and
rollback checks still decide whether the group commits. This hint
does not change the helper for other callers or weaken stack protection.
The generated frame size and register saves depend on the target
and compiler. See the [span measurements](FRONTIER_SDD.md#span-entry-cost).

The [lowering pass](../src/adamas_v2/native/scheduler/program.cr) keeps
one or two successor indices with each private edge. A linear operation
retains its fallthrough flag for the solo dispatcher. An unconditional
jump has one destination. A conditional, loop or [short-circuit
expression](../src/adamas_v2/native/scheduler/expressions.cr) records
both possible targets at the point where it emits the condition.
Await elision already replaces or restores that same edge map.

A guarded label checks the remaining turn budget. The profile records
the current site, then the case executes once. A direct edge requires
both a matching successor and a private target. If neither target
qualifies, the span ends with the next PC intact. This preserves a
short-circuit assignment without reevaluating it and keeps effects in
the ordinary dispatcher.

### Sharing a budget check across local turns

A taken edge to an earlier or equal PC can enter a second copy of a
local path. Compute an upper bound in reverse PC order over the same
private edges used by the dispatcher. An edge to an earlier or equal
private PC contributes one turn for its source. A forward edge to a
positive bound contributes that bound plus one. All other edges
contribute zero. Take the maximum over both arms. Zero means that the
path must use ordinary guards. It never grants a free instruction.

On a taken backedge, require a bound above one and at least that many
turns left. The same budget test also admits a fresh or resumed visit
to a proven read header. With fewer turns, a fresh or resumed header
can still qualify for a [two-turn read](#guarding-a-private-read-loop).
All other visits use ordinary guards.
Within the second copy every forward edge to another copy decreases the bound
by at least one. A zero-bound destination rechecks the budget, and a
backedge always makes a fresh decision. This covers branches, inner
loops and early exits without predicting an iteration count. Seed
the copied labels from the original backedges, then emit each reachable
forward destination at most once. The extra code and the bounds are
compiler output and compiler state respectively. The scheduler stores
no new flag, frame field or trace entry.

For a given entering frame and budget, induction over executed turns
gives the same frame, trace prefix, error and remaining budget as
repeating the original selector. Unknown entries return zero. Both
copies charge actual turns and stop on the first checked failure.
The last permitted turn can install a successor without executing it.
A checked failure counts the failing turn, including a destination
written by the builtin. The enclosing group still decides whether to
commit or restore the checkpoint.

The [selector test](../spec/native/adamas_scheduler_linux_spec.cr)
checks the pre-optimization LLVM entry block and guards for a six-turn
loop and an asymmetric loop whose longer path takes nine turns.
The [short-circuit test](../spec/native/adamas_scheduler_local_steps_spec.cr)
places an overflow in both skipped operands and checks logical turns
across 129 loop bounds. Both copies remain inside the existing allocation
and final-object checks. The [measurement](FRONTIER_SDD.md#private-instruction-cost)
also compares exact stopping states with repeated single turns.

### Publishing the resume point

The ordinary dispatcher installs its successor in the frame before
calling a helper that could suspend. The private dispatcher holds one
integer PC locally. The lowering pass renders both actions from one
expression with different PC destinations. The private action set cannot
suspend, observe the published PC, invoke a callback or transfer control
to a peer. Adding such an action invalidates this transformation.

On entry a pending error, unknown PC or exhausted budget consumes no
turn and writes no PC. Before each executed turn, the local PC is the
ordinary dispatcher's next instruction and the error is clear. Record
that PC in the trace, charge the turn, then compute the same successor
and frame words. Jumps, branches and copies of already evaluated values
cannot set an error. Other private actions default to checking for an
error immediately afterwards. This includes checked arithmetic and
buffer reads. On failure the failing turn counts, its successor is
retained and no further instruction runs, even inside a copied loop.

Every nonempty path publishes the PC once at the common exit. Nothing
delays a write across a budget cut, an effect, an error or a return to
the scheduler. The checkpoint sees the same PC, locals, trace
prefix and first error on return, including a destination written by a
failing builtin. It can shorten, restore or commit the same FIFO rounds.
The ABI and checkpoint layout are unchanged. Both dispatchers remain
in the scheduled allocation proof.
The [frame study](FRONTIER_SDD.md#frame-updates) checks the two changes
separately and compares stopping states with single turns.

### Deferring loop-local writes

The [private loop emitter](../src/adamas_v2/native/scheduler/backend.cr)
can keep up to eight 32-bit frame words in C locals across successive
trips. Only the copy entered with enough budget at a backedge or a
proven read header can do this. Individually guarded steps and the
ordinary dispatcher use the frame directly. The eight-word limit bounds the live
set and exit cost. It is a heuristic, with no register placement guarantee.

The [lowering pass](../src/adamas_v2/native/scheduler/program.cr) records
a write mask and a mask of words that must stay in the frame on each
private edge. After cutting backedges, intersect the writes along forward
paths to another fast backedge, taking the union of the results for all
entry points. This prefers repeatedly written values. It gives no right
to skip initialization or to assume a path will complete. Remove every
word in a multiword destination across the entire reachable copy,
including exit paths. A tuple assignment snapshots its operands before
copying a range by slot number. That copy must never silently update a
promoted word through an alias. If more than eight candidates remain,
keep the whole frame.

At any fast instruction, the logical frame consists of the selected
locals overlaid on the physical frame. Three rules maintain this invariant.

1. Load all selected words on entry from guarded code. The root clear
   and full parent copy initialize even words a particular path never
   uses. All fast entries and nested backedges share the same mapping.
   A transfer within the copy must never reload an older value.
2. Render every selected operand, including a branch prefix and the
   address of a checked arithmetic destination, using its C local.
   Private operands are compiler-generated literal `t->v[k]` references.
   The complete token includes the closing bracket. A new spelling,
   computed access, helper that observes locals or escaping pointer
   requires revisiting this rule and pinning all affected words first.
3. Publish all selected words before falling back to a guarded step,
   leaving the copy or returning after a checked error. A failing
   arithmetic builtin has already written its destination. Preserve
   that value, the charged turn and the successor. A short trip may
   republish unchanged words. No load or publication charges a turn.

Consequently the scheduler sees a complete ordinary frame before it
commits, shortens or restores a trial. A visible operation, cancellation
or typed failure cannot observe the private copy. Queue operations,
first-error selection, trace accounting, ABI and checkpoint layout stay
unchanged. Masks exist only in the compiler. The generated fixed-size
scalars add no allocation or runtime support. The existing native proof
still checks the final program and object.

The [local step tests](../spec/native/adamas_scheduler_local_steps_spec.cr)
exercise nested loops, overlapping tuple copies and competing failures.
The [Linux tests](../spec/native/adamas_scheduler_linux_spec.cr) inspect
the generated entry, tail and error paths. The [measurement](FRONTIER_SDD.md#loop-local-writes)
compares all stop states in the monitored cases and records the cost of
short trips.

### Checked private buffer reads

The [expression emitter](../src/adamas_v2/native/scheduler/expressions.cr)
allocates an in-range scalar destination. Ordinary dispatch passes its
slot number to `ad_buffer_get`, which still validates the slot. A private
step passes the address of that literal frame operand directly to
[`ad_buffer_load`](../src/adamas_v2/native/scheduler/runtime.c).
On a promoted path the same operand denotes the C local. Inlining the
load exposes both the checked access and the store to the optimizer.
The pointer is used only for this store and never escapes.

Both checked forms compare the unsigned index with the current
nonnegative `read_count`. A negative index or a position at or
beyond that prefix fails even inside the reserved capacity. On success
the unsigned byte becomes an Int32. On failure the helper records
`AD_INVALID` with the original signed index and leaves the destination
unchanged. This differs from a checked arithmetic builtin that writes
its result on overflow. The same immediate exit publishes the latest
value in either case, including an earlier successful load in this
trial. No turn, queue operation, error check or rollback point moves.
The allocation proof still traverses both dispatchers.

The [hosted tests](../spec/native/adamas_scheduler_buffer_bounds_spec.cr)
exercise short prefixes, high bytes and faults with a live peer.
The [Linux test](../spec/native/adamas_scheduler_linux_spec.cr) checks
the promoted address, exit publication and pre-optimization IR.
The [read study](FRONTIER_SDD.md#private-buffer-reads) separates
inlining, frame traffic and the prefix check on one workload.

### Guarding a private read loop

The [prefix analysis](../src/adamas_v2/native/scheduler/prefix.cr)
uses typed facts attached to local edges during lowering. It recognizes
a single strict `while i < bound` comparison of distinct Int32 frame
slots, followed immediately on the true edge by a read of the current
task's buffer at `i`. It rejects substituted bindings. A bound may
come from an argument or a calculation. Its name and origin do not
establish how many bytes the last read initialized.

The [emitter](../src/adamas_v2/native/scheduler/backend.cr) tests
`i >= 0 && bound <= read_count` before taking the fast loop snapshot.
If either test fails it resumes the original header with the same
budget and frame. An empty loop or a break before a bad index can
still succeed. A fault at a later byte reaches the checked helper
on the original turn with its original signed detail.

A [first visit](FRONTIER_SDD.md#first-read-iteration) from the span
selector or an ordinary predecessor can use that same entry. Only a
header with a prefix proof qualifies. Test the remaining budget against
the same longest-path bound as the backedge before charging the header.
If the full entry fails its prefix test, jump to the per-turn check
without trying the short entry. Neither test changes the frame,
trace or turn count. The header's checkpoint already includes every
word that the snapshot may publish. An ordinary resume inside the loop
starts without a proof. A retry evaluates the entry conditions again
using the restored frame.

With less than the full bound, the [short entry](FRONTIER_SDD.md#short-read-entry)
requires at least two turns left and `0 <= i < bound <= read_count`.
This proves both the true branch and its immediate read. Record both
sites in order when profiling, charge two turns and write the byte
directly to the original destination in the frame. No loop snapshot
is live. Install the successor and check the budget before executing
it. If exactly two turns were available, stop there. The same frame
word was already in the checkpoint for the ordinary read, so a shorter
retry can undo it. No proof follows the pair into the successor.
With one turn left the ordinary header can still execute. An empty
range or failed bound also uses the original checks, preserving the
first failing turn and its detail.

A direct load needs all of the following conditions.

- The comparison is the only fast predecessor of the read. No other
  loop can jump into this region past the entry guard. There is no
  other fast entry inside it.
- No direct instruction writes the bound. Each index write copies
  the result of `i += 1` immediately after its addition, with no
  alternate predecessor. A checked overflow exits before that copy.
  Thus every return to the header preserves nonnegativity.
- The true branch gives `0 <= i < bound <= read_count`. The original
  comparison runs on every iteration. Only this first read may use
  the direct byte expression. It consumes the same turn, records the
  same site and writes the same scalar as the checked helper.

The span rejects a pending error on entry. Every preceding fallible
action stops on failure. The direct byte expression cannot set an
error, so the [post-load test](FRONTIER_SDD.md#proven-load-poll)
can be omitted at this one proven read. Keep the test after a second
unproven read even in the same fast loop. It must flush locals on its
own failing turn. A span resumed directly at the original read still
calls the helper and stops immediately on failure.

For a nonempty prefix the same entry can compute `4 * read_base`
once. The [runtime](../src/adamas_v2/native/scheduler/runtime.c)
reserves the full buffer in a 4,096-word pool. A positive prefix
implies a live reservation, so its byte offset plus the proven
index fits in Int32 and lies within the pool. For an empty loop,
select zero without evaluating the base. The false edge cannot
reach the read. The offset lives in an automatic scalar shared
by disjoint guarded loops. Each such entry sets it before use.

Refill, relocation and suspension cannot execute as private steps.
An exit to the ordinary path drops the proof.
The next fast entry checks the current frame and current prefix again.
Recheck the [refusal cases](../spec/native/adamas_scheduler_linux_spec.cr)
when changing local edge definitions, write masks or direct jumps.
The [study](FRONTIER_SDD.md#loop-prefix-proof) counts guards and
direct loads and measures report latency on the regional monitor.

### Proving the index increment

A fast byte load can also justify one addition. The
[lowering](../src/adamas_v2/native/scheduler/program.cr) marks only
a literal `i += 1` on an unsubstituted Int32 local. The
[arithmetic edge](../src/adamas_v2/native/scheduler/expressions.cr)
records the source and the temporary destination. The next edge
copies the result to the index. The proof belongs to the addition
PC in the fast loop, never to the slot alone.

Require exactly one index write in the closed direct region. Internal
backedge entries are excluded. Every fast path to the add therefore
passes through the true edge of the strict comparison since entering
the region or completing the previous iteration. No earlier instruction
can have changed the index. At the add, `i < bound <= Int32::MAX`
implies that `i + 1` fits even when the bound is maximal. The span
starts without an error and every preceding fallible action stops
on failure. The proven addition cannot set an error, so its own
post-action test can also be omitted.

Keep both turns, the temporary, the successor and the trace sites.
A span entered at the addition itself has no such proof. It still
checks overflow, writes the checked destination and stops before the
copy on failure. A short retry starts from the saved PC with the
same rules. Multiple advances may retain the load proof but each
addition stays checked. Other arithmetic, including counters that
use the same slot in a peer, keeps its checks. The
[measurement](FRONTIER_SDD.md#index-increment) separates the add
from the error test in the actual release object.

## Initializing run storage

The [wrapper](../src/adamas_v2/native/scheduler/backend.cr), standalone
entry and test harness call [`ad_init`](../src/adamas_v2/native/scheduler/runtime.c)
once per invocation. The stack budget and layout of `ad_run` are unchanged.
The old `no alloc` path wrote each byte of the entire frame through a
volatile pointer, including unused task slots and the shared word pool.
The new rule for omitting a clear is that every possible first read
follows a defining write. Reads include copies, cleanup and error exits.

| Storage | Why the first read is defined |
|---|---|
| Root and run controls | Clear the entire root before writing arguments. Spawn copies all 64 locals. A checkpoint can cover any subrange, including the entire frame. Reset queue indices, counts, pool usage, ticket, error, detail and cleanup before admission can fail. |
| Optional state | Reset the full held and pending arrays, buffer usage, I/O waiter mask, replay EOF mask and Darwin timebase when present. The wrapper installs the plan or initializes the caller's metrics before use. |
| Descriptors | Before the first scheduler step, admission initializes the accepted prefix of descriptors and owners. Rejection never transfers host ownership. Index guards and traversal use `nfds`. |
| Queue, creation order and scopes | Only the ready ring and the first `norder` entries are traversed. Enqueue and registration write each element first. Scope owners start at −1 for IDs 1 through 64. Entry defines the previous group and live count. Group zero has no scope record to visit. |
| Spawn | The parent's locals overwrite the entire first field. A static assertion pins its offset. Clear the rest of each fresh or recycled task before registering it. |
| Private awaits | A fresh reservation initializes a whole inert record before growing `count`. Even an inert record can be visited by buffer cleanup. A reused slot is already free of resources. A typed reservation also resets its failure and observation state. |
| Channels | [Channel creation](../src/adamas_v2/native/scheduler/channels.c) sets every metadata field. Without scopes, a push fills a complete element before a receive can see it. With scopes, release may move the entire ring, so clear its full reservation at creation. |
| Read buffers | Release can move whole words beyond the returned byte prefix. Clear each new reservation through the final rounded word. Reentering an existing buffer resets its readable length. |

This reasoning applies to the current consumers of each field. A new
scan, checkpoint, bulk copy or cleanup path must reestablish the write
before its first read or restore the corresponding clear. Frequent
reservations of large scoped channels or buffers can pay that cost
repeatedly. The optimization makes no promise of a smaller stack frame.

The [dirty-frame fixture](../spec/native/fixtures/hosted_scheduler/scope_state.c)
uses three nonzero patterns, checks untouched capacity and exercises
partial ring and buffer moves, private IDs, rejection and reuse. The
[Linux tests](../spec/native/adamas_scheduler_linux_spec.cr) inspect the
entry before optimization and inject allocation calls into initialization
and reservation helpers. The existing IR and final-object checks still
cover the generated invocation. Neither the fixture nor the allocation
verifier by itself proves initialization for arbitrary future code.

## Profiling native execution

Compile a single scheduled unit with a named `no alloc` export. For
example, the [pipe example](../spec/native/fixtures/hosted_scheduler/profile.adm)
exports `meter`. Its [C client](../spec/native/fixtures/hosted_scheduler/profile.c)
exercises a read that initially blocks and a separate ready EOF.

```sh
fixtures="$PWD/spec/native/fixtures/hosted_scheduler"
"$CLI" --experimental-adamas --scheduler-profile \
  --project-root "$fixtures" --source "$fixtures/profile.adm" \
  --target "$TARGET" --toolchain-manifest "$MANIFEST" \
  --mode release --output-dir "$BUILD"
```

The profile build retains the source parameters. The generated symbol,
statuses and result type use the `_profile` suffix. Compile the client
against the exact matching header. Each invocation needs its own aligned
result, disjoint from all descriptor slots. Its size depends on the
number of generated dispatch sites. The ordinary build keeps its ABI
and contains no counter updates. Combining profiling and replay is
refused. Native profiling retains eligible await optimizations.

```c
#define ADAMAS_PROFILE_STDIO 1
#include "scalar_export.h"
#include <fcntl.h>
#include <unistd.h>

int main(void) {
    int p[2];
    if (pipe(p) || fcntl(p[0], F_SETFL, O_NONBLOCK) ||
        fcntl(p[1], F_SETFL, O_NONBLOCK)) return 1;
    int32_t input = p[0], output = p[1];
    struct meter_profile_result out = {0};
    int status = meter_profile(&input, &output, &out);
    if (meter_profile_write_json(stdout, &out) < 0) return 2;
    return status;
}
```

The wrapper rejects a missing or misaligned result, a null slot pointer
or an overlap with the result before writing it. For valid storage the
runtime clears counters once, including on descriptor admission failure.
After return, `out.metrics` contains the work up to success or failure.
Inspect the status separately. As for the ordinary export, inspect
`out.value` only on success. The optional formatter writes one JSON line
from the client **after** the measured call. It can use libc and allocate.
The compiled scheduler collects counts without stdio, a heap, a global
log, callbacks or extra clock reads. Skipping the formatter leaves the
same counters available in memory.

| Metric | Interpretation for one invocation |
|---|---|
| `dispatches`, `root_dispatches` | Logical task turns, total and root only. Each turn contributes one site visit. |
| `fused_steps` | Logical turns beyond the first per scheduler entry, including a validated I/O prefix of length k contributing k − 1. Subtract from `dispatches` to count entries. |
| `quantum_steps`, `quantum_batches`, `max_quantum` | Subset of fused turns committed in multi-task groups, number of groups and largest per-task quantum. All three are zero without a committed group. |
| `enqueues`, `peak_ready` | Logical insertions, including a solo wake followed by an immediate pop, and maximum occupancy. Cancellation can leave stale entries. |
| `spawned`, `completed`, `cancelled` | Physical children started, task completions including the root and typed failures, and tasks stopped by cancellation. Elided calls do not start tasks. |
| `read_calls`, `write_calls` | Transfer attempts, including EOF and errors. The corresponding `*_bytes` fields count successful bytes. |
| `read_retries`, `read_eof`, `closes` | Interrupted or would-block reads, zero-byte reads and user descriptor close attempts. |
| `admission_polls`, `poll_calls`, `blocking_polls` | Actual admission poll attempts (including retries and rejected-prefix probes), subsequent scheduler wait calls across all backends and the subset requesting a nonzero timeout. A blocking request can return immediately. |
| `reactor_creates`, `reactor_closes` | Attempts to create and close the private queue. A failed creation has no matching close. |
| `reactor_updates`, `reactor_waits`, `reactor_events` | Registration syscall attempts, queue wait attempts and returned kernel records before filtering or deduplication. Each queue wait also contributes to `poll_calls`. |
| `reactor_fallbacks` | Switches to ordinary polling after an unsupported registration, at most once per run. |
| `poll_slots` | Task slots visited while assembling I/O watches. Zero when no task waits for I/O, including timer-only sleeps. |
| `run_bytes`, `saturated` | Size of the profiled run structure, excluding the result and other stack use, and a sticky flag for a counter clamped at `UINT64_MAX`. |

### Classifying a nonblocking I/O sample

Use `D = poll_calls - blocking_polls` for the number of zero-time scheduler
waits. Admission probes, registration updates, failed preparations and
early returns without a wait are outside D. Count one batch per wait,
including an interrupted attempt. A timer deadline already reached when
computing the wait timeout uses this same classification. Replay measures simulated samples.
Each counter below uses the `nonblocking_` prefix.

| Suffix | Unit and observation |
|---|---|
| `signals` | Batches with a positive backend return before filtering, regardless of record count. |
| `dormant` | Positive reactor batches fully decoded against current registrations with no matching current watch. Stale or unrecognized batches cannot certify dormancy. |
| `active` | Samples that lead to a transfer attempt or mark a parked listener arm ready. An attempt can still return would-block. |
| `progress` | Samples that advance a partial transfer, wake a transfer task (including EOF), or mark a listener arm ready for arbitration. Another arm can still win. |
| `errors` | Samples that report a scheduler failure during the wait or its processing, even with no readiness record. |
| `useful` | Union of progress and errors. A partial read and a later failure in one sample count once. |
| `interrupts` | Waits interrupted by EINTR. Transfer retries have separate counters. |
| `slots` | Task slots inspected while assembling the watches for these waits. Includes every visited slot, even when it supplied no watch. |
| `validations`, `validation_useful` | Samples taken after a private prefix of at least two turns, and the useful subset that forces restoration. |
| `commits`, `committed_steps` | Validations that certified a prefix, and the sum of its logical turns (2–16 each). A dormant batch can certify a prefix. |

Compute the useful fraction as `useful / D`. For ordinary waits use
`(useful - validation_useful) / (D - validations)`. A zero denominator
has no fraction. The [reader](../scripts/scheduler_profile.py) sums
counts over records that contain the group and prints coverage when
older records are mixed in. No fraction alone authorizes skipping a
sample. An empty observation can certify a prefix, detect the absence
of other work before a visible effect, or preserve error precedence.

The profiled result appends six `uint64_t` reactor counters after
`max_quantum`, followed by twelve sample counters (96 more bytes of
caller-owned storage). Recompile the caller with the matching generated
header. The ordinary ABI is unchanged. Schema 1 records may omit whole
reactor or sample groups, quantum counts or `fused_steps`. Partial groups
are rejected. The reader sums committed counts and takes the largest
quantum across calls. Older readers reject quantum lengths above 32.
Subtract only `fused_steps` to count outer entries.

The JSON includes a schema version, export name, SHA-256 of the sealed
source bytes and a `sites` array indexed by program counter. Each element
is `[line, dispatches]`. The line is the start of the enclosing lowered
statement, numbered from one. Synthesized entries use zero. Multiple
steps can belong to one line. A fused expression may be charged to the
caller. Storage grows with the generated program, independently of the
number of events. The histogram stores no input bytes or descriptor values.

Save the example as `meter.c`. On a matching Darwin host run

```sh
cc -std=c11 -I"$BUILD" meter.c "$BUILD/scalar_export.o" -o meter
./meter > runs.jsonl
python3 -B scripts/scheduler_profile.py "$fixtures/profile.adm" runs.jsonl
python3 -B scripts/scheduler_profile_test.py
```

The [report reader](../scripts/scheduler_profile.py) aggregates runs
from one source and layout, rejects saturated or inconsistent counts,
and ranks lines by share of dispatches. A hot line can be cheap. Use
ordinary binaries for latency measurements and matched controls for
attribution. Counter updates can change which external events are ready
at a deadline. Use replay for a fixed input schedule.

## Repeatable schedules

Compile a named scheduled `fun` marked `no alloc` with
`--experimental-adamas --scheduler-replay` to test its ordinary task
bodies, FIFO dispatcher, ownership, timer expiry and channel selection.
The generated entry point has the suffix `_replay`. Its argument list
retains scalar parameters in order, replaces all descriptor parameters
with one script after the scalars, and ends with the result pointer.
The ordinary build keeps its original ABI. The two objects can be linked
into one client using the two generated headers under distinct filenames.

For [timeline.adm](../spec/native/fixtures/hosted_scheduler/timeline.adm)
the following script makes the right pipe ready immediately. The left
byte remains available to a future read until cancellation closes its slot.

```c
#include "scalar_export.h"
struct timeline_replay_plan plan = {0};
struct timeline_replay_result result;
plan.count = 2;
plan.events[0] = (struct timeline_replay_event){0, 0, TIMELINE_REPLAY_READ, 'L'};
plan.events[1] = (struct timeline_replay_event){0, 1, TIMELINE_REPLAY_READ, 'R'};
int status = timeline_replay(0, &plan, &result);
```

- The caller owns disjoint aligned plan and result storage for the call.
  Supply 0–64 events in nondecreasing nonnegative milliseconds. Descriptor
  slots start at zero in declaration order. Each READ supplies one byte.
  A block read consumes the ready READ prefix for that slot up to its limit
  (the buffer capacity by default).
  A future byte waits for the virtual clock. EOF following data stays
  pending until the next read, even at the same timestamp.
  Each WRITE checks one expected byte. `write_all` consumes the ready
  matching prefix for this slot up to the remaining length per attempt.
  Separate events in time to force a short write. A same-time WRITE_ERROR
  following data stays pending for the next attempt. Legacy `await_write`
  still checks one byte per attempt. EOF takes zero and
  persists for later reads. No further input may follow EOF on that slot.
  A malformed script fails before dispatch. A wrong output byte fails
  at that transfer. Both report INVALID and the event index in detail.
- `READ_ERROR` (4) and `WRITE_ERROR` (5) inject a single transfer
  failure. Supply a positive target `errno` in the existing `int32_t byte`
  field. Use symbolic constants from the target headers, since numeric
  values can differ across systems. Retry codes (`EINTR`, `EAGAIN`,
  `EWOULDBLOCK`), a wrong slot direction and reads after EOF fail
  admission. Writes may follow a read EOF on a duplex slot.
  Readiness alone never consumes a fault. A ready prefix precedes a
  same-time fault, which stays pending for the next matching transfer.
  A cancelled reader can leave the fault unused. The operation determines
  whether the observed fault is typed or run-wide. See the
  [fault scripts](../spec/native/adamas_scheduler_replay_spec.cr).
  An error describes a single system call. Only EOF persists. Script
  `READ_ERROR(ECONNRESET)` followed by `EOF` to reproduce a reset and
  a subsequent zero-byte read. Supply a later `READ` instead if the
  stream recovers. With no further event a new read stays parked and
  can lead to DEADLOCK. A numeric errno in a script or match pattern
  is target-specific. The `got` and `sent` counts are portable.
- The clock starts at zero. An empty runnable queue advances it to the
  earliest timer or matching pending I/O. Unwatched events cannot block
  another slot or direction. At equal times the normal poll path can
  consume input, then expired waits are published before a woken sender
  can dispatch. An indefinite wait with no possible event yields DEADLOCK.
- Inspect `elapsed_ms`, the `consumed` event bitmap, the `closed` slot
  bitmap and `trace[0..steps)` for dispatch time, task slot and program
  counter. Every invocation resets these outputs. A permanently runnable
  task can prevent time advancing. A 1025th dispatch returns LIMIT with
  the 1024 recorded steps intact. Program counters are specific to the
  compiled program. This is deterministic replay of a supplied script,
  with no claim to enumerate every interleaving.
- The [boundary test](../spec/native/adamas_scheduler_replay_spec.cr)
  enumerates the eleven integral arrival times from 0 through 10 ms for
  one 5 ms deadline. The [timeline client](../spec/native/fixtures/hosted_scheduler/timeline.c)
  compares native pipes and virtual events, then changes readiness and
  repeats each trace. Reproduce on Linux with `--case timeline`.

## Reproduction

With the pinned compiler and a verified hosted toolchain manifest, run
`crystal spec spec/native/adamas_scheduler*_spec.cr`.
The suites compile real Adamas programs in debug and release and check
C11 and C++17 clients, standalone execution, FIFO backpressure, selection,
timeouts, descriptor ownership, refusal without publication, interrupted
poll, simultaneous invalid watches and close-once behavior after reuse.
The [scope tests](../spec/native/adamas_scheduler_scope_spec.cr) cover
1,024 sequential groups, repeat joins, live capacity, escapes, early exits,
a wrapped ready queue and interleaved scopes. The [descriptor test](../spec/native/adamas_scheduler_scope_io_spec.cr)
cancels a completed parent with a parked reader and checks descriptor
reuse across calls. Run the Linux scheduler driver in both modes with
`--case scoped`, `cascade`, `interleaved`, `scoped_io` and `heap_probe`.
The [typed join tests](../spec/native/adamas_scheduler_failure_spec.cr)
compare direct calls and joins, including guard coverage, incompatible
error sets, slot reuse and dead effects. Add `--case typed_join` and
`--case typed_pipe` to the Linux runs. The latter requires the parent to
read a byte and EOF from a pipe whose writer succeeded or failed.
The [await tests](../spec/native/adamas_scheduler_await_spec.cr) reuse both
clients, pass a task through a rendezvous channel, and propagate failures
from a nested continuation. Run `--case awaiting` on Linux to check serial
and overlapping launches, a repeated wait, typed recovery and the native
and replay heap counters.
Run `--case elision` for the serial chain. The [elision tests](../spec/native/adamas_scheduler_await_elision_spec.cr)
cover ignored arguments, overflow, frame pressure and retained children.
Run `--case parallel_await` for the paired channel and cancellation
client. The same specs compare first-success races, completion cursors
and checked failures against replay. The [limit tests](../spec/native/adamas_scheduler_parallel_limits_spec.cr)
check saturation, repeated scope reuse and the next visible task ID.
Run `--case typed_elision` for both paths through a widened failure
domain and an independent sibling. The [observation tests](../spec/native/adamas_scheduler_typed_observation_spec.cr)
compare cancellation around error delivery. The [publication tests](../spec/native/adamas_scheduler_linux_spec.cr)
count the surviving launches, joins and observations, exercise guarded
matches and inject allocation calls before optimization.
Run `--case read_into` for [native and replay block input](../spec/native/fixtures/hosted_scheduler/read_into.adm).
The [bounds tests](../spec/native/adamas_scheduler_buffer_bounds_spec.cr)
exercise the shared pool in both reservation orders, invalid indices,
cancellation during a parked read, buffer relocation and repeated scopes.
The [runtime test](../spec/native/fixtures/hosted_scheduler/scope_state.c)
checks recycled frames and ticket exhaustion during cancellation.
The [Linux tests](../spec/native/adamas_scheduler_linux_spec.cr) inspect
the actual dispatcher before LLVM optimization and compare replay with
explicit tasks. Run `--case regions` for the paired async collector. The
[async tests](../spec/native/adamas_scheduler_async_spec.cr) combine
a first-success race with a continuation, channel, completion cursor
and input-order settlement. The [handler tests](../spec/native/adamas_scheduler_async_composition_spec.cr)
check cancellation of a parked reader, per-event slot reuse and the
separate 1,024-step replay limit. Run
`crystal spec spec/frontend/adamas_async_spec.cr` to exercise source
ownership and profile isolation.
The [listener tests](../spec/native/adamas_scheduler_listen_spec.cr)
cover buffered drain, a parked close, cancellation, nested scope exits,
retained payloads across a wait and both sides of a deadline. Run
`--case listening` for the paired [two-producer example](../spec/native/fixtures/hosted_scheduler/listening.adm).
An idle handler starts the first producer. Its two subsequent pauses
last 7 and 4 ms. Replay observes four idle calls over 14 ms with a 3 ms
interval. The native client checks event order without relying on
wall-clock timing.

Run `--case multiplex` for the [mixed listener](../spec/native/fixtures/hosted_scheduler/multiplex.adm)
and its [paired client](../spec/native/fixtures/hosted_scheduler/multiplex.c).
The [source tests](../spec/native/adamas_scheduler_multiplex_sources_spec.cr)
exercise eight-way selection, independent cursors, typed failures, cancellation,
duplicate registrations and a parked close. The [readiness tests](../spec/native/adamas_scheduler_multiplex_spec.cr)
cover competing descriptor directions, persistent EOF, simultaneous timers,
handler suspension, unobserved failures and rejection of unproved effects.
One replay test compares the handler sequence and consumed bytes with a
discrete timeline for all 1,000 arrival triples from 0 to 9 ms. Another
parks 16 listeners watching 63 descriptors in both directions. It checks
that all 126 registrations fit, that readiness leaves the data unread
and that adding one more word to the full root frame fails at compile time.

The [first-success tests](../spec/native/adamas_scheduler_first_success_spec.cr)
cover nested races, completed contenders, eight-way cancellation, a
failed close and refusal of unproved effects. Run the Linux driver with
`--case first_success` and `--case first_pipe` separately. The latter
uses two real pipes and checks both EOF orders, an open empty loser,
a zero byte and a partially consumed losing read.
The [completion tests](../spec/native/adamas_scheduler_completion_spec.cr)
vary two input times independently from 0 through 7 ms. If one input
arrives at 2 ms and the other at 4 ms, three milliseconds of work after
the first delivery must finish at 5 ms with both results available. A native
test admits a byte to one of two pipes. Only the consumer of that byte
can write to the other pipe. Both orders must succeed. The suite also
exercises a parked reader, repeated positions, cursor copies, partial reads
and reuse. Run the Linux driver with `--case completions` to check the
native and replay exports together with the heap counters.
In ordinary builds the [deadline tests](../spec/native/fixtures/hosted_scheduler/deadlines.c)
control the monotonic clock to exercise equal deadlines, overflow and
timer removal after a commit. The [event tests](../spec/native/fixtures/hosted_scheduler/events.c)
exercise readiness exactly at a deadline and retry after a task fails.
Re-run them alongside the existing event loop and stream specs when
changing the compiler, runtime, toolchain or host ABI. The baseline at
63e5e23 rejects a parsed channel constructor in a spawn program.
