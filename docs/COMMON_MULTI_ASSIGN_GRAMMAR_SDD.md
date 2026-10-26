# Common Multi-Assignment Grammar SDD

Status: **VERIFIED within the recorded parser, source-ownership, binding, regression,
native-refusal, formatter, full-suite, and source-capture scope, including
authenticated call-block body composition.** This does not establish native
execution, full source closure, general Crystal compatibility, or S1/bootstrap.

Owner: Adamas v2 frontend grammar and source-owned syntax tree.

Scope: parse-only flat multi-assignment with local and instance-variable targets in authenticated
file-root, receiver-free or represented `def self` method, and admitted control-body statement
routes, including authenticated call-block bodies under those origins.

## Current contract

Admit flat `MultiAssign` with at least two ordered `Var`, `DiscardTarget`, or
`InstanceVariable` targets followed by one assignment operator. The RHS is either one expression or
exactly as many top-level expressions as targets. Preserve duplicate targets and their order. The
normalized projection preserves distinct target tags and ordered target/value lists; none of this
defines runtime assignment or evaluation semantics.

Admitted owners are file-root statements; receiver-free and represented `def self` method bodies,
including visibility-wrapped definitions; existing control-body statement slots and their admitted
nested controls; direct `WhenBody` statements and the optional final `ElseArm`; and the
authenticated protected body of an implicit method-tail `ExceptionHandler`. That exception route
requires no handler-owned header/end delimiters and the handler must be the sole content child on an
authenticated `MethodBody` route. Postfix `if`/`unless` admits its then-child only when the wrapper
is itself an authenticated direct statement member.

`StatementMembershipIndex` is the direct-membership authority. Case-arm statements are admitted
through `StatementSlot::ControlBody`, not expression slots: a direct statement `Case` may own
admitted arm statements; a value-position `Case` wrapper gains no statement membership; Case
subjects and `when` conditions remain expression slots. Nested controls inside those expressions may
own their body statements when the inherited route authenticates them; that does not grant statement
membership to the surrounding wrapper, subject, or condition. Preserve scalar assignment in a
`WhenHeader` (`when left, right = 1, 2`); Pin refuses comma-form Case subjects. Typed root
`FunctionDef` remains disabled through `StatementSlot::Disabled`, while represented root `MethodDef`
retains its existing method-body and loop-transfer ownership.

**Authenticated call-block body composition.** Flat `MultiAssign` is admitted in `do` and brace
`CallWithBlock` bodies reached from authenticated file-root, receiver-free nominal-method, and
represented `def self` statement routes. Admission composes through nested call blocks and control
bodies, including tested prefix and postfix `if`/`unless` forms and bodies whose wrapper is a scalar-
assignment RHS or call argument; expression-position wrappers remain nonmembers. Existing target,
layout, and binding rules remain unchanged. The
`FunctionDef`/`FunctionBody` and `ProcLiteral`/`ProcLiteralBody` routes remain gated. Pinned Crystal
1.21.1 accepted the measured forms; compiler runs exercised tuple expansion, outer-local capture,
block-local non-leakage, and read-before-write on an outer-local swap.

Keep unsupported direct subject/header `MultiAssign`, explicit `begin`, rescue/else/ensure arms,
`FunctionDef`/`FunctionBody` and `ProcLiteral`/`ProcLiteralBody`, call-block bodies outside
authenticated file-root or method routes, arbitrary expression slots, and postfix loops outside this
slice. A control expression inside a
call argument is not a direct statement member; an expression-position `CallWithBlock` likewise
remains a nonmember when its authenticated body owns statements. Excluded hosts are candidate
boundaries, not a claim that Pin refuses every excluded form. MultiAssign targets are limited to locals,
`DiscardTarget`, and instance variables; exclude CVar, globals, constants/paths, `self`,
property/index writes, splats, destructuring, and setter forms. A single-target `_ = expr` remains a
scalar `Assign` with a nameless `DiscardTarget`; it does not use the `MultiAssign` layout. Keep
`MultiAssign` out of the ordinary-expression allowlist. A valid root `MultiAssign` receives
whole-node native `UnsupportedSyntax` without scalar IR or artifacts; native execution is not
admitted.

## Node, source ownership, and binding

`MultiAssignmentLayout(target_count : Int32, assignment_span : SourceSpan)` records the flat layout.
Children are ordered target references followed by RHS references; require at least two targets and
one-or-matched RHS arity. The node span covers the first target through the final RHS. The source
validator authenticates target kind, exact spelling/span and position, the flat target prefix, the
assignment token, target and top-level RHS separators, and child order; nested call, command-call,
and parenthesized-argument commas remain with their expression productions. RHS children must be
ordinary expressions or scalar `Assign` nodes. The binding replayer also rejects forged RHS
`Call`/`Var` classifications.

Only local targets enter the lexical local map. `_` is a target-only discard in scalar and
multi-target assignments: it is neither read nor bound. A fresh final local enters `Initializing`
while the first RHS is parsed and becomes `Bound` before the RHS suffix; preceding fresh locals
remain pending through the RHS list, while an already-bound final local retains its state. At file
root, a final IVar target parses only the first RHS in an isolated empty binding frame, then restores
the outer frame before the suffix; methods retain their normal binding context. An IVar never
becomes a local.

Postfix RHS control retains body-before-condition name classification. For `a, b = 0, 1 + break(2)`
and its postfix-`if` counterpart, the MultiAssign/transfer span ends at `2`, while the wrapper's
physical extent includes the consumed `)`. These are parser classification and source-span facts,
not runtime order. Preserve existing scalar `Assign` behavior.

## Current evidence and replay

The focused seven-spec gate passed 81 examples with zero failures, errors, or pending; the pinned
formatter check exited 0 ([focused output](</opt/mldata_ssd/adamas-v2/local-multiassign-postfix-focused-20261026-01/focused.stdout.raw>),
[formatter status](</opt/mldata_ssd/adamas-v2/local-multiassign-postfix-focused-20261026-01/format.status.txt>)).
The unfiltered pinned suite passed 4,366 examples with zero failures, errors, or pending
([stdout](</opt/mldata_ssd/adamas-v2/call-block-multiassign-final-run-20261026-03/suite/logs/stdout.raw>),
[status](</opt/mldata_ssd/adamas-v2/call-block-multiassign-final-run-20261026-03/suite/logs/exit-status.txt>)).
See [Current parser capture, 2026-10-26](BOOTSTRAP_SDD.md#current-parser-capture-2026-10-26) for the
parse-only census and remaining diagnostic. ProductCompiler and NativeSlice were not invoked; this
is not an S1 or bootstrap claim.

Replay the focused and full tests from the repository root:

```sh
python3 scripts/test.py -- spec/frontend/common_multi_assignment_spec.cr spec/frontend/multi_assignment_binding_spec.cr spec/frontend/multi_assignment_integrity_spec.cr spec/frontend/multi_assignment_control_body_integrity_spec.cr spec/frontend/statement_membership_integrity_spec.cr spec/frontend/multi_assignment_rhs_binding_integrity_spec.cr spec/frontend/multi_assignment_postfix_control_spec.cr spec/frontend/multi_assignment_postfix_integrity_spec.cr spec/native/multi_assignment_guard_spec.cr
python3 scripts/test.py
```

For the normalized projection, run `python3 scripts/prepare_oracle.py --verify`, then follow the
[WholeAST contract](../tools/oracle/whole_ast_differential/contract.md) with the same pinned Crystal
authority and a fresh external-SSD temp root. Refresh focused/full tests, format, projection, and
source-capture evidence when covered parser, validator, binding, fixture, oracle tool, source-map,
or compiler inputs change.

## Rollback

If mixed-target ownership or binding accepts a forged target, changes a measured name
classification, admits a held-out form, or produces partial native artifacts, roll back the
mixed-target parser/validation/binding changes to parent `51af216`, preserving scalar assignment. If
only postfix-specific ownership or extent fails, roll back that addition to parent
`a4fdd3be3d431714026e86bd6efb168bb4c5b436` while preserving the verified mixed-target slice. For a
newly admitted owner that fails its discriminator, remove that owner route without widening
expression or native support.
