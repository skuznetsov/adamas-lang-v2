# Proc literal syntax slice

**Status: VERIFIED within the scope below; implementation and evidence are precommit.** The tested working tree was based on HEAD `0113bf4c349ad919824adbec0938030d1280873a`. The relevant gate inputs remained stable during each run. The full Crystal 1.21.1 → S1 → S2 → S3 bootstrap goal remains active; S1 has not been established.

## Admitted syntax and boundary

This slice parses a bounded raw Proc literal for existing parser callback sites. Examples include:

```crystal
->(value : Int32) { value }
->(x:Int32, y : Int32) { x + y }
```

The arrow may be followed immediately by `(` or by horizontal whitespace. A literal has at least one unique ordinary parameter, each restricted to `Path` or one `NilableType(Path)`. Spacing before the colon is optional; zero or more spaces or tabs after it are accepted. Defaults, ivars, splat/block parameters, trailing commas, comments or line breaks in the header, generic/function-pointer restrictions, and nested Proc literals are outside the slice.

The body is a same-line expression. It may be a declared parameter `Var`, a supported integer `NumberLiteral`, a recursive binary `+` tree over those leaves, or one named `ParenthesizedDirect` call at the body root whose arguments are exactly all declared parameter Vars in declaration order. A forwarding call cannot be nested under arithmetic, use a receiver, or omit, reorder, duplicate, or add arguments. Other expressions and call-block/block ancestry are refused before tree publication. The parser does not type-check whether the body result matches the parameter restriction.

The literal owns four append-only node kinds: `ProcLiteral`, `ProcLiteralArrow`, `ProcLiteralParameter`, and `ProcLiteralBody`. Its ordered children are the exact arrow, one or more typed parameters, and the body. Shape and ownership validators check source spans, punctuation, metadata, references, reachability, parent slots, and the source-authenticated owner route independently of the parser grant.

Admitted owner routes are the root expression, a direct child of root `Expressions`, a source-authenticated receiver-free nominal `MethodBody` (directly or through its sole `Expressions` wrapper), a `ParenthesizedDirect` call argument, or a `ReceiverParenthesized` argument after receiver slot zero. Nested Proc, `Block` or `CallWithBlock` ancestry, receiver slot zero, implicit-argument calls, and grouped/wrapped routes are refused as `Unsupported` with no tree.

`ParseSession#with_proc_literal_binding_scope` saves the actual outer binding map, parses under a copy with Proc parameters marked `Bound`, and restores the original map in `ensure`. The API probe forces an exception and checks restoration of prior `Bound`, prior `Initializing`, and absent entries, plus unchanged call-block depth. Separately, the public Proc positives exercise parameter reads, while source inspection confirms the parser invokes the body callback inside that scope. The API probe alone does not prove arbitrary callback behavior.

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

## Explicit non-claims and decay

Native compilation deliberately returns `UnsupportedSyntax` with no executable/program, output destination, or staging artifacts; the existing scalar `42` control still succeeds. This does not provide Proc lowering, execution, inference, closure capture, type checking, or native semantics. The selected Pin observation and v4 structural reader do not establish parser/Pin parity or a full-source AST comparison. General Crystal/stdlib compatibility, LSP behavior, a current whole-source census, and bootstrap remain open.

The evidence is bound to the precommit source/spec/tool snapshots recorded by each gate and to base HEAD `0113bf4c349ad919824adbec0938030d1280873a`; it is not a clean-commit receipt. Any relevant parser, validator, enum, schema/map, serializer, fixture, toolchain, or gate change invalidates dependent evidence. The next sequence is tooling implementation and its commit, followed by a new clean-HEAD source census, v4 view, capture, and replay. Do not reuse the precommit results as evidence for that later state.
