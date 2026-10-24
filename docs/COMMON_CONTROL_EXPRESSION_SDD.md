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

V45 at commit `2104fabd18c4e459fe52ba2d741f5b4d3909e520` is Stable / closure
Rejected / NotReady across the same 215 CompileSession URI units: 111 `Complete`,
104 `Unsupported`, and 0 parse-status `Rejected`. It preserves all 99 V44
Complete units; 12 former Unsupported units advanced to Complete, with no URI
changes or regressions; all URI statuses are compared with the [V44 report](</opt/mldata_ssd/adamas-v2/common-control-expression-v44-setup-20261023-01/capture/capture-01/probe-report.json>). The newly Complete sources are:
`src/adamas_v2/frontend/begin_rescue_ownership_validator.cr`,
`src/adamas_v2/frontend/call_block_source_shape_validator.cr`,
`src/adamas_v2/frontend/cast_parser.cr`,
`src/adamas_v2/frontend/if_chain_ownership_validator.cr`,
`src/adamas_v2/frontend/lex_string_interpolation_frame.cr`,
`src/adamas_v2/frontend/macro_expression_source_shape_validator.cr`,
`src/adamas_v2/frontend/prefix_not_support.cr`,
`src/adamas_v2/frontend/proc_body_named_call_owner_fact.cr`,
`src/adamas_v2/frontend/receiver_brace_postfix_control_owner_validator.cr`,
`src/adamas_v2/frontend/return_while_ownership_validator.cr`,
`src/adamas_v2/native/scalar_function_lowering.cr`, and
`src/adamas_v2/semantic/nominal_registration.cr`. The separate 225-entry map
authenticates candidate `src/bin` inputs; it is not the capture denominator.
The 215 captured CompileSession units comprise 209 local candidate units and
6 pinned Crystal units. The report SHA-256 is
`1d5574b4f752031acde07ebf190c47a31523699f35007703d0e021cadb9e7355` ([V45 report](</Volumes/Nata's Data/MLData/adamas-v2/external-parameter-source-capture-v45-20261023-01/capture-01/probe-report.json>));
the receipt SHA-256 is
`dd488af942175ebc88c971fd6069c31e00029b5495feab117491e74000e07f1e` ([receipt](</Volumes/Nata's Data/MLData/adamas-v2/external-parameter-source-capture-v45-20261023-01/capture-01/receipt.json>));
and cleanup SHA-256 is
`19835421964d5da45bf5c8d2faf91a94dd4159b9dce72f987056dc784b791fb4` ([cleanup record](</Volumes/Nata's Data/MLData/adamas-v2/external-parameter-source-capture-v45-20261023-01/capture-01/cleanup.json>)).
The source-map SHA-256 is
`c0a745e03888d2d47b274d27b54033bba7175a80f8d670e334d9fadfb701ecc0`.
The capture is parse-only and does not establish full Crystal compatibility,
semantic legality, native execution, source closure, or bootstrap.

V46, captured at source commit `fd10d6a184273325ad503b9ca743e2516fb2f954`,
remains Stable / closure Rejected / NotReady. It covers 218 CompileSession URI
units (119 `Complete`, 99 `Unsupported`, 0 parse-status `Rejected`), retaining
all 215 V45 URIs and all 111 V45 `Complete` units. Six prior `Unsupported`
units advanced to `Complete`; three URI units were added, with no regressions.
The additions are `frontend/base_aware_integer_literal.cr` (`Complete`),
`semantic/project_callable_index.cr` (`Unsupported`), and
`semantic/project_callable_index_types.cr` (`Complete`). The separate 228-entry
source map authenticates `src/bin` inputs; it is not the CompileSession capture
denominator. Root audit was ROBUST within parse-only capture and preservation
scope. See the [V46 report](</opt/mldata_ssd/adamas-v2/external-parameter-source-capture-v46-20261023-01/capture-01/probe-report.json>)
(SHA-256 `bf65c936c39112cadc14e8c7fce230ec8b93945b2fa87c32b6ec3d30ef41a48d`),
[receipt](</opt/mldata_ssd/adamas-v2/external-parameter-source-capture-v46-20261023-01/capture-01/receipt.json>)
(SHA-256 `14ebcff6650813297903c02d370bec57003dfef9aeeffe7d27040ee278d6b457`),
[cleanup record](</opt/mldata_ssd/adamas-v2/external-parameter-source-capture-v46-20261023-01/capture-01/cleanup.json>)
(SHA-256 `05cf3f014ff84542929fe1f6acab1bd930cf772f7a0e69b42202cb219c62575b`),
[root audit](</opt/mldata_ssd/adamas-v2/external-parameter-source-capture-v46-20261023-01/capture-01/root-audit.json>)
(SHA-256 `7e30cb082fc299cadb845c9f8d9f58f9e452d74d03d43ec3ebadabbb86eca6c5`),
and 228-entry source map (SHA-256
`eaaa204f3b10171d6dc0f74ba791743b8188697d8498bdea90462fbb3504aea1`).
This does not establish whole-program source closure, full AST parity, native
execution, or bootstrap.

The historical control-transfer slice rerun DoD is `python3.12 -I -B -S scripts/test.py --crystal <pinned-crystal> --temp-root <physical-SSD-temp-root>`, expected to report 3,622 examples with 0 failures, errors, or pending at the verified source state.
Root adversary review is ROBUST within parser and source-owner tests only, not
for the Crystal language as a whole. These finite status and declaration
observations are not full AST parity or full Crystal compatibility. No semantic
legality, native execution, source closure, or bootstrap claim follows. Refresh
after parser, ownership, fixture, or Pin changes.
