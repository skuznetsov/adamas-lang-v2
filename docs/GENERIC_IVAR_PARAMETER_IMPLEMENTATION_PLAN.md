# Generic types on nominal instance-variable parameters: implementation record

**Status: VERIFIED at the bounded syntax and four-fixture AST scope in the
[SDD](GENERIC_IVAR_PARAMETER_SDD.md).** Full-source AST parity, general type
semantics, and Crystal/stdlib/bootstrap compatibility remain open.

## Implemented slice

1. `TypeParser` grants the Generic root only to the measured nominal IVar
   parameter position. Nested positional Generic arguments and nullable suffixes
   remain recursive. Union/Grouped composition and Generic `Self`/other type
   slots do not gain this permission.
2. IVar parsing retains the Generic fact through parameter parsing and rejects
   a Generic-containing default at its authored `=` before publishing a tree.
   Existing Path/Nilable defaults remain admitted.
3. Complete-tree validation admits only the source shape whose IVar parameter
   has one restriction and no default, owned by a direct receiver-free method
   in the final nominal body of a ClassDef or ModuleDef. The method name is
   unrestricted. The per-parameter capability does not leak to later ordinary
   parameters.
4. The measured projection selector preserves Crystal's synthetic
   `Assign(InstanceVar, Var)`, child order, and source spans. Other native
   consumers remain fail-closed for the Generic parameter form.

The implementation is limited to syntax, representation, and ownership. It
does not resolve Generic names, check type arguments, specialize types, lower
or execute methods, or implement runtime semantics.

## Verification record

The captures use the stable V4 binding
`.cache/oracle/verification/generic-ivar-parameter-design/preparation/admission-v4/frozen-inputs.json`
(SHA-256 `d226040c68b4a2749ae99481e567b4115dbc23a1e35aa0431cbddf78b1a4de75`):
1,910 physical inputs, 57 production files / 619,345 bytes / 43,966-byte
maximum member, pinned Crystal 1.21.1, and no-clobber paired capture labels.
The capture records and raw streams are immutable.

| Check | Result and record |
| --- | --- |
| Pre-implementation source RED | 12 examples / 5 failures / 0 errors / 0 pending; [record](../.cache/oracle/verification/generic-ivar-parameter-design/preparation/public-red-v1/runs/generic-ivar-public-red-20261005-01/record.json), SHA-256 `bf87dd7efa4fb44c2d34ea5a49e1966760f65ed277da25cb827816f5349a8981`. |
| Paired status | 18 pin Accepted; candidate 4 Complete / 14 Unsupported. All seven production witnesses advanced to later Unsupported barriers. [Record](../.cache/oracle/verification/generic-ivar-parameter-design/preparation/admission-v4/runs/generic-ivar-status-20261005-04/record.json), SHA-256 `382f29102edb2e715131bcc7539e2ee5a1f6337a4086e46d8af231c15755786c`. |
| Full-AST capture and projection | Four normalized pin/candidate trees matched, with 56 pin nodes / 66 candidate references / 328 source bytes; the projection reconstructs five synthetic IVar assignments. [Capture](../.cache/oracle/verification/generic-ivar-parameter-design/preparation/admission-v4/runs/generic-ivar-full-ast-20261005-04/record.json), SHA-256 `cafadda633755d4ecdbee18c3864020f86668549323667511819fee510767853`; [projection GREEN](../.cache/oracle/verification/generic-ivar-parameter-design/preparation/projection-green-v1/runs/generic-ivar-green-20261005-02/record.json), SHA-256 `9eb1df54e72ec9c67810529e42a997791ad3714e6375261ab570b127be1e018a`. |
| Focused syntax and guard checks | 12 + 13 examples, all passing; the guard set includes source owner/default denials and a Generic IVar native fail-closed donor. [Focused](../.cache/oracle/verification/generic-ivar-parameter-design/preparation/public-green-v3/runs/generic-ivar-focused-green-clean-20261005-03/record.json), SHA-256 `d676970e84c358aa9582f709dbd93ec67039c46c063abb337fc5177dfd925ea5`; [guards](../.cache/oracle/verification/generic-ivar-parameter-design/preparation/public-guards-v3/runs/generic-ivar-guard-green-clean-20261005-03/record.json), SHA-256 `e34ee592310ea6d50b58baf8db6c9375b25790fb94060d9e69d57ae00a2f8486`. |
| Existing regression and full suite | 406 relevant and 769 full examples; no failures, errors, or pending. [Relevant](../.cache/oracle/verification/generic-ivar-parameter-design/preparation/regression-v1/runs/generic-ivar-regression-relevant-20261005-01/record.json), SHA-256 `531dbf672144fe10eb8505e2d34323e58d90e2aa08e7f8babd54dabda25173e0`; [full](../.cache/oracle/verification/generic-ivar-parameter-design/preparation/regression-v1/runs/generic-ivar-regression-full-20261005-01/record.json), SHA-256 `ec6c5235d548a96afc96e7ceefaa8c9b368fd799ba697c99c2ae7941a87f8074`. |
| Format | Exit 0 over eight declared targets with stable inputs and empty streams. [Record](../.cache/oracle/verification/generic-ivar-parameter-design/preparation/format-check-v1/runs/generic-ivar-format-check-20261005-01/record.json), SHA-256 `62bd7da61c5604c2f162518ffa8c9d6fdbae8748108fab59203814afce0d3c5a`. |
| Fresh whole-source status | Pin accepted all 57; candidate 4 Complete / 53 Unsupported. This gate records parser statuses only; all full-source AST projection/parity fields remain open. [Closure result](../.cache/oracle/verification/union-type-design/preparation/source-closure/runs/generic-ivar-closure-20261005-01/baseline-20261005-01/source-closure-result.json), SHA-256 `f8b4b8895ec5ddea13e8207f2af5c0805b4d4ff1b120cc002a5cbdbfe0da26e5`. |

The public RED is the behavior signal. Admission-v2's pin link setup failure
emitted no cases; V3's first full-AST projection rejected a candidate wire
envelope because absent optional fields were serialized as `null`. Those
failures are retained but do not count as language outcomes. V4 used the
established optional-payload omission convention. An older standalone RED
checker source was not retained; the later prior-API-absence probe is not a
substitute and is not used as evidence here.

The SDD and plan supplied to V4 are preserved as exact pre-capture copies under
`.cache/oracle/verification/generic-ivar-parameter-design/preparation/admission-v4/docs-pre-capture-20261005-01/`.
The current publication documents are post-capture updates; the copies, not
these mutable publication files, are the capture-time document lineage.

## Next frontier and refresh conditions

The fresh 57-source status run confirms 4 Complete / 53 Unsupported; `src/adamas_v2/frontend/source_span_syntax_payloads.cr` remains Complete, while each of the seven selected witness rows advances past its prior Generic-annotation barrier to a later Unsupported point. The first current barrier is `src/adamas_v2/frontend/source_revision.cr`, Unsupported at `[2594,2628)` with “source suffix is outside the parser slice”. The `src/adamas_v2/semantic/nominal_inventory.cr` suffix `[2266,7155)` is also Unsupported. These require separate measured grammar slices; do not widen the Generic IVar change to absorb them.

Refresh the affected source capture, projection, or closure gate if its
production inputs, tests, fixtures, serializer, normalizer/checker, pinned
Crystal source/compiler, source membership, or child environment changes.
Withdraw only the affected bounded claim if a refresh fails. Preserve the
independent visibility-method IVar assignment slice and its evidence.
