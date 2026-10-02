# Receiver-qualified instance-variable read syntax

**Status:** Scoped syntax implementation and root review passed. This design
is scoped to a syntax-only increment after
the committed call-attached-block predecessor at `7631e1ce36d8ad7ea5ce32719a815022a058b07b`.
It does not establish full Crystal compatibility or an S0→S1→S2→S3 bootstrap.

## Problem and current boundary

The pinned Crystal 1.21.1 parser accepts postfix reads such as
`other.@field`, repeated reads such as `other.@field.@next`, and a method call
after a read. Before this increment, the candidate's
`ExpressionParser.parse_receiver_postfix` consumed `.` and required the next
token to be an identifier, so the same valid receiver read stopped with
`Rejected/UnexpectedToken` and no tree. The scanner already emits the existing
`InstanceVariable` token; this design adds no token kind or scanner behavior.

`ExpressionParser` is the expression grammar used by nominal `MethodBody`
parsing. This increment is limited to that existing method-body route and to
receiver suffixes reached by its current expression productions. It does not
change `ParserRun`'s separate scalar top-level path and makes no top-level
receiver-read claim. It does not widen method headers, statement dispatch,
newline demand, or the set of expressions that can begin a postfix chain.

The current scanner/layout spelling intersection is the admission boundary.
`LexScanEngine.scan_instance_variable` emits tokens for some spellings that
`SyntaxSourceLayout.valid_instance_variable_spelling?` does not accept (for
example `@Field`). Before constructing the new node, the parser must check that
the target is in both existing domains. A pin-valid token outside that
intersection must leave a tree-free `Unsupported` result; it must not reach
tree validation and escape as `ArgumentError`. The current spelling, newline,
and write guards are captured separately from the accepted read fixture.

## Admitted syntax and node contract

The admitted production is a postfix read on an expression already parsed by
the nominal method-body `ExpressionParser`:

```text
receiver-suffix := "." instance-variable-token
```

Use only the existing cursor behavior: horizontal spacing currently ignored
around a suffix remains allowed; a newline before or after the dot remains
outside the slice. Repeated reads and the existing method suffix loop continue
after a read, including `other.@field.@next` and
`other.@field.existing_method`. Receiver reads participate wherever the
current method-body expression grammar already parses that expression.

Add one distinct `ReadInstanceVar` syntax node with:

- `name`: the exact existing token spelling, including `@`;
- `name_span`: the exact token span, used only for candidate source validation;
- exactly one ordered receiver child, whose kind is an admitted expression;
- node span from the receiver's first byte through the instance-variable
  token's final byte;
- no call form or declaration, type, ownership, or semantic payload.

The pinned AST contract is `Crystal::ReadInstanceVar(obj, name)`: the receiver
is the `obj` edge and the node records the name. Candidate `name_span` must not
be projected as a pinned name location. Preserve byte ranges and pin
line/column locations, including UTF-8 names and CRLF input. Repeated postfixes
must preserve the nested receiver topology; a method call after a read must
retain the read as its receiver.

## Source ownership and validation laws

1. `ExpressionParser` owns the grammar. After `.` it checks for the existing
   `InstanceVariable` token before taking the identifier-only method-call
   branch. It validates the exact spelling intersection before appending a
   node, consumes the token once, and resumes the existing suffix loop.
2. The read validator requires exactly one nonempty-span receiver child, no
   unrelated metadata, exact source-owned `@name` bytes, a valid
   receiver-to-name corridor containing the required dot and only trivia
   already ignored by the same-line cursor, and a parent span from receiver
   start to name-token end. Newlines and hidden punctuation/comments cannot
   satisfy the corridor.
3. Receiver shape validation uses the existing admitted expression-kind
   predicate. It rejects forged declaration/metadata nodes such as
   `PathSegment` or `NominalBody`, even if a caller supplies one child and
   plausible spans.
4. Malformed `receiver.` and `receiver.@` remain malformed controls with no
   tree. A valid token outside the current spelling intersection, including
   pin-valid uppercase-start `@Field`, remains tree-free `Unsupported` by this
   slice. The latter is an intentional public classification change from the
   current method-name `Rejected/UnexpectedToken` path; the source-owned guard
   prevents a validator exception.
5. No `LexScanEngine`, public eager `Lexer`, `TokenCursor`, token ID,
   diagnostic-precedence, parser-demand, or AST budget changes are admitted.
   Each read consumes one existing syntax-node budget unit.

## Explicit exclusions and later consumer gates

The probe confirms the pin accepts underscore and uppercase-start spellings
(`@_field`, `@Field`) and newline-before/after-dot forms; these remain excluded
and tree-free in this syntax increment. The tested `receiver.@field = 1`
control is rejected by the pin at `=` (line 3, column 21), so it is a rejected
syntax control rather than a pin-valid write exclusion. Indexing, safe
navigation, macros, and other postfix operators remain outside this slice.
Pin acceptance is not evidence of candidate support.

This grammar increment does not add semantic field lookup, type checking,
ownership inference, or execution. The direct `ScalarLowerer.lower_roots`
guard returns `UnsupportedSyntax` with a nil scalar tree, and whole-unit native
compilation leaves no artifact. The nominal guard confirms a method-body read
adds no registration, preserves ordered nominal contributions, and leaves the
conservative query `Unknown`.

## Evidence and falsifiers

The pin is Crystal 1.21.1 at `73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef`.
Its parser constructs `ReadInstanceVar.new(atomic, ivar_name)` and continues
the postfix parse; pinned parser specs cover `var.@foo` and
`var.@foo.@bar` at `spec/compiler/parser/parser_spec.cr:1252-1253`. The ignored
proposal packet records two live closure witnesses:
`token_cursor.cr` (`other.@revision_id`) and
`nominal_index_types.cr` (`other.@parent_slot_id`). They are integration
witnesses, not source names or an acceptance whitelist. The proposal also
records the current candidate postfix guard and pinned AST contract.

The Phase 1 RED discriminator is a frozen, focused source fixture containing
a comparison with a bare ivar, a multibyte receiver-read name, a repeated read,
and a method call after a read. First capture the raw pinned parse result,
`Crystal::ReadInstanceVar` kind, nested `obj` relationships, names, and source
locations with the ignored bounded probe. Then run one focused Crystal spec
whose first behavioral assertion requires `Complete` and a tree. The candidate
must fail that assertion with the observed method-name-after-dot diagnostic;
a comparator/normalizer preflight failure is not the RED. Capture current
pin-valid spelling, newline, and write controls plus malformed dot/name
controls in the same bounded evidence run.

The highest-risk falsifier is a read node with a detached or non-expression
receiver, incorrect `name_span`, missing/hidden dot, extra child, or a parent
span that does not own the complete suffix. A second high-value falsifier is a
valid pin spelling that reaches candidate tree validation and escapes as an
exception instead of a tree-free status. Before a VERIFIED implementation
claim, test both attacks and compare exact pin locations and nested receiver
edges.

## Phase 2 adapter and consumer scope

At Phase 1, the source-span normalizer did not project `ReadInstanceVar`, so a
preflight failure could not serve as the behavioral RED. Phase 2 added an
explicit source-span projection for the pin node shape (`obj` edge plus exact
`name`), with candidate `name_span` and source corridor validation, and added
the kind to the existing logical-operand set. The generic candidate wire
serializer already emits kind, name, name span, and children. Ordinary
parser-slice adapters remain unchanged; the source-span differential is the
AST parity gate for this slice.

## Measured Phase 2 boundary

The focused parser, native, and nominal specs pass (52 examples), and the full
suite passes (253 examples). The Read fixture matches the complete pin AST:
16 pin nodes, 21 candidate references, four `ReadInstanceVar` nodes, nested
`obj` edges, and exact UTF-8/CRLF source locations; the pinned `name_location`
remains nil. The unchanged SourceSpan125 comparison still reports 125 pin
nodes. A scoped adversarial check passed 56/56 zero-width receiver checks and
showed sensitivity when the nonempty-span predicate was removed. The full-AST
comparator rejects fixtures missing either `pin.ast` or `pin.node_count`.

The fresh whole-file source closure remains bounded and incomplete: 45 source
members, 49 local edges, 7 external edges, and 455,554 bytes; the pin accepted
all 45 files, while the candidate reports 1 `Complete`, 1 `Rejected`, and 43
`Unsupported`. In particular, the whole-file `token_cursor.cr` and
`nominal_index_types.cr` integration witnesses remain `Unsupported` because
their surrounding files contain broader unsupported syntax. Their receiver
reads are covered by the focused method-body tests, not by a whole-file
compatibility claim. Full Crystal/stdlib compatibility and S0→S1→S2→S3 remain
open. Record paths and hashes are in the implementation plan.

The implementation surface and rollback boundary are recorded in
[`RECEIVER_IVAR_READ_IMPLEMENTATION_PLAN.md`](RECEIVER_IVAR_READ_IMPLEMENTATION_PLAN.md).
