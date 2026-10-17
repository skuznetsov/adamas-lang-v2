# Brace call blocks in typed Proc bodies

**Status: VERIFIED within the bounded parser, binding, owner, and regression scope below.** The
implementation was tested in a manifest-bound working tree based on commit
`597ce1ac382af8a66d09d5b5ab7a9d5f2044e016`. The reviewed RED captured 175 examples with 5
behavioral failures, 0 errors, and 0 pending; the final format, focused, and full repository gates
passed. Root's source and adversary review returned `ROBUST` within this scope.

## Trigger and evidence

The unchanged product entrypoint `bin/adamas-v2.cr` previously stopped at the `{` after
`options.pinned_profile.try`, bytes `[223,224)` on line 6. This slice admits that brace call block.
The current product-CLI probe advances to `begin` on line 8, bytes `[289,294)`, and returns
`ParseFailure`, exit 1, with `Begin/rescue assignment RHS requires a direct method-owned
CallBlockBody statement`. Native compilation was not reached; this is the next parser/owner frontier,
not a claim that the entrypoint now parses completely. The retained CLI stdout SHA-256 is
`c08e02a467722ae2cbeab3bb6dd1567e2c9c7bcdd44effe996cad2fc0b281297`, receipt SHA-256 is
`ac98691b521863bdf2896d490286e743295b8c5a264f90e3abc1fd87d90d8768`, and report SHA-256 is
`7b99b997098ff1db58dc96b4666a54a3ebdfd9d13964be0de9448e1fdefde9b3`.
The retained product-CLI run is
`/opt/mldata_ssd/adamas-v2/nominal-body-statements-20261017-01/oracle-review-20261017-02/product-cli-probe-02/runs/product-cli-20261017T095521.507799Z/`.

The root-audited S0 parser probe confirms `receiver.transform(seed, input) { |profile| profile + value }`
preserves ordered positional arguments, one block parameter, and an operator-expression body. The
unchanged CLI call `options.pinned_profile.try { |profile| ... }` exercises a receiver call with no
positional arguments. Proc and outer captures remain visible, the block parameter shadows inside
the block, and the prior binding is restored afterward. The unchanged CLI entrypoint parses under S0.
The retained probe report is under `/opt/mldata_ssd/adamas-v2/nominal-body-statements-20261017-01/oracle-review-20261017-02/s0-brace-call-block-probe-02/`
(stdout SHA-256 `9d534babc5d28788eb7adef1d54a1fc1854e4628d4fc65fb88f3e951220da77c`; receipt SHA-256
`0aaf03fc2c19f418eedd925bf4eb570a92ae05e63ce1e194a78042a5f07a6044`). This is parser evidence only,
not type, runtime, or bootstrap evidence.

## Admitted surface

A `CallWithBlock` may be the complete direct expression of one `ProcLiteralBody` statement, or the
complete RHS of one plain identifier `Assign` that is itself a direct Proc-body statement. No
operator, grouping node, conditional, or other wrapper may surround the call block. The assignment
target remains an ordinary local write slot and retains the ordered-body RHS-before-binding rule.

The callee must be an existing `Call` in `Receiver` or `ReceiverParenthesized` form. Existing
positional arguments and their current expression rules remain in force. Named, splat,
implicit-argument, and receiver-free direct-call forms are outside this bounded route. The brace block
has exactly one simple, untyped identifier parameter written as `|name|`. Its body is one
source-visible expression admitted by the bounded Proc-body expression family in
[PROC_LITERAL_SDD.md](PROC_LITERAL_SDD.md), with both braces and the expression on one physical
line. Covered body forms include literals, grouping, operators, generic application, casts,
predicates, and index reads, subject to the independent shape and owner validators.

Inside the block, the parameter is bound and shadows an outer or Proc binding. Captured Proc and
outer names retain their existing `Var`/implicit-`Call` classification. Leaving the block restores
the previous bindings, so its parameter does not leak. The enclosing Proc scope continues to restore
after the Proc literal. These rules apply to parse-time lexical classification only.

## Rejected surface and preserved routes

Return tree-free `Unsupported` for syntactically valid but excluded forms: zero or multiple block
parameters; typed, defaulted, suffixed, discard, or destructured parameters; multiline
brace/header/body; empty or multi-statement block bodies; any assignment, declaration, control/flow
form, nested Proc, nested block/call block, named or splat argument, unsupported expression, or
non-RHS assignment placement. A call block around an assignment is not admitted. Malformed
source/header syntax remains tree-free and keeps its existing `Rejected` or `Unsupported`
classification; it must not escape as raw `ArgumentError`.

Existing MethodBody `do`/`end` call blocks and the existing assignment-brace route inside
`CallBlockBody` keep their current admission and ownership rules. This implementation does not
generalize those routes or admit brace blocks in other owners. It does not claim type checking, execution,
native Proc support, full Crystal compatibility, or S1/bootstrap completion.

## Source ownership and parser seam

The Proc-body brace-call-block parser reuses `ExpressionParser` for the receiver call and the
already-admitted single block expression,
`BlockParameterParser.parse_after_brace` for the pipe header,
`ParseSession.with_call_block_binding_scope` for parameter shadowing/restoration, and the existing
`CallWithBlock` plus `Block` node shapes. Keep `StatementBodyParser` as the sole statement-list
parser; the brace block itself has one expression, not a second statement loop.

The parser records a narrowly scoped Proc-body attachment permission at the direct `ProcLiteralBody`
statement boundary and binds it to either that expression's origin or the exact plain-Assign RHS.
Dedicated Proc-body brace-call-block parser and owner-validator modules own this route. Do not loosen
`ParenthesizedBraceCallBlockOwnerValidator`'s existing route as a shortcut. The binding proof must
walk the `CallWithBlock` callee and positional arguments under the incoming Proc bindings, then walk
the block body under a copied binding map overlaid by the block parameter. For `->(input : Int32) { receiver.transform(fresh) { |fresh| fresh } }`, the call argument `fresh` is an implicit `Call`,
while the block-body `fresh` is a `Var`. A source-only walk would skip `Var` versus implicit-`Call`
authentication inside these children.

Before `Arena.finish`, the implementation source-authenticates the opening brace, single pipe
parameter and both pipe spans, exact call/callee form and positional argument refs, one body
expression, closing brace, child order, and one of the two permitted parent slots. A tree-free
`Unsupported` preflight handles valid-but-disallowed Proc-body call-block owners; malformed input
remains tree-free with its existing `Rejected` or `Unsupported` classification. The ordinary tree
validator retains the same owner proof so a forged or transplanted `CallWithBlock` cannot rely on the
transient parser permission. Malformed source input does not escape as raw `ArgumentError`.

## Falsifiers and definition of done

RED must distinguish direct expression from complete assignment-RHS placement; `Receiver` from
`ReceiverParenthesized`; positional argument order and its pre-block binding scope; Proc/outer
captures; block-parameter shadowing and restoration (including a block parameter that shadows the
still-Initializing plain-Assign target); and unchanged existing `do`/`end` and assignment-brace
controls. The same call-block form under `MethodBody` stays outside this Proc-specific route.
Negative cases must cover each rejected owner/header/body family. Begin from valid trees for
adversarial mutations: move the call block under a wrapper or non-Proc parent, swap call/block or
parameter/body refs, mutate brace/pipe/name spans, forge the callee argument as a `Var` named after
the block parameter, and transplant a valid block into an unauthorized slot. Each syntactically
valid excluded public parse must be tree-free `Unsupported`; malformed input must remain tree-free;
each valid-tree mutation must fail source ownership validation.

The reviewed format roster contained 25 paths and passed; a supplemental format check also passed for
`receiver_brace_postfix_control_owner_validator.cr`. The main format step-result SHA-256 is
`f48a1919e4cf9f06fb518354eea752b5d961db85aa0db841e4eb0fa849d11a13`; the supplemental result SHA-256
is `0348330590f144b513ba2be4bc2ea1ddd575f85448d8a1b1fe66188d2a915b5e`. The 13-spec focused roster
passed 213 examples, with 0 failures, errors, or pending examples. Its step-result SHA-256 is
`b116deccd6f8eba4ce5b73a5bdbe40f355f321e5bd2a4c2ea7b9f02e1839c328`, and stdout SHA-256 is
`216c5afbbf202da4e3441fadebb9f96e4eb1cd8991e1fc43410b59859f44dda3`. The full roster passed 169
specs / 2,136 examples, with 0 failures, errors, or pending examples; its result SHA-256 is
`f0d321a978e7151bf03f653b41b1d81fbf02aec0283e01edf83a4f93f610db61`, and stdout SHA-256 is
`da71de3b37d81352da1e28ed812ed6149830ddbb81de24f44f500d036a8ca1ed`. The focused and full spec
steps emitted only the known 199-byte linker search-path warning on stderr (SHA-256
`0ea1331ee0496a6ddd3c7193705423e588e44bc9ec8d582ee42bca89da254677`); the format checks had empty
stdout and stderr. Repository and tool input
manifests remained byte-identical (SHA-256 `f004ad092afd05bbb23312b9af9af6e2081c55f6d7e709670a82492daa3e81ed`
and `403de1711ee6929fb8bafd410248016496306f6bc893591fd7456c8cc83eed85`, respectively). The source,
spec, and CLI freeze covered 542 `.cr` entries. Run records are retained under
`/opt/mldata_ssd/adamas-v2/proc-body-call-block-20261017-01/verification-20261017-01/runs/`;
format/focused run `green-20261017T095231.586864Z`, full run `green-20261017T095246.741435Z`, and
supplemental format run `format-supplemental-20261017T095204.085455Z`.

The reviewed runner was `run_proc_body_call_block_verification_v2.py` (SHA-256
`ee2f60dc10df1bfd927061b5f28688c96aa31f2d2040b7af4afdeda07bde29a3`); its candidate roster file
`candidate_rosters_v2.json` has SHA-256
`5edffe52b467383b4254161b0da66810f75108d0c5450d9c4b5cc5f49b15becf`. The captured invocations used
`/opt/homebrew/Caskroom/miniconda/base/bin/python3.12 -I -B -S <runner> green focused` and
`/opt/homebrew/Caskroom/miniconda/base/bin/python3.12 -I -B -S <runner> green full`.

The post-green product-CLI probe cleared the previous `{` failure and observed the current `begin`
refusal recorded above. This bounded slice does not require whole-file parse completion or native
compilation. No manifest or packet field substitutes for behavioral output.

The evidence decays when relevant parser, owner, binding, spec/fixture, reviewed runner/roster, or
toolchain inputs change. The docs closure edits followed the implementation gates and did not change
the tested `src`, `spec`, or `bin` inputs. Refresh the affected focused and source-forgery checks;
rerun the full repository suite for parser changes, and run a fresh actual CLI probe when the
frontier changes.

## Risk and rollback

The main risk is widening generic `CallWithBlock` ownership while admitting one Proc-body
route. Keep the new owner fact specific to the direct Proc-body expression or complete plain-Assign
RHS, and retain the existing method and assignment-brace guards. If the focused or full gate exposes
bleed, revert only this frontier's attachment permission and owner/parser addition; commit
`597ce1ac382af8a66d09d5b5ab7a9d5f2044e016` remains the rollback point for the ordered-body base.
