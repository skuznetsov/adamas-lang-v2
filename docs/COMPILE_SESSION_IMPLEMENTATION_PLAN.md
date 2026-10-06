# Compile Session Implementation Plan

**Status:** PROPOSED. No product compile session, product CLI, multi-unit semantic resolver, or `S1` exists. This plan implements only an immutable source-capture and parse boundary.

**Scope and risk:** CAUTION. The session introduces filesystem path resolution, multi-unit ownership, and publication rules. It does not widen parser syntax or claim compiler compatibility. Rollback removes only the session modules, their aggregator requires, session tests, and the opt-in source-closure profile introduced for those modules.

## Existing facts and reuse

- [`SourceUnitKey` and `SourceRevision`](../src/adamas_v2/frontend/source_revision.cr#L34) already bind opaque workspace, URI, and resolution-root identities to privately copied bytes and an opaque revision ID. `bytes` returns a copy.
- [`Parser`](../src/adamas_v2/frontend/parser.cr#L4) parses one `SourceRevision`; [`ParseResult`](../src/adamas_v2/frontend/parser_types.cr#L93) enforces that a complete tree belongs to that revision. Reuse `ParseBudget` defaults of nesting 128, 100,000 nodes, and AST depth 256 unless a session caller supplies stricter limits.
- [`SyntaxNode`](../src/adamas_v2/frontend/syntax_node.cr#L87) exposes node kind, span, value, and copied child references. `SyntaxTree.resolve` validates each ref against its arena; [`NodeRef`](../src/adamas_v2/frontend/node_ref.cr#L55) rejects cross-arena refs.
- `ParserRun.parse_require` admits a plain string only at top-level and records a `Require` node with the decoded literal and full authored span ([`parser.cr`](../src/adamas_v2/frontend/parser.cr#L227)). Existing tests assert source order, exact span, and no load side effect ([`parser_slice_spec.cr`](../spec/frontend/parser_slice_spec.cr#L1676)). Nested `require` is currently `Unsupported`.
- [`NominalIndexBuilder.build`](../src/adamas_v2/semantic/nominal_index.cr#L9) consumes one complete parse result. It is not a project-wide declaration or name resolver.
- [`compare_source_closure.py`](../tools/candidate/compare_source_closure.py#L298) has an exact, opt-in profile table, output roots, path rules, and per-file/aggregate/adapter limits. The current `owner-static-method-source-v1` profile is 68 members, 72 local edges, 10 external edges, and 786,432 aggregate bytes. Preserve every existing denominator; add a new session profile only after its exact graph is measured. The Python harness is [`check_source_closure_harness.py`](../spec/frontend/check_source_closure_harness.py).

The pinned Crystal source shows why path behavior needs a measured gate. [`CrystalPath#find`](../.cache/oracle/crystal-73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/source/src/compiler/crystal/crystal_path.cr) uses the requiring file's directory for names beginning with `.`, searches configured Crystal paths for other names, appends `.cr` for ordinary files, and supports wildcard directories. [`Program#run_requires`](../.cache/oracle/crystal-73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/source/src/compiler/crystal/program.cr) inserts a file in its required set before visiting it, so duplicates are skipped. These are source observations, not a measured compatibility contract for Adamas. Before implementing the resolver, run the bounded Pin probe below to record actual selected paths, duplicate behavior, cycles, missing-path diagnostics, extension handling, symlinks, and external search behavior.

## Admitted first profile

The first profile is intentionally smaller than Crystal's require language and fails closed. It is not an assertion that Crystal rejects the excluded forms.

1. Discovery runs only on a `Complete` parse. It accepts a `Require` at the file root or as a direct child of the root `Expressions` node, in child/source order. It validates that the node span belongs to that parse revision and that the authored bytes are one plain, unescaped ASCII quoted string. It does not recursively mine arbitrary subtrees for require-like data.
2. The only local literals admitted by v1 are `./segment[/segment...]` and `../segment[/segment...]`, where each segment contains ASCII letters, digits, `_`, or `-`. The leading `./` or `../` is the only dot syntax: interior `.` or `..` segments and an explicit `.cr` suffix are forbidden. The literal omits `.cr`; wildcard, absolute, bare/external, escaped, interpolated, and other path spellings are `Unsupported` with the original require span.
3. Resolve relative to the requiring unit's directory. Canonicalize the declared project root once, lexically normalize the target, require it to remain below that root, reject every symlink component, then require a regular `.cr` file. There is no ambient `CRYSTAL_PATH`, shard search, or fallback. Store the canonical absolute path as the unit URI and the canonical root as `resolution_root_id`; use the caller's workspace identity unchanged. This is an explicit confinement policy, not Pin parity for symlink or search-path behavior.
4. Preserve every authored edge and its ordinal, but capture and parse each canonical unit once. Repeated edges using an admitted spelling point to the existing unit while retaining separate edge ordinals. A cycle is always `NotReady(Cycle)` in this initial candidate profile, even if Pin accepts it; it must terminate within budget. Any later cycle support is a separate profile admission. Do not silently drop a cycle or treat it as an empty edge.
5. `CompileSessionBudget` has required positive fields for maximum units, require edges, dependency depth, per-file bytes, aggregate captured bytes, and a `ParseBudget`. It has no unlimited or implicit session defaults. Use small explicit budgets in tests and exercise each exact limit and limit-plus-one. Guard aggregate byte arithmetic against overflow. A later CLI must choose and document user-facing defaults separately.

The Pin comparison harness and corpus are prepared under the ignored `.cache/oracle/verification/compile-session/pin-require/preparation/` directory. Its 13 cases preserve a strict split: direct, parent-relative, duplicate, missing, and cycle cases also discriminate candidate behavior; explicit `.cr`, interior aliases, escapes, symlinks, wildcard, bare `json`, and macro-conditional forms are Pin-only observations. An excluded spelling need not resolve or produce a ready candidate result. The candidate's initial cycle status remains `NotReady(Cycle)` regardless of what Pin reports.

Run the Python-only structural check first:

```sh
python3 -I -B "$PWD/.cache/oracle/verification/compile-session/pin-require/preparation/check_pin_require_capture.py"
```

The future bounded capture command is:

```sh
python3 -I -B "$PWD/.cache/oracle/verification/compile-session/pin-require/preparation/capture_pin_requires.py" --label pin-require-20261006-01 --launch-children
```

No Pin child has run yet. Run this command only when the team’s single Crystal-child slot is available, and pass the explicit `--launch-children` switch to execute it. It refuses an existing label, captures a prechild receipt before launching any Pin process, and stages each exact corpus case under `runs/<label>/probes/`. The receipt binds all 1,625 pinned `src/**/*.cr` files, the executable and dependency-driver sources, Python 3.12.2 identity, both scripts, corpus bytes, staged probe bytes, exact argv/environment, and the 120-second whole-run, 20-second-per-child, and 1 MiB combined raw-output bounds. The environment is built from a fixed allowlist rather than inherited. Each child stores bounded raw stdout/stderr and its exit/timeout/cap result; input hashes are checked before and after children. Nonzero exits remain observations, not inferred Adamas policy. The source-confirmed command is `PIN tool dependencies --format flat --verbose ROOT`; [`dependencies.cr`](../.cache/oracle/crystal-73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/source/src/compiler/crystal/tools/dependencies.cr#L6) selects dependency mode and the format enum ([line 23](../.cache/oracle/crystal-73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/source/src/compiler/crystal/tools/dependencies.cr#L23)) includes `Flat`; [`command.cr`](../.cache/oracle/crystal-73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/source/src/compiler/crystal/command.cr#L489) registers `--verbose` and `--format`/`-f` at line 494. These are source observations only. No Pin runtime result, full-file parity, or `S1` claim exists.

## Production slice

Keep components narrow and add these files under `src/adamas_v2/compiler/`:

- `compile_session_types.cr`: immutable capture/edge/snapshot/result statuses, positive `CompileSessionBudget`, and structured `CompileDiagnostic` values.
- `source_provider.cr`: filesystem capture and digest revalidation. Capture computes the digest from the exact bytes used to make `SourceRevision`; only the stale check can reread a path. The parser and discovery APIs accept revisions, never paths.
- `local_require_discovery.cr`: walk the admitted root shape, validate `Require` spans against the owning revision, and return source-ordered literal edges without I/O.
- `local_require_resolver.cr`: enforce the v1 literal/path/root/symlink policy and return either a canonical local target or a typed missing/unsupported result.
- `compile_session.cr`: depth-first source-order orchestration, de-duplication, cycle and budget handling, one full `Parser` invocation per captured unit, stale revalidation, and immutable result publication.

Add these requires to [`src/adamas_v2.cr`](../src/adamas_v2.cr) in dependency order. Do not change parser grammar, native lowering, or `NominalIndexBuilder`. Each parsed result remains keyed by `SourceUnitKey`; no `NodeRef` crosses trees. A diagnostic retains phase, code, unit, revision, and source range. Parse diagnostics preserve the original `ParseIssue`; require diagnostics use the consumer revision's `Require.span`; path and I/O diagnostics may have no source range.

Parsing and discovery use only each captured revision's private bytes. Before returning a current `ParsedSourceSnapshot`, re-read each captured path solely to compare its digest. If any digest differs, return `StaleSnapshot` and publish no ready result; never replace the revision or parse the changed bytes in-place. A retry creates new revisions and a new snapshot identity. This is a best-effort stale check, not an atomic filesystem transaction; a change-and-restore between checks is outside the guarantee.

`ReadyForSemanticPhase` requires an accepted local-profile closure, stable revalidation, and `Complete` parses for every captured unit. Missing, unsupported, cyclic, changed, parse-failed, or over-budget inputs return a structured non-ready result. No session status means semantic success, code generation, executable output, or compatibility.

## RED discriminators and acceptance

Add `spec/frontend/compile_session_spec.cr` before production code. The old tree should fail to compile the new API test, and the green implementation must satisfy all of these behavioral checks:

| Falsifier | Required result |
|---|---|
| Root has `require "./missing"` | One `MissingRequire` tied to the root revision's exact `Require.span`; no ready snapshot. |
| Two local files form a cycle | Terminate within the edge/depth budget, preserve the ordered cycle, and return `NotReady(Cycle)` regardless of Pin's result. Later cycle support requires a separate profile admission. |
| Two direct requires use the same admitted spelling, such as `./unit` | Preserve both edge ordinals, capture/parse the canonical target once, and resolve both edges to its unit. |
| A require uses excluded `./unit.cr` or `./x/../unit` spelling | Preserve the authored edge, report `Unsupported`, and do not claim a ready snapshot; Pin-only observations cannot change this result. |
| Change a source after capture but before parse/use | Parser observes only the original captured bytes and its `ParseResult.revision` is the captured revision; digest revalidation marks the result stale and blocks ready publication. Retrying yields a new revision. |
| A unit exceeds each configured byte/unit/edge/depth limit by one | Typed `BudgetExceeded`, no partial ready snapshot, and no arithmetic wraparound. |
| An external, interpolated, escaped, wildcard, symlinked, or escaping require is encountered | Preserve the authored edge and emit `Unsupported`/`Unknown`; never omit it and claim closure. |
| Pass a `NodeRef` from unit A to unit B's tree | `OwnerMismatchError`; no lookup by a coincidentally valid numeric slot. |
| One unit parses as `Unsupported`, `Rejected`, or `BudgetExceeded` | Preserve its `ParseResult`/`ParseIssue`; no require walk from a prefix and no ready snapshot. |
| A syntactically valid multi-unit snapshot is returned | It is only `ReadyForSemanticPhase`; no native compiler or external Crystal process is invoked and no executable is produced. |

The strongest adversary is a source edit after capture and before publication: it must not cause parsing from new bytes, mixed-revision diagnostics, or a current-ready result. Also test a change restored before revalidation and record that the digest check is not a filesystem transaction; do not claim detection of that ABA case.

## Verification and DoD

Use the repository's pinned Crystal executable; do not substitute the host `crystal` on `PATH`:

```sh
PIN="$PWD/.cache/oracle/crystal-73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/source/.build/crystal"
"$PIN" spec spec/frontend/compile_session_spec.cr spec/frontend/parser_slice_spec.cr spec/semantic/nominal_index_spec.cr
"$PIN" spec spec/native/source_unit_guard_spec.cr spec/native/native_slice_spec.cr
"$PIN" tool format --check src/adamas_v2.cr src/adamas_v2/compiler/compile_session_types.cr src/adamas_v2/compiler/source_provider.cr src/adamas_v2/compiler/local_require_discovery.cr src/adamas_v2/compiler/local_require_resolver.cr src/adamas_v2/compiler/compile_session.cr spec/frontend/compile_session_spec.cr
python3 spec/frontend/check_source_closure_harness.py
python3 tools/candidate/compare_source_closure.py --profile compile-session-source-v1 --manifest-only --output .cache/oracle/verification/compile-session/source-closure-v1/source-closure-manifest.json
RUN_LABEL="compile-session-source-$(date -u +%Y%m%d-%H%M%S)-01"
python3 tools/candidate/compare_source_closure.py --profile compile-session-source-v1 --run --manifest .cache/oracle/verification/compile-session/source-closure-v1/source-closure-manifest.json --output ".cache/oracle/verification/compile-session/source-closure-v1/runs/$RUN_LABEL"
"$PIN" spec
```

Before enabling `compile-session-source-v1`, measure and freeze its exact member, local-edge, external-edge/name counts and aggregate-byte cap in `compare_source_closure.py`, and add adversarial profile/output-root tests to `check_source_closure_harness.py`. Keep the previous 68-member profile unchanged. The closure harness records source membership and parser status; it is not full AST projection or S0 parity. Refresh its manifest and run only after production modules are frozen. The public suite must pass after the focused, native-guard, formatter, and closure-harness checks.

DoD is a ready result only for a complete, stable project in the admitted local profile; exact structured non-ready results for every falsifier above; cross-unit ownership rejection; no parser/backend delegation; and all listed checks passing on the frozen inputs. Return `ROBUST` only within this input-capture/parser boundary. A source census or ready parse snapshot is not a stage-time `BootstrapManifest`, full source AST parity, or an `S1` build.

Rollback removes the five new modules, their aggregator requires, session specs, and only the new profile/test cases and scratch outputs. Preserve all prior profiles, immutable parser fixtures, and unrelated indexed-write work. Stage no unrelated paths and commit only after the DoD passes.

The next production transition is project-wide declaration registration plus one cross-unit resolution query over this snapshot. A thin product CLI (`bin/adamas-v2.cr` backed by `src/adamas_v2/cli/compile_command.cr`) follows only when that semantic path can produce an observable compiler result. General inference, macros, lowering, backend, runtime, and the full Crystal 1.21.1 `S0 → S1 → S2 → S3` compatibility/bootstrap goal remain open.
