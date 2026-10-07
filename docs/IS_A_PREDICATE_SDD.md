# `is_a?` predicate syntax frontier

**Status: observer measurement VERIFIED; candidate syntax PROPOSED.**
The exact two-case Pin observer change and its preservation/matrix captures
were independently reviewed. No candidate `is_a?` capability is admitted by
this document. The current objective remains complete Crystal compatibility
and bootstrap; this evidence closes only the bounded Pin-observation step.

## Measured boundary

The latest authenticated fixed-35 candidate status run is
`.cache/oracle/verification/visibility-multiline-signature/candidate-baseline-preparation/runs/candidate-status-20261007-10/terminal.json`
(SHA-256 `fea24db2410fa399a3a4f6758808dd15e848becf00876b5cb396ed32e9dc5e73`).
It recorded 28 Complete, 6 Unsupported, and 1 Rejected rows; the five whole
production-source rows were tree-free. This is status evidence, not AST
parity. The first barrier in `src/adamas_v2/semantic/nominal_inventory.cr`
(11,450 bytes, SHA-256
`cdca5eb4dda43f28dc710cdd30958bfe7a22c1e2e904f0348a4a16e22fd6b498`) moved
to `UnexpectedToken` at bytes `[4121, 4126)`, line 133:

```crystal
outcome.is_a?(NominalInventoryCollected) ? outcome.inventory : nil
```

The pinned parser identifies `is_a?` as a dedicated receiver pseudo-method.
In Crystal 1.21.1, `Parser#parse_atomic` dispatches `Keyword::IS_A_QUESTION`
to `parse_is_a` before ordinary receiver methods
(`.cache/oracle/crystal-73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/source/src/compiler/crystal/syntax/parser.cr`,
around lines 698–709). `parse_is_a` accepts a parenthesized type through
`parse_bare_proc_type` or an unparenthesized type through `parse_union_type`
(around lines 889–904). The pinned lexer tokenizes `is_a?` as
`:is_a_question` (`.../source/src/compiler/crystal/syntax/lexer.cr`, around
lines 716–719).

The pinned source defines `Crystal::IsA` with `obj`, `const`, and
`nil_check`; its children are visited in `obj`, then `const` order.
`parse_is_a` constructs ordinary `is_a?` with `nil_check: false` (`.../source/src/compiler/crystal/syntax/ast.cr`, lines 1682–1699). The observer adds exactly two serializer cases: `nil_check: node.nil_check?` and ordered `obj`, then `const` children. The envelope, schema, IDs, and other node cases are unchanged. Five no-IsA preservation captures 34–38 matched captures 22–26 byte-for-byte; the seven full-ClassDef matrices 27–33 captured complete trees with 1–6 IsA nodes each. Exact records and input bindings are indexed by the cache attestation
`.cache/oracle/verification/is-a-predicate/preparation/matrices-20261007-01/matrix-27-33-diagnostic-39-40-20261007-01.json`
(SHA-256 `76f9bf35193098b9167ba5f64ad290f993e0bb31d8ce90fbbb00598c8c6a94f7`),
with the preservation lineage attestation
`.cache/oracle/verification/is-a-predicate/preparation/matrices-20261007-01/preservation-34-38-20261007-01.json`
(SHA-256 `fe67cc1244320f91ec323152bede28683b286c97ad9a30142355fc4509bcde46`).
These are Pin observations, not candidate parity or language-admission
evidence. The curated measurement index, including the exact 14 capture
records, current emitter/fixture hashes, scoped outcomes, and freshness limits,
is [the IsA observer evidence packet](../.landmark/evidence/is-a-observer-measurement.json).

In the candidate, `LexScanCandidate` already recognizes `is_a?` as a keyword.
`ExpressionParser#parse_receiver_postfix` rejects special receiver suffixes
through the generic-method path, and `generic_receiver_method_name?`
explicitly excludes `is_a?` (`src/adamas_v2/frontend/expression_parser.cr`,
around lines 449–454 and 526–529). The receiver-shorthand path also has an
explicit refusal at lines 450–452. These are current guard points, not proof
that any broader Crystal form is admitted.

## Proposed question and boundary

The next question is whether a source-authenticated `IsAPredicate` node can
represent the measured pinned `Crystal::IsA` shape in the receiver-expression
positions already supported by this parser. The complete Pin matrices 27–33
cover the dimensions below; they do not show that the candidate accepts these
forms. Do not remove `is_a?` from the special-keyword guard and treat it as a
generic call: that would emit the wrong pinned AST.

The measured Pin dimensions are:

- Parenthesized type operands: a simple path, qualified path, global path,
  generic path, union, and nullable type.
- Unparenthesized operands: simple and qualified paths, generic path, union,
  and nullable type. Pin's separate `parse_union_type` route means these
  cannot be inferred from the parenthesized results.
- Receiver and expression positions: a simple local receiver, instance
  variable, call result, and method-call result; method body, return value,
  call argument, assignment value, and `if`/`unless` condition where Pin
  accepts them.
- Layout and grouping: whitespace at the dot and before the type delimiter,
  line/comment corridors, parenthesized receiver, and parenthesized predicate.
  Each accepted corridor must come from a measured Pin tree and exact byte
  spans.
- Composition probes, kept independent: following `.nil?` or an ordinary
  method; grouping; binary `&&`; and prefix `!`. The `.nil?` row must assert
  `nil_check: true` exactly. Diagnostic 39 for `.as?` failed closed in the
  emitter on `Crystal::NilableCast` (zero stdout, no fixture); this is an
  observer limitation, not a Pin parser refusal. Diagnostic 40 captured
  receiver shorthand: Pin emits `Call.block` containing `Block(Var, IsA)` and
  `block_arg: false`. This remains a Pin-only observation; preserve the
  candidate shorthand guard.
- Adjacent ternary syntax, for example
  `value.is_a?(Item) ? true : false`, is a separate operator frontier. A
  `Crystal::If(ternary: true)` result is not evidence that the predicate
  parser or candidate ternary parser is complete.

Malformed and source-borrowing probes include a missing type, empty or
unclosed parentheses, a type path clipped before an identifier suffix, and
keyword/type bytes borrowed from a string, comment, macro, or neighboring
expression. Malformed Pin input, valid but unadmitted Crystal syntax, and a
candidate implementation error must remain distinct outcomes.

No type-resolution or truth-value semantics are in scope. The full compiler
still owns Crystal's meaning of `is_a?`; a future syntax node must not claim
that parsing proves runtime type membership. Native lowering must remain
fail-closed with a typed `UnsupportedSyntax` diagnostic at the predicate
span until its own semantic work is authorized.

## Required evidence before admission

The proposed fixture and command matrix is in
[`IS_A_PREDICATE_IMPLEMENTATION_PLAN.md`](IS_A_PREDICATE_IMPLEMENTATION_PLAN.md).
Admission requires:

1. The observer measurement DoD is complete within the recorded bounded
   capture set: preservation labels 34–38 are byte-identical to 22–26, and
   matrices 27–33 have complete ClassDef trees with source/input bindings and
   ordered IsA children. Diagnostic 39 is classified as an emitter limitation
   at `Crystal::NilableCast`; diagnostic 40 records the actual shorthand block
   expansion. The durable batch attestation above is local cache evidence and
   can decay if any bound source, emitter, runner, compiler, or fixture changes.
   Refresh by rerunning the existing bounded capture procedure under fresh
   no-clobber labels.
2. Public-parser RED tests that fail because `is_a?` is rejected after `.`,
   while ordinary receiver calls and existing `.nil?`, `.as?`,
   `.responds_to?`, and shorthand guards remain discriminating controls.
3. A dedicated source validator for exact receiver, type child, span, token
   corridor, and metadata; malformed or borrowed source must publish no tree.
4. A native refusal test proving parsing does not imply lowering. Full public
   and formatter gates must bind the actual changed source/spec roster.
5. Exact complete-AST comparisons for all admitted Pin fixtures, followed by
   a fresh fixed-35 status run. The latter may show the next barrier; it is
   not an AST-parity or bootstrap claim.

The candidate-syntax proposal remains open until candidate RED tests, narrow
implementation, full-AST parity, focused/full gates, and adversarial review
are completed. The accepted observer design does not admit grammar, owner,
type-position, shorthand, or runtime behavior.
No change is authorized here to Case handling, generic type permissions,
receiver-shorthand ownership, or ternary parsing.
