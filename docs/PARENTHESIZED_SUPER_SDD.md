# Parenthesized `super(...)` Direct Statement

**Status: VERIFIED within the bounded parser, source/owner, and native-guard
scope.** This does not implement superclass lookup, method dispatch, or
`super` execution. Formatting and the focused gate passed; the full explicit
spec run passed 2,274 examples with 0 failures, errors, or pending examples.
Root authenticated the raw streams, lifecycle, and all 382 declared input
rows. These declarations are not a complete process-read closure.

## Bedrock and selected gap

The pinned Crystal 1.21.1 source is commit
`73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef` (tree
`730a7bb495489de56f9d9681e2f6fbcf86d64794`). Its parser constructs a `Call` for
`super`, and its normalizer copies current-method arguments only for bare
forwarding `super`; explicit `super()` is a distinct zero-argument call. See
`source/src/compiler/crystal/syntax/parser.cr` (`parse_var_or_call`) and
`source/src/compiler/crystal/semantic/normalizer.cr:64-95`. The cached parser
source SHA-256 is
`547b3bf3e290716bd69938572bf02ad1534b4e2bd28701570fd0e547f5bde0b8`.

Before this slice, Adamas v2 had no expression-keyword route for `super`. The
gap is not a new syntax-node or wire form: the existing `Call` with
`CallForm::ParenthesizedDirect` can represent both explicit `super()` and
positional `super(expr, ...)` without conflating bare forwarding.
The concrete current witnesses are the four sole-statement constructor calls
in `src/adamas_v2/frontend/lex_item.cr:28,36,44,52`.

## Implemented bounded contract

Admit an explicit parenthesized `super` call only as the **sole complete
`MethodBody` expression** of an unwrapped, receiver-free method directly owned
by a `ClassDef` or `ModuleDef`:

```crystal
class Child
  def value
    super()
  end
end
```

The call may have zero or more positional arguments accepted by the existing
bounded expression parser. Preserve their source order and exact spans. Keep
the existing `Call` shape: name `super`, no receiver, and
`CallForm::ParenthesizedDirect`. The specialized owner route applies only to
that selected receiverless form. In syntax already admitted by the typed
receiver-method grammar, receiver selectors such as `x.super(...)` remain on
the generic receiver path; this slice neither broadens receiver syntax nor
claims native `super` execution. `MethodBody` must have exactly that one child
for the new receiverless form;
an `Expressions` wrapper, even one containing `super` as a statement, is
outside this first slice. No new node, enum value, schema, or projection
permission is introduced.

The `MethodParser` singleton-body check must use the same receiverless,
`ParenthesizedDirect` predicate as the selected owner route. An admitted
receiver-qualified `Call` named `super` must not trigger that restriction.

The parser must require the `super` token to be followed by `(` with only
horizontal spacing between them. A line break or comment in that boundary is
outside this slice. Do not admit `super` alongside another method-body
statement, or inside an assignment, condition, argument, return expression,
control body, callback, or another call.

This singleton restriction is deliberate: the current method parser turns
multiple parsed statements into an `Expressions` node, which does not by
itself prove that a particular child is a source-level statement rather than
text flattened out of a comment or nested expression. Supporting `super`
among siblings requires a separately authenticated statement-list context;
this slice returns tree-free `Unsupported` for that form.

Keep these receiverless forms refused: bare forwarding `super`, command-form
`super x`, named/splat/block arguments, Proc/top-level/function/visibility-
wrapped methods, and unsupported nested argument syntax. The source fact is
constructed when the validated tree contains any `Call` named `super`; it
exempts the three explicit receiver forms from the new owner proof, and
applies that proof to remaining receiverless candidates.
Only the exact `ParenthesizedDirect` receiverless shape is admitted; other
receiverless metadata fails closed. This does not imply that every receiver
form parses or that receiver dispatch executes. Refusal must remain tree-free.
The parser translates only `ParenthesizedSuperOwnershipError` from selected
receiverless-call validation into `Unsupported` at its carried call span;
direct `SyntaxTree` validation continues to raise that specific `ArgumentError`
subtype. Reuse the existing `NamedCallArgumentsSourceIndex`; ordinary trees do
not build a second source index or scan a separate super-keyword inventory.

## Source and owner authentication

Parser slot admission is necessary but not sufficient. After ordinary arena,
shape, and parent checks, an owner fact must prove the exact chain:

```text
Call(super) -> MethodBody (the sole child)
MethodBody -> MethodDef -> NominalBody -> ClassDef | ModuleDef
```

The method must be receiver-free and have no visibility wrapper. Reuse
`ReceiverFreeNominalMethodOwnerValidator.valid?(method_index, parent_index,
false)` for the direct receiver-free nominal owner edge. The new fact separately
authenticates the source method and nominal headers, the complete ordered
nominal-member corridor, the singleton body edge, and the `super` call shape;
it does not rely on the case validator's immediate member-prefix check.

Authenticate the whole source corridor for this singleton body:

```text
MethodSignature.end -> Call.start
Call.end -> MethodDef.end_span.start
```

Each gap must be consumed exactly by
`skip_complete_control_separators`. The candidate must also pass the existing
direct-call source shape: exact `super` name and span, exact whole-call span,
parenthesized-direct form, no receiver, and matching parenthesis/argument
geometry. Require horizontal-only bytes between the name and opening `(`.
These two gaps are necessary but not sufficient to authenticate source
ownership. In particular, a forged `MethodDef` and `Call` can be placed over
`# 1; def f(); super(); end` in a comment beneath a nominal owner: the method
body's local gaps do not prove that its apparent `def` and `super` tokens are
code.

Use the existing `NamedCallArgumentsSourceIndex` on the same source revision;
do not add `super` to its keyword set or create a second scanner. Require a
complete index, require the candidate MethodDef's `span.start_byte` and
`end_span` to match actual `def` and `end` entries from
`keyword_spans("def")` and `keyword_spans("end")`, and require
`call_at(call.span.start_byte, call.span.end_byte)` to return a fact. Match
that fact against the candidate Call's whole span, `name_span`, direct
parenthesized form, absent receiver, opening/closing-parenthesis spans,
parentheses span, and argument count. Derive trailing-comma status from the
source and candidate argument-child geometry and compare it with the source
fact; it is not stored as Call metadata. Independently check the bytes in
`name_span` spell `super`. The existing index tokenizes
calls inside source MethodDef ranges while skipping comments and literals, so
`super(...)` is already discoverable without treating `super` as a keyword.
These checks bind the graph's apparent owner and call to actual source tokens;
the complete gap and existing child/argument geometry checks still reject
flattened nested calls and hidden source between the authenticated tokens.
Existing generic call authentication and behavior remain unchanged.

The nominal owner also needs lexical authentication. Require its actual
`class`, `struct`, or `module` keyword and closing `end` to appear in the same
index's keyword spans at the owner boundary locations. If the existing
receiver-free route admits an `abstract class`, authenticate its `abstract`
keyword as well as the following `class`; do not broaden owner kinds. In
addition, consume the nominal source corridor as complete control separators:
from the last declaration-header child to the first `NominalBody` member, from
each ordered member to the next, and from the last member to the owner's
`end` (or header directly to `end` for an empty body). This prevents source
such as `class C\n  if 1; def f(); super(); end; end\nend` from being represented
as a direct nominal MethodDef by omitting the enclosing `if` from the graph.
It also rejects a forged class/module header or terminator that is merely
text inside a comment, even when byte-level layout checks match it.

The authenticated headers must match the accepted parser corridors, not just
the generic declaration validators' lower bounds. For a non-abstract owner,
the indexed `class`, `struct`, or `module` token starts at the owner span; for
an abstract class, the indexed `abstract` starts there and the indexed `class`
follows the existing complete-trivia gap. Require the owner's first child to
be the exact name `Path`, with only horizontal whitespace between the actual
declaration keyword and that path. If present, the type-parameter list follows
the name after horizontal whitespace only. A class superclass path, when
present, must follow the final preceding header child through one
horizontal-only `<` operator gap. These child roles come from the already
validated nominal shape; the new proof binds their exact source positions and
actual keyword membership. Continue the existing complete-control-separator
corridor from the final header child through every nominal member and to the
indexed owner `end`.

For the MethodDef, require the indexed `def` at the method span start, its
exact method-name span after horizontal whitespace only, and horizontal
whitespace only from the method name to the signature start. This last check
is required because the generic callable validator only orders the name and
signature; it does not authenticate the gap. The direct-call and complete
body-gap checks above then bind the signature, sole `super` Call, and indexed
method `end`. These exact header and member corridors reject a forged method
whose apparent header hides another control construct, and a forged nominal
whose apparent name or superclass was taken from later code. Existing
declaration grammar remains unchanged; any header form that does not match
these source corridors remains refused for a selected `super` call.

These corridors intentionally match the parser's current header grammar. An
`abstract class` may use its complete-trivia gap between `abstract` and
`class`; the name path, optional type-parameter list, and optional superclass
use the horizontal-only gaps described above. A method signature may start
with `(`, a result-type `:`, or be empty at the name end. This proof does not
broaden declaration or method-header parsing: if an otherwise parseable
header uses a different corridor, a method containing selected `super`
remains tree-free `Unsupported`.

The distinction follows the actual parser boundaries: after a method name,
`MethodParser` skips horizontal space and comments before looking for `(` or
`:`, while a line terminator starts body parsing. Likewise, nominal parsing
looks for type parameters and a superclass before consuming declaration
separators; a newline there is not part of those header fields. The owner fact
therefore authenticates the horizontal-only gaps for these fields, while
retaining the parser's complete-trivia `abstract`→`class` prefix. A selected
`super` does not authorize a forged graph that places header children across a
separator the corresponding parser did not consume as header syntax.

Compute the lexical keyword span sets once per validation and cache the
complete nominal corridor proof by owner node for the duration of that tree
validation; multiple selected `super` methods in one nominal owner must not
rescan its members or the source. The cache is local to the immutable
revision/arena validation and is not reusable across snapshots.

The fact must fail closed when either complete gap, call geometry, or owner
edge differs. It must not infer direct ownership from the parser slot alone.

## Native boundary

`ScalarLowerer.lower_call` rejects a selected receiverless `super` Call in
`ParenthesizedDirect` form with `UnsupportedSyntax` before budget consumption,
argument lowering, or `ProjectCallResolver` lookup. A resolver spy must
establish that refusal occurs without any lookup. Receiver-selector Calls must
bypass this new guard and retain their existing resolver-boundary outcome in
the already admitted typed-receiver fixture; this is not evidence of receiver
`super` execution or general receiver-syntax admission. Do not construct synthetic
invalid scalar-program candidates for this slice; that caller path is outside
the selected-SyntaxTree boundary.
This is a fail-closed guard only and does not establish native `super`
semantics. It covers the selected-SyntaxTree `ScalarLowerer` route; refusal
for callers that construct a `ScalarProgram` directly is outside this slice.

## Exercised falsifiers and verification scope

The focused specs exercise the sole-body `super()` and positional forms,
including constructor-shaped input, while preserving tree-free refusals for
bare or command-form calls, sibling statements, nested/value/callback
contexts, and unsupported owners. They also cover already-admitted typed
receiver-selector controls, comment-bridge source forgeries, forged owner and
span edges, and ordinary direct-call behavior. The native guard selects a
valid frontend `super` call and verifies refusal before resolver lookup. These
are bounded parser, source/owner, and guard checks; they do not establish
receiver dispatch or general `super` semantics.

The focused files are `spec/frontend/parenthesized_super_spec.cr`,
`spec/frontend/parenthesized_super_ownership_spec.cr`, and
`spec/native/parenthesized_super_guard_spec.cr`. Verification also includes
formatting of the owned Crystal paths and the repository's explicit public
`.cr` spec roster, including the existing keyword-member receiver regression.

## Verification and current source frontier

At base HEAD `40ebddf2cf99b3ef84974b1a6e0fe89203ae32b0` with the frozen feature
source/spec worktree bytes, formatting and the focused gate passed; the
focused gate covered 102 examples with no failures,
errors, or pending examples. The full explicit spec run passed 2,274 examples
with no failures, errors, or pending examples. Root authenticated the raw
streams, lifecycle, and 382 declared input rows. See the [focused
receipt](</opt/mldata_ssd/adamas-v2/parenthesized-super-20261018-01/verification-green-06/steps/green-focused-spec/step-result.json>),
[format receipt](</opt/mldata_ssd/adamas-v2/parenthesized-super-20261018-01/verification-green-06/steps/green-format-check/step-result.json>),
[full receipt](</opt/mldata_ssd/adamas-v2/parenthesized-super-20261018-01/verification-green-06/steps/full-spec/step-result.json>)
(SHA-256 `2658acbcea243a82a2cead0a729876a280c220ed8aa0622ae6548c7a18fe467e`),
and [full raw stdout](</opt/mldata_ssd/adamas-v2/parenthesized-super-20261018-01/verification-green-06/steps/full-spec/stdout.bin>)
(SHA-256 `7bdca7d6fcb9d80cbd867e71a4ff806932aea70772964e1302973c3ce23944f8`).
Root adversary review is ROBUST within the exercised parser, source/owner,
receiver-preservation, and native-guard scope. This does not establish
`super` runtime semantics, full Crystal compatibility, complete source closure,
or S1/bootstrap.

The separate one-shot CompileSession capture at the same base HEAD with those
frozen worktree inputs was `Stable / Rejected / NotReady`: 177 observed units
(30 Complete, 147
Unsupported), with 175 local and two pinned require edges resolved. Relative
to -05, all 176 common unit statuses are unchanged and one unit was added;
none were removed. `lex_item.cr` remains Unsupported, but its first diagnostic
moved from the `super` token at `[729,734)` in -05 to the union-type `|` at
`[1846,1847)` in -06. The first pinned barrier remains `sync/mutex.cr`
`[544,551)`, `include Lockable`. ProductCompiler and native compilation were
not invoked. The 198 repository and five tool inputs were stable; this declared
roster is not a complete process-read closure. See the [CompileSession
report](</Volumes/Nata's Data/MLData/adamas-v2/source-closure-frontier-20261018-06/runs/compile-session-20261018T125838.820936Z/reports/probe-report.json>)
(SHA-256 `f084be0a65e459bb6c53ed451ef461f1d99bf469c0b7ffed017db0ad6c5eec78`),
[step receipt](</Volumes/Nata's Data/MLData/adamas-v2/source-closure-frontier-20261018-06/runs/compile-session-20261018T125838.820936Z/steps/compile-session-probe/step-result.json>)
(SHA-256 `92c7312330e8493528f7a3ebc0c4a2ede5e85053a8cabcd292db8e91330f2eba`),
and [raw stdout](</Volumes/Nata's Data/MLData/adamas-v2/source-closure-frontier-20261018-06/runs/compile-session-20261018T125838.820936Z/steps/compile-session-probe/stdout.bin>)
(SHA-256 `17c4f844be505ac462541bd0b2af2efddfe7e3fa86b0f2e711ccb91c34f80f86`).
Refresh the parser gates and this diagnostic after source, parser, toolchain,
or declared-input changes.

Observed signals were tree-free frontend refusals, source/owner rejection of
the exercised forged graphs, native `UnsupportedSyntax` before resolver use,
and no regressions in the full roster. No Pin AST parity, type/dispatch
semantics, native `super` execution, S1, or whole-Crystal compatibility claim
follows.

## Implementation boundary and rollback

The implementation is in `src/adamas_v2/frontend/parser.cr` for the
direct-statement keyword route, `src/adamas_v2/frontend/method_parser.cr` for
the tree-free single-statement check,
`src/adamas_v2/frontend/parenthesized_super_owner_fact.cr` and its require in
`src/adamas_v2.cr` for the exact graph/source proof,
`src/adamas_v2/frontend/syntax_tree_validator.cr` for consuming that fact, and
`src/adamas_v2/native/scalar_lowering.cr` for the early native refusal. The
focused specs are the three paths listed above. The existing
`NamedCallArgumentsSourceIndex` is a read-only dependency; no source-index,
Call wire/schema, or frozen producer change is in scope.

Rollback is limited to those parser seams, the source/owner fact and its
require, the early scalar-lowering guard, and their focused specs. The existing
`Call` wire and all unrelated call routes stay intact. Refresh this design and
evidence if the parser, method/call source validators, owner validator, Call
layout, lowerer, or pinned Crystal revision changes.
