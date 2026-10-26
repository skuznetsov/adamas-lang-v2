# Typed method block parameter parser slice

**Status: VERIFIED (parser admission and source-backed shape only).** The
existing source-owned method-formal parser admits omitted Proc outputs
independently of input count and formal name. This remains a parser and
fail-closed guard change; it adds no HIR, typechecking, callable values,
closure capture, native lowering, or runtime behavior.

## Scope and tree shape

This slice covers the final typed block formal in the existing receiver-free
nominal method routes under Module, Class, and Struct. It does not cover
receiver-qualified methods, top-level `def` routed through
`FunctionDefinitionParser`, or attached `do |x|` blocks. The formal follows
ordinary parameters and precedes the optional method result. A named formal
binds its name in the method body; an anonymous formal does not.

`MethodBlockParameter` has one `ProcType` child. `ProcType` has an ordered
`ProcTypeInputs` child and an optional output child. Input paths are one-segment
relative `Path` nodes. An omitted output is represented by no output child and
the `ProcType` span ends at `->`; no synthetic type is added. Empty inputs use
an empty `ProcTypeInputs` child with a zero-width span at the arrow start.
Output may be a one-segment relative `Path`; the existing explicit wildcard
output remains limited to an anonymous zero-input formal.

## Admission boundary

For this method-formal production, admit zero or more ordered relative Path
inputs followed by `->` and an optional relative Path output. Omission is
independent of input count and whether the formal is named or anonymous. The
pinned Crystal 1.21.1 Parser/AST matrix covered 30 accepted shapes across zero
through three inputs, named and anonymous formals, and absent or explicit
outputs; two malformed controls were rejected. This is evidence about the
measured method-formal syntax, not a general Proc-type grammar or semantic
support claim.

Keep the existing fences: `&name` is adjacent, anonymous syntax uses `& :`,
and colon/Proc tokens retain the measured horizontal-only layout. Non-final or
duplicate block formals and malformed source-backed trees are `Rejected`.
Untyped or defaulted block formals, composed or qualified type paths,
receiver-qualified methods, top-level functions, and other type positions
remain `Unsupported`. The bare Path restriction `&callback : NodeRef` is not
Proc notation. No newline/comment layout widening is implied.

## Downstream boundary

Project HIR and native nominal static-method admission remain fail-closed for
`MethodBlockParameter`, with or without an explicit method result. Parser
`Complete` does not imply projection, semantic, or native support.

## Verification and replay

The primary falsifier is
`spec/frontend/typed_method_block_parameter_spec.cr`. Its matrix preserves
input order and named/anonymous binding behavior, admits absent outputs without
an output node, keeps empty-input spans anchored at the arrow, and rejects
malformed source or forged spans/ownership. A Pin-accepted row returning
`Unsupported` or `Rejected`, a synthesized output node, or an invalid row
returning `Complete` falsifies the contract.

Pin Crystal 1.21.1 Parser/AST evidence accepted 30 input/name/output rows plus
the composition donor and rejected two malformed controls
([Pin output](</opt/mldata_ssd/adamas-v2/method-block-proc-matrix-20261025-2ffb558/pin-v2.stdout.raw>)).
The candidate classified the 31 accepted rows `Complete` and both malformed
rows `Rejected` ([candidate output](</opt/mldata_ssd/adamas-v2/method-block-proc-matrix-20261025-2ffb558/candidate-green.stdout.raw>)).
The genuine RED was 18 examples with one failure; the focused green was 19
examples with zero failures, errors, or pending before one redundant assertion
was removed ([RED](</opt/mldata_ssd/adamas-v2/method-block-proc-matrix-20261025-2ffb558/focused-red.stdout.raw>),
[focused green](</opt/mldata_ssd/adamas-v2/method-block-proc-matrix-20261025-2ffb558/focused-green-final.stdout.raw>)).
The final pinned unfiltered run passed 4,305 examples with zero failures,
errors, or pending, covering the final spec bytes ([suite output](</opt/mldata_ssd/adamas-v2/method-block-proc-final-run-20261025-01/suite/logs/stdout.raw>)).
The exact three-file formatter check passed ([argv](</opt/mldata_ssd/adamas-v2/method-block-proc-final-format-20261025-01/argv.json>),
[status](</opt/mldata_ssd/adamas-v2/method-block-proc-final-format-20261025-01/status.txt>)).
The current capture census and its evidence are in
[the Bootstrap SDD](BOOTSTRAP_SDD.md#current-parser-capture-2026-10-25).

Replay the focused check with the pinned Crystal binary and a fresh private
SSD temp root:

```sh
PROC_TEST_TMP="$(mktemp -d /opt/mldata_ssd/adamas-v2/typed-method-block-parameter-XXXXXX)"
python3 -I -B scripts/test.py \
  --crystal /opt/mldata_ssd/adamas-v2/cache-20261016-8a16db57/oracle/crystal-73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/source/.build/crystal \
  --temp-root "$PROC_TEST_TMP" -- --error-trace \
  spec/frontend/typed_method_block_parameter_spec.cr
```

Rollback is limited to this SDD, the method block parser/validator, and its
focused frontend spec. No changes to general type positions or downstream
consumers are part of this slice.
