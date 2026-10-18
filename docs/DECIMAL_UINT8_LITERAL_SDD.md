# Decimal UInt8 Literal Slice

Status: VERIFIED for the bounded frontend, selected AST projection, and native
refusal controls below. Native UInt8 execution and bootstrap remain open.

## Contract

Admit explicit decimal integer spellings with the `_u8` suffix, including
`0_u8`, `255_u8`, and underscore-separated digit runs such as `2_5_5_u8`.
The digit body must follow Crystal's decimal separator and leading-zero rules,
and the decoded magnitude must be in `0..255`. The full authored spelling,
token span, normalized decimal node value, and typed payload must agree. A
valid prefix must not be accepted when the remaining bytes form an invalid
suffix or token continuation.

The implementation reuses `DecimalIntegerDigits.inspect` with a limit of
255 rather than duplicate decimal grammar or accumulation. It appends a distinct
`DecimalUInt8` payload kind and keeps its value in the existing `Int64 | UInt64`
payload union as `Int64`, since every admitted value fits. Both parser integer
routes and the expression parser must publish the same source-authenticated
node. The payload validator must independently check kind, spelling, span,
normalized value, and range.

## Boundaries

- Preserve the current hexadecimal `_u8` scanner and its projected behavior.
- Preserve `_i64`, `_u64`, bare decimal, and native scalar behavior.
- Do not infer a decimal `_u8` kind from magnitude. The parser-slice and
  source-span Pin projectors must emit `u8` only for the explicit decimal kind.
- `ScalarLowerer` must continue to refuse DecimalUInt8 even for 0 and 255;
  representability as Int32 does not authorize reinterpretation.
- Negative values, wider integer suffixes, floats, exponents, and new numeric
  kinds remain outside this slice. A leading sign is handled by existing
  expression/operator grammar and is not part of an unsigned UInt8 token.
- Lexical malformed, leading-zero, and out-of-range spellings must not yield a
  valid numeric prefix. Diagnostics must retain source-owned ranges.
- The frozen V5 source-closure candidate schema and its historical source-hash
  bindings are unchanged. Its closed numeric-kind map does not admit this new
  kind; current whole-source V5 capture compatibility is a separate frontier.
  This slice exercises the public frontend, parser-slice projector, and direct
  SourceSpan projector, not that frozen capture contract.

## RED and completion evidence

The focused frontend spec exercises public lexer/parser APIs for zero, maximum,
and grouped maximum spellings; checks exact raw bytes, normalized value, span,
and payload kind/value; and refuses malformed grouping, leading-zero,
overflow, and suffix-adjacency cases. The parser-slice fixture compares the
three accepted spellings to the pinned Crystal oracle. A source-span normalizer
control must validate an explicit DecimalUInt8 payload against the exact
source-owned spelling and reject forged kind/value/span combinations. Native
guard controls must show typed `UnsupportedSyntax` at the literal span for
small DecimalUInt8 values.

The focused RED had four examples and three expected failures before the
implementation. The final focused gate passed five examples, including native
refusal and forged fractional-prefix/tail spans. The first full run found one
stale absolute byte-offset assertion in the real LexerKeywords tuple test.
That assertion now authenticates marker and brace bytes while retaining its
downstream parser-progress checks; its twelve focused examples pass.

The completion commands and their exact argv are preserved in these receipts:

- Pinned Crystal `spec --error-trace`: the final explicit roster of 176 unique
  spec files passed **2,224 examples, zero failures/errors/pending**
  ([receipt](</opt/mldata_ssd/adamas-v2/decimal-u8-final-verification-20261018-03/steps/full-spec/step-result.json>),
  SHA-256 `1839a3db2c66509225b9a9ae491f1f89ad002ac67779be24b205ba93568b56c0`).
- Pinned Crystal `tool format --check`: all twelve relevant Crystal paths passed
  ([receipt](</opt/mldata_ssd/adamas-v2/decimal-u8-final-verification-20261018-03/steps/format-check-retry/step-result.json>)).
- Pinned Python `-I -B -S spec/frontend/check_decimal_uint8_pin_projection.py`:
  four positive/member controls and fifteen semantic/span refusals passed
  ([receipt](</opt/mldata_ssd/adamas-v2/decimal-u8-final-verification-20261018-01/steps/u8-projection/step-result.json>)).
- Pinned Python `-I -B -S tools/candidate/compare_parser_slice.py`, using the
  exact `parser_slice_decimal_uint8.json` fixture, parser-slice candidate, and
  pinned Crystal 1.21.1: three Pin parse checks and three AST comparisons passed
  ([receipt](</opt/mldata_ssd/adamas-v2/decimal-u8-final-verification-20261018-01/steps/parser-pin-u8-core/step-result.json>)).

Root independently checked raw summaries, stream hashes, lifecycle receipts,
absent process groups, and the final live declared inputs. Adversary verdict:
**ROBUST within the exercised source-authentication, token-boundary, explicit
kind, and native-refusal scope**. Runs used base HEAD `a6fbe3e` and the declared
feature worktree; 199 repository rows stayed stable during the final run.
This is a declared roster, not a complete process-read closure. Documentation
was updated afterward. Refresh affected gates when decoder, scanner, parser,
validator, projector, spec, fixture, runner, or pinned toolchain bytes change.
These checks do not establish UInt8 inference, general numeric syntax, native
UInt8 execution, frozen V5 capture compatibility, or bootstrap success.
