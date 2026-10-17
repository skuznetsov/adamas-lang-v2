# Generic applications in value expressions

## Boundary

This slice parses positional generic applications as distinct expression nodes
where the source-authenticated owner corridor below admits them. It does not
infer or check types, specialize generics, lower generic code, establish an
ABI/layout, or claim runtime or S0→S3 bootstrap support. `GenericType` remains
the node for annotations and declarations. `GenericApplication` is the
expression-kind counterpart and has the same payload shape: child 0 is a
relative `Path` base and children 1..n are ordered type arguments. It carries
no additional payload. Type arguments are `Path`, `NilableType`, or
`GenericType`; an expression application is never a type argument.

Expression dispatch begins from an uppercase constant path with an adjacent
`(`. Lowercase `items(String)` stays an ordinary call. Existing type-parser
rules own argument delimiters and trivia; the expression parser does not
reinterpret arbitrary parenthesized calls.

## Authenticated owners

The parser publishes a `GenericApplication` only when its complete tree has an
authenticated route to a source-owned nominal `MethodBody`. Admitted routes
are:

- a direct method-body statement, including the body’s `Expressions` statement
  slots;
- a measured ordinary call receiver or positional argument, including a
  receiver postfix chain; an index-read receiver is syntax-admitted but its
  selected full-AST projection remains pending;
- the value child of `NilPredicate` and expressions in a method-owned block;
- an exact local-variable or instance-variable `Assign` RHS when the RHS is
  the application itself, a one-receiver ordinary call whose receiver is the
  application, or a `CallWithBlock` whose receiver call has that direct
  application receiver. For the last form, block-body applications remain
  admitted only under that same generic receiver.

These are owner edges, not a type-checking rule. An assignment target must be
the measured local or instance-variable shape, and assignment ancestry must
reach the method body. A `GenericApplication` in a method result annotation
or another type/declaration/default slot is rejected. So are applications at
top level or under return, arithmetic, tuple, and other unlisted owners. The
parser returns tree-free `Unsupported` for unadmitted expression owners; the
published-tree validator independently rejects forged owner/slot trees.

## Explicit exclusions

This slice excludes a global-leading `::` base, empty or numeric arguments,
outer nilable application suffixes, named arguments, and whitespace between
the base and `(`. It also excludes generic applications as superclass,
declaration, alias, cast, or other type roots. These exclusions preserve the
measured positional expression grammar and existing annotation owners.

Pin 1.21.1 status/AST captures contain additional positive contexts, including
global paths, outer nilability, empty/numeric arguments, and parameter-bearing
blocks. Their Pin status alone does not admit them here. Selected full-AST
equality is now established for the 18 admitted projection fixtures, but this
does not widen the grammar to global-leading paths, outer nilability, empty or
numeric arguments, or parameter-bearing blocks. Parameter-bearing block
metadata and index-read selector composition remain pending projection
boundaries. Runtime parser support is not evidence of that equality.

## Evidence and falsifiers

The bounded Pin matrix reports `Complete` for qualified bases, nested and
nilable type arguments, ordinary call arguments, generic receiver calls,
postfix chains, and method-owned block contexts. Local and instance-variable
initializer captures also report `Complete`; a nested Hash/Array initializer
with a parameter-free block contains four `Generic` nodes. The capture records
are external to the repository; the extended owner summary is
`/opt/mldata_ssd/adamas-v2/generic-value-expression-20261016-01/reports/pin-extended-owner-captures-r4.json`
(SHA-256 `842913a2273ea08a6c4bed04514a6985046754c0867ecf97b418826cc29249fa`).
This is Pin evidence, not candidate projection parity.

The selected raw-schema-1 projection check used the explicit
`generic-value-v1` selector. All 18 selected complete source trees match the
Pin 1.21.1 AST exactly (199 Pin nodes); two additional default-mode controls
also match. The checker reports 21 guard checks, including positive controls.
The final checker report is
`/opt/mldata_ssd/adamas-v2/generic-value-expression-20261016-01/reports/projection-check-v12.json`
(SHA-256 `620c9eb99f65d731c2447c3f9b73a3db570047fa3236e292203da21ee88d5895`),
the final fixture/wire manifest is SHA-256
`f56ab6949f2a93b1e5448a8bf801a1bc8730422fc9c978b57f1e8c11c4a1ddd8`, and the
composition attestation is
`/opt/mldata_ssd/adamas-v2/generic-value-expression-20261016-01/reports/final-composition-attestation-v1.json`
(SHA-256 `7dcb082c1982e51f7956bfa65b63eef8077a45d4d1507042d9924951dbb01ba5`).
These establish selected raw-schema-1 projection equality and default-mode
controls, not current V5 producer or source-closure validation.

The public focused parser spec distinguishes an annotation `GenericType` from
an equal-spelling value `GenericApplication`, keeps lowercase calls ordinary,
and checks local/ivar assignment, positional arguments, postfix, and block
routes. It also requires tree-free refusal for unlisted owners and rejects
forged type/value kind substitution and an absolute generic base. The native
guard selects the application and constructor-call roots through
`ScalarLowerer.lower_roots`; both must yield nil IR with `UnsupportedSyntax`
at the selected frontier.

The pinned Crystal 1.21.1 binary is SHA-256
`0fbbf5525be2735361d085caddab74fb4bf81d64f76eb99d9d137ff106dcb3b8`; the
bounded supervisor identity and per-step receipts are recorded in the external
reports. Focused verification, including the floor-division regression,
constructor owner guard, parser cases, and native refusal guard, passed 29
examples with zero failures/errors/pending; the format check passed. The report
is `generic-value-focused-pinned-verification-v3.json` (SHA-256
`44b04ea03b3a9af8a0a9e20fdd4f2adc3c93734ea4cffde05cdecb2903dc374e`). The
full pinned suite then passed 1,926 examples with zero failures/errors/pending;
its format check also passed. The full report is
`generic-value-full-pinned-verification-v3.json` (SHA-256
`d16f9448274c4a716c7c0416e9e131f6e0c9b9988c30e2c3598d5846d225e21a`). Both
runs checked exact source/spec hashes before and after, which matched, and
recorded complete streams, child reaping, process-group absence, and owned
environment cleanup. Both reports are under
`/opt/mldata_ssd/adamas-v2/generic-value-design-20261016-01/reports/`.

The integration RED exposed a real floor-division regression: probing for a
generic opener demanded a deferred token event that the `//` disambiguator
still needed. The opener check now observes the queued event without forcing
that demand. The existing floor-division spec and the complete pinned suite
pass after the fix. The pinned v2 full-suite RED report is
`generic-value-full-pinned-verification-v2.json` (SHA-256
`7e3334bd7f3cde5c921c256fd1044d75b879ee70420620d64b6885d5c0dcd1eb`): it
recorded 1,925 examples, 2 failures, and 0 errors. One failure was the
floor-division parser regression; the other was the old negative expectation
for the now-admitted constructor expression. That negative became a positive
ownership test; annotation/type-owner negatives remain in place.

Four retained legacy Python projection guards also pass: generic types, tuple
literals, receiver-method named calls, and class-variable call blocks. The
frozen block-parameter checker CLI failed at relocated artifact-path
authentication; current-producer freshness remains unverified, and that run did
not establish projection success. A separate retained-only compatibility replay instead
authenticated seven held complete roots and matched their 80 Pin AST nodes,
rejected 27 integrated wire mutations and the old-schema parameter-loss case,
and passed the applicable helper/context guards. It did not open or enumerate
the 2,252 snapshot-member paths. Its report is
`/opt/mldata_ssd/adamas-v2/generic-value-design-20261016-01/reports/block-parameter-held-wire-compatibility-replay-v2.json`
(SHA-256 `c699481243c2ac2662f1c175997b5b566ec28672be352ec57239441ae095d0b2`);
the original five-guard CLI report remains separately recorded as failed at
`legacy-python-guards-20261016-v1.json` (SHA-256
`f48bf32b13443433e406c44123a11c031d3272f0af9eb329d7eadb9a729a3b5f`). This
held-wire replay is not a successful frozen checker run or current producer,
V5, or source-closure validation.

The bounded parser, selected raw-schema-1 projection, legacy guard, and
native-refusal checks are verified only within the measured profiles above.
They do not establish generic type checking, generic native lowering, source
closure, full Crystal compatibility, or bootstrap. Reopen this boundary if an
admitted source context fails exact projection, an unlisted owner publishes a
tree, annotation and expression nodes can be substituted without validation
failure, or a native consumer creates IR for a generic application.

## Own-source frontier observation

The corrected raw-status reconciliation records 169 fixed-HEAD source rows
(26 `Complete`, 1 `Rejected`, 142 `Unsupported`) and 172 current rows (27
`Complete`, 1 `Rejected`, 144 `Unsupported`). These are whole-source parser
statuses, not a grammar-coverage percentage or Pin-parity count. Among 19 old
first-issue sites at `(`, 14 are value-position generic constructors, 3 are
generic type arguments in typed literals, and 2 are result annotations. For
all 14 constructor rows, the first issue now lies later in the source, but
every row remains whole-file `Unsupported`; this is evidence of first-issue
movement only. The former “17 blockers” estimate used an invalid heuristic and
is unrecovered. The exact reconciliation is external at
`/opt/mldata_ssd/adamas-v2/generic-value-own-source-frontier-20261016-01/reports/corrected-raw-status-reconciliation-20261016-01.md`
(SHA-256 `2cb7650c966543d202b889453545fc95e064ba4f3be7f65ad01a905be12062b3`)
with JSON sidecar SHA-256
`3e4254857f00f0c738788e713891453f83b721e45f65ad91ace29c35bf075929`. The
comparison is tied to its named source snapshot; later source changes require
a fresh census.
