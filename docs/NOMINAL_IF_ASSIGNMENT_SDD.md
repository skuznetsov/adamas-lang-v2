# Nominal `if` Assignment Frontier SDD

Document status: **VERIFIED within the bounded syntax and projection slice**

Current frontier: block-`if` simple local-assignment conditions and explicit
nonempty `else`, alongside ordinary expression conditions, pass the focused,
format, full-suite, and unchanged-source AST gates.

Bounded context: the existing method-body `ControlFlowParser` route and the
unchanged `src/adamas_v2/semantic/nominal_index.cr` witness.

Return pointer: the status-only source census reports a later
`ExpressionParser` multiline-argument `->` rejection. General grammar,
semantics, runtime, and bootstrap remain open.

## Problem and measured boundary

Before the parser change, the source-bound diagnostic rejected
`if image = replay.image` at `=` `[907,908)`; replacing only that condition
with `if true` advanced to explicit `else` `[989,993)`. The differential record
is SHA-256
`a7020dc0bf366bdaf2584e4797eb89a06c9cd7724ad3b0db868271ededa05ae3`. Focused
run 10 passes 132/0/0/0 with 97 stable inputs, including all 85 production
files. Format run 11 passed the exact ten-path roster, and dynamic full run 05
passed 1,075/0/0/0 across 61 specs with 2,229 stable inputs. The unchanged
`nominal_index.cr` is `Complete`; its full ordered 66-node Pin AST matches
exactly (81 candidate references). The current census is status-only: 8 of 85
production files are Complete, 75 Unsupported, and 2 Rejected. It reports a
later `ExpressionParser` rejection at `->` `[1228,1229)` and the existing
`scalar_call_target` rejection at `is_a`. This census does not establish parity
for its other files; parser status alone is not parity evidence.

The full-file capture and comparison are recorded under
`.cache/oracle/verification/multiline-call/source-span-full-file-candidate/runs/source-span-full-file-root-20261006-03/`:
record SHA-256
`0cf6103cde5e96c70ed759e00fa5318957c9eff58f88182b86e5a4b3c2c196be`, wire
SHA-256 `85efe9523d4a218b44d53565dacc7237c4d495f9c2af6763b84c0fcfa00e12ce`,
and independent comparison receipt SHA-256
`5c21e73b994c2d2e5f89f62207ef0995aac3d0ed9cefe78b52e3c11ea344f6d5`.
The final format record is
`.cache/oracle/verification/owner-static-method/test-gate/runs/owner-static-format-20261006-11/record.json`
(SHA-256 `2ba827e8b0d725c7a539ddf61e16e148d62a7806729ba0caa5be9909f355af6e`).

The relevant route is `ParserRun.parse_statement` →
`ControlFlowParser.parse_statement` → `parse_block`. Before this increment,
`parse_block` obtained the condition through the general expression
continuation and refused explicit `else`. `ParserRun.parse_assignment` owns local binding
initialization, self-initialization checks, target `Var` spans, and `Assign`
construction. `SyntaxNodeExpressionValidator` already accepts `Assign` among
expression operands, but before this increment block-control layout admitted
only the synthetic empty else slot.

## Admitted surface

- A block `if` in the existing `StatementContext::MethodBody` control route
  may have either an existing expression condition or one simple local
  assignment condition: `identifier = existing_expression`.
- The local assignment reuses `ParserRun.parse_assignment` and its current
  `ParseSession` binding policy. Its target is the source-owned `Var` child;
  the RHS is parsed by the existing expression grammar. This does not create
  a new branch scope or change how current method-body bindings flow into the
  then branch, else branch, or subsequent statements.
- The assignment-condition route disables call-block attachment and all
  specialized assignment permissions. It does not mint or inherit an indexed
  write grant. Only the existing `control_body_statement_continuation` parses
  branch statements.
- A block `if` may have a nonempty explicit `else` body. Its statements use
  the ordinary `ControlBody` slot, even when the `if` is nested in a case
  arm. They do not receive the special `CaseControlThenBody` permission used
  by the existing then branch. The child order remains
  `[condition, then_body, else_body]`; `elsif` remains unsupported.
- Existing block `if` without an explicit `else` retains its synthetic empty
  `Nop` branch. New syntax is limited to the existing method-body control
  parser; it does not add top-level/function control parsing.
- For the new explicit-else form, the `if`-to-condition corridor must be
  complete syntax trivia, and each branch boundary must contain an actual
  newline/CRLF or semicolon: condition-to-then, then-to-`else`, after `else`,
  and else-body-to-`end`. Horizontal whitespace and complete line comments
  may accompany a separator; whitespace alone is not a separator, and an
  unterminated comment cannot own a marker. The existing then-body policy is
  not tightened. An empty then branch remains allowed and anchors its zero-
  width `Nop` at the derived `else` token. The explicit else body must be
  nonempty. The legacy no-else route retains its prior separator policy.

## Source ownership and projection contract

`If.span` owns `if` through `end`; `If.end_span` owns the closing `end` token.
No `else_span` field is added. The existing layout validator can derive the
only admissible `else` start from `then_body.end_byte` by skipping the exact
control separators, then require the source bytes there to be `else` and
require the following separators to end at `else_body.start_byte`. The new
explicit route also requires complete syntax trivia from the `if` keyword to
its condition and an actual separator in every condition/branch/closing
corridor. This prevents condition or marker bytes from being borrowed out of a
comment and prevents horizontal-only gaps from masquerading as statement
boundaries. This is a deterministic source-owned check, not substring search.
For implicit else, the
else child remains the zero-width `Nop` at `end.start_byte`, and the current
separator-to-end check remains in force. An explicit empty else cannot pass
the explicit-body branch check. Postfix controls have no else token and retain
their current shape validation. This also leaves existing scalar
`ParserRun.parse_if` explicit-else trees unchanged: they continue using the
legacy block-layout validator and carry no new metadata.
No node kind gains an else-specific metadata field; `Unless`, postfix control,
and non-`If` shapes remain validated by their existing source-layout rules.

The Pin AST represents this anchor as `else_location`, a point at the first
byte of `else`; the projector derives that point from the source and validated
then/else child boundaries. Parser admission and projection are separate
work. The additive `nominal-if-else-v1` selector is independent of the
source-root require selector and may be composed with
`source-root-require-prefix-v1`. Its base tuple remains
`source-span` / `call-block-full-ast-v1` / `generic-types-v2`; it is not
co-selected with `case_control_schema`. Defaults and existing case-control
behavior remain unchanged. Projection must support an `Assign` condition,
nonempty else child, and `else_location`, then compare the complete source tree
exactly. No prefix comparison or partial-node-count result is sufficient.

## Rejected surface and preserved policies

- Assignment is not admitted as a general expression. Assignment conditions
  in `unless` or postfix controls, and assignment values in returns, call
  arguments, operators, or parenthesized contexts remain outside this slice.
  This does not change existing statement-assignment behavior in scalar,
  top-level, or function contexts. Ordinary expression conditions in the
  admitted block-`if` route remain available.
- `_`, instance/class-variable assignment, compound assignment, indexed
  assignment, assignment RHS chaining, and attached blocks do not enter the
  new condition route. `elsif`, single-line bodies, empty explicit else, and
  a `Case` in the new explicit-else slot remain unsupported. Preserve the
  existing no-else case-control fixture where a `Case` is admitted in the
  then branch under `CaseControlThenBody`.
- Call-block, visibility receiver, specialized assignment, statement-slot,
  and owner-validator policies remain unchanged. The parser must reject an
  out-of-slice form as typed `Unsupported` before publishing a tree; shape
  validation is not a substitute for parser refusal.
- Native lowering is unchanged. In particular, a fresh local `Assign` under
  `If` remains subject to `ScalarLowerer`'s existing control-depth refusal.
  Parsing or Pin AST parity does not claim lowering, executable output, or
  runtime support. Whole-unit native compilation must remain fail-closed with
  no executable or staging output for unsupported units.

## Falsifiers and stop rule

Focused tests must establish the exact `Assign` target/value spans and names,
binding classification in both branches and after the `if`, the full `if` /
`else` / `end` source layout, and rejection of an otherwise valid cloned tree
whose then/else spans no longer own the derived source `else` corridor.
Equal-length cloned-tree mutations must also reject comment-owned condition
text and horizontal-only condition/then, then/else, and else/end corridors;
identical-source clones and comments followed by real separator/keyword bytes
remain valid controls.
Preservation controls include a scalar explicit-else tree and the existing
Case-control no-else fixture. A Case in the new explicit-else slot must be
tree-free `Unsupported`. Negative tests cover self-initialization, specialized and
indexed targets, assignment in excluded expression slots, `elsif`, empty
else, and missing terminators. A direct scalar-lowering test must retain the
typed unsupported boundary.

The primary capability discriminator is that the unchanged
`nominal_index.cr` becomes fully parsed and its complete AST equals the pinned
Pin tree under the reviewed full-file comparator. A first-error shift,
`Complete` status alone, or a native no-artifact guard is partial evidence.
Any new unsupported form or owner failure stops widening and is attributed
before changing grammar or projection. The measured whole-file witness closes
only this bounded slice; the status-only census is a continuation aid, not
parity evidence for other sources.
