# First Bounded Implementation Plan

**Status:** Executed for the bounded source-revision, byte-span, and node-owner
foundation; see the [source-foundation evidence packet](../.landmark/evidence/source-foundation.json).
The plan and its later gates remain useful for scope; this result does not
claim parser, LSP, semantic-resolution, layout/ABI, or runtime readiness.

**Path accounting:** The five implementation/spec paths in the packet are
separate from the three closure documents and the evidence packet. Together
these are the nine paths attributed to this slice; the repository scaffold
remains separately identified.

**Observed implementation anchors:** [SourceUnitKey equality/hash](../src/adamas_v2/frontend/source_revision.cr#L61),
[owned revision bytes and validity](../src/adamas_v2/frontend/source_revision.cr#L82),
[revision-bound UTF-8 spans](../src/adamas_v2/frontend/source_span.cr#L9),
[arena and node-reference equality/hash/guards](../src/adamas_v2/frontend/node_ref.cr#L34),
and [test-table validation before indexing plus same-slot equality checks](../spec/adamas_v2_spec.cr#L19).

## Scope and evidence

The first slice gives later frontend phases immutable source bytes, half-open
revision-owned byte spans, and node handles that cannot resolve through a
different arena with the same slot number. `SourceUnitKey` preserves the
workspace, URI, and resolution-root identities supplied by its caller as
opaque values. URI parsing, path or symlink canonicalization, dependency
resolution, line indexes, LSP encodings, lexing, parsing, and AST/compiler
nodes are outside this slice.

At plan authoring, the checkout was a module/version scaffold:
`src/adamas_v2.cr` contained no frontend types, and `spec/adamas_v2_spec.cr`
contained one placeholder assertion, `false.should eq(true)`. The focused
pre-implementation source/spec search below found no consumers of the proposed
revision/span/arena names. The placeholder has since been replaced by the
behavioral cases recorded in the evidence packet:

```sh
rg -n 'SourceUnitKey|SourceRevisionId|SourceRevision|ArenaId|NodeRef|AstNodeRef|ByteSpan|SourceSpan|NodeArena' src spec
# Exit 1: no matches.
rg --files src spec | sort
# spec/adamas_v2_spec.cr
# spec/spec_helper.cr
# src/adamas_v2.cr
```

The first command is deliberately bounded to implementation and spec consumers;
the SDDs are the design inputs. The shard declares Crystal `>= 1.21.0`. At plan
authoring, `crystal --version` reported Crystal 1.21.0, LLVM 22.1.8, target
`aarch64-apple-darwin25.6.0`. This host compiler is suitable for the
target-independent foundation checks, but it is not the pinned 1.21.1
compatibility oracle.

## Contract and completion signal

- Capturing a revision copies caller bytes into owned storage. Every exposed
  mutable byte view is also a copy; mutating the input or a returned view cannot
  change the captured bytes.
- Each revision has a process-local monotone `SourceRevisionId`; identical
  content or a repeated URI does not make a new revision equal to an old one.
  The id is not a cross-run cache key.
- Invalid UTF-8 bytes remain available unchanged and are marked invalid. Such a
  revision cannot produce a trusted span or node arena. This slice has no
  syntax/diagnostic model; it preserves the bytes and validity result needed by
  the later input-diagnostic boundary.
- `SourceSpan` is a half-open byte range owned by exactly one valid UTF-8
  revision. It rejects negative, reversed, out-of-range, foreign-revision, and
  non-scalar-boundary endpoints. Line and LSP coordinate conversion are later
  work.
- `NodeRef` contains an `ArenaId` plus an index. Resolution checks owner
  equality and index bounds. Two arenas with the same in-range index cannot
  alias. A retained old arena remains usable through that old owner; the
  current arena rejects its reference.
- Test payloads are opaque strings in a test-owned node table. Do not introduce
  AST, lexer, parser, or compiler node types to demonstrate owner checks. The
  table's dereference method must call the production `NodeRef` owner-and-bounds
  validator; it must not duplicate those checks in test code.
- One integrated foundation-API workflow covers a same-key edit from revision
  `r0` to `r1`, spans, opaque test nodes, retained `r0` access, rejection of an
  `r0` node through the current `r1` owner, and malformed-input rejection. This
  is end-to-end coverage of the foundation API only, not a full CLI or LSP
  end-to-end test.

**DoD commands** (executed for this slice; observed results are in the evidence packet):

```sh
CRYSTAL_BIN="${CRYSTAL_BIN:-$(command -v crystal)}"
test -x "$CRYSTAL_BIN"
CRYSTAL_VERSION="$("$CRYSTAL_BIN" --version | awk '$1 == "Crystal" { print $2; exit }')"
printf '%s\n' "$CRYSTAL_VERSION" | awk -F. '
  NF >= 3 && ($1 + 0 > 1 || ($1 + 0 == 1 && ($2 + 0 > 21 || ($2 + 0 == 21 && $3 + 0 >= 0)))) { found = 1 }
  END { exit !found }
'
"$CRYSTAL_BIN" --version
"$CRYSTAL_BIN" spec spec/adamas_v2_spec.cr
"$CRYSTAL_BIN" tool format --check src/adamas_v2.cr src/adamas_v2/frontend/source_revision.cr src/adamas_v2/frontend/source_span.cr src/adamas_v2/frontend/node_ref.cr spec/adamas_v2_spec.cr
```

Expected: the selected executable is Crystal `>= 1.21.0`; the focused spec
exits 0 with behavioral coverage for every contract above; the formatter exits
0. The byte-copy test must first produce its specified behavioral failure
before the copy implementation lands. The initial false placeholder was not
behavior evidence and has been replaced. These checks do not establish Crystal
1.21.1 compatibility or any compiler/LSP behavior.

## Planned execution sequence (historical)

The sequence below records the approved order used for the completed source
foundation. It is retained for audit and rollback, not as an instruction to
repeat the steps against the current checkout.

Risk is **CAUTION** because these identities become the ownership boundary for
future parser and semantic consumers. The strongest counterexample is an
in-range `NodeRef` from an old arena resolving to a different node at the same
slot in the current arena. The guard is an explicit same-slot, foreign-owner
spec, alongside constructor/view mutation checks and source-span boundary
tests.

1. **Record rollback state before touching code.** The repository has an
   unborn `HEAD`, and its scaffold and docs are untracked. Do not use Git reset,
   clean, checkout, or stash as rollback. Create an isolated backup of only the
   existing paths this slice may edit, record the full untracked status, hashes,
   and the new paths' absence, and recheck immediately before editing:

   ```sh
   ADAMAS_SLICE_BACKUP="$(mktemp -d /private/tmp/adamas-v2-first-slice.XXXXXX)"
   git status --short --untracked-files=all > "$ADAMAS_SLICE_BACKUP/status.txt"
   cp -p src/adamas_v2.cr spec/adamas_v2_spec.cr "$ADAMAS_SLICE_BACKUP/"
   shasum -a 256 src/adamas_v2.cr spec/adamas_v2_spec.cr > "$ADAMAS_SLICE_BACKUP/SHA256SUMS"
   test ! -e src/adamas_v2/frontend/source_revision.cr
   test ! -e src/adamas_v2/frontend/source_span.cr
   test ! -e src/adamas_v2/frontend/node_ref.cr
   ```

   If a proposed new path already exists or the status changed, preserve it and
   refresh the inventory before deciding whether to continue. Roll back by
   restoring only the two copied files and removing only new files proven
   absent in the inventory. Retain the backup until the initial commit is
   explicitly authorized. Do not stage or commit as part of this plan.

2. **Source revision behavior, test first.** In `spec/adamas_v2_spec.cr`,
   replace the placeholder assertion with a behavior test that captures a
   mutable `Bytes` input, mutates that input, mutates a returned byte view, and
   requires subsequent reads to equal the original bytes. Add the source key
   cases: equal opaque identity tuples compare equal; changing only the
   resolution-root identity compares unequal; the supplied URI is retained
   verbatim. Add revision-ID distinctness for equal content. Do not treat a
   missing-type compile error as the red signal. Add only the minimum
   compileable API surface in `src/adamas_v2/frontend/source_revision.cr` and
   require it from `src/adamas_v2.cr`; first run the copy spec against a
   borrowed-buffer baseline and observe the assertion fail because the captured
   byte changed. Then implement owned-copy capture and copy-returning views.
   Add malformed-byte coverage using an invalid sequence: bytes remain exact
   and `valid_utf8?` is false. Add the trusted span/node-owner rejection cases
   with the corresponding APIs in steps 3 and 4.

   **Inventory:** The observed pre-implementation baseline for
   `rg -n 'SourceUnitKey|SourceRevisionId|SourceRevision' src spec` is exit 1
   with no matches. After this step, rerun it; expected matches are confined to
   the module entry point, its source-revision implementation, and the single
   spec file. Do not report that expected result as observed until the command
   has run.

   **Verification:**
   `"$CRYSTAL_BIN" spec spec/adamas_v2_spec.cr` first reaches and fails the
   changed-byte assertion against the borrowed baseline, then passes after the
   owned copy and invalid-UTF-8 checks are implemented. Expected green signal:
   original bytes survive mutations through both aliases; invalid bytes survive
   capture with no trusted syntax construction path.

3. **Revision-owned byte spans.** Add tests to `spec/adamas_v2_spec.cr` before
   validation. Cover empty input and `"é🧪e\u0301"`; its valid byte boundaries
   are `0, 2, 6, 7, 9`. Accept `[0, 0]` for empty input and valid half-open
   ranges, and reject interior offsets (`1, 3, 5, 8`), negative, reversed and
   out-of-range ranges, and a span applied to a same-length different revision.
   Invalid UTF-8 has no trusted `SourceSpan`; its raw bytes remain available to
   the later diagnostic layer.

   To get a behavioral red rather than a missing-type compile error, add the
   minimum compileable `SourceSpan` API with a deliberately permissive
   production factory/validator, then run the focused spec: valid positive
   cases must pass, while explicit rejection assertions for an interior scalar
   boundary, a foreign revision, and malformed UTF-8 fail. Only then tighten
   production validation. If compilation or a positive case fails, repair that
   baseline; it is not a behavioral red.

   **Inventory:** The observed pre-implementation baseline for
   `rg -n 'SourceSpan|SourceRevisionId|SourceRevision' src spec` is exit 1 with
   no matches. At execution time, rerun before and after this step; after step 2
   the expected pre-step matches are only its source-revision references, and
   after this step the new span references should be limited to the module
   entry point, source-span implementation, and spec. Inspect every match to
   confirm each span remains revision-bound; these are expected results, not
   current observations.

   **Verification:** `"$CRYSTAL_BIN" spec spec/adamas_v2_spec.cr` first compiles,
   passes valid positive cases, and fails only the intended scalar-boundary or
   owner/malformed-input rejection assertions against the permissive baseline;
   it then passes after validation. The green signal is exact
   acceptance/rejection for the listed offsets and revision owner, not line or
   LSP position correctness.

4. **Arena-owned references.** Add same-index owner tests first, using two
   test-owned opaque node tables backed by distinct `ArenaId`s and immutable
   string payloads. In `src/adamas_v2/frontend/node_ref.cr`, an arena identity
   carries its source revision, opaque role, and unique arena nonce; `NodeRef`
   carries that owner and an index. Trusted owner creation rejects invalid
   UTF-8 revisions. Its production validator checks owner equality and bounds.
   Each test table's dereference operation must invoke that validator before
   indexing; the test table must not reimplement the guard. Assert the
   validator's explicit rejection for both foreign-owner and out-of-range
   refs; a generic array `IndexError` after indexing does not prove the bounds
   guard. Keep the old table in scope as its lease: its reference must still
   resolve there, while a current table with the same slot rejects it. Include
   a forged out-of-range reference. Do not add AST/CST payloads or parser
   behavior.

   As with spans, add a minimum compileable but deliberately permissive
   production owner validator before reading a test failure. The focused spec
   must compile and its valid owner-local lookup must pass; the foreign
   same-index and forged out-of-range rejection assertions must fail against
   that baseline; malformed UTF-8 owner creation must also fail its rejection
   assertion. A missing API compile error or failed valid lookup is not a
   behavioral red. The test table delegates validation to this production
   method and indexes only after it accepts the ref.

   **Inventory:** The observed pre-implementation baseline for
   `rg -n 'ArenaId|NodeRef|NodeArena|SourceRevisionId' src spec` is exit 1 with
   no matches. At execution time, rerun before and after this step; after step 3
   the expected pre-step matches are the source revision/span references, and
   after this step new owner/reference matches should be confined to the module
   entry point, node-reference implementation, and spec. Inspect every result;
   the expected post-step inventory is not an observed result until run.

   **Verification:**
   `"$CRYSTAL_BIN" spec spec/adamas_v2_spec.cr` first compiles, passes the
   valid owner-local lookup, and fails only the intended foreign-owner and
   out-of-range assertions and malformed-UTF-8 owner-creation assertion
   against the permissive baseline; it then passes after validation. Green
   requires old-owner lookup to succeed and current-owner lookup to reject the
   old reference.

5. **Close the bounded slice.** In `spec/adamas_v2_spec.cr`, add one integrated
   foundation-API workflow: create `r0` and edited `r1` from the same opaque
   `SourceUnitKey` (same workspace, URI, and resolution-root identities); check
   their distinct revision identities and revision-owned spans; retain `r0` and
   its old test table as the old lease, proving its bytes/span/ref remain valid;
   show the old `NodeRef` is rejected by the current `r1` table at the
   production validation boundary; then show malformed bytes are preserved
   but cannot create a trusted span or arena. This test joins the slices without
   introducing a parser, CLI, or LSP. Run the DoD commands above and inspect
   the changed-path list against the rollback inventory. The only
   allowed changes are `src/adamas_v2.cr`, the three new frontend files, and
   `spec/adamas_v2_spec.cr`. Keep the original test path and replace its false
   placeholder with these behavior assertions; do not skip the suite, weaken
   an expectation, or claim success from structural validation alone. If any
   guard fails, stop and repair this boundary before adding parser consumers.

## Later dependency gates

These are sequencing constraints, not additional executable steps for this
plan:

1. **Full frontend and contextual lexer/parser:** use captured revisions and
   owner-bound spans/refs to build the lossless syntax tree and semantic AST;
   preserve Crystal's contextual lexer/parser behavior and admit no trusted
   syntax from malformed UTF-8. Pin the 1.21.1 source/stdlib oracle before
   compatibility differentials. Line indexes, LSP position encodings, parse
   recovery, leases, snapshots, and edit freshness belong here.
2. **Resolver and semantic project:** add canonical declaration/type/call
   identity, ordered project inputs, demand dependencies, and immutable
   publication/invalidation. Do not use display strings or old node refs as
   cross-revision identity.
3. **Imported generic 8-to-16 layout/ABI vertical slice:** on two source units,
   edit imported `Payload(T)` from one 8-byte field to two while the importing
   document stays unchanged. Refresh field, owner, argument, and result facts
   from one snapshot; compare cold CLI facts and reverse discovery order. Before
   target-dependent differentials, select pre-provisioned Crystal 1.21.1 source
   and stdlib at commit
   `73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef`, and record the exact compiler
   binary, target triple, backend/LLVM, and runtime artifact identities. Require
   the version/hash checks to match that manifest; do not download or install
   toolchains as part of this source-foundation plan. The observed host's 1.21.0
   compiler is not a compatibility oracle.
4. **Shadow-only memory analysis:** after semantic and layout facts exist,
   report typed escape/effect/ownership/root facts for local versus escaping,
   unknown-FFI, and published values. Unknown stays unknown; generated
   allocation and reclamation remain unchanged. Pin the target runtime/collector
   before any target-specific memory differential. Allocator switching,
   memory-safety, and performance claims require separate falsifiers and are
   outside this plan.

The first foundation needs no LLVM or collector pin and proves no full parser,
LSP freshness, ABI, allocator, or runtime behavior.
