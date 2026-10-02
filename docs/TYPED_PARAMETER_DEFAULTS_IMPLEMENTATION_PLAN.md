# Typed Parameter Defaults Implementation Plan

**Status:** design sealed; implementation and bounded verification complete (`VERIFIED` within this slice).

**Risk:** CAUTION — this widens nominal method-header syntax, shared expression handling, validation, and AST projection.

**Rollback:** revert the typed-default slice as one unit; retain the preceding shared-type parser commit.

## Scope and ownership

Admit same-line defaults only on the existing parenthesized typed nominal method parameters (`MethodParameter` and `InstanceVariableParameter`). A source-owned `ParameterDefault` child begins at `=` and spans through its one RHS expression. Candidate parameter children are `[restriction, optional ParameterDefault]`; the pin AST has no wrapper, so projection unwraps the RHS into `Crystal::Arg.default_value`. The adapter must emit the pin visitor order, `default_value` before `restriction`, even though the candidate wire stores restriction first.

The shared method `ExpressionParser` gains `NilLiteral`; this also admits `nil` in every existing route through that parser, not just parameter defaults. The direct scalar/top-level `ParserRun` corridor remains unchanged. Preserve existing restriction ownership: `Path`/`NilableType` for both parameter forms and direct `SelfType` only for the existing ordinary-method-parameter gate. `InstanceVariableParameter : self`, untyped/splat/top-level defaults, multiline headers, and multiline default wrappers remain outside this increment.

Default parsing uses a fresh header-binding scope: parse RHS before binding its parameter, then expose that parameter to later defaults. Do not inherit outer locals. Restore binding state on success and abort. Enforce required-after-default ordering in `MethodSignature`. Def flags aggregate only supported direct-special-call semantics from defaults and body; do not infer flags by searching arbitrary `Var` descendants. A receiver call such as `object.initialize` leaves the Def flag false.

## Implementation boundaries

- Producer and source ownership: `method_parser.cr`, `expression_parser.cr`, `syntax_node.cr`, syntax shape/callable/expression/tree validators, source-layout validation, and focused frontend specs. This slice did not edit `parse_session.cr` or the declaration validator. The wrapper is legal only as child 1 of the two admitted parameter kinds, has exactly one expression child and no unrelated metadata, owns the `=` byte and permitted same-line horizontal gap, and has no CR/LF anywhere through the RHS end. Validate exact bytes, owner/slot, child count, revision, containment, and required-after-default ordering before tree publication. Failure publishes no partial tree.
- Projection: `tools/candidate/parser_slice_projection.cr`, the embedded adapter in `tools/candidate/compare_parser_slice.py`, and `tools/candidate/source_span_pin_normalizer.py`. Preserve both explicit Def-field schemas: historical fixtures use the default `legacy-v1`; new typed-default fixtures use `--source-span-def-schema shared-types-v1`. Do not infer a schema from fixture shape or filename. Preserve the existing imported Python API defaults.
- Consumer guards: scalar lowering and direct lowerer tests reject any unsupported projected syntax without creating native artifacts. Nominal indexing preserves declaration contributions and conservative `Unknown` behavior; defaults add no registrations.
- Frozen oracle fixtures: add new files only under `spec/fixtures/oracle/typed_parameter_defaults/`; do not modify historical captures. Capture complete pin AST, node count, exact locations, Def flags, and Arg traversal order. Multiline and malformed cases are guard-only captures, never Complete fixtures.

## Falsifiers and stop conditions

The main admitted cases are `@value : UInt64? = nil`, `@budget : ParseBudget = ParseBudget.new`, an ordinary typed default, prior-parameter reference, absent-default control, typed-result control, and a self-typed ordinary parameter default. Same-parameter references and outer-local collisions remain implicit calls; a later default may resolve an earlier parameter. Required parameters after a default remain rejected.

The strongest parser boundary is accidental newline consumption by the existing expression parser. Pin-valid newline before the first parameter, after a comma, after `=`, after the RHS before `)`, and inside call/group/operator continuations must remain tree-free `Unsupported`; comment/newline after `=` is also pin-valid and unsupported. The validator checks the complete wrapper span and surrounding signature layout so expression-parser newline skipping cannot admit a multiline header/default. Do not change method-body newline continuations. A newline after the restriction but before `=` is pin-rejected (`expecting token ')', not '='`); missing RHS and doubled `=` are also `Rejected`. Valid but unadmitted assignments, arithmetic/conditional forms, and `super` remain `Unsupported` rather than being called malformed.

Additional controls cover direct and bound `initialize`/`previous_def` defaults, receiver-qualified `.initialize`, `nil` in a non-default expression context, no-default and typed-result preservation, and `InstanceVariableParameter : self` as a valid-pin excluded guard. For top-level native-function signatures, compare bare `initialize` (pin flag true) with `initialize + 1` (pin flag false); add the corresponding `previous_def` pair when accepted by the pin. This specifically challenges the adapter's direct-special-call rule without changing the old fixtures.

Keep all parser budgets unchanged. A default wrapper consumes ordinary node and AST-depth budget. Recursive entry uses existing `with_nesting`; do not add nesting counts merely for each iteration of an iterative suffix or sibling loop. Preserve all-or-nothing tree publication and the whole-source invalid-UTF-8 priority gate.

## Bounded evidence and reproduction

The public-parser RED at `.cache/oracle/verification/shared-type-parser-phase1/runs/typed-defaults-public-red-pin-20261002-01/record.json`, SHA-256 `469ad4de3a5c8af442cb77061ba5c6742687305585730add7571e331547aa55e` (3 examples, 2 intended failures, 0 errors), is the historical predecessor diagnosis. It records the pre-change rejection of defaults and is not a current result.

Pinned full-AST captures use the explicit cached Crystal 1.21.1 executable below and the existing bounded runner. Never substitute a bare `crystal` lookup. The runner enforces 120 seconds and 1 MiB output capture and records input hashes and target argv. Use a unique label on every invocation; bind the helper, case file, pinned compiler binary, and pinned `syntax.cr`, `ast.cr`, `exception.cr`, `lexer.cr`, `location.cr`, `parser.cr`, and `token.cr`. Preserve the actual expanded command and stable before/after input hashes.

```zsh
PIN=.cache/oracle/crystal-73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/source/.build/crystal
PINROOT=.cache/oracle/crystal-73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/source
LAB=pin-full-ast-typed-defaults-FRESH-UNIQUE
RUN=.cache/oracle/verification/typed-parameter-defaults-frontier/run_bounded.py
HELPER=.cache/oracle/verification/typed-parameter-defaults-frontier/pin_typed_defaults_full_ast.cr
CASES=.cache/oracle/verification/typed-parameter-defaults-frontier/pin_typed_defaults_full_ast_cases.json
PIN_INPUTS=("$PINROOT/src/compiler/crystal/syntax.cr" "$PINROOT"/src/compiler/crystal/syntax/*.cr(N))
PIN_BINDS=(--input "$HELPER" --input "$CASES" --input "$PIN")
for input_file in "${PIN_INPUTS[@]}"; do PIN_BINDS+=(--input "$input_file"); done

python3 "$RUN" --label "$LAB" "${PIN_BINDS[@]}" -- "$PIN" run "$HELPER" -- "$CASES"
```

Only pin-accepted, in-scope cases become immutable full-AST fixture files. Guard-only pin-valid cases retain their status, diagnostic, and source in the capture record; malformed cases likewise remain record-only. Each fixture retains the full AST, `node_count`, exact source and source hash, pinned commit/compiler identity, parse mode, root kind, and locations. The initial pin-only capture is `.cache/oracle/verification/typed-parameter-defaults-frontier/runs/pin-full-ast-typed-defaults-20261002-02/record.json` (SHA-256 `bcd59831a036a69ba6fde2106143c09ddeb03511391406ef647d5acc97756d8a`; stdout SHA-256 `0003ec762cf632b06619bca3753b69593fd871d09d7f4e2f084324e6f31aa7d5`; exit 0, stable inputs); it produced 19 accepted fixtures. The supplemental shorthand-assignment capture is `runs/pin-ivar-synthetic-assignment-controls-20261002-01/record.json` (SHA-256 `9f3d9956ba948b99033889b5a4db6b0427a153ea879aa5e2b1d1ba6a18659c58`) and adds two accepted fixtures. The combined fixture set has 21 files and 174 pin AST nodes; pin-valid multiline/continuation forms remain guard-only.

Final scoped results are already captured; do not treat the replay template below as a claim that a new run was performed during a docs update. The 21 per-fixture `shared-types-v1` comparisons pass and the aggregate mutation record `runs/typed-defaults-full-ast-mutations-20261002-02/record.json` (SHA-256 `fc72436b68870a49c1a327467408b10f1ae45f4b61dd479639a9370fc552e404`) reports 282 candidate references, 5 shorthand-derived assignments, 205 rejected mutants, and 14 positive tab-trivia controls. The 36-case status crosswalk `runs/typed-defaults-final-status-crosswalk-20261002-01/record.json` (SHA-256 `8f47ca6e1bc620050fa24d78c4b4825c5d5aff9c058c964e428d31629a721f14`) reports 19 `Complete`, 13 `Unsupported`, and 4 `Rejected`.

The focused 12-example run is `.cache/oracle/verification/typed-parameter-defaults-frontier/runs/typed-defaults-multiline-controls-20261002-01/record.json` (SHA-256 `0c0e20e9d88167142b96a4ae1c204beeeb3845d8a15a809af536614b9c7cdb5f`; 0 failures/errors). The older budget-guard capture is historical because its bound spec input later changed. Native guard specs are `runs/typed-defaults-native-guard-20261002-01/record.json` (SHA-256 `cb7b0156433d3571e8993402da5abd0e8ddffd11e71b94d9bb9d4297834f45aa`; 17 examples, 0 failures/errors); the latest full specs are `runs/typed-defaults-final-full-spec-20261002-01/record.json` (SHA-256 `8fa1ad03cc1f2c6bb8204a30012b4d7178470378b0c5ce2b900fef2d8dce81d4`; 281 examples, 0 failures/errors); and final formatting is `runs/typed-defaults-final-adapter-format-20261002-02/record.json` (SHA-256 `58cb81d6fa0ca5f347a0d746114432b47eae7e6e0824de9af810c9e3beb54952`; exit 0). The separate 47-source closure result is 472,489 bytes with statuses 1 `Complete`, 43 `Unsupported`, and 3 `Rejected`; its remaining first-demand sites are `nominal_declaration_parser.cr` `as?` `[1969,1972)`, `scalar_lowering.cr` `.nil?` `[276,280)`, and `native_slice.cr` `.nil?` `[476,480)`. See the SDD for the full result path and boundary. Whole-source parity and S0–S3 bootstrap remain open. The companion evidence index is [.landmark/evidence/typed-parameter-defaults.json](../.landmark/evidence/typed-parameter-defaults.json).

After the producer, adapter, and owned specs are frozen, use the repository's bounded runner with fresh labels and bind all current `src/**/*.cr`, owned specs, fixtures, adapters, pin sources, and tools. The target commands and expected signals are:

```zsh
TAG=typed-defaults-FRESH-UNIQUE
CRYSTAL=.cache/oracle/crystal-73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/source/.build/crystal
RUNNER=.cache/oracle/verification/typed-parameter-defaults-frontier/run_bounded.py
PYTHON=$(command -v python3)
SRC_CR=(src/**/*.cr(N))
SPEC_FILES=(spec/**/*.cr(N) spec/**/*.json(N) spec/**/*.py(N))
SRC_BINDS=()
SPEC_BINDS=()
for input_file in "${SRC_CR[@]}"; do SRC_BINDS+=(--input "$input_file"); done
for input_file in "${SPEC_FILES[@]}"; do SPEC_BINDS+=(--input "$input_file"); done

python3 "$RUNNER" --label "focused-$TAG" "${SRC_BINDS[@]}" \
  --input spec/spec_helper.cr --input spec/frontend/typed_parameter_defaults_spec.cr \
  --input tools/candidate/parser_slice_projection.cr \
  --input tools/candidate/compare_parser_slice.py \
  --input tools/candidate/source_span_pin_normalizer.py \
  -- "$CRYSTAL" spec spec/frontend/typed_parameter_defaults_spec.cr

python3 "$RUNNER" --label "full-spec-$TAG" "${SRC_BINDS[@]}" "${SPEC_BINDS[@]}" \
  -- "$CRYSTAL" spec

python3 "$RUNNER" --label "format-$TAG" "${SRC_BINDS[@]}" \
  --input spec/frontend/typed_parameter_defaults_spec.cr \
  --input tools/candidate/parser_slice_projection.cr \
  -- "$CRYSTAL" tool format --check src \
  spec/frontend/typed_parameter_defaults_spec.cr tools/candidate/parser_slice_projection.cr

"$PYTHON" "$RUNNER" --label "python-check-$TAG" \
  --input tools/candidate/compare_parser_slice.py \
  --input tools/candidate/source_span_pin_normalizer.py \
  --input spec/frontend/check_typed_parameter_defaults_projection.py \
  --input "$PYTHON" -- "$PYTHON" -m py_compile tools/candidate/compare_parser_slice.py \
  tools/candidate/source_span_pin_normalizer.py \
  spec/frontend/check_typed_parameter_defaults_projection.py

WIRE_DIR=.cache/oracle/verification/typed-parameter-defaults-frontier/candidate-wires/$TAG
[[ ! -e "$WIRE_DIR" ]] || { print -u2 "refusing existing wire directory: $WIRE_DIR"; exit 2; }
mkdir -p "$WIRE_DIR"
PAIR_ARGS=()
WIRE_BINDS=()
for fixture in spec/fixtures/oracle/typed_parameter_defaults/*.json; do
  name=${fixture:t:r}
  wire="$WIRE_DIR/$name.json"
  "$PYTHON" "$RUNNER" --label "wire-$TAG-$name" "${SRC_BINDS[@]}" \
    --input "$fixture" --input tools/candidate/source_span_candidate_wire.cr \
    --input "$CRYSTAL" -- "$CRYSTAL" run tools/candidate/source_span_candidate_wire.cr \
    -- "$fixture" "$wire"
  "$PYTHON" "$RUNNER" --label "projection-$TAG-$name" "${SRC_BINDS[@]}" \
    --input "$fixture" --input tools/candidate/compare_parser_slice.py \
    --input tools/candidate/source_span_pin_normalizer.py \
    --input tools/candidate/source_span_candidate_wire.cr --input "$CRYSTAL" \
    --input "$PYTHON" -- "$PYTHON" tools/candidate/compare_parser_slice.py \
    --fixture "$fixture" --candidate tools/candidate/source_span_candidate_wire.cr \
    --crystal "$CRYSTAL" --profile source-span --source-span-def-schema shared-types-v1
  PAIR_ARGS+=(--pair "$wire" "$fixture")
  WIRE_BINDS+=(--input "$wire" --input "$fixture")
done

"$PYTHON" "$RUNNER" --label "mutations-$TAG" "${SRC_BINDS[@]}" "${WIRE_BINDS[@]}" \
  --input spec/frontend/check_typed_parameter_defaults_projection.py \
  --input tools/candidate/source_span_pin_normalizer.py --input "$PYTHON" \
  -- "$PYTHON" spec/frontend/check_typed_parameter_defaults_projection.py \
  "${PAIR_ARGS[@]}" --schema shared-types-v1 --check-legacy-rejection
```

For each new fixture, the loop first writes a complete candidate wire under a no-clobber per-run directory, then uses the comparator CLI with explicit `shared-types-v1` to check the pin AST and node count. The final mutation command checks the same wires under `shared-types-v1` and requires legacy-schema rejection; its inputs bind every fixture and generated wire. Existing 125-node source-span and 16-node receiver fixtures must still pass with the default schema, and the three existing Python harness calls must retain imported legacy defaults. The Python-check command compiles the two Python adapters and the owned mutation checker; the Crystal projection adapter is included in the formatter check. The final acceptance signal is focused and full Crystal specs green, all owned source/spec/tool formatting clean, new pin AST comparisons exact, historical default-schema regressions intact, mutation controls rejected for their intended reason, and consumer guards preserving native/nominal behavior. None of these signals alone claims whole Crystal compatibility or S0–S3 bootstrap closure.

Do not format unrelated historical fixtures as part of this DoD. If broad `src spec` formatting reports untouched legacy fixture changes, keep them out of the owned gate and verify their HEAD bytes remain unchanged.
