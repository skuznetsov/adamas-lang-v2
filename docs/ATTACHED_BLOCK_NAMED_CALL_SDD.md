# Frontier SDD: named calls in attached block bodies

Date: 2026-10-11

**Status: VERIFIED within the measured bounded parser/wire/regression profile; risk: CAUTION.**
This slice admits source-authenticated named calls in attached block bodies.
It admits no Begin/Rescue syntax or semantics by itself.

## Historical measured boundary

At clean HEAD `8aeffc9837959e6cb9c486e9de905e0955b6e4c1`, the four unchanged
source-faithful fixtures produced `CONTROLS_NOT_ESTABLISHED`. The two controls
and the method-body positive returned tree-free `Unsupported` at
`[688,703)`, the named-call attached-block boundary. The assignment positive
returned tree-free `Unsupported` at its Begin token `[661,666)`. Since neither
control completed, this was not a Begin-specific RED and establishes no Begin
capability. The [measured packet](../.landmark/evidence/begin-rescue-source-frontier-post-shift.json)
contains the exact fixture, result, receipt, and source-state bindings.

## Current measured outcome

The final 14-step gate passed at the feature worktree based on committed HEAD
`007870c4a435462bb9e406c2025e73847ef52c21`, with executable inputs bound by
the gate snapshot. It passed 39 focused examples and 1,713 examples across 141
Adamas v2 specs. Five current-map Parser/MemberSerializer candidate/Pin
captured pairs passed the source-bound wire checker; this is wire/source
validation, not current-map candidate-to-Pin equality. Twenty-eight
generic-valid source/owner mutations were refused (18 source-family and 10
owner-family cases). This verifies the
bounded syntax and source-ownership profile below; it does not establish
current-map full candidate-to-Pin equality or native/runtime behavior.
The selected 14-role candidate/Pin comparison is historical to its earlier
source/map epoch and is not current-map evidence.

The unchanged four-fixture Begin diagnostic establishes both controls as
Complete. Both positives reach their Begin token and return tree-free
Unsupported: assignment at bytes [661,666), method at [1215,1220). This is a
Begin-specific parser RED, not Begin support. The next frontier is bounded
Begin/Rescue parsing and transport, including the attached named-call
ownership bridge in that context.

## Verified bounded admission

Admit a named `Call` only in either of these positions within the body of the
single qualifying `do ... end` block:

1. As a direct block-body statement.
2. As the complete RHS at slot 1 of a simple local `Assign` that is itself a
   direct block-body statement.

Each admitted attached `Block` has exactly one owning `CallWithBlock` and one
block hop; this is a per-wrapper invariant, not a method-wide cardinality
limit. A method may contain multiple qualifying statements, each validated
independently. Each `CallWithBlock` must be a direct statement in a nominal
`MethodBody`: either the sole body node or a direct child of the body's sole
`Expressions` wrapper. A genuine visibility wrapper around the method is
allowed. Its outer call must match an already valid receiver-call profile or
a childless implicit-call profile. Do not whitelist a method spelling such as
`each_with_index` or a source path.

The `Block` body is represented by its ordered direct children; it gains no
`Expressions` wrapper. Within the two admitted positions above, a target `Path`
receiver may be admitted only after the source bytes, exact tree shape, and
nominal owner have been authenticated. This exception is local to this branch:
ordinary and top-level `Path` receivers retain their current refusal, and the
existing ordinary named-expression routes remain unchanged.

This branch preserves the already admitted enclosing syntax profiles. Unicode
identifiers accepted by the existing method parser, existing
`MethodSignature` result annotations, and comparison-named enclosing methods
must remain accepted. The named target and argument key retain their existing
ASCII identifier fence. For nominal owners, preserve and authenticate the
source declaration form and its existing facts: `class`, `struct`, and
`abstract` flags, an optional `TypeParameterList`, and an optional superclass
`Path`. Do not add generic superclass applications or alter their current
refusal. These are preservation obligations, not new grammar admission.

Keep the existing 77-kind V5 vocabulary. This design proposes no new wire
kind. Reseal the current V5 source map only after the final Crystal source
bytes are fixed; preserve historical maps and fixtures, adding a new current
epoch only if its own reviewed source changes require one.

## Rejections and failure behavior

The new branch excludes nested blocks, brace blocks, nonnominal or `self`
methods, an outer `CallWithBlock` owned by an assignment or control expression,
nested named-call wrappers, and named calls in `OpAssign`, control, or
parenthesized target slots. These exclusions do not narrow previously admitted
ordinary named-call expressions.

For source parsing, an unsupported expected owner or slot must fail closed as
a typed `Unsupported` `ParseResult` with no tree before arena publication.
Malformed explicit `SyntaxTree` construction is a separate API boundary and
must retain its typed `ArgumentError` contract. Raw Python wire validation is
another boundary and must retain `CandidateWireError`; neither is a parser
`ParseResult`. Do not use a broad `ArgumentError` rescue to disguise these
distinct contracts or substitute for validating the expected owner/slot.

The Python source authenticator must bind the actual `do`/`end` delimiters,
method header, ordered body-child gaps, and identity of the outer
`CallWithBlock` callback. Crystal tree validation checks structural invariants
for an already built tree; it does not authenticate caller-supplied wire bytes.
The wire checker must independently establish source ownership before asking
the V5 validator to accept an artifact.
This source authenticator is scoped to the named-call ownership corridor and
its tested key, delimiter, and span facts; it is not a generic AST-to-source
equivalence proof. In particular, it does not independently verify escaped
Char decoding or numeric-literal payloads.

## Falsifiers

The unchanged four Begin/Rescue fixtures are a separate downstream diagnostic,
not a correctness gate for this named-call feature. The diagnostic is valid
only with exactly four ordered observations whose case, fixture path, byte
count, source hash, and source-preservation fields match the frozen fixtures,
plus exactly one Crystal summary reporting four examples, zero errors, zero
pending, and zero to four failures with a matching process exit. Missing,
malformed, reordered, or source-mismatched observations, or a compile/setup
failure without that envelope, fail the evidence gate. With a valid envelope,
interpret either positive only if both matched controls return `Complete`;
otherwise record `INCONCLUSIVE_CONTROLS_NOT_COMPLETE` and do not infer Begin
support. A newly exposed prerequisite does not fail an otherwise passing
named-call feature and does not widen this feature's scope. Add minimal direct-statement and
local-assignment-RHS positives, then check source-to-tree and tree-to-source
coverage for every named-call key, question-mark name, colon, and byte span.

The strongest adversarial checks are source-authenticated nominal ownership;
dense valid subtree pruning that removes the named key while preserving the
rest of the tree; and mutations for wrong owner, wrong slot, key, and spans.
Move a non-`Path` target out of the `Block` while preserving the wrapper, and
prune the wrapper while retaining the named subtree, to challenge slot and
wrapper-bypass checks. Exercise the excluded parser contexts above. Existing
ordinary named-call projection and native-refusal controls must remain
unchanged. Any acceptance from a forged owner, a misplaced call, or a missing
source-owned key falsifies the admission. A typed no-tree refusal in a required
positive also falsifies it. If a new parser prerequisite prevents either Begin
control from completing, record that prerequisite separately; it leaves the
Begin frontier unresolved but does not invalidate an otherwise passing narrow
named-call feature or justify widening this feature.

## DoD, rollback, and evidence decay

Before publication, run these commands from the repository root with the pinned
Crystal and Python runtimes in a bounded supervised gate. Set `REPO` to the
absolute repository root for the V5 loader invocation. The focused commands
are:

```sh
"$CRYSTAL" spec --error-trace \
  spec/frontend/named_call_arguments_call_block_spec.cr \
  spec/frontend/named_call_arguments_call_block_profile_matrix_spec.cr \
  spec/frontend/named_call_arguments_spec.cr \
  spec/frontend/named_call_arguments_ownership_spec.cr
"$PYTHON" -I -B -S spec/frontend/check_named_call_arguments_call_block_wire.py
```

Run the current controls as separate isolated Python children:

```sh
REPO="$(pwd -P)"
"$PYTHON" -I -B -S spec/frontend/check_source_closure_named_call_arguments_projection.py
"$PYTHON" -I -B -S spec/frontend/check_source_span_named_call_arguments_projection.py
"$PYTHON" -I -B -S spec/frontend/check_candidate_schema_v5_loader.py \
  --repo-root "$REPO" --implementation-root "$REPO"
"$PYTHON" -I -B -S spec/frontend/check_type_alias_wire.py
"$PYTHON" -I -B -S spec/frontend/check_type_alias_pin_projection.py --mode supported
"$PYTHON" -I -B -S spec/frontend/check_type_alias_epoch_bridge.py \
  --repo-root "$REPO"
"$PYTHON" -I -B -S spec/frontend/check_source_closure_left_shift_wire.py
"$PYTHON" -I -B -S spec/frontend/check_source_span_raw_char_literal_projection.py
"$PYTHON" -I -B -S spec/frontend/check_begin_rescue_wire_guard.py
```

The supervised Python argv prepends the pinned interpreter with `-I -B -S`
and a unique fresh `-X pycache_prefix=<child-specific-path>` for every child.
The V5 loader receives both explicit repository-root arguments shown above;
the historical Alias epoch bridge receives `--repo-root "$REPO"`, and the
Alias projection checker receives `--mode supported`. The remaining listed
checker commands have no script arguments.

The five current-map `Parser`/`MemberSerializer` captures are source-bound
wire fixtures; their checker verifies source/wire acceptance and refusal, not
candidate-to-Pin equality. The earlier selected 14-role comparison belongs to
an older source/map epoch. Separately,
replay the unchanged four Begin/Rescue fixtures with the bounded
source-frontier runner as a diagnostic, not as a pass/fail gate for this
feature. Bind its exact executable/spec path and bytes. Preserve its raw
observations even when an expected assertion exits nonzero. Require the exact
four-row source-authenticated observation envelope and matching four-example
summary described above; only then classify the Begin result. Interpret the
two positives only if both controls return `Complete`; otherwise record the
diagnostic as `INCONCLUSIVE_CONTROLS_NOT_COMPLETE`. A timeout, output cap, incomplete stream, or
supervisor cleanup failure still invalidates the gate evidence. A prerequisite
exposed by this replay is recorded separately and neither gates an otherwise
passing named-call feature nor authorizes widening this feature. Finish with
`"$CRYSTAL" spec --error-trace "${FROZEN_SORTED_SPEC_ROSTER[@]}"`, where the
roster is measured and SHA-bound during gate preparation, not inferred from a
prior count. Each child uses the reviewed supervisor's process-group cleanup,
1 MiB combined-output cap, and 120-second Python / 180-second Crystal limits;
Python children use `-I -B -S` and a unique fresh `-X pycache_prefix`. Bind the
runtime/toolchain identities, environment, source/spec inputs, full sorted
roster, and current map before execution; require unchanged prepared/before/
after inputs and absent owned process groups/cache prefixes. Record actual
counts and raw receipts. A later Begin probe must reuse the unchanged four
fixtures and first establish both controls before interpreting positives. No
result here or in that probe alone establishes Begin runtime behavior, native execution, general Alias
semantics, or S0→S1→S2→S3 bootstrap progress.

Expected signals are zero failures and errors in the focused and full Crystal
runs, with the new spec asserting both admitted shapes, multiple independent
qualifying statements, exact source spans, and typed tree-free refusals for
excluded parser contexts. The new Python checker must exit successfully only
after authenticating the source-owned callback and ordered body slots, then
accepting the genuine artifact and refusing wrong-owner, wrong-slot,
missing-key, wrapper-pruned, and moved-non-`Path` mutations. The unchanged
Begin/Rescue replay is diagnostic only: its evidence envelope must contain the
four ordered, source-authenticated observations and exactly one four-example
summary with zero errors/pending and a process exit consistent with zero to
four failures. A valid expected assertion exit is recorded, not treated as a
named-call gate failure, while bounded raw observations remain available.
Both controls must return `Complete` before either positive can be interpreted;
otherwise the diagnostic is `INCONCLUSIVE_CONTROLS_NOT_COMPLETE`. Malformed,
missing, reordered, or source-mismatched rows and compile/setup failures
without the valid envelope fail the evidence gate. A newly exposed
prerequisite is recorded separately; it does not fail an otherwise passing
named-call feature or authorize widening its scope. Supervisor timeout, cap,
stream, or cleanup failures still fail the evidence gate.
The historical measurement above is not a substitute for a freshly bound
baseline at the implementation's tested source state.

The parser change, source-map/loader updates, current validators/checkers,
fixtures, and their evidence form one atomic feature change. Rollback restores
that coherent set while retaining immutable historical captures. Refresh the
evidence if any bound parser, owner, validator, comparator, `SourceIndex`,
schema/map, loader, fixture, checker, runtime, or toolchain input changes. A
documentation-only edit does not refresh behavioral evidence.
