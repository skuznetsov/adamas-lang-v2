# Common `super` syntax

**Status: VERIFIED within the measured syntax-only scope.** This slice adds
syntax parsing only. It does not implement superclass lookup, argument
forwarding, dispatch, or execution.

## Contract

Use the existing `Call` node and common call-expression grammar for `super`.
Preserve its authored form: bare `super` is a childless `CallForm::Implicit`,
`super()` is `CallForm::ParenthesizedDirect`, and command arguments use
`CallForm::ImplicitArguments`; parenthesized positional, named, block, and
attached-block arguments retain their ordinary call children and source spans.
Admit the measured forms in the parser contexts where Crystal 1.21.1 accepts
them, including root, `self`, nested expressions, callbacks, and parameter
defaults. These are syntax facts, not proof that a superclass exists or that
bare `super` forwards runtime arguments.

Macro expression context keeps its separate name rule: Pin parses `{% super %}`
as `MacroExpression[Var["super"]]`, while `{% super() %}` and explicit macro
arguments produce `Call` nodes. Do not route the bare macro name through the
ordinary call path.

Every accepted `Call` remains source-authenticated against its exact name,
form, arguments, owning expression, and context. Reuse existing call and
revision facts; preserve tree-free refusal for malformed or unadmitted forms.
Keep native lowering fail-closed before resolver lookup. No new node, wire
schema, projection permission, or superclass-dispatch capability is implied.

## Verification

The pinned focused gate passed 93 examples; the unfiltered Adamas suite passed
4,667 examples with no failures, errors, or pending examples. The [focused
result](</opt/mldata_ssd/adamas-v2/common-super-focused-20261027-03/stdout.raw>)
and [suite result](</opt/mldata_ssd/adamas-v2/common-super-integrated-20261027-02/suite/logs/stdout.raw>)
cover call-form distinctions, context reuse, argument and block spans, and
source-ownership forgeries. The existing native guard remains fail-closed;
these parser checks do not establish native dispatch or execution. See the
[current parser capture](BOOTSTRAP_SDD.md#current-parser-capture-2026-10-27)
for the broader parse-only boundary. Any source or tool change requires these
checks to be rerun.
