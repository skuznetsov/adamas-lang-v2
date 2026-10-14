# Native local compound-assignment implementation plan

**Status: VERIFIED within the exact bounded Gate-03 scope.** Broader Crystal semantics, general runtime compatibility, and bootstrap remain open.

## Entry state

The tested snapshot was based on HEAD `b10491716cc24e3494eeed99b901beef614c56fb` and included the current native implementation plus the seven pinned source/spec files in [LOCAL_OP_ASSIGN_NATIVE_SDD.md](LOCAL_OP_ASSIGN_NATIVE_SDD.md). The active V5 map retained 69 coverage rows, 81 syntax kinds, and existing bounds; only the selected `scalar_lowering.cr` coverage binding changed. The map is a selected source-bound domain, not a transitive require closure.

The intended contract is already-bound initialized local `Var` targets with `+=`, `-=`, or `*=` where the slot and RHS are `Int32`: read the old value before one RHS evaluation, use checked signed arithmetic, return the result, and write to the same slot only along the non-overflow continuation. Existing type, target, binding, and malformed-source refusals remain in force.

## Observed failures and correction

The baseline RED showed all three operators parsed `Complete` but were rejected by scalar lowering; the three lower-success assertions failed as intended. Gate-01 then failed three focused parser-completeness assertions because its fixtures used plain `=` inside parenthesized RHS expressions that the candidate parser refuses. Gate-02 passed formatting but had one focused failure because the test expected unary `Call` for signed `-5`; the actual parser node is a signed `NumberLiteral`, lowered to same-span `Int32Literal(-5)`. The only repair was to the native spec assertion. It preserved the production implementation and all operator, operand, result, stored-target, debug/release, overflow, RHS-once, and refusal assertions.

The three native/lowering/refusal files contain 17 cases total. The feature replaces one existing refusal case; the signed-literal correction itself only updates assertions in the native spec. The dynamic suite increased from the prior 1,828 observed examples to 1,844, a difference of 16.

## Gate-03 result

The authenticated run is `/private/tmp/adamas-v2-local-op-native-postchange-gate-20261014-03/execution-01/result.json` (86,284 bytes, SHA-256 `6f7b0d8301ffff5f853f7bd66d7337395fcdc4c7ea2a80273ff34a833f680451`). It used runner SHA-256 `59cb1e9fd85cb0919d462faeb712428654301602b67120d80cd20c133e240315` and SUP03 SHA-256 `04b0e8a07f765f9cbbd3c35eb729b6ab5a3313ef4e172cf4e76653bd4561f471`; the outer Python 3.12 invocation used the gate package as cwd and stdin `/dev/null`, while its bounded child commands used repository cwd.

| Check | Observed result |
| --- | --- |
| Exact formatter step | 9 Crystal paths checked; exit 0, no output |
| Focused frontend/native suite | 413 examples, 0 failures, 0 errors, 0 pending |
| Dynamic full suite | 151 specs, 1,844 examples, 0 failures, 0 errors, 0 pending |
| Selected OpAssign projection | 15 nodes matched: 8 `+`, 4 `-`, 3 `*`; 95 Pin nodes / 108 candidate references |
| Parser preservation profiles | 242 rows; 169 AST comparisons |
| Child lifecycle | 19/19 natural exit 0, complete streams, EOF, reaped child, natural group absence, no signal/timeout/cap/reader error; environments removed |
| Prepared/current inputs | raw snapshot SHA `4475c528bce862d6798c215b65468bde43c47a25db0838b8a5264cb054419c7d`; canonical snapshot SHA `2410fd6ff2dd71edb4743056413c80c9cec6a50501a3e119080c6ba3c9d4c681`; before equals after |

All 69 source bindings and the 151-spec roster matched the sealed inputs. The bounded physical inventory recorded 5,483 bindings totaling 403,833,071 binding bytes. The direct-`it` lexical lower bound was 1,731. Retained run artifacts were 8,953,185 bytes against the existing 536,870,912-byte bound; this is the recorded final usage, not continuous peak monitoring.

Gate-03 includes source-identical nested expression cores also used by a separate Pin-only four-case observation. Candidate assertions cover result, stored target, and RHS-once behavior. The Pin wrapper differs; no wrapper stdout parity is claimed. The older plain-assignment Pin cores remain historical oracle-only because the candidate parser refuses those parenthesized assignments.

## Completion and rollback

The DoD for this bounded slice is met at the captured snapshot: format check, focused assertions, preservation projections and refusals, parser profiles, dynamic full roster, stable inputs, and all child lifecycle receipts passed. The evidence packet records the raw result and outer invocation and indexes each per-step receipt, which binds its raw stream paths and digests. No additional run is required for this exact snapshot.

If a pinned source, schema map/consumer, compiler/toolchain, runner/supervisor, physical input, or relevant spec roster changes, this verification expires. Prepare a new input snapshot and rerun the reviewed gate. On a failure, retain all raw evidence and stop; do not retry automatically or weaken assertions.

The native change can be rolled back as one slice by reverting the seven source/spec paths and their active V5 map/consumer binding together, while retaining the hash-named historical map. Do not revert unrelated parser work, committed profile work, or other users' changes. No general Crystal/stdlib behavior, custom operator dispatch, nonlocal target, exception-object/unwinding parity, ABI, whole-program compiler behavior, or bootstrap claim follows from this result.
