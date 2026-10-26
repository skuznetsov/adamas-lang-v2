# Common If/Unless Grammar SDD

**Status: IMPLEMENTED (scoped syntax and source contract).** The current
integrated status is summarized under Verification state below. This section
does not establish semantics, full compatibility, native lowering, or bootstrap
readiness.

## Goal and scope

Parse prefix `if` and `unless` as common expression and statement forms across
measured contexts. This slice covers parsing, source-authenticated public-tree
structure, and a narrow existing Proc-consumer projection.

It does not establish semantics, evaluation order, native lowering, full
Crystal compatibility, or S0-to-S3 bootstrap correctness. Pin observations
establish syntax only for their exact fixture bytes.

Crystal 1.21.1 source and its pinned executable are the syntax oracle; their
exact identities are recorded with the current capture in the Bootstrap SDD.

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

9. **Proc consumer projection.** `IfProcConsumerProjection` preserves the
   consumer for an ordinary local `Var` assignment whose value is block-prefix
   If, including its measured pure-expression condition/arm family and direct
   whole-arm nested If form. It is derived from authenticated Assign value
   edges; it is not parser or Proc-body admission authority. The implemented
   prefix If/Unless composition in Proc bodies is scoped in
   [PROC_LITERAL_SDD.md](PROC_LITERAL_SDD.md) and does not broaden this
   assignment-only projection.

   The projection itself grants no membership to postfix If, non-local or
   Assign/OpAssign seeds, Unless/While/Case, indexed writes, transfers, root If,
   or typed `FunctionDef` routes. These are consumer-projection boundaries;
   Proc-body syntax admission follows the authenticated body and expression
   roles described in [PROC_LITERAL_SDD.md](PROC_LITERAL_SDD.md).

10. **Signed bare decimal.** A signed bare-decimal token after an
    operand-introducing keyword retains its full authored sign-and-digit span,
    including `else-2`. Authenticate at the common literal source boundary.
    Reject forged spans that borrow a binary sign or omit an authored unary
    sign. Preserve identifier/value-keyword/block binary signs and caller-owned
    spaced command arguments such as `consume -2`.

11. **Unsupported and malformed forms.** They remain tree-free. Keep
    independent receiver, ReturnWhile, Proc-owner, parameter-default,
    typed-function, and Break/Next restrictions unless a separate measured
    candidate result changes them. A Pin AST alone does not admit a candidate
    context or prove semantics. The suspected `<<-` heredoc phantom-elsif
    witness remains unconfirmed: the lexer recognizes that opener as
    unsupported before ShiftLeft. No parse probe was executed, and other
    heredoc spellings remain unmeasured.

## Falsifiers that still shape the contract

The branch parser accepts zero or more separators after an authentic `else`
marker; malformed `else) 2` remains rejected. A newline after an assignment
operator can make `else` the authored RHS Call, so it is not a missing-RHS
error. Signed bare decimals retain their authored sign-and-digit span, while
the suspected `<<-` heredoc phantom-elsif case is not established because the
lexer rejects that opener before shift parsing. Detailed historical probes and
digests remain in Git history.

## Verification state

For parser changes, the DoD is the focused owner/context regression and pinned
formatter check, followed by one unfiltered pinned suite for the integrated
production changes. Refresh the parse-only capture when parser/validator
behavior, captured input bytes or graph, pinned oracle, or capture tooling
changes; test-expectation or documentation changes with unchanged production
bytes do not require a new capture. The
current integrated status and evidence are linked from the [Bootstrap SDD
current capture](BOOTSTRAP_SDD.md#current-parser-capture-2026-10-26). These
checks do not establish broad Crystal compatibility, semantics, runtime
behavior, native lowering, or bootstrap readiness.

## Rollback and refresh

Rollback only the common-If parser, validator, projection, and directly
supporting spec changes for this increment using Git history. Preserve unrelated
work; do not replace whole files or reset the working tree.
