# Receiver shorthand block (`&.`) slice

**Status:** **HISTORICAL VERIFIED** for the measured syntax and selected
full-AST projection boundary at the captured source snapshot. The later
grouped/operator extension is specified and verified within its own bounded
scope in [the current SDD](GROUPED_RECEIVER_SHORTHAND_SDD.md).
**Goal:** advance Crystal 1.21.1 self-bootstrap compatibility without claiming
whole-source AST parity.

This record preserves the earlier zero-operator source corridor and its
evidence. It is not the current parser frontier; the grouped SDD supersedes
only the exact grouping and operator combinations measured there.

## Measured boundary

The frozen corpus is
`.cache/oracle/verification/visibility-receiver-class-variable-design/preparation/next-frontier/receiver-shorthand-block/probe-corpus.proposed.v2.json`
(SHA-256 `4d88af913a5c99c55b20dbefc9a821938ab11859e367573168a4b076bf306f85`).
Its Pin v3 capture contains 18 rows: 16 accepted and 2 rejected; the 17
selected AST rows contain 15 trees / 204 nodes. The status-only
`resolver-production-source` row is Pin-accepted, but was not selected for a
tree. The result is
`.cache/oracle/verification/visibility-receiver-class-variable-design/preparation/next-frontier/receiver-shorthand-block/pin-capture-v3/runs/receiver-shorthand-block-pin-20261005-03/pin.result.json`
(SHA-256 `16cd7e3c23ddb65b7c389dc5cf1345fbb03b38534096180867d3c7ecad1fd918`).

The paired pre-change candidate capture is
`.cache/oracle/verification/visibility-receiver-class-variable-design/preparation/next-frontier/receiver-shorthand-block/candidate-capture-v1/runs/receiver-shorthand-candidate-v2-20261005-01/candidate.result.json`
(SHA-256 `2378f772b7bd4dab054ea6272800a2d401f24cecf8682e73d0c0dfe2d5e80956`).
It reports 1 Complete (`do-end-control`), 17 Unsupported, and no Rejected
rows. All 16 shorthand witness/control rows stop before publishing a tree;
ordinary shorthand rows stop at the leading `&`. The actual resolver source
row stops at `[790,791)`, the `&` in
`@footprints.select(&.could_affect?(parent_slot_id, name))`. The eager/public
resolver facade reports one opaque syntax item spanning `[516,4724)`, which
begins before that marker. The private parser reaches the marker, but the eager
facade does not expose it through its bounded parse result; these are distinct
bounded-context observations.
Neither observation is whole-unit AST parity.

The supplementary Pin capture
`.cache/oracle/verification/visibility-receiver-class-variable-design/preparation/next-frontier/receiver-shorthand-block/allocator-supplement-v1/runs/receiver-shorthand-allocator-pin-20261005-01/pin.result.json`
(SHA-256 `8c55fe9d786b61ed8eeff43a99988095ff6bafaa16353fac4731ec1c3f80346b`)
contains five accepted ASTs / 102 nodes. Two rows are positive allocation
requirements after implementation; the other three are guard/control rows.
The complete Pin record is authenticated separately at SHA-256
`23b4bf7351fadf5d46fe89855f47b1b6170abb7b56034f912a7a9a859a4b4c66`.

The Pin identity is Crystal 1.21.1 commit
`73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef`, tree
`730a7bb495489de56f9d9681e2f6fbcf86d64794`; parser source SHA-256
`547b3bf3e290716bd69938572bf02ad1534b4e2bd28701570fd0e547f5bde0b8`, AST
source SHA-256
`4d66c0ea89fed790eae6955a810633c446ab9fc3a5e277785b6a83ee6582a912`. In
that parser, `parse_call_block_arg` at 1580–1617 recognizes adjacent `&.` and
creates a Pin Block; `parse_call_block_arg_after_dot` at 1620–1710 routes the
five dedicated suffixes. Pin's Block parameter and body receiver Vars are
synthetic with null source locations. The Block itself starts at `&`.

Pin's temporary argument allocator is shared per parser input. A typed
`@values` rewrite does not advance it; invalid internal name `@select` does.
The `@select` two-block capture proves the source-order names are Arg
`__arg0`, then blocks `__arg1` and `__arg2`, although AST preorder visits the
outer block first. The cross-owner supplementary row proves a typed
`@select` default consumes `__arg0`, then source-order shorthand markers at
bytes 74, 129, and 211 receive `__arg1`, `__arg2`, and `__arg3` across later
methods/classes. A second invalid-name parameter row proves `@select` and
`@case` receive `__arg0`/`__arg1` and the later body block receives
`__arg2`. These are Pin measurements; the candidate must reproduce both
supplementary positive trees before this allocator contract passes.

The authenticated source-status closure 03 remains historical status-only
evidence for the unchanged 59 production source members (636,343 bytes): 7
Complete / 52 Unsupported / 0 Rejected on the candidate and 59 Pin-accepted.
Its result SHA-256 is
`ae693db8ee89eb283bef9cc35704feaf79bf36e4740e667140265aa9d37454a9` and
manifest SHA-256 `1cff7937c68c6a29f2f84451bc801506365399edca934677a7862d017adf04a4`.
This closure is not an AST comparison and must not be silently repinned or
relabelled after this feature changes the require set.

The receiver-shorthand production require graph uses a separate schema-2
profile, `receiver-shorthand-source-v1`, because its two new modules make the
historical 59-member class-variable denominator incorrect. The first
manifest-only inventory remains immutable historical evidence at
`.cache/oracle/verification/visibility-receiver-class-variable-design/preparation/receiver-shorthand-source-closure-green/source-closure-manifest.json`
(physical SHA-256 `aeb5ba5562e1fdae6ce68837dbf6d048568d105c8b47b15032387e59771c748a`;
manifest digest `d780059b2540ed087938d4664cdf1e9deaed6fad4deaf33a7e867bae949fe940`;
closure digest `186428a9ccc647c4931785b3c4e4e3bd39e7f0c6184f536cf7adf94e06900259`).
It recorded 61 members, 65 local edges, 7 external edges over 5 external names,
and 658,213 source bytes. Do not treat it as the current source inventory.

After the focused owner-validator correction, the current manifest-only
inventory is
`.cache/oracle/verification/visibility-receiver-class-variable-design/preparation/receiver-shorthand-source-closure-green/source-closure-manifest-v2.json`
(physical SHA-256 `e0011912581d94e84f12599a8ea3651dd3efd3d732d792b887b3d621feb67549`;
manifest digest `d91f4b1d599287b5a86c7e7a3412cccde9a88e856d9a92755feb512882ba5eec`;
closure digest `957a3398997711b55d024e79c704e44e8209d2167bb0fef336438667244ce03e`).
It records 61 members, 65 local edges, 7 external edges over 5 external names,
and 658,545 source bytes under the existing 692,224-byte limit. It binds Git
HEAD `0ad8e2cbfbc8cfc4a7e8b076c5325476f0415060`. Compared with the first
inventory, only `src/adamas_v2/frontend/shorthand_block_ownership_validator.cr`
changed: it grew by 332 bytes; the other 60 source member hashes are identical.
The v2 member hashes were re-enumerated against live files before and after
writing and matched exactly. This is source-inventory evidence only; no Pin or
candidate parser statuses were measured by either manifest-only operation.
The historical 59-member profile and closure 03 remain unchanged.

## Verification outcome

The pre-change candidate capture was RED: all 16 shorthand witness/control
rows stopped before publishing a tree. The final candidate capture contains
23 rows / 22 AST selectors, with 13 Complete ASTs and 10 Unsupported rows.
The frozen Pin captures contain the 18-row base corpus (16 Accepted / 2
Rejected; 15 selected ASTs / 204 nodes) and the five-row allocator supplement
(five Accepted ASTs / 102 nodes). The public projection checker matches all
11 eligible Pin trees exactly (205 Pin nodes); it separately checks two
Complete controls and rejects the declared source, selector, owner, marker,
placeholder, and allocator attacks.

The checker record is
`.cache/oracle/verification/visibility-receiver-class-variable-design/preparation/next-frontier/receiver-shorthand-block/candidate-capture-v2/checker-runs/receiver-shorthand-projection-check-20261005-02/record.json`
(SHA-256 `3984e5e01eaee8d9f1103657be4bca2024ee9e84aff254c63c5c1bbf5bcc4f16`);
it exited 0 with 229 bytes of stdout and empty stderr. It consumed the
immutable candidate result
`.../candidate-capture-v2/runs/receiver-shorthand-candidate-v3-20261005-01/candidate.result.json`
(SHA-256 `831a4a528a2f39969bcff5428723c38eacab59c9342dbdfc10f386ccdb91b76d`)
using current normalizer SHA-256
`c10197eb4ae6db6b4732d6549a08dbe28cdb8a611d0c0d78fc8e5a674bd7c787`.
The candidate capture and later projection check are separate producer and
consumer steps; this does not repin or rewrite captured candidate bytes.

Pinned Crystal 1.21.1 verification passed: the focused parser/owner specs had
33 examples; the native source-span guard had 36 examples and confirmed
fail-closed lowering; formatting passed on the exact 16 changed Crystal
files; and Adamas v2's explicit 48-file public-spec roster had 865 examples
with no failures, errors, or pending examples. The public-spec roster is the
Adamas v2 suite, not Crystal upstream's complete test suite.

The fresh status-only closure used the exact schema-2 manifest above. Its
capture record SHA-256 is
`d192c5b85e54767eeca4747c8baa7c06a12b08991774e3d4e31303dbfd760fe8`; the
result SHA-256 is
`17d647d8a772191abbc32a78308081029399ccefc053c064a3e2e336413d9f33`. Pin
accepted all 61 sources; candidate statuses are 7 Complete / 54 Unsupported /
0 Rejected. The seven Complete paths match the previous measured set. The resolver witness now stops at
`src/adamas_v2/semantic/nominal_prefix_resolver.cr` (SHA-256
`79a18a5bf104ac6c115dfe6c58207188ce1948dbb2945e8928554f71861c9de2`),
UnsupportedSyntax `[914,921)` at `private` in a private abstract-class
context. This is status evidence only: no AST was emitted for that member.
The 54 Unsupported source members remain open work, and whole-source
AST parity remains open.

Root's independent adversary review is **ROBUST** within the measured syntax
and selected-projection scope. The source manifest and all captures bind the
precommit worktree at HEAD `0ad8e2cbfbc8cfc4a7e8b076c5325476f0415060`.
The atomic commit changes the HEAD/worktree identity checked by this
qualification; after commit, treat the live qualification as stale and
refresh the source closure and affected checker gates before reusing it.

## Admitted candidate contract

The admitted syntax is an adjacent `&.` used as the sole argument of one
parenthesized receiver call, within a method-body expression slot. The outer
call owns exactly two children in source order: `[receiver,
ShorthandBlock]`. Ordinary sibling arguments on that outer call are outside
this slice and remain unsupported. Ordinary arguments inside a shorthand
body suffix call are admitted by the measured
`shorthand-body-call-arguments` row. The outer call retains its authored name,
name span, and complete parenthesized source span.

Parser admission is currently limited to direct method-body expression and
assignment entries under unwrapped ordinary `def name` headers. Both explicit
`def self.name` bodies and visibility-wrapped declarations such as
`private def name` or `protected def self.name` remain outside parser
admission because those declaration routes use disabled statement slots.
Independently assembled private/protected `def self.name` owner trees in the
ownership tests exercise final-validator certificates only; they do not
establish parser admission for those header routes.

The candidate tree uses two new typed nodes:

- `ShorthandBlock` has no name, value, call form, name span, or end span. It
  has exactly one child, the body expression, and spans from the authored `&`
  through the body expression's end.
- `ImplicitBlockReceiver` is a metadata-free, childless zero-width point at
  the authored dot byte. It stands for the compiler-generated receiver; it is
  never an authored `Var`, and it stores no `__argN` name.

The first ordinary body suffix uses the existing `CallForm::Receiver` over
that point. Existing dedicated `NilPredicate` and `NilableCast` candidate
nodes remain the routes for `nil?` and `as?`. Candidate spans include the
leading dot because it anchors the placeholder; the owner-aware projector
maps body Calls to Pin's suffix-owned locations and maps `as?` / `nil?` nodes
to their measured suffix locations. Generated Pin Vars keep null locations.
No global Call, Var, NilPredicate, or NilableCast span rule changes.
The final owner proof also rejects a source-matching ordinary `Call` on this
body spine when its name is one of the five dedicated spellings
`is_a?`, `as`, `responds_to?`, `nil?`, or `as?`. This closes a forged-tree
path that otherwise passed generic Call shape validation; parser admission
rules alone are not an ownership certificate. Dedicated `NilPredicate` and
`NilableCast` nodes remain the only admitted representations for the measured
`nil?` and `as?` forms.

Parsing requires a scoped receiver-argument-slot authorization while
`ExpressionParser` parses the sole argument; the parent Call does not exist
yet at that point. The final owner validator independently proves the exact
parent Call, marker bytes, child slots, containment, and body receiver edge.
Method parameter defaults currently call expression parsing with
`StatementContext::MethodBody`, so the default entry must explicitly disable
this authorization. Final validation also rejects Default/Signature ancestry.
Nested shorthand is rejected only when a shorthand appears in another
ShorthandBlock's body ancestry. Two measured chained shorthands are allowed
when the earlier block is in a later call's ordinary receiver subtree.

The 11 required exact candidate/Pin AST positives are the nine selected base
rows `resolver-expression-typed-owner`,
`typed-ivar-parameter-before-shorthand`, `chained-shorthand-body`,
`shorthand-body-call-arguments`, `outer-call-chain-after-shorthand`,
`two-shorthand-blocks-after-typed-ivar-rewrite`,
`special-as-question`, `special-nil-question`, and
`two-shorthand-blocks-after-keyword-ivar-rewrite`, plus the two supplementary
cross-method allocator rows. `resolver-production-source` is a status-only
advance target: after the `&` barrier moves, it may stop at a later
unsupported construct.

## Preserved boundaries and falsifiers

Pin-accepted is not synonymous with candidate-admitted. The three other
special suffixes (`is_a?`, `as`, `responds_to?`) remain guard-only; current
ordinary-receiver support for `as?` and `nil?` does not imply their shorthand
forms work until exact projection passes. `&proc`, command calls, spaced or
line-broken `& .`, do/end, and default/nested `&.` remain separate controls.
The two supplementary shorthand guard rows are Pin-accepted shorthand in a
method default and shorthand nested in a shorthand body. Both must remain
tree-free Unsupported in the candidate. The third supplementary row is an
ordinary method default without shorthand; it is Pin-accepted and must remain
candidate Complete as a preservation control.

At this captured source state, the parser also kept this feature out of
enclosing expression forms whose owner paths were not certified: shorthand on
either side of binary operators, in either side of postfix `if`/`unless`, in a
command-call argument, or beneath a `do` block was tree-free Unsupported. The
current grouped SDD supersedes only the measured parenthesized groups and both
operand positions of its 14 admitted operators; other owner restrictions
remain. A shorthand in a ClassVariable
compound-assignment RHS (for example,
`@@count += @values.map(&.positive?)`) is also tree-free Unsupported: the
final owner corridor does not admit an `OpAssign` ancestor. Index-read suffixes
on a shorthand expression and instance-variable suffixes directly on the
implicit receiver (including `&.@value.foo`) are likewise outside this slice.
These guards must not change ordinary receiver instance-variable reads or
ordinary operator and postfix-control trees.

The strongest owner falsifier substitutes an ordinary `Var("__argN")` over
the `&` marker; it must fail because no authored identifier exists there.
Other required falsifiers cover wrong receiver/call form, missing or altered
marker bytes, extra outer sibling argument, duplicate owner, Default/Signature
ownership, forbidden nested body ancestry, swapped allocator events, and
source-order-vs-AST-preorder assignment. Tree validation must preserve
same-arena earlier-child refs, source containment/order, one parent per node,
and no unreachable nodes. The native gate lowers a new typed node directly
inside its authentic full tree and separately proves whole-unit native
compilation fails closed without artifacts.

This change covers syntax representation and Pin AST projection only. It
does not add type checking, execution, block capture semantics, overload
resolution, or arbitrary block-argument support. If a source-authenticity,
ownership, allocator, projection, or native guard falsifier fails, stop and
narrow the contract; do not widen general Call/Var admission to get green.
