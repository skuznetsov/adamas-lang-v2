# Comparison-chain normalization — implementation plan

**Status: VERIFIED for the bounded primitive comparison-chain subset on the manifested native profile; see the [evidence packet](../.landmark/evidence/comparison-normalization.json).** The comparator retains its 89-row baseline within the hard 100-row cap. The increment admits three guarded-chain outcomes and keeps the fourth mixed Bool/Int32 chain fail-closed. Preserve all other regressions, including mixed-precedence and parenthesized controls. The cap is a limit, not a target; put any additional distinct control in focused native specs rather than dropping an existing row.

## Scope

Implement the bounded Int32/Bool comparison chain described in `COMPARISON_NORMALIZATION_SDD.md`. Keep the source parser's nested Call AST and grouping unchanged. `===`, user-defined Adamas methods, mixed-type equality, Bool ordering, general exceptions, and whole-Crystal compatibility remain outside this increment. The pin accepts some mixed-type equality, but this candidate slice fails closed for it. `InstanceVar` remains Unsupported because neither the bounded parser nor native IR represents it, even though the pin rereads it like a plain `Var`.

## Implementation paths

- `src/adamas_v2/native/scalar_ir.cr` — add validated immutable chain/operator/evaluation-policy data.
- `src/adamas_v2/native/scalar_lowering.cr` — recognize the pinned nested-Call chain shape, preserve explicit grouping and precedence, type-check each pair, and fail closed for unsupported edges.
- `src/adamas_v2/native/llvm_scalar_backend.cr` — emit ordered short-circuit control flow and Bool result without evaluating later operands early.
- `spec/native/native_slice_spec.cr` and `spec/native/fixtures/native_slice.json` — compiled behavior and pinned debug/release cases; preserve the existing 100-row comparator limit.
- `spec/frontend/fixtures/parser_slice.json` — raw parse AST stays nested Calls and group wrappers; this is parser fidelity, not semantic normalization.

The existing consumers found in this bounded slice are `ScalarLowerer#lower_call`'s two-operand `Compare` construction/chain guard, `ScalarTree` validation/type storage, and `LLVMScalarEmitter#emit_comparison`. Search again at implementation time; this inventory is not a claim that no other consumer exists.

## RED-first sequence (completed)

1. Freeze the admitted signed-arithmetic baseline and record its source, fixture, and CLI hashes. Do not use a stale native CLI. Focused expected outcomes were added for the guarded chain rows; the initial compiled run exposed the unsupported behavior before implementation. Keep parser-comparison rows separate from native status: the pin accepts `1 == 2 < 3`, `true == 1 < 2`, `true == false == false`, and `1 < 2 < 3` as syntax, while candidate support can still reject mixed operand types.
2. Add the chain IR contract and validator before backend lowering. Fit the representation into immutable `ScalarNode`: a new kind, each ordered lowered operand exactly once as a same-tree child `NodeRef`, the parser-owned outer comparison span, immutable copied operator/policy metadata, and Bool in the existing tree type table. Keep the current postorder/single-parent invariant; do not synthesize pairwise Compare nodes sharing a middle ref. A chain with `n` operators needs `n + 1` operands, exactly `n` allowed operator tags, and one middle policy per middle operand. Lower and type-check every operand and edge before publication, regardless of constant runtime short-circuit. Invalid arity, foreign/stale references, unresolved or unsupported tail syntax, an unknown middle kind, or an invalid edge type must publish no typed tree/artifacts.
3. Normalize only the pinned comparison receiver spine: when a comparison's `obj` is itself a comparison Call, join that receiver path; never recursively collect comparison Calls from a RHS. Treat `ExpressionsParen` as opaque while following the receiver spine, while still allowing an outer chain to use a grouped expression as one operand. For example, `1 == 2 < 3 == 4` must retain `(3 == 4)` as an RHS expression, yielding a static `Int32 < Bool` error, not a longer flattened chain. Type-check every edge independently: ordered ops require Int32/Int32; equality/inequality require same exact Int32 or Bool. Thus `1 == 2 < 3` is supported; `true == 1 < 2` remains Unsupported; pinned-invalid `1 < 2 == true` remains a diagnostic.
4. Emit a left-to-right chain state machine in LLVM. Branch false to one result path and branch true to the next edge. Choose reuse policy from raw syntax: only an ungrouped NumberLiteral is reused as a constant; a plain `Var` gets a fresh read at each comparison; BoolLiteral, ExpressionsParen (even around a variable/literal), and other supported middle expressions materialize once. `InstanceVar` remains Unsupported. Later operands are conditionally evaluated: preserve exact-type writes to prebound locals only if the existing flow rules admit them, and keep fresh bindings there Unsupported. The first pair's operands execute in source order. All syntax/type validation is already complete, but do not execute operand IR eagerly or let a later DCE pass erase a required middle expression.
5. Run focused specs, exact formatter, parser AST comparison, and the complete native differential in both modes. Root/adversary review must try mixed precedence, short-circuit overflow, mutation order, and grouping before increment admission.

## Minimum discriminating cases

Keep each distinct current regression. Update the three admitted guarded-chain outcomes and retain the mixed-type guard, then add only missing cases from this table within the remaining cap; focused specs can carry additional distinct checks if the fixture limit is reached:

| Source | Expected candidate outcome |
|---|---|
| `1 == 2 < 3` | `VALUE_BOOL false`; cross-operator chain, all edges Int32. |
| `1 == 2 < 3 == 4` | `InvalidType`/no artifacts: pin follows the receiver spine and leaves `(3 == 4)` as an RHS expression; this also checks a statically invalid tail after a false prefix. |
| `true == false == false` | `VALUE_BOOL false`; guards against left-associated Bool comparison. |
| `1 < 2 < 3 < 4 < 5` | `VALUE_BOOL true`; validates more than two edges. Add if absent from the preserved baseline. |
| `3 < 2 < true` | InvalidType/no artifacts despite a false constant first edge; all operands and edges are statically checked. |
| `true == 1 < 2` | Unsupported/no artifact; pinned source is valid, but the first equality edge mixes types. |
| `3 < 2 < (2147483647 + 1)` | `VALUE_BOOL false`; overflow expression is not evaluated. |
| `1 < 2 < (2147483647 + 1)` | `OVERFLOW`; same tail is evaluated after true prefix. |
| `x = 2; 1 < (if true; x = x + 1; x; else; x; end) < 5; x` | `VALUE 3`; the already-bound local changes once in a complex middle `if`. Confirm candidate parser completion and pin outcome before use. |
| `false == (1 < 2) == false` | `VALUE_BOOL false`; pin treats the group as one middle operand and still normalizes the outer receiver spine. Naïve nested Bool equality would return true. |
| `1 < 2 == true` | Native diagnostic/no artifact; the pin rejects this mixed nested comparison under pinned precedence. Preserve this distinct baseline case. |

The current 89-row baseline already has distinct controls for `1 == 2 < 3`, `true == 1 < 2`, `true == false == false`, `1 < 2 < 3`, pin-invalid `1 < 2 == true`, and parenthesized comparisons. Preserve them and update the three admitted chain outcomes; keep the mixed-type fourth case guarded as Unsupported. Add only the missing discriminators: a four-edge chain; receiver-spine RHS case `1 == 2 < 3 == 4`; dead-tail invalid type `3 < 2 < true`; grouped-middle case above; false-prefix and true-prefix checked-overflow controls; and the complex-middle `if` case. Check for duplicate names before adding rows; all cases together must remain within the 100-row cap. Keep parenthesized assignment outside this parser slice rather than using it as an admitted evaluation-order claim.

The upstream mutating-comparator probe is a pin-only check until Adamas supports method definitions/overloads. Once that frontier exists, reuse the probe to require a fresh Var read: upstream prints `false\n200\n`; a snapshot-only implementation prints the wrong Boolean.

## Verification commands and expected signals

Use the canonical oracle and toolchain manifest already required by `docs/SCALAR_CONTROL_PLAN.md`; set `ORACLE_SOURCE` to `.cache/oracle/crystal-73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/source`, `CRYSTAL_BIN="$ORACLE_SOURCE/.build/crystal"`, `CRYSTAL_PATH="$ORACLE_SOURCE/lib:$ORACLE_SOURCE/src"`, a fresh private `CRYSTAL_CACHE_DIR`, the declared CLT `SDKROOT`/`DEVELOPER_DIR`, and unset inherited `LDFLAGS`/`CPPFLAGS`.

```sh
set -eu
python3 scripts/prepare_oracle.py --verify --manifest tools/oracle/oracle-manifest.json
"$CRYSTAL_BIN" spec spec/frontend/lexer_spec.cr spec/frontend/parser_slice_spec.cr spec/native/native_slice_spec.cr
"$CRYSTAL_BIN" tool format --check src/adamas_v2/native/scalar_ir.cr src/adamas_v2/native/scalar_lowering.cr src/adamas_v2/native/llvm_scalar_backend.cr spec/native/native_slice_spec.cr
python3 tools/candidate/compare_parser_slice.py --fixture spec/frontend/fixtures/parser_slice.json --candidate tools/candidate/parser_slice_projection.cr --crystal "$CRYSTAL_BIN"
"$CRYSTAL_BIN" build tools/candidate/native_slice_cli.cr -o /private/tmp/adamas-comparison-cli
python3 tools/candidate/compare_native_slice.py --candidate /private/tmp/adamas-comparison-cli --crystal "$CRYSTAL_BIN" --fixtures spec/native/fixtures/native_slice.json --target aarch64-apple-darwin25.6.0 --llvm-tool-dir /opt/homebrew/opt/llvm/bin --modes debug,release --manifest tools/native/toolchain-manifest.json
```

Expected signal: focused tests/formatter pass; parser comparison preserves pin-equivalent raw AST and source grouping; all fixture outcomes match the pinned product/harness in debug and release; failed/unsupported inputs leave no output artifacts; no `MAX_FIXTURES` increase. A passing slice is only evidence for its named operators and target.

## Risks, rollback, and stop conditions

**Risk: CAUTION.** This changes typed semantics and runtime control flow. During implementation the fail-closed guard remained until the representation and short-circuit emitter were ready. The admitted primitive subset uses that representation. Unsupported edges, source-ownership failures, invalid evaluation policies, and validation or publication failures fail closed before code generation or artifact publication, with the layer-appropriate `Unsupported`, `InvalidType`, or `Internal` outcome.

Rollback only the comparison-chain delta in the three native paths and its added test/fixture rows; preserve the signed arithmetic and scalar-control work. Stop and retain the guard if the 100-row budget cannot hold a discriminating suite, if the pin and parser AST do not expose the chain shape needed for exact lowering, or if optimized/debug behavior differs. Do not fix a failing differential by weakening the expected pin result or by comparing only aggregate pass counts.

## Evidence and residuals

The pinned source anchor is [`normalizer.cr:100-126`](https://github.com/crystal-lang/crystal/blob/73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/src/compiler/crystal/semantic/normalizer.cr#L100-L126); lazy `And` expansion is [`literal_expander.cr:352-383`](https://github.com/crystal-lang/crystal/blob/73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/src/compiler/crystal/semantic/literal_expander.cr#L352-L383). The canonical pin and its narrow probes are identified in the companion SDD. A local pin-only runtime probe at `/private/tmp/adamas-comparison-draft/pin_chain_mutation.cr` (SHA-256 `6a44dfdedea1ee45d9fce88530d29dfc0674d9906906b0ae6e647a921248cdb8`) observed Var reread behavior. No Adamas chain implementation, native differential, or full compatibility claim is established by this plan.

## Increment 3 — comparison normalization (VERIFIED bounded scope)

The admitted increment is limited to the primitive Int32/Bool comparison-chain subset on the manifested `aarch64-apple-darwin25.6.0` profile. The receiver-spine normalization preserves source order, short-circuits runtime evaluation, checks every operand and edge statically, and follows Crystal's source-kind-specific middle-operand policy. It does not claim general overloaded-comparison or full Crystal compatibility.

Evidence: [comparison-normalization packet](../.landmark/evidence/comparison-normalization.json). The frozen matrix retained all 89 baseline rows and has 96 native rows, with three guarded chain outcomes admitted and the mixed-type guard retained. The parser differential covered 158 rows / 117 AST comparisons; the native matrix covered 96 fixtures in debug and release; the scoped adversary covered 12 cases and repeated five artifact hashes. Full compiler, LSP, stdlib, and S0→S3 bootstrap remain unadmitted. The next proposed frontier is typed first-order functions.
