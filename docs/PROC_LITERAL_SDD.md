# Proc literal syntax

**Status:** Single-expression transport, ordered bodies, brace call blocks, do/end bodies, the recorded common Proc-owner routes, and the measured Proc-body `self` value-read forms are verified only within their parser and source-validation scopes. Current aggregate capture status is in [BOOTSTRAP_SDD.md](BOOTSTRAP_SDD.md#current-parser-capture-2026-10-26); nothing here establishes S1/bootstrap completion.

The historical single-expression transport is tied to HEAD `0113bf4c349ad919824adbec0938030d1280873a` and the selected records in [proc-literal-syntax.json](../.landmark/evidence/proc-literal-syntax.json). Ordered-body and brace-call-block evidence came from separate manifest-bound snapshots based on `7876c9dd8ea64097eaba70abc6de279cd3f238b7` and `597ce1ac382af8a66d09d5b5ab7a9d5f2044e016`; those snapshots do not refresh the transport claim.

## Syntax and body

A bounded raw literal has one or more unique ordinary typed parameters and a body. The arrow may be followed by `(` or horizontal whitespace. Parameter types are `Path` or `NilableType(Path)`; spacing before the colon is optional, and spaces or tabs after it are accepted. Defaults, ivars, splat/block formals, trailing commas, comments or line breaks in the parameter list, and nested Proc literals remain outside this measured header grammar.

Typed parameter parsing is single-line. Between `)` and the body opener, only the `do/end` form accepts horizontal trivia, LF/CRLF, or terminated line comments; a brace header accepts horizontal trivia only. The shape validator authenticates the exact `do`/`end` delimiters and inner child boundaries.

`ProcLiteralBody` owns zero or more direct, source-ordered statement refs, without an `Expressions` wrapper or synthetic `Nop`. Newline (including CRLF) and semicolon separate statements; horizontal whitespace and comments are trivia. Same-line adjacent expressions without a separator are invalid. Plain local assignment is permitted and binds after its RHS; fresh local self-initialization (`x = x` before `x` is bound) is rejected.

Proc bodies compose the shared statement and expression grammar, subject to Proc-specific source-layout, ownership, shape, and binding validation. Parenthesized identifier-key named calls are covered by [PROC_BODY_NAMED_CALL_SDD.md](PROC_BODY_NAMED_CALL_SDD.md); Begin/rescue body slots by [PROC_BODY_BEGIN_RESCUE_SDD.md](PROC_BODY_BEGIN_RESCUE_SDD.md). MultiAssign owner limits are defined by [COMMON_MULTI_ASSIGN_GRAMMAR_SDD.md](COMMON_MULTI_ASSIGN_GRAMMAR_SDD.md). The shared [COMPOSITIONAL_GRAMMAR_SDD.md](COMPOSITIONAL_GRAMMAR_SDD.md) records receiver shorthand, index reads/writes, and syntax-only transfer forms. These scoped routes do not imply arbitrary Proc ancestry or semantic legality.

MultiAssign remains limited to its authenticated statement-owner routes and does not admit a Proc body as an owner. Direct `If` statements and implicit Proc rescue syntax remain unsupported; nested Proc literals and declaration forms without a supported body owner remain outside the current scope. Expression syntax for `Return`, `Break`, and `Next` does not establish semantic target legality; native execution remains unsupported.

## Ownership and binding

The parser reuses shared statement/expression machinery under an explicit Proc context and body slot. An ordered binding walk authenticates source-owned names and refs, processes assignment RHS before its target, and distinguishes bound `Var` from childless implicit `Call`. Proc parameters shadow in the body; body locals and parameters do not escape, and the outer map is restored in `ensure`.

Recorded owner routes include root expressions, source-authenticated nominal/function body placements, and validated ordinary-expression parents such as call receivers, named-argument values, conditional branches, and return payloads. A Proc body may contain a brace `CallWithBlock` expression on the narrow route in [PROC_BODY_CALL_BLOCK_SDD.md](PROC_BODY_CALL_BLOCK_SDD.md); a `ProcLiteral` beneath a `Block` or `CallWithBlock` remains unsupported. Begin/rescue composition is bounded by [PROC_BODY_BEGIN_RESCUE_SDD.md](PROC_BODY_BEGIN_RESCUE_SDD.md). A direct typed Proc literal may also occupy a source-ordered statement in an ordinary module/class/struct body; this does not widen declaration initializers or nested-Proc ownership.

## Proc-body `self` value read

Within an otherwise admitted Proc body in a receiver-free instance method, the measured standalone `self` expression and final call-argument `self` are source-located `Var("self")` nodes with exact source spans. Rebinding the validated tree against same-length source that changes the `self` token is rejected. This admits only those value-read shapes; it adds no binding or owner route and does not widen Proc formals, block-parameter defaults, assignment targets, or binding lifetime. Pin syntax evidence is in `/opt/mldata_ssd/adamas-v2/proc-self-read-pin-20261026-01/`; candidate assertions are in [proc_body_statement_spec.cr](../spec/frontend/proc_body_statement_spec.cr). See [BOOTSTRAP_SDD.md](BOOTSTRAP_SDD.md#current-parser-capture-2026-10-26) for the current full-gate and source-capture status.

## Non-claims

The selected historical v4 reader evidence does not establish deserialization, round-trip equality, or parity for current multi-statement bodies. Native compilation remains refusal-only for Proc syntax: `UnsupportedSyntax`, no executable/program, output destination, or staging artifacts. No lowering, execution, inference, closure-capture, type-checking, full Crystal/stdlib compatibility, current whole-source AST parity, LSP, or S1/bootstrap claim follows. Refresh these scoped claims when parser, shape/owner/binding validators, specs, runner, or pinned toolchain changes.
