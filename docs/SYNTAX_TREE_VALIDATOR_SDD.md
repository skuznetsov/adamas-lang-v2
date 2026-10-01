# SyntaxTree validator extraction SDD

**Status: VERIFIED at the bounded preservation scope.** Root's fresh
production DoD passed for the exact 11-path source/spec patch, five parser
profiles, the 165-example repository suite, format, and diff checks. See the
[evidence packet](../.landmark/evidence/syntax-tree-validator.json). This is a
behavior-neutral responsibility split, not a grammar or API expansion.

## Problem and boundary

[`syntax_node.cr`](../src/adamas_v2/frontend/syntax_node.cr) previously combined
the immutable syntax node, public tree storage and resolution, completed-tree
topology checks, per-kind shape validation, and source-layout rules. These
responsibilities have different invariants and change at different rates. The
accepted change moves them behind small, explicit boundaries while preserving
all public behavior.

The production change owns exactly 11 source/spec paths: the two syntax source
files named below, the new validators and source-layout helper, the require
ordering in [`adamas_v2.cr`](../src/adamas_v2.cr), and public regression tests in
[`parser_slice_spec.cr`](../spec/frontend/parser_slice_spec.cr). The two
publication files—this SDD and
[`SYNTAX_TREE_VALIDATOR_IMPLEMENTATION_PLAN.md`](SYNTAX_TREE_VALIDATOR_IMPLEMENTATION_PLAN.md)—are
separate from that 11-path code/spec patch.

No new syntax, public API, parser behavior, diagnostic behavior, native behavior,
or semantic capability is admitted. Existing constructors, validation errors
and their observable order, and accepted fixture expectations remain the
contract.

## Responsibilities and dependencies

[`syntax_node.cr`](../src/adamas_v2/frontend/syntax_node.cr) retains the public
node-kind/call-form/visibility types and immutable `SyntaxNode`. The public
[`SyntaxTree`](../src/adamas_v2/frontend/syntax_tree.cr) owns node-array
lifetime, defensive copies, construction-time validation, and checked `resolve`.

[`SyntaxTreeValidator`](../src/adamas_v2/frontend/syntax_tree_validator.cr)
owns completed-tree invariants: revision/arena/root ownership, ref and slot
checks before indexing, postorder and span constraints, parent counts, root
parent, and reachability. It supplies checked neighborhoods to shape
validation; nominal definitions receive only their validated immediate body
members for the existing owner-span rule.

[`SyntaxNodeShapeInput`](../src/adamas_v2/frontend/syntax_node_shape_input.cr)
is a private leaf that owns copies of its node neighborhoods and returns
array copies. Mutation of a returned array cannot alter the stored input; the
API does not claim to prevent retention of a returned copy. The private shape
coordinator dispatches to three cohesive validators:

- [`syntax_node_expression_validator.cr`](../src/adamas_v2/frontend/syntax_node_expression_validator.cr)
  owns expression and control-node shape rules.
- [`syntax_node_declaration_validator.cr`](../src/adamas_v2/frontend/syntax_node_declaration_validator.cr)
  owns type, path, and nominal-declaration shape rules.
- [`syntax_node_callable_validator.cr`](../src/adamas_v2/frontend/syntax_node_callable_validator.cr)
  owns function/method signature, parameter, and body shape rules.

[`syntax_source_layout.cr`](../src/adamas_v2/frontend/syntax_source_layout.cr)
is bound to an immutable `SourceRevision` and holds no mutable validation
state. It supplies source-backed byte, spelling, trivia, and span primitives;
it is not a whole-tree validator. The require order places the shape-input leaf
and family validators before the dispatcher, then topology and the public tree,
which remains available before `parser_types.cr` constructs it.

## Preserved invariants and risk

The main risk is changing which malformed-tree error appears first. Ref owner
and bounds checks must precede slot access; root-final, source-span, child
ordering, shape, parent-count, and reachability checks must retain their prior
order. Public node/tree arrays remain defensive copies. The nominal-body nested
span check remains in place without giving family validators arbitrary arena
access.

Rollback is one refactor commit containing the exact owned paths. No generated
files, external state, or migration are involved. Do not combine grammar
widening or unrelated parser work with this extraction.

## Verification state

Root's production DoD passed on the frozen 85-candidate-input and four-pin-input
closure. Core, functions, nominal declarations, source-unit syntax, and the
whole-unit SourceSpan projection all passed their preserved profiles; the full
repository suite passed 165 examples with zero failures, errors, or pending
examples. Format and diff checks passed. Root's independent adversary verdict
is **ROBUST** for the stated preservation scope: review covered public wrapper
copy behavior, owner/bounds checks before indexing, ordered topology checks,
the explicit 38-kind dispatch, and source-layout moves; public tests cover
foreign-owner/invalid-slot ordering, root-final, orphan reachability, and
defensive copies. Exact commands, result/log digests, and complete input hash
maps are in the [evidence packet](../.landmark/evidence/syntax-tree-validator.json).

The outer bounded-run orchestrator, loaded runner module, and pinned S0 binary
have separate identities in that packet. Earlier private candidate checks and
pre-leaf guard ablations are development history only; they are not presented
as root verification or final mutation runs. This result does not establish
arbitrary forged-object safety, parser completeness, or performance. Defensive
neighborhood copies add array work; no allocation/latency benchmark was run.
