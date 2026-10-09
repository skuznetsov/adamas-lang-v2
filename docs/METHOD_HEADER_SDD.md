# Parenthesized nominal method headers

Status: **VERIFIED for the bounded parser and source-span projection slice.** This does not claim general Crystal compatibility, semantic correctness, whole-source AST parity, or bootstrap completion.

## Admitted boundary

For direct method members of `ClassDef` and `ModuleDef` nominal bodies, parenthesized headers accept typed ordinary-identifier parameters. The measured line-feed continuations are after `(`, after a parameter colon, after a comma, and between the final type and `)`; repeated line feeds before `)` are included. The captured ordinary generic-type control remains admitted.

Parenthesized `self.name(...)` receiver signatures accept typed ordinary-identifier parameters and require an explicit result restriction. This rule applies to empty `()` as well as nonempty parameter lists. The measured empty forms have `Int32` and `self` results. The existing zero-parameter receiver form without parentheses, `def self.name : Result`, remains a separate supported form. At the time of this capture, receiver parameter and result annotations used `TypeParsePosition::Default`, and the pin-valid receiver-generic row remained tree-free `Unsupported`. The later bounded direct-self Generic annotation syntax slice supersedes that candidate guard for an ordinary typed parameter or final explicit result; see [Receiver-qualified generic annotation slice](RECEIVER_GENERIC_ANNOTATION_SDD.md).

Defaults, untyped and `@ivar` parameters, splats, external names, block parameters, visibility-wrapped methods, and unmeasured comment/CRLF/newline-before-comma gaps remain outside this admission. At this capture's source state, receiver-generic annotations were also outside; the later syntax slice linked above admits only the exact direct-self annotation slots under its owner and composition guards. Where the candidate has an explicit guard, these produce no tree. These guard outcomes do not claim pin rejection or rejection parity.

## Structural contract

`MethodSignature` children stay source ordered as `[parameters..., optional result]`. For parenthesized receiver signatures, the span owns the opening and closing parentheses and the result colon, and the result is mandatory. The no-parentheses receiver form retains its colon-start layout. Parser-produced admitted receiver trees pass whole-tree validation; constructors reject forged receiver trees with `ArgumentError` under the specific result and parameter guards.

The full-AST projection uses explicit `generic-types-v2` and `call-block-full-ast-v1` selectors for the current captured fields. Existing schema defaults and legacy fixture output remain unchanged. The normalizer's `_method` path handles the receiver parameter/result structure. Projection is measured separately from parser admission; a matching prefix or a candidate `Complete` status alone is not AST parity.

The principal adversarial risk was disagreement among cursor consumption, source-layout ownership, whole-tree receiver constraints, and `_method` projection. Forged-tree tests exercise receiver signatures missing a result and signatures carrying a typed default, while parser guards verify tree-free exclusions and the receiver-generic boundary as it existed at this capture. The scoped adversary verdict is **ROBUST** for the recorded admission and projection boundaries. It does not certify Pin/AST projection for the later receiver-Generic syntax slice; that slice explicitly leaves parity outside scope.

## Verification evidence

Two bounded pin-only full-AST captures accepted 16 exact source rows and recorded 132 nodes: the 13-row capture at `.cache/oracle/verification/method-header-design/preparation/runs/method-header-pin-ast-20261003-01/record.json` (SHA-256 `3ae4396a6f05b5b3e36acb47c140e1592ca17a2236ec4faeb41f5fd2e20a5e4c`; 113 nodes) and the three-row secondary capture at `.cache/oracle/verification/method-header-design/preparation/secondary-boundaries/runs/method-header-secondary-pin-20261003-01/record.json` (SHA-256 `4ef8aab1f1faf256c3d12038f4a18e6d525fef259f4fc597ce63e4105d1571c2`; 19 nodes). The intended exact-parity subset is 15 rows / 122 nodes; the remaining row is the pin-valid receiver-generic guard. These pin-only captures bound a 50-source, 516,152-byte candidate snapshot; they establish pin syntax and AST facts for their exact inputs, not current candidate behavior.

The current candidate checks ran against a stable 50-source working-tree snapshot based at HEAD `326b9c8a418d576faf8120ffd803371cb6b964ff`, with 120-second and 1 MiB bounds:

| Gate | Result |
| --- | --- |
| Focused parser and preservation specs, including native source-span fail-closed guards, `method-header-focused-20261003-04` | 205 examples, 0 failures, 0 errors, 0 pending; record SHA-256 `1796a04fe6a74e5e4c364afce8d0de1298969d27e986f1280b9957296b87522c`. |
| Pinned formatter, `method-header-format-20261003-03` | Exit 0, no output; record SHA-256 `bd0af3b64b1870411390288312d9f24a8d080557f7a2d39669ddb0b0afd21ce7`. |
| Source-span and AST comparison, `method-header-source-span-20261003-01` | PASS for 15 current wires / 122 pin nodes, one tree-free receiver-generic guard, plus bounded schema-default, legacy-43, and generic-version controls; selectors are `generic-types-v2` and `call-block-full-ast-v1`; record SHA-256 `5cb6240faa108c22c9667a7725d8af23034bd675ff2511ff7ea47818553c37ac`. Twenty-nine generic wires in this comparison were reused from prior authenticated captures, not regenerated for this slice. Native fail-closed behavior was exercised separately by the focused specs. |
| Full Adamas v2 spec suite run by pinned Crystal, `method-header-full-spec-20261003-02` | 449 examples, 0 failures, 0 errors, 0 pending; record SHA-256 `69f297b955b71155b94220878e20be3b0faa83b99fcac67abb52805e4ea99e63`. |
| Fresh 50-source closure status | 50 pin-accepted sources; candidate 1 `Complete` and 49 `Unsupported`; all 50 full-projection and parity states remain open. Result SHA-256 `16a1682b2eb908182d3a5f8a21a13229e77f841a1c2c1e8aa47e3309ce785c86`. |

The focused and full-suite runs each recorded a 184-byte nonfatal pinned-linker warning on stderr; both exited successfully. The closure result is a status census: candidate status and phase are unchanged; 15 source rows have first-diagnostic changes, and 3 source files have changed source identities. It does not show whole-source parity or compiler completion. The pin captures, comparison, current bounded-run records, and closure manifests live under ignored `.cache/oracle`; a fresh clone will not contain them. Their hashes identify the reviewed local evidence. If those records are absent or their bound inputs change, refresh under the reviewed bounded route before relying on the claim.

## Historical falsifier lineage

The initial public RED used the final-type-before-close source `class Box\n  def f(x : Int32\n)\n    x\n  end\nend\n`. Before the parser change it was rejected at `[27,28)` without a tree. Its record, `.cache/oracle/verification/untyped-method-parameter-implementation/runs/method-header-red-20261003-01/record.json` (SHA-256 `75b7bf77ab09e3ee3c623e54f5328492bd358647c18d78b1239cfa92264319ba`), reports 5 examples, 2 intended failures, and 0 errors. It is a pre-change result, not current behavior.

Other failed records are historical: focused run `-01` had a stale generic line-feed expectation; formatter run `-01` found formatting changes; full-suite run `-01` had a stale receiver-owner expectation; closure `manifest-01` phase stopped at a scratch-directory setup error, before a closure run phase or compiler execution, and produced no closure result. The later gates above use corrected expectations and fresh labels; they do not reinterpret those records as current failures or claim that every row in the original grouped RED ran independently.

## Remaining boundary

This slice does not establish complete Crystal grammar or stdlib compatibility, semantic type inference or default evaluation, whole-file AST parity, successful compiler compilation, or S0–S3 self-bootstrap. The full pinned Crystal/stdlib bootstrap remains the project objective.
