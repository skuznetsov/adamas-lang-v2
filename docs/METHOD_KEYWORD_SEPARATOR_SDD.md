# Bare Method Keyword Separator SDD

**Design and implementation status:** `VERIFIED` within the syntax, source-owner, candidate-v3 wire guard, selected source-span projection, and refusal boundaries below.

## Decision boundary

Admit the bare `*,` separator in the already supported receiver-free nominal method-signature corridor. The marker may appear between supported typed parameters, including typed ordinary and typed `@ivar` parameters, and composes with existing multiline layout and supported private/protected wrappers. It introduces named-argument partition syntax only; this slice does not bind keyword call arguments or evaluate defaults.

The parser publishes a childless `MethodKeywordSeparator` node at the exact `*` source span. The marker is legal only once, in a source-authentic `MethodSignature` owned by an admitted receiver-free nominal method. Parameters on both sides must use the existing typed routes. Existing header-gap rules govern spaces and tabs; newline/comment combinations that do not satisfy those rules remain tree-free refusals. The marker disables the required-after-default check for the entire suffix, while the aggregate default flag remains intact for existing layout and projection behavior.

## Candidate graph guard and selected source-span projection

The current candidate graph uses schema v3, with the new kind appended and existing kind values preserved; its source-binding guard passed independently. The two selected Pin AST comparisons did not run through graph v3. They used the source-span projector with the explicit `method-keyword-separator-v1` profile, which authenticates the marker against its source-owned signature, emits Crystal's empty named `Arg` at the marker's position, and sets `Def.splat_index` to that position. Typed `@ivar` parameters continue to synthesize their existing body assignment. Unknown fields, altered marker shape, wrong owner/position, and marker-bearing trees under the old profile fail closed. The archived graph-v2 checker refuses marker-bearing trees, as does the pre-opt-in source-span tuple; these are separate refusal controls.

The ordinary fixture `method_keyword_separator_ordinary.cr` matches its complete pinned `Crystal::ClassDef` AST, including the method: 10 Pin nodes and 17 candidate references, with the empty `Arg` at index 1. The typed-ivar fixture matches 9 Pin nodes and 11 candidate references, with the marker at index 0 and one synthesized assignment. An independent mutation of the typed-ivar name is rejected at the synthetic assignment target. These are two focused AST comparisons, not whole-file compiler-source parity.

## Falsifier and diagnosis

The pre-implementation baseline selected both target forms and completed four passing examples with zero failures, errors, or pending tests. Its assertions measured both forms as Unsupported while preserving the existing admitted controls. A failing focused/owner probe exposed a guard bug: separator positions came from a lazy `each_index.select` iterator, and reading `.size` consumed it before `.first?`. The parser then took the no-marker validation path. Materializing the positions once fixed both the required-after-default suffix rule and the forged-untyped-suffix rejection. The corrected focused suite and full suite pass; the marker guard also checks malformed ownership and both legacy-profile refusals.

## Verification and limits

The focused gate passed 109 examples, and the dynamic 98-spec public suite passed 1,405 examples with no failures, errors, or pending tests. The current-v3 graph source-binding guard passed separately. The two source-span `method-keyword-separator-v1` Pin comparisons and the bounded marker projection checker passed. Format31 passed for its 14 selected `.cr` paths. It deliberately excluded `spec/frontend/fixtures/parser_source_span_full_file/method_keyword_separator_typed_ivar.cr` because formatter normalization would change the captured source bytes; that fixture was instead checked through the Pin comparison and projection checker.

All operations ran on dirty working-tree bytes based at HEAD `e408a6c6d8a76a1e62a84bbc026f1796e6ed8d38`; they are not post-commit tests. A later commit changes revision identity, not the tested bytes by itself. Preserve the precommit execution labels; attribute the evidence to a commit only after checking byte equality and recomposing the relevant input bindings. Do not rerun gates automatically when the bound bytes are unchanged. The syntax slice does not add `*args`, `**kwargs`, keyword-call binding, untyped or receiver-qualified marker routes, general default semantics, type checking, native lowering/execution, complete source parsing, general Crystal/stdlib compatibility, LSP support, or `S0 → S1 → S2 → S3` bootstrap. No S1 stage or receipt exists. See the [evidence packet](../.landmark/evidence/method-keyword-separator-syntax.json) for operation records and refresh conditions.
