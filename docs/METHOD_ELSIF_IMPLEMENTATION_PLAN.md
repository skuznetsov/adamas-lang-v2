# Method-statement If/elsif implementation plan

**Status: bounded implementation DoD complete.** The measured change is VERIFIED only for parser and ownership checks, selected full-AST projection, strict-v4 transport, and native fail-closed refusal. The evidence packet records exact receipts and source bindings.

## Delivered seams

- `control_flow_parser.cr` builds arms iteratively through existing method-statement routes. It preserves direct `If.children[2] -> If` links and direct, `Expressions`, or zero-width `Nop` branch bodies.
- `if_chain_source_index.cr` indexes authored bytes and derives marker/control facts plus authentic matching final ends independently of candidate node metadata.
- `if_chain_ownership_validator.cr`, `case_when_ownership_validator.cr`, and the syntax-tree shape/ownership validators stage provisional source facts, preserve existing owner checks, then seal only validated whole-tree chain members.
- `prefix_not_support.cr` admits source-authentic prefix `!` after bare `elsif`; `adamas_v2.cr` wires the modular helpers. Native `scalar_lowering.cr` rejects any sealed member before condition or branch recursion.
- The Python candidate wire/projection path validates source family and projects only the measured selector profile. Existing legacy nominal-if-else selection remains unchanged for the ordinary lexical lookalike.

## Completed DoD

Execution-05 passed 10/10 integrated checks on a stable 2,842-input snapshot based on HEAD `84a9664c1b494ced4bf8ab9aff25478b758d8b95`.

| Gate | Observed result |
| --- | --- |
| Crystal format check | Passed on 23 changed-Crystal paths. |
| Focused If/elsif Crystal specs | 29 examples, 0 failures, 0 errors, 0 pending. |
| Full Crystal suite | 1,549 examples, 0 failures, 0 errors, 0 pending. |
| Pin AST and strict-v4 check | Five Pin comparisons Equal: four chain cases plus one ordinary zero-chain-fact control; 98 Pin nodes / 126 candidate references. Eight candidate parses were Complete and their trees passed strict-v4 validation. |
| Preservation and refusal checks | All remaining integrated gates passed, including legacy wire profiles, selector refusals, native refusal, and existing feature regressions. |
| Independent review | ROBUST for the declared parser/ownership, projection, strict-wire, and native-refusal scope; all five comparisons and the stable 2,842-input receipt were independently reviewed. |

The exact invocation vectors, output hashes, root review, and implementation input hashes are indexed in [method-elsif evidence](../.landmark/evidence/method-elsif.json). Assignment-in-elsif and Case-in-elsif remain candidate-only controls. Synthetic public envelopes establish caller-bound validation, not verifier-produced corpus provenance.

## Maintenance boundary

The change affects parser acceptance and source-authenticated ownership, so any production, checker, fixture, schema, Pin, or toolchain byte change decays this evidence. Refresh the integrated gates and independent retained-data review before widening claims. The H7ba 128-source snapshot is historical after this feature; a fresh all-source census, capture, and strict replay are pending. No S1 stage or receipt exists.

Keep the feature in one atomic commit once repository ownership and the final combined change are ready. If source authentication, owner sealing, exact full-tree limits, selector behavior, native refusal, or ordinary-If preservation regresses, revert the feature change and rerun the declared gates before restoring a VERIFIED claim. Chain runtime semantics, full Crystal/stdlib compatibility, and bootstrap remain outside this plan.
