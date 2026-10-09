# Direct-self Generic annotation implementation plan

Status: **VERIFIED within the exact syntax/owner/composition/refusal and gate scope recorded below.** Format20, focused parser/owner21, native fail-closed19, and full public14 passed on tested working-tree bytes over base HEAD `5f30e9e52c963c6c75a512feae608c662c33fa49`. The atomic commit containing this plan records those tested implementation bytes; the original gate receipts retain their base HEAD. The postcommit 107-member census remains outstanding. No Pin parity or Generic lowering is claimed.

## Goal and change risk

Admit applied Generic syntax in two direct-self method annotation slots: an ordinary typed parameter restriction and the final explicit result. The change is CAUTION because it expands parser and syntax-tree admission; the owner proof and negative controls limit the authority. Rollback is one atomic feature commit containing implementation, guards, SDD, and plan; revert that commit if the gates fail after integration.

## Exact ownership

The implementation and design patch contains these 20 paths:

- Source: src/adamas_v2.cr; src/adamas_v2/frontend/type_parser.cr; src/adamas_v2/frontend/method_parser.cr; src/adamas_v2/frontend/nominal_member_parser.cr; src/adamas_v2/frontend/direct_self_nominal_method_owner_fact.cr (new); src/adamas_v2/frontend/direct_self_nominal_method_owner_validator.cr; src/adamas_v2/frontend/receiver_method_generic_annotation_owner_validator.cr (new); src/adamas_v2/frontend/syntax_tree_validator.cr.
- Specs: spec/frontend/generic_type_syntax_spec.cr; spec/frontend/generic_type_guard_spec.cr; spec/frontend/union_type_guard_spec.cr; spec/frontend/generic_receiver_method_type_owner_guard_spec.cr (new); spec/frontend/method_header_spec.cr; spec/native/native_slice_spec.cr.
- Candidate source binding: tools/candidate/source_closure_candidate_schema.py; tools/candidate/source_closure_candidate_schema_v1.json.
- Durable design: docs/RECEIVER_GENERIC_ANNOTATION_SDD.md; docs/RECEIVER_GENERIC_ANNOTATION_IMPLEMENTATION_PLAN.md; docs/METHOD_HEADER_SDD.md; docs/TRAILING_PARAMETER_COMMA_SDD.md.

The source root requires both new private modules before their consumers. TypeParser adds only ReceiverMethodParameter and ReceiverMethodResult, with Generic-root admission and composition TypeCompositionPermission::None at the roots and recursively nested Generic arguments. Its existing NominalMethodParameter root policy remains None and its child policy remains Measured. MethodParser receives separate receiver-only positions with Default defaults; the direct nominal def path supplies them, while visibility wrappers do not. Existing receiver-free and IsA parser policy stays unchanged.

DirectSelfNominalMethodOwnerFact factors the exact source shell and final ClassDef/ModuleDef NominalBody checks. It contains slot identities only. Authentication runs after SyntaxTreeValidator has checked the current immutable arena, revision, refs, parent map, reachability, and spans; its integer bounds are not arena/revision authentication. Consumers mint a fresh fact from current nodes and the current parent map. The receiver-generic validator checks only an ordinary parameter restriction or the final result, plus ordered positional Path/Generic/Nilable shape. It does not grant parser capability or rescan source. The existing DirectSelfNominalMethodOwnerValidator keeps its Path/Nilable/Self signature policy for IsA.

SyntaxTreeValidator deduplicates successful outer Generic-root validation in a Set local to that validator and clears it at the beginning of every validate! call. It shares no cache across invocations, nodes, or revisions; failed checks are not cached. No performance or LSP claim follows.

## RED-first and implementation order

1. Baseline RED is complete. The parameter and result public-parser examples ran independently under the pinned Crystal 1.21.1 with the fixed private environment, one job/thread, 120 seconds whole time, at most 115 seconds child time, 5 seconds post reserve, and combined raw-output cap of 1 MiB. Each returned exactly 1 example, 1 expected failure, 0 errors, 0 pending, at `UnsupportedSyntax` on the Generic opening parenthesis. The input-closed runner bound 2,404 logical gate.snapshot rows, including 2,398 unique physical paths due six aliases. Preserve that gate snapshot contract. An earlier setup-invalid attempt and a missing-output-parent setup stop are not parser evidence; the later two valid child records are the RED evidence.
2. The exact bounded implementation is integrated. Do not add constructors, value-expression generic applications, Pin projection/parity, specialization, generic lowering, or LSP changes. Two old receiver-Generic denials in `method_header_spec.cr` failed in parser gate20; root reviewed them as superseded controls because their single-line and final parameter-comma header layouts were already admitted. They are now Complete controls with receiver, signature, parameter, and result span assertions. Other malformed-comma, CRLF/comment, defaults/untyped/ivar/visibility/Union/Grouped/SelfType denials remain.
3. The exact 14-path format20 gate passed with exit 0 and no output. Focused parser/owner21 passed 149 examples with 0 failures/errors/pending. Native19 passed 38 examples with 0 failures/errors/pending. Full public14 passed its selected 83-spec roster: 1,287 examples with 0 failures/errors/pending. The focused suite includes both positive parser cases; malformed slot/owner/source and grant-leakage guards; and receiver-free Generic, ivar, ordinary-union, and IsA preservation cases. Native independently sees syntax-Complete receiver Generic parameter and direct/Nilable(Generic) result methods, then refuses them with existing diagnostics and no emitted/native program artifacts.
4. Bounded `git diff --check` and review of the exact owned diff passed on the integrated uncommitted source state. Any later feature-byte edit invalidates the gate lineage and requires rechecking before commit.
5. The atomic feature commit containing this plan records the tested implementation bytes; the original gate receipts retain their base HEAD.
6. From that clean commit, enumerate and bind a new 107-member source-closure manifest because the two new reachable modules expand the historical 105-member roster. Run the fresh postcommit census as a separate evidence step; do not reuse the old 105-member manifest.

## Verification records

The reviewed input-closed gate records are the authoritative argv, roster, input closure, and raw-output bindings; do not substitute unrestricted shell commands or regenerate a roster from current globs:

- Format20: `.cache/oracle/verification/owner-static-method/test-gate/runs/owner-static-format-20261008-20/record.json` (14 exact `.cr` paths).
- Focused parser/owner21: `.cache/oracle/verification/owner-static-method/test-gate/runs/owner-static-owner-20261008-21/record.json` (nine selected specs; 149 examples).
- Native fail-closed19: `.cache/oracle/verification/owner-static-method/test-gate/runs/owner-static-owner-20261008-19/record.json` (one spec; 38 examples).
- Full public14: `.cache/oracle/verification/owner-static-method/test-gate/runs/owner-static-full-20261008-14/record.json` (explicit 83-spec roster; 1,287 examples).
- Diff hygiene: `git diff --check` passed after the docs/evidence update; no feature source/spec/schema bytes changed after the gates.

All four gate records bind the pinned Crystal 1.21.1 toolchain, reviewed bounded runner, and their exact input snapshots. They report stable inputs, no timeout, and no output-cap event. The focused/native records retain the known nonfatal pinned-linker warning; see the evidence packet for raw stream digests and exact receipts.

## Definition of Done and falsifiers

The syntax gate is satisfied only if both public examples become Complete with exact GenericType/NilableType structure and ordered source spans; wrong final-result slot, non-self receiver, wrong nominal owner, visibility wrapper, and relocated source are rejected; union/grouping inside receiver Generic arguments and other denied contexts remain tree-free Unsupported. Receiver-free generic/predicate behavior is preserved, including IsA Path-only targets. The explicit receiver result remains required, and defaults, Self-in-Generic, ivar parameters, and untyped parameters remain denied.

Native guards run only on independently syntax-Complete inputs. Generic parameters remain UnsupportedSyntax; direct Generic and Nilable(Generic) zero-parameter results remain InvalidType. Each refusal must have a source-bound range and no emitted/native program artifact. This slice implements no generic lowering. The strongest failure is a parser grant escaping the exact owner/slot or composition boundary; the forged-owner, wrong-slot, source-relocation, union/group, visibility, and native refusal controls directly attack that risk.

No six-inventory-file completion, Crystal 1.21.1 compatibility, full source closure, Pin parity, native execution support, bootstrap progress, or LSP latency claim follows from these gates. The two independent baseline REDs, format20/focused21/native19/full14 gates, and final diff hygiene passed on their bound inputs. The atomic commit containing this plan records the tested implementation bytes and retains the receipts' original base HEAD; only the fresh 107-member postcommit census remains outstanding. The current-state documentation/evidence patch adds `FEATURES.md`, `LANDMARKS.md`, `docs/SOURCE_CLOSURE_ALL105_SDD.md`, `docs/SOURCE_CLOSURE_QUALIFICATION_PLAN.md`, and `.landmark/evidence/receiver-generic-annotation.json`, making the overall exact feature roster 25 paths.
