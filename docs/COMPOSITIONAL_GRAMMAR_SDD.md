# Compositional Grammar Pilot: Shared Binary Operator Tiers

**Status: VERIFIED within the shared comparison-fold extraction.** Both callers
pass their characterization and the full-suite comparison adds no regressions.
This refactor does not add language forms or claim Crystal compatibility.

## Scope and implementation

Before the extraction, scalar parsing in `frontend/parser.cr` and nominal
method-expression parsing in `frontend/expression_parser.cr` had separate
left-associative loops for equality and relational operators. Both used
relational-over-equality precedence, but had different lower-precedence
parsers and operand policies.

`frontend/binary_operator_tier_parser.cr` now owns the two operator sets, scan,
consume point, and left fold. It passes the operator and current left node to a
non-escaping caller block. The callers retain their own operand continuations,
diagnostics, spans, and Call builders. No owner grant or expression context is
passed into the shared helper.

The scalar path still parses equality over sum, forwards
`allow_top_level_path_receiver_call` to both operands, and preserves its
horizontal/comment skip and error classifications. The nominal path still
parses equality over bitwise-and, shift, and nominal arithmetic. Its initial
operand keeps the existing index-write grant and `not_operand_finisher`, while
the right operand keeps the narrower callbacks. Scalar operator Calls still
omit `name_span`; nominal operator Calls still set it to the operator span.
Signed integer splitting, signed-call ambiguity, receiver shorthand, other
precedence levels, source ownership, and `SyntaxTree` validation are unchanged.

## Evidence

The pre-change full-suite baseline recorded 2,414 examples with three known
IsA failures at the existing spec locations `:803`, `:814`, and `:872`; it had
no errors or pending examples. The comparison oracle used pinned Crystal 1.21.1
(commit `73ea5c2`). Its selected chain projection was `<(1, ==(2, 3))`, with
left-associated equality and relational chains and explicit grouping retained.
This is a selected precedence observation, not full AST parity: scalar and
nominal Call metadata intentionally differ. The preserved capture is
`/opt/mldata_ssd/adamas-v2/repro-test-runner-20261019-01/adversary/binary-operator-pin-ib82zgtk/stdout.bin`
(SHA-256 `5d02889461a7c66dad029766365d309cc7b2088c5987d533e8f5179a16894f1f`).

The new focused characterization passed against the unchanged callers before
extraction (4 examples, 0 failures/errors/pending) and after extraction (4,
0/0/0). It covers scalar top-level and free-function parsing, nominal method
parsing, relational-over-equality precedence, left association, explicit
grouping, Call spans and metadata, and the existing malformed-operand
classifications.

The root-run full comparison completed in 149.266 seconds: 2,418 examples,
three failures, zero errors, zero pending. All three failures are the same
frozen IsA examples as the 2,414-example baseline; the four new examples pass.
This is preservation evidence against an already failing baseline, not a green
compiler suite. The source hashes before and after the run matched. The exact
command, hashes, exit status, and output are retained under
`/opt/mldata_ssd/adamas-v2/repro-test-runner-20261019-01/grammar-full-after-01/`
in `result.json`, `stdout.log`, and `stderr.log`.

## Validation and rollback

The pinned formatter and focused test command are:

```sh
.cache/oracle/crystal-73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/source/.build/crystal tool format --check src/adamas_v2.cr src/adamas_v2/frontend/binary_operator_tier_parser.cr src/adamas_v2/frontend/parser.cr src/adamas_v2/frontend/expression_parser.cr spec/frontend/binary_operator_tier_spec.cr
python3 -I -B -S scripts/test.py --temp-root /opt/mldata_ssd/adamas-v2/compositional-grammar-20261019-01/runs -- --error-trace spec/frontend/binary_operator_tier_spec.cr
```

The final full-suite gate uses the same launcher and frozen baseline, with
`-- --error-trace` and no spec path. It must add no failures or errors beyond
the three baseline IsA failures. This gate passed at the source hashes in the
recorded result. Root review returned ROBUST for this behavior-preserving
extraction: the selected Pin chain shapes match, both callers retain their
right-operand continuations and metadata, and the full suite adds no failures.
Any change to the helper, its callers, or the characterized expectations makes
that result stale and requires a fresh focused and full comparison. If either
caller changes operand admission, AST metadata, or diagnostic behavior, revert
the helper integration in both callers together.

## Boundary and next step

This pilot shares only the equality and relational folds. It does not unify
arithmetic precedence, lexical contexts, expression atoms, owner admission,
semantic support, or lowering. A later precedence migration needs its own
characterization of token boundaries and caller-specific callbacks before
sharing code; this extraction alone is not evidence of general grammar
coverage or bootstrap progress.
