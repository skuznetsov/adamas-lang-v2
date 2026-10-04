# Property Nominal-Member Syntax Implementation Plan

Status: **COMPLETED within the measured Property syntax and projection scope**.
The implementation and all declared current-source gates passed. The evidence
packet binds the source snapshots, inputs, results, and remaining compatibility
limits.

## Risk, profile, and rollback

Risk: **CAUTION**; this changes admitted syntax and AST shape. The immutable
historical 52-source profile remains 555,920 bytes under its 557,056-byte cap.
The verified Property source profile is `property-nominal-54-source-v1`: 54
sources, 574,383 aggregate bytes, 42,660 maximum member bytes, 58 local edges,
7 external edges, and 5 external names under a 589,824-byte aggregate cap and
the unchanged 65,536-byte member limit.

Rollback removes the Property call form, its parser and owner validator, narrow
dispatch/shape/position registrations, projection registration, fixtures, and
tests. Preserve the historical source profile and the existing ordinary-call,
field/getter/method parsing and old/default projection behavior.

## Implemented surface

- `property_member_parser.cr` handles only the measured direct nominal command
  forms; `property_member_ownership_validator.cr` proves final nominal owner
  routes after parent indexing.
- `CallForm::NominalProperty` and `TypeParsePosition::NominalProperty` keep
  local shape and the declared-type Generic permission explicit. Initializer
  child 2 gains no Generic permission, and expression/initializer grammar was
  not widened.
- The existing parser binding state is preserved: unbound names are implicit
  Calls, prior untyped assignments can bind later Property arguments, typed
  declarations do not bind, nominal nested/cross-class state is retained, and
  method-local assignment remains isolated.
- Property projection is opt-in under the exact Property/Def/AST selector
  composition. The measured fixture profile and Block vocabulary are scoped to
  that composition; old/default projection controls remain strict.

## Verification results

| Gate | Result | Evidence boundary |
| --- | --- | --- |
| Public RED | 39 examples; 28 intended status failures; 0 errors; 11 controls passed. | Establishes the pre-implementation target. |
| Public owner/source guards | Horizontal gap RED: 8 examples, 6 intended failures, 0 errors, 2 controls. Corrected focused run: 17 examples passed. | Exact records and the earlier zero-example setup failure are preserved in the packet. |
| Format04 and full03 | Format passed on 16 paths / 185 stable inputs. Full suite: 593 examples, 0 failures, 0 errors, 0 pending / 506 stable inputs. | Current source snapshot; full-suite stderr contains the recorded ld64 warning. |
| Status matrices | Main31: 22 Complete / 6 Unsupported / 3 Rejected. Binding8: 6 Complete / 1 Unsupported / 1 Rejected. | Separate authenticated rosters; do not combine their row counts. |
| Fresh projection04 | 28 ordered Property pairs, 203 pin nodes, 282 candidate references, and 25 controls passed. The 125-node legacy selector and historical 11-node CallWithBlock controls passed. Exactly 29 fresh wires totaling 67,101 bytes. | Root authenticated the current-source capture and all three children. Earlier checker-only05 remains historical prior-wire evidence. |
| Source closure03 | 54 pin members Accepted; candidate status 2 Complete / 52 Unsupported, with Unsupported rows tree-free and no prefix inference. | Status only. Full-source AST projection and parity remain open for all 54 members. |

Exact run-record paths and hashes are in
[the evidence packet](../.landmark/evidence/property-nominal-member-syntax.json).
The bound source snapshot `.cache/oracle/verification/property-nominal-member-design/preparation/postimplementation/source-snapshot-05.json` has SHA-256
`0395a59a142302dfef8f720898fa66649b6f4915fffb50dd4111a4fd5e196105`; the
spec input inventory `.cache/oracle/verification/property-nominal-member-design/preparation/postimplementation/spec-input-inventory-02.json` has SHA-256
`ba00659a580c4d5ea0f201cb55c244a9b3a626c78822d5484b331523000eaffa`.

## Residual boundary and next frontier

The source-closure result is not full-source AST parity. No macro expansion,
generated accessors, runtime property behavior, type resolution, generic
specialization, general Crystal/stdlib compatibility, or bootstrap completion
is established. The next observed unsupported barrier is `VERSION` in
`src/adamas_v2.cr` at bytes `[61,68)`, with the candidate reporting
`UnsupportedSyntax` because the nominal member form is outside SourceSpan. A
broader `Const` syntax slice remains **PROPOSED** and requires its own bounded
pin and candidate evidence.
