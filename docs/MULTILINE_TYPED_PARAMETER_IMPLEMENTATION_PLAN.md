# Multiline typed method parameters: implementation record

**Status: VERIFIED** within the bounded contract in the
[SDD](MULTILINE_TYPED_PARAMETER_SDD.md) and
[evidence packet](../.landmark/evidence/multiline-typed-parameter-syntax.json).
The records below bind the exact captured source/tool inputs; the current HEAD
is the base revision, not a commit containing these working-tree changes.

## Ownership and rollback

This was a CAUTION syntax change crossing parameter parsing, callable-layout
validation, whole-tree ownership validation, and candidate normalization.
The implementation stayed in the existing parser, validators, normalizer, and
focused specs; it introduced no production module and widened none of the
source, time, output, or closure caps. Rollback is the atomic feature commit or
its local revert. No history rewrite or push is part of this slice.

## Verified behavior

`MethodParser` admits the measured structural LF positions for the captured
nonempty typed parameter forms. The callable validator and SourceSpan
normalizer use the same separator policy. `SyntaxTreeValidator` rejects the
measured forged multiline default/`@ivar` signatures when they are not direct,
receiver-free nominal methods. The normalizer's multiline permission does not
relax untyped headers or the horizontal same-line gaps around `=`. These
checks establish only the SDD boundary.

## Verification records

| Gate | Observed result | Record |
| --- | --- | --- |
| Pin-only boundary | 33 cases: 29 accepted / 4 rejected; 277 nodes / 540 coordinates. | `multiline-typed-params-pin-20261003-02`, record SHA-256 `7a346d49ae5e625bd700b58c31fbc96b4c3c24c3bece82bc8aaa094c75ece462`. |
| Public RED | Ten examples; ten intended status assertion failures, zero errors or pending. | `multiline-typed-parameter-red-20261003-01`, record SHA-256 `86d5ba4a7fea09d39a0f292ec71415ce234e49af60741c8b7b04dbb55e065c60`. |
| Focused suite | 75 examples passed with zero failures/errors/pending. | `multiline-typed-parameter-focused-20261003-02`, record SHA-256 `164b359a08b00a3787bfd0e1c9e99f1056f038ac872c0c3643018953f7b537df`. |
| Formatter | Pinned formatter check passed for its recorded inputs. | `multiline-typed-parameter-format-20261003-03`, record SHA-256 `1cfd1b274da83dda64705ffabd4a9c90b2e183e7910fac3726057e9094bd8c95`. |
| Full Adamas v2 specs | 499 examples passed with zero failures/errors/pending. This is not the upstream Crystal suite. | `multiline-typed-parameter-full-20261003-02`, record SHA-256 `c3facbe88519530eba84e79f131a30e9e89dc58ade0f65eda4901b4f4ba30979`. |
| Candidate status and AST batch | 109 children; 107 exited zero and two schema-rejection controls exited one as expected. The 33-row status matrix is 22 `Complete` / 7 `Unsupported` / 4 `Rejected`; 50 fresh exact AST comparisons cover 436 pin nodes. | `multiline-typed-parameter-source-span-20261003-01`, record SHA-256 `401f8150b50b2b1e0a77020b6facf1ac37cd6dc37265be45d66bcf5b67fc4845`. |
| Fresh source closure | 50 sources / 523,233 bytes; pin 50 accepted; candidate 2 `Complete` / 48 `Unsupported`. All 50 full-source AST projections/parity remain open. | Harness `ce04fb4fe97d5218cbb7e588de7b409a5c1dd130fc50c61ee862921d69991f2f`; manifest `e0e981f7952bc37a89a0b026fe52f3c29f7342ccc4c3f83a2b7f3c64357edf74`; run `2b879910162f1d11879727b50d6796ef20ff1cec06d1fde6a43d587a70205a19`; offline validation output SHA-256 `0d876d302c08d89ec38308f6c1cb8fa69ed9c1ff199dae7d131cb238e9c349ef`. |
| Schema-2 observer guard | RED then GREEN across the preserved candidate capture; 32 harness methods pass. The change admits the declared standalone eager `first_unsupported` observation for Parser `Complete`, while invalid encoding and `first_error` still reject. | RED SHA-256 `2992717b4cee6067bf0b343bb699470ced61f47357864db42ec0d8585a01c031`; GREEN SHA-256 `bed89ef7e37389916b3926747649f7941f343818c48fa3bd09881dadb441fb22`. |

The 50 fresh ASTs consist of 22 multiline fixtures (216 nodes), 13 preserved
optional-final-comma fixtures (98 nodes), and 15 preserved method-header
fixtures (122 nodes). The SourceSpan normalizer was the executed comparison
route. The alternative full-AST `compare_parser_slice.py` route was not run.
Historical generic wires and two typed controls were reused and authenticated;
they were not regenerated. The historical typed-default packet's 21 wires were
also reused, with its recorded mutation and guard controls. They are not fresh
current typed-default projections.

## Retained failure history

- Initial source-span observer attempts failed before useful parser evidence: an
  AST serializer lacked `MethodParameter`, then a status-only observer had a
  Crystal block-binding error. A later partial run reached an obsolete
  generic-types-v1 route after 59 successful children; its old field/getter
  expectations predated the separately admitted generic owners. The final
  current v2 batch supersedes that route and preserves the old source/name
  rows while recording the two intended promotions.
- An earlier historical typed-default wire replay used stale owner/source-span
  expectations after delimiter insertion. The later bounded replay passed on
  the preserved 21 wires; this slice did not regenerate them.
- The source-closure observer's first RED exposed an obsolete schema-2
  assumption that `Complete` cannot coexist with an eager `first_unsupported`
  inventory. The narrow observer correction passed while retaining invalid
  encoding and `first_error` rejection. Earlier closure preflight and offline
  validator attempts selected the wrong output root/packet field; those setup
  failures were preserved, corrected, and did not trigger compiler reruns.
- Earlier format/full checks had stale expectations; the recorded format-03
  and full-02 gates are the passing results.

These are setup or obsolete-observer failures, not additional parser REDs.
The admitted parser RED is the ten-example public record above.

## Residual boundaries

The typed receiver combined with LF after its final comma has no dedicated
captured pin/AST row. The module-default composition is focused-test-only.
No arbitrary-wire authenticity, default evaluation, type checking, generic
resolution/specialization, runtime, LSP, full-source AST parity, complete
Crystal/stdlib compatibility, or bootstrap capability follows from these
results. Preserve the full Crystal 1.21.1 and `S0 → S1 → S2 → S3` goal.
