# Return in ordinary method While bodies

Status: **VERIFIED within the declared parser, source-authenticated projection,
owner-boundary, and regression scope** at the recorded precommit working-tree
bytes based on HEAD `32e077477f146c92d08c2950bb4b6979ffa2198c`. The feature is
not a native Return-lowering or bootstrap result. The ordinary IndexRead mode
is a sealed projection composition inside Return-owning While frames; it does
not establish index semantics or execution.

## Admitted Return route

Admit `return` only as a statement owned by an ordinary nominal `MethodDef`.
The route may pass through its sole `MethodBody` child, an `Expressions`
sequence, an `If`/`Unless` body or authenticated explicit `else`, a sealed
If/`elsif` member, and While body child 1. Preserve exact Return, While, and
MethodBody source spans and method ownership. Return-bearing sibling gaps
must contain a complete statement break and consist only of the measured
horizontal spaces/tabs, LF/CRLF, semicolon, or complete line-comment trivia.
The ordinary method body retains its existing shape rule. Parser preflight
refuses an unowned Return before publishing a tree, and the syntax validator
enforces the same route for constructed trees. Before route grants are
consumed, the While source validator/projector authenticates the opener,
closing `end`, condition, body, and full span. Route topology alone grants no
source validity. The plan is frozen and bound to exact source bytes plus exact
candidate-root identity, content, and lifetime.

Return remains statement-only. The route refuses Return in While conditions,
assignment/OpAssign RHSs, call arguments, callback Block bodies, ProcLiteral,
FunctionDef, index positions, and unlisted edges. The source-authenticated
lexical witness is the method extraction
`CharacterLiteralSourceShape.malformed_finish_byte` from
`src/adamas_v2/frontend/lex_scan_candidate.cr`, range `[3222, 3667)`, SHA-256
`ab4ea56077b6f98652187e4cae483d578d77988bd8b94c9f7a314a8ef6fa5a66e`.

## Ordinary IndexRead composition

The explicit mode `return-while-method-index-read-v1` is threaded through the
existing `return_while_mode` selector. It preserves the prior Return/While
mode and isolated profile tuples. In the composition profile,
`index_read_schema` and `elsif_chain_schema` remain unset. The standalone
`index-read-v1` and IfChain profiles remain isolated.

The frozen Return/While plan grants exact ordinary `IndexRead` nodes only along
an allowlisted expression/statement child route inside a source-authenticated
Return-owning While frame. The grant is not based on a span, caller-supplied
reference, receiver spelling, read count, or presence of `elsif`. Existing
IndexRead source, bracket, shape, child-order, and recursive projection checks
still run. The old Return/While mode refuses these reads. Composition does not
admit `IndexReadSafe`, callback/Proc/function-owned reads, unknown wrapper
edges, or owner/type/metadata edges.

## Observed verification

The fresh Gate20 run completed all 12 configured steps with natural exit 0,
including the format check, 112 focused examples, the source-authenticated
full-root Pin comparison, and the full Crystal spec roster. Seven positive
fixtures matched complete Pin roots; one separate root-refusal control held.
The projection covered 247 nodes, 9 Return nodes, and 10 ordinary IndexReads.
The audited checker controls included 18 owner/geometry cases, 2 selector
controls, 10 lifetime controls, and forged-end, MethodBody, and legacy-mode
refusals. The full suite reported 1,852 examples with zero failures, errors,
or pending examples. Root independently authenticated all 12 receipts and 24
raw streams, all 24 Return artifacts, and the identical before/after source
snapshots; its Adversary verdict was ROBUST within the declared scope.

The run used dirty working-tree source bytes based on the HEAD above. Its
source snapshot had 1,569 entries under `bin`, `src`, `spec`, and `tools`,
including 1,448 source files; all were byte-stable before and after. The
configured 151-spec roster was unchanged. This is not a clean-HEAD run or a
whole-source language-coverage measurement.

Gate20 records are indexed at
`.cache/task-support/return-while-postchange-gate-20261014-20/`:

- execution result: `execution-01/result.json`, SHA-256
  `7e19e90e32a1bfdd3c485dcac9e90eb345ae55590533cef1301b6fcdb89d6b7c`;
- outer result: `outer-run-20/result.json`, SHA-256
  `4827e02f5fdac7ee742d15b625400c3998c90f7b070459c2c5b5fecf2eec524a`;
- full-suite receipt: `execution-01/steps/full-crystal-specs/step-result.json`,
  SHA-256 `ccacd536523277f0fc5dccfed545c70a6e410f0847b9328a9682f36e5d7b8818`;
- source snapshot content SHA-256
  `ff12ddc07a337a05d83723c9c9da580ac18d6ec4bb9145a8458c577e0da12f86`;
- spec roster SHA-256
  `a9f65141ed9ecc02347f634a4e7dbd4896ed4da70c602feb160f9fb67a880d02`.

## Failure lineage and remaining boundary

Gate17's historical step-3 failure was the synthetic nested-owner checker
wrapper missing canonical `path_is_absolute`, `is_struct`, and `is_abstract`
fields. The checker repair added those fields; the prior direct/nested/elsif
Pin comparisons and legacy refusal had already passed. Gate17 receipts and raw
streams were later removed externally and are not freshly re-audited evidence.

Gate19's full suite reported 1,852 examples and one stale expectation in
`class_variable_call_block_spec.cr`: an ordinary method-body `return 1` was
still expected to be Unsupported. That expectation masked the nested ordinary
method case. The sole spec correction now expects Complete and checks the
Return AST/source span for direct and nested ordinary method cases. Callback,
condition, RHS, ProcLiteral, and FunctionDef refusal controls were unchanged.
Gate20 then passed the corrected full suite.

Native Return lowering/execution, general IndexRead semantics, arbitrary raw
root provenance, altered-source Pin parity, general Crystal grammar, full
Crystal compatibility, and `S0 → S1 → S2 → S3` bootstrap remain outside this
verified frontier. Changes to the parser, source owner, projector, normalizer,
checker, fixtures, or schema invalidate the corresponding evidence and require
fresh focused and integrated checks.
