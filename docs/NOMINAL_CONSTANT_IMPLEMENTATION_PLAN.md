# Direct nominal constant assignment implementation plan

Status: **COMPLETED and VERIFIED at the bounded syntax scope below.** The
implementation, public guards, selected projection, status census, and current
source closure are indexed by the [evidence packet](../.landmark/evidence/nominal-constant-member-syntax.json).

## Implemented surface

The feature adds `src/adamas_v2/frontend/constant_member_parser.cr` and
`src/adamas_v2/frontend/constant_assignment_ownership_validator.cr`. The
parser handles direct nominal constant assignment, reuses `PathParser` and the
existing RHS parser, scopes RHS parsing to an empty local-binding map, restores
the prior map, rejects typed colons contextually, and returns tree-free
Unsupported for out-of-slice RHS or source geometry. The ownership validator
runs after unique parent construction and proves direct nominal membership,
including the exact private/protected assignment wrapper.

The thin production integration is in:

- `src/adamas_v2.cr`
- `src/adamas_v2/frontend/nominal_member_parser.cr`
- `src/adamas_v2/frontend/nominal_declaration_parser.cr`
- `src/adamas_v2/frontend/expression_parser.cr`
- `src/adamas_v2/frontend/path_parser.cr`
- `src/adamas_v2/frontend/parser_types.cr`
- `src/adamas_v2/frontend/parse_session.cr`
- `src/adamas_v2/frontend/syntax_node_expression_validator.cr`
- `src/adamas_v2/frontend/syntax_node_declaration_validator.cr`
- `src/adamas_v2/frontend/syntax_source_layout.cr`
- `src/adamas_v2/frontend/syntax_tree_validator.cr`

The two added `.cr` files bring the measured production graph to 56 members.
Its manifest has 60 local edges, 7 external edges across 5 names, 590,258
source bytes, and a 42,660-byte largest member. The new
`nominal-constant-56-source-v1` profile has a 65,536-byte per-member limit and
a 614,400-byte aggregate cap. The historical Property 54-source profile and
its 589,824-byte cap, plus older 52/50-source profiles, remain unchanged.

## Executed behavior and projection gates

The public parser spec is `spec/frontend/nominal_constant_member_spec.cr` and
its sole status input is
`spec/frontend/fixtures/nominal_constant_member_status_cases.json`. The joined
40-row matrix records both observed pre-change status and final expected
status. The baseline was 4 Complete / 36 Unsupported. The implementation
result is 22 Complete / 12 Unsupported / 6 Rejected with zero observer
errors or tree leakage. The authenticated pre-implementation public RED was
48 examples with 24 intended status failures, zero errors, and no pending
examples; that record is retained as history.

The selected fixture set is
`spec/frontend/fixtures/parser_source_span_nominal_constant_v1/`, with
provenance in
`spec/frontend/fixtures/nominal_constant_full_ast_provenance.json`. It uses
fixture schema 1, profile `nominal-constant-full-ast-v1`, and selectors
`nominal_constant_schema=nominal-constant-v1`,
`property_schema=property-nominal-v1`,
`def_field_schema=call-block-full-ast-v1`, and
`ast_field_schema=generic-types-v2`. The current-source batch
`.cache/oracle/verification/nominal-constant-design/preparation/postimplementation/run_nominal_constant_projection_01.py`
captured and checked the exact 22 provenance-ordered fixture pairs. All
comparisons and 22 selector/forgery controls passed: 140 pin nodes, 224
candidate nodes, and 34,335 wire bytes. This is not arbitrary-wire
authentication.

The current parser status profile is
`nominal-constant-56-source-v1`. All 56 pin inputs were accepted; candidate
status is 3 Complete / 53 tree-free Unsupported with no prefix inference. This
is a parser-status census only: full-source AST projection and parity remain
open.

## Executed verification

All gates used the manifested pinned Crystal 1.21.1 executable at
`.cache/oracle/crystal-73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/source/.build/crystal`.
The authenticated commands and observed signals are:

1. `PIN_CRYSTAL tool format --check <15 changed production/spec Crystal paths>`
   passed. Record:
   `.cache/oracle/verification/nominal-constant-design/preparation/bounded-gate-runs/nominal-constant-format-visibility-20261004-01/record.json`.
2. `PIN_CRYSTAL spec spec/frontend/nominal_constant_member_spec.cr spec/frontend/nominal_constant_member_guard_spec.cr spec/native/source_span_guard_spec.cr`
   passed: 93 examples, zero failures, errors, or pending. Record:
   `.cache/oracle/verification/nominal-constant-design/preparation/bounded-gate-runs/nominal-constant-focused-visibility-20261004-01/record.json`.
3. `PIN_CRYSTAL spec` passed: 659 examples, zero failures, errors, or pending.
   Record:
   `.cache/oracle/verification/nominal-constant-design/preparation/bounded-gate-runs/nominal-constant-full-visibility-20261004-01/record.json`.
   Its stderr contains the recorded linker warning; the suite exited zero.
4. The fixed 40-row status driver ran as
   `PIN_CRYSTAL run .cache/oracle/verification/nominal-constant-design/preparation/candidate_status_40.cr -- spec/frontend/fixtures/nominal_constant_member_status_cases.json`.
   It produced the 22 / 12 / 6 partition without observer errors. Record:
   `.cache/oracle/verification/nominal-constant-design/preparation/postimplementation/runs/nominal-constant-candidate-status-20261004-03/record.json`.
5. The reviewed projection action
   `python3.12 -B .cache/oracle/verification/nominal-constant-design/preparation/postimplementation/run_nominal_constant_projection_01.py --action projection --label nominal-constant-projection-20261004-01`
   passed all 22 current-source captures and selected comparisons. Record:
   `.cache/oracle/verification/nominal-constant-design/preparation/postimplementation/runs/nominal-constant-projection-20261004-01/record.json`.
6. Source-closure validation used
   `python3.12 -B spec/frontend/check_source_closure_harness.py`, then
   `python3.12 -B tools/candidate/compare_source_closure.py --profile nominal-constant-56-source-v1 --manifest-only --output <reviewed-manifest>`,
   followed by
   `python3.12 -B tools/candidate/compare_source_closure.py --profile nominal-constant-56-source-v1 --manifest <reviewed-manifest> --output <reviewed-result> --run`.
   The reviewed closure result is:
   `.cache/oracle/verification/nominal-constant-design/preparation/source-closure/runs/nominal-constant-56-source-20261004-01/baseline-20261004-01/source-closure-result.json`.

The selected next return pointer is a union-type candidate, not the first
Unsupported row in the ordered closure. The first ordered Unsupported row is
`src/adamas_v2/frontend/source_revision.cr` at `[2154,2155)`, where same-line method-body syntax is
outside the slice. The separately selected union candidate is:
`src/adamas_v2/frontend/source_span_syntax_payloads.cr`, bytes `[337,596)`,
`Unsupported/UnsupportedSyntax`, message `source suffix is outside the parser
slice`, with no tree. Byte 337 begins the `| UInt64` suffix following the
getter value `: Int64`. The earlier `VERSION` barrier is now Complete. Union
type syntax remains a separate **PROPOSED** slice.

## Adversary, rollback, and claim limits

The bounded adversary review returned **ROBUST** for the selected fixtures,
parser/owner/source guards, RHS-kind gate, binding restoration, native
fail-closed consumer, exact selector composition, and current status closure.
The public visibility-boundary RED reproduced a source-prefix forgery before
the suffix-boundary check; its final guard passes with the complete focused
and full suites. Failed setup/profile records are retained as historical
evidence and are not counted as behavioral REDs.

On a regression, revert only this feature's production, test, fixture, and
projection additions; retain the immutable baseline captures and failed run
records. Any change to the pinned source/toolchain, the 56-member graph,
selected fixtures/provenance, selector rules, owner policy, or admitted RHS
forms decays the corresponding evidence and requires the affected gates to be
reopened.

No TypeDeclaration route or typed constants are added. Hash/binary RHS,
control-flow placement, method or receiver-method constants, nested dynamic
RHS, top-level assignment, and parenthesized local assignment remain outside.
The measured receiver-method row is preempted by missing receiver-method
result support, not evidence of dynamic-constant rejection. The nested Path
assignment row is preempted by parenthesized-expression grammar. No constant
evaluation, macro/accessor expansion, name/type resolution, inference,
runtime, ABI, native assignment lowering, or S0–S3 bootstrap is claimed.
