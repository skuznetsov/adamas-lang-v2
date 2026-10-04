# Multiline typed method parameters composed with defaults and `@ivar`

**Status: VERIFIED** only for the syntax, candidate-AST projection, preservation,
owner checks, and bounded source-closure census in the
[multiline typed-parameter evidence packet](../.landmark/evidence/multiline-typed-parameter-syntax.json).
The implementation adds structural LF positions to eligible typed nominal
headers; defaults remain syntax-only. This does not establish general Crystal
compatibility, type checking, default evaluation, runtime behavior, or
bootstrap.

## Admitted behavior

The parser accepts the measured LF positions in nonempty parenthesized typed
parameter lists for receiver-free methods that are direct members of the final
`NominalBody` child of a `ClassDef` or `ModuleDef`. The captured forms include
ordinary typed parameters composed with same-line defaults, typed `@ivar`
parameters, and mixed ordinary/`@ivar` lists. Existing eligible typed header
positions remain admitted: after `(`, after a type colon, after a comma, and
before the owned `)`, including the measured repeated-LF cases. Generic and
nilable parameter types are preserved in the measured fixtures.

A default expression and its `=` separator remain same-line. The restriction
before `=` remains horizontal-only. The new ownership rule applies when a
`MethodSignature` contains CR or LF and a `ParameterDefault` and/or
`InstanceVariableParameter`: it must belong to a receiver-free `MethodDef`
whose first child is `MethodSignature` and last child is `MethodBody`, directly
inside a final nominal body. The enclosing class or module keeps its name `Path`
before that body. A visibility wrapper does not satisfy this owner rule.

Parser, callable-layout validation, whole-tree owner validation, and the
SourceSpan normalizer enforce the same byte-gap policy. Normalization permits
LF around defaults or `@ivar` parameters only under
`allow_multiline_typed_header`; this does not authorize multiline untyped
headers or relax the restriction-to-`=` and `=`-to-expression gaps.

## Preserved and excluded behavior

- Preserve existing single-line visibility forms and the previously admitted
  typed-only multiline forms.
- Keep multiline untyped parameters, receiver defaults and `@ivar` parameters,
  receiver-generic/defaulted/untyped forms, and multiline default RHS outside
  the slice. The focused module-default example is not a pin or AST row.
- Keep visibility-wrapped multiline default or `@ivar` methods outside the
  direct-owner rule. Forged non-direct and visibility-wrapped trees fail closed
  in the exercised validator cases.
- Do not admit comments, CRLF, LF before a comma, empty or doubled separators,
  LF after `=`, or required parameters after a default.
- Do not widen type syntax, result layout, top-level scalar functions,
  superclass/declaration annotations, semantic resolution, specialization, or
  runtime support.

The pin roster's receiver-typed-header plus LF-after-final-comma composition
has no dedicated row. Its behavior is unmeasured here; this packet makes no
claim that it is rejected or accepted.

## Evidence and limits

The authenticated pin-only capture contains 33 cases: 29 accepted and four
`SyntaxException` rejections, with 277 nodes and 540 coordinates. The public
pre-implementation RED ran ten examples and observed ten intended
status-assertion failures with zero errors or pending examples. The final
candidate status matrix is 33 rows: 22 `Complete`, seven `Unsupported`, and
four `Rejected`.

The frozen candidate-wire batch used the existing SourceSpan normalizer and
matched 50 fresh full ASTs exactly (436 pin nodes): 22 multiline rows / 216
nodes, 13 optional-final-comma rows / 98 nodes, and 15 method-header rows / 122
nodes. The 29 generic-schema wires and two typed controls were authenticated
and reused, not regenerated. The batch also checked the current generic-types
v2 matrix and legacy/default schema behavior. It did not run the alternative
`compare_parser_slice.py` full-AST route. A module-default positive was checked
by focused tests but is not a captured pin/AST composition.

The focused suite passed 75 examples, formatting passed for the recorded
inputs, and the full Adamas v2 spec suite passed 499 examples with no failures,
errors, or pending cases. The full suite is the Adamas v2 suite run with the
pinned Crystal compiler, not the upstream Crystal suite.

The fresh source-closure census contains 50 sources / 523,233 bytes (largest
member 40,880 bytes). The pin accepted all 50; the candidate reports two
`Complete` and 48 `Unsupported`. Against the optional-final-comma predecessor,
one candidate status, one phase, seven first diagnostics, and three source
identities changed; pin outcomes did not change. This is a status census, not
full-source AST parity: all 50 whole-source projections remain open.

The schema-2 closure observer was corrected so `Complete` may coexist with a
standalone eager-lexer `first_unsupported` observation. Invalid encoding and
`first_error` remain rejected. This observer migration was tested separately
and is not grammar evidence. Root independently authenticated the recorded
inputs, fixture projections, and closure result; the adversary review is
same-lineage and correlated. The packet is an evidence index, not proof by
structure.

No arbitrary-wire authenticity, type semantics, default evaluation, HIR/MIR,
LSP, complete Crystal/stdlib compatibility, whole-source AST parity, or
`S0 → S1 → S2 → S3` bootstrap claim is made. The full Crystal 1.21.1
language/stdlib objective remains open.
