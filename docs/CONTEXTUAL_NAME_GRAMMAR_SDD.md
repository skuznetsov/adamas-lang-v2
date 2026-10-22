# Contextual Name Grammar SDD

Status: VERIFIED within the measured parser, selected AST projection,
source-capture, format, and regression scope. The broader Crystal/stdlib and
S0 → S1 → S2 → S3 goals remain IN_PROGRESS.

The operator-named contextual-parameter mismatch was repaired without widening
the role boundary. [operator-composition-red-01](</opt/mldata_ssd/adamas-v2/contextual-name-gates-20261022-01/operator-composition-red-01/result.json>) recorded the new regression before the fix: 21 examples, zero failures, one error, exit 1 (SHA-256 `703b246cbdb02eb8469c0cf21eeabef09bb02aaad76472fcfcf40563b64255ba`).
The final operator × contextual-parameter adversary covers 24 combinations in
one example.

Focused-07 passed 162 examples with zero failures, errors, or pending examples.
Full-03 passed 3,125 examples with zero failures, errors, or pending examples
in 128.905 seconds; its root audit verified the frozen inputs and run state.
Format-08 checked four exact Crystal paths with no changes. The final 174-row
AST comparison recorded 137 normalized matches, 20 distinct both-refused
outcomes, 16 incomparable rows, one `unsupported_gap`, and no AST mismatch;
all 70 comparator self-tests passed. These results support the bounded parser
projection, not whole-corpus AST parity.

These results are tied to the frozen Full-03 and source-capture input maps;
refresh them after any covered code, spec, oracle, comparator, or toolchain
input changes.

The fresh source capture is Stable / Rejected / NotReady at 194 units (63
Complete, 131 Unsupported, zero Rejected), with 131 untruncated diagnostics.
All 60 prior Complete units survived with no removals; `property_member_ownership_validator.cr` and `typed_local_declaration_ownership_validator.cr` advanced from Unsupported to Complete, as did the new `contextual_name_grammar.cr`. This is not source closure. No ProductCompiler/native execution, S1, or bootstrap capability is established.

## Frontier and evidence

The candidate parser needs role-aware name recognition, not a global keyword
allowlist. The root-audited parser-only matrix contains 628 isolated cases for
62 pinned Crystal keywords and eight boundary controls. Its receipt is
`6c1f09f6dc1478e96c34e2de7ccdd428c35a03f156c17f3884442dfa63d078b9`; the
independent root audit is
`b8c2a65ed7f32c6bc43f8464938e65ed299cf9643855cd8fcdcbf16859f60577`. The raw
role summary is [observed-role-summary.txt](/opt/mldata_ssd/adamas-v2/contextual-name-matrix-20261022-01/observed-role-summary.txt).
Pin produced ASTs for 315 cases and syntax errors for 313; the candidate
reported 63 Complete, 43 Rejected, and 522 Unsupported. These are parser
observations, not semantic legality or AST equivalence.

Representative raw fixtures include
[`kw_for_root_assignment_target_and_read.cr`](/opt/mldata_ssd/adamas-v2/contextual-name-matrix-20261022-01/fixtures/kw_for_root_assignment_target_and_read.cr),
[`kw_for_nominal_typed_local_assignment_target_and_read.cr`](/opt/mldata_ssd/adamas-v2/contextual-name-matrix-20261022-01/fixtures/kw_for_nominal_typed_local_assignment_target_and_read.cr),
[`kw_annotation_root_untyped_parameter_constant_body.cr`](/opt/mldata_ssd/adamas-v2/contextual-name-matrix-20261022-01/fixtures/kw_annotation_root_untyped_parameter_constant_body.cr),
[`kw_out_root_untyped_parameter_constant_body.cr`](/opt/mldata_ssd/adamas-v2/contextual-name-matrix-20261022-01/fixtures/kw_out_root_untyped_parameter_constant_body.cr),
[`kw_nil_question_root_untyped_parameter_and_read.cr`](/opt/mldata_ssd/adamas-v2/contextual-name-matrix-20261022-01/fixtures/kw_nil_question_root_untyped_parameter_and_read.cr),
and [`boundary_bare_def_self.cr`](/opt/mldata_ssd/adamas-v2/contextual-name-matrix-20261022-01/fixtures/boundary_bare_def_self.cr).

## Admitted roles

This slice admits the following measured role classes while preserving source
names and exact name spans:

1. `for`, `of`, `out`, `type`, `uninitialized`, `union`, and `verbatim` are
   ordinary contextual names in root and method-body assignment/read roles.
   An unbound root occurrence remains an implicit `Call`; an assignment target
   and subsequent bound reads are `Var`s. The same seven names are admitted as
   typed-local targets and reads only under the existing direct method-body
   statement owner. Their atom route must continue through the existing
   parenthesized-direct and implicit-arguments call productions, preserving
   argument and source-span ownership. `super` has Pin observations in these
   roles, but its dedicated candidate owner remains deferred.
2. All 57 measured keyword method names are admitted as root and nominal
   `MethodDef` names, including nominal `self.<name>` under the existing
   explicit-result receiver profile. This slice preserves that owner guard;
   the name grammar does not widen receiver-qualified definition shapes. The
   nominal declaration and `is_a?` specs retain type-shape guards while
   accepting the newly admitted `union` and `unless` method names. The
   excluded pseudo methods are `as`, `as?`, `is_a?`, `nil?`, and
   `responds_to?`. Bare `def self` uses `self` as the method name; a following
   dot makes it a receiver. Root receiver-qualified definitions remain deferred.
3. The 20 measured keyword names `annotation`, `as`, `as?`, `do`, `else`,
   `elsif`, `ensure`, `for`, `is_a?`, `nil?`, `of`, `rescue`,
   `responds_to?`, `super`, `then`, `type`, `uninitialized`, `union`,
   `verbatim`, and `when` are admitted in the measured root untyped-parameter
   header role. Of these, only `for`, `of`, `type`, `uninitialized`, `union`,
   and `verbatim` are ordinary same-name body reads and bind as `Var`. `out`
   remains invalid as a parameter. Header acceptance does not make `nil?`,
   `rescue`, `ensure`, or `super` ordinary body variables: Pin maps those body
   sites to `IsA`, `Rescue`, `ExceptionHandler`, and a dedicated `Var`-shaped
   `super` role respectively. Keep special owner routes ahead of generic name
   fallback. Use the shared parameter-name predicate that Pin applies to
   typed and untyped headers. This slice explicitly tests typed `type` cases;
   other typed keyword spellings are not separately specified here.

The public-Parser spec also exercises `type` assignment/read inside existing
Proc-literal and nominal class-body local owners. The Proc case assigns a
Begin/rescue expression and then reads `type`, checking structural ownership
and local binding. These integration checks must not widen either owner.
Existing progressive parameter scope is preserved:
parse each default before binding that parameter, while earlier parameters
remain visible to later defaults. Root defaults remain deferred.

## Ownership and refusal boundary

Structural and dedicated-keyword parsers keep precedence. Definition headers,
method bodies, control-body delimiters, atom forms, predicates, and other
keyword-led constructs consume their own syntax before contextual-name
fallback. Parameter-header acceptance and body-read acceptance are distinct
roles. In particular, `do`, `else`, `elsif`, `end`, `ensure`, `rescue`, `then`,
and `when` must not become generic `Var`s when their structural owner applies.

Pin AST acceptance is not a request to reinterpret dedicated forms as ordinary
names. For example, a typed-local `false` body occurrence is a `BoolLiteral`,
`yield` remains `Yield`, and `nil?` remains `IsA`; `rescue`/`ensure` body forms
belong to exception-handler structure. Keep these forms deferred or owned by
their dedicated parsers. A name fallback must not bypass assignment binding,
self-initialization rejection, or the direct typed-local owner check. Root and
nested typed-local declarations remain tree-free refusals.

## Falsifiers and gates

`spec/frontend/contextual_name_grammar_spec.cr` is the public-Parser falsifier.
It covers the measured name classes, the five invalid pseudo-methods,
`out`'s invalid parameter role, exact source names/spans, unbound Call versus
bound Var, both ordinary call forms for all seven admitted contextual names,
`type` integration in existing Proc/nominal owners, typed-local owner
preservation, bare `def self`, and structural boundaries. The call regression
checks the Call form, exact name span, one `NumberLiteral` argument, and full
source span. The composition adversary combines method name `elsif`, header
parameter `do`, ordinary call `for(1)`, and linked `if`/`elsif`/`else` source
ownership while checking that `do` does not become a body `Var`. Parameter
headers remain separate from same-spelling body reads.

The pre-implementation baseline used the approved isolated wrapper and one focused spec:

```sh
/opt/homebrew/Caskroom/miniconda/base/bin/python3.12 -I -B -S \
  /opt/mldata_ssd/adamas-v2/contextual-name-gates-20261022-01/baseline-03/run_specs.py \
  spec/frontend/contextual_name_grammar_spec.cr
```

Historical pre-fix evidence: the frozen implementation baseline at `c995745`
completed with 18 examples and 14 behavior failures; focused-01 had 19 examples
and seven ownership errors; and an earlier 3,124-example full run had nine
failures and one error, including stale negative assertions for the now-admitted
`union` and `unless` method names. The operator regression was separately
reproduced by `operator-composition-red-01` as recorded above. The
[baseline-03 result](/opt/mldata_ssd/adamas-v2/contextual-name-gates-20261022-01/baseline-03/result.json)
has SHA-256 `11d133db5da8f585414a0c75b19775cfd119251fc833f13d52397e6070032038` and
is retained as the pre-implementation baseline. The pre-operator-fix Full-02
and AST-7ma75 results are historical and superseded by the final gates below.
The capture reports closure/readiness separately and verifies stable source
hashes and owned-runtime cleanup; its Rejected / NotReady result does not
establish source closure, native compilation, S1, or bootstrap evidence.

Final evidence hashes:

- Focused-07 [result](</opt/mldata_ssd/adamas-v2/contextual-name-gates-20261022-01/focused-07/result.json>): `2898bfaad23c93418f45e596a5b98b20dc3cef531855813fabc46dded8be28b2`.
- Full-03 [result](</opt/mldata_ssd/adamas-v2/contextual-name-gates-20261022-01/full-03/result.json>): `7f68db56b3c3bb2c4e50dbca5079ba44e595ff06fe3f756f43a3de85494e6b68`; [audit](</opt/mldata_ssd/adamas-v2/contextual-name-gates-20261022-01/full-03/root-audit.json>): `6eecc15b9a4407e319bf3592bd46dd57eeca54f3669852883360d67fb5a04cb9`.
- Format-08 [result](</opt/mldata_ssd/adamas-v2/contextual-name-gates-20261022-01/format-08/result.json>): `128f11c0af167982f627698781db8b2e1498d1dac766e82b6078894055957498`.
- AST [receipt](</opt/mldata_ssd/adamas-v2/whole-ast-diff-ct1rfrlv/receipt.json>): `a00a2061469ec3519046c696243862b5575b4cc3839142c54e90d5508ab1fbb4`; [audit](</opt/mldata_ssd/adamas-v2/whole-ast-diff-ct1rfrlv/root-audit.json>): `e81d4a2c615edb7b7e63bb011cc4223d2da73e0b295303bce74e576db178dc65`.
- Source capture [report](</opt/mldata_ssd/adamas-v2/contextual-name-source-capture-20261022-01/capture-01/probe-report.json>): `d196b9d0dcd3fd20683f5d1c2c6238ebf4db00d51790abbe94858402c4b510a8`; [receipt](</opt/mldata_ssd/adamas-v2/contextual-name-source-capture-20261022-01/capture-01/receipt.json>): `248d8df3cf79bb39f24b37d5fc94bde02dce20b48be8dc7a8f393e9bfc965286`, [cleanup](</opt/mldata_ssd/adamas-v2/contextual-name-source-capture-20261022-01/capture-01/cleanup.json>): `e412bec3a629299377d714ba59331f1099bd0f1233f33629b112edfd2efd4786`, [audit](</opt/mldata_ssd/adamas-v2/contextual-name-source-capture-20261022-01/capture-01/root-audit.json>): `562fbee95c3436e5e5c47983cdccf30479274714be9ee5fbde60f5b49beadf83`.

## Stop and rollback

If a structural owner collides with a contextual name, keep that role
Unsupported or Rejected and narrow the slice. If focused/full tests, AST
comparison, or source capture regress outside the admitted roles, stop
promotion and report the exact evidence. Roll back only the exact grammar,
spec, and SDD changes for this slice; retain measured matrix and baseline
packets as historical evidence. No broader compatibility, semantic, runtime,
native-compilation, or source-closure claim follows from these parser roles.
