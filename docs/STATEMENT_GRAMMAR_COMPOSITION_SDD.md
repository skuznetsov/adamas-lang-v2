# Statement Grammar Composition SDD

**Status: VERIFIED for the first slice's bounded parser syntax/ownership profile at the tested pre-commit source state.** This status covers only the nine paths named by the implementation plan and their focused specs. The broader statement/control grammar direction remains PROPOSED.

## Evidence boundary

The all105 diagnostic matrix at `/private/tmp/adamas-v2-source-closure-all105-preparation-20261008-03/all105-checkpoint-06/matrix-output-01/matrix.json` (SHA-256 `4185e738c1f0beb8c4d971741f600dc43c24e1ea59c6ec813217f3756f7b117b`) records 105 parser outcomes: 15 `Complete`, 89 `Unsupported`, and 1 `Rejected`. Later normalization is a separate phase: 3 `Complete`, 12 `Unsupported`, and 90 `NotAttempted`; comparison is 3 `Equal`, 102 `NotAttempted`, and 0 `Mismatch`. These are distinct denominators. A change to parsing can move a row from `Unsupported` to `Complete`, but does not establish normalization, typechecking, compilation, runtime behavior, or bootstrap.

Thirty rows have first issues in the measured statement/control/body groups: 14 keyword-expression stops, 12 same-line method-body stops, 3 case-slot stops, and 1 single-line `unless` stop. These are first-stop counts only; they neither predict how many files a grammar change will complete nor reveal later blockers. The source-linked grouping and all 90 first parser issues are in the read-only scratch note `/private/tmp/adamas-v2-parser-frontier-prioritization-20261008-01/prioritization.md` (SHA-256 `33b716c5e4ebef049661b8069b8793d1d7fae2edc72762533591c08544825c10`). Refresh the capture before making a current coverage claim.

The pinned reference is Crystal 1.21.1 at commit `73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef`. Its `syntax/parser.cr` and `syntax/ast.cr` hashes are respectively `547b3bf3e290716bd69938572bf02ad1534b4e2bd28701570fd0e547f5bde0b8` and `4d66c0ea89fed790eae6955a810633c446ab9fc3a5e277785b6a83ee6582a912`. In the Pin parser, `parse_if_after_condition` recursively parses an `elsif` as an `If` in the current node's `else` (`parser.cr:4299-4339`); `parse_while_or_until` and `parse_block2` delegate bodies to expression sequences (`parser.cr:1557-1574`, `4606-4622`). Pin's AST records `If.else_location` and shared closing locations; these are source facts, not permission to flatten branch topology.

## Verified parser seam and source state

At final verification, the repository baseline was HEAD
`d0e66c8b3b419945b2077ca1d9cb5f40695d6b88`. The nine-path feature was
uncommitted relative to that baseline; the gates bind those exact working
bytes, which passed the bounded full and format gates. The claim is limited to
parser syntax and ownership for the admitted no-argument implicit-call `do`
form; it does not establish AST parity or execution.

The RED lineage records real setup and guard defects that were corrected
before the final run. FULL07 (`record.json` SHA-256
`285cfa14d4fef2bd9e9b6ce533f6b1b9b39f21291abf69e5325bd73c264a76b6`,
stderr SHA-256 `aee2ad78fd1a996534713af61f70ef78f536e7c355b46ccd6d0ef211914b1b80`)
failed compilation because the `ParseSession` predicate forwarder was missing.
FULL08 (`record.json` SHA-256
`29b196e157fef08dd8096e730d4fe41fe67578a841c55fe51f973edf707f0b36`,
stdout SHA-256 `44be8fb6a96ff5e77d627abf94b2455d0d3ecdf6df8800898143fe87ba52e15d`)
ran 1,260 examples with four failures: a receiver-method fixture with an
untyped method and empty zero-width signature failed callable-layout
validation before reaching the intended owner guard; the root/FunctionBody
test expected stale diagnostic text; and the private and protected
visibility-method cases lost the direct slot across the visibility callbacks.
FULL09 (`record.json` SHA-256
`1754bf09a33a95e27f701f2d6b70730da334232e2321328bbe038318470ec381`,
stderr SHA-256 `4d7f21dd270adfef7d6b184edec32bbb04a7525df327aa6f1da048746259dbb5`)
failed compilation because the regression used unavailable `File.read_bytes`;
the test now uses `File.read(...).to_slice.dup`. FULL10 (`record.json` SHA-256
`6cea8c31bc60851f052196ec29c62f5782b8b9e324d338e5b45b149b3ef79fad`)
failed one nested-control diagnostic assertion: the method `while` form was
rejected at its keyword before reaching the nested `do`; the test was corrected
to use an admitted nested-if positive and a separate exact-while rejection.
Historical FULL11 had passed 1,264 examples before the formatter check
(`record.json` SHA-256
`db348ee0f554c1c6e22771135911323f2f66a35e22e395f50a6451d59a324579`,
stdout SHA-256 `553a868332530744d8371c16f25ade6bf505ed2f1e87358f23188b0936f1a56b`)
and is retained only as intermediate evidence. FORMAT12 (`record.json` SHA-256
`f8f54e8d214d4272fcde370a2006dcb8a3272e99cc13630313c943396281a0ac`,
stderr SHA-256 `7e4a6abd727fcf00aad8927a1348d922f0ccf5c0aafacba036e6abced4651181`)
reported alignment-only formatter changes in `parser.cr` and
`syntax_node_expression_validator.cr`; the final formatted bytes were then
rechecked by FULL12 below.

The final verification ran with stable inputs at HEAD
`d0e66c8b3b419945b2077ca1d9cb5f40695d6b88`, snapshot
`09980fdb6c09503941c6e913b1ef2c42a4250936cbd61a4cb656b56d970fdf40`,
2,400 bound inputs, and the dynamic 81-spec roster. FULL12 used preflight
`owner-static-full-20261008-12` (SHA-256
`5baa54cf61b7ba2ed2f23c804511e3883c13bc43e073f54aeb959cfae550bb5a`),
completed 1,264 examples with 0 failures, 0 errors, and 0 pending, and had no
timeout or output-cap event. Its run record is SHA-256
`ebc401413b8125d47b33b5da33632183e98d552be42135ad00ee822c1d4418b8`, stdout
`1a233f98398ad67a0659cca2df777c145585915a1d11913ac1133281711b26a3`, and
stderr `7b0ef3189fcd86dcdd4fc70b3b9e8ef2a1c7117a541c53b17a3ad47d260d2743`
(the known linker search-path warning). FORMAT13 covered the exact nine paths
above using preflight SHA-256
`27db0c0706adc606a678089d6a9d766527d9933a447a2ca1d77b41c67a12453f`; it
completed successfully with stable inputs and empty stdout/stderr. Its run
record is SHA-256
`d337f6ef6bce4cc01e7b30ac955507fdc7ffb675fb1661094c45ce8b22ef9cb8`.
The [direct-implicit-call-block-syntax evidence packet](../.landmark/evidence/direct-implicit-call-block-syntax.json)
indexes the authenticated FULL12 and FORMAT13 records, preflights, and raw
streams described above.

At baseline, `ParserRun.parse_statement_inner` dispatches controls in specific
contexts (`src/adamas_v2/frontend/parser.cr:139-188`); typed method bodies enter
`ControlFlowParser` through `MethodBody`, while top-level and typed function
bodies use different contexts. `ControlFlowParser.parse_statement` rejects
non-`MethodBody` contexts (`src/adamas_v2/frontend/control_flow_parser.cr:30-32`).
The verified first-slice changes add the narrow direct-method route, the
`ParseSession.implicit_call_without_arguments?` forwarding method, and
expression/tree ownership checks. FULL12 and FORMAT13 verified the exact
working bytes described above. The underlying arena predicate already existed
(`src/adamas_v2/frontend/parser_types.cr:283`); the Session forwarder exposes
that exact predicate without changing `CallForm` classification.

A source review found an additional visibility-route loss. In
`NominalMemberParser.parse_visibility_modifier`, the receiver-free method path
passes through `case_disabled_statements`; that callback replaces its incoming
slot with `Disabled`. The first regular visibility-method callback in
`ParserRun` also replaces its slot with `Disabled`. The receiver-bearing
visibility callback is separately disabled and must stay disabled. The
approved repair adds only `DirectVisibilityMethodBody`: the receiver-free
visibility wrapper maps incoming `DirectMethodBody` to this slot, and the
regular visibility callback preserves only this new slot. The ordinary
method-body grant may consume either direct slot, while Case, specialized
assignment, index-write, and receiver-shorthand behavior remains unchanged.
The change must not pass the slot through conditions, unary finishing,
assignments, nested/control callbacks, or receiver-bearing methods.

Other composition gaps remain: `ParserRun.parse_control_body`,
`ControlFlowParser.parse_body`, and `StatementBodyParser.parse_until_end` have
distinct separator, stop-token, and context behavior (`parser.cr:1187-1228`;
`control_flow_parser.cr:194-238`; `statement_body_parser.cr:14-51`).
`StatementBodyParser` currently supplies `MethodBody` regardless of caller.
The larger correction remains grammar-driven, not a list of filenames, owners,
or fixture-specific exceptions.

## Proposed grammar contract

1. A statement sequence is parsed by a reusable body-sequencing boundary. The caller supplies its grammar position/context and the terminators owned by the enclosing construct. The sequencer preserves source order, consumes only admitted separators, stops before the owner's terminator, and returns a complete sequence or a typed no-tree outcome. Nested constructs consume their own terminators exactly once.
2. `StatementContext` and `StatementSlot` describe grammar positions and ownership, not arbitrary permission to recognize a construct. Widening a context is supported only by a pinned-source rule and a distinguishing fixture. Existing source, ownership, node, nesting, and byte-budget invariants remain enforced.
3. For conditional syntax, parse `if condition body (elsif condition body)* (else body)? end` recursively. Each `elsif` is represented as an `If` in the previous `If` node's `else` child, in source order; it is not flattened into an arm array. The enclosing parse consumes the matching final `end`, and each nested `If` carries the pinned closing-location fact when the candidate representation can express it.
4. Empty branches/bodies are valid where Pin accepts them and must map to the existing `Nop` representation, with its measured null-location behavior. Authored `Expressions` wrappers and statement order are preserved; no global flattening is allowed. The first slice below does not widen empty-body or separator rules.
5. Parsing remains separate from semantic analysis and native lowering. A parser `Complete` result means only that the bounded candidate grammar produced a valid owned tree. Well-formed but not-yet-admitted syntax remains tree-free `Unsupported`; malformed syntax remains `Rejected`; budget exhaustion remains `BudgetExceeded`. New grammar must not hide a missing terminator behind an earlier unsupported classification.

## Proposed first slice: no-argument implicit-call-owned `do` in a method body

The first slice is narrowed to the measured order-29 blocker in the current all105 matrix. The bound source is `src/adamas_v2/frontend/class_variable_op_assignment_ownership_validator.cr`, 6,803 bytes, SHA-256 `a8c6710b11ee82c0afdc26ddcf3992e91ea8ab249a74d623f2b668ec5b142737`. Its typed method `admitted_method_body_for_op_assignment(index : Int32)` contains `loop do` at line 34; the first unsupported source bytes are `[1427,1429)`. The captured candidate artifact is `/private/tmp/adamas-v2-candidate-tree-producer-preflight-20261008-08/full-run/artifacts/member-000029.json`, 1,303 bytes, SHA-256 `97eb8fd71205559e20ffdd85368ae5d4ccf4c2b681c1bc5c18f313ef77ed5b61`. The matching Pin artifact is `/private/tmp/adamas-v2-current-closure-pin-schema-20261008-01/all105-capture-preflight-20261008-02/artifacts/030-pin-full-ast.json` (660,220 bytes, SHA-256 `24e73ffdf49e54bb6a65c5bab286028b1d8625e7002891bfcdff822518d52bc0`), with row receipt `/private/tmp/adamas-v2-current-closure-pin-schema-20261008-01/all105-capture-preflight-20261008-02/rows/030-member.json` (2,926 bytes, SHA-256 `b4db8e91030e83cf02604d1974590dca2a1f18574f9adffd56127711d0d5b68b`). Pin records `loop` as a `Crystal::Call` with `obj: null`, no arguments, a Block reference, and the reciprocal `Block.call` back-reference; the owner Call and Block retain the captured source locations. This proves the reference shape for the measured source, not candidate support.

The corresponding first-stop row is candidate order 29 / Pin ordinal 30 in matrix SHA-256 `4185e738c1f0beb8c4d971741f600dc43c24e1ea59c6ec813217f3756f7b117b`: `UnsupportedSyntax`, “do block requires a receiver call expression.” Eight rows share that diagnostic string, but source inspection shows it is not eight instances of one identical bare-call case; orders 29 and 43 are direct `loop do` examples. Therefore the only measured leverage asserted here is that this slice directly addresses order 29 (and is a candidate discriminator for order 43), not that it will recover eight files.

The pre-commit parser regression reads the unchanged order-29 source from `src/adamas_v2/frontend/class_variable_op_assignment_ownership_validator.cr`, verifies its 6,803 bytes and SHA-256 above, and parses those captured bytes through the public `Parser`. It accepts either a published `Complete` tree/root or a tree-free `Unsupported` result whose first issue starts at or after byte 1429, beyond the prior `do` span `[1427,1429)`. It rejects `Rejected`, `BudgetExceeded`, and any earlier stop. This tests syntax-frontier movement only; it does not claim that the full file becomes `Complete`, nor does it compare candidate and Pin trees.

The admitted rule is deliberately narrow: in an already admitted direct `MethodBody` statement, including one passed through the exact receiver-free private/protected visibility wrapper, a `do` block may attach to the exact childless `CallForm::Implicit` node produced for the unbound `loop` name, preserving that parsed Call as the block owner. Existing parser specs already assert private and protected source-authentic wrapper positives. The positive parser spec must continue asserting that the node is `CallForm::Implicit` before checking the block attachment; it must not define a general rule that any bare identifier becomes a call when followed by `do`. `parse_name` emits `Var` for a bound name and `CallForm::Implicit` only for an unbound name (`expression_parser.cr:706-714`). A bound local or parameter named `loop` remains a `Var` and must not be promoted because of lookahead. The implementation preserves the classification made by `parse_name`; block lookahead is not evidence that a `Var` should become a `Call`. An implicit call with arguments and every other context also remain outside this slice.

The method-body grant is compatible with the existing source-authentic private/protected wrapper corridor. The parser and owner tests preserve both wrappers as the MethodDef's nominal-member owner; this does not widen visibility syntax or weaken wrapper validation. A metadata/source mismatch or an extra wrapper child remains a rejection control.

The expression and tree validators added in this slice enforce the implicit-call shape and its direct method-body ownership, including the two valid layouts: singleton (`MethodBody` → `CallWithBlock`) and multi-statement (`MethodBody` → immediate `Expressions` → `CallWithBlock`). `MethodParser#body_node` returns the sole statement directly and creates `Expressions` only for multiple statements (`method_parser.cr:467-477`). This slice changes slot transmission only; it does not weaken those validators or admit nested `Expressions` wrappers.

The owner check must also establish the enclosing callable and nominal member. `MethodParser` is reached through `NominalMemberParser` for methods and assigns `DirectMethodBody` only when no receiver is present (`nominal_member_parser.cr:7-13`; `method_parser.cr:154`). `SyntaxNodeCallableValidator` checks a `MethodDef`'s exact signature/body child layout (`syntax_node_callable_validator.cr:47-58`), while `SyntaxTreeValidator` establishes unique parentage and reachability before ownership checks (`syntax_tree_validator.cr:48-85`). Those facts alone do not prove the enclosing nominal chain. The planned implicit-call guard must use `ReceiverFreeNominalMethodOwnerValidator` with `allow_visibility_wrapper: true`. Its existing source-authentic check admits either an unwrapped receiver-free `MethodDef` or an exact one-child `private`/`protected` wrapper whose keyword, metadata, span, and `def` boundary agree; in every case the method has exactly `[MethodSignature, MethodBody]` children and is owned through the final `NominalBody` of a `ClassDef` or `ModuleDef` (`receiver_free_nominal_method_owner_validator.cr:5-38`). Parser positives must cover unwrapped, private, and protected methods. The helper remains unchanged: mismatched source/metadata, malformed or multi-child wrappers, standalone methods, and receiver-bearing methods remain rejected.

The parser caller must convey the visibility-wrapped direct-method-statement admission only through the two reviewed callback hops. The structural `StatementSlot` records scoped statement admission, including this implicit-block entry and the existing Case positions; it does not grant the rule to nested statements. Existing source-range, Block-child, call/block ownership, and budget validation stays in force. Pin's `Call.block` plus `Block.call` identity is distinct from the candidate's `CallWithBlock` wrapper and requires normalization work in a later phase. Parser `Complete` alone is not equality or runtime support.

`position_method_elsif.cr` is not a valid positive for this first slice. It is a top-level `def choose(value)` with an untyped parameter; candidate parsing stops in the function-parameter path before entering a method body. Typed top-level functions use `FunctionBody`, whereas `ControlFlowParser` requires `MethodBody`. Its Pin artifact is useful evidence for recursive-if shape only, not evidence that the proposed method-body route reaches it. Exact source: `/private/tmp/adamas-v2-statement-control-frontier-fixtures-20261008-01/sources/position_method_elsif.cr`, 133 bytes, SHA-256 `3687ff062c274b0d5754f64b1bf35c32a080f1052612783c270ef968d421ec26`; Pin artifact `/private/tmp/adamas-v2-statement-control-frontier-fixtures-20261008-01/capture-preparation-02/pin-observation-run-02/artifacts/005-position_method_elsif-pin-full-ast.json`, 20,982 bytes, SHA-256 `4a7aed9ba6987e45f30f16ae112e62ae94f2249d314c806634e460cbf3a6077b`; receipt `/private/tmp/adamas-v2-statement-control-frontier-fixtures-20261008-01/capture-preparation-02/pin-observation-run-02/rows/005-member.json`, 3,320 bytes, SHA-256 `cc4845be79de0461b48f272ada6a2e41fa26b25b1e366b1be23f14b9da23f6d9`.

`separator_inline_then.cr` is a Pin-rejected negative, not a candidate unsupported example: source `/private/tmp/adamas-v2-statement-control-frontier-fixtures-20261008-01/sources/separator_inline_then.cr`, 36 bytes, SHA-256 `7b58d8d5699aadaf495c7efbb370fab2f8b494db086b5b3ff27bb53315812ada`; Pin artifact `/private/tmp/adamas-v2-statement-control-frontier-fixtures-20261008-01/capture-preparation-02/pin-observation-run-02/artifacts/010-separator_inline_then-pin-full-ast.json`, 857 bytes, SHA-256 `f5ba0a902ba3789edc753e0d4a6f1064f98bcfd1c7e5dcead6bcddff6b4d1948`; receipt `/private/tmp/adamas-v2-statement-control-frontier-fixtures-20261008-01/capture-preparation-02/pin-observation-run-02/rows/010-member.json`, 3,468 bytes, SHA-256 `17f0c301be11cb0e597c978166fd28c7bedf008d45a9cb0f6d82d9b977dfdf80`. Pin rejects it at line 1, column 10 with `unexpected token: "then"`; it must not be used to require or justify inline-`then` support.

For the shared 25-fixture capture, the independently caller-bound source-run index is `/private/tmp/adamas-v2-statement-control-frontier-fixtures-20261008-01/capture-preparation-02/pin-observation-run-02/index.json` (SHA-256 `aa3b45abf45e02705e8a4a063c1ee056708f162e2bb6c25b4db60c5c0972f834`), record is `.../record.json` (SHA-256 `7d108a590da10f73c4331b2302263a1e3834606f2eb204f341a7e6e20d47c9cf`), and terminal is `.../terminal.json` (SHA-256 `9f6d23784e0cc61d54cf2bf446281be80cc962af09222a40691a77185b41e814`). They bind the fixture receipts and outputs; the specific artifact and receipt hashes above identify the relevant rows.

This first slice does not implement recursive `elsif`; that remains a separate grammar frontier and its current all105 first-blocker leverage is zero. The current `SyntaxNode` has no explicit `else_location` field (`src/adamas_v2/frontend/syntax_node.cr:67-108`), so a future normalized `elsif` claim still needs a source-role derivation or narrow validated metadata. No marker may be guessed from a branch body's start.

## Boundaries and open work

This slice does not admit inline `then`, top-level/function-body `do` blocks, implicit calls with arguments, general receiver/call ownership changes, recursive `elsif`, empty branches, same-line bodies, other control composition, `case` placement changes, postfix controls, `next`/`break`/`yield`, declarations, or type/runtime/native behavior. Pin's observed fixtures remain useful later discriminators; their outcomes do not authorize this slice to claim them.

The strongest counterexample to a naïve fix is a `do` following a nested or argument-bearing implicit call: dropping the receiver-call gate wholesale can attach the Block to the wrong Call or admit syntax outside the measured method-body rule. The guard must require the exact childless implicit-call form and keep Call/Block ownership intact. For the later `elsif` frontier, a three-arm chain whose nested `If` nodes share the final `end` remains the key topology adversary; flattening loses Pin topology and duplicate terminator consumption is invalid.

Evidence decays when the matrix, pinned Crystal source, or candidate parser/tree source changes. Any broadened claim requires a fresh bounded candidate capture and source-bound Pin comparison; parsing, normalization, typechecking, native execution, and S0→S1→S2→S3 remain separate gates.
