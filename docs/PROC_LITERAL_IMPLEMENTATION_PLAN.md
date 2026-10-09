# Proc literal implementation plan

**Status: VERIFIED for the scoped implementation in [PROC_LITERAL_SDD.md](PROC_LITERAL_SDD.md).** This verification is precommit: the tested working tree was based on HEAD `0113bf4c349ad919824adbec0938030d1280873a`, with stable per-run input snapshots. No commit or push is recorded here.

## Completed work and checks

The parser, source-shape validation, temporary binding scope, owner validation, native refusal, and candidate v4 structural transport are implemented. The API-only preimplementation RED measured two `Complete` expectation failures and printed `expected an expression after -`; the raw output does not establish issue status or span.

The final gates passed:

| Gate | Result | Record | Input snapshot |
| --- | --- | --- | --- |
| Format48, exact 20-path `--check` | exit 0 | `4545b456c7abd1584690e2df8c3a7c63dfe16af26741765d55edd27ad82b6a5e` | 2,461 inputs, `890f4904ae895f464c8026e4402e2b3d63b8adabff81f0815ba3b808c77d499e` |
| Focus06, four Proc specs | 28 examples; 0 failures/errors/pending | `786f62b3cdde43d729583ea98d729876d8246cdf0d24ff801b3934407b2e3f47` | 2,460 inputs, `531aca34d6d24fd2f181ad75693e329033db41dc0ff8552a982b91bd838041b3` |
| Pin fixture observation | 48 nodes, including 3 Proc nodes | `ee41f5276c3ff2167f722abd356f43dc7b67d6115c7b7d6159d16f9a9086571f` | 4,150 inputs, `782e3aa1b29e9f45dcde5a0270a308911deaaecece6eeb8bbba7535345d0aba8` |
| Fixed v4 serializer | exit 0; artifact 25,053 bytes | `85665f8240198fe3884bfa68507d404ab17266fa96bdea8b0cc22ad15a1f2823` | 4,091 inputs, `eae560cf4272ef1b97a96fa3c23ad7f9da93c0721580b842012506bc3f5e44e6` |
| Fixed v4 strict reader | exit 0; 29 controls accepted | `300f023ace121b44318ab396dc0701a571fe6dfd6bbfedddec70458afc99227d` | 4,094 inputs, `2c56f94181aff2377390fd260b736460ab39e18027938fa31690f318e7e72a1e` |
| Dynamic full suite | 105 specs; 1,449 examples; 0 failures/errors/pending | `ca9b74d0e35d7b06b34b53915027d37b037225ca7e9fb00ebf7e8c69759d8379` | 2,460 inputs, `531aca34d6d24fd2f181ad75693e329033db41dc0ff8552a982b91bd838041b3` |

The full-suite stdout SHA is `893a02edc687eeb69292491004cba0156d7d19d8930e23488c7c051d7df3b710`. The only final stderr is the known 184-byte linker search-path warning, SHA `7b0ef3189fcd86dcdd4fc70b3b9e8ef2a1c7117a541c53b17a3ad47d260d2743`. The runs reached no timeout or output limit. Gate records, prechild snapshots, and raw streams are retained under `.cache/oracle/verification/owner-static-method/test-gate/runs/`; the curated evidence index is [proc-literal-syntax.json](../.landmark/evidence/proc-literal-syntax.json).

The selected Pin capture and the candidate wire reader are distinct evidence. The Pin capture is a fixture observation, not parity. The serializer producer writes the artifact consumed by the strict reader; the reader validates structural source-bound wire shape and adversaries, not deserialization, normalization, or equality. The native check is refusal-only, with a scalar `42` control. Root's source/adversary verdict is `ROBUST` within the SDD's declared scope.

## Failure history retained

The early attempts do not count as passing gates: format41 found four formatting changes; format43 selected 19 paths but its run omitted one; focus01–04 stopped at compile/setup defects; focus05 reached examples with 11 failures, including two incorrect expectations about the `@session` node kind and top-level block owner fixture, and source review identified the missing Proc-only `ParserRun` atom bridge; and reader01/02 failed before the checker correction used by reader03. The two-example API-only RED is the measured preimplementation behavior. Final claims use only the passing format48, focus06, serializer01, reader03, Pin07, and full11 evidence above.

## Remaining frontier

This Proc slice is complete only within its stated parser, ownership, refusal, and structural transport scope. It does not establish runtime execution, type inference/checking, native lowering, LSP behavior, general Crystal/stdlib compatibility, current whole-source AST parity, or S1/bootstrap.

The next sequence is separate tooling implementation and its commit, followed by a new clean-HEAD source census, v4 view, capture, and replay. Those operations must bind the resulting clean commit and current source set; the precommit receipts above do not transfer to that state. Do not start a full Pin matrix or broaden Proc semantics without a new source-backed slice and falsifier.
