# Postfix index-read implementation plan

**Status: VERIFIED at the bounded scope recorded in the evidence packet.** The source/parser change is implemented as a scoped syntax capability only; this plan records the executed checks and remaining limits. Rollback is the atomic IndexRead slice, including parser/scanner validation, tests, projection support, and its evidence-linked documentation.

## Contract

Admit a source-authored receiver followed immediately by one nonempty bracket expression, optionally followed immediately by a safe-read question mark. Reuse the existing Call node with separate IndexRead and IndexReadSafe forms, zero-width name span at the opening bracket, and ordered receiver/index children. Delegate the bracket contents to the existing expression parser. Keep brackets private to the parser scanner mode; the eager Legacy lexer and TypeSyntax do not gain bracket tokens.

Preserve tree-free failure for empty reads, writes, multi-index syntax, array literals, type-position brackets, and receiver-to-opener trivia gaps. Preserve parenthesized and command-call behavior, nil predicates/casts, logical operators, and scanner cursor restoration. Native lowering remains fail-closed.

## Executed gates

| Gate | Actual result | Evidence |
| --- | --- | --- |
| Pin observation | 30 rows; 26 Accepted / 4 Rejected; 18 ASTs / 207 nodes; 12 selected eligible reads | .cache/oracle/verification/postfix-index-read-design/preparation/runs/postfix-index-read-pin-20261005-03/record.json, SHA-256 5d61f37a915f365f8b3f6d78f902221dbe6cf78d41f674912affe5ddc5fddd11 |
| Public parser RED | Five intended Complete assertion failures at tree-free UnsupportedSyntax on '['; zero errors | .cache/oracle/verification/postfix-index-read-design/preparation/candidate-red/runs/postfix-index-read-candidate-public-red-20261005-01/record.json, SHA-256 47f335d0e54afb87b7d302dbcd983d4f8ce56aeaecc18eb3b73b66da4436fb87. The run omitted spec/spec_helper.cr from its snapshot; keep its claim limited to behavioral RED. |
| Candidate AST wire capture | 12 selected candidate wires, exit 0; original capture-time snapshot SHA-256 `025571674f0db9d0d29d1f61defea8a899b849454c23ffee48fba37be2b3332b` | .cache/oracle/verification/postfix-index-read-design/preparation/candidate-green-v1/runs/postfix-index-read-candidate-ast-20261005-01/record.json, SHA-256 ee62845c4ce10b802156b39b9c60c0929fbac821d484ad5603126bd87aefdc12. This capture preceded the final Python checker/normalizer/helper revisions; their hashes are bound separately by the final projection check. |
| Selected AST projection | 12 pairs; 141 pin nodes / 226 candidate references; source-authentic mutations and selector guards pass | .cache/oracle/verification/postfix-index-read-design/preparation/candidate-green-v1/runs/postfix-index-read-candidate-ast-20261005-01/projection-check-03-index-fields/record.json, SHA-256 4e367590bbd8d47c3bb43f9f8ceee0d15bb4f5be4ba662232f4cc0a595d43614 |
| Legacy AST preservation | Seven historical pairs (four Generic IVar, three CallWithBlock) pass with omitted selector; the final selected checker also reruns these seven pairs | .cache/oracle/verification/postfix-index-read-design/preparation/projection-design/runs/legacy-preservation-20261005-01/record.json, SHA-256 b56b2243dff8fc060992555f8f3af781b3455acd50359a0c50b2b6da05162afd |
| Focused specs | 109 examples; 0 failures, errors, or pending | .cache/oracle/verification/postfix-index-read-design/preparation/focused-validation/runs/postfix-index-focused-20261005-02/record.json, SHA-256 fdc1249b170375d12104a7871dc1661362e8851ee3b944c0a21816a8172bd64b |
| Full specs | 781 examples; 0 failures, errors, or pending; 2,285 physical inputs stable; 482 live source/spec/tool files matched | .cache/oracle/verification/postfix-index-read-design/preparation/final-validation/runs/postfix-index-full-20261005-02/record.json, SHA-256 fc14727913f096e874958b1142c4bc20d66d9d7bfdb158c07a7aeaa9538f68bb |
| Format | Pinned format check passed on 12 changed/new Crystal files without mutation | .cache/oracle/verification/postfix-index-read-design/preparation/final-validation/runs/postfix-index-format-20261005-01/record.json, SHA-256 f3e11c5d7dbc2db6ba09c95f9ca6323c31c247a7dcdb022a379672eb3e3e7de7 |
| Source closure | `postfix-index-read-source-v1`: 58 sources / 626,276 bytes / 62 local edges / 7 external edges across 5 names; 58 pin-accepted; candidate 6 Complete / 51 Unsupported / 1 Rejected | .cache/oracle/verification/postfix-index-read-design/preparation/source-closure/runs/postfix-index-read-20261005-01/source-closure-result.json, SHA-256 fdb5ae6231ccbed6d2d49b2ee840d5b0f8bd37910093438f11eec8dac7e7928b |

The source-status closure used the stock environment. It differs from the fixed-CC manifested suite and AST-check environments and does not certify a fully resolved linker closure. Checker setup history, the failed focused attempt, and document predecessors are indexed in the evidence packet; these immutable records are not current parser failures. No AST recapture was performed after the projection-tool correction.

## Adversary and remaining work

The bounded adversary review is ROBUST for the measured syntax, selected exact projections, source/layout/selector guards, preservation pairs, focused/full suites, formatter, direct native fail-closed behavior, and current source-status census. It does not establish arbitrary-wire authenticity, whole-source AST parity, native indexing, general runtime semantics, complete Crystal compatibility, or bootstrap.

Current source status reports source_revision.cr and syntax_tree.cr Complete, but full AST parity for either file is open. The first ordered Unsupported is node_ref.cr [596,600), “receiver-qualified method is outside this nominal-member route”. nominal_inventory.cr remains Unsupported [2266,7155). nominal_prefix_resolver.cr is Rejected at [783,789) with “expected a method name after .”; this is a distinct current barrier following safe index reads, not a claim that the old diagnostic remains unchanged.

Refresh the exact `postfix-index-read-source-v1` profile (58 sources at this capture), projection inputs, and tool identities after any source/parser/normalizer/checker/pin change. Keep the 57-source closure and earlier projection failures as immutable historical evidence. No new syntax or native/runtime capability is admitted by this documentation update.

## Rollback

If the bounded contract is abandoned, revert the IndexRead representation, private scanner decision, layout/shape checks, tests, projection updates, and this evidence-linked publication as one coherent slice. Do not roll back independent later work.
