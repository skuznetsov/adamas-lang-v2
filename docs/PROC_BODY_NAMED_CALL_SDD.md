# Source-authenticated named calls in typed Proc bodies

**Status: VERIFIED within the focused syntax, ownership, and binding scope below.**
This route admits parenthesized identifier-key named calls as expressions in an
already admitted ordinary `ProcLiteralBody`. It adds no call execution,
overload resolution, type checking, or native support.

## Admitted route

Named calls compose through the existing Proc-body expression and statement
grammar, including prefix `if`/`unless` branches, local assignment values,
rescue arms, array elements, and authenticated `do`/`end` callback bodies. The
call remains in its original expression or callback slot; named arguments are
children of their immediate call. Direct and relative-receiver parenthesized calls are
admitted. Receiver `do`/`end` blocks use the shared CallBlock route.

## Source and owner guards

The ordinary Proc owner walk admits the expression structure; it does not
authenticate named-call bytes by ancestry. The named-call source validator
continues to require an immediate `ParenthesizedDirect` or
`ReceiverParenthesized` call parent, the correct argument slot, source-matched
key/colon/value spans, order, and occurrence. Receiver calls keep their
receiver slot; absolute-Path receivers remain refused. Proc binding replay
continues to validate local reads and callback bindings.

Named calls attached through brace blocks remain refused by the shared brace
CallBlock policy. Forged, reordered, transplanted, malformed, and wrong-owner
named-argument nodes remain guarded by the source and tree validators. This
change does not widen other call forms or the Proc-body owner boundary.

The [named-call regressions](../spec/frontend/proc_body_named_call_spec.cr)
and [rescue-arm regression](../spec/frontend/proc_body_begin_rescue_spec.cr)
cover the composed routes and preserved guards. The [focused pinned run](</opt/mldata_ssd/adamas-v2/proc-named-call-focused-20261026-01/stdout.raw>)
passed 93 examples across the Proc-body named-call, named-call ownership,
CallBlock, and receiver-owner specs. It does not establish call semantics or
native behavior. Refresh these checks when the parser, source ownership,
binding, or pinned toolchain changes. Current integrated capture status lives
in [BOOTSTRAP_SDD.md](BOOTSTRAP_SDD.md#current-parser-capture-2026-10-26).
