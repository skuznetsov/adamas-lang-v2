# Native local compound-assignment slice

**Status: VERIFIED within the bounded native slice and the exact Gate-03 snapshot.** The run covers already-bound initialized local `Int32` variables using `+=`, `-=`, and `*=`, with old-value read before one RHS evaluation, checked arithmetic, and a same-slot store only on the non-overflow continuation. It does not establish general Crystal runtime or exception parity.

## Scope and behavior

This native slice consumes parser-owned local `OpAssign` nodes only when the target is an already-bound local `Var`, the operator is one of `+=`, `-=`, or `*=`, and the existing slot and RHS have type `Int32`. Lowering resolves and type-checks the existing slot before lowering the RHS, appends an old-value `LocalRead`, evaluates the RHS once, constructs a two-child `LocalOpAssignChecked` node in old-read/RHS order, emits the checked signed Int32 operation, and stores to the same slot only after the non-overflow branch. The assignment expression returns the updated value. Source anchors are `scalar_lowering.cr:233-283`, `scalar_ir.cr:336-367`, and `llvm_scalar_backend.cr:386-396,589-602`.

The focused assertions cover result and stored target, nested same-target RHS mutation, one RHS side effect, recursive local frames, a finite loop, both `if` arms, nested right-association, nominal-static method use, checked-overflow branch/store order, malformed operator/span refusal, and unsupported target/type cases. The three native/lowering/refusal spec files contain 17 cases in total. The feature replaces one existing refusal case; the full roster therefore increases by 16 examples.

The frontend admission rules remain those in [LOCAL_OP_ASSIGN_SDD.md](LOCAL_OP_ASSIGN_SDD.md). This document does not widen syntax or claim that the admitted forms have general Crystal evaluation semantics.

## Tested source state and pins

The captured base HEAD was `b10491716cc24e3494eeed99b901beef614c56fb`; the run tested the dirty working-tree snapshot rooted there. The active V5 map has 69 selected coverage rows and 81 syntax kinds. Only the selected `scalar_lowering.cr` coverage binding was refreshed; the map domain, bounds, and kinds were preserved. The V5 coverage map is a selected source-bound syntax domain, not a transitive `require` closure. The gate's bounded physical inventory independently included the new lowering-plan helper.

| Path | Bytes | Lines | SHA-256 |
| --- | ---: | ---: | --- |
| `src/adamas_v2/native/scalar_local_op_assignment_plan.cr` | 1,262 | 39 | `2236c0071b4ce5578f2d5b4be53c631b58ba3bd26dbc1d6afc3b2b99de13e3ea` |
| `src/adamas_v2/native/scalar_ir.cr` | 28,531 | 640 | `b70cd56cbb95de792430951b6e50706afd0e7414cde8d4598a33bcadfd9cf5ed` |
| `src/adamas_v2/native/scalar_lowering.cr` | 28,721 | 645 | `d2eb3ff54994c111cf6fd4c8805be49ef3ba53f8caa308df80c861e0d1c44be1` |
| `src/adamas_v2/native/llvm_scalar_backend.cr` | 39,840 | 926 | `440cba5e1b8311cf51b0cd424aee75a5d4245ef4683aebc61f4ec0daa2d1b204` |
| `spec/native/local_op_assignment_lowering_spec.cr` | 1,011 | 28 | `697eb1b8dc4cc096eec5400be3e1606da1b27e4c3dfa39cbc34ec13683fee685` |
| `spec/native/local_op_assignment_native_spec.cr` | 37,515 | 827 | `71f679db6b836b280ad714afed026653d2448b64dbe90726a58e7f3b477543ae` |
| `spec/native/local_op_assignment_refusal_spec.cr` | 7,814 | 166 | `25bb04a0595ed3784f8082af6ac916c710bbfd4ee1fe89a9bd99200d8e468fe3` |

The active map `tools/candidate/source_closure_candidate_schema_v5.json` is 28,320 bytes, SHA-256 `52305a07959bb94817731fbb0a01771219ec6c108d72118d3d61c95dbb0e77d4`.

## Baseline and gate history

The authenticated baseline at `/private/tmp/adamas-v2-local-op-native-baseline-red-20261014-01/` showed that one source each using `+=`, `-=`, and `*=` parsed as `Complete`, while scalar lowering returned `UnsupportedSyntax` for all three; the three intended lower-success assertions failed. This was a parser-to-lowerer refusal baseline, not native execution.

Gate-01 at `/private/tmp/adamas-v2-local-op-native-postchange-gate-20261014-01/` failed in the focused child at 413 examples (3 failures, 0 errors/pending). The three fixtures placed plain `=` assignment inside parenthesized RHS expressions, which this parser slice refuses as outside its admitted parenthesized-expression form. The failure did not establish a native regression. Gate-02 at `/private/tmp/adamas-v2-local-op-native-postchange-gate-20261014-02/` passed formatting then failed one focused assertion (413 examples, 1 failure, 0 errors/pending): the test expected signed `-5` to be a unary `Call`, while the parser emits a signed `NumberLiteral` and the lowerer emits `Int32Literal(-5)` with the same span. The test-only correction was applied to the native spec; it did not change the parser or implementation.

Gate-03 at `/private/tmp/adamas-v2-local-op-native-postchange-gate-20261014-03/` passed. The runner was `run_native_local_op_assignment_gate_v1_inert.py`, SHA-256 `59cb1e9fd85cb0919d462faeb712428654301602b67120d80cd20c133e240315`. The outer Python 3.12 invocation used the gate package as cwd and stdin `/dev/null`; its 19 bounded child commands used repository cwd under SUP03 SHA-256 `04b0e8a07f765f9cbbd3c35eb729b6ab5a3313ef4e172cf4e76653bd4561f471`.

The captured input file was 4,235,538 bytes, SHA-256 `4475c528bce862d6798c215b65468bde43c47a25db0838b8a5264cb054419c7d`; its canonical physical snapshot SHA-256 was `2410fd6ff2dd71edb4743056413c80c9cec6a50501a3e119080c6ba3c9d4c681`. Before and after snapshots matched. The gate recorded 69 selected source bindings, 151 dynamically discovered specs, 5,483 physical inventory bindings totaling 403,833,071 binding bytes, and a 1,731 direct-`it` lexical lower bound. The outer cache was absent. The 19 child receipts all recorded natural `command_exit`, exit 0, complete EOF streams, reaped children, natural process-group absence, no signal/timeout/output cap/reader error, and verified environment cleanup. The two type-alias producer environments were removed after successful Alias receipt consumption; other environments were removed after group absence.

The exact formatter step checked nine listed Crystal files. The focused suite passed 413 examples with 0 failures, errors, or pending examples. The dynamic full roster passed 1,844 examples across 151 specs with 0 failures, errors, or pending examples. This is 16 more examples than the preceding 1,828-example run on the same base HEAD; the native/lowering/refusal files have 17 cases total because one prior refusal case was replaced. No count of 17 new cases is claimed.

The selected source-span projection matched 15 `OpAssign` nodes: 8 `+`, 4 `-`, and 3 `*`, with 95 projected Pin nodes and 108 candidate references. The four parser-preservation profiles recorded 242 rows and 169 AST comparisons. The gate also passed the V5 loader and wire checks, TypeAlias bridge/projection checks, and native refusal controls. The evidence packet indexes each receipt by path and digest; each receipt binds the raw stream paths, byte counts, EOF flags, and digests.

## Pin observation and relation to candidate tests

The separate four-case Crystal 1.21.1 Pin capture at `/private/tmp/adamas-v2-pin-opassign-nested-cores-7_t7fcbw/run-summary.json` is a Pin-only nested-expression observation. It recorded nested `+=` result/stored target 5/5, nested `-=` with RHS `-5` 5/5, nested `*=` 6/6, and `counter += (calls += 1)` output 313 (result 3, one call, stored target 3). Gate-03's native tests cover the same four core expressions and assert candidate result, stored target, and one RHS effect where applicable. The observation wrappers differ, so there is no raw stdout wrapper-parity claim. The older plain-assignment Pin observation remains historical oracle-only because those RHS forms are refused by this candidate parser.

## Refusals, risk, and claim limits

An absent or uninitialized target is rejected before RHS lowering. Bool, NoValue, non-Int32 values, unsupported operators, malformed source/operator spans, and nonlocal targets remain refused without publishing a scalar tree or executable. ClassVariable refusal remains a separate preservation control; `/=` remains outside this native slice.

Overflow follows the existing backend checked-operation status path. The intrinsic branches before the same-slot store. The tests do not establish an `OverflowError` object, traceback, unwinding, or general Crystal exception parity. The run does not establish custom operator dispatch, other numeric types, other assignment targets, general Crystal or standard-library compatibility, whole-program behavior, ABI stability, self-hosting, or bootstrap readiness.

Evidence expires if any pinned native source/spec, active V5 map or selected consumer, compiler/toolchain, gate runner/supervisor, physical input snapshot, or relevant dynamic spec roster changes. Refresh by preparing a new bounded snapshot and rerunning the reviewed gate; retain any failure and stop without automatic retry.

## Project compilation

The project source validator admits the same local `+=`, `-=` and `*=`
operator spellings as scalar lowering. It checks the source-owned token
between a plain local target and the RHS, then visits both operands.
The existing type, slot and checked-arithmetic rules still apply.
`spec/native/product_compatibility_spec.cr` runs products and observes
their results through a harness compiled from the same snapshot. It
also links a C caller against the generated header and object, exercises
a local required helper, and checks refusal without publication.
