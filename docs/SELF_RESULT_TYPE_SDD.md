# Receiver-Free `self` Method Result SDD

## Contract

Admit one source-owned `self` token as the final result leaf of an existing
nominal `MethodSignature`. Map it to the existing `SyntaxNodeKind::SelfType`;
do not add a kind, ordinal, wire schema, or profile switch. A receiver-free
result is independent of parameter count: the existing method-header route
continues to decide which parameter forms are admitted, with no new parameter
variant policy. Existing zero-parameter receiver-qualified `: self` remains
admitted, while receiver-qualified results with parameters remain Unsupported.

The pin source represents this type as `Crystal::Self`, a childless AST node:
`source/src/compiler/crystal/syntax/parser.cr` constructs `Self.new` for the
`self` type token, and `source/src/compiler/crystal/syntax/ast.cr` defines
`Crystal::Self` at lines 2450–2464. Projection must preserve that type identity;
it must not substitute `Crystal::Var("self")`.

## Caller and ownership boundary

`MethodParser.parse_definition` currently has three callers, all in
`NominalMemberParser`, which is entered from a nominal body:

| Caller | Current result position | Result-type scope |
| --- | --- | --- |
| Direct nominal `def` | `NominalMethodResult` | receiver-free method, or existing receiver-qualified route |
| Visibility-wrapped `def self.name` | `Default` | receiver-qualified route only |
| Visibility-wrapped bare `def name` | `Default` | receiver-free method through existing private/protected wrapper shape |

The `self` leaf is handled by the method-header parser itself, not by changing
`TypeParser` permissions or any caller's type position. This admits only the
exact leaf at these already-nominal method-parser entry points and leaves
Generic/Union composition permissions unchanged. Tree validation must prove
that a receiver-free result belongs to a `MethodDef` whose signature is its
first child, whose body is its second child, and which is either a direct
`NominalBody` member or the child of an exact existing private/protected
visibility wrapper. The `NominalBody` must be the final body of a `ModuleDef`
or `ClassDef` (including the existing struct and abstract-class encodings).

Top-level `fun` declarations use `FunctionDefinitionParser` and
`TypeParsePosition::Default`; top-level `def` does not call `MethodParser`.
Neither route gains `: self` support. `public` is the existing default
visibility, not a wrapper node in this parser corridor.

## Kept out of scope

- `Array(self)`, `self?`, `self | T`, grouped forms, or any other composition
  containing `SelfType`; generic and composition permissions do not change.
- `def self.name(...): self` with any parameters, and receiver-qualified
  `self` parameters; their existing refusals remain.
- `self` in function result types, locals, aliases, fields, properties, or
  other `TypeParser` positions.
- Forged `Var("self")`, clipped/comment-inclusive spans, wrong owners, or a
  native lowering for `SelfType`. Native compilation must continue to fail
  closed until a separately evidenced lowering exists.

## Evidence and falsifier

The focused parser/header selection passed 90 examples with no failures,
errors, or pending examples under the recovered pinned Crystal 1.21.1 / LLVM
22.1.8 runtime. The exact five-file `crystal tool format --check` passed, and
before/after snapshots confirm those `.cr` inputs did not change during the
run. The SUP03 driver and receipts are in the external
`self-result-focused-20261016-02` run directory; its runner SHA-256 is
`002fc95050281f17d86887f6f46125055d2c8fccdcbafbf19884ecb0bd28e30b`.

Two complete candidate ASTs match the pinned Crystal AST exactly: a direct
receiver-free result (22 nodes; source SHA-256
`4fd59663dc19f239a6168ce817ad38d4d8244174e802fcd4e8cc580bf9a025c9`) and a
visibility-wrapped result (16 nodes; source SHA-256
`1f60b8ae2d567dd7c3faf9cfee1ac7c183d42a16cab71bad66b01789e6e3da51`). The
direct pair covers zero parameters, typed parameters, a defaulted `Bool`
parameter, and a `Self` parameter/result; the wrapper pair includes private
and protected methods. Both Pin trees contain `Crystal::Self`, and the
candidate trees contain `SelfType`, with exact full-tree equality. The
external capture receipts are in `self-result-pin-20261016-01`.

The source-owned wire checker passed eight actual retained wires and rejected
101 strict source/AST mutations. The synthetic public-project checker also
rejected forged `Var("self")`, clipped/comment-inclusive spans, wrong
owner/wire placement, wrong context, and wrong bytes. The existing
zero-parameter receiver-qualified `: self` result remains admitted;
receiver-qualified result-plus-parameter and `self`-typed receiver-parameter
cases remain refused, as do nested type compositions. Root's adversary review
is **ROBUST within this bounded parser, source-ownership, source-span, selected
projection, and regression scope**.

The fresh whole-file probe remains incomplete: it reports tree-free
`UnsupportedSyntax` at `[9387,9391)` with message `receiver-qualified method
Self result cannot accompany parameters`. The source SHA-256 is
`43667c48c84dbe57b8e0c80569712cdb9d71c10da4015ad25fa99d6462accd06`; the
captured output is [frontier probe stdout](</Volumes/Nata's Data/MLData/adamas-v2/self-result-frontier-20261016-05/steps/frontier-probe/stdout.bin>)
(SHA-256 `c4ebf3dc7c7990727931414093bfb08a6aea6ac5cc731964a29d59e29fcae785`).

The final public Crystal gate passed 153 specs / 1,876 examples, with zero
failures, errors, or pending examples. The 322 deduplicated inputs match
before, after, and current source snapshots at SHA-256
`7e49353c484e39b7e185991b48fcb6442c128574d9a1f11a5c9fb5ace55cea09`; the
input inventory SHA-256 is
`20eff86aa8f045075403188348635d3f5ef00a0386cf3af88542b466881e603a`. The
[public gate result](</Volumes/Nata's Data/MLData/adamas-v2/full-public-specs-20261016-sourceclosure-03/reports/result.json>)
has SHA-256 `0cb5ee330f9d5c2b05ae283d212a40f4c833325637a567e5778fc10c6ce24353`;
its [step receipt](</Volumes/Nata's Data/MLData/adamas-v2/full-public-specs-20261016-sourceclosure-03/steps/full-public-specs/step-result.json>)
has SHA-256 `a889ecd69570ab3b796f22b4ef22625da46558f6e708efd85907cc6852a89b19`,
and the [post-run source snapshot](</Volumes/Nata's Data/MLData/adamas-v2/full-public-specs-20261016-sourceclosure-03/snapshots/after.json>)
has SHA-256 `7e49353c484e39b7e185991b48fcb6442c128574d9a1f11a5c9fb5ace55cea09`.

The native probe parsed both selected receiver-free methods to `Complete`
with a tree, then refused before staging because the existing scalar/native
method-shape guard rejected the class body. This is not a Self-specific native
diagnostic and establishes no `SelfType` lowering or execution. This slice
does not establish whole-file compatibility, type semantics, native support,
or S0–S3 bootstrap completion.

Any mismatch in AST constructor, source span, owner proof, or a negative
control falsifies this slice. Receiver-qualified result/parameter cases and
nested type compositions must continue to be refused.
