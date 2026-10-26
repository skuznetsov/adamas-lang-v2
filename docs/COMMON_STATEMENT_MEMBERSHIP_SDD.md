# Common statement membership for local multi-assignment

**Status: Historical verification for the earlier membership boundary below.**
Consult the [current Common Multi-Assignment Grammar contract](COMMON_MULTI_ASSIGN_GRAMMAR_SDD.md#current-contract)
for present admissions; receipts below remain tied to their recorded source state.

## Historical boundary (superseded)

Allow a source-authenticated local `MultiAssign` as an immediate statement in
the branch bodies of prefix `if`/`unless` and the bodies of prefix
`while`/`until`. Root and receiver-free method origins are distinguished by
the existing lexical-provenance stack while the parser uses its existing
`ControlBody` and `WhileBody` statement slots; there is no dedicated
root-control slot. Membership follows authenticated syntax edges and lexical
provenance, rather than one parser slot name.

The first slice preserves file-root and receiver-free method-body admission,
and adds root and method prefix-control bodies. It keeps local-only targets
and the existing ordered target/value, binding, and source-layout checks.
Postfix controls, mixed or instance-variable targets, call arguments,
conditions, typed initializers, tuple elements, and Proc/function/nominal
bodies remain controls. Case, exception, and begin-owned bodies are not
admitted through the shared `ControlBody` label. An `if` nested inside an
expression does not make that expression a statement owner. No wire or
persisted syntax fields are added.

A method `CallBlock` does not transfer method-body statement ownership to a
nested conditional. Its local multi-assignment remains Unsupported in this
slice, even though the same conditional body is admitted directly in a method.

## Validation contract

Ownership is a private, per-tree validation fact. A candidate assignment must
be an immediate child of an admitted body, or an immediate member of that
body's `Expressions` sequence. The validator authenticates the body and
sequence spans, source order, and complete separators through the branch or
loop boundary. It must not infer permission from an arbitrary ancestor chain
or parent links alone. Statement membership and lexical binding context are
separate: the existing binding pass decides which reads are local, while this
check decides whether the MultiAssign occupies a statement slot. Thus an
authenticated If inside a Call argument may own its branch statements, but the
MultiAssign itself receives no membership from the Call argument edge.
Existing source validation remains responsible for the local-only assignment
grammar; the ownership check composes with it rather than replacing it.

Body sequence order is significant: a later statement may read a local
introduced by an earlier multi-assignment. Singleton and multi-statement
bodies need equal membership guarantees. Nested `if`/loop compositions are
admitted only through their own validated body edges. Missing, clipped, or
forged separators and reparented assignments remain invalid.

## Evidence and completion

The frozen candidate run at HEAD `35df27755ff7ae2ff78167caad1d9451c583639b`
records the prefix-`if` local assignment as `UnsupportedSyntax` at `[46,47)`;
the authenticated receipt is
[`receipt.json`](/opt/mldata_ssd/adamas-v2/multi-assignment-boundary-candidate-20261023-01/run-01/receipt.json)
(SHA-256 `a7dc1341bdb5189ebed986e98dcc572ee0ea0a863b2f598f41a11f41de81ecf9`).
The new spec covers public-parser root and receiver-free method controls for
`if`, `unless`, `while`, and `until`, including singleton and ordered
multi-statement membership with sequential local reads, branch-chain members,
nested controls, and the existing method-CallBlock refusal. Focused-03 passed
30 examples with no failures, errors, or pending; its receipt is
[`result.json`](/opt/mldata_ssd/adamas-v2/common-call-block-gates-20261023-01/multi-assignment-control-body-focused-03/result.json)
(SHA-256 `95a91a6a18ad3bc8d729b88eea5089bc618ffc9dd3fd49238749fde2e852a1fe`).
Format-12 passed on the 12 nonfixture parser/spec Crystal paths; six new fixture
files were outside that formatter roster. The unfiltered suite
passed 3,359 examples with no failures, errors, or pending in 137.504 seconds
on 823 stable inputs; its result is
[`result.json`](/opt/mldata_ssd/adamas-v2/common-call-block-gates-20261023-01/multi-assignment-control-body-full-01/result.json)
(SHA-256 `7226c3de62af7fd5e1471745f35176791ca70358df573d9c22a5b2cbbfd70a54`).

WholeAST-328 recorded 250 matches, 44 both-refused rows, 32 incomparable
rows, two known unsupported gaps, and zero comparable mismatches. All 322
baseline full records were preserved by fixture identity, and the six new
records matched. The 93 Python self-tests passed. This is a selected
projection, not whole-corpus parity. Its receipt is
[`receipt.json`](/opt/mldata_ssd/adamas-v2/multi-assignment-control-body-wholeast-328/whole-ast-diff-p0c7p482/receipt.json)
(SHA-256 `30522e12dbb694821c0d188af6d80a12b200deddbcb998553040226d72fb63db`).

Source-capture v33 is Stable / closure Rejected / readiness NotReady at 205
units (86 Complete, 119 Unsupported, 0 Rejected). It compared all 202 prior
URIs, preserved all 85 prior Complete units, removed none, and added three
Unsupported modules. The only existing-unit status change is
`multi_assignment_ownership_validator.cr` from Unsupported to Complete. The
first remaining source diagnostic is `src/sync/mutex.cr` at `[2166,2174)`, a
mixed local/instance-variable target. The authenticated report is
[`probe-report.json`](/opt/mldata_ssd/adamas-v2/common-statement-membership-source-capture-20261023-01/capture-01/probe-report.json)
(SHA-256 `daf0c7ac5257cf241d52075b120f39064c7479e9566e763e7ea3e1a35e333e1b`),
with [receipt](</opt/mldata_ssd/adamas-v2/common-statement-membership-source-capture-20261023-01/capture-01/receipt.json>)
(SHA-256 `5cecbc5c6776dc728b37b92a8217a03244f17beb8b1fc81016a0d9dd1b4f9c8c`)
and [cleanup record](</opt/mldata_ssd/adamas-v2/common-statement-membership-source-capture-20261023-01/capture-01/cleanup.json>)
(SHA-256 `d2dea386ad0da1738d957d2cccc1169777176268f25129a25cb3e3890b79ceb5`).
This bounded census does not establish source closure. The tests and projection
also do not establish native lowering, runtime binding, wire changes, general
Crystal compatibility, or bootstrap behavior. The adversarial tests retain the
refusals listed above and reject forged or clipped membership.
Rollback is the pre-slice commit `35df27755ff7ae2ff78167caad1d9451c583639b`.

The receipt-bearing focused gate used the audited local wrapper:

```sh
/opt/homebrew/Caskroom/miniconda/base/bin/python3.12 -I -B /opt/mldata_ssd/adamas-v2/common-call-block-gates-20261023-01/run_check.py \
  multi-assignment-control-body-focused-03 180 \
  spec/frontend/multi_assignment_control_body_integrity_spec.cr \
  spec/frontend/multi_assignment_integrity_spec.cr \
  spec/frontend/statement_membership_integrity_spec.cr
```

For a repository-portable reproduction, run:

```sh
python3 scripts/test.py -- spec/frontend/multi_assignment_control_body_integrity_spec.cr spec/frontend/multi_assignment_integrity_spec.cr spec/frontend/statement_membership_integrity_spec.cr
```

This portable command is not an additional verification result. Refresh the
focused, full, formatting, projection, and source-capture checks after changes
to parser, validator, specs, fixtures, oracle, source inventory, or pinned
compiler profile. This capture's Stable status is not a source-closure claim.

## Residual questions

The shared statement-membership seam is constructed only when a tree contains
`MultiAssign`, after topology and source-owner validation. Postfix bodies,
mixed targets, broader control forms, and native/runtime semantics are
separate frontiers.
