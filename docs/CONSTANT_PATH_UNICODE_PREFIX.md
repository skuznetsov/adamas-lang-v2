# Unicode constant-path prefix table

Status: candidate support data and derivation record. This table supports only the first-codepoint category check for a constant-path segment. It is not a parser, source-authenticity proof, or production behavior claim.

## Pinned behavior

The pinned Crystal 1.21.1 lexer starts a constant token when the current character is uppercase or titlecase (`src/compiler/crystal/syntax/lexer.cr:1011`). In this pin, `Unicode.uppercase?` checks General_Category `Lu`, and `Unicode.titlecase?` checks `Lt` (`src/unicode/unicode.cr:381-387`). Therefore a segment's first codepoint is admitted by this table exactly when it belongs to `Lu` or `Lt` in pinned Unicode 17.0.0. Later identifier characters remain governed by the existing Crystal identifier-part rule and are outside this helper's responsibility. Do not consult host Python `unicodedata`, `str.isupper()`, locale state, or Unicode normalization for this prefix decision.

Pin identity: Crystal commit `73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef`, tree `730a7bb495489de56f9d9681e2f6fbcf86d64794`.

| Pinned input | Source anchor | SHA-256 |
| --- | --- | --- |
| `src/compiler/crystal/syntax/lexer.cr` | `:1011` | `613421a39cd73bb47d251e9b3fff98768d5e3a9be0977a1c3b802385e5cf144d` |
| `src/unicode/unicode.cr` | `:4`, `:381-387`, `:632-650` | `9fec8d7f4133318a99292f5ee9adf215d611a12532858754801111def2404606` |
| `src/unicode/data.cr` | `:364-373`, `:699` | `240abca769cc02e085542ef77c50d4de83409fc161737dac34a6f4a799b4bd13` |

`data.cr` encodes category membership as ordered inclusive `{from, to, stride}` tuples. `unicode.cr` tests the inclusive upper bound and requires `(codepoint - from) % stride == 0`. The Lu and Lt arrays contain 152 and 7 tuples. Keep the category tables separate: one strided interval's numeric bounds may span codepoints belonging to other categories.

## Derivation and regeneration

`tools/candidate/generate_constant_path_unicode_prefix.py` accepts only the exact Pin-bound `unicode.cr` and `data.cr` byte hashes above. It checks the Unicode version, the uppercase/titlecase-to-Lu/Lt bindings, the stride-membership implementation, tuple counts, range bounds, order, and overlap before emitting `tools/candidate/source_closure_candidate_tree/constant_path_unicode_prefix.py`. It does not use the host Unicode database.

From the repository root, regenerate with:

```sh
python3 tools/candidate/generate_constant_path_unicode_prefix.py \
  --unicode-cr .cache/oracle/crystal-73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/source/src/unicode/unicode.cr \
  --data-cr .cache/oracle/crystal-73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/source/src/unicode/data.cr \
  --output tools/candidate/source_closure_candidate_tree/constant_path_unicode_prefix.py
```

The extracted Pin receipt is `.landmark/evidence/oracle-slice.json:47-62`. The root-relative command assumes that exact local Pin extraction is available; it must not substitute a host Unicode package or a differently versioned Crystal source tree.

## Source provenance and license references

The prefix rule comes from the pinned Crystal lexer (`lexer.cr:1011`) and the `Lu`/`Lt` predicates in `unicode.cr:381-387`; the generated category rows come from `data.cr`. Pin identity and source hashes are recorded above. The generator source is `scripts/generate_unicode_data.cr` (SHA-256 `aa58d625b27e13bd12c440c2a3636559c2f04d3ba47d6bf8ed41300d05339a92`); it states that `src/unicode/data.cr` contains compact representations of UnicodeData.txt and forms the source URL from `Unicode::VERSION`. This documents source lineage without making an additional licensing claim about Unicode data.

The pinned Crystal `REUSE.toml:3-8` applies `Apache-2.0 WITH Swift-exception` to original repository code and records `Copyright 2012-2026 Manas Technology Solutions.` The adjacent `tools/candidate/licenses/crystal/Apache-2.0.txt` and `Swift-exception.txt` are exact copies from the Pin's `LICENSES/` directory. `tools/candidate/licenses/crystal/NOTICE.md` preserves the first nine lines of the Pin's `NOTICE.md`. The generated Python module identifies itself as derived and modified from the pinned Crystal tables and points to those local references. Source links: [pinned lexer](https://github.com/crystal-lang/crystal/blob/73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/src/compiler/crystal/syntax/lexer.cr), [Unicode predicates](https://github.com/crystal-lang/crystal/blob/73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/src/unicode/unicode.cr), [generated category data](https://github.com/crystal-lang/crystal/blob/73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/src/unicode/data.cr), [pinned generator](https://github.com/crystal-lang/crystal/blob/73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/scripts/generate_unicode_data.cr), and [upstream notice](https://github.com/crystal-lang/crystal/blob/73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/NOTICE.md).

## Discriminating codepoints

- U+1C89 is a positive Lu member: the pinned table contains `put(data, 7305, 7312, 7)` at `data.cr:431`.
- U+01C5 is a positive Lt member: the pinned table contains `put(data, 453, 459, 3)` at `data.cr:701`.
- U+2160 is category Nl, not Lu or Lt; it is excluded even though host Python `str.isupper()` returns true.

These examples identify Pin table membership and host-version disagreement; they do not assert an execution result for the parser or owner checker.
