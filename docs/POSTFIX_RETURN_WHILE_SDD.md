# Postfix Return in While Bodies

Status: **VERIFIED within the bounded syntax, source-edge, existing-owner, and
integrated regression scope**. The tested worktree is based on HEAD
`aad4fc05beec4440f25afb4f7b87bad4ad9b1611` plus the frozen feature inputs. This
extends the existing Return/While ownership walk without adding a Return owner
or changing method-signature policy.

## Measured baseline

At HEAD `aad4fc05beec4440f25afb4f7b87bad4ad9b1611`, the bounded candidate
Parser matrix used the same `Int32?` method signature and measured:

- direct `return nil` inside `while` as Complete for both ordinary and
  direct-self methods;
- postfix `return nil unless flag` as Unsupported for both owner forms;
- postfix `return nil if flag` as Unsupported for the direct-self form.

The three postfix refusals carry the existing diagnostic `Return inside While
requires an ordinary nominal method statement owner` at the Return spans. This
separates the missing postfix-body edge from a signature-policy change. The
matrix did not measure ordinary-method postfix `if`.

The candidate-parser report is
[`matrix-report.json`](</opt/mldata_ssd/adamas-v2/direct-self-return-while-20261018-01/runs/return-while-matrix-20261018T215933.596605Z/reports/matrix-report.json>),
SHA-256 `e1e9939879fd38c02125fdfc1090fd5773c5d8554345d26d5298854f617b60c4`;
its natural-exit receipt is
[`step-result.json`](</opt/mldata_ssd/adamas-v2/direct-self-return-while-20261018-01/runs/return-while-matrix-20261018T215933.596605Z/steps/return-while-matrix/step-result.json>),
SHA-256 `08af5ff4cc40ff59c22fdc612ca83f84f416679bb67cc877efcb6d294de06389`.
This is candidate-parser evidence only, not Pin parity or execution evidence.

## Implemented boundary

Allow Return to traverse the body edge of a postfix `if` or `unless` only
where the existing ReturnWhile walk already permits that control and its
surrounding While/method owner. The walk continues through existing
`Expressions` edges, block If/Unless bodies and their currently sealed
else/elsif routes, and While body child 1. This adds postfix body edges to
that walk; all other Return ownership and admission rules remain unchanged.
In particular, this does not change signature validation, introduce another
method-owner fallback, or alter prefix, explicit-else, or elsif policy.

Extract the small postfix source-edge proof from
`DirectSelfWhileTransferOwnerFact` into `PostfixControlSourceEdgeFact`, then
reuse it from the Break/Next and Return validators. The helper proves source
geometry, not shared ownership policy. For either postfix control, require
exactly three ordered children and exact parent edges: child 0 is the
condition, child 1 is the body through which Return is admitted, and child 2
is the empty `Nop` else child. The Nop has no children and a zero-width span
anchored at `condition.span.end`. The control span and exact `if`/`unless`
keyword must agree with source; trivia from body end to marker is horizontal
only, while marker-to-condition trivia is complete syntax trivia. Each caller
continues to authenticate its own owner walk and While/method boundary.

The Return walk does not gain edges through a While condition, assignment or
OpAssign RHS, call argument, callback Block, ProcLiteral, FunctionDef, index
position, or an otherwise unlisted child. Existing ordinary-method Return
admissions outside While remain governed by their existing route. This slice
does not claim that every malformed tree reaches the Return owner guard. Both
the comment mutation `if index` → `if#index` and replacing the required
body-to-marker separator with a newline reach the Return owner guard and are
rejected with `Return inside While requires a sealed ordinary method-statement
owner`. Malformed Nop shape or parent maps may be rejected by general shape
validation first.

Probe13 measured 189 units (33 Complete / 156 Unsupported), with 187 local and
two pinned edges resolved. The prior Return diagnostic at
`symbol_literal_source_shape.cr` `[1061,1071)` advanced from Unsupported to
Complete; the other 187 common unit statuses are unchanged. Two edited-source
issue spans shifted, and the new helper is Unsupported at `[1968,1969)`, so
the total remains 156 Unsupported. The first emitted local diagnostic is now
the `=` in `while current = node` at `lex_item.cr` `[2854,2855)`; the first
pinned diagnostic remains `sync/mutex.cr` `[1191,2647)`, beginning
`@counter += 1`. This is a bounded CompileSession diagnostic, not whole-source
closure or evidence of Return execution. The [report](</opt/mldata_ssd/adamas-v2/source-closure-frontier-20261018-13/runs/compile-session-20261018T221526.211787Z/reports/probe-report.json>)
(SHA-256 `03ef317158643e3860ea9b8d81b52c430a6d688fcef553059ac35ae6804c96ea`)
and [receipt](</opt/mldata_ssd/adamas-v2/source-closure-frontier-20261018-13/runs/compile-session-20261018T221526.211787Z/steps/compile-session-probe/step-result.json>)
(SHA-256 `21b96b61260f999356b703d92058b69bd70dc8dcec0fcd2940346f682b1477cc`) bind
that observation.

## Falsifiers and verification

The focused suite covers postfix `if` and `unless` Returns in ordinary and
direct-self methods, alongside existing plain Returns. It preserves
condition/RHS/argument, callback, Proc/function, and wrong-owner controls, as
well as prefix, explicit-else, elsif, While-boundary, and direct-self
Break/Next controls. Public-tree falsifiers rebase a comment to donate the
marker or condition and replace the required body-to-marker separator with a
newline; both are rejected by the Return owner guard. Malformed child/Nop and
parent-map controls may fail earlier at the general shape guard.

Verification passed: the six-path format gate exited 0; the eight-spec focus
passed 73 examples; and the frozen 194-spec full roster passed 2,376 examples
with zero failures, errors, or pending examples. The full report is
[`full-spec.json`](</opt/mldata_ssd/adamas-v2/direct-self-return-while-20261018-01/verification-green-03/reports/full-spec.json>)
(SHA-256 `d1131d1507a13ce50b0d47ce3b505fe58f5cce51829a5b00d8881e99939579db`),
and its receipt is
[`step-result.json`](</opt/mldata_ssd/adamas-v2/direct-self-return-while-20261018-01/verification-green-03/steps/full-spec/step-result.json>)
(SHA-256 `118093ede43e6cdcadd6017f2493c367527737e7e39b3fb6a204b5b66f55b3e2`).
The focused receipt is
[`step-result.json`](</opt/mldata_ssd/adamas-v2/direct-self-return-while-20261018-01/verification-green-03/steps/green-focused-spec/step-result.json>)
(SHA-256 `cd387f067df26ae2c78c0d686c52e44459801825546e86e705574c4e28c9a06f`);
formatting and these suites were audited against 406 frozen input rows, with
the process group absent after natural completion.

The native check selects a Return through `ScalarLowerer.lower_roots` and
confirms its `UnsupportedSyntax` guard. It does not exercise the public native
compiler or Return execution. No Pin comparison is part of this slice.

Rollback removes the Return postfix traversal and the shared postfix source
proof together, restoring the previous Return boundary. If extracting the
proof changes Break/Next behavior, narrow or revert that extraction rather
than changing either feature's owner policy.

## Explicit limits

This is syntax, source-edge, and existing-owner composition only. It does not
establish Return lowering or execution, cleanup/finally semantics, whole-
language Crystal compatibility, complete source closure, or S0–S3 bootstrap.
Refresh focused and integrated evidence after changes to the parser, postfix
source proof, Return/loop owners, declared inputs, or toolchain.
