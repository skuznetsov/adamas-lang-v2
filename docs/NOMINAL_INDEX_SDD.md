# Nominal Declaration Index SDD

**Status:** **VERIFIED** at the captured-unit boundary below. Root independently passed focused and full repository checks, reviewed the implementation paths, and returned `ROBUST` for this scope ([evidence packet](../.landmark/evidence/nominal-index.json)).
**Frontier:** one captured source unit's explicit nominal declaration inventory and exact direct-namespace query.
**Compatibility authority:** Crystal 1.21.1 commit `73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef`, compiler SHA-256 `5f590888d9d47b135afb1c3947c143b29ba3c10f89baabd6596bf215e1e44b88`, toolchain manifest SHA-256 `daa014fa2f20b10327444b59164c996cee8356267b86aa34572d8d58bf5e1701`.

## Contract and scope

`NominalIndexBuilder.build` accepts a `ParseResult` whose in-process `Parser.parse` returned `Complete`. It validates the tree's revision, arena, node references, and spans, inventories all explicit module/class/struct/enum declarations in source order, replays registration, and seals an immutable snapshot before exposing queries. This first slice trusts the in-process parser result; it does not reparse or claim to prove provenance for an arbitrarily constructed public `ParseResult`.

`captured_nominal_inventory_complete?` means the explicit nominal syntax in this one captured tree was inventoried. It does not mean project or Crystal namespace closure. `require` is recorded as syntax and is never loaded. A non-Complete parse result (`Rejected`, `Unsupported`, or `BudgetExceeded`) produces `Unavailable` with no tree or partial index. A definite same-slot kind or explicit generic-header incompatibility produces `Rejected` with its reserved slot identity. Unresolved parents remain ordered events in an otherwise `Indexed` snapshot.

Public lookup modes stay distinct:

| Mode | First-slice behavior |
|---|---|
| `ExactDirectNamespace` | Follows only explicit, resolved captured-unit namespace slots. Returns `Found`, `AbsentWithinCapturedUnit`, `Unknown`, or `Error`. A negative answer is scoped to the exact captured unit and direct namespace. |
| `TypeContext` | Always returns `Unknown(OrdinaryTypeLookupNotImplemented)`, retaining relevant captured closure reasons and source refs, including unresolved registrations and `require`. |
| `DeclarationPrefixRegistration` | Reserved for builder internals; public queries return `Unknown` rather than invoking registration. |

An `Unknown` contains reasons, observed candidate slots when available, and source event refs. `Unknown` is not absence. The public snapshot and result APIs return defensive collection copies; mutating a returned collection cannot change a sealed index.

## Component boundaries

The implementation is divided by responsibility rather than one growing builder:

| Source | Responsibility |
|---|---|
| `src/adamas_v2/semantic/nominal_index_types.cr` | Immutable value types for slot identity, snapshot-owned handles, contributions, events, uncertainty footprints, and typed outcomes. |
| `src/adamas_v2/semantic/nominal_inventory.cr` | Validates one complete tree and performs the only full-tree declaration/require traversal. It does not resolve names or mutate registration state. |
| `src/adamas_v2/semantic/nominal_prefix_resolver.cr` | Applies declaration-prefix rules using a read-only view of captured slots and uncertainty. It neither reserves slots nor performs ordinary type lookup. |
| `src/adamas_v2/semantic/nominal_registration.cr` | Replays ordered contributions, reserves slots, applies compatibility checks, and retains unresolved events. Its kind table is updated at reservation time, so reading an existing kind is constant-time. |
| `src/adamas_v2/semantic/nominal_snapshot.cr` | Copies the completed registration image into immutable snapshot-owned storage. It does not call back into inventory or replay. |
| `src/adamas_v2/semantic/nominal_query.cr` | Reads sealed state for exact direct-namespace queries and `TypeContext`; the snapshot query adapter is a thin delegation only. |
| `src/adamas_v2/semantic/nominal_index.cr` | Thin composition of inventory, replay, sealing, and typed build outcomes. |

The dependency direction is value types → inventory and resolver → replay → sealed snapshot → query. The facade composes those operations. Only `src/adamas_v2.cr` requires the facade. The snapshot stores no parser, process, filesystem, environment, compiler, or mutable builder handle.

## Identity and compatibility

The slot identity is:

```text
NominalSlotKey = (resolved_parent_namespace_slot, terminal_identifier)
```

Declaration kind, generic-header shape, raw path spelling, and source order are not key components. Parent resolution comes first; the candidate then reserves or retrieves one parent/name slot and checks kind/header compatibility against it. This keeps class/struct and enum/class declarations from becoming separate accepted shells. Pinned `top_level_visitor.cr` reads the same `scope.types[name]` slot for these declaration categories (SHA-256 `de3613842567307b44f43d823010b653122c7a1894560fee96231cc010997933`, lines 1285–1293, 79–96, 266–278, and 671–680).

Generic compatibility is directional, but the captured-unit index does not know the ambient shell's header. `generic_header == nil` means that this capture has no observed explicit header; it does not prove a semantic non-generic slot. A later headerless contribution is accepted and does not erase an observed explicit header. If a headerless captured contribution precedes the first explicit `T`, the candidate retains `T` as an observed header and records the event as `CompatibilityUnknown` with a slot-scoped `GenericHeaderCompatibilityNotClosed` footprint and source ref. Queries that reach that slot return `Unknown`. The pin accepts this shape for ambient generic `Array(T)` and `Indexable(T)` (fixture hashes and logs are in the focused evidence packet). A later explicit header must match the already observed ordered parameter names; `T` then `U` is rejected because the captured contributions themselves are definitely incompatible.

The pin rejects a headerless-first then generic reopening for a unique, otherwise absent name. This candidate deliberately returns `Unknown`, because a single captured unit cannot prove the ambient name was absent or non-generic. The full semantic registry can make the stronger rejection only after the relevant namespace and ambient shell are closed. The pin checks `node.type_vars` only when present (`top_level_visitor.cr:90–96, 272–278`); this candidate preserves that direction without treating an unobserved header as a known fact.

Lexical declaration owner and resolved semantic parent are separate. Absolute declaration paths start at captured root. Relative paths use the current captured namespace, not ordinary type-context lookup. The pin's declaration-prefix visitor disables lexical namespace fallback, but semantic `Type#parents` still participate; `Type#parents` are ancestor objects, not the lexical owner. A class can have implicit semantic parents without a written `<`, so a qualified declaration beneath a class owner remains unresolved in this slice.

## Closure and unresolved registrations

The pin can autovivify a missing qualified prefix as a module. The captured unit alone cannot prove that prefix absent: it may name a builtin, prelude entry, or declaration from another unit. The bounded pinned fixture

```crystal
class Object::NominalPrefixAmbientProbe
end
class Object
end
```

exits 0 (fixture SHA-256 `7069ca958ba608afaeba1bae4717be9d37b85ad9a9a949f1a246d78c99bd7e5e`). Therefore the first index deliberately does not synthesize a missing parent from a one-unit miss. It retains the declaration event as `UnresolvedParent` and returns scoped `Unknown` where that event could affect the query.

Each uncertainty footprint preserves its source event and candidate path names. An unresolved parent has no captured parent slot, so it can potentially affect more than its lexical subtree. Descendants inherit the uncertainty. Negative lookup is governed by the query-specific footprint check, not the broad `namespace_closure` flag alone: a query is `Unknown` when a footprint can affect a traversed `(parent slot, name)`; a disjoint direct path may still be answerable. This conservatism is intentional when another semantic parent, alias, required unit, or ambient namespace could change the resolution.

Visibility wrappers, explicit superclass paths, enum base paths, and abstract-class shape differences retain typed uncertainty where their compatibility is not modeled. They do not become false kind conflicts. `require` refs are retained and make project-visible `TypeContext` misses unknown. Exact direct queries do not load files.

## Evidence and remaining boundary

Pinned discriminators include:

- Root/local same-terminal declarations and absolute paths are accepted under distinct parents by the pin (`relative_vs_absolute_namespace_parent.cr`, SHA-256 `913239720d315a4b213b851e168bd87d2aadf8e2928dcaa46b1a8ace1f8d15c4`; bounded report SHA-256 `f0efe79785f28b29c79f42f414a85e79bacfcf6dd818d3c71239b5c2939f9696`). When a prefix is not explicitly known in the captured unit, this candidate preserves `Unknown` instead of claiming those slots.
- `relative_prefix_root_only.cr` demonstrates declaration-prefix lookup does not fall back to the lexical root namespace (pinned compile exits 0; fixture SHA-256 `782da653b61425e5401eb4b5f9b192e2ef737c3dc158cf25891a0ae95cb5a24e`). Ordinary type lookup has separate lexical fallback behavior.
- Same-parent class/struct conflict exits 1 with the pinned kind diagnostic (source SHA-256 `bbbefe31e9f65c173c7e6c88f7ac75d6bd5e73e71c66ffbb5f67b0f0b2a7b6bf`; bounded log SHA-256 `acefa44d564906c147d173853c60bf1370b9121549c31627df6b5ee51aa56df4`). The candidate also tests enum/class collision against one slot.
- Generic class and module reopening results are forward/reverse `0/1`; these pin outcomes constrain the compatibility direction but the candidate keeps reverse unique-name cases `Unknown` until ambient closure is available. The pinned ambient `Array` and `Indexable` headerless-then-generic probes both exit 0 (fixtures `/private/tmp/adamas-v2-nominal-ambient-generic/array_reverse.cr` SHA-256 `865a4c6dcc731ec4b31dac47ec1f9c6a88f5078f8432710c4907d2b262cbb15b` and `indexable_reverse.cr` SHA-256 `9cccbfcd4d7a94ea2803e2b5591584bbd13f8975a03c2614086b959503b87b88`; bounded logs are empty). Root independently replayed them with linker-warning log SHA-256 `7b0ef3189fcd86dcdd4fc70b3b9e8ef2a1c7117a541c53b17a3ad47d260d2743`.
- Generic instance field lookup prints `Int32` then `String` for its two instantiations (fixture SHA-256 `a7562088e8773f3d20b5d03ab0e0de20526a1e13369a560c27e47aa2a0d9cf1b`, root result SHA-256 `0b2a950b51a433085c340f7e3c8272177f323ee4acc8e892f7815fc0b8e8de83`). It is pressure evidence for later generic demand work and remains outside this nominal-index capability.

Behavioral coverage is in `spec/semantic/nominal_index_spec.cr`. It includes ambient generic unknown-baseline cases, observed `T`/`U` conflict, ambient `Object` prefix and private-parent guards, scoped `Unknown` propagation, independent ownership errors, TypeContext reasons/refs, immutable returned observations, and no-tree parse outcomes. Root independently ran the focused pinned suite (9 examples), the parser/native guard integration (10 examples), and the full repository suite (138 examples), all with 0 failures, errors, or pending; records and log hashes are in the [evidence packet](../.landmark/evidence/nominal-index.json). Root's source/dependency review found no hidden filesystem, process, environment, or compiler delegation and no mutable publication leak. The post-freeze guard-ablation mutant produced the two expected behavioral failures in 9 examples, showing sensitivity to both the reverse unique-name guard and ambient `Array` generic-header guard. Root's adversary verdict is **ROBUST** only within the captured-unit index contract. The earlier candidate RED was observed before implementation correction but its full source state was not frozen; the packet records it as an unfrozen development observation, not a replayable lineage.

This is not ordinary Crystal name/type resolution, method/overload resolution, generic instantiation, alias/constant or macro expansion, layout/ABI, code generation, linking, or full source/stdlib closure. It does not claim `fullTypedIR`; `ScalarIR` remains a bounded lowering projection. Evidence must be refreshed if the pin, parser tree ownership, declaration-prefix behavior, fixture bytes, target, SDK, or lookup closure changes.
