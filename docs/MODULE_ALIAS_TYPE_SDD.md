# Module Alias with Path-Union RHS — Frontier SDD

**Status: VERIFIED within the direct-module TypeAlias syntax, owner-validation, current V5 schema/wire, and regression scope below.** The gate ran at base HEAD `da9607dbfad27a1545a5ade4d074ccb2d08c9016` with the exact 23 Alias production/spec paths recorded in the evidence packet. It was not a run at the later documentation/commit state.

## Witness and admitted contract

The production witness is `src/adamas_v2/compiler/local_require_resolver.cr:17`:

```crystal
alias LocalRequirePathResult = LocalRequireTarget | LocalRequirePathFailure
```

A TypeAlias is admitted only as a direct child of a NominalBody that is the final direct body child of a ModuleDef. Its children are ordered as `[name Path, value Path | flat UnionType(Path arms)]`; the alias name is one unqualified Path segment. The parser uses the typed ModuleAlias position and existing Path, source-layout, and trivia policy. The union arms preserve source order and Path spellings/spans. This does not widen the Default union route or turn TypeAlias into TypeDeclaration.

The complete-tree owner validator rechecks the ModuleDef → final NominalBody → TypeAlias relation and validates the syntax node's shape and source layout. Current specs include positive Path and Path-union forms, forged owner/name/source-geometry denials, invalid owner denials, ordered absolute/qualified union paths, nested unions as denials, and preservation controls for getter Path unions and Default-position unions.

## Verification

Fresh attempt 09 passed all eight steps with exit 0, empty stderr, no timeout/output cap/reader error, all owned process groups absent after cleanup, and the driver cache prefix absent. The focused selection passed 15 examples. The full exact roster passed 135 spec files / 1,662 examples with 0 failures, 0 errors, and 0 pending. Crystal format checking passed on 15 `.cr` paths. Five isolated Python guards passed: current V5 loader (1 positive and 35 typed refusals), named-call map/wire, Case visibility wire, Case owner identity wire, and TypeAlias wire.

The result is `/private/tmp/adamas-v2-alias-standalone-tests-20261011-09/execution-full-01/result.json`, SHA-256 `41f29a073032a0b7379ca356de20e034abe9a035baf45ad09d6fdee9482d46df`. It binds 5,198 inputs / 133,245,955 bytes with canonical snapshot SHA-256 `c51519a735a89f832ae5194f232d3e305aebe0a85e9c74be6b9a6f1ddce0af88`. The root's independent post-read physically checked those 5,198 bindings and raw receipts; prepared, before, and after state files were byte-equal (3,236,863 bytes, SHA-256 `5d7862c532817fc82edceed68e5e19e3e313c9ef5ea54b4e9399cc935968bff1`). This is a persistent before/after guard plus physical post-read, not an immutable live-input window or a fully closed SDK/library boundary. The evidence packet retains the earlier setup and gate failures separately.

## Boundary and falsifiers

This slice establishes the admitted parser and transport form only. It does not establish Pin AST equality, Alias constructor mapping, complete production-member normalization, whole-source closure, alias resolution or type checking, lowering, native execution, runtime behavior, general Crystal/stdlib compatibility, or S0 → S1 → S2 → S3 bootstrap completion. Pin capture and constructor mapping are the next Alias-specific frontier.

Reopen this result if any bound parser/validator/spec/schema/map/wire/checker/runtime/roster bytes change, a forbidden owner or RHS shape is admitted, the current V5 loader accepts a stale map, or a getter/Default union control changes. Source/report metadata may be reviewed and revised without claiming it was part of the executed code state. See the [implementation plan](MODULE_ALIAS_TYPE_IMPLEMENTATION_PLAN.md) and [evidence packet](../.landmark/evidence/module-alias-type-syntax.json).
