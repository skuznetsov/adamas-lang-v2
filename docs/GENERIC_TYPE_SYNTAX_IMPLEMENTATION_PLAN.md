# Generic type syntax: implementation plan

**Status: VERIFIED for the bounded implementation in**
[`GENERIC_TYPE_SYNTAX_SDD.md`](GENERIC_TYPE_SYNTAX_SDD.md). The focused suite
passed 35 examples, the full suite passed 399 examples, the final formatter
check passed for 15 files, and the selected projection/schema and closure
records passed at the packet's recorded source state. The full Crystal/stdlib
S0→S3 compatibility task remains open; this slice does not predict
whole-source closure.

## Measured starting point

Three immutable pin-only full-AST captures establish ten source forms and 90
AST nodes:

Paths in this table are relative to
`.cache/oracle/verification/generic-type-syntax-design/`.

| Capture | SHA-256 | Rows / nodes | Evidence |
| --- | --- | ---: | --- |
| Core | `preparation/runs/generic-types-pin-core-20261003-02/record.json`; SHA `a3bdb4278a7dc574f7fa11b47c9f4f99eaea3f32abde2264d1c71ba127484b8d` | 3 / 26 | Path bases, nested Hash, Generic field/edge order and spans |
| Nullable placement | `preparation/nullable-union-v2/runs/generic-types-pin-nullable-20261003-02/record.json`; SHA `2e5d9b6ea2214cce399de7ba1f201c4289a85e82192fa15c3b14c34e4f7fecaf` | 2 / 20 | Generic outside and inside the existing Nilable/Union projection |
| Positional boundary | `preparation/positional-boundaries/runs/generic-types-pin-boundaries-20261003-01/record.json`; SHA `38058bd0cf3e208fc466c7c7bf31f5f4d18de84996d9d74cb278aef6bbd80c3c` | 5 / 44 | Qualified/global bases, ordered args, trailing comma, measured trivia |
| Spaced opener | `preparation/spaced-generic-opener/runs/generic-spaced-opener-pin-20261003-01/record.json`; SHA `d65632bb4b228f0f586a74123c149d1cfdf8144a9244b8ae637b3722f8906e9d` | 1 / status-only | `Array (Int32)` is pin-Rejected/UnexpectedToken at `(` byte `[32,33)`; opted-in candidate must be tree-free Rejected with `generic type opener must be adjacent to its path` at the same span |

The pre-implementation 27-row parser-status record is
`.cache/oracle/verification/generic-type-syntax-design/preparation/status-matrix/runs/generic-types-status-27-20261003-01/record.json`
(SHA-256 `4ba3a7b97418766302b44b9579e06500d2d9ca7344fbd9a9b579b41266f22575`).
It records pin `22 Complete / 5 Rejected`; the captured predecessor candidate
had `2 Complete / 25 Unsupported`. The two Complete rows are ordinary expression-call and generic
declaration-header controls; preserve both as Complete. Among the 25
Unsupported rows, 20 are pin-valid deferred forms and five are pin-rejected
malformed forms. Candidate has no tree for those 25 and no generic AST parity.
The five measured malformed spellings are the exact trailing bare type-splat row
`type_splat_guard` (`Tuple(Int32, *)`), missing close, leading empty argument,
doubled comma, and trailing token after application. Their target transition
is `Unsupported` to tree-free `Rejected`; do not generalize the splat result to
other splat syntax.

Three separately measured pin-Complete signature controls are recorded at
`.cache/oracle/verification/generic-type-syntax-design/preparation/header-interactions/runs/generic-types-pin-header-interactions-20261003-01/record.json`
(SHA-256 `271c1a665a5ee4b038e7a7ea8a82b52b1bcf767f0963f15f36619603fffc68ad`).
They combine a multiline generic with an untyped parameter, a default, or a
multiline result. The current untyped/default contract requires all three to
remain Unsupported with no tree. A newline consumed inside a Generic must
not bypass that whole-signature boundary.

A separate pin-Complete control, `class Box\n  def f(x : Int32\n)\n    x\n  end\nend\n`, is recorded at
`.cache/oracle/verification/generic-type-syntax-design/preparation/final-parameter-newline/runs/generic-final-parameter-newline-20261003-01/record.json`
(SHA-256 `7b14e2f6c5b68b327f50f7b4907da738ec6fe18c8ec99a6ce4f6f7d0d9c8e372`).
The captured candidate rejected at the closing parenthesis; the target is
tree-free `Unsupported` for this exact boundary. This does not admit general
multiline typed signatures.

## Implemented ownership

Keep the parser modular within existing modules; do not add a new source
module or `require` by default. Expected producer responsibility:

- `src/adamas_v2/frontend/type_parser.cr`: positional application over a
  `Path`, recursive type arguments, optional comma, and existing NilableType
  wrappers under the existing TypeSyntax scope and nesting/node limits. In an
  opted-in position, a non-adjacent opener is tree-free `Rejected` at `(` with
  message `generic type opener must be adjacent to its path`; default-denied
  positions remain `Unsupported` before this check.
- `method_parser.cr`, `expression_parser.cr`, and
  `src/adamas_v2/frontend/nominal_member_parser.cr`: pass a typed parse-position
  policy only for a direct nominal-body, receiver-free method's ordinary
  parameter restriction and result slot. Keep the default
  Path/NilableType-only. The
  direct-member route may opt in; its visibility-wrapper route must not. Do not
  opt in an `@ivar`, a receiver-qualified result, top-level function,
  superclass/type-declaration application, or cast. Preserve the
  already-Complete `class Box(T)` declaration-header control; it is not a
  GenericType application.
- `syntax_node.cr`, `syntax_node_shape_validator.cr`,
  `syntax_node_declaration_validator.cr`, `syntax_node_callable_validator.cr`,
  `syntax_node_shape_input.cr`, `syntax_tree_validator.cr`, and
  `syntax_source_layout.cr`: append `GenericType`, check its exact local
  payload/child order/source corridor, and validate recursive owner/slot
  ancestry. In particular, `NilableType(GenericType)` must not bypass the
  default-deny rule for `FunctionSignature`, `TypeDeclaration`, `NilableCast`,
  ivar/getter, visibility-wrapped method, or receiver-qualified result.
- `tools/candidate/parser_slice_projection.cr`,
  `tools/candidate/compare_parser_slice.py`, and
  `tools/candidate/source_span_pin_normalizer.py`: add the opt-in compact and
  full-AST Generic projections. The compact `nominal-declarations` profile
  takes `--nominal-type-schema legacy-v1|generic-types-v1` (default
  `legacy-v1`); forward the selected value to candidate and embedded pin
  serializers. Existing imported APIs without the argument retain old output.
  Keep the historical `legacy-v1` branch's exact 43-row
  `NOMINAL_EXPECTATIONS` enforcement unchanged. Under the explicit
  `generic-types-v1` selector, require the separate 27-row roster and its exact
  partition: 12 `oracle` rows (ten full-AST Generic captures plus the ordinary
  call and `class Box(T)` controls), ten `unsupported` valid-but-deferred rows,
  and five `rejected` malformed rows. Compare pin and candidate ASTs only for
  the 12 oracle rows; compare statuses/diagnostics for the rest. Never route
  newly Complete Generic cases through the legacy projector. The command is
  `compare_parser_slice.py --profile nominal-declarations
  --nominal-type-schema generic-types-v1 --fixture <generic-27.json>
  --candidate <candidate> --crystal <pinned-crystal>`; the old nominal
  command omits the selector and retains its 43-row corpus/default.
  For SourceSpan, keep `--source-span-def-schema` separate and add
  `--source-span-ast-schema legacy-v1|shared-types-v1|generic-types-v1`
  (default `legacy-v1`). Select
  `--source-span-def-schema shared-types-v1
  --source-span-ast-schema generic-types-v1` for new fixtures. The new AST
  schema extends shared-types AST fields; the Def schema remains independent.
  Reject unknown selectors, profile/schema mismatches, and generic AST paired
  with any Def schema other than `shared-types-v1`. Preserve old defaults,
  imported no-keyword APIs, and fixture output byte-for-byte; never infer a
  schema from a fixture path or payload.
- Add `spec/frontend/generic_type_syntax_spec.cr` and immutable full pin AST
  fixtures generated from the ten authenticated captures. Extend existing
  parser, SourceSpan, and tree-validator specs for deferred slots and forged
  trees; extend `spec/native/source_span_guard_spec.cr` only for the reachable
  nominal-method consumer boundary.

The measured graph remains 50 members / 512,921 source bytes / 54 local edges
/ 7 external edges / 5 names. The closure harness passed 32 checks and all
configured caps remain unchanged. Full-file AST projection and parity remain
open; see the [current closure baseline](SOURCE_CLOSURE_BASELINE.md) and
[evidence packet](../.landmark/evidence/generic-type-syntax.json).

## Gates and observed results

The gates below are the acceptance contract; the bounded implementation is
complete at the recorded scope. The measured outcomes are indexed by exact
record path, argv, source state, and digest in the [evidence packet](../.landmark/evidence/generic-type-syntax.json).

| Gate | Observed outcome |
| --- | --- |
| Public behavioral RED | 3 examples, 3 behavior failures, 0 errors before implementation; setup/compile failures are excluded. |
| Focused specs | 35 examples, 0 failures or errors. |
| Full suite | 399 examples, 0 failures or errors. |
| Formatting | Pinned formatter check passed on 15 files. |
| Projection and schema routes | 15 children passed; ten full-AST fixtures cover 90 pin nodes; the 27-row route has 12 oracle / 10 unsupported / 5 rejected rows and 27 pin-status checks. Default versus explicit legacy output is byte-equal with 25 AST comparisons. |
| Compatibility route | `generic-types-compatibility-20261003-02` passed old no-Def defaults, shared-Def schema guards, constructor guards, and the intended CLI selector rejection. |
| Closure boundary | Harness passed 32 checks; current capture is 50 members with candidate 1 Complete / 49 Unsupported. Recovery validation checked preserved output without rerunning the compiler; all 50 full-file projections and parity remain open. |

1. **Compileable public RED.** Add at least one test using captured
   `parameter_array_string` source bytes. Before `GenericType` exists, assert
   only public `Complete` versus current tree-free `Unsupported`; do not
   reference the absent enum. The expected RED is the behavior assertion, not
   a compiler/setup failure. After the kind is implemented, add structural
   order/span assertions and one independent example for result/nested args.

2. **Producer and source validation.** Admit the ten captured AST forms only
   in the exact method slots above. Require nonempty positional arguments;
   preserve trailing comma without inventing a child. Validate Generic base
   Path, ordered argument refs, no metadata, opening/closing delimiters, exact
   spans, and only the captured trivia layouts. `GenericType` has children
   `[Path, arg1, ...]`; NilableType remains the existing one-child node and
   may wrap Generic or occur recursively as an argument. Parse argument lists
   under existing `ParseSession.with_nesting` bounds before appending children;
   keep node/depth/byte caps unchanged. A valid unadmitted slot stays
   Unsupported/tree-free. The predecessor measured the five exact malformed
   rows as tree-free `Unsupported`; the implemented generic-types-v1 route
   reports `Rejected`.

3. **Caller and newline adversaries.** Keep ordinary expression calls and the
   existing `class Box(T)` declaration-header control Complete and unchanged.
   `@ivar`, getter, cast target, Generic superclass/type-declaration
   application, receiver-qualified result, visibility-
   wrapped method, nested `Self`, grouped/named/numeric/union forms, and empty
   generic arguments remain Unsupported until separately captured and
   admitted. Keep the three measured multiline untyped/default/result
   controls tree-free Unsupported. A Generic parser that consumes an LF or
   CRLF must not evade the existing full-signature same-line rule. Also keep
   the exact measured plain typed final-parameter newline control tree-free
   Unsupported; this targeted correction does not broaden multiline typed
   signature admission.

4. **AST parity and schemas.** Project all ten immutable full pin ASTs,
   comparing every field, source location, child order, and node count; do not
   accept compact summaries as a substitute. The generic compact profile must
   also compare its two existing controls and enforce the separate exact
   27-row partition above, while the legacy 43-row partition remains unchanged.
   The full projection must emit
   the captured Generic `suffix: "None"` (the field is present) and
   `named_args_present: false`, plus the pin's synthetic global Nil for the
   two measured nullable placements. Exercise the exact compact and SourceSpan
   selector pairs above. Test old defaults, imported no-keyword APIs,
   unknown/mismatched selector rejection, and unchanged old fixtures. A
   Complete parse whose projector fails is a failure, not an excluded row.

5. **Forged trees and native boundary.** Mutate Generic base/argument order,
   count, metadata, delimiter spans, clipped/extended extents, and hidden
   separators. Attempt Generic under both direct disallowed roots and nested
   `NilableType(GenericType)` in those roots, so recursive wrappers cannot
   bypass owner/slot policy. For native verification, take the actual Generic
   ref from a parser-created admitted nominal method and call
   `ScalarLowerer.lower_roots(tree, [generic.ref], generic.span)`; require
   `UnsupportedSyntax`. Separately test nominal method ownership and the full
   compiler path for no executable, staging, or output artifact. The complete
   owner validator rejects a forged scalar `FunctionSignature` before
   publication; do not claim a downstream lowering result for that
   unpublishable tree. The parser-created Generic ref still reaches
   `lower_roots` and returns `UnsupportedSyntax`.

6. **Bounded completion checks.** Focused specs, exact pin comparators, the
   current 27-row schema route, legacy preservation, native guards, formatting,
   the full Crystal spec suite, and the source-closure harness/run were captured
   with actual argv and stable transitive inputs. The final records and their
   digests are indexed in the [evidence packet](../.landmark/evidence/generic-type-syntax.json).
   Earlier failed attempts remain recorded there as historical evidence; they
   are not counted as passing gates. The current source-closure capture keeps
   all configured caps unchanged and leaves full-closure AST parity open.

## Rollback, risk, and stop rule

The main risk is context leakage: a shared TypeParser flag or a local
NilableType relaxation can admit Generic in a caller/owner slot the pin matrix
has not established. The strongest falsifier is a forged
`NilableType(GenericType)` nested under each denied owner, paired with public
tree-free status controls. Roll back only this GenericType increment, its
fixtures and adapter selector changes; retain the already-verified Path and
NilableType behavior and unrelated work.

Evidence expires on a pin/compiler change, source/fixture/tool drift, altered
schema defaults, source-closure membership change, or budget change. Preserve
the raw captures and refresh only the affected bounded gate. The completed
ten-fixture AST set and current parser matrix establish this syntax slice
only—not whole Crystal/stdlib compatibility, semantic typing, generic
specialization, runtime execution, or bootstrap completion.
