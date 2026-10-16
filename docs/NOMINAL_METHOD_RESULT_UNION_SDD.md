# Nominal Method Result Path Unions — Frontier SDD

Document status: **scoped parser, projection, and native-refusal gates verified; bootstrap remains open**

Current frontier: direct flat Path-arm unions in receiver-free nominal method result slots.

Bounded context: source-owned type parsing and immutable syntax-tree ownership.

Anchor: `src/adamas_v2/cli/pinned_crystal_profile_paths.cr:13`, byte `[507,508)` (`|`).

## Admitted surface

Admit a flat `UnionType` of two or more direct `Path` arms as the final result child of a `MethodSignature` owned by an existing receiver-free nominal `MethodDef`. Preserve the existing class, module, struct representation, direct-member, and visibility-wrapper owner corridors. The current owner validator permits `private` and `protected` wrappers; ordinary public methods use direct membership. Do not add a public visibility wrapper route. The result union must be the root annotation; no `GenericType`, `GroupedType`, or `NilableType` may wrap it or occur in its arms.

Grant this position a dedicated Path-union composition permission. Do not reuse `Measured`, which also admits grouping. Keep `NominalMethodResult` generic application behavior unchanged, and do not pass union permission into `GenericArgument` descendants. Private/protected methods use a separate `VisibilityNominalMethodResult` position with this union permission but no Generic-application permission; their `Array(Int32)` result remains outside this slice. Reuse the existing `UnionType` and `Path` nodes; no schema, wire-kind, profile, or native-execution change is in scope.

## Rejected surface and retained guards

- Top-level `FunctionSignature` results and receiver-qualified (`def self.f`) results remain outside this permission.
- Direct unions in nominal method parameters remain outside this permission.
- A direct Generic result such as `Array(Int32)` retains its existing rule for ordinary direct nominal methods; `Array(Int32 | String)` remains rejected. Private/protected Generic results remain guarded by their existing parser position.
- Grouped results `(Int32 | String)`, nilable arms (`Int32 | String?`), Generic arms (`Int32 | Array(String)`), and `SelfType` composition remain rejected.
- Existing union ownership for function parameters, instance-variable parameters, getters, module aliases, and IsA targets remains unchanged.
- No general Crystal union support, runtime lowering, or bootstrap-completion claim is made.

## Ownership law

Parser permission is necessary but insufficient. The composition owner validator must independently prove that the Union is the direct final child of a `MethodSignature`; the signature is the exact signature child of a `MethodDef`; and the method is accepted by `ReceiverFreeNominalMethodOwnerValidator` with only its existing visibility-wrapper allowance. The union must be flat and every ordered child must be a source-authenticated `Path` arm. Reject any crossed GenericArgument edge, wrapper, non-result slot, receiver method, top-level function, or other owner. Preserve fail-closed exceptions; do not catch or downgrade forged-tree failures.

## Falsifier roster

### Positive source cases

1. The exact anchor in `pinned_crystal_profile_paths.cr:13` parses `Complete`. Assert the result is a direct `UnionType` with ordered `Path` children, exact node spans, the pipe byte, and the receiver-free nominal owner chain.
2. A minimal direct-member nominal class control parses `Complete`:

   ```crystal
   class C
     def f(value : String) : Int32 | String
       value
     end
   end
   ```

   Include a zero-parameter result and the existing private/protected wrapper cases. Add module/struct cases only where their existing owner path is already admitted; public methods remain direct `MethodDef` members rather than a new wrapper form.
3. `def f() : Array(Int32)` remains a Complete donor control.

### Negative source cases

Retain tree-free rejection for the existing top-level result union and nominal `self` union cases. Add or preserve exact checks for:

```crystal
class C
  def self.f() : Int32 | String
    1
  end

  def nested() : Array(Int32 | String)
  end

  def grouped() : (Int32 | String)
  end

  def nilable_arm() : Int32 | String?
  end

  def generic_arm() : Int32 | Array(String)
  end
end
```

Each case remains rejected at its established earliest parser boundary; do not weaken neighboring parameter, generic, or wrapper guards.

### Forged-owner cases

Independently assemble source-valid Path leaves and a flat Union, then attempt to place it in a top-level `FunctionSignature` result, receiver-method result, nominal method parameter, and a nested Generic result argument. Each must fail validation. Also verify a grouped/nilable wrapper cannot carry the direct result permission. Keep the existing Generic-result nested-union forgery as a regression control.

## DoD and observed results

- Baseline RED was a focused header/unit run (67 examples): it exposed the missing nominal result-union classification at `|` and an independent signature-layout failure. It did **not** parse the complete production profile-path source.
- Focused frontend plus native fail-closed guard passed **77 examples**, with zero failures, errors, or pending cases. The native guard confirms the admitted parser tree still fails closed in native compilation and preserves output safety; it does not establish native support.
- The public Crystal roster passed **157 specs / 1,905 examples**, with zero failures, errors, or pending cases. The root-audited pre/post input set contained 326 source/spec entries and matched current bytes.
- Fresh candidate parsing of `src/adamas_v2/cli/pinned_crystal_profile_paths.cr` (645 bytes, SHA-256 `445d21f6f0d5c6dc97bdccd80f43a38658bd1c262db5f8698fd99c698276cb90`) returned `Complete`.
- The final combined projection checker passed under `python -I -B -S` (exit 0, empty stderr): 14 historical Pin fixtures (133 nodes / 750 source bytes) and four unique union-result cases (7, 10, 8, and 46 nodes; 71 total) had exact AST equality. Arm-overlap, grouping, result-slot, and wrong-private-empty-body-point mutations were rejected.
- The private Path-result control with a numeric body emitted the same AST, ref IDs, and node count under the old committed normalizer (SHA-256 `37e57d91c488f33b71c61b84f1e1e239b6b34ff9d5f115c0145a5c1f66103a5b`) and the current normalizer (SHA-256 `69ec0ab74266baa31fa1c451272763a77a2f8839fb5c7b59b9f9644507b044b3`): 6 nodes / 11 refs. This is a stability control for that input, not private Path Pin parity or an empty-body comparison; the existing numeric-kind/`number_kind` mismatch is outside this slice.
- The refreshed 38-row historical set classified 16 prior eligible rows plus the production source as `Complete`, 4 malformed inputs as `Rejected`, and 17 rows as expected `Unsupported` under existing checker constants. This is not a 16/22 projection-parity claim; unsupported and rejected rows are not parity passes.
- The fresh 169-source inventory reported 25 `Complete`, 1 `Rejected`, and 143 `Unsupported`. The next source barrier is the direct receiver-method named key at `lex_scan_candidate.cr:311`; the generic argument rejection in `compile_command.cr` also remains.
- Exact AST equality is established for the 14 historical Pin fixtures and four union-result cases listed above. No private Path Pin parity is claimed. The new named-key frontier and `compile_command.cr` rejection remain open; this SDD does not imply whole-source compatibility or bootstrap completion. Evidence expires if the anchor, type-owner rules, projection code, checker, or pinned Crystal AST changes.

## Implementation boundary

Implementation boundary: `src/adamas_v2/frontend/type_parser.cr`, `src/adamas_v2/frontend/type_composition_ownership_validator.cr`, `src/adamas_v2/frontend/syntax_node_callable_validator.cr`, and `src/adamas_v2/frontend/nominal_member_parser.cr`; `spec/frontend/union_type_syntax_spec.cr`, `spec/frontend/union_type_guard_spec.cr`, and `spec/native/nominal_method_result_union_guard_spec.cr`; and the projection path in `tools/candidate/source_span_pin_normalizer.py`, `tools/candidate/source_span_type_composition_projection.py`, and `spec/frontend/check_union_type_projection.py`. Callable validation classifies `UnionType` as a possible result root; composition ownership separately decides whether the nominal receiver-free route is authorized. The visibility dispatcher passes the dedicated non-Generic result position only for receiver-free private/protected definitions. Projection uses the union-empty `Nop` point only for the admitted union result root; existing private Path output remains a required control, and wrong-point placement must be rejected. No node schema, wire format, or native lowering change is in scope.

## Evidence state

The 67-example baseline RED is limited to the focused header/unit fixture and must not be described as a full production-source parse. Root independently audited the 77-example focused/native gate, the 157-spec public gate, the 326-row stable input snapshot, and the final combined Python comparator. The worker report is `/opt/mldata_ssd/adamas-v2/union-method-result-preservation-20261016-07/final-checker-evidence.json` (SHA-256 `642ee8f11515e65afcf66e3e7c40ee630437497d0b68c395bba22638c87e2297`); root's replay is `/opt/mldata_ssd/adamas-v2/nominal-result-union-final-20261016-02/reports/root-final-python-audit-20261016-01/result.json`. The old-versus-current normalizer comparison is `/opt/mldata_ssd/adamas-v2/union-method-result-preservation-20261016-06/actual_head_comparison.json` (SHA-256 `448f8707a1718f8c929bcdd4d4ae00312983bd493f40986e736a6f77e1ee1fd2`). Refresh parser, owner, projection, checker, or pinned-AST evidence after any of those inputs changes.
