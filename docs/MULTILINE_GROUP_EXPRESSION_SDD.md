# Multiline Parenthesized Common Expression SDD

Status: **VERIFIED within the measured one-expression grouping, source-layout, regression, and closed AST-projection scope.** The fresh full suite and all 15 whole-root Pin/candidate comparisons passed. This is not a semantic, lowering, full-language, or bootstrap claim.

## Evidence and scope

The triggering fixture is `(`, a newline, one common multiline `if` expression, a newline, and `)`. The root's 15-fixture comparison reported 14 matches and one candidate `unsupported_gap` for this form, with Pin accepting it. The oracle directory name is only a source label; this change does not claim a verified compiler commit.

The candidate baseline was independently reproduced with the focused spec before the parser edit: parsing returned `Unsupported` with `multiline parentheses are outside the SourceSpan slice`. The implementation changes only the trivia consumed at the two edges of `parse_parenthesized` and the corresponding `ExpressionsParen` source-layout check. The enclosed expression still uses the surrounding `ExpressionParser` grammar and context.

## Contract

Admit one existing common expression between source-authenticated `(` and `)`. Horizontal space, comments, LF, and CRLF are permitted before the child and between the child and closing delimiter. The syntax tree retains the `ExpressionsParen` node and the child's original byte span; the group span covers both delimiters and all intervening source bytes.

The group still has exactly one ordinary expression or assignment child. The covered empty group and a closing `)` swallowed by a line comment are Rejected. Semicolon-separated groups and a second token after the parsed child remain Unsupported. Other malformed delimiter forms retain their existing parser classification; this slice makes no blanket status claim. These outcomes retain separate status and capability meanings: a fail-closed Unsupported result does not mean the form is admitted.

The layout validator still verifies the exact opening and closing bytes and accepts only complete syntax trivia in the two gaps. Semicolons and other tokens are not trivia. No control-flow, source-index, arena, or ownership validator is relaxed.

## Falsifiers and guards

The decisive positive falsifier is the exact multiline `if` fixture in `spec/frontend/multiline_parenthesized_expression_spec.cr`; it failed before the change at the parser's explicit multiline Unsupported barrier. The same spec verifies LF and CRLF comment gaps, nesting inside a method assignment, and a nested group inside the `if` arm.

The strongest negative checks assert Rejected for `()` and for a `)` swallowed by a line comment, and Unsupported for `(1; 2)` and `(1 2)`. Forged `ExpressionsParen` spans and forged `NumberLiteral` children positioned on digits inside complete leading or trailing comments must make `SyntaxTree` reject the tree. The parser-slice Unsupported roster no longer lists `(\n1\n)` as excluded, and the multiline-call-argument regression now requires its one grouped argument, exact `(1\n)` group span, and exact `1` child span. These checks guard against empty or multi-expression admission, dropped suffix tokens, delimiter-span forgery, and comment bytes masquerading as syntax.

## Verification

Focused command, with the same external scratch root for each run:

```sh
PATH=/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin \
  /opt/homebrew/Caskroom/miniconda/base/bin/python3.12 -I -B -S scripts/test.py \
  --temp-root /opt/mldata_ssd/adamas-v2/multiline-group-expression-20261020-01 \
  -- spec/frontend/multiline_parenthesized_expression_spec.cr --error-trace
```

Before the production edit, the command reported `1 examples, 1 failures` with the multiline Unsupported message. After the edit, it reported `7 examples, 0 failures, 0 errors`. A root full-suite run before migrating existing expectations returned `2931 examples, 2 failures, 0 errors, 0 pending`; both failures were stale `Unsupported` expectations for `(\n1\n)`, at `spec/frontend/parser_slice_spec.cr:1706` and `spec/frontend/multiline_call_argument_spec.cr:270`. This update removes that form from the Unsupported roster and adds exact one-child/span assertions at both parser boundaries. The three focused specs then reported `94 examples, 0 failures, 0 errors, 0 pending`; the formatter check on the five owned Crystal paths exited 0.

Root's fresh unfiltered rerun reported **2,932 examples, 0 failures, 0 errors, 0 pending**, exit 0, in 136.455 wall seconds. All 768 declared source/spec/tool inputs and the pinned executable were stable. The owned scratch directory was empty and its process group was gone. Receipt: `/opt/mldata_ssd/adamas-v2/group-common-expression-full-20261020-02/result.json`, SHA-256 `b0ccb9d4b1b9e66b5481272eae942cae5efd9fc013e0f167db5147c51832733e`; independent root audit `61108b89bd56c9c3fd2b0e00f4462fa6d5e2f6e740b06832a71edf0e1051d934`.

The fresh `scripts/run_whole_ast_differential.py --crystal <pinned-binary> --temp-root <fresh-external-root>` run rebuilt both probes and matched all 15 frozen whole-root fixtures, including the original multiline grouping gap. Its 31 Python contract/policy tests and two-probe formatter gate also passed. Root reauthenticated the source/log hashes, compared all ordered normalized roots, and independently checked that the gap fixture now has a Group containing If with the expected condition and arms. Receipt: `/opt/mldata_ssd/adamas-v2/durable-whole-ast-validation-20261020-01/whole-ast-diff-gp2tehy3/receipt.json`, SHA-256 `0c4879d7a46267d1479cc2ca57415453afc8601f07c5fbbf764b613c61c94cf4`; independent root audit `ea917436df5169b1c2d7fed027290e43af98f96222c28b8ff977f8e0b93169f5`. The run observed 203 candidate `src/` and `bin/` Crystal files without drift and removed 67,116,628 bytes of runtime/build products after the open-file guard passed. The comparison omits source spans and covers only its closed projection; local forged-span tests supply the separate grouping source-layout check.

The measured Pin executable is Crystal 1.21.1, SHA-256 `0fbbf5525be2735361d085caddab74fb4bf81d64f76eb99d9d137ff106dcb3b8`. Declared commit/tree identity and locally observed executable/parser/lexer/AST hashes remain separate in the differential receipt; the cache directory name is not asserted to prove a Git revision. Root's adversary verdict is **ROBUST within the declared grouping and closed-projection scope**. Source closure was not recaptured for this trivia-only change; no closure gain is claimed.

## Rollback and refresh

Rollback only the owned `parse_parenthesized` trivia change and the `valid_parenthesized_expression_layout?` change. Preserve unrelated changes in either source file; do not revert whole files. Keep the regression spec while checking rollback so the focused command reproduces the original Unsupported signal; remove the new spec and this SDD only when retiring the slice entirely.

Refresh this evidence if `ParseTrivia` newline/comment classification, `skip_complete_syntax_trivia`, the `ExpressionsParen` shape/validator, or the triggering fixture changes. Re-run the focused candidate spec and a scoped Pin-vs-candidate probe before making a wider parity or closure claim.
