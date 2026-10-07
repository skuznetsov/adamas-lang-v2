# Multiline Parenthesized Call Arguments SDD

**Status: VERIFIED within the bounded syntax slice.** The existing
`ExpressionParser#parse_arguments` path admits the measured multiline layout;
`ParserRun#parse_direct_call` remains unchanged. Focused run 10 passed
132/0/0/0 (97 stable inputs, including all 85 production files), format run 11
passed the exact ten-path roster, and full run 05 passed 1,075/0/0/0 across 61
dynamically selected specs (2,229 stable inputs). The unchanged
`nominal_index.cr` parses as `Complete`; its full ordered 66-node Pin AST
matches exactly, with 81 candidate references. The current source census is
status-only: 8/85 candidate files are Complete, 75 Unsupported, and 2 Rejected.
It records `ExpressionParser` rejected at `->` `[1228,1229)` in a multiline
argument and the existing `scalar_call_target` rejection at `is_a`; this slice
does not close those later frontiers or establish general Crystal compatibility.

## Problem and value signal

Before this increment, `ExpressionParser#parse_arguments` rejected newline
trivia after `(`, after a comma, and after an argument. The unchanged
`src/adamas_v2/semantic/nominal_index.cr` remains the end-to-end witness: it is
1,091 bytes (SHA-256
`1d270964860d45772a268a222b824770156f5bdc998ba59256b336e8ea94aea4`), and its
pinned full AST has 66 nodes. The focused pass is a parser signal; the primary
whole-file signal is `Complete` plus exact full-tree Pin parity. The current
capture and comparison are recorded at
`.cache/oracle/verification/multiline-call/source-span-full-file-candidate/runs/source-span-full-file-root-20261006-03/`:
capture record SHA-256
`0cf6103cde5e96c70ed759e00fa5318957c9eff58f88182b86e5a4b3c2c196be`, wire
SHA-256 `85efe9523d4a218b44d53565dacc7237c4d495f9c2af6763b84c0fcfa00e12ce`,
and independent comparison receipt SHA-256
`5c21e73b994c2d2e5f89f62207ef0995aac3d0ed9cefe78b52e3c11ea344f6d5`.

## Scope and contract

Only explicit parenthesized calls routed through `ExpressionParser#parse_arguments`
may gain this layout behavior. The expression parser is used by `ParserRun`,
`NominalMemberParser`, `ConstantMemberParser`, and `PropertyMemberParser`; this
slice applies at that existing call-argument seam without changing their
outer statement, member, or context policies. It does not apply to
`ParserRun#parse_direct_call` (`parser.cr:715-765`), top-level path-receiver
calls, command calls, grouping, method/function headers, or any other parser.
Header parsing remains out of scope, including already-admitted multiline
method-header forms; this slice must preserve those forms unchanged.

Within that seam, preserve the existing argument parser and ordered child
representation. Admit LF and CRLF layout at these boundaries:

- after `(` and before the first argument;
- after a comma and before the next argument;
- after the final argument and before `)`, provided the next token after
  layout is the closing `)`.

Horizontal space and line comments may accompany those line breaks. Each
argument is still parsed by the current expression callback, in source order;
the `CallForm`, name span, call span, child order, and each child span keep
their current meanings. Nested calls use the same rule recursively. The
closing delimiter remains part of the call span, and tokens after it remain
available to the enclosing statement parser.

The post-argument rule is deliberately asymmetric. A comma is recognized only
before consuming newline trivia. Once a newline follows an argument, the
layout branch must require `)`; it must not skip the newline and then accept a
comma. Thus `f(1\n, 2)` and `f(1 # comment\n, 2)` remain rejected. The pinned
Crystal parser implements this distinction in `syntax/parser.cr:4806-4813`:
it checks for comma after `skip_space`, and otherwise skips newlines and
requires the closing parenthesis.

## Preserved and rejected behavior

Preserve empty `f()`, same-line arguments, argument expression grammar, and the
same-line trailing-comma policy. Preserve existing error/status distinctions
outside the newly admitted layout corridors. Newly traversed malformed lists
must diagnose the actual offending comma, next expression, or enclosing
terminator rather than retaining a stale opener/EOF diagnostic from the old
newline barrier. The current ExpressionParser rejects a trailing comma; this
slice does not change that rule even if another Pin call form accepts it.

Receiver shorthand `&.method` remains subject to its exact `&.` byte adjacency
and sole-argument checks: the authored `&` byte must be immediately followed by
the `.` byte. Pin accepts layout between `(` and the intact marker and between
the shorthand expression and `)`, so those positions follow the same
explicit-call layout rule. Newline trivia must not make a separated `& .` or
`&\n.` marker eligible, and the shorthand cannot be followed by another
argument. Do not enable named arguments, splats, block arguments,
multiline grouping, newline-separated expressions/operators, or command-call
continuation. Do not change method-header grammar or relax direct-call or
top-level-path-call behavior as a side effect.

## Representation and validation

No syntax node, wire schema, or semantic meaning changes. The candidate keeps
one `Call` whose children remain the existing ordered argument refs (plus the
receiver ref for receiver calls), with byte spans bound to the same
`SourceRevision`. `SyntaxNodeExpressionValidator` continues to authenticate
the source layout, commas, closing delimiter, and child spans. Its source
ownership guards cover an inter-argument comma moved after a newline and a
trailing comma with a newline before or after the comma: each uses an
identical-source cloned-tree control before rejecting the equal-length forged
source. The narrow layout predicate admits the measured line-break corridors;
it rejects a newline-before-comma and preserves the call's closing span.

The scanner already emits LF and CRLF as newline trivia and comments as
comment trivia (`lex_scan_engine.cr:35-55,164-169`). Keep this change in the
argument-list consumer; do not change lexer tokenization, cursor decisions, or
global trivia skipping.

## Evidence and strongest falsifier

Pinned Crystal parser source is the authority for layout semantics. Its
`syntax/parser.cr:4782-4813` skips newlines after `(` and commas, but after an
argument checks comma before skipping newline; after newline it requires `)`.
Parser specs include `foo(\n1)` and `foo(\n1\n)` at
`spec/compiler/parser/parser_spec.cr:657,1789`.

The strongest falsifier was a complete-source comparison on unchanged
`nominal_index.cr`: `Complete` alone was insufficient; the whole candidate AST
had to equal the full Pin tree. That comparison now passes for all 66 ordered
nodes. The earlier comparator gap for top-level `Require` ownership is
historical; the reviewed source-span route now composes
`source-root-require-prefix-v1` with `call-block-full-ast-v1` definitions and
`generic-types-v2` AST, without partial-prefix comparison.

## Open boundary

This slice changes explicit argument-list layout only at the ExpressionParser
seam. `nominal_index.cr` is a measured syntax and exact-AST witness, not a claim
that other files have matching Pin trees. The census is status-only and shows
substantial remaining parser gaps. Parsing and AST parity do not establish
semantic lowering, runtime execution, or self-hosting. Refresh the bounded
focused/full/format gates and source census when the parser, validator, pinned
compiler, or source-closure inputs change; missing ignored captures require a
fresh run rather than reconstruction from hashes.
