# Generic type syntax: bounded parser slice

**Status: VERIFIED for the bounded syntax and serialized-AST scope below.**
Generic application is admitted only in direct, receiver-free ordinary nominal
method parameter restrictions and result types. The implementation preserves
default-deny ownership guards, legacy schema defaults, and fail-closed native
consumers. Evidence is indexed in the [packet](../.landmark/evidence/generic-type-syntax.json)
and [implementation plan](GENERIC_TYPE_SYNTAX_IMPLEMENTATION_PLAN.md). This is
not a source-closure, semantic, runtime, or bootstrap claim; the full Crystal
and standard-library S0→S3 goal remains open.

## Evidence and current boundary

The design-stage pin-only full-AST captures cover ten nominal-method type
forms, 90 pin AST nodes in total:

- Core: record SHA-256
  `a3bdb4278a7dc574f7fa11b47c9f4f99eaea3f32abde2264d1c71ba127484b8d`.
  Three forms (`Array(String)` parameter/result and nested
  `Hash(String, Array(Int32))`) contain 26 nodes. `Crystal::Generic` has
  ordered `name`, `type_vars` edges, `named_args_present: false`, and
  `suffix: "None"`; measured half-open extents are parameter Array `[29,42)`,
  result Array `[24,37)`, outer Hash `[30,56)`, nested Array `[43,55)`.
- Nullable placement: record SHA-256
  `2e5d9b6ea2214cce399de7ba1f201c4289a85e82192fa15c3b14c34e4f7fecaf`.
  Record:
  `.cache/oracle/verification/generic-type-syntax-design/preparation/nullable-union-v2/runs/generic-types-pin-nullable-20261003-02/record.json`.
  Two forms contain 20 nodes. `Array(Int32)?` is a `Union` of the Generic and
  global synthetic Nil; `Array(Int32?)` has a Union inside its Generic
  argument. In both forms the pin Generic has its `suffix` field with value
  `"None"`; nullability is represented by the surrounding Union, not by a
  Generic suffix.
- Positional boundaries: record SHA-256
  `38058bd0cf3e208fc466c7c7bf31f5f4d18de84996d9d74cb278aef6bbd80c3c`.
  Record:
  `.cache/oracle/verification/generic-type-syntax-design/preparation/positional-boundaries/runs/generic-types-pin-boundaries-20261003-01/record.json`.
  Five forms contain 44 nodes and establish qualified/global bases, two
  ordered positional arguments, a trailing comma that adds no child, and the
  captured comment/newline layout in a nested Hash.

The exact sources, compiler identity, and full ASTs remain in those immutable
captures. These are pin facts, not candidate parity.

The historical pre-implementation 27-row status capture is record SHA-256
`4ba3a7b97418766302b44b9579e06500d2d9ca7344fbd9a9b579b41266f22575`.
Pin accepted 22 rows and rejected 5. The captured predecessor candidate had two
`Complete`/tree-present controls (`ordinary_expression_call_control` and
`generic_declaration_header_control`) and 25 tree-free `Unsupported` rows.
Those 25 include 20 pin-accepted generic forms that were then deferred: ten
are admitted by this slice and ten remain tree-free `Unsupported`. Five
pin-rejected malformed forms then stopped at the application opener:
the exact trailing bare type-splat row `type_splat_guard` (`Tuple(Int32, *)`), missing
close, leading empty argument, doubled comma, and trailing token. The target
for those five exact rows is tree-free `Rejected`; the observed candidate
status in that capture was `Unsupported`. This does not classify other splat forms
as malformed. The pin AST projection was suppressed for the matrix; the
candidate projected its two Complete controls. No generic AST parity was
established.

Three separately captured header controls—an untyped parameter before a
multiline generic, a default after a multiline generic, and a multiline
generic result—are pin `Complete`. They remain outside this slice's
same-line untyped/default contract and must stay tree-free `Unsupported`.
`SyntaxNodeCallableValidator` already rejects any CR/LF in a whole signature
that has an untyped parameter or default. The parser must classify these
forms before tree publication, including newlines consumed inside generic
arguments or a result type.

The separately measured plain typed parameter `def f(x : Int32\n)` is also
pin-Complete; its captured predecessor result was `Rejected` at the closing
parenthesis. The implementation keeps that exact final-parameter newline boundary tree-free
`Unsupported`. This does not broaden multiline typed-signature admission.

A historical 50-member capture had 49 `Unsupported` rows and reported 11
first failures at a type application's opening `(`. That is historical reach
evidence, not an estimate of how many files this slice will complete. The existing TypeParser owns
type-only `Path` and nullable suffix syntax; `PathParser` owns qualified and
global paths. An expression such as `items(String)` remains an ordinary call.

## Admitted grammar and ownership

Admit positional type application only in a direct nominal-body `MethodDef`
that is receiver-free: its ordinary named `MethodParameter` restriction and
its result-type slot. The direct-member call to `MethodParser` in
`nominal_member_parser.cr` is the intended entry; the visibility-wrapper call,
top-level `FunctionDef`, receiver method, `@ivar` parameter, getter/ivar
declaration, cast target, function signature, and Generic applications in
superclass or type-declaration slots remain default-deny. The current matrix
does not authorize those slots. The existing `class Box(T)` declaration-header
control is already Complete and must remain Complete; it is declaration
parameter syntax, not a `GenericType` application. Existing direct `Self`
admission stays unchanged; `Self` as a generic base or nested argument is not
admitted.

Use an explicit typed parse-position policy, such as
`NominalMethodParameter` or `NominalMethodResult`, rather than a bare boolean
or the description string. The default remains the existing Path/NilableType
grammar. Pass the position
through recursive parsing, but independently validate the complete syntax
tree ancestry and slot: a forged `NilableType(GenericType)` must not smuggle a
Generic into `FunctionSignature`, `TypeDeclaration`, `NilableCast`, an ivar,
visibility-wrapped method, or receiver-qualified result. A local node-shape
check alone cannot establish that owner policy.

The admitted type forms are:

```text
TypeExpr      := TypeAtom NilableSuffix*
TypeAtom      := Path | GenericType
GenericType   := Path "(" TypeExpr ("," TypeExpr)* [","] ")"
NilableSuffix := "?"
```

The `(` must be byte-adjacent to the base Path. The measured spaced form
`class Box\n  def f(value : Array (Int32))\n    value\n  end\nend\n` is
pin-Rejected with `UnexpectedToken` at the opening parenthesis `[32,33)`. In an
opted-in position the candidate must return a tree-free `Rejected` with
`generic type opener must be adjacent to its path` at `[32,33)`. The status-only
capture is
`.cache/oracle/verification/generic-type-syntax-design/preparation/spaced-generic-opener/runs/generic-spaced-opener-pin-20261003-01/record.json`
(SHA-256 `d65632bb4b228f0f586a74123c149d1cfdf8144a9244b8ae637b3722f8906e9d`).
Default-denied caller positions remain tree-free `Unsupported` before this
adjacency check. This admits one or more positional arguments, nested
applications, and the two measured nullable placements. Empty argument lists remain `Unsupported`
until a full pin AST is captured, even though the pin status matrix says the
empty form parses. Unions, grouped/named/numeric arguments, splat forms other
than the exact measured `Tuple(Int32, *)` rejection, Generic applications in
superclass/type-declaration slots, and nested `Self` remain deferred. The measured named and numeric cases—`Pair(K: String, V: Int32)` and
`StaticArray(UInt8, 4)`—remain tree-free `Unsupported`; these forms are outside
the positional type grammar. The five pin-rejected malformed rows
target `Rejected`, correcting the captured predecessor's `Unsupported`
classification. Generic application is parsed only
while parsing a type; it does not change expression-call recognition.

Append `GenericType` to the syntax-kind enum. The node has no metadata and
children `[base Path, argument 1, ...]` in source order; it requires at least
one argument. `NilableType` remains the existing one-child wrapper and may
wrap a Generic or appear as a Generic argument. The compact projection is
`{kind: "GenericType", base: <TypeName-or-Path projection>, arguments: [<TypeExpr>, ...]}`;
arguments recursively project as `TypeName`/`Path`, `GenericType`, or
`NilableType`. The full pin projection emits measured Generic fields (`name`,
ordered `type_vars`, `named_args_present: false`, `suffix: "None"`); nullable
wrappers project through the pin's synthetic global Nil at the measured
wrapped-operand location.

Both schema additions are explicit opt-ins. For the compact
`nominal-declarations` profile, add `--nominal-type-schema
legacy-v1|generic-types-v1` to `compare_parser_slice.py`; `legacy-v1` remains
the default, and existing imported APIs without the new argument retain their
old output. The legacy branch must keep enforcing its exact historical
43-row `NOMINAL_EXPECTATIONS` partition. The `generic-types-v1` branch is an
explicit second corpus route, not an expansion of that partition: it requires
the dedicated 27-row roster with exactly 12 `oracle` rows (the ten captured
Generic forms plus `ordinary_expression_call_control` and the already-Complete
`generic_declaration_header_control`), ten `unsupported` rows (the remaining
valid-but-deferred forms), and five `rejected` rows (the measured malformed
forms). It compares ASTs for all 12 oracle rows and pin status/diagnostics for
the other rows; it must not send newly Complete Generic trees through the
legacy projector. Forward the selected schema to both candidate and embedded
pin serializers. Omitted selector means `legacy-v1`, never schema inference.

For source-span comparisons, retain the independent Def selector and add
`generic-types-v1` as an opt-in AST selector. The generic fixture command is
`compare_parser_slice.py --profile source-span
--source-span-def-schema shared-types-v1
--source-span-ast-schema generic-types-v1 ...`: the AST selector extends the
shared-types AST fields with Generic projection and does not replace the Def
schema. Existing defaults and old output remain byte-stable. Unknown
selectors, profile/schema mismatches, or pairing the generic AST schema with a
non-`shared-types-v1` Def schema fail closed; omitted selectors never infer a
schema from fixture contents or paths. Both generic schema routes are
opt-in-only, and the old 43-row nominal route remains independently testable.

The source-layout validator must anchor the Generic span from base start
through the closing `)`, validate the base, ordered arguments, opening/closing
delimiters, separators, and exact captured trivia, and reject extra payload,
clipped/extended spans, child reorderings, and hidden delimiters. The pin
fixtures—not reconstructed summaries—define the admitted comment/newline
arrangements. Recursive parse depth and node creation stay under existing
budgets; do not add a source module or require edge by default.

If a generic application contains a newline and the complete method
signature has any untyped parameter or default, classify it tree-free
`Unsupported` before validation. Do not relax the callable validator's
same-line law. Separately, the measured plain typed signature
`def f(x : Int32\n)` is pin-Complete and must be classified tree-free
`Unsupported` at the final-parameter newline boundary. This is a targeted
classification correction; it does not admit general multiline typed
signatures.

## Consumers and non-goals

Keep `GenericType` unsupported in native scalar lowering. From a
parser-created, admitted nominal-method tree, select the actual Generic node
and call `ScalarLowerer.lower_roots(tree, [generic.ref], generic.span)`; the
verified result is `UnsupportedSyntax`. The complete owner validator rejects a
forged scalar `FunctionSignature` before publication, so this slice makes no
downstream lowering claim for that unpublishable tree. Separately, nominal
method ownership and the full native compile path are guarded to produce no
executable, staging, or output artifact.

There is no generic specialization, type inference/checking, layout, ABI, code
generation, or runtime execution. Parser completion and serialized-AST parity
establish none of those capabilities. Keep `max_nesting=128`,
`max_nodes=100_000`, `max_ast_depth=256`, source-closure limits, and all
capture/time/output caps unchanged. The current closure harness and capture
passed at the packet scope; all 50 full-file projections and parity remain open.

## Falsifiers and stop rule

The compileable public RED was captured before `GenericType` existed: it asserted
`Complete` for a measured pin-valid application that returned tree-free
`Unsupported`. The first actual behavioral RED had 3 examples, 3 failures, and 0
errors; its record SHA-256 is `dd5daf5df34ba21e15eae7b841546e4b5455bcaee54420b8f6b079f05f465916`. Compile/setup failures were not counted as RED evidence. After the kind landed, topology, exact spans, and complete pin ASTs for all
ten captured forms were checked. Compile or setup failures are inconclusive and
were not counted as behavioral RED.

Also retain the 27-row status controls, the three header-interaction controls,
the five pin-rejected malformed controls with their target rejection status,
ordinary-call behavior, the already-Complete `class Box(T)` control, and
default-deny caller controls. Forged-tree
tests must attack owner/slot ancestry through both direct Generic and
`NilableType(GenericType)`, child order/count, metadata, delimiter and span
mutations. Native tests must reach the Generic ref through `lower_roots`, then
separately test method ownership and artifact absence; keep the forged
scalar-signature result distinct. If a valid deferred row becomes
`Rejected`, a malformed measured row becomes `Complete`, an old schema/default
changes, or the source census advances only by a consumed prefix, stop and
reopen the boundary. A green admitted matrix is not whole-source compatibility,
runtime support, or bootstrap progress.
