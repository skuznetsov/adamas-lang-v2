# Receiver shorthand block implementation plan

**Status:** **VERIFIED** for the measured syntax and selected-projection gates
listed below; whole-source parity and the bootstrap target remain open.
**Risk:** CAUTION; the grammar, AST ownership graph, and Pin projection all
change. **Rollback:** revert only the feature-owned parser, validator, tools,
spec, fixture, and documentation files; keep the measured Pin/candidate
captures immutable. Do not commit until the complete DoD passes.

## Preconditions and exact contract

The Pin v3 capture and supplementary allocator capture have been measured.
The pre-change candidate is RED on all shorthand rows, so the parser change
is falsifiable. The SDD records the exact capture paths, hashes, AST shapes,
and admitted/guard-only boundary. Implement all 11 measured positives: nine
selected base AST rows and two supplementary allocator AST rows. Do not drop
`as?` or `nil?` to obtain a green slice.

Outer Call form is `ReceiverParenthesizedShorthand` with exactly two
children `[receiver, ShorthandBlock]`; outer ordinary sibling arguments are
not admitted. A ShorthandBlock has exactly one body child and spans from `&`
through the body end. Its body begins with either an ordinary receiver Call,
or the existing dedicated NilPredicate/NilableCast node, over a
metadata-free, zero-width `ImplicitBlockReceiver` point at the dot. Store no
synthetic name or invented Var in the candidate tree. The projector creates
Pin's synthetic Block, Args, and receiver Vars only from source-authenticated
owner/allocation facts. Reject a nested shorthand only when it is inside a
prior shorthand's body; a prior block in a later call's ordinary receiver
subtree is allowed.

Parser admission is confined to direct method-body expression and assignment
entries under unwrapped ordinary `def name` headers. Explicit `def self.name`
bodies and visibility-wrapped declarations such as `private def name` or
`protected def self.name` remain outside parser admission because those
declaration routes use disabled statement slots. Independently assembled
private/protected `def self.name` owner trees exercise final-validator
certificates only; they do not claim parser admission for those header routes.

Parameter defaults parse using `StatementContext::MethodBody`; therefore
context checks alone are insufficient. Suppress the parse-time receiver-slot
authorization at the default entry and independently reject Default or
Signature ancestry in final owner validation. Keep `&proc`, command-call,
do/end, whitespace, and line-break controls unchanged. The three other
special suffixes `is_a?`, `as`, and `responds_to?` remain guard-only. The
supplementary Pin-accepted default-shorthand and nested-body rows remain
candidate Unsupported. The ordinary method-default row without shorthand is
a preservation control and must remain candidate Complete.

## Owned changes

### Parser and source tree — this implementation owner

- `src/adamas_v2/frontend/expression_parser.cr`: route only a qualified
  parenthesized receiver-call argument slot into the shorthand helper. The
  outer Call is appended after argument parsing, so the transient capability
  contains the already-authored receiver, method-name span, and opening-paren
  context, never a fabricated Call NodeRef. Direct/command calls and the
  generic `&` operator path remain unchanged. Calls in ordinary arguments,
  binary operators, postfix controls, and call-block bodies do not inherit the
  permission.
- `src/adamas_v2/frontend/parser.cr`: grant the parse-time capability only
  around a direct MethodBody expression or assignment entry.
- `src/adamas_v2/frontend/parse_session.cr` and
  `src/adamas_v2/frontend/parser_types.cr`: scope capability, suppression, and
  body context; propagate a bounded subtree marker fact so forbidden parent
  constructs are rejected before tree publication.
- `src/adamas_v2/frontend/control_flow_parser.cr`: preserve ordinary postfix
  controls, but reject shorthand in either side of postfix `if`/`unless`.
- `src/adamas_v2/frontend/method_parser.cr`: explicitly suppress shorthand
  permission while parsing each parameter default; method-body entry restores
  the bounded body scope.
- `src/adamas_v2/frontend/shorthand_block_parser.cr` (new): authenticate the
  adjacent marker, consume only `&`, leave `.` for the existing postfix
  dispatch, create the point receiver, parse one suffix-body expression, and
  return one ShorthandBlock. It must not authorize a shorthand inside that
  body.
- `src/adamas_v2/frontend/syntax_node.cr`,
  `syntax_node_shape_validator.cr`, and
  `syntax_node_expression_validator.cr`: add the two exact node kinds and
  outer CallForm, and validate metadata, child counts, and source spans
  without changing ordinary Call/Var rules.
- `src/adamas_v2/frontend/shorthand_block_ownership_validator.cr` (new) and
  `syntax_tree_validator.cr`: after parent indices and unique-parent checks,
  independently certify the Call owner, final-only block child, exact `&.`
  bytes, typed placeholder leaf, receiver/suffix relation, allowed ancestry,
  and no default/signature or nested-body ownership. A normal source-looking
  Var over the marker is invalid.
- `src/adamas_v2.cr`: wire new parser/validator requires in declaration-safe
  order. Include this entrypoint and all newly required files in source
  closure and format inventories.
- `docs/RECEIVER_SHORTHAND_BLOCK_SDD.md` and this plan record the measured
  contract before implementation changes.

### Projection and binding plan — tools worker

- `tools/candidate/source_span_pin_normalizer.py`: add narrowly gated
  `receiver-shorthand-block-projection-v1` dispatch only; historical/default
  behavior and IVar naming stay unchanged.
- `tools/candidate/source_span_shorthand_block_projection.py` (new): project
  only the validated two-child owner shape to Pin Block/Call fields. Preserve
  null locations for generated Vars and suffix-owned locations for body
  Calls, NilableCast, and NilPredicate.
- `tools/candidate/source_span_shorthand_binding_plan.py` (new): collect
  supported, source-authenticated allocation events per parser input, sort by
  source byte anchors, then share assigned names with typed IVar argument,
  shorthand Block, generated assignment, and body receiver projection. Do
  not use AST preorder or arena ref order. `@values` is non-consuming;
  invalid `@select` is consuming. Events across ordinary parameter defaults
  and later methods/owners must match both measured supplementary ASTs.

### Regression evidence — checks worker

- Add focused frontend parser/ownership specs and fixture/checker for the 11
  selected Pin positives and measured status/guard rows.
- Add owner mutations: forged Var at `&`, wrong/duplicate owner, wrong call
  form, missing or altered marker, outer sibling argument, forbidden default
  or signature ancestry, nested shorthand in a body, and swapped event
  assignment. Keep the two source-order chained blocks valid.
- In `spec/native/source_span_guard_spec.cr`, lower one new typed node
  directly inside its authentic full syntax tree with
  `ScalarLowerer.new(revision).lower_roots(tree, [node.ref], node.span)`, then
  verify full-unit native compilation fails closed without native or staging
  artifacts.

## Verification outcome

All declared gates passed on the measured precommit worktree. The Pin v3
corpus contained 18 rows (16 Accepted / 2 Rejected; 15 selected trees / 204
nodes), and the allocator supplement contained five accepted trees / 102
nodes. The immutable 23-row candidate capture reported 13 Complete ASTs and
10 Unsupported rows. The public projection checker matched all 11 eligible
Pin ASTs exactly (205 Pin nodes), preserved two Complete controls, and passed
the source, owner, marker, placeholder, allocator, and selector falsifiers.
Its record is
`.cache/oracle/verification/visibility-receiver-class-variable-design/preparation/next-frontier/receiver-shorthand-block/candidate-capture-v2/checker-runs/receiver-shorthand-projection-check-20261005-02/record.json`
(SHA-256 `3984e5e01eaee8d9f1103657be4bca2024ee9e84aff254c63c5c1bbf5bcc4f16`),
and the candidate result SHA-256 is
`831a4a528a2f39969bcff5428723c38eacab59c9342dbdfc10f386ccdb91b76d`.

Pinned Crystal 1.21.1 checks passed: focused frontend/owner specs (33
examples), native fail-closed span guard (36 examples), exact formatting of
16 changed Crystal files, and Adamas v2's explicit 48-file public-spec roster
(865 examples, zero failures/errors/pending). This is not Crystal upstream's
complete spec suite. The fresh `receiver-shorthand-source-v1` closure used
manifest-v2 (61 sources / 658,545 bytes; physical SHA-256
`e0011912581d94e84f12599a8ea3651dd3efd3d732d792b887b3d621feb67549`). Pin
accepted all 61; candidate status was 7 Complete / 54 Unsupported / 0
Rejected. Its result SHA-256 is
`17d647d8a772191abbc32a78308081029399ccefc053c064a3e2e336413d9f33` and
capture-record SHA-256 is
`d192c5b85e54767eeca4747c8baa7c06a12b08991774e3d4e31303dbfd760fe8`.
The resolver witness now stops at `nominal_prefix_resolver.cr` at `[914,921)`,
`private`, with UnsupportedSyntax and no AST. The 54 Unsupported source members
remain separate open work. Whole-source AST parity remains open.

The qualification binds the precommit worktree at HEAD
`0ad8e2cbfbc8cfc4a7e8b076c5325476f0415060`; committing changes the HEAD and
worktree identity used by the source-manifest checker. Rebuild the current
source closure and rerun affected checker gates before reusing the
qualification after commit. Preserve captured inputs and records as
historical evidence.

## Highest risk and rollback

The highest risk was reconstructing Pin's per-input `temp_arg_name` order
across IVar parameter rewrites, method defaults, method/owner boundaries, and
nested body Calls. The two supplementary allocator trees passed exact
candidate/Pin comparison using validated source-order event anchors; AST
preorder is not the allocation order. Keep the event-plan falsifiers in the
checker if that mapping changes.

Other primary risks are leaking receiver-slot authorization into defaults or
ordinary calls, confusing valid chained blocks with forbidden body nesting,
converting a synthetic receiver into an authored Var, or accepting a forged
ordinary Call in place of a dedicated suffix node. If any falsifier or
projection row fails, stop and narrow the new helper/validator; do not weaken
generic shape checks or the five protected suffix policies. Roll back only
this feature's owned files and retain all captured evidence. The implementation
worker will not stage or commit; after the full DoD passes, root will stage the
reviewed feature paths and create the atomic local commit. No push is authorized.
