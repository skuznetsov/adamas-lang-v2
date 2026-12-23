# Field access comparison

From the repository root, set `ADAMAS_CRYSTAL` and `CRYSTAL_PATH` to the pinned
Crystal 1.21.1 toolchain as in the [benchmark setup](../README.md), then run:

```sh
python3 tools/benchmarks/field_access/run.py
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
checksum and rejects an incorrect leaf. It discards two warmups and alternates order for
nine samples. Output includes raw elapsed times and median nanoseconds per
call. Temporary files are removed on exit.

This measures a field read and add including indirect call, indexing and
checksum costs. Shuffled results also include memory access costs. It does not
measure allocation, ownership operations, whole programs, or prove that either
compiler generally outperforms the other. The deterministic workload and
shared host can affect timings. Inspect the disassembly and sample spread.

On arm64 Darwin, Adamas at `f8de330` with LLVM 22.1.8 and Rust 1.100.1 with
LLVM 23.1.8 emitted exactly the same three instructions for the leaf,
`ldr w8, [x0, #4]`, `add w0, w8, w1` and `ret`. The hot medians were
0.901 and 0.897 ns per call respectively. Shuffled medians were 0.884 and
0.887 ns. Differences changed sign across workloads. Recheck both the
machine code and timings on any toolchain, fixture or layout change.
