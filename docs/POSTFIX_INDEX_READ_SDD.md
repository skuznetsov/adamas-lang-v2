# Postfix index-read syntax SDD

**Status: VERIFIED only within the measured parser, selected AST, guard, preservation, suite, and source-status scope.** This slice adds syntax representation; it does not add index evaluation or native lowering.

## Admitted boundary

The parser admits an ordinary or immediately safe postfix index read with one receiver and one nonempty index expression. The opening bracket must start at the receiver's authored end. The expression inside the brackets is parsed by the existing expression grammar, including its established trivia behavior. The safe form consumes an adjacent question mark after the closing bracket.

Both forms use the existing Call node with distinct IndexRead and IndexReadSafe forms, a zero-width source-owned name span at the opening bracket, and ordered receiver/index children. Source validation checks the receiver/opening-bracket adjacency, delimiters, index span, child order, and optional safe suffix. The private scanner mode spans atom and path/call lookahead through postfix parsing and restores on success or failure. It does not leak into TypeSyntax.

Empty indexing, multiple indices, writes, array literals, type-position brackets, and receiver-to-opening-bracket trivia gaps remain outside this grammar. Those forms are preserved or rejected according to the measured controls; pin acceptance alone does not admit a candidate form. The 12 selected reads establish a structural grammar, not a hardcoded list of source strings.

The public eager Legacy lexer remains unchanged. At the RED-anchor baseline, bracket recognition was not available to the parser and standalone `?` was enabled only in TypeSyntax. The implementation adds bracket and adjacent safe-read recognition only through a private parser scanner mode; no public token stream change is admitted. Nil predicates, nilable casts, ternary tokens, logical operators, parenthesized calls, and command-call lookahead retain their prior behavior.

## Measured and verified results

The pinned Crystal 1.21.1 corpus contains 30 rows and 5,360 source bytes (SHA-256 21b33f805ef7a48e8a049ca44c3cc46b8f22ddcbedd367afc56ddb4dae64849b). It observed 26 Accepted and 4 Rejected rows. Eighteen captured trees contain 207 nodes; 12 eligible nonempty reads were selected for projection. Two complete production sources were accepted status-only. This pin evidence describes the oracle, not candidate admission.

The one-shot pre-implementation public-parser RED tested five pin-accepted reads. All five failed the Complete assertion with tree-free UnsupportedSyntax at the opening bracket; there were zero test errors. Record: .cache/oracle/verification/postfix-index-read-design/preparation/candidate-red/runs/postfix-index-read-candidate-public-red-20261005-01/record.json, SHA-256 47f335d0e54afb87b7d302dbcd983d4f8ce56aeaecc18eb3b73b66da4436fb87. Its input snapshot omitted spec/spec_helper.cr, so this is a bounded behavioral RED, not a hermetic-run claim.

The final selected projection checker matched 12 exact fixture/wire pairs: 141 pin nodes and 226 candidate references. Source-authentic layout mutations and omitted-selector checks passed. Seven historical AST pairs (four Generic IVar and three CallWithBlock) also passed with the legacy selector omitted. The original 12-wire capture is .cache/oracle/verification/postfix-index-read-design/preparation/candidate-green-v1/runs/postfix-index-read-candidate-ast-20261005-01/record.json, SHA-256 ee62845c4ce10b802156b39b9c60c0929fbac821d484ad5603126bd87aefdc12. It binds the capture-time input snapshot; the Python normalizer/helper/checker hashes listed by the final checker below are post-capture successors, not the capture-time Python tool state. The first checker attempt stopped at a Def-schema mismatch and the second at a NumberLiteral field-name mismatch; the final checker reused the original wires without recapture. The immutable setup/failure lineage and pre-publication document hashes are indexed in the evidence packet. Final checker record: .cache/oracle/verification/postfix-index-read-design/preparation/candidate-green-v1/runs/postfix-index-read-candidate-ast-20261005-01/projection-check-03-index-fields/record.json, SHA-256 4e367590bbd8d47c3bb43f9f8ceee0d15bb4f5be4ba662232f4cc0a595d43614.

The focused suite passed 109 examples, and the full suite passed 781 examples with zero failures, errors, or pending tests. The pinned formatter check passed on the exact 12 changed/new Crystal files. The direct native scalar-lowering guard rejects an extracted IndexRead at its exact node span. Whole-unit native compilation also fails closed, though it may reject an enclosing nominal node earlier; that result is not attributed to the index-read span.

## Current source-status frontier

The refreshed `postfix-index-read-source-v1` source-closure profile contains 58 sources, 62 local edges, 7 external edges across 5 names, 626,276 bytes, and a 43,966-byte largest member. All 58 are pin-accepted. Candidate status is 6 Complete, 51 Unsupported, and 1 Rejected. The source-closure result is .cache/oracle/verification/postfix-index-read-design/preparation/source-closure/runs/postfix-index-read-20261005-01/source-closure-result.json, SHA-256 fdb5ae6231ccbed6d2d49b2ee840d5b0f8bd37910093438f11eec8dac7e7928b. The manifest file SHA-256 is 33bdc94d090cb4d988fe0b379081f57f76f51fb380c0d8e1e74add05fa74a77f; its internal identity is 9bb1bff54d7ab0d8357e2b087e03cdf65a91cf8c5b9438602139060c85cc1e2f.

The current closure reports source_revision.cr and syntax_tree.cr Complete, but their whole-source AST parity remains open. The first ordered Unsupported is node_ref.cr at [596,600), UnsupportedSyntax “receiver-qualified method is outside this nominal-member route”. nominal_inventory.cr remains Unsupported at [2266,7155). nominal_prefix_resolver.cr is Rejected at [783,789) with “expected a method name after .”; the same-hash predecessor stopped earlier at an Unsupported expression. These are separate current barriers, not evidence that the broader source closure is complete.

## Consumer boundary and residuals

IndexRead has no native scalar lowering. The direct extracted-node guard proves fail-closed behavior at that node; whole-unit native compilation may stop earlier. No indexing semantics, bounds checks, mutation, arrays, slices, type resolution, runtime support, or bootstrap behavior is established. The evidence does not authenticate arbitrary candidate wires, prove whole-source AST parity, or establish full Crystal/stdlib compatibility.

The source-status closure is a status census, not an AST projection. Its source and tool identities must be refreshed if any captured source, scanner/parser implementation, projection tool, pin, or profile changes. The historical 57-source result remains a predecessor and is not the current denominator.

The closure status run used the stock environment, which differs from the fixed-CC manifested environment used for the suite and AST checks. It is a source-status observation, not proof of a fully resolved linker closure.

## References

- [Implementation plan](POSTFIX_INDEX_READ_IMPLEMENTATION_PLAN.md)
- [Curated evidence](../.landmark/evidence/postfix-index-read-syntax.json)
- [Feature inventory](../FEATURES.md)
- [Current frontier](FRONTIER_SDD.md)
