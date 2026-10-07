# Multiline Parenthesized Call Arguments Implementation Plan

**Status: VERIFIED within the bounded syntax slice.** Focused run 10 passed
132/0/0/0 with 97 stable inputs, including all 85 production files. Format run
11 passed the exact ten-path roster. Full run 05 passed 1,075/0/0/0 across 61
dynamically selected specs with 2,229 stable inputs. The unchanged
`nominal_index.cr` is `Complete` and its entire ordered 66-node Pin AST matches
exactly (81 candidate references). The current 85-file census is status-only:
8 Complete, 75 Unsupported, and 2 Rejected. It still reports an
`ExpressionParser` rejection at `->` `[1228,1229)` in a multiline argument and
the existing `scalar_call_target` rejection at `is_a`. This is not general
Crystal compatibility or runtime support.

## Ownership and implementation shape

The implementation is confined to:

- `src/adamas_v2/frontend/expression_parser.cr`: the existing explicit-call
  argument path and its boundary decisions;
- `src/adamas_v2/frontend/syntax_node_expression_validator.cr`: validates the
  newly admitted trivia corridors and rejects forged newline-before-comma
  layouts;
- `spec/frontend/multiline_call_argument_spec.cr`: focused admission,
  rejection, and preservation cases.

The layout helper is the private `skip_argument_layout` in
`ExpressionParser`; no helper file or facade require was added.

Keep `ParserRun#parse_direct_call`, top-level path receiver calls, command
calls, grouping, type/header parsers, scanner, node schema, and projection
selectors unchanged. Preserve already-admitted multiline method-header forms;
this slice makes no method-header changes. The implementation is a bounded
delimiter-loop change inside the existing `ExpressionParser#parse_arguments`
path, with the private `skip_argument_layout` helper; shorthand detection and
its binding/context policy remain at the existing call sites.

## Falsifier-first specs

`spec/frontend/multiline_call_argument_spec.cr` and the related parser-slice
controls cover LF and CRLF after `(`, after a comma, and before `)`, including
comments at each admitted boundary. They check ordered arguments and exact
source text/spans, the closing delimiter in the call span, nested calls, and a
following body statement remaining a sibling.

Required rejected/preservation cases:

- newline then comma after an argument, with and without an intervening
  comment;
- source-authenticated cloned-tree controls for an inter-argument comma moved
  after a newline and for a trailing comma with a newline on either side,
  rejecting each equal-length forgery only after an identical-source clone
  passes;
- empty argument after comma, missing `)`, and existing trailing-comma policy;
- shorthand layout before an intact marker and before `)`, plus immediate
  `&.` byte adjacency and sole-argument controls;
- multiline grouping and command-call continuation;
- a positive guard for an already-admitted multiline method-header form;
- `ParserRun#parse_direct_call` newline refusal and its current same-line
  trailing-comma behavior;
- top-level path-receiver-call behavior if its existing focused spec overlaps.

For rejected syntax, assert the observed status, issue code, offending span,
and absence of a tree/root. For accepted syntax, assert ordered Call children
and revision-owned spans, not just Complete status.

## Verification status

1. The falsifier-first focused spec and argument-list boundary change are
   complete. The parser does not consume a post-argument newline until it has
   selected the close-only branch.
2. Focused run 10 passed the five-spec roster with the pinned compiler:

   ```sh
   .cache/oracle/crystal-73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/source/.build/crystal spec \
     spec/frontend/multiline_call_argument_spec.cr \
     spec/frontend/nominal_if_assignment_spec.cr \
     spec/frontend/parser_slice_spec.cr \
     spec/frontend/receiver_shorthand_block_spec.cr \
     spec/frontend/top_level_path_receiver_call_spec.cr
   ```

3. The reviewed projection path composes the existing
   `source-root-require-prefix-v1` selector with `call-block-full-ast-v1` and
   `generic-types-v2`; no partial-prefix comparison is used. The bounded
   capture recorded `nominal_index.cr` as Complete and the independent full-tree
   comparison matched all 66 ordered Pin nodes. Capture record SHA-256
   `0cf6103cde5e96c70ed759e00fa5318957c9eff58f88182b86e5a4b3c2c196be`;
   independent comparison receipt SHA-256
   `5c21e73b994c2d2e5f89f62207ef0995aac3d0ed9cefe78b52e3c11ea344f6d5`.
4. Format run 11 passed the exact ten-path roster (record SHA-256
   `2ba827e8b0d725c7a539ddf61e16e148d62a7806729ba0caa5be9909f355af6e`).
   Dynamically enumerated full run 05 passed 1,075/0/0/0 across 61 specs
   (record SHA-256
   `f67c6ba11a96383f358ce861c663ab28c4c621eda0dbfac9b38a1b9b6649f1ab`).
   The refreshed source census is status-only (terminal SHA-256
   `f98812c2b703bae125d52e6cb71f3258df66458f34f7133882dd965717ba5f67`):
   8 Complete, 75 Unsupported, and 2 Rejected of 85 Pin-accepted production
   files. It records the `->` multiline-argument barrier and existing
   `scalar_call_target` `is_a` barrier; it is not whole-language parity.

## Strongest risks and rollback

The main parser risk is accidentally allowing comma after a consumed newline,
which changes Pin's argument-list grammar. The main scope risk is sharing the
layout helper with ParserRun or grouping and silently widening their behavior.
The adversary gate is the paired newline-before-comma rejection plus direct
ParserRun preservation test.

Rollback is limited to `expression_parser.cr`,
`syntax_node_expression_validator.cr`, and the focused spec. Revert those
paths together if full-tree parity or any preservation guard fails. This slice
does not claim semantic evaluation, runtime execution, or self-hosting.
