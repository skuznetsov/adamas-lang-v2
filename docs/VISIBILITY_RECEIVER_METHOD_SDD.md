# Visibility-wrapped direct receiver methods

Status: **VERIFIED within the measured syntax and selected-projection scope**.
This slice admits direct `private` or `protected def self.name` methods in a
ClassDef or ModuleDef nominal body. It does not close the Adamas frontend or
the full S0→S1→S2→S3 compiler path.

This document and its 24-row matrix and 58-source closure describe the
historical `visibility-receiver-method-v1` packet. They are not the current
whole-source frontier. Visibility-wrapped ClassVariable OpAssign is a separate verified
syntax-and-selected-projection slice documented in
[the ClassVariable SDD](VISIBILITY_RECEIVER_CLASS_VARIABLE_SDD.md).

## Admitted boundary

The required owner chain is `ClassDef|ModuleDef -> final NominalBody -> one
source-authentic VisibilityModifier -> MethodDef`. The wrapper is `private`
or `protected`; the wrapped method's receiver token is exactly `self`, and its
Def visibility remains `Public`. Existing receiver-header rules remain in
force: an explicit result restriction, ordinary typed parenthesized
parameters when parameters are present, and the previously supported
no-parameter header. Resultless methods, untyped/defaulted/instance-variable/
`self` parameters, a `self` result with parameters, other receivers, nested or
transplanted wrappers, and non-nominal owners remain outside this slice.
Modifier-to-`def` source layout and keyword boundaries are checked; a newline
or a forged `privatedef` span cannot satisfy the owner relation. The body
policy and `case_disabled_statements` entry are unchanged.

The parser-status matrix contains 24 rows. The public pre-change RED had six
intended failures at the receiver-method barrier. The candidate matrix is 9
Complete / 12 Unsupported / 3 Rejected; its 9 selected Complete rows are the
six new forms and three existing controls. Both measured receiver-free
multiline visibility guards remain tree-free Unsupported. The exact matrix,
pin corpus, and run records are indexed in the
[evidence packet](../.landmark/evidence/visibility-receiver-method-syntax.json).

The selected projection check matched nine candidate trees against the
corresponding Crystal 1.21.1 pin trees (70 pin nodes), and exercised omitted
selector controls, prior-selector denials, and source/owner/body falsifiers.
The empty-body case derives its zero-width Nop point only from an authenticated
candidate body span equal to the source-owned closing `end`. A relocated point
is rejected at the source-end guard. The scoped normalizer change retains the
prior union selector branch; this slice has no fresh union projection run and
makes no new union-projection preservation claim. The checker is bounded to
these fixed fixtures and controls; it does not authenticate arbitrary wires
or prove whole-source AST parity.

## Evidence and remaining boundary

Crystal 1.21.1 pin commit `73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef`
accepted 20 and rejected 4 rows in the 24-row corpus (4,101 source bytes).
The selected pin subset had 11 accepted ASTs (96 nodes); the comment-gap row
was pin-Rejected. The candidate AST capture was stable for its recorded input
snapshot. The later pure-Python projection fix changed the final helper,
normalizer, and checker identities, so capture-time stability is not a claim
that all 1,887 capture inputs still match the final worktree. The final
projection run separately binds the captured wire and pin bytes to the final
Python checker/helper/normalizer hashes.

Focused syntax, ownership and native fail-closed tests passed (47 examples);
the full suite passed (798 examples); the six-path pinned format check passed.
The historical `visibility-receiver-method-source-v1` closure recorded by
this packet has 58 members,
630,561 bytes, and status-only comparison of pin Accepted 58 against candidate
Complete 6 / Unsupported 51 / Rejected 1. Six prior Complete paths remain
Complete. Its full AST parity and projection fields remain open. The closure
does not promote parser statuses into tree equivalence.

The full-suite first attempt's negative row `private def self.issue : Int32`
with body `1` became legitimately admitted. The fixture source was corrected
to `private def self.issue`, with no required result restriction; the
Unsupported assertion was unchanged. The resultless receiver form remains
outside this feature.

[`node_ref.cr`](../src/adamas_v2/frontend/node_ref.cr), SHA-256
`82096e23a9b2ad396467ef1a5953e2e4d1f14ef6a36c19146f146b3d689b8fa8`, remains
tree-free Unsupported in the private `self.issue_nonce` call block. Its
`@@next_nonce += 1_u64` barrier is bytes `[770,772)`, the `+=` operator:
class-variable `OpAssign` is admitted only at a method statement or
local-assignment RHS entry. [`nominal_prefix_resolver.cr`](../src/adamas_v2/semantic/nominal_prefix_resolver.cr)
separately remains Rejected at the method-name parse after `.`, bytes
`[783,789)`. These are later source barriers; no full-file parity, runtime,
native execution, or bootstrap claim follows.

The evidence is scoped to the recorded implementation/spec snapshot based at
HEAD `7f0445c89dda4b416bd5a100b1477d54f829c989`, Crystal 1.21.1 pin, 24-row
corpus, and the 58-member closure captured by this historical packet. Refresh
the affected gate if parser or validator code, source fixtures, projection
tools, pinned compiler, or closure profile changes. Reopen only the dependent
claim when a bound input changes or a counterexample appears.
