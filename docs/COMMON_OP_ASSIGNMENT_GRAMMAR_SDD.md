# Common OpAssignment Grammar SDD

Grammar slice: the measured 17-operator parser, source-layout/tree-ownership,
native-refusal, and regression scope is VERIFIED on its recorded source state.
The bounded receiver-property extension below is also VERIFIED. Source-capture
closure remains IN_PROGRESS. Pin comparisons establish syntax and tree shape,
not evaluation or runtime order.

## Current contract

The common lexer recognizes `+=`, `-=`, `*=`, `/=`, `//=`, `%=`, `**=`, `&=`,
`|=`, `^=`, `<<=`, `>>=`, `&+=`, `&-=`, `&*=`, `||=`, and `&&=`. Strings and
comments remain opaque; operator-method names such as `def +` stay separate
from compound tokens. Recognition does not authorize an lvalue: source-owned
target, operator, binding, layout, and parent checks govern publication.

The admitted targets are an already-bound local; an InstanceVariable in its
existing assignment-owner corridor; a ClassVariable through its existing
direct-nominal or admitted-method owner; and ordinary non-safe IndexRead
targets with source-owned ordered arguments. Pin accepts zero-, one-, and
multiple-index forms. Keep IndexRead as the OpAssign target; do not rewrite it
as IndexWrite or widen plain indexed `=`. Local compound assignment requires
an existing binding and does not initialize one. Published OpAssign children
remain ordered `[target, value]`, with the measured operator spelling/span and
target-through-RHS span. Existing assignment source-association and forged-tree
guards remain authoritative; arbitrary OpAssign trees are not trusted merely
because parser output is well shaped.

The RHS uses the ordinary expression/trivia route for its statement context.
Existing postfix-control wrappers apply at the measured outer statement
entries; grouped postfix conditions stay inside the group. This does not add
statement-list parsing, callback/call-block attachment, MultiAssign postfix,
or new owner capabilities. A valid but unimplemented operand is Unsupported;
an empty RHS or true EOF is Rejected.

Expression-start `/=` remains a tree-free Unsupported boundary because it can
begin a regular expression, whose grammar is not implemented. `/=` after an
admitted assignment target remains OpAssign. This lexical ambiguity guard does
not imply regular-expression support.

## Receiver-property extension — verified scope

Pin represents receiver-property `op=` with the bare receiver getter Call as
the OpAssign target. The admitted form is limited to a bare getter such as
`state.depth += rhs`, with authenticated target/operator source association
and postfix/right-spine checks preserving Pin's atomic method-suffix
precedence and RHS composition. Indexed `op=` remains a separate outer
assignment-target route. Getter calls with parentheses or arguments, grouped
whole-property targets, safe-index targets, and other call-shaped targets
remain outside this admission. No direct nominal-declaration or Proc-body
owner route is added.

The getter receiver is a read, not a new binding. NominalBody binding replay
validates that receiver before the RHS. Within existing annotation-argument
owners, receiver Var reads are checked before the RHS; a forged unbound
receiver Var is rejected. Invalid lvalues, unbound locals, and
unmeasured call-shaped targets remain outside the admitted surface. Scalar
lowering refuses non-Var targets before lowering either target or RHS. These
checks do not establish exactly-once receiver evaluation or getter/RHS/setter
runtime order.

## Verification and history

The recorded 17-operator gate passed the pinned unfiltered suite with 3,648
examples and zero failures, errors, or pending examples. Its bounded
candidate/Pin checks covered 35 target/operator rows and seven slash-ambiguity
rows; they establish only the declared parser, ownership, invalid-target, and
native-refusal scope. See the [suite receipt](</opt/mldata_ssd/adamas-v2/common-op-assignment-stale-expectations-repair-20261023-01/gate-02/tools/runs/run-20261023T233000Z-36996/receipt.json>),
[35-row result](</opt/mldata_ssd/adamas-v2/common-op-assignment-regex-discriminators-20261023-01/pair-35-followup-02/run-02/result.json>),
and [slash probe result](</opt/mldata_ssd/adamas-v2/common-op-assignment-regex-discriminators-20261023-01/regex-seven-followup-02/run-02/result.json>).
The receiver-property focused gate passed 104 examples, the nominal receiver-
binding check passed three, and the final pinned suite passed 4,338 examples
with zero failures, errors, or pending examples. The final parse-only capture
was `Stable / Rejected / NotReady`: 280 units, 225 `Complete`, and 55
`Unsupported`; all 225 Complete units from the preceding property run were
preserved. See the [focused run](</opt/mldata_ssd/adamas-v2/receiver-property-op-focused-20261025-05/stdout.raw>),
[focused argv](</opt/mldata_ssd/adamas-v2/receiver-property-op-focused-20261025-05/argv.json>) and [formatter status](</opt/mldata_ssd/adamas-v2/receiver-property-op-focused-20261025-05/format-check.status.txt>),
[binding check](</opt/mldata_ssd/adamas-v2/receiver-property-op-annotation-binding-20261025-01/stdout.raw>),
[final suite](</opt/mldata_ssd/adamas-v2/receiver-property-compound-final-run-20261025-02/suite/logs/stdout.raw>),
and [final capture](</opt/mldata_ssd/adamas-v2/receiver-property-compound-final-run-20261025-02/capture/logs/stdout.raw>).
The historical v29 source-capture equality receipt **failed** when its
parser-dependent diagnostic moved from `@counter += 1` to a MultiAssign comma;
the failure remains recorded in the [v29 report](</opt/mldata_ssd/adamas-v2/common-op-assignment-source-capture-20261022-01/capture-01/probe-report.json>)
and [failed receipt](</opt/mldata_ssd/adamas-v2/common-op-assignment-source-capture-20261022-01/capture-01/receipt.json>).
The separate [offline audit](</Volumes/Nata's Data/MLData/adamas-v2/common-op-assignment-source-capture-20261022-01/offline-audit-01/result.json>)
did not replace that failed receipt. These records are historical and do not
verify the current 17-operator source state or close source capture.

Pin syntax observations, parser tests, and native-refusal tests do not show
nonlocal runtime execution, exactly-once target evaluation, whole-AST parity,
source-closure completion, or bootstrap readiness. Refresh the relevant gate
when covered parser, validator, test, fixture, probe, or pinned-runtime bytes
change. Roll back the lexer, parser, assignment modules, source-association
guards, and directly related tests together if token, owner, or target
boundaries exceed this contract.
