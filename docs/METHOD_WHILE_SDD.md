# Method-body `while` syntax

**Status: VERIFIED within the bounded parser, selected Pin AST, and existing owner-static native corridor described here.** The checks ran on recorded working-tree bytes based at HEAD `d8948c2f7bea8395f9b0944e0d2e168612b4749a`; they do not assert that the worktree was clean or that all operations shared one input snapshot. See the [evidence packet](../.landmark/evidence/method-while.json) for the independently recorded operations and source bindings.

## Admitted boundary

In ordinary method statement positions, the parser admits `while <condition>` followed by a newline or semicolon, a nonempty body, and its matching `end`. A semicolon may keep the body on the same physical line. Existing top-level and function `while` routes are preserved and are not widened by this change. Nested `if`/`unless` and `while` remain available where the existing method-control statement route admits them.

The method-body grant is statement-specific. Separatorless inline forms and `then`/`do` headers remain unsupported, as do While in conditions, right-hand sides, arguments, parenthesized expressions, and callback bodies. The transitive callback refusal uses the existing `ParseSession.in_call_block_scope?` ancestry guard; ordinary method context is restored after the callback. The full-AST normalizer carries a While-specific statement grant only from direct method statements through authored control-body edges and their statement sequences. It clears that grant in conditions, right-hand sides, call arguments, parenthesized expressions, and callbacks; it does not grant method-statement context globally to `If`, `Unless`, or `Expressions`.

The owner-static probes exercised `Bool` conditions and `Int32` locals/results, and observed reevaluation on loop backedges. This is evidence for that measured native corridor, not a statement of the parser's full condition grammar. There is no new truthiness rule. A loop has `NoValue`; a value-required method tail is refused rather than converted to `Nil` or another value. Ordinary method locals and their updates are supported in the tested corridor. A new local first introduced inside a control-flow body remains unsupported.

`break`, `next`, `rescue`, and `return` inside a loop remain refused, including a return nested beneath `if`/`unless` or another loop. A return after a loop remains admitted. Valid but unadmitted forms produce `Unsupported` without a tree/root; malformed missing-end input produces `Rejected` without a tree/root.

## Tree, Pin, and consumer contracts

The candidate `While` node has no payload, ordered child references `[condition, body]`, and a span covering the opening keyword through the matching `end`. The existing v4 wire shape is the generic `SyntaxNodeKind::While` node with those ordered child references; it has no named `condition` or `body` wire fields. This feature makes no schema or enum change.

Pinned Crystal 1.21.1's `Crystal::While` at `src/compiler/crystal/syntax/ast.cr:2059–2080` has no own fields and visits `cond` then `body`. The selected full-AST comparison preserves that child order, exact source byte geometry, and inherited metadata defaults. Three selected fixtures matched 55 Pin nodes total: finite (17), nested method control (30), and semicolon-separated same-line body (8). Three mutation controls and nine out-of-scope comparisons/refusals passed. The deliberate semicolon source fixture was excluded from formatting to preserve its byte-exact Pin witness; it remained source-bound and fully compared.

The existing owner-static `Int32` consumer executes four positive cases with output `VALUE 3\n`, `VALUE 2\n`, `VALUE 7\n`, and `VALUE 6\n`, covering nested control, mutable condition reevaluation, false condition, and nested loops. A value-required method tail ending in While is refused with `InvalidType: nominal static method body must have Int32 type`, without an executable or output. This establishes only the exercised owner-static corridor, not general method lowering or runtime behavior.

## Verification and evidence

The authenticated DoD passed: focused parser/native controls (194 examples), three exact Pin AST pairs (55 Pin nodes), three AST mutations, nine scope refusals, the historical control regression check, the exact formatter roster, the dynamic full suite (1,461 examples), and a 12-case public boundary probe. Each operation recorded stable inputs against its own snapshot; the packet binds the individual records and source bytes. The initial source-index rows for method-level While were parse-phase diagnostics in `lexer_legacy_policy.cr:[886,891)` and `lexer.cr:[360,365)`, both saying `keyword expression is outside the method expression slice`.

## Exclusions and decay

This slice does not establish general method code generation, support for new locals introduced inside control-flow bodies, loop exits or returns inside loops, general Crystal/stdlib compatibility, whole-corpus Pin parity, type checking, LSP, performance, or bootstrap. It makes no `S1` claim. The historical 126-member current-v4 corpus run at HEAD `d0313ae15895becf80128f3e252468d51fcf781b` predates this feature and is not current-corpus evidence for these source bytes. Refresh the census/view/capture/replay chain before making a later current-corpus claim. The next `_i64` suffix slice remains proposed and is outside this verification.

Any change to the bound parser, control-flow parser, oracle emitter, normalizer, fixtures, checker, Pin, toolchain, or gate invalidates reuse of the corresponding operation as evidence for later bytes. The exact scopes and refresh boundary are indexed in the [packet](../.landmark/evidence/method-while.json).
