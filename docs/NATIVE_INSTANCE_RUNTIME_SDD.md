# Native Instance Runtime Facts SDD

**Status:** The runtime-facts implementation is integrated and **VERIFIED within manifest/profile metadata-validation and pinned full-regression scope** for the module/spec/manifest bytes from the frozen overlay-03 run. The SDD and FEATURES edits below are post-gate prose only. This does not establish collector-call emission, object retention, staged deployment, native object execution, or S1.

**Current frontier:** Manifest-bound BDWGC scanned allocation and versioned static root maintenance for the AArch64 macOS native instance lane.

**Bounded context:** Runtime profile facts consumed by the native instance emitter. Semantic owner identity, field inventory, layout, allocation operations, root-slot emission, object execution, and deployment packaging remain separate obligations.

## Admitted surface

`NativeInstanceRuntimeFacts.load(manifest_path)` accepts the top-level toolchain manifest's additive `native_instance_runtime` schema 1 extension. It issues immutable metadata bound to `NativeTargetFacts.load` from the same final manifest and exposes that exact target-facts value for layout queries. The runtime extension does not contain an expected target-key digest because `NativeTargetFacts.target_key_sha256` hashes the whole manifest, including this extension. The target and runtime facts are issued together from the actual manifest bytes; consumers compare their issued keys. Consumers call `NativeInstanceRuntimeFacts.assert_issued_current!(facts)` before trusting runtime metadata; that guard rejects subclasses that could override freshness or getters.

The first runtime profile is `bdwgc-8.2.12-scanned-instance-v1` and uses `GC_init` (`void(void)`), scanned `GC_malloc` (`void*(size_t)`), and `GC_add_roots` (`void(void*,void*)`) as declared by the pinned 8.2.12 headers. `GC_malloc` can collect and can return null; callers must check null before dereferencing. `GC_malloc_atomic` is excluded because instance payloads may contain managed references. The symbolic `size_t` signature is recorded without substituting a host width; emitted calls remain bound to the validated target ABI.

The experimental [virtual scalar locals](MEMORY_SDD.md#virtual-scalar-locals-experimental-placement-contract),
[virtual local graphs](MEMORY_SDD.md#virtual-local-graphs) and
[partial graph](MEMORY_SDD.md#partial-graph-placement) profiles use the
same collector, ABI and physical root policy. Each profile includes the
preceding placement permissions. The last also allows internal SROA to
retire private objects alongside a physical graph returned to the caller.
Every physical allocation still has the original effects. Changing
profiles invalidates previously issued runtime facts.

All root policies require a module-static table of physical slots. Call
`GC_init`, register the full half-open range with `GC_add_roots` once,
then allocate. Check for null and publish each successful physical
allocation into its own volatile slot before the next possible collection.
Registration survives until exit. No live slot can be reassigned or replaced
by SSA-only roots. Under v1 and the shipped v2, contents survive until exit.

The policy ID defines how to satisfy the two mandatory store and reload
flags. With `registered-static-root-table-store-reload-after-may-collect-v1`,
main republishes the old prefix before each collecting operation and
reloads the resulting prefix afterwards, using [bounded root walks](MEMORY_SDD.md#bounded-root-maintenance-in-llvm-ir).
With `registered-static-root-table-publish-once-v2`, an unchanged
publication remains in force. Load a slot with volatile access at its
next actual use. The [selective policy](MEMORY_SDD.md#selective-root-maintenance)
requires the reviewed non-moving collector build and distinct permanent
slots. A change to placement permission alone cannot enable it.

To opt in to [last-use clearing](MEMORY_SDD.md#last-use-of-native-roots),
set `native_instance_runtime.root_policy.id` to
`registered-static-root-table-last-use-v3` in an alternate manifest.
Keep the same table lifetime, collector digest and policy flags as v2.
The allocation effect changes from `ProcessRootLifetime` to
`LastUseRootLifetime`. Both require root transitions, null trapping and
possible collector entry. A plan with the wrong lifetime is rejected.
When the last use is uncertain the slot stays published.

For [reuse of retired slots](MEMORY_SDD.md#reuse-of-retired-root-slots),
select `registered-static-root-table-reuse-v4` in that same field.
For [directed graph lifetimes](MEMORY_SDD.md#directed-graph-root-lifetimes),
select `registered-static-root-table-graph-v5`. Both v4 and v5 retain
the v3 effects, collector pin and mandatory flags. They can bind a later
generation to an already cleared slot. Changing back to v4 restores
component lifetimes. Changing back to v3 also restores unique slots.

Facts expose the pinned collector path, digest, C symbol names, profile and root-policy identifiers, plus the proposed executable-relative bundle install name and rpath. They do not load the collector, call its symbols, allocate objects, create native handles, stage files, or assert that an Adamas-produced object has run.

`assert_current!` rejects a changed manifest, target snapshot, collector bytes, collector architecture/build metadata, install name, dependency list, or required symbol set. The loader checks the collector C ABI signature profile and compares collector minimum OS to the target deployment minimum; it independently retains the collector SDK version reported by the pinned dylib. `vtool -show-build` output is parsed as exactly one `platform`, `minos`, and `sdk` field, each with one value; missing, duplicate, or multi-token fields fail closed. This avoids accepting a manifest SDK such as `26` or `2` when the dylib reports `26.2`. Because adding this extension changes the manifest digest and target key, both `NativeTargetFacts` and runtime facts must be loaded from the same final manifest.

## Rejected surface

- `malloc`, `GC_malloc_atomic`, and guessed host pointer or `size_t` widths are not instance allocation authorities.
- A live managed pointer held only in LLVM SSA across a may-collect call is not a root.
- No collector handles, `dlopen`, eager `GC_init`, implicit global runtime load, or parser/LSP initialization are added here.
- No `GC_remove_roots`, root-table free, live slot reuse, multi-threading policy, finalization, or conservative-stack assumption is admitted.
- No claim is made about Adamas-generated native code, native object execution, complete runtime packaging, `puts`, or bootstrap stage `S1`.

## Guard-only future

The local executable-relative dylib staging arrangement is guard-only until a product artifact owns the copy, load command, code-signing policy, and supported deployment matrix. Per-frame roots, multiple threads, dynamic modules, root-table reuse, collector replacement, other target architectures, and other BDWGC versions require a new profile and operation-level falsifiers.

## Measured falsifiers

The source pin is BDWGC 8.2.12, release archive SHA-256 `42e5194ad06ab6ffb806c83eb99c03462b495d979cda782f3c72c08af833cd4e`. Installed header SHA-256 is `02cfecefca6aca4bf59280aaa3f967fff862857d087e5e8987f3db8bda6ed3f2`; installed README SHA-256 is `bc7fd4945f091ac542ff97b9eb80bdcf3e113822cc49a3d0524b3ef94d841c42`. The docs state that `GC_malloc` may collect and return null, non-atomic allocations are cleared, atomic allocations are pointer-free, and pointers in standard `malloc` memory are not scanned unless roots are registered. The C header defines `GC_add_roots(low, high_address_plus_1)` with an exclusive upper bound. In the pinned source, duplicate intervals are benign and overlapping intervals are handled correctly.

A fresh compile-only wrapper translation unit included the pinned headers and compiled with the manifest-pinned Clang 22, target, SDK, and minimum macOS flag. Its LLVM IR declares `GC_init()` as `void()`, `GC_malloc(i64)` as returning `ptr`, and `GC_add_roots(ptr, ptr)` as `void`; this directly establishes the target's LLVM `size_t` carrier as `i64` and uses Clang's default C calling convention. The wrapper did not link or call the collector. Source, transitive-header, tool, SDK, command, and IR hashes are retained in the prior evidence packet at `/opt/mldata_ssd/adamas-v2/native-instance-runtime-facts-1ee21c3-20261024-01/research/abi-clang/receipt.json` (SHA-256 `d754c5d07de3711382250a3fdb8fb4acee57d870b94c31b3589ae6208ff671a9`).

Raw O3 root-retention and staged-loader artifacts remain in the prior evidence packet under `/opt/mldata_ssd/adamas-v2/native-instance-runtime-facts-1ee21c3-20261024-01/research/probes` and `/opt/mldata_ssd/adamas-v2/native-instance-runtime-facts-1ee21c3-20261024-01/research/deployment`, but no complete argv/exit/code-sign/dependency receipts were retained for those runs. Treat them as unsealed historical scratch, not as validation evidence for this SDD. In particular, they establish neither the emitted Adamas root-store/reload sequence nor product deployment. The exact collector ABI evidence above is separately sealed.

The prior loader's substring check admitted manifest SDK values `26` and `2` against the dylib's actual `26.2` SDK. The reproduction used pinned Crystal 1.21.1 and is retained at `/opt/mldata_ssd/adamas-v2/native-instance-runtime-facts-1ee21c3-20261024-01/research/sdk-prefix-red/receipt.json` (SHA-256 `7cabaaf0dfa720a420ec9865caeac2450e687adf7d2bc9b15c11b2413e7a62ce`); its stdout is `036778ecf20da06e6c8682517c21be5783f3e4d6db033914ffb07701c65ab1d6`. The separate exact `/usr/bin/vtool -show-build` capture is sealed by `vtool.receipt.json` (SHA-256 `c5faa3b461f96b4ac838a131552eb2f1acd4a2e4e19d81a4848b0f40da2b73e1`) and reports one `platform MACOS`, `minos 26.0`, and `sdk 26.2` field.

## Implementation and test seals

- The SSD overlay contains only `src/adamas_v2/native/native_instance_runtime_facts.cr`, `spec/native/native_instance_runtime_facts_spec.cr`, the `native_instance_runtime` manifest extension, and this SDD.
- Keep `NativeToolchain` behavior unchanged. No runtime library load or collector call occurs when loading facts.
- Negative specs cover missing or unknown extension/schema/profile, wrong collector digest/path, wrong architecture, minimum OS and exact singleton platform/minimum OS/SDK build metadata, install-name/dependency/symbol/signature mismatches, wrong root policy, stale facts, and target-key binding.
- The tested base is revision `1ee21c3dc2afda00b303d4af12d520861906bf5c`, root input map SHA-256 `df85e2b3edbf28fc5db612f2cc351a6c645fc2d2159629b660ae9dc1490fd1f9`, plus the four-file runtime overlay recorded in `runtime-facts-overlay-03-map.json` outside the workspace. This map preserves the preceding code, spec, and focused receipts while adding the final prose-only clarification about unsealed probe artifacts.
- Verify exact toolchain and runtime identity from the current workspace under pinned Crystal 1.21.1. The focused spec is the metadata DoD; it does not execute emitted GC calls or establish object retention.
- Retain sealed ABI and SDK evidence, including its sources, IR, command receipts, and raw streams, on SSD. Keep O3 root-retention and staged-loader files labeled as unsealed scratch because their complete run receipts are absent. Remove completed generated executables and temporary build artifacts only after exact process absence and a fresh `lsof` rc=1 with empty stdout and stderr.

**Focused DoD command:**

```sh
python3 -I -B -S scripts/test.py --crystal /opt/mldata_ssd/adamas-v2/cache-20261016-8a16db57/oracle/crystal-73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/source/.build/crystal --temp-root /opt/mldata_ssd/adamas-v2/native-instance-runtime-facts-sdk-build-parser-20261024-01/test-temp -- spec/native/native_instance_runtime_facts_spec.cr --error-trace
```

Expected signal: focused runtime facts examples pass with zero failures, errors, or pending examples; negative manifest mutations fail closed; SDK values `26.5`, `26`, and `2` are rejected against the observed `26.2`; missing, duplicated, and multi-token platform/minimum OS/SDK fields fail closed; eight sequential `load`/`assert_current!` cycles complete. The corrected pinned run returned 0 with 13 examples, 0 failures, 0 errors, and 0 pending. Its receipt is `/opt/mldata_ssd/adamas-v2/native-instance-runtime-facts-sdk-build-parser-20261024-01/runs/focused-runtime-facts-pin-02-final/receipt.json`, SHA-256 `6cffb8aa37e2eff0d0fe6283b0e01b77eb83b12c26667b29498c92f8838d291a`; stdout and stderr hashes are `7dfa6d26886f829eba8b05d331e9bf71d1edc8e6cabc6e8a0f9dbb3bb578e96e` and `86a494d0cbcae3c23a7efcc812bb244ee00ce8c8aa6f5eda9b1faa2921fd510d`. The formatting receipt is in `runs/format-pin-02-final/receipt.json`, SHA-256 `3188584a84aef7f1ca1a49fb8c353556e90208a014f196d97a9c887e89cc8bf1`. Stderr contains the known pinned Crystal linker search-path warning. The facts loader has no dynamic collector load or collector call path. A passing facts suite establishes metadata validation only.

## Post-gate evidence (overlay-03)

The one-shot full-suite gate ran against base revision `1ee21c3dc2afda00b303d4af12d520861906bf5c` plus the four frozen runtime-facts overlay files. The effective input map contains 2,620 files and has SHA-256 `ce12089ae8b3dc10cd8708cf997b59a05bbf8fc03d30b667b82f030bdb9a051d`; the overlay map has SHA-256 `527cdf9760c59f61ee978f054d89569b597debba7aff3c1737162f993468229b`. Root's one-run release record is `/opt/mldata_ssd/adamas-v2/native-instance-runtime-facts-sdk-build-parser-20261024-01/root-full-release.json` (SHA-256 `ec59d57a8d886c55fcdc4e3959d44629a500234fc9d73b539174ab7d6e868650`).

The enabled runner `/opt/mldata_ssd/adamas-v2/native-instance-runtime-facts-sdk-build-parser-20261024-01/tools/run_native_instance_runtime_full_overlay03_root_enabled.py` has SHA-256 `1cf3732d150cb13fab444d19686b8e69e464e952f418a112b79c0ac4f17e86e0`; its only change from the reviewed disabled runner was `EXECUTION_ENABLED = False` to `True`. The actual invocation and streams are sealed in `runs/full-suite-launch-03/receipt.json` (SHA-256 `a664457edd158199b4996ead69beabeee351ff4abcafd7777ebd20a9644f1186`); the runner's result is `runs/full-suite-pin-01/receipt.json` (SHA-256 `122e523be10d6f1bade6172e16e506bf70deb6acf9955ceb3a262969f06e0478`).

Pinned Crystal 1.21.1 SHA-256 `0fbbf5525be2735361d085caddab74fb4bf81d64f76eb99d9d137ff106dcb3b8` completed the full suite with exit 0: 3,948 examples, 0 failures, 0 errors, and 0 pending. The two-file format check exited 0 with empty stdout and stderr. The 2,620-file workspace input manifests before and after the run are byte-identical (SHA-256 `c885c4bbc4ad240bf293a9a08152f015fdf8eef1c704faa5fdfba6c61195ac5f`). Full test stdout is retained at `runs/full-suite-pin-01/stdout.log` (10,082 bytes; SHA-256 `6b7c805daff47265b36907e459bea41b789f3527ab2978e4f4af20fc607d336c`); stderr is retained at `runs/full-suite-pin-01/stderr.log` (1,103 bytes; SHA-256 `7b9891328763b56813dfb40b3dcbe0868cb6d4142be1d6b7620c6be31d7855de`) and includes the pinned linker warning that the Crystal `lib/crystal` search directory is missing. No test output was truncated.

The runner observed no remaining child groups; `lsof` returned 1 with empty stdout and stderr for each owned runtime directory, then removed those directories. A separate exact process-group check and fresh `lsof` check removed only the empty outer temporary directory; its receipt is `runs/cleanup-guard-full03.receipt.json` (SHA-256 `59cb6365e3a01ce7f1f3aeb38f784a015f5fa3bbb54a116251425f9bc4dc252a`). An independent post-execution audit rehashed all 2,620 workspace files, checked all four recorded process groups were absent, and returned ROBUST within this metadata/regression scope: `/opt/mldata_ssd/adamas-v2/native-instance-runtime-facts-sdk-build-parser-20261024-01/root-post-execution-audit.json` (SHA-256 `579507b3716378cb1cadfcb84cf85a2f4f2a0893c8d2e2507df467a7b3473e5d`).

This gate establishes regression and metadata-validation behavior for the frozen source map. It does not execute emitted collector calls, establish object retention, validate an executable-relative staged runtime, or advance native execution or `S1`.

## Risk and rollback

Root metadata alone cannot establish retention. Test registration and the
stores and loads required by each policy in emitted LLVM, then consume the
objects after forced collections. This collector also scans the static
segment, so survival cannot establish that registration ran. Switching
back to v2 restores process-long contents. Switching to v1 also restores
prefix walks. Either change invalidates cached target facts.

The original overlay-03 evidence above applies only to the archived
metadata gate. Recheck all policies on emitter or runtime changes.
