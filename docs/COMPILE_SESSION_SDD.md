# Product Compile Session SDD

**Status:** The bounded local source-capture and parse session remains **VERIFIED** within the original API, local-require profile, and historical gates recorded in the [source-capture packet](../.landmark/evidence/compile-session-source-capture.json). Slice A's require-once behavior is **VERIFIED** only for the measured four-unit/six-edge graph and its nominal replay: the final focused gate passed 47 examples, the dynamic 78-spec full gate passed 1,207 examples, and the exact four-path format gate passed at the recorded dirty source bindings. The [compatibility packet](../.landmark/evidence/project-require-once-compatibility.json) indexes the RED, final gates, source hashes, and historical formatter delta. The explicit, caller-selected `FrontendSingleUnitParserPort` adapter is separately **VERIFIED** at the recorded source hashes and gates in the [parser-port packet](../.landmark/evidence/frontend-parser-port.json). This does not admit default parser injection, a product compile CLI, project-wide semantic resolution, native runtime order, multi-unit native execution, full Crystal compatibility, or an `S1` stage.
**Boundary:** A product-owned batch entry path from one declared source root to an immutable, parsed local-source snapshot and structured diagnostics. This is the input boundary for later semantic compilation; it does not resolve general names or types, expand macros, lower programs, emit binaries, or establish an `S1` stage.
**Compatibility goal:** Preserve Crystal 1.21.1 language and standard-library behavior at the pinned source revision in the [Bootstrap SDD](BOOTSTRAP_SDD.md), with extensions opt-in. This slice admits only a fail-closed local-require profile.
**Related contracts:** [Frontend and Project Snapshot SDD](FRONTEND_SDD.md), [Semantic Kernel SDD](SEMANTIC_SDD.md), and [Compiler + LSP Frontier SDD](FRONTIER_SDD.md).

## Problem and smallest product boundary

The repository now has a product-owned path that captures a project's bounded local-require source set, binds each parse to the captured source revision, and returns the result for a later compiler phase. The session owns this boundary without becoming a parser, semantic resolver, or code generator.

The first session is a batch preflight. It captures one root and the literal local `require` closure discoverable from complete parse trees, parses every captured unit, and returns a frozen source/parse result plus diagnostics. A result may be ready for a future semantic phase while still being insufficient for code generation. The session never upgrades `Unknown`, `Unsupported`, or incomplete input into a successful compilation.

This is smaller than the full project snapshot in the frontend design: macro expansion and semantic demand can reveal further inputs. Such inputs require a new snapshot or an explicit incomplete result; they do not mutate this source snapshot. The session is not an LSP coordinator and does not implement edit overlays, request publication, incremental reuse, or a project cache.

## Existing owner facts

`SourceUnitKey` already carries opaque workspace, URI, and resolution-root identities. `SourceRevision.capture` privately copies bytes and issues a process-local revision identity ([source_revision.cr](/Users/sergey/Projects/Adamas/adamas_v2/src/adamas_v2/frontend/source_revision.cr:38)). `Parser` accepts one revision and returns a `ParseResult` whose `Complete` tree must refer to that same revision; its other outcomes are `Rejected`, `Unsupported`, and `BudgetExceeded` ([parser_types.cr](/Users/sergey/Projects/Adamas/adamas_v2/src/adamas_v2/frontend/parser_types.cr:51), [parser.cr](/Users/sergey/Projects/Adamas/adamas_v2/src/adamas_v2/frontend/parser.cr:4)). `ArenaId` binds a syntax arena to its source unit and revision, while `SyntaxTree.resolve` validates both owner and bounds ([node_ref.cr](/Users/sergey/Projects/Adamas/adamas_v2/src/adamas_v2/frontend/node_ref.cr:4), [syntax_tree.cr](/Users/sergey/Projects/Adamas/adamas_v2/src/adamas_v2/frontend/syntax_tree.cr:21)).

`NominalIndexBuilder.build` consumes exactly one complete `ParseResult`; it does not merge declarations across a project or resolve ordinary types and calls ([nominal_index.cr](/Users/sergey/Projects/Adamas/adamas_v2/src/adamas_v2/semantic/nominal_index.cr:9)). The compile session may use these existing objects but must not imply that the one-unit index is a project semantic engine.

## Implemented modular contract

`CompileSession` owns project-level orchestration. It receives a `SourceProvider`, a caller-supplied per-revision `SingleUnitParserPort`, and explicit `CompileSessionBudget`; `run(root_path:)` captures the root, discovers and resolves admitted local requires, parses each unique captured revision once, revalidates inputs, then returns a `ParsedSourceSnapshot`. `FrontendSingleUnitParserPort` is an explicit production adapter that delegates `parse(revision, budget)` to `Parser.new(revision, budget).parse`. The caller must select and pass it; `CompileSession` has no default parser injection. The older `RecordingSingleUnitParser` remains a historical test double in the source-capture packet's scope.

```text
SourceProviderContext.new(project_root, workspace_id, resolution_root_id)
  # canonical root; caller-selected IDs stay opaque
  .key_for(canonical_absolute_path) -> SourceUnitKey # URI is the exact path
FileSourceProvider.new(context)
FileSourceProvider.new(project_root:, workspace_id:, resolution_root_id:)
  .capture(path, discovery_ordinal, max_bytes) -> SourceCaptureResult
  .revalidate(captured, max_bytes) -> SourceRevalidation
SingleUnitParserPort#parse(revision, ParseBudget) -> ParseResult
CompileSession.new(source_provider:, unit_parser:, budget:)
  .run(root_path:) -> ParsedSourceSnapshot

SourceCaptureResult = CapturedUnit | SourceCaptureFailure
SourceRevalidation = SourceRevalidationUnchanged | SourceRevalidationChanged | SourceRevalidationFailure
ProjectSourceSnapshot = root + units: Hash + local_requires: Array + closure/capture statuses
ParsedSourceSnapshot = sources + parses: Hash + diagnostics: Array + CompileReadiness
```

The concrete outcome names are part of the API. Capture failures use `SourceCaptureFailureCode::{Missing, Unreadable, NonCanonical, Symlink, TooLarge}`; revalidation failures use `SourceRevalidationFailureCode::{Missing, Unreadable, TooLarge, NonCanonical, OutsideRoot, Symlink}`. `SourceClosureStatus` is `CapturedForLocalProfile`, `UnknownExternalDependency`, `Missing`, `Unsupported`, `Rejected`, `BudgetExceeded`, or `Cycle`; `SourceCaptureStatus` is `Stable` or `ChangedDuringCapture`; readiness is `ReadyForSemanticPhase` or `NotReady`. Require edges use `LocalRequireResolution::{Pending, Resolved, Missing, Cycle, UnsupportedPath, UnknownExternalDependency, BudgetExceeded, CaptureFailure}`. Diagnostics use `CompileDiagnosticPhase::{Capture, Discovery, Parse, Revalidation}` and the concrete `CompileDiagnosticCode` enum in `compile_session_types.cr`. The public `Cycle` variants remain unchanged; the measured Slice A graph resolves repeated and active-path edges to their already captured target instead of publishing a terminal cycle result.

`CapturedUnit` has no caller-supplied key, byte count, or digest. `SourceRevision.capture` owns a copy of its source bytes and returns copies from its accessor; derive all three values from that revision's bytes. `SourceProviderContext` is immutable. `CompileSession` obtains it from the provider, checks that the root and each target are canonical absolute paths below its root, derives the expected key with `context.key_for(path)`, and rejects a captured path/key/revision-unit/ordinal mismatch as `CaptureOwnershipMismatch`. `resolution_root_id` is opaque and caller-selected; it is not synthesized from the canonical filesystem root. All configured session caps are positive, and `CompileSessionBudget` has no implicit/unlimited session defaults.

The `CompileSession` coordinator uses an explicit depth-first frame stack to preserve source order without relying on the host call stack. Root depth is zero. Every authored require edge consumes an edge slot, including duplicates; the root counts as one unit; unique captures alone consume aggregate bytes. In Slice A's measured graph, active-path and repeated edges remain ordered edges to the already captured target: they cause no second capture or parse and do not produce a terminal `Cycle` result. The final focused/full/format receipts for that behavior are indexed in the require-once packet; they do not establish native runtime order.

The five Compile Session core modules have distinct responsibilities:

- `compile_session_types.cr`: immutable capture, edge, snapshot, and result values; positive session budgets; structured diagnostics.
- `source_provider.cr`: typed bounded file capture, revision-derived digest, and bounded stale revalidation; no parser or require authority.
- `local_require_discovery.cr`: source-ordered literal edges from a `Complete` tree only; no I/O or semantic lookup.
- `local_require_resolver.cr`: the admitted local path/root/symlink policy and canonical target selection.
- `compile_session.cr`: the sole orchestration path for DFS discovery, once-only capture/parse, repeated-edge resolution, budget outcomes, parser-port calls, revalidation, and publication.

The separate `frontend_single_unit_parser_port.cr` module is an explicit opt-in adapter from `SingleUnitParserPort` to the existing `Parser`. It does not construct a session default or introduce another parsing path. Its source and gate evidence is indexed in the [parser-port packet](../.landmark/evidence/frontend-parser-port.json).

The parser port receives the exact session `ParseBudget`; `FrontendSingleUnitParserPort` forwards that budget and the exact captured revision without recapturing or changing either. The session checks both the returned revision ID and unit key before retaining a parse. A wrong-owner result produces `ParserOwnershipMismatch` and prevents ready publication. The new dedicated spec verifies deduplicated local-require traversal and preserves tree-free `Unsupported`, `Rejected`, and `BudgetExceeded` results with source-owned diagnostics; these outcomes keep readiness `NotReady`. `ReadyForSemanticPhase` retains its existing bounded meaning: captured inputs are stable and every captured unit parsed completely, but no semantic or native phase is implied. There is no separate `ProjectParser` or `ProjectSourceCapture` service, and neither port can discover project inputs on its own.

The provider reads captured source incrementally. Its effective byte limit is the minimum of configured per-file bytes, remaining aggregate bytes, and `Int32::MAX`, which is the current `Bytes`/`SourceRevision` size limit. It checks aggregate arithmetic before subtraction. A zero effective limit admits an empty file only; an `Int64::MAX` configured limit remains valid for a small source. A narrow internal `FileSourceProvider.read_bounded(io, limit)` helper grows its buffer only as bytes arrive, then probes with a separate one-byte sentinel. It never reserves the whole cap, computes cap-plus-one for loop bounds, or appends the sentinel to a revision; the file caller disables read buffering before the first read. `IO::Memory` tests inspect the helper's final position: a multi-byte input with cap 3 consumes exactly 4 bytes, while a nonempty input with cap 0 consumes exactly 1 sentinel byte. Revalidation is separately bounded and never replaces captured bytes; growth beyond its cap returns typed `TooLarge` after no more than the cap plus one sentinel. Before opening, the provider checks each path component with no-follow metadata and rejects a nonregular leaf; after opening, it verifies the descriptor is regular. It repeats root/canonical/symlink checks before revalidation and returns typed failure even for an identical-content outside symlink. Expected filesystem errors are mapped narrowly around I/O operations. A checked leaf can still be replaced by a FIFO before an ordinary blocking open; byte/work limits do not promise a wall-clock deadline or eliminate this precheck/open race. This design does not add a platform-specific nonblocking-open layer.

`CapturedForLocalProfile` means only that the declared root and every discovered dependency in this profile were captured without a known gap. It does not mean the complete Crystal dependency closure is known, that macros were expanded, or that semantics are complete. `ReadyForSemanticPhase` requires this bounded capture status and `Complete` parse results for every captured unit. It is not `ReadyForCodegen`.

## Discovery and status boundaries

1. Obtain the provider's immutable context and validate the explicitly selected root as a canonical absolute path below the declared project root. Capture its bytes into a `SourceRevision`; `context.key_for(path)` supplies the expected `SourceUnitKey`, while workspace and resolution-root identities remain caller-selected opaque values.
2. Parse that immutable revision. Only a `Complete` result may supply authoritative syntax for require discovery. Do not infer a complete closure from a prefix when parsing is `Rejected`, `Unsupported`, or `BudgetExceeded`.
3. Walk top-level literal local `require` nodes in source order. Resolve the admitted relative-path subset, capture each target as a new revision, and repeat. Record edge order and resolution context. Preserve source order when parsing is parallelized in a later implementation.
4. Revalidate captured file digests before publishing the session result. If capture or revalidation observes changed inputs, return `ChangedDuringCapture`/`StaleSnapshot` diagnostics and do not publish a current result. Capture creates the revision once; revalidation may reread only for change detection. No filesystem transaction or wall-clock filesystem deadline is promised; every result names the exact captured revisions it used.
5. Return all unit parse statuses and diagnostics. Do not feed a non-`Complete` tree into project semantic analysis or native code generation.

The initial profile has explicit boundaries:

| Input or phase | Session result |
|---|---|
| Literal local-relative `require` with a captured target | Record and recursively capture the edge. |
| Missing local target | Structured `MissingRequire` diagnostic at the authored require range; closure is not ready. |
| Repeated or cyclic local edge in the measured Slice A graph | Retain the authored edge and ordinal, resolve it to the already captured target, and do not recapture/reparse or emit terminal `Cycle` / `RequireCycle`. Four unique units and six edge encounters produce a stable, ready parse snapshot in the focused measured case; broader Crystal compatibility remains open. |
| Bare or non-relative external `require` | Preserve the edge as `LocalRequireResolution::UnknownExternalDependency`, set closure status and diagnostic code to `UnknownExternalDependency`, and return `CompileReadiness::NotReady`. There is no ambient host lookup or implicit stdlib closure. |
| Excluded relative spelling, such as an explicit `.cr` suffix, wildcard segment, escape, or symlink | Preserve the edge with `UnsupportedPath` or the typed capture failure, set a non-ready closure status, and do not silently omit it. |
| Dynamic or macro-generated dependency | Macro expansion and effect capture are not implemented. A dependency not represented by an admitted direct top-level literal edge cannot be treated as a complete closure. |
| Names, types, overloads, calls, inference, or macro semantics | Not resolved by this session. The one-unit nominal index may answer only its admitted direct-namespace queries. |
| Lowering, executable output, LSP answers, or bootstrap stages | Not provided by this boundary. |

The full frontend SDD remains authoritative for parse recovery, LSP snapshots, external effects, and future complete project closure. This SDD does not narrow the language goal; it states which first product path must refuse unsupported inputs.

The bounded Pin dependency-list observations for all 13 cases, with raw record/prechild paths and hashes, are recorded in the tracked [Pin require observation](../.landmark/evidence/compile-session-pin-require.md). Pin emits normalized output for the tested explicit `.cr` and interior `x/..` spellings, lists parent-escape and symlink spellings, expands the tested wildcard, reports the pinned `json.cr`, and marks the tested cycle root as duplicate-skipped. These observations are limited to `tool dependencies --format flat --verbose` on the bound host and do not establish realpath identity, native execution, arbitrary Crystal require semantics, or complete dependency closure. Slice A separately tests the candidate's once-only behavior for the measured four-unit/six-edge graph; excluded spellings, external requires, symlinks, and other unsupported inputs retain their explicit non-ready results.

## Ownership and publication laws

- Capture reads each source path once into its `SourceRevision`; the digest is tied to that captured byte sequence. Pre-publication revalidation may reread only for stale detection, and a changed digest prevents publication without substituting bytes. Parsing, require walking, and later consumers exclusively use captured revision bytes.
- Every `ParseResult.revision` must equal the captured unit's revision. Keep parse results indexed by `SourceUnitKey`; do not store a `NodeRef` without its owning parse result/tree. Cross-unit relations carry owner-qualified references, not arena slot integers.
- Diagnostics preserve phase, code, source unit, revision, and source range. A discovery diagnostic points to the require spelling in its consumer revision. A parse diagnostic carries `ParseFailure` plus a copied message and `SourceSpan` or `RawByteRange`; the corresponding retained `ParseResult` carries the original `ParseIssue`.
- A new capture creates new revisions and a distinct snapshot value, even when bytes happen to match. Results from a changed snapshot cannot be installed as current or silently merged with results from the prior snapshot.
- `Unknown` is not absence. A missing, external, macro-dependent, changed, or over-budget input cannot be converted to an empty dependency set. A valid repeated/cyclic edge in the measured Slice A graph refers to a known captured unit and remains in the edge list.
- Published snapshot collections are immutable or returned as defensive copies. Mutating a returned units/edges/parses/diagnostics collection cannot alter a subsequent read of the same result.
- The first implementation reparses each captured unit in full. Parse caching, incremental parsing, warm snapshot reuse, parallel publication, and LSP lifecycle behavior remain guard-only under the frontend SDD.

## Exercised falsifiers and future product route

The session spec exercises the capture and ownership falsifiers below. The eventual product CLI check remains a future discriminator:

| Probe | Required observation; otherwise the design fails |
|---|---|
| Root contains `require "./missing"` | Return one structured missing-input diagnostic at the root revision's require range; do not mark the snapshot ready or invoke a backend. |
| The measured four-unit graph includes repeated requires and an active-path back-edge | Retain all six ordered edge encounters, capture/parse four unique units once, and publish a stable `ReadyForSemanticPhase` snapshot with no terminal `Cycle` / `RequireCycle`; missing, path, ownership, and budget falsifiers remain independent. |
| Edit a captured dependency after capture and before parsing/use | The session parses only the original captured `SourceRevision`; revalidation detects the changed digest and prevents current-result publication. A retry produces a new revision/snapshot. No tree or diagnostic may mix the two byte versions. |
| A captured file grows beyond its per-file cap before revalidation | Return typed `TooLarge` after at most the cap plus one sentinel; retain the captured revision and withhold readiness. |
| Pass a `NodeRef` from unit A to unit B's `SyntaxTree.resolve` where the slot is in range | Owner validation rejects it with an owner mismatch. No declaration lookup may interpret the same numeric slot in B's arena. |
| Run a supported multi-unit source through the eventual product CLI with an upstream compiler wrapper on `PATH`, then with the upstream executable hidden/poisoned and an absolute-path process monitor | The positive control proves the monitor sees attempted delegation; the product run succeeds through Adamas-owned parsing/semantics/backend and starts no Crystal compiler process. If semantic/backend support is not yet available, report that e2e as unimplemented rather than passing a parser-only run as compilation. |

The eventual product CLI is a thin argument/IO adapter around `CompileSession` and later `ProductCompiler` services. It must not contain a second parser, silently call `S0`, or relabel `tools/candidate/native_slice_cli.cr` as the product compiler. Its exact command name and output format remain open. Until a semantic and backend phase is implemented, the session can report parse readiness and diagnostics only; it cannot produce an executable.

## Next transition and bootstrap boundary

After this input boundary has behavioral coverage, the next production slice is project-wide declaration registration and one cross-unit name/type/call resolution query over `ParsedSourceSnapshot`, with every result tied to its snapshot and source owners. That is the first semantic handoff toward the [Semantic Kernel SDD](SEMANTIC_SDD.md); it does not close general inference, macros, layout, ABI, backend, or runtime.

The full goal remains Crystal 1.21.1 language and standard-library compatibility through `S0 → S1 → S2 → S3`. A local source census or this parsed snapshot is not the stage-time `BootstrapManifest`. Freeze that broader manifest only when the compiler source closure, stdlib, generated/macro inputs, target, and options are settled for an actual `S1` build. No S1, S2, or S3 is admitted by this implementation.
