# Operator-method syntax frontier

**Status:** The shared scanner and method-name rule admit `===` as the 19th
spelling. Measured method-header parsing and generic static-index adoption are
verified within the boundaries below. The separate receiver-free Self-parameter
slice remains bounded by its [existing evidence packet](../.landmark/evidence/operator-method-syntax.json).
This does not add operator-expression semantics, method invocation, full
Crystal compatibility, or bootstrap capability.

## Current boundary

`MethodDefinitionNameGrammar` maps `==`, `!=`, `<`, `<=`, `>`, `>=`, `<<`,
`>>`, `+`, `-`, `*`, `&`, `|`, `^`, `~`, `//`, `&+`, `&-`, and `===` to exact
lexer token kinds. `MethodParser` and callable validation admit `===` in
measured method-definition routes; the shared table covers `MethodDef` and
`AbstractMethodDef`. Expression parsing and operator-call validation have no
`===` production and remain fail-closed.

Pin 1.21.1 accepts bare `==`, bare `===`, `==()`, and `===()`; the final
candidate completes all four. Pin probes inspected `Def.name`,
`name_location`, receiver, argument, and return fields on three routes, while
candidate specs assert tree kind, exact names/spans, and owner composition.
These checks do not refresh the full ordered SourceSpan-wire Pin AST projection
for the new spelling. The current parse-only source frontier is pinned
`src/set.cr` bytes [9751,9765), line 409 (`def_hash @hash`); see the
[current parser capture](BOOTSTRAP_SDD.md#current-parser-capture-2026-10-25).

## Admission and guards

The exact single-token name is admitted through the shared table while existing
signature/body productions and full name span remain authoritative. The lexical
token was appended to preserve existing enum ordinals. A source-index spec
confirms that the generic `NominalStaticMethodIndex` publishes the measured
`def self.===(value : Int32) : Int32` as `Built` with exact typed source facts.
This does not prove operator call resolution, invocation, or native execution.

All 18 existing spellings remain unchanged. `/` stays outside the rule while
the scanner has no Slash token. Bracket-sequence names, pseudo/compound
assignment names, and other unmeasured operator spellings remain unsupported.
The earlier receiver-free Self-parameter boundary remains: exact `self` as one
restriction child in the validated nominal MethodDef parameter route only;
receiver-qualified Path parameters remain supported, while
receiver-qualified `SelfType` parameters, receiver-free Self results, top-level
FunctionDef roles, and other SelfType owners remain unsupported.

## Falsifier and rollback

The combined four-spec focused gate passed 154 examples with zero failures,
errors, or pending examples. The final candidate contrast and focused evidence
are recorded at [candidate header probe](</opt/mldata_ssd/adamas-v2/method-name-eqeqeq-20261025-91ba869/final-rerun/candidate-bare.stdout.raw>),
[Pin header probe](</opt/mldata_ssd/adamas-v2/method-name-eqeqeq-20261025-91ba869/pin-bare.stdout.raw>),
and [focused suite](</opt/mldata_ssd/adamas-v2/method-name-eqeqeq-20261025-91ba869/final-rerun-02/focused.stdout.raw>).
Canonical full-suite and capture results are maintained in the
[current parser capture](BOOTSTRAP_SDD.md#current-parser-capture-2026-10-25).
Keep expression-position `===` unsupported, retain the 18-name controls,
reject other unsupported operator runs, and preserve token ordinals. Pin syntax
acceptance and a generic index fact do not establish call semantics.

Rollback is limited to this SDD, associated tests, and the `===` lexical token,
source inventory, scanner, and shared method-name table changes. No general
operator-expression or consumer change is part of this slice.
