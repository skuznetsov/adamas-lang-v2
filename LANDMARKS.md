# Adamas v2 landmarks

## Active goal

Build an Adamas compiler that reaches a correct `S0 → S1 → S2 → S3` self-bootstrap while preserving the full pinned Crystal 1.21.1 language and standard library, with additive gated extensions. The current pin is upstream commit [`73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef`](https://github.com/crystal-lang/crystal/tree/73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef). This is the umbrella goal; no stage bootstrap or full-language capability is currently admitted.

## Current verified boundary

The source revision/span/node-owner foundation, bounded lexer and expression parser, manifested native scalar slice, scalar control-flow increments 1–2, primitive comparison-chain increment 3, and typed-function increment 4 are admitted only at their evidence-packet scopes in `.landmark/evidence/`. Comparison chains cover only primitive Int32/Bool edges on the manifested target; mixed Bool/Int32 chains remain unsupported. Typed functions cover top-level explicitly typed Int32/Bool definitions and parenthesized direct calls at the same bounded profile. These slices do not establish full Crystal compatibility, a general parser or resolver, LSP readiness, complete stdlib coverage, or bootstrap.

## Current frontier and return pointer

The bounded typed first-order function slice is **VERIFIED** on the manifested profile ([evidence](.landmark/evidence/scalar-functions.json)); the comparison-chain predecessor remains admitted at its separate bounded scope ([evidence](.landmark/evidence/comparison-normalization.json)). Function support is limited to top-level definitions with explicit Int32/Bool parameters and results, direct parenthesized calls, and the admitted scalar/control grammar. The comparison implementation follows the pinned receiver-spine rewrite, checks every operand and edge statically, preserves pair order and lazy evaluation, rereads plain variable middles, materializes other supported middles according to source kind, and keeps parentheses opaque to spine collection. Neither result establishes overload or general Crystal semantics.

The next proposed frontier is plain-string literals and top-level `require` handling. Full source/semantic/runtime and standard-library closure remains necessary before the frozen S0–S3 bootstrap. See [the Frontier SDD](docs/FRONTIER_SDD.md) for cross-cutting requirements and later falsifiers.

## Refresh conditions

Refresh source and differential evidence if the pinned Crystal source, compiler artifact, stdlib closure, target, or toolchain changes. Recheck the relevant evidence packets against source hashes before widening an admitted slice. Preserve the full-compatibility objective when narrowing an early implementation slice; do not promote a partial slice to a language-wide claim.

The current verified source boundary includes bounded primitive comparison chains and typed first-order functions ([comparison evidence](.landmark/evidence/comparison-normalization.json), [function evidence](.landmark/evidence/scalar-functions.json)); full Crystal and S0→S3 bootstrap remain open. The next proposed frontier is plain strings and top-level `require` handling.
