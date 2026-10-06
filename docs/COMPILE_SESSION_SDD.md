# Product Compile Session SDD

**Status:** PROPOSED. No product compile-session API or product compiler CLI is admitted. The source-revision, parser, and one-unit nominal-index components are reusable only within their recorded scopes.
**Boundary:** A product-owned batch entry path from one declared source root to an immutable, parsed local-source snapshot and structured diagnostics. This is the input boundary for later semantic compilation; it does not resolve general names or types, expand macros, lower programs, emit binaries, or establish an `S1` stage.
**Compatibility goal:** Preserve Crystal 1.21.1 language and standard-library behavior at the pinned source revision in the [Bootstrap SDD](BOOTSTRAP_SDD.md), with extensions opt-in. This slice admits only a fail-closed local-require profile.
**Related contracts:** [Frontend and Project Snapshot SDD](FRONTEND_SDD.md), [Semantic Kernel SDD](SEMANTIC_SDD.md), and [Compiler + LSP Frontier SDD](FRONTIER_SDD.md).

## Problem and smallest product boundary

The repository has a production module aggregator, a bounded `Parser`, and a candidate scalar CLI. It does not yet have a product-owned path that captures a project's sources, binds each parse to the captured source revision, and hands a coherent input set to later compiler phases. A compile session should make that boundary explicit without turning it into a parser, resolver, or code generator of its own.

The first session is a batch preflight. It captures one root and the literal local `require` closure discoverable from complete parse trees, parses every captured unit, and returns a frozen source/parse result plus diagnostics. A result may be ready for a future semantic phase while still being insufficient for code generation. The session never upgrades `Unknown`, `Unsupported`, or incomplete input into a successful compilation.

This is smaller than the full project snapshot in the frontend design: macro expansion and semantic demand can reveal further inputs. Such inputs require a new snapshot or an explicit incomplete result; they do not mutate this source snapshot. The session is not an LSP coordinator and does not implement edit overlays, request publication, incremental reuse, or a project cache.

## Existing owner facts

`SourceUnitKey` already carries opaque workspace, URI, and resolution-root identities. `SourceRevision.capture` privately copies bytes and issues a process-local revision identity ([source_revision.cr](/Users/sergey/Projects/Adamas/adamas_v2/src/adamas_v2/frontend/source_revision.cr:38)). `Parser` accepts one revision and returns a `ParseResult` whose `Complete` tree must refer to that same revision; its other outcomes are `Rejected`, `Unsupported`, and `BudgetExceeded` ([parser_types.cr](/Users/sergey/Projects/Adamas/adamas_v2/src/adamas_v2/frontend/parser_types.cr:51), [parser.cr](/Users/sergey/Projects/Adamas/adamas_v2/src/adamas_v2/frontend/parser.cr:4)). `ArenaId` binds a syntax arena to its source unit and revision, while `SyntaxTree.resolve` validates both owner and bounds ([node_ref.cr](/Users/sergey/Projects/Adamas/adamas_v2/src/adamas_v2/frontend/node_ref.cr:4), [syntax_tree.cr](/Users/sergey/Projects/Adamas/adamas_v2/src/adamas_v2/frontend/syntax_tree.cr:21)).

`NominalIndexBuilder.build` consumes exactly one complete `ParseResult`; it does not merge declarations across a project or resolve ordinary types and calls ([nominal_index.cr](/Users/sergey/Projects/Adamas/adamas_v2/src/adamas_v2/semantic/nominal_index.cr:9)). The compile session may use these existing objects but must not imply that the one-unit index is a project semantic engine.

## Proposed modular contract

The session coordinates narrow components and immutable values. It does not own file parsing, path policy, syntax walking, semantic resolution, and code generation in one mutable object.

```text
CapturedUnit {
  key: SourceUnitKey
  revision: SourceRevision
  contentDigest: Digest
  discoveryOrdinal: UInt64
}

LocalRequireEdge {
  consumer: SourceUnitKey
  literal: String
  sourceRange: SourceSpan
  ordinal: UInt64
  result: Resolved(SourceUnitKey) | Missing | Cycle | UnsupportedPath
}

ProjectSourceSnapshot {
  id: SnapshotId
  root: SourceUnitKey
  units: OrderedMap<SourceUnitKey, CapturedUnit>
  localRequires: [LocalRequireEdge]
  closureStatus: CapturedForLocalProfile | Unknown(reason) | Rejected(reason) | BudgetExceeded
  captureStatus: Stable | ChangedDuringCapture
}

ParsedSourceSnapshot {
  sources: ProjectSourceSnapshot
  parses: OrderedMap<SourceUnitKey, ParseResult>
  diagnostics: [CompileDiagnostic]
  readiness: ReadyForSemanticPhase | NotReady(reason)
}

CompileDiagnostic {
  phase: Discovery | Parse | Semantic | Lowering
  code: StructuredDiagnosticCode
  message: String
  unit: SourceUnitKey?
  revision: SourceRevision?
  range: SourceSpan | RawByteRange | None
}
```

These are proposed records, not current public types. Keep modules separate:

- `SourceProvider` performs one content read per path to create a `SourceRevision` and derives the captured digest from those same bytes. A pre-publication stale check may reread the path only to compare digests; it reports a change and never replaces the revision. Parsing, discovery, and later consumers accept captured revisions and cannot reread paths. The provider owns no parser or require policy.
- `LocalRequireDiscovery` walks only a `Complete` tree and returns source-ordered literal edges. It does not read disk or perform semantic lookup.
- `LocalRequireResolver` resolves only the declared local-relative subset against the captured root policy and reports every miss, cycle, escape, or unsupported form. The bounded Pin observation measured selected extension, alias, escape, symlink, wildcard, and external cases, but not enough to widen these rules or claim general path-identity parity.
- `ProjectSourceCapture` coordinates depth-first, source-ordered discovery, deduplicates already captured units, enforces explicit work/size budgets, and freezes the source snapshot. The initial Adamas profile detects a cycle using the active resolution path and always returns `NotReady(Cycle)`. The measured Pin dependency listing for the tested two-file cycle lists each file once and reports the root as a duplicate; cycle support, if later admitted, remains a separate profile change.
- `ProjectParser` invokes `Parser` once per captured revision and retains each whole `ParseResult`. It never reparses a path or splices trees from different revisions.
- `CompileSession` composes capture and parsing, aggregates structured diagnostics, and returns `ParsedSourceSnapshot`. It has no long-lived mutable global state. A later `ProductCompiler` can consume the snapshot and call semantic/lowering components.

`CapturedForLocalProfile` means only that the declared root and every discovered dependency in this profile were captured without a known gap. It does not mean the complete Crystal dependency closure is known, that macros were expanded, or that semantics are complete. `ReadyForSemanticPhase` requires this bounded capture status and `Complete` parse results for every captured unit. It is not `ReadyForCodegen`.

## Discovery and status boundaries

1. Capture the explicitly selected root bytes into a `SourceRevision`; derive its `SourceUnitKey` from the caller's workspace, canonical URI, and declared resolution-root identity.
2. Parse that immutable revision. Only a `Complete` result may supply authoritative syntax for require discovery. Do not infer a complete closure from a prefix when parsing is `Rejected`, `Unsupported`, or `BudgetExceeded`.
3. Walk top-level literal local `require` nodes in source order. Resolve the admitted relative-path subset, capture each target as a new revision, and repeat. Record edge order and resolution context. Preserve source order when parsing is parallelized in a later implementation.
4. Revalidate captured file digests before publishing the session result. If capture or revalidation observes changed inputs, return `ChangedDuringCapture`/`StaleSnapshot` diagnostics and do not publish a current result. No filesystem transaction is promised; every result names the exact captured revisions it used.
5. Return all unit parse statuses and diagnostics. Do not feed a non-`Complete` tree into project semantic analysis or native code generation.

The initial profile has explicit boundaries:

| Input or phase | Session result |
|---|---|
| Literal local-relative `require` with a captured target | Record and recursively capture the edge. |
| Missing local target | Structured `MissingRequire` diagnostic at the authored require range; closure is not ready. |
| Require cycle | Record the ordered cycle and return `NotReady(Cycle)` without hanging or claiming readiness. This is the initial candidate's fail-closed policy even though the measured Pin dependency listing reports the tested two-file cycle as duplicate-skipped; admitting cycle support requires a separate profile change. |
| Bare external `require` such as a standard-library name | `UnknownExternalDependency`; no ambient host lookup or implicit stdlib closure. A later resolver must bind the pinned library and resolution rules. |
| Dynamic, interpolated, macro-generated, or otherwise undiscoverable require | `Unsupported` or `Unknown` with provenance; never omit it from the graph and call the closure complete. Macro expansion and effect capture are not implemented here. |
| Names, types, overloads, calls, inference, or macro semantics | `Unknown`/`NotRun`. The one-unit nominal index may answer only its admitted direct-namespace queries. |
| Lowering, executable output, LSP answers, or bootstrap stages | Not provided by this boundary. |

The full frontend SDD remains authoritative for parse recovery, LSP snapshots, external effects, and future complete project closure. This SDD does not narrow the language goal; it states which first product path must refuse unsupported inputs.

The bounded Pin dependency-list observations for all 13 cases, with raw record/prechild paths and hashes, are recorded in the tracked [Pin require observation](../.landmark/evidence/compile-session-pin-require.md). Pin emits normalized output for the tested explicit `.cr` and interior `x/..` spellings, lists parent-escape and symlink spellings, expands the tested wildcard, reports the pinned `json.cr`, and marks the tested cycle root as duplicate-skipped. These observations are limited to `tool dependencies --format flat --verbose` on the bound host and do not establish realpath identity, native execution, arbitrary Crystal require semantics, or complete dependency closure. The candidate profile remains unchanged: excluded spellings and symlinks remain rejected/Unknown as specified, and cycles remain `NotReady(Cycle)` pending separate profile admission.

## Ownership and publication laws

- Capture reads each source path once into its `SourceRevision`; the digest is tied to that captured byte sequence. Pre-publication revalidation may reread only for stale detection, and a changed digest prevents publication without substituting bytes. Parsing, require walking, and later consumers exclusively use captured revision bytes.
- Every `ParseResult.revision` must equal the captured unit's revision. Keep parse results indexed by `SourceUnitKey`; do not store a `NodeRef` without its owning parse result/tree. Cross-unit relations carry owner-qualified references, not arena slot integers.
- Diagnostics preserve phase, code, source unit, revision, and source range. A discovery diagnostic points to the require spelling in its consumer revision; a parse diagnostic retains the original `ParseIssue` and its `SourceSpan` or `RawByteRange`.
- A new capture creates new revisions and a new snapshot identity, even when bytes happen to match. Results from a changed snapshot cannot be installed as current or silently merged with results from the prior snapshot.
- `Unknown` is not absence. A missing, cyclic, external, macro-dependent, changed, or over-budget input cannot be converted to an empty dependency set.
- The first implementation reparses each captured unit in full. Parse caching, incremental parsing, warm snapshot reuse, parallel publication, and LSP lifecycle behavior remain guard-only under the frontend SDD.

## Falsifiers and future product route

The first product tests must distinguish a frozen, owner-correct input session from a path-walking wrapper:

| Probe | Required observation; otherwise the design fails |
|---|---|
| Root contains `require "./missing"` | Return one structured missing-input diagnostic at the root revision's require range; do not mark the snapshot ready or invoke a backend. |
| `a.cr` requires `b.cr`, and `b.cr` requires `a.cr` | Terminate within the discovery budget, identify the ordered cycle, and return `NotReady(Cycle)`. This initial candidate result does not depend on whether `S0` accepts the cycle; compare with `S0` before any later profile admits cycle support. |
| Edit a captured dependency after capture and before parsing/use | The session parses only the original captured `SourceRevision`; revalidation detects the changed digest and prevents current-result publication. A retry produces a new revision/snapshot. No tree or diagnostic may mix the two byte versions. |
| Pass a `NodeRef` from unit A to unit B's `SyntaxTree.resolve` where the slot is in range | Owner validation rejects it with an owner mismatch. No declaration lookup may interpret the same numeric slot in B's arena. |
| Run a supported multi-unit source through the eventual product CLI with an upstream compiler wrapper on `PATH`, then with the upstream executable hidden/poisoned and an absolute-path process monitor | The positive control proves the monitor sees attempted delegation; the product run succeeds through Adamas-owned parsing/semantics/backend and starts no Crystal compiler process. If semantic/backend support is not yet available, report that e2e as unimplemented rather than passing a parser-only run as compilation. |

The eventual product CLI is a thin argument/IO adapter around `CompileSession` and later `ProductCompiler` services. It must not contain a second parser, silently call `S0`, or relabel `tools/candidate/native_slice_cli.cr` as the product compiler. Its exact command name and output format remain open. Until a semantic and backend phase is implemented, the session can report parse readiness and diagnostics only; it cannot produce an executable.

## Next transition and bootstrap boundary

After this input boundary has behavioral coverage, the next production slice is project-wide declaration registration and one cross-unit name/type/call resolution query over `ParsedSourceSnapshot`, with every result tied to its snapshot and source owners. That is the first semantic handoff toward the [Semantic Kernel SDD](SEMANTIC_SDD.md); it does not close general inference, macros, layout, ABI, backend, or runtime.

The full goal remains Crystal 1.21.1 language and standard-library compatibility through `S0 → S1 → S2 → S3`. A local source census or this parsed snapshot is not the stage-time `BootstrapManifest`. Freeze that broader manifest only when the compiler source closure, stdlib, generated/macro inputs, target, and options are settled for an actual `S1` build. No S1, S2, or S3 is admitted by this proposal.
