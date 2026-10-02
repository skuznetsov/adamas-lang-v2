# Nilable Cast Implementation Plan

Plan status: **EXECUTED at the bounded syntax and projection scope**. The producer, exact fixture comparisons, focused/full specs, preservation controls, and closure cap harness have passed at the dirty candidate snapshot based on HEAD `cacf913d8e9d8d8ee7f044621189dc4a46a50d3d`; the packet records actual source bindings and hashes. This remains a CAUTION-level parser and syntax-tree change. Local rollback is limited to the nilable-cast parser/node/validator, focused specs, projection adapters, fixtures, and this documentation; no history operation is part of rollback.

## Ownership and steps

The steps below preserve the design and reproduction boundary. The initial RED is historical; final executed records and their exact claims are summarized in [the evidence packet](../.landmark/evidence/nilable-cast-syntax.json).

1. `src/adamas_v2/frontend/nilable_cast_parser.cr` (new), `src/adamas_v2.cr`, and `src/adamas_v2/frontend/expression_parser.cr`: add a private helper before the legacy post-dot method-name rejection. At the existing receiver-dot method slot, exact `Keyword as?` enters nilable-cast parsing. Exact `Keyword as` on the measured pin-valid `.as(Type)` corridor is a narrow classification guard: return tree-free `Unsupported`, without parsing the target or constructing `Cast`. Do not promise validation or status equivalence for malformed ordinary-`as` forms. On no match, prove the cursor is unchanged. For `as?`, account for the measured horizontal/newline/comment receiver-dot corridor and horizontal trivia before `(`, own exactly one parenthesized target, and delegate only the target contents to `TypeParser`. Preserve the pin-rejected newline/comment gap between `as?` and `(` as `Rejected`. Append `NilableCast` only after target and closing delimiter succeed. Do not touch scanner spelling, other keywords, Legacy/eager lexer output, or ordinary call parsing. **Adversary:** speculative lookahead, trivia, or a failed target must not surface a terminal early or leave a partial receiver/cast tree.
2. `src/adamas_v2/frontend/syntax_node.cr`, `syntax_node_shape_validator.cr`, `syntax_node_expression_validator.cr`, `syntax_node_callable_validator.cr`, and `syntax_source_layout.cr`: append `NilableCast` to the enum and route it through expression validation. Require exactly `[receiver, target]`, no metadata, a same-revision expression receiver, a `Path`/`NilableType` target, exact `as?` and delimiter bytes, measured trivia boundaries, and the receiver-through-closing-paren span. Update `syntax_tree_validator.cr` only if current validation dispatch cannot reach those checks. **Adversary:** forge wrong child order/kind, clipped suffix/parentheses, a cross-revision child, and unrelated metadata; all must fail at validation, never publish.
3. `spec/frontend/nilable_cast_spec.cr` (new): first add the pin-accepted `value.as?(Int32)` assertion as the RED before production. Then cover nilable/qualified/absolute targets, chaining, the exact measured trivia rows, malformed inputs, tree-free Unsupported generic/bare targets and `.as(Type)`, ordinary receiver calls, `.nil?`, and no-partial-tree/budget behavior. Use explicit cached Crystal 1.21.1 and the bounded runner; bind every current `src/**/*.cr`, owned specs/helpers/cases/fixtures, runner, pin executable, and relevant pinned syntax inputs with fresh no-clobber labels.
4. Candidate/pin projection is a required separate adapter step before parity claims. Capture immutable full pin AST fixtures under `spec/frontend/fixtures/parser_nilable_cast_*.json` for admitted path and nilable-path targets. Extend the existing candidate wire projector and source-span normalizer explicitly for `Crystal::NilableCast`; preserve receiver-then-target edge order and every source location. Invoke the real source-span CLI with explicit `--candidate`, `--crystal`, and both shared schema selectors. Never infer support from a fixture name or alter existing fixtures to make comparison pass.
5. `spec/native/source_span_guard_spec.cr`: take the actual published `NilableCast` reference from a complete nominal parse and call `ScalarLowerer.lower_roots` on that reference. Assert nil IR/tree and `UnsupportedSyntax`; also use the same source with `NativeSliceCompiler` to verify no executable/output/staging artifact. A containing-class rejection alone is not sufficient.

## DoD commands and expected signals

Historical preimplementation RED recipe: the first public RED preceded production changes and immutable cast fixtures. It bound the then-existing source/spec inputs, bounded runner dependencies, cached pin executable, and pinned syntax files; it is retained to document the falsifier and is not a current-state gate. The final evidence packet points to current executed runs and their complete input bindings. Reproduction recipes use fresh labels; the records, not the illustrative labels below, carry the actual expanded invocations.

```zsh
set -e
CRYSTAL=.cache/oracle/crystal-73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/source/.build/crystal
RUNNER=.cache/oracle/verification/nilable-cast-design/run_bounded.py
PIN_ROOT=.cache/oracle/crystal-73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/source
PIN_SYNTAX_DIR="$PIN_ROOT/src/compiler/crystal/syntax"
RUN_TAG=nilable-cast-$(date -u +%Y%m%dT%H%M%SZ)-$RANDOM
red_input_args=()
for input_file in ${(f)"$(rg --files src spec | LC_ALL=C sort)"}; do
  red_input_args+=(--input "$input_file")
done
required_inputs=(
  "$RUNNER"
  tools/candidate/compare_native_slice.py
  tools/oracle/oracle-manifest.json
  tools/native/toolchain-manifest.json
  "$CRYSTAL"
  "$PIN_ROOT/src/compiler/crystal/syntax.cr"
  "$PIN_SYNTAX_DIR/ast.cr"
  "$PIN_SYNTAX_DIR/exception.cr"
  "$PIN_SYNTAX_DIR/lexer.cr"
  "$PIN_SYNTAX_DIR/location.cr"
  "$PIN_SYNTAX_DIR/parser.cr"
  "$PIN_SYNTAX_DIR/to_s.cr"
  "$PIN_SYNTAX_DIR/token.cr"
  "$PIN_SYNTAX_DIR/transformer.cr"
  "$PIN_SYNTAX_DIR/virtual_file.cr"
  "$PIN_SYNTAX_DIR/visitor.cr"
)
for input_file in "${required_inputs[@]}"; do
  if [[ ! -f "$input_file" ]]; then
    print -u2 -- "required bounded-runner input missing: $input_file"
    exit 2
  fi
  red_input_args+=(--input "$input_file")
done

# The bounded runner enforces the existing 1 MiB output cap; retain the 120-second timeout.
python3 "$RUNNER" --label "${RUN_TAG}-red" --timeout 120 "${red_input_args[@]}" -- \
  "$CRYSTAL" spec spec/frontend/nilable_cast_spec.cr
```

Only after production and immutable AST fixtures have been added, build a fresh post-capture input set from files that now exist. This binds the complete current spec fixture tree for the full-suite run and the actual cast fixture files for candidate/pin comparison. Recompute this list for each evidence run; do not reuse the pre-fixture RED manifest.

```zsh
set -e
CRYSTAL=.cache/oracle/crystal-73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/source/.build/crystal
RUNNER=.cache/oracle/verification/nilable-cast-design/run_bounded.py
PIN_ROOT=.cache/oracle/crystal-73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/source
PIN_SYNTAX_DIR="$PIN_ROOT/src/compiler/crystal/syntax"
RUN_TAG=nilable-cast-post-$(date -u +%Y%m%dT%H%M%SZ)-$RANDOM
verification_input_args=()
for input_file in ${(f)"$(rg --files src spec tools/candidate | LC_ALL=C sort)"}; do
  verification_input_args+=(--input "$input_file")
done
required_inputs=(
  "$RUNNER"
  tools/candidate/compare_native_slice.py
  tools/oracle/oracle-manifest.json
  tools/native/toolchain-manifest.json
  "$CRYSTAL"
  "$PIN_ROOT/src/compiler/crystal/syntax.cr"
  "$PIN_SYNTAX_DIR/ast.cr"
  "$PIN_SYNTAX_DIR/exception.cr"
  "$PIN_SYNTAX_DIR/lexer.cr"
  "$PIN_SYNTAX_DIR/location.cr"
  "$PIN_SYNTAX_DIR/parser.cr"
  "$PIN_SYNTAX_DIR/to_s.cr"
  "$PIN_SYNTAX_DIR/token.cr"
  "$PIN_SYNTAX_DIR/transformer.cr"
  "$PIN_SYNTAX_DIR/virtual_file.cr"
  "$PIN_SYNTAX_DIR/visitor.cr"
)
for input_file in "${required_inputs[@]}"; do
  if [[ ! -f "$input_file" ]]; then
    print -u2 -- "required bounded-runner input missing: $input_file"
    exit 2
  fi
  verification_input_args+=(--input "$input_file")
done

python3 "$RUNNER" --label "${RUN_TAG}-focused" --timeout 120 "${verification_input_args[@]}" -- \
  "$CRYSTAL" spec spec/frontend/nilable_cast_spec.cr spec/native/source_span_guard_spec.cr
python3 "$RUNNER" --label "${RUN_TAG}-format" --timeout 120 "${verification_input_args[@]}" -- \
  "$CRYSTAL" tool format --check src spec
python3 "$RUNNER" --label "${RUN_TAG}-full-spec" --timeout 120 "${verification_input_args[@]}" -- \
  "$CRYSTAL" spec
python3 "$RUNNER" --label "${RUN_TAG}-ast-path" --timeout 120 "${verification_input_args[@]}" -- \
  python3 tools/candidate/compare_parser_slice.py \
  --fixture spec/frontend/fixtures/parser_nilable_cast_path.json \
  --candidate tools/candidate/source_span_candidate_wire.cr --crystal "$CRYSTAL" --profile source-span \
  --source-span-def-schema shared-types-v1 --source-span-ast-schema shared-types-v1
python3 "$RUNNER" --label "${RUN_TAG}-ast-nilable-path" --timeout 120 "${verification_input_args[@]}" -- \
  python3 tools/candidate/compare_parser_slice.py \
  --fixture spec/frontend/fixtures/parser_nilable_cast_nilable_path.json \
  --candidate tools/candidate/source_span_candidate_wire.cr --crystal "$CRYSTAL" --profile source-span \
  --source-span-def-schema shared-types-v1 --source-span-ast-schema shared-types-v1
```

The initial RED was observed on the predecessor and is not the current result. The final gates completed: 21 exact AST fixture comparisons; a 34-row status matrix; focused, native-guard, and full specs; the 11-profile historical matrix; explicit legacy-default and shared-schema CLI controls; and the 49-member closure/cap harness. The whole-tree formatter still reports two unchanged inherited semantic fixtures, while the scoped formatter run passes. See the packet for the exact records and open boundary.

## Executed result and remaining boundary

The captured pin projection matrix contains 21 fixtures (19 casts plus 2 controls), 182 pin nodes, 301 candidate references, and zero shorthand-derived assignments. The status crosswalk is 34 rows: 22 pin-accepted `Complete`, 5 pin-accepted tree-free `Unsupported`, and 7 pin-rejected `Rejected`. The adversarial producer probe accepted two positive controls, rejected 14 source/tree-layout mutations, and exercised six public status controls; the raw-wire adapter gate rejected five named malformed forms and accepted its positive `NilableCast` baseline. These are targeted checks, not arbitrary-wire authentication.

The explicit cached Crystal 1.21.1 full suite passed 301 examples; the focused parser spec passed 8 and the native fail-closed guard passed 19. Eleven historical profiles and two CLI schema controls passed. The closure cap harness passed 32 tests with a 49-member positive and 50-member negative while other limits stayed fixed. The current closure inventory has 49 members, 53 local edges, 7 external edges across 5 names, and 490,956 source bytes; the pin accepts all 49, the candidate has 1 `Complete` and 48 `Unsupported`, and full projection remains open. Whole-tree formatting is not clean: two inherited unchanged fixtures fail the formatter check; formatting of the scoped current source/spec set excluding those two passes.

## Strongest failure and stop condition

Historical preimplementation failure (not current behavior): the parser collapsed valid and malformed `.as?` forms into the same post-dot `UnexpectedToken` at the operator. The one-example RED and its root cause are recorded in the [evidence packet](../.landmark/evidence/nilable-cast-syntax.json). A naive helper could invert that error: treating empty `()` as an unsupported grouped type, or treating valid generic targets as malformed, would violate the pin distinction. Keep delimiter ownership in the cast helper and the type grammar in `TypeParser`. The ordinary-`as` path is only the measured valid-form `Unsupported` guard; do not expand it into cast parsing or infer malformed-form behavior. Stop before implementation if the bounded pin rows do not support the proposed node edge order/spans, or if the adapter cannot distinguish the selected type schema without inferring from syntax or fixture identity.
