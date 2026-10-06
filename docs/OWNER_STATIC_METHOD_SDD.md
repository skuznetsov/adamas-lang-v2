# Owner-qualified static methods in the scalar native slice

**Status: VERIFIED within the bounded native slice; bounded nominal-body arithmetic extension VERIFIED.** The implementation
executes source-owned direct static methods for the measured fresh-owner
profile, including `Left.answer() + Right.answer() == 42`, while preserving the
function lane and rejecting the recorded authority attacks. This does not
establish general Crystal method lookup, whole-source compatibility, or any
bootstrap stage. The full Crystal 1.21.1 language and standard library remain
the compatibility goal.

## Target and boundary

The admitted vertical is a source-owned, direct public class method with an
explicit `Int32` result, zero parameters, a fresh non-generic owner, and a body
accepted by both the nominal method-body parser and scalar lowerer. The shared nominal expression path implements measured `+`, `-`, and `*`
precedence, and the focused 146-example arithmetic gate passed. The explicit
55-spec public roster passed 965 examples, and the exact 10-path format check
passed. The selected full-AST checker matched 25 exact Pin trees (210 Pin nodes /
309 candidate references) and retained one tree-free Unsupported row. Root
rechecked the current captured production and gate inputs; the authenticated
preservation receipt passed all six children, all 14 raw-stream hashes, and the
current three helper hashes. The arithmetic extension is VERIFIED within this
measured parser/lowering and preservation scope. The measured positive
`Left.answer() + Right.answer()` executes and returns `42`.

The first family is deliberately narrow: fresh non-generic class owners, one
eligible direct `def self.<name> : Int32` per owner, no explicit superclass,
no body calls, no overloads, no class-level effects, and only already-supported
scalar body expressions. A method name is source data, not an allowlist. The
name `new` remains guard-only in the candidate. The measured Pin probe below
does select a direct source-local `self.new`; inherited and generated
constructor behavior, and candidate modeling of that special path, remain open.
No global-function fallback is permitted for an owner-qualified miss.

Before a partition removes nominal declarations from executable roots, it must
validate every `ClassDef` and every class-body member. The earlier
function-only implementation kept classes in the main roots and failed closed;
that behavior is historical, not the current source shape. The implemented
orchestration requires the actual `ParseResult`, builds the nominal
snapshot, owner certificate, and complete method index once, and only then
filters declarations certified by that index
([`scalar_function_lowering.cr`](../src/adamas_v2/native/scalar_function_lowering.cr#L53-L105),
[`ScalarProgram` publication checks](../src/adamas_v2/native/scalar_program.cr#L411-L442)).
The final gates below verify this bounded native path, not general method
resolution. An unclassified
assignment, expression, macro/include/require, extra method, wrapper, or other
effect must reject the entire unit before partition.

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
Before the owner-context work described below, no Adamas native or nominal API
proved that a source `ClassDef` name was a fresh class identity rather than a
builtin-kind collision, prelude reopening, or declaration from another loaded
unit.

For this one-segment root-owner slice, pinned `PathLookup` checks the
same-source `FileModule` first, then performs direct `Program` lookup and
recursively searches the ordered parent layers
([`path_lookup.cr`](https://github.com/crystal-lang/crystal/blob/73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/src/compiler/crystal/semantic/path_lookup.cr#L98-L141)).
`Program.types` is the direct registration map, not the complete root lookup;
it contains classes, modules, aliases, constants, and other registered
entries. The certificate obligation for this slice therefore includes exhaustive root
registration, the reachable lookup parent layers, and the filename-private
layer. It need not enumerate unrelated nested namespaces; generic namespace
coverage remains a later obligation. The v2 probe measured 290 global file
modules, two nonempty filename-private maps, and 205 null/unallocated maps,
but did not serialize the relevant `Reference.class`/`Object.class` inherited
hook tables. A source revision whose normalized Pin-root-relative filename
collides with a prelude `FileModule` cannot consume a freshness fact that
ignored the filename-private layer. The profile must bind checked relative
path provenance and content identity, or return `Unknown`; basename-only
matching is insufficient.

The current Adamas API does not give `NativeSliceCompiler` or
`SourceRevision` a caller filename. `SourceUnitKey` stores workspace, URI, and
resolution-root strings as opaque identity values; it does not normalize them
or prove that they name a Pin source path
([`source_revision.cr`](../src/adamas_v2/frontend/source_revision.cr#L38-L72)).
For the existing native API, a compiler-owned fixed logical source origin can
be part of the profile. If a later API accepts caller filenames, it must bind
their checked normalization and filename-private lookup layer or return
`Unknown`; it must not map arbitrary URI/path strings onto the measured
virtual-main origin.

Admission therefore requires a compiler-issued semantic-context certificate
bound to the exact source revision/tree and compilation configuration. It
must establish the owner path and kind, relevant loaded-unit declarations and
reopenings, builtin/prelude identity, the default-parent rule, and the
applicable inherited class-method hooks.
Pinned `TopLevelVisitor` expands registered finished macros, and semantic
analysis applies finished nodes
([`top_level_visitor.cr`](https://github.com/crystal-lang/crystal/blob/73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/src/compiler/crystal/semantic/top_level_visitor.cr#L1361-L1368),
[`semantic.cr`](https://github.com/crystal-lang/crystal/blob/73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/src/compiler/crystal/semantic.cr#L69-L71)).
The successful semantic pass materialized its Finished schedule in each v2
scenario and emitted no finished-hook entries. That proves no such definition
was encountered in those exact source/configuration runs; it did not expose
the inherited hook tables on `Reference.class`/`Object.class`.

A v3 transport then recorded owner-to-metaclass and stored parent chains, plus
inherited hook and macro-table states, for the same empty-source and
`Left`/`Right` scenarios. Its immutable record is
`.cache/oracle/vertical-v1-20261005-01/owner-static-method-v1/owner-context-hook-v3/runs/owner-context-hook-v3-20261006-01/record.json`
(SHA-256 `b16dca31434f438c25fb9b72fadbc54aa6b959a5df586eae7994eb7f282dfc9f`);
the result/stdout is SHA-256
`2ee1991fbecda89fe86ee64827734fb96c72cc369702373c21cde29e4fa8d2ca`
(688,095 bytes). The child exited 0 in 28.548 seconds with 22 inputs and
execution copies stable. In the `Left`/`Right` scenario, each serialized
owner-instance chain reached `Reference` and `Object`; the empty-source
baseline has no source-owned receiver, so its owner-chain census is
unavailable. In those observed chains, inherited Hook tables were
null/unallocated on the instance and metaclass nodes. The owner and
`Reference.class` macro tables were null; `Object.class` had a populated
21-name macro table including getter/property/delegate entries. The observed
`Object` instance superclass was nil while its metaclass stored a `Class`
parent, and both scenarios' `finished_hooks` arrays were empty. This is raw
transport evidence for these exact source/configuration rows. Strict v3
consumption at
`.cache/oracle/vertical-v1-20261005-01/owner-static-method-v1/owner-context-hook-v3/consumer-v3/validate_owner_context_hook_v3.py`
(SHA-256 `ac5e4fab1df23a33d9c88784826aed88de41f741a1548866b18e1c664aa4f1c8`)
passed and rejected 66 integrated mutations; root also rejected six coherent
graph, macro, and cutoff attacks. This closes consumption and the
source-backed sufficiency gate for the exact local-hit profile described here.
It does not prove applicable macro or hook absence for arbitrary owner names,
every mixin-parent layer, or another configuration. The certificate remains a
separate authority input to resolution and expires when its source graph,
compiler pin/build, semantic options, prelude/configuration, or relevant
semantic inventory changes. If it cannot establish a fresh compatible owner,
the result remains `Unknown`/`Unsupported`.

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

Explicit Path calls perform macro lookup before ordinary Def resolution.
Pinned `Type#lookup_macro` checks applicable same-metaclass macros before the
local Def sentinel and then follows `instance_type.parents`; a source-bound
direct Def stops inherited macro lookup only after same-owner macro precedence
has been ruled out. The same-owner macro/Def collision is unmeasured, so a
candidate must keep it `Unknown` until source-backed macro authority can
exclude or model it. A superclass-only snapshot is not evidence about every
mixin-parent lookup layer.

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
The raw record is transport evidence, not candidate semantic or native
evidence; strict semantic-result validation was performed separately.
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

A second, broader transport probe captured full default-prelude context for an
empty source and a source declaring `Left` and `Right`, each with a direct
`self.answer : Int32`, then evaluating `Left.answer() + Right.answer()`. The
frozen fixture is
`.cache/oracle/vertical-v1-20261005-01/owner-static-method-v1/owner-context-v2/owner-context-cases.json`
(SHA-256 `401c49e5c19c780bc69dd8fe49725525ceafb0e8565844e27e9ab9bc1926e4e6`);
the fresh-owner source is 142 bytes (SHA-256
`d8538203974b74826b65d8cc184a1db94e6e3f5054a3dd65d7ce220aefb5c1b3`). The
v2 driver/serializer/runner hashes are respectively `985c8630df32b3d1cd79345eea4a96c9876d0108372d4c7f8a81c08a3afcc101`,
`91cb39fb247c8e46df47e3c642f399eb45d9127e84f9b7761de245fdf24c1971`, and
`033e6e79f6459a80d5a188af5878fc7ecf41f6f5d85a21976eb391a58d89b403`. The
child exited 0 in 27.714 seconds, and the before/after snapshot contained the
same 22 inputs. Its record is
`.cache/oracle/vertical-v1-20261005-01/owner-static-method-v1/owner-context-v2/runs/owner-context-v2-20261006-02/record.json`
(SHA-256 `3e60970961f8ba22f484de7d9b48841490035332f445c3f9b288b436e820d792`);
the result/stdout is SHA-256
`2edbced22590bdc32edc448769098e259392a64ef288c27afc20146b2c3da0a6`.
Strict consumption subsequently passed with the pinned Python 3.12 command
`/opt/homebrew/Caskroom/miniconda/base/bin/python3.12 -I -B .cache/oracle/vertical-v1-20261005-01/owner-static-method-v1/owner-context-v2/consumer-v2/validate_owner_context_v2.py`:
both scenario bindings and the within-Program source-owner/selected-target
joins validated, and 44 integrated mutations were rejected. This is metadata
validation of the pinned observation, not candidate semantic or native-method
evidence.

The serialized `Program.types` root registrations increased from 124 to 126;
the only additions were `Left` and `Right`, with no changed or removed
baseline identities after Program-local IDs were excluded. The captured
Program parent list was empty and the reachable Program-parent graph had one
node. The source FileModule layer was absent in these two scenarios. The
captured process also reported 290 global file modules, 2 nonempty
filename-private maps and 205 null/unallocated maps, 291 loaded sources
(290 file-content sources plus virtual main), and 341 canonically unchanged
ordered require requests. Each source-local `answer` call records the resolved
owner path and `instance_id` relation, and selected one direct target whose
receiver, owner, and original-owner metaclass IDs agree within that `Program`;
both results were `Int32`. This is an observed within-Program join, not a
reusable proof of the general instance-to-metaclass identity relation: the
payload does not carry a pointer-identity edge or the complete ambient
namespace/type path.

Both result rows have an empty `finished_hooks` output. Pin's completed
semantic pass queues encountered `Finished` definitions and materializes
`Program.finished_hooks`, so that observation means no such definition was
encountered in these two scenarios. The v3 transport separately observed
inherited tables on the exact `Reference`/`Object` chains. Its strict consumer
passed for that fixed profile; neither capture proves table sufficiency for
arbitrary fresh owners or every mixin-parent layer.

The measured root census is useful for name-and-kind freshness only. A
same-named registered alias is a collision and must prevent declaring that
owner fresh, but this capture's `Bytes`/`Mutex` alias records do not provide a
canonical target identity; alias target resolution remains unknown and is not
part of this freshness certificate. No conclusion about all ambient types,
all hooks, or full type semantics follows from the measured counts.

The `.cache` inputs and outputs are ignored artifacts; if they are unavailable,
refresh them through the same bounded profile before relying on the probe.
These recorded observations apply only while the captured Pin/compiler,
extracted source, runner, fixture, and target/configuration identities remain
unchanged. They do not establish complete ambient namespace coverage or a
pointer-identity edge between an owner instance and its metaclass.

The candidate's fixed-profile foundation is now represented by
[`owner_context_default_v1.json`](../src/adamas_v2/semantic/profiles/owner_context_default_v1.json)
(SHA-256 `e7ad6d1a7151f83ad4268eed1aaf5e4129d2dd1034cf0a5327d349b5974e5898`),
which contains the authenticated 124-entry root name/kind census. Every alias
spelling is a freshness collision even when its target is unresolved.
`OwnerContextCertificate` binds the exact parse result, source revision, tree,
and nominal snapshot; the method index separately validates source-owned
owner/method records before partition. The historical foundation roster passed
19 examples with stable inputs (record
`c839ed9feb63078ab8736ff1fdb12d5edc40dc758074c9df4be135497499c804`). This
closed the fixed-profile authority foundation, not the then-pending integrated
native resolution or execution. The profile is limited to its authenticated default
environment, semantic configuration, and compiler-owned logical source
origin. Missing or mismatched facts remain `Unknown`; generic and nested
namespace resolution, alias target resolution, and the full Crystal/stdlib
goal remain open.

## Implemented authority and execution boundary

The top-level function lane remains separate. `FunctionRef` is validated
against top-level `FunctionDef` records; nominal methods use their own
`NominalStaticMethodRef` and typed call-target arm. The source-owned index
validates every class root and member before partitioning. The fixed-profile
certificate binds the actual parse result, revision, tree, and nominal
snapshot; stale, foreign, colliding, or unsupported context fails closed. A
deterministic emission plan assigns globally unique backend symbols over both
target lanes, so function slot zero and method slot zero cannot alias. The
implementation boundaries are [`owner_context_certificate.cr`](../src/adamas_v2/semantic/owner_context_certificate.cr),
[`nominal_static_method_index.cr`](../src/adamas_v2/native/nominal_static_method_index.cr),
[`scalar_call_target.cr`](../src/adamas_v2/native/scalar_call_target.cr),
[`scalar_emission_plan.cr`](../src/adamas_v2/native/scalar_emission_plan.cr),
and [`scalar_program.cr`](../src/adamas_v2/native/scalar_program.cr).

The admitted vertical is a source-owned direct public class method with an
explicit `Int32` result, zero parameters, a fresh non-generic owner, one
eligible method per owner, no explicit superclass, no class-body effects, and
a body in the intersection of the nominal method parser and scalar lowerer.
The measured `Left.answer() + Right.answer()` returns `42`; a renamed and
permuted third owner, a noncommutative value (`61`), weighted/repeated calls,
mixed function/method programs, and checked `Int32` overflow were also tested
in Debug and Release. The shared nominal expression parser now admits method-
body `+`, `-`, and `*` with measured precedence, and those AST forms reach the
existing scalar lowerer; no code-generation path changed. Focused/full spec
gates and formatting passed. The selected candidate full-AST checker matched
25 exact Pin trees (210 Pin nodes / 309 candidate references), rejected its
13 integrated raw-wire mutations, and retained one tree-free Unsupported row.
The authenticated preservation receipt covers the arithmetic mutations and
selected frozen-wire preservation at its recorded scope; it does not establish
whole-decoder parity or execution.
This is a bounded runtime capability, not merely the earlier syntax-only
`Path.member(...)` admission.

## Verification and guard-only boundary

The **historical base owner-method gate, before the arithmetic extension**,
passed 39 focused examples; its exact-path formatter check covered 18 Crystal
files; its explicit sorted 54-file public spec roster passed 947 examples.
The gates used the authenticated private native
environment, exact argv, raw-stream capture, and stable input snapshots; the
full suite completed with child and wrapper exit 0. The final gate identity is
`95ae19b6be58e8fb51bd4f5649a8e7a232f5a454831ad7a9f8cdc896f22ca591`, and the
roster identity is
`4d05df84f1e929e455b5c13a78486a2594c82900f9c8f6df1fd808b95976ca78`. A
curated record index is in
[`owner-static-method-native.json`](../.landmark/evidence/owner-static-method-native.json).

Root's adversarial review was **ROBUST within this slice**: it exercised
foreign owner and ref rejection, bounds/subtype no-dispatch, copied-plan and
exact-program binding, unclassified class-effect guards, cross-lane slot-zero
separation, noncommutative evaluation, and overflow. The earlier native RED
and syntax-only fail-closed checks remain historical evidence, not the final
behavior.

`new`, same-owner macro/Def ambiguity, unsupported profiles, and incomplete
lookup remain fail-closed. Operators beyond method-body `+`, `-`, and `*` remain
open. The wider decoder/raw-range vertical remains IN_PROGRESS/PROPOSED because
full-file AST parity and unchanged-decoder execution are open. This implementation
does not provide overloads, inheritance misses, generics, macros, reflection,
implicit calls, constructors, object layout, full standard-library semantics,
or full Crystal 1.21.1 compatibility. It establishes no bootstrap stage; it is
a prerequisite toward the unchanged `S0 → S1 → S2 → S3` goal.
