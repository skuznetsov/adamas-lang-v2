# Common Definition Grammar SDD

**Status:** IMPLEMENTED within the bounded parser slice. Focused-02 passed 490 examples and full-02 passed 3,104 examples, each with zero failures, errors, or pending examples and an independent input/result audit. The audited 166-row AST differential still has explicit incomparable and unsupported outcomes, and source capture is Stable / Rejected / NotReady; neither is promoted to full AST parity or source closure.
**Date:** 2026-10-22

## Problem and evidence boundary

Before this slice, `ParserRun` dispatched root `def` to `FunctionDefinitionParser`, which admitted a narrow typed-function form, while nominal declarations dispatched member `def` to `MethodParser`, with a separate header grammar, method scopes, and statement-sequence body. That split blocked ordinary untyped root definitions. The implemented parser now routes both forms through the shared definition grammar owner and its root and nominal adapters.

The pinned Crystal packet at `/opt/mldata_ssd/adamas-v2/common-definition-pin-20261022-01` measured 13 whole-source cases: 9 produced ASTs and 4 produced syntax errors. It accepted typed and untyped root definitions, corresponding nominal definitions, a parameterless root `def answer` without parentheses, typed-default root/nominal forms, and root/nominal `self` receivers. It rejected unparenthesized root parameters at byte 8, a nested named definition at byte 12, a missing `end` at EOF byte 34, and a malformed header delimiter at byte 28. Receipt: `657101ffcb808bfde44b301c114af2501ca5b0fd98a3d19e7c60608c449fbd16`; raw AST: `43785301d452f672dd11c6cef6180ca33185c1daca0a1afd9d0909e044d4a9a1`; root audit: `4dea2bd8ade0c2b1e2f1f8e22326d9daa7eb1a3655c053d61c921306aad201f0`.

A separate four-case Pin packet measured untyped root `answer()` with empty parentheses, one and three required untyped identifier parameters, and the existing typed `answer() : Int32` profile. All four produced ASTs. Receipt: `6e608709d8d6cfc8b4fd8b6ae7c6a29c7246fab9a948498751773b69681d7b09`; raw AST: `0aefca322607c8ed8e4695f8107b43eae064a1106ab41084e22d349d0e5eb866`; root audit: `cca30feace60c713ab5b9c24d959f20b554bad8f664c2d1dbe5feb50eae68045`.

The frozen candidate baseline before implementation had 182 examples, 6 expected failures, and no errors. Receipt: `f6c4fe36876e69de7a7d71691c6df4b70fba7acf80278cc9e64019f54700fa99`; root audit: `22b50bebb53a18f682ed757affd79737e7c625de80024db1d687a71a08af3216`. These observations establish tested Crystal acceptance and AST topology only. They do not select the candidate node kind or establish candidate source ownership. Pin-valid root defaults and root `self` receivers remain outside this slice; they must remain `Unsupported`, not be called invalid syntax. Existing nominal support for its current method forms must remain intact.

The typed root function path has a separate native contract: `FunctionDef` contains `[FunctionSignature, FunctionBody]`, and the signature contains ordered typed `Parameter` nodes followed by a result type. `ProjectFunctionInventory` deliberately indexes `FunctionDef` as the free-function inventory. Preserve this tree shape and inventory boundary exactly.

## Goal and non-goals

Parse shared definition syntax once, then project it to the established typed-function or method tree according to the source form and placement. Admit ordinary untyped root definitions as root-owned `MethodDef` nodes. Preserve nominal `MethodDef` support and leave typed root `FunctionDef` behavior byte-for-byte compatible at the AST contract.

This slice does not widen native support or `ProjectFunctionInventory`, admit root `self` receivers/defaults or mixed typed/untyped headers, add nested definitions, change overload resolution or visibility semantics, or establish bootstrap capability. It does not assert that every Pin-valid form is admitted by the candidate.

## Implemented parser seam and ownership

Private `DefinitionGrammarParser` in `src/adamas_v2/frontend/definition_grammar_parser.cr` owns the shared `def` prefix, optional parenthesized parameter-list delimiters and ordering, ordinary identifier/optional type-colon/type-slot production, result-type boundary, body separator, and exact closing `end`. It returns private neutral parts, not a second AST. Nominal-only extensions such as `*`, `&block`, `@ivar`, defaults, and `SelfType` remain in `MethodParser` callbacks and retain their existing scope/layout policy.

The parser exposes reusable prefix/name, ordinary parameter, ordered parenthesized-list, body-separator, and end-consumption operations. The ordered list driver receives host callbacks for trivia boundaries, any host-specific work immediately before a delimiter, and parameter binding after its separator. Nominal methods retain progressive binding before later defaults; typed roots bind the complete typed parameter set only around the body. The ordinary untyped root profile has required identifiers only and binds those names in its method-body scope. The API has no per-host allow flag and creates no parallel definition AST.

`FunctionDefinitionParser` is the top-level adapter. Its typed branch accepts only the existing supported profile—parenthesized typed parameters and a required result type, with no receiver/default—and projects to the existing `FunctionDef` / `FunctionSignature` / `FunctionBody` contract, preserving child order, spans, and inventory eligibility. Its untyped branch admits an identifier name and zero or more required untyped identifier parameters, either with omitted parentheses for zero parameters or in a parenthesized comma-separated list. This is one production with no parameter-name or fixed-arity allowlist. It projects to root `MethodDef`; untyped source never enters `FunctionDef`. Root `self` receivers, defaults, mixed typed/untyped headers, and other forms outside the two profiles remain `Unsupported`; Pin-valid deferred forms are not mislabeled invalid syntax.

`MethodParser` remains the nominal-method adapter and reuses the same prefix and parenthesized-list driver. It preserves its current receiver, default-parameter, `SelfType`, progressively bound parameter, method-body, and scope behavior. Both adapters use the existing `MethodDef` projection: ordered signature/body children, exact name and definition spans, and exact `end_span` ownership. Shared syntax parsing does not make host placement or capabilities interchangeable.

The root projection reuses existing MethodDef node-shape, source-span, and tree checks. Its untyped profile has no type/default/SelfType child that would require nominal-only type-slot ownership. No new owner index or root-span-equals-full-source invariant is introduced: `SyntaxTree` validates a structural superset, and `Parser.parse` owns language admission. Root definitions do not enter nominal member inventories.

The production surface is `definition_grammar_parser.cr`, `function_definition_parser.cr`, `method_parser.cr`, `parser.cr`, and the `src/adamas_v2.cr` require wiring. Existing validators and downstream consumers remain unchanged. Preserve nominal-only default/receiver authorization and independent binding, return, exception, loop-transfer, and call-block checks.

## Admission and guard boundary

| Form | Candidate result | Boundary |
| --- | --- | --- |
| Existing typed root function form | Existing `FunctionDef` shape | Existing typed free-function inventory and lowering contract only |
| Ordinary untyped root definition: identifier name, zero or more required untyped identifier parameters, with parentheses optional only for zero parameters | Root-owned `MethodDef` | Syntax admission only; no native grant |
| Existing nominal method forms | Existing `MethodDef` shape | Nominal source ownership and method capabilities remain in force |
| Pin-valid root defaults or root `self` receiver | `Unsupported`, no tree | Deferred candidate form, not invalid Crystal syntax |
| Unparenthesized root parameters, nested named definition, malformed header, or missing `end` | No tree; `Rejected` only where source-backed invalid-syntax classification applies | The focused/full regression gates pass; Pin-valid forms outside the two admitted profiles remain `Unsupported` |
| Any other unmeasured definition form | `Unsupported`, no tree | Do not extrapolate from fixture spelling |

`ProjectFunctionInventory` in `src/adamas_v2/native/project_function_inventory.cr` continues to index only `FunctionDef`. This grammar change adds no native node, lowering rule, or inventory membership: root `MethodDef` remains outside native support, alone or beside a typed `FunctionDef`. Syntax admission is not a native grant.

## Verification result and residual boundary

Focused-02 passed 490 examples with zero failures, errors, or pending examples. Its [result](</opt/mldata_ssd/adamas-v2/common-definition-gates-20261022-01/focused-02/result.json>) SHA-256 is `ac6131d6d32755d74ec753c8bd23bfd4be7af6facc13d32a677a9c3561968a96`; its [root audit](</opt/mldata_ssd/adamas-v2/common-definition-gates-20261022-01/focused-02/root-audit.json>) SHA-256 is `c3eae2fa919f7fd5e3670e8090631d637f572c1dba39e52393bb18dd535d8108`. Full-02 passed 3,104 examples with zero failures, errors, or pending examples; its [result](</opt/mldata_ssd/adamas-v2/common-definition-gates-20261022-01/full-02/result.json>) SHA-256 is `b888e93daad90440e67278e695f8a076f2de367d06f35928a88691624d2d0571`, and its [root audit](</opt/mldata_ssd/adamas-v2/common-definition-gates-20261022-01/full-02/root-audit.json>) SHA-256 is `272946129288351e8bab5951d55409c9e640392d46242d5cb2d6c5ea18cf2452`. The earlier full-01 stdout summary has no terminal receipt and is partial evidence, not a second passing run. Format-02 passed formatting and `--check` on the exact 11 Crystal paths; its [result](</opt/mldata_ssd/adamas-v2/common-definition-gates-20261022-01/format-02/result.json>) SHA-256 is `ba50a3dbe1d78d48692e8e7e49d814972ec06d8d7bdff9d04db99afac6eeef08`, and its [root audit](</opt/mldata_ssd/adamas-v2/common-definition-gates-20261022-01/format-02/root-audit.json>) SHA-256 is `9bdc2b5510fd229f8edd522233fd5a08e2347fb4789b175977e00b262e1055ea`.

The audited whole-root differential covers 166 rows: 129 normalized payload matches, 20 distinct both-refused outcomes, 16 incomparable rows, and one `unsupported_gap`. The 149 prior rows are unchanged; the 17 additions comprise four matches, nine incomparables, and four distinct refusals. The comparator exits 1 for these recorded non-match/coverage outcomes. Five arithmetic rows remain incomparable because both closed normalizers stop at `operator+` and emit no raw or normalized AST, so they do not establish AST equivalence; four default/self-boundary rows are also incomparable. The [receipt](</opt/mldata_ssd/adamas-v2/whole-ast-diff-me0z4dgc/receipt.json>) SHA-256 is `8a5c54fa8fb3fa43a63ff2bacc218c4d16667542b2796db0d626255cb222a08f`; the [root audit](</opt/mldata_ssd/adamas-v2/whole-ast-diff-me0z4dgc/root-audit.json>) SHA-256 is `3718652951286d6e205acb95fe7ac79a74c667b89c251c623a8e05f08e0a9cf5`.

The fresh source capture contains 193 units (192 repository units and one pinned `sync/mutex.cr` unit): 60 `Complete`, 133 `Unsupported`, and zero `Rejected`. It preserved all 60 prior `Complete` units and all 192 prior unit statuses, with no `Complete` gain. Capture status is `Stable / Rejected / NotReady`; this is a no-regression census, not source closure. The [report](</opt/mldata_ssd/adamas-v2/source-closure-grammar-20261019-01/common-definition-source-capture-20261022-01/capture-01/probe-report.json>) SHA-256 is `96d8982f66f68b67a82cf75d7a8180bd4a7347088d56eecbfd74dfdab06b0625`, the [receipt](</opt/mldata_ssd/adamas-v2/source-closure-grammar-20261019-01/common-definition-source-capture-20261022-01/capture-01/receipt.json>) SHA-256 is `89eea7e26ad52c9814b4ee28858e1b756345443521847ff73428bc3de279d251`, and the [root audit](</opt/mldata_ssd/adamas-v2/source-closure-grammar-20261019-01/common-definition-source-capture-20261022-01/capture-01/root-audit.json>) SHA-256 is `e240861c84203b80db271a0f03621296baf41746d134c1002249bcdda8be7d9b`.

These results establish the bounded parser and regression slice only. They do not establish complete AST parity, native compilation/execution, full Crystal compatibility, source closure, or any `S0 → S1 → S2 → S3` bootstrap stage.

## Falsifiers and verification

Keep the Pin packet as the syntax oracle and retain these regression and refusal boundaries:

- typed root definitions retain their exact `FunctionDef` shape and inventory behavior;
- ordinary untyped root definitions produce root-owned `MethodDef`, while equivalent nominal definitions remain nominally owned;
- parameterless root definition without parentheses is admitted; unparenthesized parameters, nested definitions, malformed delimiters, and missing `end` publish no tree;
- Pin-valid root defaults and root `self` receiver are not mislabeled `Rejected`;
- source-owner validation rejects only a violated existing source/span/geometry invariant or an illicit capability transfer. A nominal `MethodDef` subtree being used as the root of the public structural `SyntaxTree` is not by itself a forgery; do not require constructor admission to equal `Parser.parse` admission or add a whole-source ownership scan for that purpose;
- direct `NativeSlice` and project lowering both report unsupported for a parsed root `MethodDef`, both alone and beside a typed `FunctionDef`. The typed function remains inventoried, but it cannot mask or silently discard the unsupported root declaration.

The strongest counterexample is a root `MethodDef` that is accepted by the syntax validator but either gains nominal-only authority through reparenting or is silently omitted by project lowering. A second is any typed root change that alters `FunctionDef` children or causes `MethodDef` to enter the free-function inventory. Either falsifies the design.

## Definition of Done and rollback

The bounded parser/regression gate is complete: focused-02 and full-02 passed on audited inputs. The AST differential and source capture are recorded with their residuals above; neither is treated as a green full-parity or closure gate. The current boundary preserves the typed `FunctionDef` contract, projects ordinary untyped root definitions to root-owned `MethodDef`, keeps root default/self/mixed forms unsupported, and adds no native support. No native compilation/execution, full Crystal compatibility, or bootstrap readiness is established. The full-suite invocation template is:

```sh
python3 -I -B -S scripts/test.py --crystal "$CRYSTAL_PIN" --temp-root "$SSD_RUN/scratch" -- --error-trace
```

At the frozen implementation inputs, expect 3,104 examples with zero failures, errors, and pending examples. The supervised run also checks stability of all 786 declared input hashes and removes its owned scratch. The audited run predates these documentation edits; final documentation bytes were not in its input snapshot.

Keep parser, adapters, owner validation, direct regression tests, and native refusal tests in one atomic feature change. Roll back the change as a unit if a typed function changes shape/inventory membership, a source-owner forgery passes, a former nominal method loses supported behavior, or either native path silently succeeds with an untyped root definition. Refresh evidence when the Pin profile, parser entry routes, method owner validation, or native inventory/lowering changes.
