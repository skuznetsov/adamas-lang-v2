# Current-v4 static profile capacity implementation plan

Status: **executed and VERIFIED within the bound fixture/tool snapshot** in [.landmark/evidence/current-v4-static-profile-capacity.json](../.landmark/evidence/current-v4-static-profile-capacity.json). The implementation preserves v1 compatibility while verifying v2 capacity through actual capture and strict replay.

## Scope and guard

At the historical baseline, both the static source-profile roster and current-v4 capture roster were capped at 128 members. The change adds static source-profile v2 with a 256-member ceiling, keeps v1 at 128, makes v2 the default for new static manifests, and raises the current-v4 capture roster ceiling to 256. Preserve all other limits: 64 KiB/source, 2 MiB total source bytes, 2,048 edges, 128 KiB views/indexes, 16 MiB/member and 256 MiB/run artifact ceilings, the 115-second child bound, and the 1 MiB combined output bound. The independent census input ceiling remains 320.

The principal failure mode is a split boundary: the verifier accepts a profile but a Python or Crystal consumer still applies a hard-coded count, or a wider count accidentally relaxes an unrelated byte/edge/runtime ceiling. The driver checks profile-dependent caps in manifest/view preparation, the Python index reader and the Crystal `VerifiedView` reader, and it asserts the unchanged bounds. `Complete` results are reported as capture output, not parser compatibility.

## Executed verification

The bounded integration driver constructs fresh isolated Git fixture commits at 127, 128, 129, 256, and 257 members. Its tracked fixture growth changes only the unbound parser-port entry source and adds comment-only tracked leaves. The scanner creates the literal-require graph; the production manifest verifier and `prepare_verified_view` authenticate the positive profile inputs.

For every positive boundary, the driver invokes the built production Crystal candidate CLI without `--member-order`, retains all run artifacts, and calls strict run-directory replay to decode and validate every artifact. It also checks altered-source, altered-hash, order, duplicate, altered-edge, removed-source, and symlink-source refusals, plus nested profile limits in Python and Crystal. Nested v2/257 reader inputs are synthetic rejection-only DTOs after authentic production view preparation refuses the roster.

Definition of Done command:

```sh
SDKROOT=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk \
DEVELOPER_DIR=/Library/Developer/CommandLineTools \
PATH=/opt/homebrew/bin:/opt/homebrew/opt/llvm/bin:/usr/bin:/bin \
/opt/homebrew/Caskroom/miniconda/base/bin/python3.12 -I -B -S \
spec/frontend/check_current_static_profile_v2_capacity.py
```

Expected signal: `PASS_REAL_CURRENT_V4_CAPACITY_INTEGRATION`, with v1/128 and v2/129/v2/256 accepted, v1/129 and v2/257 rejected, and `PASS_ALL_ARTIFACTS` for each actual capture. The final independent invocation passed in 15.554 seconds at checkout HEAD `1ff9a4804d0d430e7e1f1cc3ae2b7afb2c6464dd`, with zero stderr and stable driver bytes. Its complete transcript and outputs are retained at `/private/tmp/current-v4-capacity-profile-v2-real-integration-20261009-13/`. The result JSON is 231,405 bytes with SHA-256 `54b579664d1630fd89baf7b6f0ca1fade384efcf86eaeaa6eefdffc896b3359b`; the driver SHA-256 is `717f69a7e4cd3c93a3eb2e25266e726b0924de7c1c6c40882caf6e6dc9e24fd5`. The independent invocation record is `/private/tmp/adamas-v2-capacity-root-review-20261010-01/record.json` (SHA-256 `a81f2ad42bb78916f87f2e8afecdca44c228336ab93807d1ff2a055ce33abcba`).

## Review and recovery

The fixture is a committed, isolated Git history rooted in the frozen source tree. The current checkout remained unchanged by fixture generation. If a guard fails, retain that attempt and its diagnostics; the driver uses a fresh no-clobber attempt on the next run. Do not treat the synthetic nested v2/257 DTO as verified-view evidence.

This is capacity verification for the exact captured source/tool/compiler snapshot. Changes to any bound current-v4 source, schema map, tool, or toolchain require a fresh run. The test does not refresh the repository's 127-member current corpus, parser compatibility, Pin AST parity, native semantics, or the S1/bootstrap status.
