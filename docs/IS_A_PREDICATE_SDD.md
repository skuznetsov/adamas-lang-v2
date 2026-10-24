# `is_a?` predicate syntax frontier

The current parent-placement contract is [IsA without an ancestry allowlist](COMPOSITIONAL_GRAMMAR_SDD.md#isa-without-an-ancestry-allowlist-2026-10-24). Its independently audited 3,873-example suite supersedes the earlier method/visibility/body-corridor restrictions below. Recursive receiver/type and source/shape guards remain bounded as documented; earlier receipts retain their historical scope.

**Recursive sub-slice verification (2026-10-24): VERIFIED within the bounded recursive syntax, source/shape ownership, regression, format, and integrated-suite scope.** The recursive IsA type grammar passed the integrated root gate on base `bf3c631c308386ca653b5d0d3df854d7ec0aa8bf` plus 29 reviewed Crystal-source overlays, with 2,596 unchanged bound inputs. The historical 2026-10-07 VERIFIED statements below apply only to that earlier IsA slice; neither slice establishes runtime type narrowing, general Crystal compatibility, source closure, or bootstrap. Current evidence and the compiler/test corrections are recorded in the recursive sub-slice below.

The earlier two-case Pin observer change, candidate implementation, source/owner guards, and selected complete-AST projection were verified within the historical boundary below. RED01 is historical evidence of the original parser gap. This older closure makes no whole-language, runtime, or bootstrap claim.

The measured parser implementation passed at unchanged HEAD
`3ccc0809f5b04cead81981c6566a3ab7109c18e8`, with 2,347 stable bound inputs:
focused gate `owner-static-is-a-20261007-04` passed 29 examples; format gate
`owner-static-format-20261007-10` passed its exact 19 compiled Crystal paths;
full gate `owner-static-full-20261007-07` passed 75 specs and 1,182 examples.
The corresponding record files are in
`.cache/oracle/verification/owner-static-method/test-gate/runs/`. These gates
verify the measured parser/owner/refusal behavior and selected public suite at
those inputs. Complete-AST parity for the six selected roots passed in parity
run02 below; broader whole-source AST progress remains open.

## Historical 2026-10-07 IsA syntax slice

## Measured boundary

The historical pre-IsA fixed-35 baseline is
`.cache/oracle/verification/visibility-multiline-signature/candidate-baseline-preparation/runs/candidate-status-20261007-10/terminal.json`
(SHA-256 `fea24db2410fa399a3a4f6758808dd15e848becf00876b5cb396ed32e9dc5e73`).
It recorded 28 Complete, 6 Unsupported, and 1 Rejected rows, with the five
whole-production rows tree-free. The post-IsA status-only run
`.cache/oracle/verification/visibility-multiline-signature/candidate-baseline-preparation/runs/candidate-status-20261007-11/terminal.json`
(SHA-256 `fad9ca87a70414ab8edfc1dec50bafcd5b1f4ac26d5e5d05bfa2574c20e4f4ca`)
passed at HEAD `3ccc0809f5b04cead81981c6566a3ab7109c18e8`: 35 rows, 28
Complete, 7 Unsupported, and 0 Rejected, with all five whole-production
rows tree-free. Its 119 bound inputs were stable before and after. This is
status evidence only, not AST parity or whole-source support. In
`src/adamas_v2/semantic/nominal_inventory.cr` (11,450 bytes, SHA-256
`cdca5eb4dda43f28dc710cdd30958bfe7a22c1e2e904f0348a4a16e22fd6b498`), the
first diagnostic moved from the baseline `UnexpectedToken` at `[4121, 4126)`
to `UnsupportedSyntax` at `[4154, 11450)`, line 133, beginning at the ternary
`?`:

```crystal
outcome.is_a?(NominalInventoryCollected) ? outcome.inventory : nil
```

This expression is inside receiver-qualified `def self.collect` at line 131,
not a receiver-free nominal method. The measured IsA matrices 27–32 cover only
receiver-free method owners and do not admit that owner route. The moved
diagnostic does not establish a published production-prefix AST or whole-source
support. Reaching this source requires two separate advances: measured ternary
syntax and a separately measured receiver-qualified method-owner corridor.
Neither is part of the sealed six-matrix contract.

The pinned parser identifies `is_a?` as a dedicated receiver pseudo-method.
In Crystal 1.21.1, `Parser#parse_atomic` dispatches `Keyword::IS_A_QUESTION`
to `parse_is_a` before ordinary receiver methods
(`.cache/oracle/crystal-73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/source/src/compiler/crystal/syntax/parser.cr`,
around lines 698–709). `parse_is_a` accepts a parenthesized type through
`parse_bare_proc_type` or an unparenthesized type through `parse_union_type`
(around lines 889–904). The pinned lexer tokenizes `is_a?` as
`:is_a_question` (`.../source/src/compiler/crystal/syntax/lexer.cr`, around
lines 716–719).

The pinned source defines `Crystal::IsA` with `obj`, `const`, and
`nil_check`; its children are visited in `obj`, then `const` order.
`parse_is_a` constructs ordinary `is_a?` with `nil_check: false` (`.../source/src/compiler/crystal/syntax/ast.cr`, lines 1682–1699). The observer adds exactly two serializer cases: `nil_check: node.nil_check?` and ordered `obj`, then `const` children. The envelope, schema, IDs, and other node cases are unchanged. Five no-IsA preservation captures 34–38 matched captures 22–26 byte-for-byte; the seven full-ClassDef matrices 27–33 captured complete trees with 1–6 IsA nodes each. Exact records and input bindings are indexed by the cache attestation
`.cache/oracle/verification/is-a-predicate/preparation/matrices-20261007-01/matrix-27-33-diagnostic-39-40-20261007-01.json`
(SHA-256 `76f9bf35193098b9167ba5f64ad290f993e0bb31d8ce90fbbb00598c8c6a94f7`),
with the preservation lineage attestation
`.cache/oracle/verification/is-a-predicate/preparation/matrices-20261007-01/preservation-34-38-20261007-01.json`
(SHA-256 `fe67cc1244320f91ec323152bede28683b286c97ad9a30142355fc4509bcde46`).
These are Pin observations, not candidate parity or language-admission
evidence. The curated measurement index, including the exact 14 capture
records, current emitter/fixture hashes, scoped outcomes, and freshness limits,
is [the IsA observer evidence packet](../.landmark/evidence/is-a-observer-measurement.json).

At the historical RED01 baseline, `LexScanCandidate` recognized `is_a?` as a
keyword while `ExpressionParser#parse_receiver_postfix` and
`generic_receiver_method_name?` refused it through the generic-method path
(`src/adamas_v2/frontend/expression_parser.cr`). The implemented dedicated
IsA route retains special-keyword treatment and the receiver-shorthand
refusal; the focused tests verify measured forms and those unadmitted guards.

## Design-sealed candidate boundary

The candidate node is payload-free `IsAPredicate(receiver, type)`, with
children ordered receiver then type. The Pin observer's `nil_check` field is
not a candidate payload: ordinary `is_a?` maps to `nil_check: false`, while the
measured `.nil?` composition remains the existing
`NilPredicate(IsAPredicate(...))` candidate shape and projects to
`Crystal::IsA(nil_check: true)`. Preserve existing `NilPredicate` and
`NilableType` normalization.

Only measured matrix rows 27–32 define candidate admission. Matrix 33 is an
adjacent-ternary diagnostic and stays outside this slice. Do not remove
`is_a?` from the special-keyword guard and treat it as a generic call: that
would emit the wrong pinned AST. The historical candidate RED baseline is
`owner-static-is-a-20261007-01` at HEAD
`3ccc0809f5b04cead81981c6566a3ab7109c18e8`: 14 examples, 8 intended positive
failures, 0 errors, 0 pending, exit 1, with stable inputs. This is a genuine
measured parser RED, distinct from the successful Pin observer captures.
That historical RED01 used three specs and 14 examples; it remains unchanged.
The passing focused implementation gate uses four specs, adding
`spec/frontend/is_a_predicate_shape_spec.cr` to the parser, receiver-keyword,
and native guard specs listed in the implementation plan.

The measured Pin dimensions are:

- Parenthesized type operands: simple, qualified, and global paths, generic
  paths, unions, and nullable types.
- Unparenthesized operands: simple and qualified paths, generic paths, unions,
  and nullable types. Pin's separate `parse_union_type` route means these
  cannot be inferred from the parenthesized results. Candidate parsing gets a
  dedicated IsA type position for exactly the `IsAPredicate` type child at
  slot 1. It may parse the measured Path, GenericType, UnionType, and
  NilableType children there without widening neighboring type positions or
  granting Self, composite-path, or unrelated owner capabilities.
- Receiver and expression positions: a simple local receiver, instance
  variable, call result, and method-call result; direct method-body value,
  return value, ordinary call argument, assignment RHS, and `if`/`unless`
  condition. The admitted composition set is limited to the measured ordinary
  method suffix, grouping, `.nil?` through `NilPredicate`, prefix `!`, and
  `&&` cases in rows 27–32. Each consumer is admitted through its existing
  exact slot validator; this does not grant a general IsA expression escape.
- Layout and grouping: whitespace at the dot and before the type delimiter,
  line/comment corridors, parenthesized receiver, and parenthesized predicate.
  Each accepted corridor must come from a measured Pin tree and exact byte
  spans.
- Composition probes, kept independent: following `.nil?` or an ordinary
  method; grouping; binary `&&`; and prefix `!`. The `.nil?` row asserts Pin
  `nil_check: true` exactly, through the existing candidate NilPredicate
  wrapper. Diagnostic 39 for `.as?` failed closed in the
  emitter on `Crystal::NilableCast` (zero stdout, no fixture); this is an
  observer limitation, not a Pin parser refusal. Diagnostic 40 captured
  receiver shorthand: Pin emits `Call.block` containing `Block(Var, IsA)` and
  `block_arg: false`. This remains a Pin-only observation; preserve the
  candidate shorthand guard. Matrix 33 remains excluded because its adjacent
  ternary is a separate syntax feature.
- Adjacent ternary syntax, for example
  `value.is_a?(Item) ? true : false`, is a separate operator frontier. A
  `Crystal::If(ternary: true)` result is not evidence that the predicate
  parser or candidate ternary parser is complete. The production occurrence
  at `nominal_inventory.cr:133` additionally sits under `def self.collect`;
  its receiver-qualified owner corridor is separately unmeasured.

### Measured method-name token boundary

Both immutable type matrices also contain the exact header `def union(value)`:
`is_a_parenthesized_types.cr:18` and
`is_a_unparenthesized_types.cr:18`. Their Pin trees preserve the method name
as `Crystal::Def.fields.name == "union"`; the intended type difference is in
the method body, not in a special method-name grammar. The candidate lexer
classifies `union` as a keyword, while `MethodParser#method_name_token?`
continues to accept identifiers and listed operators only
(`src/adamas_v2/frontend/method_parser.cr:425-428`). At the measured RED
baseline, the method-name call site rejected this keyword, causing the two
whole-root cases to fail before their IsA type bodies were parsed. The
implementation adds a call-site exception only for the exact `union` keyword
on a receiver-free method; the general token predicate and lexer
classification stay unchanged. The focused header guard and full suite passed.
This was a method-header boundary, not a UnionType parse or Pin limitation. Pinned Crystal switches to
def-name tokenization in `parse_def_helper` and then calls
`check_valid_def_name`; its def-name token set includes `IDENT`, keyword
spellings become identifiers in that mode, and validation rejects a specific
pseudo-method set rather than every reserved word
(`.cache/oracle/crystal-73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/source/src/compiler/crystal/syntax/parser.cr:3678-3707,3891-3894`;
`.../source/src/compiler/crystal/syntax/lexer.cr:1129-1135,6402-6419`).

The narrow candidate amendment is implemented: accept the exact keyword token
spelling `union` when a receiver-free MethodParser consumes a method name,
without reclassifying that word in expression/type positions or admitting
other keywords as method names. `def self.union` remains outside the measured
owner route.
Preserve the existing pseudo-method exclusions and keep unmeasured keyword
headers, including `def unless`, refused. The focused header guard checks
that both matrix methods retain `name == "union"`, alongside tree-free
refusals for `def unless`, `def self.union`, and pseudo-method `def is_a?`.
The full fixture comparisons remain the authority for the two measured
headers.

The owner check must also respect the measured representation differences.
Pin `Crystal::Def` records a receiver-free method as `has_receiver: false`
without a synthetic `Receiver(Implicit)` child; the candidate MethodDef also
has no explicit implicit-receiver child. For an expression such as
`value.wrapper.is_a?(Item)`, however, Pin represents the bare `value` receiver
as a childless `Call` (`has_obj: false`), while the candidate parser represents
that bare name as a childless `CallForm::Implicit` beneath the receiver call.
The receiver validator must account for that exact expression shape without
admitting arbitrary implicit calls. Pin wraps method statements in an
`Expressions` body node; the candidate can store a sole statement directly
under `MethodBody` and uses `Expressions` for multiple statements. The owner
corridor may account for the measured direct aggregate, but must not infer
general body-expression permission from it. An IsA predicate under an explicit
`self` method remains a typed, tree-free Unsupported result;
receiver-qualified method ownership is still outside rows 27–32.

Malformed and source-borrowing probes include a missing type, empty or
unclosed parentheses, a type path clipped before an identifier suffix, and
keyword/type bytes borrowed from a string, comment, macro, or neighboring
expression. Malformed Pin input, valid but unadmitted Crystal syntax, and a
candidate implementation error must remain distinct outcomes.

No type-resolution or truth-value semantics are in scope. The full compiler
still owns Crystal's meaning of `is_a?`; a future syntax node must not claim
that parsing proves runtime type membership. Native lowering must remain
fail-closed with a typed `UnsupportedSyntax` diagnostic at the predicate
span until its own semantic work is authorized.

The parser and source/shape ownership guards are implemented. They keep valid
but unadmitted owners and compositions on the typed Unsupported/Rejected path
before publication, because publication validators raise on forged trees. The
focused gate includes malformed and source-borrowing controls; the parser uses
one source-origin index per validation/layout operation rather than rescanning
the full source for every predicate or type child.

## Closure evidence and remaining frontier

The 2026-10-07 historical slice was **VERIFIED** for the six measured candidate syntax matrices, their exact source/owner guards, fail-closed native refusal, and selected full-AST projection. The implementation and test receipts are bound to HEAD `3ccc0809f5b04cead81981c6566a3ab7109c18e8` and the stable input closures recorded with each run.

- Focused gate `owner-static-is-a-20261007-04`: the exact four IsA specs passed 29 examples with zero failures, errors, or pending; 2,347 inputs were stable. Format gate `owner-static-format-20261007-10` passed the exact 19 compiled Crystal paths. Full gate `owner-static-full-20261007-07` passed 75 specs and 1,182 examples with zero failures, errors, or pending; 2,347 inputs were stable. Record paths and hashes are indexed in [the IsA evidence packet](../.landmark/evidence/is-a-predicate-syntax.json).
- Full-AST run02 compared all six complete `Crystal::ClassDef` roots with the explicit `is-a-predicate-full-ast-v1` profile and exact selector tuple documented in the plan. All six passed: 199 Pin nodes and 298 candidate references, with 139 stable inputs and no derived rows. The `.nil?` case preserves Pin `nil_check: true`; ordinary IsA nodes have `nil_check: false`.
- The IsA source/projection guard checker passed 88 controls, including source/owner/profile mutations, exact-boolean checks, and NilPredicate preservation. The raw-Pin Call metadata regression check passed for the two authenticated Calls (`value_factory` and `wrapper`), bool/int sensitivity, generic-full-AST `name_size`, legacy-Union preservation, and two invalid selector tuples. Root review also rejected swapped IsA edges, bool-like refs, duplicate refs, extra metadata, and shifted/borrowed source spans. Historical comparison REDs and the original RED01 remain preserved as historical evidence, not current failures.
- Native lowering remains deliberately fail-closed: the native guard returns typed `UnsupportedSyntax` at the IsA predicate span and publishes no lowered artifact.

The exact bounded refresh routes are the existing tools, with fresh no-clobber labels and their recorded input rosters:

```sh
/opt/homebrew/Caskroom/miniconda/base/bin/python3.12 -I -B \
  tools/candidate/owner_static_method_gate.py --mode is-a --run \
  --label owner-static-is-a-<fresh>
/opt/homebrew/Caskroom/miniconda/base/bin/python3.12 -I -B \
  tools/candidate/owner_static_method_gate.py --mode format --run \
  --label owner-static-format-<fresh>
/opt/homebrew/Caskroom/miniconda/base/bin/python3.12 -I -B \
  tools/candidate/owner_static_method_gate.py --mode full --run \
  --label owner-static-full-<fresh>
```

Refresh the six comparisons through the exact row-specific `compare_parser_slice.py` argv recorded in the parity receipt, retaining the same explicit profile/selectors and complete-root comparator. Do not infer a selector, reuse an output path, or replace the bounded runner.

The post-IsA fixed-35 run `candidate-status-20261007-11` is status-only: 28 Complete, 7 Unsupported, and 0 Rejected across 35 rows, with 119 stable inputs. All five whole-production witnesses remain tree-free. In `nominal_inventory.cr`, the first diagnostic moved to `UnsupportedSyntax` `[4154, 11450)` at the ternary `?` in `outcome.is_a?(NominalInventoryCollected) ? outcome.inventory : nil`, inside receiver-qualified `def self.collect`. This does not publish a production-prefix AST or establish whole-source support. Further progress requires separate measurement of ternary syntax and the receiver-qualified owner corridor; neither is admitted by this slice.

The historical ROBUST verdict is limited to the declared syntax, source/owner, selected projection, preservation, and native-refusal boundary. Full Crystal/stdlib compatibility, arbitrary owner/type positions, runtime type narrowing, HIR/MIR, LSP, semantics, full-source AST parity, and `S0 → S1 → S2 → S3` bootstrap remain open. Cache receipts are local evidence and may be unavailable outside this checkout; changes to relevant parser/validator/projection code, fixtures, Pin/compiler inputs, or toolchain reopen the corresponding claim and require fresh bounded checks.


## Current recursive receiver-postfix type sub-slice (2026-10-24)

**VERIFIED within the bounded syntax and source-owned tree contract.** The IsA type child uses the shared recursive type grammar for `Path`, `GenericType`, `GroupedType`, `UnionType`, `NilableType`, and direct generic `NamedTypeArgument` children. The recursive validator checks exact child refs, parent containment, path-segment leaves, and token/suffix boundaries. A `NamedTypeArgument` is valid only as a direct generic child, never as the IsA type root. The integrated focus, exact 29-path format check, and full suite passed; evidence and limits follow.

The parenthesized and bare IsA routes retain their separate outer-expression terminators. Once a grouped or generic delimiter opens, it owns internal type trivia uniformly, including positional/named arguments, union continuations, and grouped types. The bare route still stops at an outer newline; unrelated annotation callers retain their prior trivia policy. Missing outer `)` remains malformed and tree-free. Proc notation, `typeof`, `self`, tuple, pointer, static-array, and metaclass forms remain outside the tested recursive acceptance profile. The parser may reject some such suffix forms as `ExpectedRightParen`; the tests require only a tree-free refusal, so a separate malformed-versus-valid-unrepresented diagnostic classification is unmeasured. No type resolution, type narrowing, truth-value semantics, or native IsA lowering is admitted.

Pin 1.21.1 syntax controls accepted nested `Array(Array(Int32))`, `Array(Int32 | String)`, grouped union roots, nullable generic arguments, trailing-comma generic arguments, and named generic arguments. The exact delimiter-trivia control input is `pin-delimiter-trivia-controls.cr` (SHA-256 `d7eaec427eca94c603668d5fa4cdc7f8d6a7a9a1d067bcfebf0bbdaa3cf68624`); normalized Pin formatter output is `pin-delimiter-trivia-controls.stdout` (SHA-256 `8a67870b0f89eb6e4e691e8390ca6da4b05943a2170a0f12bd6eb62c3644649f`). The generic-edge input SHA-256 is `a12eba39938a8780a818dbf53ffdc73728b2ee350b4de16561b346d7c9d2b4ca`. These are syntax observations only.

The integrated focused gate passed 70 examples with zero failures, errors, or pending. The all-29-path pinned format check passed, and the integrated full suite passed 3,754 examples with zero failures, errors, or pending on the bound 2,596-input set. The source-map SHA-256 is `7db574cb445f62080ac78c628fc913cc3dfcf2cc55d0a593db9de694cdade311`; the full runner's before/after input-manifest SHA-256 is `804bce09c617af2851a6433f6ed0258598346f64d7cee6b7a08dc5a22f6c0bfd`. The full receipt is [here](</opt/mldata_ssd/adamas-v2/common-is-a-root-validation-20261024-03/runs/full-03/receipt.json>) (SHA-256 `b3d3e5ede0c645838c4784b6c61e94d43d3fd83987742ab24f1cdd82a88f81f6`); its stdout is 3,754 / 0 / 0 / 0 (SHA-256 `094f517588f45e0191a537c8aeddacf0de1caf5a2fec39f71fce280165abba3d`). The focused receipt is [here](</opt/mldata_ssd/adamas-v2/common-is-a-root-validation-20261024-03/runs/focus-01/receipt.json>) (SHA-256 `edd7fb7c44a91141173d7ba2e64d8c7b647d6d189f2977de680da5736ec0b59c`), and the format receipt is [here](</opt/mldata_ssd/adamas-v2/common-is-a-root-validation-20261024-03/format-all-03/receipt.json>) (SHA-256 `27b1fccfc050c50d0e9052dd9610e98719c7295ca7bfe473b44143bc0f05ff80`). Root independently audited the raw outputs, input hashes, pinned compiler identity, process cleanup, and runtime removal. The scoped review is ROBUST for this parser/source-ownership/test boundary.

The failure lineage remains useful: full-01 stopped before tests with a Crystal code-generation ICE (`NodeRef <- NodeRef+ (VirtualType)`; [receipt](</opt/mldata_ssd/adamas-v2/common-is-a-root-validation-20261024-01/runs/full-01/receipt.json>), SHA-256 `95f13a18c1eef9cf4b3e0eaafb30340e7abae870a4b319e19ec4e1c05e57b6f9`). Making the worklist element type explicit as `Tuple(NodeRef, Bool)` removed that host-language inference failure. Full-02 then exposed one obsolete refusal expectation: Pin accepts `value.is_a?(Box(path: String))`, so the test now checks its source-owned IsAPredicate → GenericType → NamedTypeArgument → Path structure and exact spans. The corrected test and integrated full gate pass.

This verifies syntax and source-associated tree structure only. It does not resolve the named type, narrow runtime types, establish native IsA lowering, or close source compatibility/bootstrap. Refresh the focused, format, and full evidence after changes to the type/parser/shape validators, relevant specs or fixtures, pinned toolchain, or bound input set.


The current full-suite DoD is:

```sh
python3 scripts/test.py --crystal "$PINNED_CRYSTAL" --temp-root /opt/mldata_ssd/adamas-tests
```

`PINNED_CRYSTAL` must resolve to the enforced Crystal 1.21.1 binary. For the recorded input state, the expected signal is 3,754 examples with zero failures, errors, or pending.
