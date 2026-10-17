# Nominal-Body Statements SDD

Document status: VERIFIED within the declared parser/ownership/typed-guard and existing Project HIR refusal scope; focused, full tracked-spec, and exact formatter gates passed.
Current frontier: ordinary local statements in module, class, and struct bodies.
Bounded context: parser admission, syntax-tree source/binding validation, and the existing Project HIR refusal boundary.

## Admitted surface

The parser may admit direct nominal-body ordinary expressions produced by the
existing expression parser when their root is an ordinary expression form:
source-owned `Var` and `Call` names, scalar literals, parenthesized expressions
and direct calls, arithmetic/comparison operator calls, and `Not`. A direct
plain local assignment is admitted when it has one source-owned identifier
target and an admitted expression RHS. Nested ordinary expressions use the
same name-binding rules as a direct read. A fresh `x = x` remains Rejected with
`SelfInitialization`; `x = 1; x = x` is a bound reassignment and remains valid.

Nominal bodies, nested classes/modules, and reopened modules share the parser's
lexical local-binding state in source order. A method definition is an
isolation boundary: its defaults and body do not inherit nominal locals, its
parameters and locals do not escape, and existing method validators retain
authority over that subtree. The binding walk covers newly admitted ordinary
nominal expressions and mirrors binding side effects already produced by
untyped assignment arguments in `NominalProperty` commands. It skips
declaration write slots and checks expression initializers where they share
the nominal local scope. Property declaration targets are not reads; typed
property targets and bare property names do not bind a local. Suffix-spelled
Property names remain typed Unsupported because the existing Property owner
accepts only unsuffixed identifier spans. Plain class-variable assignment RHSs
use the existing fresh empty-binding parser
scope and are checked in an empty binding scope. Class-variable `OpAssign`
retains its existing RHS scope rule. Root assignments and transparent root
control/expression containers seed only the lexical names visible to later
nominal declarations; their unrelated reads and RHSs are not revalidated by
this slice.

The `property` and `getter` spellings remain ordinary identifiers outside
their command forms. A bare unbound `property` is a childless implicit `Call`,
and `property(cache)` is an ordinary `ParenthesizedDirect` call; these forms
must not be reclassified as nominal declarations. A local assignment such as
`property = value` or `getter = value` takes the ordinary assignment route,
and a later bare read of that bound name is a `Var`. Command dispatch remains
available when `property` or `getter` is followed by identifier arguments;
those commands retain their existing call forms.

## Rejected surface

`require` remains Rejected by the existing nominal-body pre-handler with the
message `require is not allowed in a nominal declaration body`. Control-flow
roots (`if`, `unless`, `while`, `return`, `break`, and `next`), `OpAssign`,
typed local declarations, proc literals, and call blocks remain Unsupported
until their owner and scope rules receive a separate slice. These cases must
produce a typed parse result before a tree is published; a shape-validation
`ArgumentError` is a failure, not an alternate rejection mechanism.

Property, getter, class-variable, instance-variable declaration, constant,
type-alias, method, and visibility routes retain their existing dispatch and
ownership rules. This slice does not claim that the real command assignment
RHS or CLI completes; those remain independent parser frontiers.

## Validation law

One ordered walk over the validated tree authenticates source-owned local
names and the binding transition sequence. A bound local read must be `Var`;
an unbound bare name must remain a childless implicit `Call`; an assignment RHS
is checked before its target becomes bound. The walk enters nested nominal
bodies inline, carries state across their close and reopen, and skips method
subtrees. It uses sealed child order, parent references, node/name spans, and
the existing source layout; it does not reparse or rescan all source bytes per
occurrence.

## Falsifier roster

- Sequential assignment, reassignment, direct read, and nested expression
  reads complete with source-owned `Var` nodes.
- Fresh self-initialization rejects before exposing a tree; bound
  self-reassignment completes.
- Nested and reopened nominal scopes preserve the measured lexical binding
  sequence; method defaults/body do not inherit or export nominal locals.
- Ordinary literals, grouping, parenthesized calls, arithmetic/comparison,
  `Not`, and an unbound implicit call remain in the admitted frontier.
- Local `property`/`getter` collisions classify by binding while command forms
  retain their established call forms.
- An untyped assignment property argument binds its target for subsequent
  nominal reads; a pre-bound name in its initializer remains a read, while
  typed property targets and getter targets do not create local bindings.
- A fresh untyped property assignment rejects self-initialization; suffix
  Property names remain typed Unsupported before a tree is published.
- The pre-bound untyped-property reassignment case preserves the existing
  shared assignment-state behavior; this SDD does not claim a separate
  pinned-S0 probe for that case.
- Plain class-variable assignment RHSs resolve names with an empty binding
  scope, while the existing class-variable `OpAssign` route remains unchanged.
- Locals introduced in root control expressions can be read from later
  nominal declarations without widening direct nominal control-flow syntax.
- The admitted local assignment and read surface also applies to struct bodies.
- Source-valid `Var`/implicit-`Call` flips in a valid tree are rejected by the
  binding/source ownership validator.
- A forged unbound implicit call for the name currently being initialized is
  rejected, while explicit `name()` remains a call and bound reassignment is
  valid.
- Guarded control/owner-sensitive syntax is Unsupported; `require` remains
  Rejected with its existing issue; no case may escape as `ArgumentError`.
- A nominal-body local assignment parses Complete but remains outside the
  current Project HIR call-binding shape and is rejected there.

## Implementation seal

Source paths: `src/adamas_v2.cr`,
`src/adamas_v2/frontend/nominal_member_parser.cr`,
`src/adamas_v2/frontend/property_member_parser.cr`,
`src/adamas_v2/frontend/nominal_body_binding_validator.cr`,
`src/adamas_v2/frontend/syntax_node_declaration_validator.cr`, and
`src/adamas_v2/frontend/syntax_tree_validator.cr`.

Focused specs: `spec/frontend/nominal_body_statement_spec.cr`,
`spec/semantic/project_hir/project_hir_call_binding_spec.cr`,
`spec/frontend/nominal_constant_member_spec.cr`,
`spec/frontend/nominal_declarations_spec.cr`,
`spec/frontend/property_nominal_member_binding_spec.cr`, and
`spec/frontend/property_nominal_member_spec.cr`.

Seal order: audited RED receipt, production implementation, exact formatter
check and focused parser/consumer refusal checks, then the full tracked
Crystal spec suite, followed by evidence and feature/landmark ledger updates. Focused verification
passed 162 examples; the exact 12-path formatter check passed; and the full
167-path tracked Crystal spec roster passed 2,023 examples, with zero failures,
errors, or pending. Root adversary review returned ROBUST within the declared
parser/ownership/typed-guard and existing Project HIR refusal scope. The tested
SDD content SHA256 was `10b92bef584d3f61d958d2f1174374ab02b4905c7ef0501c91afac46f9822884`;
this verification/status addition is a documentation-only closure delta. The
compiler entrypoint source row in `bin/adamas-v2.cr` remains Unsupported at its
richer command RHS; the CLI parses `options.source`. Residual risk is scope
compatibility beyond the pinned and explicit ordinary-expression controls; any
unmeasured expression family stays Unsupported. No semantics, native lowering,
wire support, general Crystal compatibility, or S0–S3 bootstrap claim follows.
