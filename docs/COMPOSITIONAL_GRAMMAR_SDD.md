# Compositional Grammar Migration

**Status: VERIFIED within the shared comparison-fold extraction.** Both callers
pass their characterization and the full-suite comparison adds no regressions.
This refactor does not add language forms or claim Crystal compatibility.
The statement-sequence extraction below has also passed its full-suite gate.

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

## Statement-sequence grammar migration

**Status: VERIFIED within the shared sequence-loop extraction.** Six
characterization examples passed against the unchanged parser. The current
seven-example characterization, directly affected specs, and unfiltered full
suite pass. This extraction preserves the existing grammar boundaries.

`StatementBodyParser#parse_sequence` is now the common statement/separator
loop for the existing method/call-block/proc body adapters and the scalar
`ParserRun#parse_control_body` and nominal `ControlFlowParser#parse_body`
adapters. The control adapters return ordered statement references and leave
their caller's stop word unconsumed, while preserving their distinct
diagnostics and the nominal Case-control semicolon observer through
caller-provided arguments and separator callbacks.

The shared loop receives the existing statement continuation, context, slot,
construct-specific diagnostics, caller-owned terminators, a lexical-entry
choice, and a separator callback. It consumes inter-statement
newline/semicolon separators and leaves `end`, `else`, `elsif`, or another
selected stop word for the existing caller. It preserves the nominal
Case-control observer's first-semicolon span and each caller's diagnostic
classification. It returns the same ordered `Array(NodeRef)`; it does not
construct body nodes or consume a closing token. The lexical-entry choice
preserves the existing contextual symbol-expression path for nominal
method-body adapters and ordinary `current_item` entry for control adapters.

Callers continue to own header and condition separators, loop/case scopes,
body-slot selection, matching-end consumption, empty-body policy, and AST
packaging. The baseline accepts an empty scalar `FunctionBody`; it rejects an
empty scalar `if` body, while a nominal method's empty `if` body is accepted
and represented by `Nop`. The shared loop must not absorb or homogenize these
caller policies. No new statement slot, owner grant, validator, or expression
admission is part of this migration.

The baseline also returns `Unsupported` for a nominal control body beginning
with `:ready`, because its control loop enters through `current_item`; the
shared nominal method-body loop has a contextual expression-start path. This
is an observed legacy boundary for this extraction, not a language policy or
a claim that symbols are invalid there. The characterization retains the
result so the extraction cannot change it accidentally; a deliberate grammar
change needs its own pinned discriminator.

The unchanged-production public-Parser characterization passed 6 examples
with 0 failures, 0 errors, and 0 pending. It covers
semicolon- and newline-separated multiple statements in scalar function,
nominal method, and nested control bodies; same-line adjacent statements;
empty function and differing scalar/nominal control-body policies;
Case-control semicolon behavior; and the nominal control-body symbol boundary.
After extraction, the focused sequence spec plus directly affected control
and body specs passed 164 examples with 0 failures, 0 errors, and 0 pending.
The seventh example checks an unexpected same-line `then` after a parsed
statement in scalar and nominal controls: both retain `Rejected`,
`UnexpectedToken`, the diagnostic text, and the exact offending source span.
Control adapters retain this distinction from the legacy method-body
same-line `Unsupported` diagnostic; it is not a new admission flag.
The exact pinned-launcher invocation was:

```sh
/opt/homebrew/Caskroom/miniconda/base/bin/python3.12 -I -B -S scripts/test.py --temp-root /opt/mldata_ssd/adamas-v2/compositional-grammar-20261019-01/runs -- --error-trace spec/frontend/statement_sequence_grammar_spec.cr spec/frontend/case_when_control_spec.cr spec/frontend/case_when_control_ownership_spec.cr spec/frontend/case_when_while_body_spec.cr spec/frontend/elsif_chain_spec.cr spec/frontend/elsif_chain_ownership_spec.cr spec/frontend/method_while_spec.cr spec/frontend/begin_rescue_expression_spec.cr spec/frontend/begin_rescue_ownership_spec.cr spec/frontend/proc_body_statement_spec.cr
```

The root-run unfiltered full suite passed 2,427 examples, with zero failures,
errors, or pending examples, in 138.792 seconds. It includes the separately
reviewed source-integrity repair that closes the baseline's three IsA
failures. All 597 captured Crystal source/spec and launcher hashes were
unchanged during the run, and the owned scratch directory was empty after
completion. The exact command, before/after hashes, status, and output are in
`/opt/mldata_ssd/adamas-v2/repro-test-runner-20261019-01/grammar-integrity-full-02/`
(`result.json`, `stdout.log`, `stderr.log`). The pinned formatter also passed
on the affected production and characterization files.

Root adversary review returned ROBUST within this preservation scope: the
adapters use one sequence loop, caller-owned stop words remain unconsumed,
Case semicolon observation is retained, and the post-statement unexpected
keyword discriminator passes. A change to the loop, adapters, or characterized
policies makes this result stale and requires a fresh focused and unfiltered
comparison. A mismatch in tree status, ordering, terminator position,
caller-owned empty-body treatment, Case separator evidence, or issue
classification blocks the refactor until explained. Rollback removes the two
control-loop integrations together while retaining the characterized tests
and existing method/block/proc adapters.
