# Call-Attached `do ... end` Syntax SDD

**Status: VERIFIED at the bounded syntax, projection, preservation, and
fail-closed consumer scope below.** The complete Crystal parser, whole-source
AST projection, block runtime semantics, native lowering, and full Crystal
compatibility remain open. This SDD covers the historical `do ... end` attachment route; it does not admit general curly-block grammar, declaration grammar, runtime capture/effects, or S0→S1→S2→S3. A separate bounded slice admits a source-authenticated receiver-call brace block only as the complete condition of postfix `if`/`unless` in a nominal method statement route ([SDD](RECEIVER_BRACE_POSTFIX_CONTROL_SDD.md), [evidence](../.landmark/evidence/receiver-brace-postfix-control.json)). That route does not add block runtime semantics or general curly-block support.

## Evidence and boundary

The pinned authority is Crystal 1.21.1 at
[`73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef`](https://github.com/crystal-lang/crystal/tree/73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef).
The historical Gate A parser capture identified `do` in
`ordinal = @@mutex.synchronize do` as the first `Unsupported` frontier at
`[366,368)`; the independent eager-lexer observation was later in the file.
After this block slice admits that call form, the fresh full-source capture
advances the Parser frontier to `+=` at `[502,504)` with
`ClassVariable OpAssign is outside an admitted call-block statement`. The
eager-lexer observation remains independently at `[2594,2628)`. Neither
capture establishes prefix acceptance or whole-file parsing ([Gate A packet](../.landmark/evidence/contextual-cursor-gate-a.json), [current closure packet](../.landmark/evidence/call-attached-block-syntax.json)).

## Verification outcome

The exact-pin 43-row comparison completed 43 parse checks and matched all 23
oracle AST rows. The frozen old 41-row candidate and pin outputs remain
byte-identical to their baseline captures. The diagnostic-only LF/CRLF run
matched all five admitted ASTs and kept three pin-accepted excluded forms
Unsupported with no tree; it does not enlarge the fixture contract. Focused
parser/consumer specs passed 177 examples, and the complete repository suite
passed 247 examples. The 11 existing preservation profiles, format check, and
standalone eager-Lexer projection check also passed; the eager projection is
40,717 bytes and matches its prior SHA-256 exactly. Record paths, commands,
hashes, profile names, and the limited input-binding caveat are indexed in the
[evidence packet](../.landmark/evidence/call-attached-block-syntax.json).

The fresh source-closure capture measured 45 members / 453,111 bytes / 49
local edges / 7 external edges across 5 names. This adds one member and one
local edge from the shared `StatementBodyParser`; the member maximum is now 45
and the closure guard asserts the measured edge count of 49. Per-file and total
byte, adapter-time, capture, sample, and parser-budget limits stayed
unchanged. The pin parsed all 45 rows. The candidate returned 1 Complete, 3
Rejected, and 41 Unsupported; `source_revision.cr` now reaches `+=` at
`[502,504)` and returns Unsupported with no tree. Full projection remains open.
This dirty-snapshot result is not post-commit clean publication or full-source
parity. The bounded closure guard also passed all 32 Python tests. See the
packet for manifest and run digests.

The exact-pin method probe established an accepted class/method assignment
whose local `Assign` RHS is a zero-ordinary-argument receiver `Call` with a
separate `Call.block` `Block`. The normalized differential fixture contains 43
rows: 23 oracle, 12 Unsupported, and 8 Rejected. Its six block oracle rows are
`method_receiver_block_assignment_rhs`, `method_block_chained_receiver_body`,
`method_block_parenthesized_body`, `method_block_empty_body`,
`method_block_same_line_body`, and `method_block_nested_scope_matrix`. Its
three block-specific Unsupported rows are
`method_block_postfix_continuation`, `method_block_operator_continuation`,
and `method_block_class_variable_compound_assignment`; the existing eight
Rejected rows remain unchanged. The fixture file is the exact ID authority.
Separate diagnostic-only pin probes cover nested-if,
`ReceiverParenthesized`, and postfix forms; they do not silently add corpus
admissions. Pin acceptance of an excluded form is not candidate support. Raw
records and captures live under
`.cache/oracle/verification/call-attached-block/`.

The bounded policy probe used the exact Crystal 1.21.1 pin. Its RED record
([record](../.cache/oracle/verification/call-attached-block/runs/block-context-policy-red-20261002/record.json))
captured 60 examples, one failure, and no errors: the direct method-body block
write remained Complete, while the same instance-variable assignment nested
through `if -> call-block` incorrectly became Complete. The correction's
GREEN record
([record](../.cache/oracle/verification/call-attached-block/runs/block-context-policy-green-20261002/record.json))
captured 60 examples, zero failures, and zero errors with stable declared
inputs. This establishes only that focused policy check, not the full slice
DoD.

The later `nominal43-differential-20261002` capture
([record](../.cache/oracle/verification/call-attached-block/runs/nominal43-differential-20261002/record.json))
exited during generated Crystal adapter compilation: `parser_slice_oracle.cr`
used a trailing `while`, which the pinned compiler rejects. No fixture row was
compared. This remains historical preflight failure evidence, not candidate
parser RED or pin rejection. The repaired differential record
([record](../.cache/oracle/verification/call-attached-block/runs/nominal43-differential-repaired-20261002/record.json),
SHA-256 `c43cb1b59f5310f33dcd8c715d889e2ef6cc83479bb1e50701e7f09cf0e51e52`)
uses stable declared inputs and the exact pin; it completed 43 parse checks and
matched all 23 oracle AST rows. It is scoped projection evidence, not the full
slice DoD.

The block-comment boundary RED
([record](../.cache/oracle/verification/call-attached-block/runs/block-comment-boundary-red-20261002/record.json),
SHA-256 `f16cba05c11cafd4a69943c96e03b0c0eada839531804716aa756700c78d2762`)
captured 62 examples, two failures, and no errors: forged `end` inside a
trailing comment and forged `do` inside a leading comment were accepted. The
exact-pin GREEN
([record](../.cache/oracle/verification/call-attached-block/runs/block-comment-boundary-green-20261002/record.json),
SHA-256 `c9ebf6c4dd83c5def2831e17f822515f01f98dbe4137103da38c5c459adeb74e`)
captured 63 examples, zero failures, and zero errors with stable declared
inputs. The focused spec also covers valid multibyte comments with LF and CRLF.
These records establish only the bounded comment/source-layout checks.

## Admitted syntax

Inside an ordinary method body, a completed statement expression may consume
one `do ... end` suffix only when its root is an existing `Call` with
`CallForm::Receiver`. The rule is structural: `CallForm::Operator` is excluded
even though operators also use `SyntaxNodeKind::Call`. The primary admitted
assignment form is a local `Assign` RHS such as
`result = @@mutex.synchronize do ... end` inside a class method. An
instance-variable assignment RHS does not gain this attachment route. There
is no source-text, filename, target-path, or fixture-identity gate. Nested
`if`/`unless` statement bodies inside a method or block may also contain this
same form; control conditions and operands do not. Top-level statements,
non-method expressions, and unrelated assignment forms remain outside this
route.

Add distinct `CallWithBlock` and `Block` nodes. `CallWithBlock.children` are
exactly `[Call, Block]`, so the block is not a call argument. The inner `Call`
retains its receiver/name/ordinary arguments and pre-block span. The wrapper
spans from the call start through the closing `end`. `Block.children` are the
ordered body statements; the block span is `[do.start, end.end)` and
`end_span` owns the closing keyword. Validate same-revision ownership, child
order/containment, and source-owned `do`/`end` keywords with identifier-boundary
checks. These tree checks enforce same-revision structure and source ownership;
`Parser.parse` owns language admission and block grammar. A structurally valid
tree constructed directly may accept adjacent or space-separated literal
children as a structural `Block`, even when `Parser.parse` rejects same-line
statements. The candidate normalizes the pinned single `Crystal::Call` plus
its separate `Call.block` into `CallWithBlock[Call, Block]`; the projection
reconstructs that pin topology and never emits the block as an ordinary
argument. Empty, one-statement, and multiple-statement bodies correspond to
the pinned `Nop`, direct body node, and `Expressions` shapes.

The shared `StatementBodyParser` loop preserves the method body's
separator/end handling and is reused for block bodies through the existing
statement callback. Newline, same-line, semicolon, empty, multiple-statement,
and nested control forms are admitted only where represented by the existing
statement grammar and pinned shape. Each nested construct consumes its own
`end`.

For syntax classification, each block copies the current ordinary
`ParseBindingState` map and restores the outer map in `ensure`. A bound outer
local remains a `Var` when read or reassigned inside. A fresh ordinary local
may be assigned and read later inside that block; it returns to its previous
classification after `end`. Nested blocks inherit independent copies. The
outer assignment target remains `Initializing` while its block-wrapped RHS is
parsed, preserving `SelfInitialization`. Each block statement callback
inherits the enclosing `allow_specialized_assignments` policy: a simple
`@counter = 1` statement directly inside a method-body block remains admitted
by the existing method-statement grammar, while the same write under
`if -> call-block` is Unsupported and publishes no tree. This does not open
the instance-variable assignment-RHS attachment route. Class-variable
compound assignment inside a block remains Unsupported/no-tree because the
existing ownership corridor does not admit `Block` as its parent. This is
syntax classification only; it does not implement runtime capture or effects.
The ensure path also restores state on parser abort/budget exhaustion, while
failed parses publish no tree.

## Exclusions and diagnostics

The route excludes `do |params|`, general curly blocks (apart from the separately specified postfix-condition form linked above), `&block`, multiple blocks,
direct/implicit calls, explicit-argument receiver-call roots represented by
`CallForm::ReceiverParenthesized`, command-call arguments, blocks outside
ordinary method bodies, condition/operand attachment, operator/non-receiver
roots, and instance-variable assignment RHS attachment. A parenthesized
receiver expression may qualify only when the existing postfix parser
represents the completed root as `CallForm::Receiver`; the separate
`ReceiverParenthesized` pin probe remains diagnostic-only. The current method
body route also rejects postfix `.other`, operator, `if`, and `unless`
continuations after `end` with no tree, even though Crystal accepts them.
These are candidate exclusions, not pin rejections. Class-variable compound
assignment inside a block is also excluded. Whole-revision invalid UTF-8
priority remains global: an invalid-encoding result takes precedence and no
partial tree is published. Missing/malformed forms must fail without a partial
tree; an unprobed malformed form has no claimed pinned diagnostic.

No block form is lowered or executed. Direct `ScalarLowerer.lower_roots` on the
resolved wrapper/block reference from a complete tree must fail closed with
`UnsupportedSyntax` and no scalar tree/artifact. The one-unit nominal index
may still inventory the containing class; it must preserve ordered
contributions and `Unknown` answers without descending into method-body block
expressions.

## Adversarial guards

The listed guards executed in the parser specs, pin comparisons, closure
capture, or direct consumer checks referenced above. They establish only this
slice's contract.

- Assert `Assign.value -> CallWithBlock[Call, Block]`, the receiver-call kind,
  body order, and exact call/block/closing-keyword spans against both the
  parser tests and normalized pinned tree.
- Verify nested blocks inside control-flow statement bodies, fresh/pre-bound
  local classification, post-`end` restoration, `SelfInitialization`, and
  tree-free budget/missing-terminator failures.
- Keep valid pin-accepted postfix/operator/control continuations tree-free
  `Unsupported`; compare their pin acceptance separately from candidate
  classification.
- Preserve the captured keyword-boundary RED/GREEN for identifier suffixes
  `?` and `!` on `do`/`end`, plus the `doend` guard. The comment-boundary
  RED/GREEN above covers `x.foo do #end` and `x.foo #do end`; valid multibyte
  comments with LF and CRLF remain covered by the focused spec. These guards
  check delimiter/trivia source ownership, not a replay of the full grammar.
- Preserve global invalid-UTF-8 priority and assert that an invalid-encoding
  result publishes neither a partial tree nor a root.
- Preserve all 41 normalized rows from the frozen old candidate/pin captures;
  the four already-admitted block rows are part of this set and must not be
  dropped. Whole-output byte equality is the target. If serialization bytes
  differ, isolate those differences and prove normalized semantic row equality
  for all 41, identifying each change as serialization-only. Require the
  reviewed 43-row corpus to match pin topology/spans. Direct scalar lowering
  must reject new kinds, and nominal indexing must not register block
  descendants. Run the complete suite, eager-lexer byte baseline, and Gate A
  preservation profiles before fresh input-hash-bound closure capture.

The original public Parser RED and direct pin topology probe were the
implementation handoff. The bounded syntax slice is now VERIFIED against the
listed source state and gates. General parser coverage, full 45-row candidate
AST parity, runtime/native block behavior, full stdlib closure, and
S0→S1→S2→S3 remain open.
