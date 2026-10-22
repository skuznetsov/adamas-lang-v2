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
the brackets, `of`, type span, node span, and child ownership. This does not
admit comments or newlines in those separators, nonempty typed arrays, or
`StaticArray` types.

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
The independent unfiltered suite passed 3,174 examples with zero failures,
errors, or pending tests at
[`6dea2f41`](</Volumes/Nata's Data/MLData/adamas-v2/common-assignment-entry-20261022-01/runs/20261022T174719Z-6dea2f41/result.json>).
The primary audit verified the run's recorded 217 inputs against the live
sources, stable before/after inputs, no test selectors (`SPEC_SPLIT` absent),
successful exit, and completed cleanup. Root's adversary verdict is ROBUST
within this bounded parser, source-ownership, native-refusal, and projection
scope.

The 221-fixture whole-AST run recorded 172 matches, 26 distinct both-refused
outcomes, 20 incomparable rows, and three unsupported gaps, with no
comparable AST mismatch. Its postcheck is
[`postcheck.json`](</Volumes/Nata's Data/MLData/adamas-v2/array-value-gates-20261022-01/whole-ast-01/postcheck.json>).
All 202 prior fixture sources, normalized records, and comparison rows were
preserved byte-for-byte. The 19 appended rows comprise 11 matches, two
distinct refusals, four incomparables, and two unsupported gaps. The
projection omits source spans and does not establish whole-corpus parity.
The projection rules, including the v9 `array_literal` mapping and manifest
version, are specified in the [whole-AST contract](../tools/oracle/whole_ast_differential/contract.md).

The remaining root `CallBlockBody` fixture stops at `do` before the array body
is parsed. Candidate method-body fixtures parse `Complete`; no paired whole-AST
parity claim is made for that host. This is a call-block grammar gap, not
evidence against the array value itself and not a reason to add a host wrapper.
The source-capture census has not been rerun for this slice; no source-closure
claim follows.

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
