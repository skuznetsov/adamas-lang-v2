# PointerOf Expression Slice

**Status: VERIFIED for the bounded frontend parser/source-shape slice and the
v13 normalized AST comparison described below.** This evidence does not
establish semantic addressability, runtime behavior, native lowering, full
AST parity, or bootstrap support.

## Trigger and measured Pin surface

The motivating source is `cv.value.wait pointerof(@mu)` at
`sync/mutex.cr:89`. In the v36 source capture, the diagnostic span was
`[2337,2346)`, exactly the nine-byte token `pointerof`; it did not include
`(@mu)`. The generic diagnostic said that same-line method-body syntax was
outside the SourceSpan slice. The measured cause is narrower: command-argument
lookahead did not recognize the `pointerof` keyword and the expression parser
had no PointerOf atom, leaving that token unconsumed. This is not evidence for
a same-line method-body grammar change.

The bounded raw observer used Crystal 1.21.1, revision
`73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef`, compiler SHA-256
`0fbbf5525be2735361d085caddab74fb4bf81d64f76eb99d9d137ff106dcb3b8`.
Pin source anchors are `parser.cr:6057-6075`, `ast.cr:1588-1592`, and
`main_visitor.cr:2658-2709`. The capture records are retained externally:

| Probe | Measured result | Receipt, raw output, and manifest SHA-256 |
| --- | --- | --- |
| [`pointerof-frontier-research-20261023-01`](</opt/mldata_ssd/adamas-v2/pointerof-frontier-research-20261023-01/receipt.json>) | 15 fixtures: 10 ASTs and 5 syntax errors. Accepted examples include assigned and unresolved locals, a method local, instance/class variables, a constant path, binary and numeric operands, and a multiline operand. | Receipt `60e06bbe79a337fcdb2e0882793d7534574542474ec624ebc7b9190fb9c49650`; `pin-ast.stdout.log` `5b1accbe9f07bd9654b86e2f13b74125423b09bf66cabf6f0bac5609495bb0c9`; manifest `a2948fa2f4c92c7996c1f0205c48dbf34fdf186addb6b11cbcb4b81d327ef8d3`. |
| [`pointerof-composition-pin-20261023-01`](</opt/mldata_ssd/adamas-v2/pointerof-composition-pin-20261023-01/receipt.json>) | 11 ASTs: PointerOf as a bare/receiver command argument, parenthesized call argument, assignment RHS, and typed Proc body; a receiver command inside the operand; and an operand call retaining its attached brace block. | Receipt `f4080e8225fb15533801bbc9470e154eb0cb462c66d265daf4e5f98c79523ca1`; `pin-ast.stdout.log` `a2e899be1f508c0543751964a8094638942ddb47888b93958cbc6de157d6ad84`; manifest `f712340cb2ef651a5160ecf3b39ca9260c223723a4fdc8ae07c2df03942e43fe`. |
| [`pointerof-operand-control-pin-20261023-01`](</opt/mldata_ssd/adamas-v2/pointerof-operand-control-pin-20261023-01/receipt.json>) | 5 ASTs: direct `return`, `break`, `next`, `yield` operands, and grouped `self`. | Receipt `71c5873ded22843972d64520d4429202ba51ea94148a36be63bcb45075772f0d`; `pin-ast.stdout.log` `07bc29dc48d9b9d86d328df6c5cf72f011241f68fe5152b3ed85f52c5271da39`; manifest `acdd52154a3fd96c0ab50980c539442c35fc8e53739da51f92283467418d1a48`. |
| [`pointerof-assignment-adversary-20261023-01/attempt-03`](</opt/mldata_ssd/adamas-v2/pointerof-assignment-adversary-20261023-01/attempt-03/receipt.json>) | Pin parses `pointerof(x = 1)` as PointerOf with one Assign operand (17 source bytes). It also distinguishes grouped Assign, OpAssign, and rejected MultiAssign. | Receipt `28159818fddb14c573e2d0e936ffc1a700edce193ccb8c6c79f92194d4e88f45`; source `direct_assignment.cr` `e47054d42b0b9f7bd6358ca6fd90c01c1d2efda7aabe59f45f9036ebb37367b9`. |

The independent Pin composition audit is
[`root-pin-composition-audit-01.json`](</opt/mldata_ssd/adamas-v2/pointerof-frontier-plan-20261023-01/root-pin-composition-audit-01.json>), SHA-256
`e8cf5b0f9dde8ca8ae6c68bf34db8a869d60c253552d96e075fe6d8e7cccc11f`.
It records the exact mutex row, child classes/spans, stable input maps, and
observer cleanup.

Pin requires `pointerof(` with the opening parenthesis on the same line as
the keyword. Horizontal space before `(` is allowed; a newline there is not.
The operand may span lines, and the PointerOf AST span runs from the keyword
through the closing `)`. One operand is required: multiple operands, a missing
close, and unparenthesized `pointerof value` are syntax errors. Pin rejects
immediate `pointerof(self)`, while `pointerof((self))` parses with one grouped
`Expressions` child. Candidate behavior stays narrower: the current common
`ExpressionParser` has no `self` atom, so direct `pointerof(self)` is typed
Rejected and grouped `pointerof((self))` is typed tree-free Unsupported. Keep
the grouped Pin form guard-only until a separate Self-expression feature admits
that atom; do not add a private Self parser to PointerOf. These are syntax facts
only. Pin's `MainVisitor#visit` performs a separate addressability check, so
parsing `pointerof(7)`, a binary expression, or an unresolved name does not
establish that semantic compilation accepts it.

## Implemented frontend boundary

The candidate frontend representation is a payload-free `SyntaxNodeKind::PointerOf`
with exactly one child. Append the enum member so existing ordinals remain
stable. The `PointerOfParser` owns only the keyword, opening delimiter, one
operand callback, closing delimiter, and wrapper span. It does not own host
admission, lexical scope, semantic addressability, or native lowering.

The operand callback must be the ordinary expression continuation so existing
expression parsing and its transfer handling remain authoritative. Do not
route it through `parse_value_required` or the command-argument callback that
rejects leading control transfers. The current ordinary expression parser
handles `break`, `next`, `return`, and positional command-form `yield` through
the shared expression route. Pin-positive composition includes
`pointerof(yield value)`, `pointerof(yield (value))`,
`pointerof(yield pointerof(value))`, and `yield pointerof(value)`; their ASTs
retain distinct Yield and PointerOf nodes with source-owned children. Do not
add bespoke Return/Yield grammar to `PointerOfParser`, or infer support for
named, splat, or with-scoped Yield arguments from these positional forms.

The shared command-argument lookahead recognizes the exact `pointerof` keyword
only when its `(` follows on the same line (horizontal space is allowed). It
does not make arbitrary keywords command arguments. The normal expression atom
parses the parenthesized PointerOf in both bare and receiver command
arguments; the separate no-control command-argument callback remains
unchanged.

Existing syntax validation authenticates the wrapper from source bytes:
the exact `pointerof` keyword, its same-line opening `(`, one child wholly
inside the delimiters, the matching close `)`, and a parent span beginning at
the keyword and ending at that close. The node carries no unrelated name,
value, call metadata, or other payload. Reuse the existing expression-shape
validation path; this does not justify a new owner fact, source index,
context grant, or semantic addressability validator. Locate the closing
delimiter after `SyntaxSourceLayout.expression_consumed_end(child)`, not
necessarily `child.span.end_byte`: Break/Next can consume an adjacent
parenthesized payload while keeping that delimiter outside the node's raw
span. The existing parenthesized-expression validator already uses this
consumed-end helper. This source-boundary rule does not broaden the measured
PointerOf operand grammar.

Only measured composition is in scope: ordinary call arguments, a receiver
command argument, assignment RHS, a typed Proc body, and a receiver command
inside the PointerOf operand. In `ProcLiteralOwnershipValidator`, traverse the
sole PointerOf operand under the existing body-expression rules. In
`CallBlockOwnerValidator`, follow only the sole operand edge to preserve the
existing nested `CallWithBlock` owner path. These two exact seams add no owner
fact, context grant, source index, callback capability, or PointerOf block
ownership.

Block association has three measured spellings with two different candidate
outcomes. The existing parenthesized receiver-call brace case remains
admitted: its nested call owns the brace block and PointerOf wraps the
complete call. Pin also accepts `pointerof(consume 1 do\n  2\nend)` with the
`do/end` block owned by the nested command call; the candidate's exact `do/end`
public case passed. The command-call brace spelling
`pointerof(consume 1 { 2 })` is Pin-positive but remains candidate tree-free
Unsupported: the shared command-argument parser currently treats the brace as
a block attached to the NumberLiteral argument, which is not an admitted call
callee. The first 26-example public check had one failure because this
spelling was expected to pass; the observed outcome is tree-free Unsupported.
Keep the corrected public case as an explicit Unsupported guard. Do not repair
it privately inside PointerOf or infer general block association from these
rows.

The independent Pin receipt for the two command-call block forms is
[`pointerof-inner-block-pin-20261023-01/receipt.json`](</opt/mldata_ssd/adamas-v2/pointerof-inner-block-pin-20261023-01/receipt.json>),
SHA-256 `f20963f1846736929a6c3fea7157e5430148803c4fb0594f470c0ab1e72c6e46`.
Its source audit records PointerOf `[0,31)`, Call `[10,30)`, and Block
`[20,30)` for the `do/end` form; the brace form records PointerOf `[0,26)`,
Call `[10,25)`, and Block `[20,25)`. The independent topology audit is
[`root-pin-inner-block-audit-01.json`](</opt/mldata_ssd/adamas-v2/pointerof-root-close-20261023-01/root-pin-inner-block-audit-01.json>),
SHA-256 `85621b2338f5b40b1171104779d7616d70a2ced54612eb945184b89326120fb0`.
In Pin's raw AST, the block belongs to the nested `Crystal::Call` through its
`block` field. The candidate represents the same owner as a nested
`CallWithBlock`; neither tree gives PointerOf block ownership. Preserve the
existing semantic and source-shape checks.

Pin also admits `pointerof(x = 1)` as a PointerOf node with one Assign operand.
The candidate accommodation is limited to the PointerOf operand predicate; it
does not widen assignment parsing in unrelated expression slots. Pin rejects
an ungrouped MultiAssign operand, while grouped Assign and OpAssign remain
separate measured controls.

The bounded WholeAST projection represents this unary node as
`{"tag":"pointer_of","expression":...}` and preserves the operand's
existing normalized shape. The Pin and candidate normalized records carry no
PointerOf keyword, delimiter, or byte-span fields, so that projection does not
authenticate wrapper or child spans. Pin's raw AST/source audit and the
frontend's PointerOf public and integrity tests establish those source-shape
facts separately. The 385-row v13 run compared byte-identically against the
frozen 366-row result prefix. It reported 296 matches, 47
`both_refused_distinctly` outcomes, 38
incomparable rows, 4 unsupported gaps, and no AST-shape mismatch. The 19
appended rows yielded 13 matches, 2 `both_refused_distinctly` rows, 2
incomparable rows (constant `Path` and `ProcLiteral` normalization are outside
the projection), and 2 candidate-unsupported gaps (command-call brace and
grouped `self`). The direct-Assign operand matched. Root's independent audit
is [`root-final-wholeast385-audit-01.json`](</opt/mldata_ssd/adamas-v2/pointerof-root-close-20261023-01/root-final-wholeast385-audit-01.json>),
SHA-256 `2acf1d627b0006e8a694996cfc83dee4a8f1c93fb9de367d39f5625b979f3bf1`;
the retained run receipt is
[`receipt.json`](</Volumes/Nata's Data/MLData/adamas-v2/pointerof-wholeast-385-20261023-01/whole-ast-diff-p__g2k97/receipt.json>),
SHA-256 `ffda96979407c16cdc61e3750921a810795eb051b2c50b744505a69e6b9eae8a`.
The adversary changed the normalized candidate operand literal from `1` to
`2`, leaving fixture bytes and identity unchanged; this caused exactly one
mismatch at `$.value.expression.value.text`, with the other 384 rows unchanged.
These checks support normalized-shape comparison only, not source-span
authentication or full AST parity.

The measured boundary probe also found a Pin-positive operand outside v13:
`pointerof(local : Int32)` parses as a `TypeDeclaration` in Pin, while the
candidate returns `Rejected` with `ExpectedRightParen` on the colon at
`[16,17)`, while expecting `)`. This is a candidate coverage gap, not a
Crystal syntax rejection. Any future support
should compose the shared expression grammar rather than add a PointerOf-only
escape. The measured eight-case probe is retained at
[`attempt-01/receipt.json`](</opt/mldata_ssd/adamas-v2/pointerof-boundary-adversary-20261023-01/attempt-01/receipt.json>),
SHA-256 `7265b086794ec0bca29f80d8176004e6d2ce2459ffb2c01ded6d547c117950d6`.
The constant-`Path` row is incomparable because Path normalization is outside
v13. Command-call braces and grouped `self` are candidate `Unsupported` gaps;
`typeof`, `sizeof`, and `alignof` remain unsupported in the measured candidate
slice.

Immediate `pointerof(self)` remains typed Rejected. Grouped
`pointerof((self))` is Pin-positive but remains typed tree-free Unsupported in
the candidate until a separate Self-expression feature admits its operand.
Multiple operands, missing delimiters, missing parentheses, and a newline
before `(` remain parser rejections. Named, splat, and with-scoped Yield
arguments remain outside the represented positional slice. Semantic
addressability, native execution, general Proc or callback expansion,
additional block forms, and unmeasured host slots are outside this proposal.
Scalar lowering must continue to reject the whole PointerOf node as
`UnsupportedSyntax`, with no partial operand artifact.

## Falsifiers and verification

The public spec `spec/frontend/common_pointerof_expression_spec.cr` covers
measured operand and composition forms, exact child order and byte spans,
multiline operand layout, typed Rejected direct `pointerof(self)`, and a
tree-free Unsupported grouped `pointerof((self))` control alongside standalone
`self`. The grouped Pin shape remains guard-only pending a separate Self atom.
`spec/frontend/pointerof_integrity_spec.cr` begins from valid postorder donors
and forges a wrong keyword, missing or displaced
delimiter, zero or multiple children, a child outside the delimiters, extra
payload, or a parent span that omits `)` or hides trailing source. At least one
forgery must pass ordinary topology and source-expression validation before
failing PointerOf source-shape validation. Transfer tests must show that the
ordinary operand continuation represents Return and the four measured
positional Yield compositions with exact ordered children. A block forgery
must fail if it moves the brace block away from its nested call. The native
guard must identify the whole PointerOf span, return no lowered tree, and
expose no partially lowered child.

The final focused selectors and unfiltered suite passed: 29 focused examples
and 3,454 full-suite examples, with zero failures, errors, or pending examples.
The focused result is
[`pointerof-assignment-focused-green-01/result.json`](</opt/mldata_ssd/adamas-v2/common-call-block-gates-20261023-01/pointerof-assignment-focused-green-01/result.json>)
(SHA-256 `d9d3109a58f45e86f84ff0c32196db837e7a980a9a786af2e904646c8bd13483`);
its stdout SHA-256 is
`6c37038f301fdf7194172c615e89b18b5a9c02d27556f743d542570a84cab380`.
The retained full-suite result is
[`pointerof-full-01/result.json`](</opt/mldata_ssd/adamas-v2/common-call-block-gates-20261023-01/pointerof-full-01/result.json>),
SHA-256 `d9293178b219cbbe77ac19f59e32fbe44e275b64a353d5a001ff414b2efdae98`;
its stdout SHA-256 is `1fcba6c5c940ea72b5173f30315219ad0ce8f95136913613b4df2b48e4e30ca0`
and stderr SHA-256 is
`a27e7c8abaf33b1f3b2f3f64c78d51bc54c51bfa11a87a70941b9f71cb293bd2`.
The WholeAST run's 112 offline tests passed. The separately audited v38
parse-only source capture rehashed all 218 current inputs and 206 captured unit
bytes, preserving the same 206 URIs and statuses as v37: 88 Complete, 118
Unsupported, and none Rejected. Only the validator source changed (+24 bytes)
and its diagnostic shifted; the first mutex site remains `{%` at
`[2596,2647)`. The capture is classified StableCapture/RejectedClosure/NotReady.
Its five stages exited 0 with stable inputs and no timeouts; process groups
were empty and `lsof` found no open runtime files before cleanup. Cleanup
removed 46,021,894 bytes (1,187 `.bc` and 1,187 `.o` files), and all owned
runtime roots are gone. See the [v38 receipt](</opt/mldata_ssd/adamas-v2/pointerof-source-capture-v38-20261023-01/capture-01/receipt.json>)
(SHA-256 `6826d395918c75147b7419ba0f8e135e3bef257f30b941e8259b1406e88964fc`),
[report](</opt/mldata_ssd/adamas-v2/pointerof-source-capture-v38-20261023-01/capture-01/probe-report.json>)
(SHA-256 `3eb2212b13e523b260fcc126c95d84cc3722a7ed6b2ada38e5ef9b5264a65952`),
[cleanup record](</opt/mldata_ssd/adamas-v2/pointerof-source-capture-v38-20261023-01/capture-01/cleanup.json>)
(SHA-256 `47d99cd9fae7e8c0eb3189208736bbd44fa493fbfafe64632f5a460800ca2d7a`),
and [independent source-capture audit](</opt/mldata_ssd/adamas-v2/pointerof-root-close-20261023-01/root-v38-source-capture-audit-01.json>)
(SHA-256 `7e26623f1d4399c782b0d8cd7dfbdb9270c6d5dcc60e808cdeb66916f4f7ce34`).
Native lowering continues to refuse the complete PointerOf node. The WholeAST
projection compares normalized shape only; source-span falsifiers belong to
the raw Pin audit and frontend source-shape tests. This capture establishes no
product, native, or S1 capability.

For reproduction, use the pinned bounded runner with a fresh, single-use label
and `SPEC_SPLIT` unset. Expected signals are zero focused failures/errors/
pending examples, then zero failures/errors/pending in the unfiltered suite;
native lowering must still fail closed for PointerOf.

```sh
env -u SPEC_SPLIT /opt/homebrew/Caskroom/miniconda/base/bin/python3.12 -I -B \
  /opt/mldata_ssd/adamas-v2/common-call-block-gates-20261023-01/run_check.py \
  pointerof-focused-<fresh-label> 180 \
  spec/frontend/common_pointerof_expression_spec.cr \
  spec/frontend/pointerof_integrity_spec.cr \
  spec/native/pointerof_guard_spec.cr

env -u SPEC_SPLIT /opt/homebrew/Caskroom/miniconda/base/bin/python3.12 -I -B \
  /opt/mldata_ssd/adamas-v2/common-call-block-gates-20261023-01/run_check.py \
  pointerof-full-<fresh-label> 300
```

Run the pinned formatter check on changed Crystal sources. Any mismatch in
argument count/order, receiver-versus-operand roles, exact delimiter spans,
grouped-self guard status, transfer routing, or nested brace-block ownership
falsifies the proposed slice. A syntax pass is not a semantic or native pass.

Rollback removes only the PointerOf enum member, parser atom/adapter, existing
shape-validation case, projection mapping and fixtures, and PointerOf specs.
Keep `scalar_lowering.cr`'s whole-node refusal and preserve the separately
committed receiver-command feature at
`6790f5ccf2a1e8f3f22c6e39c4d68b8aefacaf6b`; do not fold or revert that feature
as part of PointerOf rollback.
