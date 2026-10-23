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

Source authenticity, unique parentage, expression spans, and complete sibling
separators remain checked by the shared tree validators. Root callable ownership
is authenticated independently of Return/While ancestry. Removing the
ReturnWhile ancestry policy admits the measured source-backed While/Until and
callback forms without proving transfer legality. The separate Proc-literal
owner refusal remains. `ControlFlowParser` owns While and Until; native transfer
lowering, type checking, runtime execution, source closure, and bootstrap are
outside this syntax slice.

## Verification

The bounded full suite passed 3,622 examples with 0 failures, errors, or
pending examples on base commit `70630ceaa87eb912ada642373bc3ce801b562c4c`
plus the eight reviewed source/spec overlays. The [receipt](</opt/mldata_ssd/adamas-v2/functiondef-root-owner-gap-repair-20261023-01/runs/run-20261023T223606Z-35782/receipt.json>)
(SHA-256 `7aaf6634342c5b87e6f53448442b847ffe6f0462b60705f85d24b8536d85ccf7`)
and [suite output](</opt/mldata_ssd/adamas-v2/functiondef-root-owner-gap-repair-20261023-01/runs/run-20261023T223606Z-35782/suite.stdout.log>)
record the run; the selected input map was unchanged and owned runtime/process
resources were removed.

The 33-row after-policy pair observed 24 candidate `Complete`, 6 `Rejected`,
and 3 `Unsupported`, against 26 Pin accepts and 7 syntax exceptions. All
candidate Complete rows were Pin-accepted; four previously Unsupported rows
became Complete. The remaining Unsupported rows include the independent
Proc-literal owner refusal. The [result](</opt/mldata_ssd/adamas-v2/functiondef-root-owner-gap-repair-20261023-01/paired-after-gap-01/run-01/result.json>)
records stable inputs and the 225-entry candidate source map.

A separate two-case Pin check accepted both the same-line legacy typed root
`FunctionDef` and the ordinary newline-separated `MethodDef` with a typed
parameter and without a result restriction; the candidate produced those
respective declaration forms. Its inherited `semantic_scope` label mentions
Return/Begin/Yield, but the measured rows are the two declaration controls. See
the [result](</opt/mldata_ssd/adamas-v2/functiondef-root-owner-gap-repair-20261023-01/same-line-method-compat-20261023-01/run-01/result.json>).

A prior V44 parse-only CompileSession capture was Stable / NotReady across 215
reachable units (99 `Complete`, 116 `Unsupported`, 0 `Rejected`) ([report](</opt/mldata_ssd/adamas-v2/common-control-expression-v44-setup-20261023-01/capture/capture-01/probe-report.json>)).
The combined V45 refresh for the integrated parser remains pending; V44 does
not measure this removal.

The portable rerun DoD is `python3.12 -I -B -S scripts/test.py --crystal <pinned-crystal> --temp-root <physical-SSD-temp-root>`, expected to report 3,622 examples with 0 failures, errors, or pending at the verified source state.
Root adversary review is ROBUST within parser and source-owner tests only, not
for the Crystal language as a whole. These finite status and declaration
observations are not full AST parity or full Crystal compatibility. No semantic
legality, native execution, source closure, or bootstrap claim follows. Refresh
after parser, ownership, fixture, or Pin changes.
