# Trailing parameter commas: implementation plan and gate record

Status: **VERIFIED only** for the bounded optional-final-comma syntax and consumer behavior stated in the [SDD](TRAILING_PARAMETER_COMMA_SDD.md) and [evidence packet](../.landmark/evidence/trailing-parameter-comma-syntax.json). The checks below ran against the packet's dirty working-tree snapshot based on HEAD `d64f43364aee636244eac02ebdcdac7cadf3c326`; this HEAD does not contain the implementation commit.

## Scope, ownership, and rollback

The change admits one optional final comma after one or more parameters in already admitted parenthesized nominal method parameter lists. It preserves parameter order and flags, the owned close, existing source spans, newline policy, defaults and parameter kinds, receivers, nominal ownership, and default-deny behavior. The comma adds no AST node.

The producer implementation surface is limited to `src/adamas_v2/frontend/method_parser.cr`, `src/adamas_v2/frontend/syntax_node_callable_validator.cr`, and `tools/candidate/source_span_pin_normalizer.py`. The independent positives and preservation controls live in `spec/frontend/trailing_parameter_comma_spec.cr`; scoped adversarial guards live in `spec/frontend/method_header_spec.cr`. The new captured AST fixtures and provenance are kept separate from the 15 immutable predecessor method-header fixtures. No production module or capture-cap change was introduced.

Risk was **CAUTION** because the grammar is consumed by multiple parsers/validators. The local rollback is one atomic feature commit or revert; no history rewrite or remote operation is part of this evidence packet.

## Gate record

| Gate | Observed outcome |
| --- | --- |
| Crystal 1.21.1 pin boundary | 22 rows: 19 accepted / 152 AST nodes and 3 `SyntaxException` rejections; stable 132-file snapshot. Eleven rows measure the target combinations; two rows are preservation controls; six other accepted combinations remain outside. |
| Public RED | 13 examples: 11 intended unsupported-to-complete behavior failures, 0 errors, and 2 passing preservation controls. |
| Focused specs | 206 examples; 0 failures, errors, or pending. |
| Formatter | Pinned formatter check passed with stable bound inputs. |
| Full suite | Full **Adamas v2 spec suite**: 481 examples; 0 failures, errors, or pending. This is not upstream Crystal's test suite. |
| Candidate status and AST | Across attempt `-03` and its fixed six-control continuation, 65 relevant checks succeeded across two captures. The `-03` record preserves 59 successful children and one obsolete v1-27 recipe failure; its 22-row partition is 13 `Complete` / 6 `Unsupported` / 3 `Rejected`. Root's offline exact comparison matched 28 candidate wires to pin ASTs (220 pin nodes / 387 candidate references). The continuation passed on stable 344-input snapshots, reusing the 59 children and recording the six omitted controls with expected exits `0,0,0,0,1,1`. This is not a 66/66 passing batch: the stale v1 route remains a preserved failed invocation. |
| Schema and prior-owner compatibility | Current v2-39 matrix: 39 checks, 22 oracle/AST, 12 `Unsupported`, 5 `Rejected`. All 27 prior generic-v1 source/name rows remain; two expectations (`ivar_type_caller`, `getter_type_caller`) were intentionally promoted by the earlier owner feature. Ten historical v1 fixtures (90 pin nodes) and 18 historical v2 fixtures (157 pin nodes), plus two typed controls and three owner controls, reused immutable wires; both schema-pair output streams matched. Legacy43 default/explicit comparator parity passed. The no-`Def` omitted/default normalizer output matched explicit `legacy-v1`; shared-`Def` controls were rejected under both defaults. |
| Fresh source closure | 50 sources / 521,405 bytes / 54 local edges / 7 external edges / 5 external names; pin 50 `Accepted`, candidate 1 `Complete` / 49 `Unsupported`. Against the method-header predecessor: 0 status changes, 0 phase changes, 8 first-diagnostic changes, 2 source identity changes. All 50 whole-source projections and parity remain open. Existing source/time/output caps are unchanged. |

The continuation record is `.cache/oracle/verification/trailing-parameter-comma-implementation/preparation/runs/trailing-parameter-comma-controls-20261003-01/record.json` (SHA-256 `295835658eb50404832c6c6fba0421dd2f0bbea683cd51d6aed6e3d88d95463f`). Attempt `-03` and all earlier records remain indexed in the packet; none is overwritten or reclassified as a pass.

## Preserved setup and obsolete-route failures

The first two observer attempts stopped before a candidate grammar observation: `-01` lacked a serializer case for the newly supported untyped `MethodParameter`; `-02` failed to compile because `puts JSON.build do` did not pass a block to `JSON.build`. The later `-03` capture reached the stale `nominal-generic-types-v1-27` child after 59 successful children. That child is obsolete because current v2-39 deliberately promotes `ivar_type_caller` and `getter_type_caller` under the separate generic-owner feature, while the v1 serializer suppresses those generic `TypeDeclaration` owner forms. These are preserved setup/superseded-route failures, not trailing-comma RED evidence or regressions.

## Admitted boundary and stop rule

The new comma is legal only after a nonempty, fully parsed list and before exactly one owned close. Validator and normalizer require horizontal trivia before it, then apply the already admitted after-comma gap. Without a comma, the predecessor LF-before-close rule remains. A newline before the comma, doubled separators, comments/CRLF expansion, empty-list commas, default/untyped/`@ivar` header LF expansion, and unmeasured receiver combinations remain outside.

The residual evidence limits are explicit: typed receiver plus LF after its final comma has no separate pin/AST row; the real-tree guard checks do not establish arbitrary-wire authenticity; source closure is a census, not whole-file AST parity. The same-lineage adversary verdict is **ROBUST** only within the measured optional-final-comma boundary, with root independently authenticating the underlying records. No general Crystal/stdlib compatibility, runtime, LSP, generic semantics, or bootstrap claim is made. Any next grammar increment requires a separate pin-only falsifier and scoped review.
