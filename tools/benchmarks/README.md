# Native memory benchmarks

The [field access comparison](field_access/README.md) runs matched
Adamas and Rust reads, wrapping updates (`--update`), conditional updates
(`--step`) or two-object factories (`--factory`) on hot and shuffled objects,
and loops in instance methods (`--loops`). The
[graph lifetime comparison](graph_lifetime/README.md) measures the
complete optimized computation for two holders sharing one child.

## GC root planning cost

Run from the repository root with `ADAMAS_CRYSTAL` pointing to the pinned
Crystal 1.21.1 executable under `source/.build`. The probe uses the native
runtime manifest and accepts the same `ADAMAS_TEST_TOOLCHAIN_MANIFEST`
override as the [test launcher](../../README.md#development).

```sh
pin=$(cd "$(dirname "$ADAMAS_CRYSTAL")/.." && pwd -P)
export CRYSTAL_PATH="$pin/lib:$pin/src"
out=$(mktemp -d)
export TMPDIR="$out" CRYSTAL_CACHE_DIR="$out/cache"
"$ADAMAS_CRYSTAL" build --release --no-debug tools/benchmarks/root_loan_planning.cr -o "$out/indexed"
"$out/indexed" fragmented 16
"$out/indexed" fragmented 60 v10
"$out/indexed" fragmented 72 v11
"$out/indexed" fragmented 72 v12
"$out/indexed" fragmented 72 v13
"$out/indexed" fragmented 72 v14
"$out/indexed" striped 72 v15
"$out/indexed" striped 72 v16
```

To compare the preceding linear scan with the index, build the same probe
in an archive of the old source. Keep the archive until the sweep ends
because the pinned source authority is relative to the bridge at build time.
Omit `--baseline` for a single revision.

```sh
mkdir -p "$out/old/tools/benchmarks"
git archive be4692b src spec/compiler/fixtures/pinned-crystal-profile \
  spec/support/native_instance_bridge.cr tools/oracle/oracle-manifest.json \
  tools/native/toolchain-manifest.json | tar -x -C "$out/old"
cp tools/benchmarks/*.cr "$out/old/tools/benchmarks/"
(cd "$out/old" && "$ADAMAS_CRYSTAL" build --release --no-debug \
  tools/benchmarks/root_loan_planning.cr -o "$out/linear")
python3 tools/benchmarks/measure_root_loans.py "$out/indexed" \
  --baseline "$out/linear" > "$out/results.jsonl"
```

## What the probe measures

Each group adds 15 logical slots alongside one shared owner. The 8-, 4- and
2-object factories select a return at runtime. A final construction needs
one slot. All four results stay live until all groups have been built.
Each arm of the first factory frees four slots. The three workloads change
the links between objects while keeping the allocation count fixed.

| Workload | Free runs on each wide arm | Free runs on each middle arm | Borrowed slots per group under v9 |
|---|---|---|---:|
| `chain` | 4 | 2 | 7 |
| `fragmented` | 2 + 2 | 2 | 3 |
| `striped` | 1 + 1 + 1 + 1 | 1 + 1 | 1 |

The [input builder](root_loan_input.cr) parses and seals generated source,
builds the native program and emission plan, and privately selects
[v9](../../docs/MEMORY_SDD.md#relending-a-range-through-dynamic-factories)
by default. Use the optional third argument `v10` for the
[prefix policy](../../docs/MEMORY_SDD.md#preserving-completed-root-loans).
Use `v11` for [component replay](../../docs/MEMORY_SDD.md#independent-root-components)
or `v12` for [reuse between proved components](../../docs/MEMORY_SDD.md#loans-between-proved-components).
Use `v13` for [budgeted replay](../../docs/MEMORY_SDD.md#reserving-root-search-visits),
`v14` for [borrower deadlines](../../docs/MEMORY_SDD.md#pricing-borrower-lifetimes),
`v15` for [contiguous donors](../../docs/MEMORY_SDD.md#pricing-contiguous-donor-runs)
or `v16` for [individual slot lifetimes](../../docs/MEMORY_SDD.md#pricing-individual-slot-lifetimes).
All policies retain the same 4,096-visit cap.
The Python comparison sweep uses v9 so it can still run older planners.
Timing starts after the builder returns. Each process measures repeated
calls on that plan with automatic GC enabled. No LLVM or generated
program runs.

* `analysis` times `NativeInstanceRootLifetime.analyze`, including graph
  replay, loan search and any conservative retry.
* `direct` times `NativeInstanceOptimizationSchedule.run` in Direct mode.
  This includes analysis, static packing and, when loans exist, trial
  packing, validation and publication. The two measurements overlap.
* Each timing batch consumes a count from each result. Divide elapsed
  monotonic time and the change in `GC.stats.total_bytes` by the number
  of calls (`floor(1024 / groups)`). The latter measures allocation traffic.
  The JSON includes GC collections per batch. Discard two warm-up batches
  and take the median of eleven. The sweep runs four fresh processes per
  point in shuffled order, alternating which revision runs first.
* `retained.estimated_bytes` measures the change in `heap_size - free_bytes`
  across forced collections divided by the number of simultaneously held
  Direct results sharing one input. Heap blocks, fragmentation and
  conservative roots introduce noise. This signed estimate can be negative
  near zero. Neither memory metric measures peak RSS.

The probe checks the graph schedule, factory IDs, both arms and their free
runs, loan counts and publication outside the timer. A rejected graph must
yield the complete zero-budget schedule. The sweep compares fingerprints of the physical
slots, donors and releases for matching workloads and policies. Compare
timings only when both revisions publish the same layout. A shorter retry
can simply reflect skipped work and a larger root table.

## Budgeted component replay

The `v13` probe models the generated factories in allocation
order. For widths 8, 4 and 2, the replay floors are 21, 13 and 9 visits,
and full replay costs 29, 17 and 11. The model tracks individual charges,
holds five search visits per completed two-arm lender when the pending floor
exceeds the remaining budget and a singleton search is affordable. Every
lender here has a later singleton. Check the exact completed prefix of
factory IDs, each arm's slots, the number of loans and the packed capacity.
Only these workloads predict a prefix. Other inputs can complete a smaller
factory after an earlier failure.

For complete replay with incomplete loan search the policy reports
`v13-prefix`. For partial replay it reports `v13-components`. Through 71
groups the probe also compares the full layout fingerprint against v12.
The release probe ran all three families at 71 through 77 and 128 groups
with v13, and at 71, 72 and 128 with v12, on 2026-12-23. The table shows
physical slots, with one shared limit of 4,096 visits.

| Groups | Policy | Branch schedules | Chain | Fragmented | Striped |
|---:|---|---:|---:|---:|---:|
| 71 | v12 and v13 | 213 | 1052 | 1054 | 1057 |
| 72 | v12 | 215 | 1081 | 1081 | 1081 |
| 72 | v13 | 214 | 1075 | 1076 | 1077 |
| 128 | v12 | 215 | 1921 | 1921 | 1921 |
| 128 | v13 | 170 | 1663 | 1752 | 1864 |

The smaller tables trade away some early conditional releases. Capacity
alone cannot establish a reduction in heap retention or planning time.
Recheck the model after workload, projection, search or replay changes.

Each lender in these three families outlives a later singleton in its
group. Use them as controls for v14. The probe checks the v13 replay
model and compares the complete layout fingerprint against v13 before
timing. All three families matched at 16, 71, 72, 77 and 128 groups in
the release probe on 2026-12-23. The [460-pick test](../../spec/native/project_native_instance_program_spec.cr)
instead reads the sole singleton last among potential borrowers. With
4,096 visits the planner proves 372 branch schedules under v14 and 256
under v13. Neither policy grants a loan on that input.

The same 15 release runs under v15 matched the v14 layout fingerprints.
Even `striped` has a later singleton that can use an isolated slot, so
these runs exercise the single-slot fast path. To distinguish the
policies, the [striped replay test](../../spec/native/project_native_instance_program_spec.cr)
uses 316 interleaved four-object factories followed by a single two-slot
request. With 4,096 visits v15 proves 240 branch schedules against 170
under v14. Both make zero loans. This measures replay coverage only.

The same 15 release configurations under v16 matched v15. To exercise
the multi-slot estimate, the [saved-child test](../../spec/native/project_native_instance_program_spec.cr)
keeps one child per factory alive after the parent expires. The later
pair requires two live offsets. At 4,096 visits the planner completes
178 of 316 branch schedules under v16 and 136 under v15, with zero loans
in both. The extra coverage allows earlier retirement on proved arms.

## Measurements

Apple M2 Max, macOS 26.7.3 arm64, Crystal 1.21.1, LLVM 22.1.8 on 2026-12-23.
Both probes used the release flags above and a private manifest with the
local linker digest. The sweep covered 49 configurations in 196 serial
processes. Each table reports the median of the four process medians,
or the median of four estimates for held memory. The host was shared.
Treat small timing differences as inconclusive when process ranges overlap.

The indexed planner at `96fac66` produced the following results. Times are
microseconds per call. Memory is KiB per Direct call or held Direct result.

| Workload | Logical slots | Physical slots | Analysis µs | Direct µs | Allocated KiB | Held KiB (est.) |
|---|---:|---:|---:|---:|---:|---:|
| chain | 16 | 9 | 14.8 | 21.0 | 25.8 | 4.5 |
| chain | 121 | 65 | 111.0 | 158.6 | 192.4 | 31.7 |
| chain | 241 | 129 | 236.9 | 343.2 | 383.6 | 64.7 |
| chain | 481 | 257 | 472.1 | 714.5 | 760.4 | 128.1 |
| chain | 721 | 385 | 691.1 | 1070.6 | 1183.0 | 211.5 |
| fragmented | 16 | 13 | 13.6 | 18.9 | 24.3 | 4.0 |
| fragmented | 121 | 97 | 106.3 | 154.2 | 178.5 | 22.9 |
| fragmented | 241 | 193 | 215.3 | 335.0 | 356.3 | 47.4 |
| fragmented | 481 | 385 | 425.5 | 664.3 | 706.6 | 95.9 |
| fragmented | 721 | 577 | 625.7 | 997.8 | 1095.4 | 148.6 |
| striped | 16 | 15 | 13.1 | 18.7 | 23.4 | 3.3 |
| striped | 121 | 113 | 98.7 | 150.0 | 169.9 | 19.1 |
| striped | 241 | 225 | 200.6 | 310.7 | 338.6 | 37.2 |
| striped | 481 | 449 | 395.9 | 626.8 | 671.2 | 78.4 |
| striped | 721 | 673 | 596.6 | 976.0 | 1039.7 | 108.1 |

At 241 logical slots all three layouts matched the preceding scan at
`be4692b`. Brackets give the range of process medians.

| Workload | Scan Direct µs | Index Direct µs | Scan → index allocated KiB |
|---|---:|---:|---:|
| chain | 327.3 [319.7–343.2] | 343.2 [339.2–357.3] | 368.4 → 383.6 |
| fragmented | 337.9 [332.8–341.7] | 335.0 [330.2–341.2] | 376.1 → 356.3 |
| striped | 359.4 [356.2–366.9] | 310.7 [305.5–316.7] | 416.9 → 338.6 |

The index costs extra on small graphs. At 16 slots each family took
1.5–2.5 µs longer and allocated more. At 241 slots the striped workload
took 13.6% less time and allocated 18.8% less. Fragmentation also reduces
the number of loans to validate and publish. These are end-to-end planner
measurements on three families, so they do not isolate lookup latency
or establish asymptotic complexity.

| Workload | Scan last v9 → first v4 (groups) | Index last v9 → first v4 (groups) | Index visits needed at those two sizes |
|---|---:|---:|---:|
| chain | 26 → 27 | 51 → 52 | 4080 → 4160 |
| fragmented | 20 → 21 | 59 → 60 | 4071 → 4140 |
| striped | 16 → 17 | 66 → 67 | 4092 → 4154 |

All timed builds kept the 4096-visit limit. In separate untimed source
copies, raising only the graph cap to 8192 restored the expected loans
at all six first-fallback points. Binary search on `max_choice_visits`
gave the minimum budgets above. At 51 → 52 chain groups Direct fell from
1121.3 to 945.3 µs, but physical slots rose from 409 to 781 and all
loans disappeared. Report those paths separately. Refresh after changes
to the collector, toolchain, workload, analysis, search limits or packing.

## Completed ranges under the same cap

The single-process probe checks the number of complete loans outside
the timer. Each group costs 57 replay visits in these sources. For each
matching request of width W, budget one lender, two arms and 2W offsets.
Stop before an unfinished request. The JSON policy is `v10` for a complete
search, `v10-prefix` for a partial search and `v4-fallback` when replay
itself cannot finish.

| Workload | Groups | v9 slots | v10 slots | v10 loans |
|---|---:|---:|---:|---:|
| chain | 52 | 781 | 438 | 343 |
| fragmented | 60 | 901 | 733 | 168 |
| striped | 67 | 1006 | 951 | 55 |

These are layout counts at the first v9 fallback in each family. One
group earlier the layout hashes agree. At 72 groups replay needs 4,104
visits, so both policies fall back to v4. The counts measure root table
capacity only. Recheck after changing the generator, search order, visit
charges, cap, projection or packing.

## Component replay

For `v11`, the probe builds a matching `v10` plan and compares layout
fingerprints for 1 through 71 groups. At 72 through 128 groups the shared
4,096-visit cap completes 215 factories in allocation order, comprising
71 full groups and the next wide and middle factories. The probe checks
each completed factory's ID and arm slots. The JSON policy is
`v11-components` for this mixed schedule. It retains branch releases and
publishes zero loans. Complete replay may still produce `v11-prefix`
when loan search exhausts its budget. Compare timings only alongside the
reported layout and branch counts.

For `v12`, the probe checks the layout fingerprint against `v11` for
every size. These uniform workloads are a control. After 71 groups plus
one wide and one middle call, the next guard leaves only two visits.
The matrix charge fails and even a singleton loan needs five visits.
The mixed schedule reports `v12-components`. For a positive control,
the [planner spec](../../spec/native/project_native_instance_program_spec.cr)
adds three picks and a wide call after 71 groups. The failed wide leaves
15 visits, enough to borrow four slots from the first wide call.

On 2026-12-23 the release probe above ran `chain` in four fresh processes
per policy and size on Apple M2 Max with Crystal 1.21.1 and a private
manifest using the local linker digest. Alternate which policy goes first
in each pair. Each row reports the median of the four Direct medians.

| Groups | Policy | Branch schedules | Physical slots | Direct µs | Allocated KiB |
|---:|---|---:|---:|---:|---:|
| 71 | v10 | 213 | 1052 | 1333.9 | 1358.4 |
| 71 | v11 | 213 | 1052 | 1136.8 | 1570.7 |
| 72 | v10 | 0 | 1081 | 982.4 | 1056.1 |
| 72 | v11 | 215 | 1081 | 1153.1 | 1269.9 |

The layout fingerprints match at 71 groups. At 72 groups v10 discards
all conditional releases, so the rows measure different work. Component
replay increases allocation traffic at both sizes. These figures measure
planning only. Recheck after changes to partitioning, budget or packing.
