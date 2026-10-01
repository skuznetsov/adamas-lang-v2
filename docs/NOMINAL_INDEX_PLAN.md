# Nominal Declaration Index Plan

**Status:** **VERIFIED** at the captured-unit contract; root independent verification and adversary review completed. The full compiler and stdlib objective remains open.

## Goal and rollback boundary

Build an immutable, captured-unit inventory for explicit module/class/struct/enum declarations, preserve every ordered event, reserve resolved nominal slots by parent plus terminal name, and expose exact direct-namespace queries with conservative `Unknown` where captured facts do not close lookup. The capability is intentionally smaller than Crystal type or project lookup.

The nominal index is one coherent change. Its exact ownership is:

- `src/adamas_v2/semantic/nominal_index_types.cr`
- `src/adamas_v2/semantic/nominal_inventory.cr`
- `src/adamas_v2/semantic/nominal_prefix_resolver.cr`
- `src/adamas_v2/semantic/nominal_registration.cr`
- `src/adamas_v2/semantic/nominal_snapshot.cr`
- `src/adamas_v2/semantic/nominal_query.cr`
- `src/adamas_v2/semantic/nominal_index.cr`
- one `require` in `src/adamas_v2.cr`
- `spec/semantic/nominal_index_spec.cr` and the fixtures it consumes in `spec/semantic/fixtures/`
- `docs/NOMINAL_INDEX_SDD.md`, this plan, two `.gitignore` whitelist entries, and the identity paragraph/key edit in `docs/SEMANTIC_SDD.md`.

No parser/frontend, pin/oracle manifest, native lowering, source-closure, or unrelated semantic files are owned by this change. Rollback is the exact-path semantic-index commit after root review; do not stage or commit before that review.

## Implementation shape

1. Collect one trusted in-process `Parser.parse` result only when status is `Complete`. Validate revision/arena/node refs/spans, then traverse once to capture ordered declaration and `require` facts before registration.
2. Resolve declaration prefixes only against explicitly captured namespace slots. Keep relative registration distinct from ordinary type lookup. If a parent prefix is missing or semantic parent/visibility facts are not represented, retain the ordered event and a conservative uncertainty footprint; do not invent an empty scope or synthetic module.
3. Replay declarations in source order. Reserve by `(resolved parent slot, terminal identifier)` before compatibility checks. Preserve every observed explicit generic header; allow a later headerless reopening without erasing it. A headerless-only captured slot has an unknown ambient generic baseline, so a later explicit header is retained with `CompatibilityUnknown` and a slot-scoped footprint rather than rejected. Reject differing explicit headers among captured contributions and definite same-slot kind conflicts.
4. Seal copied immutable slot, event, require, path, and uncertainty data. The snapshot owns exact revision and arena identity; cross-snapshot namespace handles and foreign path refs return typed errors.
5. Keep query logic separate from storage. `ExactDirectNamespace` uses per-query footprint checks before returning absence. `TypeContext` always remains `Unknown(OrdinaryTypeLookupNotImplemented)` and includes relevant captured closure reasons/source refs. `DeclarationPrefixRegistration` is internal and never invokes replay through a public query.

The seven source files follow the reviewed DAG: immutable contract types → inventory/resolver → ordered replay → snapshot → query, with a thin facade composing phases. The replay maintains an O(1) slot-kind table at reservation time rather than rescanning slots per declaration.

## Verification and current signals

All test compiler runs use pinned Crystal 1.21.1 (`73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef`) through `tools/candidate/compare_native_slice.py`'s bounded runner, with its verified manifest, private temporary cache/TMPDIR, pinned `CRYSTAL_PATH`, and the manifest SDK. No network, global install, or unrelated process termination is involved.

| Check | Command shape | Current signal |
|---|---|---|
| Pin and manifest gate | `python3 scripts/prepare_oracle.py --verify` under `run_bounded` | Pass; compiler SHA-256 `5f590888d9d47b135afb1c3947c143b29ba3c10f89baabd6596bf215e1e44b88`; verified source and SDK identity. |
| Focused candidate behavior | pinned `.build/crystal spec spec/semantic/nominal_index_spec.cr` under `run_bounded` | Root independent pass: `/private/tmp/adamas-v2-source-unit-root/root-nominal-index-focused-result.json`, exit 0, 9 examples, 0 failures, 0 errors, 0 pending; log SHA-256 `2dd416de865d3d46f7d6374e8f51260b4091be4065d9df47cf405d3487d7ee18`. |
| Ambient prefix pin discriminator | pinned `.build/crystal build` on `class Object::NominalPrefixAmbientProbe; end; class Object; end` | Pass; exit 0, fixture SHA-256 `7069ca958ba608afaeba1bae4717be9d37b85ad9a9a949f1a246d78c99bd7e5e`. Supports retaining an unobserved root prefix as Unknown. |
| Ambient generic-header pin discriminators | pinned `.build/crystal build` on headerless `Array` then `Array(T)`, and headerless `Indexable` then `Indexable(T)` | Both pass; exit 0. Fixture SHA-256 values `865a4c6dcc731ec4b31dac47ec1f9c6a88f5078f8432710c4907d2b262cbb15b` and `9cccbfcd4d7a94ea2803e2b5591584bbd13f8975a03c2614086b959503b87b88`. Candidate preserves the explicit header and reports compatibility Unknown. |
| Parser AST integration and native guards | pinned `.build/crystal spec spec/frontend/nominal_declarations_spec.cr spec/native/nominal_declaration_guard_spec.cr` under `run_bounded` | Root independent pass: `/private/tmp/adamas-v2-source-unit-root/root-nominal-index-parser-native-guards-result.json`, exit 0, 10 examples, 0 failures, 0 errors, 0 pending; log SHA-256 `554eb5a497a8ab9b520b74dc945a876b6ee3b4c69407f2c25170f8a52a326764`. |
| Full candidate repository suite | pinned `.build/crystal spec` under `run_bounded` | Root independent pass: `/private/tmp/adamas-v2-source-unit-root/root-nominal-index-full-specs-result.json`, exit 0, 138 examples, 0 failures, 0 errors, 0 pending; log SHA-256 `5e568e6e2898cf130bbfbb90365d74197ef5c66849bcd8de7c5345abd7c4fb51`. |
| Guard-ablation sensitivity | one-line scratch mutant restoring rejection when no explicit header was observed | Expected failure: `/private/tmp/adamas-v2-source-unit-root/root-nominal-index-guard-ablation-result.json`, exit 1, 9 examples / 2 behavioral failures / 0 errors / 0 pending; log SHA-256 `d01d8233b4ff78431238f2a59071ca5d1fbf4c6a6e67a5bdbbdb79c19e29678d`. Both failures were `GenericHeaderConflict` on the unique reverse and ambient `Array` cases. This is post-freeze mutant sensitivity, not a historical RED replay. |
| Formatting and whitespace | pinned `crystal tool format --check` on owned Crystal files; `git diff --check` | Pass. |

Candidate semantic `RED` means a behavioral assertion against an implemented public builder/query API. A missing parser form/API or a parser `Unsupported`/`Rejected` result is not a semantic falsifier. Pin-only probes establish expected Crystal behavior; they are not candidate results.

## Adversary gates

Before root admission, check that:

- class/struct and enum/class collisions cannot fork separate accepted slots;
- generic `Name(T)` then `Name` preserves the observed header; headerless then explicit `T` reports compatibility Unknown without ambient closure; explicit `T` then `U` rejects; reverse unique-name pin rejection remains future closed-namespace pressure;
- qualified relative and absolute declarations select the same or different slot only when their captured parent paths prove that identity;
- unresolved registrations affect matching direct path queries, descendants inherit the footprint, and a provably disjoint exact query remains answerable;
- a missing root prefix such as `Object::X` cannot be guessed absent or synthesized from one unit;
- a private parent and its nested declarations remain unresolved before class/struct conflicts are considered;
- `TypeContext` returns `Unknown` and carries relevant closure reasons/source refs without attempting ordinary resolution;
- foreign path and namespace ownership failures are independently observable;
- `Rejected`, `Unsupported`, and `BudgetExceeded` parse results with no tree produce `Unavailable`, never an empty complete index;
- mutating returned arrays cannot mutate the sealed snapshot or query result.

Root reviewed the final frozen paths and direct dependencies; it found no hidden filesystem, environment, process, or compiler delegation and no mutable publication leak. Adversary verdict: **ROBUST** within the captured-unit contract only. The boundary trusts the in-process `Parser.parse` result and validates snapshot ownership; no reparse/second-parser provenance test is in scope. Independent verification is hash-bound to the 22 owned inputs in the packet and must be refreshed if those inputs, the parser ownership model, pin, or query contract changes.

## Explicit non-goals

This increment does not implement ordinary name/type lookup, semantic inheritance, method or overload inventory/resolution, fields or generic field instantiation, aliases/constants, macro expansion, project `require` closure, layout/ABI, native lowering, code generation, linking, or full source/stdlib closure. It does not promote the current scalar projection to fully typed IR. Those capabilities require their own captured input closure, falsifiers, and admitted contracts.
