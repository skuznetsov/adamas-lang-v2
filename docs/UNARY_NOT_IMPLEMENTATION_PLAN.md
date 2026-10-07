# Prefix `!` implementation plan

**Status:** VERIFIED within the measured syntax, ownership, fail-closed native
refusal, and selected projection scope. Focused, exact-path format, dynamic
public, offline adversary, and three-case whole-AST comparison gates passed at
their recorded precommit inputs. General Crystal compatibility, runtime
semantics, and bootstrap remain open.

Current receipts and input hashes are indexed in the [evidence packet](../.landmark/evidence/unary-not-syntax.json).

## Scope and ownership

Implement prefix `!` in the existing nominal and scalar expression paths. Do
not build a second expression parser, add a new statement slot, or change
existing call/block/assignment permissions.

Production changes are limited to:

- `src/adamas_v2/frontend/lex_scan_candidate.cr` and
  `lex_scan_engine.cr` for the standalone token while preserving `!=`, `!==`,
  `!~`, and method-name `!` behavior;
- `src/adamas_v2/frontend/syntax_node.cr`,
  `syntax_node_shape_validator.cr`, and
  `syntax_node_expression_validator.cr` for the one-child `Not` shape and
  authored-source validation;
- new `src/adamas_v2/frontend/prefix_not_support.cr` and
  `not_node_shape_validator.cr` for narrow source-layout and node checks;
- `src/adamas_v2/frontend/syntax_source_layout.cr` for the private lazy,
  byte-only prefix-bang provenance index, cached against one immutable source
  revision and queried through `valid_prefix_not_token?` (or its exact helper
  equivalent). Reuse the existing plain-string/comment/UTF-8 identifier
  suffix logic; leave contextual annotation/index punctuation opaque. This
  authenticates source bytes only, not parser grammar or owner permission;
- `src/adamas_v2/frontend/nominal_arithmetic_parser.cr`,
  `expression_parser.cr`, and `parser.cr` for the two existing expression
  stacks and their ownership boundaries;
- the four existing expression/owner consumers:
  `syntax_node_callable_validator.cr`,
  `syntax_node_declaration_validator.cr`,
  `case_when_ownership_validator.cr`, and
  `shorthand_block_ownership_validator.cr`;
- `src/adamas_v2.cr` only for requires of the new support files.

The focused specs are exactly `spec/frontend/unary_not_spec.cr`,
`spec/frontend/nominal_arithmetic_spec.cr`,
`spec/frontend/parser_slice_spec.cr`, and
`spec/native/unary_not_guard_spec.cr`. The full gate separately discovers the
live public spec roster.

For nominal call-block attachment, `ExpressionParser` passes an optional
stack-local operand finisher only through the direct leading-prefix chain.
The statement caller closes over its existing `StatementContinuation` and
`allow_call_block`; the condition caller supplies its existing restricted
continuation. It finishes an already-permitted Call's block before constructing
Not. It does not pass through a binary right operand, grouping, a recursive
call argument, or any new owner slot. Scalar `ParserRun` gets no block
finisher and deliberately preserves its existing
`allow_top_level_path_receiver_call` flag while descending through Not. Do not
copy the existing unary `+/-` flag-dropping behavior. A direct indexed-write
statement grant must not enter a Not operand.

The measured direct-leading form `!obj.call do\n  1\nend + 1` is admitted as a
new composition: the finisher returns `Not(CallWithBlock(...))` as the initial
sum operand, then the existing sum loop consumes `+ 1`. Assert that complete
shape and compare the entire source AST to Pin, including ordered children and
locations. The matrix's unprefixed control is also Pin-accepted but was
historically Unsupported by the candidate at the trailing `+`; do not present
that old candidate result as proof that Not alone was the control's barrier.
Do not infer the measured `obj.call` result for `receiver.each`, and do not
propagate the finisher to a binary right operand or through grouping.

Integrate Not narrowly into the named validators. Shorthand ancestry accepts
only a source-authenticated Not operand edge at child slot 0 along existing
MethodBody or assignment receiver-expression ancestry. Not operand validation
may recognize the measured `CallWithBlock` shape without widening direct And
operands or unrelated owner slots. Keep the native lowerer fail-closed at the
Not span and produce no scalar tree.

Keep the reviewed operand whitelist explicit: `ClassVariable`, `NilPredicate`,
and `NilableCast` are admitted atoms. Direct `Expressions` is excluded
(`ExpressionsParen` represents grouping); `And` may contain Not, but direct
`CallWithBlock` under And remains excluded. `Assign`, `OpAssign`, `Return`,
`Require`, type nodes, and declarations remain outside the operand grammar.
Retain these cases as falsifiers against accidental widening through generic
expression dispatch.

## Falsifier-first implementation (execution record)

The implementation began with a RED assertion for the typed
`ParentSlot#could_affect?` full-class witness. It must assert the eventual
Complete behavior and may inspect `node.kind.to_s == "Not"`; do not reference
the absent enum member in a way that makes the initial test fail to compile.
The recorded baseline is candidate `Unsupported` with
`ParseIssueCode::UnsupportedSyntax` over `[88,167)`, while Pin accepts the
complete typed class. Keep Pin acceptance, candidate refusal, and malformed
input rejection as distinct outcomes.

Add the standalone token after longer operator matches, the Not syntax node,
and source-authenticated bang, operand, corridor, and outer spans. Validate
one child, no unrelated payload, and the exact authored bang. Measured
corridors include horizontal space, LF, CRLF, and complete line comments with
their line ending. Reject semicolon separators and incomplete comments.
Preserve nested prefixes and measured precedence; reject missing operands
without publishing a partial Not.

Include `!obj.call do\n  1\nend + 1` as a focused AST case, then require exact
whole-tree Pin equality for that measured source. Its expected root is the
binary `Call`; the left receiver is `Not(CallWithBlock(obj.call, Block(1)))`
and the right operand is `1`. This checks the newly admitted composition
without adding a call owner or slot.

Implement source provenance as a lazy private byte-only `PrefixNotSourceIndex`
for the immutable revision, exposed through a narrow `valid_prefix_not_token?`
query from the source-layout/validator path. It must not eagerly tokenize the
whole file with `Lexer.lex`: contextual annotation and index punctuation remain
opaque. Reuse the existing plain-string/comment skipping and UTF-8 identifier
suffix boundaries so a prefix cannot borrow a method suffix, comment/literal
bang, or trivia-separated receiver dot. Authenticate each `!` in nested `!!`
from its own Not-to-operand edge while preserving keyword-leading operands and
statement boundaries. The index is only byte provenance; parser slot and owner
checks remain independent and fail closed.

Make provenance lookup order-stable for a fixed immutable revision: cache
source-derived facts, not a consumed-token position or mutable trusted-bang
state. Each nested Not must authenticate its own bang byte and child corridor.
Retain longest-match infix `!=` and permit a prefix Not as its right operand;
do not treat the suffix bang in a method name such as `foo!` as a prefix token.
The prefix-only parser boundary does not assert that Crystal rejects suffix
forms.

Add nominal attachment via the stack-local finisher described above. Add scalar
Not independently in `ParserRun`, preserving
`allow_top_level_path_receiver_call`. The read-only context matrix measured
Pin's `!Owner.answer()` as Not(Call); the unprefixed candidate call is Complete
and the prefixed candidate form is Unsupported at baseline. Preserve that
compatibility while implementing and comparing the full tree. The matrix's
18 rows bound 98 stable inputs, including all 85 production Crystal files;
because its runner inherited a filtered ambient environment, it is not a
hermetic/private-environment gate. Test that
`!(items[0] = value)` remains unsupported because the statement grant does not
cross the operand boundary. Pin's acceptance of that expression is not
permission to implement it here.

Extend only the existing expression whitelists and shorthand ancestry path.
Attack cloned or forged Not nodes with a wrong/missing/extra child, altered
bang or span, comment-borrowed bang, method-suffix bang, trailing receiver
bang, semicolon gap, and unrelated payload. Include `foo! # comment\ntrue` as
a suffix-bang borrowing attack. Require source-child and operator-boundary
validation together; do not reject valid input by banning whitespace. These
suffix cases are adversarial requirements, not measured Pin semantics.
Exercise shorthand owner ancestry, call-versus-Not block ownership, grant
non-transfer, and lexer neighbors. Test property, default, and case positions
only where their unnegated expression already parses. The native test invokes
the lowerer directly and requires `UnsupportedSyntax` at the exact Not span
with no scalar tree.

## Bounded focused run

The reviewed one-shot runner is
`.cache/oracle/verification/unary-not/preparation/run_unary_not_focused_once.py`
(SHA-256 `a2749127b6984ee9755080bb8a934ac223efcd57d5c2648ff779c3a0c9ba5b3e`).
It accepts only the two fixed `--label` values, builds an explicit private
11-key environment through
`tools/candidate/compare_native_slice.py::fixed_environment`, and invokes
`run_bounded` with the pinned Crystal 1.21.1 binary and this exact four-spec
argv:

```text
spec/frontend/unary_not_spec.cr
spec/frontend/nominal_arithmetic_spec.cr
spec/frontend/parser_slice_spec.cr
spec/native/unary_not_guard_spec.cr
```

RED label `unary-not-focused-20261006-01` is terminal. Its receipt is
`.cache/oracle/verification/unary-not/preparation/runs/unary-not-focused-20261006-01/record.json`
(SHA-256 `ada17b31f4623b2f40dc4fc64508cc51dd5f4807a271cd7f2fbbadd54e3b558b`);
the prechild digest is `c87695f10c2319726ca75b42e35833d35ae272274d5ea535c0d11624776fbad8`
and stdout digest is `b578e8af967527bc58a56c07d9c2848638aab207718a1b635dd32ec0bbcd7bd4`.
It reports 93 examples, 8 expected Not-behavior failures, and no errors; 104
bound inputs stayed stable. This is the baseline RED, not implementation or
parity evidence. Do not rerun that label. The next run is GREEN label
`unary-not-focused-20261006-03` after implementation. Focused run 02 was a
spec-helper visibility compile failure with no examples, not a behavior result.
Run 03 passed 102/0/0/0 across the four specs; its receipt is
`.cache/oracle/verification/unary-not/preparation/runs/unary-not-focused-20261006-03/record.json`
(SHA-256 `e492a968e115c2d610e7f26b0e9c6102ddd551a1ed1a0da24047a0ffae3ab9b4`),
with 106 stable inputs. The runner binds the fixed argv, all `src/**/*.cr`,
the four specs and their helpers, Pin/toolchain
manifests, pinned compiler identity, one-shot script, and bounded helper hashes
before and after.
It uses the fixed private environment, private cache and `TMPDIR`, a
120-second child limit, and a 1 MiB combined raw-output cap. Each receipt
preserves stdout, stderr, argv, and the input snapshot. Recheck the destination
is absent before launch; never restart a live handle after an observation
timeout.

```sh
/opt/homebrew/Caskroom/miniconda/base/bin/python3.12 -I -B \
  .cache/oracle/verification/unary-not/preparation/run_unary_not_focused_once.py \
  --label unary-not-focused-20261006-01  # completed RED; do not rerun

/opt/homebrew/Caskroom/miniconda/base/bin/python3.12 -I -B \
  .cache/oracle/verification/unary-not/preparation/run_unary_not_focused_once.py \
  --label unary-not-focused-20261006-03  # completed focused pass; do not rerun
```

Do not substitute bare `crystal`, `python3`, a shell-resolved compiler, or an
ambient environment for this bounded invocation.

## Pin parity and final gates

The complete Pin reference fixtures are available for the ParentSlot class
and the measured direct-leading block-plus composition. The captures use an
explicit `Crystal::ClassDef` root; they do not assume an `Expressions` root or
infer a selected subtree from node count. The bound source identities and
capture receipts are recorded in the SDD. ParentSlot uses
`.cache/oracle/verification/multiline-call/source-span-full-file-pin/runs/source-span-full-file-pin-20261007-04/record.json`
(17 nodes); block-plus uses
`.cache/oracle/verification/multiline-call/source-span-full-file-pin/runs/source-span-full-file-pin-20261007-02/record.json`
(14 nodes). Both captures bound and independently rechecked all 20 inputs and
the complete raw streams. Earlier run01 (missing `Crystal::And` serializer
support) and run03 (stale `Expressions` root expectation) remain preserved
setup failures, not Pin language outcomes.

The selected comparison run06 is preserved as the historical measured failure. Its receipt is
`.cache/oracle/verification/unary-not/candidate-comparison/runs/source-span-not-compare-20261007-06/record.json`
(SHA-256 `245f07448eb41d64417cfca3ff48797b15a8b5c29fcf9fb9d6f98f7f323c39b5`),
with 1,819 bound inputs and stable snapshot SHA-256
`2611a781dc2e0a8dafd0731f16f88193942362c89af43c29f56e94ffd756b583`. The
ParentSlot case matched 17 Pin nodes using 24 candidate references. The
block-plus candidate is Complete and Pin Accepted, but projection fails where
the legacy Block fields (`arg_count`, `has_call`, `has_unpacks`,
`splat_index`) differ from the full emitter's fields (`argument_count`,
`has_splat`, `has_unpacks`, `splat_index`, `unpack_indices`). This is a
projection schema mismatch, not parser or Pin rejection. It was superseded by
the explicit Block output selector and final run07.

Run05 is preserved as a historical projector ownership failure: it refused
Not-wrapped `CallWithBlock` in generic expression context. That earlier gap is
not the current blocker. Earlier run02 unsupported-keyword, run03 selector
combination, and run04 wire-header failures were harness setup failures, not
language outcomes. The Pin captures remain references, not a substitute for a
passing candidate comparison.

The implementation adds an independent output selector
`block_ast_schema="source-span-full-ast-block-v1"`, requiring the existing
`block_parameter_schema="call-block-params-v1"`,
`def_field_schema="call-block-full-ast-v1"`, and
`ast_field_schema="generic-types-v2"` tuple. Keep all current source,
ordered-parameter, header, and attached-call identity checks. The selected
full-AST fields are exactly `argument_count` (validated ordered simple
parameter count), `splat_index: null`, `has_splat: false`,
`has_unpacks: false`, and `unpack_indices: []`. Without the explicit selector,
preserve the legacy four-field output including `has_call`; the modern
emitter's attached-call assertion remains separately visible. Reject unknown
selectors and invalid tuples. Never infer the selector from a Not node, fixture,
or AST shape. The final selected comparison passed with this tuple.

The implementation's source-owner certificate is deliberately narrow: plain
nominal headers, exact source declarations, the final body, direct method
ownership, and all ordered statements. It also admits the measured
direct-leading `Not(CallWithBlock)` edge in the block-plus fixture; that
exception grants no authority through grouping, arguments, binary right
operands, other unary wrappers, or control nodes. Keep the 30 offline checks
scoped to this projection contract.

After implementation, the selected full-tree command must include the new
explicit option `--source-span-block-ast-schema
source-span-full-ast-block-v1` along with the current selectors:

```sh
/opt/homebrew/Caskroom/miniconda/base/bin/python3.12 -I -B \
  tools/candidate/compare_parser_slice.py \
  --fixture spec/frontend/fixtures/parser_source_span_full_file/not_call_block_before_plus.json \
  --candidate tools/candidate/source_span_candidate_wire.cr \
  --crystal .cache/oracle/crystal-73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/source/.build/crystal \
  --profile source-span \
  --source-span-def-schema call-block-full-ast-v1 \
  --source-span-ast-schema generic-types-v2 \
  --source-span-unary-not-schema unary-not-v1 \
  --source-span-block-parameter-schema call-block-params-v1 \
  --source-span-block-ast-schema source-span-full-ast-block-v1
```

The capability DoD was Complete parsing and exact equality of both entire
Pin ClassDefs, including typed args, `Expressions.paren`, Not nesting, ordered
children, payloads, modern Block fields, attached-call identity, the trailing
binary operand, and source locations. Preserve the seven legacy exact-tree
fixtures without the new output selector. ParentSlot satisfies its comparison
independently; the final combined selected comparison also includes the
block-plus and unchanged no-Not `nominal_index.cr` control. A matching Not
subtree or partial prefix comparison would be insufficient.

Final selected run07 is recorded at
`.cache/oracle/verification/unary-not/candidate-comparison/runs/source-span-not-compare-20261007-07/record.json`
(SHA-256 `9b711a44bfacb35bc0714654b5fdc113eab536cdd14eba0638b8242864b2b11e`),
with prechild SHA-256
`a7f5e9c9f88a0c07e50877a63fc579af4e6501eb789a61b1d845051eb5eaa61a`, preflight
SHA-256 `fda4eb50644a960debd78e423d501835d3b392923cb954224982d4608a78282e`, and
1,819 stable bound inputs (snapshot SHA-256
`17fb2b83aef72219c77dc23db1ce13f69c1b2c6fba620865d78d1d9e16fe3f88`). It
matched ParentSlot 17/17 Pin nodes (24 candidate references), block-plus
14/14 (21 references), and unchanged `nominal_index.cr` 66/66 (81 references).
The accompanying offline checker passed 30 cases. A separate narrow legacy
saved-wire check preserved seven exact pairs (80 Pin nodes) with the new
selector absent; the broad legacy comparator still refuses its stale
`case_when_spec.cr` fixture and is not claimed as passing.

Focused, formatting, and public gates have passed; their receipts are listed in
the SDD and evidence packet. Their source gates remain bound to current Crystal
source/spec files; the later projection selector changed Python-only inputs.
The existing
exact-path formatter and dynamically enumerated public gate use
`tools/candidate/owner_static_method_gate.py`. Recheck no-clobber labels
immediately before each run:

```sh
/opt/homebrew/Caskroom/miniconda/base/bin/python3.12 -I -B \
  tools/candidate/owner_static_method_gate.py --mode format --run \
  --label owner-static-format-20261007-02 \
  --path src/adamas_v2/frontend/lex_scan_candidate.cr \
  --path src/adamas_v2/frontend/lex_scan_engine.cr \
  --path src/adamas_v2/frontend/expression_parser.cr \
  --path src/adamas_v2/frontend/syntax_source_layout.cr \
  --path src/adamas_v2/frontend/nominal_arithmetic_parser.cr \
  --path src/adamas_v2/frontend/parser.cr \
  --path src/adamas_v2/frontend/prefix_not_support.cr \
  --path src/adamas_v2/frontend/not_node_shape_validator.cr \
  --path src/adamas_v2/frontend/syntax_node.cr \
  --path src/adamas_v2/frontend/syntax_node_shape_validator.cr \
  --path src/adamas_v2/frontend/syntax_node_expression_validator.cr \
  --path src/adamas_v2/frontend/syntax_node_callable_validator.cr \
  --path src/adamas_v2/frontend/syntax_node_declaration_validator.cr \
  --path src/adamas_v2/frontend/case_when_ownership_validator.cr \
  --path src/adamas_v2/frontend/shorthand_block_ownership_validator.cr \
  --path tools/oracle/source_span_full_ast.cr \
  --path src/adamas_v2.cr \
  --path spec/frontend/unary_not_spec.cr \
  --path spec/frontend/nominal_arithmetic_spec.cr \
  --path spec/frontend/parser_slice_spec.cr \
  --path spec/native/unary_not_guard_spec.cr

/opt/homebrew/Caskroom/miniconda/base/bin/python3.12 -I -B \
  tools/candidate/owner_static_method_gate.py --mode full --run \
  --label owner-static-full-20261006-06
```

The full gate enumerates the live public spec roster; do not predict or
hardcode its count. A source-status census may report observed changes on
affected production files but cannot replace complete ParentSlot AST parity.
These labels are examples from the reviewed run inventory, not reusable
authority; confirm absence and bind current inputs before invocation.

## Risk and rollback

The strongest risks are changing `!=`, `foo!`, `!~`, or `!==`; changing unary
`+/-` precedence; borrowing a bang from trivia; leaking the statement grant
into an operand; or attaching a block to Not instead of its Call. The tests
above target those boundaries. Roll back only the listed Not production,
validator, require, focused-spec, comparator, and fixture changes; preserve
unrelated edits and historical evidence.
