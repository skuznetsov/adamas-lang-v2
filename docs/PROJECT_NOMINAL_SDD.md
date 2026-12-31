# Project Nominal Inventory and Cross-Unit Query

**Status: VERIFIED only within the bounded project-index contract and records in [the evidence packet](../.landmark/evidence/project-nominal-index.json).** The implementation builds on the bounded Compile Session committed at `34a21d51f003cc458fc0df44be34fdb6c62a11db`. Slice A separately admits the authenticated once-only back-edge shape for its measured local-require graph and nominal replay; its final focused (47 examples), dynamic full (78 specs / 1,207 examples), and exact four-path format gates passed at the recorded dirty source bindings in the [require-once packet](../.landmark/evidence/project-require-once-compatibility.json). `ReadyForSemanticPhase` remains neither semantic nor Crystal-compatibility readiness; no native runtime or multi-unit execution is established.

## Goal and boundary

The immutable `ProjectNominalIndex` inventories explicit nominal declarations
from a structurally validated `ParsedSourceSnapshot` and answers one exact
qualified nominal-path query across captured units. Its cross-unit replay
respects declaration order around admitted local `require` statements.

The inventory is limited to module, class, struct, and enum declarations in
the current parser profile and the session's admitted local-require graph. It
does not resolve ordinary type contexts, macros, inherited or prelude types,
external or standard-library declarations, methods, constants, aliases, or
dynamic registration. `TypeContext` remains `Unknown`. A negative path result
is named `AbsentWithinCapturedProjectInventory`; it never claims global
absence.

## Adamas module registration

[G6b](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#g6b-exported-generic-value-structs)
adds a separate registration rule for validated multi-file `.adm` imports.
The reducer selects the declaring unit's slots and uncertainty records for
each event and assigns project-wide slot IDs. A base type that the index
cannot interpret for an enum in one file leaves a same-spelled struct
in another file unaffected, in either import order. The index combines
uncertainty records in event order after registration. Two files can each own `Box(T)`, or use
different binder names. Same-file conflicts still report both source
owners. The Crystal `require` path keeps one shared registration table.

Declaration and namespace handles retain each owner. When different
roots share a spelling, the unqualified project view omits that key and
a path query reports `Unknown`. A third owner cannot restore the key.
A unique inventory entry alone grants no access. The Adamas module
resolver checks direct imports, exports and caller visibility. Re-run
the [joint checks](ADAMAS_LANGUAGE_EVOLUTION_IMPLEMENTATION_PLAN.md#g6b-verification)
after changing the profile gate, event reducer or lookup projection.

## Existing seams and ordering evidence

The preserved `NominalIndexBuilder.build(ParseResult)` still indexes one tree
and one arena. The project index extends the shared collector and registration
transition to emit and replay source-ordered declaration/require events while
retaining that legacy API and its outputs. `NodeRef` includes its `ArenaId`;
equal local indices from separate trees do not collide. Concatenating trees or
retaining one inventory owner for facts from multiple revisions would lose
source ownership: every `SyntaxTree` belongs to one revision, arena, root, and
node table.

The source order matches pinned Crystal behavior: `Program#run_requires`
deduplicates filenames before visiting, `SemanticVisitor#require_file`
accepts the child immediately into the active visitor, and
`TopLevelVisitor.visit(Expressions)` visits children in source order. Thus
root declarations before a require register first, the first-seen child's
declarations register inline, then the root continues. A repeated require
marker remains in the captured edge list, but its target contributes once.

## Public API and identity

The implemented API is:

```crystal
ProjectNominalIndexBuilder.build(
  parsed : ParsedSourceSnapshot,
  budget : ProjectNominalIndexBudget
) : ProjectNominalIndexBuildResult

ProjectNominalIndexSnapshot#query_nominal_path(
  qualified_ref : ProjectNominalNodeRef,
  project_namespace : ProjectNominalNamespaceRef,
  mode : ProjectNominalLookupMode
) : ProjectNominalPathResult
```

Build results are `Indexed(snapshot)`, `Unavailable(reason)`, or
`Rejected(diagnostics)`. Unavailable reasons cover non-ready input,
unsupported profiles, and budget exhaustion. Rejected inputs are malformed or
contradictory public snapshots, or definite registration conflicts. No failed
build publishes a partial index.

Public declaration and path references use `ProjectNominalNodeRef`, qualified
by the exact unit key, revision, arena, and local `NodeRef`. Project namespace
handles and result slots are bound to one fresh snapshot identity. Queries
reject a foreign project handle or any mismatched unit/revision/arena/node
reference before lookup. `ProjectNominalLookupMode::NominalPath` is the exact
cross-unit query admitted here. `NominalIndexSnapshot`, the one-unit builder,
and their existing absence behavior remain unchanged.

`NominalPath` queries may return `Found`,
`AbsentWithinCapturedProjectInventory`, `Unknown`, or `InvalidReference`.
`TypeContext` returns `Unknown` without converting an inventory miss into a
type-resolution claim. Existing uncertainty footprints are preserved for
unknown prefixes, unmodeled class shape, visibility, superclass, enum base,
and generic-baseline compatibility.

## Trust boundary and validation

The builder validates a public `ParsedSourceSnapshot`; it does not trust the
readiness enum alone. This is structural validation of the supplied value,
not authentication of its issuer. A caller-constructed, structurally
self-consistent snapshot is indexed as the captured bytes it supplies; no
CompileSession issuer identity or seal is required. The index does not prove
that those bytes came from a particular parser invocation or that files at the
recorded paths are still current.

The snapshot does not retain `SourceProviderContext` or its canonical project
root. The builder can check internal unit/path/key/revision/byte/digest and
edge/parse consistency, but cannot prove filesystem confinement, symlink
absence, capture-time currentness, or resolver context. Those are outside this
structural index's contract. Do not add CompileSession identity, provider
context, filesystem recapture, or a seal API merely for this index.

Validation checks the exact supported concrete classes before using
accessors, then checks non-copying counts before defensive-copy getters. The
supported shapes are `ProjectSourceSnapshot`, `ParsedSourceSnapshot`,
`CapturedUnit`, `SourceRevision`, `ParseResult`, and `SyntaxTree`; a subclass
cannot substitute an accessor such as `byte_size` or `node_count`. In
particular, validate the concrete `SourceRevision` before trusting
`byte_size`, then check it against the remaining aggregate source-byte budget
before requesting `.bytes`. `CapturedUnit` derives key, byte count, and digest
from the immutable revision in its supported constructor; those derived
fields are not independently forgeable through that constructor. Test
representable key/revision/map/edge mismatches and exact-class rejection,
without reflection or unsafe mutation hooks.

The validator checks ready/stable local-profile state, no session diagnostics,
matching source/parse key sets, root membership, unique contiguous discovery
ordinals, root capture/parse ownership, key/revision/path identity, byte count
and digest, and exact parse/tree revision ownership. It rediscovers admitted
require markers and matches every edge by consumer key/revision, authored
literal and span. Edge order and ordinals must agree with source traversal;
targets must be captured members; the graph must be root-reachable and
consistent with first-discovery order. A correctly authenticated edge to an
already captured unit may close a cycle; the cycle alone is not a rejection.
A missing/duplicated/reordered edge, foreign consumer revision, wrong target,
orphan unit, or missing parse rejects the snapshot. The public
`LocalRequireEdge` constructor rejects a span paired with a different consumer
revision, so that foreign-span-only combination is not a separately reachable
builder input.

`SyntaxTreeValidator` requires a parentless root, exactly one parent for each
nonroot node, and reachability of every node. Therefore a validated tree of
N nodes has N-1 child references; a node cap bounds traversal of those
references without another edge-count API. The concrete-tree/trusted-parser
model does not attempt to defend against unsafe-memory mutation or arbitrary
hostile object behavior.

The positive `ProjectNominalIndexBudget` has exactly these fields and types:
`max_units : Int32`, `max_nodes : Int64`, `max_require_edges : Int64`,
`max_events : Int64`, `max_unit_depth : Int32`, `max_ast_depth : Int32`, and
`max_total_source_bytes : Int64`. All limits are strictly positive. Check a
remaining budget before incrementing, appending, copying, or pushing work.
`max_ast_depth` is the maximum node-count height of each whole captured syntax
tree: the root has height 1, and every node counts, including method and
control subtrees that emit no nominal events. A tree at the cap is admitted;
one whose height exceeds it returns the typed budget-exhaustion outcome.
`max_unit_depth` is the edge depth of active frames in first-seen depth-first
require replay, with the root at depth 0. A first-seen target is checked at
parent depth plus one before its frame is pushed. A duplicate edge to an
already visited target is still validated but does not push a frame or
contribute a longer DAG-path depth.
The source-byte limit is aggregate; the API adds no per-file limit.
These checks bound project-index work after the CompileSession snapshots
already exist; they do not bound allocations upstream while those snapshots
are created.

## Collection and replay

The shared `NominalCapturedUnitInventoryCollector` uses one explicit-stack
AST walk to emit source-local ordered declaration and require events while
preserving its legacy declaration array and one-unit results. The project path
checks node/event/AST-depth limits before processing, appending, or pushing
work; it does not add a duplicate tree walker. Budget exhaustion is typed
separately from malformed-tree rejection. Require-graph depth is a separate
limit.

Replay uses an explicit DFS stack over each unit's ordered events. On a local
require event, consume its matching captured edge and visit a first-seen child
before resuming the consumer. Repeated edges remain validated but do not emit
the same child's declarations again or push another active frame. Compare the
reconstructed edge order against `ProjectSourceSnapshot.local_requires`.

Reuse one registration transition for both project replay and the legacy
single-unit reducer. Its narrow `feed(fact, revision, arena_id,
has_required_unit)` / `finish` API receives each fact with its actual owning
revision and arena. Preserve each fact's source-local `event_ordinal`; assign a
separate `project_event_ordinal` across declarations and require markers. Keep
an owner stamp for every fact using its original qualified
`ProjectNominalNodeRef`, revision, and arena. The internal owner map keys each
ArenaId-stamped `NodeRef` to its qualified `ProjectNominalNodeRef`; equal local
indices in different arenas remain distinct. Do not create a synthetic
combined inventory or attribute reopened facts to whichever inventory was
processed last. If a kind or generic
conflict rejects registration, its diagnostic identifies both original
qualified declaration locations and preserves each fact's owner stamp. Do not
duplicate the conflict/Unknown reducer.

The legacy wrapper retains its current `has_required_unit` behavior. For a
validated closed project replay, pass `false`: the old flag means the
single-unit inventory may omit a required unit, not merely that a closed
project contains a require. A project miss must not report
`RequiredUnitNotCaptured`; uncertain prefixes remain `Unknown`.

## Admitted and excluded behavior

| Result | Contract |
|---|---|
| Admitted | Complete stable local-profile snapshot; validated units/parses/edges; ordered explicit nominal registration; one exact cross-unit nominal-path query. |
| Unavailable | Non-ready or unsupported session profile, or explicit work-budget exhaustion; no index. |
| Rejected | Contradictory public snapshot ownership/graph, foreign query ref/handle, or definite registration conflict. |
| Unknown | Unsupported prefix/require, unmodeled compatibility footprint, or query context beyond the explicit nominal inventory. |
| Guard-only | No ordinary type resolution, macros, inheritance, prelude/stdlib/global absence, external units, or filesystem recapture. |

## Continuity and rollback

The highest-risk behavior is preserving the one-unit reducer's exact
`Unknown` footprints while replaying reopened declarations at interleaved
source positions. The exercised falsifier places `Before`, `ChildBefore`, a
grandchild require, `ChildAfter`, and root `After` in source order; replay must
be depth-first, and a repeated require contributes its child once. The tests
also query a clean reopened path across units and preserve `Unknown` for
unmodeled superclass and generic uncertainty.

Budget falsifiers place shallow nominal declarations beside a deeper
method/control subtree: whole-tree height exactly at `max_ast_depth` passes,
and height one greater returns budget exhaustion even though the deeper branch
emits no nominal event. For require depth, first visit a shared target through
a shallow edge, then encounter it again below a deeper active branch; the
visited edge is validated without pushing a frame, so the limit measures
first-seen DFS frame depth rather than longest DAG path. Conflict falsifiers
reopen the same qualified name across units with different kinds and with
incompatible generic headers; each rejection must name both qualified source
locations and retain each source's owner stamp.

This implementation leaves CompileSession capture, resolver policy,
readiness, and legacy one-unit query behavior unchanged. The companion plan
records implementation ownership, tests, the measured status-only source
profile, and rollback. Full Crystal/stdlib compatibility, full-source AST
parity, runtime, and bootstrap remain open.
