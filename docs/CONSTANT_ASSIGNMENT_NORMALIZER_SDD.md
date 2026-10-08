# Path-Target Constant Assignment Normalizer Frontier SDD

**Status: VERIFIED within the bounded checkpoint06 normalization and comparison gate.** The source-key-bound `src/adamas_v2.cr` candidate now normalizes completely and compares equal to all 97 authenticated Pin objects. This extends the two previously equal witnesses to three rows; it does not establish all-15 normalization coverage, whole-closure parity, full Crystal compatibility, or bootstrap.

## Frontier and evidence

The bounded surface under consideration is a candidate `Assign` whose target is a single local `Path` naming a simple constant, as in the source-backed witness `module AdamasV2; VERSION = "0.1.0"; end`. The value is an already-supported plain `StringLiteral`. The proposal is to map the target with the existing Path mapper, preserving the exact Pin AST constructor and source geometry. The assignment must also be a direct member of a `NominalBody` that is the final child of its direct `ClassDef` or `ModuleDef` owner. The frontend ownership validator constrains the body's position under its owner, but does not require the assignment to be the body's final member. This witness does not exercise that allowance: `src/adamas_v2.cr` closes `Module AdamasV2` at line 4, making `VERSION` the body's sole member.

The immutable witness inputs inspected for this proposal are:

| Input | Identity |
| --- | --- |
| Source `src/adamas_v2.cr` | 4,943 bytes; SHA-256 `d9397924db1dd54ebed6b4503412daf01cf263e55d3ace80f8e2d1e71b807905` |
| Candidate full08 member 000000 at `/private/tmp/adamas-v2-candidate-tree-producer-preflight-20261008-08/full-run/artifacts/member-000000.json` | SHA-256 `7f983fd9911b6477bc2580d9a7cc12dea4257813f8be370dcabfbba06675cbfe` |
| Matching Pin02 ordinal 1 at `/private/tmp/adamas-v2-current-closure-pin-schema-20261008-01/all105-capture-preflight-20261008-02/artifacts/001-pin-full-ast.json` | SHA-256 `75e8f092f6c9f93a799be9346969709e04e31bb5bd36ae4791557c2af4b7c82a` |
| Candidate mapper at inspection | `leaf_mapping.py`, SHA-256 `832a5880fc246962e17cb8771bea09f5ac61619df040d62e918deefec965e577` |
| Existing Path mapper at inspection | `constructor_mapping.py`, SHA-256 `6d3685a559dbeddc435a8031bfd5c742fe08a3215c806c9798e20ca44c6d63bb` |
| Pin source | Crystal `1.21.1`, commit `73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef`; `.cache/oracle/crystal-73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/source/src/compiler/crystal/syntax/parser.cr` SHA-256 `547b3bf3e290716bd69938572bf02ad1534b4e2bd28701570fd0e547f5bde0b8`; corresponding `syntax/ast.cr` SHA-256 `4d66c0ea89fed790eae6955a810633c446ab9fc3a5e277785b6a83ee6582a912` |

The candidate tree represents `VERSION` as an `Assign` with a `Path` target and a `StringLiteral` value. The Pin tree represents that target as non-global `Path(names=["VERSION"], name_size=7)`; its assignment has `name_size=0`, a null `doc`, and locations matching the assignment and value spans. Pinned `parser.cr:448–454` builds an assignment for a constant Path; `parser.cr:5288–5315` parses paths. The corresponding AST contracts are in `ast.cr:1081–1100` (`Assign`) and `ast.cr:1881–1902` (`Path`).

The source identities and matrix receipt bind this witness and its comparison. The mapper consumes the candidate tree, source bytes, and schemas; the Pin graph remains comparator input only.

The immutable pre-change checkpoint04 matrix (`a50d4c57dbb11738748a733eddc550889b4b470763a8cdc8e92cdb9836e5edc0`) recorded order 0 / Pin ordinal 1 as `UnsupportedAssignmentTarget` at `tree.nodes[a0:5].children`. Candidate parse and projection were `Complete`; no normalized tree or comparison was produced. Checkpoint06 is the first admitted result for the assignment change, not a rewrite of that predecessor.

The first fresh gate attempt after the mapper/checker revision did not reach the AST controls. Its scratch receipt supplied manifest07 where the still-v1 lineage contract was bound to manifest06; this was a versioned-lineage protocol mismatch, not source/capture drift and not an assignment mapping result. The failed attempt is retained as plan SHA-256 `654de1d59d3f1ea2e39ee304dbf276d99ce1bda47aac4b6b7f392dae3cf31d7c`, record SHA-256 `e06a84a4ea750a7a3aaca37b1577cfe276209d71b9f19bb62f69109231e24f7a`, and stderr SHA-256 `c32c9a0d9776ae7b84a78bfa4327910ab20df83011ed3341ee9adab5c1a6bd20`. The post-input stability checks and AST controls were not reached; this run is not evidence of a mutation or mapper behavior.

The lineage consumer preserves lineage/v1 strictness for its exact manifest04/manifest06 binding and accepts the explicit lineage/v2 form with separate `historical_manifest` and `current_manifest` identities. Checkpoint06 exercised both paths and rejected mixed/unknown fields, wrong identities, non-exact byte-count types, and incorrect caller-bound source rows. The v2 path retains the Pin envelope, producer-HEAD, index, source-key bijection, and per-consumption caller-byte checks; it does not loosen candidate or Pin authority.

The source-only manifest08 refresh remains supporting lineage evidence, distinct from the public batch-input gate. It bound 105 source rows and 139 edges to immutable manifest04 identities while preserving historical producer HEAD `30c6020dc4e2ae04b3c4214adda86b69de4ee078`; its current validation HEAD was `a0cff088fa5c3f72c7cf1ceccd5a7bce31d45641`. The source-only plan, manifest, and v2 receipt are retained in the new checkpoint06 packet. Checkpoint06 separately authenticated the capture envelopes, ran strict legacy-v1 component validation, and used public-v2 capture authentication.

Checkpoint06 ran at baseline HEAD `a0cff088fa5c3f72c7cf1ceccd5a7bce31d45641` under a fresh bounded preflight. The 254,491-byte plan is SHA-256 `e157468b1fbac29d8805e6f29562f2c5dfbbecb3bfb758cfd0ffe0ccdc6bea47`; its 707-input / 108,405,633-byte snapshot is `8539dc7bdc5ac4ed5f541e247adc307f3d2fffc0476aaa9550fc0ff5d3fde3a5`. The sealed run record is SHA-256 `35d898ecb72d1e7f5dcd6ebcc37135d67236a8b24280bfbddb0a64525d8af627`; it records stable inputs/status, exit 0, no timeout or output cap, and complete raw receipts. The 155,676-byte matrix at `/private/tmp/adamas-v2-source-closure-all105-preparation-20261008-03/all105-checkpoint-06/matrix-output-01/matrix.json` is SHA-256 `4185e738c1f0beb8c4d971741f600dc43c24e1ea59c6ec813217f3756f7b117b`. It contains 105 source-keyed rows, 15 candidate-complete attempts, 3 normalized `Complete`, 12 typed `Unsupported`, 90 `NotAttempted`, and comparisons 3 `Equal`, 102 `NotAttempted`, 0 `Mismatch`, 0 `ProjectionUnsupported`. The three Equal pairs cover 97, 130, and 66 Pin objects.

The completed whole-file comparison exercises the enclosing root, `ModuleDef`, and following top-level `Require` nodes for this exact source. The source closes `Module AdamasV2` at line 4; those requires are top-level, not later `NominalBody` members. This one row does not establish those constructors across other source shapes.

## Implemented bounded admission rule

Admit only an `Assign` with exactly two ordered children, a simple local one-segment constant `Path` target, and a value accepted by the existing value mapper. Preserve the existing requirement that the target begins at the assignment start, the value ends at the assignment end, and the bytes between them are exactly `b" = "`. Map the target through `api.map_node(target_ref)` so `_map_path` remains the single authority for constant-segment spelling, child ownership, source spans, `::` separators, and Pin `Path` construction. Do not synthesize or flatten nodes.

Before mapping this Path-target assignment, authenticate its syntactic owner from the already validated `CandidateGraph` topology: `parent_of[assign_ref]` must be a `NominalBody`; `parent_of[body_ref]` must be a `ClassDef` or `ModuleDef`; and that body must be the owner's final ordered child. `_MappingAPI.parent(ref)` reads `ctx.graph.parent_of`; `last_child(ref)` reads the validated final child in O(1), without scanning the graph or materializing all children. This mirrors the frontend ownership validator's direct final-nominal-body rule. It does not admit a `VisibilityModifier` wrapper, method/block ownership, another body position, or a different owner kind. The candidate graph's unique-parent validation remains a prerequisite.

For this assignment slice, admit only a local, non-absolute `Path` with exactly one `PathSegment`; do not broaden the assignment rule to absolute (`::A`) or qualified (`A::B`) targets. `_map_path` can represent such paths, but that capability alone is not evidence that assignment forms with those targets are covered. They remain `Unsupported` until a separately source-bound Pin witness and review establish their shape. Existing `Var` and `InstanceVariable` assignment targets remain admitted by their existing branch.

## Preserved and rejected surface

Preserve existing local-variable and instance-variable assignments and the two earlier whole-file equality witnesses. Checkpoint06 adds the source-bound `VERSION` assignment witness. Repaired-digest mutations for spelling, range, separator, owner, absolute/qualified target, and non-final body position were rejected by their intended typed guards. Method-call and operator-assignment targets remain outside this slice.

Do not widen the parser, candidate tree schema, Pin observer, source capture, value constructors, comparator, or runtime/compiler path. Do not claim arbitrary constant assignment, typechecking, execution semantics, stdlib coverage, or bootstrap progress.

## Falsifiers and stop rule

The positive discriminator is the source-key-bound `src/adamas_v2.cr` candidate/Pin pair. Checkpoint06 completed normalization and paired all 97 Pin objects; comparison was `Equal`. The candidate had 100 wire nodes, 1797 consumed source roles, 416 transport wrappers, one generated constructor node, and zero unconsumed candidate roles. These are scoped accounting values for this tree, not independent proof of every semantic mapping rule.

The checkpoint06 gate passed 22 control groups / 103 assertions, including seven assignment-boundary controls. Repaired-digest candidate mutations reached the intended source spelling/range/gap/owner/absolute-or-qualified-target refusals with no tree; the non-final-body owner helper also refused. Changed-source tests rebind source bytes, path, size, and digest through the normalizer boundary and do not compare against the original Pin graph. These falsifiers establish only their recorded guard behavior.

Lineage falsifiers remained separate from mapper controls and passed before AST normalization: the legacy-v1 component witness used manifest04/manifest06; mixed or unknown v1/v2 fields, changed identities, boolean byte counts, and incorrect caller-bound source rows were rejected. The public-v2 gate bound manifest04 as historical and manifest08 (`3e71a046a4c088f446e1251d9c321698ef73223d74bc7bba338744483c2eb7a3`) as current, then authenticated the production batch inputs.

The order-0 conditional positive is now observed as `Complete`/`Equal`. Across all rows, this code change altered only that normalization result; two other rows changed diagnostic wording without changing issue code, path, or status. Do not treat three equal rows or broad summary counts as full compatibility evidence.

## Status and decay

This bounded slice is verified at checkpoint06. Its evidence decays if the bound source, candidate/Pin artifact, capture/schema, lineage contract, mapper/checker bytes, or pinned Crystal identity changes. Any later code or test change needs a fresh bounded preflight and no-clobber output label. Checkpoint04 and failed checkpoint05 remain immutable predecessors. Full all-15 normalization, whole-closure parity, Crystal/stdlib compatibility, typechecking, runtime behavior, and S0→S1→S2→S3 remain open; the next measured normalization frontier is order 1, `src/adamas_v2/frontend/source_revision.cr`, `ConstructorMappingNotImplemented` at `tree.nodes[a0:75].kind` (`VisibilityModifier`).
