# Frontend and Project Snapshot SDD

**Status:** The full Crystal parser and project-snapshot, cache, and LSP architecture remain PROPOSED. The source-revision/span/node-owner foundation, bounded parser-syntax slices, and one-unit nominal-index slice are admitted only at their evidence-packet scopes; those bounded admissions do not imply full frontend or LSP readiness.
**Boundary:** Source ingestion through parse results, project-input capture, and LSP query publication. Snapshot/arena retention here concerns the compiler process only; it does not prescribe stack, slab, ARC, atomic ARC, or GC decisions for compiled user values. Semantic resolution consumes parser output; code generation and allocator/runtime design are outside this document.
**Parent frontier:** [Compiler + LSP Frontier SDD](FRONTIER_SDD.md).
**Crystal profile.** Compare admitted language and library behavior against Crystal 1.21.1 at upstream commit [`73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef`](https://github.com/crystal-lang/crystal/tree/73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef). The [language design](ADAMAS_LANGUAGE_DESIGN_SDD.md) defines the independent Adamas profile. Keep this pin fixed during ordinary SDD edits; changing it requires an explicit re-pin and relevant compatibility differentials. Extension inventory remains open.

## Problem and bounded evidence

The frontend must serve two callers with different needs: CLI compilation requires a complete declared input closure; reproducibility and cacheability are separate properties because compatible Crystal macros can perform external effects. LSP must answer useful questions about open, incomplete files while edits and dependencies change. Both need source positions, syntax, declarations, and dependency facts that cannot silently cross revisions. The v2 checkout has the admitted source foundation plus bounded parser ownership, enumerated nominal-syntax, and one-unit nominal-index slices ([parser-modularity packet](../.landmark/evidence/parser-modularity.json), [nominal-syntax packet](../.landmark/evidence/nominal-declarations.json), [nominal-index packet](../.landmark/evidence/nominal-index.json)). These do not establish full Crystal parsing, project-wide semantics, standard-library closure, caching, or LSP behavior. The pre-slice checkout was a Crystal module/spec scaffold; the old compiler is a dirty, in-progress source checkout. The rows below are source observations, not runtime reproductions.

| Legacy source observation | Design pressure |
|---|---|
| The parser and lexer carry contextual state for newlines, type declarations, macro modes, delimiter depth, statement position, slash/regex disambiguation, and interpolation. ([parser context](../../adamas/src/compiler/frontend/parser.cr#L25), [lexer state](../../adamas/src/compiler/frontend/lexer.cr#L16)) | Do not key reusable parse fragments by text alone. First establish whole-file correctness against the pinned upstream parser. |
| `ExprId` is a bare `Int32`; `VirtualArena` offsets IDs by file and recomputes offsets when a file arena is replaced. ([ID](../../adamas/src/compiler/frontend/ast.cr#L24), [offsets/replacement](../../adamas/src/compiler/frontend/ast.cr#L4590)) | Bind every node handle to its arena/revision. An in-range index from another arena is not valid identity. |
| `update_file` replaces one arena and marks dependents dirty; its `reanalyze_dirty` returns stored diagnostics and clears flags. Require resolution stores only found relative paths in this path. ([edit path](../../adamas/src/compiler/lsp/unified_project.cr#L749), [dirty path](../../adamas/src/compiler/lsp/unified_project.cr#L872), [require lookup](../../adamas/src/compiler/lsp/unified_project.cr#L1034)) | Dependency edges must include misses and resolution context; invalidation must recompute affected queries before current-snapshot publication. |
| Deferred inference carries a program without a source revision and later combines it with current document state; another cache path uses mtimes, while one foreground path does compare disk bytes with an open buffer. ([deferred task](../../adamas/src/compiler/lsp/server.cr#L361), [merge](../../adamas/src/compiler/lsp/server.cr#L427), [mtime cache](../../adamas/src/compiler/lsp/ast_cache.cr#L173), [open-buffer check](../../adamas/src/compiler/lsp/server.cr#L788)) | Snapshot keys need content and configuration identity. Keep the useful open-buffer guard; do not generalize timestamps into exact cache validity. |
| Interpolation parsing uses a sub-parser with payload-relative spans; an inline macro directive is parsed through synthetic wrapper text. ([interpolation](../../adamas/src/compiler/frontend/parser.cr#L12429), [macro wrapper](../../adamas/src/compiler/frontend/parser.cr#L15404)) | Generated and nested syntax needs explicit origin/source maps before editor locations can be trusted. |

## Admitted, rejected, and guarded

**Admitted by the source-foundation result:** Source-unit identity, privately copied source revisions with UTF-8 validity, revision-owned half-open byte spans with range/scalar-boundary validation, and arena-owned node references with value equality/hash plus owner-and-bounds validation. See the source-foundation packet for exact paths and checks. Separate bounded parser-syntax and one-unit nominal-index admissions are linked above; none establishes a full parser, lossless whole-source tree, project-wide semantic model, cache, or LSP behavior. The remaining contracts in this document are proposed.

**Rejected shortcuts:** bare arena-local integers as global node identity; timestamp-only validity; cache validity based on a remapped declaration name; lazy reads from live disk/environment during a supposedly immutable query; treating a missing dependency as no dependency; treating recovered syntax as complete semantics; silently mapping invalid LSP positions; executing uncaptured macro effects and claiming a pure content-hash cache; and incremental parsing as the initial correctness baseline.

**Guard-only future:** Incremental lexing/parsing, cross-revision declaration matching, semantic query caching, targeted invalidation, macro-expansion caching, and speculative editor analysis. Each is enabled only after a differential or behavioral falsifier below passes. No full memory/ABI or codegen behavior is specified here.

## Candidate source and syntax model

The candidate stores source bytes unchanged and treats UTF-8 byte offsets as the internal coordinate system. Crystal source must be encoded in UTF-8 ([Crystal 1.21 language reference](https://crystal-lang.org/reference/1.21/syntax_and_semantics/the_program.html)); malformed UTF-8 from disk becomes an input diagnostic and cannot produce trusted semantic facts. Never normalize Unicode or line endings before hashing, lexing, or mapping. A source revision owns its bytes, line index, syntax, AST projection, and diagnostics until every consumer releases that revision.

```text
SourceUnitKey = Authored(WorkspaceId, CanonicalUri, ResolutionRootId) |
                Generated(ExpansionKey)
SourceRevisionId = process-local monotone identity, never a cross-run cache key
OpenEpoch = per-URI generation incremented by didOpen after didClose

SourceRevision {
  unit: SourceUnitKey
  id: SourceRevisionId
  origin: OpenBuffer(OpenEpoch, clientVersion) | Disk(contentDigest, fileIdentity) |
          Generated(ExpansionKey, OriginMap)
  bytes: ImmutableBytes
  contentDigest: Digest
  lineIndex: LspLineIndex              # LF, CRLF, and bare CR line starts
  validUtf8: Bool
}

ArenaId = (SourceUnitKey, SourceRevisionId, ParseRole, arenaNonce)
NodeRef = (ArenaId, slot)              # equality checks owner and slot
SourceSpan = (SourceRevisionId, startByte, endByte)  # valid UTF-8 revision, scalar boundaries
RawByteRange = (SourceRevisionId, startByte, endByte)  # bounded half-open bytes, any encoding
OriginMap = ExactSegments(...) | CallSiteOnly(callSite, definitionSite)
```

The process-local revision and arena identities detect accidental reuse; cache keys use content and all semantic inputs instead. `ImmutableBytes` permits invalid on-disk UTF-8 to be retained for diagnostics while `validUtf8` gates token/AST construction. Generated macro/nested units own their expanded bytes under a new revision and arena; their origin map may provide exact segments or only a call-site/definition-site mapping. Never promise exact authored-character positions for synthesized text. Reopening the same URI with client version `1` is a new `OpenEpoch`; numeric client versions are protocol metadata, not unique revision identities.

### Positions and edits

- `SourceSpan`s are half-open UTF-8 byte offsets into one valid `SourceRevision`, with scalar-boundary endpoints. `RawByteRange`s address bounded bytes on any revision and preserve invalid-encoding input for exact coverage/diagnostics; no `SourceSpan` is created for even a valid prefix of an invalid-UTF-8 revision. `LspLineIndex` is built once per revision and recognizes LF, CRLF, and bare CR as line endings while preserving the original bytes; these are LSP position rules even if the pinned Crystal parser diagnoses a bare CR. Parser/token coordinates map through source-aware byte spans. The pinned lexer handles CRLF while scanning heredoc headers ([source at the fixed pin](https://github.com/crystal-lang/crystal/blob/73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/src/compiler/crystal/syntax/lexer.cr#L2393-L2405)).
- LSP positions are zero-based `(line, character)` in the position encoding negotiated during `initialize`. UTF-16 is the default when no encoding is negotiated; support the required UTF-16 path, with UTF-8/UTF-32 only if implemented and tested. Convert through Unicode scalar boundaries; never count a UTF-16 surrogate pair as two source bytes. If `character` exceeds that line's length, clamp to the line end as LSP specifies. A nonexistent line, invalid range ordering, or position splitting a UTF-8 scalar/UTF-16 surrogate has no safe byte boundary: reject the entire change notification, preserve the prior revision, and mark the buffer out of sync until a full-content change or close/reopen restores it.
- Apply every `contentChanges` entry in array order to a temporary buffer, with each range interpreted in the intermediate revision produced by the previous entry. Rebuild/update the temporary line index between entries. Commit the new revision only if the entire notification is valid; if a later range is invalid, discard all edits in that notification, preserve the prior revision, and mark the buffer desynchronized until a full-content change or close/reopen. Do not invent a server request for full text synchronization.
- `didOpen` makes the client buffer authoritative for that URI. Within an open epoch, `didChange` versions must strictly increase but need not be consecutive; ignore a stale or duplicate notification without applying it or advancing the known revision. A newer-version notification whose ranged edits fail validation is discarded atomically and marks the buffer desynchronized as above. `didSave` does not silently replace an open buffer with disk bytes. `didClose` drops the overlay and returns authority to the current disk view. A watched disk-file or workspace/search-path change updates closed inputs and dependency resolution, but does not overwrite an open overlay.
- On reopen, client versions may restart; `OpenEpoch` prevents a stale result or cache entry from matching by URI/version alone. Invalid UTF-8 disk input is not partially decoded into trusted nodes; LSP transport text is Unicode and is validated at its source boundary.

Primary protocol references: [LSP 3.18 Position](https://github.com/microsoft/language-server-protocol/blob/gh-pages/_specifications/lsp/3.18/types/position.md), [text document line endings](https://github.com/microsoft/language-server-protocol/blob/gh-pages/_specifications/lsp/3.18/types/textDocuments.md), [versioned document identifier](https://github.com/microsoft/language-server-protocol/blob/gh-pages/_specifications/lsp/3.18/types/versionedTextDocumentIdentifier.md), [didOpen](https://github.com/microsoft/language-server-protocol/blob/gh-pages/_specifications/lsp/3.18/textDocument/didOpen.md), [didChange](https://github.com/microsoft/language-server-protocol/blob/gh-pages/_specifications/lsp/3.18/textDocument/didChange.md), and [didClose](https://github.com/microsoft/language-server-protocol/blob/gh-pages/_specifications/lsp/3.18/textDocument/didClose.md). The pinned [Crystal source tree](https://github.com/crystal-lang/crystal/tree/73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef) is the grammar and parser-location authority; local fork behavior is corroboration only.

### Lexer, lossless syntax, and semantic AST

The parser/lexer and source-preservation contract is specified in the [Crystal Lexer and Parser SDD](PARSER_SDD.md). In brief, the full-file parser drives lazy context-sensitive lexing; published tokens and nodes are immutable and revision/arena-owned; token plus trivia spans cover original bytes exactly; and a separate semantic AST may omit trivia but cannot reconstruct source. Lookahead is valid only under the lexical-context fingerprint that produced it. Unsupported or context-required syntax preserves its bytes and blocks complete-parse status.

The file path, parser mode, lexical/parser context, enabled extension set, parser build, and pinned language version belong in the parse fingerprint where they can change syntax or Crystal-visible source-location behavior. Do not read process environment implicitly from the parser; capture relevant options as explicit inputs. Extensions are opt-in and may not silently change default Crystal 1.21.1 interpretation.

**Initial correctness baseline:** full-file lex and parse on every changed source revision. Compare pinned acceptance/rejection, normalized semantic AST distinctions, warnings/diagnostics, source locations, and independent byte coverage; internal tree shape need not match upstream. Incremental token/node reuse remains guard-only. Before enabling it, require matching lexical entry/exit state, parser/scope context, source-owner remapping, and normalized full-parse output for the same input. A text-identical fragment with different surrounding context is not reusable by default.

### Parse result and recovery contract

```text
ParseResult {
  fingerprint: ParseFingerprint
  syntax: LosslessSyntax?
  ast: SemanticAst?
  diagnostics: [Diagnostic]
  coveredSourceSpans: [SourceSpan]
  coveredRawRanges: [RawByteRange]
  status: Complete | Partial | Failed | Cancelled
}
Unknown<T> = Known(T) | Unknown(reason, provenance)
reason = IncompleteSyntax | MissingInput | AmbiguousResolution |
         BudgetExceeded | UnsupportedConstruct | ChangedDuringCapture |
         DesynchronizedBuffer | Cancelled
```

`Complete` means all required input bytes were parsed with no syntax/decoding error. `Partial` means recovered syntax is available only for explicitly covered regions; nodes crossing a poisoned region cannot support authoritative type/name answers. `Failed` means no safe result, and `Cancelled` means work stopped after observing cancellation. An unknown fact is not absence or a negative answer.

Recovery synchronizes at grammar-appropriate statement boundaries and closing delimiters, respecting nesting. Every parse loop must advance its token cursor, return, or exhaust a declared work limit; recursion/nesting has a separate explicit bound. Limits count deterministic work units (bytes, tokens, nesting, nodes, expansion work), with cancellation checked at bounded intervals. Thresholds are to be set from corpus/fuzz evidence, not invented here. CLI treats syntax/limit failure as a compilation failure and does not code-generate recovered AST. LSP may serve syntax-based completion/navigation in covered regions, but returns scoped partial facts elsewhere. An LSP partial result is valid when labeled internally and represented through supported protocol behavior; it is not a failed batch compile.

Parser owns syntax and recovery. Resolver owns name, overload, type, and require-target resolution. Macro expansion owns generated syntax and effect/dependency capture. A resolver may consume a recovered AST only with the parse status and poison spans attached; it cannot upgrade unknown parser facts to complete by guessing.

## Project snapshot and dependency design

The candidate query unit is an immutable project snapshot, not a mutable collection of current files. The snapshot captures every source/configuration input used by a query; semantic work cannot lazily open a live file, reread an environment variable, or consult a changing search path halfway through.

```text
ParseKey = (unit key, content digest, ParseFingerprint)
SnapshotId = process-local unique identity
ProjectGeneration = monotone state-publication identity
SnapshotInputSignature = hash(ordered entrypoints + require/inclusion/expansion
                              ledger, sorted (unit key, content digest),
                              dependency + symbol candidate signatures,
                              resolver/search config, macro effect manifest,
                              compiler + stdlib pin, target/options,
                              enabled extensions)

ProjectSnapshot {
  id: SnapshotId
  generation: ProjectGeneration
  inputSignature: SnapshotInputSignature
  inputClosureStatus: Complete | Partial | Failed
  captureStatus: Stable | ChangedDuringCapture
  macroEffectStatus: Reproducible | NonReproducible | UnknownEffects
  cacheAdmission: Cacheable | RequestLocalOnly
  units: Map<SourceUnitKey, SourceRevision + ParseResult>
  inputs: CapturedInputManifest
  dependencies: ImmutableDependencyGraph
  exports: ImmutableDeclarationSummaries
}

ProjectState {
  desired: (ProjectGeneration, ImmutableCapturedView)
  current: Building(ProjectGeneration, AdmissionToken) | Ready(ProjectSnapshot)
  activeBuilders: Map<AdmissionToken, ProjectGeneration>
}

DependencyEdge {
  consumer: UnitOrExpansionKey
  input: ResolvedFile | MissingCandidate | DirectoryListing |
         MacroDefinition | EnvironmentValue | ExternalTool | Configuration |
         NamespaceCandidateSet | NegativeSymbolLookup | ScopeEpoch
  resolutionContext: SearchContextKey
  observedDigest: DigestOrAbsent
}
```

**Snapshot construction order:** (1) capture workspace roots, open-buffer overlay, each disk read's exact bytes, compiler/stdlib pin, extension/options, and resolver configuration; (2) parse roots and run bounded provisional declaration/semantic demand work needed to reveal `require` and macro inputs; (3) resolve demands against that captured view and ordered search paths, recording both the winner and every higher-priority miss; (4) read/parse newly discovered units; (5) expand macros under the declared effect policy and record expansion/source-map edges and observed inputs; (6) repeat typed demand discovery, including any needed name/type/call queries, until the requested closure is stable or a budget/missing-input boundary is reached; (7) best-effort revalidate previously read file content and directory/search signatures, then freeze. Resolver/inference algorithms remain deferred. Builder-internal provisional results can request further captured inputs but are not authoritative editor answers or codegen inputs. Externally served queries and published compiler artifacts consume only a frozen snapshot. Track input-closure completeness, capture consistency, macro-effect reproducibility, and cache admission as separate dimensions: a complete CLI closure can still be non-reproducible and non-cacheable when a compatible macro has external effects. A snapshot owns the exact revisions observed; no filesystem transaction is implied and the design does not claim all files were read at one instant. If best-effort revalidation detects a change during capture, retry a bounded number of times or set capture status to `ChangedDuringCapture` and return only scoped partial results.

This builder may discover inputs iteratively, but externally served semantic queries consume only the frozen result. If a macro or provisional semantic demand reveals a further source read or generated require after a snapshot was frozen, create a new snapshot ID/input signature or leave the dependent result partial; do not mutate the old manifest. The `SnapshotInputSignature` records the ordered roots and language-visible require/macro inclusion sequence as well as sorted file identities. Work scheduling order must not change that source order: parsing may run concurrently, but top-level execution/require order follows Crystal's source inclusion order ([Crystal Program reference](https://crystal-lang.org/reference/1.21/syntax_and_semantics/the_program.html)).

**Proposed warm-session capture (guard-only; not implemented):** An LSP session initially captures its required workspace/dependency closure. Later generations overlay the last immutable captured-input map with an ordered journal of processed open-buffer edits and delivered file, resolver, configuration, and search-directory notifications. Read newly demanded or known-changed units; share unchanged immutable `SourceRevision + SyntaxTree` owners, and derive the input signature from captured per-record digests/configuration identities without rereading all bytes solely to hash the map. A changed file still receives a fresh revision and full-file parse; unchanged trees keep their original `NodeRef` owners. This is not a filesystem transaction: current means captured inputs plus processed notifications, and no claim is made about undelivered external changes.

For tracked filesystem inputs, a watcher/journal gap or overflow, changed resolver/configuration root, or uncertain dependency classification widens invalidation and requires resynchronization plus recapture/revalidation of the affected closure before installing that desired generation as `Ready`. A newly discovered filesystem dependency changes the next snapshot signature or leaves dependent work partial; it never mutates a frozen manifest. This recovery does not resolve uncaptured macro/environment/tool effects: batch CLI keeps compatible semantics while classifying such work non-reproducible/non-cacheable, and LSP uses the explicit effect policy with request-local/non-cacheable dependent work or scoped `Partial` when policy disallows it. Begin with conservative transitive source-unit/expansion invalidation; refine to query-level dependencies only after positive, negative, ordered, overload-candidate, macro, and specialization edges are recorded.

Measure files and bytes read, bytes parsed, dependency fanout, invalidation/resync/retry counts, and cold/warm latency by generation. Falsify the no-unnecessary-reread claim with a controlled warm edit to one already captured file and no dependency notification: if bytes from unchanged captured files are reread merely to rebuild a whole-map signature, or the unrelated closure is parsed, the warm-capture optimization has failed. Correctness comparisons still require cold/warm semantic equivalence; no speed claim follows from counters alone.

### Dependency, macro, and cache signatures

- Record positive `require` edges and negative lookup candidates. A missing `require` depends on the absence of the path in every higher-priority search location. Creating that file, adding a search directory, changing path order, or changing a resolution winner invalidates the consumer and its affected dependents. Relative paths, `CRYSTAL_PATH`, workspace roots, standard-library roots, symlink/canonicalization policy, and supported `require` forms are inputs to `SearchContextKey`.
- Initial invalidation is conservative at source-unit/expansion granularity: edits invalidate transitive dependent units before their new results can be published. Symbol-level invalidation may be added only after it proves equivalent on the same falsifiers.
- Macro expansions have an owner `(snapshot, definition, call site, expansion ordinal)` and source-map edges. File reads, environment reads, external command identity/arguments/environment/result, and other compiler-visible effects are explicit manifest inputs. An untracked effect is never treated as pure because source bytes are unchanged.
- Macro reproducibility/cacheability is tracked separately from parse/query completion. Batch CLI preserves Crystal macro execution semantics under the declared build environment; an arbitrary external effect may make the build non-reproducible and its result non-cacheable without changing that language behavior. Record observed effects in the manifest, and mark untracked effects explicitly rather than claiming source-hash purity. In LSP, effects that cannot be captured either run under an explicit workspace effect policy and make their result request-local/non-cacheable, or leave dependent semantic answers partial. Each effect-dependent `QueryResult` records `RequestLocal(requestId, effectPolicyId)`; only source/parse facts independent of that effect may remain shared. A later request may reuse those safe inputs, but must rebuild/re-execute its own effect-dependent closure under its request ID and current policy, or return partial if policy disallows execution. A `RequestLocalOnly` snapshot/result never automatically satisfies another request, even when the project generation is unchanged. Which editor trust controls and external side effects are supported is a release decision; no default policy is admitted here.
- Exact parse memo lookup requires the full `ParseKey`, but it is not sufficient to reuse source-owned objects. A same-content reopen may keep the same `ParseKey` while acquiring a new `SourceRevisionId`/`ArenaId`; its cached AST/CST spans, `NodeRef`s, and generated-origin chain still belong to the old owner. Initial policy is to rebuild CST/AST arenas for each new source revision/open epoch. Future parse reuse must either keep the original immutable owner leased and clearly separate it from current authority, or validate and rebind every span, node reference, and generated origin into a new owner before admission; partial rebinding is forbidden. Semantic reuse additionally validates the transitive dependency/input signature, visible namespace/member/overload candidate sets, negative symbol lookups, and relevant options. If candidate-set dependencies are not precise, a conservative scope epoch invalidates the dependent semantic result when declarations in that scope are added, removed, or changed. Tracking only a previously selected callee is insufficient: a new overload can change resolution without editing that callee. Mtime can be a fast rejection hint, not proof. Reusing an old declaration anchor across edits does not validate a cache entry. A changed or untracked macro effect disables cross-snapshot reuse for affected expansions and dependents.
- Keep absent-candidate signatures for negative dependency edges. A newly appearing file or shadowing change must invalidate even if the consumer bytes and its LSP document version are unchanged.

## Identity and cross-edit mapping

`NodeRef` must include `ArenaId`; every dereference checks owner equality and slot bounds. `DeclId` is also snapshot-scoped. No bare `Int32`, local array index, or generated-node offset crosses file/snapshot boundaries as identity. This makes a foreign-arena same-index reference fail deterministically rather than resolve to another valid node.

For editor continuity, a separate `DeclAnchor` may propose a correspondence between revisions using `(unit, lexical parent anchor, declaration kind, normalized name, signature shape, source neighborhood)`. It is only a mapping candidate. Accept it only when unambiguous and structurally validated; otherwise discard continuity and recompute. A `DeclAnchor` never proves exact parse or semantic cache validity. Cross-run canonical declaration/type identity remains governed by the parent frontier's semantic identity contract.

## LSP lifecycle, queries, and publication

LSP notifications are ingested by one project coordinator (actor or equivalent lock-protected owner). Each `didOpen`, valid `didChange`, `didClose`, watched-file event, workspace/configuration change, or relevant captured-environment change immediately advances `desiredGeneration` and freezes the new overlay/configuration view. Snapshot closure building runs off the notification/cancellation ingestion path, so a slow `require` or macro closure cannot prevent a later edit from superseding it. Coordinator state distinguishes `Building(generation, admissionToken, capturedView)` from `Ready(snapshot)`; workers receive immutable captured views and cannot mutate coordinator state. A completed builder installs as `Ready` only if its generation and admission token still match current desired state and its captured-input validation passes. A superseded builder may finish an already-bound historical request, but cannot overwrite current `Ready` or be admitted as current. Disk/environment access occurs in the builder, never in semantic query workers. A disk change under an open unsaved buffer leaves that URI's overlay authoritative; a changed closed dependency or search directory advances desired state when observed and invalidates open consumers. “Current” means current for captured inputs and processed notifications; the design does not promise knowledge of external filesystem changes before their watcher event is delivered.

```text
QueryResult<T> {
  requestId: RequestId
  snapshotId: SnapshotId                # internal only
  projectGeneration: ProjectGeneration  # internal only
  inputSignature: SnapshotInputSignature # internal only
  requestedUnitRevision: SourceRevisionId
  effectScope: SharedCaptured | RequestLocal(RequestId, EffectPolicyId)
  value: T?
  status: Complete | Partial | Failed | Cancelled
  unknowns: [UnknownFact]
}
```

The snapshot ID/generation, input signature, and request ID are internal correlation data, not invented LSP response fields. Ordinary Hover has no version field. `publishDiagnostics.version` is optional and is used only when negotiated. Query handling is:

1. Process inbound state notifications in stream order. Advance desired generation immediately, then construct the immutable snapshot asynchronously. A desynchronized buffer contributes an explicit unknown; ignore further ranged changes against its old text and do not answer it as current until a full-content replacement or close/reopen restores synchronization.
2. At request dispatch, bind to the then-current desired generation and captured input view. If its `Ready` snapshot is not available, wait within the request budget or use supported cancellation/partial behavior; never silently use the last-ready older snapshot as if current. Once bound to a ready snapshot, retain its ID, input signature, and read lease. If a cached result has `effectScope = RequestLocal(ownerRequestId, policyId)` for another request, reuse only effect-independent captured source/parse inputs, then rebuild/re-execute the effect-dependent closure under this request's ID and policy or return partial if disallowed; a globally ready pointer does not override this check. An uncanceled request already bound to an older snapshot may finish against it; protocol permits results tied to the earlier state. A request dispatched after a change has been processed must use the new generation including transitive dependencies.
3. Before any push diagnostic publication, check at the serialized publication point that `result.projectGeneration == desiredGeneration` and that the captured snapshot ID/admission token matches the current `Ready` snapshot for that document and dependency closure. Advancing desired generation suppresses pushes from the former ready snapshot immediately, even while the new generation is still building. Publish diagnostics, including an empty set to clear old diagnostics, only from the matching current result. Drain/process earlier received notifications before the check so publication cannot race ahead of an already-received change.
4. Cancellation stops work at a safe check point and still produces the required JSON-RPC response (for example, `RequestCancelled`). It releases its snapshot lease only after workers can no longer access it. Do not treat cancellation as a publication-only flag.
5. Partial LSP results are allowed when their unknown regions/dependencies are explicit internally. Use only protocol-supported fields or a negotiated extension to communicate partiality; never forge “complete” status or a version field.

See the official [LSP 3.18 specification](https://github.com/microsoft/language-server-protocol/blob/gh-pages/_specifications/lsp/3.18/specification.md), [Hover](https://github.com/microsoft/language-server-protocol/blob/gh-pages/_specifications/lsp/3.18/language/hover.md), and [publishDiagnostics](https://github.com/microsoft/language-server-protocol/blob/gh-pages/_specifications/lsp/3.18/language/publishDiagnostics.md). This SDD's stricter current-snapshot push-publication policy is a v2 product contract, not a claim that the protocol forbids all older-state responses.

### Snapshot ownership and bounded retention

Snapshots, source bytes, CST/AST arenas, dependency manifests, and generated-origin maps are immutable after publication. A `SnapshotLease` holds their lifetime for each active request. A single coordinator owns publication state, lease accounting, and cache admission; workers only read immutable data and send results to the coordinator. A lock/actor or equivalent protects mutable coordinator state. Atomic reference counting alone is not a data-race guarantee for mutable objects.

Evict only unleased snapshots and cache entries. Bound retained snapshot count/bytes and active work through backpressure: evict unleased state, stop speculative/background work, then queue or cancel eligible requests with protocol-compliant responses. Never free an arena still reachable by a worker, and never retain old snapshots without a configured bound. Cancellation does not reclaim memory until the worker observes it and releases its lease. Limits and eviction order require measurement before they are fixed.

## Execution examples

**Imported edit:** `main.cr` requires `lib.cr`; a query captures snapshot `S0={main@r1, lib@r4, resolver/config@c}`. An edit to `lib` creates `lib@r5`; the coordinator captures `S1` and invalidates transitive dependents, even though `main` remains at `r1`. A query dispatched after `S1` exists resolves `main` only with summaries from `S1`. An in-flight request against `S0` may answer against `S0`, but its push diagnostics cannot publish after `S1` becomes current. Invalid `lib@r6` may produce partial `main` facts; repaired `lib@r7` creates a new complete candidate snapshot.

**Require resolution changes:** an unresolved `require "x"` records absent candidates in all ordered search roots. If a matching file appears or a higher-priority shadow is added, the resolution signature changes and the consumer is invalidated. The cached parse of an unchanged consumer may still be reused if its exact parse key matches; its semantic project result may not.

**Out-of-order builders and workers:** request A binds to `S_A`; an edit advances desired generation and starts builder B for `S_B`; another input advances it again and starts C for `S_C`. If C becomes ready first, later completion of B cannot install over it. A request dispatched after the second edit waits for `S_C` or returns supported partial/cancellation behavior; it cannot masquerade `S_A` or `S_B` as current. A previously bound uncanceled request may still finish against its captured snapshot. If A is canceled, return a cancellation response and hold its lease until the worker exits. No completion order can overwrite the coordinator's current snapshot.

**Request-local macro effects:** hover A runs a trusted macro that reads changing external state without a file/configuration notification and receives `RequestLocal(A, policy)`. Hover B at the same project generation may reuse safe captured source/parse inputs, but cannot reuse A's effect-dependent semantic facts; it must execute under `RequestLocal(B, policy)` or return partial if policy disallows the effect. A's already-bound response remains associated with A.

## Falsifier and test matrix

Before running the differential, enumerate and pin the exact upstream corpus and feature gates being covered. Results support only those listed cases; they do not prove full Crystal language or standard-library compatibility.

| Test | Required signal |
|---|---|
| Pinned Crystal 1.21.1 parser/lexer differential over an explicitly enumerated upstream corpus and feature gates, extensions off | Same accepted/rejected programs, diagnostic class/location, and source-observable parse behavior for covered cases; internal AST shape may differ. Passing establishes evidence only for the enumerated corpus/gates, not proof of the full language or stdlib. Re-pin refreshes this differential. |
| Lossless source round-trip with comments, whitespace, heredoc, interpolation, macro text, CRLF, and recovered syntax | CST/token trivia and skipped-token spans reconstruct original bytes exactly; zero-width missing nodes add no bytes; semantic AST source origins point into the owning revision. |
| UTF-8 text with astral and combining characters before a diagnostic; negotiated UTF-16/UTF-8/UTF-32 positions; CRLF edits | LSP-to-byte and byte-to-LSP spans round-trip at valid scalar boundaries; columns do not drift. |
| LSP position character beyond the line length | Conversion clamps to that line's end; a nonexistent line or an unrepresentable scalar-middle position follows the explicit invalid-range path. |
| LF, CRLF, bare CR, empty input, and trailing line ending | LSP line starts follow the protocol independently of parser acceptance; byte spans and EOF map to the correct line/character. |
| Stale, duplicate, consecutive, and skipped-but-increasing `didChange` versions | Stale/duplicate notifications are not applied; increasing nonconsecutive versions apply their ordered changes to the current known revision. |
| One `didChange` with several ordered ranges, then full-content replacement | Each range applies to the intermediate text specified by protocol; final digest and line index equal a cold rebuild. If a later range is invalid, none of that notification is committed and the buffer becomes desynchronized. |
| Further ranged changes and queries while a buffer is desynchronized | Ranged changes are not applied to the stale base; queries cannot claim current complete facts; a full-content replacement or close/reopen restores service. |
| Close/reopen same URI with reused client version; edit file while preserving mtime | New open epoch/digest prevents stale parse/query cache acceptance; open buffer wins before close, disk wins after close. |
| Close/reopen same URI with identical bytes and a matching `ParseKey` | New revision/arena ownership is preserved; cached source-owned CST/AST handles are rebuilt or completely rebound, never treated as belonging to the new epoch by key equality alone. |
| Disk file changes under an open unsaved buffer; a separate closed dependency changes | The overlay remains authoritative for the open URI while the closed dependency change invalidates affected open consumers. |
| Two arenas contain slot `n`; replace an earlier file and change its node count | A foreign/replaced `NodeRef` cannot be dereferenced through the new current arena; a ref remains valid in its original leased snapshot. Later file/generated nodes cannot silently resolve at shifted offsets. |
| Malformed syntax before a valid declaration; malformed nested delimiters/high nesting | LSP retains only covered-region syntax facts, emits partial diagnostics, and parser loops terminate within work/depth budgets. CLI does not compile recovered syntax as complete. |
| Invalid input followed by repair | Repaired source gets a new revision and complete parse; no poison diagnostics/types survive from the prior revision. |
| Unchanged `main.cr`, changed imported `lib.cr` declaration/layout | New dependent hover/diagnostics use the new project snapshot despite unchanged `main` version; cold analysis and warm invalidation agree on normalized facts. |
| Warm edit to one captured file with no dependency notification | The change journal reuses unchanged per-file owners; bytes read and parsed identify any unchanged-file reread. Rereading the entire unchanged closure only to compose a signature falsifies the no-unnecessary-reread optimization. |
| Missing require appears; later higher-priority shadow changes winner | Negative edge or winner signature invalidates every affected dependent and refreshes its query. |
| New overload/declaration appears in an already-visible unit without editing the previous callee | Candidate-set or scope-epoch dependency invalidates and re-resolves affected calls. |
| Macro reads source/env/file or runs a command; change observed and unobserved inputs | Captured inputs change expansion key; untracked effects are not cross-snapshot cache hits and cannot produce falsely complete results under an undeclared editor policy. |
| CLI macro performs a compatible external effect with a complete source closure | Preserve macro semantics and report complete closure independently; classify reproducibility/cache admission separately as non-reproducible or unknown/request-local, never as falsely partial or cacheable. |
| Two hovers A/B at one project generation invoke a trusted macro that reads changed external state without a file/config event | B may reuse safe source/parse facts but cannot receive A's `RequestLocal(A, policy)` semantic result; B reexecutes under its own request ID/policy or is partial if disallowed. |
| Generated/nested syntax has exact or coarse source mapping | Generated bytes belong to their own revision; exact authored positions are returned only for mapped segments, otherwise answers use the declared call-site/definition-site origin. |
| Concurrent A/B/C requests with dependency edits and varied completion order | Replies remain bound to captured snapshots; current push diagnostics never publish from a superseded dependency closure; canceled requests still receive responses and leases drain. |
| Delay builder S1 while S0 is last ready; ingest S2 and let S2 install before S1 completes | Ingesting S2 immediately suppresses S0 pushes. S1 cannot replace S2. A query dispatched after S2 input processing waits for S2 or returns an explicitly supported partial/cancellation result, never S0/S1 as current. |
| Parallel parse/resolution jobs with reversed scheduling across ordered requires | Scheduling changes do not reorder Crystal source inclusion/main-code effects; ordered semantic facts match the pinned source order. |

Run parser unit/fuzz checks for token progress, maximum nesting, deterministic recovery, spans, and owner validation. Run LSP end-to-end tests through `didOpen → query → didChange → dependent query → invalid syntax → repair → didClose`, plus the require appearance/shadow sequence. Add a schedule-controlled A/B/C test that forces out-of-order completion and delays cancellation observation. Test full reparse before any incremental parser implementation; when reuse is added, compare it against full reparse for every test input and randomized edit sequence.

## Metrics and falsifiers for claimed benefits

Collect parse bytes/tokens/nodes and time, query edit-to-diagnostics/hover latency distributions, cold versus warm latency, dependency fanout and invalidation counts, cache hit/miss reason, snapshot bytes/count and lease lifetime, canceled/obsolete work, partial-result causes, and capture retries. Declare host, corpus/project size, extension mode, and cold/warm protocol in every measurement. Set no latency target until a baseline is recorded. Report incomplete LSP queries separately from complete results; partial is not automatically failure and must not be averaged as if complete.

The core claim that immutable capture can remain fast is falsified if directory/environment validation or conservative dependent invalidation dominates useful edit latency at representative projects. The core ownership claim is falsified by any foreign/stale handle resolving to a valid wrong node through another arena. The freshness claim is falsified if a query dispatched after a change was processed captures the old dependency snapshot, or if a push diagnostic publishes from a superseded snapshot. An uncanceled request dispatched before the edit may still answer against its captured old snapshot. Incremental parsing is falsified by any difference from full reparse in accepted syntax, source mapping, diagnostics, or normalized downstream facts. No frontend benchmark establishes generated runtime speed or hybrid-memory safety.

## Open contracts and entry gate

Genuine open contracts before implementation are: the exact platform/target and artifact metadata for executable comparison; which LSP position encodings beyond required UTF-16 to support; the editor macro trust/effect policy and capturable external operations; resolver canonicalization/symlink and workspace search-root rules; and retained-snapshot/backpressure limits chosen from measurements. The language/stdlib compatibility baseline itself is fixed above, not an open product choice.

For each future parser or project-behavior slice, finish the direct pinned-source review for its affected parser, lexer, token, position, require-resolution, and semantic boundaries; define slice-specific falsifiers and file ownership; and decide how tests select the host Crystal 1.21.1 artifact. Execute only the tests for boundaries as they are implemented. Before enabling incremental reuse or making performance claims, the full-file parse path must pass its correctness suite and establish a cold parse/recompute baseline. Then implementation planning may choose concrete file ownership and rollback. No full Crystal parser, incremental reuse, project cache, macro execution, or LSP freshness capability is sealed by this draft; the parser/index packets above admit only their enumerated bounded scopes.
