# Common Macro Expression Grammar SDD

Document status: **VERIFIED for the bounded inline-wrapper and macro-declaration syntax slices, plus the measured MacroVar syntax/source-ownership boundary.** Focused parser and source-ownership regressions cover MacroVar; the existing semantic-barrier and native-refusal boundaries remain in force. The wider compiler/bootstrap objective remains **IN PROGRESS**. Macro expansion/evaluation, native macro execution, full source closure, and S1/bootstrap are outside this slice.

The admitted forms include source-authenticated `{% ... %}` and `{{ ... }}` expression wrappers plus the measured `MacroDef` declaration/template forms described below. The current parse-only source-capture results are in [the current parser capture](BOOTSTRAP_SDD.md#current-parser-capture-2026-10-27).

Bounded context: syntax and immutable-tree behavior measured against pinned Crystal 1.21.1. This SDD does not claim normalized-AST parity, execution, macro expansion, native lowering, bootstrap readiness, or general Crystal compatibility.

## Observed Pin behavior

The following Pin 1.21.1 observations define this syntax slice; they do not establish normalized-AST parity or execution.

| Pin source form | Measured Pin result |
| --- | --- |
| `{% x %}\nx` | The macro body is `Var(x)`; the following ordinary root expression is `Call(x)`. |
| `{% x = 1; x %}` | The control body is `Expressions[Assign(Var(x), 1), Var(x)]`. This semicolon-sequence row has no following ordinary sibling. |
| `{% x = 1\nx %}\nx` | The control body is `Expressions[Assign(Var(x), 1), Var(x)]`; the following `x` is `Var(x)`. This post-assignment visibility was measured at root and in a method. |
| `{{ x }}\nx` | The output body is `Var(x)`; the following ordinary `x` is `Call(x)`. |
| `{{ x = 1 }}\nx` | The output body is one `Assign`; the following `x` is `Var(x)`. `{{ x = 1; x }}` is a Pin syntax error at the semicolon, where `}` is expected. |
| `{% %}` / `{{ }}` | Empty control body produces `Nop`; empty output body is a syntax error. |
| `{% nil? %}\nnil?` and `{{ nil? }}` | `nil?` is `Var` in the macro body. The following ordinary root `nil?` is Pin's `IsA(self, Nil, nil_check: true)` form. |
| Macro bodies with delimiter-looking bytes in strings/comments or nested hash/tuple delimiters | The close marker inside a string/comment is not the wrapper close; nested delimiters remain part of the body, and the following sibling remains outside the wrapper. |
| `{% {{ x }} %}` and `{{ {{ x }} }}` | Both are Pin syntax errors; candidate handling is tree-free `Rejected`. |
| `"#{ {{ x }} }"\ny\n` and its control-macro counterpart | Pin accepts both macro forms inside an ordinary string interpolation, keeps `x` in the macro body, and leaves `y` as a sibling expression. |
| `{{ "#{x}}" }}` | The `}` closing interpolation and the adjacent literal `}` in string text are distinct; neither is stolen as the macro close. |
| `{% x.nil? %}` / `{{ x.nil? }}` | The macro body is a generic `Call(Var(x), "nil?")`; ordinary `x.nil?` outside remains Pin's `NilPredicate` form. |
| Nested `{{ ... }}` | Pin rejects nested macro expressions with a syntax error. The candidate must return tree-free `Rejected`. |

Measured macro declaration templates include `if`/`elsif`/`else` and `for` controls. Other controls remain outside this slice. Outside declaration template mode, a bare `@type` does not establish macro-definition state, and quoted `{{@type}}` remains string content. Use the [current parser capture](BOOTSTRAP_SDD.md#current-parser-capture-2026-10-27) for present source-capture status.

Historical evidence for this slice was collected against base HEAD `fb5b1b8c1bd55df7950bdd5b1d434c663dbd1661`: the [paired Pin audits](/opt/mldata_ssd/adamas-v2/common-macro-grammar-plan-20261023-01/root-paired02-audit.json) and [paired follow-up audit](/opt/mldata_ssd/adamas-v2/common-macro-grammar-plan-20261023-01/root-paired03-audit.json) support the syntax observations; the [Full-04 result](/opt/mldata_ssd/adamas-v2/common-call-block-gates-20261023-01/macro-expression-full-04/result.json) and [WholeAST/projection audit](/opt/mldata_ssd/adamas-v2/common-macro-root-close-20261023-01/root-wholeast-projection-audit-01.json) support parser regression, preservation, and refusal checks. These are historical pointers, not the current source state.

## Candidate boundary

The first candidate slice targets only these bodies:

- `{% expression-or-expression-sequence %}`: the ordinary control-macro expression body. Preserve the measured empty-body `Nop` and sequence behavior, including the measured assignment followed by a local read.
- `{{ one-expression }}`: one ordinary expression body. Empty bodies and statement sequences remain rejected; leading splat/double-splat forms stay typed `Unsupported` until separately represented and measured in this frontend.

Control forms beyond the measured `if`/`elsif`/`else` and `for` templates, interpolation of macro source as executable syntax, and macro evaluation remain outside scope. Nested inline macro wrappers are a measured syntax error and must be tree-free `Rejected`, not `Unsupported`. Direct actual `@type` handling is guard-only: Pin's enclosing macro-definition flag affects its meaning, and the candidate has no admitted `@type` node or semantics. Outside declaration template mode, a string literal containing the bytes `{{@type}}` remains ordinary string content and must not activate macro parsing or macro-definition state.

## Macro declaration syntax (VERIFIED)

`MacroDef` owns `[MacroSignature, MacroTemplateBody]`. The ordered template tree uses exact-span `MacroTemplateText`, one-expression `MacroTemplateOutput` (`{{...}}`), shared-expression `MacroTemplateExpression` (`{%...%}`), and distinct `MacroTemplateIf`/`MacroTemplateFor` controls; `elsif` is nested through the alternate branch. The measured macro formals are parenthesized. A no-parentheses macro name requires a newline or semicolon separator; comments before that separator remain ordinary header trivia outside the template span. Parenthesized headers enter template mode immediately after `)`, so a following `:`, `forall`, `.call`, or comment-looking text belongs to the template. Header and template-body spans are authenticated independently.

**Visibility-prefixed macros and named splats.** In root and nominal slots, `private`/`protected` wrap one `MacroDef` in `VisibilityModifier`: the wrapper starts at the modifier, its child at the exact `macro` token, and it ends with the child. The prefix gap is horizontal-only (LF, CRLF, and comment-plus-LF reject). Pin accepts measured LF or comment-plus-CRLF between `macro` and its name, including under wrappers; a semicolon rejects.

One named `*name` formal uses `MacroSplatParameter` with the exact `*name` span and name; horizontal space or tab after `*` is admitted, it has no own type or default, and ordinary formals may follow. Bare `*` keeps its existing form; duplicate named splats and `**` remain `Unsupported`. The cached source index binds a formal-start star to the exact full contextual-name token span and requires a comma or signature close after it. Measured forgeries borrowing stars from defaults, nested delimiters, or interpolation, and rebasing `*rest` against `restExtra`, are refused. This guard covers bounded node shape, not complete formal grammar or source coverage. In Pin, `public macro ...` is a `Call` to `public` with a macro argument.

**Macro variables (VERIFIED for the measured syntax and source-ownership boundary).** In macro-template code mode, adjacent `%name` yields a `MacroVar` bound to the exact sigil and complete Pin identifier token; Pin's scalar start/part rules apply, so `?`/`!` are not suffixes. An adjacent `{...}` adds ordered shared-expression children from the same revision, with exact scanner-owned braces and `end_span`. Source replay prevents `MacroTemplateText` from hiding a MacroVar. Commas inside one expression child, including command-call arguments such as `pick 0, 1`, remain child-owned; only remaining top-level commas delimit indices.

Pin accepts empty/nested indices, spaces around commas, and a trailing comma. `{` must touch the name; leading whitespace/newline after `{` rejects. After a completed expression, horizontal space or newlines (including comment-plus-newline) may precede a comma or closing brace; after a comma only horizontal space is admitted. Leading or missing commas reject. `%x{}`, `%w{}`, and `%q{}` remain percent literals in raw template text; escaped/quoted raw text remains text, and raw host-string interpolation retains its existing typed `Unsupported` behavior. A following C1 scalar is tree-free `Unsupported` at the measured lower/upper controls; C1 after `%` remains raw text. Unrepresented index expressions remain `Unsupported`, malformed indices are tree-free `Rejected`, and MacroDef remains an `UnexpandedMacro` semantic barrier refused by native consumers. This is bounded syntax/source ownership, not complete macro formal coverage or execution.

Checkpoint-owned scanning restores lexical snapshots at control-arm transitions and replays the same scanner over each bounded template body. Template markers remain active in generated quoted/comment text, while embedded expressions use the shared expression grammar, including measured escaped and interpolated strings. Other controls remain typed `Unsupported`. `MacroDef` is an `UnexpandedMacro` semantic barrier, and native consumers refuse the whole declaration; inventories do not treat template text as ordinary declarations or calls. This is syntax and source-ownership support, not expansion, evaluation, or execution. Current regression and source-capture results are summarized in the [bootstrap SDD](BOOTSTRAP_SDD.md#current-parser-capture-2026-10-27).

## Design laws

1. **One source revision, one compositional parser.** Parse the body through existing expression and expression-sequence callbacks over the original revision. Do not parse a copied substring or duplicate expression precedence in a macro-specific parser.
2. **Per-invocation macro mode.** Carry an immutable macro mode through `ExpressionParseContext`. Every context reconstruction in `ExpressionParser`—including fresh grouping boundaries, deferred command arguments, interpolation callbacks, and block callbacks—must preserve that mode. Inside either macro body, measured bare identifiers and `nil?` classify as `Var`; outside the closing marker, ordinary parsing resumes. Macro assignments use the existing shared binding state: measured assignments affect later names both within the body and in the following source. At `if`, `while`, and `case` condition boundaries, use an immutable context projection that preserves macro-name mode and statement continuation while clearing only call-block attachment; condition parses cannot inherit surrounding block-attachment authority, and bodies retain the full context.
3. **Checkpointed close framing.** Carry the macro frame, wrapper kind, nested-delimiter state, and exact active interpolation-host identity in the immutable scan checkpoint. `same?`, `advance`, restore, and lookahead cache identity must account for it. Recognize a close only at the wrapper's lexical top level relative to that frame. Do not categorically prohibit a macro opened inside an interpolation: the opener records that exact host, while nested interpolations keep their own opener/close identity and cannot substitute for the host. A string or comment consumes delimiter-looking bytes by its own lexical rules; nested `()`, `[]`, and `{}` remain body content. After the wrapper close is consumed, the next sibling is scanned with ordinary mode. Do not search raw bytes for the next `%}` or `}}` and do not keep macro mode in ambient mutable parser state.
4. **Mode-correct wrapper shape and descendant ownership.** Append two syntax kinds after existing enum members—`MacroExpression` for `{% ... %}` and `MacroOutputExpression` for `{{ ... }}`—rather than adding a global output boolean to every syntax node. The wrapper span owns its opener and closer. The shared layout authenticates the exact marker pair, and every wrapper descendant, including a zero-width control-body `Nop` anchored at `close.start`, must lie within the authenticated body source interval. Independently, a syntax node whose span is wholly contained in an authenticated macro-body interval—including scalar or `Nop` nodes when the wrapper is omitted—must have the exact matching macro wrapper ancestor. This targeted rule is not a general full-source coverage guarantee and does not constrain caller-selected lower-level roots. Preserve the one-child wrapper shape and require the control body to be `Nop`, one expression, or `Expressions`; output body is exactly one expression. Existing enum ordinals and unrelated node payloads remain unchanged.
5. **Fail closed at adjacent boundaries.** Missing/mismatched closers, hidden suffixes, borrowed close markers, a wrapper-kind/opener mismatch, reparented bodies, and nested macro openers must fail at the parser or immutable-tree boundary with typed diagnostics/validation errors. They must not produce clipped nodes or silently consume the rest of the file.
6. **Keep unrepresented semantics out.** Do not infer macro-definition behavior from a bare `@type` token. Do not expand, evaluate, or execute macro bodies. The native consumer refuses the entire wrapper. Public `Lexer.lex` returns typed `Unsupported`; the whole-AST observer returns typed `ProjectionUnsupported` with the new kinds unmapped and no partial artifact. The generic legacy adapter has an unhandled-kind exception path, so this SDD makes no typed-behavior claim for it.

The scanner frame composes with `LexStringFrameStack`: strings/comments consume delimiter-looking bytes, nested aggregates cannot close a wrapper, and the checkpoint retains the exact active interpolation host. Lookahead, context switching, restore, and rescanning must agree on the same close boundary, including the measured wrapper/interpolation cases.

## Implementation ownership and validation

The implemented surface is shared and source-authenticated; no macro-specific precedence grammar or host-route whitelist is added:

- Scanner framing and source membership: `lex_scan_candidate.cr`, `lex_scan_engine.cr`, necessary cursor/context plumbing, and `MacroMarkerSourceIndex`; a full ParserDemand marker scan is cached/shared by `SyntaxSourceLayout` for its source revision. `MacroMarkerSourceIndex::Complete` means complete marker inventory, not parser completion. After valid-UTF-8 validation, absence of both exact opener pairs (`{{` and `{%`) proves the inventory empty. If either opener pair occurs anywhere, a full typed scan is required and may complete or refuse; incomplete scans fail closed and never imply absence.
- Shared expression mode and dispatch: `expression_parse_context.cr`, `expression_parser.cr`, `macro_expression_parser.cr`, `parser.cr`, shared statement-sequence/continuation plumbing, and condition-context projection. Do not add a macro-specific precedence parser or a host-route whitelist.
- Immutable representation and source checks: append kinds in `syntax_node.cr`; `SyntaxSourceLayout` and `MacroExpressionSourceShapeValidator` authenticate marker pair, wrapper span, body interval, wrapper-descendant containment, and shape through syntax-node/tree validators. A separate targeted syntax-tree rule requires the exact matching wrapper ancestor for a node whose span is wholly contained in a macro-body interval, including wrapper-omitted scalar/`Nop` trees. This does not establish general source coverage or control caller-selected lower-level roots.
- Require wiring: `src/adamas_v2.cr`.
- Binding replayers preserve shared binding traversal through wrappers: `nominal_body_binding_validator.cr` and `proc_literal_body_binding_validator.cr`.
- Tests cover parser and scanner checkpoints, forged-tree source ownership, and whole-wrapper native refusal in the macro-expression specs. The native lowerer remains unchanged and refuses before descending into the wrapper body.

The public `Lexer.lex` API stays fail-closed for the new wrapper kinds with typed `Unsupported`. The whole-AST observer stays fail-closed with `ProjectionUnsupported`, unmapped new kinds, and no partial artifact. The generic legacy AST adapter in `parser_slice_projection.cr` has an unhandled-kind exception path; this slice makes no typed-behavior claim for that adapter. No fixture/projection allowlist is widened by this SDD.

## Falsifier roster

The scoped regression set covers:

- Both wrapper openers, exact wrapper/body spans, and the immediately following sibling; a close marker adjacent to nested aggregate braces; missing and mismatched closers.
- Delimiter-looking bytes in quoted strings, comments, nested tuples/hashes, and both measured interpolation relationships: a wrapper inside an exact host interpolation and a wrapper body containing a nested string interpolation, with scanner lookahead/restore around the close.
- Control empty `Nop`, control sequence, output empty rejection, and output semicolon rejection.
- Macro `Var` and `nil?` classification versus ordinary sibling classification; assignments that change later name classification through the existing shared binding state.
- Nested macro source is tree-free `Rejected`; direct actual `@type` remains guard-only, while quoted `{{@type}}` remains string content.
- Immutable-tree forgeries: wrong wrapper kind for the opener, wrong/missing close, truncated parent span, hidden post-close bytes, unrelated or multiply parented body, and a body node moved across the wrapper boundary.
- Public `Lexer.lex` returns typed `Unsupported`; the whole-AST observer returns typed `ProjectionUnsupported`/unmapped with no partial artifact; the generic legacy adapter is outside the typed claim; the native guard refuses the whole wrapper with no partial IR.
- These are syntax, source-ownership, refusal, and preservation falsifiers. Current source-capture status is in the [current parser capture](BOOTSTRAP_SDD.md#current-parser-capture-2026-10-27).

## Stop rules and DoD

Stop and retain typed `Unsupported` if a case needs macro expansion/evaluation, macro-definition `@type` state, or an AST node the current ordinary expression grammar cannot represent. Nested macro syntax is different: Pin measures it as invalid syntax, so the candidate must reject it without a tree. Do not catch a general parser exception to turn these cases into success. If a measured supported wrapper cannot be authenticated without a generic lexer/projection widening, stop and revise the representation before proceeding.

The bounded inline-wrapper and macro-declaration syntax slice is verified; the wider compiler/bootstrap objective remains in progress. Macro expansion/evaluation, native macro execution/lowering, full Crystal compatibility, full source closure, and bootstrap readiness do not follow from these checks.

## Evidence decay and refresh

Grammar or fixture changes require affected focused checks, the full regression suite, and formatting; changes to native or projection boundaries also require their affected guards. Docs-only edits need link review and `git diff --check`.

Rollback the inline-wrapper and macro-declaration parser, scanner, tree guards, semantic/native barriers, and regressions together; preserve unrelated work and historical Pin evidence.
