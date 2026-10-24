# Common Exception Handler Grammar

Current candidate status: **VERIFIED within the bounded common Begin syntax,
source-ownership, Proc-binding, and regression scope.** Root-audited retry02
passed 3,746 examples with zero failures, errors, or pending; the exact 22-file
format check also passed. The own-source capture remains Rejected/NotReady.
The bound receipts and input lineage are recorded below. This does not establish
exception runtime semantics, native lowering, public-wire admission, or
bootstrap capability.

## Problem and factual anchor

At `619354040ed7e39117a16b22e2cba9e58ce669b6`, explicit begin/rescue and
begin/ensure use separate bounded parsers. Nominal methods and typed top-level
functions stop their bodies only at `end`; method-tail exception clauses are
not a shared grammar stage. The existing public-parser baseline captured 24
inputs: two nominal control inputs were Complete and 22 bare top-level
definitions were Unsupported at their function headers. Those 22 outcomes do
not measure whether the candidate reached a handler.

Baseline receipt:
`/opt/mldata_ssd/adamas-v2/common-method-rescue-candidate-baseline-20261022-01/receipt.json`,
SHA-256 `6c3571837a84209d08b92ab019c2f9ba4aa5f5e3e3fcf2a1d9c69e4f83f5ab9f`.
The baseline has exact source bytes, public diagnostics and trees, stable
204-file compiler input maps, bounded build/parse stages, and removed runtime
roots. It is an observation, not a Pin-equivalence result.

Two measured Crystal 1.21.1 Pin packets establish rescue header forms, clause
order, empty and multiple-statement bodies, and implicit versus explicit
handler topology. Their receipt hashes are
`e360a7b93381db9d12df7e47a4f0a5929d0852f3c9ab73b10771100fdfc18f83`
and `ce006580e612245066bf2dc3c7305b11c52f3b4f35ef87318d08006048fd6755`,
under `common-method-rescue-pin-20261022-01` and
`common-method-rescue-pin-controls-20261022-01` in the same external scratch
root. Bare top-level `def recover` remains a separate unsupported header form.
The later nominal/typed/nested packet measured 19 exact inputs: 15 ASTs and
four syntax errors. It includes nested if/else followed by outer clauses,
nested explicit handlers followed by outer rescue, empty protected/ensure
bodies, and binder-only catch-all ordering. Its receipt is
`common-method-rescue-pin-nominal-20261022-02/receipt.json`, SHA-256
`46a98d86144a593b492e005d5c1b5fd5eecd076544ea88947fde26534e4295e1`.
The independent root audit, SHA-256
`0e2618df9385ba23ed85ae005f0f2af4d088f59f4053693c12ac2cf2a1dcbc97`,
checked 37 live input/log files, fixture association, raw tree inventories and
summary counts, syntax-error byte anchors, process groups, and runtime cleanup.
These are Pin observations; candidate projection agreement is still pending.

The four-case callback packet directly measured the existing Return-only
restriction. Both an explicit handler in a do-block assignment with `return`
and its one-token `worker` variant produced ASTs with the same
ClassDef/Def/Call/Block/Assign/ExceptionHandler owner chain. A nominal rescue
body calling `raises error` also produced an AST. A separate Return/comment/
standalone-unless input was a syntax error at EOF byte 170, requiring another
`end`. Receipt: `common-method-rescue-pin-callback-20261022-01/receipt.json`,
SHA-256 `8c8d4f0b673900097fec18b05505324cc2d7c7814f08a5fe21dbbb59d47a8521`.
Root audit SHA-256
`d4ec03ce8f557b00e323e1993bdb7343c6cb002aa9f08bf799cdc9de4a26d065`
rechecked 22 input/log files, tree topology, and runtime cleanup. These
observations justify removing the special Return-only rescue body grammar;
the common expression and statement grammar continues to own body contents.

A six-case rescue-type packet separates syntax errors from valid unsupported
types. Crystal rejects lowercase `nil`, `typeof(1)`, `self`, and
`Fault | typeof(1)` in the measured rescue headers. It accepts
`Fault::Primary | Nil` as two ordered Paths and `Fault(Int32)` as a Generic.
The candidate admits the Path union and keeps the Generic Unsupported.
Receipt: `common-exception-handler-rescue-types-pin-20261022-01/receipt.json`,
SHA-256 `cf57cdc8544a2975846daaa6091069fa0a9d3ca9b99faa5f24bb19ee02b681ba`.
The root audit, SHA-256
`573fd3f4a9cb2cd17c21a376302640fb4e5750116026640ea5ee290531385950`,
checked 24 live input/log files, source association, ordered AST topology,
error tokens and byte anchors, absent owned process groups, and cleanup.
This is a syntax and AST observation, not type-checking or runtime evidence.

The exact five public boundary inputs were also parsed by the Pin. First-atom
`typeof(1)`, first-atom `self`, and `Fault | typeof(1)` are syntax errors;
`Fault(Int32)` and a protected call with a do-block have ASTs. The latter has
the complete ClassDef/Def/ExceptionHandler/Call/Block owner chain and a typed
rescue returning its binder. The candidate currently returns tree-free
Unsupported for the first two inputs before its rescue type parser is reached,
Rejected for the malformed union tail, Unsupported for the Generic, and
Complete for the protected block. These status distinctions follow the
existing lexical frontier and do not claim identical error locations.
Receipt: `common-exception-handler-boundary-pin-20261022-01/receipt.json`,
SHA-256 `345e703d6bcb1837704c19ea25fe4b33bd7a80be2be8def814ff198ba7720069`.
Root audit SHA-256
`2a40416c8aa55d173d4971096c232401190b7c731db3a3238b79479138825ac1`
checked 23 live input/log files, full observed topology, error anchors,
process-group absence and runtime cleanup. The public candidate observation
is `common-exception-handler-boundary-observation-20261022-02/result.json`,
SHA-256 `8a2695ea92525e93c2b1e692f4cf6e4add705658324503c76f94e62cab8a6100`.

## Representation

Append `ExceptionHandler`, `ExceptionElseArm`, and `ExceptionEnsureArm` enum
values. Preserve all existing ordinals. The parser emits one common handler
representation for explicit begin handlers and implicit definition tails;
legacy BeginRescue/BeginEnsure values confer no new authority.

- Handler children are source-ordered: protected body, zero or more
  `RescueArm`, optional `ExceptionElseArm`, optional `ExceptionEnsureArm`.
  At least one rescue or ensure is required.
- Each rescue has an optional `RescueTypeList`, an optional binder represented
  by exact `name`/`name_span`, and one body. Supported headers are catch-all,
  typed-only, binder-only, and binder plus typed union. Type paths retain their
  own source order. Generic rescue type applications remain outside this
  measured Path frontier and must return Unsupported rather than a syntax
  rejection. No mandatory typed binder is imposed on the shared form.
- Else and ensure wrappers own their keyword header and one body. Separate
  wrapper kinds preserve the stricter legacy EnsureArm contract.
- Multiple statements use the existing Expressions wrapper. An empty body is
  a zero-width Nop at a defined local source boundary; it cannot absorb a
  keyword, delimiter, or another clause. Candidate empty-body anchors are not
  claims about Pin Nop source locations, which are absent.
- Explicit handlers have exact `begin` header and owned `end` metadata.
  Implicit handlers have neither. An implicit handler is the sole direct child
  of a MethodBody or FunctionBody and ends at the start of its enclosing
  definition's closing `end`; the definition is the sole delimiter owner.
  This candidate span convention is not Pin source-location parity.

## Common parsing stage

`ExceptionClauseParser` is the sole rescue/else/ensure suffix grammar. It
receives an already collected protected body and reads ordered clauses at the
current body depth. Its suffix loop leaves the closing `end` for the explicit
begin or definition adapter. It does not
branch on a method name, fixture, parser mode, or an owner-pair allowlist.
Consolidate replaced begin/rescue/ensure grammar and source authority instead
of layering a complete new parser/validator stack over the old implementation.
Reserved legacy enum ordinals do not require a duplicate emitted grammar.

Explicit-begin, nominal-method, and existing typed-function body adapters use
that parser and retain their own delimiter and statement-context handling.
StatementBodyParser provides shared same-depth stopping at rescue/else/ensure/end;
nested constructs consume their own clauses and terminators first. Do not
duplicate the suffix loop in each body adapter. Do not widen the unrelated
top-level function header grammar.

The earlier positional entry routes are historical. In the current candidate,
`begin` enters through ordinary `parse_primary`; the caller's actual statement
context and continuation govern body parsing. Binding replay and independent
yield/loop-transfer checks remain in force and do not select a separate
exception grammar.

## Begin as a common expression atom

The root-audited retry02 format and full-suite gates passed on the bound
22-file candidate: 3,746 examples with zero failures, errors, or pending. The
earlier failed full-01 remains an immutable historical attempt; its four
failures were stale test expectations corrected in the retry. The parser-status
observation below is dated 2026-10-23.

The current candidate continuation routes `begin` as an ordinary `parse_primary`
atom. It delegates body collection to `StatementBodyParser` and clause parsing
to `ExceptionClauseParser`, passing the caller's actual statement context and
continuation. With no rescue or ensure clause it emits the appended
`BeginExpression`; with rescue or ensure it emits the existing
`ExceptionHandler` representation. The surrounding expression parser resumes
at the authenticated consumed end. Source validation reconciles the exact
`begin`, rescue/else/ensure, and `end` intervals with body scope, child spans,
and ownership. Proc contexts keep the common expression-parent owner walk and
existing binding checks. Absolute `::` receiver paths reuse `PathParser`.

Pair05 is a parser-status observation only. It contains 30 rows: 22
`Complete` / Pin-accepted, 6 `Unsupported` / Pin-accepted, and 2 `Rejected` /
Pin-syntax-error, with zero probe or contract errors. The packet's result is
`/opt/mldata_ssd/adamas-v2/common-begin-expression-grammar-20261023-01/run-pair-05/result.json`
(SHA-256 `aea5f71807b6c42dca7536fbebbae6bf7a2bcb77c49ae0d7fc64aee58f408303`);
its stdout SHA-256 is
`90038171a59d677ff09489f16fc57fafedf23c8cc55b8c8f54c7bff04901bfe2`.
This agent-produced probe was independently inspected by root; it is not a
whole-AST comparison or a separate root-audit receipt. It used a 250-input
manifest (`9143a8208a7e204e5feae018a6960306571e7d27e77c28df3c3d15295101923e`),
a 234-source map (`ea23ba78375f27992469c790c539a5d97b5e1a074f4c183a0ec62a363499232c`),
and pinned Crystal 1.21.1 binary SHA-256
`0fbbf5525be2735361d085caddab74fb4bf81d64f76eb99d9d137ff106dcb3b8`.

M's focused native call-graph suite passed 17 examples. Two qualified
static-call cases assert the `VALUE22` result; the remaining examples are other
graph checks, not `VALUE22` observations. The frozen output log is
`/opt/mldata_ssd/adamas-v2/common-project-call-graph-20261024-absolute-receiver-impl-01/focus-native-01/native-focus.log`
(SHA-256 `03854d1d2c070f6fe1509c5d76f91be0ff9c1b5149abd72eb60570aeb75a5a4f`).
This tests qualified static-call graph behavior, not Begin parsing or
execution.

The measured Proc refusal controls are narrow: Begin/handler on an OpAssign
RHS and on an instance-variable assignment RHS inside a typed Proc, a
named-argument call in a rescue arm, and the tested zero-parameter `-> {}`
forms remain `Unsupported`. A four-row Pin comparison accepted all four
Proc-placement sources. Candidate root-level ordinary and Begin bodies were
`Complete`; both method-body variants were `Unsupported` with the existing
`ProcLiteral is outside an admitted expression owner` diagnostic. This
identifies the current method-body Proc owner boundary, not a Begin-specific
failure. Do not generalize these controls to every instance-variable
expression, every rescue-arm call, or all untyped Proc forms. The result is
`/opt/mldata_ssd/adamas-v2/common-proc-method-placement-discriminator-20261024-02/run-02/result.json`
(SHA-256 `90aee4dce3a3746e0df191927400b244059197083bf5a3a6544e4d07491dbe2f`);
stdout SHA-256 is `b3995deb3ef7d3f40695fa822793218ca06d663dc7e9c0c9446defd41480ecc1`.

The isolated P Focus-08 passed 159 examples with no failures, errors, or
pending on an earlier `14afd94`-based mirror; it is not an integrated root focus
(receipt SHA-256 `de4f9cc33cb7e5a2ecac5387d63ca4f6081eefce09bd64dffc4b72a254adbaa7`).
The integrated checks used filtered base revision
`be205c815fe6275b689d20e0bf2bf3938eefa909`, base manifest SHA-256
`07216d35e5037ec21b9f4079d5400ca5c486d1dbe81bae565c56477c877fbfa3` (2,596
inputs), effective manifest SHA-256
`ec704bf985d494d7bcd3817e7daf94bebeb0f5410045fdb39af39228aaa42db5`, and
source-overlay map SHA-256
`30b0eaf1726de5ca82325ee712a831e8e1bd045cd8d21a9a672073dd0992820a` (22
`.cr` overlays), in
`/opt/mldata_ssd/adamas-v2/common-begin-proc-root-validation-20261024-02`.
The exact 22-file format check passed in 1.526 seconds; its receipt SHA-256 is
`526c296a7504685a485a4f49eae256e26c2c86c81bc8a75f17ec265626b0252f`. The
root-run full retry passed 3,746 examples with zero failures, errors, or
pending in 147.695 seconds. Its [receipt](/opt/mldata_ssd/adamas-v2/common-begin-proc-root-validation-20261024-02/runs/full-01/receipt.json)
SHA-256 is `34ac967a2bb4348560396a3657ac17eb90fdbbbfc2920c9cd209e8619c6ade5e`;
stdout SHA-256 is `395543e515e47a738b855e0327ce2f16370135833c125cc54f834bf79b6bfef0`
and stderr SHA-256 is `eacab51aeb3bc21eb97c248adb99add3bae5c58b90188d069c466d20ac8f5300`.
Root audited the exact input map, pinned compiler, logs, process cleanup, and
private-runtime removal; review is ROBUST within this bounded scope.

The earlier full attempt in packet `common-begin-proc-root-validation-20261024-01`
remains an immutable failure record: four stale test expectations (one
`common_exception_handler` typeof expectation and three
`assignment_entry_grammar` position/diagnostic expectations). The retry updates
those test expectations against the measured Pin boundary. Roll back this
continuation to the `be205c8` base without disturbing earlier committed work.
Refresh these checks if parser, source-owner/binding, specs or fixtures, pinned
compiler, or the bound input map changes. This slice establishes neither
whole-AST parity, general exception semantics, source closure, nor S1/bootstrap
capability.

## Source ownership and highest-risk failure

The strongest failure is a plausible handler that borrows a nested clause or
`end`, or obtains keyword spelling from a comment or literal. Use the existing
framed code-token inventory; extend its keyword facts with `else`. Do not add a
second source scanner or copy the whole source into each validator.
Retain the existing lexical scope identity on those shared facts: a flat union
of root and interpolation keywords cannot establish one handler's code scope.
All boundary tokens for one handler must belong to its owning code scope.

Local shapes authenticate exact keyword/header/type/binder spans. Tree ownership
requires one parent per node, source-ordered non-overlapping children, complete
trivia/separator gaps between represented handler regions, and the exact direct
body-to-definition relationship for an implicit handler. Nested constructs retain
their own delimiter checks. A keyword occurrence alone does not establish its
owner. Duplicate, swapped, orphaned, or donated clause headers must fail closed.

Every definition body remains at or before the start of the parent closing
token. A sole implicit handler ends exactly at that start; it never absorbs
the token. MethodDef already provides `end_span`. FunctionDef currently does
not: derive its final three-byte candidate terminator only when the shared
code-token inventory authenticates that exact `end` and ownership geometry.
If that cannot be established safely, use explicit delimiter metadata rather
than relaxing the ordinary body bound. A FunctionBody containing an implicit
handler must match that sole child's span. This replaces the earlier
through-token proposal and avoids a special containment exception for implicit
handlers.

## Frontier and rejection policy

Admit the measured header forms and clause ordering through the shared stage,
with empty/multiple-statement bodies and nested constructs supported by their
existing parsers. Admit added nominal/typed/nested fixture expectations only
after their actual Pin capture. Reject established-invalid ordering: catch-all
must be last and unique, else requires rescue, else is unique, and rescue cannot
follow ensure. Malformed established headers and forged trees remain rejected.
An arm without a type list is catch-all even when it binds a name; binder-only
rescue therefore obeys the same last-and-unique rule.
Valid surrounding grammar outside the implemented frontier stays Unsupported
with no public tree; do not turn a valid Crystal input into a syntax rejection
merely because its surrounding grammar is unavailable.

Native lowering must retain typed UnsupportedSyntax with no scalar/program IR
for the new handlers. Public schema drift was already fail-closed before this
slice; do not refresh schemas or infer public-wire/bootstrap readiness here.

## Verification, rollback, and decay

Risk: CAUTION, because grammar, binder replay, and immutable-tree authority
change together. Rollback is the single coherent handler commit and its directly
related tests/docs; preserve unrelated work and existing enum ordinals.

The implementation was checked against this DoD:

1. Focused `crystal spec spec/frontend/common_exception_handler_spec.cr`
   and `spec/native/exception_handler_guard_spec.cr`, plus existing begin/rescue,
   begin/ensure, Proc, binder, and interpolation guard suites, pass with no
   failures or pending new capability cases.
2. Measured Pin/candidate whole-root projections compare handler form, ordered
   bodies/clauses, type paths, binder and reference classification. Any omitted
   fields or spans must be stated; a structural subset is not full-AST parity.
3. Forged nested end/header donation, literal/comment decoys, duplicate/orphan
   clauses, ordinary-body end inflation, and empty-body anchor mutations fail.
4. Full pinned `crystal spec` and formatting checks pass. A fresh source capture
   explains roster changes and has no unrelated former-Complete loss against
   the range baseline of 190 units: 53 Complete, 137 Unsupported, zero Rejected.
5. All build/cache/temp roots remain on the external SSD and owned runtime
   artifacts are removed after evidence capture.

Evidence is scoped to the tested source map, pinned tool bytes, fixture bytes,
and projection. A change to those inputs, lexical framing, body ownership, or
the projection invalidates dependent results and requires the affected check
to be rerun. Tests and source acceptance do not establish exception runtime
semantics, complete Crystal compatibility, or any bootstrap stage.

## Regression anchor before production changes

The new frontend and native specs were executed against unchanged compiler
sources at the anchor revision. The two focused files produced 10 examples:
seven assertion failures at missing handler grammar, zero errors, one passing
root-clause guard, and two nested cases pending their added Pin observations.
The nominal cases reached `rescue`; the typed FunctionDef cases also reached
`rescue`. The explicit rescue control reached the old Return-only body gate.
This is a capability falsifier rather than a failing test compilation.

Command: pinned Python `-I -B -S`
`/opt/mldata_ssd/adamas-v2/common-exception-handler-red-20261022-01/run_specs.py`
`spec/frontend/common_exception_handler_spec.cr`
`spec/native/exception_handler_guard_spec.cr`.
Result SHA-256:
`49d0a3ba74feadf58a539898466401db8fddc7b0fa92aaf469a3de6a0b2b8b21`.
Input and Pin stability, empty scratch, absent owned process group, and empty
lsof checks all passed. Runtime artifacts were removed. This deliberately
failing baseline is not evidence that the implementation is complete.

## Own-source regression discovered during verification

The first source capture refused a formerly Complete validator at an unsupported
`end &&` expression tail. Assigning the same `all?` result to a local before
the unchanged boolean expression allowed parsing to reach final validation.
The second capture then raised ArgumentError at a valid unary Not after an
interpolated diagnostic string. Neither failed capture satisfies the DoD.
The second failure receipt is
`source-closure-grammar-20261019-01/common-exception-handler-source-capture-20261022-02/capture-01/receipt.json`,
SHA-256 `f029135be9a5ac36b2d7f78d9a36f6c7b2458ce5417e23b0e646c12bc80f37ce`.
The probe threw before producing a report; its retained stderr is SHA-256
`b510690220fb13a95629acdd56c001b49909238993ea09418c5bc0e9b53ef66d`.
Owned build/cache products were removed after the failed run.

A seven-input public-parser discriminator independently reproduced the failure:
`!true`, `!!true`, and a typed method control are Complete, while a method with
`"#{1}"` followed by `!true`, a preceding method containing that string, and
the actual validator source throw the same ArgumentError. The literal-only
control is Complete. Result: `common-exception-handler-not-boundary-20261022-01/result.json`,
SHA-256 `ffc634f86249c588cd4dc639b04c5fa005038b9d8cb2d10a6571b320819e48c9`.
Input/tool stability and owned-runtime cleanup checks passed.

The raw PrefixNotSourceIndex scanner permanently stops at interpolation and
cannot authenticate later code tokens. Replace this duplicate scanner with
the existing framed lexical facts, retaining prefix-context, scope and exact
token-origin checks. An arbitrary Bang token is insufficient: member/suffix
tokens and comment or literal bytes must not authorize forged Not nodes.
Existing complete-revision queries remain all-or-nothing. A distinct prefix
fact may retain already authenticated tokens before an unsupported boundary,
as required by the existing query-order stability test; it cannot authenticate
an unfinished literal's child scope or confer complete-revision authority.
Require strict-query negative controls, the minimal public regressions
and adversarial constructor tests to pass, then rerun the full suite, the
whole-root projection and the source capture with unchanged no-loss guards.
Rollback belongs to this coherent grammar change; no runtime exception
semantics or additional expression grammar is admitted by this repair.

## Third source-capture failure and separator discriminator

The third fresh own-source capture compiled, then exited before producing a
report while parsing
`visibility_self_nominal_method_owner_validator.cr`. The final diagnostic was
the same `Not requires one source-owned prefix token and one admitted operand
without metadata` ArgumentError in `NotNodeShapeValidator`. The exact unit is
6,032 bytes (SHA-256
`67afe8ab2730b45d39f489561f03df3b3b002be172a8097093cd6e7330e2d888`); prefix
facts stopped at byte 2,036 and did not contain the later `!` tokens at bytes
5,323, 5,378, or 5,400. Capture receipt SHA-256 is
`fd640bd61cdaa1b4a4f3b9849ca58762d39713394c37fd3c07b9fe8f27296ee6` and
retained stderr SHA-256 is
`ebd7065996c537bb166d09c9666d7084857652fdae36d9561e7a8bb9771beba2`. This is
an implementation failure, not a grammar outcome or source-closure result.

A bounded public-parser diagnostic distinguishes the needed continuation from
unsafe symbol prefixes. A plain method control containing `!true` is Complete;
its `!` at byte 33 is authenticated. In the reduced
`flag ? values[0]? : nil` followed by `!true` case,
prefix scanning stopped at byte 50 and the validator raised the same
ArgumentError; the exact validator reproduced that result with no authenticated
bangs after byte 2,036. Both `:!` and `:!true` followed by an unfinished string
remain Unsupported, with prefix cutoff zero and no token origin. The diagnostic
receipt SHA-256 is
`e07f9f00de57546b1d24f3d874a455d16706f15b2a1378ba407984bde63067ab`.

The implemented repair is a separator-only, whole-token colon helper that admits
`]?` before the separator `:` in the measured optional-index ternary shape
(the fixture has whitespace before `:`). Keep strict prefix-origin checks for
`:!` and unfinished literal controls; leave `can_end_expression?` and
percent/regex framing unchanged.
This is a narrow shared-inventory fix, not expanded symbol syntax or a new
expression grammar.

## Final bounded verification

The common handler grammar is VERIFIED only for the declared parser,
source-ownership, and immutable-tree refusal surface. Focus09 passed 327
examples with zero failures, errors, or pending cases. Its result is
`/opt/mldata_ssd/adamas-v2/common-exception-handler-focused-20261022-09/result.json`,
SHA-256 `71fdbf32b37ba773ae73f1cd29e643c6ac7d2cfc0f532c8ffcda7c16b3c5cad6`.
Format06 passed on 40 paths; its result is
`/opt/mldata_ssd/adamas-v2/common-exception-handler-format-20261022-06/result.json`,
SHA-256 `8d315a4497b9456addb065050c2250d95fd8155c7e55f113c6435839fa3ddb72`.
Full03 passed 3,025 examples with zero failures, errors, or pending cases; its
result is
`/opt/mldata_ssd/adamas-v2/common-exception-handler-full-20261022-03/result.json`,
SHA-256 `3ce0320bbe85e6782816a9c20b7f898bd9a3cda281fd1f0095cda38c571ac604`.
These results are tied to the frozen source map and tool profile recorded in
their receipts.

AST06 compared 92 fixture rows: 81 normalized roots matched, one remained an
Unsupported gap, four were incomparable, and six were distinct refusals; there
were no comparable mismatches. Its 20 handler fixtures yielded 16 matches and
four refusals. The independent audit checked the fixture associations and
normalized roots, plus 51 Python checks. Receipt:
`/opt/mldata_ssd/adamas-v2/common-exception-handler-whole-ast-20261022-06/whole-ast-diff-18qm8t29/receipt.json`, SHA-256
`1c3a79146ea08b6b69d60d06faedfab8edea80ef8cee16f421d84a16edd4fd33`. Audit:
`/opt/mldata_ssd/adamas-v2/common-exception-handler-whole-ast-20261022-06/independent-audit.json`, SHA-256
`b6fcc19ebc23e89df4059953f362519a7f692460c18d94fade990170f5562259`.
AST06 retained exit 1 for its declared gap, incomparable rows, and refusals;
that is the expected comparison outcome, not an infrastructure or mismatch
failure.

The clean source-capture packet05 at
`/opt/mldata_ssd/adamas-v2/source-closure-grammar-20261019-01/common-exception-handler-source-capture-20261022-05/capture-01`
compared the 190-unit baseline (53 Complete,
137 Unsupported, zero Rejected) with 189 current units (55 Complete, 134
Unsupported, zero Rejected). It added `exception_clause_parser` as Unsupported,
removed two obsolete Unsupported units, preserved every formerly Complete
unit, and improved two units to Complete. The overall closure result remains
Rejected/NotReady because 134 units are Unsupported. Receipt SHA-256
`864d8b0c8bec4c3e101bb56986f28d1b066da087b3ba2aded58d744f8baba336`; report
SHA-256 `05168b0348b7b98663d582aa3328e14a76cdd3fda9cde0234c7399b5acac3657`;
cleanup SHA-256 `42a069e2517eafd977d7f75cbf68375b8c77078c3878ec7a2337a04b75184232`.
The independent packet05 audit verified provenance/source binding, no-loss,
and cleanup only; it checked 203 live inputs, raw streams, absent recorded
process groups, empty lsof results, and removed runtime targets. It does not
extend the parser-correctness claim. Audit:
`/opt/mldata_ssd/adamas-v2/source-closure-grammar-20261019-01/common-exception-handler-source-capture-20261022-05/independent-audit.json`,
SHA-256 `e11e36e0f1a0003cf8b2fd0f390e38de49da06bae92d92700422b1739179e01a`.

Capture lineage remains visible: packet03 crashed in the shared prefix-Not
validator before producing a report; packet04 produced a report but failed its
runner stability verdict because the probe identity was stale and its before
and after lineage maps had asymmetric keys. Neither is accepted as a green
capture. Packet05 corrected those harness identities and snapshots and is the
source-capture result recorded above. The earlier failure and repair details
remain part of the audit trail.

This evidence does not establish full Crystal exception semantics, native
lowering/admission, public V5 compatibility, general source closure, or S1/
bootstrap readiness. The next shared call-block boundary remains PROPOSED.
Evidence expires when relevant parser, validator, lexer/source-index, pinned
tool, source-map, or fixture bytes change; rerun the affected gate and restore
the independent audits before reusing this claim.
