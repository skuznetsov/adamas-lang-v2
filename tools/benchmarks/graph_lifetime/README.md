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
must produce 55. The driver runs pinned Crystal, both unmodified Adamas
release products and standalone Rust before timing. It selects
`bdwgc-8.2.12-hybrid-arc-v1` in a temporary manifest. The same
`ProductCompiler` input runs with `Direct` (counted) and
`ElideLocalOwnership` (elided). Both schedules preserve all three heap
requests and their failure traps. Rust uses safe borrows and local values.
The benchmark compares the successful source-level computation. Allocation
failure behavior and storage choices differ.

The driver copies the objects immediately after code generation. It renames
the Adamas entry points and redirects all three `printf` references to one
checked sink after optimization. The measured Rust entry uses the same
checksum function as standalone Rust. Its only unsafe operation is the C
output adapter. Rust and the C host use O2 without LTO. The host checks the
format, every result, return status, call count and batch checksum. It must
reject a deliberately wrong answer. The runner checks for an indirect call
in the common loop and reports static call sites, raw timings and medians.
Each implementation runs two warmups and twelve samples of 250,000 graphs,
covering all six orders twice after warmup.

On an Apple M2 Max with Adamas at `323e1b7` (LLVM 22.1.8) and Rust 1.100.1
(LLVM 23.1.8), one run gave the following nanoseconds per graph.

| Implementation | Median | Min–max |
| --- | ---: | ---: |
| Counted | 68.730 | 67.972–69.944 |
| Elided | 60.310 | 59.456–61.972 |
| Rust | 2.100 | 2.072–2.324 |

The Rust object reduces this constant graph to a result and a sink call.
The Adamas objects retain three allocations. The counted object has seven
static free sites, including conditional releases. Only three objects die.
These times include the common loop and sink. Recheck the assembly and
sample spread when changing the program, placement rules, target or tools.
Use the [field benchmark](../field_access/README.md) for hot and shuffled
reads. Worker publication and dynamic graph inputs remain separate workloads.
