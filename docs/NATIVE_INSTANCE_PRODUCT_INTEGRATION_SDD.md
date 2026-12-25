# Native instance lane: product integration

**Status:** Bounded native instance compilation is **VERIFIED within the measured profile** on the frozen composition based on committed `1e5e34a8afc19414fce559ba47322013e17f1b19`. The gate applies to the exact safe-input map, pinned Crystal 1.21.1 toolchain, and recorded target/runtime profile. Changes to tested source, profile, or toolchain require a fresh gate. This makes no `S0 → S1` or bootstrap claim.

**Baseline:** the committed safe-input manifest is `/opt/mldata_ssd/adamas-v2/wrapping-add-grammar-private-20261024-01/root-committed-effective-input-manifest-01.json` (SHA-256 `3c61677a8bbf207727f605e3b7373c0606905c1eaa79a797ab0fff7b8a3d6954`, 2,626 safe files). The tested composition in `/opt/mldata_ssd/adamas-v2/native-instance-composed-596793c-20261024-01/workspace` has 2,673 safe files. The protected four foreign paths were excluded before file access.

## Partial implementation evidence

The bridge and module-load results below are separate supporting observations. The combined focus is a real gate for its frozen input map; the final full suite below is the gate for the exact composed input map.

- Bridge specs: 3 program examples passed, followed by 9 core-binding/discriminator/inventory examples. Separate bridge runs reported pinned-output parity and strict signature verification for executable and collector artifacts in release and release-o3. [Run 02](</opt/mldata_ssd/adamas-v2/native-instance-bridge-current-4b673e6-20261024-01/bridge-program-signature-run02/receipt.json>) (SHA-256 `931623d8769b80aeb38a1fa041c2c2fba8cd7161c8e20b23f369b73b3bb76037`); [run 03](</opt/mldata_ssd/adamas-v2/native-instance-bridge-current-4b673e6-20261024-01/bridge-focused-specs-run03/receipt.json>) (SHA-256 `b8ac4f7b4e07faee7c6ee0dd9f81e39dd7bb399e708200cbb3095cc5692b98e8`).
- Module-load safety: the corrected spec passed 3 examples, checking actual owned-path state and Adamas hook behavior for module load, `NotSelected`, and a selected positive control. It makes no OS launch-count or LSP claim. [Run receipt](</opt/mldata_ssd/adamas-v2/native-instance-bridge-current-4b673e6-20261024-01/load-safety-focused-final-03/run-receipt.json>) (SHA-256 `8c73c6dc4d47dd0f224f0e728c3ccd724b7459e268fe6612492ecf8ca8cda546`).
- Combined native focus: 152 examples passed with 0 failures, 0 errors, and 0 pending across 11 specs; verbose output showed all 12 ProductCompiler integration cases. The exact frozen input map had 2,671 safe files and SHA-256 `83ef370a778a0b4617bdccc66c0621d13292382de91b8f62036740955522b183`. It covered the bounded public source-to-binary profile, debug and release modes, successful Pin stdout/exit parity, checked-overflow nonzero behavior, extreme wrapping `&+`, terminal refusal/no-publication, route preservation, and bundle/signature/cleanup checks. The six grammar production files in that run are byte-identical to the six committed in `1e5e34a`; the four committed grammar specs and grammar SDD/FEATURES updates were not in the run map. Therefore the focus is scoped evidence for the implementation, not a pass on the exact current 2,673-file composition. [Receipt](</opt/mldata_ssd/adamas-v2/native-instance-composed-596793c-20261024-01/focus-composed-grammar-02/focus-receipt.json>) (SHA-256 `38d001aaec7f6babd9429ba5bca0b2c2ee6fa2c0c1979192428653f2892375a7`); [stdout](</opt/mldata_ssd/adamas-v2/native-instance-composed-596793c-20261024-01/focus-composed-grammar-02/focus.stdout>) (SHA-256 `df763406140d1dc9164461e5d48b96415cab9b5d669158b880e7850a68067761`); [stderr](</opt/mldata_ssd/adamas-v2/native-instance-composed-596793c-20261024-01/focus-composed-grammar-02/focus.stderr>) (SHA-256 `854106dd7d7381b68ba8af07aa528d2cfc3966262d026981aae59e62901131d5`). The run used the pinned Crystal 1.21.1 non-release build; stderr contained a linker warning for the unavailable `lib/crystal` search directory, so release-build parity is not claimed.

The combined focus followed a pinned formatter check of 55 owned `.cr` paths with empty output and unchanged safe maps. That roster included the 49 native `.cr` paths and six shared grammar production files; the four committed grammar spec updates were exercised by the unfiltered full suite below.

- Composed native-containing full suite: the pinned `scripts/test.py` invocation passed 3,996 examples with 0 failures, 0 errors, and 0 pending in 293.373 seconds. It ran once on the exact 2,673-file safe composition (258 source inputs), including the native selector/product/CLI roster, existing graph/runtime-facts specs, and committed grammar specs. Natural return code was 0, the 1,800-second timeout did not fire, the process group was absent afterward, and Pin plus `scripts/test.py` hashes were unchanged. Before/after safe maps are byte-identical at SHA-256 `008722ebe74b7c0ada693b4d9b1fe82aafccb0d42946f76f127b4dab7aaedcdb`. The owned runtime contained five empty directories and no files; fresh `/usr/sbin/lsof +D` returned 1 with empty stdout/stderr before guarded cleanup. [Receipt](</opt/mldata_ssd/adamas-v2/native-instance-composed-596793c-20261024-01/native-full-suite-01/full-suite-receipt.json>) (SHA-256 `c73a2ccbfc34d8c4b086366a56f39bdb3ee52765fc5a7c335e896f9255474c83`); [stdout](</opt/mldata_ssd/adamas-v2/native-instance-composed-596793c-20261024-01/native-full-suite-01/full-suite.stdout.log>) (SHA-256 `4684084431efc93cbaca1fd5893163dd3875a9f5449b2f46b45b88e798b6cf36`); [stderr](</opt/mldata_ssd/adamas-v2/native-instance-composed-596793c-20261024-01/native-full-suite-01/full-suite.stderr.log>) (SHA-256 `6545c32094d37cf8ea076bee404d77af642e887ff1ba68a05e7f5c79df86bd65`); [before map](</opt/mldata_ssd/adamas-v2/native-instance-composed-596793c-20261024-01/native-full-suite-01/source-map-before.json>) and [after map](</opt/mldata_ssd/adamas-v2/native-instance-composed-596793c-20261024-01/native-full-suite-01/source-map-after.json>) (same SHA-256); [runtime cleanup receipt](</opt/mldata_ssd/adamas-v2/native-instance-composed-596793c-20261024-01/native-full-suite-01/runtime-cleanup-receipt.json>) (SHA-256 `f0f8806a3c2997b77e05978e2af0fdc387a2bca6a9a93c49af8b30afcbe091a5`).

## Current boundary

`ProductCompiler` reaches `NativeSliceCompiler` only for its existing ready, sealed `ParsedSourceSnapshot` path and excludes snapshots containing pinned sources. CLI profile loading remains in `bin/adamas-v2.cr`; the same `PinnedCrystalSourceEnvironment` instance must be passed to the new lane. Existing `SourceRevision` overloads keep their bounded scalar behavior. Public compile modes remain `debug` and `release`.

The committed baseline `NativeSliceCompiler` seals source origins, tries the existing call-graph route, and permits the existing scalar route when that route is not selected. In the private composition, the instance selector runs before graph selection and selected failures are terminal, so a selected instance program cannot be reinterpreted by another backend. Existing product readiness, source-ownership, target, output-exists, staging, cleanup, and diagnostic gates remain in force.

Relevant anchors are `src/adamas_v2/compiler/product_compiler.cr`, `src/adamas_v2/native/native_slice.cr`, `src/adamas_v2/native/project_native_call_graph_builder.cr`, `src/adamas_v2/native/project_native_call_graph_shape.cr`, `bin/adamas-v2.cr`, and `src/adamas_v2.cr`. The earlier bridge prototype is in `/opt/mldata_ssd/adamas-v2/adamas-v2-native-instance-bridge-20261024-01/instance-prototype-996e`; its modules informed the tested composition but do not establish general Crystal compatibility.

## Source selection and arbitration

The tested composition implements a pure source selector and a small instance compiler collaborator. The selector examines only the sealed root source/HIR and returns `NotSelected`, `Selected`, or `Refused`; it neither opens files nor launches tools. The collaborator owns the final compile result and returns `NotSelected`, `Ready`, or `Refused`. For `Selected`, it may read the pinned Crystal source environment to build and validate core bindings, then validate target/runtime facts and invoke the backend. It returns `Ready` only with a validated plan/artifact for NativeSlice's shared publication path.

- **NotSelected:** no bounded instance-program candidate in the root source. Continue through the existing graph and scalar routes unchanged.
- **Ready:** the selected candidate passed all source, profile, target, runtime, and plan checks and produced a validated plan/artifact for the shared publication path.
- **Refused:** a candidate was selected but any required shape, owner, profile, target, runtime, lowering, or backend check failed. Return the native diagnostic and stop; do not fall through to graph or scalar compilation.

Selection and source validation must not inspect the filesystem or launch tools. A candidate with construction-shaped source but no pinned profile is a terminal refusal. Constructor-only, missing receiver call, missing/unsupported output, malformed selected shapes, stale target identity, and stale/missing runtime facts are likewise terminal. A source with no candidate may still use the current graph/scalar behavior without a pinned profile. The instance route must not broaden the existing graph or scalar admission rules.

The root program is the only executable program unit. Other source units contribute declarations/requires and every source class is inventoried, but do not add runtime statements. Validate exact source/HIR owner identities and consumed spans before lowering; aliases must preserve object identity and source order. Do not infer owners through general lexical resolution.

## Bounded semantic admission

The private planner/emitter/backend currently supports a narrow profile. Product admission should remain explicit and reject outside it:

- At least one construction, one local receiver call, and one output are required. A construction is an exact qualified class path with one decimal `Int32` literal argument; receiver calls have one decimal `Int32` literal argument. The one admitted instance field and its initializer use the exact absolute `::Int32` type spelling; unqualified or shadowed `Int32` paths refuse. Preserve source-ordered aliases.
- Output is the admitted parenthesized `puts` form. Its argument is a literal `Int32` leaf, a recursively checked `+` or `&+` expression, or a supported local receiver method call. Checked integer operations and free `puts` must bind through the pinned Crystal source environment; user or macro shadowing of `puts` is refused. The shared frontend grammar now admits bounded binary `&+`; do not add a native-only recognizer or infer general wrapping evaluation from that parser admission.
- Classes must be concrete, nongeneric, and not reopened. A source declaration cannot use a root name of the pinned prelude; it refuses as `BuiltinTypeReopeningUnsupported`. The admitted object layout has exactly one `::Int32` instance field, initialized by one explicit instance-variable initializer in the supported constructor shape.
- Class paths match exact qualified segments. This is not general Crystal name resolution, a general object model, arbitrary output expressions, or support for every instance method.
- The emitter’s current object-field/layout and the pinned arm64 macOS BDW-GC 8.2.12 runtime profile are hard gates. Validate target and runtime facts before invoking the backend; drift is refusal. Checked `Int32` overflow currently lowers to `llvm.trap`; this slice promises only a nonzero failure for checked overflow, not Crystal exception text, stack traces, or exact exit-status parity. Oracle stdout and exit-status parity apply to successful in-range cases. The combined 152-example focus included a checked-overflow nonzero case and an extreme wrapping-overflow case; neither result establishes general exception or arithmetic parity.
- Registered roots retain constructed objects for process lifetime. This slice does not claim general liveness/escape analysis, arbitrary GC behavior, or user `GC.collect` support. A handwritten forced-GC probe is supporting backend evidence only.

## Runtime and artifact boundary

Top-level `require`/module load may define types only. It must not inspect Adamas native runtime facts, enter the native backend, launch Adamas-selected Crystal/LLVM/system tools, create staging files, or publish output. There is no LSP/editor entrypoint in the current product. The corrected clean-process load test uses a positive-control tripwire for Adamas facts/backend hooks and direct owned-path observations; host Crystal's own runtime may use its collector. The test does not establish an OS process-launch count or LSP behavior. Runtime-facts validation and backend work happen only after the instance candidate is selected during compilation.

Keep `NativeSliceCompiler` responsible for the shared destination, target gate, staging, cleanup, and atomic publication. The artifact executable is nested at `bundle/bin/program`; carry a validated stage-relative executable path through publication instead of applying `File.basename` at the stage root. Before rename, reject absolute artifact paths, any path containing a `..` component, and any normalized artifact outside the exact stage; do not let path normalization turn an escaping artifact into an accepted in-stage path. Publish the executable with the runtime selected at emission. The backend’s `work/*.bc` and `work/*.o` must be deleted from the exact owned staging subtree before publication, or kept outside the publishable bundle and removed on success. A successful output must contain the executable and no `.bc`, `.o`, or `work/` subtree. A failed compile must leave no output and clean only its own stage.

The [closed ownership proof](MEMORY_SDD.md#counted-local-ownership-and-joined-borrows) selects storage and the required runtime together. A wholly owned program ships only `bundle/bin/program`, linked to libSystem with no LC_RPATH. The compiler still validates the manifest and collector for fallback. In all other cases the collector file, its exact load command and the single authenticated search path are required.

On the collector path the backend rewrites the executable’s load command. After the final binary mutation, strictly verify the actual executable and shipped collector with `codesign --verify --strict --verbose=2` before publication. Separate private bridge runs passed this check; that is not a composed ProductCompiler packaging gate. Do not add a signature-repair mutation without a demonstrated failure. If a later backend change makes verification fail, the backend owner should make a bounded fix driven by that failing check. Runtime dependency, rpath, architecture, and deployment target checks also apply to the final staged artifact.

The [CLI](../bin/adamas-v2.cr) requests `ElideLocalOwnership` in release
and `Direct` in debug. The public API default stays `Direct`. Only the
hybrid profiles and a successful proof permit count removal. Only the
[bounded stack profile](MEMORY_SDD.md#bounded-main-stack-placement)
also allows the elided schedule to omit heap requests in main and in
[method-local graphs](MEMORY_SDD.md#bounded-method-stack-placement).
These methods may create objects of any inventoried class, connect fresh
nodes of the same class, call other such methods and borrow
caller objects through typed initializer arguments. Only a scalar read
can follow a link to a borrowed object. No private address can leave.
[Factories](MEMORY_SDD.md#caller-owned-factory-results)
receive a distinct caller pointer for every allocation site after their
scalar and reference arguments. References may start at self or at a
typed argument already proved to live in main. A graph factory returns
the actual selected pointer. Every site of every invocation counts against
the same limit. A proved main frame, including factory results, may span
one immediately joined reader. The packaged program then
uses libSystem pthreads without a collector or ownership counters. A graph that
requires frame storage, such as a closed cycle, ships the collector under
`Direct` or when the frame cannot hold all its objects. On a declined
proof, normalize the release request to `Direct` before selecting the
collector schedule. Keep root clearing and reuse selected by the runtime
profile. [Exercise the built CLI](../spec/cli/native_instance_ownership_cli_spec.cr)
with both modes, a graph outside the proof, and the scanned profile.

## Implementation ownership in the private composition

**Integrated paths:** `src/adamas_v2/native/project_native_instance_source_selector.cr` (pure bounded source selection), `src/adamas_v2/native/project_native_instance_slice_compiler.cr` (tri-state orchestration), `src/adamas_v2/native/native_slice.cr`, `src/adamas_v2.cr`, `bin/adamas-v2.cr`, and the public selector/product specs and source fixtures. The CLI passes the same pinned environment used by `CompileSession`; the tested composition preserves snapshot contents and product gates.

**B-owned bridge port and focused bridge specs:**

- Native: `llvm_native_instance_backend.cr`, `llvm_native_instance_emitter.cr`, `project_native_core_bindings.cr`, `project_native_instance_emission_plan.cr`.
- Semantic: `project_native_instance_initializer_ir.cr`, `project_native_instance_inventory.cr`, `project_native_instance_ir.cr`, `project_native_instance_output_ir.cr`, `project_native_instance_program.cr`.

The tested top-level require file retains the decimal-float require, and scalar lowering retains the float fail-closed guard. Bridge tests complement, but do not replace, the public product oracle below.

## Remaining falsifier plan

1. **Selector and refusal:** pure tests establish `NotSelected` for ordinary existing scalar/graph inputs, `Selected` for constructor-shaped calls that exactly name a declared class path (including malformed selected candidates), and `Refused` only when source ownership cannot be validated. Collaborator tests establish `Ready` only after the bounded root profile passes, or terminal `Refused` for constructor-only, missing call/output, malformed owners, missing pinned environment, unsupported selected syntax, and profile/backend failures. Assert refusal does not invoke graph/scalar backends and leaves no destination or sibling stage.
2. **Public semantic oracle:** the private ProductCompiler and CLI specs cover a pinned Crystal 1.21.1 environment, multiple units, renamed owners, aliases, reordered/repeated calls, and debug/release modes. The 152-example focus observed byte-for-byte stdout and exit-status parity for successful in-range cases, nonzero checked-overflow behavior, and the extreme wrapping `&+` case. The single authorized final full-suite run must execute this public roster together with the committed grammar specs; this is the superset verification, so no separate repeated focus is required. Keep checked-overflow claims limited to nonzero failure; do not claim exception text, stack traces, or exact abnormal exit parity. This rejects fixture-name or expected-output dispatch and wrong owner/identity mapping.
3. **Modes and artifact:** run admitted input in `debug` and `release`; validate returned path is `output/bundle/bin/program`, execute that binary, verify collector/dependency/rpath/target facts and strict signatures, reject an absolute, parent-traversing, or outside-stage artifact path before rename, and assert no `.bc`, `.o`, or `work/` remains in the published tree. Preserve an existing output on `OutputExists` and remove only the exact owned stage after other failures.
4. **Routing and profile drift:** no-profile ordinary scalar and existing graph inputs retain their current routes; a selected instance candidate without profile, with stale target identity, or stale/missing runtime profile refuses terminally without publication. Keep existing ProductCompiler not-ready/pinned-source checks and the `SourceRevision` scalar overload unchanged.
5. **Load side effects:** the current corrected clean-process module-load spec checks Adamas native-facts/backend hooks and actual owned filesystem paths for require, `NotSelected`, and a selected positive control. Its three examples passed in a separate prior snapshot. It does not measure OS launch count, host Crystal collector activity, or LSP behavior; no LSP/editor entrypoint currently exists.

The strongest falsifier is a public product compile whose source owners or aliases are renamed/reordered while Crystal and Adamas diverge, or a selected failure that reaches a different native lane. Either result blocks integration even if private IR tests pass. A signature/intermediate-file assertion is also a hard blocker for publication correctness.

## Verification and rollback

**Gate result:** the pinned formatter check passed for the 55-path roster described above, and the single native-containing full suite passed on the exact 2,673-file map. The suite is the superset gate for the public selector/product/CLI cases, existing graph and runtime-facts checks, and committed grammar specs. The public cases retain stdout and exit-status parity for successful in-range inputs in debug and release; checked overflow is limited to nonzero failure. Selected refusals, routing, staged artifacts, signatures, and cleanup were checked. Changes to tested source, profile, or toolchain require the relevant gates on a new map. The prior 152-example focus and separate wrapping-grammar full gate are supporting evidence, not substitutes for this composed result.

Rollback the selector/collaborator, their wiring, bridge port, fixtures/specs, and this SDD as one bounded feature change if a later falsifier invalidates the admission or publication contract. Preserve the existing float slice, independent IsA work, and unrelated changes. The key safety guard is terminal refusal after instance selection: never reinterpret a selected program as graph or scalar input.

## Claim boundary

The full-suite result is verified only for the frozen composition and its measured source-to-native profile. Run08 remains a partial red observation: its raw child stdout/stderr exist, but its outer outcome and post-map were not captured; do not infer why or reconstruct them. Earlier bridge and load-safety specs support their scoped ownership and hook/filesystem checks only. None of these results establish a general object model, general Crystal instance semantics, general GC liveness, OS launch-count or LSP behavior, or `S0 → S1 → S2 → S3` readiness.
