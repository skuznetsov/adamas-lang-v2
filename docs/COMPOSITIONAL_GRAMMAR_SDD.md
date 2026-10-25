# Compositional Grammar Migration

**Historical snapshot:** The bounded slices, common nonempty hash,
and context-independent receiver shorthand/named-call grammar were VERIFIED
only within their measured scopes. The recorded unfiltered suite passed 2,664
examples; the associated source capture reported 188 units, 46 Complete and
142 Unsupported. Those results are historical and do not describe later parser
work. No full Crystal compatibility, semantic or native support, normalized
Pin AST parity, or S0–S3 bootstrap claim follows from them.

## Historical comparison pilot: scope and implementation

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

At that pilot's source state, the scalar path parsed equality over sum, forwarded
`allow_top_level_path_receiver_call` to both operands, and preserved its
horizontal/comment skip and error classifications. The nominal path parsed
equality over bitwise-and, shift, and nominal arithmetic. Its initial operand
kept the existing index-write grant and `not_operand_finisher`, while the right
operand kept the narrower callbacks. Scalar operator Calls omitted `name_span`;
nominal operator Calls set it to the operator span.
Signed integer splitting, signed-call ambiguity, receiver shorthand, other
precedence levels, source ownership, and `SyntaxTree` validation were unchanged
by that extraction. The later common-expression migration supersedes these
separate scalar/nominal implementation and metadata details.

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

## Common assignment RHS and postfix precedence

**Historical pre-refactor snapshot.** This section records the original
local/instance-variable entry split and the Pin evidence that motivated the
change. Its design statements describe the pre-refactor proposal, not the
current parser contract; see [Shared scalar-assignment entry](#shared-scalar-assignment-entry)
for the current implementation boundary and gate status.

Pinned Crystal 1.21.1 accepts receiver and receiverless do-block calls on both
RHS forms. For `target = value if condition`, including a do-block call value,
the selected Pin shape is `If(condition, Assign(target, value), Nop)`. An
explicit block-form RHS `target = if condition ... end` remains an Assign
whose value is an If. The captured probe source and receipt are under
`/opt/mldata_ssd/adamas-v2/common-assignment-rhs-20261019-01/case_legacy_expectations/pinned_probe_01/`;
the receipt SHA-256 is
`ee14fa2ee0d8128f8a026ec06e86e729863f870aa0f75022c988845dd5454c4d`
and the pinned executable digest is
`0fbbf5525be2735361d085caddab74fb4bf81d64f76eb99d9d137ff106dcb3b8`.
Root inspected both the exact probe source and the reported AST output.

The common production must parse the RHS and attach its call block, construct
the Assign, then apply trailing postfix control to that complete statement.
Local initialization tracking starts before RHS parsing and becomes a bound
local only on success; IVar assignment does not alter local name state.
Pinned Crystal rejects `x = x`, prevents fresh block parameters from leaking,
and restores an outer local shadowed by a block parameter. Preserve those
distinctions and the existing source-span, arena/revision, child ordering,
delimiter, and block-scope checks. A receiverless call's syntactic eligibility
must not depend on a direct-method-body capability grant. Remove that grant
and the corresponding direct-owner capability gate rather than add an
assignment-specific owner exception. Existing general structural and source
checks remain authoritative.

This is a CAUTION grammar change. Its strongest failure mode is attaching
postfix control to the value instead of the complete assignment, or losing
local initialization/block-scope state while merging the two routes. Before
implementation, public-Parser tests must fail for the observed mismatch and
cover both targets, receiver and implicit calls, postfix placement, explicit
RHS If, missing `end`, self-read rejection, and parameter shadow/restoration.
The DoD is the pinned launcher with the focused assignment/block/control and
source-forgery specs, followed by `-- --error-trace` without a spec filter:
zero failures/errors/pending, source-stable input hashes, and owned scratch
cleanup. A selected upstream AST shape is not full AST or runtime parity.
Rollback reverts the common assignment integration and grant removal together.

The preimplementation root run of
`spec/frontend/assignment_rhs_call_block_grammar_spec.cr` produced 13 examples,
6 failures, and zero errors/pending. Five failures expose the assignment/block
route differences; the sixth exposes local scalar postfix precedence. The
instance-variable scalar postfix control, explicit RHS If, EOF-classified
missing-end rejection, local self-initialization, parameter scopes, and public
Call/block-span forgery controls passed. Source input digests were stable and
owned scratch was empty afterward. Receipt:
`/opt/mldata_ssd/adamas-v2/repro-test-runner-20261019-01/assignment-common-red-02/result.json`.

The first frozen integration passed the same 13 examples in a root-run check,
with unchanged source digests and empty scratch (7.612 seconds; receipt
`/opt/mldata_ssd/adamas-v2/repro-test-runner-20261019-01/assignment-common-root-green-02/result.json`).
Its shared RHS covers ordinary expressions and receiver/implicit do-block
calls, followed by postfix control around the complete Assign. The duplicate
ExpressionParser IVar assignment production is removed; its nested consumer
delegates to the same ParserRun assignment callback. This is still partial
grammar unification. Existing prefix Begin/rescue, Case, explicit RHS If, and
brace-call RHS adapters remain selected for identifier targets by legacy
dispatcher/grant rules. Their IVar forms remain unsupported in this slice;
these residuals are not Crystal language restrictions and must not be described
as a fully target-independent RHS grammar. They remain a subsequent frontier.

The first compatibility batch has 182 examples, five failures, and one error.
The observed conflicts are legacy Unsupported expectations for private IVar
postfix assignment, nested IVar assignment, and an implicit do-block inside a
receiver block; a retained unsupported explicit-call diagnostic changed; and
an old test expects postfix If/Unless inside Assign. Each syntax admission
requires a pinned control and concrete replacement AST assertions before the
legacy expectation can be changed. Full integration closure remains open.

The three newly admitted legacy forms were subsequently checked against the
pin: private IVar postfix assignment wraps Assign in If/Unless, a local RHS
may contain an IVar Assign, and a receiver block may contain an implicit
`loop do` call. Root inspected the exact upstream probe and all three printed
trees, then rechecked the six retained driver/input/output digests. Receipt:
`/opt/mldata_ssd/adamas-v2/common-assignment-rhs-20261019-01/case_legacy_expectations/pinned-upstream-01/result.json`
(SHA-256 `5cb1e37120b3028af5e7a38b9fbbb29e25e1945e4d8a54cefb2e4c5cd025112f`).
Replacement legacy assertions check concrete control/assignment nesting,
local binding, and nested CallWithBlock source/end ownership. The changed
expectations still require the combined root-run full gate.

Native support is a separate boundary: an otherwise valid assignment with an
InstanceVariable, ClassVariable, or constant Path target is unsupported by the
scalar profile, not an invalid syntax tree. Known nonlocal targets should
return `UnsupportedSyntax`; malformed targets retain `InvalidScalarTree`.
Focused lowering tests must establish that distinction while existing scalar
publication validators remain strict. No field storage, constant execution,
native callback invocation, or bootstrap capability is implied.

The root-reproduced lowering RED has four examples: all three nonlocal targets
incorrectly return `InvalidScalarTree`, while the foreign-arena root control
correctly retains it. Its repair changes only that diagnostic classification.
The focused DoD includes `spec/native/nonlocal_assignment_profile_spec.cr`,
`spec/native/source_span_guard_spec.cr`, and the existing local OpAssign guards:
zero failures/errors/pending and no newly published native artifacts. Rollback
reverts that classification and its diagnostic expectations together. These
tests lower selected Assign roots from validated nominal syntax trees; they
do not claim that an entire nominal unit belongs to the native scalar profile.

**Diagnostic repair VERIFIED within this focused scope:** root independently
ran those three specs: 54 examples, zero failures/errors/pending, stable input
digests, and empty owned scratch (28.106 seconds). Source-span guards retain
their native executable/staging absence checks and the foreign-arena control
remains `InvalidScalarTree`. Root's scoped adversary verdict is ROBUST; changing
valid Assign target kinds, lowering root validation, or publication behavior
requires rerunning this gate. The repair is committed as `de5a666`; receipt:
`/opt/mldata_ssd/adamas-v2/repro-test-runner-20261019-01/nonlocal-assignment-green-01/result.json`.

## Direct Block statement separator integrity

**Status: VERIFIED within the direct Block separator repair.** Before
the repair, a public SyntaxTree could publish two direct Block statements after the only separating
LF is replaced by a space. The parser accepts the original receiver do-block
with two integer statements, and a freshly rebased identical tree validates.
The same-width one-byte change leaves both NumberLiteral spans/source bytes
intact but removes the statement boundary. Parsing the forged source returns
Unsupported, whereas rebuilding the old two-child tree against that revision
is accepted. This is an authenticity failure, independent of whether the
current parser supports other block statements.

The alias-free pinned build and probe are under
`/opt/mldata_ssd/adamas-v2/block-separator-adversary-20261019-01/attempt-04/`.
Root inspected the exact source and build receipt, checked source/executable
hashes, and independently ran the executable. Both runs exited zero and
produced stdout SHA-256
`fad1472268c83a7b10b8f1d780bad68bcd89feea7a42deea6b4cedc72b5a6fdc`.
The failing coordinates are NumberLiteral spans `45..46` and `53..54`, with
the real separator `LF + six spaces` at `46..53`. The program receipt SHA-256
is `75317ca59366b9a4196d8facd21be60a7b28078274e37da4e0e29bf0cbf914dc`.

The CAUTION repair scope is the existing direct do-block body layout loop in
`src/adamas_v2/frontend/syntax_node_expression_validator.cr`, plus a focused
public-tree regression spec. Reuse
`SyntaxSourceLayout#complete_statement_separator_gap?` between consecutive
body children. Do not require a separator before the first child or after
the last: header/body and body/end whitespace retain their existing rules.
No new owner validator, parser capability, native support, or source-layout
subsystem is required. Preserve complete comments, LF/CRLF and semicolon
separators, ordering, empty bodies, and exact do/end spans.

First record a failing repository test with an accepted rebased control and
the one-byte forged tree; then apply the narrow loop change. The DoD is that
focused regression and affected block/source-integrity specs followed by the
unfiltered pinned suite, all with zero failures/errors/pending, stable source
digests and owned scratch cleanup. The strongest failure mode is rejecting
legal first/last inline whitespace or complete comment/CRLF separators; add
those positive controls. Rollback reverts the loop guard and its regression
test together. The failing source state is BROKEN for this Block case; the
earlier Expressions/Var integrity result did not cover it.

The new five-example regression first failed for the one-byte separator
forgery, then passed after the loop guard changed. Root independently ran it
with the assignment, ordinary-expression and binary-tier characterizations:
35 examples, zero failures/errors/pending, stable input digests and empty
owned scratch (9.016 seconds). Receipt:
`/opt/mldata_ssd/adamas-v2/repro-test-runner-20261019-01/ordinary-common-focused-01/result.json`
(SHA-256 `45ba1ee3c3a9fd5bba6539c032c423c775ab02d27cc5f113fdf8785a4faf7b08`).
The final combined unfiltered gate below also passed. Root's scoped adversary
verdict is ROBUST: the separator forgery is rejected while unchanged rebasing,
inline first/last whitespace, complete comments, semicolons, CRLF and empty
bodies retain their expected behavior. This does not close the separate
binding-authenticity limitation below.
The isolated separator repair and its regression spec are committed as
`52841bb`; the combined integration receipt records the full tested worktree.

## Common ordinary-expression migration

**Status: VERIFIED within the final combined gate below.** Alongside the common assignment integration,
route ordinary top-level and free-function expressions through the same
`ExpressionParser` core as nominal methods and Proc bodies. Delete the scalar
precedence/atom/postfix duplicate rather than add another context admission
matrix. Binding state and narrow scanner decisions remain real context;
native capability remains downstream. Operator Calls should consistently use
the exact operator-token `name_span` already emitted by nominal arithmetic.

The first public-Parser discriminator compares matched bound-name setups in
top-level, free-function, and nominal-method wrappers for relational/equality
precedence, arithmetic in an index, and symbol arms of a ternary. The production
migration uses the measured failures and the frozen focused assignment
integration. Its admitted scope, rollback, and affected guard checks are
recorded below; both integrations require the combined full gate.

The nine-case characterization produced six failures: top-level and free
function comparisons lack operator-token name spans, and their arithmetic
index and symbol-ternary cases return Unsupported. The three nominal-method
controls pass. Root independently reproduced these failures together with the
three nonlocal-lowering failures (13 examples, 9 failures, zero errors/pending;
unchanged source hashes and empty owned scratch). Receipt:
`/opt/mldata_ssd/adamas-v2/repro-test-runner-20261019-01/shared-grammar-red-01/result.json`.

The nine matched upstream fixtures have the same selected expression shapes
under pinned Crystal 1.21.1. In particular equality binds inside relational
comparison here, so the existing nominal comparison shape is intentional.
Root inspected the captured inputs, all nine expression subtrees, and the
external projector's two SymbolLiteral additions; root also inspected the
pinned parser's generated precedence definitions. Capture report:
`/opt/mldata_ssd/adamas-v2/ordinary-expression-20261019-01/capture-report-v2.json`,
SHA-256 `a024932ea1c8b1920fc3481d62910b3684bcd24312bc1dc5a00c3252561e0243`.
This supports only the chosen syntax/metadata discriminator, not full-root
candidate projection equality, semantic typing, or runtime behavior.

The initial capture did not retain an auditable adapter build command. A fresh
build and all nine runs replaced that provenance gap before implementation.
The audited receipt is
`/opt/mldata_ssd/adamas-v2/ordinary-expression-20261019-01/rebuild-verified-01/receipt.json`,
SHA-256 `b8d10c8d086443afb00d3c8d6d891b55f591982a5cc12736db0af4b369f23376`.
It records the actual pinned build/run argv, controlled path environment,
unchanged S0 digest and observed version before/after, adapter and fixture
digests, natural exit status, and drained streams. All nine outputs match
the earlier captures byte for byte. Root inspected the receipt; owned build
cache and executable files were removed while the small source and receipts
were retained.

The admitted implementation scope is `src/adamas_v2/frontend/parser.cr`,
`src/adamas_v2/frontend/expression_parser.cr` only if a common entry seam is
needed, `src/adamas_v2/frontend/top_level_path_receiver_call_parser.cr`, and
the latter helper's require in `src/adamas_v2.cr`. The parity characterization
and the four intentional operator metadata expectations in
`spec/frontend/binary_operator_tier_spec.cr` belong to this change. Remove the
scalar precedence/atom/unary/ternary duplicate and its private dead helpers
only after checking their consumers. The specialized top-level path-receiver
helper and its flag disappear when their sole scalar atom consumer is gone;
ordinary Path/member/index/call composition then uses the common core.
This deliberately removes the helper's single-relative-Constant,
parenthesized-call, scalar-argument boundary: ordinary paths, generic
applications, named/arithmetic arguments, and receiver suffixes already
implemented by the common expression grammar may compose in top-level and
free-function expressions. Representative new path/call compositions require
a pinned AST discriminator and a baseline run before the integration; this
is an intentional syntax widening, not a reason to recreate the helper's
boundary as a context flag. Statement/control ownership and native support
remain separate.

`ParserRun` retains statement dispatch, local begin/bind ordering, scalar
If/While adapters, terminator ownership, and the existing downstream support
boundary. The shared expression core must not inherit nominal statement-owner
permissions merely because its implementation previously served nominal
methods. Preserve the existing literal/arithmetic helpers, lexical expression
entry, source validation, arena/revision checks, and native publication guards.
Do not add context-specific expression admission flags or owner validators to
make the migration pass. Legacy expectations that label valid Crystal syntax
Unsupported must be listed and checked against the pin before being revised;
their old status is not a language requirement.

This is a CAUTION integration. The strongest likely regressions are command
call versus binary-operator ambiguity, signed-token splitting or overflow,
accidental consumption across a statement newline, and changed binding order.
The guard set includes scalar parser/control and OpAssign specs, literal and
overflow specs, path/receiver/index/call forms, the common assignment
characterization, and public source-span/arena forgery controls. The DoD is
the expanded parity spec and affected guards followed by an unfiltered pinned
launcher run: zero failures/errors/pending, unchanged source digests during
each run, and empty owned scratch afterward. Root must review the deletion
and integration seam and attack at least the strongest observed ambiguity
before a VERIFIED claim. Rollback reverts the shared scalar expression entry,
duplicate removal, and intentional metadata/legacy expectation changes
together; no native capability or bootstrap readiness follows from this gate.

Before the combined gate, the pin was also queried for six binding/spacing
ambiguities in top-level, free-function, and nominal-method wrappers (18
parses). Unbound `probe -2` is a command call with a negative argument, while
`probe-2`, bound `probe -2`, and completed `probe() -2` are subtraction. After
binding, `probe` followed by a newline and `+2` remains two expressions;
unbound `probe *2` is a command splat. Root read every printed AST and
independently checked the compiler, adapter, executable, all inputs and raw
stream digests against the capture receipt:
`/opt/mldata_ssd/adamas-v2/source-closure-grammar-20261019-01/case_legacy_expectations/pinned-command-ambiguity-01/receipt.json`
(SHA-256 `78dd71d3a4f0eac1f628ca7036c526f686f830d188aa3e4408c0cfa39ae61351`).
Candidate checks must preserve the implemented binary/statement shapes.
The numeric command-negative form now requires Complete and the exact Call
shape in all three wrappers; its earlier conditional refusal allowance is
removed. Unimplemented splat forms may remain Unsupported; they must never
be published as a different binary expression. This is selected
parser-AST evidence, not semantic or execution equivalence. The packet's
33,541,314 bytes of generated executable/cache products were removed after
audit; inputs, receipts and raw streams remain. Grammar, binding, scanner,
or pin changes invalidate this discriminator and require recapture.

The first root-run combined full gate is RED: 2,468 examples, 32 failures,
zero errors and zero pending (135.187 seconds). All captured source/spec
digests remained unchanged and owned scratch was empty afterward. Receipt:
`/opt/mldata_ssd/adamas-v2/repro-test-runner-20261019-01/common-grammar-full-01/result.json`.
The failures include legacy scalar/path and direct-method-owner admission
expectations, changed unsupported diagnostics, and an actual regression:
same-line trailing commas previously accepted by direct scalar calls are
rejected by the shared call core. No integration closure follows from the
35-example focused green run or the separate six-example command-ambiguity
green run. Preserve rejection of a newline before an argument comma while
repairing the common call production. A newline after an argument comma is
valid Crystal syntax and must not be treated as a forged source layout.
Each changed syntax-admission expectation needs
a pinned discriminator and concrete AST assertions; a changed status alone
is insufficient. Production, metadata, and diagnostic repairs must pass their
focused guards and a new unfiltered stable-source gate before promotion.

The common call-layout repair is anchored to an additional 18-case capture:
`/opt/mldata_ssd/adamas-v2/ordinary-expression-20261019-01/call-comma-pin-01/receipt.json`
(SHA-256 `22e14aa6b8d2df94cc88bb419b7a4c27e1e18cb8f83206b1e817a9d0d8e2ffe4`).
The pin accepts `target(1,)`, `target(1,\n)`, `target(\n1)`, and
`Box.lookup(\n1)` in top-level, free-function, and nominal-method contexts.
It rejects `target(1\n,2)` and `target(1\n,)` in all three. Root checked
the executable, adapter, inputs, build/run status and raw streams against
63 file digests. A newline-after-comma source-equivalent clone is a positive
control; a newline-before-comma clone remains a negative control. This
changes the existing call-layout validator, not a context admission flag.

Legacy compatibility updates also use a 50-source upstream AST capture:
`/opt/mldata_ssd/adamas-v2/source-closure-grammar-20261019-01/case_legacy_expectations/pinned-legacy-shapes-01/receipt.json`
(SHA-256 `6eb032a53f405dc9c0bf8d79daba6e503c70e31f4211033855ffbeb3200a9734`).
Root read all 50 raw ASTs and independently checked 59 file digests. In
particular, `a = 1; a *2` is a command call with a splat argument in the pin,
despite the local binding. A candidate binary multiplication for those bytes
would be a false Complete result; an unsupported command form must remain
tree-free. Namespaced call suffixes, grouped/nested call positions and outer
postfix-control assignment shapes are separate selected discriminators.

Another 12 exact legacy fixtures were parsed by the pin using its complete
pretty-printed AST, rather than the earlier incomplete child projection:
`/opt/mldata_ssd/adamas-v2/common-grammar-pin-compat-20261019-01/full-ast-run-01/receipt.json`
(SHA-256 `9a8109f2f92f70ffc4cafe314c9e7360617788fffe963974db6e58d85358d3ab`).
Root read all fixture bytes and trees and checked 22 receipt, input, tool,
executable and stream hashes. The selected shapes include `loop do` inside
Assign, If, Not and a receiver block, and ordinary, private and self methods;
the other fixtures cover positional arguments with an attached block, Nil,
qualified Path, And and Or. The raw complete output is
`execute.stdout.log` (SHA-256
`1137a3874f2002326c915e655e3440c265a59d198ef756583ba7c92fca49dffb`).
The former projection omitted Block and control descendants and establishes
acceptance only. These captures justify concrete syntax assertions, not
semantic support, native execution or whole-language compatibility.

The original 12-fixture capture has no retained orchestrator invocation. Root
therefore independently rebuilt the inspected driver and executed it against
the same immutable fixtures in a private environment using only the pin's
source/library paths. All three commands exited naturally, no owned process
group remained, and the complete AST output matched byte for byte. Root
replay receipt:
`/opt/mldata_ssd/adamas-v2/common-grammar-pin-compat-20261019-01/root-full-ast-replay-01/receipt.json`
(SHA-256 `7231d62a0bdc8e95044b3871dd99343ebc6c8c8520cd908beb748946244ffcd2`);
saved runner SHA-256
`c207e9489128b161cfb9963cc8605a0d117c005f39a1d72bfbbc84eacf3ced37`.

## Combined integration gate

The final root-run unfiltered command was:

```sh
python3 -I -B -S scripts/test.py --temp-root /opt/mldata_ssd/adamas-v2/repro-test-runner-20261019-01/common-grammar-full-02/scratch -- --error-trace
```

It passed 2,468 examples with zero failures, errors or pending in 137.771
seconds. All 603 captured input digests matched before and after, and owned
scratch was empty afterward. The source state is the receipt's exact input
map based on `de5a666024dd6310d0ae6432d572c91dd64ae733`, including the then-uncommitted
integration and compatibility corrections. Receipt:
`/opt/mldata_ssd/adamas-v2/repro-test-runner-20261019-01/common-grammar-full-02/result.json`
(SHA-256 `a4bd6e43efef670ef33531acb8f097a8a3be90c6003005d3b493ebf066c821ba`).
Root checked the live inputs against that map again before committing.

The pinned formatter also passed for all 27 changed/new Crystal paths, with
unchanged inputs and removed owned scratch; receipt:
`/opt/mldata_ssd/adamas-v2/repro-test-runner-20261019-01/common-grammar-format-02/result.json`
(SHA-256 `75ef274c18d3a5f96066e97680b65b70ed59469872f492ad8b10b9d445b92106`).
The ten-spec compatibility gate passed 247 examples after replacing the
Pin-confirmed admission expectations with concrete AST/span checks and
retaining tree-free refusals for unsupported forms. The root full gate
independently includes those same frozen files.

Root's verdict is ROBUST within this integration scope. The shared entry
removes the scalar precedence/atom duplicate and specialized top-level Path
call parser, preserves the characterized binding-sensitive command/subtraction
and statement boundaries, and retains exact source/arena validation and native
refusal tests. The ordinary assignment path shares local and admitted IVar
RHS parsing and places postfix If/Unless around the complete Assign. Common
calls retain trailing commas and multiline argument layout according to the
selected upstream discriminators. No context admission flag replaces the
deleted scalar helper.

The first RED combined gate and the later GREEN gate are distinct source
states. This final result closes the earlier integration/full-gate pending
statements only for the recorded ordinary grammar, assignment, call-layout
and direct Block separator changes. It does not establish full-root candidate
projection for every newly admitted fixture, general semantic or binding
authenticity, whole-source closure, native support for the added syntax, or S1.
Changes to the shared parser, scanner/binding state, relevant validators,
characterized expectations or Crystal pin invalidate this result; rerun the
affected falsifiers and the unfiltered stable-input gate before promotion.

## Typed-array lexical composition repair

Status: **VERIFIED within the parser/publication regression scope below**.
The source-closure capture at `c9dc5cc` reached
`src/adamas_v2/frontend/tuple_literal_parser.cr` and raised an uncaught
`ArgumentError` while publishing its `children = [] of NodeRef` expression.
The preceding authored character literal `'{'` makes the private
`EmptyTypedArraySourceIndex` stop permanently before that real array opener.
This is a publication failure, not a measured unsupported grammar boundary.
The instrumented Compile Session capture is
`/opt/mldata_ssd/adamas-v2/source-closure-grammar-20261019-01/case_legacy_expectations/capture-03/receipt.json`
(SHA-256 `df22bd65d5d75ba5b7d40f150804eb5fd11e60bc919360a0f632a28a8f1deb22`).
Its build passed, execution exited 1, and no JSON closure report was produced;
there is no new whole-source coverage count or S1 result from that attempt.

The root-run four-example composition spec distinguishes the cause from an
array-layout failure. The baseline and forged comment/plain-string checks
pass, while an earlier legal character literal and an earlier legal `4 // 2`
each trigger the same publication exception. All 603 captured inputs remained
unchanged and owned scratch was removed. RED receipt:
`/opt/mldata_ssd/adamas-v2/repro-test-runner-20261019-01/typed-array-composition-red-02/result.json`
(SHA-256 `2570a322d50c657867507e4da7c7a26de1996a81b8370c3f9f4345bee330eb31`).
The first draft's single-slash division example was unsupported by the current
parser and is not evidence for this repair; it was replaced before the second
RED gate.

The CAUTION change replaces the index's duplicate byte scanner with
the shared lexical cursor. A cached opening-bracket offset must come from a
real token event at that exact byte. Supported scanner contexts must compose
across earlier annotations, characters and floor division. Unsupported/error
events and opaque macro/literal prefixes must stop authentication, rather than
exposing source-like bytes inside them. Existing revision, arena, Path, span
and horizontal `[] of` layout checks remain mandatory. Rollback is the exact
validator diff; this repair does not change the public tree representation.
The index keeps one immutable byte copy and an incremental token cursor;
every encountered real opener is cached, including when public nodes are
allocated in reverse source order.

The strongest likely failure is falsely authenticating an opener inside an
opaque literal or macro after enabling additional scanner contexts. Guard
checks therefore need real positive fragments and forged comment, string,
regex, percent, heredoc and macro bodies, plus valid earlier lexical forms.
DoD is the composition/shape specs passing through `scripts/test.py`, the
unfiltered stable-input suite, and a fresh unchanged-input Compile Session
capture that parses the original unit without that exception. A later closure
barrier remains a separate frontier. No repair is verified until those gates
run; scanner, parser, validator or Crystal-pin changes invalidate the result.

The unchanged-input replay now completes without the exception. Capture 04
records 192 units and 192 parse results: 36 Complete and 156 Unsupported, with
190 resolved local and two resolved pinned require edges. The original
`tuple_literal_parser.cr` unit is Complete. The root audit checked all 206
local input digests, all 192 captured unit digests and every raw child stream;
both build and probe exited 0 with no surviving owned processes. Receipt:
`/opt/mldata_ssd/adamas-v2/source-closure-grammar-20261019-01/case_legacy_expectations/capture-04/receipt.json`
(SHA-256 `3de71119bc31b0f3eb2673dfc1a0c1d11e4032ee9b233e4ac5ace54693925ece`).
The report has SHA-256
`09bc4568733ce6a24024215ae5377a4bbb4f951691e0406fc18adc706798397f`.
Compile Session reports Stable capture but Rejected closure and NotReady;
its 156 uncapped diagnostics describe remaining unsupported syntax. This
does not invoke ProductCompiler or native lowering and produces no S1.

The first repair is VULNERABLE despite its 2,477-example green full gate.
A root-requested pinned discriminator accepts the nominal method expression
`collect(items:[] of Item)`, while the candidate raises the publication
exception. The new blanket opaque guard for `:[]` also makes the candidate's
previously accepted `true ? 1:[] of Item` raise instead of returning a parse
result. That second case was initially misclassified as compatible syntax;
the pinned replay below rejects it. The root-run focused RED
gate records 30 examples with two errors; both spaced controls pass, and the
operator-symbol fragment decoys remain rejected. Receipt:
`/opt/mldata_ssd/adamas-v2/repro-test-runner-20261019-01/typed-array-colon-red-02/result.json`
(SHA-256 `7aa7b34984561362ee8cf0f5ed275288281a2930321fc80a51ef7abfd8ae1a88`).
The repair must distinguish delimiter and operator-symbol contexts before
promotion; full-suite green alone did not cover this composition. Capture 04
is evidence for the original character-literal failure only, not closure of
this newly falsified route.

The actual raw pinned AST replay corrects that assumption: adjacent named
`collect(items:[] of Item)` is valid, but `true ? 1:[] of Item` and
`collect(items :[] of Item)` both raise Crystal SyntaxException. The candidate
instead publishes Complete trees for both invalid forms. The 12-case replay
is an execution diagnostic, not an automatic parity verdict; root inspected
the raw ASTs and exceptions. Receipt:
`/opt/mldata_ssd/adamas-v2/source-closure-grammar-20261019-01/case_legacy_expectations/colon-array-symbol-compat-02/receipt.json`
(SHA-256 `acbf1e8a2e16f5e068a007ebbc6024a18cd60d68c59902d92c50bb08600d4cf3`).
The corrected repository test gate has 31 examples, two failures and no
errors: both incompatible forms incorrectly return Complete. RED receipt:
`/opt/mldata_ssd/adamas-v2/repro-test-runner-20261019-01/typed-array-pin-invalid-red-01/result.json`
(SHA-256 `ad4f9d338f8e7a9056852ee48176e9d9dc6c61dca82ece7a9aca0f120600d4a8`).

The revised CAUTION scope includes the existing named-argument lookahead and
ternary parser. Require the named key to touch its colon, and preserve the
operator-symbol boundary after a ternary colon. Remove the speculative
ternary-question grammar from the source index; only real adjacent named-key
separators need their bracket provenance preserved. No extra owner grants,
validator classes or source-index layer are admitted. Keep the real spaced
ternary and adjacent named-argument controls, opaque-decoy refusals and
reverse-source allocation checks. The same focused/full/capture DoD applies;
rollback includes the parser guards and validator together.

The final unchanged-input replay, Capture 05, preserves the 192-unit result:
36 Complete, 156 Unsupported, 190 resolved local and two resolved pinned
require edges. The original tuple parser unit is Complete, with no publication
exception. Root rechecked all 206 local input digests, all 192 captured unit
digests, the executable and every child stream. Receipt:
`/opt/mldata_ssd/adamas-v2/source-closure-grammar-20261019-01/case_legacy_expectations/capture-05/receipt.json`
(SHA-256 `f6f9c5c4f85358ae7f17dd9e2f83f2539b8e0c4f36160a7e6e89ac6521a6c922`).
The report has SHA-256
`a3a6614018ba0b80bdeedabc8ce4eec03387652b445c575cd0c38b2947b7e2fc`.
Capture remains Stable, closure Rejected, readiness NotReady; these are parser
diagnostics, with no ProductCompiler, native compilation or S1 invocation.

The final 17-case raw pinned replay keeps adjacent and spaced nominal named
arguments, spaced numeric and symbol-arm ternaries, a typed default, a nested
named call and nested spaced ternaries valid. Invalid adjacent ternaries,
space-before-key-colon and operator-symbol suffixes return tree-free
Unsupported without throwing. The existing top-level named-call limitation
remains. This is an inspected syntax classification diagnostic, not full AST
parity. Receipt:
`/opt/mldata_ssd/adamas-v2/source-closure-grammar-20261019-01/case_legacy_expectations/colon-array-symbol-compat-03/receipt.json`
(SHA-256 `70fce8ec8cb689790371c870b0c92a52ce743bf1bf603a6cdbd6e6a6a9dabfb0`).
Its raw stdout has SHA-256
`e601dff7b24f669274f81c841c74c6398031a59077a4b8add609fcfb84af26cd`.
After auditing hashes, absent owned process groups and open-file checks, root
removed the two captures' private build/cache/home/tmp/xdg directories:
106,011,212 bytes including 2,400 `.bc` and 2,400 `.o` files. Sources, raw
streams, reports and receipts remain. Cleanup receipts are the sibling
`capture-05-root-cleanup.json` and
`colon-array-symbol-compat-03-root-cleanup.json`, with SHA-256
`e93c2fc7775b47f8300b4e12adf904706f0685474e0e575ea555e87cb9c034b0`
and `b19e4ce2f1dd499d0d4cfcaeb484bfffd577bfc965b38591e56bfb0d848b16e9`.

The final focused gate passed 46 examples with zero failures, errors or pending
and 603 unchanged inputs. Receipt:
`/opt/mldata_ssd/adamas-v2/repro-test-runner-20261019-01/typed-array-pin-invalid-green-01/result.json`
(SHA-256 `efac82f3bece165b4c419316dd2b5d8b09c2044d73a0b400598a9739198b2a7a`).
Pinned formatting passed the three production files and composition spec
without changing them; format receipt SHA-256 is
`04528b9e3639304e5a6e2f4169b84b0f48dee72bde35303b2a5f156b3cf13158`.
The unfiltered `scripts/test.py -- --error-trace` gate passed 2,482 examples
with zero failures, errors or pending in 321.576 seconds. Root rechecked all
603 captured source/launcher digests; inputs were unchanged and owned scratch
was empty. Full receipt:
`/opt/mldata_ssd/adamas-v2/repro-test-runner-20261019-01/typed-array-final-full-02/result.json`
(SHA-256 `e67b955f8a974bdb3fb20a5384678cacef40bdf4e100b654247c99f283ccf77a`).

The proportionate adversary verdict is ROBUST for the original Char/floor-
division publication failure and the measured colon classifications. The
checked counterexamples include opaque literal/macro forgeries, reverse
source allocation, real adjacent named arguments, valid spaced ternaries and
Pin-invalid colon forms. This does not establish a general lexical-role
parser, all typed-literal compositions or whole-source AST parity. Changes to
the lexical cursor/decisions, named-key roles, parser guards, public tree
validation or Crystal pin require the focused falsifiers, raw pinned
classification replay and stable-input full/capture gates to be rerun.

## Common recursive type grammar

Status: **VERIFIED within the measured syntax, source-role, and consumer-refusal
scope**. The implementation replaces the former
fourteen-position `TypeParsePosition` and six-case
`TypeCompositionPermission` policies with one recursive syntax family:
`Path`, `GenericType` (ordered positional or named type-argument children),
`NilableType`, `GroupedType`, and `UnionType`. It is admitted in actual
type-bearing annotation and typed-literal slots. This is syntax composition,
not type resolution or lowering.

The same recursive family now covers free-function and proc annotations,
nominal method parameters/results, IVar parameters/default annotations,
stored fields, getters and properties, module-alias RHSs, typed locals, and
typed array/hash children. `GenericApplication` remains a distinct expression
root with positional recursive type arguments; named expression-application
arguments remain unsupported. `IsA` remains a separate narrow grammar, and
`NilableCast` retains its Path-through-Nilable target grammar. Existing
standalone method `self` policy is preserved. Recursive `Self`, `typeof`,
numeric/splat/tuple atoms and other unimplemented type forms remain
Unsupported; malformed measured common forms are Rejected. No declaration,
header, owner, or standalone Generic/Grouped/Union root form was added.

GenericApplication ownership may cross source-shaped If/Unless condition, then,
and else children; While/Until condition and body children; and the single child
of a parenthesized Expressions node. `elsif` remains an If nested in the prior
If's else child. This ancestry walk is structural only: existing source-layout,
parentage, and IfChain validation authenticate those edges. See the [focused
ownership regressions](../spec/frontend/generic_application_control_owner_spec.cr)
and [current parse-only census](BOOTSTRAP_SDD.md#current-parser-capture-2026-10-25).
Other control and owner forms remain outside this boundary.

The duplicate generic/composition owner-permission passes were removed. Common
type children are checked against actual syntactic slots using the existing
parent index; declaration owner proofs, defaults, source geometry and exact
slot guards remain in place. Unique parentage, reachability, arena/revision
identity, delimiters, opaque-source checks and literal-specific `[] of` and
`{} of Key => Value` geometry are retained. The existing cursor source index
now authenticates brace and bracket openers without a new index or validator
layer; FatArrow lexing honors TypeSyntax, and typed-literal preflight is scoped
per statement. The legacy standalone Path and Path-only Nilable fragment
corridors remain bounded; source-valid FunctionSignature annotations are
admitted only through their declaration slots. This does not establish a
general public do-block binding contract.

The initial pinned RED03 run executed eight examples: seven failures, zero
errors and zero pending, reproducing free-function generic and typed-literal
composition refusals against `bfa0460`. Receipt:
`/opt/mldata_ssd/adamas-v2/repro-test-runner-20261019-01/common-type-grammar-red-03/result.json`
(SHA-256 `2d6c76a3f39695b3f1419521ddde1de02518bada979b4be5d60c403d977f264b`).
Two earlier attempts stopped on spec-compilation mistakes and are not
behavioral RED evidence.

Raw Pin capture-05 is a 32-case syntax classification only: 22 Complete,
7 Unsupported and 3 Rejected. Its stdout SHA-256 is
`bbe2a3783a20ff22aa046b01a5c25a6a19e095080c214cb8b5edc7aee9dcc0cb` and
receipt SHA-256 is
`5bf4cfca7c8f88b6b7294be4c2b00507f19c2934d525383ed91eeed9e06c7c67` at
`/opt/mldata_ssd/adamas-v2/source-closure-grammar-20261019-01/recursive-type-grammar-raw-01/capture-05/receipt.json`.
It establishes no candidate/Pin AST parity. The integrated focus-07 gate
passed 551 examples with zero failures, errors or pending; source and manifest
inputs were unchanged. Fresh source-closure capture-07 reports 189 units:
37 Complete, 152 Unsupported and 0 Rejected, with 187 local and 2 pinned
edges resolved and 152 uncapped diagnostics. Its receipt SHA-256 is
`0a5bbe9ba0dfb1724cc13ce49b07c4bdf6f9c4ae7fd043bcbd1247954d1f73a9`; report
SHA-256 is
`60e5a170cfaffb4953dc865a523e590c39659fe4d14a5d8729aedbdbce25694a`.
These are bounded parser/source-closure observations, not whole-source AST
parity. Native/HIR consumers still refuse unimplemented Generic/Grouped/Union
semantics with UnsupportedSyntax and produce no executable native result.

The final unfiltered `scripts/test.py --temp-root <owned-external-scratch> --
--error-trace` suite passed 2,511 examples with zero failures, errors or pending
in 142.919 seconds at base HEAD `bfa0460571ce6bd645fa18c23df3515af6a49eba`
plus the common-type worktree. Its 606 declared source/spec/runner inputs and
the separately captured fixture manifest were unchanged and match the final
implementation. This is an input inventory, not a complete process-read
closure. Receipt:
`/opt/mldata_ssd/adamas-v2/repro-test-runner-20261019-01/common-type-final-full-02/result.json`
(SHA-256 `1509e6dfcad9ff54ca06d4266314b8216d5183ce41d2ee2efcf2db473023a958`).
The final pinned format check passed all 53 changed/new Crystal paths; receipt
`common-type-format-06/result.json` in the same verification root has SHA-256
`5f3eff21bfb2e357f7443a20c5603416802633f7bac8202c4f9e2efe2f537ea4`.
Both gates left their owned scratch directories empty. Root review returned
**ROBUST within the exercised grammar, source-role, and refusal boundaries**;
it does not establish general public-tree binding authenticity or bootstrap.
The strongest failure mode is
publishing an accepted type in a wrong child slot or dropping source/owner
guards while removing duplicated policy. The focused shape, wrong-slot,
source-rebasing, malformed-delimiter, depth-limit, GenericApplication, IsA and
consumer-refusal cases guard that boundary. Rollback is the atomic parser,
validator, source-index and test diff. Parser/type grammar, source
authentication, publication, consumers, Crystal pin, tool, or input changes
invalidate the corresponding RED, Pin, focus and source-closure evidence and
require their discriminating gates to be rerun.

## Nominal constant RHS expression reuse

Status: **VERIFIED within measured syntax, source/owner, and native-refusal
scope**, based on common-type commit `dd2d5da` plus this slice. Before the
change, the unchanged `PinnedCrystalSourceEnvironment` unit stopped at
`AUTHORITY_READ_CHUNK = 8 * 1024`.
`ConstantMemberParser` already parsed its RHS through `ExpressionParser` in
`NominalBody` with a fresh binding set, but a subsequent `nominal_constant_rhs?`
node-kind allowlist rejected arithmetic and parenthesized direct calls. The
public Assign shape validator duplicated that policy in
`nominal_constant_value?`; removing only the parser check would still fail
publication. `ParseSession` also forwarded the arena helper; the unused
forwarder was removed with it. The
owned external RED spec executed two examples, both failing on that allowlist
with zero errors; it checks the intended assignment/target/call ownership,
operator form, child order and source spans. Receipt:
`/opt/mldata_ssd/adamas-v2/repro-test-runner-20261019-01/nominal-constant-expression-red-01/result.json`
(SHA-256 `1a50a09deff9b97d51746d852398d05e73bacffd1719700b532e87adde53838b`).
This ran at the common-type worktree bytes before their commit, with 607
declared input hashes unchanged and owned scratch empty.

The implementation removes both redundant node-kind policies and the
unused helper/forwarder, reusing the existing expression grammar and common
Assign shape checks rather than adding a
constant-expression parser. Admission follows that parser's `NominalBody`
boundary; this slice explicitly measures operator and parenthesized direct
call RHSs, logical And, nil, predicate, parenthesized, implicit-argument,
typed-array, typed-hash and nested-tuple compositions. Existing target Paths,
visibility owners, same-line/horizontal
spacing, compound/typed target refusals, missing-RHS diagnostics, binding
isolation, target/owner/source/arena/revision checks and the separate leading `::Path`
route must retain their established behavior. The parser remains authoritative
for RHS grammar; this does not establish a general public-AST value-role or
binding-authenticity contract. No new declaration context or keyword-expression
capability is implied.

Risk: **CAUTION**, because more initializer syntax reaches consumers. The
strongest failure is silently discarding an initializer while compiling a
following scalar expression. The existing native nominal index rejects a
class whose sole member is an assignment before lowering `main`; the guard
must be exercised with arithmetic and side-effect-looking call initializers
followed by a scalar expression, requiring UnsupportedSyntax, no executable,
and no staging artifacts. Native initializer execution remains unimplemented.

DoD: pinned `scripts/test.py` with owned external scratch must pass the new
frontend shape/span spec, existing nominal assignment/owner controls and
native nominal refusal spec, then the unfiltered suite. Pinned formatting
must pass on the exact changed Crystal paths. Refresh the unchanged source
closure capture to locate the next grammar blocker; a larger Complete count
does not prove semantics, whole-source AST parity or bootstrap. Rollback is
the atomic constant-parser/helper/test diff. Parser entry/context, source
authentication, publication, consumer, pin or declared input changes invalidate
the corresponding evidence and require the discriminating gates to be rerun.

The unfiltered pinned suite passed 2,519 examples with zero failures, errors
or pending in 141.845 seconds. Its 604 declared Crystal/runner input hashes
were unchanged and match the implementation. Receipt:
`/opt/mldata_ssd/adamas-v2/repro-test-runner-20261019-01/nominal-constant-full-02/result.json`
(SHA-256 `33023681f09f5480e45c50dfd7bd557f11e252d62acdc78892ef4180097166d8`).
The two separately captured fixture manifests were unchanged during that run.
Afterward, contradictory classification/count/description metadata in the
constant fixture was reconciled with its existing 24 Complete, 10 Unsupported,
6 Rejected status expectations. All case sources and parser statuses stayed
unchanged; no new Pin AST parity measurement is claimed. The final 209-example
focus re-exercised those fixtures, shape/span and native-refusal checks with
zero failures, errors or pending in 10.004 seconds. Its receipt in the same
verification root, `nominal-constant-integrated-focus-04/result.json`, has
SHA-256 `032692cd4c7048644c88445dd0459b789da7003a2f63bff6e8038ed6380eb795`.
The metadata reconciliation record is
`nominal-constant-fixture-metadata-check.json` (SHA-256
`ddd90eb3c73f66659177ddc3c770b899568b7a11e1d63874836bbfb1ad8f268c`).
Pinned formatting passed all 12 changed Crystal paths; receipt
`nominal-constant-format-02/result.json` has SHA-256
`dad9da865f34ef49b1b6edd607a855e5e8deb956740fa372c7d4f6eb86c41edb`.
All three test/format runs left their owned external scratch empty.

Fresh source-closure capture `nominal-constant-capture-01` reports 189 units:
37 Complete, 152 Unsupported, 0 Rejected; 187 local and 2 pinned edges are
resolved, with 152 uncapped diagnostics. Counts are unchanged because the
same source unit now reaches ordinary `as` at bytes `[3781,3783)` on line 100,
after the former arithmetic constant barrier. Other measured blockers include
assignment-RHS `if` in `local_require_discovery.cr` at `[829,831)` and
`abstract` in `source_provider.cr` at `[1265,1273)`. Root independently matched
all 189 source byte counts/digests and 203 current local source inputs.
Capture receipt:
`/opt/mldata_ssd/adamas-v2/source-closure-grammar-20261019-01/case_legacy_expectations/nominal-constant-capture-01/receipt.json`
(SHA-256 `f07f6eae9472bb9d666968b916d3e321bfee3220e734f6a02bcb463790f05e01`);
report SHA-256 is
`b0f75abd36afe832742062525b3bcffe7a334a79b8b5d781d5e369e96ad84bf8`.
After all process groups drained, cleanup removed 43,781,461 bytes, including
1,156 `.bc` and 1,156 `.o` files; retained evidence hashes stayed unchanged.
The sibling `nominal-constant-capture-01-cleanup.json` has SHA-256
`f325edf6cfbdd294a62cb801313cb351d0c15fc39e3a9d128d222415b08bdd08`.
Root's adversarial verdict is **ROBUST within the exercised syntax, source/
owner and consumer-refusal boundaries**. This supersedes historical constant
RHS kind restrictions, but adds no constant evaluation, whole-source AST
parity, HIR/native initializer semantics, S1 or bootstrap result.

## Shared assignment RHS prefix If

Status: **VERIFIED within the bounded syntax, source/owner and consumer-refusal
scope below**, in the atomic successor to `07de62b`. The source-closure capture above
stops `local_require_discovery.cr` at `refs = if` in a method with generic
parameter/result types. The parser already has a strict assignment-value If
production, but admits it only through a prescanned direct-self-method grant
whose eligibility depends on the Case signature policy. That couples an
ordinary expression to an unrelated receiver/signature capability.

The external RED test at
`/opt/mldata_ssd/adamas-v2/repro-test-runner-20261019-01/shared-prefix-if-red-01/result.json`
(SHA-256 `ea9544393f14a76c2c3e8af49d1f71c27c3ad1638dd7a23901bb241bdd64a7fc`)
executed one example with one failure and zero errors/pending at `07de62b`.
The diagnostic was `keyword expression is outside the method expression
slice`. Declared inputs stayed unchanged and owned external scratch was
empty. The example contains both receiver and receiver-free methods, but the
first failed assertion prevents claiming that both paths were exercised.

Admit the existing strict prefix If production as the complete RHS of a
simple local statement assignment in MethodBody and ProcBody contexts,
including nominal methods, visibility-wrapped methods, method controls,
callbacks and Proc bodies. The separate direct NominalBody local initializer
route remains outside this slice. Receiver kind and signature type grammar must not grant this
expression. Dispatch only after the ordinary assignment parser has consumed
an authentic local target and `=`; remove the If prescan/grant plumbing. Keep
Case and IsA eligibility unchanged. Remove the obsolete Case-arm-specific
assignment-If owner adapter once the shared statement-role walk replaces it.
Preserve the richer historical root and
FunctionDef If-expression lane, including its existing arm sequences and
post-expression operators.

The common strict production still requires an explicit else and one
expression per arm, with nested If admitted only as a whole arm. Missing
else, empty/multiple-expression arms, elsif, unless, If arguments/defaults,
assignments inside conditions/arms and operators following a completed strict
If remain outside this measured slice unless a preexisting independent route
already admits them. Existing expression-kind owner restrictions remain in
force; supporting If inside a Proc body does not admit Proc literals in If
arms. These are candidate admission limits, not a claim that
the corresponding Crystal programs are malformed.

Fresh pinned Crystal raw probe
`/opt/mldata_ssd/adamas-v2/source-closure-grammar-20261019-01/shared-prefix-if-raw-20261019-01/receipt.json`
has SHA-256 `74ff9ecf010b6bba0af049eba6ac42d3127768916bae89b7dc36628d351f43c1`;
raw stdout SHA-256 is
`d34858e80b36b7f8e996a3e2c9e0123c3c1b9dd78f122ce13688e0dab0196df0`.
Version/build/execution exited zero with drained process groups. Root matched
the compiler, binary, driver, all 21 fixture bytes and raw stream hashes.
Nineteen fixtures produced ASTs and two produced syntax errors. The ASTs show
Assign[Var, If[condition, then, else]] across the tested owners; omitted/empty
arms use Nop, multiple expressions use Expressions, elsif nests If, unless
uses Unless, and a trailing operator calls on the completed If. This probe
records classification and printed shape, not spans, whole-AST parity or a
complete import/read closure.

Publication must match every source-discovered local `= if` to its exact
Assign/Var/If refs, target and equals spans, child order, condition/arm spans,
else/end tokens and nested whole-arm links, with reverse tree coverage. A
source-only legacy-owner guess is insufficient: choose the historical lane
only when both source facts and actual root/FunctionDef ownership prove it.
Proc preflight and public-tree validation must consume the same authenticated
assignment-role facts; they must neither reject valid parser trees after
Complete nor admit an arbitrary If argument through an owner exception.
Preserve arena/revision, unique-parent, source omission, target rebasing,
borrowed-end and expression-subtree forgery guards. The separately documented
general public-tree binding limitation remains open.

Risk: **CAUTION**. The strongest failure is partial admission: the parser
accepts a new owner but a later owner validator throws ArgumentError, or a
legacy/source heuristic bypasses strict source coverage. Guard every newly
admitted owner through actual Parser.parse publication, retaining both
historical-lane controls and coherent public-tree source/edge forgeries.
Generic-signature and Proc/callback native consumers must refuse unsupported
programs with UnsupportedSyntax, no executable and no staging artifacts;
existing supported scalar If execution must retain its behavior.

DoD: pinned `scripts/test.py` with owned external scratch passes the external
RED, new owner/shape/span tests, existing If ownership and native controls,
then the unfiltered suite with stable declared source/spec/runner inputs and
the separately recorded fixture manifests. Pinned format checks pass the
exact changed Crystal paths. Refresh the live source capture (189 units
before removing the obsolete Case-arm adapter) to identify the next actual
blocker. Rollback is the atomic parser,
source-index, publication and test diff. Parser/context, owner/source facts,
publication, consumer, pin or input changes invalidate the corresponding
evidence; no S1 or bootstrap claim follows from parser gates.

The implementation dispatches the existing strict production from the common
assignment parser after consuming the local target and equals token. An
explicit statement-position fact distinguishes statement dispatch from
conditions and Case subjects; the Case signature policy no longer grants
assignment-If parsing. The prescan grant, method-scope bookkeeping and
Case-arm-specific owner adapter are removed. A shared structural owner walk
authenticates MethodBody and ProcLiteralBody statement ownership. Proc
preflight and public-tree validation independently obtain the same sealed If
facts. A source-only historical-owner hint cannot bypass source coverage:
the actual root or FunctionDef owner must also match.

The final focused gate passed **312 examples**, including the original RED,
the added generic/self/visibility/control/callback/Proc owners, a top-level
Proc control, coherent source-omission forgery, existing ownership guards and
native refusals. The unfiltered gate passed **2,530 examples** in 133.177
seconds. Both had zero failures, errors or pending examples; their 607 and
606 declared Crystal/runner inputs respectively remained stable, as did the
two separately recorded JSON fixture manifests. Owned scratch was empty.
The pinned format check passed the exact 14 changed existing Crystal paths.
External evidence under
`/opt/mldata_ssd/adamas-v2/repro-test-runner-20261019-01/`:

- `shared-assignment-if-focus-03/result.json`, SHA-256
  `54f337340e5837eaa6da1dcb295efc5bcdb9ce76194acb5b8dde245714cc5316`;
- `shared-assignment-if-full-01/result.json`, SHA-256
  `3ba3efabacbae907da87c1b6b57f7301471204cfd7a55f8ea1a4d17d88825133`;
- `shared-assignment-if-format-02/result.json`, SHA-256
  `ec6677aa39baa9c97652d9e63530add3a4957d4a343a1233b848f03bf4555c6c`.

Fresh direct CompileSession capture measured **188 units: 37 Complete,
151 Unsupported, zero Rejected parse units**. Closure remains Rejected and
readiness NotReady. All 186 local and two pinned require edges resolved; all
151 diagnostics were retained without truncation. The inventory is one unit
smaller because the obsolete adapter was deleted; the unchanged Complete
count does not measure absence of grammar progress. In particular,
`local_require_discovery.cr` advances from `refs = if` at `[829,831)` to a
source-suffix refusal at `[917,1540)`. The pinned-source environment still
stops at ordinary `.as` at `[3781,3783)`. These are observed first barriers,
not semantic or whole-file compatibility results.

Capture receipt:
`/opt/mldata_ssd/adamas-v2/source-closure-grammar-20261019-01/shared-assignment-if-capture-01/capture-01/receipt.json`,
SHA-256 `18c0745e329addcc85ee86e9724164412492feb656aa3aa7d85ae4a3667b1ef4`;
report/raw stdout SHA-256 is
`6a46005373a1f7b54cda67a9bc5e883453eb388c02a0fa5197da537f3517d4ce`.
Root independently checked all 202 declared live src/bin inputs, the 188
actual source bytes, driver, runner, authority, compiler, pkg-config, built
probe and all five stages' raw streams. Inputs remained stable and process
groups drained. This capture invokes neither ProductCompiler nor native
compilation. Root's adversarial verdict is **ROBUST within the exercised
grammar, source/owner and consumer-refusal boundaries**. General public-tree
binding authenticity, broader If syntax, execution of new owners and
S1/bootstrap remain open.

After audit, owned capture products were removed: 43,812,142 bytes, including
1,154 `.bc` and 1,154 `.o` files. Root rechecked all 18 retained evidence
entries and the absence of the five owned product directories. The sibling
`cleanup-capture-01-20261019.json` has SHA-256
`c62c514c370af3490581efb9acde9d85ffb892201cdbd27fe87dd001a0be402b`.

## Shared ordinary postfix Cast

Status: **VERIFIED within measured syntax, source/owner and native-refusal
scope**, based on `da40651` plus this atomic slice. The preceding 188-unit capture
stops `pinned_crystal_source_environment.cr` at `authority.as(Bytes)`, with
the `as` token at `[3781,3783)`. Ten captured units report the same ordinary
cast refusal. The shared postfix loop already handles `.as?(Type)` through
one helper, but deliberately refuses ordinary `.as(Type)` before parsing its
target. Reuse that postfix production and the common recursive TYPE parser;
do not introduce a receiver/signature permission matrix.

The external four-example RED at
`/opt/mldata_ssd/adamas-v2/repro-test-runner-20261019-01/shared-postfix-cast-red-01/result.json`
has SHA-256 `9d18075c7ba84cb82e542c6a08a97cebc36dfc47f10a4da1e1e2c9e827b1b550`.
All four assertions fail with the ordinary-cast Unsupported diagnostic at
`da4065193a86baa0da6e736cc46c0114274022eb`; there are zero errors or pending
examples. Root checked the raw streams and all 606 declared input hashes;
inputs were stable and owned scratch was empty. The examples cover the
witnessed generic self method, a private generic-target method, a file-root
cast and both arms of a method control.

Pinned Crystal raw AST evidence:
`/opt/mldata_ssd/adamas-v2/source-closure-grammar-20261019-01/shared-postfix-cast-20261019-01/receipt.json`,
SHA-256 `ecd1d7f1fcdd7189c1deadcac462b421c8b87c73f0987cd7ae905410206d8413`;
raw stdout SHA-256 is
`407291ff0d529ce0e8d9cddfa429ad1f01e9139fd26e74fbe0bf789130913739`.
Root checked the 19 fixtures, driver, compiler, binary and raw streams.
Fifteen fixtures yield ASTs and four yield syntax errors. Ordinary casts
produce Cast[receiver, type], distinct from NilableCast; recursive generic,
union, nullable and grouped targets are observed. The printed trees do not
prove spans, candidate equality, runtime behavior or a complete process read
closure. Recursive `.as?` targets that Crystal accepts do not expand the
candidate's existing narrower NilableCast policy.

The raw-probe cleanup removed 33,537,902 bytes, including 633 `.bc` and 633
`.o` files, after all process groups drained. Root rechecked all 28 retained
evidence files and the absence of the five owned product directories.
`cleanup-receipt.json` in the same directory has SHA-256
`497566098421597db65c1c15350b2825a77d5055831d0b471ff1b0811c8cdccf`.

Admit parenthesized ordinary `.as(Type)` through the shared postfix chain in
existing ordinary-expression slots, with a distinct appended `Cast` kind and
exactly two ordered children: expression receiver and recursive type target.
The existing shorthand parser delegates its implicit receiver to this same
postfix production; `.as(Type)` composes there without a new owner grant.
Targets reuse Path, GenericType, NilableType, GroupedType and UnionType with
their existing source/role checks. Preserve prior enum values. Source shape
must authenticate receiver boundaries, dot, the exact `as` keyword,
parentheses and complete target trivia; the type slot must not authorize a
type node in the receiver position. Ordinary casts and NilableCast must not
authenticate each other's keyword. Existing `as?` target limits, lexical
priority, budgets and owner restrictions remain intact. Bare targets and
additional type forms are outside this measured parenthesized slice.

Risk: **CAUTION**. The strongest failure is parser success followed by a
publication exception in an expression-owner allowlist, or a forged tree
borrowing a valid type/delimiter from another source position. Exercise actual
publication across existing owner families, recursive targets and postfix
chains, plus unchanged rebased controls and source/child-role forgeries.
Keep the parser helper modular and share the delimiter recognizer; preserve
separate target-admission policies for ordinary and nilable casts. Do not
extend wire profiles or semantic/native consumers as a side effect. A cast
followed by supported scalar code must refuse with UnsupportedSyntax and no
executable or staging products, rather than silently discard the cast.

DoD: pinned `scripts/test.py` with owned external scratch passes the original
RED, ordinary-cast owner/shape/span/forgery tests, existing NilableCast and
recursive-type regressions, native refusal controls, then the unfiltered
suite with stable declared input and JSON fixture manifests. Pinned format
checks pass the exact changed existing Crystal paths. Refresh direct
CompileSession capture against frozen production to measure the next actual
barrier; do not equate a changed first diagnostic with whole-file support.
Rollback is the atomic postfix/parser-kind/source-role/owner/test diff.
Changes to those inputs, the pin, publication, or consumers invalidate the
corresponding checks. No cast semantics, whole-AST parity, full Crystal
compatibility or S1/bootstrap claim follows from this syntax slice.

The first root-run integration check produced 146 examples, one failure and
zero errors/pending in 10.635 seconds, with stable declared inputs and empty
owned scratch. The new `receiver.is_a?(Int32).as(Bool)` composition was
Unsupported at the existing IsA owner walk; its Cast receiver shape also
omitted IsAPredicate. This is a concrete missing postfix edge, not evidence
to widen IsA receivers, targets or final method/Proc owners. Receipt:
`/opt/mldata_ssd/adamas-v2/repro-test-runner-20261019-01/shared-postfix-cast-focus-01/result.json`.

The missing edge is repaired only for the exact Cast receiver child. The
final root-run focused gate passed 208 examples, zero failures/errors/pending,
including the original four RED controls and four persistent public-tree
forgery tests. Separate IsA and GenericApplication receiver controls prevent
one composition from masking the other. Cast/NilableCast keyword substitution,
borrowed or clipped delimiters, and receiver/type child swaps are rejected;
unchanged metadata-rebased controls remain accepted. The unfiltered suite
passed 2,547 examples, zero failures/errors/pending, in 140.478 seconds of
wrapper time. Declared before/after inputs (610 focused, 609 full) and both
JSON fixture hashes were stable; owned scratch was empty. These manifests do
not establish complete process-read closure. Root also checked the pinned
format result for all 30 changed existing Crystal paths.

Final receipts under
`/opt/mldata_ssd/adamas-v2/repro-test-runner-20261019-01/`:

- `shared-postfix-cast-focus-02/result.json`, SHA-256
  `87d91820b2d84d79d3ca03b7a3b2abecb1449a47b0ee1a434eff72737d1018dc`;
- `shared-postfix-cast-full-01/result.json`, SHA-256
  `78f4e4da14f58696d5daaa82afad732f471e3f6d989dda4a81d5c215f84a6c0f`;
- `shared-postfix-cast-format-02/result.json`, SHA-256
  `08d5af896bfc886b43394a8dbbcb6382321d57e609061fd04c3821ff6b2c618e`.

The fresh direct CompileSession capture at
`/opt/mldata_ssd/adamas-v2/source-closure-grammar-20261019-01/shared-postfix-cast-capture-01/capture-01/`
is Stable, Rejected and NotReady, with 188 units, 37 Complete, 151 Unsupported
and 151 uncapped ParseFailure diagnostics. All 186 local and two pinned require
edges resolve. Root checked the 202 actual repository source inputs, all 188
captured unit byte/hash pairs, exact compiler/authority/driver/runner/pkg-config
inputs, binary and ten raw streams. Before/after inputs match, all five stages
exit zero and their process groups drain. Receipt SHA-256:
`c9397acad7003da0ee945dc90a256e968c2932d1962988bbbc35dce00d7f2e71`;
report/raw-stdout SHA-256:
`d6855375343c5bada3f548b9b2feb54f59a3c15103a482aef5c6be2ddca5893c`.
The ten previous ordinary-cast diagnostics disappear, but each affected unit
remains Unsupported at a subsequent barrier. The 37/151 count therefore does
not show whole-file progress, and this diagnostic capture invokes neither
ProductCompiler nor native compilation. No S1 exists.

After root checked the binary, cleanup removed only the five owned generated
directories, totaling 43,782,508 bytes in 2,308 files (1,152 `.bc` and 1,152
`.o`). Root rehashed all 16 retained evidence files and checked that the five
directories were absent. The sibling `cleanup-receipt.json` has SHA-256
`197ee1ec9077169237c4eb5de7333c348278a7f8de32b24b9e628d5f559ff54a`.

Root's adversary verdict is **ROBUST within the exercised Cast syntax,
source/child-role, preserved owner boundaries and pre-output native-refusal
scope**. The separate public-tree binding limitation below remains open.
Changes to the frozen sources, grammar/publication policies, consumer paths or
pinned toolchain require the affected checks to be refreshed; preserved logs
are historical evidence, not a readiness certificate for later revisions.

## Shared brace-block expression attachment

Status: **VERIFIED within the measured syntax, source/owner, regression and
native-refusal scope**, based on `65276c2` plus the declared working-tree
inputs below. The Cast capture above reports
16 occurrences of `same-line method body syntax is outside the SourceSpan
slice`, but this is not evidence of one separator defect. The common statement
loop reports that diagnostic when its callback leaves a nonseparator token.
Captured source bytes match the current source at these witnesses:

- `method_block_parameter_validator.cr:104`, `[5075,5077)`, leaves `||` after
  `codepoint_before(offset).try { |codepoint| identifier_part_codepoint?(codepoint) }`;
- `property_member_parser.cr:51`, `[1916,1917)`, leaves `{` inside an assignment
  RHS, `arguments.last?.try { |argument| @session.span_for(argument).end_byte } || keyword.span.end_byte`;
- `nominal_snapshot.cr:41`, `[1507,1508)`, leaves `{` in a receiver chain,
  `image.slots.each { |slot| slots[slot.id] = slot.view(identity) }`.

Other instances stop at tuple assignment or different callback bodies. Do not
relax statement separators to consume these leftovers: adjacent expressions
must still require their authored separator. The testable hypothesis is that
brace-call attachment belongs in common expression postfix parsing before
binary operators and in ordinary assignment RHS parsing. Existing adapters
attach blocks only after parsing a complete statement expression, which cannot
compose the witnessed operands. Pinned Crystal characterization and a failing
candidate shape/span probe are required before production changes.

The frozen candidate probe at `shared-brace-postfix-candidate-red-01` has
four examples: three failures (brace call before `||`, assignment RHS with
`||`, direct assignment RHS) and one passing receiver-chain control. Root ran
it at `65276c2` with 609 stable declared inputs and empty owned scratch;
`shared-brace-postfix-red-01/result.json` hashes to
`e47a15f77eff5f1971bd0c218d6e964f8d0109a099e0a8097ce625dacc7b129e`.
The raw pinned-Crystal probe at `shared-brace-postfix-pin-01` observes 18 ASTs
and six syntax exceptions from 24 stable fixtures. It places brace attachment
before binary/postfix continuation and keeps the whole `Or` in the assignment
RHS. Root rehashed the driver, 24 fixtures, compiler, built probe and six raw
streams, then read the AST output. Receipt SHA-256:
`a4d225f87560a630b49b3ddf5468133199e1ff99b57d66053586352ac39bb73e`.
This is raw association evidence, not normalized AST/span equality, complete
process read closure, runtime semantics or bootstrap evidence.

Risk: **CAUTION**. Brace versus `do/end` association, tuple/hash lexical
ambiguity, nested binding scopes, immutable owner authentication and partial
tree publication are the strongest failure modes. Preserve the existing
`do/end` path until its association is separately established. Reuse the
existing brace header/body/delimiter mechanics and admit no new body family
as a side effect. A production proposal must specify actual callee and owner
limits and remove or replace obsolete post-expression adapters rather than
add a feature-by-owner grant. Native consumers must continue to refuse before
output. Rollback is this slice's atomic grammar/validation/tests diff.

DoD: the frozen candidate RED becomes green with exact wrapper/operator/RHS
shape and spans; existing brace, callback, assignment, control, lexical and
source-forgery guards remain valid; pinned formatting and the unfiltered suite
pass with stable source/fixture manifests. Refresh direct source capture after
integration to distinguish actual first-barrier movement from whole-file
support. No runtime block semantics or bootstrap claim follows from this
syntax migration.

The implementation scope is an owner-independent brace postfix production,
using the active expression continuation and the existing one-simple-parameter,
one-line, one-expression block body. Keep the existing callee forms and their
positional-argument limits; do not add named arguments, zero-parameter bodies,
new statement families or native block execution in this migration. Replace
the post-statement method/proc/assignment adapters and their parser grants.
Publication must authenticate the brace source geometry and actual expression
parent slots, walking through composed expressions to the existing admitted
ultimate owners. It must retain those owners' binding/source requirements,
without creating another feature-by-owner parser route. A brace-authenticated
expression seal must not authorize a `do/end` wrapper merely because both use
`CallWithBlock`. The specialized postfix-control condition retains first claim
at its existing syntactic boundary; its body and owner policy are unchanged.
The common owner walk must stop at an `If`/`Unless` condition edge, including
when a call argument is nested below that condition. Parser suppression alone
cannot protect public immutable trees. A condition forgery must retain an
otherwise authentic nominal method ancestor so it actually discriminates a
shared-seal bypass. The former `ParenthesizedDirect` callback route remains a
complete simple-local-assignment RHS directly inside its existing `do/end`
block, with its existing one-Call body requirement. Sharing the postfix
production does not relax either of these publication policies.
Additional raw-pin forms remain characterization evidence until candidate
checks establish their admitted shape and source/owner contracts.

The first integrated focus run compiled and observed 260 examples, 14
failures and no errors. Its 612 declared input entries (606 existing files
and six deleted-path tombstones) and two separately hashed JSON fixtures stayed
unchanged; owned scratch was empty. The result receipt at
`shared-brace-postfix-focus-01/result.json` hashes to
`24b484bfdb7e7bd64e1f1dc211e5ab9a08831fcf8fa47abad7b2e06c71dc9d72`.
Besides obsolete placement refusals and changed shared diagnostic spans,
the new same-kind source-rebind test exposed an unguarded direct `Or` operand:
the immutable tree accepted a `do/end` wrapper where the new brace expression
was expected. The repair checks only direct `CallWithBlock` operands
of `Or` for brace source; it preserves the other existing operand rules and
relies on the shared owner validator for full brace authentication. Root's
fresh `shared-brace-postfix-focus-03` run passes 264 examples, including all
four frozen RED examples, the rejected `do/end` rebind and its accepted
unchanged-source control. Its 613 declared input entries (607 existing files,
including the external candidate spec, and six deleted-path tombstones) and
both JSON fixtures stayed unchanged; owned scratch was empty. Result SHA-256:
`e1bbbd5d45c2496bc2bd03183d9faf9baf9743c762d3bd80518e93e5503e4354`.
Pinned formatting checks all 18 changed existing Crystal paths, with unchanged
inputs and removed scratch; `shared-brace-postfix-format-03/result.json` hashes
to `930fe4a74215cb500c997ccf84ccfc959468ab039add7a72ce5c96b4cf4b107c`.
This is separate from the ordinary `do/end` binding limitation below.

The first unfiltered run observed 2,570 examples and two failures. One exposed
an integration regression: eagerly computing receiver-method ownership for
the shared brace validator moved signature validation before the existing
multiline-default owner guard. Restoring the original validation order and
using the existing selective visibility fallback preserves that diagnostic
boundary. The other failure expected the old opening-brace diagnostic for a
typed initializer; publication still refuses that initializer without a tree,
but shared preflight reports the complete offending wrapper. The test now
checks its exact source-owned range.

Root's final `shared-brace-postfix-focus-04` run passes 335 examples, including
the four frozen RED examples and both full-suite regressions. Its 613 declared
entries (607 existing files and six deletion tombstones) are stable; result
SHA-256 is `71a5f5d3ff2279efddb65e29569c16ad0b078649c1eb5cc272b89fed235721f5`.
The unfiltered `shared-brace-postfix-full-02` run passes **2,570 examples, zero
failures/errors/pending** in 137.352 seconds, with 612 stable declared entries
(606 existing files and six deletion tombstones). Its result SHA-256 is
`442a11beee8955cbc76a6cc31ccb4e3014b53bac1217b8ccfd23778df9edfd53`.
Both runs retain unchanged separately hashed JSON fixtures and empty owned
scratch. Pinned formatting passes all 19 changed existing Crystal files with
stable inputs and removed scratch; `shared-brace-postfix-format-04/result.json`
hashes to `6ac9f46156a166ac1f9b470f1cd212ac9c02fd8e65fa5c4a17a22506b70ecf7d`.
Root's adversary verdict is **ROBUST within this bounded migration**: direct
`Or` source rebinding, specialized-condition bypass, exact legacy callback
ownership and native output refusal have exercised controls. General public
`do/end` binding authenticity remains open below. These input manifests are
declared snapshots, not a complete process-read closure. Source/validator or
pin changes require fresh verification before reusing this certificate.

The shared postfix production now replaces the three method/proc/assignment
parser adapters. A single source-authenticated owner walk replaces their three
immutable owner validators and shares its brace mask with expression and Proc
validation. The specialized postfix-control path keeps first claim. Its new
public-tree forgery guard retains an authentic nominal method ancestor and
rejects a same-width Call-to-Var body substitution; the ordinary brace-Var
positive control remains admitted. ParenthesizedDirect callback refusals and
their exact legacy owner route remain enforced. Placement tests that formerly
expected rejection for now-admitted ordinary method/Proc compositions instead
check the complete wrapper, argument, operator, child roles and source spans.

### Fresh source capture after brace integration

Root built and executed capture02 after the validation-order repair. It
supersedes capture01 for the current source state and has identical per-unit
parse statuses and first-issue ranges. The capture reports **183 units / 183 parses: 37 Complete,
146 Unsupported**, with all 181 local and two pinned require edges resolved.
It is **Stable capture / Rejected closure / NotReady**. ProductCompiler,
NativeSliceCompiler and S1 were not invoked. The report is uncapped at 146
diagnostics; this is not full stdlib or process read-closure evidence.

Relative to the prior Cast capture's 188 units, six obsolete adapters/validators
were removed and one shared owner module was added. No common unit became
Complete or lost Complete status. Thus 151 to 146 Unsupported is a module-count
change, not five newly supported files. On unchanged source bytes the three
original witnesses now stop at later, concrete boundaries:

- `method_block_parameter_validator.cr:122`, `[5829,13299)`: the suffix starts
  at bare hexadecimal `0x9f` in `codepoint > 0x9f`;
- `property_member_parser.cr:77`, `[2856,2860)`: keyword expression `type` in
  `type = @expressions.parse_type("Property")`;
- `nominal_snapshot.cr:41`, `[1531,1532)`: indexed write in `slots[slot.id] = ...`.

Two unchanged-source first diagnostics move earlier to the complete refused
brace wrapper: `pinned_crystal_profile_types.cr` `[1069,1126)` and
`named_type_argument_ownership_validator.cr` `[599,667)`. They remain
Unsupported under the existing owner/condition limits; these span changes are
not progress claims. Changed-source offsets are not compared as parser gains.

The retained evidence is under
`/opt/mldata_ssd/adamas-v2/source-closure-grammar-20261019-01/shared-brace-postfix-capture-02/capture-01/`:
receipt `3496de0c9cc31bbfa78cea451bb19c20fa6d9cf93388d284967e7b66f2af1b1a`,
report `4a65ba37c09fc24920fa8448f9c1af94489406adff711a315b357c05cd177b6d`,
and root audit `5b36d76c08e0fd8fe2a0938d665b867351cc660ed8799517ebc47541a0bf1541`.
Root independently rehashed all 197 repository source inputs, all 183 reported
unit files, the pin/tools, five executed stages and ten raw streams, and the
built probe. After process-group, canonical-path, device, ownership and lsof
checks, 2,288 owned temporary files (43,583,189 bytes, including 1,142 `.bc`
and 1,142 `.o` files) were removed; all 14 retained files stayed unchanged.
Cleanup receipt SHA-256:
`013deecc80c29f0d03c3efbdfa700cee10b4d2340112ef3a3dc55183fd1e4cd3`.

### Current empty typed-array value composition

The earlier array-specific operator and postfix refusals are superseded within
the measured scope by [Common Empty Typed-Array Values](COMMON_ARRAY_VALUE_SDD.md).
The existing empty typed `ArrayLiteral` now follows the shared expression
grammar through measured operators and grouped postfix receivers; a direct
`ArrayLiteral` postfix receiver remains rejected, and the root `CallBlockBody`
route still stops at `do`. This bounded parser/source-ownership/native-refusal
increment does not add array semantics, runtime or lowering support, source
closure, whole-Crystal compatibility, or bootstrap.

## Common nonempty array elements

**Earlier checkpoint:** **VERIFIED within the measured parser and refusal
scope**, based on `4cc1e22`. At that source state, the pre-change direct capture had
14 first barriers involving array-primary syntax: seven suffix refusals at
`[` and seven `expected ]` diagnostics when the empty-typed-array parser sees
an element. This is a first-barrier inventory, not a prediction that 14 whole
files would become Complete. `ExpressionParser` dispatched a primary `[` only
to `EmptyTypedArrayParser`; postfix index reads have a separate existing path.

The historical notes below record the untyped-array implementation and its
first-barrier evidence. Their statements that a nonempty `of Type` suffix is
Unsupported are superseded by the current bounded extension at the end of this
section.

Root ran the frozen four-example candidate at
`/opt/mldata_ssd/adamas-v2/source-closure-grammar-20261019-01/shared-array-elements-next-01/nonempty_array_elements_red_spec.cr`.
Three examples fail on nonempty arrays and the empty-typed-array/IndexRead
control passes, with zero errors/pending, 613 stable declared entries, both
JSON fixtures unchanged and empty owned scratch. Result SHA-256:
`d517c812c2f7aa62ecf574ae83bc1c65d0861f0919dbd7b813d173086d9fc0b0`.
The candidate avoids assuming a final enum tag; it checks exact wrapper spans,
ordered element children, assignment and nested-call roles, and nested arrays
as a receiver. Its source hash is
`d3630acb0817e5f0ae8ccb20698fb3e054092b4420c88e60cc6227bcc5928f8e`.

The raw original-Crystal probe at `shared-array-elements-next-01` observes
20 ASTs and four syntax exceptions from 24 stable fixtures. The pin accepts
nonempty arrays at root, free-function, nominal, assignment, positional and
named-call positions, nested arrays and receiver continuation. It also accepts
trailing commas, multiline nesting and an explicit `of Int32` on a nonempty
array. Missing commas are rejected. The existing adjacent/spaced named and
ternary colon controls, Char and floor-division controls retain their measured
outcomes. Acceptance alone does not admit all these forms in this slice.
Receipt SHA-256:
`650e98a6717e2c4680a4f582884d2c2e93d0eeab1bd5300227bc23f5ce13351a`.
Root independently checked the 25 fixture/driver inputs, runner, compiler,
built probe, three process groups and six raw streams, then read the output;
audit `05603201f8ec2b53de1e5c47343d7f53c915399f634ad41b6bcc0dd4a08544c3`.
After drained-group, canonical-path, device, ownership and lsof checks, 1,270
owned build files (33,547,511 bytes) were removed, preserving 36 evidence files;
cleanup `a35956694ce4d7046029d2008296178bb989b8ddcb7c1f695795a7c79c692c71`.
This is raw syntax association evidence, not full normalized AST/span parity,
runtime semantics or process read-closure evidence.

Risk: **CAUTION**. The existing `ArrayLiteral` has exactly one TYPE child for
an empty typed literal. Nonempty expression children must have a distinct,
explicit representation; widening that old contract would confuse types and
values at publication and consumer boundaries. Common primary parsing must
reuse real bracket provenance and existing expression composition, preserving
IndexRead, typed-empty, named-colon, opaque-source and lexical guards. Do not
add owner-specific array adapters. Source validation must reject reordered or
duplicated elements, missing/false commas, and delimiters borrowed from a
comment or string. New syntax must remain refused before native output and
outside existing wire/lowering contracts until those consumers are extended.
Rollback is this slice's atomic parser/validation/tests diff.

The admitted representation is an appended `NonemptyArrayLiteral` kind with
one or more ordered ordinary-expression children. Existing enum ordinals and
the one-TYPE-child `ArrayLiteral` contract stay intact. Its shared primary
parser admits nested nonempty arrays, ordinary expression composition,
trailing commas and multiline list trivia; `[] of Type` and postfix IndexRead
retain their existing paths. Nonempty `of Type` and splatted elements remain
tree-free Unsupported. Add the new kind only to existing ordinary-expression
roles, without granting new declaration or statement owners.

Tuple and nonempty-array source validation share one incremental delimited-list
source index per revision. Authentic scanner events establish paired brackets
and braces, ordered element spans and comma/trivia gaps; nested delimiter
matching must reject crossed pairs. This removes per-array whole-source
rescans without making a measured performance claim. Primary bracket scanning
must also compose with statement-entry preflight, while preserving the existing
colon-spacing and opaque-source guards. Native and wire consumers still reject
the distinct new kind.

A root-run adversary found that inferring scanner TYPE corridors from empty
typed-literal prefixes is insufficient: a valid earlier union parameter or
alias makes the index stop at `|`, then array/tuple publication raises an
`ArgumentError`. The four-cell diagnostic separates a Complete union-parameter
control from three failing literal cases. Two persistent regression examples
also reproduce the failure (14 examples, zero failures, two errors); result
`0d926513b23495cf3de0c7675fb38e6d9c624b031563447e7b3329c7043c3e10`
is retained under `shared-array-prior-type-persistent-red-01` in the external
repro-test-runner directory.

The selected repair replaces inferred TYPE corridors with a private
`DelimitedListIndex` scanner decision. It exposes supported punctuation events
for delimiter indexing, including `|` and `=>`, without changing parser scan
contexts. The index proves only local lexical delimiter and comma provenance;
it does not validate whole-source prefix grammar or semantics of arbitrary
public-tree children. Child grammar, metadata and ownership retain their own
validators. Pipe/FatArrow tokens in element gaps must still be rejected because
they are not trivia or a comma. Opaque strings/regexp/percent/heredoc constructs,
macro bodies and crossed delimiters must still stop indexing. The strongest
new risk is accidental use of this lexical superset as a parser context; its
only production caller must remain this private index. Roll back the index and
scanner decision together if those guards fail.

DoD: persistent parser and public-tree tests select `NonemptyArrayLiteral` by
kind and assert exact source/child roles; lexical and forgery guards pass
alongside existing typed-array and IndexRead controls; a native-admitted
top-level route refuses the new literal without output. Pinned format and the
unfiltered suite must pass with stable source/fixture manifests. Refresh direct
source capture to measure actual first-barrier changes. Allocation, element
typing, native arrays, general Crystal compatibility and S1/bootstrap remain
open.

### Current measured implementation status

`shared-array-primary-focus-06` passed 225 examples with zero failures, errors
or pending examples in 11.753 seconds. The 618 declared inputs and two fixture
maps were stable; all 20 cross-family, union and block-pipe diagnostic rows
were Complete. Result SHA-256
`79420aa897ec33e61cca1e9618c4ff26628c674010f4f9475dd698a0ff0ae5c2`, stdout
SHA-256 `3e89be0f4913829ccec45108a742228481fbde88a62fcc0d6b447bf5aa91df2a`, and
root audit SHA-256
`e6774c24efd36ba1a87ba833309f98f1a888ba38c3f08291a9bbdfe2a9fc5ed3` bind the
focused run. Format-04 passed the exact 26-path Crystal formatter check with
unchanged source bytes (result SHA-256
`cafb737ac9837df31a0f9653a9e1633a0080ef44b833a574ed16fa6559cef455`; root
audit SHA-256
`4279fc3a9f73e8ea78fd22486b9a718085dfa2c1ea6bd583f1ca29d886037ba8`).

Full-02 passed 2,592 examples with zero failures, errors or pending in 144.945
seconds. Its 614 declared inputs matched before and after, both fixture maps
were stable, and owned scratch was empty. The executed DoD command was:

```sh
/opt/homebrew/Caskroom/miniconda/base/bin/python3.12 -I -B -S scripts/test.py --temp-root "/Volumes/Nata's Data/MLData/adamas-v2/repro-test-runner-20261019-01/shared-array-primary-full-02/scratch" -- --error-trace
```

It ran from the repository root with `ADAMAS_CRYSTAL` set to the pinned Crystal
1.21.1 binary at
`/Volumes/Nata's Data/MLData/adamas-v2/cache-20261016-8a16db57/oracle/crystal-73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/source/.build/crystal`
(commit `73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef`, SHA-256
`0fbbf5525be2735361d085caddab74bf4bf81d64f76eb99d9d137ff106dcb3b8`). The
root wrapper ran this command with before/after snapshots. Full-02 result
SHA-256 `a1f760a9c4b33cfd7f640b6e809865d2d495b36abf265d79f4cf1ddbf45f2448`,
stdout SHA-256
`425c233265252c7fe83fbccb0c662c1e1c20e40d9369aa6b59f94989771a156d`, stderr
SHA-256 `69a04d858bc260d98febc5930b27b2dcdf630c0224120ebbb34c8cc219cd4d95`, and
root audit SHA-256
`814a269c52e24cdc2dad3ccc3b81f93ebf458a4738c9393421509af01cbab7b1` bind the
gate.

At `/opt/mldata_ssd/adamas-v2/source-closure-grammar-20261019-01/shared-array-primary-capture-01/capture-01`,
the post-change direct capture is `Stable / Rejected / NotReady`: 186 units
(38 Complete, 148 Unsupported),
with 184 local and two pinned require edges resolved and 148 uncapped
diagnostics. Compared with the preceding brace-block capture (183 units, 37
Complete, 146 Unsupported), the only change is three newly observed modules:
the array parser is Complete, while the index and validator are Unsupported;
all 183 prior unit statuses are unchanged. This is a parser-module observation,
not an improvement to existing source closure. Receipt SHA-256
`f22839742b895ae57a75b16d8d798c15c474b5fdb31de50571e4ab6e3fe761b7`, report
SHA-256 `a9c4e9d5ddf5ce664aec5c8a0a505f9e0cd85d99cdcc5b028e59b488e33fd332`, and
root audit SHA-256
`93ed22d94c602af1522dba62f20222c19a57c879f959fad70476ceab9fe1e09a` bind the
capture. After process, canonical-path, device, ownership and open-file checks,
the five owned runtime directories were removed: 2,294 files / 43,723,497
logical bytes, including 1,145 `.bc` and 1,145 `.o` files. Cleanup receipt
SHA-256 `5e419b4dbbf909b238a3d00b42e594eff40006ffb21a9a6ffc6992b117269af6`.
These counts are logical file bytes, not measured physical space reclaimed.

The pinned raw syntax probe at
`/opt/mldata_ssd/adamas-v2/source-closure-grammar-20261019-01/shared-array-elements-next-01`
recorded 20 ASTs and four syntax exceptions from 24 fixtures. Its receipt SHA-256
is `650e98a6717e2c4680a4f582884d2c2e93d0eeab1bd5300227bc23f5ce13351a`.
The probe used the same pinned Crystal 1.21.1 source commit and binary hash
above; it classifies selected Pin syntax only and does not establish normalized
AST/span parity. These gates and captures are tied to the recorded repository,
fixture-map, runner and compiler bytes. Changes to those inputs decay the
evidence and require rerunning the relevant focused, format, full-suite or
capture operation.

The source-index repair uses private `DelimitedListIndex` lexical ownership,
not inferred TYPE-owner corridors. Earlier union annotations/aliases and a
brace-block parameter pipe both reproduced uncaught source-authentication
`ArgumentError`s before the fix; the persistent parser regressions now cover
those contexts for arrays and tuples. The original external RED helper selected
nodes by span alone, so a same-span wrapper could make its structural result
ambiguous. A corrected copy selects by both `NonemptyArrayLiteral` kind and
span; the original RED remains behavioral lineage, not the sole structural
evidence. The repository tests assert kind and source spans directly.

At this checkpoint, the slice admitted only the appended
`NonemptyArrayLiteral`; the current typed-suffix extension below supersedes
that shape description. Native output and frozen V4/V5 candidate-wire
projection remain refused for the appended untyped kind. No element
evaluation/typing, native array support, general Pin AST parity, full Crystal
compatibility, or S1/bootstrap was established by this earlier checkpoint.

### Typed nonempty array suffix extension

**Current bounded result:** the parser admits a nonempty typed literal in
existing expression positions as `ArrayLiteral` children ordered as one or
more ordinary expression elements followed by the recursive element type.
The existing empty form `[] of Type` remains an `ArrayLiteral` with exactly
one type child. The untyped nonempty form remains the appended
`NonemptyArrayLiteral`; no enum ordinal or old empty-node shape changed.

The parser reuses the common bracket-element parser, delimited-list source
index, and shared typed-suffix parser. The validator authenticates the
scanner-owned bracket pair, ordered element references and source ranges,
comma/trivia gaps, the final-only recursive type child, and the source-owned
`of`/type corridor. Closed interpolation is admitted as element source; bracket
bytes inside string text and an unclosed interpolation cannot supply the
literal's source evidence. Recursive generic types, a trailing comma, and
multiline element lists are covered. Splat elements, missing/doubled
separators, missing close/type, and direct postfix continuation remain
refused. The measured nominal-body refusals at the typed-suffix gate included typed-array
RHS expressions in an untyped Property initializer (`property values = [1, 2]
of Int32`), a class-variable initializer (`@@values = ...`), and a direct
class-body instance-variable assignment (`@values = ...`). The later shared
nominal plain-assignment RHS extension supersedes only that last case: local
and direct `@ivar = expression` assignments now parse the whole RHS through the
shared expression grammar, including typed arrays and nested calls, without a
nominal post-parse kind whitelist. A naked array expression statement remains
outside the ordinary nominal statement profile. Untyped Property and class-
variable initializer routes retain their separate guards.
The explicit typed Property form
`property values : Array(Int32) = [1, 2] of Int32` is admitted: pinned
Crystal's AST and this parser both represent it as a Property `TypeDeclaration`
whose value is an `ArrayLiteral` with ordered elements followed by the `Int32`
type child. This is a parser/tree-shape result only; it does not establish
Property initialization, accessor, typing, or runtime semantics, nor does it
measure other declaration initializer routes.

The measured suffix corridor allows horizontal trivia between `]` and `of`,
and requires horizontal separation between `of` and the type. A newline after
`of` is a known compatibility gap: the current parser refuses it. A newline
before `of` is a different construct: pinned Crystal parses `[1, 2]` followed
by a free `of Int32` call as separate expressions, and a defined `of` method
executes. The parser preserves that distinction rather than folding
newline-separated tokens into a typed suffix.

The focused roster, including the typed Property positive control, passed 64
examples with zero failures, errors, or pending tests. Its before/after safe
input maps are identical (2,628 paths; 34,613,944 bytes; SHA-256
`ebee48f5f763ea226b1627352c7c9c8caddbd74dc1acba5be6a5ef3adb6c4dae`). The
receipt is
[`focus-04`](</opt/mldata_ssd/adamas-v2/typed-array-grammar-impl-596793c-20261024-01/property-positive-control-01/focus-04/receipt.json>)
(SHA-256
`40a2b801dddc8a377d743f9ba6397decee107bfb898e17b0e96ce1a93686b4a5`). The
updated Crystal spec passed the pinned format check; its receipt is
[`format`](</opt/mldata_ssd/adamas-v2/typed-array-grammar-impl-596793c-20261024-01/property-positive-control-01/focus-04/format.receipt.json>)
(SHA-256
`15e5ace98a771d07627478eec0d5f09ba1bab46e8a75d2d8b9b8a6d9b3e5cf1c`). The
separate pinned AST probe is
[`pin-ast-03`](</opt/mldata_ssd/adamas-v2/typed-array-grammar-impl-596793c-20261024-01/property-positive-control-01/pin-ast-03.receipt.json>)
(SHA-256
`8223fd1dc09ce06a67d09dca055b36b00c7af56a4607e91eb884ac038e01cf75`);
its output is 306 bytes, SHA-256
`3be8a841d605f3e3c076d0b19c6085c880cd524e51d6c06062bc8e14890cf207`. Attempt-01
was red on two stale assertions and is retained as historical falsifier
evidence. The later corrected six-spec focus passed 56 examples with zero
failures, errors, or pending tests. Pinned format checks covered all 22
changed Crystal files. The unfiltered pinned suite then passed 4,006 examples
with zero failures, errors, or pending tests on 2,677 safe inputs. Before and
after maps were identical (SHA-256
`3d11f65beab4143f3b2fffc5cbff55e80a1834f0e17649288d8bb61dc3f9c40b`). The
focus, format, and full-suite receipts are
[`corrected focus`](</opt/mldata_ssd/adamas-v2/typed-array-native-compose-d4ee-20261024-01/focused-contract-update-01/focused-receipt.json>),
[`format`](</opt/mldata_ssd/adamas-v2/typed-array-native-compose-d4ee-20261024-01/focused-contract-update-01/format-receipt.json>), and
[`full suite`](</opt/mldata_ssd/adamas-v2/typed-array-native-compose-d4ee-20261024-01/full-suite-02/full-suite-receipt.json>).
This later regression gate covers the composed parser/spec state, not source
capture, runtime array support, or S1/bootstrap.

Generic tree serialization returns `Complete` for the typed `ArrayLiteral`,
which does not imply admission by the frozen empty-array projection profiles.
A test-only materialization of the actual fixture payload through the
unchanged V4 and V5 consumers preserves that fixture's node kinds, child
ordering, and spans (it is not a general lossless adapter); both consumers
refuse the three-child shape with `empty typed ArrayLiteral requires exactly
one ordered of Path child`. No V4/V5 schema, golden, HIR, native lowering,
element typing, allocation, or evaluation support was added. The focused
result establishes parser/tree-shape and refusal behavior only, not full
Crystal compatibility, source closure, or S1/bootstrap capability.

## Open public-tree binding limitation

An independent same-source forgery probe found a preexisting limitation in
public `SyntaxTree` validation for an ordinary receiver `do` block. Replacing
a block-parameter `Var` with a childless implicit `Call`, or an unbound
implicit `Call` with `Var`, is accepted after authentic revision/arena/span
rebasing. Both unchanged rebased controls are accepted as expected. Root
reviewed the probe and replayed its executable on the working tree; this is
a binding-authenticity failure, not evidence that parser-produced binding is
wrong in these examples.

The same two forgeries are accepted against an external archive of committed
`de5a666024dd6310d0ae6432d572c91dd64ae733`, before the common-expression
changes. Root verified all 207 archived Crystal source hashes and all 208
archive blobs against that commit, the probe's sole require-path change, the
archive-only build path, executable and raw streams. Baseline receipt:
`/opt/mldata_ssd/adamas-v2/block-separator-adversary-20261019-01/attempt-08/program-receipt.json`
(SHA-256 `5f13973886bc71f60e16fabeea5580082ff84b2db956f6e15f3f26e823c572be`).
The baseline source archive hash is
`f9bc8e24e40dc57acdf8160b8da3464fb0bcb77139241f2faa67fcca9c2db423`.

The current grammar slice does not close this separate limitation. Its
source-layout and parser-AST claims exclude general public-tree binding
authenticity. A future repair must first reject both forgeries while keeping
the unchanged rebased controls and actual parser-produced trees valid. Binding
replay, block-scope, node metadata or source validation changes require a fresh
probe; full-suite green alone does not discharge this obligation.

## Expanded parenthesized final-`&` shorthand

Status: **VERIFIED within the measured parser, immediate receiver-kind, source-ownership, and native/frozen-wire refusal scope**. The bounded change expands the existing parenthesized
shorthand-call forms to accept ordinary positional arguments before one final
`&.` shorthand block. It does not add a new call owner or change how existing
method bodies are activated. Keep the existing
`ReceiverParenthesizedShorthand[receiver, block]` form and its ordinal intact;
append `ParenthesizedDirectShorthand[0+ ordinary positional arguments, final
block]` and
`ReceiverParenthesizedShorthandWithArguments[receiver, 1+ ordinary positional
arguments, final block]`. The ampersand and dot must remain contiguous. Bind the
single implicit placeholder to the shorthand body spine, and keep the block as
the final child. Positional expressions use the already admitted expression
grammar, including nested call arguments. A newline or comment after a prefix
comma is admitted where measured by the pin. An ordinary call such as
`render(1)` inside the shorthand body is an existing positive control, not a
new body grammar grant.

The accepted implementation boundary is six existing production files:

- `syntax_node.cr` appends the two call forms without renumbering existing
  forms;
- `expression_parser.cr` reuses the common argument parser;
- `shorthand_block_parser.cr` generalizes only the parser-level direct and
  receiver-prefixed slots;
- `syntax_node_expression_validator.cr` checks exact source and child
  geometry;
- `shorthand_block_ownership_validator.cr` authenticates the new direct and
  receiver-prefixed edges against the existing MethodBody and receiver-spine
  rules;
- `tools/candidate/source_closure_candidate_tree/member_serializer.cr` checks
  the shared frozen V4/V5 CallForm domain before publication. The root-owned
  `receiver-shorthand-projection-status-01` probe observed `Complete` for a new
  direct call form absent from both wire domains. This is a producer boundary
  defect, not permission to widen either schema. Refuse out-of-domain forms
  through the existing typed Rejected/tree-free path.

Do not change ParseSession or parser owner activation. Do not widen defaults,
signatures, named arguments, splats, arguments after the block, a trailing
comma after the final shorthand block, separated `&` and `.`, nested
shorthand, or shorthand bodies/owners. Keep unsupported cases as parser
refusals or tree-free Unsupported according to their existing barrier. HIR,
native lowering, projection and frozen wire profiles remain closed; neither
new call form may silently disappear before a following supported scalar
expression.

Risk: **CAUTION**. The main failure mode is admitting an argument list while
losing the exact `&.` marker, placeholder binding, final-block position, or
source-authenticated owner edge. Falsifiers should cover missing/forged commas,
marker substitution, duplicate or reordered children, a non-final block,
wrong owner/default/signature context, and valid allocation reordering. Keep
the legacy no-prefix receiver form and ordinary nested-call body control
unchanged. Rollback is the atomic six-file production, regression-spec and SDD
diff; no existing call form is reinterpreted.

The root-corrected RED is at
`/opt/mldata_ssd/adamas-v2/repro-test-runner-20261019-01/receiver-shorthand-expanded-corrected-red-01`.
It ran 12 examples with six failures and zero errors in 8.75 seconds; 615
declared inputs and both fixture maps were stable, and owned scratch was empty.
The legacy single-call control, ordinary nested-body control and four guard
cases passed. Result SHA-256
`f88ab56a00cd82407a8eab3931f691c2a001654c351047ebd964e43920c22c58`, root
audit SHA-256
`51a5a5aa736785bdfbbde85d3fab4ad731871609ba58620efc37f4aa1dd06a57`; the
selected matrix SHA-256 is
`00e6fdf21f832bfb07910d3b47967c35136235e637cbcbe5bedf11696d2cc19a`. An
earlier 12-example RED placed the candidate in a free-function owner outside
this admitted slice. That result is an invalid probe for this feature and is
retained only as failed-probe lineage; it is not evidence of a parser defect
or of the corrected RED.

The pinned Crystal 1.21.1 probe used 16 fixtures and observed 12 ASTs and four
syntax exceptions. Its receipt SHA-256 is
`45ca9f52d113b6cb74dc7c7bb2b2d3ad74f9fb44948396aebb46bd2fecd6a09c`, with root
audit SHA-256
`a01de18f37851844363710630ac47dbaffe042f41be9b160e70a9e41e027b736`. Named
prefix and nested shorthand examples are Pin-valid but remain guard-only for
this entire slice; admitting either later requires a separate grammar and
owner contract. Pin fixtures do not bind the outer `values` parameter, so its
receiver is an unbound Call; the corrected candidate fixture binds
`values : Array(Int32)` as a Var. That outer receiver is distinct from the one
implicit placeholder on the shorthand block's body spine. This is
classification and shape-design evidence, not normalized AST parity or
runtime evidence. The probe roster and 1,707 input hashes were stable.

DoD: rerun the corrected focused spec against the same root-owned Pin and
scratch profile; the six target failures become green while legacy controls
remain green. Add persistent parser, layout, source-forgery, owner, native
no-output and frozen-wire refusal checks. Run the exact-path formatter and
unfiltered suite with stable declared inputs and fixture maps, then refresh the
direct source capture to report actual unit counts and first barriers. Root
review must be ROBUST only for the measured parser/publication and refusal
scope. Changes to the six production paths, source fixtures, runner or pin
invalidate the corresponding result and require refresh. No HIR/native
execution, new wire support, normalized Pin AST parity, full Crystal
compatibility, or S0–S3 bootstrap follows from this slice.

### Receiver-edge authenticity regression

The public immutable-tree boundary has a separate measured defect. A
source-coherent, reverse-allocated tree was built from an unchanged parsed
control, then its receiver child was wrapped in a same-span `MethodBody`. The
six accepted mutations covered the receiver-with-prefix shorthand call, the
legacy receiver-only shorthand call, and an ordinary parenthesized receiver
call, each with either the original bound `Var` child or a source-matching
implicit `Call(value)` child. The unchanged rehomed tree and all tail-child
controls passed. The external result is
`/opt/mldata_ssd/adamas-v2/repro-test-runner-20261019-01/receiver-shorthand-receiver-wrapper-red-01/result.json`
(SHA-256 `0c43e914f463b315fa939a7a33f80c814adee19e3781dfb8b487e4925a44478b`,
root audit SHA-256 `b2afc286dba3ebc9daed2ec2df47edfc407ed3dac5ff7d6b3ff8aa9f5ecce213`).
This establishes an immutable receiver-kind hole, not a parser acceptance or
Pin-compatibility claim.

The shared receiver-edge invariant must require an ordinary expression, or
one of the two existing source-point receiver sentinels whose independent
validators authenticate the exact dot and legal owner: `ImplicitBlockReceiver`
or `WhenImplicitReceiver`. Keep the `WhenImplicitReceiver` call-layout check
and its direct `WhenHeader` ownership. A `ShorthandBlock` owner's own receiver
must be an ordinary expression; the sentinels are legal in their existing
receiver positions elsewhere, including the implicit-block body spine. This
does not widen owner admission or parser syntax. Add same-span
`MethodBody`/`FunctionBody` receiver-wrapper forgeries for all four regular
receiver call forms (`Receiver`, `ReceiverParenthesized`, legacy
`ReceiverParenthesizedShorthand`, and
`ReceiverParenthesizedShorthandWithArguments`) using a fully rehomed arena.
Keep unchanged rehoming controls, the existing implicit-block receiver
positive, the direct `WhenHeader` positive, and the source/owner forgeries.

Risk remains **CAUTION**: accepting a statement wrapper as a call receiver can
hide an implicit `Call` from the owning method's name-binding replay. The
strongest discriminator is that same-span wrapper substitution while keeping
all original descendants, spans, revision identity, and topological refs
valid; a rejection caused only by malformed arena metadata is not sufficient.
Rollback is limited to the receiver-kind predicates and the shorthand-owner
receiver check, their shape-guard spec, and this SDD section. Do not alter the
four call forms or their wire meanings.

Updated DoD: the expanded-shorthand focused set rejects each of the eight
wrapper mutations across the four receiver forms while unchanged rebases and
the existing `WhenImplicitReceiver` and shorthand-body placeholder controls
remain valid. Run the focused set including
`spec/frontend/when_implicit_receiver_spec.cr` and
`spec/frontend/case_assignment_rhs_spec.cr`, then the unfiltered suite with
stable inputs. Re-review the actual rejection path to confirm it is the
receiver-kind/ownership invariant, not a broken tree. This remains distinct
from parser support, native lowering, serialization support, or general
binding validation.


### Final measured shorthand gate

The final source state preserves the legacy receiver-only form and appends the
new direct/prefixed forms. The immediate receiver-kind check rejects all eight
persistent MethodBody/FunctionBody wrapper mutations while keeping the existing
implicit-block and WhenHeader receiver controls valid. A missing receiver edge
still reaches the pre-existing bounded-form/arity diagnostic. Full-02 exposed
that diagnostic-order regression (2,615 examples, one failure, zero errors;
result SHA-256 `76e4ffc6fd27720186c04748f2dcb759b4fde021cfb5d57e59a966b5f8b0285c`, root audit
`c122523e8573a48f83173e6fa3e7df3c77c5a5bd5130889477eda1ad1314a076`); the minimal repair classifies a receiver only
when that child exists. The old regression expectation was retained.

The root-owned launcher was invoked as
`/opt/homebrew/Caskroom/miniconda/base/bin/python3.12 -I -B -S /opt/mldata_ssd/adamas-v2/repro-test-runner-20261019-01/root_shorthand_check.py receiver-shorthand-primary-full-03`.
It ran the unfiltered `scripts/test.py --temp-root <owned scratch> -- --error-trace`
command with pinned Crystal 1.21.1 commit
`73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef`, executable SHA-256
`0fbbf5525be2735361d085caddab74fb4bf81d64f76eb99d9d137ff106dcb3b8`.
The wrapper inherits non-overridden environment values; this is a pinned local
profile with isolated test scratch, not a hermetic operating-system image.

- Focus-07 passed 119 examples with zero failures, errors or pending, including
  the missing-receiver diagnostic regression, receiver wrapper attacks and
  existing WhenHeader controls. Result SHA-256
  `0ca8d6c26422727542f7c3596f03c62c9a6db6bfb03c6fb2382c01ff7db7a9ba`, root audit
  `089d55fbd32256f8e72b858534df132f12abb6faaad2bc867eb9d0212c69b569`. The preceding Focus-06 had also passed the
  corrected 12-example capability RED and six-example external MethodBody RED
  within its 177-example set; the final full gate covers the persistent native,
  wire, shape and ownership regressions.
- Full-03 passed 2,615 examples with zero failures, errors or pending in
  141.268 seconds. All 618 declared inputs, ten producer/tool inputs and both
  fixture maps were unchanged; owned scratch was empty. Result SHA-256
  `1c15c5838da3fafd7e7adb9b3a2b78b904da269b0be057a64820935c0e9205cd`, root audit
  `74c314b2895e383b41412878f24625eb950a5e4e64264a319ea041fbac8cf069`.
- Format-05 passed the exact eleven changed Crystal paths without mutation.
  Result SHA-256 `abb56880738a33b11170a4c03615d4321a662d778dd4c08d7fea076e7dcdf6c7`, root audit
  `b3d49f7d4d826ee0da3b71b03dc5618e8f3f3ec25f431fc11199e5e32d9505f9`.
- Direct source capture-03 was Stable / Rejected / NotReady at 186 units:
  38 Complete and 148 Unsupported, with 184 local and two pinned require edges
  resolved and all 148 diagnostics retained. The root rehashed 200 src/bin
  Crystal inputs, all 186 captured unit bytes, tool/probe inputs and raw stage
  streams. Relative to capture-02 there were no unit, parse-status or issue
  location changes. This is no existing-file source-closure gain. Receipt
  SHA-256 `b28b252e984251e6f573720237a00fac2d6f82908de85a9570df1b4bb5665901`, report
  `0ee46d85c327d79cf79bf1761057309c72b59ec5e108b73bdd736c63b12897c9`, root audit
  `e2fc577f2dc0c1895d6beab1ed012cc7299f94e8bbe62ee1ef7a786efe0c585e`.
- Capture cleanup removed only its five guarded runtime directories: 2,294
  files / 43,850,909 logical bytes, including 1,145 `.bc` and 1,145 `.o` files.
  All process groups had drained; retained evidence hashes stayed unchanged.
  Cleanup SHA-256 `09654f0c4d0dcb596139f76857bcecb5c4a8f1336f720ffe93c55239a21c197b`. A preceding baseline-hash typo
  failed preflight before any build and is retained as failed-probe lineage.

Root adversary verdict: **ROBUST within the measured parser/source-ownership,
immediate receiver-kind and native/frozen-profile refusal scope**. The native
checks reject the new call nodes without output, and frozen V4/V5 serialization
returns typed Rejected/tree-free results. General public-tree binding
validation remains open; this receiver-kind repair does not close every
possible statement wrapper or owner replay. No normalized Pin AST parity,
general Crystal compatibility, HIR/native execution or S0–S3 bootstrap follows.
The evidence decays when the recorded parser, validator, consumer, fixture,
launcher or pinned compiler inputs change; rerun the affected gate and source
capture before extending the claim.

## Common nonempty hash expressions

Status: **VERIFIED within the measured syntax, source-ownership,
immutable-tree adversary, and native/V4/V5 refusal scope.** The bounded parser
slice accepts measured
nonempty ordinary `{key => value, ...}` expressions through the same brace
entry as tuple literals. The existing `HashLiteral` ordinal and its exact two
TYPE children for `{} of Key => Value` remain unchanged. Appended
`NonemptyHashLiteral` has flat, ordered children
`[key1, value1, key2, value2, ...]`, even and at least two; its exact span owns
the braces. Each key and value uses the common ordinary-expression parser.
There are no owner-specific parser adapters or owner activation. Native and
frozen V4/V5 consumers refuse the new form with typed, tree-free outcomes.

### Factual anchor and falsifier

At commit `df14ebec7e7c23ef3fb05e9d1e2638c957a9074b`, nonempty braces enter
`TupleLiteralParser`; it parses the first ordinary expression and then guards
hash arrows and named-tuple colons. The unchanged 17-fixture packet is
`/opt/mldata_ssd/adamas-v2/source-closure-grammar-20261019-01/common-hash-primary-research-01`.
Candidate capture-03 found 16 Unsupported/tree-free results and one Complete
result for the existing typed-empty hash. Receipt SHA-256
`0a321fda59329140cade2942bd36c56ec01290f868bb3883f4f40e6acfda42d7`, root audit
`f4a9cdf0a1503c04180f2a72cc7655ce8b931eab85510c48fd880d74cfc51cbd`.

The pinned Crystal parser produced 12 ASTs and five SyntaxExceptions on those
same source bytes; fixtures 11, 12, 15, 16 and 17 were the syntax errors. Pin02
receipt SHA-256
`952f5e4d3dcc675d7c1c682af1c3004e43fe9f036dc5b52a89afbf6fe884e278`, root audit
`f2b6e0257baafd6b412322d1ea163eafbcd4fe7e0799cded52635eaf9ccc0eb7`.
The receipt has a stale embedded capture-id literal; the independent audit
binds all 17 fixtures, 1,686 Pin CR files, 21 symlink identities and tool/raw
inputs. This is syntax classification with that identity caveat, not normalized
candidate/Pin AST parity.

The external RED ran before implementation: 17 examples, ten capability
failures and seven passing guards/controls, with zero errors or pending. Each
of its ten intended positives returned Unsupported with the generic
source-suffix diagnostic. Its unchanged
spec SHA-256 is
`b045854de31d958442cb1c48cc5ca568683c85cbcac8aa5f319f27221b5986c7`, matrix
`042418b85d132a364ac68e8e871270b30d84f11e5526ac4f22a9cfe284f33a15`, result
`2ba627e45a937eb84e2a60f06011d4296701c3b7ac025472379f7ae72bc9fd98`, root audit
`ccb5fc2e83266c89507fb2ac6838c3227abbce6ffaf02437617fd5df17862581`. The first
ten fixtures require exact kind,
key/value order, nested map shape, text and source spans; fixture 14 retains
the typed-empty contract. All fixture bytes are checked before parsing.

### Accepted design and rejected boundary

The implementation uses one common nonempty brace dispatcher. It parses the
first ordinary expression, then dispatches on a real token: `=>` selects a
hash pair list; comma or `}` continues tuple parsing; colon keeps the
named-tuple guard. It reuses the existing expression callback, list/newline
machinery and nesting limits. The branch is not selected with raw substring
search, and TYPE parsing is not duplicated. Empty braces keep their existing
typed-empty preflight/parser. Pair-list parsing and immutable validation live
in small dedicated modules with separate contracts.

Pinned Crystal source inspection (`syntax/parser.cr:2577-2705` at the pinned
commit) adds a precise trivia boundary: a newline before the first `=>`
selects the tuple continuation and cannot publish a hash; newlines/comments
after every arrow and before later pairs' arrows are accepted. Mirror this
asymmetry in parsing and immutable arrow-gap validation, with explicit
positive and forged-tree controls. A separate four-case pinned-parser run
confirmed three untyped two-pair HashLiteral ASTs (after-first-arrow,
before-later-arrow and after-later-arrow newline cases), and a SyntaxException
for a newline before the first arrow. Its receipt SHA-256 is
`388a7bf1fc77507d30d15aafb6fa0e72ea44668a5af3fd56a433795dea8b27e8`,
root audit
`39c95397de097de2ed33dbb398a1f5197c8259b4dc0c811169da47a503f06fb3`.
The audit binds all 1,686 Pin CR files, 21 symlink identities, the four exact
fixtures, tools and raw outputs; owned runtime caches were removed. This is
syntax classification, not normalized AST or runtime-semantic parity.

The implementation adds an orthogonal private lexical permission for
FatArrow, enabled only while parsing a common brace list. Scanner context-copy
methods and cursor reprobes preserve it; the expression-wide brace-call flag,
IndexRead and public Lexer remain unchanged. The source index and immutable
validator authenticate actual brace pairs, arrows, commas and permitted trivia,
so the lexical permission exposes tokens without granting a tree by itself.

Reuse the revision-local `DelimitedListSourceIndex` event stream. It already
recognizes FatArrow; extend only exact arrow-gap validation. The immutable
hash validator independently requires empty metadata, matching revision/arena
refs, ordinary-expression child roles, even alternating key/value slots,
ordered nonempty contained spans, an authentic paired brace boundary, exactly
one real `=>` plus permitted trivia in each key/value gap, and exact comma and
trivia gaps between pairs. Nested/string/comment arrows or commas must never
satisfy an outer gap. Keep opaque/crossed-delimiter and macro protections. Bare
MethodBody/FunctionBody wrappers or implicit-receiver sentinels are not ordinary
hash key/value children. Existing owner and binding checks remain authoritative.

The nested-wrapper adversary reproduced a gap in the shared expression
validator: a source-rehomed `ExpressionsParen` accepted a `MethodBody` or
`FunctionBody` child, and the hash then accepted that parenthesized key. The
external four-case run had two failures (both nested wrappers accepted), zero
errors/pending, and passing unchanged-rehome and direct-wrapper rejection
controls. Two earlier helper compilation failures are inconclusive and are
not this falsifier. The corrected frozen spec SHA-256 is
`6577d89476ad90f120c260d3913feef80c414efad4cc9d90dc79dd45235a2ccd`.
Repair the common `ExpressionsParen` child-role check with the existing
ordinary-expression predicate, rather than adding hash-specific recursion.
The real parenthesis parser consumes exactly one ordinary expression, so
statement and body wrappers are outside its produced child domain. Preserve
the existing delimiter, payload, source, owner and binding checks. Add a
persistent forgery regression and nested-parenthesis acceptance controls;
the unchanged external falsifier must become green before closure.

Admit the measured constant/local maps, symbol/call keys and values, nested
maps, array and typed-empty-hash values, multiline/trailing-comma input,
lexical decoys and adjacent-colon named-argument values (fixtures 01–10).
Keep the spaced-colon argument, inferred-empty hash and named tuple tree-free;
keep named tuple Unsupported. Missing values, crossed delimiters and missing
pair commas must never publish a tree/root or leak an ArgumentError from public
parsing. Nonempty typed hashes, hash splats, new owner contexts and unrelated
macro/brace forms remain outside this slice.

The appended kind is parser-only: extracted map roots receive typed
UnsupportedSyntax from ScalarLowerer with no partial IR, and NativeSliceCompiler
produces no output in the refusal fixtures. Frozen V4/V5 serializers return
typed Rejected/tree-free results using their explicit accepted-kind domains.
No schema, HIR, native hash runtime, semantic inference or bootstrap support
was added.

### Risk, rollback and completion gate

Risk: **CAUTION**. The strongest failure is mistaking an inner/opaque separator
for an outer pair boundary, or accepting source-rehomed statement wrappers as
ordinary children. The guard is independent source-event gap validation plus
public-tree forgeries with unchanged rehome controls. Rollback is the exact
hash parser, appended enum, private scanner-context, validator/classifier and
regression diff; preserve typed-empty hash and tuple behavior.

The persistent Hash focus passed 390 examples with zero failures, errors or
pending; the exact 33-path formatter check passed; the unfiltered suite passed
2,633 examples with zero failures, errors or pending. Root audited stable
declared inputs and raw outputs. The focused result SHA-256 is
`e6e4159769d61cb0bf420bc8b4c90ab4f25ee4566c0f1398f7fd5020241dec05`, root
audit `4258938fd08df7ff84f63d074655a9cebe9e750ea1fe5d998e7aafa0cf29fa02`;
the full result is `5131f0efd2c41229ad1f8c17d44daa1cc673b96fb8d53b0e90a23cd0d2606aa4`,
root audit `e845acd9bda2684cb4a2f4a70ed527f71f179aa231f502b0466d676673c6c708`.
Format-03 receipt is
`b780a7ca6e1aaed04255687ae661c7dfd34d26f117ae2d84fba0804fd733a552`, root
audit `fa4a5ff59aca2e5c0745124bbe221fa8ad5d3ac99ba595814ee8fdf60d197268`.
The gate includes source/arena/revision/shape forgeries,
public-Lexer/private-context guards,
native no-output and frozen V4/V5 refusal checks, while existing tuple, array,
named-call and typed-empty cases remain green. The separate 17-case external
RED is pre-implementation evidence; the persistent focused gate is the current
regression gate. The direct source capture is Stable / Rejected / NotReady at
189 units (40 Complete / 149 Unsupported); all 186 previous unit statuses are
unchanged and three parser modules were added, so this is not an existing-source
closure gain. Its receipt is
`057f21ce789d28da1671475ecd2fce12bc63b36822934a9612549557ccca8eb0`, report
`5e5fff22dd8a5920cd33286ae0827c1df934650855ad073515958b55d80b96d5`, root audit
`38705e72b4a44162204c730afafd54d8352fc2c84fddecbbb1d292c820c3ae39`. Root review
was **ROBUST within the measured syntax, source-ownership, immutable-tree
adversary, and native/V4/V5 refusal scope**. The implementation worker's
same-lineage review is correlated, not independent evidence. Refresh the
capture after relevant parser, source, fixture, runner or toolchain changes,
and report status changes separately. No general binding closure, full Crystal
compatibility, normalized AST parity, native hash execution or S0–S3 bootstrap
follows from this parser slice.

## Context-independent receiver shorthand and named-call grammar

Status: **VERIFIED within the measured parser, source-ownership, immutable-tree,
native-refusal and frozen-wire refusal scope.** A parenthesized direct or
receiver call accepts an adjacent final `&.` block after a source-ordered
positional or named prefix; nested calls use the same local grammar. Existing
CallForms and tree shapes are unchanged: shorthand calls are `Call` nodes and
explicit `do/end` attachment remains `CallWithBlock` plus a separate `Block`.
No owner grant, enum ordinal, wire kind, native lowering, or binding semantics
were added.

Publication authenticates each marker, receiver, ordered prefix, named
argument, placeholder offset and parent edge against its nearest source-matched
call. Nested shorthand blocks own distinct placeholders. Arena/revision/topology,
ordinary-expression child roles, declaration layout and independent Proc/body
binding checks remain active. `NamedArgument` is not a general expression kind.
The source pass classifies type-argument occurrences before checking method-call
named-argument ordering, preserving the distinct `NamedTuple` form. It also
keeps raw CR inside comments until LF/NUL, matching the lexer, treats
`receiver.def` and `:def` as expressions rather than declarations, and handles
bare `return if/unless` modifiers. Malformed adjacency/finality, comma errors,
omitted wrappers, rehomed arguments, shared placeholders and receiver-wrapper
forgeries remain negative. The measured Pin matrix produced nine ASTs and three
SyntaxExceptions; an additional eight-case capture covered free-function
default/body, Proc, `do/end`, Hash value and nested call cases. This is selected
syntax classification, not normalized AST parity. The observed
`super(&.upcase)` remains outside candidate support.

The corrected focused gate passed 25 examples; the exact 33-path format check
passed. The unfiltered suite passed 2,664 examples with zero failures, errors,
or pending (141.483 seconds). Root's source/raw audit was **ROBUST within these
tested boundaries**; same-lineage review agreement is correlated evidence.

Evidence index (external scratch; refresh if parser, validator, source, fixtures,
launcher or pinned compiler bytes change):

- Pin matrix [`probe_matrix.json`](/opt/mldata_ssd/adamas-v2/source-closure-grammar-20261019-01/receiver-shorthand-unified-context-01/probe_matrix.json), SHA-256 `f23102969096ff49322510d4dcd41a46b60e189df19109277eb748b0467ccf35`; root audit [`root-audit.json`](/opt/mldata_ssd/adamas-v2/source-closure-grammar-20261019-01/receiver-shorthand-unified-context-01/root-audit.json), SHA-256 `a3d4fab8d23030dd2bb5cd4c49d6f6152f9db29dc2bc1f2c04bc25122c639567`.
- Original external RED spec [`receiver_shorthand_unified_context_red_spec.cr`](/opt/mldata_ssd/adamas-v2/source-closure-grammar-20261019-01/receiver-shorthand-unified-context-red-01/receiver_shorthand_unified_context_red_spec.cr), SHA-256 `2a2e985f1a4d792fde8b148afd1565a3724785824ac667ee570483699cccffef`, remains historical. Its invalid `CallWithBlock.call_form` assertion was corrected in the lineage copy [`receiver_shorthand_unified_context_red_spec.cr`](/opt/mldata_ssd/adamas-v2/source-closure-grammar-20261019-01/receiver-shorthand-unified-context-red-corrected-01/receiver_shorthand_unified_context_red_spec.cr), SHA-256 `875d5a8426c5a9832292c139898fc64b80c581bf3300514b125b7fef18e77836`; correction manifest SHA-256 `3b3571e3acb92f74bf841b619630b6fa0ed5f80c5d433e8949949549e1e88bdc`, fixture manifest SHA-256 `768944f000cc1d14395c02e9491ab8982a37fe594d4409e30796c1336eecaa25`.
- Corrected focus [`result.json`](/opt/mldata_ssd/adamas-v2/repro-test-runner-20261019-01/receiver-shorthand-unified-focus-10/result.json), SHA-256 `88d10088fc65e95b799c53b82bf731b95ae11f54012c39892bca4186f5477385`, root audit SHA-256 `f5d96d92c7d68695a4708e7b119eeeee41b9428b103b17a5adeeeaa54f106eb4`; full suite [`result.json`](/opt/mldata_ssd/adamas-v2/repro-test-runner-20261019-01/receiver-shorthand-unified-full-02/result.json), SHA-256 `f88890b483d56ce91b880582f6881db321e839734e7a87dfb4b4547e211f8d11`, root audit SHA-256 `72c5becad835fba6e87366207c1f83daa2d6f64433a6d325f79f88a51788cb22`; 33-path format receipt [`format-receipt.json`](/opt/mldata_ssd/adamas-v2/repro-test-runner-20261019-01/receiver-shorthand-unified-format-06/format-receipt.json), SHA-256 `e11fdb690a773b2ca3a6f292f574e08104db9795de0bb5e8fa0a5bc8f7fd8cf8`.
- Initial focus RED is retained as a failure: [`result.json`](/opt/mldata_ssd/adamas-v2/repro-test-runner-20261019-01/receiver-shorthand-unified-initial-focus-01/result.json), SHA-256 `8d0eaa897eed3e40c6bf1bc03445264fa9f44551ef00b524fbc2980d6a11af65`, and raw [`stdout.log`](/opt/mldata_ssd/adamas-v2/repro-test-runner-20261019-01/receiver-shorthand-unified-initial-focus-01/stdout.log), SHA-256 `393f2f71a26eb006168073ec14177d0db37c850671027f2301f745c09ba49267` (103 examples, 14 failures).

The refreshed direct CompileSession capture was Stable / Rejected / NotReady:
188 units (187 repository and one Pin), 46 Complete / 142 Unsupported, with all
202 `src/bin` files inventoried. Compared with the 189-unit common-Hash baseline
(40 / 149), six surviving source files advanced to Complete, one obsolete
Unsupported validator was removed, and no surviving unit regressed. Thirty-four
issue moves are not additional capability gains. Capture root audit
[`root_capture_03_audit.json`](/opt/mldata_ssd/adamas-v2/source-closure-grammar-20261019-01/shared-unified-shorthand-source-capture-03/root_capture_03_audit.json)
is SHA-256 `c0442352c137c155858455fe79569fe9e0524648f6112216d3852bd391c3a865`.
Capture [`receipt.json`](/opt/mldata_ssd/adamas-v2/source-closure-grammar-20261019-01/shared-unified-shorthand-source-capture-03/capture-03/receipt.json)
is `5e9b009d828c10595231b12d10fafb1a2eee60e561f44dfb23650f0446ba69d1`,
[`probe-report.json`](/opt/mldata_ssd/adamas-v2/source-closure-grammar-20261019-01/shared-unified-shorthand-source-capture-03/capture-03/probe-report.json)
is `b73e7dd1c1adb2d70af2024869e83429041e66f30866c57ba10d89b733aa55bd`, and
[`cleanup.json`](/opt/mldata_ssd/adamas-v2/source-closure-grammar-20261019-01/shared-unified-shorthand-source-capture-03/capture-03/cleanup.json)
is `73b4bf9e8ee913a90e13d17ede93b47e8630c47d86747eaffa8b0449cd9a0f42`.
Cleanup removed 43,493,409 logical bytes, including 1,142 `.bc` and 1,142
`.o` files. Neither ProductCompiler/native nor S1 was invoked.

Historical REDs remain recorded as failures: the initial focus was 103 examples
with 14 failures; the first full run was 2,658 with ten failures and four
errors; regression-red-03 was 22 with one failure and one error; focus-09 was
558 with one failure. The original 16-example external RED remains unchanged
and did not become green: its explicit `CallWithBlock.call_form` assertion was
invalid. The corrected lineage copy and fixture bytes were bound in the final
focus; earlier failures are superseded, not passes.

Root's adversary check covered nearest-call rehoming, nested/shared placeholder
attacks, omitted wrappers, private/self declaration pruning, and source-bound
receiver/argument edges. The general public-tree binding limitation remains
open. `::Configure` Proc context remains Unsupported while the relative
`Configure.run` Proc case is Complete. Native lowering, semantic argument
binding, general Crystal compatibility, normalized Pin AST parity and S0–S3
bootstrap remain open. Evidence decays when parser/validator, source, fixtures,
launcher or pinned compiler bytes change. At that earlier point, the next
frontier was common assignment grammar, including indexed targets; 14
indexed-write first diagnostics were prioritization evidence only. The current
scalar-entry work is described below.

## Shared scalar-assignment entry

Status: **VERIFIED within characterized assignment-entry preservation and
selected AST-comparison scope.** The shared scalar `=` production is in
`PlainAssignmentParser`. Migrated `ParserRun` statement, `if`, `while`, and
`case` paths enter through `ExpressionParser.parse_inner`; the thin
`ExpressionParser.parse_plain_assignment` facade remains for nominal-member
local and CVar initializer consumers and delegates to the same production.
Target ownership and caller-specific RHS policy remain with those consumers.

In the current implementation, the root-local RHS adapter is selected for
that parse invocation and is not passed into recursive parsing. The legacy
method IVar callback is independently selected per invocation where its
existing caller permits it. Grouped and MultiAssign RHS do not inherit the
root-local adapter. These callback choices, the Begin/rescue typed-local and
owner/slot guards, and the CVar/index refusals describe this implementation;
they are not Crystal language restrictions or permanent grammar policy.
Broader value contexts belong in separately tested changes.

The current characterization admits direct Proc and method CallBlock Begin
assignments while nested/grouped and other method statement forms remain
Unsupported. Plain `case item = value if enabled` has an Assign subject whose
RHS is an If; grouped `case (item = value) if enabled` has an If subject
containing the grouped Assign. This refactor preserves those measured outcomes
and shape distinctions; they are not permanent grammar limits.

Format-04 checked four exact Crystal paths without changes. The focused
public-Parser characterization passed 10 examples and the unfiltered
`scripts/test.py` suite passed 3,162 examples, both with zero failures, errors,
or pending examples. The [full result](</Volumes/Nata's Data/MLData/adamas-v2/common-assignment-entry-20261022-01/runs/20261022T163207Z-3772448c/result.json>)
and [root audit](</Volumes/Nata's Data/MLData/adamas-v2/common-assignment-entry-20261022-01/runs/20261022T163207Z-3772448c/root-audit.json>)
record that run. The bounded [WholeAST runner](../scripts/run_whole_ast_differential.py)
returned controlled exit 1: 161 normalized matches, 24 distinct both-refused
rows, 16 incomparable rows, one `unsupported_gap`, and no AST mismatch. All
202 complete Pin/candidate records (including diagnostics) and comparator
outcomes match the preceding corpus, and its 74 self-tests passed; see
the [receipt](</opt/mldata_ssd/adamas-v2/whole-ast-diff-hxesj0q4/receipt.json>)
and [root audit](</opt/mldata_ssd/adamas-v2/whole-ast-diff-hxesj0q4/root-audit.json>).
Root adversary review was ROBUST within this preservation scope. The strongest
falsifier is an adapter leaking into a nested/foreign host, changing a
wrapper's AST, or moving local initialization after RHS parsing. Roll back
the three-source parser integration as a unit; retain the characterization as
a preservation requirement. Refresh this evidence when parser/validator, source,
spec/fixtures, runner/normalizer/manifest, or pinned compiler inputs change.
This does not claim new source coverage, complete Pin AST parity, native
execution, or S1/bootstrap progress. The earlier 197-unit source capture
(64 Complete / 133 Unsupported) predates these inputs and is historical.

Re-run the DoD with the pinned Python 3.12 launcher, replacing these path
placeholders with fresh owned locations:

```sh
env -u SPEC_SPLIT /opt/homebrew/Caskroom/miniconda/base/bin/python3.12 -I -B -S scripts/test.py --crystal PINNED_CRYSTAL --temp-root PATH_TO_OWNED_SCRATCH -- --error-trace
/opt/homebrew/Caskroom/miniconda/base/bin/python3.12 -I -B -S scripts/run_whole_ast_differential.py --crystal PINNED_CRYSTAL --temp-root PATH_TO_OWNED_SSD_DIR
```

The suite must report 3,162 examples with zero failures/errors/pending; the
WholeAST run must preserve the 202 row outcomes and report no AST mismatch.
Both receipts must show unchanged declared inputs and completed owned-runtime
cleanup.

### Discard assignment target

Status: **VERIFIED within the measured shared-parser, source-shape, binding,
and selected native-regression scope.** A payload-free `DiscardTarget` admits
the exact standalone `_` code token in scalar and flat multi-target `=` slots.
The RHS is parsed and retained as the assignment value, while discard creates
no local binding. Source validation requires the target slot and authenticates
the exact underscore token and span; forged or misplaced leaves, including an
underscore inside `@_`, are rejected.

Bare `_` reads, RHS reads, and compound discard assignments remain tree-free
semantic refusals. Crystal may parse these forms before rejecting their
semantics, so this frontend behavior is not parser-phase parity. The focused
discard/assignment/binding/native gate passed 95 examples; the unfiltered
pinned suite passed 4,145 with zero failures, errors, or pending examples on
the tested source overlay based on `b19fb43` ([focused output](</opt/mldata_ssd/adamas-v2/discard-assignment-20261025-01/token-auth-focus-01/stdout.log>),
[full output](</opt/mldata_ssd/adamas-v2/discard-assignment-20261025-01/token-auth-full-suite-02/stdout.log>)).
This does not establish general assignment evaluation, type inference, full
Crystal compatibility, or S0–S3 bootstrap. Roll back the leaf, parser branches,
validators, and expectations together.
The bounded native scalar contract and its limits are documented in
[Scalar Functions](SCALAR_FUNCTIONS_SDD.md).

### Receiver property assignment

Status: **VERIFIED within the measured parser, source-ownership, focused,
unfiltered-regression, and parse-only census scope.** A plain receiver property
assignment is captured as `CallForm::PropertyWrite`, with the selector stem in
`name_span` and ordered children `[receiver, rhs]`. The parser keeps a possible
final member pending until plain `=` is established, then reuses the shared
receiver and RHS grammar.
This preserves right association (`a + f.x = b + c` parses as
`a + (f.x = (b + c))`) and assigns a RHS `do` or brace block to the RHS call.
Ternary conditions and arms reuse the existing common expression category;
this did not add a new ownership category.

The focused coverage admits chained, indexed, call-result, and grouped
receivers; nested/chained writes; RHS blocks; and the measured operator and
postfix-control placements. Spaced `?`/`!` suffix setters are admitted;
adjacent `!=` remains inequality, and adjacent `?=` refuses. Keyword/Unicode
selectors and runtime setter semantics are not claimed. NativeSlice explicitly
refuses this setter form. A final empty getter call (`obj.x() = rhs`), grouped
whole target (`(obj.x) = rhs`), and newline before `=` remain rejected.
Compound and multi-assignment retain their existing paths; only plain `=` is
added here.

The pinned Crystal 1.21.1 unfiltered suite passed 4,178 examples with no
failures, errors, or pending examples. The normally completed parse-only census
preserved all earlier `Complete` units, but remains `Stable / Rejected / NotReady`
with 75 `Unsupported` units; it is not source-closure or `S1` evidence. See the
[current bootstrap capture](BOOTSTRAP_SDD.md#current-parser-capture-2026-10-25)
for the first remaining diagnostic and raw gate links. The Pin runtime setter
control returned 77 after storing RHS 9; this is language evidence only and
does not establish Adamas runtime setter evaluation.

Rollback the parser, validators, and tests together if focused ownership or
unfiltered regression checks fail.

## Receiver command positional arguments

Status: **VERIFIED within the measured parser, source-ownership, binding,
regression, native-refusal, and selected v12 projection scope.** The source-
extent adversary was ROBUST for two transfer-valued `do` forms: Pin assigns
`receiver.foo 1 + break(2) do ... end` and `consume 1 + break(2) do ... end`
to the outer receiver/implicit call, and public/integrity tests verify the
consumed-end boundary. The WholeAST projection still leaves these rows
incomparable because their nested binary `+` / Operator call is outside v12;
this is a projection limit, not an observed attachment mismatch. This is not
full Pin/candidate parity, source closure, native/HIR support, or S1/bootstrap
evidence.

The target is an unparenthesized receiver call such as
`cv.value.wait pointerof(@mu)`. The candidate baseline is
a62c96fd30224da93b0a4d7ad685671101652721; its parser leaves receiver command
arguments unconsumed. Pin is Crystal 1.21.1, source revision
73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef, compiler SHA-256
0fbbf5525be2735361d085caddab74fb4bf81d64f76eb99d9d137ff106dcb3b8, and parser
SHA-256 547b3bf3e290716bd69938572bf02ad1534b4e2bd28701570fd0e547f5bde0b8. Pin's
20-case receiver-command observer produced 19 ASTs and one invalid trailing
comma. Its [receipt](/opt/mldata_ssd/adamas-v2/receiver-command-pin-ast-20261023-01/receipt.json)
SHA-256 is e30f586385a178372c4e8a241d07a14878c1e069244e2ec5820923d087f11cb4,
[manifest](/opt/mldata_ssd/adamas-v2/receiver-command-pin-ast-20261023-01/manifest.json)
SHA-256 is 9b6c0c1df36f76b5dc44a0ff51faefb2682aefb3d30dfa8747814cc41228bb0d,
and raw observer log SHA-256 is
363720b854a65b23cd28f3e18782583da53480538e94cb82a5281c5469a66d1c.
The separate four-case block observer produced four ASTs; its [receipt](/opt/mldata_ssd/adamas-v2/receiver-command-pin-blocks-20261023-01/receipt.json)
SHA-256 is b145ad330acc056149b3913e0f38c5cb7e6dfc36ced025118e191ef3b63350d1,
[manifest](/opt/mldata_ssd/adamas-v2/receiver-command-pin-blocks-20261023-01/manifest.json)
SHA-256 is ef8fabd514fadde721b408e13201311293e998badb311980c95a83158b7517c7,
and raw log SHA-256 is
51114664f8b2e8a5ff5ff69aef7a5f657c223efaace3436c7d6d047225e8a436.

Measured Pin shapes: receiver child 0 precedes positional arguments; nested
`consume wait arg` and `consume receiver.wait arg` preserve their respective
bare/receiver call nesting. `receiver.wait -1` gives wait a signed-number
argument, while `receiver.wait - 1` is subtraction over a zero-argument receiver
call. Postfix if/unless keep that call in the control body. Brace/do association
is deliberately distinct: a brace after an unparenthesized receiver command
belongs to its final argument Call, while its direct do/end belongs to the
receiver call; nested bare `consume receiver.wait arg` do/end assigns the do/end
block to outer consume. Parenthesized direct receiver calls own their direct
brace/do blocks, and nested `consume(receiver.wait(arg))` leaves either block on
outer consume. Keep these measured owners; do not grant blanket block
ownership.

The implementation uses the source-only
`CallForm::ReceiverCommandArguments` with children `[receiver, arg0, ...]`. Bare
and receiver command heads share `parse_command_argument_list` and one
source-tail check for spacing, commas, consumed expression ends, and deferred
do ownership. Receiver member and full-span authenticity remain checked at the
existing source-validation boundary. A pure `SyntaxNode` role helper classifies
child 0 as receiver and later children as arguments; source-shape validation
and semantic capability checks remain form-specific. No validator, owner fact,
context grant, source index, or second argument grammar was added.

Receiver command-head detection must not reuse the binding-sensitive bare
`command_arguments_ahead?`: it rejects a bound name token, but a local whose
spelling matches the receiver method does not turn receiver.wait arg into a
local read. Parse argument identifiers through the ordinary binding path.
Conversely, `ParserTypes#unparenthesized_command_call?` must continue to return
false for a completed ReceiverCommandArguments call; it is not an empty head
that can absorb another signed or splat token. Preserve existing parenthesized
argument rules, command named-argument refusal, newline-after-comma refusal,
and invalid missing/trailing command arguments. Keep native projection
whole-node Unsupported.

Production changes are confined to the existing parser, `SyntaxNode` roles,
expression/source validators, and the measured Proc-body ownership route.
Existing semantic fences remain fail-closed. The focused transfer-tail gate
passed 23 examples; Full-03 passed 3,425 examples with zero failures, errors,
or pending, over 829 unchanged declared inputs. Format-04 passed for the exact
13 production/spec paths. The [transfer-tail result](</opt/mldata_ssd/adamas-v2/common-call-block-gates-20261023-01/receiver-transfer-tail-green-01/result.json>)
has SHA-256 `922d72ea02a49e7dfd90e6a5575d0cbbb21bbf51a8e7d55c279b276c885f5da3`,
the [Full-03 result](</opt/mldata_ssd/adamas-v2/common-call-block-gates-20261023-01/receiver-command-full-03/result.json>)
has SHA-256 `dc941e923db21a4fcd18c35b07a4a71847120b6ebd544f468bf75672b5452c3f`,
and the [Format-04 record](</opt/mldata_ssd/adamas-v2/receiver-command-root-close-20261023-01/format-check-04.json>)
has SHA-256 `81190da5dc06bd8a3234fda41ecb3ab85e5777bd9b8d9e995c95d747398f1c52`.

Preliminary failures remain in the evidence lineage. Focused-01 exposed the
missing direct-do attachment route, which was corrected before Focused-02;
Focused-02's remaining failure was a Proc donor fixture and was corrected in
the spec. Full-01 then exposed two obsolete refusal expectations; they were
replaced with positive cases. These are not counted as passes or hidden by the
final results.

The refreshed parse-only source capture is Stable / closure Rejected / NotReady
at 205 units (87 Complete / 118 Unsupported / 0 Rejected). It preserves all
205 prior URIs and all 87 prior Complete units; all 118 diagnostics are
retained without truncation. The [receipt](</opt/mldata_ssd/adamas-v2/receiver-command-extent-source-capture-20261023-01/capture-01/receipt.json>)
has SHA-256 `0a05bc68a790042f8b467f23f20e20f0ad2fc8cf9ea207731ea48d5f94c9d2a6`,
and the [report](</opt/mldata_ssd/adamas-v2/receiver-command-extent-source-capture-20261023-01/capture-01/probe-report.json>)
has SHA-256 `3346dc24b959b0150bcbcb71577e7eb50cec177435abc4e62a663719840340ea`.
The first pinned diagnostic is `sync/mutex.cr` line 89, byte span `[2337,2346)`,
exactly the nine-byte token `pointerof`; the diagnostic text is “same-line
method body syntax is outside the SourceSpan slice”. Source inspection shows
the remaining gap is PointerOf command-argument composition: receiver-command
lookahead excludes `Keyword`, and the shared argument grammar has no PointerOf
atom. The generic diagnostic does not establish a general same-line method-body
limitation. The root source-capture audit is
[root-source-capture-audit-01](</opt/mldata_ssd/adamas-v2/receiver-command-root-close-20261023-01/root-final-source-capture-audit.json>)
(SHA-256 391be55410510eb9367c7e6f1232e4bca685fae00dbcf2a21b927bc516d01e5f).
This capture is parse-only; it invokes neither native compilation nor the
product compiler and establishes no runtime, source-closure, or S1/bootstrap
capability.

WholeAST-v12 completed as an eight-stage comparison of 366 rows. It returned
controlled exit 1 with 283 match, 45 both_refused_distinctly, 36 incomparable,
two unsupported_gap, and zero ast_shape_mismatch; 108 Python tests ran. The
root audit preserved all 364 earlier result rows and replayed the comparator
byte-identically. The two added transfer-tail rows remain incomparable because
the normalized projection does not represent their nested binary `+` /
Operator calls. Raw Pin AST plus frontend source/tree tests independently
establish the measured outer block owner. The [receipt](</opt/mldata_ssd/adamas-v2/receiver-command-wholeast-366-20261023-01/whole-ast-diff-785b4mwc/receipt.json>)
has SHA-256 `c4e1e9b880f65312233e86de5cf004745cb4f7e94a11db3854af1171951cf9fd`,
and the [root audit](</opt/mldata_ssd/adamas-v2/receiver-command-root-close-20261023-01/root-final-wholeast366-audit.json>)
has SHA-256 `d9ddd502924d30a5d0a50eeb3d09c6cd28cb5b0da3634e67485dfc8473db2596`.
It verified 217 source files and 384 tool inputs/log hashes. This classified
result is not a full parity claim and remains separate from HIR/native support.

To reproduce the focused frontend, integrity, and native-refusal gate, replace
`NEW_UNIQUE_LABEL` with an unused SSD label. The unfiltered suite uses the same
rule. Both commands unset SPEC_SPLIT and use the existing pinned launcher:

    env -u SPEC_SPLIT /opt/homebrew/Caskroom/miniconda/base/bin/python3.12 -I -B /opt/mldata_ssd/adamas-v2/common-call-block-gates-20261023-01/run_check.py receiver-command-focused-NEW_UNIQUE_LABEL 180 spec/frontend/common_receiver_command_arguments_spec.cr spec/frontend/receiver_command_arguments_integrity_spec.cr spec/frontend/common_call_block_grammar_spec.cr spec/frontend/common_call_block_ownership_spec.cr spec/frontend/common_call_block_expression_spec.cr spec/frontend/assignment_rhs_call_block_grammar_spec.cr spec/frontend/receiver_parenthesized_call_block_spec.cr spec/frontend/proc_body_call_block_spec.cr spec/frontend/ordinary_expression_ambiguity_spec.cr spec/frontend/ordinary_expression_parity_spec.cr spec/native/receiver_command_arguments_guard_spec.cr spec/native/receiver_method_named_call_guard_spec.cr
    env -u SPEC_SPLIT /opt/homebrew/Caskroom/miniconda/base/bin/python3.12 -I -B /opt/mldata_ssd/adamas-v2/common-call-block-gates-20261023-01/run_check.py receiver-command-full-NEW_UNIQUE_LABEL 300

Keep the raw receipts and root audits. Roll back only the receiver-command
implementation to a62c96fd30224da93b0a4d7ad685671101652721; retain the earlier
postfix MultiAssign change.

Risk: **CAUTION**. The strongest falsifier is receiver/argument loss or
reordering, child 0 being treated as arg0, or changed signed-number or
brace/do grouping. Reject source-span or child-role forgeries at the existing
validation boundary, preserve the native whole-node refusal, and roll back the
receiver-command parser/normalizer slice to the stated base if the focused,
full, or differential gate fails.

## Ordinary `self` as an expression value

**Status: VERIFIED within the measured parser, source-authentication,
fail-closed native-refusal, and regression scope.** In expression position,
the keyword `self` is represented by the existing `SyntaxNodeKind::Var` with
name `"self"` and a byte span covering exactly that token. This remains
distinct from `MethodSelfReceiver` in a method header and `SelfType` in type
syntax; no syntax-node kind, wire format, or schema was added.

The 15-row Crystal 1.21.1 comparison observed 10 candidate `Complete`, 2
`Rejected`, and 3 `Unsupported` results against 12 Pin accepts and 3 Pin syntax
exceptions, with no probe or contract errors. The tree-free assignment-target,
formal-target, and immediate `pointerof(self)` boundaries remain guarded;
grouped `pointerof((self))` is accepted. The six-row shape comparison and the
two-row explicit-receiver control were Pin-accepted and candidate-Complete.
They check source spans, value position, and the distinction between a
`MethodSelfReceiver` header and a `Var("self")` method body; they do not claim
whole-tree identity. A separate `value : Self = self` fixture is accepted by
both parsers. By contrast, Pin accepts `self : Int32 = 1` and a Proc literal
containing `self`, while this parser still returns `Unsupported` for those
two forms. The former is a remaining grammar gap, not invalid Crystal syntax;
Proc admission remains outside this slice.

The scalar lowerer returns `UnsupportedSyntax` for `Var("self")` before
local-slot lookup. A native regression checks that the compiler emits no
executable or staging output for this root expression. This does not add self
binding, name resolution, type inference, object layout, method dispatch, or
native execution.

Focused verification passed 149 examples; the unfiltered suite passed 3,632
examples with zero failures, errors, or pending examples. Those gates ran on
detached base `70630ceaa87eb912ada642373bc3ce801b562c4c` plus 11 explicitly
bound overlays. Commit `6f1a9dc` (ReturnWhile ownership changes) was not included in that tested state, so
this is not a combined-current-HEAD suite result. The exact [focused
receipt](</opt/mldata_ssd/adamas-v2/self-value-six-failure-shapes-20261023-01/proposal-01/gate/tools/runs/run-20261023T225612Z-23218/receipt.json>)
has SHA-256 `680004a28e81930ffb1f261e4840209a9c80e1344b3ce74b0fe293c957063e54`;
the [full-suite
receipt](</opt/mldata_ssd/adamas-v2/self-value-six-failure-shapes-20261023-01/proposal-01/gate/tools/runs/run-20261023T225640Z-24483/receipt.json>)
has SHA-256 `59786a245f6b7b65efe422efdfe4cab225ca91ae7a94b8611c5e48a46018e505`.

The measured [15-row
comparison](</opt/mldata_ssd/adamas-v2/self-value-atom-20261023-01/run-02/result.json>)
is SHA-256 `309365c88af78360a44b9d8754b6c0f4ca98834459c43b0be9a2f190cd47bb85`;
the [six-row shape
comparison](</opt/mldata_ssd/adamas-v2/self-value-six-failure-shapes-20261023-01/revision-02/run-02/result.json>)
is `b8fdf8c1b021fc73bb38c7e47eca8d0bcda410edc2a8b9f7cb050f73e348de5e`;
the [two-row receiver
control](</opt/mldata_ssd/adamas-v2/self-value-six-failure-shapes-20261023-01/revision-04/run-02/result.json>)
is `6f0ab7182cb6d0b8faaf5310d53eb092c1c7c284412073f28055daacedb3a870`.

For a fresh repository run, use the pinned Crystal and a physically resolved,
owned SSD temp directory:

```sh
python3.12 -I -B -S scripts/test.py --crystal PINNED_CRYSTAL --temp-root PHYSICAL_OWNED_SSD_TEMP
```

Require zero failures, errors, and pending examples. Refresh the Pin comparison
and focused/full gates when the expression parser, scalar lowerer, affected
specs, pinned compiler, or fixture bytes change. The passing overlay-state
suite does not establish full Crystal compatibility, source closure, native
support, or S0–S3 bootstrap.

## Common logical tiers and IsA expression ownership

**Status: VERIFIED within the measured parser, source-owner, and regression
scope.** The shared expression parser preserves the &&/|| precedence and
left association observed in Pin, while structural validation checks each
operand in its actual tier and side. Grouped expressions retain their own
structure and spans. Forged reassociation, direct control-transfer nodes on value-demanding
left operands, and ungrouped range compositions remain rejected.

IsAPredicate ownership is authenticated from source and revision facts. For
intermediate ordinary-expression nodes, structural validators establish the
parent-child path without the former per-kind ancestry list; specialized
body-owner constraints and bounded receiver/type forms remain. The measured
expression routes include nested If conditions/aggregates, a named-call
argument value, and a typed-local initializer. Typed-local validation admits
the common ordinary-expression family plus its pre-existing wrapper forms,
while retaining the declaration's type, target, owner, and source-layout
checks. The separate GenericApplication boundary remains guarded. Span, child
ordering, unique parentage, reachability, and revision checks remain in force.

Focused-08 passed 36 examples. Format-01 passed pinned crystal tool format
--check on exactly the seven changed Crystal paths with their before/after
hashes unchanged ([format receipt](</opt/mldata_ssd/adamas-v2/common-logical-expression-repair-20261023-01/runs/final-format-01/receipt.json>), SHA-256 9c66dd1eb2c2eac50f58247510646e332bf1412181d49867a884e8d6ac8fa697). Full-03 passed 3,655 examples
with zero failures, errors, or pending examples on the filtered commit 9975ed5
workspace plus the seven reviewed source/spec overlays. The 2,572 declared
inputs were unchanged; root's independent audit was ROBUST within this parser,
selected-shape, source-ownership, and regression scope. The last CompileSession
capture remains V45 at commit 2104fabd18c4e459fe52ba2d741f5b4d3909e520; it predates this slice and was not
refreshed here. No type-checking, runtime, native execution, full Crystal
compatibility, source-closure, or bootstrap claim follows. Refresh this
evidence if parser, validator, spec, fixture/source, or pinned-oracle inputs
change; these receipts do not certify later bytes.

## IsA without an ancestry allowlist, 2026-10-24

**Status: VERIFIED within bounded parser, source/shape ownership, and regression
scope.** This supersedes the IsA-specific body-owner restrictions in the
preceding historical section. `IsAPredicate` now composes through the shared
expression and statement validators. The separate ancestry validator, its
session/tree hooks, and its root require are removed. Method visibility and
block nesting no longer require IsA-specific permission branches.

The shape validator retains the bounded receiver contract: variable or instance
variable, grouped variable, zero-argument implicit call, or a one-level property
call on a variable or zero-argument implicit call. Type operands remain recursive
and source-owned, with IsA type syntax permitted only in child slot 1. Exact
token/layout checks, ordered children, unique parentage, reachability, source
revision, and arena validation remain active. Shared control validation checks
the actual prefix/postfix geometry, including the consumed closing delimiter of
`break(1)`, rather than inferring ownership from an IsA ancestor list.

The owner/shape focus passed 30 examples, including public/private/protected
methods, nested do/end postfix controls, mixed logical conditions, and the
complete 6,238-byte Yield parser fixture with both predicates. A same-width
forged postfix keyword in a fresh revision/arena is rejected through shared
control geometry; the unchanged rehomed control remains valid. The subsequent
ternary/shape focus passed 24 examples. A visibility-wrapped `def self.collect`
ternary condition is accepted by the pinned parser and candidate while its
separate direct-self owner fact remains false. These focus counts overlap and
are not a coverage denominator.

Root ran the unfiltered pinned suite on base
`0ae0a16baf682e6aec8f19c41c2f1d468f1ced1d` plus nine reviewed overlays and the
authenticated deletion of `is_a_predicate_ownership_validator.cr`: 2,605
effective files, including 241 `src/bin` files. The effective manifest SHA-256
is `1af7c6ecef4a465a94cc30492109b9d4970a69c795e7aad54ab71ab6a3dc66d3`;
the overlay map SHA-256 is
`81cc515542cf5c0ae14a1a8d3d4b337fe85a7ecf8978e50db34a420f7a42e5b9`.
[Full-01](</opt/mldata_ssd/adamas-v2/common-is-a-root-validation-20261024-05/runs/full-01/receipt.json>)
passed **3,873 examples, zero failures/errors/pending**, natural exit 0. Its
receipt SHA-256 is
`472d653ee2128f1152a743f43d5c174bcf80f0eef55d74f5ee9a356d0eec0bbb`.
[Format-all-01](</opt/mldata_ssd/adamas-v2/common-is-a-root-validation-20261024-05/format-all-01/receipt.json>)
checked the exact eight changed Crystal paths, exit 0, unchanged hashes
(receipt SHA-256
`df5024b0f1069a595eb0ef5872c2dc633684249e06d44086d4e69827f3ece5f3`).

The [independent root audit](</opt/mldata_ssd/adamas-v2/common-is-a-root-validation-20261024-05/root-post-execution-audit.json>)
rehashed all declared inputs, before/after maps, raw streams, and the pinned
compiler, checked natural termination and owned process-group absence, and
confirmed temporary runtime directories were removed. Its SHA-256 is
`5d5d3a8898ecbbb83d5667972291fa3854b09394d577b9e5b138487783f9a52d`;
the adversary verdict is **ROBUST within the declared bounded scope**. The
earlier gate-04 full run remains RED: 3,873 examples with one obsolete
private-method ternary refusal expectation. Gate-05 changes that expectation
to the common-expression contract while retaining the direct-self owner and
shape/foreign-arena guards; it does not hide the earlier failure.

Risk is **CAUTION**: removing a redundant policy must not remove source or
structural authentication. The discriminating guard is the forged control
keyword together with the retained receiver/type/arena tests. Rollback is the
atomic IsA change; preserve the RED capture evidence. To reproduce, freeze the
declared source/spec bytes into a new owned SSD packet, then use the pinned
`scripts/test.py --crystal PINNED_CRYSTAL --temp-root OWNED_PHYSICAL_SSD_TEMP`
with no `SPEC_SPLIT`; require the full zero-failure/error/pending signal and
unchanged before/after inputs. Format uses pinned `crystal tool format --check`
on the eight declared Crystal paths. Refresh after affected source/spec/fixture,
validator, runner, or Pin changes.

Fresh CompileSession preservation against V50 and V51 is still required.
Retirement of the obsolete Unsupported validator must be authenticated and
reported separately from parsing gains; all other prior Complete units and
source order must survive. No semantic type resolution or narrowing, native
IsA execution, full Crystal compatibility, source closure, or S1/S2/S3 bootstrap
is established by these parser gates.

## Incremental IsA source-origin scanning, 2026-10-24

**Status: VERIFIED in the private filtered candidate within the focused
source-origin and shape scope.** `IsAPredicateSourceIndex` now consumes the
shared `LexScanCursor` in `ParserDemand` mode with the explicit
`DelimitedListIndex` context. It records receiver starts and the exact `is_a?`
keyword only from token candidates in root code or interpolation code. Macro
frames and string-text frames are excluded; unsupported or error candidates
stop later lookups. The index remains demand-driven and retains the scanner's
consumed prefix history, so its memory use grows with the number of candidates
needed to answer the furthest lookup.

The existing receiver, keyword, and layout checks remain in place. The shared
token stream preserves complete `@value` versus `@@value`, numeric and symbol
token boundaries, grouped receiver starts, and the exact adjacent `&.` pair.
The index also preserves its existing fail-closed boundary for `<<` immediately
followed by a non-space/tab byte, where this bounded scanner does not decide
between a shift operand and a heredoc introducer. Spaced shift expressions
remain accepted. The measured macro test verifies that source-origin lookup
resumes after a closed macro and recognizes a later root candidate; it does
not establish complete parser admission for the combined macro/root form. IsA
expressions inside a properly closed string interpolation are admitted by the
measured cases; string-tail lookalikes remain excluded.

Parser admission remains responsible for whole-input closure. The unclosed
interpolation case is verified by `AdamasV2::Parser` under pinned Crystal
returning Rejected or Unsupported with no tree; the source-origin index does
not independently reparse the file or certify whole-file completion. This is
lexical-origin evidence, not expanded interpolation grammar or full source
acceptance.

The two focused IsA specs passed 40 examples with zero failures, errors, or
pending examples under pinned Crystal 1.21.1 (binary SHA-256
`0fbbf5525be2735361d085caddab74fb4bf81d64f76eb99d9d137ff106dcb3b8`). The
pinned formatter passed `--check` on the two changed Crystal paths. The
unfiltered Adamas v2 suite passed 3,964 examples with zero failures, errors,
or pending examples on the frozen 2,624-file private input map. All 2,624 safe
input rows rehashed identically after the run. The run preceded the final
documentation-only edits to this subsection and `FEATURES.md`; production and
specification bytes are unchanged from the tested map. Receipts and streams
are under
`/opt/mldata_ssd/adamas-v2/isa-lexscan-private-4b673e6-20261024-01/`:
[focused result](</opt/mldata_ssd/adamas-v2/isa-lexscan-private-4b673e6-20261024-01/isa-focused-green-03/receipt.json>),
[format result](</opt/mldata_ssd/adamas-v2/isa-lexscan-private-4b673e6-20261024-01/isa-format-03/receipt.json>),
[full result](</opt/mldata_ssd/adamas-v2/isa-lexscan-private-4b673e6-20261024-01/full-suite-run-01/receipt.json>),
[frozen input map](</opt/mldata_ssd/adamas-v2/isa-lexscan-private-4b673e6-20261024-01/full-suite-input-manifest-01.json>),
and [post-run input audit](</opt/mldata_ssd/adamas-v2/isa-lexscan-private-4b673e6-20261024-01/full-suite-post-run-input-audit-01.json>).
This does not refresh CompileSession/source-capture evidence or establish
whole-source acceptance, native IsA execution, or S1/bootstrap. Rollback is
limited to the IsA index, focused tests, this SDD subsection, and its
`FEATURES.md` row. Evidence decays if the shared cursor/context behavior, IsA
source checks, pinned compiler, or suite roster changes; rerun the focused and
full gates with a refreshed safe input map before relying on this result.

## Common unary tilde (2026-10-24; bounded syntax verified)

**VERIFIED** within the measured parser/source-shape, focused guard, formatter,
integrated-suite, and input-preservation scope. The shared expression parser
admits recursive prefix complement (`~1`, `~~1`, `~value`) with unary
precedence above multiplication/addition and the measured `RMASK = ~(RLOCK -
1_u32)` shape. Horizontal, LF, CRLF, and comment/newline trivia after `~` are
covered. The prefix operator form is a one-child `Call`. In `RMASK = ~(RLOCK -
1_u32)`, the `Assign` RHS is a unary `Call` over `ExpressionsParen`
containing binary subtraction, with the `UInt32` literal suffix retained.

Receiver method spelling `left.~` and numeric receiver `1.~` use the existing
source-authenticated receiver-call grammar, including parenthesized positional
and named arguments. Command-form named receiver arguments remain Unsupported
in the same way as ordinary receiver calls. Binary `~` remains closed;
`=~`/`!~` stay opaque, source-forged named/binary Calls are refused, and
transfer operands remain outside this slice. Existing unary `+`/`-` behavior
is unchanged. Native lowering for complement is not implemented; the native
slice refuses `~1` without producing an artifact.

Receiver equality selector (2026-10-25; bounded syntax verified): **VERIFIED**
within the focused parser/source-shape and unfiltered-suite scope. The shared
receiver postfix parser admits only the exact `EqualEqual` token spelled `==`
as a member selector, preserving the existing receiver `Call`, span, ownership,
and validator checks; infix equality remains `CallForm::Operator`. The focused
gate passed 9 examples and the full suite passed 4,099 with zero failures,
errors, or pending. The captured inventory file now parses past this selector
but remains Unsupported at a later postfix-brace condition; this does not
establish whole-file completion, semantic behavior, or native lowering.
This result is bound to pinned Crystal 1.21.1 and the [full-run stdout](</opt/mldata_ssd/adamas-v2/receiver-equality-method-20261025-01/logs/full-01/stdout.raw>). Refresh affected focused tests after grammar changes and the full-suite claim at the next integrated gate.

Postfix brace calls in conditions (measured focused slice): attach each brace
block to its immediately preceding call in the ordinary postfix grammar,
before `&&`/`||` folding. Source-owned wrappers are admitted only as the whole
condition or direct logical operands; comparison, arithmetic, and unary
placement returns `Unsupported` without a tree. Existing nominal-owner, body,
span, and child-ownership checks remain in force; parenthesized condition
admission remains separate. The two focused specs passed 27 examples with no
failures or errors on pinned Crystal 1.21.1
([stdout](</opt/mldata_ssd/adamas-v2/postfix-brace-condition-20261025-01/condition-shape-03/logs/focus.stdout>)); this is not an integrated full-suite result. The retained parse-only probes found `lex_item.cr` `Unsupported` at callback-body shape and `project_native_instance_inventory.cr` `Unsupported` at the direct nominal method statement corridor
([stdout](</opt/mldata_ssd/adamas-v2/postfix-brace-condition-20261025-01/real-file-and-comparison-02/logs/stdout.raw>)).

The pinned focused parser/native guard passed 15 examples; formatting checked
the exact nine Crystal paths recorded in the full receipt; the integrated full
gate passed 3,888 examples with zero failures, errors, or pending on 2,607
unchanged inputs. This selected AST-shape coverage is not whole-source AST
parity. See the [focused output](</opt/mldata_ssd/adamas-v2/unary-tilde-v53-private-trial-20261024-01/workspace/focus-tilde-receiver-05/stdout.log>), [full receipt](</Volumes/Nata's Data/MLData/adamas-v2/common-unary-tilde-full-validation-20261024-01/runs/full-01/receipt.json>) (SHA-256 `e916b2f1b085827bf6a4b03bbe2375a6b0aa4e253b02553c1b70de7cf2b3d8dd`), [root audit](</Volumes/Nata's Data/MLData/adamas-v2/common-unary-tilde-full-validation-20261024-01/root-post-execution-audit.json>) (SHA-256 `97bcf0f9719c42b89e5ac901d0dcf4e44ade4ac88bce31c6aaf13a56d4f27a35`), and [effective input manifest](</Volumes/Nata's Data/MLData/adamas-v2/common-unary-tilde-full-validation-20261024-01/effective-input-manifest.json>) (SHA-256 `d0d13fa81db307da79c96e48940fa109b0276db07aef15ff11eb21fc1f5ac8cf`). The bounded V53 parser-capture observation is recorded in the [bootstrap SDD](BOOTSTRAP_SDD.md#current-parser-capture-2026-10-24); it does not establish full Crystal compatibility, source closure, or an Adamas compiler stage. Refresh after relevant parser, lexer, validator, test, pinned-tool, or input-map changes.

## Shared delimited expression values (2026-10-24)

**VERIFIED within the measured focused parser/source-ownership, formatter, pinned full-suite, and input-preservation scope.** Array and tuple
children now use one `DelimitedExpressionGrammar` predicate built from the
shared ordinary-expression category plus the legacy literal-only wrapper
forms (`Expressions`, `ShorthandBlock`, `ImplicitBlockReceiver`, and
`ProcLiteralArrow`). The measured `{{ ... }}` output wrapper is admitted as an
expression value; `{% ... %}` control wrappers remain outside this delimited
value rule. Macro marker, body-shape, and exact wrapper-ownership checks remain
in force. The shared `ExpressionGrammar` also supplies the existing ordinary-
expression predicate; array and tuple validators retain their distinct
delimiter, source-gap, consumed-end, child-order, unique-ownership, and revision
checks.

Pinned Crystal 1.21.1 accepts array and tuple values containing `yield`, `if`,
`begin`, `pointerof`, interpolation, `case`, and `{{1}}` inside an ordinary
method. Pin represents the latter wrapper as `Crystal::MacroExpression`; this
frontend represents `{{ ... }}` as `MacroOutputExpression`. The candidate
previously raised `ArgumentError` for the authenticated output-wrapper child;
after this extraction and scoped admission, the focused five-spec run covering
delimited grammar, array/tuple ownership and source context, and macro-
expression integrity passed 49 examples with zero failures, errors, or pending
examples. Transfer forms remain tree-free Rejected and malformed delimiters
remain tree-free Unsupported. This selected coverage does not establish full
Pin AST parity, native support, source-closure improvement, or bootstrap
progress. Refresh the focused checks when either expression category, literal
validator, source layout, or ownership guard changes.

The five-spec focus passed 49 examples; pinned Crystal formatting passed on the six changed Crystal paths; and the frozen full validation at `7f3fa68c1d0ca78c9a785d063eaec205e976f5d9+delimited-expression-grammar-overlay-01` returned 0 with 3,923 examples, zero failures/errors/pending, across 2,612 effective inputs. All input hashes matched before and after (both maps SHA-256 `eebbd20fe2c620b75693d6f1bbf4e816f0d7dc771b4bffb3e5073f8046d1c725`). The [full receipt](</Volumes/Nata's Data/MLData/adamas-v2/delimited-expression-full-validation-20261024-01/runs/full-01/receipt.json>) (SHA-256 `d70e1de414de6d743b5c5629356c3533ee053f4757f4440760fc513dbc108b41`) and [root audit](</Volumes/Nata's Data/MLData/adamas-v2/delimited-expression-full-validation-20261024-01/root-post-execution-audit.json>) (SHA-256 `a3cb00d55994456ff0ce13e343707824586781ce277069eb556dcfcd18fb7b00`) bind the gate. Full-suite stderr records an `ld64.lld` warning for the missing pinned Crystal `lib/crystal` search path; the suite still returned 0. This result adds no Pin-wide AST parity, native execution, source-closure, or S0–S3/bootstrap evidence.


## Direct nominal-body instance-variable assignment syntax

Status: **VERIFIED on this frozen candidate within shared-assignment parser, source-shape, inventory-barrier, focused, and unfiltered regression scope.** This slice admits direct nominal-body `@ivar = expression` through the shared plain-assignment production. The shared-RHS composition passed the 169-example focused gate and the 4,027-example unfiltered suite recorded below. No scanner or specialized initializer grammar is added.

### Problem and source anchor

In `NominalMemberParser.parse_statement`, a leading instance-variable token
previously always entered `parse_instance_variable_declaration`, which
requires a colon. `ExpressionParser.parse_plain_assignment` already maps an
authenticated instance-variable token to
`PlainAssignmentTarget.instance_variable`; the missing admission was nominal
member dispatch plus the nominal-body shape allowance. The generic Assign
validator, assignment source association, revision-bound child spans, and
ordered `NominalBodyAssignmentFact` remain the authority for target/operator/
value geometry. `NominalMemberParser.parse_nominal_plain_assignment` is shared by
local and instance-variable targets. It now returns the `PlainAssignmentParser`
result directly after the shared `ExpressionParser` consumes the RHS; the
post-parse `ensure_admitted_nominal_expression!` profile is still applied to
ordinary expression statements, not assignment RHSs.

The Pin 1.21.1 controls recorded in
`/opt/mldata_ssd/adamas-v2/class-body-ivar-gap-research-20261024-01/pin-controls/`
separate direct class-body assignment syntax from typed declarations,
constructor assignments, and initializer `@arg` shorthand. Those controls do
not establish Adamas type inference or runtime initialization.

### Admitted and rejected surface

Admit a direct `NominalBody` member with an instance-variable target, the
ordinary `=` token, and an RHS parsed by the shared plain-assignment path.
Local-name assignments use the same path. Preserve source revision,
target/operator/value spans, member order, and the existing assignment
source-shape checks. RHS composition uses the existing shared expression
grammar, including ordinary and typed arrays and nested calls; the assignment
parser still requires a complete RHS and retains target, transfer, nesting, and
source-consumption guards. A bare array expression statement remains outside
the ordinary nominal statement profile. Property and class-variable initializer
parsers are unchanged.

Keep the existing `@ivar : Type` declaration path unchanged. Typed defaults
(`@ivar : Type = expression`), `@ivar += expression`, multi-assignment,
equality, and malformed target/layout forms remain outside this slice. A
missing RHS for `@ivar =` currently remains tree-free `Unsupported` under
the shared parser; it is not guaranteed to be `Rejected`. This existing
diagnostic-classification gap is preserved, and this feature does not change
that parser behavior. Constructor-body assignments and
`def initialize(@ivar : Type = value)` remain method-owned forms.
`Property` initializer rules remain Var-targeted.

### Guard-only semantic boundary

A parser `Complete` result for a direct instance-variable Assign does not mean
the default has a type, is executed, or is lowered.
`ProjectDeclarationInventory` continues to emit
`UnsupportedDeclarationSyntax` with coverage `Unknown` for the exact direct
Assign and does not synthesize an initializer, declaration, or callable fact.
Child-level Unknowns emitted by the existing walker remain allowed.

### Verification and rollback

The next three paragraphs record the earlier direct scalar-assignment slice only; its full-suite run predates the shared-RHS extension.

The filtered private candidate's earlier focus-03 ran the pinned Crystal 1.21.1
launcher on
`spec/frontend/nominal_instance_variable_assignment_spec.cr`,
`spec/frontend/nominal_declarations_spec.cr`, and
`spec/semantic/project_declaration_inventory_spec.cr`: 57 examples,
0 failures, 0 errors, 0 pending, natural exit 0. Its pre-run input map is
[`source-map-before.json`](</opt/mldata_ssd/adamas-v2/class-body-ivar-assignment-first-slice-20261024-01/focus-03/source-map-before.json>)
(SHA-256 `93a97364a9972bf3b2db431f03fd29a0f9c0f714e63ca8dc9534b1703a45e31b`);
the launch receipt is
[`receipt.json`](</opt/mldata_ssd/adamas-v2/class-body-ivar-assignment-first-slice-20261024-01/focus-03/receipt.json>)
(SHA-256 `61c74a2971bf44584cbddeb97157696687e92acb2800f79a8878d3c17df06ead`).
The first unfiltered full-suite-01 run returned 1 after 4,010 examples because
the method-IVar status spec had a stale expected-case list for the newly
admitted direct nominal-body assignment. Preserve that red result as history;
it is not a parser failure. The correction added only this direct case to the
spec's Complete expectation and asserts that its exact Assign is a direct
NominalBody child. The fixture is unchanged.

Correction-focus-01 ran the three specs above plus
`spec/frontend/method_ivar_assignment_spec.cr`: 88 examples, 0 failures,
0 errors, 0 pending, natural exit 0. The pinned formatter checked all six
owned Crystal paths and exited 0. Full-suite-02 then passed 4,010 examples,
0 failures, 0 errors, 0 pending, natural exit 0 in 276.065 seconds. Its frozen
2,678-file safe input map was unchanged before and after (SHA-256
`8536e15ceb98a9ca2595670b22f4caf134847fe7be4e7cb92723948174e71f25`). The
final documentation edits postdate this run; the six tested Crystal paths are
byte-identical to the full-suite input map.

For the earlier direct scalar-assignment slice, the focus and format runs used Crystal SHA-256
`0fbbf5525be2735361d085caddab74fb4bf81d64f76eb99d9d137ff106dcb3b8` and
the full run used the same pinned executable and SSD-owned scratch. Historical evidence:
[full-suite-01 red receipt](</opt/mldata_ssd/adamas-v2/class-body-ivar-assignment-compose-typed-array-20261024-01/requalify-2cc-01/full-suite-01/full-suite-receipt.json>)
(SHA-256 `aa3b3cc3a32dda73bc65b4461276f037dd6e45b2b71c2a2e3d5acc38992b4ebc`),
[correction focus receipt](</opt/mldata_ssd/adamas-v2/class-body-ivar-assignment-compose-typed-array-20261024-01/requalify-2cc-01/correction-focus-01/focus-receipt.json>)
(SHA-256 `8b04a3572c5701c26cb9dd4f74b8145b3def36dbd42c6f90f130de554c289785`),
[format receipt](</opt/mldata_ssd/adamas-v2/class-body-ivar-assignment-compose-typed-array-20261024-01/requalify-2cc-01/correction-focus-01/format-receipt.json>)
(SHA-256 `a491561eccbe8da7266a5653f881a55fcab13137d3def36e207805d33eaed331`),
[full-suite-02 receipt](</opt/mldata_ssd/adamas-v2/class-body-ivar-assignment-compose-typed-array-20261024-01/requalify-2cc-01/full-suite-02/full-suite-receipt.json>)
(SHA-256 `60b5709cc7014a131e33b6fd192b41a54b622d92f616890707eb60130dec7ee8`),
[full-suite-02 stdout](</opt/mldata_ssd/adamas-v2/class-body-ivar-assignment-compose-typed-array-20261024-01/requalify-2cc-01/full-suite-02/full-suite.stdout.bin>),
[stderr](</opt/mldata_ssd/adamas-v2/class-body-ivar-assignment-compose-typed-array-20261024-01/requalify-2cc-01/full-suite-02/full-suite.stderr.bin>), and
[stable input map](</opt/mldata_ssd/adamas-v2/class-body-ivar-assignment-compose-typed-array-20261024-01/requalify-2cc-01/full-suite-02/source-map-before-full.json>).

The shared-RHS full-suite-01 run returned 1 after 4,026 examples, with one
failure and no errors or pending examples. The failing assertion was a stale
refusal expectation in `nominal_receiver_expression_spec.cr`: assignment-RHS
receiver forms were still in the ordinary expression-statement refusal table.
The correction keeps the refusal controls as bare expression statements and
checks the assigned named-Proc and attached-block RHS forms positively in the
shared-assignment spec. The production parser change was unchanged.

The corrected pinned 1.21.1 focus covered 14 specs, including nominal receiver,
Proc-owner, named-call ownership, inventory-Unknown, and assignment-source-shape
controls: 169 examples, zero failures/errors/pending, natural exit 0, no timeout.
Its before/after safe input maps match at SHA-256
`028a9234b8804a2ee1948233ba3a5c22a97af3d1074a0168a5afbcbcbeaf7379`. The
[focus receipt](</opt/mldata_ssd/adamas-v2/nominal-assignment-shared-rhs-forall-8417-20261024-01/focus-03-assignment-ownership/receipt.json>)
(SHA-256 `a74bcbd207f0769b2b90e47649795b6ddabe0b74d089f49ab1b78c79343938e6`)
records the roster, Pin, and raw stream digests.

The unfiltered pinned 1.21.1 full-suite-02 run passed 4,027 examples with zero
failures, errors, or pending in 290.594 seconds, natural exit 0, and no timeout.
The runner recorded zero source mismatches against its frozen 2,681-file input
map. The [full-suite-01 red receipt](</opt/mldata_ssd/adamas-v2/nominal-assignment-shared-rhs-forall-8417-20261024-01/full-suite-01/launch-receipt.json>)
(SHA-256 `c982b596e12460ca09e62d7c38addf307d90182a2743a75194a2c8fda03b405d`),
[full-suite-02 receipt](</opt/mldata_ssd/adamas-v2/nominal-assignment-shared-rhs-forall-8417-20261024-01/full-suite-02/launch-receipt.json>)
(SHA-256 `054e80596321f9fcc896c0adde03bea9568cd8b6da81b0fc584ff82d1cb8ee76`),
[full-suite-02 stdout](</opt/mldata_ssd/adamas-v2/nominal-assignment-shared-rhs-forall-8417-20261024-01/full-suite-02/full-suite.stdout.bin>)
(SHA-256 `4dc73b7fccef3a605f9035f4cdd1a771dd0cc953ded3a0ee06737c79214864e3`),
and [full-suite-02 stderr](</opt/mldata_ssd/adamas-v2/nominal-assignment-shared-rhs-forall-8417-20261024-01/full-suite-02/full-suite.stderr.bin>)
(SHA-256 `8c156e4085d56da8334e1f95bc4ba7d53650ece370aa00017056e1f5b7d735ba`)
bind these results. This remains parser/source-shape and regression evidence:
the inventory reports the exact nominal Assign as `UnsupportedDeclarationSyntax`
with `Unknown` coverage. No field/default inference, native execution, source
capture, or bootstrap claim follows. Rollback removes this assignment RHS
dispatch change and its directly scoped regressions/ledger updates, while
preserving the inventory Unknown guard. Evidence decays if nominal dispatch,
shared assignment parsing, source-shape validation, inventory handling, pinned
Crystal, or tested source inputs change.

## Method-level `forall` source facts (bounded syntax only)

The shared definition-header grammar captures a same-header `forall` list for
root, nominal, and abstract methods. The list is an ordered, unique sequence of
constant-name leaves in a `ForallTypeParameterList`, attached as the final
child of `MethodSignature`; source spans, keyword spelling, commas, and unique
child ownership are validated. Eligible nongeneric typed root headers keep
the legacy `FunctionDef` projection; forall-bearing root headers use the syntax-only
`MethodDef`/`MethodSignature` projection. Nominal headers retain
`MethodDef`/`MethodSignature`, and abstract headers retain
`AbstractMethodDef`/`MethodSignature`. The nominal snapshot qualifies the list
handle, and the declaration inventory exposes it
as `callable_forall_list`, distinct from a nominal owner's generic parameter
list.

This admits parsing and source-qualified handles only. The callable index and
legacy native instance lane continue to refuse method-level generic callables;
a root invocation retains its `UnexpandedHook` unknown barrier and partial
coverage. No type-variable substitution, generic inference, body typechecking,
generic native lowering, or `S0 → S1 → S2 → S3` claim follows. In particular,
a newline before `forall` is not asserted to be a parser rejection: the pinned
probe only established an undefined-`T` typing failure for that arrangement.
The focused source-fact tests cover missing/empty variables, list line breaks
and comments, foreign handles, and misplaced list children.

## Bare anonymous method block formal

Status: focused parser and source-shape scope verified; full suite pending.

Admit a final bare `&` formal in the existing receiver-free nominal method
signature route only when `)` follows it. Represent it as a
`MethodBlockParameter` whose name, name span, value, and children are absent;
both formal and header spans identify only the exact ampersand token. Trailing
commas and later formals remain rejected, matching the pinned parser. The
existing typed named and anonymous Proc forms remain unchanged. Existing
final-formal and nominal-owner validation continue to apply; root functions and
receiver-qualified methods do not gain this form.

This is syntax and source-shape admission only. It does not bind a block name,
invent a Proc type, add forwarding or callback behavior, or imply native
lowering. The bounded focus passed 86 examples across the typed-block-parameter,
delimiter, and method-header specs under pinned Crystal 1.21.1. It rejects
same-line and multiline trailing-comma controls, and a forged typed formal with
its Proc child removed is rejected while its annotated span remains. Parsing
the pinned `source/src/sync/mu.cr` now advances past `def synchronize(&) : Nil`
and stops at the later unsupported discard assignment at bytes 1770..1771. No
full-suite result is claimed here. [Focused output](</opt/mldata_ssd/adamas-v2/anonymous-method-block-20261025-01/focus-05/stdout.bin>); pinned Crystal 1.21.1 SHA-256 `0fbbf5525be2735361d085caddab74fb4bf81d64f76eb99d9d137ff106dcb3b8`. Rollback removes this parser branch, its exact-shape validation and regressions. The evidence decays if formal parsing, ownership validation, or the pinned source changes.

## Wrapping subtraction (`&-`)

Status: **VERIFIED within the shared grammar, source-shape, and full-regression
scope.** The frontend admits binary `&-` at the shared additive tier, prefix
unary `&-`, and `def &-` in existing operator-name positions. Validation uses
shared revision lexical facts for the exact code token and source span. It
preserves `&-=`, `&->`, `&&-`, ordinary unary minus, and spaced bitwise
controls. After an explicit additive operator, the parser accepts
newline/comment continuation for `+`, `-`, `&+`, and `&-`; semicolons remain
statement boundaries. The pinned unfiltered suite passed 4,152 examples with
zero failures, errors, or pending examples on the tested source snapshot.

Syntax admission does not imply evaluation: pinned Crystal refuses signed
`Int32` unary `&-` semantically, while unsigned/custom overloads are distinct
cases. Native support is binary-only in the bounded scalar and nominal-instance
lanes; graph primitive resolution and signed `Int32` unary lowering remain
refused in the [scalar-function contract](SCALAR_FUNCTIONS_SDD.md). Full
Crystal compatibility and bootstrap remain open. Rollback removes the `&-`
admission, exact-token guards, additive-continuation changes, and associated
regressions as one feature, restoring the prior shared additive boundary.
