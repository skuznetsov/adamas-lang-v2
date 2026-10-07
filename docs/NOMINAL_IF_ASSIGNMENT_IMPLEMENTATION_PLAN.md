# Nominal `if` Assignment Implementation Plan

Plan status: **VERIFIED within the bounded syntax and projection slice**.
Focused run 10 passed 132/0/0/0 with 97 stable inputs, format run 11 passed
the exact ten-path roster, and dynamically enumerated full run 05 passed
1,075/0/0/0 across 61 specs with 2,229 stable inputs. The unchanged
`nominal_index.cr` is `Complete` and its full ordered 66-node Pin AST matches
exactly (81 candidate references). The 85-file census is status-only: 8
Complete, 75 Unsupported, and 2 Rejected; it identifies the next multiline
argument `->` barrier and the existing `scalar_call_target` `is_a` rejection.
This is not a lowering/runtime feature or general compatibility claim.

## Ownership and rollback

Parser/validator/spec ownership: `src/adamas_v2/frontend/parser.cr`,
`control_flow_parser.cr`, `syntax_node_expression_validator.cr`, and new
`spec/frontend/nominal_if_assignment_spec.cr`. Syntax-node representation is
unchanged. The projection path composes the existing
`source-root-require-prefix-v1`, `call-block-full-ast-v1`, and
`generic-types-v2` selectors with the `nominal-if-else-v1` projection for the
`If` condition and explicit-else shape. Exact whole-file parity now passes;
the earlier lack of top-level `Require` ownership was a historical comparator
blocker. No scalar lowerer or native compiler source changes were made.
Rollback is a revert of these parser, validator, and focused-spec paths;
projection changes must be reverted as their own
exact-path portion if parity remains blocked.

## Steps

1. **Falsify before production.** Focused tests cover the unchanged
   `if image = replay.image` plus explicit nonempty else form and a
   source-authentic cloned tree whose child boundaries cannot authenticate the
   `else` corridor. The historical pre-edit diagnostics at `=` and `else`
   identified the two barriers; those RED observations are superseded by the
   admitted syntax and full-AST result. A moved first error alone would not
   count as success. Positive controls cover an ordinary expression condition,
   an existing no-else block `if`, an existing scalar
   `ParserRun.parse_if` explicit-else tree, and the Case-control no-else
   fixture.
2. **Condition seam.** `parser.cr` supplies a dedicated condition
   continuation only to the existing block-`if` route. It checks the existing
   `assignment_ahead?`; for a simple local target it calls
   `parse_assignment(token, context, false, false)`, otherwise it delegates to
   the current expression continuation. It does not call the method-statement
   continuation from the condition or create a new permission/grant.
   `unless`, postfix, return, function, and general expression dispatch remain
   unchanged.
3. **Parse and own the explicit branch.** `ControlFlowParser.parse_block`
   recognizes explicit `else` only for block
   `if`, require at least one parser separator after the keyword, and parse a
   nonempty body. Preserve an empty then branch by anchoring its zero-width
   `Nop` at the explicit else token; do not move the historical no-else Nop.
   Pass ordinary `ControlBody` for this branch even when the
   enclosing then branch has `CaseControlThenBody` authority; retain the
   existing case-state separator tracking separately. Keep the implicit
   empty-else `Nop` and `elsif` refusal unchanged. Add no `else_span`: derive
   the exact keyword location from `then_body.end_byte` plus the existing
   separator scan, then verify the bytes and corridor to `else_body.start_byte`.
   This avoids a global metadata field and preserves scalar
   `ParserRun.parse_if` explicit-else trees unchanged.
4. **Validate independently.** `SyntaxNodeExpressionValidator` validates
   implicit and explicit block-control layouts. The implicit case
   requires the zero-width `Nop` at `end.start_byte` and separators from the
   then body to `end`. The explicit case requires a nonempty else body, exact
   `else` bytes at the derived source position, complete-trivia ownership from
   `if` to condition, an actual newline/CRLF or semicolon in each condition-to-
   then, then-to-else, after-else, and else-body-to-end corridor, and exact end.
   Complete comments may accompany those separators, but horizontal-only gaps
   and markers borrowed from comments must fail. A source-authentic cloned tree
   with equal-length layout forgeries must fail validation; postfix controls
   keep their current shape and have no else corridor.
5. **Keep projection separate.** The projector preserves the existing
   `If.condition` `Assign` projection and supports nonempty `else` plus the
   source-derived `else_location` under the independent
   `nominal-if-else-v1` selector. The accepted base tuple is
   `source-span` / `call-block-full-ast-v1` / `generic-types-v2`; it composes
   with `source-root-require-prefix-v1`, but not `case_control_schema`.
   Existing selector defaults and case-control behavior stay unchanged. The
   unchanged `nominal_index.cr` full-file comparison now passes exactly for
   all 66 ordered Pin nodes.
6. **Verify parser and boundary.** The focused parser roster, exact whole-file
   Pin AST comparison, final format roster, dynamic full suite, and source
   census are complete. Focused run 10 used:

   ```sh
   .cache/oracle/crystal-73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/source/.build/crystal spec \
     spec/frontend/nominal_if_assignment_spec.cr \
     spec/frontend/multiline_call_argument_spec.cr \
     spec/frontend/parser_slice_spec.cr \
     spec/frontend/receiver_shorthand_block_spec.cr \
     spec/frontend/top_level_path_receiver_call_spec.cr
   ```

   It passed 132/0/0/0. Format run 11 passed the exact ten-path roster
   (record SHA-256
   `2ba827e8b0d725c7a539ddf61e16e148d62a7806729ba0caa5be9909f355af6e`).
   Dynamic full run 05 passed 1,075/0/0/0 across 61 specs (record SHA-256
   `f67c6ba11a96383f358ce861c663ab28c4c621eda0dbfac9b38a1b9b6649f1ab`).
   Historical full run 04 had three failures from stale explicit-else test
   expectations and is superseded by run 05.
   Exact unchanged-source AST parity is in capture run 03: 66 ordered Pin
   nodes, 81 candidate references, record SHA-256
   `0cf6103cde5e96c70ed759e00fa5318957c9eff58f88182b86e5a4b3c2c196be`,
   comparison receipt SHA-256
   `5c21e73b994c2d2e5f89f62207ef0995aac3d0ed9cefe78b52e3c11ea344f6d5`.
   The fresh status census (terminal SHA-256
   `f98812c2b703bae125d52e6cb71f3258df66458f34f7133882dd965717ba5f67`)
   reports 8 Complete / 75 Unsupported / 2 Rejected of 85 Pin-accepted
   production files. This is not parity for the other files.

## Exact verification signals

- Focused parser spec: admitted tree has an `Assign` condition with target and
  RHS spans matching source; `If.span` covers `if`…`end`; `end_span` and
  the source-derived `else` corridor owns the exact keyword; branch bindings
  preserve the current `ParseSession` classification. Out-of-slice forms are tree-free
  `Unsupported`, not later validator exceptions.
- Forged-tree control: the unchanged-source clone passes the existing
  validator; mutations to then/else child boundaries that make the derived
  `else` corridor invalid fail validation. Equal-length mutations cover a
  comment-owned condition and horizontal-only gaps at all explicit branch
  boundaries. A preservation check confirms no new metadata on scalar
  `ParserRun.parse_if` explicit-else trees. The
  Case-control no-else fixture remains accepted, while `Case` in the added
  explicit-else slot is tree-free `Unsupported`.
- Full-file capability: unchanged `src/adamas_v2/semantic/nominal_index.cr`
  is `Complete`, and exact Pin full-tree comparison passes including the
  assignment condition and `else_location`. `Complete` without exact parity
  would not satisfy the DoD.
- Runtime boundary: direct scalar lowering of the fresh local assignment
  under `If` returns typed `UnsupportedSyntax` at the assignment span and no
  scalar tree. The whole-unit guard emits no executable or staging output;
  this does not claim that the whole-unit guard reaches the `If` node.

## Main risks and stop rule

The main parser risk is accidentally reusing statement callbacks in condition
position, which could admit specialized writes or attached blocks. The main
tree risk is accepting an unowned else anchor or erasing the implicit-versus-
explicit else distinction. The main value-proxy risk is treating a moved
diagnostic or `Complete` status as useful whole-file progress. Stop and
attribute any such failure before broadening the parser, owner corridor,
projection schema, or lowerer.
