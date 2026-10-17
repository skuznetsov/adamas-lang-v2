# Named type arguments

**Status: IMPLEMENTED; GREEN within the verified parser/ownership boundary.**
This slice changes front-end type syntax and source ownership only. It does not
claim semantic type resolution, source-span projection, native lowering, or S1
progress.

## Decision

Preserve measured named type arguments as explicit children of `GenericType`.
Use a distinct `NamedTypeArgument` node; do not reuse expression
`NamedArgument`. Keep positional `GenericType` arguments and their existing
payload unchanged. Parse named and positional arguments as separate forms;
Crystal 1.21.1 rejects mixing them in either order.

The parser shares `parse_generic` between `GenericType` and
`GenericApplication`. For this slice, named arguments are admitted only when
the root is `GenericType`. A named argument directly under
`GenericApplication` must return an explicit `Unsupported` result. A nested
named `GenericType` remains admissible as an ordinary type child of an
existing positional `GenericApplication`, for example
`Array(NamedTuple(path: String?)).new`, when the application occurs in an
already admitted method-body expression. The nested wrapper must pass the
authenticated `GenericType` argument ancestry and the existing application
receiver corridor; this does not authorize wrapping the application in an
outer named call argument. This is an Adamas consumer boundary, not a claim
that Crystal rejects named value applications.

## Evidence and current boundary

Before this implementation, `TypeParser#parse_generic` parsed each argument
through the existing recursive type parser but could not retain a named type
argument. In the public-parser RED, the lower-case key was `Rejected` with
`expected a constant path segment for generic type argument`; the constant
key was `Unsupported` with `source suffix is outside the parser slice`. These
were distinct parser outcomes, not one isolated colon branch.
`src/adamas_v2/frontend/type_parser.cr` now creates the named wrapper and
explicitly rejects unsupported roots. The generic
declaration shape validator now accepts the wrapper only as a type argument.
The generic declaration shape accepts only its explicitly allowed node kinds
(`src/adamas_v2/frontend/syntax_node_declaration_validator.cr`).
GenericType ownership walks authenticated annotation slots and direct generic
argument slots (`syntax_tree_validator.cr`). GenericApplication has a separate
closed child-kind set (`generic_application_shape_validator.cr`). These are
the principal implementation gates. The change adds an exact wrapper-to-
GenericType argument edge in tree/type-composition ownership, and a narrow
source-occurrence reconciliation in `named_call_arguments_owner_validator.cr`:
a nested type key that looks like a call to the byte-oriented source scanner is
counted as a type occurrence only when its wrapper, value, GenericType span,
base path, and final key token all match. Expression `NamedArgument` coverage,
ordering, and reverse checks remain active for actual calls.

Pinned Crystal 1.21.1 source separates `Generic#type_vars` and
`Generic#named_args` and parses named entries in source order.
`parse_named_type_args` accepts identifier/constant keys or non-interpolated
string keys, rejects empty and duplicate decoded keys, and parses each value
with the type grammar. Semantic type lookup later rejects named arguments for
ordinary generic types; syntax acceptance alone does not mean a name is a valid
semantic type constructor.

A bounded pinned-S0 `crystal tool format` probe captured 14 individual rows.
Those rows establish only source-level spelling/parser outcomes; they do not
establish Adamas AST shape or owner routes. The Adamas specs separately establish
its wrapper shape, source binding, owner routes, and consumer refusals. The S0
probe had:
8 source spellings were accepted by the pinned parser/formatter and 6 returned
syntax errors. Accepted rows include a positional control, `NamedTuple(path:
String)`, arbitrary `Box(path: String)`, source-order preservation, nested
named types, a quoted key with `Array(String?)`, comments/newlines/trailing
comma, and a named value-application expression. Syntax-error rows include
mixed positional/named forms in either order, duplicate bare and decoded
quoted/bare keys, interpolated keys, and a bare key separated from `:` by
whitespace. The driver itself exited 2 because it treats expected syntax-error
rows as unsuccessful; its process status is not the per-row syntax result.
These are parser/formatter observations only, not semantic/type-check results
or a process-memory cap. The pinned parser source also accepts constant keys;
the Adamas fixture below checks this spelling locally.

Quoted-key admission is narrower than Crystal syntax: admit only a
non-interpolated token whose decoded spelling can be authenticated against
its source bytes. Escapes or other string spellings for which the Adamas lexer
does not provide a verified decoded value must return `Unsupported`; never
copy raw token bytes into `name` and treat them as decoded text. The bare and
quoted duplicate case uses an unescaped string key with an exact known decoded
spelling.

In Adamas, interpolation and escaped-key forms return `Unsupported` because
this slice cannot authenticate their decoded spelling. The pinned S0 batch's
interpolation row was a syntax error; that does not change the Adamas status.
The S0 batch did not establish escaped-key behavior. Bare lexer keywords and
`_` are rejected as source-backed identifier keys, while quoted `"if"` and
`"_"` remain admitted decoded keys. This check is local to named type keys and
does not alter general path or identifier validation.

Probe report: `/opt/mldata_ssd/adamas-v2/named-type-arguments-20261017-01/s0-probe-v2/probe-report.json`.
Runner: `/opt/mldata_ssd/adamas-v2/named-type-arguments-20261017-01/s0-probe-v2/run_probe.py`.
Runner SHA-256: `d4539a1772f87d5e7408d69294ee79860f910d6fb7530fc7d3c520be414f5bc3`.
Pinned binary SHA-256: `0fbbf5525be2735361d085caddab74fb4bf81d64f76eb99d9d137ff106dcb3b8`.
Representative receipts are retained under that probe's `steps/` directory;
the report records the exact source, argv, streams, and receipt path/hash for
each of the 14 rows.

## AST and source ownership

Append `NamedTypeArgument` to `SyntaxNodeKind` so existing enum ordinals do not
move. Its payload is:

- `name`: the decoded key spelling used for duplicate detection;
- `name_span`: the exact raw key token, including quotes for a string key;
- one child: the recursively parsed type value;
- `span`: from the key token start through the value type end;
- no other metadata.

Validation must derive the key from the source token at `name_span` and compare
it with `name`; it must not trust the node's decoded name. Bare keys must be
identifier/constant tokens rather than keywords or `_`. Quoted keys must be
non-interpolated and have a verifiable decoded spelling. Duplicate detection
compares decoded spellings, so a bare `key` and quoted `"key"` collide. The
colon and intervening trivia must be authenticated by the wrapper's
source-layout check. Named values reuse the
existing recursive generic-argument type grammar, including already-admitted
nested, nilable, union, and grouped type forms; the feature must not narrow
those forms for implementation convenience.

The wrapper is valid only as an argument child at index greater than zero of
an authenticated `GenericType`. A narrow ownership bridge may let its single
type child inherit that exact generic-argument ancestry. It grants no direct
annotation, parameter, result, expression, alias, property, or root ownership.
For a nested named type below a `GenericApplication`, the enclosing
`GenericType` must still pass the existing application-argument owner check.
A wrapper directly under `GenericApplication` remains unsupported. Existing
wire/schema selectors and the Python source-span projector remain closed; no
projection claim is made by this SDD.

## Admission boundary

Admit only nonempty, all-named argument lists with unique decoded keys and
recursively parsed type values, in the existing GenericType owner contexts.
Preserve source order. Admit lower-case bare keys, constant keys, and plain
quoted keys only when their exact source token can be authenticated without
widening unrelated path rules. Preserve nested, nilable, union, grouped,
comment/newline, and trailing-comma behavior already admitted by the recursive
type parser. Escapes and interpolation are outside this Adamas slice unless
the lexer provides an authenticated decoded value; otherwise they return
explicit `Unsupported`.

Reject mixed positional/named lists, empty keys, decoded duplicates, and
the measured bare-key whitespace-before-colon form as malformed syntax.
Interpolation and unverified escaped keys return `Unsupported` in Adamas; the
S0 syntax-error observation for interpolation is a separate result. Do not
broaden the existing type value grammar or infer semantic validity from
syntax. Direct named
`GenericApplication` roots are `Unsupported`, not described as invalid
Crystal. Nested named GenericType values inside positional applications are
covered by explicit positive and forged-ancestry tests.

## Falsifiers and verification

The retained public-Parser RED used lower-case and constant-keyed GenericType
arguments in an already admitted annotation owner. The lower-case case was
`Rejected` with `expected a constant path segment for generic type argument`;
the constant case was `Unsupported` with `source suffix is outside the parser
slice`. This was a public parser failure, not a compiler/build failure.

The focused suite establishes:

- positional and named GenericType positives, ordered children, exact key and
  wrapper spans, recursive nested/nilable values, comments/newlines, and
  trailing comma;
- lower-case, constant, and plain quoted key source authentication; escaped
  keys that cannot be decoded by the Adamas lexer remain explicitly
  `Unsupported`;
- unchanged positional parsing and existing owner contexts;
- nested named GenericTypes under positional `Array(...).new` as direct
  method-body expressions, covering lower-case, constant, quoted, and
  relative-qualified generic bases, with wrappers authenticated through their
  GenericType and the existing GenericApplication receiver edge; a separate
  ordinary named call in the same method verifies that the source-call index
  still reconciles real expression arguments;
- existing union/grouped generic argument forms through named wrappers,
  unchanged `IsAPredicate` refusal, and HIR/native consumer refusals after
  asserting the retained AST shape;
- explicit Unsupported for direct named GenericApplication, without changing
  its old positional behavior;
- Rejected mixed order, duplicate decoded keys (including bare/quoted alias),
  and the measured whitespace-before-colon spelling; interpolation is
  explicitly `Unsupported` by Adamas because it cannot authenticate a decoded
  key, while pinned S0 reported a syntax error for that row;
- forged source/name mismatch, keyword/underscore token substitution, swapped
  value child, incorrect parent map, orphan wrapper, and call-shaped type keys
  misclassified by the source call index fail closed without weakening
  expression-call occurrence coverage.

The final serial verification used
`/opt/mldata_ssd/adamas-v2/named-type-arguments-20261017-01/run_named_type_arguments_green_v4.py`
(SHA-256 `623639deb9d68f65fe7a020ccb1b5c36d2b2c2a79e69810b4988600fba498a79`).
Formatting passed; the focused frontend/consumer suite passed 95 examples with
0 failures, 0 errors, and 0 pending; the full Adamas v2 repository spec
suite under pinned Crystal 1.21.1 passed 2005 examples with 0 failures, 0
errors, and 0 pending. The two Crystal runs emitted
only the previously measured 199-byte S0 linker warning. The final summary is
`/opt/mldata_ssd/adamas-v2/named-type-arguments-20261017-01/verification-green-v4/reports/final-summary.json`
(SHA-256 `eaec3e66445785677f9b10a49b5174115b008ae8d44d0589df3b2470b13dcb05`).
Root's independent audit is
`/opt/mldata_ssd/adamas-v2/named-type-arguments-20261017-01/verification-green-v4/reports/root-audit-green-v1.json`
(SHA-256 `dee5400ca9a614df04696c59e8d7d059d5463311d49b79aa50a06ad23570d483`);
it confirmed natural process completion, captured streams, unchanged HEAD and
inputs, and the tested source identities. At the code gates, this SDD snapshot
had SHA-256 `7c0261e4c240fc7195838e100e0a4be2eeec5b8d7ddc6dec3bd6712e4002b107`;
this final verification paragraph is a documentation-only delta. No
selected-wire/candidate build is in scope. The strongest failure mode is a
forged wrapper or key being accepted outside the exact generic-argument edge,
or a wrapper silently losing its decoded-key/source-token relation. Rollback
is limited to this SDD, the three feature specs, `src/adamas_v2.cr`, and the
owned frontend parser, shape, layout, tree/type-composition ownership, and
named-call source-reconciliation files, plus the narrow existing
receiver-method generic-annotation owner bridge for named wrappers.

## Exclusions

No named type arguments in value-application roots, no named argument
projection/schema changes, no semantic alias/arity/type-resolution work, no
native/HIR changes, and no changes to historical schema identities. An
implementation that cannot preserve the existing recursive type grammar or
authenticate quoted decoded keys must remain unsupported rather than weaken
the source-tree validator.
