# Top-level Path receiver calls — implementation plan

**Status: VERIFIED for bounded syntax and selected AST projection.** The
implementation admits simple relative `Path` receivers on explicitly
parenthesized calls in top-level expression statements. The focused parser,
format, public-spec, and five-row exact-projection gates passed at the captured
precommit source state. This closes neither method lookup nor runtime/native
execution; full Crystal language and standard-library compatibility remain the
project goal.

## Implemented slice

The admitted receiver is exactly one relative constant segment, followed by a
byte-adjacent dot and an unsuffixed identifier member with explicit
parentheses. Qualified paths, spaced receiver dots, keyword/special-suffix
members, LF-separated call arguments, and trailing commas remain outside this
slice. Existing horizontal/comment handling is reused where already allowed;
arbitrary trivia was not qualified. The AST fixture measures zero arguments
and one numeric argument; the shared scalar argument callback and comma loop
do not amount to semantic arity validation.

Production changes are limited to `src/adamas_v2.cr`,
`src/adamas_v2/frontend/parser.cr`, and
`src/adamas_v2/frontend/top_level_path_receiver_call_parser.cr`. The parser
admits the Path-call atom at a top-level expression entry and carries that
policy through the expression's existing precedence chain. It resets the
policy for assignment right sides, nested call arguments, grouped interiors,
unary expressions, and `if`/`while` conditions and bodies. It reuses the
existing `PathParser`, ordinary parenthesized receiver-call form, and source
span validation.

The selected projection is isolated in
`tools/candidate/source_span_top_level_path_receiver_call_pin_normalizer.py`
and `spec/frontend/check_top_level_path_receiver_call_projection.py`. The
immutable five-row Pin fixture is
`spec/frontend/fixtures/top_level_path_receiver_call_pin_ast_v1.json`; focused
parser and fail-closed lowering assertions are in
`spec/frontend/top_level_path_receiver_call_spec.cr`. Historical normalizer
profiles remain unchanged.

## Verification record

| Gate | Observed result |
| --- | --- |
| Pinned Crystal 1.21.1 Pin capture | 5 accepted rows, 55 AST nodes; result SHA-256 `b2cefbdbeb0e3600314aa23c4b29375b241ad9a62440aacbe9ddac4b945a015c` |
| Focused RED before implementation | 17 examples, 5 failures, 0 errors, 0 pending; four owner-call cases and the native fail-closed assertion exposed the missing parser route |
| Focused GREEN | 17/0/0/0; [record](../.cache/oracle/verification/visibility-receiver-class-variable-design/preparation/next-frontier/top-level-path-receiver-call/bounded-green/runs/top-level-path-receiver-call-focused-green-20261006-01/record.json), SHA-256 `b2ccf1d317b2e2a868058583d13c2887b3f0f3a7e99e9211edfae4b46bd99669` |
| Exact AST projection | 5/5 Pin pairs, 55 Pin nodes, 90 candidate references, 22 integrated mutation attacks; four additional envelope attacks were independently rejected |
| Format | Exact four-file format check passed with empty output; [record](../.cache/oracle/verification/visibility-receiver-class-variable-design/preparation/next-frontier/top-level-path-receiver-call/bounded-format/runs/top-level-path-receiver-call-format-20261006-01/record.json), SHA-256 `c399b8a86edfe2b49418b345015f09b69316a0df155259c0e2d23e10eeef66c4` |
| Adamas v2 public Crystal spec roster | Exact 49-file roster, 900/0/0/0; [record](../.cache/oracle/verification/visibility-receiver-class-variable-design/preparation/next-frontier/top-level-path-receiver-call/bounded-full/runs/top-level-path-receiver-call-public-specs-20261006-02/record.json), SHA-256 `a75f00c7f9e9f77061d08620de8179705da821b6ca42a8604f8f3463d4bc3419` |

The 49-file roster is Adamas v2's public-spec roster, not Crystal upstream's
complete suite. The previous 48-file roster produced 883 examples; the new
focused spec added 17, yielding 900. An earlier full-run wrapper stopped
before launching Crystal because its literal-declaration preflight observed
799 where it expected 900. The later run above is the passing full-roster
result; the earlier wrapper attempt is setup history, not a test result.

The exact checker invocation at the captured source state was:

```sh
/opt/homebrew/Caskroom/miniconda/base/bin/python3.12 -I -B \
  spec/frontend/check_top_level_path_receiver_call_projection.py \
  --fixture spec/frontend/fixtures/top_level_path_receiver_call_pin_ast_v1.json \
  --candidate-result .cache/oracle/vertical-v1-20261005-01/next-frontier/top-level-path-receiver-call/candidate-capture-v1/runs/top-level-path-receiver-call-candidate-20261006-02/candidate.result.json \
  --source-manifest .cache/oracle/vertical-v1-20261005-01/next-frontier/top-level-path-receiver-call/source-closure-v1/source-closure-manifest.json \
  --profile top-level-path-receiver-call-v1
```

The checker compares the selected Pin trees recursively, authenticates dense
candidate references and source spans, and rejects malformed, mixed, or
unknown profile selectors. Wrong-owner, missing-method, and wrong-arity
examples establish syntax representation only; no semantic lookup is
performed.

The focused and full-spec wrappers used 15 private environment keys, a 120 s
child limit, a 180 s whole-wrapper limit, a 30 s post-child reserve, and a 1
MiB combined raw-output cap. The candidate capture used 10 private environment
keys and records its own whole-run timing; it did not claim a separate wrapper
alarm.

## Source identity and refresh

The candidate result was captured against source-closure profile
`top-level-path-receiver-call-source-v1`, logical manifest SHA-256
`86697c785a642b6d64ceaeaab3965a7da3ee37e086858d465e97bc206be48afd`, closure
SHA-256 `33e57be589016341f63d9ca08c2ef2917a897b498cdf2e1f004e5e37ada30e52`,
and HEAD `3969e1e9b6ef5dd0adf9058c3a33ec38d93a94a8`. The manifest covered 62
source units and 670,626 bytes. It is historical input qualification, not a
source-status result or full-source AST comparison.

HEAD or worktree-metadata changes make the old currentness check stale even
when all source-content leaves are unchanged. For metadata-only drift,
enumerate and strictly validate a fresh current manifest, run
`verify_current_inputs`, and confirm the same closure/member graph and source
content hashes; retain the old projection result as historical evidence. Do
not relabel that result or pass it as though it were produced under the new
logical manifest. Source, spec, fixture, checker, or helper-content changes
reopen the affected gates and require a fresh candidate capture before exact
projection can be re-established.

Rollback uses the atomic feature commit as its boundary: revert only this
feature's owned paths, preserving unrelated work and immutable historical
evidence.

## Remaining frontier

The next work is semantic owner resolution and method binding, with explicit
wrong-owner, missing-method, and arity behavior. General runtime semantics,
native support, full Crystal and standard-library compatibility, object
layout, and the `S0 → S1 → S2 → S3` bootstrap ladder remain open. The existing
fail-closed native guard is evidence that this syntax slice does not silently
compile to an executable.
