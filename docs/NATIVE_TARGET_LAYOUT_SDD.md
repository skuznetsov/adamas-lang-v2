# Native Target and Instance Layout SDD

**Status:** VERIFIED within the target-facts and record-layout query scope below; backend integration is pending.

**Current frontier:** A manifest-bound macOS/AArch64 target and fixed-header record layout for ordered `Int32` and `Bool` carriers.

**Bounded context:** The first project-native instance lane. Semantic owner identity, declaration provenance, lowering, allocation, rooting, and execution belong to their respective compiler layers.

## Admitted surface

`NativeTargetFacts.load` accepts the pinned native toolchain manifest with top-level schema 1 and the required `native_target_layout` schema 1 extension. The extension states the canonical LLVM triple and DataLayout. The raw manifest target, deployment minimum, SDK, Clang, LLVM version, and shared-library digests remain bound inputs.

Before issuing facts, the loader runs the pinned Clang with the manifest target, SDK, and deployment minimum. It requires Clang's emitted canonical triple and DataLayout to match the extension. It independently creates an LLVM TargetMachine from the hash-verified, manifest-pinned shared library and requires TargetData to agree with Clang. The SDK settings and TAPI paths must belong to the declared SDK and match their manifest digests. The resulting target key binds these inputs, including the SDK digest.

The LLVM bridge loads the verified library at runtime, checks its version and required symbols, and keeps native handles private to a query. Each query revalidates the facts' source files before use. Temporary LLVM messages, TargetData, TargetMachine, and context are disposed before the library is closed. No default LLVM load occurs in parser or LSP initialization.

`ProjectNativeInstanceLayout.query` prepends the fixed `i32` type-id header at field 0, then queries an unpacked LLVM struct with ordered `i32` or `i1` carriers. It returns the target key, representation-profile digest, total size and alignment, header geometry, and ordered field offsets and alignments. Geometry comes from LLVM TargetData; host pointer size and handwritten field offsets are not layout authorities.

For the pinned target in `tools/native/toolchain-manifest.json`, the measured cases are:

| Record fields after header | Total size | Alignment | Header/field offsets | Field alignments |
|---|---:|---:|---|---|
| none | 4 bytes | 4 bytes | `[0]` | `[]` |
| `Bool`, `Int32` | 12 bytes | 4 bytes | `[0, 4, 8]` | `[1, 4]` |
| `Bool`, `Int32`, `Bool` | 16 bytes | 4 bytes | `[0, 4, 8, 12]` | `[1, 4, 1]` |

The focused tests reject raw-target/canonical-triple, DataLayout, SDK, deployment, LLVM digest, and stale-manifest mismatches. They also reject invalid carrier enum values and forged `NativeTargetFacts` subclasses. Eight sequential layout queries exercise repeated library open, TargetData creation, layout measurement, disposal, and close in one process.

## Rejected surface

- No semantic type owner, source contribution, reopening, field-resolution, or method inventory is inferred by this module. Callers bind those identities separately.
- No host-derived pointer size, hardcoded field offsets, guessed fallback, or silent `Bool`-to-`Int32` coercion is allowed.
- Unsupported target facts, schema extensions, library identities, facts objects, and field carriers fail closed.
- The result does not claim Crystal class layout equivalence, object construction, GEP emission, native object execution, allocation, GC/root behavior, or bootstrap stage `S1`.
- The legacy `NativeToolchain` path and parser/LSP initialization are outside this extension and remain unchanged.

## Guard-only future

Additional carriers, packed records, class or union layout, target architectures, SDK/deployment profiles, code generation, object construction, runtime allocation, and GC roots remain refused. A future slice must define an explicit representation-profile or target-manifest extension, bind its identity into the target/profile keys, and add positive and negative layout falsifiers before consuming the new shape.

## DoD and falsifiers

The bounded implementation is supported by the focused layout spec and formatting check under the pinned Crystal 1.21.1 compiler. The focused gate must keep the exact manifest pin and run with the pinned Crystal standard library. The full repository suite is an additional integration guard; it must preserve the frozen input map and report its actual example count. A passing structural map or suite count does not establish native object execution.

From the repository root, reproduce the focused and full gates with the pinned launcher:

```sh
python3 -I -B -S scripts/test.py -- spec/native/project_native_instance_layout_spec.cr --error-trace
python3 -I -B -S scripts/test.py
```

At the measured `996e14a` plus layout overlay, the focused gate passed 12 examples and the full gate passed 3,935, both with zero failures, errors, or pending examples. Formatting passed for the four changed Crystal files. Root review authenticated all 2,617 frozen input files, the unchanged before/after maps, the actual Pin version and binary digest, and the untruncated result streams. The bounded adversary verdict is ROBUST for the admitted layout query and its refusal cases.

The primary falsifiers are:

1. Change one manifest target, canonical triple, DataLayout, SDK/minimum, LLVM digest, or input file and require loading or query to fail closed.
2. Supply an invalid carrier or a subclass that overrides freshness checks and require rejection before TargetData use.
3. Measure mixed `i1`/`i32` records with the pinned LLVM TargetData API and compare every size, alignment, and offset in the focused spec.
4. Repeat queries in one process; any incorrect layout, crash, or leaked/invalid LLVM lifecycle invalidates this slice.
5. Run the exact pinned full-suite runner on the filtered snapshot plus the owned overlay; unexpected file drift or a count other than the declared baseline plus the focused examples blocks integration.

## Risk and rollback

The measured result is LLVM TargetData geometry for this explicitly constructed record policy. It does not prove that a future Crystal object model uses this header or field representation. Backend consumers must check the returned target and representation-profile keys before emitting layout-dependent operations; a target, SDK, LLVM, manifest, or profile change invalidates dependent evidence.

Rollback is a revert of this atomic change: remove the focused spec and native target/layout modules, this SDD and its feature entry, and the additive manifest extension. The change does not alter the existing scalar backend or its toolchain loader.

## Evidence boundary

**Claim:** target-fact validation and LLVM TargetData layout for the admitted header/carrier shapes.

**Evidence:** [Pin 1.21.1 focused receipt](</opt/mldata_ssd/adamas-v2/native-target-facts-996e-20261024-01/review/focused-receipt-crystal-1.21.1.json>) (SHA-256 `bfc4a4eba25ed661df11a662f9f0421c9bec305cafe25d7ec07902b34396a3fe`), [full-suite receipt](</opt/mldata_ssd/adamas-v2/native-target-facts-996e-20261024-01/full-suite-pin-01/runs/pin-01/receipt.json>) (SHA-256 `d7b5d47f133e563492498adf4583ac344276684536386b7aafdb8b7435c6cbd8`), and [root audit](</opt/mldata_ssd/adamas-v2/native-target-facts-996e-20261024-01/root-post-execution-audit.json>). The final documentation and feature-entry edits followed the full gate; tested Crystal and manifest bytes are unchanged.

**Not established:** semantic instance identity, native object code, object execution, GC-root correctness, full Crystal compatibility, or `S1`/bootstrap.
