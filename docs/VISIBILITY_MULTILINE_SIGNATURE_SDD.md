# Visibility-wrapped multiline nominal method signatures

**Status: VERIFIED within the measured receiver-free visibility-wrapped
multiline-signature syntax, source/owner validation, selected full-AST
projection, legacy-preservation, and fail-closed native-refusal scope.** The
focused, exact-path format, dynamic public-suite, 28-pair Pin comparison,
independent frozen comparison, legacy preservation, and final adversarial
guard checks pass. The historical Pin30 baseline captured 27 ASTs; three rows
stopped in the emitter at `BoolLiteral`/`Arg` and are not parser refusals. The
pre-change candidate status baseline measured 15 `Complete` and 20
`Unsupported` rows among 35 cases. All five unchanged whole-production sources
remain `Unsupported` after the admitted header; whole-file behavior and parity
are open. Full Crystal 1.21.1/stdlib compatibility and `S0 → S1 → S2 → S3`
remain open.

Post-change status-only run03 measured all five unchanged production sources.
All five remain `Unsupported`, but their first barriers have moved beyond the
visibility-wrapped signature. The full 35-row set is 28 `Complete` and 7
`Unsupported`; this is status movement only, not AST parity. The terminal is
`.cache/oracle/verification/visibility-multiline-signature/candidate-baseline-preparation/runs/candidate-status-20261007-03/terminal.json`
(SHA-256 `15ad7fe3fb882b1e7b58618c047465320718f2a623c7e687c52de2299ceb5686`),
with 111 stable input bindings.

| Production source | First status-only barrier after the header |
| --- | --- |
| `nominal_snapshot.cr` | `UnsupportedSyntax`, `[1453,2913)`, source suffix outside the parser slice; reaches the empty typed-hash expression. |
| `nominal_static_method_index.cr` | `UnsupportedSyntax`, `[3243,3244)`, receiver-qualified method parameter default at `=`. |
| `scalar_emission_plan.cr` | `UnsupportedSyntax`, `[1164,1165)`, receiver shorthand at `&.`. |
| `project_nominal_snapshot.cr` | `UnsupportedSyntax`, `[2164,2165)`, receiver shorthand at `&.`. |
| `nominal_inventory.cr` | `UnsupportedSyntax`, `[3739,11450)`, source suffix outside the parser slice; reaches the empty typed-hash expression. |

These ranges and statuses are bound to run03's exact source snapshots. They
identify next barriers, not complete-file behavior or compatibility.

Candidate AST capture02 saved trees for the 28 `Complete` rows and no trees
for the 7 `Unsupported` rows. Its terminal
`.cache/oracle/verification/visibility-multiline-signature/candidate-ast-preparation/runs/candidate-ast-20261007-02/terminal.json`
(SHA-256 `05a4101fec89c4441027688bb77fef3bcb29180bc9cf91a213e787ac037ed248`)
records 35 rows, 113 stable input bindings, complete raw streams, and
`ast_parity_claim: none`. This confirms capture completeness for the current
candidate statuses; it did not compare candidate trees with Pin.

The implementation now admits the measured receiver-free visibility wrapper
route while keeping `allow_self_receiver` false and result types at
`Default`. The bounded focused suite passes 161 examples with no failures,
errors, or pending examples; the dynamic public suite passes 1,100 examples
across 65 specs. The exact-path formatter check also passes. These establish
the saved parser/spec state, not full Pin AST parity.

Evidence receipts:

- Focused: `.cache/oracle/verification/visibility-multiline-signature/test-gate/runs/visibility-multiline-signature-focused-20261007-03/record.json`, SHA-256 `9f2c9a1de838fb97c15cef9babe95028d0ed07b5c7b1afd94f65b9ddd5e593d2`; 2,262 stable inputs.
- Format: `.cache/oracle/verification/owner-static-method/test-gate/runs/owner-static-format-20261007-04/record.json`, SHA-256 `1033e59ebc23d7bedb0fc21a316e14e01566cb5b14145569d7c2c2c1f23f072b`; exact 14-path roster, 2,261 stable inputs.
- Dynamic public suite: `.cache/oracle/verification/owner-static-method/test-gate/runs/owner-static-full-20261007-01/record.json`, SHA-256 `ffbed6a1c729a0d4696c958a9141797fa73897133a4071abd2a84b1eaac8c7b5`; 65 specs, 1,100 examples, 0 failures/errors/pending, 2,260 stable inputs.

The first persisted 20+8 Pin/candidate comparison is a historical RED,
superseded by the later exact comparison:
`.cache/oracle/verification/visibility-multiline-signature/comparison/runs/visibility-signature-compare-20261007-01/record.json`
(SHA-256 `59901a0b8739e2acf058eeee79f08f121fafe23f03bf2173a9787099d833bfc2`)
compared 28 rows, with 24 exact matches and four failures. The reported 408
Pin nodes and 504 candidate references are totals contributed by the 24
matching rows only; failed rows omit those counts. All four failures are
ordinary-generic rows:
`singleline_generic_ordinary_direct`, `singleline_generic_ordinary_private`,
`multiline_generic_ordinary_direct`, and
`multiline_generic_ordinary_private`. The mismatch is the empty-method-body
`Crystal::Nop` location: Pin records a point location at byte 63, while the
candidate wire records `null`. This is a projection-location discrepancy,
not a parser refusal. Root independently reproduced the private multiline
row without optional selectors at
`.cache/oracle/verification/visibility-multiline-signature/root-review/visibility-empty-body-nop-red-20261007-01.json`
(SHA-256 `cc0c1be0ed36c6e009aaabdf86a17170768ae145e3eef5ea6f323dbe961c5da5`);
it records the same Pin byte-63 location and candidate `null`. Run01 is the
historical mismatch record; run02 is the current selected result. The
first supplemental attempt (run91) stopped at the aggregate budget guard
before launching a compiler and is a harness diagnostic only. Supplement02
supplied the three missing Pin trees, and candidate capture02 supplied its 28
`Complete` trees; those captures alone did not establish equality.

Comparison run02 now matches all 28 selected Pin ASTs exactly: 442 Pin nodes
and 558 candidate references across 58 bound inputs. Its receipt is
`.cache/oracle/verification/visibility-multiline-signature/comparison/runs/visibility-signature-compare-20261007-02/record.json`
(SHA-256 `6afddc02b2657fb7b314815c4adce3c99ef2188d1bba4d68ca4c4d1b88c2be50`);
it binds normalizer `9f64e54d23cc5d608b66a527edd6e33b4be82601466b3d7cb27750fff2a47575`
and projection helper `97979934b8d44bb262f96ad1841043ae62bde3467ac2f9df6e6e37546256efea`.
Root independently repeated all 28 exact comparisons at
`.cache/oracle/verification/visibility-multiline-signature/root-review/frozen-pin-ast-20261007-01.json`
(SHA-256 `03fc144ef6d739d73d562b232defe1fba73d48630e781a816515e474c40687c3`),
also 442 nodes / 558 references over 58 stable bindings. Root separately
passed six legacy direct-owner result pairs and 33 unchanged constructor
statements at
`.cache/oracle/verification/visibility-multiline-signature/root-review/legacy-direct-preservation-20261007-02.json`
(SHA-256 `4a54c48d0acd5fe3569a1690021f2b26d3e7dad22cb3f11286e43b0a5cce1624`).
The independent final owner-plan/adversarial guard repetition passed at frozen
normalizer/helper/checker inputs. The bounded verdict is ROBUST for this
measured syntax, ownership, selected projection, preservation, and refusal
scope; it does not close the five whole-production witnesses.

The bounded Pin record is
`.cache/oracle/verification/visibility-multiline-signature/preparation/batches/visibility-multiline-signature-pin-batch-20261007-05/capture/record.json`
(SHA-256 `9e390006693656bfb19da1929bcad9fb6631d47db10d7d7ef182264b096b0004`).
It is a Pin capture only; the 27 AST rows do not establish candidate parity.
Supplement02 is recorded separately at
`.cache/oracle/verification/visibility-multiline-signature/preparation/supplements/runs/visibility-multiline-signature-pin-supplement-20261007-02/terminal.json`
(SHA-256 `0626ab2e3a31bc65d0cef4347bc624339d9fe26247274d8e739ca5fb0f2dd18e`; its
preflight SHA-256 is `a3f78b7fb12fe450917435a20f2763d32103480a5cf0f0f373f587e6ddbbe035`).
It completed three sequential Pin children and captured rows 22, 23, and 24;
the saved ASTs match their complete raw Pin outputs. This is Pin evidence
only, not candidate parity. Run91 is preserved as a no-launch budget outcome,
not a parser refusal.
The candidate status-only baseline is
`.cache/oracle/verification/visibility-multiline-signature/candidate-baseline-preparation/runs/candidate-status-20261007-02/terminal.json`
(SHA-256 `1a389e7b3ecbdea8db4fe5cc308b094bf0db702c31932475cbe7064446fe12be`);
its status rows do not establish AST parity.

## Next full-source discriminator (research only)

The five run03 first barriers split into a tie, not a plurality: the empty
typed-hash expressions at `nominal_snapshot.cr:40` and
`nominal_inventory.cr:123`; receiver shorthand `&.` at
`scalar_emission_plan.cr:28` and `project_nominal_snapshot.cr:60`; and the
parameter default at `nominal_static_method_index.cr:101`. The two observed
empty typed hashes are `slots = {} of Int64 => NominalSlotView` inside
`NominalIndexSnapshot.seal` and `@paths = {} of NodeRef =>
NominalCapturedPath` in `NominalCapturedUnitInventoryCollector#initialize`.
The hash route is cross-cutting rather than an `ExpressionParser`-only addition:
`LexTokenKind` in `lex_scan_candidate.cr:10-47` has no brace tokens, and
`lex_scan_engine.cr:132-141` currently sends unrecognized bytes to the
fail-closed unsupported scanner. `ExpressionParser#parse_atom` at
`expression_parser.cr:312-359` also has no hash-literal atom. Pinned Crystal
does tokenize `{` and `}` as `OP_LCURLY`/`OP_RCURLY`; its
`parse_atomic_without_location` routes `{` to `parse_hash_or_tuple_literal`
(`source/src/compiler/crystal/syntax/parser.cr:1008-1017`). Its
`HashLiteral` carries `entries`, optional `of` entry, and optional `name`
(`source/src/compiler/crystal/syntax/ast.cr:589-610`); the empty typed-hash
forms require preserving the `of` key/value type pair. Candidate
`SyntaxNodeKind` currently has no hash node (`syntax_node.cr:2-65`). The full
Pin-AST emitter also has no `Crystal::HashLiteral` field or child case and
fails closed on unprojected node/owner kinds (`source_span_full_ast.cr:69-225,
229-315`); the normalizer has no corresponding hash mapping. Thus a front-end
status change alone cannot establish AST parity. A useful next discriminator
must capture the exact Pin trees and define a bounded lexer, expression
representation, validator, and matching emitter/normalizer corridor before
changing status. Start with only those two observed empty typed-hash expressions
and their key/value types. For them, Pin has no entries or name and visits the
`of` entry's key type then value type (`ast.cr:589-606`); preserve those exact
children and source locations. Refuse general hash entries, named tuples, and
unrelated brace forms unless separately measured and admitted. Keep native
lowering fail-closed with no artifact for these forms until native hash
semantics are implemented. The `&.` alternative occurs equally often but
needs a distinct receiver/argument ownership proof; the default is a fifth,
separate barrier. These hashes are a necessary collection primitive for the
bootstrap frontier, not a claim that this feature closes that frontier.

For either next route, moving the first diagnostic is only a status change:
the value signal is full-file `Complete` followed by exact Pin AST equality.
No next grammar change is admitted here.

## Current boundary

The focused (161 examples), exact-path format (14 paths), and dynamic public
(65 specs / 1,100 examples) Crystal gates passed at their recorded source
states. Their run-local stable-input totals are historical receipt fields;
root later rechecked the current compiler-source and non-fixture spec paths
against the full-suite receipt and found them unchanged. That recheck does not
authenticate the separately changing Python projection helper or normalizer.
The selected comparison now passes all 28 exact Pin AST pairs, including an
independent root repetition. The feature is VERIFIED only within the bounded syntax, ownership, selected
projection, preservation, and native-refusal scope. All five whole-production
files remain `Unsupported` after the admitted header, so full-file behavior
and parity remain open.

The direct nominal-member route admits the measured multiline typed-header
layout, including ordinary and `@ivar` parameters. The receiver-free branch of
`NominalMemberParser#parse_visibility_modifier` now passes
`NominalMethodParameter`, `NominalInstanceVariableParameter`, and
`allow_multiline_typed_header: true` to `MethodParser#parse_definition`.
`allow_self_receiver` remains false, `allow_self_parameter` remains false, and
`result_type_position` remains `Default`. The capability is independent from
receiver syntax.

Visibility-qualified self-receiver methods are a separate existing route:
`visibility_self_receiver_header?` selects it and passes
`allow_self_receiver: true` with its receiver-specific statement continuation.
The existing `visibility_receiver_method_spec.cr` corpus has complete private
and protected self-method cases. This slice must preserve their measured
status and tree shape; it does not make them newly unsupported or widen them.

The smallest discriminator is the same mixed-list header in both owner
contexts:

```crystal
class Box
  def initialize(name : String,
                 @count : Int32,
  )
  end
end
```

```crystal
class Box
  private def initialize(name : String,
                         @count : Int32,
  )
  end
end
```

The direct form is the measured mixed-list shape from
[`multiline_typed_parameter_spec.cr`](../spec/frontend/multiline_typed_parameter_spec.cr).
The private form is the candidate-baseline discriminator, not a Pin result or
a measured candidate refusal. Existing visibility guard cases cover a
multiline default and an `@ivar` list separately; they do not substitute for
this exact paired source. The direct source is fresh Pin corpus ordinal 1
(`mixed_direct_multiline_int_ivar_int`), SHA-256
`d49e06bef57407ecb1bb9efc10f16f9b49f939c7a1d31c05880760f9753d998f`, with
the method header at source bytes `[12,78)`. The paired private test source is
the exact second snippet above; its current fixture bytes hash to
`3ae2ed8fa21d88a801b41666ed44f23fb2c7ca2cebddb26f2be68e9c16bc6866`, with
the header at `[12,94)`. These identify the discriminating source pair, not a
Pin comparison result.

## Intended contract

Add a dedicated multiline-header capability for a receiver-free method reached
through a source-authenticated `private` or `protected` wrapper. Keep
`allow_self_receiver` false on that route. Do not key admission to
`initialize`, any of the five current method names, a path string, or a source
hash. This is a **parameter-only** corridor: it enables measured multiline
layout and the explicitly selected parameter type forms below, while keeping
result types at `Default`, self parameters disabled, and body permissions
unchanged. Do not let a generic-parameter permission flow into the method
result. The baseline is not a candidate result: Pin rows 22 and 23 stop in the
emitter at `BoolLiteral`, and row 24 stops at `Arg`; none proves a Crystal
parser refusal or candidate compatibility.

The target validation corridor is:

```text
ClassDef or ModuleDef
  -> final NominalBody
    -> VisibilityModifier(private or protected)
      -> receiver-free MethodDef
        -> MethodSignature
        -> MethodBody
```

Every edge and wrapper span must be validated against the same parsed tree and
source revision. The wrapper must own exactly one method declaration and its
source prefix must match its visibility. A receiver-free wrapped method
elsewhere in the tree, a nested or unrelated wrapper, or a forged visibility
label remains rejected. The wrapper must be a direct ordered child of the
final `NominalBody` of a `ClassDef` or `ModuleDef`; a visibility wrapper used
as the selected root is not an admitted owner. The existing
visibility-qualified self-receiver route retains its own source, receiver,
and owner checks and must not inherit the new route's permissions.

Use a method-specific projector owner helper for this wrapper corridor. Do
not globally unwrap `VisibilityModifier` nodes in nominal-member projection or
change owner rules for other type-composition contexts. In the normalizer,
separate permission for a generic parameter from permission for a generic
result; `allow_generic_types` currently reaches both, so reusing it wholesale
would widen results. The proposed visibility route keeps result position
`Default`, generic results refused, `allow_self_parameter` false, and the
existing body permissions for Case, IfElse, and ivar assignment false.

Ordinary parameters continue to use `NominalMethodParameter`; `@ivar`
parameters continue to use `NominalInstanceVariableParameter`. Reuse these
exact existing positions on the visibility route rather than adding generic
or default-suppression flags. Their permissions differ: ordinary generic
parameters retain the existing measured flat-path union composition within
generic arguments; `@ivar` parameters admit simple generic types and the
separately measured top-level union shape, but do not admit nested unions in
generic arguments. Preserve nilable and generic rules by parameter position.
The method result remains at `Default`, generic results stay refused, and
`allow_self_parameter` stays false.

The multiline-header permission also applies to typed parameters with
defaults. Keep the existing default rules: a default expression remains on
the same line as `=`, a required parameter cannot follow a defaulted one,
generic `@ivar` defaults remain refused, and type composition with a default
remains refused. Pin corpus ordinal 24
(`private_unqualified_multiline_default_guard`) stops in the emitter at `Arg`;
that is not evidence of parser refusal, and full-AST comparison for that
default shape remains unavailable until the emitter supports it. The five
production headers were compared as source-bound extracted-header witnesses
within the selected 28-row corpus. `ScalarEmissionEntry.@reference` uses the
top-level union path; it does not enable nested unions inside generic arguments
or any result-type permission.

The five receiver-free private constructors motivating this slice are
at:

| Constructor | Header variation that must remain visible to the parser | Source |
| --- | --- | --- |
| `NominalSnapshot` | Stored `@ivar` parameters plus ordinary nested `Hash`/`Array` parameters. | `src/adamas_v2/semantic/nominal_snapshot.cr:16`; SHA-256 `bbdd5c8222c518af43fc389304f5d3a94a8ae9177d9f7e0562ac74cbeebbdcc4`; header bytes `[516,1018)`. |
| `NominalStaticMethodIndex` | Stored `@ivar` parameters plus an ordinary record-array parameter. | `src/adamas_v2/native/nominal_static_method_index.cr:84`; SHA-256 `b7c6f6e7e1bb2e304959a51b507032d25258e7e29cd5e0c0015d8f2580b7a610`; header bytes `[2661,2980)`. |
| `ScalarEmissionEntry` | Mixed stored/local parameters; `@reference` is a union. | `src/adamas_v2/native/scalar_emission_plan.cr:15`; SHA-256 `14bce696c29de8dc1077c4f86f536339371a85b24492922b4bba9867b1b0825f`; header bytes `[453,705)`. |
| `ProjectNominalSnapshot` | Stored identity plus ordinary nested `Hash`/`Array` parameters. | `src/adamas_v2/semantic/project_nominal_snapshot.cr:42`; SHA-256 `c0263c810a6e23db5a43f1b7dbdd770b79241c96e6a2161604730f7e8fa3c397`; header bytes `[1287,1860)`. |
| `NominalInventory` | Stored parameters with nullable resource-limit types. | `src/adamas_v2/semantic/nominal_inventory.cr:114`; SHA-256 `cdca5eb4dda43f28dc710cdd30958bfe7a22c1e2e904f0348a4a16e22fd6b498`; header bytes `[3484,3723)`. |

Each range is the half-open byte span from `private def initialize` through
the closing `)` in that exact file snapshot. Run03 recaptured all five full
sources; each remains `Unsupported` at the barriers listed above. Their
extracted-header comparisons should use a **minimal enclosing `ClassDef` with
the verbatim header bytes extracted from the recorded range**. Bind each
extracted fixture back to its original path, file hash, and range. Compare that
complete minimal class tree with Pin; do not describe it as a comparison of the
production file's AST. If a full source becomes `Complete`, only then is
full-file Pin AST parity an applicable gate for that source.

They establish a useful source corpus, not a license to whitelist these
declarations. The ordinary nested `Hash`/`Array` parameters require the
generic-parameter path; `ScalarEmissionEntry.@reference` additionally requires
the separately measured top-level union path. Neither grants generic results
or nested union composition inside generic arguments; simple generic `@ivar`
parameters are admitted by their existing parameter position. Compare each
composition independently before claiming all five headers. None of these
five signatures uses a parameter default. The visibility route reuses the
existing typed parameter/default checks, so multiline typed defaults are
within the proposed admission; their Pin AST remains unmeasured where the
emitter stops at `Arg`. Retain the current same-line RHS rule,
required-after-default restriction, ordinary-versus-`@ivar` composition
distinction, and rejection of generic `@ivar` defaults.

## Pin and projection boundary

The existing fixture
[`source_revision_private_initialize.json`](../spec/fixtures/oracle/method_ivar_assignment/source_revision_private_initialize.json)
captures Pin's **single-line** private initializer as `ClassDef` body →
`VisibilityModifier` → `Def`. That verifies the shape for that source only. Do
not assume the same full AST shape, locations, or argument ordering for a
multiline header. Capture and compare the complete minimal enclosing
`ClassDef` for the exact direct/private pair and for each extracted production
header before making a header projection claim. Include wrapper, method,
signature, ordered arguments, type subtrees, method body, and all source
locations. Record the original production path/hash/byte span alongside each
extraction. The candidate tree's `VisibilityModifier` is not a substitute for
Pin's observed tree. For the five unchanged full files, a status-only result
does not establish full-file AST parity.

The parser, whole-tree owner validator, and Pin normalizer have separate
obligations: parser admission must not grant receiver syntax; tree validation
must authenticate the final-body-to-wrapper-to-receiver-free-method chain;
projection must independently authenticate that same owner corridor and
derive parameter/result permissions from source before comparing the full Pin
AST. Generic parameter projection must not enable a generic result. A
status-only parse result or matching selected subtrees does not close AST
parity.

The selected comparison used explicit source-bound projection selectors. All
20 new visibility cases used
`visibility_multiline_signature_schema="visibility-multiline-signature-v1"`.
Three simple generic `@ivar` cases additionally used
`method_ivar_generic_parameter_schema="method-ivar-generic-parameter-v1"`;
five measured union cases additionally used
`union_type_schema="union-type-v1"`. The 8 preservation rows used the
existing visibility self-receiver selector for six cases and no optional
selector for two direct controls. No selector was inferred from syntax, and
the generic-`@ivar` and union selectors were not combined. Ordinary generic
cases used `def_field_schema="call-block-full-ast-v1"` and
`ast_field_schema="generic-types-v2"`; union rows added the explicit union
selector. These are projection field selectors, not parser permissions or
owner certificates. The normalizer independently validates the direct
final-body wrapper corridor. The receiver-free cases do not use
`visibility_receiver_method_schema="visibility-receiver-method-v1"`, which
remains specific to the existing self-receiver route. No selector enables
generic results or nested unions in generic `@ivar` arguments.

## Preserved, rejected, and unmeasured

- Preserve all existing direct nominal multiline typed-header behavior and
  all existing single-line visibility forms, including the measured
  visibility-qualified self-receiver route.
- Preserve existing typed-default rules, including same-line RHS layout,
  rejection of generic `@ivar` defaults, required-after-default refusal, and
  each parameter-kind-specific type-composition rule. Multiline typed
  defaults are part of this visibility-header corridor; their Pin AST remains
  unmeasured where the emitter stops at `Arg`.
- Keep result position `Default`, self parameters disabled, and Case, IfElse,
  and ivar-assignment body permissions unchanged. Generic ordinary parameters,
  generic `@ivar` parameters, the top-level `@reference` union, and nested
  unions are distinct permissions; no one selector implicitly grants another.
- Do not broaden receiver-bearing visibility forms through the new
  receiver-free layout permission. Preserve their prior acceptance and tree
  shape. Untyped multiline parameters, empty multiline parameter lists,
  comments/unsupported separators, and declaration forms outside the
  established parser slice retain their existing outcomes.
- Do not infer runtime, access-control enforcement, semantic resolution,
  type checking, LSP behavior, general Crystal compatibility, or bootstrap
  from syntax or AST projection.
- Selected Pin parity is verified for the 28 captured AST rows. The Pin30
  rows ending at `BoolLiteral`/`Arg` are emitter limitations, not parser
  failures. Whole-production-file parity remains open; any unsupported
  candidate result must be reported at its actual parser or projector
  boundary, and Pin-emitter failure must not be relabeled as rejection.

## Strongest falsifier and stop rule

The strongest counterexample is to set the new layout permission by reusing
`allow_self_receiver`: this could change which visibility-qualified receiver
headers are accepted or alter their receiver tree. Compare the existing
visibility receiver corpus before and after, and require the same statuses
and receiver-node shape for its already-admitted cases. Separately require
the new private receiver-free mixed-list case to reach the intended header
path with `allow_self_receiver` false. A second stop condition is a forged
wrapper or a wrapper that is not the direct member of the final nominal body;
the tree validator must reject it even if all individual spans look valid.
Any acceptance outside the measured source and owner corridor stops the
slice.
