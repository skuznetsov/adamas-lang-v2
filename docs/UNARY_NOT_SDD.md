# Prefix `!` parser slice

**Status:** VERIFIED within the measured prefix syntax, source/owner validation,
fail-closed native refusal, and selected full-AST projection scope. The focused,
format, dynamic public, offline adversary, and three-case selected AST checks
passed at their recorded precommit inputs. This does not establish general
Crystal compatibility, runtime semantics, or bootstrap.

See the [evidence packet](../.landmark/evidence/unary-not-syntax.json) for
scoped gate receipts, source/fixture/tool hashes, and selected AST comparison.

**Baseline:** repository HEAD `df805fd1d10ebff655cf64f48e167f0da4c32118`.
At this source state, the candidate reports `Unsupported` with
`ParseIssueCode::UnsupportedSyntax` over `[88,167)` for the typed
`ParentSlot#could_affect?` witness; the matching Pin capture accepts the
complete class. The candidate lexer had no standalone prefix-bang token and
the syntax tree had no `Not` kind. This is the historical pre-implementation
baseline, not current parser status. Rebind source identities before using
that historical candidate status as current evidence. Pin capture details and
the bounded `!` plus call-block ownership capture are indexed in
`.cache/oracle/verification/unary-not/preparation/UNARY_NOT_PIN_FINDINGS.md`
and `PREFIX_OPERAND_OWNERSHIP_RESEARCH.md`.

## Boundary

This CAUTION slice adds prefix `!` only where the existing expression parser
already admits an operand. It adds no statement slot, receiver form, call
permission, assignment form, block owner, type rule, or runtime behavior. The
two existing expression paths stay separate: `NominalArithmeticParser` for
nominal method expressions and `ParserRun` for scalar/top-level/function
expressions.

Represent `!operand` as `SyntaxNodeKind::Not` with one expression child, no
call/literal/declaration payload, and a byte span from the authored `!` through
the operand end. Prefix precedence must match the measured Pin cases: `!` binds
before `+`, `==`, and `&&`; nested prefixes remain nested. Preserve `!=`, method
names ending in `!`, and unary `+/-`. This prefix-only slice does not reinterpret
the separate `!~` call shape or a trailing `!` suffix as prefix Not. Keep the
observed `!==` distinction: Pin rejects the extra `=`, while the candidate's
prior refusal was `UnsupportedSyntax`.

The source validator must authenticate the exact bang byte, child ownership,
outer span, and the complete operator-to-operand corridor. Measured layouts
include horizontal space, LF, CRLF, and complete line comments with their line
ending. A semicolon is a statement separator, not trivia; incomplete comments
do not complete the corridor. Missing operands produce a typed parse failure
and no partial Not node.

Pin measures `!obj.call(&.name)` and `!obj.call do ... end` as `Not(Call(...))`:
the existing Call owns its receiver-shorthand or source Block. Preserve that
ownership only in slots which already permit the corresponding call/block
edge. In the nominal path, `ExpressionParser` may pass an optional,
per-invocation operand-attachment callback down the leading prefix chain; the
callback uses the slot's existing `StatementContinuation` and
`allow_call_block`, and completes attachment before constructing Not. The
condition path uses its existing restricted continuation. The callback is
stack-local, does not live on the parser or session, and does not propagate to
binary right operands or through grouping. It introduces no new call-block
slot. `Not` never owns the Block.

The same measured matrix also admits the direct-leading composition
`!obj.call do\n  1\nend + 1`. Its complete Pin shape is a binary `Call` whose receiver is
`Not(CallWithBlock(obj.call, Block(1)))` and whose ordered right argument is
`NumberLiteral(1)`. Finishing the already-permitted block before wrapping the
leading operand lets the existing sum parser consume the following `+`; this
is a newly admitted composition of those parser steps, not evidence that Not
was the sole reason the old candidate rejected the unprefixed control. The
matrix's unprefixed `obj.call do ... end + 1` is itself Pin-accepted, while the
old candidate reports Unsupported at the post-block `+`. Keep that historical
candidate result distinct from Pin language acceptance. Admit only the
measured direct-leading form in this increment: do not propagate the finisher
into binary right operands or grouping, and do not infer behavior for
`receiver.each` from the `obj.call` witness. Require both a focused tree-shape
assertion and exact comparison of the entire Pin AST for this source, including
block ownership, Not child, binary operator, ordered operand, and locations.

Drop `IndexWriteStatementGrant` when entering a prefix operand. The grant must
not authorize assignment under `!(...)` or any other unary wrapper. Pin accepts
`!(items[0] = value)`, but this parser slice keeps that expression unsupported;
Pin rejects the ungrouped `!items[0] = value` at `=`. These are distinct from a
malformed missing-operand rejection.

The scalar parser must preserve its already-admitted
`allow_top_level_path_receiver_call` policy when parsing a Not operand; do not
copy the existing unary `+/-` flag-dropping behavior. The bounded Pin context
matrix measured `!Owner.answer()` as a Not over the call, while the unprefixed
candidate call is Complete and the prefixed candidate form was Unsupported at
baseline. Focused regressions now cover this path; it has no separate selected
whole-tree comparison. The 18-row run bound 98
inputs, including all 85 production Crystal files, and found them stable. Its
runner inherited a filtered ambient environment, so this is a source-bound
observation, not a hermetic/private-environment gate. Receipt
`.cache/oracle/verification/unary-not/preparation/runs/unary-not-context-matrix-20261006-02/record.json`
has SHA-256 `a8a5692cbf33c85e04fc6a13b57b20885af8fbd330c8a549a37a706b4ef889c7`;
its prechild digest is `e1d2bc941935ffe6d94fe72f780d0b21c977290616e9bd35a1807955e4657500`
and stdout digest is `9b4379622c2ed9ab90030cd027a9935efe67a3f74c16a8bf5647ea9da05b0928`.
The scalar path gets no block-attachment callback and no statement grant.

Suffix-bang provenance remains an explicit validator boundary. A Not cannot
borrow `!` from a method suffix, a comment, or a trailing receiver position.
In particular, forged trees for `foo! # comment\ntrue` and `obj.!` must be
rejected even if a bang byte and a valid-looking trivia gap can be found.
Validate the child edge and operator boundary as one source corridor; do not
solve this by banning whitespace. The matrix did not measure Pin's suffix-Not
behavior, so these are falsifier requirements, not Pin compatibility claims.
Preserve measured nested prefixes and delimiter/operator adjacency.

Prefix provenance uses a private, lazy, byte-only `PrefixNotSourceIndex` over
one immutable source revision, with a `valid_prefix_not_token?` query keyed to
the exact Not/operand source relationship. Cache it per revision in the
validator or source projector; do not run `Lexer.lex` eagerly. Reuse the
existing plain-string, comment, and UTF-8 identifier-suffix rules, while
leaving contextual annotation and index punctuation opaque. The query must
authenticate each nested `!` independently, preserve keyword-led operands and
statement boundaries, and reject suffix/string/comment borrowing or a
trivia-separated receiver-dot forgery. Repeated queries on one immutable
revision must produce the same answer regardless of traversal order: cache
source facts, not a consumed-token cursor or a mutable “already trusted” bang
flag. Validate every nested `!` through its own Not-to-operand edge; validating
an outer prefix cannot authorize an inner one. Preserve longest-match `!=`
infix tokenization while allowing a following prefix Not on its right operand;
the `!` inside a method name such as `foo!` remains an identifier suffix and
cannot authenticate a prefix Not. This byte provenance check grants no
grammar, expression-slot, or owner permission; those remain the parser and
tree validators' responsibility.

The reviewed operand boundary is explicit: `ClassVariable`, `NilPredicate`,
and `NilableCast` remain admitted atoms under Not. A direct `Expressions`
operand is excluded; grouping uses `ExpressionsParen`. `And` may contain Not,
but a direct `CallWithBlock` operand of And remains excluded. `Assign`,
`OpAssign`, `Return`, `Require`, type nodes, and declarations remain outside
this operand grammar. These are parser-slice limits, not claims that Pin
rejects the excluded forms.

## Existing owner and expression boundaries

Not must be integrated narrowly into existing expression-kind consumers:

- `SyntaxNodeCallableValidator#expression_kind?`;
- `SyntaxNodeDeclarationValidator#property_initializer_node?`;
- `CaseWhenOwnershipValidator#expression_node?`;
- `ShorthandBlockOwnershipValidator#validate_owner_ancestry!`.

For receiver-shorthand ancestry, admit only a source-authenticated one-child
Not on operand edge slot 0 along the existing MethodBody or assignment
receiver-expression ancestry. Keep other owner slots denied. The Not operand
validator may recognize an existing `CallWithBlock` for the measured
`Not(CallWithBlock)` shape; do not consequently broaden direct operands of
`And` or other unrelated nodes. Test ordinary property initializer, case
condition, and nominal default positions only when their existing slot already
parses the unnegated expression.

## Rejected and non-goal surface

- `!(items[0] = value)` remains unsupported because expression assignment is
  outside the statement-scoped write grant.
- `!~`, interpreting a method-name/trailing `!` suffix as prefix Not, arbitrary
  new call/block slots, and new receiver or assignment forms remain outside
  this prefix-only slice. This is a parser-scope boundary, not a claim that
  Crystal rejects suffix forms.
- Boolean truthiness, type checking, native lowering, code generation, and
  runtime semantics remain unsupported. A direct lowerer guard must fail
  closed at the Not span without producing a scalar tree.
- Corpus-wide full-source parser completion, general Crystal compatibility,
  bootstrap, and LSP behavior are not claims of this SDD. The capability
  witness remains exact equality for the complete typed ParentSlot class, not
  a claim about every source file.

## Pin full-ClassDef references

Two bounded Pin-only captures now preserve complete enclosing `Crystal::ClassDef`
trees. The ParentSlot source is
`spec/frontend/fixtures/parser_source_span_full_file/parent_slot_unary_not.cr`
(167 bytes, SHA-256
`c0427b34feb2c5e4d2e691167ce8c7d1c63bf3df9a0c7a0c74737aec699b0fe5`). Its
capture is
`.cache/oracle/verification/multiline-call/source-span-full-file-pin/runs/source-span-full-file-pin-20261007-04/record.json`
(SHA-256
`f4ed711ad31d3484d0a1f14f42e03b28e9bb47fb410538cd66385c23f8ebe664`), with
prechild digest
`732f1141d0df42a5348b9b9356085280a0b56ca04f58830f039a7e47d0de018f`, a
17-node tree, and stdout digest
`983f47ed8b81f51bc1194b89cee6d2baacb51e266f41b01f2cf0d73d30ac9b95`.

The direct-leading block-plus source is
`spec/frontend/fixtures/parser_source_span_full_file/not_call_block_before_plus.cr`
(99 bytes, SHA-256
`3d5867e4635fc7ed3233f69c0f38a623432d4a3eae08631e3115f9042413dec3`). Its
capture is
`.cache/oracle/verification/multiline-call/source-span-full-file-pin/runs/source-span-full-file-pin-20261007-02/record.json`
(SHA-256
`fcf321c71b2716592a84addcf709a003c770ae6c3e9591cfd8e541a58db14888`), with
prechild digest
`a39fcf445a68c01b10d838b004bda26cf8d948fb6f7d483bd827e758f4eb6e38`, a
14-node tree, and stdout digest
`b18e65cdd68c1185e3899625f3e66c9f4ab2d3fe90ccfd35a30e65e3f56e9ccd`.
Both captures used an explicit ClassDef root and bound the source, pinned Pin
runtime, serializer, and tool inputs; the complete capture inputs were stable.
The selected comparison run 06 is preserved as an authentic, stable historical
Block-schema failure:
`.cache/oracle/verification/unary-not/candidate-comparison/runs/source-span-not-compare-20261007-06/record.json`
(SHA-256
`245f07448eb41d64417cfca3ff48797b15a8b5c29fcf9fb9d6f98f7f323c39b5`). It
bound 1,819 inputs with snapshot SHA-256
`2611a781dc2e0a8dafd0731f16f88193942362c89af43c29f56e94ffd756b583` and
stable before/after inputs. ParentSlot matched all 17 Pin nodes (24 candidate
references). The block-plus candidate is Complete and Pin Accepted, but the
comparison stops at a Block field-key mismatch: the legacy projection emits
`arg_count`, `has_call`, `has_unpacks`, `splat_index`, while the full AST
emitter emits `argument_count`, `has_splat`, `has_unpacks`, `splat_index`,
`unpack_indices`. This is a projection schema mismatch, not a parser or Pin
rejection. Run05 is an earlier authentic projector-owner failure for
Not-wrapped `CallWithBlock`; run05 and run06 are superseded by the final
comparison below, not current blockers.

The Block projection has two independent axes. Existing
`block_parameter_schema="call-block-params-v1"` continues to validate and
admit the existing raw Block parameter wire and attached CallWithBlock owner.
The explicit output selector
`block_ast_schema="source-span-full-ast-block-v1"`; it is accepted only with
`block_parameter_schema="call-block-params-v1"`,
`def_field_schema="call-block-full-ast-v1"`, and
`ast_field_schema="generic-types-v2"`. It changes only the projected Block
field vocabulary after the existing source, ordered-parameter, header, and
attached-call identity checks succeed. Its exact fields are
`argument_count` (the count of validated ordered simple parameters),
`splat_index: null`, `has_splat: false`, `has_unpacks: false`, and
`unpack_indices: []`. Without this explicit selector, the legacy four-field
shape including `has_call` remains byte-for-byte unchanged. The modern emitter
also asserts the attached Call identity separately, so the new output does not
silently discard owner evidence. Unknown selectors and invalid selector tuples
remain refused; no shape inference or Not-dependent selector choice is
allowed. The final selected comparison passed with this tuple.

The selected full-AST owner certificate is intentionally narrow: it covers
plain nominal headers, exact source declarations, the final body, direct
method ownership, and all ordered statements. It additionally admits the
measured direct-leading `Not(CallWithBlock)` edge for the block-plus fixture.
That exception grants no owner authority through grouping, call arguments,
binary right operands, other unary wrappers, or control nodes. These checks
are a projection guard, not general parser or source-authenticity proof.

The earlier run01 is preserved as a serializer setup failure because its
emitter lacked `Crystal::And`. Run03 preserved Pin output but its wrapper
incorrectly required an `Expressions` root instead of the selected
`ClassDef`. Neither attempt is language-rejection evidence.

The final selected comparison is run07:
`.cache/oracle/verification/unary-not/candidate-comparison/runs/source-span-not-compare-20261007-07/record.json`
(SHA-256
`9b711a44bfacb35bc0714654b5fdc113eab536cdd14eba0638b8242864b2b11e`). Its
prechild SHA-256 is
`a7f5e9c9f88a0c07e50877a63fc579af4e6501eb789a61b1d845051eb5eaa61a`, its
preflight SHA-256 is
`fda4eb50644a960debd78e423d501835d3b392923cb954224982d4608a78282e`, and
1,819 bound inputs were stable before and after (snapshot SHA-256
`17fb2b83aef72219c77dc23db1ce13f69c1b2c6fba620865d78d1d9e16fe3f88`). All
three bounded children exited 0. The ParentSlot ClassDef matched all 17 Pin
nodes (24 candidate references); the block-plus ClassDef matched all 14 Pin
nodes (21 references); and the unchanged `nominal_index.cr` control matched all
66 Pin nodes (81 references). These are exact whole-tree comparisons for the
three selected sources, not corpus-wide AST parity.

The accompanying offline projector checker passed 30 cases. A separate narrow
saved-wire preservation check retained seven legacy exact-tree pairs (80 Pin
nodes) with the new Block output selector absent. The older broad legacy
comparator still refuses its stale `case_when_spec.cr` fixture; no pass is
claimed for that comparator. The modern Block schema therefore changes only
the selected new output form; the legacy field vocabulary remains preserved
within the narrow seven-pair check.

## Falsifiers and completion seal

The historical RED compared the observed kind's string form to `Not`, so it
remained executable before the enum member existed. It produced 93 examples
with eight expected behavior failures and no errors. Focused run 03 later
passed 102/0/0/0; the dynamically discovered public suite passed 1,095/0/0/0
across 63 specs, the exact 21-path formatter gate passed, and the offline
projector adversary checker passed 30 cases. These tests cover lexer
neighbors, precedence, nested prefixes, source gaps,
missing operands, and existing receiver call/block ownership. Reject forged
Not nodes with a missing/extra child, altered bang or operand span, bang
borrowed from a comment or method suffix, a trailing receiver bang, semicolon
gap, or unrelated payload. Include the `foo! # comment\ntrue` borrowing attack.
Exercise the shorthand owner ancestry attacks and the statement-grant boundary.

The ParentSlot capability signal is Complete parsing and exact equality with
the entire 17-node Pin ClassDef AST. The separate direct-leading
`Not(CallWithBlock)` plus fixture matches its full 14-node Pin ClassDef, and
the unchanged no-Not `nominal_index.cr` control matches its full 66-node Pin
ClassDef under the selected schemas. A moved diagnostic or matching Not
subtree would be insufficient. `nominal_index.cr` is a preservation control,
not a Not capability witness.
Direct scalar lowering rejects Not at the exact Not span without producing a
scalar tree; whole-unit native compilation may refuse earlier and is reported
separately. Whole-source status changes remain separate from syntax
projection.

The adversary verdict is ROBUST within the measured syntax, source/owner
falsifiers, exact three-source selected projection, and fail-closed native
refusal. The
strongest reopening falsifier is any full-tree Pin mismatch in
grouping/precedence/binding/source ownership, a forged Not accepted by the
validator, or a changed existing call/block/Path owner boundary. Native
truthiness and lowering remain refused. Any implementation/spec/fixture/tool
change invalidates the affected source-bound receipts and requires refreshed
gates before reusing this claim.
