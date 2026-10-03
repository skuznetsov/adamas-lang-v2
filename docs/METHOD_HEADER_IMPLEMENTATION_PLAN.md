# Parenthesized nominal method headers: implementation record

Status: **VERIFIED for the bounded method-header syntax and AST-projection slice.** See [the SDD](METHOD_HEADER_SDD.md) for the admitted boundary and non-claims. Verification was performed on a stable working-tree snapshot based at HEAD `326b9c8a418d576faf8120ffd803371cb6b964ff`; the records bind the actual source bytes before and after each run.

## Changed surface

The producer changes are in `src/adamas_v2/frontend/method_parser.cr`, `src/adamas_v2/frontend/syntax_node_callable_validator.cr`, and `src/adamas_v2/frontend/syntax_tree_validator.cr`. The pin projection change is in `tools/candidate/source_span_pin_normalizer.py::_method`, with explicit schema selectors that preserve historical defaults. The directly associated specs are `spec/frontend/method_header_spec.cr`, `source_span_parser_spec.cr`, `untyped_method_parameter_spec.cr`, `generic_type_guard_spec.cr`, and `parser_slice_spec.cr`. The focused gate also runs unchanged generic-syntax, typed-default, and native source-span guards as preservation controls.

The key invariants are source-ordered `MethodSignature` children, spans that own the measured parentheses/result colon, explicit results on every admitted parenthesized receiver signature (including `()`), and tree-free outcomes for guarded annotations and shapes. Receiver parameter/result parsing retains the default type position. The receiver-generic control remains `Unsupported` without a tree.

## Completed gates

| Gate | Evidence |
| --- | --- |
| Focused syntax, forged-tree, migration, and preservation specs, including native source-span fail-closed guards | 205 examples passed. Record: `.cache/oracle/verification/class-variable-call-block-implementation/runs/method-header-focused-20261003-04/record.json`, SHA-256 `1796a04fe6a74e5e4c364afce8d0de1298969d27e986f1280b9957296b87522c`. |
| Crystal formatting | `tool format --check` passed for the three changed Crystal source files and five changed specs. Record: `.cache/oracle/verification/class-variable-call-block-implementation/runs/method-header-format-20261003-03/record.json`, SHA-256 `bd0af3b64b1870411390288312d9f24a8d080557f7a2d39669ddb0b0afd21ce7`. |
| Full source-span / AST projection | 15 current method wires matched 122 pin AST nodes under explicit `generic-types-v2` and `call-block-full-ast-v1`; the pin-valid receiver-generic row remained tree-free `Unsupported`. The run also checked schema defaults, legacy-43 preservation, and generic-version controls. Native fail-closed behavior was exercised separately by the focused specs. Record: `.cache/oracle/verification/method-header-implementation/preparation/runs/method-header-source-span-20261003-01/record.json`, SHA-256 `5cb6240faa108c22c9667a7725d8af23034bd675ff2511ff7ea47818553c37ac`. Its 29 reused generic wires are historical outputs, not fresh method-header captures. |
| Full Adamas v2 spec suite run by pinned Crystal | 449 examples passed with 0 failures, errors, or pending examples. Record: `.cache/oracle/verification/class-variable-call-block-implementation/runs/method-header-full-spec-20261003-02/record.json`, SHA-256 `69f297b955b71155b94220878e20be3b0faa83b99fcac67abb52805e4ea99e63`. |
| Fresh source-closure status | 50 sources / 520,949 bytes; all 50 pin parses were accepted, while the candidate returned 1 `Complete` and 49 `Unsupported`. Candidate status and phase are unchanged from the preceding capture; 15 source rows have first-diagnostic changes, and 3 source files have changed source identities. Full-projection and parity fields remain open for every source. Result: `.cache/oracle/verification/class-variable-call-block-implementation/closure/method-header/run-fresh/source-closure-result.json`, SHA-256 `16a1682b2eb908182d3a5f8a21a13229e77f841a1c2c1e8aa47e3309ce785c86`. This is a status census, not a whole-source parity or completion claim. |

The two pin-only full-AST records referenced by the SDD cover 16 accepted exact-source rows / 132 nodes. Their captured candidate snapshot was 50 files / 516,152 bytes; it predates the current 520,949-byte closure snapshot. The syntax evidence remains tied to those exact inputs. The focused and full-spec runs each exited 0 with the same 184-byte nonfatal linker warning on stderr; their records preserve the warning digest.

## Reproduction route

Use the existing bounded runner from the repository root. Each refresh needs a fresh no-clobber label, current 50-source bindings, the cached pin executable below, and the runner's existing 120-second / 1 MiB limits. The records above are the completed runs; the following command shapes are for a future refresh and must use new labels.

```sh
PY='/opt/homebrew/Caskroom/miniconda/base/bin/python3.12'
RUNNER='.cache/oracle/verification/class-variable-call-block-implementation/run_bounded.py'
CRYSTAL='/Users/sergey/Projects/Adamas/adamas_v2/.cache/oracle/crystal-73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/source/.build/crystal'
FOCUSED_LABEL='method-header-focused-YYYYMMDD-NN' # Replace with a fresh unused label before running.

"$PY" -B "$RUNNER" --label "$FOCUSED_LABEL" --expected-source-count 50 --timeout 120 \
  --input spec/frontend/method_header_spec.cr \
  --input spec/frontend/source_span_parser_spec.cr \
  --input spec/frontend/untyped_method_parameter_spec.cr \
  --input spec/frontend/generic_type_syntax_spec.cr \
  --input spec/frontend/generic_type_guard_spec.cr \
  --input spec/frontend/typed_parameter_defaults_spec.cr \
  --input spec/native/source_span_guard_spec.cr \
  --input spec/frontend/parser_slice_spec.cr \
  -- "$CRYSTAL" spec \
  spec/frontend/method_header_spec.cr \
  spec/frontend/source_span_parser_spec.cr \
  spec/frontend/untyped_method_parameter_spec.cr \
  spec/frontend/generic_type_syntax_spec.cr \
  spec/frontend/generic_type_guard_spec.cr \
  spec/frontend/typed_parameter_defaults_spec.cr \
  spec/native/source_span_guard_spec.cr \
  spec/frontend/parser_slice_spec.cr
```

For each refresh, choose a fresh unused label. The focused command above initializes a shell-safe example value; replace its date and sequence with an unused value. Quote executable and variable expansions. For formatting, use the same runner and bounds with `--input` for each of the eight paths in the format record, and run `"$CRYSTAL" tool format --check` followed by those exact paths. For the full suite, pass the eight focused spec inputs to the runner and run `"$CRYSTAL" spec` with no spec-file arguments; the runner binds the full `spec/` tree. For AST parity, use the existing source-span comparison route and explicit selectors recorded in `method-header-source-span-20261003-01`; do not use reused generic wires as newly captured method evidence. If ignored records are unavailable or any bound input has changed, prepare and review a fresh bounded capture instead of treating these command shapes or hashes as a substitute for the run.

## Historical falsifier and recovery

The pre-change RED record is `.cache/oracle/verification/untyped-method-parameter-implementation/runs/method-header-red-20261003-01/record.json` (SHA-256 `75b7bf77ab09e3ee3c623e54f5328492bd358647c18d78b1239cfa92264319ba`): 5 examples, 2 intended failures, and 0 errors. It records the valid `Int32` final-type-before-close header being rejected at `[27,28)` before this slice. It is not current parser evidence. Focused run `-01` also contains a stale generic line-feed expectation; formatter run `-01` was a formatting-only failure; full-suite run `-01` contained a stale receiver-owner expectation; closure `manifest-01` phase stopped at a scratch-directory setup error, before a closure run phase or compiler execution, and produced no closure result. The current successful records use later labels and stable inputs. The old records remain useful lineage but do not qualify current behavior.

The main residual risk is future drift among parser cursor handling, source-layout validation, whole-tree receiver ownership, and pin projection. Refresh the focused, format, AST, and closure records when any bound producer, consumer, spec, fixture, pin executable, or schema changes. A closure-status improvement does not close AST parity. Roll back this increment by reverting its three producer files, the `_method` normalizer change, and the directly associated spec changes together; retain the established source-count, byte, parser-depth, node, and execution caps.

The verified result is limited to the listed method-header syntax and exact AST comparisons. Crystal semantic type inference, default evaluation, full language/stdlib compatibility, whole-source AST parity, and S0–S3 self-bootstrap remain open.
