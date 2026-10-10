# Break/Next statement syntax and projection

Status: **VERIFIED within the bounded syntax, selected Pin projection, current-v4 transport, and native-refusal scope below.** The implementation was tested on reviewed precommit working-tree bytes based on `c3b170128406187081851f038890b7962a7dd79b`; it is not a clean-HEAD corpus result. The earlier capacity prerequisite at that commit is complete.

## Boundary

The parser admits a bare `break` or `next`, or one optional expression separated from the keyword by horizontal whitespace, only in the statement/body routes listed below. The optional value is the existing expression subset; this parser admission does not imply that the full expression family has Pin projection. The bounded projector accepts only a source-authenticated `NumberLiteral` value. Adjacent operator spellings (`break+1`, `next-1`), and immediate or whitespace-separated parenthesized values remain outside this slice.

Pinned Crystal 1.21.1 observations distinguish those forms. The retained delimiter observation at `/private/tmp/adamas-v2-break-next-root-delimiters-20261010-01/verified-observation.json` (record SHA-256 `9463cf2c84c461fa3e110ea0cb550451cb6895d7ef37acf66503a4ac815c02b4`) and adjacency record `/private/tmp/adamas-v2-break-next-root-adjacency-20261010-03/record.json` (SHA-256 `817e933626f3b032824a1a042ffcab52c0489efe9176371aed255d20174df644`) show that adjacent `+`/`-` forms produce a transfer with no value under an enclosing operator call, whereas whitespace-separated signed numbers are transfer values. Parenthesized values have a distinct upstream child/span shape and are not represented by this candidate slice. The four full-AST comparisons therefore use only their exact admitted fixtures, not these excluded forms.

Each transfer node uses the appended `Break` or `Next` kind. It has the standard full node fields with empty/default unrelated metadata, a source-owned half-open span from the keyword through the optional value, and zero or one ordered expression child. The current-v4 map appends kinds 73 and 74; the older v1-v3 mappings remain unchanged. A separate transfer ownership validator checks the complete tree; the parser grant is not serialized as authority.

## Admitted statement ownership

A transfer is syntax, not proof of a legal loop target or of control-flow execution.

- Receiver-free and visibility-wrapped method bodies admit direct statement transfers and the existing nested If/Unless/While and Case body routes. The already-authenticated typed direct-self Case-arm route remains a separate admission. A bare direct-self method root does not receive this grant.
- The existing typed owner-static `self`/zero-argument/explicit-`Int32` method corridor admits a transfer only in an admitted `While` body (child 1). The method root and While condition (child 0) do not receive that grant.
- A real callback is independent: a transfer may occur in the `Block` body at `CallWithBlock` child 1 when the callback host and full ancestry match the measured direct-statement, assignment-RHS, postfix-If/Unless-condition, or explicitly tested `Not`/operator-left routes. It does not legalize transfers in the containing value, condition, call arguments/receiver, parentheses, or an unrelated callback. The validator checks exact parent edges back to a method owner rather than treating `CallBlockBody`, `MethodBody`, or generic control depth as permission.

Expressions list wrappers are transparent only on an admitted body edge. The exact owner and edge rules are implemented in `LoopTransferOwnershipValidator`; source-authentic denied-slot grafts are part of the checker. This is a bounded syntax admission and does not decide whether a transfer has a runtime target.

## Consumers and evidence

The native lowerer refuses the two tested *valued* transfers at the transfer span before decoding the `Int64` child. No Break/Next execution, target analysis, native lowering, or zero-value native refusal result is claimed. The exact current-v4 wire checker and four-fixture projection checker pass at their independently recorded inputs.

The integrated DoD passed five checks with 273 stable before/after bindings. Run-02 revalidated the helper after removal of one trailing newline byte; run-01 is retained as historical evidence for the prior helper bytes. The compiled public suite passed 1,497 examples; the exact 17-path Crystal format gate passed. Four pinned Crystal 1.21.1 full-AST fixtures match exactly (37 Pin nodes total): bare zero value, one whitespace-separated numeric value, postfix If, and callback `Not`/If body. The checker also passed nine transfer mutations, eight source-owner controls, thirteen direct Pin-schema controls, three selector refusals, and three projector lifecycle/cleanup controls. Two further positive projector cases exercise typed owner-static `While` and typed self-callback trees; they are candidate-only checks and are not counted as Pin parity. The v4 wire checker separately passed.

The root adversary verdict is **ROBUST only within this declared syntax, selected projection, transport, and valued-refusal scope**. The evidence packet [`break-next-syntax.json`](../.landmark/evidence/break-next-syntax.json) binds the records and the source/fixture hashes. After the atomic feature commit, a fresh census/view/capture/replay is required before making a current-corpus claim; the prior H9e62e chain is historical for the earlier source state.

## Residual limits and decay

This slice does not establish target legality, control-flow semantics, execution, general native lowering, general Crystal/stdlib compatibility, all-source Pin parity, or `S1`/bootstrap. Transfer projection is source-bound and capped at 256 ancestry levels; this is a projection-helper bound, not a parser-depth guarantee. Any change to a bound implementation, checker, fixture, current-v4 schema/wire helper, or pinned compiler input decays the corresponding evidence and requires the affected gate to be rerun. The post-commit source-corpus chain remains the next current-state signal.
