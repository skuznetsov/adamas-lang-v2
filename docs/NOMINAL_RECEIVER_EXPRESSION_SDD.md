# Nominal receiver expressions

**Status: VERIFIED within recursive nominal-expression syntax and preserved-guard scope.** The 19-example focused gate, six-path formatter, 74-example combined focus, and 174-spec / 2,208-example full suite passed. Root review is ROBUST within that scope. The unchanged CLI still refuses; S1 is not established.

## Problem and boundary

Before this slice, the nominal-body ordinary-expression walker in `NominalMemberParser` admitted
implicit, direct-parenthesized, and operator calls, plus a bounded set of
literal and grouping nodes. It refused nested receiver-parenthesized calls
and `Path` values. The unchanged `bin/adamas-v2.cr` therefore stopped at
`exit(command.run(ARGV, STDOUT, STDERR))`, even though the pinned Crystal
parser accepts that form. This slice closes that ordinary expression gap; it
does not establish type checking, method resolution, native lowering, or
bootstrap readiness.

The previously guarded variable-receiver assignment case is superseded only
inside this ordinary nominal-body expression corridor. The existing
root-level relative-`Path` receiver-call assignment fast route remains intact,
including its admitted named typed-Proc case.

## Admitted

- Recursively nested `ReceiverParenthesized` calls in nominal-body ordinary
  expressions, using the existing call parser and shape/layout validators.
- Variable receivers and relative `Path` receivers, including a call nested
  as another call's receiver when its receiver expression is itself admitted.
- Relative `Path` values as expression atoms, including call arguments such
  as `ARGV`, `STDOUT`, and `STDERR`. Their `PathSegment` children remain
  validated as part of the `Path` node rather than walked as standalone
  expressions.
- A bound-local receiver after initialization and ordinary reassignment. The
  `NominalBodyBindingValidator` remains authoritative for local state and
  source-backed `Var` versus implicit-`Call` classification.
- Existing ordinary receiver forms, including parenthesized and implicit
  calls, when they are already admitted by the ordinary expression walk. An
  unbound identifier may remain an implicit method call under the existing
  lexical classification; this slice does not force it into a local.

The path admission must explicitly require `path_is_absolute == false`.
Existing tree shape, call layout, source ownership, and local-binding
validators remain authoritative; the parser walk is only an admission gate.

## Rejected and guard-only

- Absolute `Path` atoms encountered by the recursive ordinary-expression
  walk, unsupported call forms, and malformed or source-forged
  receiver/name/path spans remain rejected or unsupported without publishing
  a partial tree. The existing root Path-call assignment shortcut retains
  its own admission and validation route, including its existing named
  typed-Proc behavior.
- A source-classified `Var` read before initialization remains rejected by the
  existing binding validator. A first assignment whose RHS reads its own
  target remains `SelfInitialization`. An unbound identifier classified as
  an implicit call keeps its existing method-call behavior; valid implicit
  and receiver-call forms are not rejected merely because no local binding
  exists.
- A same-span mutation from a bound receiver `Var` to an implicit `Call` must
  fail with the existing bound-local classification diagnostic.
- Named Proc arguments and attached blocks remain outside recursive ordinary
  expression admission, including with a variable receiver. The existing
  exact root Path-call assignment owner remains the only named typed-Proc
  corridor; the recursive walker does not alter that shortcut's separate
  admission policy.
- Path receiver calls as nominal expression statements remain on the existing
  invalid-assignment-target route. Nonparenthesized receiver-call syntax is
  not widened by this slice.

Parser completion means syntax admission only. Semantic and native refusals
remain guard-only and are not evidence of execution support.

## Implementation and falsifiers

Change the recursive admission walk in `src/adamas_v2/frontend/nominal_member_parser.cr`
after the focused RED in `spec/frontend/nominal_receiver_expression_spec.cr`
(6 examples, 5 failures, 0 errors; all failures stop at the existing nominal
expression admission gate).
Update the old variable-receiver refusal row in
`spec/frontend/nominal_receiver_call_assignment_spec.cr` to assert its newly
admitted behavior; preserve its attached-block, Proc-body, and expression-
statement controls. Keep all binding, source-span, call-layout, and owner
validators unchanged.

The focused discriminator is the CLI-shaped module body:

```crystal
module M
  command = Factory.new()
  exit(command.run(ARGV, STDOUT, STDERR))
end
```

It must produce a complete tree with a bound `Var` receiver and three
source-authentic relative `Path` arguments. Controls must retain the existing
root Path-call assignment behavior, admit already-supported call receivers,
permit reassignment after initialization, reject first-assignment self-read,
reject absolute Path admission, preserve the named-Proc/attached-block guards,
and reject a forged bound receiver `Var`→implicit-`Call` mutation with the
exact binding diagnostic.

DoD for this local implementation is formatting the three changed Crystal
files and running the two focused specs with the pinned S0 toolchain and
external temporary/cache directories. Those checks passed: 19 examples, no
failures or errors. The adversary check is the forged local-classification
mutation and the absolute-path and Proc/block neighboring cases. The final
unchanged-CLI observation is recorded below; another refusal does not enlarge
this slice automatically.

## Final evidence and return frontier

At base HEAD `8d39d0018545ff246d6458d3ba356edf323c7133` plus this slice and the
concurrent captured-closure HIR slice, the pinned Crystal 1.21.1 gates passed:
six exact format paths, 74 combined focused examples, and the literal roster of
174 spec files with 2,208 examples, zero failures, errors, or pending. The
declared 552 source/test/config inputs and seven tool rows remained stable;
this roster is a declared superset, not a complete process-read closure.
Root checked the implementation, bound-local mutation and absolute-path
falsifiers, frozen product/spec bytes, literal full-suite roster, and raw
results. Relevant receipts are the [combined focus](</opt/mldata_ssd/adamas-v2/closure-verification-20261018-01/runs/green-20261018T010354.599067Z/steps/focused-spec/step-result.json>)
and [full suite](</opt/mldata_ssd/adamas-v2/closure-verification-20261018-01/runs/green-20261018T010410.973492Z/steps/full-spec/step-result.json>)
(full receipt SHA-256 `677ff8564e9b259b3269949e5e77f48827089ae12eaee95c7912019f3f9d5131`).

The unchanged actual CLI exited naturally with status 1 and
`ProcLiteral is outside an admitted expression owner` at `bin/adamas-v2.cr`
bytes `[131,133)`: the `->` callback in `CompileCommand.new(compile: ->(...))`.
The former ordinary-expression admission stop at `[1426,1459)` is passed, but
whole-tree owner validation exposes this earlier source position. This is
not whole-CLI parse success or execution of the nested receiver call. No native
output directory was created. See the [CLI receipt](</opt/mldata_ssd/adamas-v2/closure-verification-20261018-01/runs/product-cli-20261018T010704.539839Z/steps/product-cli/step-result.json>)
and [raw refusal](</opt/mldata_ssd/adamas-v2/closure-verification-20261018-01/runs/product-cli-20261018T010704.539839Z/steps/product-cli/stdout.bin>).
A preliminary CLI attempt failed pre-spawn because its runner roster omitted
the consumed target/mode fields; it launched no CLI child. Only those harness
fields were repaired before the recorded capture; product inputs did not change.

Next investigate the concrete callback owner rejection before widening syntax.
Changes to this parser, its validators, source/spec inputs, or pinned toolchain
decay the corresponding evidence and require affected gates to be refreshed.
Rollback is the parser admission change and its two focused specs; preserve
unrelated work. Call semantics, native execution, Pin AST parity, complete
Crystal compatibility, and the S0 → S1 → S2 → S3 chain remain open.
