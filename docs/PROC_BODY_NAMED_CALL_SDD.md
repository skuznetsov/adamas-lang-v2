# Source-authenticated named calls in typed Proc bodies

**Status: VERIFIED within the bounded syntax and owner-guard scope below.**
This slice admits parenthesized identifier-key named calls inside an already
admitted ordinary typed `ProcLiteralBody`; it does not add call semantics or
native execution.

## Admitted route and authorities

The parser admits direct and receiver-parenthesized named calls recursively in
an ordinary typed Proc body, including a receiver chain such as
`ProductCompiler.new(options: options).compile(source: source)`. A relative
`Path` receiver is allowed on this route; an absolute `Path` receiver remains
refused. The new private `ProcBodyNamedCallOwnerFact` authenticates the exact
Proc-body route. `NamedCallArgumentsSourceIndex` may use parsed spans to find
candidates, but reconstructs the complete call and arguments from source bytes
before indexing them. Existing owner, source-index, and Proc-binding checks
remain authoritative for node membership and slots, call/key/colon/value
spans, ordering, occurrence, receiver ownership, and local bindings.

The route preserves `inside_do_body?` and the full `Block`, `CallWithBlock`,
`BeginRescue`, and `RescueArm` ancestor checks. It does not grant general
`ProcLiteralBody` ownership, waive attached-block or Begin/rescue guards, or
admit nested Proc literals, self-initializing locals, absolute Path receivers,
or forged, reordered, transplanted, or non-call `NamedArgument` nodes.

## Evidence and limits

The initial pre-implementation RED was deliberately narrow: six examples, two
failures. Its two positive cases (a receiver call with a nested named-call
value, and a later named-call value reading a Proc-local binding) were both
refused with `ProcLiteral is outside an admitted expression owner`. This was
before the later adversarial additions and does not cover all ten final new
examples. See the [RED focused receipt](</opt/mldata_ssd/adamas-v2/proc-body-named-call-20261018-01/verification-01/runs/red-20261018T012146.856286Z/steps/focused-spec/step-result.json>) (SHA-256 `906d160202cfbfaa763f004122cca6609d4280e9a461ae36a53b786649984282`) and [RED run summary](</opt/mldata_ssd/adamas-v2/proc-body-named-call-20261018-01/verification-01/runs/red-20261018T012146.856286Z/reports/final-summary.json>) (SHA-256 `ba2dd5fbb235cd6120a6f0d00dba043a5da0ca262c22c24a131519bb510946b5`).

The focused gate passed 169 examples with zero failures, errors, or pending;
the final full roster passed 2,219 examples across 175 unique specs with zero
failures, errors, or pending. Formatting and the focused gate are recorded in
the [focused run summary](</opt/mldata_ssd/adamas-v2/proc-body-named-call-20261018-01/verification-03/runs/green-20261018T013741.703438Z/reports/final-summary.json>).
The [full-run receipt](</opt/mldata_ssd/adamas-v2/proc-body-named-call-20261018-01/final-verification/runs/green-20261018T014105.699427Z/steps/full-spec/step-result.json>) has SHA-256 `9058f2a1cbfbaf09808693ae45af09590ab5ac767165bceca4c81f95341b92a5`; its stdout has SHA-256 `0dd81aa54556433f3597aac6d3dcfed0fcee63a06c002ee017ae7ec07dccef19`. Root review is ROBUST for the exercised syntax and owner-guard boundary.

These runs used base HEAD `c97c5096c64a76b66269f99d8dbc5257a6e7a6a5` with the declared feature worktree bytes; the 554 repository and seven tool before/after input manifests were stable, not a complete process-read closure ([repository inputs](</opt/mldata_ssd/adamas-v2/proc-body-named-call-20261018-01/final-verification/runs/green-20261018T014105.699427Z/inputs/repo-inputs-after.json>), [tool inputs](</opt/mldata_ssd/adamas-v2/proc-body-named-call-20261018-01/final-verification/runs/green-20261018T014105.699427Z/inputs/tool-inputs-after.json>)). The fresh unchanged CLI capture shows that the entry source passed root-unit parsing, then the default local-only profile (`max_units=8`, `max_require_edges=16`, no pinned profile) refused source-closure discovery: two unresolved `sync/mutex` dependencies, seven source-unit-budget refusals, and one require-edge-budget refusal. Native compilation was not reached and no native output files were produced. See the [CLI receipt](</opt/mldata_ssd/adamas-v2/proc-body-named-call-20261018-01/final-verification/runs/product-cli-20261018T014335.817476Z/steps/product-cli/step-result.json>) (SHA-256 `517a60c827bad61e0e103d41ac6ad95b29226f57f3693757763f748da50098ff`). This slice establishes no call semantics, type checking, native behavior, whole-source parity, full Crystal/stdlib compatibility, or S1/bootstrap.

Refresh the affected format, focused, full, and CLI gates after changes to the
Proc-body parser, named-call source index or owner validators, Proc binding,
declared inputs, verifier, or compiler toolchain. Rollback removes this
Proc-body route while preserving the pre-existing named-call and
Begin/rescue routes.
