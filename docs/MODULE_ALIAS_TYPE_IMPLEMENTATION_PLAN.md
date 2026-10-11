# Module Alias Type Implementation Plan

**Status: VERIFIED for the bounded syntax/ownership/current-V5 integration.** The executed code state was base HEAD `da9607dbfad27a1545a5ade4d074ccb2d08c9016` plus 23 dirty production/spec paths. The evidence does not describe execution at a later commit or at the final metadata bytes.

## Scope and atomic paths

The change admits a direct ModuleDef alias with one unqualified Path name and a Path or flat ordered Path-union value. Complete-tree validation requires the alias's direct NominalBody parent to be the final body of a direct ModuleDef. The current V5 schema, serializer, wire adapter, and current checker carry this node; V4 and historical V5 maps/fixtures remain closed. Constructor mapping and Pin capture are excluded.

The final atomic commit has 28 paths: these 23 implementation/spec paths plus the five documentation/evidence files listed after them.

Parser and ownership (14):

- `src/adamas_v2.cr`
- `src/adamas_v2/frontend/parser_types.cr`
- `src/adamas_v2/frontend/syntax_node.cr`
- `src/adamas_v2/frontend/type_parser.cr`
- `src/adamas_v2/frontend/nominal_declaration_parser.cr`
- `src/adamas_v2/frontend/nominal_member_parser.cr`
- `src/adamas_v2/frontend/syntax_source_layout.cr`
- `src/adamas_v2/frontend/syntax_node_declaration_validator.cr`
- `src/adamas_v2/frontend/syntax_node_shape_validator.cr`
- `src/adamas_v2/frontend/syntax_tree_validator.cr`
- `src/adamas_v2/frontend/type_composition_ownership_validator.cr`
- `src/adamas_v2/frontend/type_alias_ownership_validator.cr`
- `spec/frontend/module_alias_type_syntax_spec.cr`
- `spec/frontend/module_alias_type_ownership_spec.cr`

Current V5 transport (9):

- `tools/candidate/source_closure_candidate_schema_v5.json`
- `tools/candidate/source_closure_candidate_schema_v5.py`
- `tools/candidate/source_closure_candidate_tree/member_serializer.cr`
- `tools/candidate/source_closure_candidate_tree/wire.py`
- `tools/candidate/source_closure_candidate_tree/type_alias_wire.py`
- `spec/frontend/check_candidate_schema_v5_loader.py`
- `spec/frontend/candidate_schema_v5_named_argument_domain_spec.cr`
- `spec/frontend/check_source_closure_named_call_arguments_projection.py`
- `spec/frontend/check_type_alias_wire.py`

Documentation/evidence (5):

- `docs/MODULE_ALIAS_TYPE_SDD.md`
- `docs/MODULE_ALIAS_TYPE_IMPLEMENTATION_PLAN.md`
- `FEATURES.md`
- `LANDMARKS.md`
- `.landmark/evidence/module-alias-type-syntax.json`

## DoD and observed result

The fresh approved eight-step run passed: format check on 15 Crystal paths; focused parser/owner selection, 15 examples; full exact roster, 135 files / 1,662 examples / 0 failures / 0 errors / 0 pending; and five Python guards for current V5 loading, named-call wire, Case visibility wire, Case owner identity, and TypeAlias wire. All eight steps exited 0 with empty stderr; no timeout, output cap, or reader error occurred, owned process groups and cache prefixes were absent after cleanup.

Raw result: `/private/tmp/adamas-v2-alias-standalone-tests-20261011-09/execution-full-01/result.json`, SHA-256 `41f29a073032a0b7379ca356de20e034abe9a035baf45ad09d6fdee9482d46df`. Tested state: base HEAD `da9607dbfad27a1545a5ade4d074ccb2d08c9016` plus the exact 23 source/spec paths, not the final metadata revision. The 5,198 input bindings total 133,245,955 bytes; canonical snapshot SHA-256 `c51519a735a89f832ae5194f232d3e305aebe0a85e9c74be6b9a6f1ddce0af88`. Root independently post-read every binding and raw receipt. Prepared/before/after state files were byte-equal at 3,236,863 bytes, SHA-256 `5d7862c532817fc82edceed68e5e19e3e313c9ef5ea54b4e9399cc935968bff1`; physical post-read covered 4,703 files, 471 directories, 21 directory symlinks, 2 symlinks, and 1 expected absence. This guard does not claim an immutable live-input window or a fully closed SDK/library boundary.

Earlier attempts 01–08 and their setup/classifier/spec/runner failures are preserved in the evidence packet. They are not evidence against the final tested bytes and are not counted as passes.

## Reproduction environment and commands

From the repository root on the tested macOS toolchain, use the pinned Crystal checkout and one fresh canonical temporary directory. The full discovery command currently finds 135 spec files; the successful attempt used its explicit frozen roster, recorded with exact argv in the private result.

```sh
set -eu
PIN_ROOT="$PWD/.cache/oracle/crystal-73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/source"
CRYSTAL="$PIN_ROOT/.build/crystal"
PYTHON=/opt/homebrew/Caskroom/miniconda/base/bin/python3.12
export CRYSTAL_PATH="$PWD/src:$PIN_ROOT/src:$PIN_ROOT/lib:/"
export CRYSTAL_LIBRARY_PATH=/opt/homebrew/lib
export PATH=/opt/homebrew/opt/pkg-config/bin:/opt/homebrew/opt/llvm/bin:/usr/bin:/bin
export SDKROOT=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk
export DEVELOPER_DIR=/Library/Developer/CommandLineTools
export CC=/opt/homebrew/opt/llvm/bin/clang
TMPDIR="$(mktemp -d /private/tmp/adamas-alias.XXXXXX)"
export TMPDIR TMP="$TMPDIR" TEMP="$TMPDIR"
"$CRYSTAL" tool format --check src/adamas_v2.cr src/adamas_v2/frontend/parser_types.cr src/adamas_v2/frontend/syntax_node.cr src/adamas_v2/frontend/type_parser.cr src/adamas_v2/frontend/nominal_declaration_parser.cr src/adamas_v2/frontend/nominal_member_parser.cr src/adamas_v2/frontend/syntax_source_layout.cr src/adamas_v2/frontend/syntax_node_declaration_validator.cr src/adamas_v2/frontend/syntax_node_shape_validator.cr src/adamas_v2/frontend/syntax_tree_validator.cr src/adamas_v2/frontend/type_composition_ownership_validator.cr src/adamas_v2/frontend/type_alias_ownership_validator.cr spec/frontend/module_alias_type_syntax_spec.cr spec/frontend/module_alias_type_ownership_spec.cr tools/candidate/source_closure_candidate_tree/member_serializer.cr
"$CRYSTAL" spec --error-trace spec/frontend/module_alias_type_syntax_spec.cr spec/frontend/module_alias_type_ownership_spec.cr
"$CRYSTAL" spec spec
"$PYTHON" -I -B -S spec/frontend/check_candidate_schema_v5_loader.py --repo-root "$PWD" --implementation-root "$PWD"
"$PYTHON" -I -B -S spec/frontend/check_source_closure_named_call_arguments_projection.py
"$PYTHON" -I -B -S spec/frontend/check_case_when_visibility_wire.py
"$PYTHON" -I -B -S spec/frontend/check_case_owner_identity_wire.py
"$PYTHON" -I -B -S spec/frontend/check_type_alias_wire.py
```

The attempt09 runner used isolated child environments and recorded all eight exact argv and output digests. Keep TMPDIR, TMP, and TEMP set to the same newly created directory without a trailing slash; the earlier slash caused a measured SecureIO path rejection. These commands describe the relevant local checks, not a portability claim for other hosts.

## Risk, rollback, and decay

Risk is CAUTION because grammar and a closed V5 kind/map domain changed. The strongest failure mode is owner or union permission leaking into a forbidden context, or an old map being treated as current. The focused negative controls, complete-tree owner check, current/historical V5 controls, and exact roster are the guards. The implementation must be reverted as one atomic commit with `git revert <commit>` if a failure is found; stage only the exact 28 paths and keep unrelated work out.

Refresh behavioral evidence if any bound parser, validator, spec, schema, serializer, map, wire, checker, compiler/runtime/toolchain, or roster bytes change. Review source-link/report metadata revisions independently; do not claim the final prose bytes were executed in the gate. Pin mapping, full-member normalization/source closure, semantics, lowering/runtime, general compatibility, and bootstrap remain open.
