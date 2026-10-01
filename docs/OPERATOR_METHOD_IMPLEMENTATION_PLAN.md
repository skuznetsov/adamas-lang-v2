# Operator-method and Self-parameter implementation plan

**Status:** VERIFIED for the bounded parser, source projection, and fail-closed consumer scope in the [evidence packet](../.landmark/evidence/operator-method-syntax.json). The full Crystal and `S0 → S1 → S2 → S3` objective remains open. This slice is CAUTION because lexical classification, completed-tree ownership, and source projection jointly define syntax authority.

## Entry and rollback

The implementation started from commit `6a9cac67982dad92613a0058e2264206c0ba6b67`, with the separately reviewed five-document baseline changes present. The pin-backed research note is `.cache/oracle/verification/operator-method-frontier/OPERATOR_METHOD_PROBE_20261001.md` (SHA-256 `d02c2f2d8f622354f5cf49dbc11d9df183b3407e1fee8a23b1c51478bbf079ef`). Root revalidated its 40-source, six-tool, and five-pin input groups. Entry candidate results and the original name-span RED remain historical evidence; the implementation DoD below is measured against the later frozen source state.

Rollback is one atomic revert of this slice, preserving history and restoring the entry behavior. Do not reset or rewrite history. The compact profile runner, profile IDs, semantic/native production code, and pinned checkout were not changed.

## Implemented scope and ownership

The lexer classifies six equality/relational spellings (`==`, `!=`, `<`, `<=`, `>`, `>=`) in definition-owned header contexts. Existing MethodParser routes parse pin-confirmed nominal operator methods and ordinary named MethodParameters restricted by an existing Path or exact `self`. The existing receiver-result SelfType route remains separate. New parameter Self ownership follows the fixed chain `SelfType → MethodParameter → MethodSignature → receiver-free MethodDef → NominalBody → ModuleDef|ClassDef`; visibility-wrapped, top-level, receiver-parameter, receiver-free result, expression, and instance-variable-parameter cases remain rejected. Validation uses existing parent/ref/slot checks and does not search arbitrary ancestors.

The raw SourceSpan adapter validates complete UTF-8 method-name spelling/width and source ownership before projecting the pin's point name location. It validates the Path/Self parameter colon gap and complete span, rejects clipped-comment gaps, enforces exact Self metadata/owner roles, and maps already-supported `true`/`false` BoolLiteral method bodies with exact bytes/span/value/default metadata. The new slice does not change compact adapters or profile membership, method semantics, name/type resolution, ScalarIR/native production, or nominal inventory behavior.

Changed implementation and focused test paths are:

- `src/adamas_v2/frontend/lexer.cr`, `method_parser.cr`, `nominal_member_parser.cr`, `syntax_node_callable_validator.cr`, and `syntax_tree_validator.cr`.
- `tools/candidate/source_span_pin_normalizer.py`.
- `spec/frontend/lexer_spec.cr`, `nominal_declarations_spec.cr`, `source_span_parser_spec.cr`, `check_operator_method_wire_projection.py`, and the 17 frozen fixtures under `spec/frontend/fixtures/parser_source_span_operator_method/`.
- `spec/native/nominal_declaration_guard_spec.cr` and `spec/semantic/nominal_index_spec.cr`.
- The canonical SDD, this plan, `docs/FRONTIER_SDD.md`, `LANDMARKS.md`, `.gitignore`, and the evidence packet.

## Verification and evidence

All 17 exact whole-source SourceSpan fixtures passed with Complete candidate trees and full ordered pin-AST parity. The raw-wire matrix passed ten exact control wire/fixture comparisons and rejected all 106 metadata, role, spelling, width, source-span, and source-gap mutations. Focused frontend/native/index tests passed 82 examples with zero failures, errors, or pending; the full pinned suite passed 214/0/0/0. The five existing parser profiles retained their fixture IDs and passed at 158/117 (core), 17/13 (functions), 24/12 (source-unit), 34/17 (nominal declarations), and 125 pin nodes/147 references/2 derived assignments (SourceSpan); the separate UInt64 core fixture passed. Format and Python compilation passed. The exact record paths, hashes, bounds, excerpts, and warning classification are retained in the [evidence packet](../.landmark/evidence/operator-method-syntax.json).

The fixtures, comparators, compact profiles, direct focused specs, and full suite used the manifest-pinned Crystal 1.21.1 binary. Canonical SourceSpan comparisons completed under a 180-second outer grace bound and a 120-second child bound; direct focused specs used 120 seconds and the full suite used 240 seconds. Captures were capped at 1 MiB. The full suite and whole-source probe emitted the configured 184-byte linker warning about the absent `-L.../lib/crystal`; it is retained and is not reported as empty stderr.

A fresh parse of the complete 2,628-byte `source_revision.cr` (SHA-256 `76be7bc929b004b8a9c8e3d98c88bc35dd5a3c84da2d3bea8482cd867ab7959f`) returned `Unsupported/UnsupportedSyntax [1550,2628)`, no tree/root, and `prefix_acceptance_inferred=false` (record SHA-256 `0e84f59bbb382e1a786f8043bff2e4eba423ca70c6cb9dd37ef152ef0e787903`). Byte 1550 is `&&` at line 62, column 44. The facade lexes the whole file before parser execution, so this is a lexical stop, not evidence of prefix acceptance or parser acceptance before the token. The earlier `[1492,2628)` colon result and 218-node normalized walk are historical; the latter is unretained. Full ordered SourceRevision pin-AST comparison remains open.

## Residual boundary

Other operator names and grammar placements are not admitted by these fixtures. Receiver parameters, `InstanceVariableParameter : self`, receiver-free Self results, top-level/function Self, operator call-expression changes, semantic method behavior, and complete project/stdlib parsing remain unsupported or unproven. Full Crystal 1.21.1 compatibility, LSP readiness, and S0–S3 self-bootstrap remain open. Refresh the whole-source classification if the source, lexer/parser inputs, pinned compiler, or declared scope changes; a docs-only publication and the resulting atomic slice commit reuse this frozen execution because the relevant bytes and S0 remain unchanged.
