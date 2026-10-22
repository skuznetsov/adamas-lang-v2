# Common Range Grammar SDD

**Status:** VERIFIED within the measured parser, source-integrity, selected AST
comparison, and downstream-refusal scope on 2026-10-22. No range semantics,
public V5 transport, source closure, native execution, or bootstrap is claimed.

## Problem and resulting architecture

The former exclusive-index corridor coupled range syntax to method ownership,
endpoint bindings, and a special scanner mode. Those restrictions prevented
ordinary Crystal ranges from composing through the expression grammar.

`RangeExpressionParser` now supplies one range production between logical OR
and the conditional-expression boundary. Both endpoints delegate to the common
OR parser; repeated operators fold left. Root expressions, conditional arms,
groups, calls, and indexes reach the same production through existing callbacks.
No range-specific owner mode or endpoint-binding eligibility remains.

The lexer appends `InclusiveRangeDelimiter` and `ExclusiveRangeDelimiter`.
`ExclusiveIndexRangeDelimiter` keeps its historical ordinal but is never emitted.
The old exclusive-index parser, endpoint-shape helper, and ownership validator
are removed. Index reads and plain indexed writes accept ordinary range children
when their surrounding grammar is implemented. Indexed compound assignment stays
Unsupported through its existing generic boundary.

## Representation and source contract

`RangeLiteral` retains two ordered children and an exact `..` or `...` value.
A missing endpoint is a zero-width `Nop` at the corresponding operator edge.
Validation checks revision, containment, child roles/order, payload, operator
bytes, precedence, and missing-endpoint anchors. Ungrouped upper Range,
conditional, and assignment nodes cannot forge right association. A direct
range beneath logical AND/OR cannot forge the operator precedence.

`RevisionLexicalFacts` authenticates operators using a complete, strict framed
code-token inventory from the shared interpolation machinery. It excludes
comment and literal-text decoys, fails closed on incomplete framing, and does
not rescan or copy a full source per node. A single colon must authenticate a
symbol spelling or follow a completed operand before strict facts can publish.
The inventory supplies lexical provenance; it is not a second expression parser.

Horizontal spaces and tabs bind endpoints. The measured newline, line-comment,
and semicolon boundaries split expressions, including beginless/endless ranges.
Keyword boundaries are recognized without mistaking measured colon-space labels
for clause terminators. This does not establish every Crystal whitespace or
comment form; in particular no full ASCII-whitespace parity is claimed.

Generic method-signature/body separator validation remains. A source-authenticated
`else` may follow an If/Unless arm on the same line without a newline or semicolon;
Crystal accepts both exact nominal-method controls. Exact keyword, arm geometry,
trivia, and closing-end checks remain. Two previous forgery tests that treated
this valid spacing as malformed now assert the preserved positive tree instead.

## Measured boundaries

| Category | Scope |
| --- | --- |
| Admitted syntax | Measured bounded, beginless, endless, empty grouped, left-chained, logical-precedence, conditional-arm, call, member, interpolation, and index ranges whose surrounding expression grammar is supported. |
| Unsupported | Decimal endpoints such as `1.25..2.5`, other unimplemented surrounding syntax, and all range semantics/lowering. Unsupported syntax publishes no tree. |
| Rejected | Measured four-dot syntax and authored trees violating source, operator, child, span, or Nop integrity. Existing `.digit` unsupported scan events demanded as syntax report UnexpectedToken at the leading dot; the lexer event stays unchanged. |
| Guard-only | Scalar/program lowering refuses parsed ranges with typed UnsupportedSyntax and no native output. A future optimization must establish its own consumer contract. |
| Open | General Crystal grammar, range/index execution, public V5 transport, full source closure, and S0 → S1 → S2 → S3. |

The original 20-case candidate baseline at
`c102d87e230e3820538efcd1f1f8daafc52bc612` had 20 Unsupported/no-tree results.
Its receipt SHA-256 is
`e89f2d5d9699f69db54e0db0cb5d62ab5699714c4e6666843c82dc96536a9b47`
under `/opt/mldata_ssd/adamas-v2/common-range-candidate-baseline-20261022-02/`.
The original Pin AST and the 24-case trivia supplement establish bounded syntax
and endpoint topology. The supplement's standalone Lexer association inside an
interpolation was vulnerable and is not used as validated operator provenance.
Candidate provenance instead uses the shared framed inventory above.

## Verification and evidence

All feature code/spec/tool bytes remained unchanged across these final gates:

| Gate | Observed signal | Receipt SHA-256 |
| --- | --- | --- |
| Focus09 | 204 examples, zero failures/errors/pending | `0fc0f8c3ebaf3d73215cde4c1b3f87555c8720cff30e0b4f90df0638f6ab3a91` |
| Full05 | 2,985 examples, zero failures/errors/pending | `e6efd00a072e87c2321c89b65d876b57dd76d9a4aa2e5573e4ca31437bc8f580` |
| Format08 | 35 exact non-fixture Crystal paths pass | `bc64262b826af4a8ed1b4068a339daea6e9759b7c02fe6ab605f1144364826f6` |
| Whole AST04 | 64 matches / 72 fixtures; 43 Python self-tests pass | `b1f650b393cbb8cdcee65ae99c437a0297be4fe1cf0e5a33c52d791b09dee44c` |
| Fresh source capture | Stable / Rejected / NotReady; 190 units, 53 Complete / 137 Unsupported | `ded959f96d61a5aecf0e6d2083349ecf7b09bce3ed7e65168bf78532568c2357` |
| Historical synthetic wire helper | 14 synthetic cases pass; no common-range transport admission | `8431365ff89d992f92c315c20584ca109a11ed17554607db3712825e2885b639` |

Whole AST04 has zero comparable mismatches. Its other eight results remain
separate: one Unicode-escape Unsupported gap, five incomparable roots (decimal,
two Hash roots, signed endpoint, Assign root), and two distinct four-dot refusals.
The comparison gate intentionally exits 1. Its closed normalization preserves
range exclusivity, ordered endpoints/Nop, and measured surrounding topology;
it omits source offsets and does not prove Pin span parity or semantics.
Candidate-authored span and source-rebind attacks are a separate check.

The source roster changed from 192 to 190 by adding the common range parser and
removing three obsolete exclusive-index modules. No prior Complete unit regressed.
`begin_rescue_shape_validator.cr`, `parenthesized_super_owner_fact.cr`,
`proc_literal_shape_validator.cr`, and
`receiver_free_nominal_method_owner_validator.cr` became Complete. This capture
runs CompileSession readiness checks, not a product compiler or bootstrap.

Root independently rechecked current input hashes, raw logs, all 72 result pairs,
source-unit identities, prior Complete preservation, and owned runtime/process
cleanup. The two compact audit indexes are:

- `/opt/mldata_ssd/adamas-v2/common-range-root-review-20261022-01/final-test-audit-01.json`, SHA-256 `abb9b28e25c6a4616b45518769675b3d62d7cbc725e6b893674d61839f617eb0`.
- `/opt/mldata_ssd/adamas-v2/common-range-root-review-20261022-01/final-ast-source-audit-01.json`, SHA-256 `24f764cb05c07ea7aeaeda1c591b32a868f1a68657d4e37fc1746b70e3362c25`.

Receipts and small raw observations remain on the external SSD; their temporary
builds, `.bc`/`.o` caches, homes and executables were removed. These local packet
paths are evidence locations, not a claim of portable evidence distribution.

The public V5 checker already failed closed before this range change:
`CandidateSchemaV5Error` for source drift in `syntax_node.cr`, with 51 drifted
bindings and seven missing paths. Baseline receipt SHA-256:
`c53e38990b542b88fc24988ebb740fecdff40e4987cc952562e1f4f850c2963f`.
Its schema/map was not refreshed to manufacture a passing consumer gate.

## Reproduction, adversary, and rollback

Use the pinned Crystal 1.21.1 executable (SHA-256
`0fbbf5525be2735361d085caddab74fb4bf81d64f76eb99d9d137ff106dcb3b8`)
with the [test launcher](../scripts/test.py):

```sh
python3 scripts/test.py --crystal /path/to/pinned-crystal \
  --temp-root /path/on/external-ssd/spec-runs -- --error-trace
python3 scripts/run_whole_ast_differential.py \
  --crystal /path/to/pinned-crystal \
  --temp-root /path/on/external-ssd/ast-runs
```

The [comparison contract](../tools/oracle/whole_ast_differential/contract.md)
defines its bounded profile and distinct non-match outcomes. The frozen test
receipts record the exact source/spec/tool maps and command arguments.

Adversarial review was ROBUST for inspected range parsing and source-provenance
guards, including right-association, precedence, operator/endpoints, opaque text,
interpolation, trivia, and retained generic method separators. It is correlated
same-lineage review, supplemented by root checks and the actual Crystal pin.
An explicit operator-symbol decoy such as `:..` remains a bounded test gap;
ordinary symbol syntax is Unsupported and no false Complete was demonstrated.

Any changed parser, scanner, lexical-facts, validator, projection, fixture, or
consumer bytes decay the corresponding gate and require its relevant refresh.
Rollback is the atomic common-range feature commit, preserving unrelated work.
The next parser frontier is a shared exception-handler production for explicit
`begin` and implicit method tails, measured separately before implementation.
