# Native Macro Admission Frontier SDD

**Status:** VERIFIED within macro-admission guard and regression scope; root adversary verdict ROBUST within those bounds.
**Scope:** source-owned macro/effect checks for calls consumed by native lowering.

## Evidence and identity

- The decisive baseline is the [macro-admission red packet](</opt/mldata_ssd/adamas-v2/native-macro-admission-red-5d251ac-20261025-02/result.json>): four intended `record`/`debugger` collision failures across both public compile overloads; two ordinary controls pass. This is a red, not an implementation result.
- The earlier [record collision receipt](</opt/mldata_ssd/adamas-v2/legacy-record-macro-native-audit-20261024-01/decisive-run-02/receipt.json>) preserves the original false acceptance.
- The [pinned context receipt](</opt/mldata_ssd/adamas-v2/default-prelude-macro-context-probe-20261025-01/registry-run-01/receipt.json>) records Crystal 1.21.1 `Program`, `Object`, `Reference`, and application `FileModule` macro, hook, and parent facts for its captured closure. These facts do not close arbitrary source effects.
- `PinnedCrystalMacroProfile.default_v1` binds captured facts to frozen measured identity fields. `PinnedCrystalMacroProfileIdentity.from_current_source_lock` builds the current identity; drift from the measured profile must refuse instead of relabeling its tables.
- Focused gate: 119 examples, 0 failures, 0 errors, 0 pending (2:15). Raw [stdout](</opt/mldata_ssd/adamas-v2/macro-admission-focused-run-4.stdout.log>) and [stderr](</opt/mldata_ssd/adamas-v2/macro-admission-focused-run-4.stderr.log>).
- Unfiltered gate: 4,080 examples, 0 failures, 0 errors, 0 pending (4:02), natural exit 0. Raw [stdout](</opt/mldata_ssd/adamas-v2/macro-admission-full-run-1.stdout.log>) and [stderr](</opt/mldata_ssd/adamas-v2/macro-admission-full-run-1.stderr.log>); the 16 [source/test/runner inputs](</opt/mldata_ssd/adamas-v2/macro-admission-full-safe-input-before.sha256>) match the retained post-run map and current bytes. The known Pin linker-directory warning did not fail either gate.

## Admission boundary

The guard passed both gates for this bounded source/effect and lookup surface.
Source, source-lock, profile, target, or lookup changes require revalidation.

Before publication, aggregate declaration effects across the exact source
revision or authenticated require closure. Macro declarations, hooks,
conditionals, `include`/`extend`/`prepend`, and unresolved parent effects are
terminal unless the model proves their lookup effects. Callable bodies stay
lazy: check a body call only when its owning call is consumed.

For each consumed call, bind the exact parser/source-owned site and apply
ordered lookup: local macros, then a same-owner ordinary `Def` stop, then
authenticated parents/metaclass scopes, then `Program` macros before root
`FileModule` defs for free root calls. For a class with no explicit
superclass, the measured chain is `Reference` to `Object`; at each parent,
check pinned local macros before source same-owner `Def`s. A fresh source
owner's own `Def` stops lookup before parents. A macro match refuses before
ordinary resolution. Only a complete non-match permits it. Any unknown owner,
parent, applicability, effect, or source binding refuses; there is no fallback
after Unknown.

`FreshGetter.getter` is an ordinary positive control: its own source `Def`
stops inherited macro lookup. Reopened `Object` is different: its pinned local
metaclass macro is checked before the same-owner source `Def`. An explicit
superclass header is an aggregate-effect guard; an unmodeled owner or parent
refuses. Both public compile overloads and every consuming native lane share
this boundary; no caller may clear an `UnexpandedHook` by name matching.

## Remaining composition boundary

`ProjectHirPrimitiveAuthority` requires complete raw inventories with no
`Unknown` barriers, while declaration-scope root calls may still carry
`UnexpandedHook`. The macro/effect result does not itself clear that barrier or
authorize primitive binding, selection, `Ready`, native execution, macro
expansion, or bootstrap. Source-derived reconciliation remains open.

## Falsifiers and DoD

The focused gate covers measured `record` and `debugger` collisions, macro
arity mismatch with ordinary fallback, lazy uncalled bodies, selected body
calls, required effectful and effect-free helpers, module reopening,
`FreshGetter`/reopened-`Object` ordering, and unknown parent/owner refusal.
Focused specs:

- `spec/native/project_native_macro_admission_spec.cr`
- `spec/semantic/pinned_crystal_macro_profile_spec.cr`
- `spec/native/native_slice_spec.cr`
- `spec/native/common_project_call_graph_spec.cr`
- `spec/native/native_instance_product_integration_spec.cr`

Focused DoD:

```sh
scripts/test.py --crystal <pinned-Crystal-1.21.1> --temp-root <owned-SSD-root> -- spec/native/project_native_macro_admission_spec.cr spec/semantic/pinned_crystal_macro_profile_spec.cr spec/native/native_slice_spec.cr spec/native/common_project_call_graph_spec.cr spec/native/native_instance_product_integration_spec.cr
```

Full DoD: run the same runner with no spec filter, using the same pinned
Crystal and an owned SSD temp root. Expansion, general runtime parity,
primitive-authority composition, and bootstrap remain outside this result.
