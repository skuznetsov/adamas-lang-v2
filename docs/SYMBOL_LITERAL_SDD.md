# Bare symbol literal frontier

**Status:** VERIFIED within the bounded parser/source-ownership and
fail-closed consumer checks below. This is not symbol semantics, execution,
full Crystal compatibility, or bootstrap evidence.

## Boundary at the pre-slice parser

At the pre-slice boundary, the nominal method expression parser had no
symbol-literal atom. In
[`ExpressionParser#parse_atom`](../src/adamas_v2/frontend/expression_parser.cr),
the admitted leaves include numbers, strings, chars, variables, paths, and a
small keyword set, but no colon literal. [`LexScanEngine`](../src/adamas_v2/frontend/lex_scan_engine.cr)
emits a single colon only under a type-colon decision or while ternary
delimiters are enabled; `::` is recognized separately. Method parameter
defaults already re-enter `ExpressionParser`, while the scalar/top-level
`ParserRun` path is separate. The existing top-level `:foo` refusal in
[`source_span_parser_spec.cr`](../spec/frontend/source_span_parser_spec.cr)
is a scope control and must remain unchanged.

## Verified bounded slice

The verified slice covers bare-symbol atoms in these nominal/method expression
positions: standalone method-body expressions;
typed method-parameter defaults; typed-local and `Property` initializer RHS;
named-call values; tuple elements and index expressions; ternary arms; logical
`!`, `&&`, and `||` operands; `Case` subject, `when`, and body expression
slots; and the protected expression in `Begin`/rescue. These are the positions
covered by the focused and full suites; shared reachability through
`ExpressionParser` may expose other positions, whose support is unmeasured.
This slice adds no general assignment-expression or command-call grammar.
Shared-parser reachability in other contexts, including Proc bodies, is
unmeasured rather than a required refusal. The slice is limited to an unquoted
colon followed by an ASCII identifier matching
`[A-Za-z_][A-Za-z0-9_]*`. It includes keyword- and constant-spelled names such
as `:true`, `:nil`, `:Foo`, `:include`, and `:end`; the pinned Crystal parser
confirms these are symbols. Quoted, suffix-bearing (`?`, `!`, or `=`), operator,
index, and Unicode symbol spellings remain outside the verified slice; they are
not claimed to be invalid Crystal. In the pinned lexer, `?` always terminates
a symbol suffix, while `!` and `=` do so only when the following character is
not `=`; these forms remain deferred rather than approximated.

Represent the atom as one leaf carrying the exact raw spelling, byte span, and
value derived from that spelling; the span includes the colon and identifier,
while the payload omits the colon. Its source proof must authenticate the full
bare spelling, including token termination, payload, and metadata. This does
not establish full lexical or source closure for arbitrary trees; owner
validators retain their existing role checks. Append any new `LexTokenKind`
and `SyntaxNodeKind` values; do not insert or renumber existing enum members.
Do not reinterpret a symbol as a string, path, call, or named-argument label.

The parser uses non-consuming `expression_start_item`/token peeks at selected
method and nominal expression-entry preflights (including method defaults,
statement dispatch, typed-local/`Property` RHS, and `Case`/`Begin` expression
entry), then restores cursor context immediately before recursive expression
parsing. Symbol recognition is not enabled through an entire expression or
delimiter/label scan. This separates
the three roles in `flag ? :yes : :no`: the first and last colons begin symbol
atoms, while the middle colon remains the ternary separator. A symbol false arm is spelled
`flag ? value : :fallback`; the colon after `value` is the ternary separator,
and the second colon begins the symbol. Do not classify an unspaced
`:fallback` after a ternary separator as a symbol: the pinned sample
`flag ? value :fallback` is a natural syntax rejection, not a SymbolLiteral
false arm. Preserve named-argument values such as `consume(state: :ready)`.
`::` remains a path token, and method/type colons remain under their existing
parser decisions. Do not globally prefer a symbol whenever a colon is followed
by identifier bytes. Any unspaced-ternary guard is opt-in only for the nominal
expression parser; scalar/top-level `ParserRun` keeps its current profile.
Parenthesized calls may carry symbol arguments where their existing expression
grammar admits them, but unparenthesized command-call syntax such as
`consume :ready` remains deferred; this slice does not widen
`command_arguments_ahead?`.

## Preserved and refused behavior

- Keep the eager Legacy lexer and scalar/top-level `ParserRun` profile
  unchanged. In particular, top-level `:foo` remains tree-free Unsupported in
  the existing scope control.
- Keep type annotations, method parameter separators, named-argument labels,
  ternary separators, and `::` path parsing under their current owners.
- The verified positions are not an exhaustive statement about contexts that
  can reach `ExpressionParser`; other reachability is unmeasured. Do not infer
  symbol types, resolve symbols, or claim symbol execution, native semantics,
  or S0/S1/S2/S3 support.
- Forms outside the ASCII bare spelling are outside this verified slice, not
  asserted invalid by Crystal.
- V5 serialization and selected `ScalarLowerer` entry points that encounter
  the new leaf must refuse before producing an artifact. No consumer may
  silently coerce it to another node kind. `ProjectHirMethodInventory`
  inventories declarations, handles, and result annotations; it does not
  inspect or lower method bodies, so this slice makes no HIR-body refusal
  claim.

## Falsifiers and definition of done

The pinned Crystal 1.21.1 oracle checked 19 cases: 17 were accepted and 2
ended in natural syntax rejection. It confirms `:checked`, a typed parameter
default, a symbol-valued named argument, and `flag ? :yes : :no`; the latter
has two SymbolLiteral nodes, each with a full-spelling span and a value that
omits `:`. The report is
[`oracle-report-symbols.json`](/opt/mldata_ssd/adamas-v2/ivar-symbol-default-20261018-01/oracle-probe-01/reports/oracle-report-symbols.json)
(SHA-256 `22d03c3c6a10f15f3c0f06fd48ec51a01da89928b24ff51ac161862a20322e26`).
The pre-implementation focused RED was one example, one failure, zero errors,
and zero pending: the initial bare-symbol positive was not admitted. Subsequent
focused runs exposed incomplete expression-entry context and validator
integration; those were repaired before the final gates. The unspaced
`flag ? value :fallback` rejection remains a context control. Checks assert the
SymbolLiteral discriminator, raw spelling, payload, byte span, and owning
expression edge, with source-span/payload forgery controls.
The existing generic `TernaryShapeValidator` proves delimiter/trivia and
ordered-edge structure only; it is not a full lexical proof for the symbol
leaf.

The focused and full suites preserve `::`, type annotations,
named-argument labels, and the top-level Legacy `:foo` refusal. Selected V5
serialization and `ScalarLowerer` entry points reject a selected symbol leaf
without emitting an artifact. These are fail-closed guards, not symbol
lowering or execution support. `ProjectHirMethodInventory` inventories
declarations, handles, and result annotations; it does not inspect method
bodies, so there is no HIR-body refusal claim.

At base HEAD `3c567f1127b7a8dba89fb9c9d5928836af90631d` plus the frozen feature
worktree bytes, format passed for 34 paths, focused tests passed 69 examples
across eight specs, and the full roster passed 2,319 examples across 190 specs
(zero failures, errors, or pending). The 395-row declared repository input
manifest `8cf889213b11e625d695672eda2a79b5a5e205cb9502b42cc5b2bd71d6000488`
was unchanged; it is not a claim about complete process-read closure. See the
[focused receipt](</opt/mldata_ssd/adamas-v2/symbol-literal-20261018-01/verification-green-06/steps/green-focused-spec/step-result.json>)
(SHA-256 `26c83841e605311a54fc9f3b72a2c3061b002ef1d0680c3bd6e5f1b506461419`),
[format receipt](</opt/mldata_ssd/adamas-v2/symbol-literal-20261018-01/verification-green-06/steps/green-format-check/step-result.json>)
(SHA-256 `588d00a258d4ba471d8900c5f422c84add1826ff5a9919bc4579a5d63dce5ec4`),
[full report](</opt/mldata_ssd/adamas-v2/symbol-literal-20261018-01/verification-green-06/reports/full-spec.json>)
(SHA-256 `731378bb37f3bc61c344864706afa006d2cf4c4498f152cf875830c0c13d09c4`),
and [full receipt](</opt/mldata_ssd/adamas-v2/symbol-literal-20261018-01/verification-green-06/steps/full-spec/step-result.json>)
(SHA-256 `8a8c9e292520d1ea871a4977da72eec2b584f1f59bf16314718624780144f072`)
with [raw stdout](</opt/mldata_ssd/adamas-v2/symbol-literal-20261018-01/verification-green-06/steps/full-spec/stdout.bin>)
(SHA-256 `2bbe7e0d7038e9785ee7f468aa6735a726511ef23b71f4a45bb9702f19e87dea`).
Refresh the affected gates if parser/scanner, source-owner checks, downstream
guards, pinned Crystal, or declared inputs change.

## Rollback and evidence lifetime

If atom-context scanning changes existing colon classification, if public tree
validation cannot authenticate the full symbol spelling, or if any downstream
path emits a result for an unsupported symbol, revert the symbol token/node
and parser admission together. Do not broaden Legacy parsing or weaken the
existing colon, type, or ternary guards to obtain acceptance.

Any future verification expires when
the scanner context model, expression parser, source validator, downstream
consumer guards, pinned Crystal source, or declared test inputs change.
