# Class-Variable Compound Assignment in Receiver-Call Blocks

Document status: **VERIFIED at the bounded parser, owner-validation, projection, preservation, native-guard, suite, and closure-status scopes below.** Full Crystal/stdlib compatibility, full-source AST parity, runtime semantics, and bootstrap remain open.

Current frontier: admit existing class-variable compound-assignment syntax in the exact receiver-call block statement corridor needed by two current source sites. This is a parser-syntax slice; it makes no runtime or whole-source-closure claim.

## Measured boundary

At design time, the bounded 15-case roster produced 12 pin-Accepted cases and 3 pin-Rejected cases. The candidate then completed 3 existing controls and left the other 12 Unsupported, with no candidate Rejected result. Both required source forms were pin-Accepted and candidate-Unsupported at `+=`:

- `src/adamas_v2/frontend/source_revision.cr` (SHA-256 `76be7bc929b004b8a9c8e3d98c88bc35dd5a3c84da2d3bea8482cd867ab7959f`), `+=` token bytes `[502,504)`.
- `src/adamas_v2/native/scalar_ir.cr` (SHA-256 `9465cd0bc522e56039d8e5fb062f79f017c6c6327141b6f69e9818cf0bcd7e95`), `+=` token bytes `[795,797)`.

The pin shape probe observed both as `ClassDef → Def → Assign(Var, Crystal::Call.block) → Crystal::Block → OpAssign(+)`. `CallWithBlock` is the candidate representation, not a pin node kind. The probe also observed pin acceptance for nested receiver call-blocks and the existing `-=`, `*=` forms. At design time, the candidate reported `ClassVariable OpAssign is outside an admitted call-block statement` for the source forms; that early guard was removed for the verified corridor below.

The roster measured 12 pin-Accepted and 3 pin-Rejected cases. Candidate outcomes were 3 Complete and 12 Unsupported, with no Rejected outcomes; the pin-Rejected nested-method/class cases are candidate Unsupported, not taxonomy parity. These are **AST-shape and status measurements**, not full frozen-AST comparisons: the pin probe records node kind, location, and selected details, omitting fields such as Block data, Def flags, and Call metadata. The retained records are:

- Pin shape/status capture: `.cache/oracle/verification/class-variable-call-block-design/runs/class-variable-pin-ast-20261002-02/record.json`, SHA-256 `86eb60177920c858688fd0edb7bfb3de15689bac6c8251511b11c4cca25f1de7`.
- Candidate status capture: `.cache/oracle/verification/class-variable-call-block-design/runs/class-variable-candidate-20261002-01/record.json`, SHA-256 `bcb8507bdc383a1b32a4629e1f10e6a1da4550050a75f9b41eef7877370cc51a`.
- Both captures bind the same 49-source inventory (`cfbe07c79109617fc44392d92e0d52cd141422b038c4d16bbfe4322404339ffe`) and the pinned Crystal 1.21.1 syntax entry plus ten syntax sources. The helper and roster are under `.cache/oracle/verification/class-variable-call-block-design/`.

At design time, compact parser-slice projection already had Block/CallWithBlock handling in `tools/candidate/compare_parser_slice.py`, while the full source-span pin normalizer lacked that emission. The implementation keeps full-AST Call/Block projection in the focused `tools/candidate/source_span_block_projection.py` helper coordinated by `tools/candidate/source_span_pin_normalizer.py`; the recorded fixture comparison below covers that separate projection gate.

## Admitted syntax and owner law

Admit only the already-supported class-variable compound operators `+=`, `-=`, and `*=` when the `OpAssign` occupies one of these statement-entry slots:

1. A direct statement in an admitted `Block` body; or
2. The RHS of exactly one ordinary local `Assign(Var, OpAssign)` statement in that body.

In the candidate representation, an admitted `CallWithBlock` must have its receiver `Call` in the first child slot and its `Block` in the exact final child slot. The owner chain must terminate at one unique nominal endpoint: `ModuleDef` or `ClassDef` with a final `NominalBody`, containing a direct `MethodDef` whose final child is its `MethodBody`. The method body is reached only through these exact statement slots:

```text
MethodBody
  → [optional existing Expressions wrapper]
  → [direct CallWithBlock | Assign(Var, CallWithBlock)]
  → CallWithBlock's exact final Block child
  → Block statement [direct OpAssign | Assign(Var, OpAssign)]
```

For a nested receiver call-block, repeat only the exact existing `Block statement → [direct CallWithBlock | Assign(Var, CallWithBlock)] → CallWithBlock final Block` slots until the unique nominal endpoint is reached. Use the parser's existing nesting budget; do not add a new depth cap or search arbitrary ancestors. The ownership validator must fail closed on a missing, reordered, duplicated, or unexpected parent/child slot.

Reject class-variable `OpAssign` in a general expression, call argument, control-expression slot, visibility-wrapped `MethodDef`, or non-nominal owner. Control-body corridors are excluded, including a receiver block under `if`/`unless`. An outer visibility modifier on the nominal type remains allowed; `source_revision.cr` exercises `private class`, which does not wrap the method definition. Keep the existing pin-rejected nested-method/class forms Unsupported and tree-free in the candidate; do not widen or relabel those results as Rejected parity. A class-variable plain assignment remains subject to its existing direct-nominal rule. Once the statement corridor is admitted, a missing compound-assignment RHS must be parsed and reported as Rejected syntax, rather than being hidden by the old early Unsupported guard.

## Falsifiers and implementation seal

The first behavioral falsifier is a minimal pin-valid method with an outer local initializer and receiver block, using the measured `ordinal = @@mutex.synchronize do … @@next_ordinal += 1_u64 … end` shape. Before implementation it should reproduce the pre-change Unsupported result; after implementation it must Complete with the exact `Assign → CallWithBlock → Block → OpAssign` ownership. Follow it with the `nonce` form and controls for direct/local-RHS block statements, nested receiver call-blocks, malformed RHS, call-argument nesting, plain class-variable assignment, and forged trees with a missing or foreign owner slot.

The capability gate must also parse each **unchanged full source file** above and show that its next parser-selected terminal issue starts strictly after byte `504` and `797` respectively, or that the whole file completes. A copied prefix, isolated expression, or invented consumed-offset signal is not this gate. Passing it does not imply whole-file completion or parity.

Before claiming parity, capture supported pin-valid full AST fixtures and compare the candidate through the source-span consumer after implementing its missing Block/CallWithBlock projection. Keep compact-profile evidence separate from this gate. No runtime or native-support claim is in scope.

The narrow implementation should remove the call-block-only early guard only after routing the parser through these statement slots, then extend the `SyntaxTreeValidator` owner walk with the exact typed-slot chain. Preserve existing operator parsing, source anchors, diagnostics, UTF-8 handling, call-block `ensure` cleanup and binding-scope restoration, and existing nesting budgets. Rollback is the single scoped parser/validator/spec change: restore the early guard and remove the added owner walk if any negative-owner or source-span falsifier fails; do not broaden by deleting the nominal ownership checks.

The frozen pre-change public-parser RED snapshot is `spec/frontend/class_variable_call_block_spec.cr` SHA-256 `808852d1d99ee2624af7c6e7504bcce216c0c343bf44172e383dc52a728d1980`; the no-clobber test snapshot and exact `-03` record are listed in the implementation plan. The run has 33 examples, 13 failures, and 0 errors. Twelve expected `Complete` parses stopped at the then-existing call-block `Unsupported` guard; their subsequent tree-shape assertions did not run. The corrected offset and nested-local parent expectations were manually reviewed, not validated by those unexecuted assertions. The exact inputs for an intervening `-01` public-matrix run were not recovered, so it is not evidence.

The independent forged-topology gate is now captured separately in `spec/frontend/class_variable_call_block_ownership_spec.cr` (SHA-256 `cf3c6978d7de472c1a326b6eda55f9351b9cb39c9fcda8bba58a7b0e03dee200`). Its bounded run is `.cache/oracle/verification/class-variable-call-block-implementation/ownership-tests/runs/owner-topology-red-20261002-02/record.json` (SHA-256 `48d64f1e92849d3ce6d4f4878e2ec6a0b337d361bab0257bc45d2398a41c1a3f`; stdout SHA-256 `fc0d58cf7a6746a5e2a9b897fdfa7865610d59f16873ab5809e6c32c727682ed`). With 120 seconds and 1 MiB capture, pinned Crystal completed with 21 examples, 8 failures, 0 errors, and 0 pending. Each failure is one of the eight intended positive tree-construction checks: the validator raised the exact historical owner error, `ClassVariable OpAssign must be a direct nominal member or occupy an admitted MethodBody statement corridor`, before the asserted tree could exist. The other 13 checks passed, including exact-message owner exclusions and separately labelled early shape/reference failures; no early shape failure is counted as owner evidence.

That record binds 129 stable inputs: all 49 production source files with inventory SHA-256 `cfbe07c79109617fc44392d92e0d52cd141422b038c4d16bbfe4322404339ffe`, 11 pinned syntax files, 61 pinned library files, the ownership spec and helper, manifests, capture runner, canonical bounded runner, and pinned compiler. This is an independent owner-gate capture, not a combined run with the public parser matrix. The qualified combined RED is `.cache/oracle/verification/class-variable-call-block-implementation/runs/class-variable-call-block-combined-red-20261002-01/record.json` (SHA-256 `1b60a301d6edd2f1c011039fe2b2339311a414895447b3ff82b68b74e0171b90`). At HEAD `d1e510287550684d86f251b6331ecbcf7d08622c`, it bound 130 stable physical inputs and completed with 54 examples, 21 intended failures, and 0 errors; both frozen spec hashes matched. This qualified RED was the production release gate, not evidence of parity or native behavior.

The focused parser/topology gate is `.cache/oracle/verification/class-variable-call-block-implementation/runs/class-variable-callblock-focused-impl-20261002-01/record.json` (SHA-256 `aff108465974a11a918c6ff7c0296349246be856c8c3cb8b0d134b3a5cfb49db`; stdout SHA-256 `d052b1d97970f2ea65fd69853608fd751dae38f6a1b679b72df593906734ec11`): pinned Crystal completed with 144 examples, 0 failures, and 0 errors under the bounded runner, with 134 stable physical inputs. The native guard spec's method name was corrected from reserved `next` to `next_ordinal` after an earlier precondition-only run. That failed record is `.cache/oracle/verification/class-variable-call-block-implementation/runs/class-variable-callblock-native-impl-20261002-01/record.json` (SHA-256 `0bbd1f4fb132abeae6e8dca500732722b4f4590d93fc8f061c5e618f71a5ece6`); it stopped at the shared parse helper's `Complete` precondition, so native assertions did not run. The pre-correction spec snapshot is preserved at `.cache/oracle/verification/class-variable-call-block-implementation/native-guards/baseline_inputs/source_span_guard_spec.cr` (SHA-256 `af7074ed61c3ddc9b2d2e68eb23587fa758fbc1d6df91b8ddd7dc121360fdd9d`). The corrected spec is SHA-256 `561e2c10ce008aa6cc6ba8d8893413df2768028afb2bd44ca90c9a21c558dadc`. Its full native guard run is `.cache/oracle/verification/class-variable-call-block-implementation/runs/class-variable-callblock-native-impl-20261002-02/record.json` (SHA-256 `b4699a955e1a4a87ff52e933c1cedabdbd35a81a389983dd024e41e1ead55409`; stdout SHA-256 `a0905c33b371d22abd5664cde4210d921011f3212836ed6c23038468b7540eba`): 20 examples, 0 failures, and 0 errors with 50 stable production sources. This verifies the direct scalar-lowering and same-source native failure guards; it does not establish runtime support.

## Verification outcome

The implementation is **VERIFIED** for the exact syntax and owner slots above, the captured projection and preservation rows, the native fail-closed guard, and the bounded current source-closure status. The [evidence packet](../.landmark/evidence/class-variable-call-block-syntax.json) indexes the authenticated records and their dirty-snapshot identity.

- The focused parser/topology run passed 144 examples; the direct native guard passed 20 examples and confirmed `UnsupportedSyntax` with no output, executable, or staging artifacts.
- Thirteen immutable full-AST fixtures matched 143 pinned nodes and 16 `Block`-to-owner-`Call` relations. Eight malformed-wire guards, four explicit-schema guards, and the visibility-wrapped-method guard passed.
- All 103 prior SourceSpan cases passed (56 legacy, 45 shared-types, 2 mixed), and the public 43-row nominal CLI passed 43 pin checks and 25 exact AST comparisons. One existing row moved from Unsupported to pin-matching admission; the earlier derived transition result is historical evidence only.
- The full suite passed 356 examples with no failures, errors, or pending cases; the 50-member closure-cap harness passed 32 tests and rejects 51 members.
- The current bounded closure contains 50 members / 493,493 source bytes / 54 local edges / 7 external edges across 5 names. Pin accepted all 50; candidate status is 1 `Complete` and 49 `Unsupported`. The two unchanged source files now select later untyped-parameter diagnostics at `source_revision.cr` `[710,711)` and `scalar_ir.cr` `[982,983)`, beyond the former operator sites `[502,504)` and `[795,797)`. This does not establish full-file completion or AST parity.

The member ceiling increased from 49 to 50 for the dedicated ownership validator; the harness accepts 50 and rejects 51. Per-file and total byte ceilings, time, output capture, pin samples, and parser budgets remain unchanged. The closure command used its own bounded canonical route; no wrapper-qualification claim is made for that CLI. No runtime/update semantics, native lowering, full-language compatibility, LSP readiness, or S0–S3 bootstrap claim is in scope. The next measured source frontier is untyped parenthesized ordinary nominal method parameters.
