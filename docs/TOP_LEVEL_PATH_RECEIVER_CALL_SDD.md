# Top-level Path receiver calls

**Status: VERIFIED — bounded syntax and selected AST projection.** This slice
adds a top-level syntax route required by the owner-qualified static-method
frontier. It does not establish method lookup, semantic validity, native
execution, or bootstrap readiness. The full Crystal 1.21.1 language and
standard-library compatibility goal remains open.

## Admitted surface

A top-level non-method expression may contain one relative constant segment
as the receiver of an explicitly parenthesized call, followed by a byte-adjacent
dot and an unsuffixed identifier member, such as `Left.answer()` or
`Left.answer(1)`. Qualified paths, spaced receiver dots, and keyword or
special-suffix members are outside this admission. Existing horizontal and
comment handling is reused where the parser already permits it; arbitrary
trivia was not qualified. An LF or trailing comma in the new call's argument
list is outside this slice. The selected AST comparison measured only zero
arguments and one numeric argument. The existing scalar argument callback
and comma loop remain shared, so this syntax gate does not enforce semantic
arity.

The existing arithmetic parser can compose an admitted call with other
operands, as in `Left.answer() + Right.answer()`.

The tree retains a relative `Path` receiver and
`CallForm::ReceiverParenthesized`. Syntax accepts the measured wrong-owner,
missing-method, and wrong-arity shapes without resolving them. Existing scalar
arithmetic, the `ParenthesizedDirect` scalar call `answer()`, and a nominal
method-body `Left.answer()` remain admitted through their existing paths.

## Guarded surface and claim limits

The new admission resets at assignment RHSs, nested direct or receiver-call
arguments, grouped interiors, unary `+`/`-`, and `if`/`while` conditions and
bodies. Those in-slice-looking examples remain tree-free `Unsupported`.
Qualified and absolute paths, implicit or command calls, ordinary/do-end and
shorthand blocks, index and instance-variable suffixes, and dedicated `nil?`
and `as?` forms are also tree-free `Unsupported` in this slice. Malformed
parenthesized receiver calls may be `Rejected` or `Unsupported`, but must never
publish a partial tree.

The focused native guard demonstrates the boundary: `Left.answer()` parses as
syntax, while `ScalarLowerer.lower_roots` and `NativeSliceCompiler.compile`
return typed `UnsupportedSyntax`; no executable is produced. This is a
fail-closed boundary, not native support. No assertion here proves owner
resolution, global-callable fallback behavior, method existence, arity,
runtime semantics, or behavior of the wider Crystal grammar and standard
library.

## Evidence and verification

The immutable [Pin AST result](../.cache/oracle/vertical-v1-20261005-01/owner-static-method-v1/pin-full-ast-v1/runs/owner-static-method-pin-full-ast-20261006-02/pin.result.json)
has SHA-256
`b2cefbdbeb0e3600314aa23c4b29375b241ad9a62440aacbe9ddac4b945a015c`; its
[record](../.cache/oracle/vertical-v1-20261005-01/owner-static-method-v1/pin-full-ast-v1/runs/owner-static-method-pin-full-ast-20261006-02/record.json)
is `5096215c2f10bdaa6289eecffdb1a4c763e837ffbbaca2fd20370626e4fbcc71`.
Pinned Crystal 1.21.1 accepted all five rows and emitted 55 nodes from 410
source bytes. The five-row fixture is
[`top_level_path_receiver_call_pin_ast_v1.json`](../spec/frontend/fixtures/top_level_path_receiver_call_pin_ast_v1.json),
SHA-256 `5a119bce62d1053fbb18db22b20ad8a548048949348803dc0e01ee30d8108482`.

The candidate capture completed all five rows as `Complete`, with exact source
and AST correspondence to all 55 Pin nodes. Its
[result](../.cache/oracle/vertical-v1-20261005-01/next-frontier/top-level-path-receiver-call/candidate-capture-v1/runs/top-level-path-receiver-call-candidate-20261006-02/candidate.result.json)
is `5a0cf81eb32eb6b50d50c4afbf55891a50c8b24463f61ea2255ee54de0e9589d`; the
[capture record](../.cache/oracle/vertical-v1-20261005-01/next-frontier/top-level-path-receiver-call/candidate-capture-v1/runs/top-level-path-receiver-call-candidate-20261006-02/record.json)
is `35979b94bacbd88a071bc7109d433c9e4f7026fe63c0c17f9a0b71e51a89e19a`.
The public projection checker compared the five pairs, accounted for 90
candidate references, and detected 22 integrated mutation attacks; four
additional envelope attacks were independently rejected. The checker uses an
isolated profile and leaves the historical normalizer profile unchanged.

The focused spec initially produced a measured RED at 17 examples, 5 failures,
0 errors, and 0 pending; the four owner-call rows and native guard failed at
the unsupported parser boundary. The final [focused record](../.cache/oracle/verification/visibility-receiver-class-variable-design/preparation/next-frontier/top-level-path-receiver-call/bounded-green/runs/top-level-path-receiver-call-focused-green-20261006-01/record.json)
is `b2ccf1d317b2e2a868058583d13c2887b3f0f3a7e99e9211edfae4b46bd99669` and
reports 17/0/0/0. The focused assertion lives in
[`top_level_path_receiver_call_spec.cr`](../spec/frontend/top_level_path_receiver_call_spec.cr).

The exact four-file format check passed with empty output and stable inputs;
see its [record](../.cache/oracle/verification/visibility-receiver-class-variable-design/preparation/next-frontier/top-level-path-receiver-call/bounded-format/runs/top-level-path-receiver-call-format-20261006-01/record.json),
SHA-256 `c399b8a86edfe2b49418b345015f09b69316a0df155259c0e2d23e10eeef66c4`.
The Adamas v2 explicit 49-file public Crystal spec roster—not Crystal
upstream's complete suite—passed 900 examples with no failures, errors, or
pending examples. Its [record](../.cache/oracle/verification/visibility-receiver-class-variable-design/preparation/next-frontier/top-level-path-receiver-call/bounded-full/runs/top-level-path-receiver-call-public-specs-20261006-02/record.json)
is `a75f00c7f9e9f77061d08620de8179705da821b6ca42a8604f8f3463d4bc3419`; the
[wrapper receipt](../.cache/oracle/verification/visibility-receiver-class-variable-design/preparation/next-frontier/top-level-path-receiver-call/bounded-full/runs/top-level-path-receiver-call-public-specs-20261006-02/record.wrapper.json)
is `bd483f7522f6f614706dbbbb4ee1d5577040a249d74bcbcca71d17d08fc0f241`.
The earlier 48-file roster was 883 examples; the added spec contributes 17,
giving 900.

## Falsifiers, evidence decay, and next frontier

The checker rejects altered source spans, receiver/call form, child order,
duplicate refs, arithmetic shape, and missing, unknown, historical, or mixed
profile selectors. Focused tests retain tree-free guards for the reset and
out-of-slice contexts above. These checks support a robust syntax and selected
projection claim only.

The candidate result is bound to source-closure profile
`top-level-path-receiver-call-source-v1`, manifest SHA
`86697c785a642b6d64ceaeaab3965a7da3ee37e086858d465e97bc206be48afd`, closure
SHA `33e57be589016341f63d9ca08c2ef2917a897b498cdf2e1f004e5e37ada30e52`, and
captured HEAD `3969e1e9b6ef5dd0adf9058c3a33ec38d93a94a8`. It covered 62 source
units and 670,626 source bytes, including the captured dirty source paths. The
[manifest](../.cache/oracle/vertical-v1-20261005-01/next-frontier/top-level-path-receiver-call/source-closure-v1/source-closure-manifest.json)
is historical input qualification, not a fresh source-status result. HEAD or
worktree metadata changes invalidate its currentness even when source bytes
are unchanged. For metadata-only drift, enumerate and strictly validate a
fresh current manifest, run `verify_current_inputs`, and confirm the same
closure/member graph and source-content hashes. Keep the old projection
result as historical evidence; do not relabel it or pair it with a different
logical manifest. If source, spec, fixture, checker, or helper contents
change, rerun the affected focused, format, public-roster, or projection gate.
Content changes to the candidate inputs also require a fresh candidate capture
before exact projection can be re-established.

Two setup failures are retained as history, not behavioral failures. Candidate
capture label `...candidate-20261006-01` stopped before emitting rows because
of emitter require transport; its [record](../.cache/oracle/vertical-v1-20261005-01/next-frontier/top-level-path-receiver-call/candidate-capture-v1/runs/top-level-path-receiver-call-candidate-20261006-01/record.json)
has no candidate result. Public-spec wrapper label `...20261006-01` stopped
before starting Crystal because its literal-declaration preflight observed 799
where it expected 900; its [setup receipt](../.cache/oracle/verification/visibility-receiver-class-variable-design/preparation/next-frontier/top-level-path-receiver-call/bounded-full/setup-failures/full-run-20261006-01.json)
is not a test result. The later candidate and public-spec runs above are the
qualifying evidence.

The next frontier is semantic owner resolution and method binding, followed
by broader language and standard-library compatibility. Native execution,
runtime behavior, object layout, and the `S0 → S1 → S2 → S3` bootstrap ladder
remain open.

The focused and full-spec wrappers used 15 private environment keys, a 120 s
child limit, a 180 s whole-wrapper limit, a 30 s post-child reserve, and a 1
MiB combined raw-output cap. The candidate capture used 10 private environment
keys and records its own whole-run timing; it did not claim a separate wrapper
alarm.
