# Common OpAssignment Grammar SDD

Grammar slice: **VERIFIED within measured syntax, source-layout/tree-ownership, native-refusal, and regression scope.** Source-capture closure remains **IN_PROGRESS**: v29 is Stable / Rejected / NotReady, not a source-closure or bootstrap result. The audited v28 snapshot covered 197 units (66 Complete / 131 Unsupported / 0 Rejected), preserving all prior 66 Complete units. Pin probes establish syntax-tree shape only, not evaluation, lowering, or runtime order.

Implemented grammar: recognize the fixed `+=`, `-=`, and `*=` tokens independently of the preceding token, then parse an eligible pending target and RHS through the existing assignment modules.

## Pre-change seam and measured boundary

Before this refactor, [ExpressionParser](../src/adamas_v2/frontend/expression_parser.cr) materialized local targets before compound dispatch, while the ClassVariable entry in [NominalMemberParser](../src/adamas_v2/frontend/nominal_member_parser.cr) used a separate owner route. Non-method statement entries also bypassed the existing postfix-control wrapper, so root-level compound statements could not associate a trailing `if` or `unless` with the completed write.

In the pre-change lexical path, `compound_assignment_at?` in [lexer_legacy_policy.cr](../src/adamas_v2/frontend/lexer_legacy_policy.cr) required a preceding Identifier or ClassVariable, and [lex_scan_engine.cr](../src/adamas_v2/frontend/lex_scan_engine.cr) otherwise classified these spellings as unsupported. The parser should own lvalue eligibility; recognizing a fixed operator token must not itself admit an assignment.

The Pin-only packet at `/opt/mldata_ssd/adamas-v2/op-assignment-pin-20261022-01` has 38 syntax rows across the base, supplemental, boundary, and CVar RHS matrices. It records OpAssign trees for the three stems, bound locals, IVar/CVar targets, and zero-, one-, and plural-index targets. It rejects unbound or invalid targets, safe/grouped indices, prior-line operators, separated `+ =`, `def +=`, and grouped IVar targets; `def +` and measured newline/comment RHS forms parse. `||=` and `&&=` remain deferred operators. The packet retains source cases, raw Pin output, and run receipts for all four batches.

The supplemental rows cover bound-local, IVar, and method-CVar targets with newline/comment trivia and typed-array RHS values. Four boundary rows confirm zero-index `items[] += rhs()`, plural-index `make()[i, j] += rhs()` with source order, outer postfix-If ownership, and refusal of `(@counter) += rhs()`. Five more CVar rows show direct nominal newline/comment RHS forms for typed arrays and hashes, plus a method CVar typed-hash RHS. These are parser-shape observations only; they preserve the candidate's CVar owner gate and imply no runtime semantics.

## Implemented parser boundary (verified scope)

The parser reuses `PlainAssignmentTarget`, `ExpressionValue`, and `OpAssignmentParser`; no parallel assignment-target carrier or assignment parser was added. The postfix suffix is shared through the narrow `PostfixControlParser`. `ExpressionParser` selects and passes a pending target, then delegates. Target validity, local binding checks, single publication, and the exact `OpAssign` shape stay in the existing assignment modules. The node has ordered `[target, value]` children, the operator stem/name span, and a target-through-RHS span.

Local compound assignment receives its pending target before Var materialization. Method and direct-nominal ClassVariable routes keep their existing owner preflight, then share operator consumption, RHS parsing, and publication. The RHS uses ordinary expression/trivia parsing where measured; newline/comment typed-collection cases no longer rely on separate compound adapters.

The outer TopLevel, ControlBody, and FunctionBody statement entries use the existing postfix-control wrapper; MethodBody retains its existing route. `ControlFlowParser` and explicit parenthesized atoms share the existing `PostfixControlParser`. The outer non-method statement path and grouped atoms now parse postfix conditions through `parse_condition_with_call_block` with callback admission disabled, so brace conditions reach the existing receiver-brace owner guard and remain tree-free refusals outside that owner. At the explicit `(`…`)` boundary, parse the inner expression, apply the expression-only postfix suffix, then require `)`. Thus `result = value if flag` places control around `Assign`, while `result = (value if flag)` places control inside the grouped RHS. The same atom-level rule applies inside already-supported call arguments and Case subjects. It does not add statement-list parsing, call-block attachment, MultiAssign postfix, or a new context/host capability. Ungrouped recursive RHS, condition, Case-subject, and Proc entry paths remain unchanged; existing CallWithBlock, ClassVariable OpAssign, root-local suppression, and MultiAssign guards remain in force. Public-Parser checks cover grouped `if`/`unless` in plain and compound RHSs, call arguments, and Case subjects, plus empty groups, missing delimiters, and grouped statement-list refusal. A valid but unimplemented keyword operand remains Unsupported; an empty RHS or true EOF is Rejected.

The candidate target surface is limited to the measured target forms that the existing parser can represent: an already-bound local; an InstanceVariable in its existing assignment owner corridor; a ClassVariable only through its existing direct-nominal or admitted method owner; and ordinary non-safe Index targets with the source-owned ordered arguments parsed by the existing index route. Pin confirms zero-, one-, and multi-argument index targets syntactically; candidate admission still depends on source-layout, generic-ownership, and parser tests. Preserve IndexRead as the OpAssign target. Do not rewrite it as IndexWrite or widen plain indexed `=` arity. Receiver-property calls, safe index targets, grouped index targets, invalid lvalues, and unbound locals remain tree-free refusals. The unbound-local rule is also present in Pin's parser result.

## Verification and source-capture result

The focused gate passed 515 examples. The unfiltered pinned Crystal 1.21.1
suite passed 3,245 examples with zero failures, errors, or pending examples;
the exact 36-path formatter check passed. [Full-suite result](</opt/mldata_ssd/adamas-v2/common-assignment-entry-20261022-01/runs/20261022T214104Z-63cdef9a/result.json>).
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

Refresh these checks when covered production, specs, fixtures, probes, or
pinned runtime bytes change.

Keep the existing ClassVariable owner gate. Route the RHS through the ordinary expression continuation for its actual `StatementContext`; do not duplicate operator grammar in the CVar adapter. Pin accepts a newline after an IVar operator and the attempt-05 CVar rows accept newline/comment trivia with typed collection RHS. Do not retain these measured compound-RHS forms behind separate adapter restrictions. Local OpAssign must still require an existing binding and must not initialize a new one.

Token recognition changes only for `+=`, `-=`, and `*=`. Keep strings and comments opaque, `def +` valid and `def +=` rejected, and `@counter\n += 1` separated from a compound assignment. Do not admit `||=`, `&&=`, `/=`, `**=`, `++`, or `--` in this slice. The syntax tree and validators prove source ownership and child order only; exactly-once runtime location evaluation and mutation semantics remain unimplemented. Existing local OpAssign native lowering remains unchanged. Newly admitted nonlocal targets remain parser-visible only and must receive a typed native refusal rather than emitted code.

## Falsifiers and DoD

The strongest falsifier is a Pin row that refuses a proposed target or yields a different tree shape. Keep that form refused instead of manufacturing parity. Also falsify the design if changing token recognition affects string/comment bytes or operator method names; if invalid or unbound targets publish a tree; if the target is duplicated, reordered, or loses its operator span; if IndexRead becomes IndexWrite; if CVar escapes its owner; or if native code is emitted for a nonlocal OpAssign or bypasses its typed refusal.

Add public-Parser tests for all three measured operators, IVar and one-/two-index targets, target/value order and byte spans, binding-before-RHS behavior, and the invalid-target/layout controls above. Keep existing CVar owner, receiver-property, scalar indexed-write, and deferred-operator tests intact. Add source-association and forged-tree checks at the existing validators; parser output alone is not proof that arbitrary OpAssign trees are valid. Preserve native refusal for the newly admitted nonlocal targets.

DoD after an implementation freeze: focused parser, lexer, ownership, and native-refusal specs pass; the unfiltered suite passes using `scripts/test.py` with the pinned Crystal and an external private temp root; the existing Whole-AST runner preserves prior fixture payloads and classifies only measured new rows; and a separate fresh source-capture census records its own result. The full suite must retain existing local binding, CVar owner, scalar index-write, and plain `=` behavior. Whole-AST preservation checks catch unintended syntax-tree changes; the source census independently checks the captured source surface. Neither result implies runtime execution or bootstrap readiness.

Rollback the lexer, parser, assignment-module, validator, and directly related spec changes together if token boundaries or ownership widen past these controls. Leave plain indexed assignment, the CVar owner policy, and unrelated assignment forms unchanged.
