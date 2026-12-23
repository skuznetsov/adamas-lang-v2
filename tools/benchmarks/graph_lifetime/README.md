# Lifetime of a shared immutable graph

From the repository root, use the [pinned setup](../README.md) with
`ADAMAS_CRYSTAL` and, if needed, `ADAMAS_TEST_TOOLCHAIN_MANIFEST`.
Install Rust and make `llvm-objcopy` and `llvm-objdump` available next to
the manifested `llc` on arm64 Darwin. Run

```sh
python3 tools/benchmarks/graph_lifetime/run.py --assembly
```

Two holders share one payload. Both getters return the same child, which
outlives both holder uses. Three wrapping increments and two checked sums
must produce 55. The driver runs pinned Crystal, all three unmodified Adamas
release products and standalone Rust before timing. It selects profiles
in temporary manifests. With `bdwgc-8.2.12-hybrid-arc-v1`, the same
`ProductCompiler` input runs with `Direct` (counted) and
`ElideLocalOwnership` (elided). Both schedules preserve all three heap
requests and their failure traps. With `bdwgc-8.2.12-hybrid-stack-v1`,
the elided schedule may use [bounded local storage](../../../docs/MEMORY_SDD.md#bounded-main-stack-placement).
Rust uses safe borrows and local values.
The benchmark compares the successful source-level computation. Allocation
failure behavior and storage choices differ.

The driver copies the objects immediately after code generation. It renames
the Adamas entry points and redirects all four `printf` references to one
checked sink after optimization. The measured Rust entry uses the same
checksum function as standalone Rust. Its only unsafe operation is the C
output adapter. Rust and the C host use O2 without LTO. The host checks the
format, every result, return status, call count and batch checksum. It must
reject a deliberately wrong answer. The runner checks for an indirect call
in the common loop and reports static call sites, raw timings and medians.
Each implementation runs two warmups and twelve samples of 250,000 graphs,
repeating four balanced orders three times after warmup.

On an Apple M2 Max with the stack profile added over `9958fff` (LLVM 22.1.8)
and Rust 1.100.1 (LLVM 23.1.8), one run gave the following nanoseconds
per graph, including the common loop and sink.

| Implementation | Median | Min–max |
| --- | ---: | ---: |
| Counted heap | 70.260 | 69.164–72.020 |
| Elided heap | 65.548 | 64.444–67.212 |
| Elided stack | 2.086 | 2.052–2.212 |
| Rust | 2.092 | 2.052–2.232 |

The stack and Rust objects reduce this constant graph to a result and a
sink call. Their ranges overlap. This experiment measures the benefit of
removing heap requests and enabling constant folding. It gives no evidence
of faster field access than Rust. Both heap objects retain three allocations.
The counted object has seven static free sites, including conditional releases.
Only three objects die. Recheck the assembly and
sample spread when changing the program, placement rules, target or tools.
Use the [field benchmark](../field_access/README.md) for hot and shuffled
reads. Worker publication and dynamic graph inputs remain separate workloads.
