# Parenthesized receiver calls with `do` blocks

**Status:** implementation passed the focused parser, native, exact-format,
and dynamic-suite checks at baseline HEAD
`5021b26932e0ccf51dd43396a4938b202af8b2e9`. A fresh source-frontier capture
remains pending. This bounded grammar change does not claim full Crystal
compatibility or AST parity.

## Decision and boundary

Admit an ordinary `do ... end` block after a receiver call whose arguments
were explicitly parenthesized (`CallForm::ReceiverParenthesized`). Preserve
the existing `Receiver` form. Add no syntax-node kind, call-form wire value,
or parse status.

One `SyntaxNode#receiver_call_block_owner?` predicate returns true only for a
`Call` whose form is `Receiver` or `ReceiverParenthesized`. The parser arena
and both structural validators use that predicate at their call-block owner
checks. `ParseSession.receiver_call?` remains the existing forwarder. Other
uses of `CallForm#receiver?` retain their existing policy.

The separate childless `Implicit` call exception remains in each consumer.
The expression-slot `allow_call_block` check, shorthand-first rejection, and
one-shot `DirectMethodBodyCallBlockGrant` remain unchanged. In particular,
the grant still belongs only to its matching direct method-body statement;
this predicate does not authorize an implicit call or a nested `loop do`.

The parser publishes the existing `CallWithBlock` shape: exactly one `Call`
and one `Block` child, in that order. The wrapper spans from the call start
through the block end. The call preserves its receiver, argument order, form,
and name span. The block preserves its `do`/`end` spans, parameters, and
ordered body. Existing unique-parent, slot, source-layout, nesting, and parse
budget guards remain active.

Crystal's corresponding AST uses a `Crystal::Call` with `.block` pointing to a
`Crystal::Block`; `Block.call` is the reciprocal identity link. This change is
parser-only. Native lowering continues to reject either a `CallWithBlock`
wrapper or a `Block` root with `UnsupportedSyntax` and no scalar tree. AST
normalization is a separate, unverified boundary.

## Falsifiers and preserved boundaries

The main positive discriminator is an empty explicit argument list:

```crystal
@receiver.work() do |item|
  item
end
```

The same behavior must hold with nonempty arguments and chained receiver
calls, while preserving node identity, child order, wrapper/block spans, and
block-parameter source spans. The predicate's constructed-node domain is
closed: the two admitted call forms are true; every other `CallForm`, a nil
form, and either admitted form on a non-`Call` node are false.

The feature is falsified if a permitted `ReceiverParenthesized` call still
stops at its `do`, or if it admits a parenthesized direct call, a
receiver-shorthand call, a call in the `Case` subject's `allow_call_block ==
false` slot, or an ungranted nested `loop do`. The method-`while` boundary is
unchanged: its parser does not admit a `do` delimiter. Forged child order,
owner reuse, detached blocks, rebound source revisions, and forged call/block
spans remain rejected.

The one-shot direct implicit-call grant is a separate route and must continue
to be consumed only by the call at the matching method-body statement start.
Receiver-shorthand detection remains before slot and call-form admission.
There is no change to parser budgets or implicit grant limits.

## Baseline evidence and limits

The pre-change candidate observation is bound to HEAD
`70c91b203bd852e6ec21c2c81f39cb696e0a7489`, manifest10 SHA
`90954984cd0d69a5eb21682cbdf1b33bc92927ce83d4d72e575005eb3827fbb4`, and
closure `90aea041395fd1c312ad22766af65921971ac4699b2effdd98bc6a0917726bbb`.
It recorded 15 `Complete`, 89 `Unsupported`, and 1 `Rejected` parse results;
these counts are historical inputs, not expected post-change results.
Candidate and Pin inputs were paired by source identity, not filename or
ordinal alone. The four following unchanged source keys had accepted Pin
trees but stopped at the candidate's ordinary `do` frontier:

| Candidate order / Pin ordinal | Source key and old `do` range | Observed call/block form |
| --- | --- | --- |
| 44 / 45 | `block_parameter_parser.cr`, 2720 bytes, `[422,424)` | receiver call `with_scan_decision` and block |
| 56 / 57 | `empty_typed_hash_parser.cr`, 3485 bytes, `[745,747)` | receiver call `with_nesting` and block |
| 57 / 58 | `empty_typed_array_parser.cr`, 3268 bytes, `[803,805)` | receiver call `with_scan_decision` and block; includes a nested call/block link |
| 62 / 63 | `case_parser.cr`, 10627 bytes, `[555,557)` | receiver call `with_nesting` and block |

The exact source SHA-256 values and artifact identities are in the retained
pre-change capture. They are evidence bindings, never parser-admission
constants. A fresh own-source measurement must use a new source manifest and
candidate capture bound to the implementation/schema bytes. Report measured
parse, projection, normalization, and comparison outcomes; a later issue is
advancement only, not `Complete`.

The baseline also contains an unrelated `loop do` frontier at candidate
order 60, which remains unsupported, and a `Rejected` typed-proc-literal row
at order 59. That `ExpectedExpression` diagnostic is not evidence that valid
upstream Crystal syntax is malformed, and this slice must not coerce its
status. Orders 23, 75, 88, and 100 separately stop at applied generic types in
ordinary method annotations such as `Array(SyntaxNode)` and
`Array(Tuple(...))`; those are not generic method type-parameter declarations
and are outside this call-block change.

The baseline behavioral RED used the public parser spec with the empty
parenthesized-call case and observed `Unsupported` at the `do` token, byte
range `[73,75)`, with message `do block requires a receiver call or a direct
implicit method-body call`. The bounded run record is
`5a6c2f350774f81415b7fd7876f3ee27c846b96b303ea421a634f7f6fe6639f1`; its
before/after input snapshots matched. Two earlier scratch attempts failed in
setup (path binding and absolute spec-helper resolution) and provide no
behavioral evidence.

## Verification at the implementation baseline

At HEAD `5021b26932e0ccf51dd43396a4938b202af8b2e9`, exact formatting passed
for the four changed frontend `.cr` files and the new parser and native specs.
The formatter receipt is `eca50abaff85f6950e37f60e7c373d25540c7b28ddc87b047b11f9c5753cccb6`
(2,401 stable inputs; no output or cap event).

The focused parser selection passed 132 examples with no failures, errors, or
pending examples. It included the new spec and existing call-block, ownership,
and receiver-shorthand controls, selected through a private adapter that left
the repository gate's runner, toolchain, limits, and receipt writer unchanged.
Receipt `da9436947dc4da52cb48e7ee6abc0cd78b57e1e2904f3fe87d7f6a6fb5251841`
bound 2,402 inputs and an unchanged HEAD. The native slice passed 35 examples
with no failures, errors, or pending examples; receipt
`9008c6c226de8d3e43a4fdd7458dfab7330299a1eb792249d8a0de30bbd81378` bound
the same 2,402-input snapshot and HEAD. The dynamic suite passed 1,274 examples
across 82 selected specs with no failures, errors, or pending examples;
receipt `3b894e65a36a3f56fa260624fc5089ed7ee21508103df776e80fe9ec82e0eb0b`
bound 2,401 inputs and the same HEAD. These runs had no timeout or output-cap
event. The parser and native runs emitted a non-fatal `ld64.lld` warning about
the absent Crystal build library directory; it did not affect their exit
status.

Two earlier full-suite label collisions stopped during no-clobber setup and
launched no child; they are not test failures or verification credit. The
successful result is the single run recorded above. No fresh all-105
source/candidate/Pin measurement has yet established whether the four old
frontiers advanced, so parser test success is not a whole-source closure
claim.

## Decay and follow-up

Source-frontier evidence decays when parser or schema bytes, source files,
candidate capture, Pin capture, toolchain, or source-key bindings change.
Re-run the reviewed manifest/capture workflow and pair rows by authenticated
source identity. The feature does not establish normalization parity,
execution semantics, lowering support, or full Crystal compatibility.
