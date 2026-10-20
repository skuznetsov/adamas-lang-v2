# Common assignment grammar

**Status: VERIFIED within the measured syntax, source-association, refusal,
and regression scope.** Focused-08, unfiltered full-03, exact-path format-07,
and capture-05 passed their stated gates. The earlier full-01 failure and
capture-04 setter misclassification are retained as history and were
addressed before these current gates. This document records a bounded parser
slice, not general Crystal compatibility or execution support.

## Problem and decision

Assignment parsing previously entered through separate statement routes and a
one-use `IndexWriteStatementGrant`. That made assignment depend on which
enclosing parser called it and complicated a shared right-hand side. The
implementation gives ordinary plain assignment one low-precedence,
right-associative production. It selects a target before publishing target
nodes, consumes the exact `=` token, and parses the right-hand side through the
same recursive expression grammar used by the surrounding expression.

This must not become another owner-permission table or a large conditional in
`parser.cr`. Existing body parsers should hand off at their normal expression
or statement boundary. Publication validation continues to authenticate real
source spans, child roles, ownership, reachability, arena, and revision; it
does not grant assignment syntax by an owner-kind list. The public validating
`SyntaxTree` constructor remains in place.

The one-use `IndexWriteStatementGrant`, direct-`MethodBody` assignment owner
list, and duplicated nominal local-assignment route have been retired in favor
of the shared production and source-authenticated target/edge checks. Constant
targets remain outside this common production: static constant assignments
retain only their existing constant-member route, while a valid `Path =`
outside that route remains tree-free `Unsupported`. Dynamic or nested constant
assignment in a lexical method definition or a constant-assignment RHS is
rejected.

## Primary evidence

The pinned Crystal 1.21.1 parser probe was run against Crystal commit
`73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef` (executable SHA-256
`0fbbf5525be2735361d085caddab74fb4bf81d64f76eb99d9d137ff106dcb3b8`). Its
parser source SHA-256 is `547b3bf3e290716bd69938572bf02ad1534b4e2bd28701570fd0e547f5bde0b8`;
the AST probe SHA-256 is
`46c79931d3753e81a43ae0dc2c4a44d2d3bf5fd741d8358cfa0e32e6e5a17194`.

The ordered 23-fixture run produced 18 ASTs and 5 syntax errors, with no other
error class. The observed ASTs include direct indexed writes; writes under
`if`, including postfix `if`; local-assignment control with postfix `if` and
`unless`; nested callback and `Hash.new` default bodies; ivar-backed targets;
indexed writes in local-assignment RHSs; call receivers and index expressions;
right-associative local and indexed assignments; a newline after `=`;
nominal-body constant RHS; and grouped assignment as an expression operand.
Equality remains an index read followed by `==`.

The five syntax errors were the tested ungrouped operator-before-assignment,
grouped index target, grouped binary target, local self-initialization, and
dynamic constant assignment in a method. A grouped assignment operand parsed
successfully, so parentheses around an RHS operand must not be confused with
parentheses around an assignment target. Crystal also parsed indexed `+=` to
an AST; Adamas still keeps that form tree-free `Unsupported` because this slice
does not establish single-evaluation behavior or lowering for compound indexed
writes.

The durable probe packet is
`/opt/mldata_ssd/adamas-v2/source-closure-grammar-20261019-01/common-assignment-primary-preparation-01/`:

- `receipt.json` SHA-256
  `145f1e3066c9a3deaa7197148d08be95ddd90f0b09ad5e709e8412037406aaca`;
- `execute.stdout.log` SHA-256
  `b85f2778e67377e9ad72245e1efe5e998c7acac32637808f4cd42164105cdee0`;
- `fixture_matrix.json` SHA-256
  `810648f67fd74457f406f03bda7b9ea262c106d4c31c7d2eccbe7dbc94859df7`;
- root's raw/input audit SHA-256
  `aa8c900dea1503b5013b6d61e9bd0ccc932c441110bc8682f39664e53981a3b8`.

The audit binds the ordered fixture roster and raw-stream hashes. It is an
inspection of the same Pin run, not independent evidence that Adamas has the
same grammar or AST. Pin acceptance establishes syntax only, not type
resolution, runtime behavior, evaluation order, or bootstrap readiness.

The separate ten-case placement run is at
`/opt/mldata_ssd/adamas-v2/source-closure-grammar-20261019-01/common-assignment-placement-primary-20261019-01/`:
its receipt SHA-256 is
`c4a58c91f8a64d5d96cb44bfb285a96258f374da5f52994638b912dca9c7ef77`, its
stdout SHA-256 is
`e21db9d28c85c5d3ea5589eb003fb00b13161842d797b6a3dda6a42721386010`, and the
root audit SHA-256 is
`e510a9b914ecbd5de21fe1ff24882fc63abb4a3d8c37dd772def3b679fee1cfc`. It
produced 5 ASTs and 5 syntax errors. Pin accepted assignment in parenthesized
and command-call arguments, as an index argument, grouped before `&&`, and a
ternary expression on an indexed-write RHS. Pin rejected assignment after
`&&` or `||`, assignment in ungrouped ternary arms, prefix `!` before an
indexed assignment, and a nested operator before a later assignment. These
are syntax observations only; at that observation stage, they did not verify
candidate behavior. Semantic support remains unverified.

## Definition and constant-RHS scope observations

The audited 86-row Pin/candidate observation packet is
`/opt/mldata_ssd/adamas-v2/source-closure-grammar-20261019-01/common-assignment-legacy-observation-01/`.
Its receipt SHA-256 is
`90574e12355552f9d7f27c8fd7560483440134e616df34473b32e745f0e0d86c`, the
Pin stream SHA-256 is
`56a98c9c9a82299dc1b518405ab499cae59650d7caa3d83eccfbfef5754fa0e2`, the
candidate stream SHA-256 is
`d55465359ab288d9b26fc68cdf4b2335216f5aaea31fdfb3e629c5dbb05a2ddb`, and
the root input/stability audit SHA-256 is
`f61dd6542637bf41dbf734f734f6d6366fba2f3601e45bb1e2b642c35ce73172`. The
batch completed all five stages successfully with 97 bound inputs and 202
source files stable across the stages.

For `fixtures/default_assignment_body_scope.cr` (SHA-256
`c581055801abfda6a5ce44b8dcc771f49fbb2e6a7e65001f2259ff5dc02b1934`), Pin
parses `(other = 1)` in a parameter default and the body reference as `Var`;
the pre-fix candidate parsed that body reference as `Call`. For
`fixtures/default_assignment_later_default_and_body_scope.cr` (SHA-256
`2d79984adb14a6eee8f7eed7376763906957638dcb26a2246bf602c9dd061fc8`), Pin
binds the default-local `other` in both the later parameter default and body,
while the pre-fix candidate bound the later default but parsed the body
reference as `Call`. The parser now preserves these measured bindings; exact
tree assertions for both fixture byte strings are in the focused gate.

The method's local binding environment is isolated once across its parameters
and body. Each parameter's default is parsed before binding that parameter's
own name; the formal is bound before parsing the next default. Assignments in
a default become visible to later defaults and the body. The prior binding
environment is restored on normal return and every failure path, so one
declaration cannot leak locals into another. This binding lifetime is
distinct from lexical definition scope used to classify dynamic constant
assignments.

The control fixture `fixtures/constant_rhs_local_assignment_then_name.cr`
(SHA-256
`dadbd289aeec295be76b7924902e50a9a30066fe0b4c6a9d4a207ffe64ff1db6`)
produces an isolated local assignment inside the constant RHS; the following
`temporary` remains a `Call` in both Pin and candidate. Preserve this
constant-RHS scope while adding method-default bindings.

## Implemented bounded contract

The bounded production is a plain assignment expression with low precedence
and right association:

```text
assignment := selected-target "=" shared-expression
```

The expression on the right is recursive, so `a = b = c` preserves its
right-nested tree. It may be an admitted `if` value, an existing ordinary
expression, or a nested assignment. A line break after `=` is admitted only
where scanner and source-layout rules authenticate it. Postfix `if` and
`unless` remain expression forms around the assignment, not alternate
assignment parsers. Measured placements admit assignment in a call or command
argument, an index argument, a grouped left operand of `&&`, and a ternary
RHS. They reject the measured ungrouped logical and ternary placements; do
not infer additional placement rules beyond these cases.

The observed indexed-write representation is a `Call` with
`CallForm::IndexWrite` and ordered children `[receiver, index, value]`, with the
`[]=` name span tied to the source. Measured local, instance-variable, and
class-variable assignments use `Assign[target, value]`. A receiver-property
setter such as `state.contains_case = true` remains tree-free `Unsupported`;
capture-04 temporarily misclassified this valid Pin form as Rejected, and
capture-05 records it as Unsupported again. Other target families remain
subject to their existing context and source guards. A static `Path` target
remains owned by the existing constant-member parser route. Dynamic or nested
`Path` assignments in a method definition or while parsing a constant RHS are
rejected as invalid assignment targets. A `Path =` occurrence without an
owning constant-member route or either lexical rejection scope remains
tree-free `Unsupported`; this slice does not make it a general assignment
target.

The parser session uses two independent, exception-safe lexical scopes:
`with_definition_scope` / `definition_scope?` for each admitted Crystal `def`
route, spanning its name, parameters/defaults, and body, and
`with_constant_assignment_rhs_scope` / `constant_assignment_rhs?` around only
a constant assignment's RHS. Their counters and `ensure` restoration are not
coupled to the local binding map. `MethodParser` and the free-`def` route enter
definition scope before parsing parameters/defaults and leave it after the
body; the constant-member parser scopes only its RHS. This lexical `def` state
does not imply support for foreign `fun` declarations.

Target selection is provisional until the parser sees the exact assignment
operator and confirms the target form. An index candidate must remain a
transient parsed access until the parser chooses `IndexWrite`; a rejected or
misgrouped target must not leave an `IndexRead` or unreachable arena node
behind. `==` must remain equality, `+=` must not be mistaken for plain `=`,
and the supported recursive right-hand side must not absorb or omit a source
assignment marker.

The common production is used from the existing expression and nominal
assignment entry points. It retains the existing Begin, Case, and If RHS
continuations and the `IndexWrite` representation. The one-use grant API and
owner-only plain-CVar assignment restriction were retired. The method parser
now keeps one isolated local-binding environment across parameter defaults
and the body: parse a default before binding its own formal, then bind that
formal before the next default. The independent lexical definition and
constant-RHS scopes classify invalid dynamic/nested constant targets; they do
not authorize new owner routes.

Source validation authenticates the exact assignment operator,
target/value spans, and tested direct parent/child association. A cached
child-slot map checks assignment edges in linear tree time alongside existing
local source-coverage checks. This is not general root-to-source
significant-token coverage or equivalence between arbitrary public trees and
the whole source; root/interior-token omission remains a residual risk. No
second general-purpose precedence parser was added to public-tree validation.
The validator rejects the tested forged or rehomed trees using existing
source, shape, ownership, topology, arena, and revision checks. Parser-created
nodes do not bypass the public `SyntaxTree` validation boundary.

## Guard-only and out of scope

- Indexed compound assignment such as `items[i] += value` remains tree-free
  `Unsupported` until receiver/index single evaluation and lowering are
  specified and verified.
- Assignment subtrees in If conditions or arms that violate the preserved If
  owner contract remain tree-free `Unsupported`; this slice does not widen
  those independent ownership rules.
- No new native, HIR, wire-format, or frozen serializer support is implied.
  Unsupported forms must not produce `NativeReady`, partial IR, or output.
- No broad claim is made about all Crystal assignment targets, all expression
  positions, variable binding semantics, or parser parity. Preserve the
  measured negative controls and existing unrelated `OpAssign` behavior.
- Pin's AST is an oracle for the listed syntax distinctions only; Adamas must
  validate its own source spans, ordered children, and malformed-tree cases.

## Verification and recovery

Risk was **CAUTION**: precedence or target-selection mistakes can change
public trees or orphan arena nodes. The frozen pre-implementation RED ran 33
examples (22 assertion failures, 1 runtime error, 0 pending) against baseline
`058e488`. Its result is
`/opt/mldata_ssd/adamas-v2/repro-test-runner-20261019-01/common-assignment-corrected-red-01/result.json`
(SHA-256 `2e8ae10ac3954b3c445f31295d9490bec2734c3f95e3539b78731ccb4c22c420`);
the raw stream SHA-256 is
`e892de28027f151f3e1cbfc176204b0a76e3a984868729b033ae30c1e1fb7be3` and the
fixture audit SHA-256 is
`2f625c1eaf9eef142929a562d5b3c345947b039fbb041873c116e655337e8beb`.

The current focused-08 gate passed 739 examples with zero failures, errors,
or pending examples. Its result SHA-256 is
`8316551e6b18b2ad65c7969f8b3269113919fda36c7169db9a3b469cd71233ff` and root
audit SHA-256 is
`3d5e9337e3db9ceafe8fb50b89c32a8a0178d3bd3ea06531b2ae2cb10294c6d3`.
The unfiltered full-03 suite passed 2,739 examples with zero failures,
errors, or pending examples; its result SHA-256 is
`dc38e6934685b7a854cf8e999413d50a87accc60138fa63e803eb8c207ecbd1c`,
stdout SHA-256 is
`d4aec864a967935aac40c93e9b0319d40b2f0edbdaa1dab23dd2414762de184f`, and
root audit SHA-256 is
`02874494b628a97ae2ada4c6ad2643cbafe1924f6d52922d4c23bad6f7db76a5`.
Root audited 665 declared source/spec/tool inputs plus two fixture maps and
ten projection inputs before and after the run; owned scratch was empty.
These gates establish regression behavior only within the tested slice.

Capture-04 exposed one source-capture bug: the valid Pin receiver setter
`state.contains_case = true` inside a callback on `@case_control_states` was
reported Rejected. The parser now classifies this unsupported setter as
tree-free `Unsupported`. Fresh capture-05 returned `Stable / NotReady / Rejected`
overall and 190 observed units: 46 Complete, 144 Unsupported, 0 Rejected.
Compared with capture-03, 187 prior units survived; none of their Complete
statuses regressed, and one prior Unsupported unit,
`frontend/index_write_parser.cr`, advanced to Complete. The inventory also
contains three added modules and one retired validator; these counts are not
language coverage. Capture-05 receipt SHA-256 is
`16608279d830875bca945475bb34e13812576d2b84bcb0faa0de445d3cd3f072`, report
SHA-256 is
`6e8fc119505d565a939b6caf79b22ab0c27d1fd4a72a1c5ea85c01ade37f7a66`, root
audit SHA-256 is
`41efd0404b9896f68700571b9ed3da3a0d7cdcbc2dc329ae4ef8b8156738067e`, and
cleanup SHA-256 is
`7ed7af2c195f7ac0339cd5ab6887f9cdd6b037ab803f638b637a7e670c2cd11f`.
The retained failure in capture-04 remains useful regression history; it is
not the current capture result.

Format-07 passed the pinned formatter check over 42 changed Crystal paths with
unchanged input hashes, zero output, and no remaining private runtime. Its
receipt SHA-256 is
`674305587c403f9b44f23d78bc3de838af6bf180a76c724542a7d19fce939d42`; the
runner SHA-256 is
`b81ded31df2e40373d3f4517f5bba6a25e28c1199ccc90bd8d65e33676753bac`, and the
manifest SHA-256 is
`12cf3fdf064b1eaf4e6e4c99f4804c9a7c97f6e4a445c7c5b73cd7c1a4ef1c41`; root
audit SHA-256 is
`97037d7fb6f61283c87eb93c8d6ac0963a7f6fdd18bbdeff580bfa6dcefa6267`.
Earlier focused-05/full-01 and format-06 results are historical
pre-setter-guard gates, not the final source state. The current focused, full,
format, and capture gates support **VERIFIED** only for the measured syntax,
source-association, refusal, and regression scope. No test suite or source
capture establishes assignment evaluation, typing, native or wire support,
full Crystal compatibility, or S0-S3 bootstrap.

The strongest falsifier is a public-tree forgery that keeps authentic local
spans while changing grouping, precedence, target/value association, or a
postfix receiver around an assignment. A second is malformed speculative
target selection that leaves an orphan `IndexRead`. The constructor and
source-association adversaries cover the measured cases; general
root-to-source token coverage remains open. Rollback before commit is limited
to this task's owned diff, preserving unrelated work; after commit use a
conventional revert. Reopen this SDD if the Pin oracle, assignment source
guard, parser shape, consumer boundary, or toolchain changes.
