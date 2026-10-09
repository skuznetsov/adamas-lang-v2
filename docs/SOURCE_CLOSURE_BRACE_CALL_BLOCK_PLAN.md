# Same-line brace call-block implementation plan

**Status:** Implemented and VERIFIED within the scoped syntax, ownership,
source-span, native-refusal, and regression gates below. The pre-change
baseline was clean at HEAD `93c278b30eaa9bb9dac169e8be3ab885abd68861`; the
feature remains an uncommitted worktree based on that revision. Exact receipts
are indexed in the feature evidence packet.

## Historical pre-feature measured frontier

Pre-feature manifest12 measured 107 local source members (1,119,260 bytes), 124 local
edges, and 18 external edges over five names. Its SHA-256 is
`4273463212aff16ea5a7f730f49d9bdb3749462879d27276bb05e9bb547b0bc8`. The
pre-feature bounded candidate capture at `candidate-plan-12/full-run/` published
all 107 rows. Parse outcomes are 16 `Complete`, 90 `Unsupported`, 1
`Rejected`; projection outcomes are 16 `Complete`, 91 `NotAttempted`. It binds
HEAD 93c and the stable 1,781-input snapshot
`6ab66b3adb74930e97ce10487964995773db149a382dd28969940f5d357ac4cb`. This is
candidate syntax/projection capture only; no matching manifest12 Pin capture
or AST comparison is claimed.

| Historical manifest12 order / path | Source identity | Pre-feature candidate issue and authored form |
| --- | --- | --- |
| 58 / `src/adamas_v2/frontend/empty_typed_hash_parser.cr` | 3,485 B; `f478693e5d1c64de3ce9239bc1dfdb64c4c4492c593e9ca282d2abf78639d45a` | `Unsupported / NotAttempted` at `{` `[816,817)`, `closing = current_marker("}") { |token| token.kind.right_brace? }` |
| 59 / `src/adamas_v2/frontend/empty_typed_array_parser.cr` | 3,268 B; `747efd3df762f5f730ea92b84b9f25e59ed4b6b1f45cfb7e179804ca773a1f7d` | `Unsupported / NotAttempted` at `{` `[946,947)`, `closing = current_marker("]") { |token| token.kind.right_bracket? }` |

The diagnostic is `same-line call block body syntax is outside the SourceSpan
slice`, the generic `StatementBodyParser` guard at
`src/adamas_v2/frontend/statement_body_parser.cr:44`; it is not the actual
source form. Manifest11 orders 56/57 and Pin ordinals 57/58 are historical
labels for the same byte-identical files, not current manifest12 indices. The
separate typed-local frontier remains in `case_parser.cr` at `:`
`[1227,1228)` and is deferred.

Baseline RED02, run at the clean 93c baseline, preserves exact whole-file
Unsupported controls and two minimal admission examples in a class/method with
an existing `@receiver.work() do` body. Its actual output is `4 examples, 2
failures, 0 errors, 0 pending`. Plan SHA
`0cc17ec0767cf7675905ee3caa82255580d1096f8300537e90235296afe2839c`, input
snapshot `3b81d01d73eb3695505995a01157cc083573392cbab10d3aea8c141fb0a14181`,
record SHA `d913aac39c08de2424fc5525e697b3a7039a3c2f9b205fd8810dea7bb7c1c379`,
stdout SHA `c85d241ef8a7c688a9a7708dfd23f2f805f48b82a55a2a4a30a1fd9707f5b2ae`,
stderr SHA `7b0ef3189fcd86dcdd4fc70b3b9e8ef2a1c7117a541c53b17a3ad47d260d2743`.
The two admission examples are minimal snippets, not the complete source files.
The compact evidence packet indexes the executed baseline and final gate
receipts, raw streams, source bindings, and guard signals.

## Admitted surface

The implemented grammar route is only a `ParenthesizedDirect` call with one
source-authenticated ordered argument, followed immediately through
horizontal same-line trivia by a brace block, where the call is the entire RHS
of a simple local assignment that is a direct statement of an already
admitted `do/end` CallBlockBody:

```crystal
@receiver.work() do
  closing = current_marker("}") { |token| token.kind.right_brace? }
end
```

Mint one private, one-shot permission at that assignment statement. Bind its
statement start, RHS start, and existing outer Block. The RHS root call alone
may consume it. Require one simple identifier parameter and one same-line Call
body expression with a source-owned `}`. A Var, literal, empty, multiline,
multiple, or other non-Call body returns tree-free `Unsupported` before Block
publication. The static `ArgumentError` escape risk is a prediction from the
public Parser/shape-validator boundary; it has not been reproduced. Keep the
block's `[Call, Block]` child order, and validate delimiter/body shape
separately from call ownership.

Keep the immutable owner proof in dedicated
`ParenthesizedBraceCallBlockOwnerValidator`. It must reconstruct
`inner CallWithBlock -> Assign.value -> direct statement of existing outer
Block -> outer CallWithBlock.Block`, then require a source-authenticated
`MethodBody -> nominal MethodDef` ancestor, using validated unique parents and
source spans. Reuse the current receiver-free owner validator (including
visibility wrappers), the receiver visibility-owner facts, and the direct-self
nominal owner fact rather than duplicating signature policy. The validator
rejects an otherwise source-correct inner wrapper used as
a `consume(...)` argument, a second source-correct tree where the Assign is
nested under `consume` rather than directly under the outer Block, and a
source-correct direct-Assign tree under a top-level receiver `do` owner without
a MethodBody, and a fourth forgery with a root MethodDef/MethodBody but no
ClassDef/ModuleDef nominal owner. Valid-owner controls wrap MethodDef under a
source-authentic ClassDef/NominalBody. The public top-level parser test requires
`Unsupported` with no tree, without assuming that an earlier outer-`do` guard
reports the inner brace. The parser grant alone cannot establish tree validity.

Preserve existing receiver and childless-implicit `do/end` behavior.
ParenthesizedDirect `do`, zero/two call arguments, malformed/multiple/typed
parameters, newline/comment separators, grouped or nested argument, condition,
method default, case subject, top-level use, any tree without a source-authenticated nominal MethodDef owner, nested brace grants, and any unrelated owner route stay
rejected. No `ImplicitArguments` grammar,
normalization, Pin parity, native Block lowering, S1/runtime, or whole-file
completion is included.

## Patch and integration boundaries

The final implementation changes fourteen production source paths, including
a dedicated
`AssignmentBraceCallBlockParser` collaborator so `ExpressionParser` retains a
small delegation rather than another brace-policy/body-parsing branch. The
dedicated `ParenthesizedBraceCallBlockOwnerValidator` independently requires
the owner chain and a source-authenticated MethodBody → nominal MethodDef
route; direct and visibility-wrapped receiver-free methods and direct-self
methods reuse existing owner proofs. The source-correct top-level receiver `do`
tree and ownerless root MethodDef are explicit forged-tree falsifiers.
The evidence packet records the final source bindings and receipt identities;
the design proposal itself is not compiler or test evidence.

The expanded focused parser/owner spec and exact source/schema/native/docs
roster were reviewed before production integration. RED02 is a valid baseline
for two minimal admission examples and two whole-file frontier controls; it
does not establish behavior of the expanded guard set. Final format14,
focused owner11, native owner12, and full02 receipts passed and are indexed in
`.landmark/evidence/brace-call-block-syntax.json`. Full01's one failed legacy
do/end diagnostic assertion is preserved there as a regression falsifier;
the conditional diagnostic fix passed full02. The candidate schema update
changes only source hashes/citations; wire and domain fields remain unchanged.

No parser or corpus status is inferred from these gates. The two newly
reachable parser modules require a future fresh committed-source manifest and
matching candidate/Pin captures before any current-census claim. No expected
Complete count is stated.
