# Generic types on nominal instance-variable parameters

**Status: VERIFIED within the measured syntax and four exact AST projections.**
The scoped adversary review was ROBUST; focused, regression, full-suite,
format, and current 57-source status gates passed. This does not close full
Crystal 1.21.1 language/stdlib compatibility or the `S0 → S1 → S2 → S3`
bootstrap goal.

## Admitted contract

The parser admits a recursively nested positional `GenericType` restriction on
an `@ivar` parameter in a direct, receiver-free nominal `MethodDef` under the
final `NominalBody` of a `ClassDef` or `ModuleDef`. The method name is not part
of the rule: the measured `build` method is admitted alongside initializer
forms. Nullable suffixes inside nested Generic arguments are included, such as
`Array(Array(Int32?))`.

The `InstanceVariableParameter` has exactly one restriction child and no
default when that restriction contains a Generic. Existing `Path` and
`NilableType` defaults remain unchanged. A Generic-containing IVar default is
rejected as source-level `Unsupported` at the authored `=` before any tree is
published. Permission is reset between parameters and does not widen ordinary
`MethodParameter` or other type slots.

The final-tree owner proof is a direct receiver-free method in the final
Class/Module nominal body. Receiver-bearing methods and methods reached through
private/protected wrappers do not inherit this Generic-parameter permission.
Generic arguments remain positional; Union and Grouped composition within
this IVar Generic corridor remains denied. This is syntax admission, not type
resolution or type checking.

## Representation and consumer boundary

Crystal 1.21.1 represents an IVar parameter as an ordinary argument plus a synthetic `Assign(InstanceVar, Var)` in the method body. The candidate parser retains an `InstanceVariableParameter`; the measured normalizer reconstructs the pin's synthetic assignment for projection. Four normalized candidate/pin trees matched on node kind, child order, spans, and assignment geometry (56 pin nodes, 66 candidate node references, 328 source bytes). No metadata is stripped from a parsed tree to make it match. Existing native consumers remain fail-closed for Generic IVar parameters; the native guard uses an actual source-authored Generic IVar donor and confirms no artifact is published.

The feature does not add Generic resolution, inference, specialization,
runtime type behavior, field lookup, layout, ABI, native lowering, or code
generation. It does not establish arbitrary serialized-wire authenticity or
whole-source AST parity.

## Captured evidence

The stable capture state is based on HEAD
`4151250a8ded621df9f15c2f86b3ed3d998820cb` plus the bound working-tree
changes. The V4 admission binding froze 1,910 physical input identities and
the 57 production sources (619,345 bytes; maximum member 43,966 bytes).
Admission is measured against pinned Crystal 1.21.1 commit
`73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef`.

| Gate | Observed result |
| --- | --- |
| Public RED | 12 examples; 5 intended failures; 0 errors or pending. This is the pre-implementation behavioral RED, not a setup failure. |
| V4 status capture | 18 pin Accepted; candidate 4 Complete / 14 Unsupported; no observer errors. All seven selected production witnesses advanced beyond their Generic-annotation barrier, each stopping at a later Unsupported barrier. |
| V4 full-AST capture and projection successor | Four normalized pin/candidate trees matched (56 pin nodes, 66 candidate references, 328 source bytes); five synthetic IVar assignments were reconstructed in the pin projection. Selector, owner, Generic-default, recursive-child, and source-name guards passed. |
| Public focused and guard specs | 12 + 13 examples; 0 failures, errors, or pending. The guard run includes the actual Generic IVar native fail-closed case. |
| Existing regressions and full suite | Relevant regression: 406 examples; full suite: 769 examples; both 0 failures, errors, or pending, with stable inputs. |
| Format | Eight declared targets; exit 0, stable inputs, empty streams. |
| Fresh 57-source closure | Pin accepted all 57; candidate 4 Complete / 53 Unsupported. `source_span_syntax_payloads.cr` remains Complete; all seven selected production witnesses advanced from their prior Generic-annotation barrier to a later Unsupported point. Full-source projection and parity remain open for all 57. |

The V4 status record is
`.cache/oracle/verification/generic-ivar-parameter-design/preparation/admission-v4/runs/generic-ivar-status-20261005-04/record.json`
(SHA-256 `382f29102edb2e715131bcc7539e2ee5a1f6337a4086e46d8af231c15755786c`).
Its full-AST record is
`.cache/oracle/verification/generic-ivar-parameter-design/preparation/admission-v4/runs/generic-ivar-full-ast-20261005-04/record.json`
(SHA-256 `cafadda633755d4ecdbee18c3864020f86668549323667511819fee510767853`).
The projection successor record is
`.cache/oracle/verification/generic-ivar-parameter-design/preparation/projection-green-v1/runs/generic-ivar-green-20261005-02/record.json`
(SHA-256 `9eb1df54e72ec9c67810529e42a997791ad3714e6375261ab570b127be1e018a`).
It consumes the immutable V4 candidate wires with the post-capture checker
SHA-256 `1f6ca9790c329edf2a47c89104e085a0d33b99ecc035b370cea273d2ad635815`;
the checker successor is not retroactively claimed as part of the V4 capture
binding.

The final format record is
`.cache/oracle/verification/generic-ivar-parameter-design/preparation/format-check-v1/runs/generic-ivar-format-check-20261005-01/record.json`
(SHA-256 `62bd7da61c5604c2f162518ffa8c9d6fdbae8748108fab59203814afce0d3c5a`).
The bounded ROBUST verdict covers the measured syntax, the four captured
projection pairs, the selected source-authentic owner/default/composition
guards, and the tested native fail-closed consumer only.

The fresh source-closure result is
`.cache/oracle/verification/union-type-design/preparation/source-closure/runs/generic-ivar-closure-20261005-01/baseline-20261005-01/source-closure-result.json`
(SHA-256 `f8b4b8895ec5ddea13e8207f2af5c0805b4d4ff1b120cc002a5cbdbfe0da26e5`).
Its manifest file SHA-256 is
`cc1794792daa8f8dff38f2ed166e919a7a4825fc29f44e40b0e8bc62e99308c5`,
internal manifest SHA-256 `fc17da08f042651198f6d7361d2608600ecb5dad53f20e78c98ff51bb2043534`,
and closure SHA-256
`4a68645a4b1a75c8ba49040d61d62b9c29e8b3bc978d7ae699de95efbe943a71`.
It is a status-only closure result; all full-source AST projection and parity
fields remain open.

The V4 SDD and plan were snapshotted before capture at
`.cache/oracle/verification/generic-ivar-parameter-design/preparation/admission-v4/docs-pre-capture-20261005-01/`.
Their snapshot hashes are respectively
`c41e657eb0d635a23c72cfc8f9fa50fe4b21cd675c82baa6d804ba5e046ffeea` and
`be9dc609c1ac026eee402637c6ef882273e41fe8d5e754563304a144da7df5e2`.
This publication updates those documents after capture; the predecessor
copies preserve the exact document lineage and the capture records remain
immutable.

Earlier failures are retained as history, not promoted to behavior evidence.
Admission-v2 stopped at a pin link-setup failure before emitting cases. The
first V3 full-AST projection stopped on an emitter schema mismatch (absent
optional fields encoded as `null`); no comparison was produced. V4 uses the
existing optional-field omission convention. The public RED above is the
behavioral falsifier; compile/setup failures are not counted as RED.

## Remaining frontier and falsifiers

The first current Unsupported source row is the suffix of `src/adamas_v2/frontend/source_revision.cr`, Unsupported range `[2594,2628)` with diagnostic “source suffix is outside the parser slice.” In `src/adamas_v2/semantic/nominal_inventory.cr`, the current suffix `[2266,7155)` is also Unsupported. These later barriers are separate grammar work, not a reason to widen this Generic-parameter slice.

Reopen this slice if the non-`initialize` method stops matching the pin, a
Generic IVar default publishes a tree or fails to stop at its `=`, ordinary
parameter facts leak across the IVar caller, a denied owner is admitted, any
of the five synthetic assignments or source spans differ, or an existing
Path/Nilable default changes. Rebind and rerun affected gates when a production
source, relevant spec, projector/checker, pinned Crystal source/compiler, or
source-closure profile changes.

The full goal remains compatibility with the complete Crystal 1.21.1 language
and standard library, then self-hosting through `S0 → S1 → S2 → S3`. These
bounded gates establish neither goal.
