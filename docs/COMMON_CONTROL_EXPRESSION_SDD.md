# Common control-transfer expressions

Status: **VERIFIED within bounded parser and regression scope**. Return, Break,
and Next share expression parsing and source-role-sensitive payload handling.
This does not claim general Crystal compatibility or executable transfer
semantics.

## Contract

The common expression parser recognizes the three transfer atoms, optional
payloads, grouping, and source spans. For adjacent `return(value)`, the payload
is the parsed inner expression (for example, a `Call` for an identifier or a
`NumberLiteral` for `1`); the Return span excludes the closing parenthesis.
Spaced `return (value)` retains a grouped `Expressions` payload.

An immutable recursive expression context is propagated through both ternary
arms so a transfer before `:` remains a transfer, while named-call and
named-tuple labels retain their own source roles. Macro output/control and
string-interpolation bodies use local, source-authenticated body roles. Macro
closing delimiters terminate an empty transfer payload. These rules do not
make transfers ordinary values in value-required contexts.

Existing source-owner checks remain authoritative. Root transfer syntax does
not grant callable, loop, callback, or call-block ownership and does not imply
native support. Ordinary enum methods use direct `EnumDef` body ownership;
receiver-qualified root methods remain refused. `ControlFlowParser` continues
to own While and Until. No type checking, code generation, runtime execution,
source closure, or bootstrap behavior is included.

## Verification

The integrated full suite, including the focused regressions, passed 3,620
examples with 0 failures, 0 errors, and 0 pending examples; it exited 0 without
timeout. The [receipt](</opt/mldata_ssd/adamas-v2/common-control-expression-v44-setup-20261023-01/tools/runs/run-20261023T213340Z-51438/receipt.json>)
(SHA-256 `fd27076cf14c4fbb81f3e5647e3f8a002a493bf9df1adca25ae7cfd31f0809bf`)
and [suite output](</opt/mldata_ssd/adamas-v2/common-control-expression-v44-setup-20261023-01/tools/runs/run-20261023T213340Z-51438/suite.stdout.log>)
record this run. The [independent bounded audit](</opt/mldata_ssd/adamas-v2/common-control-expression-v44-setup-20261023-01/audit-v44-final.md>)
(SHA-256 `df044e377858dbf1798e4d0da90415943091500080186f487f1a7b132d4ded13`)
confirmed the full input/post and Pin maps, all 36 approved overlays, and empty
process groups/runtime cleanup.

The pinned `crystal tool format --check` passed on the exact 36 owned Crystal
paths; input hashes were unchanged. See the [format result](</opt/mldata_ssd/adamas-v2/common-control-expression-format-check-36-20261023-01/run-01/result.json>).

The bounded supplemental 31-row comparison observed 20 candidate `Complete`,
6 `Rejected`, and 5 `Unsupported`; Pin accepted 24 and raised syntax exceptions
for 7. All 20 candidate `Complete` rows were Pin-accepted. Fifteen completed
rows included Return nodes; their per-row node counts, projected payload
classes, and exact Return/payload spans had no mismatches. This does not
establish Break/Next shape parity or whole-AST equivalence. See the
[supplemental result](</opt/mldata_ssd/adamas-v2/common-return-context-closure-supplement-20261023-01/revision-02/run-01/result.json>).

The bounded source capture processed 215 units: 99 `Complete`, 116
`Unsupported`, and 0 `Rejected`. It preserved all 98 prior `Complete` units;
`syntax_node.cr` advanced from `Unsupported` to `Complete` as the only status
change. The capture is `Stable` / closure `Rejected` / `NotReady`, not source
closure. Root checked the 225 live source hashes, prior units and Complete
statuses, diagnostics, and process cleanup. See the [capture report](</opt/mldata_ssd/adamas-v2/common-control-expression-v44-setup-20261023-01/capture/capture-01/probe-report.json>)
(SHA-256 `7849ca359a996f3dd572f1855026d35dde9fea6073f0c8cc89b393b67cfc6906`),
[capture receipt](</opt/mldata_ssd/adamas-v2/common-control-expression-v44-setup-20261023-01/capture/capture-01/receipt.json>)
(SHA-256 `ac916b51fd0e4fab91d70f15f47e914b843276eaa6f050430cdd349e08e0b0c3`),
and [225-input source map](</opt/mldata_ssd/adamas-v2/common-control-expression-v44-setup-20261023-01/capture/capture-01/repository-source-map.json>)
(SHA-256 `41ddc4ac75b34d8e5686a479fd8b79319fd0da49764c7e877d6b84fc9632342e`).

Root adversary review is **ROBUST within these bounded parser and regression
checks**. This does not establish full Crystal compatibility, full AST parity,
transfer legality, native execution, source closure, or bootstrap. Refresh the
paired observations and capture after parser, owner, fixture, or Pin changes.
The current regression suite is [common_control_expression_spec.cr](../spec/frontend/common_control_expression_spec.cr).
