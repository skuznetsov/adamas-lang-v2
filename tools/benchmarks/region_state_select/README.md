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

## Separate turn accounting from run-counter dependencies

Frontier [Step 64](../../../docs/FRONTIER_SDD.md#region-turn-cost) uses
Registers as the common baseline. The optional flag builds three more source
trees. Use a fresh output path and the same toolchain as above.

```sh
d=$(mktemp -d)/compilers
python3 prepare.py --turn-cost "$d"
for v in current select registers turn run both
do
  (cd "$d/$v" && CRYSTAL_CACHE_DIR="$d/cache" crystal build bin/adamas-v2.cr -o "$d/$v-cli")
done
python3 check.py --turn-cost "$d" "$MANIFEST"
```

[Turn](turn.patch) changes only how the folded block computes its exact
charge. For the Boolean predicates `high`, `eligible` and `change`, a rise
is `change & high`. The two initial steps precede the run check. The next
`4 + eligible + 2 * change` steps precede the tally check. On success,
adding the final `high + 2 * rise` steps gives a total of
`6 + eligible + high + (change << (1 + high))`. The shift is one or two.
The trace cursor still emits each original PC. The two fault paths charge
only the prefix reached before the fault.

[Run](run.patch) computes the two possible increments with defined overflow
results, then masks out the inactive value. On this signed 32-bit target
adding one wraps to the minimum value exactly when the input was the
maximum. The selected value alone can trigger the error. The counter pair
is committed after this check. Both applies these changes together.

All four variants retain the per-iteration budget check. The compiler smoke
test checks six distinct objects on each accepted graph and one common
object on each rejected graph per profile mode. It does not execute the
application. The accompanying Step 64 packet includes the native differential
tests, comparison runs and the separate scheduler-free arithmetic diagnostic.
Only the latter permits an omitted charge or a precomputed run length.

## Keep the branches and promote conditional writes

Frontier [Step 65](../../../docs/FRONTIER_SDD.md#region-branch-registers)
starts again from Current. The [patch](branch_registers.patch) changes only
the scalar selection in `loop_words`. It does not use the Step 63 matcher,
predication or the Step 64 arithmetic. From this directory, run the
following commands with the same manifest and a fresh destination.

```sh
d=$(mktemp -d)/compilers
python3 -B branch_registers.py "$d"
for v in current branch
do
  (cd "$d/$v" && CRYSTAL_CACHE_DIR="$d/cache" crystal build bin/adamas-v2.cr -o "$d/$v-cli")
done
python3 -B branch_registers.py "$d" --check "$MANIFEST"
```

For one eligible loop header, collect the union of scalar writes along
paths that can take a backedge. Exclude pinned destinations throughout
the fast region, including paths that leave the loop. If the union
exceeds eight words or another header is present, keep the original
intersection rule. Every original candidate occurs in the union. A
conditional write may never execute, so the entry value must be valid.
The pinned source zeroes all root locals and copies every parent word
to each new or reused child. Revisit this assumption if initialization
or task construction changes.

The generated W256 monitor keeps the incident count and active flag in
two additional scalar locals. It publishes them before falling through
to the short-budget dispatcher, before refill and on a checked exit.
Checkpoint selection already includes the full writeback set. The
compiler test checks a relocated graph, the eight-word limit and
byte-identical object fallback for nine words and nested headers in
both profile modes. It checks object changes and ABI equality. The
Step 65 evidence packet separately tests the emitted control flow,
native rollback, FIFO traces and linked machine code.
