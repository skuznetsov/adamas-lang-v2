# SyntaxTree validator extraction implementation plan

**Status: VERIFIED at the bounded preservation scope.** Root's fresh bounded
production DoD passed for the exact 11-path source/spec patch. The curated
[evidence packet](../.landmark/evidence/syntax-tree-validator.json) records the
source closure, commands, outcomes, and limits.

## Scope and ownership

Base: SourceSpan commit `d681aa9a99f0e43ec5925009ba2eb791e861cd17`.

The code/spec patch contains exactly 11 paths:

1. Modify [`src/adamas_v2/frontend/syntax_node.cr`](../src/adamas_v2/frontend/syntax_node.cr)
   to retain the public immutable node and enums.
2. Add [`src/adamas_v2/frontend/syntax_tree.cr`](../src/adamas_v2/frontend/syntax_tree.cr)
   for public tree storage, copies, construction, and `resolve`.
3. Add [`src/adamas_v2/frontend/syntax_tree_validator.cr`](../src/adamas_v2/frontend/syntax_tree_validator.cr)
   for whole-tree topology and ordered validation.
4. Add [`src/adamas_v2/frontend/syntax_node_shape_input.cr`](../src/adamas_v2/frontend/syntax_node_shape_input.cr)
   for private copied validator inputs and shape facts.
5. Add [`src/adamas_v2/frontend/syntax_node_shape_validator.cr`](../src/adamas_v2/frontend/syntax_node_shape_validator.cr)
   for explicit per-kind family dispatch and shared metadata checks.
6. Add the expression, declaration, and callable shape families:
   [`syntax_node_expression_validator.cr`](../src/adamas_v2/frontend/syntax_node_expression_validator.cr),
   [`syntax_node_declaration_validator.cr`](../src/adamas_v2/frontend/syntax_node_declaration_validator.cr),
   [`syntax_node_callable_validator.cr`](../src/adamas_v2/frontend/syntax_node_callable_validator.cr).
7. Add [`src/adamas_v2/frontend/syntax_source_layout.cr`](../src/adamas_v2/frontend/syntax_source_layout.cr)
   for revision-bound source-layout primitives with no mutable validation state.
8. Update [`src/adamas_v2.cr`](../src/adamas_v2.cr) require ordering and add
   public malformed-tree/defensive-copy coverage in
   [`spec/frontend/parser_slice_spec.cr`](../spec/frontend/parser_slice_spec.cr).

The two documentation paths—[`SYNTAX_TREE_VALIDATOR_SDD.md`](SYNTAX_TREE_VALIDATOR_SDD.md)
and this plan—are publication scope, separate from the 11-path code/spec
patch. No candidate runner wrapper is added to production. Candidate checks
loaded the existing [`tools/candidate/compare_native_slice.py`](../tools/candidate/compare_native_slice.py)
module using a private scratch wrapper.

## Execution and guards

1. Apply the reviewed frozen patch only when the base commit and all owned
   source hashes match; preserve unrelated work.
2. Verify the 11 applied source/spec hashes and confirm all other base inputs
   are unchanged. Keep the require DAG acyclic: node and revision-bound source
   helpers, private shape input, three shape families, dispatcher, topology,
   public tree, then parser types.
3. Run the focused frontend parser spec and the complete repository suite
   through the bounded pinned-S0 runner, then format-check the owned paths.
   Root's production DoD passed: five parser profiles, 165 examples with zero
   failures/errors/pending, format and diff checks all exited zero, and all 85
   candidate plus four pin inputs remained stable.
4. Adversarially inspect owner-before-slot behavior, non-final root, orphan
   reachability, validation error order, and defensive copies. Existing public
   tests and the frozen guard-ablation sensitivity cases cover these risks.

The main failure mode is an error-order or ownership regression introduced by
moving checks. The guard is to validate child owners and bounds before indexing
and to preserve the tree validator's ordered checks. Rollback is reverting the
single extraction commit; the change has no generated output or external state.

## Completion boundary

The verified claim is a behavior-preserving extraction at the recorded input
hashes. It does not admit syntax, establish general parser completeness, or
make an allocation/latency claim. The next grammar work is a separately
specified ClassVar prerequisite toward remeasuring `source_revision.cr`; the
previous whole-file result is only the baseline recorded at the extraction
base commit, not a post-extraction measurement. Do not add grammar or unrelated
work to this change.
