# Nominal `include Path` Frontier SDD

**Status:** VERIFIED within the bounded parser, source-owned public-AST, and
fail-closed downstream scope below.

## Contract

At baseline HEAD `9ffdf2f1fc4fc188bbb4771a407991e7c9272414`, the parser had no `Include`
declaration node or direct nominal-member route for `include Path`. The
implemented slice admits one existing `Path` target as a direct member of
the final `NominalBody` of a `ClassDef` or `ModuleDef`. This includes struct and
abstract-class forms represented by `ClassDef` flags. Targets may use the
existing simple, qualified, or absolute `Path` grammar. The appended `Include`
kind has no payload and exactly one `Path` child; repeated declarations remain
separate and ordered. Same-line semicolon separation and CRLF source with a
trailing target comment are covered.

The parser handles this only at the nominal-member boundary. It requires a
horizontal-only gap from `include` to its target. `extend`, `include self`,
generic or multiple targets, top-level/method/control/enum placement,
visibility-wrapped placement, and newline or comment separation before the
target remain Unsupported. Some of these forms are accepted by Crystal 1.21.1;
they are intentional compatibility gaps in this slice, not claims about
Crystal's grammar. Crystal rejects a comma target, a method-body Include, and a
missing target. The bounded oracle record is
[here](</opt/mldata_ssd/adamas-v2/include-member-20261018-01/oracle-probe-01/reports/oracle-report-include.json>).

## Ownership and phase boundary

`NominalBodySourceOwnerFact`, extracted from the stored-field owner proof,
authenticates the represented nominal header, complete body corridor, final
body edge, and end token. It caches results per represented owner. The
Include-specific validator uses the existing lexical keyword inventory to
authenticate the `include` token, exact one-Path shape, and horizontal
keyword-to-target gap. The source-owner fact proves only this immediate
represented nominal corridor; it does not certify omitted outer ancestors or
the complete source closure.

Public-tree guards reject comment and string keyword donors, an authentic
Include reparented to another represented nominal body, and a represented body
that omits an intervening method and `if`. These exercise the exact direct
owner corridor, not a general proof of source/tree completeness. Ordinary
receiver-qualified `include` calls retain their existing call handling.

Candidate schema V5 still does not represent Include: projection returns an
explicit `Rejected` envelope while parser status remains `Complete`, with no
candidate tree. No schema migration was made. The project HIR method inventory
rejects the captured source with `UnsupportedCrossUnitHirShape`; selecting the
Include node for scalar lowering returns `UnsupportedSyntax` and no native
tree. There is no target resolution, mixin installation, inherited-member
behavior, type/layout semantics, or native Include execution in this change.

## Verification and falsifiers

The initial public-parser RED recorded the motivating nested
`module Sync` / `class Mutex` / `include Lockable` source as Unsupported:
[RED run](</opt/mldata_ssd/adamas-v2/include-member-20261018-01/verification-red-01/>).
A subsequent focused attempt exposed a JSON::Any expectation error in the new
test fixture; the fixture was corrected without changing production. GREEN02
then passed formatting for 13 paths, the focused gate at 71 examples, and the
full declared roster at 187 specs / 2,300 examples, all with zero failures,
errors, or pending examples. Root's independent review was ROBUST for this
bounded parser, immediate-owner, and explicit-refusal contract.

See the [focused receipt](</opt/mldata_ssd/adamas-v2/include-member-20261018-01/verification-green-02/steps/green-focused-spec/step-result.json>)
(SHA-256 `f52609e463f7eaf2898d76286b5b8ed16b529b631c4fc1094fdc252e046cc787`),
[full receipt](</opt/mldata_ssd/adamas-v2/include-member-20261018-01/verification-green-02/steps/full-spec/step-result.json>)
(SHA-256 `cc8027ddaf8ee293d603b557854c8374650f7c7d10cd166e2ff1dfba4a059dca`),
[full stdout](</opt/mldata_ssd/adamas-v2/include-member-20261018-01/verification-green-02/steps/full-spec/stdout.bin>)
(SHA-256 `3e4ff2bf27b8e16d525f788342cabca391d38434af7c4a6a8550ca638bc6ebbf`), and
[format report](</opt/mldata_ssd/adamas-v2/include-member-20261018-01/verification-green-02/reports/green-format-check.json>).

On a source-owner or downstream-refusal failure, revert the Include dispatch,
kind, and validator together; do not weaken stored-field or transport checks
to obtain acceptance.

This evidence expires if the parser, Include or nominal-owner validator,
source index, V5 projection, HIR/native refusal, declared inputs, or toolchain
changes. Refresh the affected focused checks and the full declared roster
before restoring this status. This is not full Crystal compatibility or
complete source-closure evidence. The parser slice is incremental progress, not
evidence of successful S1/bootstrap.
