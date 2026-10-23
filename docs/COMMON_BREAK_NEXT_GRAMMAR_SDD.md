# Common Break/Next Grammar SDD

Status: **VERIFIED within bounded syntax, source-role, regression, format, and
selected AST-projection scope.** Root-audited Format62 passed; Focus49 passed
635 examples with 0 failures, 0 errors, and 0 pending
([Focus49 result](</Volumes/Nata's Data/MLData/adamas-v2/common-break-next-entry-20261022-01/runs/20261023T015516Z-2b16d975/result.json>),
SHA-256 `f843cefe517d13bf99b56d6a086ed84e29c91b991f0607881dabfa171db524f1`).
The exact Format62 gate also passed
([result](</opt/mldata_ssd/adamas-v2/common-break-next-entry-20261022-01/sequence-runs/format62-focused49-20261023T015515Z-37156f56/format-result.json>),
SHA-256 `7ac021c10568e9b2c9cfcdc3e6d581295401c744bce6ee0890fdf1ceacb16ec4`).
Full4 passed 3,308 examples with 0 failures, 0 errors, and 0 pending
([receipt](</Volumes/Nata's Data/MLData/adamas-v2/common-break-next-entry-20261022-01/runs/20261023T015733Z-248b2636/result.json>),
SHA-256 `6c6ede0ebe3b26da9283e039d3d3e1c87bf39937d6d1dafc68de9b8763c2e266`).
The root-audited v30 capture is Stable / Rejected / NotReady over 213 live
`.cr` sources in `src`/`bin` (tools were separately frozen); its report
authenticates 200 unique parse-start rows: 72 Complete, 128 Unsupported, and
0 Rejected. All 69 prior Complete rows
remain Complete; `local_require_discovery.cr` advanced from Unsupported to
Complete, and the three new modules are 2 Complete / 1 Unsupported. Two exact
deleted helpers account for the source-map change. This is status evidence, not
source closure. See the [v30 report](</opt/mldata_ssd/adamas-v2/common-break-next-source-capture-20261022-01/capture-01/probe-report.json>)
(SHA-256 `e3fb21181d0d7a25cc0b42fc114a55e0d5f0a3f37aa3130a7bac400579075dfa`),
[receipt](</opt/mldata_ssd/adamas-v2/common-break-next-source-capture-20261022-01/capture-01/receipt.json>)
(SHA-256 `4ae8cceb655a4a0f066386dbc2795bfc4eb9c7dcf57fa6975e2fe8dd4d3b10dd`),
and [cleanup record](</opt/mldata_ssd/adamas-v2/common-break-next-source-capture-20261022-01/capture-01/cleanup.json>).

This slice separates Break/Next syntax from loop-destination policy. A parser
tree establishes source syntax and structure only; it does not resolve a
transfer destination or establish runtime legality.

## Measured grammar boundary

Pinned Crystal 1.21.1 attempts 03/04, 09, 10, and 11 are retained under
/opt/mldata_ssd/adamas-v2/break-next-owner-pin-20261022-01. They measure
bare and valued transfers, grouping, postfix If/Unless, operator and hash
value positions, signed-number forms, and signed numeric carriers. Pin09
distinguishes break+1 (outer plus Call with an empty Break receiver) from
break 1+2 (Break payload is a plus Call); Pin10 covers measured carrier
suffixes, and Pin11 confirms six nested If/root-do Next ASTs. These are parser
and AST observations, not destination or runtime evidence.

A transfer may have zero or one supported payload. The outer expression parser
owns postfix If/Unless construction. Grouping remains a source boundary;
break(1) has a direct NumberLiteral child and excludes its consumed closing
parenthesis from the Break span, while break (1) has an ExpressionsParen
child and includes that close. Physical token consumption is tracked separately
from raw AST spans so following delimiters and siblings retain their ownership.
Tuple and splat payloads remain outside the supported node contract.

Pin's raw break() +1 location extends to byte 11 for a 10-byte source. The
candidate keeps spans within source bytes; exact Pin source-location parity is
not claimed. For non-signed parents, raw AST spans end at the last AST child
while a separate authenticated consumed cursor accounts for delimiters.

## Admission and guard boundary

The shared expression grammar uses one common transfer-atom producer. It
consumes the keyword and optional payload, leaving postfix construction to the
outer expression parser. Leading-transfer entry guards reject direct Break or
Next in measured value-required slots, including direct call arguments,
assignment values, index arguments, array elements, hash keys, conditions,
receivers, unary operands, and range RHSs. Grouping preserves the measured
barrier; operator RHSs and hash values remain representable. Immutable
source-role checks authenticate parent/child slots without recursively
rejecting valid nested transfers. The authenticated signed-number corridor is
narrow and does not permit ordinary direct-transfer operands in those slots.

The former ParseSession finish-time loop-destination gate has been removed.
This allows syntax parsing independently of destination policy; Return, Yield,
and Begin retain their existing restrictions. IndexRead validation now resolves
the actual argument NodeRef rather than treating the argument ordinal as a
syntax-node arena index.

The numeric-dot scanner admission and independent AST-boundary correction for
break+2.@value are implemented and included in Focus49/Full4. Pin also admits
break+2.@_value and break+2.@Upper, which remain typed Unsupported in the
candidate. Direct 2.nil? also remains typed Unsupported. These forms do not
widen this slice without additional evidence and guards.

Native handling continues to return typed whole-node Unsupported for Break or
Next before lowering a payload, with no partial artifact. No native execution,
loop semantics, full Crystal compatibility, bootstrap, or source-closure claim
follows from this syntax slice.

## Evidence limits and retained failure lineage

WholeAST305 compared the historical 281-row prefix unchanged and 24 additional
rows against byte-identical raw Pin305 input: 230 matches, 44 both-refused,
29 incomparable, and 2 known Unsupported outcomes (Unicode escape and
nonempty typed array), with zero comparable mismatches. Its comparator retains
exit 1 / `different`; the receipt is
[WholeAST305](</Volumes/Nata's Data/MLData/adamas-v2/common-break-next-entry-20261022-01/whole-ast-305-prepared-temp/whole-ast-diff-x3_bgefo/receipt.json>)
(SHA-256 `aed8a836844c74216319acd1270f9669c0c01d2c21ea7c69775b464481c58337`)
and its 90 Python checks passed. Of the 24 added rows, 14 matched, 6 were
refused by both parsers, and 4 were incomparable. This selected projection is
not whole-corpus AST parity.

The failing lineage is retained by cause, not as current status: early RED runs
exposed missing entry/source-role guards and an IndexRead argument-NodeRef
lookup defect. The first full attempt stopped before examples on stale
CaseWhenOwnershipValidator and IndexRead spec-helper signatures. Later
adversary checks replaced obsolete loop-destination expectations and corrected
a test that incorrectly required `While.end_span`; the source-authenticated
While representation intentionally stores the ending token in its source
index and has no `end_span`. Those test expectations were corrected, and
Focus49/Full4 are green.

These results do not establish runtime behavior, transfer destination
legality, full Crystal compatibility, source closure, or bootstrap. The v30
capture's most frequent first-issue families include CallWithBlock outside an
expression body (13), keyword syntax (12), source suffixes (7), and multiline
Proc headers (7). Common CallWithBlock ordinary-expression child slots are a
candidate next frontier only. These diagnostics alone do not establish the
intended grammar; fresh pinned-Crystal confirmation is needed for this
candidate frontier. Strong falsifiers remain
an invalid source-role forgery accepted by immutable validation, a measured
Pin form incorrectly refused, or a partial native artifact for a refused
transfer.
Rollback the parser and validation changes together if source roles or parent
ownership widen beyond these measured controls.
