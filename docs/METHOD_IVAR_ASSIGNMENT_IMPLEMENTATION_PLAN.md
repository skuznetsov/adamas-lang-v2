# Method-body IVar assignment implementation plan

**Status: VERIFIED at the bounded parser, selected projection, and suite scope.**
The selected checker matched 11 measured Complete rows (110 pin nodes / 823
source bytes). Full-source AST parity and complete frontend parsing are not
claimed.

## Implemented slice

The change is confined to the existing assignment route in
`src/adamas_v2/frontend/parser.cr` and
`src/adamas_v2/frontend/expression_parser.cr`. `ParserRun` grants a separate
permission at the direct visibility-method body entry, and
`ExpressionParser` consumes it in the existing simple IVar assignment branch.
The target remains `InstanceVariable`; the RHS uses the existing expression
grammar. The target does not enter local binding state.

The permission does not reuse `allow_specialized_assignments`, so private
ClassVar compound assignment stays Unsupported. It does not flow through
control-body, case, local-assignment-RHS, or nested call-block continuations.
Private postfix `if`/`unless` forms are rejected at the postfix boundary under
the new direct permission, while public postfix controls preserve their prior
behavior. No MethodParser/NominalMemberParser interface or owner validator was
added.

The bounded 19-source candidate matrix is now 11 Complete / 8 Unsupported.
The four new Complete rows are the private `SourceRevision` initializer,
private and protected nominal methods, and private module method. Seven prior
Complete rows remain Complete; six pin-accepted rows remain outside this slice
and two malformed pin-rejected rows remain tree-free Unsupported. The
pin-captured binding pair keeps unbound RHS/read names as `Call` and
previously-bound names as `Var`. The additional private `@value = value;
value` guard confirms the IVar target does not bind the unprefixed basename.

## Verification record

The pre-change public RED at
`.cache/oracle/verification/method-ivar-assignment-design/preparation/public-red-runs/method-ivar-public-red-20261004-02/record.json`
(SHA-256 `845b12c339246ade7b6cc8d11520c06966fcbcb518a0cf79105d7efaf9ba86f5`)
produced 25 examples, 5 intended failures, 0 errors, and 0 pending. The
postfix adversary at
`.cache/oracle/verification/method-ivar-assignment-design/preparation/postfix-boundary-red-20261004-01/runs/method-ivar-postfix-boundary-red-20261004-01/record.json`
found the private postfix leak with 2 failures and no errors; public `if` and
`unless` preservation controls passed.

Current bounded gates passed:

| Gate | Result | Record |
| --- | --- | --- |
| Crystal format check | exit 0 | `.cache/oracle/verification/method-ivar-assignment-design/preparation/postfix-boundary-green-20261004-01/runs/method-ivar-postfix-format-20261004-01/record.json`, SHA-256 `390ba95d608b25f2c82b2f5e904a6a103d6d48d1a1d33f877a4957d7e7776b67` |
| Focused method-ivar spec | 29 examples; 0 failures/errors/pending | `.cache/oracle/verification/method-ivar-assignment-design/preparation/postfix-boundary-green-20261004-01/runs/method-ivar-postfix-focused-green-20261004-01/record.json`, SHA-256 `5cd928c35a9d347e859abc2d1785e1a4b2c79500f6529b7579c988be17171e9f` |
| Native fail-closed guard | 28 examples; 0 failures/errors/pending | `.cache/oracle/verification/method-ivar-assignment-design/preparation/postfix-boundary-green-20261004-01/runs/method-ivar-postfix-native-guard-20261004-01/record.json`, SHA-256 `5ff107804aa230d4ea5dcf46ec57812f7a8bc57cdbc4a448ea4b3c473837c926` |
| Full Crystal suite | 754 examples; 0 failures/errors/pending | `.cache/oracle/verification/method-ivar-assignment-design/preparation/full-suite-20261004-01/runs/method-ivar-full-specs-20261004-01/record.json`, SHA-256 `5b271b62b9318f79a7c9af97e7199ff8bac0907b992408e30472e7522c273122` |
| Fresh 57-source closure | 57 pin Accepted; candidate 4 Complete / 53 Unsupported; 0 invalid encodings and lexical errors | `.cache/oracle/verification/union-type-design/preparation/source-closure/runs/method-ivar-assignment-closure-20261004-01/current-closure-run/source-closure-result.json`, SHA-256 `aabd8af956a3e536ae4a39c759a05cf1ca268232a3f70051b0c56003473982f5` |

The full-suite run held all 536 physical inputs stable. The current production
census is 57 Crystal sources, 618,582 aggregate bytes, maximum member 43,966
bytes. The physical manifest file SHA-256 is `b925a298fc8d343c0cdf455b8947651ad19a13ad8fb6984492dd7d1a70904d43`; its internal manifest identity SHA-256 is `32c3ec7ff55b44e534299a6431c4a62f7a1987d8c4c845a9f03bf55901307c45`. The closure SHA-256 is
`5c31474420e6bd8ff631be30cefa00caa4a0a0d55595ea813fe5c7853507d1b3`, .
It is current-source status evidence only; its member-level AST projection
and parity fields remain open. The full-suite and closure records retain the
pre-projector Python tool snapshot. The final selected checker and preservation
record separately bind the revised projection tools; all captured Crystal
source identities remain current.

The candidate full-AST capture
`.cache/oracle/verification/method-ivar-assignment-design/preparation/candidate-ast-v1/runs/method-ivar-candidate-ast-20261004-01/record.json`
(SHA-256 `018943ef4b16c3233f0d6377406f53ea9bc6180ec8f63aa221365e48c0727770`)
is 11 Complete / 8 Unsupported. An earlier selected projection attempt was
reported as 10/11; the public receiver-call `do`-block assignment exposed an
old block schema/statement guard. The diagnostic is retained at
`.cache/oracle/verification/method-ivar-assignment-design/preparation/candidate-ast-v1/projection-diagnostic-v1/record.json`
(SHA-256 `55b1bcb0431784080340d9d60a40e24109bdf218bcc857fa24426f7cf66f7bf0`).
The revised checker subsequently matched all 11 selected Complete rows. Do not
infer all 19-row AST equivalence, arbitrary-wire authenticity, or general
SourceSpan parity.

The fresh source closure's first ordered Unsupported remains
`src/adamas_v2/frontend/source_revision.cr` (source SHA-256
`76be7bc929b004b8a9c8e3d98c88bc35dd5a3c84da2d3bea8482cd867ab7959f`). Its
diagnostic advanced from the authored `=` at `[2154,2155)` to “source suffix is
outside the parser slice” at `[2594,2628)`. The same closure also advances
`src/adamas_v2/semantic/nominal_inventory.cr`'s diagnostic boundary from byte
2264 to 2266 without changing that source's hash. Both files remain
Unsupported. These offsets are useful frontier observations, not claims that
either file parses completely.

## Selected projection gate (passed)

The revised SourceSpan normalizer and selected checker use an opt-in
`method-ivar-assignment-v1` selector with Def `call-block-full-ast-v1` and AST
`generic-types-v2`; it is exclusive with Property, nominal-constant, Union,
and Case selectors. The executed checker and preservation comparison passed
for these selectors and their declared controls. This does not authenticate
arbitrary supplied wires or all possible selector compositions.

The new selector's only added projection shape is the measured singleton
block statement `Assign(InstanceVariable, NumberLiteral)`. Require the exact
source-owned Block, target, Assign, and NumberLiteral spans, and validate the
measured `=` trivia corridor. Reuse the existing NumberLiteral payload and
generic-v2 Block `has_call` fields. Do not admit multiple statements,
different RHS node kinds, or broader block assignment grammar.

The selected checker runs against the frozen 11 pin fixtures and candidate
full-AST wire:

```text
PIN_PYTHON -B spec/frontend/check_method_ivar_assignment_projection.py CANDIDATE_WIRE
```

This dedicated checker selects `method-ivar-assignment-v1` internally and
fixes the Def/AST selectors to `call-block-full-ast-v1` and `generic-types-v2`.
The normalizer's separate CLI selector is
`--method-ivar-assignment-schema method-ivar-assignment-v1`.

The checker compared all 11 selected Complete rows (110 pin nodes / 823 source
bytes) and rejected 9 source/block mutations, 2 owner-position guards, and 4
selector denials. It required source-authentic target/Assign/value spans and
the exact assignment source range, with complete candidate-ref/node
accounting. The preserved tooling diagnostic, fresh comparison, preservation
record, and independent adversary record are indexed separately in the evidence
packet.

## Residual limits and recovery

The selected checker is authenticated for the frozen fixtures and candidate
capture. No parser edit or recapture is implied unless a new source-backed
parser failure appears. The comparison closes only these selected rows, not
full-source AST parity or arbitrary-wire authenticity.

If any of the four admitted visibility routes fails, a baseline Complete row
regresses, private permission leaks into postfix/control/call-block/local-RHS
paths, ClassVar compound assignment changes, or binding classification
changes, roll back the two parser files and the corresponding spec change.
Keep all prior RED, adversary, and green records immutable. The native guard
establishes only that this syntax is rejected by the existing scalar/native
consumer; it does not add lowering, evaluation, runtime, macro, type
resolution, ABI, or bootstrap support.
