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

The pinned Crystal source shows why path behavior needs a measured gate. [`CrystalPath#find`](../.cache/oracle/crystal-73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/source/src/compiler/crystal/crystal_path.cr) uses the requiring file's directory for names beginning with `.`, searches configured Crystal paths for other names, appends `.cr` for ordinary files, and supports wildcard directories. [`Program#run_requires`](../.cache/oracle/crystal-73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/source/src/compiler/crystal/program.cr) inserts a file in its required set before visiting it, so duplicates are skipped. The bounded observation below measured these effects only for its exact command, host, and corpus; it is not a general compatibility contract for Adamas.

## Admitted first profile

The first profile is intentionally smaller than Crystal's require language and fails closed. It is not an assertion that Crystal rejects the excluded forms.

1. Discovery runs only on a `Complete` parse. It accepts a `Require` at the file root or as a direct child of the root `Expressions` node, in child/source order. It validates that the node span belongs to that parse revision and that the authored bytes are one plain, unescaped ASCII quoted string. It does not recursively mine arbitrary subtrees for require-like data.
2. The only local literals admitted by v1 are `./segment[/segment...]` and `../segment[/segment...]`, where each segment contains ASCII letters, digits, `_`, or `-`. The leading `./` or `../` is the only dot syntax: interior `.` or `..` segments and an explicit `.cr` suffix are forbidden. The literal omits `.cr`; wildcard, absolute, bare/external, escaped, interpolated, and other path spellings are `Unsupported` with the original require span.
3. Resolve relative to the requiring unit's directory. Canonicalize the declared project root once, lexically normalize the target, require it to remain below that root, reject every symlink component, then require a regular `.cr` file. There is no ambient `CRYSTAL_PATH`, shard search, or fallback. `SourceProviderContext.key_for(canonical_path)` maps a canonical absolute path to its expected `SourceUnitKey`; workspace and resolution-root identities are caller-selected opaque values, and `resolution_root_id` is not derived from the filesystem root. This is an explicit confinement policy, not Pin parity for symlink or search-path behavior.
4. Preserve every authored edge and its ordinal, but capture and parse each canonical unit once. Repeated edges using an admitted spelling point to the existing unit while retaining separate edge ordinals. A cycle is always `NotReady(Cycle)` in this initial candidate profile, even if Pin accepts it; it must terminate within budget. Any later cycle support is a separate profile admission. Do not silently drop a cycle or treat it as an empty edge.
5. `CompileSessionBudget` has required positive fields for maximum units, require edges, dependency depth, per-file bytes, aggregate captured bytes, and a `ParseBudget`. It has no unlimited or implicit session defaults. Root depth is zero, and traversal uses an explicit DFS frame stack so a large positive depth cap cannot exhaust the host call stack first. Use small explicit budgets in tests and exercise each exact limit and limit-plus-one. Guard aggregate arithmetic before subtraction. The effective read cap is `min(max_file_bytes, aggregate_remaining, Int32::MAX)`, because `SourceRevision`'s `Bytes` size is represented by `Int32`; a configured `Int64::MAX` cap remains valid for small files, and an effective zero cap admits only an empty file. A later CLI must choose and document user-facing defaults separately.

The Pin comparison harness and corpus are prepared under the ignored `.cache/oracle/verification/compile-session/pin-require/preparation/` directory. Its 13 cases preserve a strict split: direct, parent-relative, duplicate, missing, and cycle cases also discriminate candidate behavior; explicit `.cr`, interior aliases, escapes, symlinks, wildcard, bare `json`, and macro-conditional forms are Pin-only observations. An excluded spelling need not resolve or produce a ready candidate result. The candidate's initial cycle status remains `NotReady(Cycle)` regardless of what Pin reports.

Run the Python-only structural check first:

```sh
python3 -I -B "$PWD/.cache/oracle/verification/compile-session/pin-require/preparation/check_pin_require_capture.py"
```

The exact command used for the bounded capture was:

```sh
python3 -I -B "$PWD/.cache/oracle/verification/compile-session/pin-require/preparation/capture_pin_requires.py" --label pin-require-20261006-01 --launch-children
```

All 13 children completed within their bounds and the bound source/probe inputs remained stable. The captured outcomes, record/prechild hashes, and limitations are summarized in the tracked [Pin require observation](../.landmark/evidence/compile-session-pin-require.md). The missing-target case exited 1 with a source-located diagnostic; every child emitted the nonfatal `sh: pkg-config: command not found` warning. These results describe dependency listing only, not native execution, semantic correctness, full-file AST parity, arbitrary require behavior, or an `S1` build. The source-confirmed command is `PIN tool dependencies --format flat --verbose ROOT`; [`dependencies.cr`](../.cache/oracle/crystal-73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/source/src/compiler/crystal/tools/dependencies.cr#L6) selects dependency mode and the format enum ([line 23](../.cache/oracle/crystal-73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/source/src/compiler/crystal/tools/dependencies.cr#L23)) includes `Flat`; [`command.cr`](../.cache/oracle/crystal-73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/source/src/compiler/crystal/command.cr#L489) registers `--verbose` and `--format`/`-f` at line 494.

## Proposed callable contract and production slice

One `CompileSession` is the only project-level orchestration owner. Its constructor receives a `SourceProvider`, a `SingleUnitParserPort`, and `CompileSessionBudget`; `run(root_path)` returns a `ParsedSourceSnapshot`. The provider exposes immutable `SourceProviderContext` with canonical project root, opaque caller-selected workspace/resolution-root IDs, and `key_for(canonical_absolute_path)`. Capture accepts canonical path, discovery ordinal, and byte limit, returning `CapturedUnit | SourceCaptureFailure`; revalidation accepts a captured unit and byte limit, returning unchanged/changed/typed failure. The parser port is single-revision: `parse(revision, exact_parse_budget) -> ParseResult`. The session checks capture path/key/revision-unit/ordinal correspondence and checks both parse revision ID and unit key before retaining a parse.

`CapturedUnit` retains canonical path, `SourceRevision`, and discovery ordinal; its `SourceUnitKey`, byte count, and SHA-256 digest are derived from the same revision-owned bytes and are not independent constructor arguments. `SourceRevision.capture` copies source bytes and its accessor returns a copy. Snapshot units, authored edges, parse results, and diagnostics are immutable values or defensive collection copies; mutating a returned collection must not alter a subsequent result read. There is no `ProjectSourceCapture` service or separate `ProjectParser` service.

Keep five modules narrow under `src/adamas_v2/compiler/`:

- `compile_session_types.cr`: immutable capture/edge/snapshot/result statuses, positive `CompileSessionBudget`, and structured `CompileDiagnostic` values.
- `source_provider.cr`: typed bounded filesystem capture and digest revalidation. Its internal `read_bounded(io, limit)` grows storage as bytes arrive, uses a separate one-byte sentinel, and never reserves the cap or appends the sentinel. Disable file read buffering before the first read. Clamp the effective cap to the configured file limit, remaining aggregate bytes, and `Int32::MAX`; zero is valid as an effective cap and admits only an empty file. Check arithmetic before subtracting aggregate bytes. Only revalidation rereads a captured path, solely to detect change; parsing and discovery consume revisions only.
- `local_require_discovery.cr`: walk the admitted root shape, validate `Require` spans against the owning revision, and return source-ordered literal edges without I/O.
- `local_require_resolver.cr`: enforce the v1 literal/path/root/symlink policy and return either a canonical local target or a typed missing/unsupported result.
- `compile_session.cr`: explicit-stack depth-first source-order orchestration, de-duplication, cycle and budget handling, one parser-port call per captured unit with the exact `ParseBudget`, stale revalidation, and immutable result publication.

Add these requires to [`src/adamas_v2.cr`](../src/adamas_v2.cr) in dependency order. Do not change parser grammar, native lowering, or `NominalIndexBuilder`. Each parsed result remains keyed by `SourceUnitKey`; no `NodeRef` crosses trees. A diagnostic retains phase, code, unit, revision, and source range. Parse diagnostics preserve the original `ParseIssue`; require diagnostics use the consumer revision's `Require.span`; path and I/O diagnostics may have no source range.

Parsing and discovery use only each captured revision's private bytes. The provider checks every path component with no-follow metadata, rejects a nonregular leaf before open, then verifies the opened descriptor is a regular file. Before returning a current `ParsedSourceSnapshot`, it rechecks root/path/symlink policy and rereads each captured path solely to compare its digest. If any digest differs, return `StaleSnapshot` and publish no ready result; never replace the revision or parse changed bytes in place. A retry creates new revisions and a new snapshot identity. Map `File::NotFoundError` to typed `Missing`, and `File::Error`/`IO::Error` to typed `Unreadable` only around filesystem operations. This is best-effort: change-and-restore between checks is outside the guarantee, and a checked leaf replaced by a FIFO before an ordinary blocking open can stall that open. Byte/work budgets do not guarantee a wall-clock filesystem deadline. Do not add a platform-specific nonblocking-open layer for this slice.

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
| Per-file or aggregate caps are at exact `N` and plus one; remaining aggregate bytes are smaller than the file cap | Exact input succeeds; plus-one input fails after at most `N` stored bytes and one sentinel. The capture-attempt log shows the remaining aggregate cap. No large allocation occurs merely because the configured cap is `Int64::MAX`; representation remains bounded by `Int32::MAX`. |
| Effective aggregate remainder is zero | Empty input can be captured; a nonempty input fails after one sentinel byte. Configured session budgets themselves remain positive. |
| Provider returns a capture with a different path, revision unit/key, or ordinal | `CaptureOwnershipMismatch`; no parser call or parse entry is retained. |
| Parser port returns a parse from another revision, even with the same key | `ParserOwnershipMismatch`; no parse entry is retained and readiness is withheld. |
| A captured file grows beyond its per-file cap before revalidation | Typed `TooLarge` after no more than the cap plus one sentinel; retain the captured revision and withhold readiness. |
| An identical-content outside symlink replaces a captured dependency before revalidation | Typed `Symlink` failure; readiness is withheld even though bytes would compare equal. |
| Caller mutates returned units, edges, parses, or diagnostics collection copies | A subsequent read of the same terminal result retains the original collection contents. |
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
