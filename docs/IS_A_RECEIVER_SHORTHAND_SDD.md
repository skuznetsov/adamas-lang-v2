# IsA in receiver shorthand

Status: VERIFIED within the measured parser shape, source/ownership, regression, and formatting scope. Focus-07 passed 80 examples and Full-01 passed 3,889 examples, both with zero failures/errors/pending; Format-04 checked seven Crystal paths.

## Admitted form

Within an already admitted receiver shorthand call, admit a dedicated `IsAPredicate` as the direct shorthand body for source such as `items.select(&.is_a?(Item))`. Its receiver must be the exact zero-width `ImplicitBlockReceiver` at the adjacent `&.` marker; its second child remains the existing recursively validated type tree. IsA inside a nested shorthand argument and postfix suffixes after the predicate remain unsupported. Existing Pin AST evidence for this form is recorded in `docs/IS_A_PREDICATE_IMPLEMENTATION_PLAN.md` and `spec/frontend/fixtures/parser_source_span_full_file/is_a_receiver_shorthand_diagnostic.cr`.

## Source and ownership rules

The IsA source index must authenticate the marker's adjacent ampersand and dot bytes in a separate shorthand-marker set; ordinary receiver starts keep their existing meaning. The shared IsA shape validator keeps its receiver/type source corridor and recursive type validation. The existing shorthand ownership validator follows the dedicated `IsAPredicate` receiver edge and proves that the unique placeholder is the block's own final receiver-spine leaf. The existing shorthand call owner, `&.` marker, and ordinary expression checks remain authoritative; this adds no host-specific owner grant.

Malformed or unshaped IsA targets remain tree-free refusals. Other suffixes after IsA, nested shorthand, non-receiver IsA forms, and source/owner forgery stay outside this change. No type semantics, native lowering, bootstrap closure, or general source-parity claim is included.

## Falsifiers and DoD

Positive: parse the measured shorthand and assert `ShorthandBlock -> IsAPredicate -> ImplicitBlockReceiver`, with the existing type child and exact spans. Negative: authenticate only an adjacent `&.` marker (including detached-marker rejection), retain malformed-type refusal, and keep chained receiver suffixes tree-free.

DoD: run the four focused Crystal specs and the unfiltered suite through the pinned Crystal 1.21.1 harness, then format the seven changed Crystal paths. Focus-07 passed 80 examples; Full-01 passed 3,889 examples; both had zero failures, errors, or pending; Format-04 passed. Root review is ROBUST within the measured parser shape, source-authentication, and owner-boundary checks. Receipts: [focus](</Volumes/Nata's Data/MLData/adamas-v2/is-a-shorthand-private-trial-20261024-01/runs/focus-07/receipt.json>), [format](</Volumes/Nata's Data/MLData/adamas-v2/is-a-shorthand-private-trial-20261024-01/runs/format-04/receipt.json>), [full](</Volumes/Nata's Data/MLData/adamas-v2/is-a-shorthand-full-validation-20261024-01/runs/full-01/receipt.json>). No source-closure, native-lowering, type-semantics, or S1/bootstrap claim is included.
