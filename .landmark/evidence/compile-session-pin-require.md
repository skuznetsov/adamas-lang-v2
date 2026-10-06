# Pinned Crystal require dependency-list observation

**Status:** Observed command behavior only. This evidence informs the proposed CompileSession input profile; it does not change that profile or establish product behavior.

## Capture and source binding

The bounded run used Crystal 1.21.1's pinned executable with `tool dependencies --format flat --verbose <root.cr>`. The command's dependency mode and `Flat` format are registered in [`dependencies.cr`](../../.cache/oracle/crystal-73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/source/src/compiler/crystal/tools/dependencies.cr#L6); [`command.cr`](../../.cache/oracle/crystal-73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/source/src/compiler/crystal/command.cr#L489) registers `--verbose` and `--format`/`-f`. The pinned [`CrystalPath#find`](../../.cache/oracle/crystal-73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/source/src/compiler/crystal/crystal_path.cr#L92) resolves leading-dot names relative to the requiring file, expands tested wildcard directories, appends `.cr` to ordinary paths, and searches configured paths for non-relative names. [`Program#run_requires`](../../.cache/oracle/crystal-73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/source/src/compiler/crystal/program.cr#L543) inserts a selected path in its required set and visits it only when newly added.

The actual argv used the pinned binary at `.cache/oracle/crystal-73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/source/.build/crystal` and those flags for each of the 13 staged roots. The pinned source-tree identifier is `73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef`; the capture independently binds its source contents by hash rather than relying on that cache-directory label. The run bound 1,625 pinned `.cr` source files (closure SHA-256 `4694c47447467f5da23d47d6e986c5d1888caab3aed2731265cce30e2e45ceef`), the binary (38,792,408 bytes; SHA-256 `a8dcc320d058107ee84f8504ce42d87d929e2a31ec7f7e41a08992079aaf4fe6`), dependency driver sources, Python 3.12.2, runner, check, corpus, staged inputs, argv, and a fixed environment allowlist.

Capture label: `pin-require-20261006-01`. All 13 children completed in 17.563522 seconds; aggregate saved stdout/stderr was 2,331 bytes under a 1 MiB cap, with a 120-second whole-run and 20-second per-child limit. No child timed out or exceeded a cap. The bound inputs and staged probes were stable before and after execution. The ignored raw record is `.cache/oracle/verification/compile-session/pin-require/runs/pin-require-20261006-01/record.json` (SHA-256 `95527c993a22ffa1b9bcde7501833de91a786dab7f4449b4aeed7025598a3947`); its prechild binding is `.cache/oracle/verification/compile-session/pin-require/runs/pin-require-20261006-01/prechild.json` (SHA-256 `913bfd2ba7f0dd029a289c9247e55b162fb8c96fa24cc3580d6cdac60f4cb792`). The record binds every raw stdout/stderr path, byte count, and digest. The detailed ignored run note is `.cache/oracle/verification/compile-session/pin-require/observations/pin-require-20261006-01.md` (SHA-256 `bfaa00ea617e4470861d239ba411204fe63bb0b32271dd98f8ac00cdcaf4e9ba`).

Every stdout contains the pinned prelude path marked `filtered`. Every stderr contains `sh: pkg-config: command not found`; it is nonfatal in the twelve exit-0 children. The missing-target child also exits 1 with its missing-file diagnostic. Keep that environment warning visible when interpreting the results.

## Observed cases

| Case | Observed dependency-list output or diagnostic | Exit |
|---|---|---:|
| `admitted_direct` | `unit.cr` | 0 |
| `admitted_parent` | `inside.cr` | 0 |
| `admitted_duplicate` | `unit.cr`, then `unit.cr duplicate skipped` | 0 |
| `pin_explicit_cr` | Authored `./unit.cr`; output `unit.cr` | 0 |
| `pin_interior_alias` | Authored `./x/../unit`; output `unit.cr` | 0 |
| `pin_missing` | No target; `can't find file './missing'` at `root.cr:1` | 1 |
| `pin_parent_escape` | `../escape.cr` | 0 |
| `pin_symlink_in` | Prints `link.cr` | 0 |
| `pin_symlink_out` | Prints `outside.cr` for the symlink spelling | 0 |
| `pin_cycle` | `unit.cr`, then `root.cr duplicate skipped` | 0 |
| `pin_wildcard` | `dir/unit.cr` | 0 |
| `pin_bare_json` | Pinned `src/json.cr`, marked `filtered` | 0 |
| `pin_conditional` | `conditional.cr` included for `{% if flag?(:darwin) %}` on this Darwin host | 0 |

## Interpretation and boundary

The command normalizes the tested explicit `.cr` and interior `x/..` spellings, lists a parent escape, emits symlink spellings, expands the tested wildcard, lists the pinned `json.cr`, and suppresses a repeated path in the tested duplicate and two-file cycle cases. The symlink output does not establish canonical filesystem identity or a `realpath` rule. The conditional result applies only to the captured Darwin host and fixture.

These are dependency-list observations, not proof of general Crystal require semantics, full dependency closure, native execution, semantic correctness, AST parity, or an `S1` build. The proposed Adamas v1 profile remains fail-closed: it admits only the declared simple `./segment...` and `../segment...` literals; explicit `.cr`, interior dot segments, project escapes, symlinks, wildcard/external/macro-dependent forms remain excluded or `Unknown`. It preserves authored duplicate edges while canonical unit capture is deduplicated. Its initial cycle result remains `NotReady(Cycle)` pending a separate admission, despite Pin suppressing the repeated path in this case; cycle compatibility remains a later full-compatibility obligation.

## Refresh condition

This observation expires if the pinned Crystal source closure or executable changes, or if the command, flags, host/platform context, capture runner, corpus, or staged probe bytes change in a way relevant to the result. Refresh with the same bounded runner under a new no-clobber label, inspect all raw streams, and update this note only from that terminal record. The exact argv, source closure, binary, runner, corpus, and staged bytes are bound by the referenced prechild receipt and final record.
