# Assignment in While Conditions

Status: **VERIFIED within the bounded parser, source/binding, owner, and
regression scope below.** Verification was run at base HEAD
`fedecc43e94c06af1cfe9e6754729445f9d6240b` plus the frozen feature worktree
inputs. This is a syntax admission, not assignment evaluation or compiler
support.

## Signal and source anchor

At baseline HEAD `fedecc43e94c06af1cfe9e6754729445f9d6240b`, the first emitted
local diagnostic in Probe13 was `lex_item.cr` line 92, bytes `[2854,2855)`: the
`=` in `while current = node`. That diagnostic located a source frontier; it
did not by itself establish the direct Parser result. The separate nine-case
public-Parser reducer completed naturally with five `Complete` controls and
four `Unsupported` cases. Three same-line assignment conditions (ordinary
existing local, ordinary new local, and direct-self new local) were refused at
`=`. The fourth, a newline-RHS case, was also `Unsupported`; that result is not
evidence that the corresponding Crystal syntax is invalid. The report is
`/opt/mldata_ssd/adamas-v2/while-condition-assignment-20261018-01/runs/while-condition-assignment-reducer-20261018T222924.208469Z/reports/probe-report.json`
(SHA-256 `e6395f86a33defed05b971e89d3a2e80fc746d71a3e5385275c97957c6b1e3ce`);
the natural-exit `step-result.json` receipt has SHA-256
`0264c2e116282b70a3a6c588a16a8aa4e8db138008f66284d95c6f59686f5e57`.
The capture reached EOF and was reaped, and its fresh process group was absent.
This is baseline RED evidence, not an implementation result.

Before this slice, `ControlFlowParser.parse_while` sent the condition through its
ordinary expression continuation and requires the existing condition/body
control separator. `Parser` already has a statement-level dispatch for plain
local assignment and a `parse_assignment` path that maintains local binding
state and builds the existing `Assign` node. Pinned Crystal 1.21.1 parser
source (`73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef`, `parser.cr:1557–1574`)
uses `parse_op_assign_no_control` for a while condition. This is source evidence
for an upstream parser shape, not a fresh Pin AST comparison or proof of
candidate parity.

## Implemented boundary

In an already admitted method `while` condition, admit a leading simple local
assignment when the condition begins with an identifier followed by the
existing plain `=` form. Route that form through the existing ordinary-local
assignment implementation and represent it as the existing `Assign` node in
the existing While condition child. The assignment may initialize a new local
or update a local already present in the parser's binding state. Its right
side remains limited to the expression grammar already admitted at this
condition site.

All other conditions continue through the current expression continuation.
The assignment is the condition root for this slice; this does not add
assignment expressions inside arbitrary operators, parentheses, call
arguments, or other expression positions. It adds no AST kind and does not
alter the required separator after the condition, While body parsing, or
existing While owner rules.

The implementation adds an optional `ExpressionContinuation`
to `parse_assignment`. Existing statement callers keep the default; the While
condition route supplies `@expressions.parse` for the right-hand side. This
uses the established expression-only parser without routing the RHS through
`Parser#parse_expression`, whose postfix-control wrapper could grant a broader
condition form. The callback is also passed through the two existing
Return-only `BeginRescueBodyParser` call sites to preserve their updated call
signature; those paths do not use it. The focused and full regressions passed.

## Preserved boundaries and source proof

The new route reuses the existing local-target, `=` spelling/span, and
binding checks. It does not inherit specialized assignment permissions for
instance variables, class variables, index writes, compound assignments,
assignment-RHS `if`, or call-block braces. Existing call-block and Proc
condition refusals, specialized assignment admission, and baseline local
compound-assignment condition behavior remain unchanged; the new route grants
no new owner or statement slot. Assignment binding timing is unchanged, and
the existing `Assign` representation is reused.

The design invariant is that public-tree validation binds the target and
assignment span to the actual source `=` and identifier. The measured
public-tree mutation replaces `=` with `>` and is rejected; broader
comment/string donation or identifier-retarget mutations were not exercised.
This slice adds no assignment-owner policy: existing parser, source-shape, and
owner checks continue to govern the resulting tree. General source closure is
not implied.

## Falsifiers and completion

The measured focused baseline had five `Complete` controls, including boolean
literal, bound-local, parameter-read, and block-if forms. The three same-line
assignment conditions listed above were the discriminator. The newline-RHS
case remains a separate observation, not a language-validity oracle. The
focused implementation tests cover new and pre-bound locals, the existing
`Assign` shape, While condition/body edges, ordinary expression controls, and
the public-tree mutation that replaces `=` with `>`. They also preserve
baseline local compound-assignment conditions. The new RHS test directly
measures refusal of postfix If/Unless forms; existing call-block and Proc
routes remain unchanged, but the new RHS test does not measure those refusals.

Verification at base HEAD `fedecc43e94c06af1cfe9e6754729445f9d6240b` plus
frozen feature worktree inputs: the eight-file focused `crystal spec
--error-trace` run passed 90 examples; formatting passed on five Crystal
paths; the frozen 196-spec full roster passed 2,387 examples with zero
failures, errors, or pending. The 408 declared gate inputs were unchanged.
The full report is
[`full-spec.json`](</opt/mldata_ssd/adamas-v2/while-condition-assignment-20261018-01/verification-green-02/reports/full-spec.json>)
(SHA-256 `68bb97405690abbd2c0f266240fba505c18e672fb1593cf392e8449f4f307cd3`)
and the natural-exit receipt is
[`step-result.json`](</opt/mldata_ssd/adamas-v2/while-condition-assignment-20261018-01/verification-green-02/steps/full-spec/step-result.json>)
(SHA-256 `9fdc87f725958f59198decee45e810a8df35785e1ba755aab965c4b2eda78a4b`).

The separate CompileSession Probe14 remained `Stable / Rejected / NotReady`
for 189 units (33 `Complete`, 156 `Unsupported`), with 187 local and two
pinned require edges resolved. All 189 Probe13 unit statuses were unchanged.
Diagnostics in `lex_item.cr` and `lexer_legacy_policy.cr` advanced beyond `=`;
those files' bytes were unchanged. The third range change was source-span drift
in edited `begin_rescue_body_parser.cr`, not a capability transition. The first
emitted local diagnostic moved in `lex_item.cr` from the `=` in `while current =
node` to the `case` in `item = case candidate.event_kind`; the first pinned
diagnostic remained the `sync/mutex.cr` suffix. The [report](</opt/mldata_ssd/adamas-v2/source-closure-frontier-20261018-14/runs/compile-session-20261018T225242.032326Z/reports/probe-report.json>)
(SHA-256 `deb18acf88448603988544fbd5f3a245882f841e7ae0dfdbcfd82e671d587adb`)
and [receipt](</opt/mldata_ssd/adamas-v2/source-closure-frontier-20261018-14/runs/compile-session-20261018T225242.032326Z/steps/compile-session-probe/step-result.json>)
(SHA-256 `eedda2c23e48c31a1f53e5d10aeeae79fbef42989fae7b61250fb7812d021eda`)
bind this diagnostic capture; it is not a coverage or bootstrap measure.
Refresh the probe after relevant parser, assignment-source, declared-input,
or toolchain changes.

## Risk and rollback

The main risk is letting a condition-specific dispatch inherit statement-only
assignment grants or change when a local becomes initialized. The route is
limited to a leading ordinary local and reuses the existing assignment parser
and binding service, with a distinct RHS entry that preserves postfix-control,
call-block, and Proc boundaries. Roll back the While-condition dispatch and
its focused tests together if source ownership, binding order, or existing
assignment permissions change outside this boundary.

This slice establishes no assignment runtime semantics, type checking, ABI or
layout behavior, native lowering, Pin AST parity, whole-source compatibility,
or S1/bootstrap progress.
