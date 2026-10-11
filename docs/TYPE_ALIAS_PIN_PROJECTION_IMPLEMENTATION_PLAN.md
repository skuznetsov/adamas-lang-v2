# Implementation plan: selected TypeAlias Pin mapping

Status: **VERIFIED within the two captured fixture profile and Python normalization checks only.** The integration changes were tested as working-tree bytes based on HEAD `9377730246908376880fceaed66859fd7c299a81`; this record does not claim a post-commit run.

## Change and rollback boundary

The change adds selected TypeAlias and immediate flat Union mapping while preserving existing mapper families. The atomic implementation paths are the two mapper modules, the new checker, six fixture artifacts plus their capture manifest, and this SDD and plan. Roll back only those paths for this slice; preserve the earlier parser, V5 schema, and wire work.

## Definition of done and observed result

The DoD is two authentic fixture pairs that each produce full-member and selected Alias `Equal` comparisons with complete role accounting; exact source/owner/wire/helper-only refusal controls; and all seven bounded Python checks passing. The executed isolated Python 3.12.2 roster was:

```sh
/opt/homebrew/Caskroom/miniconda/base/bin/python3.12 -I -B -S spec/frontend/check_type_alias_pin_projection.py --mode supported
/opt/homebrew/Caskroom/miniconda/base/bin/python3.12 -I -B -S spec/frontend/check_source_closure_ast_comparison.py
/opt/homebrew/Caskroom/miniconda/base/bin/python3.12 -I -B -S spec/frontend/check_enum_def_pin_normalization.py
/opt/homebrew/Caskroom/miniconda/base/bin/python3.12 -I -B -S spec/frontend/check_source_closure_named_call_arguments_projection.py
/opt/homebrew/Caskroom/miniconda/base/bin/python3.12 -I -B -S spec/frontend/check_named_call_modifier_source_index.py
/opt/homebrew/Caskroom/miniconda/base/bin/python3.12 -I -B -S spec/frontend/check_type_alias_wire.py
/opt/homebrew/Caskroom/miniconda/base/bin/python3.12 -I -B -S spec/frontend/check_candidate_schema_v5_loader.py --repo-root . --implementation-root .
```

These are the child script/argument roster, not verbatim argv: every child used its own fresh `-X pycache_prefix`; exact argv and cache paths are in the aggregate result's `steps[].argv` and raw step receipts. The primary wrapper's `prepare` and `run` invocations are identified by `verification.runner.path` and SHA in the evidence packet.

Run06 passed all seven children with exit 0 and empty stderr. Root independently checked every bound physical input row, raw receipt, process-group cleanup, and cache absence. The result, exact source hashes, output hashes, and snapshot audit are in the [evidence packet](../.landmark/evidence/type-alias-pin-projection.json).

## Strongest falsifier and scope

The strongest false positive is matching only the Alias subtree while losing or misclassifying the containing ModuleDef or source roles. Both full-member equality and exact role accounting passed for both fixtures. The strongest authorization attack is an Alias-shaped node with a forged parent chain; wire-authenticated and helper-only owner/name/Union controls refused the declared invalid forms. The adversary verdict is **ROBUST only within the two-fixture profile**.

This gate is Python-only and consumes frozen captured Pin/candidate bytes. It is not a Crystal parser rerun, general TypeAlias semantic test, whole-repository Pin comparison, source-closure result, runtime check, or bootstrap closure. Refresh the gate when any bound implementation, validator, comparator, SourceIndex, schema/loader, or constructor-mapping dependency changes, or when fixture bytes, Pin schema, Python runtime/environment, or the roster changes; metadata-only prose edits do not substitute for or imply a rerun.
