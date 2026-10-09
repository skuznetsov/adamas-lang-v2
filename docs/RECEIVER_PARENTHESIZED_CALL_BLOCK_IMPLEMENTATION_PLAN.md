# Implementation plan: parenthesized receiver `do` blocks

**Status:** implementation and bounded parser/native/format/dynamic-suite
verification are complete at baseline HEAD
`5021b26932e0ccf51dd43396a4938b202af8b2e9`. A fresh source/candidate/Pin
frontier measurement remains pending; no whole-source parity claim is made.

## Bounded implementation

1. Add `SyntaxNode#receiver_call_block_owner?` after `children` and
   `block_parameters`. It is true exactly for `Call` nodes with
   `Receiver`/`ReceiverParenthesized` form; false for all other forms, nil,
   and non-`Call` nodes.
2. Reuse it only in `SyntaxArena.receiver_call?`,
   `SyntaxTreeValidator.validate_call_block_ownership!`, and
   `SyntaxNodeExpressionValidator.validate_call_with_block_shape!`. Retain the
   childless implicit-call fallback separately. Leave slot admission,
   shorthand-first rejection, `ParseSession.receiver_call?`, direct implicit
   grant mint/claim behavior, `parse_call_block` construction, and native
   lowering unchanged.
3. Keep the public parser spec's empty-argument RED as the smallest positive
   discriminator. The spec also covers nonempty and chained receiver calls,
   wrapper/block structure and spans, block-parameter binding, the four
   source-key frontier regressions, the Case false slot, direct-call and
   shorthand refusals, nested loop grant isolation, and forged tree/source
   guards. Predicate-domain assertions are implementation tests and are
   distinct from public-parser evidence.
4. Extend the native fail-closed case to exercise both the old unparenthesized
   receiver block and the new parenthesized receiver block. Lowering either
   wrapper or its `Block` root must still fail with `UnsupportedSyntax` and no
   tree.
5. Rebind the existing candidate-schema source hashes for each changed source
   file already in the schema's closed source roster, and update only the
   source citations whose covered ranges changed. Do not add source paths,
   fields, enum values, or wire kinds.

## Verification results and remaining measurement

The pinned formatter passed on the four changed frontend `.cr` files and the
new parser and native specs (receipt
`eca50abaff85f6950e37f60e7c373d25540c7b28ddc87b047b11f9c5753cccb6`). The
focused parser selection passed 132 examples; it included the new parser spec
plus existing call-block, ownership, and receiver-shorthand controls. A
private selection adapter changed only the selected mode tuple and registered
its own input path with the existing gate. Parser receipt:
`da9436947dc4da52cb48e7ee6abc0cd78b57e1e2904f3fe87d7f6a6fb5251841`.
The native slice passed 35 examples (receipt
`9008c6c226de8d3e43a4fdd7458dfab7330299a1eb792249d8a0de30bbd81378`). The
dynamic suite passed 1,274 examples across 82 selected specs (receipt
`3b894e65a36a3f56fa260624fc5089ed7ee21508103df776e80fe9ec82e0eb0b`). All
three test runs had zero failures, errors, or pending examples and bound
baseline HEAD `5021b26932e0ccf51dd43396a4938b202af8b2e9`; none timed out or hit
an output cap. The parser and native runs recorded a non-fatal linker warning
about the absent Crystal build library directory. Two earlier full-suite
no-clobber label collisions ended before child launch and are excluded from
these results.

After the feature source/schema change is committed and clean, prepare a fresh
source-manifest/candidate-capture lineage under the approved bounded process
profile. Pair candidate and Pin rows by authenticated source key. Record the
actual parse, projection, normalization, and comparison results and whether
each of the four old `do` frontiers advanced. A later issue is advancement,
not `Complete`; do not force expected statuses or claim AST parity from parser
progress. Until that measurement runs, whole-source behavior remains
unverified.

## Risk, rollback, and stop conditions

The likeliest regression is replacing a broad receiver policy and thereby
admitting direct calls, shorthand calls, false-slot calls, or nested implicit
blocks. Keep the predicate's two-form domain explicit and use it only at the
three call-block checks. If any negative control opens, stop and restore the
last coherent feature diff. Rollback is the single feature change containing
the bounded parser predicate/consumers, schema source bindings, and focused
specs; capture artifacts remain outside the commit.
