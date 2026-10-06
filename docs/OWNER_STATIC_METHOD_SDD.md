# Owner-qualified static methods in the scalar native slice

**Status: PROPOSED; semantic and native method admission remains guard-only.**
The syntax prerequisite for a relative `Path.member(...)` receiver call is
verified, including five selected AST comparisons. No owner lookup, method
binding, method execution, or bootstrap step has been admitted by that syntax
evidence. The full Crystal 1.21.1 language and standard library remain the
compatibility goal.

## Target and boundary

The candidate vertical is a source-owned, direct public class method with an
explicit `Int32` result, zero parameters, and a body wholly accepted by the
existing scalar lowerer. A top-level expression such as
`Left.answer() + Right.answer()` is the motivating case. The eventual positive
must execute and return `42`; parsing, AST projection, lowering, linking, or
artifact creation alone is not that result.

The first family is deliberately narrow: fresh non-generic class owners, one
eligible direct `def self.<name> : Int32` per owner, no explicit superclass,
no body calls, no overloads, no class-level effects, and only already-supported
scalar body expressions. A method name is source data, not an allowlist. The
name `new` remains guard-only in the candidate. The measured Pin probe below
does select a direct source-local `self.new`; inherited and generated
constructor behavior, and candidate modeling of that special path, remain open.
No global-function fallback is permitted for an owner-qualified miss.

Before any future partition removes nominal declarations from executable
roots, it must validate every `ClassDef` and every class-body member. The
current `ScalarProgramLowerer` only extracts top-level `FunctionDef` nodes;
classes remain in the main roots and fail closed today
([`scalar_function_lowering.cr`](../src/adamas_v2/native/scalar_function_lowering.cr#L49-L68)).
Thus class-body erasure is a prospective hazard of this feature, not a current
bug. An unclassified assignment, expression, macro/include/require, extra
method, wrapper, or other effect rejects the entire unit before partition.

## Current authority and semantic context

The nominal snapshot is a captured-tree index, not an ambient compiler
namespace. `NominalPathAbsentWithinCapturedUnit` is intentionally weaker than
language-level absence; type-context queries return
`OrdinaryTypeLookupNotImplemented`
([`nominal_query.cr`](../src/adamas_v2/semantic/nominal_query.cr#L59-L120)).
The prefix resolver explicitly says a captured miss does not rule out a
builtin, prelude, or another unit
([`nominal_prefix_resolver.cr`](../src/adamas_v2/semantic/nominal_prefix_resolver.cr#L100-L105)).
Registration records `ImplicitSemanticParentLookup` for an explicit
superclass, but does not establish the omitted default parent
([`nominal_registration.cr`](../src/adamas_v2/semantic/nominal_registration.cr#L244-L258)).
No current Adamas native or nominal API proves that a source `ClassDef` name
is a fresh class identity rather than a builtin-kind collision, prelude
reopening, or declaration from another loaded unit.

For this one-segment root-owner slice, pinned `PathLookup` checks the
same-source `FileModule` first, then performs direct `Program` lookup and
recursively searches the ordered parent layers
([`path_lookup.cr`](https://github.com/crystal-lang/crystal/blob/73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/src/compiler/crystal/semantic/path_lookup.cr#L98-L141)).
`Program.types` is the direct registration map, not the complete root lookup;
it contains classes, modules, aliases, constants, and other registered
entries. A future certificate for this slice therefore needs exhaustive root
registration, the reachable lookup parent layers, and the filename-private
layer. It need not enumerate unrelated nested namespaces; generic namespace
coverage remains a later obligation. The sizes and contents of these layers
have not been measured.

Admission therefore requires a compiler-issued semantic-context certificate
bound to the exact source revision/tree and compilation configuration. It
must establish the owner path and kind, relevant loaded-unit declarations and
reopenings, builtin/prelude identity, the default-parent rule, and any
class-method lookup-affecting hooks or effects, including finished macros.
Pinned `TopLevelVisitor` expands registered finished macros, and semantic
analysis applies finished nodes
([`top_level_visitor.cr`](https://github.com/crystal-lang/crystal/blob/73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/src/compiler/crystal/semantic/top_level_visitor.cr#L1361-L1368),
[`semantic.cr`](https://github.com/crystal-lang/crystal/blob/73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/src/compiler/crystal/semantic/semantic.cr#L21-L50)).
An inherited-only hook inventory could therefore miss a source-dependent
global macro effect. The applicable finished-hook/effect inventory and the
root/private lookup layer are required certificate inputs, but their actual
counts and coverage remain unmeasured. A nominal slot or syntax receiver is
necessary evidence, never that certificate. The certificate is a separate
authority input to resolution and expires when its source graph, compiler pin,
target/configuration, or relevant semantic inventory changes. If it cannot
establish a fresh compatible owner, the result remains `Unknown`/`Unsupported`.

This does not require enumerating every ancestor method before a positive
exact local hit. In pinned Crystal 1.21.1, `lookup_matches` first searches the
owner and returns when that result covers all; exact signature matching sets
that coverage before ancestor lookup
([`method_lookup.cr`](https://github.com/crystal-lang/crystal/blob/73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/src/compiler/crystal/semantic/method_lookup.cr#L71-L75),
[`lookup_matches_without_parents`](https://github.com/crystal-lang/crystal/blob/73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/src/compiler/crystal/semantic/method_lookup.cr#L110-L160)).
That supports a proposed positive rule only after the owner context and exact
direct local signature are authenticated. It does not justify an absent,
inherited, mismatched, or ambiguous result. Every miss stays `Unknown` unless
a complete applicable lookup closure is later implemented.

Crystal gives classes a default `Reference` parent and initializes builtin
type identities in `Program#initialize`
([`program.cr`](https://github.com/crystal-lang/crystal/blob/73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/src/compiler/crystal/program.cr#L160-L234)).
The local positive may avoid searching inherited methods because of the exact
match rule, but it still needs enough semantic context to identify the owner
and know that the source declaration is the applicable local method. Do not
substitute a short-name blacklist for that proof.

Pinned Crystal's metaclass method registration distinguishes explicit `self`
receivers. The `method_added` hook branch shown there is guarded by
`is_instance_method`, so it does not run for this direct class-method form
([`top_level_visitor.cr`](https://github.com/crystal-lang/crystal/blob/73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/src/compiler/crystal/semantic/top_level_visitor.cr#L450-L517)).
That is a bounded source fact, not proof that all compile-time effects are
absent. Full class-body validation and explicit treatment of macros,
annotations, includes, and other declaration effects remain required.

## Measured Pin semantic observations

A bounded pinned Crystal 1.21.1 semantic driver completed once with child exit
0 and stable inputs. It used label `owner-static-semantic-20261006-01`; the
record preserves the exact wrapper and child argv, including the run-local
driver and fixture paths. The frozen driver is
`.cache/oracle/vertical-v1-20261005-01/owner-static-method-v1/semantic-owner-identity-v1/semantic_owner_identity_probe.cr`
(SHA-256 `650354fc704213b1dd8d25ff595884a08ea929475e005cd9797831a2624c047e`);
its five-row fixture is
`.cache/oracle/vertical-v1-20261005-01/owner-static-method-v1/semantic-owner-identity-v1/semantic-owner-identity-cases.json`
(SHA-256 `bc85538be19d1e7e80cf92326e14afee682d6e8acee2dfed52603a52527baa16`,
437 aggregate source bytes). The pinned compiler source commit is
`73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef`, binary SHA-256
`a8dcc320d058107ee84f8504ce42d87d929e2a31ec7f7e41a08992079aaf4fe6`; the
full extracted Pin source fingerprint is
`d95e6e459d8d93fa75db3909abf8971c93ed6357a08dbc16a614ff919e9bac28`, and the
capture runner SHA-256 is
`58358d728c1f1330d72b0e3b39f097e4fa5ce9e795d523d7acb7823a3c28d806`.
The raw record is
`.cache/oracle/vertical-v1-20261005-01/owner-static-method-v1/semantic-probe-v1/runs/owner-static-semantic-20261006-01/record.json`
(SHA-256 `68dea267f4843ed4325c634d7f00202f198fd194a6fac5cfc7ac4ba88f9d08ed`);
its stdout is SHA-256
`165e6703ce0c83b17148671dc58cc869c991a2ef853d7986ac986e820ce62163`.
The record defers strict semantic-result validation; these are bounded Pin
observations, not candidate semantic or native evidence.
That immutable record remains `completed_transport_only`. A separate consumer
validation was subsequently run with
`.cache/oracle/vertical-v1-20261005-01/owner-static-method-v1/semantic-probe-v1/validate_semantic_owner_identity_capture.py`
(SHA-256 `f07edd72052ad408d46de491351bbacd3691919a3f29a0bc8f8630309f8cb90d`):
it passed the five-row binding and payload checks (three semantic successes,
two typed errors), and rejected 21 integrated mutation cases. This validates
static Pin metadata and within-`Program` identity agreement only. The output
does not encode arbitrary instance-to-metaclass origin, and it adds no
candidate semantic or native-method admission.

| Case | Source SHA-256 | Observed Pin result | Decision-relevant observation |
|---|---|---|---|
| `fresh-local-class-static-answer` | `5c1a79bb091daa5f522973546187e32fd869dadd1effbf23f5c4e93e0c394b65` | Semantic success | `OracleFreshOwner` is absent from the selected preparse snapshot. The emitted source-owned selected target has receiver, owner, and original-owner metaclass IDs agreeing within the same `Program`; the call result is `Int32`. |
| `ambient-string-reopening-local-name` | `0f989270461e3681818f248c6a6d62bd29928c7b5aa6468c8c675fa1866962df` | Semantic success | Source-local `String` keeps the same builtin type identity before and after semantic analysis; its direct `name` call selects one target. This is a reopening observation, not a fresh-owner proof. |
| `struct-kind-conflict-int32` | `d9f6a31acf009df9b2e6cf1b9226d7eb9bfeefdd0ce2b59a937dcf9d384faa7b` | Type error | `Int32 is not a class, it's a struct` at line 1, column 7. |
| `explicit-owner-no-global-def-fallback` | `ab0833ff8bcd1501c0ea6b3f731efc3ad1699ce06f4e9be904a15f045e5095c0` | Type error | Missing `oracle_global_only` on `OracleNoFallback.class` errors at line 8, column 18; no global-function fallback occurs. |
| `explicit-local-new-special-dispatch` | `31bef4ec78f9394fe0cd09f995340d2f7f1138fbcb9ddd6b579a8721d023fd44` | Semantic success | A direct source-local `self.new` selects one local target. This does not measure inherited or generated constructor paths. |

The empty-source `default-prelude-empty-source` baseline succeeded and had no
query calls. Its preparse and post-semantic snapshots report the same identities
for seven selected names: `Object`, `String`, `Int32`, `Class`, `Enumerable`,
`Array`, and `Struct`, with their observed class/struct/module/metaclass kinds.
This is a seven-name sample, not an exhaustive ambient declaration or hook
inventory. The `String` reopening and `Int32` kind-conflict observations show
why candidate admission needs full-path, kind-aware registration rather than a
short-name freshness heuristic.

The probe does not emit the owner-instance-to-metaclass edge or a full owner
type path. Its selected-target ID agreement therefore cannot certify that
general owner relation. The `.cache` inputs and outputs are ignored artifacts;
if they are unavailable, refresh them through the same bounded profile before
relying on the probe. These recorded observations apply only while the captured
Pin/compiler, extracted source, runner, fixture, and target/configuration
identities remain unchanged.

The candidate still lacks a reusable semantic-context certificate. A future
profile can be generated once from an authenticated default-prelude baseline
instead of delegating each compilation to Pin, but it must carry a complete
ambient declaration/kind census, relevant parent and metaclass relations, and
the applicable compile-time hook inventory. Candidate registration must seed
from that profile and reconcile the complete current source-unit census before
calling an owner fresh. The certificate must bind compiler/build, target and
options, prelude/source closure, profile schema, and canonical inventory
digest. Any mismatch or incomplete hook/owner data remains `Unknown`; the
seven selected names above cannot stand in for that certificate. This profile
would describe one default environment, not replace full Crystal/stdlib
compatibility.

## Typed authority and modular responsibilities

Keep the existing top-level function lane intact. `FunctionRef` is owned by
one function table, and `ScalarProgram` validates it against top-level
`FunctionDef` records
([`scalar_ir.cr`](../src/adamas_v2/native/scalar_ir.cr#L33-L94),
[`scalar_program.cr`](../src/adamas_v2/native/scalar_program.cr#L103-L187)).
A method is not a fabricated `FunctionDef`, and a method ref must never
resolve through that table.

The eventual representation needs a typed target sum such as
`TopLevelFunctionTarget(FunctionRef) | NominalStaticMethodTarget(MethodRef)`.
The nominal method ref is bound to its own program owner/table and to the
validated nominal owner, method declaration, signature, and body in the same
revision and arena. Program validation checks those references before any
backend use. Calls preserve which lane they target; names and integer slots
alone carry no authority.

Keep the responsibilities separate:

- A semantic-context/inventory boundary certifies owner identity, kind,
  declaration freshness, default ancestry facts, and relevant effects.
- A source validator binds each eligible direct method record to exact tree
  refs, spans, owner-child relation, signature, and body.
- An owner-qualified resolver handles only the explicit relative owner call;
  it never consults the top-level function resolver as fallback.
- The typed program validates both target arms and all declarations before
  partitioning roots. Every class-body member is accounted for first.
- A deterministic emission plan assigns globally unique transport slots over
  both target tables. Current LLVM names use table-local function slots
  (`@adamas_fn#{slot}`), so two valid tables can each have slot zero and
  collide if emitted directly
  ([`llvm_scalar_backend.cr`](../src/adamas_v2/native/llvm_scalar_backend.cr#L224-L240),
  [`FunctionCall` emission](../src/adamas_v2/native/llvm_scalar_backend.cr#L384-L410)).
  Transport slots are backend names only, not semantic refs.

The existing `ScalarLowerer` may be reused for the method body's supported
Int32 expression subset after source and owner validation. Calls inside method
bodies, implicit receiver lookup, object construction, instance layout, and
runtime dispatch remain unsupported in this proposal. `NativeSliceCompiler`
already parses/lowers before creating its staging directory, so failures must
remain typed diagnostics with no published output
([`native_slice.cr`](../src/adamas_v2/native/native_slice.cr#L48-L75)).

## Guard-only cases and executable discriminators

The Pin observations above do not measure candidate outcomes or native method
admission. The following remain proposed candidate discriminators:

| Probe | Required boundary |
|---|---|
| Fresh non-generic `Left` and `Right`, each with one direct public zero-arg `Int32` method | Exact owner-local method records; later positive executes to `42`. |
| `String`, `Int32`, `Object`, or `Reference` as candidate owners; source reopening or a third loaded declaration of the same owner | The semantic context must distinguish builtin/prelude identity and reopening from a fresh owner; otherwise `Unknown`/`Unsupported`. In particular, try `class String; def self.answer : Int32; 19; end; end; String.answer()` so an eligible result/body cannot hide missing owner authority behind an unsupported return type. This is unmeasured. |
| Missing owner, missing method, wrong owner, or wrong arity | No global-name fallback and no invented language-level absence; remain `Unknown`/`Unsupported` absent complete lookup. |
| Direct source-local `self.new` and inherited/generated `new` candidates | Pin selected one direct source-local `self.new` target in the measured row above. Candidate support and inherited/generated constructor behavior remain guard-only until that special path is modeled; ordinary-name exact-hit reasoning cannot silently cover it. |
| A top-level function and a nominal method both assigned local slot zero | Typed refs resolve to their own tables and the emission plan gives distinct LLVM symbols; no cross-lane alias. |
| Class-body assignment, call, macro/include, extra method, or unknown wrapper followed by a top-level scalar expression | Whole-unit validation rejects before declaration filtering; no class-body effect disappears. |
| Rename both owners/methods and add a third owner in a permutation | Resolution follows source owner/method identities and deterministic source order, not spellings or fixed counts. |
| Same method name/signature on an ancestor with a direct exact local declaration | The local exact method is selected under the pinned exact-cover rule; removing or changing the local declaration must not produce a false positive. |

The strongest early falsifier is a source-authentic `class String` or
`class Int32` owner that the candidate mistakes for a fresh class. Another is
a discarded class-level assignment or call becoming invisible after
partition. Either invalidates the semantic authority path before backend
testing. A mixed slot-zero program attacks the separate IR/backend identity
boundary.

## Stop rules and scope

Until the semantic-context certificate, source-bound method record, both typed
target lanes, pre-partition class-body validation, and global emission-slot
plan are independently validated, owner calls stay `Unknown`/`Unsupported`.
The measured Pin rows characterize only their listed cases; they neither
implement candidate registration nor establish native method execution. No
runtime value `42`, candidate semantic resolution, or native method execution
is currently established. Candidate result validation and runtime admission
remain separate gates.

This proposal does not implement general Crystal lookup, overloads,
inheritance misses, generics, macros, reflection, implicit calls, constructors,
object layout, or the standard library. It does not advance the same-source
`S0 → S1 → S2 → S3` bootstrap ladder. Full Crystal 1.21.1 compatibility
remains open. A later implementation SDD/plan must be grounded in the Pin
semantic measurements, explicit falsifiers, and a reviewed rollback boundary.
