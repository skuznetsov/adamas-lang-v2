# Adamas v2 landmarks

## Active goal

Build an Adamas compiler that reaches a correct `S0 → S1 → S2 → S3` self-bootstrap while preserving the full pinned Crystal 1.21.1 language and standard library, with additive gated extensions. The current pin is upstream commit [`73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef`](https://github.com/crystal-lang/crystal/tree/73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef). This is the umbrella goal; no stage bootstrap or full-language capability is currently admitted.

## Current verified boundary

The source revision/span/node-owner foundation, bounded lexer and expression parser, manifested native scalar slice, scalar control-flow increments 1–2, primitive comparison-chain increment 3, typed-function increment 4, and bounded source-unit syntax are admitted only at their evidence-packet scopes in `.landmark/evidence/`. The source-unit increment covers plain one-line strings and source-ordered top-level `require` syntax; it performs no require resolution or loading. Comparison chains cover only primitive Int32/Bool edges on the manifested target; mixed Bool/Int32 chains remain unsupported. Typed functions cover top-level explicitly typed Int32/Bool definitions and parenthesized direct calls at the same bounded profile. These slices do not establish full Crystal compatibility, a general parser or resolver, LSP readiness, complete stdlib coverage, or bootstrap.

## Current frontier and return pointer

The bounded typed first-order function slice is **VERIFIED** on the manifested profile ([evidence](.landmark/evidence/scalar-functions.json)); the comparison-chain predecessor remains admitted at its separate bounded scope ([evidence](.landmark/evidence/comparison-normalization.json)). Function support is limited to top-level definitions with explicit Int32/Bool parameters and results, direct parenthesized calls, and the admitted scalar/control grammar. The comparison implementation follows the pinned receiver-spine rewrite, checks every operand and edge statically, preserves pair order and lazy evaluation, rereads plain variable middles, materializes other supported middles according to source kind, and keeps parentheses opaque to spine collection. Neither result establishes overload or general Crystal semantics.

The bounded plain-string and top-level `require` syntax increment is **VERIFIED** ([evidence](.landmark/evidence/source-unit.json)); it does not resolve or load required files. The next proposed frontier is broader Crystal source grammar and compiler-source parsing. Full source/semantic/runtime and standard-library closure remains necessary before the frozen S0–S3 bootstrap. See [the Frontier SDD](docs/FRONTIER_SDD.md) and [full-source frontend plan](docs/FULL_SOURCE_FRONTEND_PLAN.md) for the remaining work.

## Refresh conditions

Refresh source and differential evidence if the pinned Crystal source, compiler artifact, stdlib closure, target, or toolchain changes. Recheck the relevant evidence packets against source hashes before widening an admitted slice. Preserve the full-compatibility objective when narrowing an early implementation slice; do not promote a partial slice to a language-wide claim.

The current verified source boundary also includes plain one-line string literals and top-level source-ordered `require` syntax ([source-unit evidence](.landmark/evidence/source-unit.json)). Require performs no lookup or loading. Full Crystal compatibility and S0→S3 bootstrap remain open; broader source grammar and complete compiler/stdlib closure are still ahead.
