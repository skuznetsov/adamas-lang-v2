# Generic annotations on direct nominal owners: implementation plan

**Status: VERIFIED only at the bounded syntax, exact projection, preservation,
and fail-closed consumer scope in the [evidence packet](../.landmark/evidence/generic-annotation-owners.json).**
This CAUTION change was implemented from base HEAD
`027e1e2f20fc1fa05dc7c7455de1a8caaad758f8`. Full Crystal 1.21.1 language and
standard-library compatibility and `S0 → S1 → S2 → S3` bootstrap remain open.

## Admitted boundary

The existing Path/Generic/Nilable grammar is admitted at two additional
source-owned positions: a direct stored field represented by
`TypeDeclaration([InstanceVariable, type])`, and a direct implicit `getter`
Call with exactly one `TypeDeclaration([Var, type])` child. Both declarations
must be direct members of the final `NominalBody` of a ClassDef or ModuleDef.
Existing struct/abstract ClassDef flags and enclosing nominal visibility
wrappers are preserved. The exact field target, getter keyword and target name,
colon/type spans, child order, and complete ancestry are source-validated.

Generic and Nilable ancestry terminates only at those precise owner slots.
Getter-like calls forged under a method or block, receiver or parenthesized
calls, member-level visibility wrappers, arbitrary setter-like calls, and
Generic moved through an outer Nilable are rejected by the tree owner check.
A Generic tree parsed from an admitted field/getter remains unsupported by
native scalar lowering. No generic resolution, specialization, field access,
runtime behavior, or type inference was added.

The method-only `generic-types-v1` surface and default legacy 43-row route
remain unchanged. The explicit v2 schema covers the richer owner AST fields
and uses `call-block-full-ast-v1`; its full-AST set contains eight owner forms
(four ordinary ClassDef/ModuleDef owners and four struct/abstract preservation
forms) plus ten preserved method controls. The original v1 method fixtures
remain byte-immutable.

## Completed evidence

- Behavioral RED: the four measured direct-owner examples required `Complete`
and exact topology; all four failed on the predecessor's `Unsupported` result,
with no setup/compiler errors. Record:
  `.cache/oracle/verification/class-variable-call-block-implementation/runs/gowner-red-20261003-01/record.json`
  (SHA-256 `f58d1e99e882506bc2f8d829e4292feffd83240f191f7951d40410f2d170398e`).
- Focused frontend/native specs: 52 examples, zero failures/errors/pending.
  Record:
  `.cache/oracle/verification/class-variable-call-block-implementation/runs/gowner-focused-20261003-02/record.json`
  (SHA-256 `113aa234f559353e6f3326332c587c530e166ca629dc1507ade0d1bb592492ab`).
- Full Crystal suite: 416 examples, zero failures/errors/pending. Record:
  `.cache/oracle/verification/class-variable-call-block-implementation/runs/gowner-full-spec-20261003-01/record.json`
  (SHA-256 `00554b9818c9143c5a260817a13aa2f18e37127e829d4deee970f4b087b00cf0`).
  Two projection-only tools changed after this run; the final projection lineage
  below binds the current projection tools. Production and spec inputs remain
  unchanged from the suite snapshot.
- Pinned Crystal formatter `--check` passed for the nine changed production
  and spec Crystal files. Record:
  `.cache/oracle/verification/class-variable-call-block-implementation/runs/gowner-format-20261003-04/record.json`
  (SHA-256 `808ed007088686d12d5a22641a292bb4884094c7766ccbfada92ca8c58ef07ee`).
- The v2 nominal fixture has 39 rows: 22 oracle, 12 Unsupported, and 5
  Rejected. The full-AST provenance has 18 fixtures / 157 pin nodes: eight
  owner forms plus ten method controls. The original v1 method fixtures
  remain 10 / 90 pin nodes. Fixture hashes and embedded pin provenance are
  linked from the evidence packet.
- Final projection verification retained the failed earlier attempts and
  completed through bounded continuations: 29 child wire captures from the
  `-02` lineage were reused. The seven `-04` continuation checks matched the
  expected exit vector `[0, 0, 0, 0, 0, 2, 1]`: five positive checks and two
  negative CLI guards. Its outer attempt then failed on inline Python
  construction with `SyntaxError` at `;def capture`, before normalizer
  compatibility behavior could be tested; it did not establish a behavioral
  normalizer failure or a composite PASS. Three checks in the `-05`
  continuation exited 0 and its checker reported PASS for v1 10/90, v2 18/157,
  two typed controls, and three exact owner/schema mutants. This is not
  represented as one uninterrupted passing batch. Record paths and hashes are
  in the evidence packet.
- Whole-source closure remains a status census, not a full parser/parity
  result: 50 production files / 516,152 bytes (largest 40,880), within the
  unchanged 65,536-byte per-file and 524,288-byte aggregate caps. Pin accepted
  all 50; candidate status is 1 Complete / 49 Unsupported. The original run
  wrapper's `checks_passed` is false because it expected
  `candidate.stdout.log` while the authenticated stream is
  `candidate.stdout.json`. A separate offline validator authenticated the
  preserved capture without invoking a compiler: zero candidate status/phase
  changes, ten first-diagnostic changes, five source identity changes, and
  all 50 pin rows accepted. Full projection/parity remains open for all rows.

## Reproduction and refresh

The exact bounded commands and bindings are recorded in each run record and
curated in the [evidence packet](../.landmark/evidence/generic-annotation-owners.json).
The focused test entry points are the generic owner positive and guard specs,
the migrated generic guard spec, `generic_type_syntax_spec.cr`, and the native
SourceSpan guard spec. Refresh the affected evidence when producer/spec bytes,
fixtures, projection serializer/normalizer/comparator, pinned Crystal source or
binary, resource caps, or claim scope change. Do not interpret a changed first
diagnostic as full-source completion or AST parity.

## Adversary and rollback

The strongest exercised counterexamples are a source-valid getter tree placed
under a method or block, a Generic subtree transplanted through Nilable into an
unrelated owner, a source-mismatched getter target, and a direct parser-created
Generic ref passed to native lowering. The owner guards reject those malformed
or out-of-slice trees, and native lowering stays fail-closed. The evidence
packet's ROBUST verdict is limited to these bounded owner, projection, and
consumer checks; it is not general hostile-wire authentication.

If any denied owner is admitted, exact AST fields drift, or the legacy default
route changes, roll back only this owner extension, its explicit v2 projection
branch, and its new fixtures. Preserve the earlier method-only Generic slice
and unrelated workspace changes. Full Crystal/stdlib compatibility and S0–S3
remain the active umbrella objective.
