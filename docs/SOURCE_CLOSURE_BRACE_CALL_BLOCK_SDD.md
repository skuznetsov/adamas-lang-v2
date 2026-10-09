# Assignment-root brace call block syntax

**Status:** VERIFIED for the bounded parser syntax, ownership guards, source
spans, and explicit native refusal described below. The implementation and
final gates are precommit worktree evidence based on clean HEAD
`93c278b30eaa9bb9dac169e8be3ab885abd68861`; the baseline RED remains a
separate pre-change receipt.

## Historical pre-feature source and parser baseline

The clean pre-change baseline is HEAD
`93c278b30eaa9bb9dac169e8be3ab885abd68861` (generic-method feature). The
historical manifest12 is
`/private/tmp/adamas-v2-post-generic-source-closure-manifest12-20261009-01/static-local-manifest-12.json`
(70,170 bytes, SHA-256
`4273463212aff16ea5a7f730f49d9bdb3749462879d27276bb05e9bb547b0bc8`): 107
local source members, 124 local edges, 18 external edges across five names,
1,119,260 source bytes, and zero unresolved inputs. The two target rows are
identified by path and exact SourceKey; no old ordinal is used as a current
identity. This capture predates the brace-call feature and is not a current
source census.

The pre-feature bounded candidate capture is
`.../candidate-plan-12/full-run/record.json` (3,926 bytes, SHA-256
`2dc282fe52f061b69a9295c8542400f7c074d2cf327519f89156daa18eb6be71`) and its
`artifacts/run-index.json` (41,709 bytes, SHA-256
`552b7948bda12b7a06cdf8f0065f6fa895bccdd1eb1f93975fce9e1d38c98a4e`). It
published all 107 members: parse status 16 `Complete`, 90 `Unsupported`, and 1
`Rejected`; projection status 16 `Complete`, 91 `NotAttempted`. The sealed
record binds HEAD 93c, 1,781 inputs, snapshot
`6ab66b3adb74930e97ce10487964995773db149a382dd28969940f5d357ac4cb`, and
stable pre/post inputs. These are capture observations, not a Pin comparison
or a whole-file completion forecast.

| Pre-feature path / manifest12 order | Source identity | Candidate first issue |
| --- | --- | --- |
| `src/adamas_v2/frontend/empty_typed_hash_parser.cr` / 58 | 3,485 bytes; `f478693e5d1c64de3ce9239bc1dfdb64c4c4492c593e9ca282d2abf78639d45a` | `Unsupported / NotAttempted`, `{` `[816,817)`, line 21 |
| `src/adamas_v2/frontend/empty_typed_array_parser.cr` / 59 | 3,268 bytes; `747efd3df762f5f730ea92b84b9f25e59ed4b6b1f45cfb7e179804ca773a1f7d` | `Unsupported / NotAttempted`, `{` `[946,947)`, line 23 |

The authored forms are `closing = current_marker("}") { |token|
token.kind.right_brace? }` and `closing = current_marker("]") { |token|
token.kind.right_bracket? }`. Each `current_marker` call has one parenthesized, ordered
argument and the assignment is a direct statement inside an already admitted
receiver `do/end` body. The reported diagnostic text is the generic
`same-line call block body syntax is outside the SourceSpan slice` from
`src/adamas_v2/frontend/statement_body_parser.cr:44`; that message describes
the parser guard, not the authored grammar form. The typed-local first issue
in `src/adamas_v2/frontend/case_parser.cr` remains separate and out of scope.

Manifest11 orders 56/57 and Pin ordinals 57/58 were the historical labels for
these same two byte-identical source files. They are not current manifest12
ordinals. Historical Pin AST observations may support the intended shape, but
this feature does not claim a newly captured manifest12 Pin row or any parity.

The selected public-Parser baseline RED was actually run once from the sealed
`baseline-red-02` package at the same clean HEAD. Its 652,962-byte plan SHA is
`0cc17ec0767cf7675905ee3caa82255580d1096f8300537e90235296afe2839c`; the
2,407-input snapshot is
`3b81d01d73eb3695505995a01157cc083573392cbab10d3aea8c141fb0a14181`. The
prechild is 1,795 bytes (`61f6e94566739b789e6abb9ff764565ff299bb6c716a8af351b2f58ac89fb94f`),
the record is 922 bytes (`d913aac39c08de2424fc5525e697b3a7039a3c2f9b205fd8810dea7bb7c1c379`),
stdout is 1,522 bytes (`c85d241ef8a7c688a9a7708dfd23f2f805f48b82a55a2a4a30a1fd9707f5b2ae`),
and stderr is 184 bytes (`7b0ef3189fcd86dcdd4fc70b3b9e8ef2a1c7117a541c53b17a3ad47d260d2743`).
The exact output was `4 examples, 2 failures, 0 errors, 0 pending`: both whole-file
identity/frontier controls passed; the named minimal positive admission examples
`would admit the minimal right-brace form after the proposed syntax change` and
`would admit the minimal right-bracket form after the proposed syntax change`
failed as expected. Child exit was 1, elapsed 4.505 seconds, with no timeout or
output-cap event and stable HEAD/inputs. This is a valid narrow baseline RED,
not evidence that either complete source file should parse as `Complete`.

## Admitted contract

Admit only this form inside a current method-owned `CallBlockBody` with a
source-authenticated `MethodBody` ancestor:

```crystal
@receiver.work() do
  closing = current_marker("}") { |token| token.kind.right_brace? }
end
```

The call owner is `CallForm::ParenthesizedDirect`. Keep its source-authenticated
parentheses and one ordered argument. A private one-shot permission is minted
for a simple local assignment that is a direct statement in the existing
receiver or already-admitted childless-implicit `do/end` body. Bind it to the
statement start, assignment RHS start, and enclosing Block. Only the root RHS
ParenthesizedDirect call may consume it, once, when `{` follows its closing `)`
through horizontal same-line trivia. The immutable tree validator independently
reconstructs the parent/slot chain after unique parents are established.

The brace Block has exactly one simple identifier parameter and exactly one
same-line `Call` body expression, ending at its source-owned `}`. Parse a
Var/literal/other non-Call body as tree-free `Unsupported` before appending a
Block; the public Parser rescues `ParserAbort`, while a shape-only
`ArgumentError` may escape. That escape is a static risk, not a reproduced
failure. Empty, multiline, malformed, or multiple-body forms remain
`Unsupported`. Preserve the existing `[Call, Block]` `CallWithBlock` child
order and keep delimiter/span validation separate from call-owner validation.

The grant does not flow into nested expressions or into the new brace body. Do
not add `ImplicitArguments`, ParenthesizedDirect `do`, generalized nested
argument/group/condition/default/case/top-level ownership, or local typed-value
generics. The typed local in `case_parser.cr` remains deferred. No native Block
lowering, S1, runtime, typechecking, normalization, AST-parity, or full-file
completion claim follows from this syntax slice.

## Independent owner proof and strongest counterexamples

A dedicated `ParenthesizedBraceCallBlockOwnerValidator` should prove the chain
`inner CallWithBlock -> Assign.value (child slot 1) -> direct statement in
existing do/end Block -> outer CallWithBlock.Block (child slot 1)`. After the
method-body chain, require a source-authenticated nominal MethodDef owner:
`MethodBody -> MethodDef -> NominalBody -> ClassDef/ModuleDef`, with a valid
visibility wrapper where present. Reuse the existing receiver-free
nominal-owner validator, the already minted visibility receiver-method owner
fact, and the direct-self nominal-owner fact. This admits existing direct and
visibility-wrapped receiver-free methods and direct-self methods without
repeating signature or type policy. Public-parser controls exercise six
source-authenticated MethodBody routes with the same outer receiver `do` and
brace assignment: receiver-free and direct-self methods, each unwrapped and
under existing private/protected wrappers. These are validator-safety and
syntax-admission controls, not a signature or type-policy expansion. Keep the
unique-parent/source-span proof
and simple local Var target. The focused validator remains separate from the
larger `SyntaxTreeValidator` ownership branch.

Four tree-only falsifiers use source-authentic bytes. The valid-owner controls
wrap MethodDef in ClassDef/NominalBody. They reject (1) an inner
ParenthesizedDirect brace CallWithBlock used as an argument to `consume`, (2) an
Assign containing that wrapper but nested under `consume` instead of a direct
outer Block statement, (3) a direct assignment under a top-level receiver
`do` owner with no MethodBody, and (4) a direct assignment beneath a forged
root MethodDef/MethodBody with no ClassDef/ModuleDef owner. Each must fail at
its intended owner boundary. The public top-level parser test requires
`Unsupported` with no tree; it does not assume the earlier outer-`do` guard
reports `{`. Parser tests also require grouped RHS, nested RHS argument,
condition, and method default denials at the authored `{`; they guard zero/two
call arguments, missing/two/typed parameters, multiline header/body,
empty/non-Call/multiple bodies, missing or wrong close, extra close,
newline/comment separators, recursive brace body, and ParenthesizedDirect `do`.

## Implementation roster and completed DoD

The implementation changes fourteen production source paths, adds the
dedicated `AssignmentBraceCallBlockParser` and
`ParenthesizedBraceCallBlockOwnerValidator`, and updates candidate-schema
source hashes/citations only. The wire, node-kind, field, and semantic domains
are unchanged. The feature adds two reachable source modules; manifest12 and
the checkpoint10 matrix remain historical. The focused spec is
`spec/frontend/call_block_body_brace_owner_spec.cr`; the final focused profile
also includes the cursor, receiver-call, and existing block-parameter/grant
regression specs. The SDD and implementation plan preceded production edits.

The final pinned gates passed on the stable source bytes based at HEAD 93c:

- Format14 checked 18 exact `.cr` paths and exited 0.
- Focused owner11 passed 190 examples; native owner12 passed 65 examples and
  independently refused lowering the inner brace `CallWithBlock` and `Block`
  as `UnsupportedSyntax` with no lowered tree.
- Full02 passed 1,304 examples across 84 specs. It includes the regression
  that caught and corrected a do/end diagnostic-message change.

Root authenticated all four final gate receipts and raw streams, the common
input bindings, the final source/schema hashes, and the schema-domain
preservation. The adversarial verdict is **ROBUST only for this bounded
syntax/ownership/refusal/regression scope**. The exact receipt lineage and the
failed full01 diagnostic are indexed in
`.landmark/evidence/brace-call-block-syntax.json`.

One observed integration regression was preserved: full01 failed one existing
`block_parameter_spec` expectation because a generic brace-Block validator
message replaced the established do/end message. The validator now selects
the brace-specific diagnostic only for brace Blocks and retains the prior
do/end message; the fresh full02 gate passes. The focused refusal spans remain
source-authenticated and intentionally do not force a uniform one-byte
diagnostic: the condition denial is one byte at `{`; method-default refusal
starts at `{` and extends through the invalid suffix; grouped/nested RHS
refusals start at `{` with opaque suffix extent allowed; newline/comment
separator issues start within the authored brace/header region. This preserves
the inherited scanner's hash-expression path rather than widening lexer
diagnostics globally.

The source/formatter, focused, native fail-closed, and full public-spec gates,
schema source-binding refresh, docs, and compact syntax packet form one feature
commit. A separate later checkpoint must use a fresh committed-source
manifest and matching candidate/Pin captures before reporting current-census
status. That later capture is not needed to prove this syntax slice. No
expected Complete count is stated. Native lowering continues to refuse both
`Block` and `CallWithBlock` roots.
