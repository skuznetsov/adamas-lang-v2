# Visibility-Modifier Normalizer Frontier SDD

**Status: VERIFIED within the bounded visibility-mapping and all105 diagnostic-matrix scope.** The mapper and checker were bound into a fresh source-lineage preflight and a sealed checkpoint08 run. This result covers the three retained whole-graph Equal witnesses and the tested refusal controls; it does not establish whole-closure Crystal compatibility or bootstrap.

## Frontier and evidence

Checkpoint06's all105 matrix is SHA-256 `4185e738c1f0beb8c4d971741f600dc43c24e1ea59c6ec813217f3756f7b117b` and remains the immutable baseline. Its order-1 `VisibilityModifier` refusal motivated this slice. Checkpoint08 matrix SHA-256 is `b2cdafabb5c9bb8e2ab4203ea87087198c0c6f95f63b69d0630457f5f6ee4c67`; its sealed run record is `baee2c250f54f67daacff7aa76ff45f06eb70bc3a627ce27b261a8eb0c07720b`.

The immutable order-1 inputs are source bytes 2,628 / SHA-256 `76be7bc929b004b8a9c8e3d98c88bc35dd5a3c84da2d3bea8482cd867ab7959f`, candidate artifact SHA-256 `39d00512144981a83d40230a6789c5dd8b76a86b23be7718fbed7a66048c6e81`, and Pin ordinal-2 artifact SHA-256 `25d705e28e0413ffa2a64b2de6881a72c89ab70d46221d5b1589aa209a0522df`. The candidate wrapper at slot 75 has `visibility=Private`, span `[192,753)`, one `ClassDef` child at slot 74 beginning at byte 200, and a direct `NominalBody` parent. Its source prefix is exactly `b"private "`. The other two wrappers in this file are Private wrappers around MethodDef nodes.

The checkpoint08 matrix retained all 105 source-keyed rows and attempted all 15 candidate-complete trees. Candidate parse frontiers remain 15 `Complete`, 89 `Unsupported`, and 1 `Rejected`; normalization is 3 `Complete`, 12 `Unsupported`, and 90 `NotAttempted`. Comparisons are 3 `Equal`, 102 `NotAttempted`, 0 `Mismatch`, and 0 `ProjectionUnsupported`. The three Equal graphs contain 97, 130, and 66 Pin objects. The mapper advances five normalization diagnostics (orders 1, 18, 27, 28, and 33), but makes no additional row Equal. All 105 source/candidate/Pin rows and all 105 comparison rows match checkpoint06.

Static census of the 105 authenticated candidate trees found 17 wrappers across eight Complete/Complete rows. All 17 have `visibility=Private`, the exact `b"private "` keyword gap, one child, a direct `NominalBody` parent, and a body that is the final ordered child of its nominal owner. Nine wrappers contain `ClassDef` under `ModuleDef`; eight contain `MethodDef` under `ClassDef`.

| Candidate order | Source path | Wrapper children |
| ---: | --- | --- |
| 1 | `src/adamas_v2/frontend/source_revision.cr` | 1 ClassDef, 2 MethodDef |
| 2 | `src/adamas_v2/frontend/source_span.cr` | 2 MethodDef |
| 3 | `src/adamas_v2/frontend/node_ref.cr` | 2 MethodDef |
| 18 | `src/adamas_v2/frontend/syntax_node_shape_input.cr` | 4 ClassDef |
| 27 | `src/adamas_v2/frontend/syntax_node_shape_validator.cr` | 1 ClassDef |
| 28 | `src/adamas_v2/frontend/visibility_receiver_method_ownership_validator.cr` | 2 ClassDef |
| 33 | `src/adamas_v2/frontend/receiver_free_nominal_method_owner_validator.cr` | 1 ClassDef, 1 MethodDef |
| 78 | `src/adamas_v2/native/scalar_call_target.cr` | 1 MethodDef |

The pinned Crystal source is commit `73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef`, tree `730a7bb495489de56f9d9681e2f6fbcf86d64794`. In `syntax/ast.cr:1651-1668`, `VisibilityModifier` owns `modifier`, `exp`, and `doc`; `end_location` is `@end_location || @exp.end_location`. Base `ASTNode.at(location)` mutates only the start location (`ast.cr:48-69`). The expression parser builds the wrapper at the keyword and sets wrapper/child docs (`parser.cr:5617-5627`); the enum-body branch wraps Def or Macro at the keyword (`parser.cr:6311-6335`), which is outside this slice’s owner rules. The expression grammar explicitly dispatches Private and Protected (`parser.cr:1225-1228`); Public is not an explicit wrapper keyword. The Pin capture profile is `wants_doc=false`, so this slice's doc fields are nil.

The current candidate parser is broader than the implemented mapper slice: `nominal_declaration_parser.cr:44-110` and `nominal_member_parser.cr:58-100` create visibility wrappers for additional forms and both Private/Protected. Its closed `DeclarationVisibility` enum distinguishes the candidate wrapper's `visibility` field from the Pin AST's `modifier : Crystal::Visibility`; the Pin AST's inherited `visibility=Public` is a third, separate field. `syntax_node_declaration_validator.cr:92-112,255-274` validates one supported child and source-matched visibility; `visibility_receiver_method_ownership_validator.cr:54-73` checks direct NominalBody ownership and final-body position for receiver-bearing methods specifically. The implemented direct-owner gate is a conservative mapper admission rule for this observed corpus, not a claim that all Crystal visibility wrappers require that owner shape.

## Implemented admission rule

The constructor-owned `VisibilityModifier` mapping lives in `definition_mapping.py`, with one dispatch entry in `constructor_mapping.py`. It admits only:

- The candidate node is `VisibilityModifier`, its explicit `visibility` is `Private`, and its sole ordered child is `ClassDef` under `ModuleDef` or `MethodDef` under `ClassDef`.
- The wrapper is a direct `NominalBody` member; that body is a direct child and the final ordered child of its `ClassDef` or `ModuleDef` owner. Use the existing validated graph `parent` / `last_child` accessors.
- The source bytes from wrapper start to child start are exactly `b"private "`; wrapper start equals the keyword start and wrapper end equals child end. No other separator, comment, location pragma, or trivia form is admitted.
- Inapplicable candidate fields retain their explicit neutral values (`end_span` is null; flags are false; names, values, and call metadata are null; block parameters are empty). Consume the wrapper's semantic roles only after these checks and recursive child mapping succeed.

Map the child through `api.map_node`. Construct `Crystal::VisibilityModifier` with schema-derived `Crystal::Visibility::Private`, that mapped child as `exp`, location at the keyword, and `end_location` copied from the mapped child's end location. Keep the base `visibility` at its normal Public default, `doc` null, and name fields at their base defaults. This distinction matters: the wrapper's `modifier` is Private while the inherited AST `visibility` field remains Public. Do not infer constructor values from the paired Pin tree; use the Pin schema for field/type encoding only. A refusal returns a typed issue and no partial tree.

Protected wrappers, ModuleDef/EnumDef/MacroDef/Property/constant children, other owner-child combinations, top-level wrappers without a NominalBody, alternate whitespace, and non-null docs remain guard-only or Unsupported. Public is not a candidate wrapper modifier in the closed candidate enum; an encoded Public modifier should fail wire validation. The Pin AST's inherited Public visibility default is not an explicit modifier. The parser's support for a form is not by itself evidence for this mapper's admission.

## Falsifiers and observed result

| Claim | Discriminator | Required signal |
| --- | --- | --- |
| The constructor fields and identity follow source/AST rules. | The frozen helper positive checks 18 construction assertions using the order-1 wrapper, bound source bytes, and a child-map sentinel; it does not use Pin output. | All 18 passed. This proves the helper construction contract, not whole-row parity. |
| Owner and final-body guards fail closed. | Two helper-only owner/topology negatives exercise the validated parent and final-child checks. | Both refuse as expected; they are helper-only, not public normalizer coverage. |
| Public source, shape, span, and neutral-field guards fail closed. | Eight repaired-digest controls exercise source/visibility disagreement, wrapper geometry and unsupported or neutral field mutations through the public normalizer boundary. | All eight refuse with no normalized tree; no mutant receives Equal credit. |

Checkpoint08 passed 25 control groups / 132 assertions, preserved the three existing Equal graphs, and retained all source-keyed row identities. Order 1 now reaches `UnsupportedAssignmentTarget` at `tree.nodes[a0:10].children`; its target is ClassVariable `@@mutex` at `tree.nodes[a0:9]`, outside this Path-target slice. Orders 18 and 27 advance to `UnsupportedTypeDeclaration` and `ConstructorMappingNotImplemented` for `Not`. Orders 28 and 33 reach `UnsupportedMethodBodyTail`; each has an empty MethodBody whose span ends at the closing `end` token of that same method (`method.end_span.start`), leaving no linebreak gap. These are later typed frontiers, not full-file parity. No row became newly Equal. Any tree on a refusal, an Equal mutant, loss of a prior Equal witness, or an unexplained source-keyed row/status/comparison change rejects this slice.

The sealed run used 707 bounded inputs (108,437,014 bytes), stable input/Git snapshots, a 120-second whole-run cap, 115-second child cap with 5-second reserve, and complete raw receipts; the child took 40.421043 seconds and the whole run 40.704141 seconds. The current source manifest09 at validation baseline HEAD `1dc5f8ae9e5a15eddee5e00a2ed0812a64dc0a16` was checked against immutable manifest04; candidate and Pin captures remain historical observations produced at `30c6020dc4e2ae04b3c4214adda86b69de4ee078`. Evidence decays if source rows, current/historical manifest lineage, candidate/Pin captures, schemas, pinned Crystal source, mapper/checker/runtime bytes, or capture profile changes. Refresh requires a new current-source lineage, distinct no-clobber preflight/output label, and root review. Checkpoints06 and07 remain immutable; checkpoint07 is retained as the failed pre-fix control-geometry attempt.
