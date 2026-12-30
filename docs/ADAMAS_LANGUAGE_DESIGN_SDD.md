# Adamas Language Design SDD

**Design direction · 2026-12-29 · baseline `bc3d0596`.** Adamas is an
independent systems language with a familiar Crystal surface. The product
goal is a self-hosted compiler written in Adamas. We retain a versioned
Crystal input profile for migration, differential tests and the current
compiler. Full Crystal, standard-library and Shards compatibility are outside
the release requirements.

This document decides what to target. Individual choices below are proposals
for the first stable edition, open to the counterexamples below. They grant
no new syntax, executable capability, bootstrap stage or automatic rewrite.
[FEATURES](../FEATURES.md) and the [Frontier](FRONTIER_SDD.md) describe
what works today. The [evolution SDD](ADAMAS_LANGUAGE_EVOLUTION_SDD.md)
owns the detailed experimental grammar and historical alternatives.

The [standard library review](ADAMAS_STDLIB_SDD.md) applies these choices
to ownership, method names, byte views and paired allocating and
`no alloc` operations. The proposed pairs are subject to conformance tests.
The [byte arithmetic example](ADAMAS_STDLIB_SDD.md#why-revisit-the-view-name)
exposes a language decision. For a `UInt8` element and an `Int32` operand,
decide between explicit widening and a value-preserving promotion before
stabilizing the view API.

## What a program can rely on

| Input | Contract | Failure policy |
| --- | --- | --- |
| `.cr` | Compare each admitted facility against [Crystal 1.21.1](https://github.com/crystal-lang/crystal/tree/73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef) with extensions off. List exact library modules, target and phase covered. | Preserve admitted behavior. Report the first unsupported construct or dependency with its source range. Never retry as Adamas. |
| `.adm` | Adamas owns name lookup, effects, safety and scheduling. The root requires `--experimental-adamas`. Local imports admit [scalar functions](FRONTIER_SDD.md#multi-file-adamas-modules), [borrowed inputs](FRONTIER_SDD.md#borrowed-slices-across-modules) and [explicit value and error exports](FRONTIER_SDD.md#exported-value-types-and-errors). | Refuse missing evidence before publishing an artifact. Never retry under Crystal or enable a legacy runtime implicitly. |
| Shared compiler source during migration | Same source bytes exercised by the pinned compiler and both Adamas profiles, with a recorded result and dependency set. | A parser pass alone cannot admit a unit. Shrink or adapt the unit when a consumer disagrees. This test set adds no language mode. |

Keep one frontend and one semantic representation where the rules coincide.
Bind profile and edition to each source revision, parsed tree, interface,
specialization, cache entry and diagnostic. Changing only the extension must
invalidate affected work. Future interoperation starts at a concrete typed
export with a declared ABI, error mapping, ownership and effects. Each body,
including default expressions, keeps its defining profile. A transitive
dependency cannot inject overloads, extensions or macros into its importer.
Until that boundary is checked, keep local cross-profile imports closed.

## Construct decisions

Keep a construct when its call target, lifetime and failure behavior remain
clear from the local code and declared interface. Tighten it when two
plausible readings lead to different effects. Exclude it when correctness
depends on ambient state with no bounded contract. Add language support
when a library alone cannot enforce the guarantee across callers.

The inventory follows the [Crystal 1.21 language reference](https://crystal-lang.org/reference/1.21/syntax_and_semantics/index.html).
**Keep** retains a familiar contract in the target language. **Improve**
specifies a deliberate restriction or changed meaning. **Exclude** applies
to new Adamas source only. **Add** describes a first-class Adamas contract.
Rows cover the target even when the current parser or backend is narrower.

### Keep

| Crystal family | Adamas choice | Check before admission |
| --- | --- | --- |
| Files, comments, expressions | UTF-8 source, `#` comments, newline-separated statements, expression values and explicit `end` for every multiline block. | Preserve byte ranges through CRLF, comments and non-ASCII identifiers. A missing inner `end` gets its own diagnostic. |
| Names and storage | Locals, constants, `self`, visible `@field` storage, `::` qualification, predicate `?` and conventional `!` suffixes. A name alone conveys no effect proof. | Distinguish a local, a zero-argument call and a field. Preserve `read?` as a name. |
| Scalar literals | `nil`, `Bool`, fixed-width signed and unsigned integers, floats, character scalars, strings, escapes and interpolation. Keep explicit radix and width suffixes. | Test min/max, conversion errors, Unicode scalars versus bytes and evaluation order inside interpolation. |
| Data and assignment | Tuples, named tuples, collection literals, inclusive and exclusive ranges, destructuring, indexing and compound assignment. | Evaluate a side-effecting receiver and index once. Preserve right-hand evaluation order on swaps and overlapping writes. |
| Control flow | `if`, `elsif`, `unless`, `else`, `while`, `until`, `break`, `next`, `return` and final-expression results. Retain simple postfix guards and ternaries with stable grouping. | A skipped arm has no effects. Check early exits from nested loops and cleanup. |
| Functions | `def`, methods, typed parameters, overloads, named and default arguments, operators, constructors and explicit visibility. | Test competing overloads, named argument order, default side effects and ambiguous calls. |
| Products and names | `struct` values, `class` references, `module` namespaces, constants, aliases and enums. Keep a visible difference between copying a value and sharing identity. | Copy then mutate, observe identity, distinguish aliases from distinct nominal types. |

### Improve

| Area | Adamas choice | Cost or migration test |
| --- | --- | --- |
| Conditions and logic | Conditions and Boolean operators require `Bool`. Canonical `and` and `or` use the existing `&&` and `\|\|` precedence and short circuit. Keep prefix `!`. | Reject both `if 0` and `if 1`. Spell presence tests explicitly. Verify a skipped failing operand and reject operand-returning default idioms. |
| Calls and blocks | Prefer `f(x)`, `do … end` or a short brace block. Admit omitted parentheses only with unique attachment. Keep `yield` for a synchronous block. A stored Proc needs a capture and escape contract. | Check `outer inner(x) do … end` against the parenthesized owners. Refuse ambiguity and nonlocal exits from escaping callbacks. |
| Type spelling and inference | Canonical `def f(x : T) : R`, `Array(T)` and `T \| U`. Reserve arrows as the preferred spelling for callable types. Keep admitted result arrows and `Array of T` readable in their existing positions. | Format aliases only after same-profile reparse and binding equality. A same-line `or` following a result type cannot become a type union. |
| Generics and argument packs | Infer private locals and bounded private signatures. Declare exported types, `type T` binders, named constraints and typed positional or named packs. Migrate explicit Crystal `forall` binders. Mutable collections are invariant. | Reject conflicting bindings, private methods satisfying public requirements and writing a sibling type through a widened array. |
| Unions and narrowing | Retain `T?`, explicit presence checks, `is_a?`, `nil?`, checked `as` and optional `as?`. Invalidate narrowing on a possible alias write or suspension. Keep `typeof` in checked type contexts. | Reject stale narrowing. Distinguish absence, failed conversion and an operation returning a typed error. |
| Selection | Keep ordered `case … when` for choices with a fallback. Use `match` for exhaustive decomposition. Use `in` and `not in` for membership. | Evaluate the subject once. A guard cannot cover a whole variant. A new variant invalidates dependent exhaustive consumers. |
| Object composition | Keep explicit abstract interfaces, implementations, overrides, `super` and closed hierarchies. Scope `include`, `extend` and extension methods through explicit imports with conflict checks. | Require an explicit resolution for conflicting members. Adding an unrelated import must preserve the selected call. |
| Collections and iteration | Separate owned Array, Hash and String storage from borrowed views. Keep eager collection operations and explicit lazy iterators. Symbols, regexes and builders need declared library costs. | Check empty literal inference, map order contracts, early cursor close, escaping captures and hidden allocations in interpolation. |
| Indexing | Keep the existing [Array distinction](ADAMAS_LANGUAGE_EVOLUTION_SDD.md#arrays-and-element-views) between a literal from the end and a computed negative. Byte views require nonnegative offsets and lengths within the live prefix. | Exercise `a[-1]`, `a[i]` with `i = -1`, and both forms on a byte view. Empty and one-past-end accesses fail. |
| Numeric conversions | Checked ordinary integer operations. Make wrapping, narrowing and rounding explicit. Keep arithmetic traps distinct from recoverable failures. | Test overflow, signedness boundaries and short circuit in both build modes. No implicit loss of precision at a call. |
| Resources and exceptions | Preserve lexical cleanup, including the useful behavior of `ensure`. Port expected `raise`/`rescue` paths to `fails E` and typed recovery. | Follow the [cursor rule](ADAMAS_LANGUAGE_EVOLUTION_SDD.md#failure-on-closing-an-owned-frame-cursor). Keep a body error primary and expose the cleanup failure separately. A lone close failure replaces success. |
| Annotations and build inputs | Keep typed annotations with namespaced consumers and explicit target flags. Define `sizeof`, `alignof` and `offsetof` against the selected representation. | Changing a consumed annotation or target layout invalidates dependent code. A missing flag cannot silently select a host layout. |
| C interop | Keep `lib`, `fun`, fixed-layout structs and unions, enum representation, callbacks and layout queries under explicit target contracts. | Prove lifetime, nullability, alignment, `out` writes, calling convention and error mapping. Check variadic promotions and callback lifetimes. Reject unwinding through C. |

### Exclude

| Outside the Adamas core | Migration path and reason |
| --- | --- |
| Global reopening of imported classes, implicit monkey patches, import-order dispatch and unrestricted `method_missing` | Use a wrapper, explicit implementation or imported extension. Record which declaration won. Silent retargeting makes review and incremental builds unreliable. |
| Truthiness, unchecked `not_nil!` as a proof, implicit unsafe casts and untyped public duck typing | Require a Boolean test, pattern, checked conversion or a named requirement. `responds_to?` can refine local knowledge only. A private method can exist without being callable. |
| Unrestricted textual macros, expansion hooks, compile-time shell commands, ambient ENV and file reads | Replace `getter`, `property` and `record` macros with explicit declarations or bounded derives. Register embedded resources as inputs. Make process execution an ordinary explicit API, including for backtick commands. |
| Hidden shared mutation through globals or `@@` and correctness that depends on finalizer timing | Pass state explicitly or publish it under a synchronization contract. Use lexical resource release. A synchronized ID generator still needs an identity and lifetime test. |
| Implicit Crystal `require` in Adamas, ambient prelude additions and wildcard load order | Declare module imports and versioned library dependencies. Keep `require` in the Crystal profile. A reordered unrelated file must leave binding unchanged. |
| Unchecked exception escape, implicit detached fibers and silent failures of abandoned tasks | Keep a legacy adapter at an audited boundary. Give new work a scope, a result and a failure observer. Let callers choose recovery or propagation. |
| Implicit raw-pointer escape, unchecked reads of uninitialized bytes, inline assembly in safe code | Keep target-specific unsafe operations isolated behind a reviewed interface. An uninitialized buffer is usable as a write destination. A read requires evidence of initialization. |
| Two meanings for one short spelling | Keep `try read()` for propagation. Keep `read?` and `items[i]?` distinct. Defer postfix `?.` propagation and use explicit presence matching until a single meaning survives migration tests. |

### Add

| Adamas contract | What the caller can infer | Counterexample to test |
| --- | --- | --- |
| Explicit modules, imports and typed exports | An interface declares names, result, effects, borrowed inputs, lifetime and dependency identity. An implementation edit can reuse callers only while their consumed facts hold. | Change an imported borrow to retention or add a competing overload. Clean and warm compilations must agree. |
| Payload enums, exhaustive `match`, `fails E`, `fail =>`, `try` and typed recovery | A successful value, absence, a recoverable failure, cancellation and a trap have different meanings. A failure survives calls, task joins and C status mapping. | Add a variant to a previously complete handler. Observe a dropped worker error. Verify that recovering a different error cannot erase it. |
| `no alloc` and `no raise` | Verify allocation and unwinding separately along every reachable path in the declared proof domain. Both permit typed errors, output writes and checked traps. Neither implies purity, totality or a time bound. | Introduce a hidden allocation via a helper or a closure. Reject unknown external effects. Check output changed before a failure. |
| Safe byte views, ownership and publication | A borrow points into a live initialized region. The [hybrid model](MEMORY_SDD.md) chooses placement separately from reclamation. ARC, atomic ARC and GC do not prove exclusive mutation. | Reject a returned local view, a second write while borrowed and unsynchronized publication. Move a live task frame without losing the referent. |
| Structured concurrency | `scope` bounds work. `spawn`, async calls, channels and `await` compose. Wait sequentially for a dependency, start siblings before waiting for concurrency. `try await` propagates and `match await` recovers. | Compare FIFO traces including cancellation, cleanup, failures and slot reuse. Never equate concurrency with parallel execution on CPU cores. |
| Task combinators and events | Distinguish ordered settlement, completion order and first success with loser cancellation. Chain dependent work with `.then` or nested callbacks. Port multiplexed `select` to `listen … do` with `on … do … end` per arm and an outer `end`. Keep `idle_ms` distinct from a one-shot deadline. | Race a timeout with a channel, task completion and I/O readiness. Exercise an idle interval, an all-failed race and cancellation inside a continuation. |
| Replay and proof tooling | Expose source ranges, chosen calls, effect paths and allocation decisions. Replay virtual time and scripted readiness. | Run the same trace twice. A changed event, error payload or extra allocation must fail the corresponding comparison. |

A normal compiler may allocate. A `no alloc` claim applies only to its
checked region and declared host boundary. Preserve evidence through HIR,
MIR, transformations, ABI lowering and the runtime wherever those layers
participate. Recheck emitted artifacts and real failure paths. A fast loop,
a source annotation or a zero counter on one run cannot establish the claim.

## How the choices survive a port

* **Unchanged caller, different result.** In the pinned Crystal control,
  `read_frame` calls `decode(7)`. The unrestricted overload returns 10.
  Requiring another file with `decode(value : Int32)` changes the return to
  20 in either import order. Preserve this in the legacy profile where
  admitted. In Adamas, importing an unrelated module must leave 10 intact.
  An explicit extension import may change the selection or report ambiguity.
  See the [lookup experiment](ADAMAS_LANGUAGE_EVOLUTION_SDD.md#modules-and-mixed-profile-calls).
* **Same tokens, different operation.** In [the Crystal parser control](../spec/frontend/adamas_try_prefix_spec.cr)
  `try(value)` calls a method. Adamas parses a propagation prefix, even with
  a [method of that name](../spec/native/hosted_scalar_export_refusal_spec.cr).
  A migration tool must flag the collision and require a rename or explicit
  disambiguation. Never implement migration by changing the suffix alone.
* **Same index, different storage.** A Crystal `Bytes` view over 20 and 30
  can read 30 at computed index −1 and mutate the element. A scheduled
  borrowed byte view rejects −1 and grants no write permission. Preserve
  [range and lifetime checks](FRONTIER_SDD.md#borrowed-byte-slices) even
  when a compatible library call would accept it.

The [packet decoder](../spec/native/fixtures/hosted_scheduler/slice_reports.adm)
is the single-file control for a borrowed input.

```adm
def decode_pair(left : Slice(UInt8), right : Slice(UInt8)) : Tuple(Int32, Bool) no alloc
  first = pair_value(left)
  second = pair_value(right.slice(0, 2))
  {first + second, right[1] != 255}
end
```

The worker owns the buffer, bounds the read and handles truncation. Its
parent awaits a typed result. The [multi-file tests](../spec/native/adamas_scheduler_module_slice_spec.cr)
split the decoder and its helper into two modules and run the same C
client. The worker borrows the input for the entire synchronous call.
The helper cannot keep the view after returning. Check the same result,
FIFO turns, observed or unobserved errors, cleanup and allocation proof
when moving a helper. Reject a version that stores a view, allocates in
a nested helper or reuses stale effect metadata.
The [three-file version](../spec/native/fixtures/hosted_scheduler/module_reports/main.adm)
uses a public struct, a transparent alias and a payload error enum. The
caller imports both the function and its signature types. Inference cannot
bypass this requirement. A fallible synchronous call uses `try` or
`match`. The worker can propagate its failure to `match await` in the parent.
The [four-file version](../spec/native/fixtures/hosted_scheduler/module_async/main.adm)
moves the entire worker into another module. A worker receives ownership
of a descriptor and creates its own buffer. Only synchronous helpers can
borrow the buffer. Importing a worker preserves its typed failure domain
and the caller's responsibility to observe failures.
Current scheduled helpers have narrower limits than general functions.
See [typed workers](FRONTIER_SDD.md#typed-worker-values) and
[task semantics](FRONTIER_SDD.md#experimental-adamas-task-frontier).

## Bootstrap by successive replacement

Two questions have separate answers. Can we write useful compiler code in
the shared subset? **Yes, for individual functions.** Can today's Adamas
compile the compiler? **No.** The following probes use `bc3d0596`, the
pinned Crystal 1.21.1 compiler and library, and a manifested macOS arm64
release target. The development CLI was built from `bin/adamas-v2.cr` by
Crystal. No bootstrap stage was produced.

### A bounded lexer experiment

Lift [the lexer's `hexadecimal_digit?`](../src/adamas_v2/frontend/lex_item.cr#L693-L695)
to a root function, dropping `private`. Both Adamas profiles refused the
predicate suffix at this position. Dropping the suffix let the experimental
profile execute the original Boolean expression. The base native scalar
path refused its syntax. An `elsif` rewrite also failed in both native
paths. These are implementation limits. Keep the preferred predicate name
and structured branches in the target language.

A shared implementation used decimal constants and nested `if … else … end`.
Its decision sequence, in order, was as follows.

| First satisfied test | `byte < 48` | `byte <= 57` | `byte < 65` | `byte <= 70` | `byte < 97` | Otherwise |
| --- | --- | --- | --- | --- | --- | --- |
| Result | false | true | false | true | false | `byte <= 102` |

For reproduction, evaluate the original and adapted `Int32 → Bool` predicates
under the pin for 0 through 255. Cross-check membership in ASCII
`0123456789ABCDEFabcdef`. Generate 16 roots of 16 consecutive inputs each.
Each root contains the adapted function, a `check(byte : Int32, expected : Bool) : Int32`
helper returning 0 for equality and 1 otherwise, and the sum of its 16 calls.
Use identical bytes for each profile pair. Run the [native harness](../spec/native/adamas_boolean_short_circuit_spec.cr)
with each root's profile, `harness: true` and release mode. Both profiles
returned `VALUE 0` for all 16 groups. All 256 cases agreed, with 22 positive
inputs. Changing `byte <= 70` to `byte < 70` produced exactly one mismatch
in the group containing 70 in each profile. This covers byte classification only. It exercises no lexer state,
Unicode handling, module imports or compiler-wide equivalence.

A separate product CLI control split `identity(n : Int32) : Int32` into
`digits` with `require "./digits"` and `identity(70)` in the root. The
`.cr` pair built and exited successfully. The `.adm` pair stopped at
`Discovery/UnsupportedRequire` with no executable, as required by the
[resolver](../src/adamas_v2/compiler/local_require_resolver.cr).
That control still applies to `require`. [Step 69](FRONTIER_SDD.md#multi-file-adamas-modules)
uses `import "./digits"` and `export def` to exercise a byte classifier
across two Adamas files. The [CLI](../bin/adamas-v2.cr#L19-L28) still limits
projects to eight units, 16 edges, depth four and 65,536 aggregate bytes.

### What has to move

With `PIN` set to the pinned Crystal source root and `CRYSTAL_PATH=$PIN/src`,
run the following from the repository root.

```sh
"$PIN/.build/crystal" tool dependencies --no-color -i "$PIN/src" -i "$PWD" -f flat bin/adamas-v2.cr
```

Counting unique real paths yielded **398 repository and 311 upstream
source dependencies**, excluding the entry. This describes one development
build. It is neither a minimum nor a complete build manifest. For example,
[the scheduler backend](../src/adamas_v2/native/scheduler/backend.cr#L25-L33)
embeds C and header files through `read_file`. Recount after any change to
roots, source, pin, target, flags, prelude or resolution paths. Capture
non-source inputs and tool invocations separately.

| Iteration | Work and exit test | What stays outside the new core |
| --- | --- | --- |
| 0. Freeze the bridge | Record the existing Crystal host, dependency graph and observable compiler behavior. Inventory uses of excluded features by owning component and replacement. Forbid new dependencies on them in shared units from the first port. | Grandfather existing host code explicitly. Keep legacy parsing, diagnostics and oracle fixtures for excluded source constructs. |
| 1. Extract leaf functions | Start with the classifier above. Port a second, independently selected scanner operation with source offsets, EOF and invalid bytes. Run each side by side on the same inputs, including rejection spans. | Replace macro-generated accessors with explicit fields and methods. Keep adapters for host strings, exceptions and file access. |
| 2. Establish a module boundary | Compile two Adamas units with explicit imports. Then move a real scanner helper across that boundary. Test visibility, cycles, duplicate names, dependency edits and clean versus cached results. | Keep the old `require` loader for legacy input. Cross-language linking needs its own checked ABI. |
| 3. Move state and services | Port source ownership, token storage, parsing, resolution, typed IR and emission incrementally. Supply owned text, vectors, maps, sets, arenas, diagnostics and a minimal driver for files, arguments and processes. Compare output and effects at each replacement. | Replace [the shared ID counter](../src/adamas_v2/frontend/source_revision.cr#L1-L11) with explicit synchronized state. Register embedded bytes and generation inputs. Isolate JSON, hashing and native tool adapters until replaced. |
| 4. Close the compiler | Compile the complete Adamas compiler with the bridge and then with its own output. Run the independent tests below. Remove each adapter from the new closure only after its last consumer moves. | Retain the old compiler as an oracle and rollback path. Keep the toolchain and runtime dependencies visible. |

Advance only after each exit test passes. A new Adamas-only unit
may use a feature once the bridge can compile it. Only shared units must
remain readable by Crystal. Track files still requiring the host, reachable
excluded constructs and missing runtime services separately. Shrinking a
file count by concatenation is no progress.

### Stage identity and evidence

* A smaller self-compiling kernel is a useful rehearsal. Record its own
  closure and missing product features. Only the complete compiler manifest
  and the required external program corpus qualify for the product chain.
* The [legacy ladder](BOOTSTRAP_SDD.md#stage-vocabulary-and-invariant-inputs)
  retains `S0 → S1 → S2 → S3` on its frozen Crystal-readable inputs. Its
  requirements remain in force for claims about that ladder. Completing it
  is optional for the Adamas path.
* For the proposed Adamas path, pinned `S0` builds a Crystal-readable bridge
  `B`. Freeze a separate compiler manifest `P` with all handwritten compiler
  units in `.adm`. Build **`B(P) → A1`, `A1(P) → A2`, `A2(P) → A3`**.
  `A1` is bridge-produced. `A2` is the first self-produced compiler.
  Require `A3` and the behavioral gates before claiming a bounded chain.
  Replacing the bridge or changing `P` starts a new chain.
* Record exact source bytes, generated inputs and producers, import edges,
  resources, compiler identity, options, target, runtime, ABI, SDK, backend
  tools, environment access and budgets. Use clean outputs. Keep identical
  inputs for all three builds except the producer and output location.
  A declared C runtime, assembler, LLVM or linker may remain. Describe pure
  Adamas **compiler source** separately from a wholly Adamas toolchain.
* In successor builds remove Crystal, its standard library, the bridge and
  earlier compiler binaries other than the producer. Audit subprocesses,
  file access and linked inputs. Reject generated Crystal, linked Crystal
  runtime code, hidden host components, delegation and stale artifacts. A C
  service implementing the compiler proper also breaks the compiler-source
  claim. Deny a required input to verify that the build fails closed.
* Exercise each compiler on held-out valid and invalid programs, including
  non-compiler applications. Compare acceptance, diagnostic class and span,
  observable execution, effects, ABI, task traces and checked allocation
  claims. Include a changed compiler input in a separate negative run to
  expose reuse of a canned output. Report binary identity separately from
  semantic agreement. Agreement among descendants cannot catch a shared
  compiler bug. Use independent expectations and pinned controls where valid.

## What would change the decision

The strongest case for full compatibility is using existing shards
unchanged, especially macro-heavy libraries. A separate language gives up
that promise and can impose a substantial porting cost. A clean break also
loses useful oracle tests and familiar code. Preserve the tested common
surface and measure what developers actually need.

Before widening compatibility, freeze three external workloads with their
dependencies and expected results. Include a library using derives, a CLI
with file and process errors and an event-driven service. Compare unchanged
`.cr` use, a typed adapter and an idiomatic port on the same target. Record
blocked dependencies, manual edits, changed behavior, first successful build
and ongoing adapter maintenance. If several workloads need the same omitted
facility and a scoped interface cannot preserve behavior, reopen that row
with its smallest counterexample. If a new spelling hides a different effect,
prefer an explicit operation or a diagnostic.

**First implementation gate.** Put the byte classifier and one held-out
scanner operation under repeatable shared-source tests. Use the end of a
line comment at CRLF, lone LF and EOF as the second case. Compare exact
byte offsets and diagnostic spans on invalid input. Preserve the original
Crystal control and the two-unit `require` refusal. Explicit Adamas imports
now have a positive native build and fresh-capture tests for changed bodies
and removed exports. [Step 70](FRONTIER_SDD.md#borrowed-slices-across-modules)
checks the lifetime of a borrowed prefix across files and compares a
bounded Adamas comment scanner with the current lexer.
[Step 71](FRONTIER_SDD.md#exported-value-types-and-errors) moves the
declaration identity and typed error checks across module boundaries.
[Step 72](FRONTIER_SDD.md#exported-async-workers) applies those checks
to scoped launches and propagates resource requirements by declaration.
This leaves shared-source compilation, source encoding diagnostics, the full lexer
and cached interface reuse open. Keep the last passing host and old
interface available for rollback.
