# Comparison-chain normalization boundary

**Status: VERIFIED for the bounded primitive comparison-chain subset on the manifested native profile, per the [evidence packet](../.landmark/evidence/comparison-normalization.json).** This scoped admission does not claim full Crystal compatibility; the broader semantic and bootstrap contracts remain proposed.

## Scope and current boundary

The compatibility oracle is upstream Crystal 1.21.1 at commit `73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef`. This increment concerns only source comparison expressions already represented by the bounded parser and scalar backend. `===`, general method dispatch, implicit conversions, user-defined comparison methods in Adamas, and general exception ABI remain outside the candidate slice.

The admitted native slice represents eligible nested comparisons as a receiver-spine `CompareChain`; unsupported edges and valid-but-unimplemented forms still fail closed without artifacts. The implementation preserves the bounded parser's nested `Call` AST and grouping rather than rewriting source syntax. The exact admitted operand/operator matrix is below; it does not include user-defined dispatch, mixed-type edges, `InstanceVar`, or `===`.

Pinned Crystal's parser gives equality tighter precedence than relational operators (`parser.cr:581-585`). Its chain rewrite is receiver-spine-only: a comparison is rewritten when its receiver (`node.obj`) is itself a comparison Call (`semantic/normalizer.cr:100-126`). The rewrite does not recursively collect comparison Calls from the right operand. Thus `1 == 2 < 3 == 4` becomes `(1 == 2) && (2 < (3 == 4))`; the second edge is `Int32 < Bool` and fails static typing even though the first result is false. `And` is later expanded to lazy control flow (`semantic/literal_expander.cr:352-383`). A valid chain is therefore an ordered sequence of pair comparisons with short-circuit behavior, not a left-associated Bool comparison or an arbitrary scan of comparison tokens.

## Admitted bounded semantic contract

For source `a op0 b op1 c ... opN-1 z`, evaluate pairs in source order. Evaluate the left and right operands needed for a pair, then perform that comparison. If it is false, return `false` without evaluating any later operand or comparison. If it is true, continue. Preserve each operator; do not reorder, combine, or eagerly evaluate the chain. In this bounded primitive slice every admitted edge returns `Bool`, so its chain result is `Bool`. Full Crystal overloads may return non-`Bool` values and its `And` expansion preserves those values; a pinned custom `<` returning `Int32` produced `7` for a three-term chain. This admission does not generalize the candidate result type or promise overload support.

Runtime laziness does not weaken compile-time validation. Before publishing a typed chain, resolve and type-check every source operand and every comparison edge, including operands after a statically false prefix. For example, `3 < 2 < true` must fail the second ordered comparison's type check; it must not compile to the constant `false`. A valid but unsupported tail likewise prevents publication. Only runtime evaluation of that tail is conditional.

Apply the pinned middle-operand rule from the raw middle syntax node at each adjacent pair. Only an ungrouped `NumberLiteral` is reused as the same constant; `BoolLiteral` is materialize-once even though it is pure, and grouped literals/variables represented by `ExpressionsParen` are materialize-once too. A plain `Var` is read afresh for each neighboring comparison. Other forms evaluate once at their source position and reuse that value. In the bounded Adamas slice, supported compound expressions may include assignment or `if`; unknown syntax must not be assumed pure or safely repeatable. A later operand runs only if prior edges were true: do not introduce a fresh local binding there under the current scalar flow policy. An exact-type write to an already-bound local may remain supported, but its effects stay on the conditional runtime path. The first pair's two operands are unconditional; this feature must not otherwise widen local-binding or flow rules.

The variable reread is observable with overloaded comparisons. A pinned runtime probe uses a first `<` method that changes a captured local from `2` to `200`; `compare < x < 100` prints `false` then `200`. A snapshot of `x` would instead make the chain true. The probe source is `/private/tmp/adamas-comparison-draft/pin_chain_mutation.cr` (SHA-256 `6a44dfdedea1ee45d9fce88530d29dfc0674d9906906b0ae6e647a921248cdb8`). This is an upstream semantic discriminator, not a capability already expressible by Adamas' primitive-only comparator.

Check each edge independently against the bounded type rules:

| Operator | Candidate operand types |
|---|---|
| `<`, `<=`, `>`, `>=` | Int32 and Int32 |
| `==`, `!=` | same exact type: Int32/Int32 or Bool/Bool |

In this bounded candidate, each admitted edge returns Bool, so the chain result is Bool. A cross-operator chain can be admitted when every edge passes its own rule: `1 == 2 < 3` is `(1 == 2) && (2 < 3)` and yields false. A mixed operand edge such as `true == 1 < 2` remains `Unsupported` in this backend slice although upstream accepts the source. Pin-invalid type expressions remain diagnostics; for example `1 < 2 == true` parses as `1 < (2 == true)` under pinned precedence and is rejected by the pin. `===` remains outside the parser slice even though upstream also classifies it as a comparison for normalization.

## Candidate representation and phase boundary

Keep the parser's source AST unchanged: nested `Call(op, [lhs, rhs])` nodes and `ExpressionsParen` remain the source-faithful authority. The bounded lowerer normalizes only after parsing and before publishing typed scalar IR; it does not rewrite tokens or fabricate syntax nodes/spans.

The admitted representation is a `ScalarNode` whose kind is `CompareChain`, not a detached AST or an unowned side table. It uses the existing `ref`, `span`, and copied `children : Array(NodeRef)` fields: each lowered source operand appears once, in source order, as a child in the same `ScalarTree` arena. This respects the current postorder, single-parent tree invariant: no synthetic pairwise `Compare` nodes share a middle child or give it multiple parents. Immutable copied metadata holds the ordered operator vector and one middle-operand policy per middle child; policy comes from the original syntax wrapper, not only the lowered child kind. Irrelevant scalar payloads (`value`, `local_slot`, `name`, `bool_value`) remain absent; the tree's existing node-type table records Bool for this chain node and the actual type for every operand child. The chain span is the parser-owned range of the outermost comparison; each child keeps its parser-derived span. No synthetic authored node/span or foreign `NodeRef` is created.

Before appending/publishing this node, lower and validate every operand expression and check every adjacent operator/type pair, even if an earlier pair can be folded to false. If an operand is malformed, unresolved, outside the supported scalar grammar, or has an invalid edge type, return the appropriate failure and publish no `ScalarTree`. Runtime short-circuiting must not skip this compile-time pass. The immutable metadata is validated with the same arena/ref/bounds invariants as other `ScalarNode` children. The explicit middle-operand policies are:

| Middle operand kind | Typed policy |
|---|---|
| Ungrouped `NumberLiteral` | reusable constant |
| Plain `Var` | fresh read at each comparison use |
| `BoolLiteral`, `ExpressionsParen`, or other supported expression | materialize once at the first comparison use; reuse that value at the next edge |

Pinned Crystal applies the fresh-read rule to `InstanceVar` too, but the current bounded native IR has no corresponding node and the parser does not admit it. Keep it `Unsupported`; do not invent an instance-variable placeholder to close this increment. Its pinned rule is a later frontier constraint.

The normalizer follows only the nested comparison receiver spine that the pinned rewrite would join. It never descends into a comparison RHS. An `ExpressionsParen` is opaque while following that spine and remains one operand, but it does not disable a surrounding receiver-spine chain. For example, `false == (1 < 2) == false` remains a chain with the grouped comparison as its middle expression; the pin prints `false`, whereas naïve left-associated Bool comparison prints `true`. Preserve parser precedence and source order; do not flatten arbitrary operator text or merge a comparison merely because punctuation is adjacent. The typed node validator checks `operand_count == operator_count + 1`, at least two operators for a chain node, allowed operators, policy count and policy/type compatibility, source-revision ownership, every operand's resolved type, every edge's type rule, and Bool result typing before backend use. An operator/type mismatch in an unreachable runtime tail is still a compile-time error.

The LLVM emitter lowers the node as a bounded sequence of compare-and-branch blocks. Each false edge reaches a shared false result; each true edge enters the next operand/comparison; the last edge produces its Bool. Emit a fresh read for a plain local-variable middle child at each use; carry a complex middle value through a private temporary only after its first required evaluation. Operand evaluation and checked arithmetic remain inside the control-flow path that requires them. No phi, temporary, or source range may be borrowed from another arena/revision. Synthetic control-flow has origin references to source operands/operators, never invented authored byte ranges.

## Rejection and publication

Malformed syntax remains parser `Rejected`. Valid syntax outside this implementation slice remains `Unsupported` with no scalar tree and no published native artifacts. A pin type error remains a native diagnostic with no artifact. Invalid IR shape or an exceeded existing parse/lowering budget is a typed failure, never a partial chain silently consumed by code generation. Do not widen the current parser's global node/depth budget solely for this feature.

## Coverage and residual falsifiers

| Case | Expected discriminator |
|---|---|
| `1 < 2 < 3 < 4` and `1 < 2 < 3 < 4 < 5` | Three- and four-edge chains run in order; final Bool matches the pin. |
| `true == false == false` | Result is false; catches naive `(true == false) == false`, which is true. |
| `1 == 2 < 3` | Cross-operator, all-Int32 chain returns false and is admitted. |
| `1 == 2 < 3 == 4` | InvalidType in the receiver-spine rewrite's RHS comparison tail; it proves comparison calls in the RHS are not collected, and static checking still visits the tail after a false prefix. |
| `3 < 2 < true` | InvalidType/no artifact for the unreachable second edge; constant-false runtime prefix cannot bypass static checking. |
| `true == 1 < 2` | Pin accepts; candidate remains Unsupported because an edge mixes Bool/Int32. |
| `1 < 2 == true` | Pin rejects; do not relabel as a valid chain or a parser rejection by Adamas if the candidate parser completes it. |
| `false == (1 < 2) == false` | Group remains one middle operand while the outer receiver spine forms a chain; pin result is false, unlike naïve left-associated Bool comparison. |
| False first pair followed by `(2147483647 + 1)` | Later operand is skipped; no overflow. The corresponding true-prefix control reaches the overflow. |
| Existing local updated by a complex middle `if`/assignment | Middle expression executes once, in order; later comparison uses its saved value. |
| Pinned overloaded-comparator mutation probe | Upstream rereads the simple Var. Adamas method-dispatch behavior is deferred until such methods are supported; keep this as a pin-only constraint, not a candidate pass claim. |
| Mixed types, Bool ordering, `===`, grouped controls, malformed operands, and operator-prefix lookalikes | Preserve the exact InvalidType/Unsupported/Rejected boundary; no artifact on failure. |

The strongest residual risk is generalizing this primitive result to overloaded comparisons. Upstream rereads a simple `Var` across chain edges, while the candidate currently has no user-defined method-dispatch surface. The admitted result covers only the tested primitive subset and profile; extending the semantic frontier requires the pin-only mutation falsifier and compatible fresh-read behavior.

## Evidence anchors

- Pinned operator precedence: [`parser.cr`](https://github.com/crystal-lang/crystal/blob/73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/src/compiler/crystal/syntax/parser.cr#L581-L585).
- Pinned chain rewrite and clone-versus-temporary rule: [`normalizer.cr`](https://github.com/crystal-lang/crystal/blob/73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/src/compiler/crystal/semantic/normalizer.cr#L100-L126).
- Lazy expansion of `And`: [`literal_expander.cr`](https://github.com/crystal-lang/crystal/blob/73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/src/compiler/crystal/semantic/literal_expander.cr#L352-L383).
- Pinned source files were read from the local checkout at the stated SHA. Their current SHA-256 values are `275f1abc329d0021ca1a8b651baf733ec37af78f3f26e7871ccfa4b4b4bd86a5` (`normalizer.cr`) and `107466c783d31804900fe3489a10a2641960ffc81206c0dbe4613ebf23f870f0` (`literal_expander.cr`). Refresh source identities and differentials if the pin changes.
- Canonical pin probes used `.cache/oracle/crystal-73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/source/.build/crystal` (SHA-256 `5f590888d9d47b135afb1c3947c143b29ba3c10f89baabd6596bf215e1e44b88`) with `CRYSTAL_PATH` set to that source's `lib:src`, a fresh private cache, CLT `SDKROOT` and `DEVELOPER_DIR`, and inherited `LDFLAGS`/`CPPFLAGS` unset. `false == (1 < 2) == false` printed `false` (probe source SHA-256 `e478a064c60b0f74f3fe3f6caaa42c4b7225a47922d38192548e7756ad668068`); `1 == 2 < 3 == 4` exited 1 with `Int32#<` receiving `Bool` (source SHA-256 `32909074f9aae554ed2ca23048552b1e577f0d41632d9b5836b9f7b7d53318ce`); the overloaded-mutating-Var probe printed `false\n200\n` (source SHA-256 `6a44dfdedea1ee45d9fce88530d29dfc0674d9906906b0ae6e647a921248cdb8`). Successful invocations emitted a non-fatal warning that the pinned source checkout lacked its cached `lib/crystal` link; stdout and semantic outcomes were observed independently. These are narrow probes, not a complete differential.
- A separate custom comparison method declared to return `Int32` made `ChainValue.new < ChainValue.new < ChainValue.new` print `7` (source SHA-256 `e8015b3f0939a42a844351a836a4d437b4b424ce8d6fbd95cef1d61f92358f9e`; observed log SHA-256 `250b926d72f52493dd3a56658624faa08ba6144d985e1e97293fefbac8637161`). This confirms why the candidate's Bool result claim is limited to primitive comparisons.

The candidate's bounded chain increment passed its 96-row debug/release native differential and a 12-case root-run adversary; their commands, immutable inputs, output digests, and scope are in the [comparison-normalization packet](../.landmark/evidence/comparison-normalization.json). Broader overloaded dispatch and complete Crystal compatibility remain unadmitted.
