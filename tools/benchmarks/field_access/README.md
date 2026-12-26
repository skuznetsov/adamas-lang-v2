# Field access comparison

From the repository root, set `ADAMAS_CRYSTAL` and `CRYSTAL_PATH` to the pinned
Crystal 1.21.1 toolchain as in the [benchmark setup](../README.md), then run:

```sh
python3 tools/benchmarks/field_access/run.py
python3 tools/benchmarks/field_access/run.py --update
python3 tools/benchmarks/field_access/run.py --step
python3 tools/benchmarks/field_access/run.py --factory
python3 tools/benchmarks/field_access/run.py --loops
python3 tools/benchmarks/field_access/run.py --arrays
```

The runner uses the native toolchain manifest (or
`ADAMAS_TEST_TOOLCHAIN_MANIFEST`), enabling `bdwgc-8.2.12-hybrid-arc-v1` in a
temporary copy. It requires Rust, the manifest's Clang and LLVM tools,
and `llvm-objcopy` and `llvm-objdump` next to `llc`. The
driver compiles the thread publication fixture with `ProductCompiler`, release
mode and `ElideLocalOwnership`. It exports the sealed `bump` symbol before
assembly. The runner renames the fixture's `main` in a copy of the resulting
object so the shared C harness can supply its own. The fixture is not executed.

Rust uses a `repr(C)` object with the same class header and field offset. Both
inputs use the eight-byte object layout without an ownership count. Rust and the
emitted leaf use wrapping 32-bit addition. Rust and the harness use O2 without
LTO. The Adamas backend uses its release O2 pipeline. The driver checks the
planned object layout. The runner disassembles both leaf symbols before timing.

The harness calls both leaves through the same indirect call loop. It uses
256 hot objects or 1,048,576 shuffled objects, varies the delta each round,
checks the first 256 objects separately at five deltas including both signed
extremes, verifies every batch of 8,388,608 calls against a separately computed
checksum and rejects an incorrect leaf. It discards two warmups and alternates
order for twelve samples, six in each order. Output includes raw elapsed
times, the range and median nanoseconds per call. Temporary files are
removed on exit.

This measures a field read and add including indirect call, indexing and
checksum costs. Shuffled results also include memory access costs. It does not
measure allocation, ownership operations, whole programs, or prove that either
compiler generally outperforms the other. The deterministic workload and
shared host can affect timings. Inspect the disassembly and sample spread.

The command `python3 tools/benchmarks/field_access/run.py --update`
compiles the source-authored [`Counter#advance`](../../../spec/native/fixtures/instance-stack-update/main.cr)
fixture with `bdwgc-8.2.12-hybrid-stack-v1` and ownership elision. The driver
requires a stack allocation and rejects collector, malloc, free and ownership
operations before exporting the sealed leaf. The Rust leaf uses a safe
`&mut` reference and wrapping addition with the same eight-byte layout. Only
the leaf's linkage and name change for the harness.

Both leaves use the same indirect-call loop. Each call updates the value and
returns the new value. The harness checks signed boundary cases, return values,
stored values and the unchanged header. A leaf returning the correct sum
without storing it must fail. Before each timed batch the harness restores
the initial objects. Afterward it checks the return checksum and every
object's final state against a separately computed reference. Reset and
verification run outside the timed interval. This measures a leaf update
with indexing, indirect-call and checksum costs. The timed objects are in
a C-allocated array with the checked class ID and layout. The reset touches
the array before timing, so shuffled access need not be cold. Allocation
and whole-program ownership costs are outside this comparison.

## Conditional updates

`--step` selects the stack profile and the source-authored
[`Counter#step`](../../../spec/native/fixtures/instance-bridge-field-calls/main.cr).
The driver checks a twelve-byte object with fields at offsets four
and eight. Both leaves update the first field and return the second.
Positive values use checked addition. Other values use wrapping
subtraction. The Rust implementation takes a safe mutable borrow and
uses a static library for its abort path. Adamas traps on overflow.
The [shared harness](step_harness.c) rejects inputs that would take
either failure path and checks both branch directions, sign changes,
wrapping, the complete final object array and the return checksum.
The checksum alone would miss a deleted store. A control returning the
unchanged second field without writing must fail the transition checks.

Each timed sample includes the common index and delta calculation, the
indirect call and the checksum. As with `--update`, allocation, reset and
validation are outside timing. Both linked symbols are disassembled.
On Apple M2 Max with Adamas `24e77c9` and LLVM 22.1.8, the normal path
had one extra register move compared with Rust 1.100.1 and LLVM 23.1.8.
The following medians are ns per call. Runs 1 and 2 overlapped other
tests. Run 3 followed those tests on the shared host.

| Workload | Run | Adamas | Rust |
|---|---:|---:|---:|
| Hot | 1 | 1.717 | 1.790 |
| Hot | 2 | 1.978 | 1.980 |
| Hot | 3 | 1.547 | 1.544 |
| Shuffled | 1 | 8.259 | 7.972 |
| Shuffled | 2 | 8.745 | 8.371 |
| Shuffled | 3 | 6.952 | 6.839 |

The sample ranges overlap in each pair. Rust had a lower shuffled
median on all three runs. These observations do not establish a speed
advantage for Adamas or isolate the cost of a single memory operation.
Recheck on changes to the leaf, layout, toolchain or driver.

## Two-object factories

`--factory` selects the stack profile and the source-authored
[`Holder#wrap`, `Holder#item` and `Node#read`](../../../spec/native/fixtures/instance-bridge-independent-factories/main.cr).
`wrap` initializes two holders in caller storage and returns one of them
by a runtime choice. The driver checks both object layouts, the choice,
the checked read and the absence of heap and ownership operations.

The [Rust version](factory.rs) forbids unsafe code. Its lifetimes let each
holder borrow a node, and the two outputs are separate mutable borrows.
Its functions are reached through statics that the runner renames for
the C harness. The abort path comes from a static library.

The [factory harness](factory_harness.c) times all three calls and its own
checks of the returned addresses. It compares each checksum with a separate
computation and then checks every object. A control that returns the first
holder and leaves the second unwritten must fail. Allocation, reset and
the final object checks are outside timing.

## Loops

`--loops` compiles the [loop fixture](../../../spec/native/fixtures/instance-method-loops/main.cr)
with `bdwgc-8.2.12-hybrid-stack-v1` and ownership elision, and exports four
methods of `Pair`. The driver checks the layout, requires a loop and the
expected arithmetic in each body, and rejects collector, malloc, free and
ownership operations. The [Rust loops](loops.rs) do the same over a safe
`&mut`, with `checked_add` and an abort where Adamas has a checked `+`.

| Method | Work per iteration |
|---|---|
| `fibonacci` | Two field updates with a wrapping addition |
| `gcd` | One of two arms, selected by the values |
| `rows` | A checked addition in a nested loop |
| `walk` | Three ranges of the counter, field updates and checked additions |

The [harness](loop_harness.c) first compares each method with a separate
reference on small and extreme fields and on negative, zero and small
counts. The reference uses Euclid's division for `gcd` and a product for
`rows`. A Fibonacci loop without its stores and a nested loop with one row
less must fail. The timed part uses 256 objects. Every sample checks the sum
of the results and the final state of all objects. Times are per iteration,
and the iterations come from the reference.

On Apple M2 Max with Adamas `ee55571` (LLVM 22.1.8) and Rust 1.100.1
(LLVM 23.1.8), forty processes ran for each link order. Each cell gives the
median ratio of the minima within one process and the processes with Adamas
lower and higher. The times are the median minima with Adamas linked first.

| Loop | Adamas, ns | Rust, ns | Adamas linked first | Rust linked first |
|---|---:|---:|---:|---:|
| `fibonacci` | 0.324 | 0.323 | 1.002, 11/29 | 0.999, 22/18 |
| `gcd` | 0.992 | 0.986 | 1.006, 2/38 | 0.989, 37/3 |
| `rows` | 0.356 | 0.356 | 1.003, 17/23 | 0.948, 40/0 |
| `walk` | 0.591 | 0.614 | 0.961, 40/0 | 0.971, 40/0 |

The first three have no lead that survives a change of the link order. Both
compilers emit the same instructions for `gcd`, so its differences do not
come from the generated code. `walk` is 3 to 4% faster in both orders. There the
machine code differs: Adamas loads `@a` again in each iteration, while Rust
keeps it in a register and has other branches. The cause of the difference
has not been isolated, and one loop is no evidence of a general lead.

## Arrays

`--arrays` compiles the [array fixture](../../../spec/native/fixtures/instance-array-methods/main.cr)
in the same way and exports five methods of `Samples`, an object with two
arrays of 256 `Int32` elements. An index check stays unless LLVM proves it
away. The [Rust loops](arrays.rs) use a safe `&mut` and `usize` indices.

| Method | Work per iteration |
|---|---|
| `sum` | A read in order, which both compilers vectorize |
| `follow` | A read whose result is the next index |
| `tally` | A counter in one array, selected by an element of the other |
| `primes` | A store in the sieve of Eratosthenes |
| `sort` | A comparison and a move of an insertion sort |

The [harness](array_harness.c) compares each method with a separate
reference on six kinds of content and on counts from the smallest `Int32` to
past the length, except where the reference would leave the array. It checks
the result and the complete object. A sum that stops early and a sort without
its stores must fail.

The two sides do not check the same things. In Adamas `+` traps on overflow,
and a negative index of a `.cr` array counts from the end, as in Crystal. Rust
wraps here and panics at any index outside the array.

On Apple M2 Max with Adamas `f9f90bd` (LLVM 22.1.8) and Rust 1.100.1
(LLVM 23.1.8), forty processes ran for each link order. The columns are those
of the loop table.

| Loop | Adamas, ns | Rust, ns | Adamas linked first | Rust linked first |
|---|---:|---:|---:|---:|
| `sum` | 0.038 | 0.040 | 0.961, 40/0 | 0.962, 40/0 |
| `follow` | 0.980 | 0.983 | 0.998, 35/4 | 0.997, 28/10 |
| `tally` | 0.483 | 0.487 | 0.990, 40/0 | 0.990, 40/0 |
| `primes` | 0.374 | 0.391 | 0.954, 39/1 | 0.971, 40/0 |
| `sort` | 0.516 | 0.506 | 1.019, 2/38 | 1.017, 1/39 |

The position of the code alone moves `sort` by about 3%. The previous commit,
measured again right after this table, gave 0.986 and 0.989. Its `sort` has the
same instructions and starts 16 bytes later. So the table shows no lead of
either side in `sort`, and none in the other loops where the gap is that small.

Three changes to the compiler account for most of the table. The first moved the
adjustment of negative indices out of the normal path. Before it `follow` took
1.819 ns and `tally` 0.555 ns. The second removed overflow checks that cannot
fail. Before it `primes` took 0.428 ns and `sort` 0.517 ns, 9% and 1% more
than Rust. The additions left behind are plain `add` instructions. With `nsw`
LLVM unrolled the inner loop of `primes` four times and computed its length
with two divisions at each entry. Then `primes` took 0.610 ns and `sort`
0.607 ns. The third reuses the checked position when `tally` writes back the
element that it has just read. Before it `tally` took 0.502 ns, 3% more than
Rust. Arrays longer than 256 elements were not measured.

The Rust forms matter as much. An element cast directly to `usize` extends the
sign, and `follow` then takes 1.47 ns. A sieve with a `while` loop takes
0.63 ns. The table uses the faster form of each.

## Repeated runs

`--runs N` starts N separate harness processes. Each takes twelve samples
per group. Interference mostly adds time, so compare the best sample of
each process and check how far those minima spread. `--rust-first` swaps
the link order. Use it before trusting any small difference.

The table has forty processes per row on an Apple M2 Max with a load
average between three and four, Adamas `5600c12` (LLVM 22.1.8) and Rust
1.100.1 (LLVM 23.1.8). Times are ns per call: the overall best, then the
median of the forty minima. The ratio is the median Adamas/Rust ratio of
the minima within one process. The last column counts the processes in
which Adamas had the lower minimum.

| Operation | Adamas | Rust | Ratio | Adamas lower |
|---|---:|---:|---:|---:|
| Read, hot | 0.898 / 0.911 | 0.890 / 0.912 | 0.996 | 24 |
| Read, shuffled | 0.888 / 0.914 | 0.893 / 0.913 | 1.003 | 17 |
| Update, hot | 0.889 / 0.909 | 0.891 / 0.906 | 1.003 | 13 |
| Update, shuffled | 1.020 / 1.059 | 1.027 / 1.070 | 1.000 | 20 |
| Step, hot | 1.509 / 1.534 | 1.508 / 1.530 | 0.998 | 24 |
| Step, shuffled | 6.320 / 6.589 | 6.161 / 6.399 | 1.023 | 7 |
| Factory, hot | 2.788 / 2.812 | 2.785 / 2.818 | 0.998 | 24 |
| Factory, shuffled | 16.910 / 17.165 | 16.812 / 17.164 | 1.000 | 19 |

In that revision only the shuffled step had a repeatable gap. With
`--rust-first` its ratio was again 1.023, with Adamas lower in 7 of 40.
Adamas ran `llc` for a generic processor, while Rust targets `apple-m1` on
macOS. The generic schedule added a register move and loaded the result
before the store.

The backends now pass `-mcpu=apple-m1` to `opt` and `llc` on arm64 macOS.
The normal paths of all measured functions then match Rust's in instruction
order. The step tests its sign with an equivalent comparison. The next table
repeats all modes in both link orders, again with forty processes per row.
Each cell gives the median ratio and the processes with Adamas lower and
higher; ties are omitted.

| Operation | Adamas linked first | Rust linked first |
|---|---:|---:|
| Read, hot | 1.000, 15/22 | 1.001, 19/21 |
| Read, shuffled | 1.000, 22/18 | 0.999, 26/13 |
| Update, hot | 1.000, 21/18 | 1.000, 22/18 |
| Update, shuffled | 1.000, 19/20 | 1.001, 16/22 |
| Step, hot | 0.773, 40/0 | 1.007, 8/32 |
| Step, shuffled | 1.012, 15/25 | 0.996, 26/14 |
| Factory, hot | 0.999, 24/16 | 1.001, 13/27 |
| Factory, shuffled | 1.002, 16/24 | 0.998, 20/20 |

The load average was between five and eleven during these runs, so compare
only the ratios with the first table. Absolute times rose for both compilers.

No gap above 0.1% keeps its direction in both link orders. The 0.773 for the
hot step is an effect of code placement, not a faster Adamas function: it
disappears when Rust is linked first. A repeatable result in one layout is
therefore not evidence about the compilers.

## Read and wrapping update measurements

On Apple M2 Max with Adamas `0ca5e5d` (LLVM 22.1.8) and Rust 1.100.1
(LLVM 23.1.8), the read leaves used the same three instructions. Both
update leaves used one load, one store, one add, one move and a return.
The table reports median ns per call for two separate runs of each command.
The first overlapped the end of the compiler suite. The second ran after it.

| Operation | Adamas, run 1 | Rust, run 1 | Adamas, run 2 | Rust, run 2 |
|---|---:|---:|---:|---:|
| Read, hot | 0.929 | 0.935 | 0.945 | 0.930 |
| Read, shuffled | 0.905 | 0.901 | 0.916 | 0.921 |
| Update, hot | 0.922 | 0.922 | 0.909 | 0.908 |
| Update, shuffled | 1.161 | 1.128 | 1.027 | 1.039 |

The ranges overlapped in all eight comparisons. The shuffled update
changed order between runs. These measurements give no consistent lead
to either compiler.

For the original nine-sample read-only comparison on arm64 Darwin,
Adamas at `f8de330` with LLVM 22.1.8 and Rust 1.100.1 with
LLVM 23.1.8 emitted exactly the same three instructions for the leaf,
`ldr w8, [x0, #4]`, `add w0, w8, w1` and `ret`. The hot medians were
0.901 and 0.897 ns per call respectively. Shuffled medians were 0.884 and
0.887 ns. Differences changed sign across workloads. Recheck both the
machine code and timings on any toolchain, fixture or layout change.
