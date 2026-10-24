# Begin/ensure and Yield syntax

## Current Yield-expression contract

**VERIFIED within the bounded common-expression parser, exact Yield source/shape and Proc-binding,
regression, and native-refusal scope; root's independent audit returned ROBUST.** The current
focused raw run passed 67 examples with zero failures/errors/pending; see the
[focused stdout](/opt/mldata_ssd/adamas-v2/common-yield-final-focus-20261024-01/run-04/stdout.log)
(SHA-256 `e6be42977bd90de50b757733540291df595e3f3e14ddc28117aec8b6f9577d14`). The root-audited
full-02 gate passed 3,817 examples with zero failures/errors/pending, and format-all-02 passed all
15 changed Crystal files. It used filtered base `158c75fe6d46b8de7e719d0b127322452f9fdf9d` plus 16
frozen overlays across 2,599 unchanged inputs. The [full receipt](/opt/mldata_ssd/adamas-v2/common-yield-expression-integration-20261024-02/runs/full-02/receipt.json)
(SHA-256 `b6665233512962a6e0cde65cbfc34ca47629b18f82a021de9ab6eeda48ce4e4a`) and [format receipt](/opt/mldata_ssd/adamas-v2/common-yield-expression-integration-20261024-02/format-all-02/receipt.json)
(SHA-256 `8135ed93d3fa10ccde500d25456b5c47c7b551005f6808ad2545b08dc57eb842`) retain commands, inputs,
and raw-log bindings. The [root post-execution audit](/opt/mldata_ssd/adamas-v2/common-yield-expression-integration-20261024-02/root-post-execution-audit.json)
has SHA-256 `2735364b090d6dc7e26101e57ca4b46ca0e8a110f45d5da0dad30de14e900b05`.

Yield is dispatched through the common expression atom path. The represented form is a bare
`yield` keyword or an immediately adjacent parenthesized list of positional expressions. It composes
with ordinary expression precedence and nesting; measured continuations include postfix `if` and
`unless`, logical operators, receiver/index access, and spaced infix `+`, `-`, and `*`. Tight
command-adjacent `+`, `-`, `*`, and `&` controls are kept distinct from spaced infix parsing; the
focused spec also checks postfix `if` and a prefix `if` inside a parenthesized Yield argument. Yield
does not create a callable context or prove that a runtime target exists. Proc body ownership
traverses authenticated Yield nodes through its existing expression-child walk; this is structural
syntax admission, not a callable-legality grant.

For `yield(args...)`, the Yield node owns the full byte extent from the `yield` keyword through the
closing `)`, records the keyword as its header span and the `)` as its end span, and stores argument
expressions as ordered children. `yield()` is the zero-child form. The shared Yield source check
pairs every represented Yield header with exactly one code-scope `yield` token and rejects unmatched,
duplicated, or donated keyword occurrences. The shape checks authenticate the delimiter spans,
whole expression extent, child order, and argument edges; a Yield token alone cannot donate or hide
payload children.

The current positional argument boundary includes nested expressions, nested Yield, comments and
newlines inside delimiters, and trailing commas. Command form (`yield value`), named, splat, block,
and `with ... yield` argument forms remain outside this representation and are tree-free
`Unsupported` in the measured controls. Malformed delimiters remain parser rejections. These are
syntax and tree-authentication rules only; callable legality, return-target semantics, and native
lowering remain later consumer responsibilities. The native consumer guard continues to refuse
parsed Yield without producing artifacts.

The focused run includes root, free-method, and typed-Proc positional Yield witnesses. The typed
Proc case exposed a missing child-walk case in Proc body ownership; it now passes after the shared
walker was taught to recurse through Yield children. Native guards parse a root Yield and a selected
require-backed `::Int32` helper as `Complete`, then refuse lowering with `UnsupportedSyntax` and no
artifact/staging output. Native Yield lowering remains unsupported. The earlier full-01 result
(3,815 examples, one stale root-callback expectation, and one real command-Yield classification
error where `pointerof(yield value)` reached `ExpectedRightParen` instead of tree-free `Unsupported`)
is retained as historical. The latter was corrected by the shared early-Unsupported path; full-02
above is the current integrated result. No callback execution, general Crystal compatibility, full
source closure, or S1/bootstrap is claimed.

Refresh after changes to shared expression grammar, Yield source indexing or shape/owner validation,
Proc traversal, native dispatch, relevant specs, Pin, or the validated input set. If source
authentication fails, roll back the shared Yield admission together with its ownership route and
retain native refusal until the source boundary is restored.

## Historical baseline: Begin/ensure and bare Yield implementation

The contract in the sections below records the earlier bare-Yield slice. Its direct-method/body-slot
Yield admission and zero-argument-only restrictions are superseded by the current Yield-expression
contract above. The Begin/rescue/ensure family, its source ownership rules, and its historical test
receipts remain useful context; they do not narrow the current common Yield atom.

The historical verification claim is scoped to its original bounded parser/source/shape/owner slice;
it does not establish full Crystal compatibility, runtime behavior, or bootstrap completion.

## Trigger and boundary

The bounded CompileSession probe at source base `879f9f4` reported bare `yield` at pinned Crystal
`source/src/sync/mutex.cr:31`, bytes `[886, 891)`, as the first pinned-source diagnostic. This
locates a useful next frontier; it does not establish parser coverage or a cause for the remaining
source refusals. In the current Adamas parser,
[`BeginRescueParser`](../src/adamas_v2/frontend/begin_rescue_parser.cr) requires a rescue arm, and
[`ExpressionParser`](../src/adamas_v2/frontend/expression_parser.cr) does not admit `yield` as an
atom.

A bounded Pin 1.21.1 parser probe covered 17 fixtures: 13 parsed and 4 ended in natural
`SyntaxException`, with no adapter errors. The selected AST projection confirms bare `yield` parses
both in `Mutex#synchronize` with an implicit block and in an ordinary method without a block formal.
Pin also accepts multiple-statement, empty, plain-begin, and mixed rescue/else/ensure forms; those
forms are not all admitted by this slice. This is parser-only evidence, not runtime behavior or full
AST parity. The report is
[`pin-begin-ensure-yield.json`](/opt/mldata_ssd/adamas-v2/begin-ensure-yield-20261018-01/pin-oracle/reports/pin-begin-ensure-yield.json)
(SHA-256 `05f7289db49a6ad5d4f618c34b51af5b42d281b9ad593502b8cf434f05b0faf7`); root verified its
raw stream and receipt.

The focused preimplementation RED at base HEAD `1163ddc` ran 7 examples with 4 intended failures,
0 errors, and 0 pending. Its retained report is
[`red-focused-spec.json`](/opt/mldata_ssd/adamas-v2/begin-ensure-yield-20261018-01/verification-red-01/reports/red-focused-spec.json)
(SHA-256 `991b774109fd5ad5e1db887249b59b505d7ca9dd6c8e9a900359067ed7ea1698`). This is the
preimplementation discriminator, not a completion claim. The separate step-result receipt has
SHA-256 `0651b92a8c3c0401e5b73f1f6f72968eab86337d5ba54ed8554b9ca09ef5b100`.

The implemented addition is a bare, zero-argument `yield` statement and a direct method-body form
`begin <protected body> ensure <ensure body> end`. Yield is admitted both as a direct method-body
statement and as a direct statement in the authenticated protected or ensure body. The positive
proof must include multiple statements in both bodies, including the measured ordinary
calls/assignments and Yield. This does not promise that every existing expression kind composes
transparently through the new body nodes: specialized owner validators remain authoritative and may
refuse other families, including generic applications. Preserve all currently admitted rescue-only
forms and their ownership and binding behavior. This slice does not add rescue/ensure composition
unless a separate source-derived design establishes it.

The anonymous typed block parameter `& : -> _` was implemented in commit `0c023da` and exercised by
GREEN06. This slice does not claim a fresh parse of `Mutex#synchronize` or the wider stdlib.

This is syntax and source/owner validation only. It does not implement callback invocation,
exception cleanup semantics, ensure execution order, native support, or S1.

## Implemented admission and refusal boundary

- Admit `yield` with no arguments only as a complete direct statement in the authorized method-body
  slot or in the authenticated protected/ensure body. Keep its exact keyword span and prove the
  no-argument boundary; do not reinterpret it as an ordinary call or admit command, parenthesized,
  named, splat, block, or receiver-qualified forms.
- Admit a complete direct-method-body `begin` with a nonempty protected body, one `ensure` arm with
  a nonempty body, and the matching `end`. The body grammar admits one or more statements, including
  direct zero-argument `yield` statements, and is not limited to one statement or one witness
  spelling. Preserve source order and each body's existing binding context; other statement families
  compose only where their existing owner validators allow them.
- Leave existing rescue-only forms unchanged. Nested or grouped Begin, Begin in assignment RHS,
  callback/Proc owners, method arguments/defaults, condition/value positions, multiple `ensure`
  arms, and newly composed rescue-plus-ensure forms are outside this slice unless separately
  measured and authorized.
- Empty protected/ensure bodies are valid Crystal syntax but are outside this nonempty-body
  slice; classify them as `Unsupported` if the existing parser can identify them as syntactically
  valid. More generally, use existing typed parser outcomes: syntactically valid excluded forms are
  tree-free `Unsupported`; claim `Rejected` only for malformed cases whose behavior is established
  by focused evidence. Do not promise new issue codes or status classifications without probes.

Append the `Yield`, `BeginEnsure`, and `EnsureArm` node kinds. `Yield` is an exact keyword leaf with
no binding and no block-formal requirement. `BeginEnsure` has ordered children
`[protected_body, EnsureArm]`; the arm owns the cleanup body. Either body is represented by its
single statement or an ordered `Expressions` sequence. Preserve the existing `BeginRescue` shape
and owner routes.

A small one-pass `BeginBodyFamilyParser` owns direct-method `begin` dispatch. It consumes an ordinary
statement sequence once and stops at lexer-owned `rescue`, `ensure`, or `end` tokens. The ensure
route constructs the separate `BeginEnsure`/`EnsureArm` shape. The rescue route requires one
protected node and calls the extracted existing `BeginRescue` completion at its current cursor;
it does not reparse the protected body and retains the existing single-expression,
`Unless(Return)`, nested-call-block, and other owner checks. Existing assignment-RHS routes remain
unchanged. Both new body boundaries require a real LF, CRLF, or semicolon separator before
`ensure`/`end`; trivia alone does not separate statements. Keep the existing Begin/rescue source
inventory authoritative for every real `begin` token.

This slice adds no V5 transport, HIR, or native admission. Existing V5 closed-kind guards remain
authoritative (source audit; the current epoch already refuses prior drift). Generic schema1 encoding
is a separate format; no universal serializer-rejection claim is made. Do not broaden generic
expression or Begin ownership merely to make this route parse.

## Required source and owner proof

The parser must authenticate the exact `yield` token, its zero-argument boundary, and its authorized
direct statement slot before publishing a tree. The Begin/ensure route must authenticate the
`begin`, `ensure`, and matching `end` tokens; nonempty ordered protected/ensure bodies; exact body
edges; and source separators between the header, statements, arm boundary, and end. LF, CRLF, or
semicolon separators establish statement boundaries; horizontal whitespace and comments are trivia
and cannot substitute for a separator. The source-owner route must account for every real `begin`
token across the existing rescue family and the new ensure family through
`BeginRescueSourceIndex`; the new route must not bypass or duplicate that inventory. Existing
rescue source/owner proofs must continue to govern rescue-only trees.

Completed-tree validation must reject a forged Yield or Begin/ensure edge moved under an expression,
argument, callback, assignment RHS, control condition/body, or a different method. It must also
reject donated `begin`/`yield`/`ensure`/`end` spellings from comments, strings, or longer identifiers;
mismatched keyword spans; omitted or reordered body children; and a forged separator made only from
trivia. Parser-only refusal is not sufficient for a structurally constructed tree. The one-pass
parser must also prove it accounts for each real `begin` in the existing source inventory without
reparsing or bypassing rescue validation.

## Implementation and verification sequence

1. The focused public-parser suite exercises direct zero-argument Yield and direct
   Begin/protected/ensure/end, with multiple ordinary statements in each body and Yield in both
   protected and ensure bodies. It preserves existing Begin/rescue controls and includes tree-free
   refusals and immutable-tree falsifiers for wrong owner, token, child order, and separator.
2. The implementation uses one-pass dispatch and append-only representation. Roll back the new
   family route and shared source inventory together if any existing rescue, binding, or artifact
   guard changes.
3. Run the preservation command
   `crystal spec --error-trace spec/frontend/begin_ensure_yield_spec.cr spec/frontend/begin_rescue_expression_spec.cr spec/frontend/begin_rescue_ownership_spec.cr spec/frontend/proc_body_begin_rescue_spec.cr`
   with the pinned S0 toolchain, format changed Crystal files, then run the full explicit repository
   spec suite. Expected signals are natural exit 0 with zero failures/errors/pending for focused and
   full, and formatter exit 0. Keep HOME, TMPDIR, Crystal cache, and build output on the external
   SSD; retain bounded receipts/raw streams and remove only completed, receipt-owned temporary
   environments after lifecycle checks.

At base HEAD `1163ddc6d13c558d8d8ee0417c14e029b743181c` plus the frozen feature worktree inputs,
GREEN03 passed formatting on 19 Crystal files, the focused suite at 49 examples, and the full suite
at 191 specs / 2,351 examples; all reported zero failures, errors, and pending examples. The
401-row declared-input digest is
`7d66f385eacf8931a1fa40e54da12e34085726b238bac98447968539488125ec`; it is a declared-input
census, not process-read closure. The [full report](/opt/mldata_ssd/adamas-v2/begin-ensure-yield-20261018-01/verification-green-03/reports/full-spec.json)
(SHA-256 `deefb427b2e19d2fd26c760caccb062e2dd079bdc64c4ef8ac77742853729384`), [full receipt](/opt/mldata_ssd/adamas-v2/begin-ensure-yield-20261018-01/verification-green-03/steps/full-spec/step-result.json)
(SHA-256 `80563833d1e91ecb19e253fce26a6035b7e9728b21720c95d3c60130935a269c`), [focused receipt](/opt/mldata_ssd/adamas-v2/begin-ensure-yield-20261018-01/verification-green-03/steps/green-focused-spec/step-result.json)
(SHA-256 `b314e305eadc3265f50fefd3780056bb2be90a23e94cfed6c8c7038ee1fc46da`), and [format receipt](/opt/mldata_ssd/adamas-v2/begin-ensure-yield-20261018-01/verification-green-03/steps/green-format-check/step-result.json)
(SHA-256 `afe7ae04e88dae38b8740a29c95f2dc165c9cd5b25ce1d7c04c6caaa40f66b38`) identify the run.
Root's adversary review was ROBUST within the stated bounded syntax/source/shape/owner scope.
Earlier RED and Pin evidence above remain historical; the GREEN02 full run's sole failure was an
expected-header diagnostic mismatch, corrected in the spec without changing production refusal.
Evidence decays when the parser, source-owner validators, relevant consumers, declared inputs, or
pinned toolchain changes; refresh the focused, preservation, format, and full checks then.
