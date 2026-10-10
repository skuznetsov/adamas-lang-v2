# Receiver-brace blocks in postfix control conditions

**Implementation status: VERIFIED within the bounded parser, immutable-tree ownership, source-span projection, strict-v4 wire, and native-refusal slice.** Runtime callback execution, S1/bootstrap progress, whole-source closure, and general Crystal compatibility are not established. **Document status: post-run specification rewrite.** The test-time document hashes are retained below and in the evidence packet, but a bounded public-trace recovery did not recover byte-identical test-time documents. This text is a detailed description of the frozen implementation and does not change the tested code state.

## Problem and boundary

The parser previously stopped on a receiver call followed by a brace block when that call was the complete condition of a postfix `if` or `unless`, for example:

```crystal
return false unless items.any? { |byte| byte.zero? }
```

This SDD admits only that postfix-condition corridor. It does not define general `{ ... }` blocks or change the existing `do ... end` route. The executable scalar backend recognizes these trees as syntax but refuses to lower them.

The retained evidence contains three source-bound Pin full-AST comparisons: one postfix `if`, one postfix `unless`, and the isolated DecimalInt64 HexUInt8 range condition. The DecimalInt64 comparison is a measured source witness for the narrow body predicate below; it does not make the class, method, filename, or literal values a whitelist.

## Admitted syntax

The source form is a modifier control with a receiver-call brace block as the whole condition:

```text
modifier-statement ::= existing-method-statement ("if" | "unless") condition
condition          ::= receiver-call brace-block
brace-block        ::= "{" hspace "|" hspace identifier hspace "|" hspace body hspace "}"
body               ::= existing-expression-grammar Call
                     | range-and
range-and          ::= parameter ">=" HexUInt8Literal "&&" parameter "<=" HexUInt8Literal
```

This notation describes the admitted shape, not a new general grammar for arbitrary block bodies. The brace header has exactly one simple identifier parameter. The body is one expression, remains on the same physical line as its opening brace, and is followed by the matching authored `}` on that line. Empty bodies, multiple statements, and nested callback bodies are outside the slice.

An ordinary `Call` body uses the existing expression parser and validator. Its descendant tree may not contain `Block` or `CallWithBlock`. `ShorthandBlock` is also excluded: `ParseSession.receiver_shorthand_context_active?` requires `@call_block_depth == 0` (`src/adamas_v2/frontend/parse_session.cr:299`), so a direct-method-body shorthand context opened by the parser (`parser.cr:297`) does not leak into this callback, and the existing shorthand-block owner validator remains active for the completed tree. The Python source-wire helper independently rejects a ShorthandBlock descendant.

The sole additional body form is one `And` node with exactly two ordered operator Calls: `>=` first, then `<=`. Each left operand is a `Var` named by the one declared Block parameter, and its own source span must spell that same identifier. This is source/AST spelling identity, not semantic name resolution or a type-checking claim. Each right operand is a `NumberLiteral` carrying the existing `HexUInt8` payload. Its immutable-tree spelling is exactly `0[xX][0-9A-Fa-f]+_u8`, with no internal underscores, and its payload is in the range 0–255. Decimal `u8`, another integer kind, another operator order, a mismatched Var, or a third `And` arm is rejected.

No name, receiver, method, class, or numeric-value whitelist is used. The renamed receiver/parameter and `0x11_u8` / `0xe7_u8` test demonstrates that the predicate is structural and source-bound rather than tied to DecimalInt64's text.

## Syntax tree and source ownership

The existing immutable AST corridor is preserved:

```text
postfix If/Unless
  child 0: CallWithBlock                    # complete condition
    child 0: Call                           # direct receiver Call
    child 1: Block                          # callback
      child 0: one body expression
      block_parameters: one simple parameter
      header_span: authored `|parameter|`
      span: opening `{` through matching `}`
      end_span: exact authored `}`
  child 1: existing then statement
  child 2: zero-width Nop at condition end # no explicit else
  end_span: absent                          # postfix form
```

The CallWithBlock span covers the receiver Call and Block through the closing brace. The Call has one receiver child, a source-matched name span, and the existing `CallForm::Receiver`. The control's `If` or `Unless` kind, condition span, then statement, Nop point, and absence of a final `end_span` are checked against the source-derived facts. These are exact edge and span requirements, not caller-provided membership claims.

The accepted statement ancestry is deliberately narrow. After all arena references, spans, metadata, parent counts, reachability, node shapes, and existing owner validators pass, the final receiver-brace owner walks the control's statement parents. It admits direct MethodBody statements and the existing statement corridors through `Expressions`, an If/Unless then arm, an actual explicit-else arm, a source-authenticated linked elsif child-2 edge, a While body, or validated Case/When/Else statement arms. The walk must reach an authenticated nominal `MethodDef` / `MethodBody` owner. It refuses top-level or detached trees, expression-slot placement, `FunDef`/Proc ownership, and a route through an enclosing `Block` or `CallWithBlock`.

The linked elsif allowance uses the independently derived If-chain source index and its source-linked child-2 relation; equal mutable end spans alone do not authorize the edge. Existing Case-arm ownership remains in force. Case-in-elsif is candidate-only coverage: no Pin parity claim is made for that control.

Before any helper reads source bytes, `SyntaxTreeValidator` validates every node and metadata span (`syntax_tree_validator.cr:26-40`). Generic topology and shape checks then run, followed by the existing owners. The final receiver-brace owner runs after the If-chain owner and returns the validated control, CallWithBlock, and Block member refs. `SyntaxTree` stores only those derived refs and exposes a read-only membership query; there is no public constructor argument or mutable retained member list (`syntax_tree.cr:13-18,39-42`).

## Source-first evidence and transport

`ReceiverBracePostfixControlSourceIndex` scans source bytes without using candidate node kinds, names, edges, or spans. It identifies authored postfix `if`/`unless` tokens and derives keyword, condition, receiver, method-name, brace, header, parameter, and trimmed body byte ranges plus the matched closing brace. The scanner skips quoted strings/chars and comments while pairing braces, and excludes member/scope-qualified keywords and identifier suffixes such as `if?` or `end!`. It is a bounded source-family detector, not a full Crystal lexer or general parser.

The immutable owner reconciles those facts with the exact `If/Unless -> CallWithBlock -> [Call, Block]` edges, Call/Var source spellings, parameter metadata, And operators and literals, source spans, and admitted nominal-method ancestry. Missing, retagged, reparented, detached, or forged source geometry cannot inherit a grant from a parser selector. Generic Call shape validation remains responsible for the ordinary Call-name/layout invariant; the receiver owner additionally checks all Var spellings below the condition Call and body Call. The Python checker independently validates the corresponding complete source-bound Call/Var subtree.

The candidate wire guard is unconditional: `tools/candidate/source_closure_candidate_tree/wire.py` calls `validate_receiver_brace_control_wire` from `tools/candidate/source_closure_candidate_tree/receiver_brace_control_validation.py` whenever source bytes are available. Source discovery precedes selector projection, so removing or retagging the candidate family cannot hide an authored supported form. It rejects malformed selected trees and refuses an authored supported source when no declared selector covers it. Quoted braces, comments, hashes/collections, Proc syntax, ordinary braces, and receiver/member keyword lookalikes are decoys, not discoveries.

The retained projection uses the explicit selector tuple `profile=source-span`, `def_field_schema=call-block-full-ast-v1`, `ast_field_schema=generic-types-v2`, `block_parameter_schema=call-block-params-v1`, and `block_ast_schema=source-span-full-ast-block-v1`. It projects the selected full AST and Block parameter metadata; it does not add an AST field, enum member, or v4 top-level key. The v4 `coverage_sources` roster is refreshed to bind the new helper. v1–v3 remain byte-identical, and current-v4 non-coverage keys, enum domains, profiles, and caps remain unchanged. Synthetic caller-bound envelopes test transport validation only; they are not verifier-produced corpus provenance.

## Admission, refusal, and preserved behavior

| Surface | Contract | Observable boundary |
| --- | --- | --- |
| Postfix If/Unless condition in an admitted nominal MethodBody corridor | Direct receiver Call plus one simple-parameter brace Block; body is one ordinary Call or the bounded ordered range And | Parser publishes a Complete tree only after immutable source, shape, and owner validation |
| Bounded And body | Exactly `And( Call(Var(parameter), HexUInt8) >=, Call(Var(parameter), HexUInt8) <= )` | Wrong spelling binding, literal kind/range/spelling, operators/order, or arity is refused |
| Top-level, prefix control, active callback, argument/default/RHS, Proc/hash/collection, non-receiver, multiline, empty, multi-statement, or nested callback shape | Outside this grammar slice | Parse returns Unsupported without publishing a tree for covered source refusals; immutable forged trees fail ownership/shape validation |
| ParenthesizedDirect assignment brace | Existing assignment-RHS owner and one-Call body policy | The postfix-Receiver exception does not exempt it; the old assignment And body remains Unsupported |
| General `do/end` call blocks | Existing route and ownership | Unchanged; a postfix receiver brace nested inside an active `do/end` callback is refused |
| If/elsif chains | Existing bounded source-linked chain rules | Preserved; the new owner uses the authenticated chain edge only as statement ancestry |
| Case under existing block-control If | Existing historical projector/owner policy | Case26 remains 11 Complete / 13 Unsupported / 2 Rejected; no new Case-under-elsif Pin parity claim |
| Native scalar lowering | No lowering of any sealed receiver-brace control member, wrapper, or Block | `UnsupportedSyntax`, message `postfix receiver brace conditions are outside the native scalar slice`; compilation publishes no artifact |

The postfix condition is a parser feature only. It does not define callback execution, change evaluation order, introduce variable scope resolution, infer a block result type, or widen native scalar lowering.

## Evidence and claim scope

The integrated record is `/private/tmp/adamas-v2-receiver-brace-integrated-review-20261010-01/execution-03/record.json`, SHA-256 `9d4f90c511c5592c0f863b0c64ac8e5ec5d39558b5cde3705813043baf13d5e6`. Root's independent review is `/private/tmp/adamas-v2-receiver-brace-postfix-root-review-20261010-01.json`, SHA-256 `e23ed14061ab75a9390f298634a9f667e775f63c72c53edb55122eb5b2c7a14f` (211,594 bytes), with a ROBUST verdict within the bounded claim. The root review checked 2,859 live input identities, 36 retained streams, source/schema bindings, and the preserved legacy boundaries.

Execution 03 passed 18/18 gates. The focused receiver-brace set passed 20 examples; the retained elsif set passed 29; the full Adamas v2 public Crystal-language spec roster passed 1,569 examples with zero failures, errors, or pending examples. This is not the upstream Crystal compiler or stdlib test suite. The Case26 status matrix remained 11 Complete / 13 Unsupported / 2 Rejected.

Three retained fixture pairs bind 69 Pin AST nodes to 93 candidate refs:

| Fixture | Source bytes and SHA-256 | Retained Pin JSON SHA-256 |
| --- | --- | --- |
| `receiver_brace_postfix_unless.cr` | 147; `4a9848d1e537d29337a5591e862150c705cb6cfdb0803d2f3c9ae0dda13cc100` | `a6c442f480ce21f9f95b0f134478091bbd065f96f352b4f7c4093b5000a4ac62` |
| `receiver_brace_postfix_if.cr` | 139; `3a48960a7a62919730b56d3a37684dbd4891ff9133bb926e3332800e70b649e8` | `a4f7b0c107e7e1cbe79a54a14eb4ff148b345c456f8207f36bd9192bf6df6745` |
| `receiver_brace_decimal_i64_inspect.cr` | 362; `5257d0378d656917a564e554cc17761d2919fe924f38de59b5dc029fefcee315` | `ac416a53777c6c76d914d857f01b7106f676a3365fcce76d320d4d7cf054f3ef` |

Those JSON files reuse previously successful source-bound Pin stdout captures. Reserved labels 80–82 were not executed. The checker processed 226 inputs, including 49 public negative artifacts and 3 valid baselines; a separate 22-node synthetic shorthand negative is not included in the 49. Six unique scanner decoys were each checked three times, for 18 invocations.

The execution-03 input snapshot retains the test-time SDD and plan hashes: SDD `9531b4cec10f98f92431b87b4175835a36fe1cbbd2328fe48bb323e8ff85dfc0` and plan `00772371225bad0272e8acc9e9be03732f9cc2821965b649be0711c52be5d3a3`. The exact bodies were not recovered in the bounded trace attempt. These detailed current documents are post-run specification rewrites; their new bytes were not part of execution 03. Root independently verified after the close that all 1,041 executable/source/test/tool inputs remained byte-identical. The evidence index binds the current post-run document hashes separately from the executed input snapshot.

Attempts 01 and 02 are superseded failures, not evidence of passing behavior: attempt 01 (`f288420e9cb06f4eb7683ea315810132a260f35b370417e6d2dfde82940a774f`) stopped at a missing projection forwarder for `receiver_brace_fact`; attempt 02 (`1823819ce294eea7c7f250d86d28e289e75f1305f72196bf67a2fe34c7960cd9`) stopped because the candidate envelope omitted `source`. Execution 03 is the passing gate.

## Explicit non-claims and decay

This evidence does not establish runtime block semantics, native lowering, S1 or bootstrap completion, a clean-HEAD source census, full-source AST parity, verifier-produced corpus provenance, type checking, LSP readiness, or general Crystal compatibility. The tested tree was a feature worktree based on `ac9ec98bce5c814591c80ec25453dae79f907ea6`; it was not a post-feature clean-HEAD corpus run.

The DecimalInt64 assignment-RHS `if` at the historical source snapshot's bytes `[2484,2486)` is only a measured next parser stop. It is not a current-source stop, accepted syntax, parity result, or selected next frontier. Select the next language slice only after a fresh clean-HEAD source census and source/AST evidence.

Any change to covered source, fixture bytes, parser, source index, body/owner validator, projection, wire helper, schema bindings, selectors, compiler, or path resolution invalidates this evidence. Refresh by preparing a new exclusive no-clobber wrapper and output directory, recomputing the input snapshot and source bindings, rerunning the applicable bounded gates, and obtaining independent artifact/schema review. Never reuse the consumed execution-03 output path or treat the evidence packet as proof by itself. The current packet is `.landmark/evidence/receiver-brace-postfix-control.json`.
