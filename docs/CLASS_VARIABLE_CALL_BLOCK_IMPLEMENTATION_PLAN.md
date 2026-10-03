# Class-variable compound assignment in receiver-call blocks

**Status:** VERIFIED for the bounded parser, ownership, projection, preservation,
native-guard, suite, and closure-status checks listed below. The broader Crystal
and bootstrap goals remain open.

**Risk and rollback:** This CAUTION-tier syntax change admits three operators in
new parser statement slots. If an owner, visibility, projection, or native guard
fails, restore the call-block `Unsupported` guard and remove only this block
owner admission; retain existing direct nominal and ordinary method behavior.

## Contract

The slice admits class-variable `+=`, `-=`, and `*=` as a direct receiver-call
block statement or the RHS of one ordinary local `Assign(Var, OpAssign)` in that
block. The owner chain is a direct nominal method body, optionally through the
existing `Expressions` wrapper, followed by exact `CallWithBlock[Call, Block]`
slots. Nested receiver blocks repeat those slots. An outer private nominal
declaration is allowed. Control-body, expression, call-argument,
visibility-wrapped-method, and unrelated assignment corridors remain excluded.
Failures publish no partial tree. Scalar lowering and native compilation remain
fail-closed for these nodes.

## Verified evidence

- The focused parser/topology run passed 144 examples; the direct native guard
  passed 20 examples. Direct lowering and same-source native compilation return
  `UnsupportedSyntax` without output, executable, or staging artifacts. Records:
  [focused](../.cache/oracle/verification/class-variable-call-block-implementation/runs/class-variable-callblock-focused-impl-20261002-01/record.json)
  (`aff10846…`) and
  [native](../.cache/oracle/verification/class-variable-call-block-implementation/runs/class-variable-callblock-native-impl-20261002-02/record.json)
  (`b4699a95…`).
- Thirteen immutable full-AST fixtures match 143 pin nodes and 16 Block-to-Call
  owner relations. Eight malformed-wire guards, four explicit-schema guards,
  and one visibility-wrapped-method guard pass ([record](../.cache/oracle/verification/class-variable-call-block-implementation/runs/class-variable-call-block-full-ast-final-07/record.json),
  `486660cd…`).
- All 103 prior SourceSpan rows pass across 56 legacy, 45 shared-types, and 2
  mixed selectors. The public nominal CLI passes 43 pin checks and 25 AST
  comparisons; one row changes from `Unsupported` to pin-matching admission.
  The earlier derived transition check is historical. See the
  [preservation record](../.cache/oracle/verification/class-variable-call-block-implementation/preservation/runs/pres-source-span-20261002-02/record.json)
  (`a1e173c7…) and
  [public CLI record](../.cache/oracle/verification/class-variable-call-block-implementation/preservation/runs/public-nominal-transition-20261002-01/record.json)
  (`15d27d03…`).
- The changed-path formatter check passes. The full suite passes 356 examples
  with 0 failures, errors, or pending examples. Its 184-byte linker-warning
  stderr is retained in the record; it is not an empty-stderr run.
- The closure-cap harness passes 32 tests, including accept-50/reject-51. The
  refreshed bounded closure has 50 members, 493,493 source bytes, 54 local
  edges, 7 external edges, and 5 external names. Pin accepts all 50; candidate
  status is 1 `Complete` and 49 `Unsupported`. Full-projection and parity fields
  remain open.

The unchanged `source_revision.cr` and `scalar_ir.cr` rows now select
untyped-method-parameter diagnostics at `[710,711)` and `[982,983)`, after their
former operator spans `[502,504)` and `[795,797)`. This shows the former block
operator is no longer the selected terminal issue; it does not show either file
completes or has a matching AST.

The dedicated ownership-validator module raised the member ceiling from 49 to
50; the harness accepts 50 and rejects 51. Per-file and aggregate byte limits,
timeout, captured-output, pin-sample, nesting, parser-node, and AST-depth limits
are unchanged. The closure command uses its own canonical bounded subprocess
path; wrapper qualification does not extend to that CLI or capture helper.

The root-authenticated adversary verdict is **ROBUST within these recorded
owner slots, 13 projection fixtures, preservation checks, fail-closed consumer
guards, full suite, and bounded closure-status capture**. This slice does not
establish update/runtime semantics, native execution, full-source AST parity,
full Crystal/stdlib compatibility, LSP readiness, or S0–S3 bootstrap.

## Reproduction anchors

The exact captured checker invocation contains 13 ordered pairs and explicit
`call-block-full-ast-v1` Def and AST selectors. Its immutable record is the
source of exact wire paths and argv:

```sh
python3 spec/frontend/check_class_variable_call_block_projection.py \
  --def-schema call-block-full-ast-v1 \
  --ast-schema call-block-full-ast-v1 \
  --pair <wire-01> spec/frontend/fixtures/parser_class_variable_call_block_class_receiver_method_plus.json \
  --pair <wire-02> spec/frontend/fixtures/parser_class_variable_call_block_module_receiver_method_minus.json \
  --pair <wire-03> spec/frontend/fixtures/parser_class_variable_call_block_ordinary_method_block_local_rhs_plus.json \
  --pair <wire-04> spec/frontend/fixtures/parser_class_variable_call_block_ordinary_method_body_expressions_preceding_literal_plus.json \
  --pair <wire-05> spec/frontend/fixtures/parser_class_variable_call_block_ordinary_method_minus_direct.json \
  --pair <wire-06> spec/frontend/fixtures/parser_class_variable_call_block_ordinary_method_nested_bare_plus.json \
  --pair <wire-07> spec/frontend/fixtures/parser_class_variable_call_block_ordinary_method_nested_call_rhs_star.json \
  --pair <wire-08> spec/frontend/fixtures/parser_class_variable_call_block_ordinary_method_nested_local_rhs_minus.json \
  --pair <wire-09> spec/frontend/fixtures/parser_class_variable_call_block_ordinary_method_plus_direct.json \
  --pair <wire-10> spec/frontend/fixtures/parser_class_variable_call_block_ordinary_method_scalar_ir_local_rhs_plus.json \
  --pair <wire-11> spec/frontend/fixtures/parser_class_variable_call_block_ordinary_method_source_revision_local_rhs_plus.json \
  --pair <wire-12> spec/frontend/fixtures/parser_class_variable_call_block_ordinary_method_star_direct.json \
  --pair <wire-13> spec/frontend/fixtures/parser_class_variable_call_block_private_outer_class_star.json
```

The corresponding projection record is
`.cache/oracle/verification/class-variable-call-block-implementation/runs/class-variable-call-block-full-ast-final-07/record.json`.
The final closure manifest, run, and result are indexed in the
[evidence packet](../.landmark/evidence/class-variable-call-block-syntax.json)
and [closure baseline](SOURCE_CLOSURE_BASELINE.md). The closure CLI was run
through its canonical bounded route, separately from the qualified wrapper.

## Next frontier

The next whole-source frontier is untyped parenthesized ordinary nominal method
parameters. Require a new falsifier and scoped design before implementation.
After commit, a manifest-only publication check may bind identical bytes to a
clean HEAD; it cannot replace the dirty-snapshot executions above.
