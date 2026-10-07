# Visibility-wrapped multiline nominal method signatures: implementation plan

**Status: VERIFIED within the measured syntax, source/owner validation,
selected full-AST projection, preservation, and fail-closed native-refusal
scope.** Focused, exact-path format, dynamic public suite, 28-pair Pin
comparison, independent frozen comparison, legacy preservation, and final
guard repetition pass. All five whole-production witnesses remain
`Unsupported` after their headers; this plan does not claim full-file
compatibility or corpus-wide parity.
Risk remains CAUTION because the change crosses parser permission flow,
source-owned tree structure, and projection.

## Scope and ownership

The implementation is confined to the existing header parser, owner
validation, focused tests, and full-AST projection tooling. Changed production
paths are:

- `src/adamas_v2.cr` for the focused validator require.
- `src/adamas_v2/frontend/nominal_member_parser.cr` and
  `method_parser.cr` for the separate receiver-free multiline-header route.
- `src/adamas_v2/frontend/receiver_free_nominal_method_owner_validator.cr`
  and `syntax_tree_validator.cr` for source-authenticated visibility-wrapper
  ownership and tree validation.
- `src/adamas_v2/frontend/type_composition_ownership_validator.cr` for the
  method-specific receiver-free wrapper corridor. Existing self-receiver
  handling remains separate.
- `tools/oracle/source_span_full_ast.cr` for the projection witness path;
  the selected 20+8 extracted-header AST comparison now passes. Whole-source
  parsing and parity remain open because all five production witnesses remain
  `Unsupported` after their headers.
- Added `spec/frontend/visibility_multiline_signature_spec.cr`,
  `spec/native/visibility_multiline_signature_guard_spec.cr`, and a
  source-bound fixture corpus under
  `spec/frontend/fixtures/visibility_multiline_signature/`; updated the
  relevant visibility, method-header, and generic/union guard expectations.
  The captured header `.cr` fixtures are verbatim source witnesses and are
  excluded from formatting.
- Use `tools/candidate/source_span_pin_normalizer.py` and its existing
  full-AST comparison path for complete Pin comparisons. Extend it only if the
  actual multiline Pin AST exposes a field or edge not represented today.

Do not change `TypeParser` permissions unless a falsifier demonstrates that
an existing nominal type position cannot be reused. Do not add a constructor
name allowlist, a new type grammar, a global “multiline signature” bypass, or
a schema/profile that selects parser behavior.

## Baseline and RED sequence

The historical bounded Pin30 baseline has 27 captured ASTs; rows 22 and 23 stopped in the
emitter at `BoolLiteral`, and row 24 stopped at `Arg`. Those are emitter
limitations, not Crystal parser refusals. The separate candidate status-only
baseline02 record is
`.cache/oracle/verification/visibility-multiline-signature/candidate-baseline-preparation/runs/candidate-status-20261007-02/terminal.json`
(SHA-256 `1a389e7b3ecbdea8db4fe5cc308b094bf0db702c31932475cbe7064446fe12be`):
35 rows, 15 `Complete`, 20 `Unsupported`, with all five unchanged full-source
files stopping at the multiline header. This is pre-change status-only
evidence; this pre-change status baseline is historical and makes no Pin
AST-parity claim.

Post-change status-only run03 bound 111 stable inputs and produced 28
`Complete` / 7 `Unsupported` across the same 35 rows. Each of the five full
production sources remains `Unsupported`, with its first issue now beyond the
multiline signature:

| Source | First issue |
| --- | --- |
| `nominal_snapshot.cr` | `[1453,2913)`, source suffix outside the slice at the empty typed hash. |
| `nominal_static_method_index.cr` | `[3243,3244)`, parameter default at `=`. |
| `scalar_emission_plan.cr` | `[1164,1165)`, receiver shorthand at `&.`. |
| `project_nominal_snapshot.cr` | `[2164,2165)`, receiver shorthand at `&.`. |
| `nominal_inventory.cr` | `[3739,11450)`, source suffix outside the slice at the empty typed hash. |

Receipt: `.cache/oracle/verification/visibility-multiline-signature/candidate-baseline-preparation/runs/candidate-status-20261007-03/terminal.json`
(SHA-256 `15ad7fe3fb882b1e7b58618c047465320718f2a623c7e687c52de2299ceb5686`).
This is status movement only; it is not whole-source AST evidence.

## Implementation checkpoint

The bounded focused gate passed 161 examples with no failures, errors, or
pending examples. Its exact 12-spec argv and source bindings are recorded in
`.cache/oracle/verification/visibility-multiline-signature/test-gate/runs/visibility-multiline-signature-focused-20261007-03/record.json`
(SHA-256 `9f2c9a1de838fb97c15cef9babe95028d0ed07b5c7b1afd94f65b9ddd5e593d2`;
2,262 stable inputs). The exact 14-path formatter check passed at
`.cache/oracle/verification/owner-static-method/test-gate/runs/owner-static-format-20261007-04/record.json`
(SHA-256 `1033e59ebc23d7bedb0fc21a316e14e01566cb5b14145569d7c2c2c1f23f072b`;
2,261 stable inputs). The dynamically enumerated public suite passed 65
specs and 1,100 examples with no failures, errors, or pending examples at
`.cache/oracle/verification/owner-static-method/test-gate/runs/owner-static-full-20261007-01/record.json`
(SHA-256 `ffbed6a1c729a0d4696c958a9141797fa73897133a4071abd2a84b1eaac8c7b5`;
2,260 stable inputs). These gates establish Crystal behavior and style within
their captured source state; they do not establish Pin parity.

The extracted-header Pin/candidate comparison was a separate blocking DoD and
is now passing; the final owner-plan/adversarial guard review also passed. The first
supplemental attempt (run91) stopped at the aggregate budget
guard before launching a compiler and is a harness diagnostic only. The
bounded Pin-only supplement02 captured the three missing Pin trees. Candidate
AST capture02 separately saved trees for the 28 `Complete` rows and none for
the 7 `Unsupported` rows. The first persisted comparison is a historical
RED: 24 of 28 rows matched, while four ordinary-generic rows differed only at the
empty-method-body `Crystal::Nop.location` (Pin point byte 63, candidate
`null`). Its reported 408 Pin nodes and 504 candidate references aggregate
the 24 matching rows only; failed rows omit those counts. Do not use Pin
captures, candidate capture files, or status-only rows as a substitute for
full-tree equality. Supplement02 terminal:
`.cache/oracle/verification/visibility-multiline-signature/preparation/supplements/runs/visibility-multiline-signature-pin-supplement-20261007-02/terminal.json`
(SHA-256 `0626ab2e3a31bc65d0cef4347bc624339d9fe26247274d8e739ca5fb0f2dd18e`;
preflight SHA-256 `a3f78b7fb12fe450917435a20f2763d32103480a5cf0f0f373f587e6ddbbe035`).
It captured Pin rows 22, 23, and 24, with saved trees matching complete raw
Pin outputs. Candidate capture02 terminal:
`.cache/oracle/verification/visibility-multiline-signature/candidate-ast-preparation/runs/candidate-ast-20261007-02/terminal.json`
(SHA-256 `05a4101fec89c4441027688bb77fef3bcb29180bc9cf91a213e787ac037ed248`);
35 rows, 28 candidate trees, 7 tree-free `Unsupported` rows, 113 stable input
bindings, and no AST-parity claim. This remains capture evidence only.

Comparison run02 supersedes the run01 RED for the selected corpus: all 28
trees match exactly (442 Pin nodes / 558 candidate references) over 58 bound
inputs. Receipt:
`.cache/oracle/verification/visibility-multiline-signature/comparison/runs/visibility-signature-compare-20261007-02/record.json`
(SHA-256 `6afddc02b2657fb7b314815c4adce3c99ef2188d1bba4d68ca4c4d1b88c2be50`);
it binds normalizer `9f64e54d23cc5d608b66a527edd6e33b4be82601466b3d7cb27750fff2a47575`
and helper `97979934b8d44bb262f96ad1841043ae62bde3467ac2f9df6e6e37546256efea`.
Root independently repeated all 28 pairs at
`.cache/oracle/verification/visibility-multiline-signature/root-review/frozen-pin-ast-20261007-01.json`
(SHA-256 `03fc144ef6d739d73d562b232defe1fba73d48630e781a816515e474c40687c3`).
The final owner-plan/adversarial guard review passed at frozen inputs. A separate root
legacy-preservation check passed six direct-owner result pairs and 33 unchanged
constructor statements:
`.cache/oracle/verification/visibility-multiline-signature/root-review/legacy-direct-preservation-20261007-02.json`
(SHA-256 `4a54c48d0acd5fe3569a1690021f2b26d3e7dad22cb3f11286e43b0a5cce1624`).

1. Add the exact direct/private mixed-list pair from the SDD. Bind both exact
   source strings. Require the direct candidate control to preserve its
   measured status and compare both complete minimal `ClassDef` trees to Pin.
   The fresh Pin corpus ordinal 1 is
   `mixed_direct_multiline_int_ivar_int` (SHA-256
   `d49e06bef57407ecb1bb9efc10f16f9b49f939c7a1d31c05880760f9753d998f`);
   row 2 / ordinal 2 is its private counterpart. Candidate baseline02 measures the
   direct form `Complete` and private form `Unsupported` at the multiline
   header. Do not infer candidate status from a Pin emitter stop.
2. Run the existing `spec/frontend/visibility_receiver_method_spec.cr`
   controls before and after the change. Require unchanged statuses and
   receiver-node/tree shape for already-admitted private/protected self
   methods. Do not predict rejection for receiver forms that the current
   route already admits. This specifically falsifies an implementation that
   changes `allow_self_receiver` to obtain receiver-free multiline layout.
3. Add source/tree negatives for a root `VisibilityModifier`, wrapper outside
   the final nominal body, extra wrapper child, mismatched visibility keyword,
   receiver-bearing wrapped MethodDef, generic result, and `self` parameter.
   Require source-owned rejection without publishing a partial tree.
4. Preserve the exact existing parameter positions and probe their distinct
   compositions independently. `NominalMethodParameter` admits the measured
   ordinary generic flat-path union arguments. `NominalInstanceVariableParameter`
   admits simple generic `@ivar` types and the measured top-level union shape,
   but not nested unions inside generic arguments. The proposed ordinary-generic comparison uses
   `def_field_schema="call-block-full-ast-v1"` and
   `ast_field_schema="generic-types-v2"`; the `ScalarEmissionEntry.@reference`
   witness additionally requires the separately measured
   `union_type_schema="union-type-v1"`. These selector values are proposals;
   the selected 28 extracted-header candidate ASTs now match Pin exactly. The
five whole-production witnesses remain unsupported. The selector
   `method_ivar_generic_parameter_schema="method-ivar-generic-parameter-v1"`,
   if needed, is a projection-field selector only; it does not grant parser
   permission. Keep generic results at `Default` and `allow_self_parameter`
   false. The shared multiline typed-header route also reaches ordinary typed
   defaults; retain the existing default rules rather than adding suppression
   flags. The emitter stops at `Arg` on the measured private multiline-default
   row, so its complete Pin AST remains unavailable.

## Implementation sequence and remaining evidence

1. **Implemented.** Added a named, default-false multiline-header argument to the method-parser
   route (or the narrow equivalent) and pass it only after authenticating a
   receiver-free `private`/`protected` wrapper. Keep `allow_self_receiver`
   false. Route ordinary and `@ivar` parameters through their existing
   `NominalMethodParameter` and `NominalInstanceVariableParameter` positions.
2. **Implemented.** Validate the wrapper source keyword, one-child wrapper shape, receiver-free
   MethodDef, signature/body order, direct membership in the final
   `NominalBody`, and `ClassDef`/`ModuleDef` owner. A root wrapper is not an
   owner. Extend generic/union type-composition ownership through a
   method-specific wrapper helper only; do not relax general nominal-member
   unwrapping or the self-receiver route.
3. **Implemented; selected projection parity passed.** The
   visibility route reuses `NominalMethodParameter` and
   `NominalInstanceVariableParameter`; result position stays `Default`, generic
   results remain refused, and `allow_self_parameter` stays false. Preserve
   Case, IfElse, and ivar-assignment body permissions. Ordinary generic
   flat-path unions within generic arguments, simple generic `@ivar` types,
   top-level `@ivar` unions, and generic-`@ivar` nested unions are separate
   measured shapes. The top-level `@reference` union is required to claim all
   five source-bound headers. Use projection selectors only after the relevant
   Pin and candidate witnesses confirm their exact field vocabulary. Do not
   add permission or suppression flags to TypeParser for these already-defined
   positions.
4. **Passed.** Build source-bound **extracted-header witnesses** for the exact direct and
   private mixed-list pair and for each of the five production headers listed
   in the SDD. Each witness is a minimal enclosing `ClassDef` carrying the
   verbatim header bytes from the recorded source span. Store the original
   file path, SHA-256, and half-open header byte range with the extracted
   fixture. Capture Pin's complete AST for each minimal class and compare the
   full candidate class tree, including ordered children, visibility,
   signature fields, locations, and source spans. This proves the extracted
   header witness only, not the AST of the full production file.
   Include the Pin-captured simple generic `@ivar` case and the permitted
   typed-default case in the focused source corpus. Preserve the type-position
   distinction: generic `@ivar` nested unions and generic `@ivar` defaults
   remain refused; ordinary generic flat-path union arguments remain governed
   by `NominalMethodParameter`.
5. **Status-only measured; full-file parity open.** Run03 above rechecked
   each unchanged full production source and recorded its hash, issue code, and
   range. All five remain `Unsupported` at the listed post-header barriers.
   Do not claim whole-file AST parity while a source remains unsupported. If a
   full source becomes `Complete`, capture and compare that entire source's
   Pin AST before claiming file-level parity.
6. **Passed within the selected extracted-header corpus.** The top-level
   `@reference` union matches Pin under its explicit composition route. The
   five source-bound headers are covered by comparison02; no full-file
   parsing or declaration-specific special case follows.

## Verification and rollback

The behavioral implementation and its local gates have passed, but the full
compatibility DoD remains open. Prepare each comparison through the
repository's pinned Crystal runner, not an ambient `crystal` from `PATH`.
Before launching a run, record its exact argv, pinned compiler identity,
bounded environment and limits, source/fixture/tool input hashes, and
no-clobber output directory. Bind parser, validators, fixtures, normalizer,
Pin compiler, and raw capture inputs before each comparison. The expected
focused signal is the new receiver-free case passing, existing visibility
self-receiver statuses/tree shapes unchanged, forged-owner controls rejected,
and full AST equality for every claimed extracted-header witness. A passing
parser spec alone is insufficient.

Required gates after implementation:

1. **Passed.** The bounded focused run uses the exact 12-spec argv recorded in
   `.cache/oracle/verification/visibility-multiline-signature/test-gate/runs/visibility-multiline-signature-focused-20261007-03/record.json`:
   161 examples, 0 failures/errors/pending, 2,262 stable inputs.
2. **Passed.** The pinned formatter checked the exact 14-path production/spec/
   emitter roster in
   `.cache/oracle/verification/owner-static-method/test-gate/runs/owner-static-format-20261007-04/record.json`
   (2,261 stable inputs). Raw header witness fixtures were excluded.
3. **Passed.** `owner_static_method_gate.py --mode full --run` dynamically
   enumerated 65 public specs: 1,100 examples, 0 failures/errors/pending, at
   `.cache/oracle/verification/owner-static-method/test-gate/runs/owner-static-full-20261007-01/record.json`
   (2,260 stable inputs).
4. **Selected comparison and final guard review passed.** Preserve run01
   and the independent Nop-location reproduction as historical RED evidence;
   run02 and the independent frozen rerun match all 28 selected trees. Run91's
   no-launch budget refusal is a harness diagnostic, not a parser result. The
   independent owner-plan/adversarial checker passed against frozen inputs
   with a ROBUST verdict within the declared syntax/projection scope. All five full-source witnesses remain `Unsupported`;
   if one later becomes `Complete`, add whole-file Pin AST equality before
   making any whole-file claim.

Record unsupported or rejected forms as outcomes rather than repairing
fixtures to match the candidate. If parser admission, owner validation, or
Pin-tree parity diverges, revert only the permission and validator changes
for this feature; preserve the preexisting direct-owner multiline behavior
and unrelated working-tree changes.

The final root guard receipt is
`.cache/oracle/verification/visibility-multiline-signature/root-review/projector-guards-20261007-01.json`
(SHA-256 `735eca05fb05c793ded4aecc2cb04aa51610664c4712ac145eaaabf68dbabc3f`).
It records 59 stable before/after bindings, four exact Pin empty-body ASTs,
10 owner mutations, wrong-point/stale-span/clone and active-plan refusals,
selector/result guards, and unchanged legacy visibility projection. No
compiler child was launched. The exact offline DoD command is:

```sh
/opt/homebrew/Caskroom/miniconda/base/bin/python3.12 -I -B \
  .cache/oracle/verification/visibility-multiline-signature/adversary-preparation/check_visibility_multiline_signature_integration.py \
  --run \
  --normalizer-sha256 9f64e54d23cc5d608b66a527edd6e33b4be82601466b3d7cb27750fff2a47575 \
  --helper-sha256 97979934b8d44bb262f96ad1841043ae62bde3467ac2f9df6e6e37546256efea
```

The expected signal is `PASS_OFFLINE_PROJECTOR_GUARDS`; the root wrapper
recorded `PASS_FROZEN_OWNER_AND_PROJECTION_GUARDS` and the scoped ROBUST
verdict. Cache receipts remain local ignored evidence; this command and the
committed source/spec/fixture bindings describe the refresh boundary.

## Read-only next-frontier pointer

Run03 has a tie, not a plurality: empty typed hashes at
`nominal_snapshot.cr:40` and `nominal_inventory.cr:123`; receiver shorthand
`&.` at `scalar_emission_plan.cr:28` and `project_nominal_snapshot.cr:60`; and
a typed default at `nominal_static_method_index.cr:101`. The empty-hash route
crosses lexer, parser, tree validation, and projection: local `LexTokenKind`
has no brace tokens, `LexScanEngine` fail-closes unrecognized bytes,
`ExpressionParser#parse_atom` has no hash atom, and `SyntaxNodeKind` has no
hash node. Pinned Crystal lexes braces as `OP_LCURLY`/`OP_RCURLY`, routes `{`
through `parse_atomic_without_location` to `parse_hash_or_tuple_literal`, and
represents a hash with `HashLiteral.entries`, optional `of` key/value entry,
and optional `name`. A next probe should bind the exact two empty typed-hash
witnesses and their Pin trees before defining a narrow representation for
those observed key/value types; it should not silently admit general entries,
named tuples, or all brace syntax. This is a bootstrap-relevant collection
primitive, not a parser-only patch or a claim of closure. The equally frequent
`&.` route needs a separate receiver/argument ownership proof. Moving a
diagnostic is not the value signal: require whole-file `Complete` and then
exact full Pin AST parity. This pointer proposes no grammar change and
predicts no Complete-count increase.

The two source expressions are `slots = {} of Int64 => NominalSlotView` in
`NominalIndexSnapshot.seal` and `@paths = {} of NodeRef =>
NominalCapturedPath` in `NominalCapturedUnitInventoryCollector#initialize`.
For these empty typed hashes, Pin has no entries or name and visits `of.key`
then `of.value` (`ast.cr:589-606`); preserve those children and locations. The
existing Pin wire is another explicit boundary: `source_span_full_ast.cr`
dispatches fields and children by concrete AST type and has no
`Crystal::HashLiteral` case, so capture fails closed before normalization. The
normalizer likewise has no hash schema. A future hash slice must add and test
both sides of this wire; candidate completeness or a Pin status row alone
cannot substitute for exact tree comparison. Keep general hash entries,
named tuples, and unrelated brace forms refused unless separately measured and
admitted. Keep native lowering fail-closed with no artifact until hash
semantics are implemented.

## Adversary checks and stop rule

- Existing private/protected self-receiver controls must preserve their
  baseline parse status and receiver-node/tree shape after the change; do not
  label an already-admitted route as a rejection case. The new private
  receiver-free mixed-list case must use the separate layout permission with
  `allow_self_receiver` still false.
- A forged `VisibilityModifier` with a stale/wrong keyword, extra child, or
  wrong parent must fail source/tree validation.
- Ordinary generic composition and `@ivar` union composition are separate
  outcomes. Reuse the existing parameter-position rules: simple generic
  `@ivar` and the measured top-level `@ivar` union are admitted forms, while
  nested generic-`@ivar` unions remain refused. Multiline typed defaults are
  reachable on this route; retain their existing same-line RHS and
  type-specific restrictions, including refusal of generic `@ivar` defaults.
  The Pin emitter's `Arg` stop limits AST comparison for the captured default
  witness and must not be called a parser refusal.
- Any mismatch in full Pin child order, wrapper representation, name/type
  location, or source ownership blocks the corresponding projection claim.

Until all claimed rows pass these checks, report the feature as proposed or
in progress. This plan makes no runtime, whole-stdlib, complete-compatibility,
or bootstrap claim.
