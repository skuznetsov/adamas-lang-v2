# Project Nominal Inventory and Cross-Unit Query

**Status: PROPOSED.** This design follows the bounded Compile Session committed
at `34a21d51f003cc458fc0df44be34fdb6c62a11db`. It does not change that
session's capture, resolver, or readiness contract, and it does not promote
`ReadyForSemanticPhase` to semantic or Crystal-compatibility readiness.

## Goal and boundary

Build an immutable project-scoped inventory of explicit nominal declarations
from a structurally validated `ParsedSourceSnapshot`, then answer one exact
qualified nominal-path query across its captured units. The first useful
behavior is a cross-unit lookup that respects declaration order around local
`require` statements.

The inventory is limited to module, class, struct, and enum declarations in
the current parser profile and the session's admitted local-require graph. It
does not resolve ordinary type contexts, macros, inherited or prelude types,
external or standard-library declarations, methods, constants, aliases, or
dynamic registration. `TypeContext` remains `Unknown`. A negative path result
is named `AbsentWithinCapturedProjectInventory`; it never claims global
absence.

## Existing seams and ordering evidence

`NominalIndexBuilder.build(ParseResult)` indexes one tree and one arena.
`NominalCapturedUnitInventoryCollector` keeps declaration facts and require
references in separate arrays, so it cannot express interleaving yet. The
registration reducer already owns kind/generic conflict checks and
uncertainty footprints. `NodeRef` includes its `ArenaId`; equal local indices
from separate trees do not collide. The invalid shortcut is to concatenate
trees or retain one inventory owner for facts from multiple revisions: every
`SyntaxTree` belongs to one revision, arena, root, and node table.

The source order matches pinned Crystal behavior: `Program#run_requires`
deduplicates filenames before visiting, `SemanticVisitor#require_file`
accepts the child immediately into the active visitor, and
`TopLevelVisitor.visit(Expressions)` visits children in source order. Thus
root declarations before a require register first, the first-seen child's
declarations register inline, then the root continues. A repeated require
marker remains in the captured edge list, but its target contributes once.

## Public API and identity

The proposed API is:

```crystal
ProjectNominalIndexBuilder.build(
  parsed : ParsedSourceSnapshot,
  budget : ProjectNominalIndexBudget
) : ProjectNominalIndexBuildResult

ProjectNominalIndexSnapshot#query_nominal_path(
  qualified_ref,
  project_namespace,
  mode : ProjectNominalLookupMode
) : ProjectNominalPathResult
```

Build results are `Indexed(snapshot)`, `Unavailable(reason)`, or
`Rejected(diagnostics)`. Unavailable reasons cover non-ready input,
unsupported profiles, and budget exhaustion. Rejected inputs are malformed or
contradictory public snapshots, or definite registration conflicts. No failed
build publishes a partial index.

Public declaration and path references are qualified by the exact unit key,
revision, arena, and local `NodeRef`. Project namespace handles and result
slots are bound to one fresh snapshot identity. Queries reject a foreign
project handle or any mismatched unit/revision/arena/node reference before
lookup. `NominalIndexSnapshot`, the one-unit builder, and their existing
absence behavior remain unchanged.

`NominalPath` queries may return `Found`,
`AbsentWithinCapturedProjectInventory`, `Unknown`, or `InvalidReference`.
`TypeContext` returns `Unknown` without converting an inventory miss into a
type-resolution claim. Existing uncertainty footprints are preserved for
unknown prefixes, unmodeled class shape, visibility, superclass, enum base,
and generic-baseline compatibility.

## Trust boundary and validation

The builder validates a public `ParsedSourceSnapshot`; it does not trust the
readiness enum alone. `SingleUnitParserPort` remains a trusted dependency.
This is structural validation, not cryptographic parser-origin
authentication: a self-consistent fabricated tree supplied through a
compromised trusted port is outside the threat model, so issuer seals are not
proposed.

The snapshot does not retain `SourceProviderContext` or its canonical project
root. The builder can check internal unit/path/key/revision/byte/digest and
edge/parse consistency, but cannot repeat filesystem confinement, symlink,
capture-time, or resolver-context checks. Those remain trusted CompileSession
and provider properties. Do not add context to the capture API merely for this
structural index.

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
targets must be captured members; the graph must be acyclic, root-reachable,
and consistent with first-discovery order. A missing/duplicated/reordered
edge, foreign consumer span, wrong target, cycle, orphan unit, or missing
parse rejects the snapshot.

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
The source-byte limit is aggregate; this proposal adds no per-file limit.
These checks bound project-index work after the CompileSession snapshots
already exist; they do not bound allocations upstream while those snapshots
are created.

## Collection and replay

Refactor the existing `NominalCapturedUnitInventoryCollector` into one
explicit-stack AST walk that emits source-local ordered declaration and
require events while preserving its current declaration array and one-unit
results. The project path supplies node/event/AST-depth limits and checks them
before processing/appending/pushing. Do not add a project-only duplicate tree
walker. The collector returns a typed budget-exceeded result distinct from a
malformed-tree result. Require-graph depth is a separate limit.

Replay uses an explicit DFS stack over each unit's ordered events. On a local
require event, consume its matching captured edge and visit a first-seen child
before resuming the consumer. Repeated edges remain validated but do not emit
the same child's declarations again. Compare the reconstructed edge order
against `ProjectSourceSnapshot.local_requires`.

Reuse one registration transition for both project replay and the legacy
single-unit reducer. Its narrow `feed(fact, revision, arena_id,
has_required_unit)` / `finish` API receives each fact with its actual owning
revision and arena. Preserve the source-local declaration ordinal; assign a
separate project event ordinal across declarations and require markers. A
project owner map uses qualified refs. Do not create a synthetic combined
inventory or duplicate the conflict/Unknown reducer.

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

The strongest implementation risk is preserving the one-unit reducer's exact
Unknown footprints while replaying reopened declarations at interleaved
source positions. The strongest falsifier is a root with `Before`, a child
with `ChildBefore`, a grandchild require, `ChildAfter`, and then root `After`;
the project order must be depth-first and a repeated require must contribute
the child once. Query a clean reopened path across units and separately verify
that unmodeled superclass or generic uncertainty remains `Unknown`.

This proposal leaves CompileSession capture, resolver policy, readiness, and
legacy one-unit query behavior unchanged. The companion plan defines exact
implementation ownership, tests, profile work, and rollback.
