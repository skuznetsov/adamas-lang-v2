# Nominal Include Syntax SDD

**Status:** VERIFIED within the bounded parser, source-owned immutable-tree,
regression, formatting, and parse-only source-observation scope below.
**Frontier:** One source-owned `Path` or `GenericType` target as a direct member
of the final `NominalBody` of a `ClassDef` or `ModuleDef`. Include semantics are
not implemented.

## Contract

The `Include` node has no payload and exactly one direct `Path` or
`GenericType` child. Repeated Include declarations remain separate and ordered.
The parser accepts simple, qualified, and absolute paths, plus adjacent generic
types admitted by the existing `TypeParser`; nested type arguments retain that
parser's recursive grammar and checks. The target span and Include span end at
the same byte. Source ownership requires the Include keyword and target to
belong to the final represented nominal body, with a horizontal-only gap
between the keyword and target. Existing receiver-qualified `include` calls
keep their ordinary call handling.

The generic root is admitted through a narrow shared `TypeParser` atom route.
This does not admit the full annotation grammar. Multiple targets, `extend`,
empty generic arguments, nullable or grouped roots, a union Include target,
`include self`, and top-level, method, control, enum, or visibility-wrapped
placement remain outside the slice. A newline or comment between `include` and
its target is also outside it. The existing generic parser's trailing-argument
comma is retained.

The source-owned nominal-body fact authenticates the represented owner and
final body edge. Include validation rejects a target clipped before its generic
suffix, a target borrowed from another source interval, and an Include moved to
another represented owner. These are local tree-integrity checks; they do not
prove complete source/tree coverage or constrain a caller that deliberately
selects a valid lower-level root.

## Measured compatibility boundary

The Crystal 1.21.1 Pin/candidate pair measured 15 forms. Pin accepted adjacent
`include Enumerable(T)` and `include Iterable(T)`, nested
`include Enumerable(Array(T))`, absolute `include ::Enumerable(T)`, qualified
`include Collections::Enumerable(T)`, the simple Path control,
`include Enumerable(T,)`, `include Enumerable()`, `extend Enumerable(T)`, and
`include A | B`. Pin rejected spaced `include Enumerable (T)`, `include T?`,
grouped `include (Enumerable(T))`, a missing first generic argument, and a
missing closer. The distinct public guard fixture `include Enumerable(T)?`
is not a Pin result. Pin's accepted `include A | B` parses as
`Crystal::Call("|", receiver Include(A), arg B)`, not as an Include node with a
union target. Pin's acceptance of `extend` and empty generic arguments does not
admit them locally.

For `class C\n  include Enumerable(T)\nend\n`, the Include span is `[10,31)`,
the target span `[18,31)`, `Enumerable` `[18,28)`, and `T` `[29,30)`. For
nested `Enumerable(Array(T))`, the target is `[18,38)` and `Array(T)` is
`[29,37)`.
The [pair report](</opt/mldata_ssd/adamas-v2/include-generic-next-frontier-20261023-01/reports/include-generic-pair-report.json>)
(SHA-256 `2a09af3951e4ad08002170d2c551f2547c70d2d5552e73304e8af6f8f0c35dae`)
records these compatibility observations. The initial public parser/tree RED
had two public failures and two passing integrity controls; it is retained as
the falsifier record, not as a green result:
[RED result](</opt/mldata_ssd/adamas-v2/common-call-block-gates-20261023-01/include-generic-red-01/result.json>)
(SHA-256 `b33f81e9721582780034344fbc0a16f74c4326af8acd4127aea3c6525fbb6cf5`).

## Verification

The final nine-spec focused gate passed 54 examples; the exact nine changed
Crystal paths passed `format --check`; the full suite passed 3,507 examples.
All 843 declared inputs were unchanged, with zero failures, errors, or pending
examples in each test gate. Root independently audited these results.

Focused reproduction (expected: 54 examples, zero failures/errors/pending):

```sh
/opt/homebrew/Caskroom/miniconda/base/bin/python3.12 -I -B scripts/test.py \
  --crystal /Users/sergey/Projects/Adamas/adamas_v2/.cache/oracle/crystal-73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/source/.build/crystal \
  --temp-root /opt/mldata_ssd/adamas-v2/common-call-block-gates-20261023-01/tmp \
  -- --error-trace \
  spec/frontend/include_generic_spec.cr \
  spec/frontend/include_generic_integrity_spec.cr \
  spec/frontend/include_member_spec.cr \
  spec/frontend/include_member_guard_spec.cr \
  spec/frontend/include_member_transport_guard_spec.cr \
  spec/frontend/generic_type_syntax_spec.cr \
  spec/frontend/generic_type_guard_spec.cr \
  spec/frontend/generic_annotation_owner_spec.cr \
  spec/frontend/generic_annotation_owner_guard_spec.cr
```

Formatting reproduction (expected: exit status 0):

```sh
/Users/sergey/Projects/Adamas/adamas_v2/.cache/oracle/crystal-73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/source/.build/crystal tool format --check \
  src/adamas_v2/frontend/expression_parser.cr \
  src/adamas_v2/frontend/include_ownership_validator.cr \
  src/adamas_v2/frontend/nominal_member_parser.cr \
  src/adamas_v2/frontend/syntax_node_declaration_validator.cr \
  src/adamas_v2/frontend/syntax_tree_validator.cr \
  src/adamas_v2/frontend/type_parser.cr \
  spec/frontend/include_generic_spec.cr \
  spec/frontend/include_generic_integrity_spec.cr \
  spec/frontend/include_member_guard_spec.cr
```

Full reproduction (expected: 3,507 examples, zero failures/errors/pending):

```sh
/opt/homebrew/Caskroom/miniconda/base/bin/python3.12 -I -B scripts/test.py \
  --crystal /Users/sergey/Projects/Adamas/adamas_v2/.cache/oracle/crystal-73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/source/.build/crystal \
  --temp-root /opt/mldata_ssd/adamas-v2/common-call-block-gates-20261023-01/tmp \
  -- --error-trace
```

The [focused result](</opt/mldata_ssd/adamas-v2/common-call-block-gates-20261023-01/include-generic-focused-01/result.json>)
(SHA-256 `6f9e3f4cb02de7b9f85b2f10b816a0a63c4523a4fd48c68ec3a5ee1b82b92cb6`),
[format result](</opt/mldata_ssd/adamas-v2/common-call-block-gates-20261023-01/include-generic-format-check-01/result.json>)
(SHA-256 `56fb5d0b1126d7aa5177e4a8eaa9264b54bb34516dcf6cb87cabe525022a4834`),
and [full result](</opt/mldata_ssd/adamas-v2/common-call-block-gates-20261023-01/include-generic-full-01/result.json>)
(SHA-256 `d162ee9a118e438c91dd370ceba58dc37bc9190ba612ac9424b8b0a807f19148`)
are the audited gate records.

## Parse-only source observation and limits

The root-audited V41 CompileSession observation is `Stable / closure Rejected /
NotReady`, with 214 discovered units (91 `Complete`, 123 `Unsupported`, 0
`Rejected`). It preserves all 214 V40 URIs and all 91 prior `Complete` units.
The frozen 222-file `src/bin` source map is SHA-256
`346ab5367884147b08900aa517d38d546f69ee4294747f080a2ccf128f4083e4` at base
HEAD `edfc58a1ed4ad564c8dd4c85e9e10d98daca33a4`. The next `set.cr` frontier
advanced from the Include at `[787,788)` to
`protected def initialize(*, using_hash @hash : Hash(T, Nil))` at
`[1172,1182)`. The observer labels this `keyword-only method parameters
require a type restriction`; the source form is a keyword-only external/internal
parameter name with instance-variable binding, not an untyped-default case.
This parse-only capture is not full source closure or typechecking. See the
[V41 report](</opt/mldata_ssd/adamas-v2/include-generic-source-capture-v41-20261023-01/capture-01/probe-report.json>)
(SHA-256 `5c0403d0d3afabd3596ac952345f704b966d025898ecbfe7a116d1f94dd5906a`),
[receipt](</opt/mldata_ssd/adamas-v2/include-generic-source-capture-v41-20261023-01/capture-01/receipt.json>)
(SHA-256 `bbbdf6f22d1bf3b33ba74eef884ab6b493f1a3cb2bf2abef877bbd60c42f2607`),
and [cleanup evidence](</opt/mldata_ssd/adamas-v2/include-generic-source-capture-v41-20261023-01/capture-01/cleanup.json>)
(SHA-256 `0ab104383db04b1f33981583020ea8ce6a007ba1e9f9c912f941ac98138be758`).

This slice adds no target resolution, mixin installation, inherited-member
behavior, type/layout semantics, HIR admission, native Include execution,
ProductCompiler result, full Crystal compatibility, or S1/bootstrap claim.
If a source-owner or downstream refusal regresses, revert the generic Include
admission and its ownership checks together while preserving the Path slice.
Changes to parser/compiler, Include or nominal-owner validation, fixtures,
toolchain, source-map inputs, or capture tools reopen the affected claims and
require the corresponding focused, format, full, and capture checks to be
refreshed.
