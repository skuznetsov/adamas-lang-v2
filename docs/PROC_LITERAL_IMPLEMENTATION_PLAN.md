# Proc literal implementation plan

**Status: VERIFIED for the historical single-expression implementation and the separately gated ordered-body parser slice.** Historical evidence remains precommit and based on HEAD `0113bf4c349ad919824adbec0938030d1280873a`; the ordered-body implementation was checked in a separate manifest-bound working tree based on HEAD `7876c9dd8ea64097eaba70abc6de279cd3f238b7`. Neither record is a clean-commit receipt.

## Completed work and checks

The parser, source-shape validation, temporary binding scope, owner validation, native refusal, and candidate v4 structural transport are implemented. The API-only preimplementation RED measured two `Complete` expectation failures and printed `expected an expression after -`; the raw output does not establish issue status or span.

The final gates passed:

| Gate | Result | Record | Input snapshot |
| --- | --- | --- | --- |
| Format48, exact 20-path `--check` | exit 0 | `4545b456c7abd1584690e2df8c3a7c63dfe16af26741765d55edd27ad82b6a5e` | 2,461 inputs, `890f4904ae895f464c8026e4402e2b3d63b8adabff81f0815ba3b808c77d499e` |
| Focus06, four Proc specs | 28 examples; 0 failures/errors/pending | `786f62b3cdde43d729583ea98d729876d8246cdf0d24ff801b3934407b2e3f47` | 2,460 inputs, `531aca34d6d24fd2f181ad75693e329033db41dc0ff8552a982b91bd838041b3` |
| Pin fixture observation | 48 nodes, including 3 Proc nodes | `ee41f5276c3ff2167f722abd356f43dc7b67d6115c7b7d6159d16f9a9086571f` | 4,150 inputs, `782e3aa1b29e9f45dcde5a0270a308911deaaecece6eeb8bbba7535345d0aba8` |
| Fixed v4 serializer | exit 0; artifact 25,053 bytes | `85665f8240198fe3884bfa68507d404ab17266fa96bdea8b0cc22ad15a1f2823` | 4,091 inputs, `eae560cf4272ef1b97a96fa3c23ad7f9da93c0721580b842012506bc3f5e44e6` |
| Fixed v4 strict reader | exit 0; 29 controls accepted | `300f023ace121b44318ab396dc0701a571fe6dfd6bbfedddec70458afc99227d` | 4,094 inputs, `2c56f94181aff2377390fd260b736460ab39e18027938fa31690f318e7e72a1e` |
| Dynamic full suite | 105 specs; 1,449 examples; 0 failures/errors/pending | `ca9b74d0e35d7b06b34b53915027d37b037225ca7e9fb00ebf7e8c69759d8379` | 2,460 inputs, `531aca34d6d24fd2f181ad75693e329033db41dc0ff8552a982b91bd838041b3` |

The full-suite stdout SHA is `893a02edc687eeb69292491004cba0156d7d19d8930e23488c7c051d7df3b710`. The only final stderr is the known 184-byte linker search-path warning, SHA `7b0ef3189fcd86dcdd4fc70b3b9e8ef2a1c7117a541c53b17a3ad47d260d2743`. The runs reached no timeout or output limit. Gate records, prechild snapshots, and raw streams are retained under `.cache/oracle/verification/owner-static-method/test-gate/runs/`; the curated evidence index is [proc-literal-syntax.json](../.landmark/evidence/proc-literal-syntax.json).

The selected Pin capture and the candidate wire reader are distinct evidence. The Pin capture is a fixture observation, not parity. The serializer producer writes the artifact consumed by the strict reader; the reader validates structural source-bound wire shape and adversaries, not deserialization, normalization, or equality. The native check is refusal-only, with a scalar `42` control. Root's source/adversary verdict is `ROBUST` within the SDD's declared scope.

## Failure history retained

The early attempts do not count as passing gates: format41 found four formatting changes; format43 selected 19 paths but its run omitted one; focus01–04 stopped at compile/setup defects; focus05 reached examples with 11 failures, including two incorrect expectations about the `@session` node kind and top-level block owner fixture, and source review identified the missing Proc-only `ParserRun` atom bridge; and reader01/02 failed before the checker correction used by reader03. The two-example API-only RED is the measured preimplementation behavior. Final claims use only the passing format48, focus06, serializer01, reader03, Pin07, and full11 evidence above.

## Current implementation: ordered braced Proc bodies

**Status: VERIFIED within the bounded parser, source-binding, owner, and regression scope in the SDD and evidence packet.** The body contains zero or more direct ordered children under `ProcLiteralBody`; empty `{}` has no synthetic `Nop`, and the old one-expression body remains one child. Proc-body statements are plain identifier assignments (`name = expression`, excluding `_`) or the enumerated expression roots in [PROC_LITERAL_SDD.md](PROC_LITERAL_SDD.md). Newline/CRLF and semicolon separate statements. Collections, named/splat arguments, nested Proc/block forms, writes beyond plain local assignment, declarations, and control/flow remain bounded `Unsupported`; this is not a claim that pinned S0 rejects them.

The implementation reuses shared statement parsing with an explicit Proc context, body slot, and `}` terminator. A dedicated ordered binding validator authenticates source names and references, replays RHS-before-target binding, distinguishes `Var` from childless implicit `Call`, rejects fresh self-initialization, permits prebound reassignment, and preserves outer bindings. Proc parameters shadow as measured and body-local bindings do not escape. Existing method/default, block, nominal, constant, class-variable, and property-target boundaries remain independently validated.

A separate enclosing-owner route admits a direct typed Proc-literal statement in an ordinary module/class/struct body and captures only names visible at that source position. It is not an additional Proc-body statement root and does not widen header, declaration-initializer, receiver, block, or nested-Proc routes. Owner-specific validators remain independent authorities: passing the expression-family check does not alone imply a public `Complete` parse.

The first balanced comment-gap rebind exposed a source-shape guard defect: `{#seed\n}` could move a valid child into a line comment while leaving the newline and closing brace visible. The guard now rejects a comment that reaches a child/brace gap boundary without a line break. The earlier same-line mutations were not discriminating because they also hid the closing brace. The reviewed formatter, focused Proc roster, and full Crystal suite pass at the recorded manifest-bound working-tree snapshot; exact records are listed in [PROC_LITERAL_SDD.md](PROC_LITERAL_SDD.md) and the evidence packet. This parser-only slice does not establish v4 transport for the new body, native Proc execution, semantic/type support, or S1/bootstrap. The unchanged product CLI source `bin/adamas-v2.cr` still returns `ParseFailure` at the `{` in `options.pinned_profile.try` (bytes `[223,224)`); native compilation was not reached. Later `try`/`begin`/`rescue` barriers remain unmeasured.

## Remaining frontier

This Proc work remains bounded to its stated parser, ownership, refusal, and historical single-expression structural-transport scopes. It does not establish runtime execution, type inference/checking, native lowering, LSP behavior, general Crystal/stdlib compatibility, current whole-source AST parity, or S1/bootstrap. The ordered-body checks do not refresh any historical serializer or selected-Pin result. A next parser frontier requires its own source-backed slice, falsifier, and source-bound gates.
