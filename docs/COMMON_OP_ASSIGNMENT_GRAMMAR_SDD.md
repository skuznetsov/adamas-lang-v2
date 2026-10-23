# Common OpAssignment Grammar SDD

Grammar slice: **VERIFIED within the measured 17-operator parser, source-layout/tree-ownership, native-refusal, and regression scope.** Source-capture closure remains **IN_PROGRESS**: the historical v29 record below predates this grammar expansion and is not a current source-closure or bootstrap result. Pin comparisons establish bounded syntax and tree shape only, not evaluation, lowering, or runtime order.

The shared lexer recognizes the 17 compound-assignment spellings `+=`, `-=`, `*=`, `/=`, `//=`, `%=`, `**=`, `&=`, `|=`, `^=`, `<<=`, `>>=`, `&+=`, `&-=`, `&*=`, `||=`, and `&&=`. The parser consumes these through the existing assignment-target and RHS routes. Token recognition does not itself authorize an lvalue: existing target, binding, source-layout, and owner checks still govern tree publication.

## Pre-change seam and measured boundary

Before this refactor, [ExpressionParser](../src/adamas_v2/frontend/expression_parser.cr) materialized local targets before compound dispatch, while the ClassVariable entry in [NominalMemberParser](../src/adamas_v2/frontend/nominal_member_parser.cr) used a separate owner route. Non-method statement entries also bypassed the existing postfix-control wrapper, so root-level compound statements could not associate a trailing `if` or `unless` with the completed write.

In the pre-change lexical path, `compound_assignment_at?` in [lexer_legacy_policy.cr](../src/adamas_v2/frontend/lexer_legacy_policy.cr) required a preceding Identifier or ClassVariable, and [lex_scan_engine.cr](../src/adamas_v2/frontend/lex_scan_engine.cr) otherwise classified these spellings as unsupported. The parser should own lvalue eligibility; recognizing a fixed operator token must not itself admit an assignment.

The Pin-only packet at `/opt/mldata_ssd/adamas-v2/op-assignment-pin-20261022-01` is historical evidence for the initial three stems. Its 38 rows cover bound locals, IVar/CVar targets, and zero-, one-, and plural-index targets, plus invalid targets, separated spellings, and owner boundaries. At that point `||=` and `&&=` were deferred; later common-token and Pin comparison evidence below supersedes that token inventory while retaining the same lvalue and source-owner constraints. The packet retains its original source cases, Pin output, and four run receipts.

The supplemental rows cover bound-local, IVar, and method-CVar targets with newline/comment trivia and typed-array RHS values. Four boundary rows confirm zero-index `items[] += rhs()`, plural-index `make()[i, j] += rhs()` with source order, outer postfix-If ownership, and refusal of `(@counter) += rhs()`. Five more CVar rows show direct nominal newline/comment RHS forms for typed arrays and hashes, plus a method CVar typed-hash RHS. These are parser-shape observations only; they preserve the candidate's CVar owner gate and imply no runtime semantics.

## Implemented parser boundary (verified scope)

The parser reuses `PlainAssignmentTarget`, `ExpressionValue`, and `OpAssignmentParser`; no parallel assignment-target carrier or assignment parser was added. The postfix suffix is shared through the narrow `PostfixControlParser`. `ExpressionParser` selects and passes a pending target, then delegates. Target validity, local binding checks, single publication, and the exact `OpAssign` shape stay in the existing assignment modules. The node has ordered `[target, value]` children, the operator stem/name span, and a target-through-RHS span.

Local compound assignment receives its pending target before Var materialization. Method and direct-nominal ClassVariable routes keep their existing owner preflight, then share operator consumption, RHS parsing, and publication. The RHS uses ordinary expression/trivia parsing where measured; newline/comment typed-collection cases no longer rely on separate compound adapters.

The outer TopLevel, ControlBody, and FunctionBody statement entries use the existing postfix-control wrapper; MethodBody retains its existing route. `ControlFlowParser` and explicit parenthesized atoms share the existing `PostfixControlParser`. The outer non-method statement path and grouped atoms now parse postfix conditions through `parse_condition_with_call_block` with callback admission disabled, so brace conditions reach the existing receiver-brace owner guard and remain tree-free refusals outside that owner. At the explicit `(`…`)` boundary, parse the inner expression, apply the expression-only postfix suffix, then require `)`. Thus `result = value if flag` places control around `Assign`, while `result = (value if flag)` places control inside the grouped RHS. The same atom-level rule applies inside already-supported call arguments and Case subjects. It does not add statement-list parsing, call-block attachment, MultiAssign postfix, or a new context/host capability. Ungrouped recursive RHS, condition, Case-subject, and Proc entry paths remain unchanged; existing CallWithBlock, ClassVariable OpAssign, root-local suppression, and MultiAssign guards remain in force. Public-Parser checks cover grouped `if`/`unless` in plain and compound RHSs, call arguments, and Case subjects, plus empty groups, missing delimiters, and grouped statement-list refusal. A valid but unimplemented keyword operand remains Unsupported; an empty RHS or true EOF is Rejected.

The candidate target surface is limited to the measured target forms that the existing parser can represent: an already-bound local; an InstanceVariable in its existing assignment owner corridor; a ClassVariable only through its existing direct-nominal or admitted method owner; and ordinary non-safe Index targets with the source-owned ordered arguments parsed by the existing index route. Pin confirms zero-, one-, and multi-argument index targets syntactically; candidate admission still depends on source-layout, generic-ownership, and parser tests. Preserve IndexRead as the OpAssign target. Do not rewrite it as IndexWrite or widen plain indexed `=` arity. Receiver-property calls, safe index targets, grouped index targets, invalid lvalues, and unbound locals remain tree-free refusals. The unbound-local rule is also present in Pin's parser result.

## Historical three-operator gates and source-capture record (2026-10-22)

These focused, full-suite, formatter, and WholeAST results establish the
initial three-operator implementation only. They are retained as historical
lineage and do not verify the current 17-operator grammar. [Full-suite result](</opt/mldata_ssd/adamas-v2/common-assignment-entry-20261022-01/runs/20261022T214104Z-63cdef9a/result.json>).
WholeAST-03 compared 281 rows (216
normalized payload matches, 38 both-refused, 25 incomparable, and two
unsupported gaps), with no comparable mismatch; the prior 275-row prefix was
preserved. These checks establish the declared syntax, ownership, refusal,
and regression scope only.

The v28 source snapshot was Stable / Rejected / NotReady at 197 units (66
Complete / 131 Unsupported / 0 Rejected). V29 was also Stable / Rejected /
NotReady at 199 units (69 Complete / 130 Unsupported / 0 Rejected): all 197
v28 units and all 66 prior Complete units were preserved, two prior
Unsupported units advanced, and two units were added. Its original
pinned-record equality guard **failed** because the parser-dependent mutex
diagnostic moved from `[1191,2647)`, starting at `+` in `@counter += 1`,
to `[2164,2165)`, the comma in `counter, @counter = @counter, 0 if @type.reentrant?`.
That failed receipt is retained. A separate bounded offline audit checked
Pin identity/provenance and prior-unit preservation while allowing
parser-dependent diagnostic movement; it does not replace the failed capture
or promote the census to source closure. The [v29 report](</opt/mldata_ssd/adamas-v2/common-op-assignment-source-capture-20261022-01/capture-01/probe-report.json>)
and [failed receipt](</opt/mldata_ssd/adamas-v2/common-op-assignment-source-capture-20261022-01/capture-01/receipt.json>)
remain unchanged. The audit result is
[available here](</Volumes/Nata's Data/MLData/adamas-v2/common-op-assignment-source-capture-20261022-01/offline-audit-01/result.json>)
(SHA-256 `2c82d0768743f5e396de514ca7a1fb3fe92d64e537325236b5cf5a7f057828d6`).
The first remaining local Unsupported diagnostic is
`lex_string_interpolation_frame.cr` `[9257,9261)`, a next pointer rather than
an established cause. No S1, native execution, or full-source-closure claim
follows from these results.

## Current 17-operator verification (2026-10-23)

The pinned unfiltered suite passed 3,648 examples with zero failures, errors,
or pending examples. The accepted run used 21 reviewed overlays over base
`bebb42be368e891dcf96a28588ca4198ee5eff80`; its input map covered 855 Crystal
files plus `scripts/test.py` and `shard.yml`, stable before and after the run.
The 225-file source-only subset used by the paired comparisons matches that
tested map. The [run receipt](</opt/mldata_ssd/adamas-v2/common-op-assignment-stale-expectations-repair-20261023-01/gate-02/tools/runs/run-20261023T233000Z-36996/receipt.json>) records the gate and cleanup evidence.

A separate 35-row candidate/Pin comparison produced 29 Complete, 4 Rejected,
and 2 Unsupported candidate outcomes against 31 Pin-accepted rows and 4 Pin
syntax exceptions. All 29 Complete OpAssign rows matched the measured operator
spelling/span and bounded target/value shape. The two Unsupported rows are
property-call targets outside the current AST/owner corridor. The [result](</opt/mldata_ssd/adamas-v2/common-op-assignment-regex-discriminators-20261023-01/pair-35-followup-02/run-02/result.json>) and [observed rows](</opt/mldata_ssd/adamas-v2/common-op-assignment-regex-discriminators-20261023-01/pair-35-followup-02/run-02/stdout.log>) retain the exact fixture outcomes.

The separate 7-row slash probe produced 2 Complete, 1 Rejected, and 4
Unsupported candidate outcomes against 6 Pin-accepted rows and 1 Pin syntax
exception. The Complete rows are local `/=` assignments after a semicolon;
the four Unsupported rows are expression-start slash forms that Pin parses as
regular expressions. This is an acknowledged grammar gap, not a parity claim.
The [result](</opt/mldata_ssd/adamas-v2/common-op-assignment-regex-discriminators-20261023-01/regex-seven-followup-02/run-02/result.json>) and [observed rows](</opt/mldata_ssd/adamas-v2/common-op-assignment-regex-discriminators-20261023-01/regex-seven-followup-02/run-02/stdout.log>) retain the exact outcomes.

Both paired runs had stable inputs and source maps, no probe or candidate
contract errors, empty owned process groups, and removed private runtime
artifacts. The [tested-source manifest](</opt/mldata_ssd/adamas-v2/common-op-assignment-regex-discriminators-20261023-01/final-docs-draft-01/final-tested-manifest.json>) binds these results to the 21-overlay full-suite source state. Root review accepted the evidence as robust within this bounded parser, regression, and refusal scope. The prior v29 source capture remains historical; no fresh census was run for this expansion.

Refresh the applicable gate and paired probes when any covered production, spec, fixture, probe, or pinned runtime bytes change.

Keep the existing ClassVariable owner gate. Route the RHS through the ordinary expression continuation for its actual `StatementContext`; do not duplicate operator grammar in the CVar adapter. Pin accepts a newline after an IVar operator and the attempt-05 CVar rows accept newline/comment trivia with typed collection RHS. Do not retain these measured compound-RHS forms behind separate adapter restrictions. Local OpAssign must still require an existing binding and must not initialize a new one.

The common token production admits the 17 spellings listed above while preserving strings and comments as opaque source. It keeps operator-method names such as `def +` separate from compound tokens, and requires the source target and operator to occupy the measured same-line layout. A leading `/=` remains a deliberate tree-free Unsupported boundary because it can begin a regular expression; the parser does not implement that expression grammar. Four measured regex-prefix fixtures are Pin-accepted but remain candidate Unsupported, while `/=` following a supported assignment target is parsed as OpAssign. The syntax tree and validators establish source ownership and child order only; exactly-once runtime location evaluation and mutation semantics remain unimplemented. Existing local `+=`, `-=`, and `*=` native behavior remains under its prior tests. The other 14 admitted operators and newly admitted nonlocal targets receive typed native refusal without emitted output.

## Falsifiers and DoD

The strongest falsifier is a Pin row that refuses a proposed target or yields a different tree shape. Keep that form refused instead of manufacturing parity. Also falsify the design if changing token recognition affects string/comment bytes or operator method names; if invalid or unbound targets publish a tree; if the target is duplicated, reordered, or loses its operator span; if IndexRead becomes IndexWrite; if CVar escapes its owner; or if native code is emitted for a nonlocal OpAssign or bypasses its typed refusal.

Add public-Parser tests for all 17 admitted spellings, IVar and one-/two-index targets, target/value order and byte spans, binding-before-RHS behavior, and the invalid-target/layout controls above. Keep the CVar owner, receiver-property, and scalar indexed-write checks, and retain malformed-separator and expression-start slash boundaries. Add source-association and forged-tree checks at the existing validators; parser output alone is not proof that arbitrary OpAssign trees are valid. Preserve native refusal for the newly admitted nonlocal targets.

Current DoD is the combined pinned full suite, the bounded 35-row target/operator comparison, and the 7-row slash-ambiguity comparison on one 225-file candidate source map. These checks cover the current parser changes, source ownership, invalid-target classification, and native-refusal guards. They do not provide whole-AST parity, a fresh source-capture census, nonlocal runtime execution, or bootstrap readiness.

Rollback the lexer, parser, assignment-module, validator, and directly related spec changes together if token boundaries or ownership widen past these controls. Leave plain indexed assignment, the CVar owner policy, and unrelated assignment forms unchanged.
