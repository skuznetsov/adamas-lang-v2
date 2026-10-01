# Implementation plan: logical `&&`

Status: **VERIFIED** at the bounded syntax, projection, preservation, and
fail-closed guard scope in the [SDD](LOGICAL_AND_SDD.md) and
[evidence packet](../.landmark/evidence/logical-and-syntax.json). The full
Crystal 1.21.1 language/stdlib and S0–S3 bootstrap goal remains active.

## Implemented scope

- `lex_item.cr` and `lexer.cr` recognize exact `&&` without consuming `&&=`;
  malformed And spellings remain fail-closed.
- `expression_parser.cr` inserts `parse_and` between Or and relational
  parsing. The separate scalar/function `ParserRun` is unchanged.
- `syntax_node.cr`, `syntax_node_shape_validator.cr`, and
  `syntax_node_expression_validator.cr` represent And as a distinct node and
  validate two nonempty ordered expression operands, operator bytes, gap
  trivia, and source layout.
- `tools/candidate/source_span_pin_normalizer.py` emits exact `Crystal::And`
  pin fields/edges/locations and rejects malformed And wire shape/source.
- Focused lexer/parser/SourceSpan specs, nominal-index preservation coverage,
  native fail-closed coverage, raw Complete-wire attacks, and 12 pin-derived
  fixtures are in the packet's feature path list.

The behavior is syntax-only. It does not add runtime short-circuiting,
truthiness, semantic resolution, scalar lowering, or Native code generation.
`&&=` remains Unsupported. Valid And in the deferred scalar/function route
remains typed Unsupported/no tree. Malformed And is Rejected/no tree only on
the admitted nominal route; this plan makes no malformed diagnostic parity
claim for the deferred route.

## Verification result

Entry evidence showed the candidate's valid And status was Unsupported and
included one exact minimal-And comparator RED and an Or comparator GREEN. The
remaining fixture matrix was frozen from pin ASTs before implementation; it is
not accurate to describe all 12 fixtures as separate pre-edit comparator
REDs. The fresh 12-fixture post-implementation matrix passes exact SourceSpan
comparison against Crystal 1.21.1.

Current verified checks:

- Full `crystal spec`: 218 examples, 0 failures, 0 errors, 0 pending.
- Focused frontend/parser: 73 examples, 0 failures, 0 errors, 0 pending.
- Focused native/semantic guards: 26 examples, 0 failures, 0 errors, 0 pending.
- Twelve exact And SourceSpan fixture comparisons: all exit 0.
- Preserved profiles: core 158/117 AST, functions 17/13, source-unit 24/12,
  nominal 34/17, SourceSpan 125 nodes/147 refs/2 derived, plus the separate
  UInt64 core control at 4 rows/4 pin checks/4 AST comparisons.
- Nominal malformed status guards, deferred valid-And Unsupported guards,
  native/inventory fail-closed guards, and 21 real-wire projection guards pass.
- Crystal formatting, Python bytecode compilation, and `git diff --check` pass.

The current whole-file `source_revision.cr` classifier was rerun after the
implementation. It reports Unsupported/UnsupportedSyntax `[2594,2628)`, no
tree/root, and `prefix_acceptance_inferred=false`; byte 2594 is `[` in
`@bytes[offset.to_i32]`. It does not demonstrate accepted prefix or full-source
support. The pin walk of 214 nodes is an inventory, not ordered field-complete
whole-source parity.

## Evidence and refresh

Detailed run identities, exact fixture records, pinned compiler identity,
current full-source output, and warning captures are in
[logical-and-syntax.json](../.landmark/evidence/logical-and-syntax.json).
The canonical run directory is
`.cache/oracle/verification/logical-and-frontier/runs/`. Comparator runs use
the bounded 120-second candidate child with a 180-second outer grace wrapper;
focused commands use 120 seconds, full suite 240 seconds, and combined output
is capped at 1 MiB. The full-suite and source-classifier stderr each contain
the configured 184-byte LLD search-path warning.

The recorded checks apply to this exact source/spec/tool/fixture state and
pinned compiler artifact. Refresh them if those inputs, the Crystal pin,
stdlib/toolchain, or claim scope changes. These bounded records do not freeze
the complete ambient environment or prove hermetic execution.

## Risk and rollback

Risk is **CAUTION** because recognizing `&&` globally changes which parser path
sees it. The strongest failure is accidental Complete admission in the
separate scalar/function route, or projection/tree validation accepting a
forged operator/gap/child. The typed status controls and actual Complete-wire
mutation suite test those boundaries. Rollback is one atomic slice commit
reverting only the And lexer/parser/node/validator/normalizer/spec/fixture/docs
paths while preserving prior history and unrelated work. Full-language,
semantic/runtime, LSP, and bootstrap work continues beyond this slice.
