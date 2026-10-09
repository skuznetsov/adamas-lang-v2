# Trailing parameter commas in nominal method headers

Status: **VERIFIED only** for one optional final comma after at least one parsed parameter in the already admitted nonempty, parenthesized nominal method parameter lists and combinations explicitly measured below. The pin, public RED, candidate status/AST comparisons, preservation controls, focused and full Adamas v2 spec suites, formatter, and fresh source-closure census support this bounded syntax claim. This does not admit general Crystal syntax or execution semantics.

Current boundary note: the later [receiver-qualified Generic annotation slice](RECEIVER_GENERIC_ANNOTATION_SDD.md) admits an ordinary typed direct-self Generic parameter when that existing parameter-list form has its final comma. That is the already supported comma after the last parameter, as in `values : Array(Int32),`; it is not a trailing comma inside the Generic application, such as `Array(Int32,)`, whose grammar remains owned by TypeParser. This later syntax admission has no refreshed Pin/AST parity evidence, so the measurements and historical exclusions below remain tied to the earlier comma slice.

## Admitted boundary

Admit exactly one optional final comma after a nonempty parameter list and before its owned closing `)`. The comma adds no AST node and does not reorder, synthesize, or remove parameters. The `MethodSignature` continues to own the complete parenthesized list; each parameter retains its original source span, binding, type/default flags, and order.

The 11 pin-accepted target compositions cover ordinary typed one- and two-parameter lists, generic, same-line default, untyped and `@ivar` parameters, `Module` and `private` method members, a typed receiver method, and ordinary typed direct methods with one or repeated LF after the comma. These compose only with their existing parser routes. The eligible ordinary typed form already permits LF before `)` without a comma; that predecessor behavior is preserved, not newly admitted.

Two additional pin-accepted rows are preservation controls: a top-level scalar-shaped declaration exercises an existing parser route, and an empty receiver-parentheses form has no final comma. At the time of this historical comma slice, six other pin-accepted rows remained outside it: receiver generic, receiver private, receiver defaulted, receiver untyped, receiver `@ivar`, and a comment after the comma. The later receiver-Generic syntax slice supersedes only the generic-parameter candidate guard at its exact typed direct-self slot; it does not expand receiver-private/default/untyped/`@ivar` forms. The pin rejected an empty receiver list with a comma, LF before the comma, and a doubled comma. CRLF and default/untyped/`@ivar` header LFs are not widened. Typed receiver plus LF after its final comma has no separate pin/AST row, so no standalone composition claim is made.

## Pin measurement

The fixed Crystal 1.21.1 pin record is indexed in the [evidence packet](../.landmark/evidence/trailing-parameter-comma-syntax.json): 22 source rows, 19 accepted with 152 AST nodes, 3 `SyntaxException` rejections, and a stable 132-file physical input snapshot. The pin compiler is Crystal 1.21.1 commit `73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef`, tree `730a7bb495489de56f9d9681e2f6fbcf86d64794`, binary SHA-256 `a8dcc320d058107ee84f8504ce42d87d929e2a31ec7f7e41a08992079aaf4fe6`.

The pre-implementation [public RED](../.landmark/evidence/trailing-parameter-comma-syntax.json) had 13 examples: 11 intended unsupported-to-complete behavior failures, zero errors, and two passing preservation controls.

## Implementation and verification outcome

The parser recognizes the final comma only after a fully parsed parameter and before its owned close. The callable-layout validator and SourceSpan normalizer require horizontal trivia before that comma, then apply the existing post-comma gap. With no comma, the predecessor close-gap rule remains unchanged. Empty lists, extra commas, LF-before-comma, comments/CRLF expansion, and the existing default, parameter-kind, receiver, and owner guards remain fail-closed.

Focused specs passed 206 examples; the pinned formatter check passed; and the full **Adamas v2 spec suite** passed 481 examples with zero failures, errors, or pending examples. This is not the upstream Crystal compiler suite.

The candidate status/AST route completed through two linked records. Attempt `-03` recorded 59 successful children, a 22-row status partition of 13 `Complete`, 6 `Unsupported`, and 3 `Rejected`, and 28 candidate AST wires. Root independently compared those 28 wire files with their pin ASTs and found exact equality across 220 pin nodes / 387 candidate references; that offline comparison was not a separate batch child. Child 60 failed on a stale fresh `generic-types-v1-27` preservation route, and its last six controls did not run in that attempt.

The fixed six-control continuation passed with stable 344-input snapshots, reusing the 59 successful children rather than rerunning them. Its six expected exit codes were `0, 0, 0, 0, 1, 1`: four successful controls and two intended schema-rejection controls. Across the two captures there are 65 successful relevant checks among 66 total child invocations; the obsolete v1 route remains a preserved failure, not a parser regression and not a passing check.

The current generic `v2-39` preservation route retains all 27 former source/name rows, with only `ivar_type_caller` and `getter_type_caller` intentionally promoted from `Unsupported` to oracle by the earlier generic field/getter owner slice. The fresh v1 serializer gates generic `TypeDeclaration` owner output to v2, so the stale v1-27 child cannot represent those two current forms. The current v2-39 matrix has 39 checks: 22 oracle/AST, 12 `Unsupported`, and 5 `Rejected`. Ten historical v1 fixtures (90 pin nodes) and 18 historical v2 fixtures (157 pin nodes), plus two typed controls and three owner controls, reused immutable wires; both schema-pair output streams were identical. The no-`Def` omitted/default and explicit `legacy-v1` normalizer responses were byte-equal, while shared-`Def` inputs were rejected under both defaults. The historical 43-case route and its default/explicit comparator parity remain preserved.

The fresh canonical source-closure capture covers 50 sources / 521,405 bytes, with 54 local edges, 7 external edges, and 5 external names. The pin accepts all 50; the candidate census is 1 `Complete` and 49 `Unsupported`. Relative to the method-header predecessor, status and phase changed on zero sources, first diagnostics changed on 8, and source identities changed on 2. The configured bounds were unchanged: 50 sources, 65,536 bytes per source, 524,288 aggregate source bytes, 120 seconds per child, and 1,048,576 captured-output bytes. Full AST projection and parity remain open for all 50 sources.

## Rejected and guard-only surface

This comma slice does not admit a comma in an empty list, a comma-only list, multiple final commas, or doubled separators. It did not expand top-level scalar-function syntax, casts, superclass/declaration annotations, non-parenthesized methods, method ownership, receiver forms, type restrictions, default expressions, or runtime behavior. The later receiver-Generic syntax slice is a separate parser/owner change and adds no projection/parity claim. The parser, validator, and normalizer must continue to agree on the exact separator boundary; a structurally valid tree is not evidence of arbitrary wire authenticity.

A same-lineage adversary review returned **ROBUST** within the measured optional-final-comma syntax, AST, and guard boundary. Root independently authenticated the pin, RED, spec, formatter, status/AST, control, and closure records. This review does not establish the unmeasured typed-receiver-plus-LF composition or arbitrary-wire authenticity.

## Non-goals

No generic resolution, type inference, specialization, evaluation of defaults, code-generation semantics, general Crystal grammar, whole-source AST parity, LSP completion, or `S0 → S1 → S2 → S3` bootstrap completion is claimed. The project objective remains full pinned Crystal 1.21.1 language and standard-library compatibility through that self-bootstrap chain. A later grammar increment requires its own pin-only discriminating boundary and review.
