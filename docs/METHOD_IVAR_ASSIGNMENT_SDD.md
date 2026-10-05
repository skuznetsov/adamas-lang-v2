# Method-body instance-variable assignment frontier SDD

**Status: VERIFIED for the bounded parser-syntax slice.** The 19-row candidate
matrix, focused parser tests, native fail-closed guard, and full Crystal suite
pass. The current 57-source comparison is status-only (4 Complete / 53
Unsupported). The selected projection check passed for 11 measured Complete
rows (110 pin nodes / 823 source bytes); this does not establish full-source
AST parity or full-source parsing.

## Admitted behavior

The parser accepts a simple source-authored `@name = RHS` as a direct statement
in the four measured visibility-method routes: the private `SourceRevision`
initializer, private and protected nominal methods, and a private module
method. It reuses the existing `Assign(InstanceVariable, RHS)` representation
and the existing RHS expression grammar.

The new permission is independent of the existing specialized-assignment
permission used by ClassVar compound assignments. It is supplied to the
visibility-method direct-body entry in `ParserRun` and consumed by the
existing IVar branch in `ExpressionParser`. It does not flow into control-body,
case, local-assignment-RHS, or nested call-block continuations. For this
visibility-only permission, postfix `if` and `unless` remain outside the
admitted direct statement form; the public postfix behavior remains intact.

An IVar target does not create a local binding. The 19-row candidate capture
records an unbound RHS name as `Call` and its later read as `Call`; when the
name was bound earlier, both are `Var`. The candidate-only same-basename
probe `@value = value; value` confirms that the target spelling `@value` does
not bind `value`.

The measured corpus now reports 11 `Complete` and 8 `Unsupported` rows. This
consists of the seven pre-existing Complete controls plus the four newly
admitted visibility-method routes. The eight remaining Unsupported rows are
six pin-accepted forms deliberately outside this slice and two pin-rejected
malformed forms. In particular, top-level, function-body, and direct
nominal-member assignments; IVar compound assignment; assignment in the
measured `if` body; and private-method ClassVar compound assignment remain
Unsupported. Missing RHS and malformed target remain tree-free Unsupported
in the candidate parser.

## Evidence and current limits

The immutable 19-source corpus is
`.cache/oracle/verification/method-ivar-assignment-design/preparation/corpus-v2.proposed.json`
(SHA-256 `77d31ec1c1c2c4c0c0d3ae717c536236adaf66141eb05a58709a9fedc47fbc1c`,
1,184 source bytes). The original candidate baseline was 7 Complete / 12
Unsupported, with no observer errors:
`.cache/oracle/verification/method-ivar-assignment-design/preparation/runs/method-ivar-candidate-status-20261004-01/record.json`
(SHA-256 `df11ccf8104e3533b4b2744540ae394b76ce5c8451f0a8d2fb05e715c887251f`).
Pinned Crystal 1.21.1 accepted 17 rows and rejected 2, serializing 150 AST
nodes:
`.cache/oracle/verification/method-ivar-assignment-design/preparation/pin-only-v1/runs/method-ivar-assignment-pin-20261004-01/record.json`
(SHA-256 `44396dfefd8f7c1574d67985e78c36cb7aab5ea240075961162e625d634bdd5d`).
These pin observations establish the selected source/AST inputs, not candidate
parity by themselves.

The corrected public RED was 25 examples, 5 intended failures, 0 errors, and
0 pending at the unchanged pre-implementation parser state:
`.cache/oracle/verification/method-ivar-assignment-design/preparation/public-red-runs/method-ivar-public-red-20261004-02/record.json`
(SHA-256 `845b12c339246ade7b6cc8d11520c06966fcbcb518a0cf79105d7efaf9ba86f5`).
The first RED attempt remains preserved but had a test expectation error about
the serialized `@` in IVar names; it is not evidence of the intended failure.

An adversarial postfix probe then produced 2 failures for private IVar
assignments followed by `if`/`unless`, while the public postfix controls
passed (29 examples, 0 errors):
`.cache/oracle/verification/method-ivar-assignment-design/preparation/postfix-boundary-red-20261004-01/runs/method-ivar-postfix-boundary-red-20261004-01/record.json`.
The parser now rejects those private postfix forms without changing the
existing public postfix route.

The bounded final checks passed:

- Format check: `.cache/oracle/verification/method-ivar-assignment-design/preparation/postfix-boundary-green-20261004-01/runs/method-ivar-postfix-format-20261004-01/record.json` (exit 0; record SHA-256 `390ba95d608b25f2c82b2f5e904a6a103d6d48d1a1d33f877a4957d7e7776b67`).
- Focused method-ivar spec: 29 examples, 0 failures/errors/pending; record SHA-256 `5cd928c35a9d347e859abc2d1785e1a4b2c79500f6529b7579c988be17171e9f`.
- Native fail-closed guard: 28 examples, 0 failures/errors/pending; record SHA-256 `5ff107804aa230d4ea5dcf46ec57812f7a8bc57cdbc4a448ea4b3c473837c926`. A newly parsed private IVar assignment is rejected by scalar lowering at the assignment span, and the native compiler publishes no artifact.
- Full Crystal suite: 754 examples, 0 failures/errors/pending; record SHA-256 `5b271b62b9318f79a7c9af97e7199ff8bac0907b992408e30472e7522c273122` under `.cache/oracle/verification/method-ivar-assignment-design/preparation/full-suite-20261004-01/runs/method-ivar-full-specs-20261004-01/record.json`. All 536 snapshotted physical inputs were stable before and after.
- Current-source closure: fresh 57-source profile, 57 pin parses accepted; candidate status 4 Complete / 53 Unsupported, zero invalid encodings and zero lexical errors. The run is `.cache/oracle/verification/union-type-design/preparation/source-closure/runs/method-ivar-assignment-closure-20261004-01/current-closure-run/source-closure-result.json` (SHA-256 `aabd8af956a3e536ae4a39c759a05cf1ca268232a3f70051b0c56003473982f5`). This broad status gate shows the parser remains a narrow slice, not a complete frontend. The full-suite and closure records retain the pre-projector Python tool snapshot; the final selected checker and preservation record bind the revised projection tools separately. All captured Crystal source identities remain current.

An earlier checker attempt exposed a schema/statement guard on the already-Complete
public receiver-call `do`-block containing an IVar assignment. That attempt is
preserved at `.cache/oracle/verification/method-ivar-assignment-design/preparation/candidate-ast-v1/projection-diagnostic-v1/record.json` (SHA-256
`55b1bcb0431784080340d9d60a40e24109bdf218bcc857fa24426f7cf66f7bf0`); it is a
tooling failure, not a parser failure. The corrected checker passed all 11
selected Complete rows, totaling 110 pin nodes and 823 source bytes. It also
rejected 9 source/block mutations, 2 owner-position guards, and 4 selector
denials. The final result, preservation comparison, and independent adversary
are indexed separately in the evidence packet. This establishes only the
selected rows and checked mutation set, not arbitrary wire authenticity or
whole-source AST parity.

The projection uses the opt-in `method-ivar-assignment-v1` selector with Def
`call-block-full-ast-v1` and AST `generic-types-v2`, exclusive with Property,
nominal-constant, Union, and Case selectors. Its only additional projection
shape is the measured singleton block statement
`Assign(InstanceVariable, NumberLiteral)`, with source-authentic block,
target, assignment, and value spans and the measured `=` trivia corridor.
The default and existing selector combinations retain their prior behavior
under the executed preservation comparison. The checker does not establish
nested-graft safety or receiver exclusion across arbitrary complete wires.
This projection-only allowance adds no block assignment grammar or broader
RHS forms.

In the current closure ordering, the first Unsupported member remains
`src/adamas_v2/frontend/source_revision.cr` (source SHA-256
`76be7bc929b004b8a9c8e3d98c88bc35dd5a3c84da2d3bea8482cd867ab7959f`). The
former diagnostic at the authored `=` byte `[2154,2155)` (“same-line method
body syntax is outside the SourceSpan slice”) has advanced; the current
diagnostic is “source suffix is outside the parser slice” at `[2594,2628)`.
The same closure advances `src/adamas_v2/semantic/nominal_inventory.cr` from
byte 2264 to 2266; its current suffix `[2266,7155)` remains Unsupported. Both
files remain Unsupported, and the closure has 53 Unsupported members. These
are advances through two source files, not closure of either file or of the
frontend.

## Preserved and excluded boundaries

Preserve all seven baseline Complete rows, the original local-assignment
binding behavior, public receiver-call `do` blocks, receiver-qualified method
behavior, semicolon-separated method statements, and ClassVar compound
assignment's prior policy. Preserve `Call` versus `Var` classification for
bare names and the target's full `@name` spelling.

This slice does not add top-level or function-body IVar assignments, direct
nominal-member assignments, IVar compound operators, control-body or nested
call-block assignments under private visibility, assignment in a local
assignment RHS, or private ClassVar compound assignment. It does not add
setter/index/global/constant targets, typed IVar declarations, evaluation,
field declaration, name/type resolution, inference, macros, accessors,
runtime behavior, ABI/native lowering, or bootstrap capability.

## Falsifiers and recovery

The slice would need to be narrowed or rolled back if any of the four newly
admitted routes ceases to be Complete, one of the seven prior Complete rows
regresses, ClassVar compound assignment becomes newly admitted, private
postfix/control/call-block permissions leak, local binding classification
changes, or malformed input escapes as an exception/tree. Rollback is limited
to `src/adamas_v2/frontend/parser.cr` and
`src/adamas_v2/frontend/expression_parser.cr`, plus this slice's tests and
documentation. Existing raw records and the pin capture remain immutable.

The selected AST gate is complete for its 11 measured rows. Whole-source AST
parity, arbitrary wire authenticity, runtime semantics, and full Crystal
compatibility remain open. Reopening parser grammar requires a separate
source-backed failing case and fresh candidate/full-source evidence.
