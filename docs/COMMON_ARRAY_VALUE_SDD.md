# Common Empty Typed-Array Values

**Status: VERIFIED within the measured parser, source-ownership, native-refusal,
selected projection, and preservation scope.** The shared expression grammar
admits the existing empty typed-array `ArrayLiteral` as an ordinary value.
This adds no array allocation or evaluation, element typing, native lowering,
source-closure, full Crystal compatibility, or bootstrap capability.

The implementation changes precedence and source ownership, so this is a
CAUTION-tier frontier. Rollback is to restore the prior direct-array operator
and postfix refusals and the prior owner refusal while retaining the existing
typed-empty atom and nonempty-array behavior. Refresh this evidence after any
parser, type scanner, source validator, native consumer, fixture, projection,
toolchain, or runner change.

## Bounded grammar contract

The admitted atom is `[] H* of H+ Type`: brackets are adjacent, only
horizontal trivia may separate `]` and `of`, and at least one horizontal
separator precedes the type. It publishes the existing `ArrayLiteral` node
with one ordered, same-revision type child. The existing validator authenticates
the brackets, `of`, type span, node span, and child ownership. This empty-array
value slice does not itself admit comments or newlines in those separators,
typed nonempty arrays, or `StaticArray` types. A separate parser-only typed
nonempty suffix extension is recorded in
[Compositional Grammar](COMPOSITIONAL_GRAMMAR_SDD.md#typed-nonempty-array-suffix-extension);
it does not add array evaluation or runtime support to this value slice.

After parsing the complete type, the atom participates in the shared ordinary
expression grammar at existing expression caller/body positions. Operators,
logical operators, `Not`, ternary arms, and index arguments retain their normal
expression roles. No host-specific allowlist or new expression entrypoint was
added. Existing consumers of the common RHS grammar inherit its composition;
this does not add declaration initializer or annotation routes.

The direct `ArrayLiteral` itself is not a postfix receiver. Grouping marks the
return to value grammar, so `([] of T)[0]` follows the ordinary index route
when the target form is already supported. Type parsing owns `T[0]` in
`[] of T[0]`; Pin produces an `ArrayLiteral` with `StaticArray(T, 0)` as its
type child. That candidate form remains tree-free `Unsupported`, never a value
index. Pin accepts grouped `.size`, `.nil?`, `.as(...)`, and `.as?(...)` routes
but rejects their bare-array spellings; candidate target-type rules remain
unchanged, including the existing `Path`-through-`NilableType` limit for
`NilableCast`.

For expression-owned root types, `ExpressionTypeSyntax` carries the caller's
active ternary delimiter into the type parser. A single `|` remains a type
union; the outer ternary `:` and expression `||` stay with expression parsing.
Strict type entry and recursive grouped/generic bodies keep `TypeSyntax`, so
annotations and nested types do not inherit expression delimiters. Valid named
type-argument separators remain valid. Selected malformed generic colon input
is `Rejected`, while the grouped-colon control is `Unsupported`; both remain
tree-free and Pin reports syntax errors. Do not normalize this diagnostic gap
into a false parity claim.

## Evidence and limits

The retained RED before the delimiter-boundary repair was the exact-four focused run at
`2026-10-22T17:16:40Z`: 25 examples, one behavioral failure, and one test
construction error. The behavioral failure was a ternary arm's outer colon
(source range 692..798), refused on the type parser's first suffix-token
demand. The construction error used `GenericType` as a standalone tree root,
contrary to existing recursive-type ownership. Both issues were addressed;
the malformed-colon controls remain tree-free with the status distinction
above.

The repaired focused run passed 33 examples with no failures, errors, or
pending tests at
[`1249e970`](</Volumes/Nata's Data/MLData/adamas-v2/common-assignment-entry-20261022-01/runs/20261022T174445Z-1249e970/result.json>).
The independent unfiltered suite passed 3,196 examples with zero failures,
errors, or pending tests at
[`f5992bf7`](</opt/mldata_ssd/adamas-v2/common-assignment-entry-20261022-01/runs/20261022T183748Z-f5992bf7/result.json>).
Its primary audit matched all 801 recorded inputs to live hashes, confirmed
`SPEC_SPLIT` was absent, and verified cleanup. Root's adversary verdict is
ROBUST within this bounded parser, source-ownership, native-refusal, and
projection scope.

The later typed nonempty-array parser extension was composed with the current
grammar and passed a corrected six-spec focus (56 examples), format on 22
changed Crystal paths, and the unfiltered suite (4,006 examples; zero failures,
errors, or pending) on 2,677 stable safe inputs. This is regression evidence
for the composed parser state, not an expansion of this empty-array value
contract. It adds no array runtime, source-capture, or S1/bootstrap claim. See
the [typed suffix evidence](COMPOSITIONAL_GRAMMAR_SDD.md#typed-nonempty-array-suffix-extension),
[focus receipt](</opt/mldata_ssd/adamas-v2/typed-array-native-compose-d4ee-20261024-01/focused-contract-update-01/focused-receipt.json>),
[format receipt](</opt/mldata_ssd/adamas-v2/typed-array-native-compose-d4ee-20261024-01/focused-contract-update-01/format-receipt.json>), and
[full-suite receipt](</opt/mldata_ssd/adamas-v2/typed-array-native-compose-d4ee-20261024-01/full-suite-02/full-suite-receipt.json>).

The 225-fixture whole-AST comparison recorded 177 matches, 26 distinct
both-refused outcomes, 20 incomparable rows, and two unsupported gaps, with
no comparable AST mismatch. The original 221-fixture prefix remains intact:
all 221 Pin records are byte-identical, and all 172 formerly matched candidate
records retain their match and normalized payload. The existing
`array-value-10-call-do-body` gap is now a match; four appended root-if,
assignment, zero-argument-call, and argument-call block controls also match.
All five selected rows have equal normalized Pin and candidate ASTs. The
receipt and offline preservation postcheck are
[`receipt.json`](</opt/mldata_ssd/adamas-v2/common-call-block-entry-gates-20261022-01/whole-ast-01/whole-ast-diff-s69n53_g/receipt.json>)
(SHA-256 `44c64ae753c2277d0e20ca0765efb4b2f9354226f32d121b40e5cbdae9de36e4`)
and
[`postcheck-02.json`](</opt/mldata_ssd/adamas-v2/common-call-block-entry-gates-20261022-01/whole-ast-01/whole-ast-diff-s69n53_g/postcheck-02.json>)
(SHA-256 `0b15d5293341b366457574c7a16d9a6764b791d99295b80b994a1b6380a9d9f2`).
The independent raw audit verified all 16 stage-log hashes and the fixture
source map; the postcheck verified empty open-file logs and runtime cleanup.
The projection omits source spans and does not establish whole-corpus parity.
Its rules, including the v9 `array_literal` mapping, are in the
[whole-AST contract](../tools/oracle/whole_ast_differential/contract.md); the
call-block boundary is in the
[common call-block SDD](COMMON_CALL_BLOCK_GRAMMAR_SDD.md).

The v26 capture remains `Rejected`/`NotReady`: a blanket external-root check
rejected the profile-authenticated `src/sync/mutex.cr` unit. The immutable
[capture receipt](</opt/mldata_ssd/adamas-v2/array-value-source-capture-20261022-01/capture-01/receipt.json>),
[probe report](</opt/mldata_ssd/adamas-v2/array-value-source-capture-20261022-01/capture-01/probe-report.json>),
and [offline audit](</opt/mldata_ssd/adamas-v2/array-value-source-capture-20261022-01/postcheck-v26-resolution-root-audit.json>)
record 197 units: 64 `Complete`, 133 `Unsupported`, and zero `Rejected`; all
64 prior Complete units were preserved. Fourteen issue/diagnostic records
changed, including progress in unchanged `src/adamas_v2/native/scalar_ir.cr`:
its first diagnostic moved from bytes 2742..2778 to 5965..5969. This offline
audit does not turn the failed capture into source-closure evidence; no Stage 1
or bootstrap claim follows, and a fresh source census remains pending.

## Adversarial boundary

- A forged direct `ArrayLiteral` receiver must fail public tree validation for
  call, index, nil-predicate, cast, nilable-cast, and instance-variable
  postfixes. The same authentic array child may occur as an operator operand
  or index argument; grouping permits only the postfix forms otherwise
  supported by the candidate.
- A valid complete tree rebased to one fresh source revision is the positive
  control. A mixed-revision, foreign, widened, reordered, or source-mismatched
  type child must fail validation. An `And` over source `||` and an `Or` over
  source `&&` must fail; exact operator spelling and spans remain owned.
- `[] of T[0]` must never become a value `IndexRead`. The grouped form
  `([] of T)[0]` has value-index ownership. The malformed colon controls above
  remain tree-free, even though their candidate refusal classifications differ.
- A complete unit containing the new composition remains fail-closed in the
  native compiler with no output artifact. This is a refusal guarantee, not
  runtime or lowering support.

The strongest falsifier is acceptance of a forged direct-array receiver or a
foreign type subtree after rebasing. Reopen this SDD if either validator stops
authenticating that edge, the full suite loses its audited input stability, or
the whole-AST prefix changes without raw Pin-backed review. No bootstrap or
runtime experiment was run.

## Reproduction

Use the pinned Crystal executable and a fresh owned external directory for
each invocation. The focused characterization is:

```sh
scripts/test.py --crystal <pinned-crystal> --temp-root <fresh-external-dir> -- --error-trace \
  spec/frontend/receiver_parenthesized_call_block_spec.cr \
  spec/frontend/local_op_assignment_spec.cr \
  spec/frontend/common_array_value_spec.cr \
  spec/frontend/common_array_value_shape_spec.cr
```

The unfiltered suite omits spec paths and must run with `SPEC_SPLIT` absent:

```sh
scripts/test.py --crystal <pinned-crystal> --temp-root <fresh-external-dir> -- --error-trace
```

At the audited inputs these returned 33 focused examples and 3,174 unfiltered
examples, respectively, with zero failures, errors, or pending tests. Refresh
the source freeze, audit, and the whole-AST preservation comparison after any
parser, validator, fixture, projection, toolchain, or test-input change.
