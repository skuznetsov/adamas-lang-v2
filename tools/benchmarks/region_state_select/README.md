# Predicated state updates inside a coroutine

Frontier [Step 63](../../../docs/FRONTIER_SDD.md#region-state-select) compares
two experimental compiler builds with the unchanged compiler. Neither
experiment is enabled in the normal build. Each runs the same checked Adamas
program in [monitor.adm](monitor.adm), including four concurrent scanners,
typed failures, ordered settlement and a no-allocation export.

## Reproduce the compiler changes

From a checkout containing commit 169f0aa3, use an empty location outside
any checkout. The script archives the pinned compiler into three new trees.
It never patches the working tree. On the original Darwin ARM64 toolchain,
set MANIFEST to the absolute path of the locally validated native toolchain
manifest, including its oracle.

```sh
d=$(mktemp -d)/compilers
python3 prepare.py "$d"
for v in current select registers
do
  (cd "$d/$v" && CRYSTAL_CACHE_DIR="$d/cache" crystal build bin/adamas-v2.cr -o "$d/$v-cli")
done
python3 check.py "$d" "$MANIFEST"
```

The smoke test compiles five graphs with and without profiling. It checks
the common ABI and object differences on two eligible applications.
Aliasing, an extra conditional write and a dynamic run threshold must yield
identical objects. Linked instruction selection, execution traces and
performance require the separate Step 63 evidence.

## What is folded

[lowering.patch](lowering.patch) attaches an optional descriptor to the
original conditional edge. [state_select.cr](state_select.cr) recognizes
the pair of checked run increments, opposite resets and guarded state
transitions. It verifies the lowered forward graph, scratch slot, checked
edges and write sets again inside the already budgeted private copy. A
different graph keeps ordinary execution. No function name, absolute PC,
byte threshold or run length selects the transformation.

The selected counter is checked before resetting the other. A rising
transition updates the flag before a possible tally overflow. Adding zero
on all other paths is safe even at the maximum signed tally. Logical turn
costs and optional profile PCs include the original short-circuit and jump
paths. Invalid input, overflow, short budgets, rollback and the outer FIFO
retain their original exits.

[registers.patch](registers.patch) also keeps the active flag and tally in
locals within the existing eight-word cap and pinned-word exclusions. Both
builds are research controls. Recheck the matcher and the complete semantic
and timing evidence before moving either change into the default compiler.
