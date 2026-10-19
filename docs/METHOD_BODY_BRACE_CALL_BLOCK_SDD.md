# Direct MethodBody brace CallWithBlock

**Status:** **VERIFIED within the bounded parser, AST/source-owner, binding, refusal, and regression scope.**
**Tested input state:** base HEAD `35411be57e9a6573295abb0796e40e0d1ec64c3e` plus a frozen
413-row declared input set (206 source, 198 spec, 9 support rows; digest
`8dbe4e3ac5882781923df4f0e634014cc77526127f2c70a8beba5182402915be`). This is an input census,
not process-read closure. The pre-change parser witness was the opening brace at `lex_item.cr:162`,
byte `[5496,5497)`, in `@raw_ledger.each { |range| memory.write(range.raw_bytes(revision)) }`.

## Admitted surface

Admit one brace `CallWithBlock` as a complete direct statement in a source-authenticated,
receiver-free nominal `MethodDef` body, including a valid `private`/`protected` visibility wrapper.
The root may be the single `MethodBody` child or one direct statement child of its sole `Expressions`
wrapper. Receiver-bearing `self` methods, file-scope functions, and unrelated method-body slots are
not admitted.

The callee uses the existing Proc-body route’s `Receiver` or `ReceiverParenthesized` call form,
ordinary positional arguments, and no named or splat arguments. It has exactly one simple identifier
in `|name|` and exactly one same-line body expression. Any expression root accepted by the current
expression grammar may be the body; do not impose a Call-root-only rule. The receiver and arguments
read in the incoming method scope. The block name binds only for the body, may shadow an incoming
name there, and is restored after the block. Var and implicit-Call classifications throughout the
callee receiver, positional arguments, and body must match parser binding behavior. The owning method
also gets a name-projected replay for only the authenticated block-parameter names, so their
surrounding source classifications prove scope restoration without globally strengthening unrelated
Var/Call validation.

The route owns an exact one-shot direct-root grant. Only direct MethodBody and direct visibility
MethodBody statement slots can mint it. Source checks authenticate the call, `{`, pipe, identifier,
body, and `}` spans, horizontal-only spacing, and one physical line. The shared
`BraceCallBlockSyntaxParser#parse(call_ref, opening, context, route: MethodBody)` owns common
brace/header/scope/body/close mechanics and node construction; the route parser retains its grant,
callee policy, and owner relation.

## Binding and owner proof

Reuse `ReceiverFreeNominalMethodOwnerValidator#valid?` for topology and expose its existing
source-prefix coverage through a generic API; keep `valid_for_case?` delegating with unchanged
behavior. The new owner validator must prove the exact MethodBody statement edge (including the
single-`Expressions` corridor), the source-authenticated nominal method and visibility prefix, and
reject copied or transplanted `CallWithBlock`/`Block` nodes.

Extend `ProcLiteralBodyBindingValidator` narrowly. Strictly check all Var and implicit-Call names
inside an authenticated route’s receiver, arguments, and body against the parser’s incoming and
temporary block scopes. For surrounding source traversal, project only the authenticated block
parameter names in that owning method; the projected-name set is empty for other methods, functions,
and nominal bodies. Keep existing parameter-default-before-binding timing and all current parser
Var/implicit-Call rules. Replay the already-authenticated Begin/rescue arms in parser order so rescue
names are available from their arm through later arms and the rest of the method; this adds no rescue
syntax or owner grant. A body root is admitted only when both current expression grammar and existing
ownership validators admit it.

Postfix `If`/`Unless` AST children are condition-first although the preceding expression is parsed
first. Current postfix condition grammar is expression-only: it has no simple assignment dispatch,
local `OpAssign` requires an existing binding and does not alter binding classification, and a root
call-attached block followed by postfix control is rejected. Preserve existing replay for this
bounded grammar and cover a prebound source-order read. If postfix grammar later admits a
map-changing condition/body, this invariant expires; then replay must use the authenticated
`PostfixControlSourceEdgeFact` order (body, condition, Nop). Block `if` assignment conditions and
`elsif` chains remain condition-first in source and AST order.

## Rejected surface and preserved routes

Through this new grant, reject nested or wrapped `consume(@raw_ledger.each { |range| ... })`,
condition-slot braces, assignment-RHS braces, defaults, nested `CallWithBlock`/`Block`, shorthand
ownership, implicit callees,
named/splat arguments, missing or multiple parameters, empty or multiple body expressions, and
multiline header/body/close spans tree-free `Unsupported`. Receiver-bearing `self` methods remain
guard-only. Existing `do`/`end`, Proc-body brace, assignment-RHS brace, and postfix receiver-brace
routes retain their independent grants and owner policies.

## Measured falsifiers and rollback

The focused run passed the new MethodBody spec and the existing Proc-body block spec: 2 specs,
56 examples, zero failures/errors/pending. The tests cover the real witness and a non-Call body root,
source spans, block-local reads and shadowing/restoration, incoming receiver/argument scope, both
MethodBody wrapper forms, and refusals for nested calls, conditions, wrong slots/owners, multiline or
multiple bodies, and invalid parameter binding. Existing Proc, assignment-RHS, `do`/`end`, and
visibility behavior remained in the full regression suite.

GREEN04 passed the exact 15-path formatter, the focused gate above, and the 198-spec full suite
(2,410 examples; zero failures/errors/pending). Root review was **ROBUST** within the exercised
parser/AST/source-owner/binding/refusal/regression scope. The [full report](</opt/mldata_ssd/adamas-v2/method-body-brace-call-block-20261018-01/verification-green-04/reports/full-spec.json>)
(SHA-256 `815629422fb87ea663e73ba059162f5bd87eea52d009c751e68f1e070449c62b`) and
[receipt](</opt/mldata_ssd/adamas-v2/method-body-brace-call-block-20261018-01/verification-green-04/steps/full-spec/step-result.json>)
(SHA-256 `48bd7f587a766750db87e03626719ed0a4f1b3aac1b6a31d34d7e89cd7f277f6`) bind the full run.
The [focused receipt](</opt/mldata_ssd/adamas-v2/method-body-brace-call-block-20261018-01/verification-green-04/steps/green-focused-spec/step-result.json>)
is SHA-256 `9c8f9ad44f582b64f7fc602a63756c860116c9f62bfc170bbee940eeb4e6fc4e`; the [format receipt](</opt/mldata_ssd/adamas-v2/method-body-brace-call-block-20261018-01/verification-green-04/steps/green-format-check/step-result.json>)
is SHA-256 `c67a72d5eca451ed5ab270789998b1c6e9d0f1a840ad35063980fe0452b51288`.

CompileSession Probe16 remained diagnostic-only: 192 units (33 Complete, 159 Unsupported), with
189 common unit statuses unchanged and three new helper units Unsupported. Its first local
diagnostic was `lex_item.cr` `[6170,6193)` at `IsA`; this location is a next-falsifier pointer, not
a cause or closure result. The [report](</opt/mldata_ssd/adamas-v2/source-closure-frontier-20261018-16/runs/compile-session-20261019T035825.241878Z/reports/probe-report.json>)
(SHA-256 `4b44c6fed66b1fa4a6dc0d0813230bbc62587d17aa50989def2061909db2d172`) and
[receipt](</opt/mldata_ssd/adamas-v2/source-closure-frontier-20261018-16/runs/compile-session-20261019T035825.241878Z/steps/compile-session-probe/step-result.json>)
(SHA-256 `069fdd8888d6605887c909bda5ec07619c20f48a4b27cc477893b5880cccc37a`) record the observation.
No block execution/capture, type checking, Pin AST parity, native support, whole-source closure, or
S1/bootstrap capability is established. Refresh the focused/full gates and diagnostic probe after
relevant parser, source-owner, binding, declared-input, or toolchain changes. Rollback removes only
the MethodBody route and its owner/binding integration; established Proc, assignment-RHS, `do`/`end`,
and visibility routes remain intact.
