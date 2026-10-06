# Call-attached block parameter implementation plan

**Status: VERIFIED for the bounded syntax slice.** Parser, source ownership,
normalized projection, zero-parameter compatibility, adversarial probes, and
the final focused/format/public gates passed. Full-source parity and the
Crystal 1.21.1 S0 → S1 → S2 → S3 bootstrap remain open; no S1 is claimed.
The behavior and exclusions are specified in the [SDD](BLOCK_PARAMETER_SDD.md).

## Implemented slice

- Parse an ordered, nonempty list of distinct simple block-parameter names,
  source-own and validate name/header spans, and bind names within the block
  body with nested shadowing and restoration.
- Admit parameterized call blocks in method statements, local-assignment RHS,
  existing prefix-control body statements, and direct postfix `if`/`unless`
  condition slots, including `return`'s postfix continuation.
- Project a strict `call-block-params-v1` AST field superset, reject block-only
  fields on non-Blocks, preserve old zero-parameter wire bytes, and refuse
  legacy-schema loss of nonempty parameter metadata.
- Keep parser exclusions and native fail-closed behavior explicit. This syntax
  binding does not supply runtime capture, effects, or semantic variable
  identity.

## Verification result

The immutable seven-row fixture binds 771 bytes and 80 Pin nodes. Candidate
capture02 and its checker matched all seven trees/80 nodes; adversarial checks
rejected 27 wire mutations, 54 disabled contexts, 15 wrapper-context
laundering cases, and 12 forbidden headers, with the recorded positive
controls passing. Compatibility04 preserved the exact 1,926-byte
parameterless wire and rejected parameter metadata under the legacy schema.
The SDD records the exact paths and hashes.

Final-gate run03 is
`.cache/oracle/verification/call-attached-block/block-parameter-final-gates/runs/block-parameter-final-20261006-03/record.json`
(SHA-256 `643011010869aa1eb696b0b8e0c954828b8a599ee531d8ca93cf5242a6733a0c`).
It bound 2,251 stable inputs at HEAD `c4d5928a9e442c721208e185ba9afdf7d75d4344`:

- Focused parser/native specs: 119 examples, 0 failures/errors/pending.
- Exact dynamic formatter set: 15 Crystal files, check passed without edits.
- Exact dynamic public roster: 56 specs, 991 examples, 0 failures/errors/pending.

All three phases exited 0 without timeout or output cap. The pinned compiler
was Crystal 1.21.1, binary SHA-256
`a8dcc320d058107ee84f8504ce42d87d929e2a31ec7f7e41a08992079aaf4fe6`. The
fresh preflight and final result hashes are in the SDD.

The strongest falsifier tested whether postfix `If`/`Unless` wrappers can
launder a valid parameterized call into argument, operand, generic-expression,
or return-value contexts. The 15 rejection probes passed, along with 54
disabled-context checks and positive direct-condition and statement controls.
The result is **ROBUST within the measured parser, projection, compatibility,
and gate scope**.

## Open frontier and refresh conditions

The historical whole-source03 observation remains tree-free `Unsupported` at
decimal `next` `[1613,1617)` and raw-byte-range `=` `[986,987)`. Its 84-input
snapshot later differed only at the formatted block-parameter spec; the other
83 inputs, including parser/driver and both witnesses, matched. Treat it as
status evidence only, not full-source AST parity or prefix admission.

Still open are decoder/raw-byte-range completion, whole-source AST parity,
block capture/effects and native execution, full Crystal/stdlib compatibility,
and S0 → S1 → S2 → S3. Refresh a claim when any bound source, spec, fixture,
projection tool, checker, runner, compiler, target, or path resolution changes.
