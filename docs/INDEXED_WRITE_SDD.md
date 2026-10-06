# Indexed-write syntax slice

**Status: VERIFIED at the bounded syntax, source-owner, full-AST projection,
preservation, native-refusal, and Crystal suite scopes below.** The result is
bound to the dirty source/spec/tool snapshot at HEAD
`28b673510a6d6928a4ba7918741f5af8244b8a06`; it does not establish an S1
build or any `S0 → S1 → S2 → S3` transition.

## Admitted behavior

The parser represents `receiver[index] = value` as a `Call` with
`CallForm::IndexWrite`, name `[]=`, and ordered children `[receiver, index,
value]`. It admits exactly one nonempty index, a non-safe receiver access, and
one plain `=`. The assignment must be the complete statement in either a
receiver-free direct method in the final nominal body of a ClassDef/ModuleDef,
or the direct body of one receiver-form CallWithBlock that is itself a direct
statement of that method. The parser and completed-tree validator independently
check source layout and the owner/slot chain.

All other placements stay outside this slice: safe or compound writes, empty
or multiple indices, expression descendants such as arguments, operands,
conditions and assignment RHS values, control bodies, top-level/function
bodies, self-receiver methods, visibility-wrapped methods, unrelated blocks,
and deeper CallWithBlock chains. They remain tree-free Unsupported. Existing
`[]` and `[]?` reads retain their legacy AST and wire behavior. Native lowering
remains fail-closed; the syntax result adds no index lookup, assignment
semantics, bounds behavior, or runtime write.

## Projection profile

The dedicated checker admits one exact combined selector tuple:

- fixture/profile: `source-span`;
- Def schema: `call-block-full-ast-v1`;
- normalized AST schema: `generic-types-v2`;
- candidate Block wire and Block-parameter capability: `call-block-params-v1`;
- indexed-write capability: `index-write-v1`;
- no other owner selector, including `index_read_schema`.

Projection authenticates the complete raw AST owner route and exact source
spans. It compares all fields, child order, and locations for the direct method
and one-call-block forms, rejects incompatible selector mixtures and forged
owner/layout data, and preserves the parameterless index-read profile.

## Verified evidence

The full-source run06 capture used Crystal 1.21.1 commit
`73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef` (tree
`730a7bb495489de56f9d9681e2f6fbcf86d64794`, binary SHA-256
`a8dcc320d058107ee84f8504ce42d87d929e2a31ec7f7e41a08992079aaf4fe6`). The Pin
producer-source input closure contained all 1,625 `.cr` files in that source
tree; the candidate AST corpus was three selected sources. Candidate and Pin
complete ASTs matched for the direct method write (14 Pin nodes), authored
block-body write (20), and the complete 1,368-byte
`src/adamas_v2/frontend/raw_byte_range.cr` unit (130). This is one selected
whole-file parity result, not corpus-wide parity. The three rows total 164 Pin
nodes; candidate wires contain 22, 28, and 151 references respectively.

The dedicated checker also passed the synthetic owner/selector/mutation guards.
The separate index-read preservation checker passed 12 exact wires (141 Pin
nodes / 226 candidate references) and seven legacy selector pairs. The focused
pinned Crystal command passed 50 examples across four specs; the exact 17-path
formatter gate exited 0 without edits; and the dynamic 57-spec public roster
passed 1,006 examples. Native tests preserve typed Unsupported with no emitted
artifact or staging output. Function-context negative cases establish grammar
exclusion only; they do not establish the write-grant path, which is supported
by the positive owner-bound AST rows and owner/slot falsifiers above.

Evidence is indexed in
[the indexed-write packet](../.landmark/evidence/indexed-write-syntax.json).
The full-source03 status-only observation is historical: it stopped at `=`
`[986,987)` in RawByteRange and at `next` `[1613,1617)` in the decimal decoder.
Run06 supersedes only the RawByteRange status with a complete full-AST
comparison; decimal `next` remains open.

## Residual boundary and refresh

No type checking, index resolution, assignment result, bounds/error behavior,
native write lowering, runtime execution, complete Crystal/stdlib compatibility,
or bootstrap is established. No S1 stage or receipt exists. Refresh the
relevant capture, projection, and suite gates after any bound parser, syntax,
validator, fixture, projector, checker, runner, compiler, target, or path
resolution input changes. A passing parser gate does not substitute for fresh
full-AST parity when the source or projector changes.
