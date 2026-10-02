# Nil predicate syntax frontier

**Status:** `DESIGN-SEALED; bounded syntax/projection VERIFIED`.
The parser, projection, and fail-closed consumer checks pass at the explicit
receiver syntax scope recorded in the [evidence packet](../.landmark/evidence/nil-predicate-syntax.json).
The requested slice is syntax parsing and exact eligible pinned-AST projection
only; whole-source parity and S0→S1→S2→S3 remain open.

## Problem and measured boundary

Crystal 1.21.1 parses the recognized receiver predicate `receiver.nil?` as
`Crystal::IsA(receiver, Path.global("Nil"), nil_check: true)`. It is a
pseudo-method, not an ordinary `Call`: the pinned parser rejects defining
`nil?`, and the existing pin probe observed `responds_to?(:nil?) == false`.
The global `Nil` path has no source location, and the `IsA` node has no
predicate-name location. This syntax must therefore have its own source node
and explicit projection; encoding it as `Call(name: "nil?")` would change the
syntax and method-reflection model.

At the pre-implementation candidate snapshot,
`ExpressionParser#parse_receiver_postfix` consumed `.` but accepted only an
identifier or instance-variable token after it. The scanner already
classified `nil?` as a keyword. The captured 34-row public-parser matrix
showed that candidate rejecting pin-accepted explicit-receiver predicates
without publishing a tree, while an ordinary `value.to_s` call remained
`Complete`. The primary RED was `value.nil?` in a typed nominal method body;
those records describe the predecessor source set, not final candidate parity.

The initial admission is limited to an explicit receiver already produced by
an admitted nominal `ExpressionParser` path. It adds no new receiver grammar,
bare implicit-self form, scanner rule, or semantic behavior. Measured pin-valid
numeric and top-level `1.nil?` forms and bare `nil?` remain outside this
increment. Pin-valid dot continuations across a line break or complete line
comment are admitted: the receiver, dot, and `nil?` may have the measured
horizontal, newline, or complete line-comment trivia corridors between them.
Suffix-scoped trivia excludes semicolons and standalone carriage returns.
Other valid but unadmitted routes must be tree-free `Unsupported`, not
misreported as malformed.

## Admitted production and syntax node

The production is a postfix on an expression the current method-expression
grammar already parsed:

```text
receiver-suffix := trivia "." trivia "nil?"
                    [immediate-empty-parens]
immediate-empty-parens := "(" trivia-only ")"
```

Here `trivia` admits the measured horizontal whitespace, newlines, and complete
line comments before or after the dot; it excludes semicolons and standalone
carriage returns. The lookahead is scoped to this suffix; it does not change
the cursor's general newline or comment rules. An empty `()` is recognized
only when `(` is adjacent to the `?`. Whitespace, tabs, CRLF, and line comments
inside those adjacent parentheses are accepted; comment contents must not be
mistaken for a closing `)`. A space before `(` (`value.nil? ()`) is
pin-rejected. If a comment/newline follows `?` before `()` those parentheses
are not absorbed into the predicate; its source span ends at `?`. Nonempty
arguments and a missing closing parenthesis are pin-rejected. A
trivia-separated later `()` or other following source remains subsequent
parser input; the node layout guard validates only bytes owned by the
predicate and must not reject a valid node merely because later syntax follows
it.

Append one distinct `NilPredicate` node kind without reordering existing enum
values. It has exactly one ordered receiver child, no name/value/name-span,
call, or declaration metadata, and a nonempty span from the receiver start
through `?` or the adjacent empty call's `)`. It consumes one normal syntax
node and existing depth budget. It is an expression only in the receiver
postfix positions already visited by the current parser.

Projection maps this node to the pinned `IsA` shape: its `obj` is the receiver,
its `const` is an unlocated absolute `Nil` path, and `nil_check` is true. It
must not invent a source location for the predicate name or the synthetic
`Nil` path. The adapter must preserve the complete receiver tree and the exact
pin source locations; this is syntax projection, not name resolution or a
claim that every `Nil` spelling resolves semantically in the same way.

SourceSpan projection has two independent schema selectors. The
`--source-span-def-schema` selector applies only to `Crystal::Def` fields; the
`--source-span-ast-schema` selector applies to non-`Def` AST fields such as
`If`/`Unless`. Both selectors and their imported API parameters default to
`legacy-v1`. Existing `If`/`Unless` normalized fields encode
`has_else_location: false`, while the new no-`else` pin capture has
`else_location: null`; the Def schema has its separate `free_vars` field
distinction. New NilPredicate fixtures use `shared-types-v1` for both
selectors. Validate the complete pin tree against the selected contracts and
fail closed on unknown or mismatched schemas; do not infer a schema from tree
shape or change either legacy default.

## Source ownership, validation, and classification

1. A small private `NilPredicateParser` owns the suffix-specific recognition
   and empty-parentheses trivia scan. At the start of each receiver-postfix
   iteration, `ExpressionParser` calls it **before** the legacy
   `current_token` demand and before consuming the dot. The helper performs
   speculative scoped `raw_item_at` lookahead across trivia, dot, trivia, and
   the exact `Keyword nil?` token. It commits only a recognized suffix through
   the normal `ParseSession` demand APIs; on no match it leaves the legacy
   cursor unchanged. It is not a second public parser API and does not
   duplicate general expression parsing.
2. Before publication, source-layout validation proves the exact receiver,
   dot/trivia corridor, complete `nil?` keyword spelling and boundary, total
   receiver-to-suffix span, and (when present) the immediately adjacent empty
   parentheses. It rejects clipped or invalid keyword boundaries such as
   `nil?x`, hidden or extra bytes, malformed comment/closing-parenthesis
   corridors, wrong source revision, extra children, forged receiver kinds,
   and unrelated metadata. A second `?` is ambiguous with the existing
   scanner/ternary corridor: both the naked `value.nil??` and
   `value.nil?? true : false` remain tree-free `Unsupported` until that
   disambiguation is implemented; neither is admitted as `NilPredicate`.
3. `NilPredicate` is routed through the existing expression shape, callable
   expression whitelist in `syntax_node_callable_validator.cr`, and
   tree-validation dispatch. The receiver must be a
   nonempty, validated expression node in the same source revision and arena.
   Construction remains all-or-nothing: failed recognition or validation
   publishes no partial tree. No separate `SyntaxTreeValidator` change is
   required if existing expression dispatch reaches the same checks.
4. Keep the current public UTF-8 validation priority and parser budgets. Do not
   change the eager lexer, legacy lexer behavior, token IDs, general cursor
   newline rules, or parse-demand order to admit this suffix.
5. Preserve the distinction among statuses. Pin syntax errors such as
   `value.nil? ()`, nonempty predicate arguments, and missing `)` remain
   tree-free `Rejected`. Lookahead may recognize the `nil?` keyword in
   `nil?x`, but source-layout validation must reject its invalid boundary as a
   tree-free `Rejected` result. Pin-valid forms outside the admitted receiver
   routes remain tree-free `Unsupported`. Both `value.nil??` and
   `value.nil?? true : false` stay tree-free `Unsupported` pending parser
   disambiguation; do not add a blanket second-`?` `Rejected` or EOF special
   case. No such case may escape as a validator exception.

## Consumer boundary and non-goals

The parser and normalized AST do not implement Nil type checking, predicate
semantics, overload resolution, code generation, or a runtime call. The native
consumer must fail closed on a `NilPredicate`: extract a published predicate
reference from a `Complete` nominal parse, call
`ScalarLowerer.lower_roots` directly on that reference's span, and assert nil
IR/tree plus `UnsupportedSyntax`. A separate same-source `NativeSliceCompiler`
guard must show there is no executable, output, or staging artifact. Rejecting
only the containing class is not an adequate node-consumer test.

Preserved pin fixtures expose nominal contexts outside the current parser
slice. `parser_nil_predicate_method_if_condition.json` includes an explicit
`else`; `parser_nil_predicate_method_while_condition.json` uses a `while`
condition; and `parser_nil_predicate_nominal_body_assignment.json` reaches the
existing typed-ivar-colon `Unsupported` guard. Keep these tree-free and out of
exact-AST parity. The pin-only ASTs remain upstream evidence. The separately
captured no-`else` `if` fixture is the supported control and is included among
the eligible exact-projection fixtures. Do not infer general `if`/`while`
admission from that fixture or widen the nil predicate slice to make the
preserved out-of-slice contexts pass.

The following remain outside the slice: bare `nil?`/implicit self, direct
numeric and top-level scalar parsing, method redefinition, semantic
resolution, type filtering, codegen, ternary parsing, and full Crystal or
stdlib compatibility. Pin acceptance is an upstream grammar fact, not an
implementation promise for routes outside the admitted receiver parser.

## Evidence and falsifiers

The explicit cached Crystal 1.21.1 pin is commit
`73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef`, binary SHA-256
`a8dcc320d058107ee84f8504ce42d87d929e2a31ec7f7e41a08992079aaf4fe6`.
Pinned parser source `parser.cr:959–970` constructs `IsA` with global `Nil`
and `nil_check: true`; `parser.cr:666–710` dispatches this keyword as a
pseudo-method. The exact AST capture covers 18 accepted source shapes, 159
nodes, and 18 `IsA` nodes with `nil_check`, receiver edge, and unlocated global
`Nil` checked.

The bounded 34-row pin/candidate boundary records are:

- Pin: `.cache/oracle/verification/nil-predicate-design/runs/nil-predicate-boundary-pin-20261002-04/record.json`, SHA-256 `5f31bcd4497d5a187afb253143a5473f1ff6cfa6aa9d97f83ba201971786cb27`.
- Candidate at predecessor HEAD `429e76c3a9b45642744a99f872ec282e06042061`: `.cache/oracle/verification/nil-predicate-design/runs/nil-predicate-boundary-candidate-20261002-02/record.json`, SHA-256 `0f74777796da5466379f04fc02d2d9f976755b25227b887731ee0fbce572fe4b`.
- Full pin AST: `.cache/oracle/verification/nil-predicate-full-ast/runs/nil-predicate-full-ast-20261002-01/record.json`, SHA-256 `a1e6dda25057b05a4bf20e18f2311f8abdd5a7b6b846b27806d79dbf1fd5f684`; source cases SHA-256 `0ae690dace89d7292fe232d3dc41d46e7ee0605f8c7ac5b1df9959f3bb739746`.

The 34-row boundary matrix contains 29 receiver-expression/caller rows and
five outside-slice controls; it confirms the empty-parentheses and dot-trivia
distinctions above. Its candidate run bound the then-current 47 `src/**/*.cr`
inputs, so that source binding is capture-time history after the parser source
is added. Pin-only AST fixtures, the pin inputs, and their helper/case inputs
remain independently refreshable; any 47-source binding in pin-only records
is likewise capture-time history after implementation. Candidate checks must
bind the actual final source set, including the added parser file. The focused
public-parser RED record is
`.cache/oracle/verification/nil-predicate-design/runs/nil-predicate-public-red-20261002-01/record.json`,
SHA-256 `af0d0bd7472dbfc6f9daa91dff130cad2fed1b9fb2d70c6abc65b4408adff3a0`:
66 inputs were stable, and the run reports 3 examples, 1 intended failure,
0 errors. Only the `value.nil?` Complete assertion fails, with
`expected a method name after '.'`; the ordinary call and separated-empty
parentheses controls pass. These are design inputs and a current RED, not
implementation verification. Root independently authenticated the stable
inputs and log digests for this public-parser RED and the trivia capture below.

The initial full-AST pin capture covers 18 accepted forms, 159 nodes, and 18
`IsA` nodes. A separate trivia capture covers eight additional accepted
fixture cases, 64 nodes, and eight `IsA` nodes; its record is
`.cache/oracle/verification/nil-predicate-full-ast/runs/nil-predicate-trivia-full-ast-20261002-01/record.json`,
SHA-256 `710088c29225192df053137b6a2559d06813d7a05e38344b2c6e31d3e42129d9`.
It includes the measured newline/comment dot corridors and empty-parentheses
trivia. The separately captured supported no-`else` `if` control adds one
fixture, 11 nodes, and one `IsA`; its immutable record is
`.cache/oracle/verification/nil-predicate-full-ast/runs/nil-predicate-if-no-else-full-ast-20261002-01/record.json`
(SHA-256 `66721724d6738c140c443a07c2ffbb138111e1a936957e2fd7e1a5a6a15fc95d`).
Together, the three pin-only captures cover 27 distinct fixture cases, 234
nodes, and 27 `IsA` nodes. Across these, 24 fixtures are eligible for
candidate parity and their 206 pin nodes match exactly. The other three
pin-accepted contexts (explicit-`else` `if`, `while` condition, and
typed-ivar-colon nominal assignment) remain tree-free `Unsupported` and are
excluded from parity.
A separate pin-accepted ternary capture shows why the second-`?` route
stays open: `value.nil?? true : false` has `Crystal::If(ternary: true)`, with
condition `Crystal::Call(name: "nil?", obj: Var)` at byte offsets 39 through
48, not `Crystal::IsA`. That bounded full-AST record is
`.cache/oracle/verification/nil-predicate-design/runs/nil-predicate-ternary-full-ast-20261002-01/record.json`,
SHA-256 `b500b27d21243e85d605341f0b72a447557e8a3ceb9805aa57bee0530f9b7a08`.

A later implementation is falsified by any mismatch in complete pin AST
shape/location, an admitted valid form that is rejected or partial, a
malformed form published as a tree, a valid excluded form classified
`Rejected`, a forged `NilPredicate` reaching a consumer, or a native artifact
escaping the same-source guard. The bounded checks are **VERIFIED**: all 24
eligible fixture ASTs match; the 34-row boundary matrix preserves the
accepted/rejected/unsupported corridor; the mutation gate rejects 44 malformed
wire variants and accepts four positive trees plus two source-layout
positives; three excluded contexts are tree-free `Unsupported`; direct
`ScalarLowerer.lower_roots` and same-source `NativeSliceCompiler` remain
fail-closed. The full suite passes 292 examples, format and Python checks pass,
schema controls preserve legacy defaults, and the 48-source/52-edge closure
and 48/49 cap harness are recorded in the evidence packet. A historical
nominal-declarations comparison still exits nonzero because its immutable
expectation says `Unsupported` for `qualified_function_type`; a stable exact-
HEAD probe at `429e76c3a9b45642744a99f872ec282e06042061` records that same row as
`Complete`, matching the current candidate. The failed record stays visible and
is not counted among the ten passing legacy comparisons. The scoped syntax
claim is robust; whole-source projection, broader compatibility, and S0–S3
remain open.
