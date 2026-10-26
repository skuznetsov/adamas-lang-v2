# Typed method block parameter grammar

**Status: VERIFIED for the measured parser and source-ownership scope.** The
extension admits the common recursive type grammar in typed method `&block`
formals. It remains parse-only: no HIR, typechecking, callable values,
closure capture, native lowering, or runtime behavior is implied.

## Scope and source-owned tree

The formal remains confined to receiver-free nominal method routes under
Module, Class, and Struct. Receiver-qualified methods, top-level `def` routed
through `FunctionDefinitionParser`, and attached `do |x|` blocks remain
outside this slice. Named formals bind in the method body; anonymous formals
do not.

Keep the existing shape:

```text
MethodBlockParameter
└── ProcType
    ├── ProcTypeInputs (ordered type roots; may be empty)
    └── optional output type root
```

Parse each input and optional output through the existing `TypeParser`, rather
than maintaining a second Path/Generic/Union grammar in the formal parser.
That reuses its current `Path`, `GenericType`, `GroupedType`, `NilableType`,
`UnionType`, and `TypeOf` productions, including qualified and absolute Paths
and `Proc(...)` as a generic Path application. `ProcTypeInputs` retains input
order; zero inputs retain the zero-width span at the outer `->`. Omitted
output remains absent, with the `ProcType` ending at that arrow. The explicit
wildcard output remains limited to an anonymous zero-input formal.

The source validator must admit recursive type roots in Proc input slots and
the optional output slot while preserving each constructor's existing shape,
source spans, and ownership checks. The outer Proc arrow and top-level commas
remain owned by this formal production. No other caller gains these type
forms by this change.

The bootstrap witness is
`src/adamas_v2/frontend/syntax_source_layout.cr:171`, which declares
`&node_for : NodeRef -> SyntaxNode?`. Pin accepts that optional output; the
previous method-formal parser and shape validator independently enforced
Path-only input/output rules (baseline `337b2a6`). This slice now reuses
`TypeParser` and its existing type-root ownership machinery. The first
remaining capture diagnostic is at `syntax_source_layout.cr:188`, on
`expression_consumed_end(child, &node_for)`, bytes `[9267,9268)`; the optional
output itself is no longer the barrier.

This is a CAUTION change: recursive type roots widen the authenticated tree
surface. The strongest risk is accepting a forged child in the wrong Proc
slot or losing local/source binding in a `TypeOf` subtree. Preserve its
source-consistent Var/Call resolution in the preceding formal scope; reject
binding or source forgeries, and retain exact outer arrow, comma order,
LF-close, and method-result boundaries.

## Measured boundary

Pin Crystal 1.21.1 accepts named and anonymous formals with zero or more
ordered inputs and an optional output. The measured recursive families
include relative, qualified, and absolute Paths; Generic, grouped, nilable,
and union types; `typeof(value)`; and nested instances of those forms in
inputs and outputs. `Proc(NodeRef, Bool)` parses as a generic type
application. A single LF after a completed output may precede the enclosing
method-parameter close, including for Generic, grouped Union, and nested arrow
outputs; reuse that close-layout rule without requiring the output root to be
a Path.

Pin's AST normalizes `T?` as `Union(T, Path.global("Nil"))`; this parser's
shared tree represents it as `NilableType`. Explicit `T | Nil` uses a relative
`Nil` Path in Pin, and grouping remains visible in both trees. Validate the
candidate's own source-authenticated shape; do not require Pin and candidate
internal node kinds to match.

Pin also accepts nested arrow Proc types, including parenthesized nested
arrows and `NodeRef -> -> String`. The current shared `TypeParser` has no
Proc-notation constructor, so this slice does not add a parallel method-formal
parser for those forms. They remain a measured global TypeParser frontier.
Unparenthesized `NodeRef -> String -> Bool` is rejected by Pin. Pin also
accepts `Array(String,)`, which the existing TypeParser also admits; keep that
as a positive control, not a malformed-input negative. Malformed missing
inputs, repeated separators, and incomplete union arms remain rejected.

Keep the outer header fences: `&name` is adjacent, anonymous syntax uses
`& :`, and the measured horizontal-only layout around the formal marker,
colon, and outer arrow remains unchanged. Other type positions, untyped or
defaulted block formals, receiver-qualified methods, and top-level functions
remain outside the admission change.

## Downstream boundary

Project HIR and native nominal static-method admission remain fail-closed for
`MethodBlockParameter`. Parser `Complete` does not imply projection,
semantic, native, or execution support.

## Falsifier and verification

The regression surfaces are
`spec/frontend/typed_method_block_parameter_spec.cr` and
`spec/frontend/method_block_proc_delimiter_spec.cr`. They cover Pin-accepted
common types recursively in inputs and output, `typeof` binding,
qualified/absolute Paths, optional output, the LF-close case, and existing
named/anonymous binding behavior, with malformed-source and forged
span/ownership guards. A Pin-accepted common-TypeParser row returning
`Unsupported` or `Rejected`, a synthesized output node, reordered input,
a bound `typeof` operand reclassified as an implicit Call, or malformed source
returning `Complete` falsifies the contract. Nested arrow Proc forms remain
outside this slice; their future admission belongs in shared `TypeParser` and
its consumers. The focused run passed 99 examples before one exact
`TypeOf`-binding assertion was strengthened. The pinned formatter and final
unfiltered suite covered the final source bytes; the suite passed 4,391
examples with zero failures, errors, or pending.
The canonical census, preserved-complete comparison, and source/tool-map
evidence are in the [current Bootstrap capture](BOOTSTRAP_SDD.md#current-parser-capture-2026-10-26).

Pin source, argv, status, and raw AST observations are preserved under
`/opt/mldata_ssd/adamas-v2/proc-block-type-pin-20261026-01/`, including the
[main matrix](</opt/mldata_ssd/adamas-v2/proc-block-type-pin-20261026-01/stdout.raw>)
and [qualified/`typeof` follow-up](</opt/mldata_ssd/adamas-v2/proc-block-type-pin-20261026-01/qualified-type-followup/stdout.raw>).
These are parser/AST observations only. The final suite passed; the canonical
capture completed with stable inputs and remains parse-only. It does not
establish source closure or compiler readiness.

Rollback is atomic across the formal wiring and recursive type-root
categories in `definition_parameter_parser.cr`,
`method_block_parameter_parser.cr`, `method_block_parameter_validator.cr`,
`syntax_tree_validator.cr`, `syntax_node.cr`,
`syntax_node_callable_validator.cr`, and
`syntax_node_declaration_validator.cr`, plus the focused specs and this SDD.
This slice reuses but does not change shared `TypeParser` or downstream
consumers. Reverting the whole set together restores the verified Path-only
baseline.
