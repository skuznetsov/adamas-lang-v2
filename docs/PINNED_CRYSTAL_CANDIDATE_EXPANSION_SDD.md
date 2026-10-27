# Pinned Crystal source expansion

**Status:** Implemented and verified for bounded, lock-bound wildcard selection and `CompileSession` capture. This does not establish a complete Crystal standard-library closure or an Adamas compiler stage.

## Admitted surface

The existing pure candidate helper remains a value-level operation over caller-supplied inventory. The current product path is separate: `PinnedCrystalRequireResolver` resolves through the loaded pinned source environment, and `CompileSession` captures each selected file under its existing closure budgets.

The directory portion is `.` or `..`, or starts with `./` or `../` followed by one or more safe ASCII path components (`[A-Za-z0-9_-]+`). The only wildcard forms are a terminal `/*` or `/**`, including `./*`, `../**`, and nested forms such as `./policy/*`. Additional parent traversals, empty or unsafe components, absolute paths, internal wildcards, and other glob syntax are refused. Existing non-wildcard require behavior remains separate.

`*` selects sorted direct `.cr` files. `**` visits each directory by selecting its sorted direct `.cr` files, then traversing sorted subdirectories depth-first. Selection ordinals follow that expansion order; `CompileSession` assigns capture ordinals as the closure is visited. A present directory with no matching files yields an empty expansion (`ExpandedEmpty` at the session edge); an absent directory yields `NotFound`.

This ordering follows pinned Crystal 1.21.1 `crystal_path.cr`: relative lookup at lines 109–123 and directory gathering at lines 176–204. Directory gathering is not recursive package discovery beyond the admitted terminal `**` form.

## Authority and refusal

Selection is bound to the configured source root and locked inventory. At resolution, the resolver compares each visited directory's live child names with the locked names and checks candidate path type, size, symlink state, and confinement. Unknown, added, missing, stale, type-changed, symlinked, or escaping entries refuse the entire expansion before its selection list is published. Resolution checks locked namespace/type/size; capture and final revalidation verify content digests. A same-size content change therefore fails capture or revalidation rather than being treated as a resolver-time namespace mismatch.

Before capturing a wildcard batch, `CompileSession` checks the currently known edge, unit, depth, per-file, and aggregate-byte capacity. If that batch cannot fit, it records a budget failure without capturing its selected leaves. Later dependencies can exhaust a budget after earlier files were captured; partial evidence may remain, but the closure must remain failed or incomplete and cannot be reported complete. There is no separate resolver-wide expansion budget.

The feature captures and parses source only. It does not execute requires, expand packages, or claim runtime, native, ProductCompiler, or S1 support.

## Verification and next signal

The focused resolver and session coverage is in `spec/compiler/pinned_crystal_source_environment_spec.cr` and `spec/frontend/compile_session_spec.cr`. The canonical parse-only capture census and its current parser barrier are recorded in the [bootstrap SDD](BOOTSTRAP_SDD.md#current-parser-capture-2026-10-27). The next closure signal is a refreshed capture after the current Pin-valid tuple case-pattern parser gap is addressed; wildcard resolution itself is no longer the blocking require edge.
