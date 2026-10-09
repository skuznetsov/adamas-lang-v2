# Typed local declaration implementation plan

This plan records the implementation of the approved boundary in [the typed-local SDD](TYPED_LOCAL_DECLARATION_SDD.md). Its source base is C HIR commit `6944813e8dd21d2cb9f27e44d4b7cffba15463b9`. The paired baseline RED is the historical v4 receipt at `2638d7cada89a525f250ef7322e1428e36366b2b`; it is not to be rerun or presented as post-change verification. The implementation and final gates are complete on the exact tested source/spec/gate bytes, with schema source bindings separately authenticated; the atomic commit containing this plan records those implementation bytes and the accompanying documentation while each receipt retains its original base HEAD.

## Ownership and scope

The bounded integration roster has 19 paths:

- Parser/type/tree: `src/adamas_v2.cr`, `src/adamas_v2/frontend/parse_session.cr`, `parser.cr`, `parser_types.cr`, `syntax_node.cr`, `syntax_node_declaration_validator.cr`, `syntax_node_shape_validator.cr`, `syntax_source_layout.cr`, `syntax_tree_validator.cr`, and `type_parser.cr`.
- Focused collaborators: `src/adamas_v2/frontend/typed_local_declaration_parser.cr` and `typed_local_declaration_ownership_validator.cr`.
- Guards: `spec/frontend/typed_local_declaration_spec.cr`, `typed_local_declaration_owner_guard_spec.cr`, `typed_local_candidate_wire_spec.cr`, and `spec/native/typed_local_declaration_lowering_guard_spec.cr`.
- Existing schema and gate: `tools/candidate/source_closure_candidate_schema.py`, `source_closure_candidate_schema_v1.json`, and `owner_static_method_gate.py`.

The gate change adds only a `typed-local` focused mode and its CLI choice. Preserve the existing `project-hir` mode, its selection, and all gate closure, supervision, environment, timeout, raw-output-cap, and no-clobber behavior. The typed-local focus selects these 13 specs: the four new guards; `spec/semantic/project_hir/project_hir_call_binding_spec.cr`; and the existing generic receiver-method owner, generic annotation owner, generic type syntax, generic type, union type, generic ivar, `IsAPredicate`, and assignment-brace guards. The Crystal formatting roster is the exact 16 changed Crystal source/spec paths reviewed in the scratch selection. The full mode discovers the complete live public spec roster; do not freeze a count in this plan.

No other production behavior is in scope. In particular, do not alter native lowering, generic specialization, `TypeDeclaration`, existing receiver-method/`IsAPredicate` policy, the assignment grant, corpus, normalizers, or historical capture packets. Refresh only the two existing `SyntaxNodeKind` domains and already-present source bindings/citations needed for the changed bytes, including the combined main file. Preserve C's three HIR requires and its packet unchanged.

## Implemented boundary

1. Preserve REDv4 and both later focus receipts as historical evidence. Focus01 had two intended spacing failures and one invalid owner-fixture setup failure (`def standalone` lacked `()`); that third failure is not owner-guard evidence. Focus02 corrected only the fixture and produced 146 examples with exactly the two spacing failures, zero errors, and zero pending. Its space, tab, and tab-without-pre-colon-space controls and ownership fixtures passed. The focus02 RED localizes the parser and same-width constructor gaps for `value :Int32 = 1`.
2. Add `TypedLocalDeclaration` and a local type-parser position, retaining `TypeCompositionPermission::None`; accept only source-authentic `Path` or one `NilableType(Path)`. For typed locals only, require ASCII space or tab after `:`; keep pre-colon spacing optional and preserve the existing `=` gap behavior.
3. Keep lookahead/direct-slot routing in `ParserRun`; move declaration parsing and binding work to `TypedLocalDeclarationParser`. Preserve freshness and self-initialization behavior. The initializer callback receives no assignment brace grant.
4. Validate exact declaration shape/source and direct receiver-free nominal method ownership after the existing tree, topology, and reachability checks. Reuse the existing owner validator without minting a transferable fact or adding a broad scan.
5. Add public parser, constructor, serializer, and native lowerer refusal guards. The serializer test verifies JSON emission only, not deserialization or the Python consumer. The lowerer test targets the syntax-complete declaration and establishes fail-closed refusal only. Keep the current tree-free `IsAPredicate` initializer denial.
6. Add the node to the two existing schema enum domains and refresh current source bindings/citations without changing schema identity or other schema contracts. Add only a `typed-local` gate mode and its 13-spec selection; preserve `project-hir`.

## Verification record

Root independently authenticated the final records and the shared 2,417-row input snapshot. The gate base HEAD is `6944813e8dd21d2cb9f27e44d4b7cffba15463b9`; tested implementation inputs stayed stable throughout the final sequence. No caps, timeouts, errors, or pending examples were reported. The SDD, plan, feature index, and landmarks are documentation closure written against these receipts, not additional test inputs.

| Gate | Observed result | Receipt SHA-256 | Pre-child SHA-256 |
| --- | --- | --- | --- |
| Format, exact 16 Crystal paths | Exit 0; zero output; stable inputs | `390318f668f2ccd26fa9dbafc6f4927727a25941cd5699de66e32ef6a78f4406` | `f7be3ec7f84b80d5b6aead4b155b01d9ed5f8684ba8e315480163953cc16d870` |
| `typed-local`, exact 13-spec focus | 146 examples; 0 failures, errors, pending | `b6d1baf68a47449b60d683bde5eed14b4f959054ede504e47cdcb0ab0b379a5d` | `10169820062d205c31185fc33af7cf6787218189995ef98f0d9b3c482efbb5dd` |
| `full`, dynamically discovered public suite | 89 specs; 1,337 examples; 0 failures, errors, pending | `f6cff202929408481ca4ae54e9a1e0e3ba936de4a22f61b82379b70f043de67b` | `b879496f3c578de98bf39b4b92aa67806ce5279cc6aaf73f0cd4118e34242366` |

All three runs bound snapshot `f95fdf3e09d228717a5b35db7c0b2d1ec675e0582f7e7d974358c62aab52de64`. The focused set includes the Project HIR regression; full discovery includes the live public suite. The formatter-only correction before the final gates removed two excess blank lines from `typed_local_declaration_owner_guard_spec.cr` and made no behavioral change; its before/after source hashes are recorded in the SDD. Earlier formatting failures and the focus01 fixture error are preserved as history, not counted as final passing evidence.

## Remaining frontier

The next falsifier is a fresh caller-bound compiler-source census and current-roster candidate replay after the atomic commit. Manifest12 at `93c278b30eaa9bb9dac169e8be3ab885abd68861` predates A, C, and this slice; its 107 members and 142 edges are historical, not expected next counts. Observe and replay the actual roster without fixed all-105 helpers or parity promotion. After that, separately specify a public cross-unit nominal scalar native RED. The scratch proposals for those steps are unexecuted and are not evidence of native typed-local execution or HIR generalization.

Stop on the first substantive failure, preserve its exact receipt and raw output, and do not widen the selection or relax the boundary. Source/spec/schema/gate changes after a successful gate invalidate the corresponding tested-byte snapshot and require fresh verification. Keep all gate receipts bound to their original base HEAD; an eventual atomic commit records the implementation bytes but does not rewrite receipt provenance.

## Adversary and rollback

The strongest counterexamples are brace-grant leakage from assignment to typed initialization, forged or relocated declaration nodes, wrong method/nominal ownership, suffix-bearing targets, and type-root escape through `Self`, grouping, unions, nested nilables, or generic applications. Distinguish early global validator refusals from the new helper's owner checks. A valid `IsAPredicate` initializer remains excluded by the present owner corridor and must not be silently admitted.

Before commit, remove only this feature's exact owned paths if the implementation is rejected; preserve A/C work and all historical evidence. After commit, rollback is the single atomic typed-local commit. No native generic lowering, LSP/performance, Pin parity, S1, or full Crystal compatibility claim follows from these gates.
