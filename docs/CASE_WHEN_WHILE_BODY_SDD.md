# Case in an ordinary method `while` body

**Status: IMPLEMENTED; the focused syntax/owner, formatting, and full-suite
gates pass within this bounded slice.**

## Boundary

Admit a source-authenticated `case` as a direct statement in a `while` body
owned by a receiver-free method directly under the final `ClassDef` or
`ModuleDef` `NominalBody`. Existing visibility wrappers remain subject to the
Case owner validator. In a one-statement loop body the Case is While child 1;
with siblings, it is a direct child of the ordered `Expressions` node at While
child 1.

`ControlFlowParser` selects `WhileBody` only when the enclosing statement slot
is `DirectMethodBody` or `DirectVisibilityMethodBody` and the active scope is a
loop-transfer method host. Every other `while` keeps the generic `ControlBody`
slot. `CaseWhenOwnershipValidator` authenticates the While child-1 edge, the
While token/body shape, ordered statement-container spans/separators, and
nominal method owner. The enclosing MethodBody and While containers are checked
for ordered, source-separated children; the normal full-tree validator remains
responsible for sibling node shapes. Existing Case-arm statement rules are
unchanged.

The grant composes through an authenticated Case arm: a direct Case in the
While body may have an arm containing an `if` whose body contains another Case.
A generic `while` → `if` → Case remains unsupported. Both While ownership paths
require the actual target at the While edge to be a direct Case; an inherited
Case-arm flag does not grant arbitrary descendants through If/Unless or nested
While bodies.

The While condition and generic nested control bodies do not gain this grant:
in particular, a Case nested under an If/Unless directly in the While body, or
under a nested While, remains unsupported. An If inside an already admitted
Case arm continues through the existing Case-arm owner route, including nested
Case composition. Receiver methods, callbacks, functions, and top-level code
remain outside the new grant. Existing direct `break`/`next` authorization is
preserved; this slice adds no transfer semantics. Case subject/arm ordering,
source spans, separators, and closing `end` keep their existing validation. No
evaluation, lowering, runtime, or Crystal-compatibility claim is made.

## Falsifiers and verification

The initial gap was observed in three private helper loops at
`prefix_not_support.cr:[1553,1557)`,
`receiver_brace_postfix_control_source_index.cr:[2262,2266)`, and
`empty_typed_array_validator.cr:[4397,4401)` in the bounded compile-session
capture. These refusals motivate this slot; they do not establish source
closure or whole-language coverage.

Adversarial REDs exposed two ordered-container mistakes: the first reused the
Case-arm whitelist for an ordinary MethodBody containing an admitted
`GenericApplication` sibling (10 examples, 0 failures, 1 error); the second
reused it for a While body containing a `TupleLiteral` sibling (11 examples,
0 failures, 1 error). A later RED found that granting `WhileBody` through an
outer `if` or nested `while` reached the owner validator and raised instead of
returning a tree-free unsupported result (13 examples, 0 failures, 2 errors).
The final validator authenticates ordered container geometry while leaving
sibling-shape validation to the full-tree validator; the parser grants the
special slot only in the direct method-host context. The retained RED receipts
are [GenericApplication sibling](</opt/mldata_ssd/adamas-v2/case-when-while-body-20261018-01/verification-04-red/steps/generic-sibling-red/step-result.json>),
[TupleLiteral sibling](</opt/mldata_ssd/adamas-v2/case-when-while-body-20261018-01/verification-06-red/steps/tuple-while-red/step-result.json>), and
[nested-owner refusals](</opt/mldata_ssd/adamas-v2/case-when-while-body-20261018-01/verification-08-red/steps/focused-case/step-result.json>).

The focused Case spec has 15 examples: direct Case and multi-statement While
bodies, direct `break`/`next`, semicolon separators, admitted `GenericApplication`
and `TupleLiteral` siblings, nested Case-arm composition, method siblings, and
tree-free parser refusals for generic nested control owners, receiver methods,
and callbacks. A separate direct-validator control rejects a forged If child at
the While owner edge with `ArgumentError`; its constructed graph does not imply
universal forged-tree rejection. Verification-11 RED14 exposed the composition
bug: its 14-example run had one owner-validator error, `While-body Case cannot
inherit a nested Case grant through If/Unless`. Verification-12 then passed
formatting for the six owned parser/spec paths and the focused Case spec plus
31 loop-transfer controls (46 examples, 0 failures/errors/pending). Its 11
declared repository inputs were unchanged before/after; that declared set is
not a complete process-read closure. Final verification-02 passed formatting
for six paths and all 177 explicit specs (2,239 examples, 0 failures/errors/
pending) at base HEAD `55d01a9076fd812be07fc4717d19728087e466c8`. Its 203-row
repository input manifest (`13f96b8df493f8e10002bd6572019ca7112a181d04244c1ff3a7adeffe294ec5`)
was unchanged; it also is not a complete process-read closure. See the
[RED14 receipt](</opt/mldata_ssd/adamas-v2/case-when-while-body-20261018-01/verification-11-red/steps/nested-composition-red/step-result.json>),
[focused receipt](</opt/mldata_ssd/adamas-v2/case-when-while-body-20261018-01/verification-12-green/steps/focused-specs/step-result.json>),
[final format receipt](</Volumes/Nata's Data/MLData/adamas-v2/case-when-while-final-verification-20261018-02/steps/format-check/step-result.json>),
[full-suite receipt](</Volumes/Nata's Data/MLData/adamas-v2/case-when-while-final-verification-20261018-02/steps/full-spec/step-result.json>)
(SHA-256 `5210ef82adb0e4eb11389c87d8c076f646b5967f0140d4a3c59ce153bde7da2f`), and
[final-gate report](</Volumes/Nata's Data/MLData/adamas-v2/case-when-while-final-verification-20261018-02/reports/final-gate.json>)
(SHA-256 `54bd59985436455ae049697a8e7e2cb04f5c78db6700e068c959f7eb5b02bc48`).

## Evidence lifetime

These results apply to base HEAD `55d01a9076fd812be07fc4717d19728087e466c8`
with the declared feature worktree bytes bound by the verification inputs.
Changes to parser slot selection, the control-flow parser, Case owner
validation, relevant specs, declared inputs, verifier, or pinned toolchain
invalidate the affected evidence and require the corresponding gates to be
rerun. This slice proves neither arbitrary forged-tree rejection nor Pin AST
parity, Case semantics, native execution, complete source closure, full
Crystal/stdlib compatibility, or S1 bootstrap support.
