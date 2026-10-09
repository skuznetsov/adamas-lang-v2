# Project HIR implementation plan

Status: **VERIFIED within the bounded production slice** at precommit worktree bytes based on HEAD `2638d7cada89a525f250ef7322e1428e36366b2b`. Risk: **CAUTION**, because the slice introduces compiler-internal semantic identity and lookup results. Rollback: revert only the exact HIR-owned implementation, spec, gate, entrypoint, and schema-binding paths; do not revert the preceding brace feature or other work.

## Exact implementation roster

- `src/adamas_v2/semantic/project_hir/project_hir_identity.cr`
- `src/adamas_v2/semantic/project_hir/project_hir_method_inventory.cr`
- `src/adamas_v2/semantic/project_hir/project_hir_call_binding.cr`
- `spec/semantic/project_hir/project_hir_call_binding_spec.cr`
- `src/adamas_v2.cr`
- `tools/candidate/owner_static_method_gate.py`
- `tools/candidate/source_closure_candidate_schema.py`
- `tools/candidate/source_closure_candidate_schema_v1.json`
- `docs/PROJECT_HIR_SDD.md`
- `docs/PROJECT_HIR_IMPLEMENTATION_PLAN.md`

The three production modules are the reviewed v6 prototype logic, with only source comments adapted. The production spec is the reviewed 13-example spec with only production require paths and its header adapted. The entrypoint adds three ordered requires after `semantic/project_nominal_index`. The gate adds one `project-hir` selection and CLI choice only. After entrypoint bytes settle, update only the existing `src/adamas_v2.cr` source hash in both schema files and its JSON line range; preserve the source roster and all non-source JSON/AST fields.

The accepted prototype input shape is deliberately exact: two captured units, one root require whose literal path is `./lib`, and one root-level parenthesized receiver call. Focused fixtures use `main.cr` and `lib.cr`; no claim is made for arbitrary filenames or require topologies, and refusals here do not establish Crystal language invalidity.

## Ordered steps and DoD

1. **Design first:** keep the SDD and this plan ahead of code changes. The design is bounded by the tested v6 scratch witness and its stated residual limits.
2. **Copy and wire:** add the three small modules, adapted spec, three ordered requires, and focused gate selection. Search the gate's `SPEC_MODES`, `command_for`, and CLI choices to verify only the requested mode changed. Do not touch the nominal index, parser, native/backend modules, schema domain, or supervision mechanism.
3. **Refresh source bindings:** compute the final entrypoint SHA-256 and update exactly its existing row in both schema files. Compare each schema against its pre-change value after removing only that hash (and the JSON line-range adjustment) to prove all other fields are unchanged.
4. **Review before execution:** inspect the exact diff and source binding invariance; root reviews the roster, command selection, and gate limits before releasing any child.
5. **Format gate — passed:** `owner-static-format-20261009-16` checked exactly the three modules, focused spec, and `src/adamas_v2.cr`; child exit 0 with zero output, no timeout/cap.
6. **Focused gate — passed:** `owner-static-project-hir-20261009-01` selected only `spec/semantic/project_hir/project_hir_call_binding_spec.cr` and reported 13 examples, 0 failures, 0 errors, 0 pending; child exit 0, no timeout/cap.
7. **Full gate — passed:** `owner-static-full-20261009-03` discovered 85 public specs and reported 1,317 examples, 0 failures, 0 errors, 0 pending; child exit 0, no timeout/cap.
8. **Adversary review — ROBUST within scope:** root authenticated all three receipts, raw outputs, prechild snapshots, exact argv and selected roster; the same 2,411-row input snapshot `842ad0f4aba8383b9fb17e779ccfc3c8bd9d1f0821c8c1ee5e7d24c275441b85` and HEAD `2638d7cada89a525f250ef7322e1428e36366b2b` held throughout. The review confirmed no parser or nominal-index change, no semantic-schema expansion beyond the entrypoint source-binding refresh, no body typechecking inference, no native/backend consumer, and no mutation of same-unit resolution.

The gate closure does not include this SDD, this plan, or either source-closure schema file. The evidence packet separately binds those exact bytes; root independently checked the entrypoint source hash and 103-line source binding while confirming all other schema JSON/AST fields stayed unchanged. The focused/full gates emitted only the known linker warning. The earlier format15 failure and v5 scratch failures remain indexed as historical diagnostic evidence; format16 and the passing v6/production witnesses supersede their scope without erasing them.

All gate executions use the existing fixed Pin/toolchain, private environment, no-clobber receipt directories, full pre/post snapshots, and existing bounds: 120 seconds whole run, 115 seconds child, 5 seconds publication reserve, and 1 MiB combined raw output. A first failure is preserved and stops; no automatic retry or syntax/guard relaxation.

## Strongest failure mode

The primary false-positive risk is treating captured-index `Absent` as global language absence or allowing the builder's earlier `Unknown` inventory lookup to be mislabeled as a missing receiver. Preserve both the mixed-fixture ordering witness and the separate closed-library builder-Absent witness. A second risk is snapshot forgery through caller-owned maps or handles; preserve exact revision/arena/node checks and the negative ownership controls.

## Residual claim boundary

The passing gates cover only the bounded compiler-internal source facts. They do not establish Crystal typechecking or inference, overload/generic specialization, lowering, native/runtime behavior, incremental reuse, LSP performance, ABI compatibility, or bootstrap readiness. Define a separate bounded contract and falsifier before widening the semantic frontier.
