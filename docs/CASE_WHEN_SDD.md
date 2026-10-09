# Case/When syntax SDD

**Status: VERIFIED at the bounded syntax, owner-validation, exact-projection, preservation, and fail-closed consumer scope recorded in the [evidence packet](../.landmark/evidence/case-when-syntax.json).** This slice admits syntax and a validated tree shape; it does not implement Case semantics.

## Admitted behavior

The parser accepts the measured ordinary `case <subject>` form in a direct method-body statement slot only when its receiver-free `MethodDef` is a direct member of the final `ClassDef` or `ModuleDef` `NominalBody`. In this recorded receiver-free baseline, receiver-qualified methods and private/protected method wrappers are excluded. The bounded direct-self extension is documented separately in [DIRECT_SELF_CASE_SDD](DIRECT_SELF_CASE_SDD.md). The Case has one or more source-ordered `when` arms and an optional final `else`. A `when` arm has a nonempty condition list and a nonempty body; an `else`, when present, has a nonempty body. The measured subject forms include a bound assignment subject. Conditions may use the measured comma/newline layout. A Case may nest recursively in a `when` or `else` body, and the following sibling statement remains outside the enclosing Case span.

The 14-row candidate crosswalk is **5 Complete / 8 Unsupported / 1 Rejected**. Five rows have exact pin-AST projection; the other rows remain status observations, not syntax or AST claims. The initial proposed 6/7/1 split was corrected: `if_unless_return_preservation` is still `Unsupported` because its exact source contains an explicit `else` outside the existing If/Unless corridor. The separate no-else If/Unless/Return control passes, and the immutable source and pin observations remain unchanged.

## Tree and ownership contract

The candidate uses a checked wrapper bridge:

- `Case` owns the required subject, ordered `WhenArm` children, and optionally one final `ElseArm`; `end_span` identifies the closing `end`.
- Every `WhenArm` has exactly `[WhenHeader, WhenBody]`. The header owns ordered condition references and ends at the final condition. The body owns ordered direct statements.
- `ElseArm` begins at the exact `else` keyword, records that keyword in `name_span`, and owns ordered direct statements.

The explicit Case schema projects this structure to the pinned Crystal `Case` and `When` representation, including exact fields, source coordinates, child order, and preorder IDs. It checks the pin AST; the five current candidate wires are not a general authenticity proof for arbitrary serialized input.

For this baseline, Case admission is limited to direct statements in receiver-free `MethodDef` nodes that are direct children of the final `ClassDef` or `ModuleDef` `NominalBody`, plus recursively nested Case statements in `WhenBody` and `ElseArm`. Receiver-qualified methods and methods behind private/protected wrappers are excluded here. The owner validator rejects Case under `If`, `Unless`, call-block bodies, assignment/RHS or value positions, and declaration/type slots. Empty bodies, subjectless Case, same-line `then`/semicolon forms, `case/in` and mixed pattern mode remain outside this slice. The measured explicit-else If/Unless source remains unsupported; no general claim about these syntactic families follows.

## Verification boundary

The pinned Crystal 1.21.1 observation contains 14 rows (11 Accepted, 3 Rejected; 167 pin nodes). Five candidate wire captures project exactly to the five immutable positive pin ASTs (79 pin nodes, 131 candidate references, six Case nodes and nine When nodes). Eighteen source-backed projection/owner mutations reject. Focused specs, formatting, the full Adamas v2 spec suite, and the bounded source-closure capture pass at the packet's recorded snapshots. The closure has 52 production members; only two candidate rows are Complete, and all 52 full-source projections and parity remain open.

No pattern matching, equality semantics, exhaustiveness, lowering or execution is admitted. The native scalar path remains fail-closed for parser-produced Case trees. Full-file AST parity, full Crystal/stdlib compatibility, LSP/HIR/MIR readiness, and `S0 → S1 → S2 → S3` bootstrap remain open.

## Next falsifier and refresh

The baseline's return pointer was Case under a control-flow statement slot: `control_flow_parser.cr` reported `UnsupportedSyntax` for the measured Case nested under `If` at `[635,639)`. The receiver-free control route is documented in the separate [Case-under-control SDD](CASE_WHEN_CONTROL_SDD.md); the direct-self extension separately keeps receiver-rooted control Case outside its scope. Refresh the packet when a bound source, fixture, projection helper, checker, pinned compiler, capture, or claim scope changes. A source-closure census must be regenerated when any reachable source bytes or edges change; it does not substitute for per-file AST projection.
