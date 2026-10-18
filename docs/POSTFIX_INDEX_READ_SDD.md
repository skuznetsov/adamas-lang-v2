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

## Exclusive-range endpoint extension

**VERIFIED within measured syntax and owner scope.**

This extension is separate from the verified postfix-read slice above and the
earlier [Var-to-Var exclusive-index contract](EXCLUSIVE_INDEX_RANGE_SDD.md).
It adds measured endpoint forms and one direct tuple-call owner corridor; it
does not add range evaluation.

The pinned Crystal 1.21.1 matrix accepted all eight measured range cases (18
of 20 rows overall, including unrelated block-form rows). In the self-source
witness, `bytes[start_byte + 1...cursor]` is an exclusive `RangeLiteral` with
ordered lower `Call(+)` and upper `Var`; the three-dot delimiter is contiguous.
The tuple contains `String.new(...)` then `cursor`. Pin also accepts a
parenthesized lower endpoint, represented by an `Expressions` wrapper, but that
candidate form remains deferred. The [Pin matrix](</opt/mldata_ssd/adamas-v2/next-frontier-oracles-20261018-01/reports/pin-frontier-matrix.json>)
(SHA-256 `e4f2d4ab871a890d524fe42aa33ff0eb7d2599ec7bb129c44faf2b3e5e305003`)
is upstream syntax evidence, not candidate admission; its fixture spans are
converted from Crystal's inclusive `end_location` to half-open byte offsets.

Candidate endpoint forms are role-specific: the lower endpoint is a bound
`Var` or exactly `Var + integer`; the upper is a bound `Var` or exactly
`Var - integer`. Arithmetic nodes have two ordered children and a
source-matching decimal integer operand. Existing expression parsing supplies
precedence, while the shared endpoint-shape proof limits admission to these
forms. Other operators/calls, assignments, control expressions, chained
arithmetic, and the parenthesized wrapper remain outside this slice. The
delimiter must be exactly three contiguous dots between endpoint spans.

The new owner corridor is a direct method-body `TupleLiteral` statement (or a
direct member of its method-body `Expressions` wrapper). Its direct ordinary
`Call` member has an argument chain containing `IndexRead(Var receiver,
RangeLiteral index)`. Thus the tuple is the statement container, not the index
argument. Direct tuple-to-`IndexRead`, range-index reachability through
non-call tuple members, other tuple owners, and unbound endpoint variables
remain Unsupported; ordinary tuple members retain existing rules. Every
endpoint `Var` leaf follows existing parameter or preceding-local binding
rules. The parser and immutable-tree validator share endpoint-shape proof;
source spans,
child order, delimiter, tuple/call owner, and bindings remain authoritative.

The scoped scanner decision lets `1...cursor` become an integer endpoint plus
the exact delimiter only during this range parse. Legacy token classification
is unchanged and is restored after abort/return. Four-dot and floating-endpoint
controls remain refused. A range-only RED (29 examples, 2 failures) showed that
same-length rebases replacing required statement separators with spaces could
pass immutable validation. The final guard requires LF, CRLF, or semicolon in
the checked signature-to-first-statement and preceding-statement gaps, in
addition to complete-trivia validation; existing CRLF, comment, and semicolon
positive controls remain.

On the joint worktree based on HEAD `8f21ba5` with both feature deltas, the
focused gate passed 192 examples across nine specs, the full suite passed 2,332
examples across 190 specs with zero failures/errors/pending, and formatting
passed for 15 paths. The full receipt is
[here](</opt/mldata_ssd/adamas-v2/next-frontier-oracles-20261018-01/verification-green-06/steps/full-spec/step-result.json>)
(SHA-256 `f2eb318de048f877121c32bf1f42ee0fb552f9f2d1f402b8caa11dc54ff042a3`);
the [full report](</opt/mldata_ssd/adamas-v2/next-frontier-oracles-20261018-01/verification-green-06/reports/full-spec.json>)
has SHA-256 `5a0e11ee850cf470d5835025e6d2ed230c3d3c37da9ddf35fff9ac6705e723e7`.
The [declared-input manifest file](</opt/mldata_ssd/adamas-v2/next-frontier-oracles-20261018-01/verification-green-06/inputs/full-spec.json>)
has SHA-256 `a4a02849288f0ddd5990bc6099eed38e6a150ac6678a5d9adc3cdfc7d5fdd451`;
The full report records the digest
`b72090eb1ced82b8119d25108070acbfb5aec25147a0da6ad9b780e61648501d` for
its 396-row repository-input array. This is not a complete process-read closure. Root review was ROBUST within the
role-specific endpoint spelling, delimiter, owner/binding, actual-separator,
and measured regression scope.

This establishes syntax and source ownership only: no range evaluation,
bounds behavior, array/slice semantics, type resolution, native lowering, or
bootstrap capability. No fresh source-closure probe was part of this gate.
Rollback removes only these endpoint forms, the scoped scanner decision, the
direct tuple-call index corridor, and its owner-gap separator guard while
preserving the earlier Var-to-Var contract and ordinary postfix reads. Refresh
the affected gates when parser, scanner, source-owner checks, declared inputs,
or toolchain change.

## References

- [Implementation plan](POSTFIX_INDEX_READ_IMPLEMENTATION_PLAN.md)
- [Curated evidence](../.landmark/evidence/postfix-index-read-syntax.json)
- [Feature inventory](../FEATURES.md)
- [Current frontier](FRONTIER_SDD.md)
