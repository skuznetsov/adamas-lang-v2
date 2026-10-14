# Nominal Declaration Slice Plan

**Status:** **COMPLETED / VERIFIED** at the bounded profile and rollback scope below; see [nominal evidence](../.landmark/evidence/nominal-declarations.json). This plan does not authorize grammar expansion beyond the recorded implementation.

## Scope and risk

This is one CAUTION slice: add syntax-only module/class/struct/enum declarations, ordered body nodes, generic declaration parameters, structured paths, private/protected wrappers, and exact `end` ownership. Do not add methods, fields, class variables, constants, aliases, includes, macros, generic type applications, function-type expansion, semantic registration, or native lowering. Do not change default budgets. The primary failure risk is a new `::` token causing an old valid-but-unsupported function type or expression to become `Rejected`; the 3 parameter-type guards plus standalone `Foo::Bar` are mandatory. A second risk is losing ownership/source order or merging reopenings in syntax. A third is exposing a new complete tree to native lowering. The rollback is one commit containing only this slice's implementation, specs, fixture/adapter, native guard, and SDD/plan.

## Exact ownership

Frontend/parser owner (after admission):

- `.gitignore` (only the two whitelist lines for the new nominal SDD and plan)
- `src/adamas_v2/frontend/lex_item.cr`
- `src/adamas_v2/frontend/lexer.cr`
- `src/adamas_v2/frontend/syntax_node.cr`
- `src/adamas_v2/frontend/parser.cr`
- `spec/frontend/lexer_spec.cr`
- `spec/frontend/parser_slice_spec.cr`
- new `spec/frontend/nominal_declarations_spec.cr`
- new `docs/NOMINAL_DECLARATIONS_SDD.md`
- new `docs/NOMINAL_DECLARATIONS_PLAN.md`

Fixture/projection/comparator/native-guard owner (coordinate API with frontend owner):

- new `spec/frontend/fixtures/parser_nominal_declarations.json`
- `tools/candidate/parser_slice_projection.cr`
- `tools/candidate/compare_parser_slice.py`
- `spec/native/nominal_declaration_guard_spec.cr`
- nominal differential/evidence packet path selected by root

Do not edit the frozen source-unit manifest `/private/tmp/adamas-v2-source-unit-root/inputs-frozen-with-native-guard.json`, unrelated docs, the oracle manifest, toolchain files, production resolver/lowering, or other agents' files. This plan intentionally requires no API or dependency changes beyond the named frontend representation.

## Historical 28-row fixture and expected root replay

The exact profile is `nominal-declarations`, schema 1, at `spec/frontend/fixtures/parser_nominal_declarations.json`. Keep 28 cases, each source at most 64 KiB: 12 `oracle`, 11 `unsupported`, and 5 `rejected`. The oracle adapter must pin-parse all 28 rows; it compares normalized AST only for the 12 `oracle` rows, and verifies that all 11 `unsupported` rows are pin-valid. The 5 `rejected` rows must be pin-rejected with the expected candidate issue span. Every non-Complete candidate row exposes `ast: null`. Generic module and class headers admit distinct plain constant type-variable names, with an optional trailing comma; duplicate names are syntactically Rejected. Multiline/commented lists are pin-valid but `Unsupported` here. Enum generic headers are Rejected by the pin. Splat type variables and Crystal's `splat_index` remain deferred and must not be represented by a lossy approximation in this slice.

The 12 `oracle` case IDs are `module_only`, `nested_declaration_matrix`, `generic_class_header`, `generic_module_header`, `abstract_class`, `private_protected_wrappers`, `reopened_module_contributions`, `absolute_declaration_and_super_paths`, `space_after_path_separator`, `require_then_module`, `same_name_class_struct_contributions`, and `nested_then_qualified_reopening`.

The 11 `unsupported` case IDs are `public_enum`, `space_before_path_separator`, `generic_superclass_application`, `qualified_function_type`, `generic_function_type`, `union_function_type`, `qualified_expression`, `method_in_nominal_body`, `instance_variable_type_declaration`, `class_variable_type_declaration`, and `enum_member_assigned_value`.

The 5 `rejected` case IDs are `missing_class_name`, `missing_superclass_path`, `missing_enum_base_path`, `missing_owned_end`, and `nested_require`.

Historical pre-increment behavioral RED: with the same `module_only` bytes, canonical S0 observed `Unsupported` at `[0,6)` where the pin produced `ModuleDef`. The recorded post-increment assertion exits 0 after checking `Complete`, a non-nil tree, and `ModuleDef` root, then prints the literal `UNEXPECTED_MODULE_GREEN`; it does not print normalized AST. This is a root scratch replay, not a committed pre-increment test; normalized AST is checked by the complete differential. The pre-increment generic-function-type guard was `Rejected` while the qualified and union forms were `Unsupported`; in the historical 28-row profile all three were `Unsupported` with no tree. In the current 43-row fixture, `qualified_function_type` is already `oracle`; `union_function_type` is `oracle` after the measured successor correction, while `generic_function_type` remains `unsupported`. The -05 nominal profile passed all 43 pinned parses and 26 AST comparisons.

## Original bounded canonical command (historical 28-row profile)

Run the parser differential through the existing `compare_native_slice.run_bounded`; do not invoke unbounded subprocesses from the acceptance path. Use the verified S0 executable, repository root, private caches/TMPDIR, exact SDK and DeveloperDir, and unset `LDFLAGS`/`CPPFLAGS`. The bounded command's child argv is:

```text
python3 tools/candidate/compare_parser_slice.py \
  --fixture spec/frontend/fixtures/parser_nominal_declarations.json \
  --candidate tools/candidate/parser_slice_projection.cr \
  --crystal .cache/oracle/crystal-73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/source/.build/crystal \
  --profile nominal-declarations
```

Invoke that argv with `run_bounded(args, cwd=repo_root, env=private_s0_env, timeout=120, label="nominal-declaration-parser-differential")`. `private_s0_env` sets `CRYSTAL_PATH` to exactly the pin's `lib:src`, `CRYSTAL_CACHE_DIR` and `TMPDIR` under a new `/private/tmp/adamas-v2-nominal-...` run directory, `SDKROOT=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk`, and `DEVELOPER_DIR=/Library/Developer/CommandLineTools`; remove `LDFLAGS` and `CPPFLAGS`. Verify the manifest and executable identity locally before the run. Do not download, install, use Homebrew Crystal, touch global caches, or make network calls. Expected differential signal is exactly `28 rows; 28 pinned parse checks; 12 AST comparisons`, exit 0.

## Original DoD commands and signals (historical 28-row profile)

Focused parser/native specs under canonical S0, with private cache/TMPDIR and exact `CRYSTAL_PATH`:

```text
env -u LDFLAGS -u CPPFLAGS \
  SDKROOT=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk \
  DEVELOPER_DIR=/Library/Developer/CommandLineTools \
  CRYSTAL_PATH="$PWD/src:$PWD/.cache/oracle/crystal-73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/source/lib:$PWD/.cache/oracle/crystal-73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/source/src" \
  CRYSTAL_CACHE_DIR=/private/tmp/adamas-v2-nominal-spec-cache \
  TMPDIR=/private/tmp/adamas-v2-nominal-spec-tmp \
  "$PWD/.cache/oracle/crystal-73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/source/.build/crystal" \
  spec spec/frontend/lexer_spec.cr spec/frontend/parser_slice_spec.cr \
  spec/frontend/nominal_declarations_spec.cr spec/native/nominal_declaration_guard_spec.cr
```

Expected: exit 0, zero failures/errors/pending. Specs check token/trivia spans; relative/global paths and separator whitespace; newline/comment trivia after `::` returning Unsupported at the first gap while missing/non-constant segments remain Rejected at the significant item/EOF; all declaration and wrapper payload defaults; exact declaration/end spans; nested declaration ownership errors; ordered reopened nodes; no syntax-to-resolution leakage; unsupported/rejected no-tree status; default budget behavior; and old parser profile preservation.

Then run the full suite with the same S0, SDK, private environment, and `"$PIN" spec`. Expected: exit 0, zero failures/errors/pending; record the observed example count rather than predicting it.

Formatting check for only owned Crystal files:

```text
"$PIN" tool format --check \
  src/adamas_v2/frontend/lex_item.cr src/adamas_v2/frontend/lexer.cr \
  src/adamas_v2/frontend/syntax_node.cr src/adamas_v2/frontend/parser.cr \
  spec/frontend/lexer_spec.cr spec/frontend/parser_slice_spec.cr \
  spec/frontend/nominal_declarations_spec.cr spec/native/nominal_declaration_guard_spec.cr
```

Expected: exit 0 and no formatting changes. The native guard uses the dedicated nominal spec path above.

Native guard observed signal: two real `SourceRevision` inputs containing admitted module syntax parse Complete, then compilation returns `UnsupportedSyntax` with no executable path and no output or staging artifact. The guard does not capture stdout or execute generated code. Keep native production files unchanged.

After implementation, rerun the full-source probe only as a diagnostic and report lexer status/range independently of parser status/tree. Do not make a byte-frontier monotonicity assertion or claim `source_revision.cr` has advanced to parser grammar; `@@mutex` is an earlier eager-lexer stop and remains unadmitted here.

## Original order and review gates (historical 28-row profile)

1. Confirm the exact S0 executable, manifest, frozen inputs, and fixture source bytes before the bounded changes.
2. Keep both fail-before assertions: the recorded module-only Complete/ModuleDef mismatch and generic function type Rejected-vs-Unsupported.
3. Implement token and syntax payload changes with parser guards in the same slice. Every legacy node validates absence/defaults for new metadata; every new node has a total normalization case.
4. Add fixture/spec evidence before broadening implementation. Run bounded differential, focused specs, native no-artifact guard, full specs, and format check.
5. Adversary review attacks path trivia, nested `end` ownership, empty bodies, same-name class/struct and generic reopenings, function-type regressions, malformed headers, and native admission. Any regression blocks the commit.
6. Commit only the exact owned implementation, fixture, test, adapter, guard, and design paths after DoD passes. The bounded DoD now passes; this record does not authorize additional production changes.

## Historical recorded outcome (28-row profile)

The root replay of the canonical S0 nominal differential passed all 28 rows and 12 AST comparisons. The full v2 repository suite passed 129 examples with zero failures, errors, or pending cases. Existing parser regressions passed for core (158 rows/117 AST), typed functions (17/13), and source-unit syntax (24/12); supplemental nominal/function/operator/trailing-comma fixtures passed. The root replay caught both semantic mutants through the unchanged comparator (12 global-path AST mismatches and 6 AST mismatches after a one-line mutation reversed child emission for every non-parenthesized `Expressions` node). See the evidence packet for exact immutable input, command result and log references.

The bounded formatter check passed for the nine Crystal production/spec/projection files in scope. The focused native guard demonstrates only fail-closed compilation for two complete module syntax inputs (UnsupportedSyntax, no executable path, no output/staging artifact); it does not run generated code. The independent full-file probe remains diagnostic at eager-lexer frontier `[227,2628)` and establishes no prefix parse acceptance. No resolver, general compiler, upstream compiler/stdlib suite, full-source parse, or bootstrap stage is admitted.

## Successor note: nominal function-type union projection (VERIFIED within the -05 gate scope)

The 28-row fixture partition and its `qualified_function_type` / `union_function_type` unsupported classifications above are historical. The current fixture partition is 43 rows: 26 `oracle`, 9 `unsupported`, and 8 `rejected`. `qualified_function_type` was already `oracle`; the bounded correction changed only `union_function_type` to `oracle`, while `generic_function_type` remains `unsupported`. The -05 nominal profile measured all 43 pinned parses and 26 AST comparisons.

Projection is limited to a flat Path-only `UnionType` used as a parameter restriction on a direct root `FunctionDef` (root `Def` or direct `Def` child of a non-parenthesized root `Expressions`). The fixture, candidate projection, and embedded Pin adapter carry that scope. No parser grammar, native behavior, or V5 map/identity changes are included. The -05 full preservation gate passed; this does not establish projection in method, nested, return, generic-argument, or other-owner positions.
