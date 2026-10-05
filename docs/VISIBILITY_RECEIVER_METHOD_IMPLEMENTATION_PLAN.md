# Visibility-wrapped direct receiver methods: implementation record

Status: **VERIFIED within the measured syntax and selected-projection scope**.
The implementation is the direct composition of existing visibility-wrapper
and `self`-receiver method behavior. The parser entry remains syntax-only; no
whole-source, runtime, native-execution, or bootstrap result is implied.

## Boundary and changed surfaces

Admitted shape: `ClassDef|ModuleDef -> final NominalBody -> private|protected
VisibilityModifier -> MethodDef(receiver = self)`. The wrapped Def retains
`Public` visibility. Existing receiver header constraints, source ownership,
modifier-to-`def` corridor, and body restrictions remain enforced. Ordinary
visibility methods retain their existing defaults.

The measured Crystal implementation/spec surfaces are
[`nominal_member_parser.cr`](../src/adamas_v2/frontend/nominal_member_parser.cr),
[`syntax_tree_validator.cr`](../src/adamas_v2/frontend/syntax_tree_validator.cr),
the visibility receiver focused and guard specs, the source-span parser and
native guard specs, and their linked corpus/projection tooling. The change did
not modify `method_parser.cr`. Exact input identities and boundaries are in
the [evidence packet](../.landmark/evidence/visibility-receiver-method-syntax.json).

## Gate results

1. **Pin and public RED.** Crystal 1.21.1 pin commit
   `73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef` ran the 24-row, 4,101-byte
   corpus: 20 Accepted / 4 Rejected; 11 of 12 selected AST rows were accepted
   (96 pin nodes). The public pre-change RED produced six intended
   receiver-barrier failures. Three direct/ordinary controls and the two
   multiline guards preserved their baseline outcomes.
2. **Candidate status and owner guards.** Candidate status is 9 Complete /
   12 Unsupported / 3 Rejected. The nine Complete AST targets are six intended
   wrapped methods plus three controls. The two pin-valid receiver-free
   multiline guards stay tree-free Unsupported. Keyword-boundary, modifier
   corridor, owner, selector, body, and prior-selector guards passed.
3. **Selected projection.** The final pure-Python run matched nine selected
   candidate trees against the pin (70 pin nodes); three omitted-selector
   controls, six old-selector denials, and six source/owner/body falsifiers
   passed. The empty-body Nop projection accepts only a candidate zero-width
   body at the authenticated source closing `end`; relocating it is rejected
   by that source-end guard. The scoped normalizer change retains the prior
   union selector branch, but this slice has no fresh union projection run and
   makes no new union-projection preservation claim. The ClassVariable
   OpAssign body denial remains explicit and exact. This fixed-fixture checker
   is not arbitrary-wire authentication or whole-source AST parity.
4. **Focused, format, and full suite.** Focused syntax/owner/native guards
   passed: 47 examples, zero failures/errors/pending. The actual format command
   checked the six recorded changed Crystal paths and exited 0. The full suite
   passed: 798 examples, zero failures/errors/pending. A separate pure-Python
   source-closure harness run passed 44 tests.
5. **Current source closure.** The fresh
   `visibility-receiver-method-source-v1` profile contains 58 source members
   (630,561 bytes). Pin accepted 58; candidate status is 6 Complete / 51
   Unsupported / 1 Rejected, and the six prior Complete paths remain Complete.
   This is status-only evidence: all closure AST parity and full-projection
   fields remain open.

The full-suite first attempt exposed a stale negative fixture: its source
`private def self.issue : Int32` with body `1` became legitimately admitted.
The fixture source alone changed to `private def self.issue` with no required
result restriction; the Unsupported assertion stayed unchanged. The
resultless receiver form is still outside the admitted contract.

Earlier focused attempts are retained as failed routes. Focused #01 stopped at
a compile error caused by a comma in a helper signature; focused #02 ran 47
examples but errored because a nested ModuleDef name is stored in path
children. Focused #03 is the passing run. These records are not combined into
the final green signal.

## Reproduction and evidence records

The focused Crystal command was the pinned compiler's `spec` invocation on
`spec/frontend/visibility_receiver_method_spec.cr`,
`spec/frontend/visibility_receiver_method_guard_spec.cr`, and
`spec/native/source_span_guard_spec.cr`. The full-suite command used the same
pinned compiler with the complete manifested 44-spec argv. The format check
used `tool format --check` on exactly:

`src/adamas_v2/frontend/nominal_member_parser.cr`,
`src/adamas_v2/frontend/syntax_tree_validator.cr`,
`spec/frontend/visibility_receiver_method_spec.cr`,
`spec/frontend/visibility_receiver_method_guard_spec.cr`,
`spec/frontend/source_span_parser_spec.cr`, and
`spec/native/source_span_guard_spec.cr`.

The selected Python check was run as:

```text
/opt/homebrew/Caskroom/miniconda/base/bin/python3.12 -B spec/frontend/check_visibility_receiver_method_projection.py --pin-capture .cache/oracle/verification/visibility-receiver-method-design/preparation/research/runs/visibility-receiver-method-pin-20261005-01/private/pin.stdout.raw --pin-corpus spec/frontend/fixtures/visibility_receiver_method_cases.json --candidate-wire .cache/oracle/verification/visibility-receiver-method-design/preparation/candidate-ast-v1/runs/visibility-receiver-method-candidate-ast-20261005-01/candidate-projection-wire.json
```

It exited 0; record SHA-256 is
`ec0de0daf833ac641a2e1f38db6217586ec38f1279b30f03c0bc8aff8668064d`.
The checker, projection helper, and normalizer hashes are recorded in the
packet and run record. The capture itself predates the final pure-Python
projection fix: its 1,887-input stable snapshot applies at capture time only.
The final Python run freshly binds current checker/helper/normalizer hashes to
the captured pin and candidate wire; it does not assert that all capture
inputs remain identical in the final worktree.

The final focused, format, full, pin, candidate, closure, and 44-test harness
record paths and machine-read digests are indexed in the
[evidence packet](../.landmark/evidence/visibility-receiver-method-syntax.json).
The closure result is
`.cache/oracle/verification/visibility-receiver-method-design/preparation/source-closure/runs/visibility-receiver-method-source-closure-20261005-01/source-closure-result.json`
(SHA-256 `2871764910f41a1feb287830c9b7ff89ebac9336c7fc9c8f91585503cc1a6c2a`).

## Residual boundary and refresh

[`node_ref.cr`](../src/adamas_v2/frontend/node_ref.cr) is still tree-free
Unsupported in the private `self.issue_nonce` call block. Its
`@@next_nonce += 1_u64` barrier is bytes `[770,772)`, the `+=` operator. The
current guard admits class-variable `OpAssign` only as a method statement or
local-assignment RHS. [`nominal_prefix_resolver.cr`](../src/adamas_v2/semantic/nominal_prefix_resolver.cr)
is separately Rejected at the method-name parse after `.`, bytes `[783,789)`.
These barriers prevent a full-file claim; no body-policy widening was made.

The SDD records exact behavior and excluded syntax. Refresh the dependent
gate if parser/validator behavior, the 24-row corpus, selected projection
tools, pinned Crystal inputs, or the 58-source profile changes. Roll back only
this parser/validator slice, its tests/fixtures/tools, and publication if the
owner or preservation guards fail; preserve immutable captures and failed
records for diagnosis.
