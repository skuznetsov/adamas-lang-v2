# Pinned Crystal CLI Discovery SDD

**Status: VERIFIED within the explicit product-CLI profile-discovery scope.**
The implementation was exercised from a dirty worktree based on HEAD
4ac0715f8f4657ccb2f0d2e2764941d7d70dc2e5; the five code/spec inputs were
byte-stable across the audited product and full-suite gate. The accepted design
version of this SDD was also a gate input (13,608 bytes, SHA-256
`a1e123a06c4c560475c5082cef5bed78e6140701adc411886e65c61e91089e0d`). This
completion revision was written after the gate; the FEATURES.md and
LANDMARKS.md updates and new evidence packet were also written afterward and
were not gate inputs. The input snapshots retain the accepted version's path,
size, and hash, but no standalone copy of those exact bytes was found; this
revision does not claim to reproduce them. Root audited the raw gate receipts
and returned ROBUST within this scope.

**Current frontier:** the product CLI can explicitly load the existing
product-locked Crystal 1.21.1 source profile and preserve either its validated
environment or typed refusal into CompileSession. This is source discovery
only. It admits no Crystal standard-library semantics, native compilation of
pinned source, recursive closure, complete Crystal compatibility, or S1.

## Current behavior and source boundary

The product-locked profile loader is the authority boundary. It checks the
requested target against the lock before opening authority bytes, validates
the locked authority and configured roots, and returns
PinnedCrystalSourceEnvironment or PinnedProfileRefusal. The profile lock is
for Crystal 1.21.1 commit 73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef,
target aarch64-apple-darwin25.6.0, and authority SHA-256
65476cf9ba0e191bd13540b7c6ee94373e98d08c15b0494211d6c111374f19f0. The
authority status remains measured_inventory_pending_independent_review.

The CLI-only AdamasV2.PinnedCrystalProfilePaths in
[pinned_crystal_profile_paths.cr](../src/adamas_v2/cli/pinned_crystal_profile_paths.cr)
stores the three explicit filesystem paths. Its load(target) method calls the
existing loader and keeps the environment-or-refusal union. The parser in
[compile_command.cr](../src/adamas_v2/cli/compile_command.cr) accepts exactly
three optional flags as one all-or-none tuple:

| Flag | Meaning |
| --- | --- |
| --pinned-crystal-authority FILE | Locked authority document. |
| --pinned-crystal-src-root DIR | Configured pin-src root. |
| --pinned-crystal-lib-root DIR | Configured pin-lib root. |

The existing required --target is reused; there is no second profile target.
No profile flags leave CompileCommandOptions.pinned_profile nil and preserve
the local-only path. One or two profile flags are a usage error and suppress
the compile callback. With all three flags, the parser constructs the typed
path value; it does not access the filesystem or convert loader refusals into
nil. Existing missing, duplicate, empty, NUL, and option-as-value argument
checks continue to apply.

The actual product binding is in [bin/adamas-v2.cr](../bin/adamas-v2.cr).
It loads the optional profile with options.target and passes the result
directly as CompileSession.pinned_configuration. It does not rescue a refusal,
retry a local-only session, or depend on a test-only binding. The local
FileSourceProvider is still constructed after the profile load. An unrelated
invalid project root can therefore produce ProjectRootUnavailable before a
CompileSession reports the profile refusal; this slice makes no precedence
claim for that independent failure.

CompileSession already treats a PinnedProfileRefusal as a refused,
non-ready result before source capture or parsing. A valid profile with no
selected pinned require does not itself affect local readiness. Actual pinned
source participation remains outside semantic/native readiness, and
ProductCompiler skips native compilation for such a snapshot. A refusal
snapshot's contains_pinned_sources marker is fail-closed metadata, not proof
that bytes participated.

NativeSliceCompiler initialization only stores the manifest path;
NativeToolchain reads the manifest from native compile. The malformed-manifest
product cases demonstrate that profile authority and profile-target refusal
precede native compile. This does not claim that a mismatch between the
requested target and the native toolchain manifest is rejected before entering
native compile; that is a separate existing check inside that method.

## Admission and rejection

| Invocation | Admitted observation |
| --- | --- |
| No profile flags | Existing local-only compile remains eligible. A local external require is not discovered through ambient host state. |
| One or two profile flags | usage_error, exit 2, callback count zero; no source provider, capture, or native compile. |
| Complete tuple, missing or malformed authority | The production binary reports a typed pinned-profile refusal, exit 1, with no fallback and no executable output. The malformed-native-manifest control does not mask the refusal. |
| Complete tuple, target differs from the profile lock | The loader returns a typed target refusal; the product binary exits 1 with no executable output and does not enter native compile. |
| Complete valid tuple, no pinned require selected | The same local scalar fixture compiles and runs silently as it does with no tuple. Profile availability alone is not participation or readiness credit. |
| Complete valid tuple, require sync/mutex selected | The historical product run reported ParseFailure at the pinned source range [544,551). In the current focused product run, the captured profile is refused with PinnedSourcesUnsupported at the project require [0,20), with no output directory. Native compilation remains gated. |
| Complete valid tuple, require sanitize/policy/html_sanitizer/safelist selected | The focused product run refused with PinnedSourcesUnsupported at the project require [0,49), with no output directory. Existing session diagnostics retain precedence when present. |

The focused product run built `bin/adamas-v2.cr` with pinned Crystal 1.21.1
and used the canonical oracle source and library roots with the locked authority.
The valid unused profile compiled the local scalar source. These observations
cover the tested inputs and source state only. They establish no pinned-body
native lowering. The CLI reports the first resolved pinned require only when
capture is stable, all captured units parse completely, and session diagnostics
are empty.

The wrong target here means a mismatch against the product-locked pinned
profile target. It does not broaden or reorder the native-toolchain manifest
target check. The CLI source profile is loaded before local provider
construction, but this verified refusal ordering is limited to the audited
fixtures and does not override unrelated project-root failure.

## Historical falsifier and implementation guard

At clean HEAD 4ac0715f8f4657ccb2f0d2e2764941d7d70dc2e5, the retained actual
product-binary baseline supplied all three profile flags with a missing
authority. The then-unrecognized flags produced usage_error, exit 2. The
configured contract requires a typed refusal, exit 1. The baseline package
aggregate says PASS because it observed this intended RED; it is a falsifier,
not evidence for the new capability. The baseline result and raw step receipt
are indexed separately in the [evidence packet](../.landmark/evidence/pinned-crystal-cli-discovery.json).

The parser and composition specs count callback/capture/parse/native calls.
These are implementation guards, not proof of production binding. Production
binding is covered by the built product binary and actual invocation matrix
recorded below and in the evidence packet.

## Executed definition of done

The five changed/new Crystal paths passed the focused CLI/profile/session/
product compiler suite: 58 examples, zero failures, errors, or pending. The
exact command was:

    crystal spec --error-trace spec/cli/compile_command_spec.cr spec/cli/pinned_crystal_profile_spec.cr spec/compiler/pinned_crystal_source_environment_spec.cr spec/frontend/compile_session_spec.cr spec/compiler/product_compiler_spec.cr

The Crystal formatter passed on the exact five changed/new Crystal paths with
empty stdout and stderr. git diff --check exited zero. Root-audited raw
receipts and output hashes are indexed in the evidence packet.

The actual product binary was built once under pinned Crystal 1.21.1. The
first product-run package stopped before launching any product process because
its private harness PATH contract did not match; its build receipt was reused
only after source and build hashes matched. The successful product package
used a product-child-only exact PATH adapter, as recorded in #02's
`product_runtime_environment.PATH`:

    /private/tmp/adamas-v2-cli-profile-gate-20261013-02/product/crystal-canary:/opt/homebrew/opt/pkg-config/bin:/opt/homebrew/opt/llvm/bin:/usr/bin:/bin

The #02 aggregate result is
`/private/tmp/adamas-v2-cli-profile-gate-20261013-02/result.json`, SHA-256
`225ad24a6ada2deeee5fe7940ba982ef8ecfffe80590d1244ea1030e022c2a16`.

The adapter applied only to synchronous product children; the harness's
original FIXED_PATH was restored after each child and after the package. This
is not evidence that the helper's original PATH contract was unchanged. The
product children had no CRYSTAL_PATH, CRYSTAL_LIBRARY_PATH, or
CRYSTAL_CACHE_DIR; the PATH canary marker remained absent. This supports only
the scoped observation that no Crystal compiler delegation occurred in these
cases, not a universal delegation theorem.

All product cases used the same reused binary: default local compile and
execution; complete valid but unused profile compile and execution; missing
authority refusal; malformed authority refusal; partial tuple usage error;
wrong profile target refusal; selected sync/mutex parse refusal; and default
and valid-unused-profile native executions. The two successful programs
exited 0 with empty stdout/stderr. Refusal cases had no executable output
directory. In that historical package the selected pinned-source case returned ParseFailure at the
absolute pinned path/range and not UnknownExternalDependency. All ten
terminal process groups had audited streams, no reader/cap errors, and were
absent after cleanup. The #01/#02 generated product binaries and other product
artifacts were removed after Root audited their bytes and executions; the
receipts, streams, and input snapshots remain retained.

The dynamic full Crystal suite used 147 discovered spec files and passed
1,806 examples with zero failures, errors, or pending. The roster recursively
selected regular non-symlink spec/**/*_spec.cr files and excluded paths under
spec/**/fixtures/**. This is a regression suite count, not a Crystal language
coverage denominator.

The root-audited input snapshot contains 4,452 rows plus 20 external rows
across 3,935 files. Before and after snapshots were independently rehashed,
lstat/resolved, and byte-equal; the canonical snapshot SHA-256 is
cc8befde55192266e687a1b18b38a3ff8212ac0c1d16347ccd6606d65d54f466. The
evidence packet records the five implementation source/spec bindings and all
raw result/receipt paths and hashes. The aggregate's convenience
owned_file_sha256 field contains four nulls due to a lookup-key bug; those
null entries are not credited. Root reconciled all five bindings by absolute
path against the before/after snapshots.

## Rejected surface and refresh conditions

- No ambient CRYSTAL_PATH authority, environment auto-detection, implicit
  source roots, inline authority data, hidden Crystal compiler delegation,
  or second profile-target flag.
- No Crystal stdlib semantics, pinned-body native lowering, recursive source
  closure, full Crystal compatibility, or S1/S2/S3 claim. The broader
  S0-to-S1-to-S2-to-S3 objective remains open; the current own-source census
  is core-only and is not whole-own-compiler coverage.
- The loaded profile itself does not add readiness. Only actual discovered
  pinned-source participation reaches the existing NotReady firewall.
- No claim of refusal precedence over an invalid project root, atomic no-follow
  filesystem reads, complete authority inventory, or universal absence of
  compiler delegation.

Refresh this evidence if any of the three flags, typed configuration,
production binding, authority bytes/lock, target, source roots, profile loader,
session refusal ordering, native gate, build toolchain, verification runner,
or input roster changes. A new own-source measurement is a separate frontier
and requires its own source snapshot and falsifier.

## Evidence

The [curated evidence packet](../.landmark/evidence/pinned-crystal-cli-discovery.json)
binds the clean-HEAD baseline RED, verified implementation source state,
focused guards, format check, actual product binary matrix, dynamic full suite,
input snapshot, root audit, decay triggers, and scope limits. It is an index
to raw receipts; its JSON shape alone does not prove that the commands ran.
