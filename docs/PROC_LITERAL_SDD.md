# Proc literal syntax slice

**Status: VERIFIED for three separately bounded parser/transport slices.** The historical single-expression and selected graph-v4 transport claim remains bound to HEAD `0113bf4c349ad919824adbec0938030d1280873a`. The ordered-body parser slice below was checked against a separate manifest-bound working tree based on HEAD `7876c9dd8ea64097eaba70abc6de279cd3f238b7`; its receipts do not refresh the historical transport claim. The brace-call-block extension is a third bounded parser slice based on HEAD `597ce1ac382af8a66d09d5b5ab7a9d5f2044e016`, documented in [PROC_BODY_CALL_BLOCK_SDD.md](PROC_BODY_CALL_BLOCK_SDD.md). Neither newer parser slice refreshes the historical transport claim. The full Crystal 1.21.1 → S1 → S2 → S3 bootstrap goal remains active; S1 has not been established.

## Admitted syntax and boundary

This slice parses a bounded raw Proc literal for existing parser callback sites. Examples include:

```crystal
->(value : Int32) { value }
->(x:Int32, y : Int32) { x + y }
```

The arrow may be followed immediately by `(` or by horizontal whitespace. A literal has at least one unique ordinary parameter, each restricted to `Path` or one `NilableType(Path)`. Spacing before the colon is optional; zero or more spaces or tabs after it are accepted. Defaults, ivars, splat/block parameters, trailing commas, comments or line breaks in the header, generic/function-pointer restrictions, and nested Proc literals are outside the slice.

The body is a same-line expression. It may be a declared parameter `Var`, a supported integer `NumberLiteral`, a recursive binary `+` tree over those leaves, or one named `ParenthesizedDirect` call at the body root whose arguments are exactly all declared parameter Vars in declaration order. A forwarding call cannot be nested under arithmetic, use a receiver, or omit, reorder, duplicate, or add arguments. Other expressions and call-block/block ancestry are refused before tree publication. The parser does not type-check whether the body result matches the parameter restriction.

The literal owns four append-only node kinds: `ProcLiteral`, `ProcLiteralArrow`, `ProcLiteralParameter`, and `ProcLiteralBody`. Its ordered children are the exact arrow, one or more typed parameters, and the body. Shape and ownership validators check source spans, punctuation, metadata, references, reachability, parent slots, and the source-authenticated owner route independently of the parser grant.

The historical admitted owner routes are the root expression, a direct child of root `Expressions`, a source-authenticated receiver-free nominal `MethodBody` (directly or through its sole `Expressions` wrapper), a `ParenthesizedDirect` call argument, and a `ReceiverParenthesized` argument after receiver slot zero. Nested Proc, `Block` or `CallWithBlock` ancestry, receiver slot zero, implicit-argument calls, and grouped/wrapped routes remain refused as `Unsupported` with no tree in that historical slice.

`ParseSession#with_proc_literal_binding_scope` saves the actual outer binding map, parses under a copy with Proc parameters marked `Bound`, and restores the original map in `ensure`. The API probe forces an exception and checks restoration of prior `Bound`, prior `Initializing`, and absent entries, plus unchanged call-block depth. Separately, the public Proc positives exercise parameter reads, while source inspection confirms the parser invokes the body callback inside that scope. The API probe alone does not prove arbitrary callback behavior.

## Current frontier: ordered braced bodies

**Status: VERIFIED within the bounded parser, source-binding, owner, and regression scope below.** This implementation admits empty and multi-statement braced bodies through the existing statement/expression machinery. It does not claim full Crystal Proc grammar or S0 parity.

`ProcLiteralBody` owns zero or more direct, source-ordered statement refs; there is no `Expressions` wrapper and no synthetic `Nop`. `{}` therefore has zero children, with the body span owning the braces and intervening trivia. The existing one-expression body remains one direct child. The header grammar stays unchanged; owner additions include a direct typed Proc-literal statement in an ordinary nominal body and the narrowly scoped brace-call-block route described in [PROC_BODY_CALL_BLOCK_SDD.md](PROC_BODY_CALL_BLOCK_SDD.md). The body can span lines. Newline (including CRLF) and semicolon terminate statements; horizontal whitespace and comments are trivia around separators and are not themselves separators. Same-line adjacent expressions without a separator remain invalid.

The bounded Proc-body statement roots are a plain identifier assignment (`name = expression`, excluding `_`) and the expression roots listed below. Assignment evaluates its RHS before binding its target: a fresh `x = x` is rejected as self-initialization, while `x = 1; x = x` is legal. A name visible before the Proc literal or introduced earlier in its body is a `Var`; an unbound bare name is a childless implicit `Call`. Explicit `x()` remains a call. Proc parameters are bound in a temporary copy of the current lexical map; body locals and parameters do not escape the Proc. Parameter shadowing follows the measured pinned parser behavior. Separately, a direct typed Proc literal is admitted as an ordinary source-ordered statement in module/class/struct bodies. That is an enclosing owner route, not a Proc-body statement root; nested Proc literals remain refused.

The expression-family gate covers these existing forms, subject to the independent shape, ownership, and ancestor-route validators:

- Leaves: `Var`, childless implicit `Call`, `NumberLiteral`, `BoolLiteral`, `NilLiteral`, `CharLiteral`, `StringLiteral`, `Path`, `InstanceVariable`, and `ClassVariable`.
- Grouping and type application: `ExpressionsParen` and `GenericApplication`.
- Calls with positional arguments only: `ImplicitArguments`, `ParenthesizedDirect`, `Receiver`, and `ReceiverParenthesized`.
- Operators and expression nodes: unary `!`, `+`, `-`; binary `+`, `-`, `*`, `//`, `<<`, `&`, `<`, `<=`, `>`, `>=`, `==`, `!=`; `And`, `Or`, `Not`, `Ternary`, `ReadInstanceVar`, `NilPredicate`, `NilableCast`, and `IsAPredicate`.
- Reads: `IndexRead` and `IndexReadSafe`.

Representative forms include `identity 1`, `Array(Int32)`, `value.as?(Int32)`, `value.is_a?(Int32)`, `values[0]?`, `identity(value)`, `values.fetch(0)`, and `values.size`. Type operands in generic applications and type predicates/casts are not value-binding reads. This allow-list is an Adamas bounded admission decision; the pinned S0 parser accepts a broader ordinary expression grammar, so excluded syntax below must not be described as rejected by S0.

Named or splat arguments, receiver shorthand, collection literals, nested Procs, `self`, blocks, index writes, typed or multi-assignment, local/class/instance `OpAssign`, declarations, and control/flow statements remain `Unsupported` in this slice. Brace call blocks are admitted only at the exact Proc-body expression and whole plain-assignment-RHS slots in [PROC_BODY_CALL_BLOCK_SDD.md](PROC_BODY_CALL_BLOCK_SDD.md); other owner routes remain refused. Existing owner-specific refusals still apply even when the body-family gate recognizes an expression node. A family-gate pass alone does not promise that a public parse is `Complete`.

The parser generalizes the existing statement-body loop with an explicit Proc context, body slot, and `}` terminator; it does not introduce a second statement parser. A dedicated body-binding validator, invoked by `SyntaxTreeValidator` before tree publication, makes one ordered tree walk, authenticates source-owned names and refs, replays RHS-before-target binding transitions, and checks `Var` versus implicit-`Call` classification. It does not reparse/relex or scan the whole source once per variable. It must preserve the established lexical boundaries: method bodies/defaults, blocks, nested and reopened nominal scopes, constant and type-level class-variable initializer scopes, and property declaration targets. In particular, only the ordinary local assignment target is a write slot; declaration targets are not ordinary reads, while their value expressions remain subject to the appropriate existing scope authority. Proc-scope restoration must leave the parser's outer map unchanged.

The RED and regression spec is `spec/frontend/proc_body_statement_spec.cr`. It covers empty and one-child shape, ordered statements and separators, admitted expression families, captures and restoration, parameter shadowing, unbound bare calls, fresh and prebound self-assignment, owner-specific refusals, and source-owned tree mutations. The final implementation was checked with the reviewed exact formatter, focused Proc roster, and full repository spec roster. A balanced line-comment source-rebinding attack also exposed and then closed a shape-guard gap: a comment may not consume the next child or closing-brace boundary; LF/CRLF comments remain accepted when the boundary is visible after the line break. The recorded RED and green gates are listed separately below and in the evidence packet.

## Verification and evidence

The pre-implementation API-only RED ran two examples and produced two behavioral failures, zero errors, and zero pending examples. Both `Complete` expectations failed and printed `expected an expression after -`; the raw output does not establish issue status or span. The red record is `owner-static-proc-literal-parser-red-20261009-01` under `.cache/oracle/verification/owner-static-method/test-gate/runs/`.

The final checks all passed at the stated precommit base HEAD:

- Exact format gate `owner-static-format-20261009-48`: format `--check` passed for 20 `.cr` paths; 2,461 bound inputs; snapshot `890f4904ae895f464c8026e4402e2b3d63b8adabff81f0815ba3b808c77d499e`; record SHA `4545b456c7abd1584690e2df8c3a7c63dfe16af26741765d55edd27ad82b6a5e`.
- Focused gate `owner-static-proc-literal-20261009-06`: the public parser, owner guard, compiled serializer, and native refusal specs passed 28 examples, 0 failures/errors/pending; 2,460 bound inputs; snapshot `531aca34d6d24fd2f181ad75693e329033db41dc0ff8552a982b91bd838041b3`; record SHA `786f62b3cdde43d729583ea98d729876d8246cdf0d24ff801b3934407b2e3f47`. The only stderr was the known 184-byte linker search-path warning, SHA `7b0ef3189fcd86dcdd4fc70b3b9e8ef2a1c7117a541c53b17a3ad47d260d2743`.
- Selected Pin capture `owner-static-proc-literal-pin-capture-20261009-07`: the fixture observation contains 48 nodes, including three `ProcLiteral` nodes, with source spans. Record SHA `ee41f5276c3ff2167f722abd356f43dc7b67d6115c7b7d6159d16f9a9086571f`; fixture JSON SHA `e0beb90e33fe103eb5dcae81ccff6f32233898371b7e974892a358b8f5db37fe`. This is an observation, not parser/Pin parity.
- Fixed serializer operation `owner-static-proc-literal-v4-serializer-20261009-01`: exit 0; 4,091 bound inputs; snapshot `eae560cf4272ef1b97a96fa3c23ad7f9da93c0721580b842012506bc3f5e44e6`; record SHA `85665f8240198fe3884bfa68507d404ab17266fa96bdea8b0cc22ad15a1f2823`. It emitted `tmp/proc-literal-wire.json`, 25,053 bytes, SHA `821b291151f8bcfd8d24484eef287ecbd477b1d78d77a68ba2edf279acbdf3a5`.
- Fixed strict reader `owner-static-proc-literal-v4-wire-reader-20261009-03`: exit 0; 4,094 bound inputs; snapshot `2c56f94181aff2377390fd260b736460ab39e18027938fa31690f318e7e72a1e`; record SHA `300f023ace121b44318ab396dc0701a571fe6dfd6bbfedddec70458afc99227d`. It accepted the compiled artifact and reported 29 controls: one compiled positive, 23 wire-refusal controls, one archival-v3 refusal, and four helper-gap controls. This is a serializer/JSON structural witness, not deserialization, normalization, or round-trip equality.
- Dynamic full gate `owner-static-full-20261009-11`: 105 discovered specs, 1,449 examples, 0 failures/errors/pending; 2,460 bound inputs; snapshot `531aca34d6d24fd2f181ad75693e329033db41dc0ff8552a982b91bd838041b3`; record SHA `ca9b74d0e35d7b06b34b53915027d37b037225ca7e9fb00ebf7e8c69759d8379`; stdout SHA `893a02edc687eeb69292491004cba0156d7d19d8930e23488c7c051d7df3b710`; stderr contains only the same known 184-byte linker warning. No timeout or output limit was reached.

The complete records, prechild snapshots, and raw outputs are retained under `.cache/oracle/verification/owner-static-method/test-gate/runs/`. A curated index is at [proc-literal-syntax.json](../.landmark/evidence/proc-literal-syntax.json). Root's source/adversary review returned `ROBUST` for the declared Proc syntax, temporary binding, owner rules, native refusal, selected transport, and regression scope.

Earlier attempts are retained as history, not green evidence: format41 found four formatting changes; format43 was invalid because its run omitted one authorized path; focus01–04 stopped at setup/compile defects; focus05 reached examples with 11 failures, including two incorrect expectations about the `@session` node kind and top-level block owner fixture, and source review identified the missing Proc-only atom bridge in the top-level `ParserRun`; and reader01/02 failed before the checker correction used by reader03. These failures were corrected or superseded by the final gates above.

### Historical ordered-body implementation gates

These gates are separate from the historical single-expression/transport records. They ran against a manifest-bound working tree based on HEAD `7876c9dd8ea64097eaba70abc6de279cd3f238b7`, with unchanged source and tool manifests across captures (repo manifest SHA `c6edcbe528f8c9a73fd71876cd0ab31d9dbd271e905aab64a913a678dac25cdd`; tool manifest SHA `792d2fdbb86dfeef7dbdf5bc8a233521fe28844aad42cbf6d3a5a011d99c8244`).

- Exact 20-path Crystal format check passed. Its retained step result is `verification-20261017-01/runs/green-20261017T085841.556874Z/steps/format-check/step-result.json` (4,636 bytes, SHA-256 `7252ca95fbd6aeb38af04a21138d4425e48ad406c01b6a6ed62ec47365d6fde6`); it exited 0 with empty stdout and stderr.
- Focused 11-spec gate passed 156 examples with 0 failures/errors/pending. Step result: `verification-20261017-01/runs/green-20261017T085841.556874Z/steps/focused-specs/step-result.json` (4,179 bytes, SHA-256 `2606cefb308918a757997facc965ff23438aa56161752d5c20bd46c7c33cac1c`); stdout is 236 bytes, SHA-256 `4d2f6b9061cb2fef930f8528d54121e1b889064db026ad2abb2c5b28eeb52e12`. Its only stderr was the known 199-byte linker search-path warning, SHA-256 `0ea1331ee0496a6ddd3c7193705423e588e44bc9ec8d582ee42bca89da254677`.
- Full repository gate passed 168 spec files and 2,093 examples with 0 failures/errors/pending. Step result: `verification-20261017-01/runs/green-20261017T085900.008510Z/steps/full-spec-roster/step-result.json` (11,788 bytes, SHA-256 `ef6fcf3a26cc3826ed3bd4918965b84195a6a652f05909141daf69abc143f162`); stdout is 8,141 bytes, SHA-256 `803dd449cf1ffed06e77b84deddf89a790b9a68c39d3fc56a489d204afedf9a0`. Its only stderr was the same 199-byte linker warning. All streams reached EOF; children were reaped; no timeout or cap fired.
- The balanced comment-boundary RED used a valid one-child tree for `->(seed : Int32) { seed\n}` and tried to rebind it to same-width `{#seed\n}` while keeping LF and `}` visible. Before the fix, 156 examples had exactly one failure: the mutated tree was accepted. Step result `verification-20261017-01/runs/red-20261017T085750.833552Z/steps/focused-red/step-result.json` is 4,139 bytes, SHA-256 `a88c5a010702ad1bda0d3d840afd7fbc86033f17ec6dbd1097702a781f956fa0`; stdout is 749 bytes, SHA-256 `f161a391cc55f03609f65b05280aaadf171b8b7f144eabd23fd430706e6b179a`. The final shape guard rejects a line comment that consumes the child/brace boundary without a line break; controls with visible boundaries after LF/CRLF pass. This was a valid-tree source-rebinding attack, distinct from parsing the mutated source afresh.
- The unchanged product CLI probe at this captured state refused at the `{` after `options.pinned_profile.try`: `ParseFailure`, exit 1, diagnostic `same-line Proc literal body syntax is outside the SourceSpan slice` at bytes `[223,224)` (line 6, byte column 55). Its stdout SHA-256 is `2ca46613fc57c5588235a1f55426d1c423bf0865fced7f61eba04bb360df388a`; oracle receipt SHA-256 is `d3f79c54024f9dfdaf6b33e93c55fb395be3dc02782c005f4045e241ae1db0ef`. This is a historical barrier, cleared by the later brace-call-block slice below.

Root's source and adversary review returned `ROBUST` for the exercised parser, source-binding, owner, and comment-boundary contract. This verdict does not extend to native Proc execution, current-body v4 transport, full Crystal/stdlib compatibility, or S1/bootstrap.

### Current brace-call-block extension

The separately bounded implementation in [PROC_BODY_CALL_BLOCK_SDD.md](PROC_BODY_CALL_BLOCK_SDD.md)
admits one source-authenticated brace `CallWithBlock` as a complete Proc-body expression or the
complete RHS of a plain local assignment. Other call-block owners and body forms retain their
refusals. It passed the reviewed 25-path format check plus a one-path supplemental format check, the
13-spec focused roster (213 examples), and the 169-spec full roster (2,136 examples), all with zero
failures, errors, or pending examples. Root's adversary review returned `ROBUST` for this bounded
parser, binding, and owner integration.

The CLI probe after this extension cleared the earlier `{` refusal and reached the `begin` at
`bin/adamas-v2.cr:8`, bytes `[289,294)`. It returns `ParseFailure`, exit 1, with
`Begin/rescue assignment RHS requires a direct method-owned CallBlockBody statement`; native
compilation was not reached. The probe stdout SHA-256 is
`c08e02a467722ae2cbeab3bb6dd1567e2c9c7bcdd44effe996cad2fc0b281297`, receipt SHA-256 is
`ac98691b521863bdf2896d490286e743295b8c5a264f90e3abc1fd87d90d8768`. This is the current measured
parser/owner frontier, not a claim of CLI completion. The retained probe run is
`/opt/mldata_ssd/adamas-v2/nominal-body-statements-20261017-01/oracle-review-20261017-02/product-cli-probe-02/runs/product-cli-20261017T095521.507799Z/`.

### Bounded frontier: `do/end` Proc body delimiters

The Pin probe found six well-formed typed Proc bodies using `do ... end` that the prior parser refused: value, multiple statements, nested `begin/rescue`, same-line, newline-separated, and comment-separated bodies. The parser reuses `StatementBodyParser` with the existing `ProcBody` context, continuation, and Proc body/binding scopes. Typed parameter parsing remains single-line. Only the `do` form admits horizontal space, LF/CRLF, and terminated line comments between `)` and `do`; brace headers retain their horizontal-only rule.

`ProcLiteralBody` owns direct ordered statement refs and spans the complete
delimiters. The shape validator authenticates the exact, keyword-bounded `do`
and `end` tokens, then checks child spans and gaps strictly inside them. A
nested assignment-RHS conditional followed by an outer statement completes
under both `do/end` and braces; the outer `1` remains a root `NumberLiteral`.
A direct `If` statement in the Proc body remains Unsupported under both
delimiters. These cases separate delimiter ownership from the existing
statement-owner boundary. A do/end scope control confirms that Proc parameters
and locals are Vars inside the body, cease resolving as locals afterward, and
do not hide a captured outer local. Nested constructs must consume their own
terminators; a missing, mismatched, or same-width source-forged delimiter
cannot publish a tree. Implicit Proc rescue remains Unsupported in the
measured control; nested forms beyond these controls have no new support claim.

DoD: the pinned Proc body, binding, owner, and control-flow specs pass through `scripts/test.py` using Crystal 1.21.1 and an SSD temp root. Existing brace controls stay green; measured `do/end` bodies complete; nested terminators and an outer following statement retain ownership; malformed and forged delimiters are refused. This establishes only the parser/source-shape slice, not native Proc execution, full Crystal compatibility, or S1/bootstrap.

The isolated implementation run `runs/proc-focus-final-02/` under `/Volumes/Nata's Data/MLData/adamas-v2/proc-literal-do-end-impl-20261024-01/` records 198 examples, 0 failures, 0 errors, and 0 pending. `stdout.log` SHA-256 is `780a31db19791690c5a2e6fffd1ccc51bfc3d0bf35b5d14a2b18ea576d7c3457`; `stderr.log` SHA-256 is `b047db228fa5db0f1629ec4833e405f60bc3cf630954b7b80a93c4585da3acfc`.

Root independently repeated the nine-spec command on filtered `f568e2bd45be280b7d49fa8d88c2d52dea710db0` plus the four exact reviewed Crystal overlays: **198 examples, 0 failures/errors/pending**. The [focus receipt](</opt/mldata_ssd/adamas-v2/common-grammar-root-validation-20261024-01/runs/proc-focus-01/receipt.json>) has SHA-256 `49e865ac9fd177d13141fbc4c3a033a81e252eb58f8f8aadec6cb30be905c867`; the [four-file format receipt](</opt/mldata_ssd/adamas-v2/common-grammar-root-validation-20261024-01/proc-format-01/receipt.json>) has SHA-256 `f37736457a821ab65795fe2a0aa337d8bfea6ccaee81f74750f5f8291f013f0f`. Both used pinned Crystal 1.21.1, executable SHA-256 `0fbbf5525be2735361d085caddab74fb4bf81d64f76eb99d9d137ff106dcb3b8`. All 2,596 declared workspace inputs stayed unchanged during the focus run; owned process groups exited and runtime caches were removed. Root's delimiter, binding, malformed-source, and unchanged-brace review is **ROBUST within this parser slice**. This is focused regression evidence; the earlier 3,719-example full run predates these overlays. Refresh after parser, shape/owner validator, fixture, launcher, or pinned-toolchain changes.

## Explicit non-claims and decay

Native compilation deliberately returns `UnsupportedSyntax` with no executable/program, output destination, or staging artifacts; the existing scalar `42` control still succeeds. This does not provide Proc lowering, execution, inference, closure capture, type checking, or native semantics. The selected Pin observation and v4 structural reader do not establish parser/Pin parity or a full-source AST comparison, and they cover only the historical single-expression body. The latest product CLI source probe remains refused at `begin` `[289,294)` as described above. General Crystal/stdlib compatibility, LSP behavior, a current whole-source census, and bootstrap remain open.

The historical evidence is bound to its precommit source/spec/tool snapshots at HEAD `0113bf4c349ad919824adbec0938030d1280873a`. The ordered-body evidence is bound to a separate working-tree snapshot based on HEAD `7876c9dd8ea64097eaba70abc6de279cd3f238b7`; the brace-call-block evidence is bound to a separate working-tree snapshot based on HEAD `597ce1ac382af8a66d09d5b5ab7a9d5f2044e016`. These are not clean-commit receipts. Any relevant parser, validator, enum, fixture, toolchain, or gate change invalidates dependent evidence. Neither later parser slice extends the historical graph-v4 serializer artifact or establishes native Proc lowering. Full Crystal/stdlib compatibility, whole-source AST parity, semantics, and S1/bootstrap remain open.
