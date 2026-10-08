# Visibility-Modifier Normalizer Implementation Plan

**Status: VERIFIED within the bounded visibility-mapping and all105 diagnostic-matrix scope.** This plan records the implementation and checkpoint08 result. It does not claim all-15 normalization, whole-closure AST parity, full Crystal compatibility, or bootstrap.

## Implemented slice

The source-proved Private visibility wrapper mapping is in `tools/candidate/source_closure_ast_comparison/definition_mapping.py`, with its closed dispatch entry in `constructor_mapping.py`. The mapping admits one `VisibilityModifier` child when it is a `ClassDef` directly under a `ModuleDef` or a `MethodDef` directly under a `ClassDef`; it also requires direct `NominalBody` membership, the nominal owner's body as its final ordered child, exact `b"private "` source geometry, and neutral inapplicable fields. It maps the child recursively and derives wrapper start/end from source and the mapped child. The AST's `modifier=Private` is distinct from inherited `visibility=Public`.

Protected wrappers, other child/owner combinations, top-level forms, alternate trivia, and non-null docs remain unsupported. The mapper does not read Pin artifact values; the Pin schema supplies output field/type order only.

## Executed DoD and result

The frozen checker and four runtime files were bound to a fresh current-source lineage and reviewed checkpoint08 preflight. The sealed runner used Python 3.12 in isolated mode, a 120-second whole-run cap, a 115-second child cap with 5-second reserve, and stable input/Git snapshots. The child completed in 40.421043 seconds, the full run in 40.704141 seconds, with complete raw receipts and no timeout or output-cap event.

Checkpoint08 preserved 105 unique source-keyed rows and the candidate parse frontiers 15 `Complete` / 89 `Unsupported` / 1 `Rejected`. All 15 candidate-complete trees were attempted: 3 normalization `Complete`, 12 `Unsupported`, and 90 `NotAttempted`. The comparisons were 3 `Equal` and 102 `NotAttempted`, with no mismatch or projection-unsupported result. The three Equal witnesses remain orders 0, 4, and 68 with 97, 130, and 66 Pin objects.

The 25 control groups / 132 assertions passed: 18 helper construction assertions, 2 helper-only owner/topology refusal controls, and 8 public repaired-digest refusal controls. Checkpoint06's 105 source/candidate/Pin rows and all comparison rows were preserved. Five normalization issues advanced: order 1 now refuses at `UnsupportedAssignmentTarget` (`tree.nodes[a0:10].children`); the target is ClassVariable `@@mutex` at `tree.nodes[a0:9]`, outside the admitted simple-Path rule. Orders 18, 27, 28, and 33 reach `UnsupportedTypeDeclaration`, `ConstructorMappingNotImplemented` for `Not`, and two `UnsupportedMethodBodyTail` frontiers. Both method tails have empty MethodBody spans ending at the closing `end` token of the same method (`method.end_span.start`), so there is no linebreak gap. No additional row became Equal. These later frontiers are diagnostic progress, not whole-file parity.

The gate binds validation baseline HEAD `1dc5f8ae9e5a15eddee5e00a2ed0812a64dc0a16`, current source manifest09, immutable manifest04, and candidate/Pin captures observed at producer HEAD `30c6020dc4e2ae04b3c4214adda86b69de4ee078`. The [evidence packet](../.landmark/evidence/source-closure-visibility-modifier-normalizer.json) records exact run and retention references. The [constant-assignment packet](../.landmark/evidence/source-closure-constant-assignment-normalizer.json) and [all105 predecessor packet](../.landmark/evidence/source-closure-all105-matrix.json) remain immutable.

## Adversarial boundary and recovery

The controls verify construction fields and identity without consulting Pin expected values, helper-level owner/final-body refusals, and public repaired-digest refusals for inconsistent source, spans, shape, and neutral fields. Helper-only cases are not counted as public authentication coverage. A refusal must remain typed and tree-free; a semantic mutant must not normalize Equal.

Checkpoint07 is retained as an immutable failed run: its shifted-wrapper-start control hit an earlier parent-body span guard, so its matrix and post-input checks were not reached. Checkpoint08 corrected the control geometry; the 18/2/8 controls above are the observed result. The original checkpoint07 support source bytes were not retained, so no replay claim is made for those exact bytes.

Refresh this evidence with a new source/header replay, current-source lineage, and distinct no-clobber preflight/output labels if any source row, manifest lineage, candidate or Pin capture/schema, pinned Crystal source, runtime/checker/mapper file, capture profile, or interpreter binding changes. Do not rerun a consumed checkpoint label. Preserve checkpoints06 and07. The remaining frontier includes order 1's ClassVariable `@@mutex` assignment target; 12 candidate-complete rows remain typed Unsupported, and 90 rows remain NotAttempted. Full Crystal/stdlib compatibility, typechecking, runtime semantics, all-15 parity, and `S0 → S1 → S2 → S3` remain open.
