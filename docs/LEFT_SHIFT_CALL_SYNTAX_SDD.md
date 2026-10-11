# Binary left-shift operator-call syntax

**Status: VERIFIED within the measured syntax, source-owned current-V5 wire guard, native refusal, selected Pin observations, and Adamas v2 regression scope.** This slice represents an ordinary binary shift Call. It does not implement shift evaluation or establish general Crystal compatibility.

## Admitted behavior

The lexer recognizes the ordinary binary operator spelling << in the measured expression contexts. The parser builds a source-owned Call with operator form, two ordered operands, an exact two-byte operator span, and an envelope spanning both operands. The measured precedence places arithmetic above shift and bitwise & below it; repeated shifts associate to the left. The two unchanged source-replay fixtures preserve the exact production-shaped control and witness. Direct positional and parenthesized named-call pressure forms are included in the Pin observations.

The tested profile covers the measured horizontal-space forms and the specific positive and negative cases in the focused specs. <<=, <<<, immediate <<-TAG, missing operands, comments or newlines in the operator corridor, operator definitions, and call-block composition remain outside the admitted slice. The source-owned validator checks the operator spelling, span, Call form, child order, and operand envelope rather than trusting mutable node labels.

## Evidence and falsifier

The historical RED03 probe was run before implementation: its + control completed, while the unchanged << witness was UnsupportedSyntax over [105,129). This was a bounded syntax discriminator, not an implementation test. A later Pin-only capture recorded precedence and grouping for the exact source replay and pressure forms; its status remains capture-only and does not compare a candidate shift AST to Pin.

The final reviewed gate ran against a dirty feature worktree based on committed HEAD db2a8eaeceb8eb81cf4e88ebbafe40a4549974da. All 14 steps passed. The Adamas v2 suite under pinned Crystal 1.21.1 covered 139 spec files and 1,692 examples with zero failures, errors, or pending examples. Root independently checked the raw receipts and streams, process-group and cache cleanup, and 5,231 physical input bindings; prepared, before, and after snapshots matched. The run is not an upstream Crystal/stdlib suite and does not describe a clean committed revision.

The held source-replay artifact is a genuine Adamas Parser/MemberSerializer output accepted by the current V5 reader. Its synthetic capture identity does not make it CaptureRunner provenance. A separate Pin-only capture records the selected grouping facts. Three selected class-method full-root comparisons were equal: precedence, direct positional composition, and parenthesized named composition. These selected comparisons do not establish whole-source Pin parity.

The strongest wire falsifier removed the inner shift Call and its RHS node from a three-operand chain, leaving the outer shift owner; it densely remapped the graph and preserved generic topology and the other family checks. The current V5 reader refused the remaining source token because it had no candidate owner. Root independently reproduced that refusal. This establishes source-token ownership for the tested attack, not parser ownership in every context or runtime meaning.

## Limits and next frontier

Native compilation refuses the exact shift Call before execution. No shift runtime, lowering, typechecking, general operator semantics, whole-source Pin parity, full Crystal/stdlib compatibility, or S0-S3 bootstrap support is claimed. The earlier Begin/Rescue probe stopped at this operator before reaching Begin; it is historical evidence only. The unchanged Begin controls and positive fixtures require a fresh run after this prerequisite passed.

The source state and gate are indexed in [the evidence packet](../.landmark/evidence/binary-left-shift-syntax.json). Refresh the packet before reuse after any bound lexer, parser, validator, wire helper/checker, V5 map/loader, relevant comparator, spec, fixture, source-roster, pinned runtime, or material gate tooling/environment change. The next frontier is a fresh source-faithful Begin/Rescue run with completing controls and positives reaching their Begin spans.

## Rollback

Revert the lexer tokenization, parser precedence route, source-owned validator, V5 wire guard, focused specs, source replay fixtures, and their evidence/docs as one feature change if a scoped regression appears. Keep the separate Begin/Rescue decoder refusal guard and its evidence unless that guard's own tests fail.
