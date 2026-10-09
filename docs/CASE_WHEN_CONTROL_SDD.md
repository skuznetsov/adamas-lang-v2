# Case beneath block If/Unless

Status: **VERIFIED** for the bounded syntax, source-owner validation, exact fixture projection, and exercised fail-closed consumer scope below.

## Admitted syntax

A subject-bearing `case` may be the singleton `then` statement or a direct statement child of an ordered `Expressions` body for a block `if` or `unless`. The control must own its closing `end`, have no explicit `else` or `elsif`, and retain the implicit `Nop` else. Measured sibling statements are line-separated; semicolon-separated siblings remain unsupported.

The owner chain begins at a receiver-free `MethodDef` directly in the final `ClassDef`/`ModuleDef` `NominalBody`, or at an already admitted `WhenBody`/`ElseArm` statement sequence. Case permission follows only the validated `then` edge of a block control and may recurse through such controls. Conditions, assignment values, postfix controls, call blocks, top-level/function bodies, receiver methods, and private/protected-wrapped methods do not receive this permission. Class-variable `OpAssign` remains outside it. The separate direct-self Case extension is documented in [DIRECT_SELF_CASE_SDD](DIRECT_SELF_CASE_SDD.md); it does not gain this control permission.

The admitted tree preserves the required subject, ordered nonempty `When` arms, optional final nonempty `Else`, exact closing-end span, condition/body ordering, assignment-subject binding, and following siblings outside the Case span. Case evaluation, pattern matching, equality, exhaustiveness, lowering, and runtime behavior are not added.

## Measured evidence

The immutable Crystal 1.21.1 pin accepted 24 of 26 source rows and rejected two malformed inputs. The candidate produced 10 `Complete`, 14 `Unsupported`, and 2 `Rejected` outcomes. Ten exact full-AST fixture comparisons cover 228 pin nodes (12 Case and 12 When nodes). The focused Adamas v2 suite passed 58 examples; the ownership guard suite passed 3; formatting covered 8 files; the full Adamas v2 spec suite passed 536 examples. The public RED recorded 10 intended `Complete` assertion failures across 11 examples, with no test errors.

Projection checks exercised nine rejecting topology mutations plus one positive outer-nominal visibility topology control, three audit mutations, a selector guard, and no-Case semicolon/default preservation. A native check extracts the nested Case from a successfully parsed control source and requires `lower_roots([case_ref], case_span)` to return `UnsupportedSyntax` at that Case span. This is fail-closed behavior, not Case lowering.

A correlated adversary review returned ROBUST within these measured syntax, ownership, fixture, and fail-closed boundaries. Root independently authenticated the current inputs, records, and exact fixture projections. These certificates apply to the recorded dirty source snapshot and expire when a bound input, pin, profile, or claim scope changes.

## Whole-source boundary

The fresh closure contains 52 Crystal sources / 555,920 bytes, with a 42,660-byte largest member. The pin accepted all 52; the candidate reported 2 `Complete` and 50 `Unsupported`. Full projection and parity remain open for every source. The next closure diagnostic is an earlier `property` slot in `control_flow_parser.cr` bytes `[223,231)`, outside this Case change. Full Crystal/stdlib compatibility, LSP/HIR/MIR readiness, runtime semantics, and the `S0 → S1 → S2 → S3` bootstrap remain open.

The packet and fixture files are curated indexes to the immutable captures, not proof by structure. Refresh the affected evidence when production, checker/normalizer, tests, fixtures, pin, runner, closure membership, or bounds change.
