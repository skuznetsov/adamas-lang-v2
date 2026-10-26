# Common If/Unless Grammar SDD

**Status: VERIFIED (scoped).** The shared parser, source validators,
compatibility projection, and measured spec migrations passed the focused and
unfiltered pinned suites; the current parse-only capture is stable. Source
closure remains NotReady; this does not establish semantics, full compatibility,
native lowering, or bootstrap readiness.

## Goal and scope

Parse prefix `if` and `unless` as common expression and statement forms across
measured contexts. This slice covers parsing, source-authenticated public-tree
structure, and a narrow existing Proc-consumer projection.

It does not establish semantics, evaluation order, native lowering, full
Crystal compatibility, or S0-to-S3 bootstrap correctness. Pin observations
establish syntax only for their exact fixture bytes.

The grammar authority is materialized Crystal 1.21.1 source and the pinned S0
executable: commit `73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef`; binary SHA-256
`0fbbf5525be2735361d085caddab74fb4bf81d64f76eb99d9d137ff106dcb3b8`.

## Admitted grammar and ownership contracts

1. **Shared prefix production.** `PrefixConditionalParser` composes existing
   condition-expression and arm-statement continuations. The common statement
   sequence parser handles zero, one, or multiple statements per arm. ParserRun
   and assignment-RHS paths use it. Postfix If/Unless remains separate.

2. **Ordinary expression composition.** Prefix conditionals continue through
   the ordinary expression parser. Measured contexts include statement
   position, assignment value, call argument, parenthesized/grouped operand,
   Case subject, nested condition, binary operand after `end`, and a leading
   nominal-method If/Unless followed by `+ 1`. Measured ordinary local
   assignments in conditions are admitted.

   Ordinary non-macro method If/Unless conditions admit authenticated `do`
   `CallWithBlock` bodies when the call is the condition itself, a logical RHS,
   or an assignment RHS. The condition and call wrapper remain expression-only;
   only the block body is admitted through its authenticated owner. This does
   not widen brace-form conditions, macro-condition parsing, compound
   assignment, transfer policy, or other context guards.

3. **Real context authority.** Preserve the enclosing `StatementContext`,
   statement slot, and scoped transfer policy. An If/Unless in an expression
   condition, argument, assignment RHS, or nested expression does not become a
   method body or loop body. Break/Next require an independently authenticated
   method, loop-body, or callback-body owner.

4. **Branches and end spans.** `else` is optional; an empty arm is a
   source-anchored `Nop`. If supports source-linked `elsif`; Unless-elsif and
   bare root `elsif` remain syntax errors. Every parsed prefix conditional
   records its exact closing `end`. An elsif chain uses direct child-2 links
   and one shared closing-end span.

5. **Chain source authority.** The If-chain source index authenticates member
   identity, direct edges, shared end, and prefix-versus-postfix geometry. Keep
   local keyword, branch, separator, span, and topology checks. Do not replace
   the removed owner whitelist with another source-owner table.

6. **Else separators.** After an authentic Else marker, zero or more existing
   separators may precede the body. The ordinary arm parser handles an
   expression or empty arm; no horizontal gap is required. Pin-measured forms
   include `else(2)`, `else-2`, semicolon, comment/newline, spaced expression,
   and empty `else end`. Malformed `else) 2` is rejected.

7. **Public-tree integrity.** Preserve unchanged rebase controls. Reject skipped
   or duplicated chain members, broken child-2 links, borrowed ends,
   prefix/postfix geometry forgeries, overlapping or out-of-order spans, and
   source-inconsistent assignment edges at their specific first guard. Do not
   hide final-seal `ArgumentError` with a broad fallback. A successful seal
   proves only checks it executes.

8. **Assign value boundary.** An Assign value is one expression, not a direct
   ungrouped `Expressions` statement list. Keep the expression-role guard and
   source association. A grouped form is a separate boundary; do not generalize
   the direct-list rule to unmeasured group shapes.

9. **Narrow Proc projection.** `IfProcConsumerProjection` preserves the
   historical consumer for an ordinary local `Var` assignment whose value is
   block-prefix If, including its measured pure-expression condition/arm family
   and direct whole-arm nested If form. It is derived from authenticated Assign
   value edges, not a parser-admission whitelist.

   It grants no membership to postfix If, non-local or Assign/OpAssign seeds,
   Unless/While/Case, indexed writes, transfers, root If, or typed
   `FunctionDef` routes. Preserve independent Proc-body postfix, seed,
   nested-assignment, and transfer refusals.

10. **Signed bare decimal.** A signed bare-decimal token after an
    operand-introducing keyword retains its full authored sign-and-digit span,
    including `else-2`. Authenticate at the common literal source boundary.
    Reject forged spans that borrow a binary sign or omit an authored unary
    sign. Preserve identifier/value-keyword/block binary signs and caller-owned
    spaced command arguments such as `consume -2`.

11. **Unsupported and malformed forms.** They remain tree-free. Keep
    independent receiver, ReturnWhile, Proc, parameter-default, typed-function,
    and Break/Next restrictions unless a separate measured candidate result
    changes them. A Pin AST alone does not admit a candidate context or prove
    semantics. The proposed `<<-` heredoc phantom-elsif witness is not a
    confirmed parser boundary issue: the lexer recognizes that opener as
    unsupported before ShiftLeft. No parse probe was executed, and other
    heredoc spellings remain unmeasured.

## Measured falsifiers and corrections

Packets below are sibling directories under `/opt/mldata_ssd/adamas-v2`.

| Packet directory | Measured result | Receipt / audit SHA-256 |
|---|---|---|
| `common-if-grammar-design-20261020-01` (Pin25) | 22 ASTs, 3 syntax exceptions; used for narrow candidate migrations. | `fb0389893ccc9a32783ccf771bdf5e7ec54fe8239ad640ca59bec7626db3845a` / `6d49418ce45ebdae36b6675c0f845d28415ebff589139d5caaa4acf590fa3078` |
| `common-if-condition-pin-20261020-01` | `if local =\n else\n 0\n end` parsed as Assign with value Call `else`; missing-RHS negative hypothesis refuted. | `faa8439e4b23ad089fd64039c9e4a576542729ccd6b508d51bb8b01720491bc8` / `d0a1676fb441aa320aadd94ac440b5084974f6782b860ded288c2beeca47400f` |
| `common-if-no-gap-else-chain-pin-20261020-02` (chain) | Pin accepted all 8. Earlier candidate completed 5 but raised `ArgumentError` for chains ending in `else(3)`, `else-3`, or empty `else end`; extra separator guard removed. | `e3ac94d947b3808e4f4ab1ee7af74401278846deaa876840edfb4dd173b111c6` / `c0deae58196ad5882bd2aa4d6d35dee5cc2c4f67b247779cf67a6052f0bf0411`; cleanup `c06815f21bf606ada546f2d7bbe3fa0e60f766dfd36e73076c2fe36a42c024f4` |
| `common-if-inline-else-pin-20261020-02` | Pin parsed `else-2` as signed literal and rejected `else) 2`; common numeric source guard and exact diagnostic expectations were corrected. | `3fb74dea816a5899c827bb2d3fa865fbe6d83fa562f3fc15cfee8674620f6bc5` / `fbc1a417b0303d8030af7ff931a185c2f71023af81dc597c7e96771ad40d7e7e` |
| `common-if-no-gap-else-chain-pin-20261020-02` (classvar) | Full 9,300-byte validator source still refuses at `next` under receiver/context policy; separate receiver-free `loop do` witness parses and seals. Keep contexts distinct. | Source `311f0581253c603aa7ae1d9a947e4e3542a4c0f4d47a248e86bbf5ee9db44054`; loop `ab479d085f6ab549c4f99a527d53ce820727659964925d88260d98593a5df541` |

## Verification state

The DoD is a focused owner/context suite, pinned Crystal formatter check, an
unfiltered run of the pinned Crystal `scripts/test.py` suite, and the canonical
parse-only capture. Current suite, capture, source-map, and tool-identity
receipts are linked from the
[Bootstrap SDD current capture](BOOTSTRAP_SDD.md#current-parser-capture-2026-10-26).
The focused suite pairs admitted rows with owner and context refusals. Earlier
Focus08/Full02/Capture02 receipts describe prior source states; their detailed
digests remain in Git history and are not current results. These checks do not
establish broad Crystal compatibility, semantics, runtime behavior, native
lowering, or bootstrap readiness.

## Rollback and refresh

Rollback only the common-If parser, validator, projection, and directly
supporting spec changes for this increment using Git history. Preserve unrelated
work; do not replace whole files or reset the working tree.

Reopen dependent claims if parser/validator source, specs or fixtures, source
profile, Pin compiler/source, runner, or capture inputs change. Refresh the
affected pinned probe or gate with fresh external scratch, rehash exact inputs
before and after, and retain owned-process cleanup evidence. Refresh capture
after any source-roster or compiler-byte change.
