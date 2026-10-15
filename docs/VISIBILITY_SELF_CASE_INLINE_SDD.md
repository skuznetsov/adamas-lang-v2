# Visibility-wrapped self Case with inline arm statements

Status: **VERIFIED within the bounded parser, ownership/source-span/selector,
selected fixture-root projection, and regression scope below.** This evidence
is composed from separate runs; it is not one aggregate gate execution.

## Contract

Admit a subject-bearing `case` as a direct statement in a method whose sole
visibility-wrapper child is `MethodDef`, whose receiver is exactly `self`, and
whose method is directly owned by the final `NominalBody` of a class or module.
Reuse `DirectSelfNominalMethodSignaturePolicy.valid_for_case?`: parameters and
explicit result are `Path` or `Nilable(Path)`; a `self` result is allowed only
with zero parameters. Private and protected wrappers share this bounded route.

The existing Case grammar and source-authenticated owner/span checks remain in
force. A `when` tokenized `then` may introduce exactly one statement through the
existing Case-arm continuation; `else` may use the same one-statement inline
form. Multiline arm bodies retain their existing statement-list behavior.
Semicolon-separated or multiple inline statements remain refused. Subject,
ordered nonempty arms, optional final `else`, outer separators, and final `end`
retain their established shapes and spans.

The only new projection composition uses `profile="source-span"`, Def and AST
schemas `call-block-full-ast-v1`,
`visibility_receiver_method_schema="visibility-receiver-method-v1"`, and
`case_schema="case-when-full-ast-v1"`; all other selectors are absent. Existing
visibility-only and Case-only tuples remain unchanged. This composition is
fixture-root structural projection, not semantic or runtime support.

## Evidence and remaining frontier

The fixture preserves the exact 535-byte
`CharacterLiteralSourceShape.decoded_simple_escape` method from
`src/adamas_v2/frontend/lex_scan_candidate.cr` (11,744 bytes, SHA-256
`43667c48c84dbe57b8e0c80569712cdb9d71c10da4015ad25fa99d6462accd06`; method
span `[3667,4202)`, SHA-256
`7fccd2d1a05acfc4c83e67dbc7849e11683548d9dc89472daa8d5a40a8dfc514`). Its
eleven `when` arms and final `else nil` are wrapped in a fixture-root module;
the original enclosing private module is a separate, unmeasured root.

The focused seven-spec run passed 57 examples. Capture4 compared the actual
candidate projection with the captured Pin fixture: all 46 Pin nodes (11
`When`) matched, all 74 candidate references were accounted for, and the
checker passed 14 scoped refusals (seven wire source/route/gap controls, three
projector-gap controls, and four selector controls). Retagged-Case controls are
rejected by method-owner authentication; they are not independent
reverse-completeness proofs. The refreshed V5 loader check passed with 71
source bindings. Exact paths and digests are in the
[evidence packet](../.landmark/evidence/visibility-self-case-inline.json).

The regression result is a composition of bounded runs, not one aggregate
gate execution. Execution03 passed its first 14 steps on a 1,573-row source
snapshot; its step15 public checker exited 2 during argument parsing because
`--artifact`/`--source` were omitted, so it contributes no validation result.
Execution04 passed four suffix parser profiles (242 rows / 169 AST
comparisons). Its initial full suite exposed three stale expectations; only
the two affected test files were updated. The subsequent Range run used the
current 1,573-row snapshot and passed the real Parser/MemberSerializer
producer plus public V5 checker: one `RangeLiteral` with ordered lower/upper
`Var` children was Complete, while operator, caller-domain, and historical-map
mutations were refused. The checker's `omission_scope=normalization-required`
signal limits that result to the declared normalization boundary; it does not
establish CaptureRunner or VerifiedView provenance.

On that same current 1,573-row input snapshot, the actual `crystal tool format`
command over the two expectation-test paths exited 0 silently. The before and
after snapshots were byte-identical, so it made no source edits. The full
Crystal command then passed all 1,856 examples across the same 152-spec roster
used by execution04 (0 failures, errors, or pending). The final canonical
source-row digest is
`bb6f7d5ad0cbab47882460d246d6d99c2f29e9726377cb1185f1a8632ffa43cb`; both
1,573-row snapshot files are 449,214 bytes with SHA-256
`c62588fc1a2477d88796cf6ef6e14fa1619698114dd6277a69ffb8704dbe56c4`. The
receipt paths, exact argv, raw-stream hashes, and separate-run lineage are
indexed in the packet. Root rechecked that all 201 capture4 bindings still
match current bytes; the two expectation-test files are outside those inputs.
Changes to any bound source, schema, fixture, tool, or runner decay the
relevant comparison and require a refreshed run.

## Refusals and completion criteria

This route does not expand the existing receiver-free owner/signature grammar;
inline-arm syntax is shared by already admitted Case owners. It does not admit
Case beneath `If`/`Unless`, call-block/Proc/function ownership, assignment or
other RHS placement, or arbitrary receiver/signature forms. `then` in comments
or strings is not a delimiter; inline body gaps, arm bounds, and trivia are
source-checked. The existing Case-only tuple and other selectors are not
widened.

The bounded DoD passed with root review **ROBUST** for the stated parser,
owner/source-span/selector, fixture-root AST, and regression scope. The
original source still stops after the extracted method; its next issue is at
byte 4780. This feature does not establish full-root parity for its enclosing
private module. Case semantics, type checking, native lowering/execution,
full Crystal compatibility, and S0-to-S3 bootstrap remain open. The next
source frontier is the unsupported member beginning at that issue; it needs
its own source/owner and full-root evidence.

Rollback: before commit, restore only the reviewed feature preimages. Once the
feature is committed atomically, revert that feature commit; do not reverse
unrelated working-tree changes.
