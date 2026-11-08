# Compositional Grammar Migration

This document records the shared grammar contracts and their measured limits.
The [feature inventory](../FEATURES.md) summarizes the current capabilities;
the [bootstrap SDD](BOOTSTRAP_SDD.md#current-parser-capture-2026-10-27) records
the latest full-suite and source-capture results. Parser admission alone does
not establish semantic/native support, full Crystal compatibility, or S0–S3
bootstrap.

The initial comparison-fold extraction and its superseded scalar/nominal
caller contracts remain in Git at `14ea864`. Their historical run receipts
remain under `/opt/mldata_ssd/adamas-v2/repro-test-runner-20261019-01/`.
The common ordinary-expression contract below supersedes that pilot.

## Shared multiplicative operators

**Status: VERIFIED within the shared syntax contract.** Binary `/` and `%` join
`*` and `//` in the existing left-associative product tier across shared
ordinary-expression owners. Operator Calls retain ordered operands and exact
name spans. All four operators admit LF, CRLF, and comment continuation after
the operator; a newline before it remains a statement boundary.

Scoped parser-demand scanning preserves `/=`, `//=`, and `%=`. The Parser
distinguishes bound values from command-regex arguments and leaves unsupported
regex and percent literals without a tree. Array suffix lookahead leaves an
unrelated operator for the enclosing expression tier. Delimiter and typed
literal indexes enable `/` and `%` only at candidate Operator Call spans; those
Calls must also pass source validation before publication. These structural
checks do not independently prove local-variable versus command binding.
Semantic/native consumers retain their narrower admission contracts.

The [operator regression](../spec/frontend/common_multiplicative_operators_spec.cr)
covers precedence, shared owners, literal roles, exact spans, array operands,
and context restoration. Refresh that spec, the unfiltered pinned suite, and
the source capture after changing these paths; every prior `Complete` unit
must remain `Complete`. Results live only in the [bootstrap SDD](BOOTSTRAP_SDD.md#current-parser-capture-2026-10-27).
Rollback removes the shared scanner/parser/validator integration together.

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

This historical Pin comparison established that trailing postfix control wraps
the complete assignment (`If(condition, Assign(target, value), Nop)`), while
an explicit RHS `if` remains the assignment value. Receiver and receiverless
do-block calls attach to the RHS call. Pin also confirms local self-read
rejection and block-parameter shadowing/restoration; assigning to an instance
variable does not bind a local name. The original probe remains at
`/opt/mldata_ssd/adamas-v2/common-assignment-rhs-20261019-01/case_legacy_expectations/pinned_probe_01/`.
The measured `IndexWrite` route also continues its RHS after LF, comment+LF,
or CRLF following `=`; a semicolon remains a statement boundary. See the
[Pin observation](</opt/mldata_ssd/adamas-v2/indexwrite-newline-pin-20261026-01/stdout.raw>),
[focused regression](../spec/frontend/index_write_spec.cr).
For the current shared parser contract and verification, see
[Shared scalar-assignment entry](#shared-scalar-assignment-entry).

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
The shared `def` header also admits contiguous `[]`, `[]=`, and `[]?` names
with one exact full-spelling `name_span` in receiver-free, `self`, and existing
visibility-wrapped slots; existing receiver and owner policies still apply.
Bracket gaps are refused, while qualified receiver definitions remain an
implementation gap.

**Nominal Include/Extend targets — VERIFIED for parser/source shape.** `Include`
and `Extend` remain distinct nodes over a shared source-authenticated target
grammar: `self`, `Path`, or `Generic(Path, args)`, spanning keyword through
target. Only the directive-owned `self` leaf normalizes to `Var("self")`.
Measured horizontal, newline, and comment-plus-newline gaps after the keyword
are accepted; semicolon-separated directives remain sibling statements.
Direct members of the final `NominalBody` child of `ClassDef` or `ModuleDef`
are admitted. Pin also accepts root and root/module control-body placements,
which remain candidate owner gaps; Pin refuses method and enum bodies. Effects
stay `UnexpandedHook`; semantic, HIR, native, and wire consumers remain closed.
See the [Include/Extend AST matrix](</opt/mldata_ssd/adamas-v2/extend-pin-20261026-01/stdout.raw>), [shared follow-up](</opt/mldata_ssd/adamas-v2/extend-pin-20261026-01/include-followup/stdout.raw>), and focused regressions in [include_member_spec.cr](../spec/frontend/include_member_spec.cr), [include_member_guard_spec.cr](../spec/frontend/include_member_guard_spec.cr), and [include_generic_spec.cr](../spec/frontend/include_generic_spec.cr).

**Typed-empty-hash operator composition — VERIFIED for parser/source-shape admission.**
The source-validated `HashLiteral` and recursive key/value type shape compose
through shared operator, grouping, ternary, and call-argument grammar. Measured
forms include `||` fallback (including a grouped `.each` receiver), unary `!`,
binary `+` with the hash on either side, equality, logical operands, ternary
equality arms, and call arguments. Bound names remain `Var`; unbound names
remain implicit `Call`. Malformed/incomplete typed hashes remain tree-free;
separate direct receiver, index, and initializer guards remain. This establishes
parser/source-shape admission only, not native lowering or runtime behavior.
See the [Pin matrix](</opt/mldata_ssd/adamas-v2/typed-hash-operator-pin-20261026-01/stdout.raw>),
[operator follow-up](</opt/mldata_ssd/adamas-v2/typed-hash-operator-pin-20261026-01/followup-operators/stdout.raw>),
[candidate RED](</opt/mldata_ssd/adamas-v2/empty-typed-hash-operator-20261026-01/evidence/red01/>),
and the focused regressions in [empty_typed_hash_spec.cr](../spec/frontend/empty_typed_hash_spec.cr).

**Comparison-operator RHS continuation — VERIFIED for parser/source-shape admission.**
The shared equality and relational folds admit LF/CRLF, inline comments followed
by LF/CRLF, and blank lines after `==`, `!=`, `<`, `<=`, `>`, and `>=`, preserving
`Call(left, operator, [right])`. A newline before the operator remains a
separator; missing RHS at EOF, semicolon after the operator, and doubled
operators remain tree-free refusals. The Pin extra-`end` fixture is an RHS Call,
not a missing-RHS negative. See the [Pin continuation matrix](</opt/mldata_ssd/adamas-v2/case-when-operator-tier-pin-20261026-01/comparison-continuation/stdout.raw>).
This establishes syntax/source ownership only, not overload resolution or
native execution.

**Triple-equal operator — VERIFIED for parser/source shape and native refusal.**
Pin accepts `def ===(other)`, `self === other.raw`, and `value.===(other)`.
`===` is distinct from `==`; it shares the left-associative `==`/`!=` tier,
binds tighter than relational operators and looser than additive operators,
and accepts LF, CRLF, or comment-plus-newline RHS continuation. Missing RHS at
EOF is rejected. Source guards authenticate the exact three-byte tokens and
reject forged operator/name/corridor facts; scalar lowering refuses the
operator. This establishes no overload resolution or execution. See the
[focused operator spec](../spec/frontend/binary_operator_tier_spec.cr) and
[Pin matrix](</opt/mldata_ssd/adamas-v2/triple-equal-20261107-01/pin-matrix/logs/stdout.raw>).

**Special match variables `$~` and `$?` — VERIFIED for parser and source ownership.**
The parser publishes one `SpecialVariable` leaf for each exact spelling, with
the authored two-byte span. Reads and plain `=` targets use the same leaf; only
the authenticated target-child position of `Assign` establishes a write. This
is an Adamas source-tree representation, not Pin AST identity (`Global` reads
and `Var` targets) or a storage-semantics claim. Direct reads and plain
assignments are admitted in root and method expression positions. The leaf
does not create an ordinary local binding. Numbered captures, ordinary globals,
and compound writes remain outside. This establishes no semantic propagation
or runtime behavior; parsing a root assignment does not approve its semantic
validity. Native lowering and V4/V5 projection refuse the tree. See the
[focused grammar and refusal spec](../spec/frontend/special_variable_grammar_spec.cr)
and [Pin matrix](</opt/mldata_ssd/adamas-v2/special-match-vars-20261107-01/logs/stdout.raw>).

**Leading-dot member continuation — VERIFIED for parser/source shape.** LF/CRLF
and comments before a leading dot continue the preceding expression through
the shared postfix-call grammar, preserving Call nesting, receiver/name spans,
and the full continued-call span. A dot without a receiver, missing member, or
semicolon before the dot remains refused; a newline before non-dot postfix
tokens remains a separator. In a `when` arm, a leading dot after `when 1`
continues the condition (`1.ready?`), not an implicit body receiver. Existing
block attachment and consumer rules still apply. See the [Pin AST matrix](</opt/mldata_ssd/adamas-v2/call-chain-leading-dot-pin-20261026-01/stdout.raw>) and [When ownership spec](../spec/frontend/when_implicit_receiver_spec.cr).
**When implicit-receiver operator selectors — VERIFIED for parser/source ownership.** The explicit `WHEN_RECEIVER_OPERATOR_NAMES` allowlist admits the 19 measured single-token generic-Call operators in bare and parenthesized positional forms as direct conditions of subject-bearing Case arms. Each is a `Call` with the existing zero-width `WhenImplicitReceiver` at the adjacent dot; the exact operator-name span owns one complete executable token. Prefixes of longer operators and operator-like text in comments or literals fail source validation. Pin parses `!` as `Not`; Adamas returns tree-free `Unsupported`. Pin accepts first-condition bare/command `/` and `%` selectors, while measured parenthesized forms reject; defer those context-sensitive cases from this rule. Composite/index selectors, named arguments, malformed selectors, and leading-dot forms outside a When condition remain closed. Scalar lowering and frozen V4/V5 projection refuse trees containing these selectors; no matching/runtime semantics are implied. See [the selector spec](../spec/frontend/when_implicit_receiver_spec.cr), [Pin selector matrix](</opt/mldata_ssd/adamas-v2/when-operator-selectors-20261108-01/pin-followup/logs/stdout.raw>), and [current parser capture](BOOTSTRAP_SDD.md#current-parser-capture-2026-11-08).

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

For the Proc-body common-expression frontier, a source-valid expression already
admitted in the shared root slot (starting with multiline `case`) must not be
rejected solely because it is inside `ProcLiteralBody`. Reuse the ordinary
expression route and keep Proc preflight and published-tree validation aligned
on exact source-owned child roles. Retain helper-path, arena/revision/ref,
source-coverage, and binding guards, including assignment-target roles and the
`CallWithBlock` mask; a source-authentic but wrong-kind nested child must still
fail closed. This extension establishes parser/source-ownership syntax only;
it grants no additional native lowering or frozen V4/V5 projection support.
Keep the existing refusals within Proc bodies for `OpAssign`, `MultiAssign`,
`While`, and `Until`; their context-sensitive source, owner, and binding
policies remain outside this extension.
The focused spec covers root-versus-Proc Case, selected literal/range roots,
and nested Case-role, assignment-target, binding, and arena guards:
[proc_common_expression_spec.cr](../spec/frontend/proc_common_expression_spec.cr).
After the pinned Crystal 1.21.1 formatter accepted that exact fixture, the
former Proc-body refusal in `case_assignment_rhs_spec.cr` now asserts its
`Assign` is a direct Proc-body child with a source-owned `item` target, exact
Case/end spans, and the captured `flag` still represented as a `Var`.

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

Status: **VERIFIED within measured syntax, source-role, and refusal scope**.
The recursive type family is `Path`, `SelfType`, `GenericType` (ordered
positional or named type children), `NilableType`, `PointerType`, `GroupedType`,
`UnionType`, and `TupleType`. `SelfType` is a source-owned type leaf in the
shared grammar, so recursive wrappers and the existing function, method, alias, and other
authenticated type slots can contain it. Expression-value roles remain
separate, and generic application retains its source-owned Path head. The
family is accepted only in grammar-authenticated type slots: function
annotations, Proc formal annotations, nominal method annotations, IVar
parameter/default and stored-field types, properties and getters, module-alias
RHSs, typed locals, and typed array/hash literals; each owner's existing slot
checks remain in force.

`GenericType` is a type node. `GenericApplication` is an expression node.
Generic expression composition is **VERIFIED within the tested syntax and
source-role scope**. Applications use shared parent expression slots, with
each parent's source and shape validators authenticating the child edge;
the generic-specific ancestor whitelist was removed.
Named type arguments in `GenericApplication` remain unsupported, and value
applications are rejected in type-only slots. Its source-owned Path base,
positional recursive type arguments, and delimiters remain guarded. The shared
logical-expression grammar includes `IsA`; its operand and source guards remain
in force. `NilableCast` still accepts a Path optionally wrapped in
`NilableType`.

**VERIFIED parser contract — numeric generic arguments.** Shared numeric-literal
construction preserves the literal spelling and typed payload. In generic
argument lists, `NumberLiteral` is admitted only as a positional child of
`GenericType` or `GenericApplication`; ordinary numeric expression roots are
unaffected, and numeric literals remain outside common type roots and
standalone type expressions. Named type arguments require a type value, named
`GenericApplication` arguments remain unsupported, and mixed named/positional
forms reject. Frozen V4/V5
candidate transport refuses `GenericType` values with numeric arguments. This
is parser and transport-boundary evidence only; it makes no semantic or native
support claim. Regressions are in
[`generic_type_syntax_spec.cr`](../spec/frontend/generic_type_syntax_spec.cr),
[`generic_value_expression_spec.cr`](../spec/frontend/generic_value_expression_spec.cr),
[`generic_type_guard_spec.cr`](../spec/frontend/generic_type_guard_spec.cr),
and [`nonempty_array_candidate_wire_guard_spec.cr`](../spec/frontend/nonempty_array_candidate_wire_guard_spec.cr).

Other unimplemented type forms remain unsupported; malformed measured forms
are rejected. Semantic and native support for `SelfType` remains unchanged.
`typeof` has a separate shared-grammar contract below.
Standalone `GenericType`, `GroupedType`, `UnionType`, and `TupleType` roots
remain unsupported.
Nominal/property ownership, typed-local/default value roles, and exact source
corridors remain independently validated. Typed
`[] of T` and `{} of K => V` retain their literal-specific opener, separator,
and delimiter geometry checks. Macro wrappers retain their existing owner
rules; this does not establish a general public do-block binding contract.

**VERIFIED within measured common-type parser, source-shape, binding, and
downstream-refusal scope.** `TupleType` is a dedicated source-owned type node
with one or more ordered children parsed recursively by the existing
`TypeParser`; narrower Path-only roles remain unchanged, and no standalone
type or tuple expression/statement root is added. The parser preserves
authored braces, child order, spans, and commas without reusing `TupleLiteral`
or synthesizing a `Tuple` Path. Pin and candidate admit one-element tuples and
a trailing comma. Complete trivia may follow `{` or a comma, including before
`}` after a trailing comma. Between an element and its following comma or
closing `}`, only horizontal layout is admitted. Empty `{}` and a newline
before `}` without a preceding comma are `Rejected`; NamedTuple remains
tree-free `Unsupported`. `typeof` operands retain their
existing source binding checks. Parsing a tuple type in an alias or other type
slot does not add alias resolution, type inference, native execution, or V4/V5
serialization support; those consumers remain fail-closed. See the [tuple
grammar cases](../spec/frontend/compositional_type_grammar_spec.cr), [shape,
binding, and forgery guards](../spec/frontend/compositional_type_shape_spec.cr),
[native refusal guard](../spec/native/empty_typed_array_guard_spec.cr), and
[current parser capture](BOOTSTRAP_SDD.md#current-parser-capture-2026-10-26).
After the tuple's closing brace, nullable suffix parsing continues in the
surrounding type slot; the [multiline signature cases](../spec/frontend/visibility_multiline_signature_spec.cr)
and [native signature refusal case](../spec/native/project_native_compiler_spec.cr)
cover nullable tuple formals/results without widening downstream support.

Focused coverage: [typed literal shapes](../spec/frontend/typed_array_literal_spec.cr),
[IsA](../spec/frontend/is_a_predicate_spec.cr), and
[NilableCast](../spec/frontend/nilable_cast_spec.cr). Generic expression
falsifiers cover [value slots](../spec/frontend/generic_application_value_composition_spec.cr)
and [control ownership](../spec/frontend/generic_application_control_owner_spec.cr).
The [current parse-only census](BOOTSTRAP_SDD.md#current-parser-capture-2026-10-26)
is a bounded parser capture; it does not establish full source closure,
whole-source AST parity, runtime semantics, native execution, or bootstrap.
Historical tested baseline: `bfa0460`.

Rollback is the atomic parser, validator, source-index, and test change. Changes
to those inputs, the Crystal pin, or source snapshot stale their corresponding
focused and capture evidence and require those checks again. This syntax
contract does not establish type resolution, inference, specialization, macro
expansion, native execution, or bootstrap.

**VERIFIED within parser, source-shape, binding, and consumer-refusal scope:
type-headed collection expressions.** `CustomCollectionLiteral` has ordered
children `[head, brace_body]`: the source-owned head is `Path` or `GenericType`
in child 0 only, and the existing `TupleLiteral` or `NonemptyHashLiteral`
retains ownership of braces and values. The wrapper spans head through body;
only horizontal layout separates the head from the body opener. Validation
checks exact child roles, source geometry, and neutral metadata, delegating
brace contents to the existing body delimiter index. Binding visits the head,
including `typeof` operands, and body values. Semantic/native consumers and
frozen V4/V5 projections remain fail-closed for the whole form; this does not
add value semantics, type inference, container execution, or serialization.
See [array](../spec/frontend/nonempty_array_expression_spec.cr),
[hash](../spec/frontend/nonempty_hash_expression_spec.cr),
[native refusal](../spec/native/nonempty_hash_expression_guard_spec.cr), and
[V4/V5 refusal](../spec/frontend/nonempty_array_candidate_wire_guard_spec.cr)
guards; the [current capture](BOOTSTRAP_SDD.md#current-parser-capture-2026-10-26)
records the bounded source census.

**VERIFIED parser contract — `PointerType` (syntax and source ownership only).**
Each `*` suffix creates a source-faithful unary node with one common-type child;
its span runs from the child start through that exact `*` token. Repeated `*`
and `?` nest in source order;
horizontal trivia may separate the base from a suffix or two suffixes, but LF
and comment-plus-LF do not continue one. Bare `**` splits into two `*` tokens
only in parser-demand type-syntax scopes; `*=` and `**=` retain their compound-
token boundaries. Ordinary expression multiplication remains unchanged,
expression `**` remains outside the grammar, and the public Legacy Lexer
projection is unchanged. Existing owner-slot checks remain required; `as?`
stays limited to Path or NilableType targets. V4/V5 projections reject pointer
trees, and native scalar lowering returns `UnsupportedSyntax` without output.
No type resolution or native execution is admitted. Regressions cover nested
and nullable order, typed arrays, cast/alias/IsA roles, source forgery, wire
refusal, and native refusal in
[`pointer_type_syntax_spec.cr`](../spec/frontend/pointer_type_syntax_spec.cr)
and [`pointer_type_refusal_spec.cr`](../spec/native/pointer_type_refusal_spec.cr).
Refresh the unfiltered pinned suite and source capture when these guards, the
scanner, or the compiler pin changes; roll back parser, scanner, and type
validation together.

## Fixed-size array type suffixes

Status: **VERIFIED within the shared syntax, source-ownership, consumer-guard,
focused-spec, pinned-position, and full-suite scope**. Crystal 1.21.1 admits
`T[N]` in type-owned slots, including the OpenSSL field `key : UInt8[128]`,
FFI parameters/results, and `[] of T` element type positions. The full-suite
and captured-source evidence is recorded in the
[2026-11-07 parser capture](BOOTSTRAP_SDD.md#current-parser-capture-2026-11-07).

The source-faithful representation is the append-only `StaticArrayType` kind
with ordered `[element_type, size_argument]` children and the exact authored
span through `]`. It validates one nonempty bracket argument, child order,
and source-owned trivia without synthesizing a `StaticArray` Path or generic.
Suffixes compose in source order; union suffixes stay arm-local. The size may
be a recursive common type (`U[4]`, `A | B`, or `typeof(...)`) or a signed or
floating numeric literal. Its owner edge authenticates the size subtree while
`NumberLiteral` remains outside ordinary annotation and named-type roles.

The element remains in the ordinary recursive type role. Proc-containing
elements are tree-free `Unsupported` under this slice's explicit owner guard;
Proc sizes retain their existing owner-specific rejection boundary. Pin accepts
parenthesized-Proc array aliases, but the candidate alias owner rejects that
grouped-arrow form before the suffix, so those rows do not establish alias,
FFI, or aggregate Proc-array support. Pin's `sizeof`, `instance_sizeof`,
`alignof`, `instance_alignof`, and `offsetof` size forms also remain explicitly
tree-free `Unsupported` here.

Array type suffixes are confined to TypeParser-owned slots. In value position,
Pin parses `UInt8[128]` as an index `Call`; empty `UInt8[]` is also a Pin
`Call`, not a static-array type, and remains outside this type form. `[] of T`
and `[values] of T` keep their separate literal grammar while their `of` type
child uses the shared type parser. Missing/extra delimiters, extra size
commas, forged source roles, child swaps, numeric values in ordinary type
slots, and Proc authority leaking between element and size remain rejected or
tree-free Unsupported at their established owner boundary. The kind stays
closed to frozen V4/V5 projections, HIR, and native lowering; this syntax
slice adds no type resolution, ABI, inference, execution, or serialization.
Refresh the full pinned suite and source capture if the parser, source-role
guards, captured source, or Crystal pin changes; roll back parser, ownership,
and consumer guards together.

## Shared `typeof` grammar

Status: **VERIFIED within the focused syntax, source-ownership, binding, and
consumer-guard scope**. `typeof(expr, ...)` is one source-authenticated atom in
value and recursive type positions, not an ordinary `Call`. `TypeOfParser`
owns its keyword, delimiters, and nonempty comma-separated operands, and
delegates each operand through the caller's statement/expression context to the
shared `ExpressionParser`; no second expression grammar is introduced.

Operand parsing copies active local bindings: prior locals remain Vars,
assignments affect later operands, and no binding escapes `typeof`.
Source-owned delimiters, operands, and ordering are validated. Runtime
inventories do not turn operand calls into demands, and native consumers refuse
the TypeOf form. Existing bounded type-slot restrictions remain unchanged.
This does not add inference, operand execution, code generation, or bootstrap.

The four focused checks are [parser](../spec/frontend/typeof_spec.cr),
[ownership](../spec/frontend/typeof_ownership_spec.cr),
[inventory](../spec/semantic/typeof_inventory_spec.cr), and
[native guard](../spec/native/typeof_guard_spec.cr). The [current parser
census](BOOTSTRAP_SDD.md#current-parser-capture-2026-10-25) confirms the helper
files parse in the captured source graph.

Rollback removes the TypeOf parser, shared value/type wiring, source/binding
guards, consumer refusals, and focused tests as one change.

Typed nominal IVar initializers are **VERIFIED within the bounded parser,
source/shape, and unfiltered regression scope**: a direct nominal member may
extend `@field : T` with `= expression`, represented as
`TypeDeclaration[InstanceVariable, type, initializer]`. The `=` stays on the
type's line; complete comments/newlines may separate it from the RHS. The
initializer reuses the existing type and `NominalBody` expression grammar and
ambient local bindings; an assignment RHS may bind a following local, while
the IVar target creates none. `Var` property defaults remain under
`NominalProperty` ownership, and declaration-effect Unknowns remain intact.
This admits syntax only; it makes no initializer-order, typechecking,
field-layout, runtime, or native claim. See the
[initializer shape/source spec](../spec/frontend/typed_instance_variable_initializer_spec.cr)
and [current parser capture](BOOTSTRAP_SDD.md#current-parser-capture-2026-10-25).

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

**Nominal constant RHS attached call blocks (VERIFIED within measured syntax, source ownership, and native-refusal scope).** Expression RHSs (leaving the existing direct leading `::Path` route intact) use shared statement parsing with specialized root assignments disabled, admitting existing `do ... end` and brace call-block grammar through nested controls and grouped/suffix composition. Attached block bodies use `ControlBody` inside the fresh constant-RHS binding scope, restoring parameters and locals before following members; existing target/layout/visibility and consumer guards remain. See the [frontend shape/scope spec](../spec/frontend/nominal_constant_expression_spec.cr), [semantic inventory guard](../spec/semantic/nominal_plain_assignment_rhs_inventory_spec.cr), and [native refusal spec](../spec/native/nominal_declaration_guard_spec.cr).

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

**VERIFIED within the measured parser, source-ownership, regression, and
native-refusal scope.** The existing shared brace `CallWithBlock` grammar now
composes inside postfix `if`/`unless` conditions in the measured expression
contexts, including grouped, logical, binary, assignment, and loop positions,
with nested callback bodies and scalar or multi-statement block sequences. A
completed brace or `do/end` `CallWithBlock` also composes as the body of a
postfix control. The control keeps its authored outer slot; its condition
remains in the condition slot and callback statements remain in their own
`Block`. Focused [regressions](../spec/frontend/call_block_postfix_continuation_spec.cr)
exercise the existing owner, binding, separator, and source/parent forgery
guards; this is not a claim that every malformed public tree is covered.
Full-file admission remains `Parser.parse`; structurally authentic fragments
used as `SyntaxTree` roots in focused tests do not establish whole-file
language acceptance. General MethodBody `Var` versus implicit-`Call`
authentication during public tree construction remains incomplete, including
for [ordinary postfix controls](</opt/mldata_ssd/adamas-v2/postfix-do-scope-fence-20261026-01/run02/ordinary_if_control.stdout.raw>);
this is not specific to `CallWithBlock`.

This reuses the shared block grammar and source-authenticated attachment path;
it adds no condition-specific subset or feature-by-owner allowlist. The outer
brace attachment does not authorize a mismatched `do/end` wrapper, and macro
condition policy is unchanged. Native refusal remains in force, with no
runtime or generated artifact claim.

Pin evidence: [AST matrix](</opt/mldata_ssd/adamas-v2/postfix-brace-callblock-pin-20261026-01/stdout.raw>),
[legacy and nested-`do` controls](</opt/mldata_ssd/adamas-v2/if-condition-call-block-probe-20261026-01/legacy-followup-20261026-01/run-summary.json>),
and [corrected scalar-body control](</opt/mldata_ssd/adamas-v2/postfix-brace-callblock-pin-20261026-01/supplement-scalar-corrected/stdout.raw>).
Focused regressions, pinned formatting, the unfiltered suite, and the current
parse-only census are summarized in the [Bootstrap SDD](BOOTSTRAP_SDD.md#current-parser-capture-2026-10-26).
Refresh those checks after parser, owner, source, test, or pinned-tool changes.
Roll back the parser/owner integration, regressions, and this contract together.

## Implicit exception suffixes on `do/end` call blocks

**Implemented, measured syntax, source ownership, and binding support.** Pin
accepts an implicit `rescue`/`else`/`ensure` suffix in a `do...end` call block,
including `rescue error : Fault`, ensure-only, and rescue+else+ensure forms.
Parsing reuses `ExceptionClauseParser.parse_implicit`. The `Block` has one
`ExceptionHandler` body child and owns the exact closing `end`; the handler
owns the protected body and source-ordered clause arms. Source ownership and
binding checks authenticate clause keywords, header/body boundaries, arm
order, and direct block ownership, then preserve callback parameters, loop
scopes, and the owned `RescueArm` binding across protected and clause bodies.
Direct brace-block suffixes remain refused; explicit `begin...end` inside
braces keeps its existing route. This adds no exception runtime, native
lowering, or V4/V5 wire support. See the [Pin probe](</opt/mldata_ssd/adamas-v2/implicit-block-rescue-pin-20261027-01/logs/stdout.raw>),
[frontend regressions](../spec/frontend/common_exception_handler_spec.cr), and
[current parser capture](BOOTSTRAP_SDD.md#current-parser-capture-2026-10-27).
Rollback parser, owner, binding, and regression changes together; refresh the
capture after source or pinned-tool changes.

## Common lib and bodyless FFI declarations

**Bounded contract.** `LibDef[Path, LibBody]` owns only direct, source-ordered
`Annotation`, `EnumDef`, `TypeAlias`, `LibTypeDef`, `LibAggregateDef`,
bodyless `LibFunctionDecl`, and source-owned constant
`Assign[Path, expression]` members. Annotation applications reuse the shared
application and argument parser and remain
ordered `LibBody` siblings; they do not wrap the following declaration. Pin
accepts standalone and trailing applications, same-line repeats,
application-to-EnumDef boundaries (including without intervening whitespace),
and a final application immediately before `end`. LibBody permits
separator-free adjacency when its direct member parser stops at the next
whitelisted member; this does not change other body parsers. The Lib path and
first member require a nonempty complete separator (space, newline, or
semicolon), including same-line forms such as `lib C struct S`.
Annotation definitions inside Lib remain refused, and this admits syntax only,
not annotation semantics. A lib constant uses the ordinary `Assign` tree shape
and is authenticated only as a direct member of the final
`LibBody` of its two-child `LibDef`; visibility wrappers and assignments in
other owner slots remain refused. Its target is a non-absolute constant Path,
including measured qualified paths; a leading `::` is rejected. Its measured
header requires horizontal spacing before `=`, then permits spaces, newlines,
and comments before the expression; semicolons are not admitted in that gap.
Nominal direct and visibility-wrapped constants keep their existing same-line
RHS spacing. This does not imply constant evaluation.

**Admitted bounded slice: direct LibBody macro syntax.** The shared expression
and macro-template parsers admit the six existing forms as ordered direct
`LibBody` members: `MacroExpression`, `MacroOutputExpression`,
`MacroTemplateIf`, `MacroTemplateUnless`, `MacroTemplateFor`, and
`MacroTemplateBegin`. They may appear among the other admitted direct members.
`MacroTemplateFor` uses the shared standalone control route in root statements,
`LibAggregateBody`, and `LibBody`; its authenticated binder, iterable, and body
remain distinct child regions. Nested output and expression markers stay inside
that source-owned body. Macro marker and body source ranges are authenticated,
and a detached `MacroTemplateBody` is refused. Template text remains raw and
unexpanded: text resembling `fun` declarations does not create declarations or
FFI availability/effects. This does not establish ABI correctness, native
lowering, or wire support. The existing macro context inside `EnumDef` remains
separate from direct `LibBody` admission.

`LibTypeDef` owns an ordered `[Path(name), recursive type RHS]` pair and stays
distinct from `TypeAlias` and colon-variable `TypeDeclaration`. A function
declaration has ordered optional `LibExternalName`, `LibFunctionParameters`,
and `LibFunctionResult` children. Parameters preserve the actual `(...)`
span; omitted and explicit-empty `()` remain distinct. Parameter children are
typed
`LibFunctionParameter` nodes followed by at most one `LibFunctionVarargs`
leaf. Parameter names are syntax metadata, not runtime bindings; every
parameter and result has one shared type child. External names preserve the
mapped token/plain-string value and exact source span. No global node metadata
or synthetic bodies, names, or result types are introduced.

An identifier token selects the named FFI parameter form and requires `:`.
Pin represents keyword-valued identifiers as identifier tokens in this
position, so a contextual name such as `out : Bio*` is parsed as one named
`LibFunctionParameter`; this rule is local to FFI parameter headers and does
not widen names in other contexts.

Alias and `LibTypeDef` RHSs, FFI parameter/result slots, and aggregate field
RHSs reuse shared recursive type and Proc-arrow parsing. `LibTypeDef` accepts
measured space, newline, and comment gaps after `type`, its name, and `=`;
semicolons are not header trivia, and alias layout rules remain unchanged.
Direct alias and `LibTypeDef` `ProcType` RHSs use common recursive input types
and optional common output; their input lists may have source-owned
parentheses, while a whole-Proc `GroupedType` wrapper remains refused. The
measured parenthesized input-list form is also admitted in exact FFI
parameter/result and aggregate-field slots; nested type owners do not inherit
that option. Direct aliases retain root/module/Lib tree-shape parity. Alias
lookup, expansion, and type resolution are not implied; `LibTypeDef` adds no
semantic type resolution. Anonymous FFI parameters retain rejection of a bare
`A -> B` type.
Placement is admitted at root and in the measured `module`, `class`, `if`,
call-block, and standalone-Proc contexts. Declarations inside callable
definitions remain refused. `LibBody` rejects visibility wrappers and every
member kind other than a direct `Annotation`, `EnumDef`, `TypeAlias`,
`LibTypeDef`, `LibAggregateDef`, bodyless `LibFunctionDecl`, or source-owned
constant `Assign`.

One per-tree source owner authenticates the exact `lib` path/body/`end` and
ordered direct members; each `fun` validates its header and child roles, while
alias and `LibTypeDef` names and RHSs retain their source-owned child roles.
Keep `FunctionDef` ownership unchanged. The spec detaches a source-owned
`LibTypeDef` and checks the direct-owner diagnostic; its source-matching alias
visibility wrapper is rebuilt with valid reachable order before public
`SyntaxTree.new`. FFI
parameter names do not bind following locals. Call-site inventory treats
`LibDef` as opaque Unknown; native lowering/consumer paths and frozen V4/V5
wire projections reject it. No alias resolution, FFI ABI correctness, or call
execution is implied.

**Admitted bounded slice: Lib C aggregates.** A direct `struct` or `union`
uses a distinct `LibAggregateDef[Path(name), LibAggregateBody]`; its relative
name is one constant segment, `is_struct` matches the source keyword, and
`end_span` owns the closing `end`. A newline may separate the keyword and
name. After the name, the body boundary requires a nonempty space, newline, or
semicolon. `LibAggregateBody` preserves ordered `LibAggregateField` groups,
each shaped as `[Var(name)..., shared recursive type RHS]` with non-overlapping
name and type spans. Keyword field names are accepted after commas; a leading
`end` closes the body, and leading `include` is a struct directive (while
`include : Type` is a union field). Field types reuse the common recursive and
parenthesized-Proc RHS grammar. Six existing macro forms are retained as
direct body syntax: `MacroExpression`, `MacroOutputExpression`, and the
`MacroTemplateIf`, `MacroTemplateUnless`, `MacroTemplateFor`, and
`MacroTemplateBegin` nodes. They remain raw, unexpanded template syntax and do
not create fields; `MacroTemplateFor` uses the same authenticated standalone
control route as root and Lib bodies. Aggregates are direct members of the
final source-owned `LibBody`; fields and struct includes must be direct members
of their
source-owned aggregate body. This does not create nominal `StructDef`
semantics or claim field layout, macro effects, native lowering, or wire
support. The Pin/public differential, focused common-Lib tests, source-capture
gate, and unfiltered suite pass; exact run counts and capture lineage are in the
[current Bootstrap SDD snapshot](BOOTSTRAP_SDD.md#current-parser-capture-2026-11-07).

**Admitted bounded slice: shared enum declarations and values.** Reuse the
enum header/body production in root and nominal-body contexts and enter the same
production for a direct `LibBody` member, preserving the real statement
context, direct final-body owner, and existing callable-scope refusal. An
`EnumMember` may remain a leaf or own one source-authenticated value
expression. Its direct expression tier matches Pin's enum `parse_logical_or`:
bitwise `|`/`^` over `&`, shifts, and arithmetic, not boolean `||`/`&&`,
comparisons/equality, ranges, ternary, or assignment. At publication, reject
those excluded direct roots (`Or`, `And`, `RangeLiteral`, `Ternary`,
assignment kinds, and comparison/equality `CallForm::Operator` nodes), while preserving explicit
receiver calls admitted by the shared expression slice. Numeric-literal
receiver suffixes such as `1.==(2)` remain outside Adamas's current scanner
slice even though Pin accepts them. Prefix `if`/`unless` values require their
authenticated complete source shape; grouped full-expression children rely
on their existing source validators. The Pin differential, source-shaped
ownership guards, capture, and unfiltered suite pass. This does not claim enum
evaluation or runtime/native support; frozen V4/V5 wire projections remain
fail-closed for childful `EnumMember` nodes. Behavioral regressions are in the
[common Lib grammar spec](../spec/frontend/common_lib_grammar_spec.cr); current
integrated evidence is in the [Bootstrap SDD snapshot](BOOTSTRAP_SDD.md#current-parser-capture-2026-11-07).

Enum bodies also admit the six shared macro forms as direct children:
`MacroExpression`, `MacroOutputExpression`, `MacroTemplateIf`,
`MacroTemplateUnless`, `MacroTemplateFor`, and `MacroTemplateBegin`. They use
the shared expression and `MacroTemplateParser` routes with the enclosing
statement context and retain exact source ownership for markers, bodies, and
closing ends. Branch text remains unexpanded `MacroTemplateText`; assignments
inside it do not create `EnumMember` nodes, and no macro branch is evaluated or
flattened into enum members. The control's closing `end` remains distinct from
the enclosing `EnumDef` end. This adds syntax only and does not widen enum
evaluation, native lowering, or frozen wire support.

Enum annotation applications are likewise direct, source-owned `Annotation`
siblings in `EnumBody` order. Consecutive and orphan annotations are retained;
an annotation does not attach implicitly to the following member or method.
The shared annotation parser owns the complete `@[...]` frame, so a missing
`]` cannot borrow the enum's `end`; the enum still requires its own closing
`end`. Pin permits same-line continuation after an annotation, including another
annotation or a member, method, or macro; this does not attach the annotation
to the following child. Bare and valued enum members still require a newline,
semicolon, or the enum's closing `end`, and the existing method/macro separator
policy remains unchanged. Enum header boundaries stay strict. Annotations
remain opaque `UnsupportedDeclarationSyntax` for runtime inventories, with
native consumers refusing their semantics.

Rollback the Common Lib parser, source-owner validators, consumer refusals,
regressions, and this contract update together. Refresh the parser capture
after source or pinned-tool changes.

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

Status: **VERIFIED within the measured parser and source-ownership scope.** A
parenthesized direct or receiver call accepts an adjacent final `&.` block
after a source-ordered positional or named prefix; nested calls use the same
local grammar. Existing CallForms and tree shapes are unchanged: shorthand
calls are `Call` nodes and explicit `do/end` attachment is `CallWithBlock` plus
a separate `Block`. The composition below adds no CallForm or wire kind and
retains authenticated declaration owners and binding replay.

Command-style final-`&.` shorthand is **VERIFIED within the measured
parser, source-ownership, and tree-shape scope**. The parser publishes a final
`ShorthandBlock` on existing `ImplicitArguments` or `ReceiverCommandArguments`,
preserving prefix order, receiver/callee ownership, and distinct nested
implicit receiver placeholders. Separated `&`/`.`, trailing or missing values,
and non-final shorthand remain tree-free refusals.

**VERIFIED composition:** An explicit brace or `do/end` block may belong to a
call inside the shorthand body or to a later suffix call; the same call cannot
own both blocks. Postfix and type-test composition stays bounded to measured
receiver forms: direct `&.is_a?(T)` may take a same-line member suffix, but LF
or CRLF before that suffix remains refused; chained `&.result.is_a?(T)` may
continue across LF or CRLF. The authenticated expression route preserves the
nearest-marker receiver, placeholder, and callback-scope checks and reaches
existing block-binding replay. Shorthand index writes remain refused; this
adds no general semantic, native, or wire support. Pin observations are in the
[composition matrix](</opt/mldata_ssd/adamas-v2/receiver-shorthand-composition-pin-20261026-01/stdout.raw>)
and [IsA line-break matrix](</opt/mldata_ssd/adamas-v2/receiver-shorthand-is-a-linebreak-pin-20261026-01/stdout.raw>);
[shorthand grammar](../spec/frontend/receiver_shorthand_grammar_spec.cr),
[shorthand postfix](../spec/frontend/receiver_shorthand_postfix_spec.cr),
[shorthand block ownership](../spec/frontend/receiver_shorthand_block_ownership_spec.cr),
[CallWithBlock grammar](../spec/frontend/common_call_block_grammar_spec.cr),
[CallWithBlock ownership](../spec/frontend/common_call_block_ownership_spec.cr),
and [brace postfix](../spec/frontend/brace_postfix_expression_spec.cr) specs
cover the composition and its source/slot/scope boundaries.

**Shorthand index reads — VERIFIED within parser/source-ownership scope.**
`&.[i]` and `&.[i]?` reuse the authenticated `IndexRead` and `IndexReadSafe`
forms only along the nearest shorthand marker's receiver spine. Measured
composition includes multiple index arguments, postfix index/method chains,
property-then-index, expression-position wrappers, and nested shorthand;
ordinary index policy is unchanged. Simple and explicit setters
and compound writes through shorthand remain refused. This admits read syntax
only; it does not establish assignment semantics, native lowering, runtime
behavior, or bootstrap. Pin syntax observations are in the [index matrix](</opt/mldata_ssd/adamas-v2/index-shorthand-pin-boundaries-20261026-01/pin.stdout.raw>)
and [tokenization follow-up](</opt/mldata_ssd/adamas-v2/index-shorthand-pin-boundaries-20261026-01/pin-tokenization-followup.stdout.raw>);
current focused and integrated verification is summarized in the
[Bootstrap capture](BOOTSTRAP_SDD.md#current-parser-capture-2026-10-26).

Evidence: [Pin syntax matrix](</opt/mldata_ssd/adamas-v2/command-shorthand-matrix-20261025-01/pin-expanded.stdout.raw>),
[owner-context Pin rows](</opt/mldata_ssd/adamas-v2/command-shorthand-owner-contexts-20261025-01/pin-followup-final.stdout.raw>),
[postfix and explicit-block Pin controls](</opt/mldata_ssd/adamas-v2/command-shorthand-postfix-controls-20261025-01/pin.stdout.raw>),
[grammar spec](../spec/frontend/receiver_shorthand_grammar_spec.cr),
[shape guards](../spec/frontend/receiver_shorthand_shape_guard_spec.cr),
[native refusal spec](../spec/native/receiver_shorthand_guard_spec.cr), and the
[final suite and capture](BOOTSTRAP_SDD.md#current-parser-capture-2026-10-26).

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
syntax classification, not normalized AST parity.

The prior 2,664-test gate, capture counts, raw-digest lists, RED chronology,
cleanup totals and adversary receipts refer to earlier source bytes and remain
in Git history. The current census and source/tool evidence are linked from
[Bootstrap's current parser capture](BOOTSTRAP_SDD.md#current-parser-capture-2026-10-26).
Refresh focused, format, full-suite and capture evidence after relevant parser,
validator, source, fixture, runner or pinned-toolchain changes. This parser
slice does not establish normalized Pin AST parity, general binding, native
execution or S0–S3 bootstrap.

## Common `super` calls

The shared expression grammar admits bare `super` as a childless implicit
`Call`, adjacent `super(...)` as `ParenthesizedDirect`, and measured command
arguments as `ImplicitArguments`. These forms compose in the tested root,
method, control, and Proc positions; macro-name parsing retains its `Var`
interpretation for bare `super`. Parentheses separated from `super` by a gap
do not become a direct-call bridge. Source validation binds each form to its
authored owner and argument spans. This is syntax admission only: it does not
establish superclass lookup, forwarding behavior, dispatch, or native
execution. See the [super syntax SDD](PARENTHESIZED_SUPER_SDD.md),
[super regressions](../spec/frontend/parenthesized_super_spec.cr),
[ownership guards](../spec/frontend/parenthesized_super_ownership_spec.cr), and
[native refusal](../spec/native/parenthesized_super_guard_spec.cr).

## Ordinary `&expr` block arguments

Status: **VERIFIED for the measured parser and source-ownership scope below.**
The public parser admits ordinary `&expr` as a distinct, source-owned
`BlockArgument` wrapper around one expression resolved in the surrounding
lexical scope. This is the final block-argument role, separate from positional
arguments, `NamedArgument` entries, and the existing `ShorthandBlock` used by
`&.`. Direct and receiver calls admit the measured parenthesized and
command-style forms; positional arguments may precede the wrapper, and
named arguments may also precede it in parenthesized calls and measured command
suffixes following the admitted positional-prefix grammar. No positional or
named argument may follow the wrapper. Its single child uses existing
expression and lexical-binding rules without a synthetic scope; this is not
restricted to a known block-variable spelling. Pin's distinctions among bound locals,
implicit calls, instance variables, paths, calls, conditionals, Proc literals,
assignments, and ordinary binary expressions are part of the source-
authentication contract.

Recognize the block-argument role only at the measured call-argument boundary.
Command-call spacing that parses `& handler` as an operator expression remains
an expression; ordinary `mask & flag` is not a block argument. Preserve
parenthesized close/comma boundaries, reject a bare `&`, and keep malformed or
non-final placements tree-free. `&.` remains the separate shorthand form.
An assignment expression inside the wrapper retains ordinary local binding;
Pin shows that its target remains a source-bound local in the following
statement for both parenthesized and command calls.
Pin accepts receiver calls combining `&expr` with an explicit `do`/brace block;
that composed owner shape remains unsupported here until it can be represented
and authenticated as a whole. This is a candidate boundary, not a claim that
Pin rejects the syntax.

The source validator must bind the wrapper to the exact ampersand, operand,
owning call, and final argument position, using the existing lexical binding
rules. The strongest falsifier rehomes, duplicates, or reorders the wrapper,
or changes a source-bound `Var` to an implicit `Call`; validation must reject
the forged tree. Native lowering, HIR, and frozen projections must refuse the
whole unsupported call rather than consume or miscount a partial argument
list. This is parse/source-shape admission only; it claims no block execution
or native support.

Evidence: [38-row Pin AST matrix](</opt/mldata_ssd/adamas-v2/call-block-ampersand-pin-20261026-01/parse-followup.stdout.raw>), [spacing matrix](</opt/mldata_ssd/adamas-v2/call-block-ampersand-pin-20261026-01/spacing-followup/stdout-spacing.raw>), [bounded `super`/assignment Pin rows](</opt/mldata_ssd/adamas-v2/call-block-ampersand-followup-20261026-01/parse.stdout.raw>), [grammar regressions](../spec/frontend/common_call_block_grammar_spec.cr), [ownership forgeries](../spec/frontend/common_call_block_entry_integrity_spec.cr), [native refusal](../spec/native/common_call_block_native_refusal_spec.cr), and [semantic call-shape guards](../spec/semantic/project_callable_index_spec.cr). The full-suite and parse-only capture result is in the [Bootstrap SDD current capture](BOOTSTRAP_SDD.md#current-parser-capture-2026-10-26).

Refresh this contract when call-argument parsing, source ownership/binding, or
HIR/native call-shape consumers change. Roll back the parser, wrapper,
source/consumer guards, tests, and this contract together if whole-call
ownership or refusal no longer holds.

**VERIFIED within the measured parser and source-shape scope.** Direct and
receiver parenthesized calls accept source-ordered positional and named
arguments with a brace or `do/end` block attached to that same Call. Source
validation authenticates the exact CallWithBlock-to-Call/Block owner edge;
nested calls retain their own block ownership. Pin accepted the base64 call and
nested-owner controls in the [AST matrix](</opt/mldata_ssd/adamas-v2/base64-attached-named-pin-20261026-01/stdout.raw>).
Measured direct and receiver command calls also admit named suffixes after the
existing positional-prefix grammar. Pin accepts some
receiver forms combining explicit `&expr` with an attached block, so that
combination remains an open parser gap rather than a syntax-refusal claim.
Malformed named arguments are rejected. The frozen projection rejects a
`CallWithBlock` whose callee Call has named arguments and emits no projected
tree; its existing attached `do/end`-body control remains accepted. This is
parser/source-shape scope only, with no semantic or native claim. Frozen V4/V5
candidate profiles also return `Rejected` without a tree when a command-form
`Call` directly owns a `NamedArgument`; see the
[named-call regressions](../spec/frontend/named_call_arguments_call_block_spec.cr),
[shared CallWithBlock ownership tests](../spec/frontend/common_call_block_ownership_spec.cr),
and [frozen-profile guard](../spec/frontend/named_call_arguments_call_block_profile_matrix_spec.cr).

## Positional `*expr` call arguments

Status: **VERIFIED within pinned syntax, parser/source ownership, binding
replay, and consumer-refusal scope.** `CallArgumentSplat` owns one operand and
its authored `*`; delimiter and argument-role checks authenticate the marker
and operand boundary. Parenthesized and command calls plus bracket-index
read, safe-read, and write argument slots admit repeated splats, positionals
on either side, a trailing named argument, and assignment-expression
operands. In indexed writes, only index arguments admit a splat; the assigned
value remains an ordinary expression.

Pin's spacing distinction is contextual: `foo *items` is a command-call
splat, while `foo * items` and `foo*items` are multiplication. After `a = 1`,
Pin parses `a *2` as a command-call splat, but that bound-local form remains
Unsupported in this slice; in Pin, `a * 2` and `a*2` parse as multiplication.
A gap, newline, or comment after `*`, an empty operand, and a named argument
before a splat are rejected. `**` and annotation-argument splats remain tree-free
Unsupported here. Semantic/native consumers refuse a call containing this
wrapper before treating it as an ordinary scalar argument; frozen V4/V5
projections reject the whole tree.

The strongest falsifier flattens an authored `*` into an ordinary Call child
or moves the wrapper to a receiver or assigned-value role; ownership must
reject each. See the [parser and ownership spec](../spec/frontend/call_argument_splat_spec.cr),
[semantic refusal spec](../spec/semantic/call_argument_splat_guard_spec.cr),
[Pin syntax matrix](</opt/mldata_ssd/adamas-v2/call-argument-splat-20261107-01/pin-matrix/logs/stdout.raw>),
and [current Bootstrap capture](BOOTSTRAP_SDD.md#current-parser-capture-2026-11-07).

## Shared scalar-assignment entry

Status: **VERIFIED within the shared parser and source-binding regression scope**.
Scalar `=` uses `PlainAssignmentParser`; target ownership and RHS policy remain
with their existing callers. Outside a `def`, ordinary `@field = rhs` hides
ambient `Bound` locals while retaining active `Initializing` entries, restores
the outer bindings, and creates no local for the target. Methods/functions keep
their existing behavior. Typed `@field : T = rhs` remains on its separate
ambient `TypeDeclaration` path, including its existing RHS local binding.
The root-local RHS adapter applies only to its current parse invocation;
grouped and MultiAssign RHS do not inherit it. Compound, ClassVariable, and
Path scope rules retain their existing behavior.

The key falsifier is `seed = @field = seed`: completed locals must be hidden
without erasing the active initialization barrier. **DoD:** the pinned focused
binding spec (10 examples) and unfiltered suite (4,210 examples) both passed
with natural rc 0: [focused output](</opt/mldata_ssd/adamas-v2/ivar-assignment-rhs-focus-20261025-Oah6Hu/logs/stdout.raw>),
[full-suite output](</opt/mldata_ssd/adamas-v2/ivar-rhs-scope-final-run-20261025-01/suite/logs/stdout.raw>).
Re-run with the pinned Crystal using:

```sh
python3.12 -I -B -S scripts/test.py --crystal PIN --temp-root SSD -- spec/frontend/instance_variable_assignment_binding_spec.cr
```

Omit the spec path for the unfiltered suite.
Refresh after changes to parser/binding validators, specs, source inputs, or
the pinned compiler. Roll back parser scope and nominal/proc binding replay
together. No runtime or native-execution claim is implied.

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

**Status: VERIFIED within the measured parser, source-ownership, binding,
regression, native-refusal, and selected v12 projection scope.** The admitted
source-only form is `CallForm::ReceiverCommandArguments`, with children
`[receiver, arg0, ...]`; the existing child-role helper keeps child 0 distinct
from positional arguments. Bare and receiver command calls share the ordinary
argument parser and source-tail validation. Parenthesized call rules are
unchanged, and no syntax node or wire schema was added.

The receiver remains the receiver even when its method name matches a local;
argument identifiers still use normal binding resolution. A signed number such
as `-1` belongs to the argument, while `- 1` is subtraction from a zero-argument
call. Newlines after a recognized comma are admitted by the shared argument
layout; missing/trailing arguments remain invalid, and command-call `&.`
shorthand must be final. Postfix if/unless keeps the completed call in its body.

For positional-only calls, block ownership remains syntax-specific: after an
unparenthesized receiver command, a brace block attaches to its final argument
call and direct `do/end` attaches to the receiver call. Parenthesized forms
retain their existing direct block ownership. Source validation authenticates
the receiver member and command extent, including consumed expression ends and
deferred `do` attachment; it rejects source-span or child-role forgeries.
`unparenthesized_command_call?` remains false for a completed receiver-command
call so later signed or splat tokens cannot be absorbed as extra arguments.
Native projection remains whole-node Unsupported.

**Status: IMPLEMENTED; focused parser and source-ownership regressions pass.**
Direct and receiver command calls admit identifier-shaped
named keys after zero or more arguments from the admitted positional-prefix
grammar; quoted keys are outside the measured grammar. Duplicate keys and positional-after-named remain Unsupported;
missing values and trailing commas are Rejected without a tree. Newline and
comment trivia after a comma remain source-authenticated. A final explicit
`&expression` or shorthand `&.` stays in its existing final slot.

An attached block after a direct or receiver command call with a named suffix
belongs to that call. In a named value such as `outer pad: inner do ... end`,
`do/end` belongs to the enclosing call, while `outer pad: inner { ... }` gives
the brace block to the inner call. A nested command with its own arguments and
named suffix can own its following `do/end`. These comma-sensitive owners are
validated from source; named values are not unconditional call boundaries.
The frozen V4/V5 wire profiles refuse the whole projected tree if it contains
a command-form call with direct named arguments. This is a parser/source-shape
claim only; semantic and native support are not established. See
`spec/frontend/command_named_arguments_spec.cr`,
`spec/frontend/command_named_arguments_ownership_spec.cr`, and
`spec/frontend/command_named_arguments_projection_spec.cr`.

The selected WholeAST-v12 projection cannot represent the two measured
transfer-valued `do` rows' nested binary `+` / Operator calls, so those rows are
incomparable rather than mismatches. This is not full Pin parity, source
closure, HIR/native execution, or S1/bootstrap evidence. Current parser-capture
counters and the first remaining diagnostic are kept in [the current capture
section](BOOTSTRAP_SDD.md#current-boundary). Historical
receipts: [Pin argument shapes](</opt/mldata_ssd/adamas-v2/receiver-command-pin-ast-20261023-01/receipt.json>),
[Pin block ownership](</opt/mldata_ssd/adamas-v2/receiver-command-pin-blocks-20261023-01/receipt.json>),
[transfer-tail gate](</opt/mldata_ssd/adamas-v2/common-call-block-gates-20261023-01/receiver-transfer-tail-green-01/result.json>),
and [WholeAST-v12 comparison](</opt/mldata_ssd/adamas-v2/receiver-command-wholeast-366-20261023-01/whole-ast-diff-785b4mwc/receipt.json>).

For a later parser change, retain the focused parser, source-integrity,
binding, and native-refusal checks before the unfiltered suite and canonical
capture. The strongest falsifier is receiver/argument loss or reordering,
child 0 treated as arg0, a changed signed-number or brace/`do` owner, or a
forged source extent passing validation. Risk: **CAUTION**. Roll back only the
receiver-command implementation to `a62c96fd30224da93b0a4d7ad685671101652721`;
retain the earlier postfix MultiAssign change.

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
and named arguments. Measured command-form named receiver suffixes follow the
shared command-call contract above, including `left.~ value: 1`. Frozen V4/V5
candidate profiles return `Rejected` without a tree when a command-form `Call`
directly owns a `NamedArgument`. Binary `~` remains closed;
`=~`/`!~` stay opaque, source-forged named/binary Calls are refused, and
transfer operands remain outside this slice. Existing unary `+`/`-` behavior
is unchanged. Native lowering for complement is not implemented; the native
slice refuses `~1` without producing an artifact. Current integrated parser
verification is summarized in the [bootstrap SDD](BOOTSTRAP_SDD.md#current-parser-capture-2026-10-24).

Receiver equality selector: **VERIFIED** within the focused grammar and
integrated source-preservation scope. The shared receiver postfix parser
admits only the exact `EqualEqual` token spelled `==` as a member selector,
preserving the receiver `Call`, span, and ownership checks; infix equality
remains `CallForm::Operator`. Current integrated verification is summarized
in the [bootstrap SDD](BOOTSTRAP_SDD.md#current-parser-capture-2026-10-24).

Postfix receiver-brace callback composition is covered by the [shared
brace-block attachment contract](#shared-brace-block-expression-attachment)
and [current parser capture](BOOTSTRAP_SDD.md#current-parser-capture-2026-10-26).

**VERIFIED within the measured block-header, source-ownership, binding, and
postfix-condition scope.** Source-authenticated `_` formals are
admitted in brace and `do` blocks, may repeat, and remain in block metadata
without creating readable locals; duplicate ordinary names remain rejected.
`_ = value` uses the existing discard target and adds no binding. Bare `_`
reads, including after assignment, are rejected without a tree using
`InvalidAssignmentTarget`. The measured postfix receiver-brace conditions
also accept `_` through the shared block-header grammar; native execution
remains unsupported. See the [Pin AST rows](</opt/mldata_ssd/adamas-v2/discard-block-parameter-probe-20261025-01/ast-specialized.stdout.raw>),
[block-parameter regressions](../spec/frontend/block_parameter_spec.cr), and
[integrated capture](BOOTSTRAP_SDD.md#current-parser-capture-2026-10-26). Roll
back the metadata/parser and these regressions together.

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

## Command-form Yield

**Contract:** `yield` remains bare when its next expression begins on a later
line. On the same line, a horizontal gap may introduce a nonempty positional
argument list parsed by the shared expression callback; commas, including a
newline after a comma, separate arguments. Tight unary `+node`, `-node`, and
`!ready`, nested calls/type applications, grouping, and represented postfix or
assignment composition use their ordinary expression productions. Preserve
infix `yield - node` / `yield + node`; they are not command arguments. Named,
splat, and with-scope forms remain tree-free `Unsupported` until represented.
The existing `Yield` node keeps the exact keyword in `header_span`, has no
`end_span` for command form, and spans through the final argument's consumed
extent. Source ownership must authenticate the same-line first gap and ordered
comma corridors, so a following-line sibling cannot be grafted as an argument.

The strongest regression is a newline or spaced operator being consumed as a
command argument, or an argument's shared expression tree losing its source
ownership. The focused parser and source-ownership cases are in
[`begin_ensure_yield_spec.cr`](../spec/frontend/begin_ensure_yield_spec.cr).
That focus and the unfiltered pinned suite are the DoD; rollback the
command-argument branch and its focused cases together. This syntax contract
makes no native/runtime support claim.


## Direct nominal-body instance-variable assignment syntax

Status: **VERIFIED on this frozen candidate within shared-assignment parser, source-shape, inventory-barrier, focused, and unfiltered regression scope.** This slice admits direct nominal-body `@ivar = expression` through the shared plain-assignment production. The shared-RHS composition passed the 169-example focused gate and the 4,027-example unfiltered suite recorded below. No scanner or specialized initializer grammar is added.

Adjacent nominal-body command Calls are **VERIFIED** within the parser,
focused-spec, unfiltered-suite, and parse-only-capture scope. The shared path
admits calls such as `def_hash @hash`, arbitrary names with local or
instance-variable arguments, nested/composed arguments, and typed-local
arguments, preserving source-owned names, child order, spans, and binding
replay. Pin represents a typed command argument as `TypeDeclaration(Var,
Path)`; the candidate normalizes it to `TypedLocalDeclaration(Var, Path)`.
Both trees leave the following bare name as an implicit Call after
`emit_value declared_only : Int32`, but as a Var after the grouped form
`emit_value (declared_only : Int32)`. Do not infer a fresh binding from an
unparenthesized typed argument. Trailing-comma command forms remain outside
the slice; diagnostic parity is not claimed. No macro expansion, lowering,
native, or runtime behavior is established. See
[`nominal_command_call_spec.cr`](../spec/frontend/nominal_command_call_spec.cr),
the [focused run](</opt/mldata_ssd/adamas-v2/nominal-command-call-focused-20261025-05/focused.stdout.raw>),
the [typed-target Pin/candidate trees](</opt/mldata_ssd/adamas-v2/nominal-command-typed-target-probe-20261025-01/argv.json>),
and the [final capture](</opt/mldata_ssd/adamas-v2/nominal-command-final-run-20261025-01/capture/logs/stdout.raw>).
Rollback the call admission and focused tests together to pre-slice
`43c76d5`.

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

## Visibility expression and accessor syntax

**VERIFIED within the measured syntax, source-ownership, binding, inventory,
and native-refusal scope.** Crystal's `parse_visibility_modifier` wraps one
`parse_op_assign` operand. Source-owned `private`/`protected` wrappers are
admitted around measured root, nominal, and method expressions, including
calls, literals, plain and compound assignments, typed getters, nominal
property/setter/accessor and method forms, and postfix `if` composition. The
ordinary Call shape is preserved outside the canonical nominal Property role;
typed nominal field wrappers remain outside this slice. Bare modifiers and
string-interior keyword forgeries remain rejected. A visibility-wrapped
getter stays an opaque `UnexpandedHook` to declaration inventory, and native
scalar lowering refuses the wrapper. This adds no visibility enforcement,
accessor typing/generation, or runtime behavior; root assignment syntax does
not establish semantic validity. See the [visibility grammar spec](../spec/frontend/visibility_expression_grammar_spec.cr),
[generic owner guard](../spec/frontend/generic_annotation_owner_guard_spec.cr),
[property owner guard](../spec/frontend/property_nominal_member_guard_spec.cr),
and [current parser capture](BOOTSTRAP_SDD.md#current-parser-capture-2026-11-07).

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

The bounded syntax form is a final bare `&` formal in a receiver-free nominal
method signature, with `)` immediately following it. Its
`MethodBlockParameter` has no name, value, or children; formal and header spans
cover only the ampersand. Trailing commas, later formals, root functions, and
receiver-qualified methods remain outside this form. Existing typed named and
anonymous Proc formals are unchanged.

This is syntax/source-shape admission only; it does not create a Proc type,
binding, forwarding behavior, or native lowering. Current parser-gate and
capture status is recorded in the [bootstrap boundary](BOOTSTRAP_SDD.md#current-parser-capture-2026-10-25).

## Named method splat formal

Status: **VERIFIED within the measured syntax, source-ownership, and binding scope.**

Measured root and nominal method signatures admit typed and untyped named
splats; typed `*@ivar` uses the existing nominal instance-variable parameter
route.
Each is a dedicated `MethodSplatParameter` wrapping one existing
`MethodParameter` or `InstanceVariableParameter`. The wrapper owns the authored
`*`; the child retains its name, restriction, and binding shape. Following
formals remain distinct, and required-after-default ordering resets after a
named splat. This is separate from the bare `MethodKeywordSeparator` and macro
`MacroSplatParameter` productions.

Splat defaults, external aliases, duplicate named splats, and a bare separator
after a named splat are rejected; `**` is tree-free `Unsupported`. These facts
do not imply vararg execution or general overload selection. Native lowering
and frozen V4/V5 candidate projections refuse the whole tree rather than
dropping the splat marker.

## Receiver-qualified typed method block formal

Status: **VERIFIED within the measured parser and source-ownership scope.**
A final named or anonymous typed `MethodBlockParameter` is admitted on the
existing receiver-free nominal and direct-`self` nominal method routes,
including private/protected wrappers and module owners. Method-name and
receiver admission policies are unchanged.

Without `->`, the formal owns one common-type restriction. With `->`, it owns
one `ProcType` containing ordered inputs, the exact arrow, and an optional
output distinct from the method result. Input/output restrictions reuse the
recursive `TypeParser`: relative/qualified/absolute Paths, generic, grouped,
nilable, union, `self`, `typeof`, and generic `Proc(...)` forms. Formal metadata,
ampersand/colon/arrow/comma spans, and the direct owner chain remain
source-authenticated; bound `TypeOf` reads must match earlier formal bindings.

**Wildcard common type atom — VERIFIED within parser/source-ownership scope.**
An exact `_` is a `WildcardType` leaf in method restrictions/results, aliases,
recursive generic/union/tuple/nullable/pointer types, Proc inputs and outputs,
typed block restrictions, FFI arguments/results, and instance fields. For
`_?`, source ownership authenticates the whole code token and requires the
matching `NilableType` wrapper to own its suffix; the wildcard cannot stand
alone over the `_` prefix. Quoted and comment text cannot authorize the leaf.
Pin also parses `_` as a root expression, but this slice does not widen value
expression grammar. `typeof(value) -> _` parses in Pin but fails its semantic
check. Semantic wildcard propagation and runtime behavior remain unimplemented.

Pin represents the block formal as `Def.block_arg: Arg`, with arrow
`ProcNotation` and final `Underscore` output; nilable types become a Union with
global `Nil`. Candidate validation follows source shape rather than requiring
identical AST layout. Evidence: [typed receiver/layout rows](</opt/mldata_ssd/adamas-v2/receiver-qualified-typed-block-pin-20261026-01/stdout-visibility-followup.raw>), [no-arrow restrictions](</opt/mldata_ssd/adamas-v2/method-block-alias-pin-20261026-01/stdout.raw>),
[wildcard AST rows](</opt/mldata_ssd/adamas-v2/proc-wildcard-output-pin-20261026-01/stdout.raw>), [wildcard compiler checks](</opt/mldata_ssd/adamas-v2/proc-wildcard-output-pin-20261026-01/semantic/compile.raw>), [common wildcard forms](</opt/mldata_ssd/adamas-v2/wildcard-type-grammar-20261107-01/pin-02/logs/stdout.raw>), and [combined type composition](</opt/mldata_ssd/adamas-v2/wildcard-type-grammar-20261107-01/pin-03/logs/stdout.raw>).

The [recursive type grammar spec](../spec/frontend/compositional_type_grammar_spec.cr)
and [common Lib spec](../spec/frontend/common_lib_grammar_spec.cr) cover mixed
type-owner composition; the [typed formal spec](../spec/frontend/typed_method_block_parameter_spec.cr)
and [receiver spec](../spec/frontend/receiver_method_block_parameter_spec.cr)
check binding, source metadata, exact underscore extent/payload, and forged
input/output/result roles. Closing-header layout remains the measured
horizontal/LF subset; Pin's comments and CRLF acceptance do not widen it.
Bare receiver-qualified `&`, defaults, typed `&` on top-level functions or
abstract `self` signatures, and nested-arrow notation remain outside this
slice. HIR/native refusal guards remain; this admits no closure conversion or
Proc execution. Refresh parser/capture claims after source or Pin changes;
the current aggregate is in the [bootstrap boundary](BOOTSTRAP_SDD.md#current-parser-capture-2026-10-26).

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

## Annotation syntax (bounded parser frontier)

Status: **VERIFIED within the measured parser, source-ownership, and refusal
scope.** `@[Path]` is an expression atom with relative, qualified, and global
paths, optional parentheses, positional and named expression arguments, and
measured multiline/trailing-comma forms and postfix composition. It is a
sibling node before a following declaration; it does not attach implicitly to
that method. Empty `annotation Path ... end` declarations admit the measured
root, nominal, `if`-body, assignment-value, and macro-default/output positions.
`@ivar` and `@@classvar` routing is unchanged.

Pin accepts whitespace-separated positional arguments, including a positional
argument followed by the first named argument. Once named arguments begin,
commas are required between them; a trailing comma is admitted. The measured
`true ? foo: 2` form is a positional ternary expression, not a named argument.
Pin rejects nonempty annotation declaration bodies and declarations inside an
actual callable `def`/`fun`, including the measured macro expression nested in
a `def`; the candidate returns explicit `Unsupported` with no tree for these
forms. `MacroDef` syntax alone does not create callable scope. Pin-valid formal
annotations likewise remain explicit candidate `Unsupported` with no tree.

`Annotation` is `[Path, positional expressions..., NamedArgument...]`;
`AnnotationDef` is `[Path]` with its exact closing span. Shared lexical source
facts authenticate the opener, closer, declaration pair, and argument roles.
Argument expressions retain parser binding effects. Runtime inventories treat
the whole annotation as opaque `UnsupportedDeclarationSyntax`; native
consumers refuse unmodeled annotation effects. No annotation meaning, type
effect, or native support is implied.

Focused DoD: run
`scripts/test.py --crystal "$PIN" --temp-root "$OWNED_SSD_RUN" -- spec/frontend/annotation_spec.cr spec/frontend/annotation_ownership_spec.cr spec/semantic/annotation_inventory_spec.cr spec/native/annotation_guard_spec.cr`;
the pinned run passed 18 examples. The unfiltered suite, formatter, preservation,
and input-identity requirements are defined in the shared [Current parser
capture](BOOTSTRAP_SDD.md#current-parser-capture-2026-10-25) gate.
The strongest falsifier rebases a bare annotation tree onto identical bytes in
a comment/string or borrows a closing `]`/`end` across adjacent code; the
source guard must reject it. Rollback removes annotation dispatch, nodes,
source ownership, and focused specs together, restoring explicit
`Unsupported`. Historical initial paired evidence: [Pin output](</opt/mldata_ssd/adamas-v2/annotation-frontier-20261025-61f3c8/pin.stdout>)
and [candidate RED](</opt/mldata_ssd/adamas-v2/annotation-frontier-20261025-61f3c8/candidate.stdout>).

## Tuple-pattern conditions in Case

**Status: Implemented.** A direct tuple-pattern `when` condition is admitted
under a subject-bearing `case` only when the subject is a direct
`TupleLiteral` and the pattern has matching arity. `TuplePattern` contains an
ordered flat list of expression slots and exact `WildcardPattern` leaves; at
least one wildcard is required. A wildcard is valid only as a direct
tuple-pattern child, and a tuple pattern only as a direct `WhenHeader`
condition. No pattern node enters ordinary value grammar.

The case-header tuple profile applies to wildcard patterns and direct
no-wildcard `TupleLiteral` conditions under a direct tuple subject; it
authenticates braces, commas, child order and source spans. Newlines are
allowed after the opening brace and after commas, but not before a comma or the
closing brace; trailing commas are refused. Ordinary tuple values retain their
existing delimiter policy.

Standalone `_`, variable or grouped tuple subjects, grouped conditions,
nested wildcard tuples, exhaustive `in`, and pattern nodes in ordinary value
positions remain refused. Parser acceptance does not implement matching
semantics. Frozen V4/V5 projections and native consumers remain closed. See
the [functional spec](../spec/frontend/case_pattern_discard_spec.cr), the
[ownership spec](../spec/frontend/case_pattern_ownership_spec.cr), and the
[Bootstrap SDD](BOOTSTRAP_SDD.md#current-parser-capture-2026-10-27) for the
current suite and capture result.

## Recursive parenthesized block formals

**Status: VERIFIED within pinned parser, ownership, regression-suite, and
parse-only capture scope.** The shared brace and `do/end` block-formal grammar
admits recursive parenthesized unpacking. Each formal is represented by one
recursive tagged `BlockParameterMetadata` tree; named bindings are derived
from named leaves, while `_` is nonbinding. Do not cache a flattened name list
or reuse Case `TuplePattern`.

The [Pin AST receipt](</opt/mldata_ssd/adamas-v2/block-param-destructure-oracle-20261027-02/ast_fields.stdout.raw>) covers simple and nested groups, nonbinding `_`, one-element groups, nested trailing commas, LF/comments after `(`, and LF before a comma or `)`. Duplicate named leaves across the full tree and empty groups reject. Splat, typed, and default formals remain unsupported.

Authenticate the complete pipe header and each group's and leaf's exact span,
delimiter, order, and source gaps before binding names. Preserve existing block
scope creation, captures, and restoration; keep recursion within the parser's
existing resource budget.

Frozen V4/V5 projections reject the whole tree when unpack metadata is
present, before reading leaf fields or serializing. Native and HIR execution
remain unsupported. See the [functional spec](../spec/frontend/block_parameter_destructure_spec.cr),
[ownership spec](../spec/frontend/block_parameter_destructure_ownership_spec.cr),
[projection spec](../spec/frontend/block_parameter_destructure_projection_spec.cr),
and [current Bootstrap capture](BOOTSTRAP_SDD.md#current-parser-capture-2026-10-27).
Full-suite and capture results belong in the Bootstrap section. Rollback removes
unpack parsing, metadata ownership, and binding changes together.

## Regex literal expressions

**Status: Implemented and measured for syntax/source ownership.** `RegexLiteral`
is an ordinary expression kind. Its span covers the delimiter pair and option
suffix; `regex_options : String?` is present only on this kind and preserves the
exact authored sequence of lowercase `i`, `m`, and `x` flags (`""` means none).
Ordered direct children are nonempty `StringInterpolationText` and
`StringInterpolationExpression` pieces covering the pattern interior; an empty
pattern has no children.

One source-owned path must admit slash literals and `%r` literals, including
Pin's paired `%r` delimiters `()`, `[]`, `{}`, and `<>`, plus the symmetric
`|...|` form; paired delimiters nest and use existing interpolation framing.
An unescaped slash closes a slash literal even inside a character class.
Slash-vs-operator classification follows scanner operand context, not
adjacency: `/`, `//`, and `/=` remain operators where Pin classifies them as
such, while regex forms such as `/=x/` and operand-context `//` remain literals.

Keep raw source spans separate from Pin's decoded pattern: remove a backslash
only before `/` or ASCII whitespace, and preserve it before other characters.
Source validation requires one complete `regex` atom with the exact root span,
delimiter pair, flag suffix, and ordered contiguous interpolation/text
children. It must reject lookalikes in comments, quoted strings, raw template
text, or division operands. Static pattern engine validity is unresolved here:
structural completion does not validate `Regex.error?` or establish runtime
engine parity, and this syntax node does not authorize regex execution.

For an ambiguous slash regex in a receiverless command argument, exact atom
framing is not precedence authority: the existing binding validators must
prove that receiverless call head is unbound, and command-argument source
geometry must reject Pin's `//`, `/=`, and slash-followed-whitespace
boundaries. Receiver-command arguments do not require that unbound-head proof.

Legacy Lexer, frozen V4/V5 projections, and native lowering remain closed to the
appended kind. Other percent-literal forms and broader contextual-symbol
classification remain outside this admission. Ownership, cursor, projection,
and interpolation guards are covered by the [regex specs](../spec/frontend/regex_literal_spec.cr),
[cursor spec](../spec/frontend/regex_literal_cursor_spec.cr),
[ownership spec](../spec/frontend/regex_literal_ownership_spec.cr), and
[projection spec](../spec/frontend/regex_literal_projection_spec.cr). Pin AST,
option, escape, delimiter, and interpolation measurements are in the
[AST/options receipt](</opt/mldata_ssd/adamas-v2/regex-literal-20261027-ast-02/stdout.raw>) and [paired-delimiter/interpolation receipt](</opt/mldata_ssd/adamas-v2/regex-literal-20261027-ast-08/stdout.raw>). Full-suite and capture results are kept in the [current Bootstrap capture](BOOTSTRAP_SDD.md#current-parser-capture-2026-10-27).

## Command-form symbol arguments

**Status: VERIFIED within command-symbol parsing and source-ownership scope.**
Shared command-call parsing admits a bare ASCII `:identifier` as a
`SymbolLiteral` first argument after horizontal separation in the measured
root, receiver, nested, bound, initializing, and formal-parameter calls;
existing named suffixes compose. One terminal `?`, `!`, or `=` is part of the
symbol value and source span in these positions. `==` and `!=` remain distinct
comparison operators after a symbol, including `:name?==:other`, and ternary
separators remain separate. A first command argument such as `:name=` also
retains following named arguments. `check:foo` and newline-separated symbols
remain outside the command argument.

Nominal-body calls use the same symbol and named-argument children, including
`delegate :flush, :tty?, :pos, :pos=, :seek, to: @io`; no delegate-specific
grammar is added.

The [command-symbol argument spec](../spec/frontend/command_symbol_argument_spec.cr)
and [symbol source-guard spec](../spec/frontend/symbol_literal_guard_spec.cr)
cover exact spelling/span ownership, suffix/operator composition, command
argument ordering, and malformed/truncated source controls. Quoted,
operator-shaped, and Unicode symbol spellings remain outside this admission;
valid global calls such as `::raise(...)` remain tree-free `Unsupported`, while
absolute constant `Path`s and malformed `::` forms retain their existing
routes. This adds no general symbol classification or execution support.
