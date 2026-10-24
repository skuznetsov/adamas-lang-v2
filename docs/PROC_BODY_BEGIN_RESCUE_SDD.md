# Begin/rescue in typed Proc assignment bodies

**Current candidate status: root-audited retry02 passed 3,746 examples with
zero failures, errors, or pending; the exact 22-file format check passed.** This
is verified within the bounded Proc binding/source-owner regression scope. See
the evidence in the [common exception SDD](COMMON_EXCEPTION_HANDLER_SDD.md#begin-as-a-common-expression-atom).
The earlier full-01 failure is historical; its stale expectations were corrected
in the retry. This does not establish general Proc support, native execution, or
bootstrap.

**Historical status: VERIFIED within the bounded Proc assignment-RHS parser, source/owner validation, ordered binding replay, and typed-refusal scope.** The focused/full gates and actual product-source probe were audited on the manifest-bound working tree based on `a7042f3fe5a9b6c211df04bdbdeeee07fd59b614`; this is not a committed implementation revision. Compatibility rollback is that base commit.

## Supersession note: Begin under common Proc expression parents (2026-10-24; retry02 passed)

The positional Proc routes below describe the earlier measured profile. The
current candidate uses the shared expression-parent owner traversal for the
measured Begin-in-Proc cases and retains Proc binding checks; it does not grant
arbitrary Proc ancestry or broaden every Proc form. The measured refusal
controls are Begin/handler on an OpAssign RHS and on an instance-variable
assignment RHS inside a typed Proc, a named-argument call in a rescue arm, and
the tested zero-parameter `-> {}` forms. One typed-Proc-inside-Method row is
also observed as Unsupported. A four-row Pin comparison accepted all four
Proc-placement sources: root-level ordinary and Begin bodies were Complete,
while the two method-body variants were Unsupported with the existing
`ProcLiteral is outside an admitted expression owner` diagnostic. This is the
current method-body Proc owner boundary, not a Begin-specific failure. These
are specific controls, not a general claim about every instance-variable
expression, rescue-arm call, or untyped Proc. An isolated P Focus-08 passed
159 examples on an earlier `14afd94`-based mirror; it is not an integrated root
focus. The integrated root retry02 passed 3,746 examples with zero
failures, errors, or pending, and the exact 22-file format check passed; see the
[common exception SDD](COMMON_EXCEPTION_HANDLER_SDD.md#begin-as-a-common-expression-atom)
for the manifest and receipts. The earlier full-01 failure remains historical,
with stale expectations corrected in the retry. The Proc delimiter result
remains scoped to its own measured do/end body cases.

## Historical trigger and claim boundary

At the earlier assignment-only checkpoint, the product-source parse passed
the former Begin/rescue assignment-RHS refusal for the
`source_provider = begin` Proc body, including its protected named-argument
`FileSourceProvider.new(...)` and typed rescue arm. At that snapshot, the product probe then returned `ParseFailure`,
`source suffix is outside the parser slice`, at `bin/adamas-v2.cr:26`, column 25, over
`[941,1465)`. The span starts at numeric literal `65_536_i64` in the `max_file_bytes` argument
inside `CompileSessionBudget.new`.
The generic diagnostic does not identify a narrower grammar cause. The probe exited 1 before native
compilation and produced no outputs, so this slice makes no claim that the whole entrypoint parses,
compiles, or runs.

## Measured S0 binding and expression facts

The pinned S0 parser probe established the scope behavior for this fixture family. A rescue binder
is unavailable in the protected expression unless it was already bound. Once introduced by a
rescue clause, it is a `Var` in that arm, remains visible in later arms and after `end`, and persists
through the remainder of the current Proc body. Rescue-only names do not escape the Proc. A later
arm's name is a `Call` before its clause and becomes a `Var` at that clause. Captured outer locals
remain `Var` inside the Proc.

A rescue binder may match the Proc parameter or the still-initializing plain assignment target. The
measured fresh-target fixture covers a first-arm binder: protected reads still obey fresh-local
self-initialization rules; the binder changes the target to bound before its arm, and the name is
`Var` after `end`. Existing-bound `x = x` remains legal; fresh `x = x` raises the parser's
self-initialization `SyntaxException`. These are parser AST/diagnostic facts, not type or runtime
evidence.

The required later-arm discriminator is `x = begin; 0; rescue first : Exception; 0; rescue x : Exception; x; end; x`;
the second binder should make `x` available in that arm and after `end`. A companion with an `x`
read in the first arm must refuse before the second binder is reached. This exact later-arm case is
source-derived, not part of the recorded S0 fixture; the focused RED/GREEN must exercise it.

The product source rescue body is `raise ProjectRootUnavailable.new("project root is missing or is not a directory")`.
It is an ordinary implicit-arguments `Call`; its argument is a parenthesized `new` Call on the
`ProjectRootUnavailable` Path. A separate S0 scope fixture uses `raise ProjectRootUnavailable.new(error)`
to measure rescue-binder visibility. Keep both on the ordinary Proc expression parser path and do
not special-case the spelling `raise`. The measured protected named call preserves its three named
arguments and their source order.

The S0 v2 report is `/Volumes/Nata's Data/MLData/adamas-v2/proc-body-begin-rescue-20261017-01/oracle-review-02/report.json` (SHA-256 `9ad16063dea235a4f51aadca3cc64bd92258c0830032aca044c48a8d23358eb9`); raw stdout is in `steps/s0-begin-rescue-v2/stdout.bin` (SHA-256 `4067ec3e2ea6c2639efd5d4251600d0a8d92114bcebb92200532bdeaf12133ba`). Pre/post input manifests match (SHA-256 `96b9e1126f494b13fc66f8b5687892d329efc7a5a568d42d0a63fda690759ddd`).

## Admitted route

Admit `BeginRescue` only as the complete RHS of one plain local `Assign` that is itself a direct
`ProcLiteralBody` child. The assignment target is a simple, source-owned local name. A direct
Proc-body Begin, nested or grouped Begin, Begin under any other expression or owner, and Begin in a
method or callback remain outside this route. Existing direct `MethodBody` and method-owned
`CallBlockBody` assignment entries retain their Return-only rescue bodies.

Reuse `BeginRescueParser`, its existing separator handling, Path type lists, and begin/end parsing.
A distinct immutable entry kind identifies this Proc assignment-RHS route. It selects the ordinary
bounded Proc-expression continuation for the protected expression and each rescue body; both legacy
entries continue selecting their Return continuation. The protected expression and rescue bodies
use the existing Proc expression family, including GenericApplication and IsAPredicate where their
own source/owner validators admit them. For this route, those validators may follow the exact Begin
protected-expression or RescueArm body edge from the shared owner result. Named arguments are
admitted only when the enclosing Begin/rescue has this exact owner proof; they are not generally
enabled in Proc bodies. GenericApplication or IsAPredicate inside a NamedArgument value remains
typed Unsupported in this slice because that additional edge needs an exact named-value owner proof.
Rescue arms have one simple named binder, one or more simple constant Path types separated by `|`,
and one ordinary Proc expression body. Else/ensure, nested Begin/rescue, extra arm statements, and
control-flow bodies remain excluded.

## Ownership and validation architecture

Keep the Proc structural-family check orthogonal to Begin source ownership. `ProcLiteralOwnershipValidator`
may recognize `Assign(Var, BeginRescue)` as a candidate body shape, then query the already-built
`BeginRescueOwnershipValidator` route result; it must not start another Begin inventory or validation
pass. `BeginRescueOwnershipValidator` is the sole authority for exact Begin/rescue route, source tokens,
assignment parent/slot, type list, arm body, and legacy Return-only restrictions. Thus no full-validator
cycle can form, and the Proc validator cannot grant Begin by ancestry alone.

Build one parent/slot and Begin-source inventory per parse/validation pass. The Begin owner produces
one immutable per-node route result, including exact Begin/RescueArm expression slots; pass that same
result to named-call ownership, Proc binding replay, GenericApplication ownership, and IsAPredicate
ownership rather than rebuilding the owner or rescanning the arena for each node. Those existing
expression owners may traverse the protected or arm-body edge only when the exact Begin route result
authenticates it; Proc ancestry alone grants nothing. They do not gain a generic NamedArgument edge.
The named-call check must prove
`FileSourceProvider.new(project_root: ..., workspace_id: ..., resolution_root_id: ...)` is the exact
protected child of this Proc-owned Begin. Moving the call, changing its parent slot, or transplanting
named-argument nodes invalidates the proof. Named argument values still undergo ordered
lexical-binding validation.

The first focused run exposed a discovery gap before that owner check: the product protected call is
at top level inside a Proc, while `NamedCallArgumentsSourceIndex` normally indexes parenthesized
calls only inside lexical method ranges. Its candidate input therefore includes exact spans from
direct `BeginRescue` child-0 `Call` edges in the candidate tree. The source walk independently
reconstructs the call and records it only when both its closing-paren byte and full receiver/name/
parentheses span match a candidate. These hints locate source facts only; they do not admit named
arguments or authorize an owner. The Begin owner still authenticates the complete Begin/Assign/Proc
parent and slot route, exact protected child, source-owned call fact, and every named occurrence;
Proc-family ownership, source-index completeness, ordered binding replay, and completed-tree
validation remain fail-closed. Ordinary named calls without such an exact protected-call candidate
remain Unsupported outside their existing method route. Pass the arena candidate list once per
parse/validation pass; do not rescan it or relex per named occurrence.

`BeginRescueShapeValidator` checks structural shape only. The route-aware Begin owner supplies the
authority for ordinary rescue bodies on the new route and continues requiring `Return` on the old
routes; a forged non-Return body under either legacy owner must fail completed-tree validation.
`ProcLiteralBodyBindingValidator` handles Begin/rescue as an ordered event sequence, never generic
child descent: evaluate the protected expression with the incoming binding state while a fresh
assignment target is `Initializing`; bind each rescue name immediately before its own arm body and
retain it through later arms and the Proc tail; after the RHS finishes, mark the assignment target
`Bound`. Thus a same-name binder can shadow an initializing target for its own arm, but a read in an
earlier arm cannot borrow a later binder. The later-arm discriminator above must establish that
transition explicitly. Proc scope restoration remains in force when the Proc body ends. This replay
must authenticate both Var and implicit-Call classifications in each expression, including named
argument values, rather than merely walking source references.

Prepublication parsing returns typed, tree-free `Unsupported` for syntactically valid excluded
owners or families before `Arena.finish`. Malformed syntax remains tree-free `Rejected` or
`Unsupported`; no raw validation exception escapes. Completed forged trees fail with `ArgumentError`.

## Historical refusal boundary and rollback

At that earlier profile, tested refusals included direct Proc-body Begin; Begin outside the
complete plain-local assignment RHS; nested or wrapped Begin; named arguments outside the exact
protected-call owner; rescue bodies outside the ordinary Proc expression family; and unsupported
binder, type, clause, or separator forms. Preserve
postfix-return and callback ownership checks. No ambient MethodBody grant or semantic, native, wire,
execution, or S1 capability is implied.

Rollback this feature as one unit to `a7042f3fe5a9b6c211df04bdbdeeee07fd59b614`; preserve the
existing Return-only Begin/rescue routes and unrelated changes.

## Falsifiers and definition of done

The strongest falsifier is a non-Return RescueArm accepted under an existing MethodBody/CallBlock
owner, or the product named call admitted without the same exact Proc Begin proof. Also attack the
Initializing target in the protected expression, same-name rescue shadowing, arm-to-arm scope
order, Proc-scope restoration, source-byte mutation, moved parent slots, forged Var/implicit-Call
classifications, reordered arm refs, changed type lists, and separator/span shifts. Verify that
GenericApplication and IsAPredicate under direct protected/arm expression edges are admitted only
with the exact Begin route, while either under a NamedArgument value remains a tree-free typed
refusal. A source-faithful rebuild must pass; corresponding forged trees must fail.

The focused roster is `spec/frontend/proc_body_begin_rescue_spec.cr`,
`spec/frontend/begin_rescue_expression_spec.cr`, `spec/frontend/begin_rescue_ownership_spec.cr`,
`spec/frontend/proc_body_statement_spec.cr`, `spec/frontend/proc_body_call_block_spec.cr`,
`spec/frontend/named_call_arguments_spec.cr`, `spec/frontend/named_call_arguments_ownership_spec.cr`,
`spec/frontend/named_call_arguments_call_block_spec.cr`,
`spec/frontend/named_call_arguments_call_block_profile_matrix_spec.cr`, and
`spec/frontend/named_call_arguments_source_index_loop_transfer_spec.cr`,
`spec/frontend/generic_receiver_method_type_owner_guard_spec.cr`,
`spec/frontend/is_a_predicate_spec.cr`, and `spec/frontend/is_a_predicate_shape_spec.cr`.

The first focused candidate capture identified a source-index discovery gap: the named protected call
was not indexed because its Proc has no lexical method range. The exact-span candidate seam is in
`src/adamas_v2/frontend/named_call_arguments_source_index.cr`; it locates possible protected calls
without granting owner authority.

The reviewed verification runner is
`/opt/mldata_ssd/adamas-v2/proc-body-begin-rescue-20261017-01/verification-01/run_proc_body_begin_rescue_verification_v2.py`
(SHA-256 `257b94e54de4fb77cee25edc15ef7f261add7f318de7f2874d6988b4dcd62017`); its roster is
`candidate_rosters_v2.json` (SHA-256 `5fa4d81ec8f525824fe0446c2c400f0aea077020744e0584e40f1b61f620b499`).
The exact invocations were:

```sh
/opt/homebrew/Caskroom/miniconda/base/bin/python3.12 -I -B -S /opt/mldata_ssd/adamas-v2/proc-body-begin-rescue-20261017-01/verification-01/run_proc_body_begin_rescue_verification_v2.py green focused
/opt/homebrew/Caskroom/miniconda/base/bin/python3.12 -I -B -S /opt/mldata_ssd/adamas-v2/proc-body-begin-rescue-20261017-01/verification-01/run_proc_body_begin_rescue_verification_v2.py green full
```

`green focused` includes the pinned format check and passed 13 focused specs / 229 examples with
zero failures, errors, or pending. `green full` runs the full roster alone and passed 170 specs /
2,148 examples with zero failures, errors, or pending in the full Crystal spec suite. The full
capture was run `green-20261017T105236.996866Z` (step-result SHA-256
`c53b32594775eba22e66dc846337f727de7d1db960a1cefa409bd60095bb3757`); focused capture
`green-20261017T105226.904017Z` passed format (receipt
`c8d6cb903b22d226e9f3e2a92885b80d2745ec3c22e5db4ba3a0dd74d9846bf4`) and focus (receipt
`2790a65c628aafc5c7a10d18d4a667912fe89403041e4950957f686fedec0445`). Root verified the 544
repository and 7 tool inputs were byte-identical before, after, and at audit. These captures were
based on the manifest-bound working tree at the base HEAD above. Documentation closure edits did
not change tested source/spec/bin inputs.

The separate actual product-source probe was invoked with:

```sh
/opt/homebrew/Caskroom/miniconda/base/bin/python3.12 -I -B -S /opt/mldata_ssd/adamas-v2/proc-body-begin-rescue-20261017-01/oracle-review-01/product-cli-probe/run_product_cli_probe.py
```

The child command was:

```sh
"/Volumes/Nata's Data/MLData/adamas-v2/cache-20261016-8a16db57/oracle/crystal-73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/source/.build/crystal" run bin/adamas-v2.cr -- --project-root /Users/sergey/Projects/Adamas/adamas_v2 --source bin/adamas-v2.cr --output-dir "/Volumes/Nata's Data/MLData/adamas-v2/proc-body-begin-rescue-20261017-01/oracle-review-01/product-cli-probe/runs/product-cli-20261017T105529.395538Z/native-output" --toolchain-manifest /Users/sergey/Projects/Adamas/adamas_v2/tools/native/toolchain-manifest.json --target aarch64-apple-darwin25.6.0 --mode debug
```

The observed result is in
`/opt/mldata_ssd/adamas-v2/proc-body-begin-rescue-20261017-01/oracle-review-01/product-cli-probe/runs/product-cli-20261017T105529.395538Z/reports/product-cli-result.json`
(SHA-256 `d18b9f827b2d2577b170974a9ba2b26dfec3c8b18d75e6cfd1dbadb55f99e1c6`) and its step receipt
(SHA-256 `2aa3263a71571792bca6f0f0649fd8f95fe86ddfd98b64cab7eeef7570c0eb7d`). Root's adversary
verdict is ROBUST within this bounded parser/owner/binding/refusal slice only. No semantic, native,
wire, whole-source compatibility, or S1/bootstrap support is established.

Parser, owner, binding, or source-index changes invalidate the focused and full captures; refresh
both before restoring this verification claim. Changes to the product entrypoint or parser frontier
also invalidate the actual CLI observation and require a fresh product probe. Runner, roster, or
toolchain changes require fresh captures pinned to the changed inputs. Keep any new bounded capture
and scratch under `/opt/mldata_ssd/adamas-v2/proc-body-begin-rescue-20261017-01/`.

## Expected implementation paths

`src/adamas_v2/frontend/parser.cr`, `parser_types.cr`, `begin_rescue_parser.cr`,
`begin_rescue_body_parser.cr`, `begin_rescue_shape_validator.cr`,
`begin_rescue_ownership_validator.cr`, `proc_literal_ownership_validator.cr`,
`proc_literal_body_binding_validator.cr`, `named_call_arguments_source_index.cr`,
`named_call_arguments_call_block_owner_validator.cr`,
`named_call_arguments_owner_validator.cr`, `generic_application_ownership_validator.cr`,
`is_a_predicate_ownership_validator.cr`, `parse_session.cr`, and `syntax_tree_validator.cr`.
Add another path only if RED identifies a concrete seam that these owners cannot express.
