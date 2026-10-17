# Logical OR Line Continuation SDD

Status: **VERIFIED within the bounded expression-parser and source-ownership profile**; see the [evidence packet](../.landmark/evidence/logical-or-continuation.json).
Current frontier: accept a line break after `||` only when the existing expression parser can parse a right operand, while preserving existing source-owned expression paths such as a shorthand-block receiver inside a binary operand.

## Admitted

Within the existing `ExpressionParser` routes, `||` may be followed by one or more newline trivia items and then a valid right operand. Horizontal space and comments may occur around those newlines; LF, blank-line, and CRLF spellings preserve the same logical-OR syntax. The route already serves method-body statements and their admitted `if`/`while` conditions. It must retain existing `Or` nodes, left associativity, `&&` precedence, source spans from the left operand through the right operand, and authenticated shorthand-block ownership when that block is a binary operand.

## Rejected / unchanged

A missing right operand at `end`, EOF, semicolon, or another logical operator remains `Rejected(ExpectedExpression)` at the blocking token. A newline before `||` remains a statement boundary and the existing method-body route reports `Unsupported`; a leading `||` remains outside the admitted expression route. The source-backed tree validator must also reject a forged `Or` whose source places that newline before the token. Do not reinterpret it as a continuation. Ordinary newlines between method-body statements remain separate statements. Top-level `||` remains `Unsupported` under the current top-level parser route; this slice does not add top-level binary-operator support or make a claim about Crystal language validity. No other binary-operator continuation, `NominalArithmeticParser` behavior, AST kind, wire field, lowering, or runtime behavior changes.

## Source and rationale

Before this slice, six measured whole-source first-error rows stopped after `||` at `compile_session_types.cr:81`, `project_nominal_index_types.cr:42`, `constant_assignment_ownership_validator.cr:14`, `lexer_legacy_policy.cr:35`, `method_parser.cr:49`, and `parser_types.cr:105`. These are first-error observations, not a completeness claim. `parse_and` already skipped continuation trivia and checked for a right operand after `&&`; `parse_or` checked immediately after consuming `||`. This change shares the logical continuation path without widening the separate arithmetic parser.

## Falsifiers and DoD

`spec/frontend/logical_or_continuation_spec.cr` proves method-body, `if`, and `while` condition acceptance; existing And/Or precedence and left association; exact operand child order and source span; horizontal/comment/blank-line/CRLF forms; missing-right-operand diagnostics; and the negative boundaries above. Its forged-tree check rebinds a valid same-line `Or` tree to same-width bytes with the newline before `||`, requiring rejection by the shape gate rather than relying on parser output. `spec/frontend/receiver_shorthand_block_ownership_spec.cr` independently proves that a pre-`||` newline is rejected with the exact `Or` layout diagnostic, that a post-`||` newline parses with a retained shorthand node, and that rebinding the original same-line tree to the post-operator newline preserves that node. Ordinary `+` gaps remain rejected.

## Verification record

The initial public-parser/forged-layout RED v2 had 9 examples, 6 failures, 0 errors, and 0 pending; it exited naturally with status 1. The first full GREEN attempt reported 1,970 examples with one failure from a stale pre-OR diagnostic expectation. The selected shorthand composition RED v3 then exposed the separate owner-corridor restriction: 1 example, 0 failures, 1 error, and 0 pending, with the exact ownership `ArgumentError`.

Final GREEN v2 passed formatting for the five changed Crystal paths, the focused eight-spec run (96 examples, 0 failures/errors/pending), and the full Adamas v2 repository suite under pinned Crystal 1.21.1 (1,973 examples, 0 failures/errors/pending). The run bound 544 declared input/tool entries at HEAD `16b9cddd7b4b7555da7d355846395711a5440be5`; that manifest is not a claim about the complete process read closure. Root independently audited the run and returned ROBUST within this syntax/ownership scope ([evidence packet](../.landmark/evidence/logical-or-continuation.json)).

Strongest boundary attack: verify malformed RHS cases report `ExpectedExpression`, rather than accepting a control terminator or consuming a following statement; then rebind a source-authentic shorthand-containing `Or` tree with the newline moved across the operator to ensure only the post-operator layout is admitted. Both boundaries passed in the recorded suite; a failure reopens this frontier.

Rollback: revert only the `expression_parser.cr` continuation helper/call-site change, `syntax_node_expression_validator.cr` logical-operator layout guard, and `shorthand_block_ownership_validator.cr` OR after-gap adjustment; retain these SDD/specs only if they continue to describe an independently useful boundary.
