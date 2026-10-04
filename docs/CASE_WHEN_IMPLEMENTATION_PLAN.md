# Case/When syntax implementation plan

**Status: COMPLETED for the bounded syntax slice.** The accepted design and observed limits are recorded in the [Case/When SDD](CASE_WHEN_SDD.md) and [evidence packet](../.landmark/evidence/case-when-syntax.json).

## Delivered boundary

The parser admits ordinary subject-bearing `case` statements in direct method-body slots only for receiver-free `MethodDef` nodes that are direct members of the final `ClassDef` or `ModuleDef` `NominalBody`. Receiver-qualified methods and private/protected method wrappers remain excluded. The slice has nonempty ordered `when` arms and an optional final nonempty `else`; it preserves assignment subjects, the measured comma/newline condition form, recursive Case bodies, and following sibling ownership. A dedicated Case/When tree validator enforces the exact wrapper and owner paths. An explicit full-AST projection maps the wrappers to the five measured pinned ASTs. Unsupported owners and syntax remain fail-closed.

The 14-row profile is 5 `Complete`, 8 `Unsupported`, and 1 `Rejected`; the pin measured 11 `Accepted` and 3 `Rejected`. The pin accepted the exact if/unless/return preservation source, which contains an explicit `else`; the candidate focused results and existing explicit-else parser exclusion establish that it remains `Unsupported`. A separate no-else If/Unless/Return preservation control passes. The initial 6/7/1 candidate expectation was therefore corrected to 5/8/1 without grammar widening. This behavioral mismatch is distinct from the later Python import setup failure recorded below.

## Verification records

The evidence packet binds the exact records and source snapshot. The principal results are:

- Focused Case and native fail-closed specs: 43 examples passed.
- Formatter: 15 files passed.
- Full Adamas v2 spec suite: 518 examples passed.
- Five fresh candidate wires matched exact pin ASTs: 79 pin nodes, 131 candidate references; 18 mutation controls rejected.
- Fresh bounded closure: 52 sources / 551,304 bytes; pin accepted 52; candidate statuses were 2 `Complete` and 50 `Unsupported`. Full projection and parity remain open for every source.

The first closure attempt failed during Python import setup (`No module named compare_native_slice`) before compiler execution; the later canonical baseline is the successful capture. This import failure is a setup failure only. The separate stale if/unless expected-status correction is based on the pin-accepted source and candidate results, not a setup issue. A public five-example RED recorded all five examples failing their expected `Complete` assertions before implementation.

## Risk and rollback

Risk was **CAUTION** because the parser and tree ownership changed. Roll back by reverting this coherent Case/When slice while retaining immutable pin evidence; do not weaken global tree validation or native fail-closed guards. The fresh source census uses the approved 52-member, 557,056-byte aggregate cap, with the existing 65,536-byte member, 120-second process, and 1,048,576-byte captured-output caps unchanged. The observed closure is 551,304 bytes, within that envelope.

## Remaining work

Case semantics, pattern matching, exhaustiveness, lowering, runtime behavior, whole-source AST parity, full Crystal/stdlib compatibility, editor readiness, and bootstrap remain open. The next parser return pointer is the Case-under-If statement-slot barrier recorded in the SDD and packet.
