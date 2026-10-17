# Multiple helper owners for nominal static methods

**Status:** `VERIFIED` within the measured multi-owner parser, ownership,
budget, native-execution, and refusal scope below. The pinned V5 verification
passed on one stable precommit source/toolchain snapshot and received an
independent root audit. This does not establish general method dispatch,
whole-compilation budget aggregation, performance, full Crystal compatibility,
or bootstrap progress.

## Admitted surface

Keep exactly two source units and one resolved `require` edge. The root unit
must not define classes. The one dependency unit may define any finite number
of eligible direct root classes, bounded by existing source, project-index,
and scalar compile budgets. Each class must be a unique, non-generic root slot
with one exact source contribution and exactly one direct public `self` method.
Each method has an explicit `Int32` result and either zero parameters or one
explicit positional `Int32` parameter. Owners may mix those forms, and distinct
owners may use the same method name and signature. Calls remain owner-qualified
and use the existing scalar expression and call routes.

For a two-owner public witness, `Counter.answer(41) + Offset.answer(0)` must
execute as `VALUE 43\n`, with empty stderr. The helper methods have the same
name and signature but distinct bodies (`value + 1` and `value * 2 + 1`), so
cross-wiring their records changes the result to `VALUE 84\n`. A three-owner
control must execute as `VALUE 46\n`; it guards against an accidental owner
cap of two. Preserve existing one-owner zero-argument and one-parameter
controls, and add one mixed zero/one-parameter owner case.

## Source and ownership laws

Build the local nominal index once for the dependency origin. Gather eligible
class facts in source order and join them to records by the exact
origin-qualified owner `NodeRef`, with exact two-way coverage: every owner has
one record, and no record lacks an owner. Preserve source order when issuing
project entries. Names and parallel array position do not establish authority.
Source method slots remain sparse authority; backend transport ordinals are
dense over reachable callables. A program that calls only the second source
owner must keep its method ref at slot 1 while emitting exactly one nominal
callable at transport slot 0.

Owner-context certification records direct-root declaration refs in a keyed
membership map, then classifies every nominal node by exact `NodeRef` membership
instead of repeatedly scanning the root declarations. A 64-owner certificate
fixture checks source-order events and exact owner-proof refs. This is a
structural regression, not an end-to-end timing claim.

For each record, publication must prove that the record's exact
`definition_ref` is the sole direct method child of its authenticated owner's
`NominalBody`. Validate the owner-to-definition association in addition to the
record's self-consistent signature/body fields. A retained issuer, index,
source-order vector, and owner proof do not make a transplanted method belong
to another class.

Charge each phase's existing budget before materializing growing fact, record,
uniqueness, join, entry, lookup-map, and repeated-validation collections.
Include zero-argument owners in that accounting. During project lowering, pass
the lowerer's existing `ScalarCompileBudget` through reachable method
authentication; do not create a fresh budget per reachable owner. Code review
confirms this forwarding. The near-exhausted project-lowering regression proves
fail-closed admission only; it is not an isolated post-admission runtime test of
that forwarding path. In emission validation, precharge authenticated ref-keyed
lookup maps and use keyed membership rather than an owner-by-record pair scan.
Emission-plan construction keeps its separate aggregate budget. Existing
standalone/backend resolution calls create fresh per-target budgets and are
outside an aggregate-across-calls claim; this slice does not redesign global
backend accounting. No one budget is claimed to span the whole native
compilation. Do not add a semantic owner-count cap: reject with
`BudgetExceeded` when the relevant phase budget is exhausted, before partial
inventory or native output publication.

Keep exactly two units and one require edge. Do not admit classes in the root,
nested/indirect owners, repeated/reopened class contributions, generic owners,
more than one method per owner, wrong method/result/parameter types, more than
one parameter, named/default/splat arguments, constructors, instance methods,
or helper-to-helper calls. This slice does not add overload resolution,
general dispatch, ProjectHIR widening, new call-graph edges, or generic
semantics.

## Falsifiers and implementation seal

The pinned public cross-unit two-owner example and the local-index owner
crosswire and zero-argument publication-budget regressions were captured as
expected RED before production changes. The supervised child exited naturally
with status 1, matching all three expected failures; source/tool inputs were
stable. The receipt is
`/Volumes/Nata's Data/MLData/adamas-v2/next-multi-owner-20261017-01/verification-red-v1/steps/multi-owner-public-and-index-red/step-result.json`
(SHA-256 `74241109bbda8a4b9e1d50ddc5d6662c3c226d4b47f14be7d1cfde67f2d4cde3`),
and the recovered capture summary is
`/Volumes/Nata's Data/MLData/adamas-v2/next-multi-owner-20261017-01/verification-red-v1/reports/recovered-red-summary.json`
(SHA-256 `4ccd0326ba728fa30f38bb7cce96612ff5b41367a43bf21a8429cdc7ce25a8b3`).
The observed stderr was only the pinned S0 missing-library linker warning;
the RED is a diagnostic/test failure, not a native execution result. In the
local index spec, replace only record A's method
definition fields with same-name/same-signature fields and body from B while
retaining A's method ref, owner proof, owner declaration/name/span, source
order, and B's original row. This is the owner-to-definition binding falsifier
captured as RED above; the completed guard must reject it for that exact
binding. Also test missing, duplicate, and extra owner-record
coverage; two methods in one owner; the two-owner execution; three-owner
execution; mixed zero/one-parameter owners; and a later-owner-only native
execution plus its source-slot-1/dense-transport-slot-0 plan. Test fail-closed
admission under a near-exhausted budget with an all-zero-parameter owner set in
both direct index publication and project lowering. A valid owner prefix
followed by an invalid later owner must also refuse without native output.
Refusals must publish neither a partial inventory nor native output.

Implementation attempts V1 and V2 stopped at missing production APIs:
`charge_scaled!`, then `NominalIndexSnapshot#event_count`. V3 first exposed a
nullable `SourceSpan` assertion in test code; follow-up review also caught an
`expect_raises` message-substring argument used as a label, and both test issues
were corrected. V4 exposed root-namespace admission and duplicate-diagnostic
ordering defects. The original expected-RED capture and intermediate failures
were retained. After the production and test corrections, the final V5 run
passed: the exact 14-path format check was
clean, focused9 passed 157 examples, and the full pinned suite passed 1,952
examples with zero failures, errors, or pending. The run bound 540 stable
inputs and the pinned Crystal 1.21.1 S0 toolchain. The focused and full commands
emitted only the known 199-byte S0 linker warning; native witness assertions
checked program stderr. Root independently verified the input snapshot,
commands, receipts, actual streams, and process lifecycle and returned
**ROBUST within this bounded contract**. The compact packet records the exact
source bindings, receipt/stream hashes, independent review, and refresh trigger
([evidence](../.landmark/evidence/nominal-static-method-multi-owner.json)).

The test-owned environments were removed only after independent verification;
the cleanup report is retained beside the run receipts. Refresh the packet and
gates if any bound Crystal source/spec, pinned compiler or standard library,
toolchain input, manifest, runner, supervisor, command, or environment changes.
The postcommit state has not been rerun. Rollback is one coherent feature
revert; preserve unrelated work and the historical failed-run evidence.
