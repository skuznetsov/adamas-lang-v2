# Stored-field flat Path unions

**Status:** VERIFIED within the bounded parser and source-owned public-AST scope described below.

## Frontier

Admit one new annotation position: a typed instance-variable declaration that is a direct member of the final `NominalBody` of a `ClassDef` or `ModuleDef` may use a flat union whose arms are all `Path` nodes:

```crystal
class LexedRevision
  @eof : SourceSpan | RawByteRange
end
```

The change is parser and source-owned AST validation only. It does not infer field values or union semantics, choose storage representation, or enable native lowering/runtime support.

## Boundary at base e208ae3

At base HEAD `e208ae32393cbe8c5512fb333e95d5b1bc80acee`, [`NominalMemberParser#parse_instance_variable_declaration`](../src/adamas_v2/frontend/nominal_member_parser.cr) parsed the field type at `TypeParsePosition::NominalStoredField`. That position admitted existing generic field roots, but [`TypeParser#composition_permission`](../src/adamas_v2/frontend/type_parser.cr) granted no union permission there. The generic-argument permission was separate and did not inherit this authority.

At that base revision, the parser constructed flat ordered `UnionType` nodes. [`SyntaxSourceLayout#valid_union_type_layout?`](../src/adamas_v2/frontend/syntax_source_layout.cr) checked arm order and single-pipe spelling, but accepted broader trivia than this grammar alone proved. [`TypeCompositionOwnershipValidator`](../src/adamas_v2/frontend/type_composition_ownership_validator.cr) routed a `TypeDeclaration` union through the getter owner rule, which expected a `Var` target; it had no stored-`InstanceVariable` route. The existing GenericType field check in [`SyntaxTreeValidator`](../src/adamas_v2/frontend/syntax_tree_validator.cr) established a direct-NominalBody precedent, but its shape-only owner check was insufficient for union authority.

The research note is `/opt/mldata_ssd/adamas-v2/union-instance-restriction-20261018-01/research-note.md`. It was written at an earlier revision. The implementation and verification used base HEAD `e208ae32393cbe8c5512fb333e95d5b1bc80acee` plus the declared feature worktree bytes, bound by the [full input manifest](</opt/mldata_ssd/adamas-v2/stored-field-union-20261018-01/verification-green-06/inputs/full-spec.json>) (SHA-256 `9bbd934f2bf4a5e37f8ea1d8d05a8af04a69e9af8cc2337c2f0032cff6f276da`). The manifest declares 385 repository inputs; it is a declared superset, not a complete process-read closure.

## Admitted and preserved behavior

- The new capability applies only at the root type slot of `TypeDeclaration[InstanceVariable, UnionType]`.
- The union is flat, ordered, has at least two arms, and every arm is a source-owned `Path`. Its pipe separators and arm spans must match the source exactly.
- The declaration is a direct `NominalBody` member, and that body is the final body child of its `ClassDef` or `ModuleDef` owner. Authenticate the nominal source corridor as well as this graph shape; do not rely on the generic-field shape check alone.
- The field spelling, colon, declaration span, and union span must form one exact, single-line declaration. Only the existing horizontal spacing around the colon and pipe is admitted. Newline/comment-separated type forms stay outside this slice.
- Authenticate the nominal opener/header, the ordered direct body-member sequence, every intervening source gap, and the matching nominal `end`. For a nonempty body, the header-to-first-member gap and each gap between members must contain a real LF, CRLF, or semicolon outside comments; the last-member-to-`end` gap may contain complete trivia only. An empty body may also have a trivia-only header-to-`end` gap. This prevents omitted `def`, `if`, declaration, or other source tokens from being hidden by forged member order. Use the complete lexical keyword/trivia inventory to authenticate actual occurrences, so comment text cannot donate a lookalike field, nominal name, or `end`. The owner proof must remain compatible with baseline-admitted nested, generic, abstract, and struct `ClassDef` forms; this is not a top-level-only or public-only feature.
- Keep the existing getter union route unchanged, including currently accepted getter unions beneath Generic roots. Do not make valid getter unions a negative control.
- Preserve single-Path and existing direct GenericType stored fields. This union grant does not flow into `GenericArgument` and does not admit `Array(A | B)`.
- Preserve the existing measured union route for `NominalInstanceVariableParameter`; this slice adds no stored-field authority to parameter or other annotation positions.

## Refusals and non-goals

This slice does not admit grouped union roots, nullable or generic union arms, nested/grouped unions, or newline/comment-separated union separators. It grants no new authority to parameter slots, top-level type declarations, getter/property declarations through the field route, or a `TypeDeclaration` behind a wrapper or method instead of directly in the nominal body. Existing measured `@ivar`-parameter union behavior remains unchanged. Forged owner or source spans must fail public tree validation even when the parser would refuse the corresponding source.

No type resolution, initialization-flow inference, nullability policy, ABI/layout choice, native execution, schema/wire change, or S0/S1/S2/S3 completion claim is part of this contract.

## Source and upstream evidence

At the parser boundary, `TypeParser#parse_scoped` skips horizontal-space and comment trivia around a union pipe; `TokenCursor#ignored_trivia?` does not skip `Newline`. The layout helper can accept broader trivia, so the owner proof must enforce the narrower source grammar rather than treating layout success as parser authority.

The pinned Crystal source snapshot is commit `73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef` (tree `730a7bb495489de56f9d9681e2f6fbcf86d64794`). Its parser builds a Union from pipe-separated type atoms (`src/compiler/crystal/syntax/parser.cr:5137-5148`); parser specs cover `@a : Foo | Int32` (`spec/compiler/parser/parser_spec.cr:1794-1798`), and semantic specs exercise a field union (`spec/compiler/semantic/instance_var_spec.cr:23-41`). These upstream facts motivate the syntax slice; they do not establish Adamas typing or layout behavior.

## Falsifiers and definition of done

The first RED is the positive field above: before implementation, it should be tree-free `Unsupported`; after the slice, it must be `Complete` with exact `TypeDeclaration`/`InstanceVariable`/`UnionType` ownership, ordered `Path` arms, and byte-exact field, arm, and separator spans.

Focused controls must preserve single-Path and GenericType fields, the existing measured `@ivar`-parameter union route, and existing direct/generic getter unions; refuse grouped roots, `A? | B`, `Array(A | B)`, malformed/double pipes, newline/comment separators, and non-direct stored-field owners. Public `SyntaxTree` construction must reject retargeted/transplanted declarations and reordered or substituted arms. The well-shaped owner-corridor controls—omitted nested `def`/`if` source, a field donor under a real nominal owner, and a nonempty header/member gap without a statement separator—must reach and fail the dedicated owner proof. An all-comment nominal forgery or malformed target/arm geometry may be rejected earlier by public validation; those cases are not claimed as helper-specific controls. In every case, rejection at public tree construction is the requirement.

The focused five-spec gate passed 101 examples, and the nine-path formatter check passed. The frozen full roster passed 184 unique `.cr` specs / 2,287 examples with zero failures, errors, or pending examples. Root's independent source/owner review was ROBUST within the stated parser and public-AST scope, including hidden `def`/`if` source, comment-donated fields, missing statement separators, and preservation of getter and generic-argument boundaries. The run reports unchanged hashes for all 385 declared repository inputs.

The completed invocations were `/opt/homebrew/Caskroom/miniconda/base/bin/python3.12 -I -B -S /opt/mldata_ssd/adamas-v2/stored-field-union-20261018-01/verification-green-06/run_stored_field_union_gate.py green-focused` and `/opt/homebrew/Caskroom/miniconda/base/bin/python3.12 -I -B -S /opt/mldata_ssd/adamas-v2/stored-field-union-20261018-01/verification-green-06/run_stored_field_union_gate.py full-spec`.

Evidence: [focused report](</opt/mldata_ssd/adamas-v2/stored-field-union-20261018-01/verification-green-06/reports/green-focused.json>), [format receipt](</opt/mldata_ssd/adamas-v2/stored-field-union-20261018-01/verification-green-06/steps/green-format-check/step-result.json>), [focused receipt](</opt/mldata_ssd/adamas-v2/stored-field-union-20261018-01/verification-green-06/steps/green-focused-spec/step-result.json>), [full report](</opt/mldata_ssd/adamas-v2/stored-field-union-20261018-01/verification-green-06/reports/full-spec.json>), [full receipt](</opt/mldata_ssd/adamas-v2/stored-field-union-20261018-01/verification-green-06/steps/full-spec/step-result.json>).

This evidence decays if the parser's trivia policy, nominal source layout, owner-validation order, pinned Crystal source revision, or declared feature inputs change; refresh the focused falsifiers and full gate before reusing the claim. This result does not establish typing, union semantics, storage layout, native execution, LSP behavior, full Crystal compatibility, complete process-read closure, or S0/S1/S2/S3 bootstrap.

## Implementation and rollback boundary

The implementation seam is [`type_parser.cr`](../src/adamas_v2/frontend/type_parser.cr) for caller-specific root-union permission. [`type_composition_ownership_validator.cr`](../src/adamas_v2/frontend/type_composition_ownership_validator.cr) delegates the direct stored-field route to [`stored_field_union_owner_validator.cr`](../src/adamas_v2/frontend/stored_field_union_owner_validator.cr), wired through `SyntaxTreeValidator`. The owner validator reuses the complete lexical keyword/trivia inventory, initializes keyword sets lazily, and caches the nominal-owner corridor proof. Its source check enforces the declaration and pipe spacing above and the required statement separators for nonempty nominal bodies. Keep the dedicated stored-field owner diagnostic; do not let the generic getter route authorize this union. Do not change the AST enum, producer, schema, generic-argument permissions, or getter authorization.

If the owner/source proof cannot distinguish a direct stored field from a comment-donated or hidden-owner forgery, keep the parser grant refused and revert only this slice's permission, owner rule, and tests.
