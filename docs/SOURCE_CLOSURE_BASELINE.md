# Bounded source-closure baseline

This record covers a bounded inventory of the literal local production `require` closure rooted at `src/adamas_v2.cr`. It verifies the captured source membership, adapter row inventories, and unchanged-row comparison for the contextual cursor snapshot. It does not establish full parser or language compatibility.

## Captured source state

The successful run used a stable dirty snapshot at HEAD `211be4dd1d95207823c4194adfa7a42fc1383f33`. Its seven dirty source paths were:

```text
src/adamas_v2.cr
src/adamas_v2/frontend/lex_item.cr
src/adamas_v2/frontend/lexer.cr
src/adamas_v2/frontend/lex_scan_candidate.cr
src/adamas_v2/frontend/lex_scan_cursor.cr
src/adamas_v2/frontend/lex_scan_engine.cr
src/adamas_v2/frontend/lexer_legacy_policy.cr
```

The raw Git porcelain paths matched the manifest metadata. Pre-run and post-run snapshots recorded identical hashes for all 44 closure members and all tool inputs.

| Measure | Captured value |
| --- | ---: |
| Local production members | 44 |
| Source bytes | 441,986 |
| Local require edges | 48 |
| External edges / names | 7 / 5 |
| Manifest file SHA-256 | `4204695785ce24fc873231d97c809fa34a119052cfc8de908d94419bf81fcc2a` |
| Canonical manifest SHA-256 | `9b71f30933871252723f9df119999ec8975e1ba68709849cf8249b68c4a7e0e7` |
| Closure SHA-256 | `f9c47181f644f240d083e0842bebd6ee702487587e5330ddd6f7f7ab039f2e8f` |

The pinned reference was Crystal 1.21.1, commit `73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef`, tree `730a7bb495489de56f9d9681e2f6fbcf86d64794`; its compiler was 38,792,408 bytes with SHA-256 `a8dcc320d058107ee84f8504ce42d87d929e2a31ec7f7e41a08992079aaf4fe6`. Pinned oracle verification exited 0.

## Bounded classification result

The runner completed. Both adapters exited 0 and returned 44 rows. The candidate classified 1 row `Complete` and 43 `Unsupported`: 40 eager-lexer phase rows and 3 parser phase rows. Selected gate counts were 40 `lex_unsupported` and 4 `parser`. The pin accepted all 44 sources and recorded node-kind counts plus at most 32 preorder sample entries per source.

Candidate-to-pin parity and full projection remain `open` for every row. The completed runner status means the bounded adapters and row records completed; it is not a parity or parser-completion result.

## Guard limits

The reviewed member ceiling and expected denominator changed from 40 to 44, and the expected local-edge count changed from 44 to 48 to include the four new scanner modules. The external-edge count and external-name count remained 7 and 5. The remaining recorded resource caps stayed at 65,536 bytes per source, 524,288 bytes total, 120 seconds per adapter, 1,048,576 captured-output bytes, and 32 pin sample entries per source. No parser or AST budget was relaxed. `source_revision.cr` is one of the byte-identical unchanged members below.

## Unchanged-row comparison

The previous measured baseline was HEAD `b97eda9a756dd055da122e2b9f716881cc7c750a`: 40 members, 430,552 source bytes, 44 local edges, 7 external edges, and 5 external names. Its manifest file SHA-256 was `682c83124c62b7344e92d8572804dde9e80849416747576baf61fc07fe83a906`, canonical manifest SHA-256 `e5b618ca968246306c5613ae591b3cfd5cb3f330bf0823038503dbd90807546c`, and closure SHA-256 `ec40162ae6f7ff444cd7dc99e6acf5605a17dc0e2e8282748b4af67d836a0c2c`.

A one-shot checker matched members by path, byte count, and source SHA. Of the old 40 members, 37 were byte-identical in the new capture. For those 37, candidate and pin JSON rows were each exactly equal to their historical rows, excluding only the envelope `manifest_sha256`; both sides had zero mismatches. The historical candidate and pin captures had SHA-256 `238293fcde4c95ba81cbe82416da35179a78a5cf0b98117e22c5579b8b02cb88` and `be1289065cb90704d24ecfcf09322a500c8966e5b28311dca780e6fea9408a6d`. This checks row stability for unchanged inputs, not AST parity.

## Harness correction and non-results

The dirty-path regression first failed as intended: trimming all porcelain output removed the leading status column, causing `src/adamas_v2.cr` to be recorded as `rc/adamas_v2.cr`. The runner now trims only the resolved HEAD field and preserves raw porcelain paths. The focused regression and complete Python harness then passed: 24 tests, exit 0.

The first dirty manifest attempt, lease-01, has invalid path provenance and was rejected before either adapter ran. Its manifest file SHA-256 is `e5a31d54772de9c99369691711fcb74a5dc766b7bd549eb1acb99c38fcb10628`; it recorded `rc/adamas_v2.cr`. The initial lease-02 preflight helper also stopped on a comparison-shape assertion because it compared a manifest `order` field absent from the snapshot records. The check was narrowed to path, byte count, and SHA fields; all 44 source hashes, tool hashes, and raw porcelain paths then matched. Neither event is a compiler or parser result.

Both successful adapter runs emitted the same 184-byte configured LLD search-path warning (SHA-256 `7b0ef3189fcd86dcdd4fc70b3b9e8ef2a1c7117a541c53b17a3ad47d260d2743`). The capture is bounded but not hermetic.

## Reproduction

From a checkout containing the committed source snapshot and with the pinned oracle available, use a new ignored output directory:

```sh
python3 scripts/prepare_oracle.py --verify
RUN_DIR=.cache/oracle/verification/bootstrap-source-inventory/run-source-closure-20261002T000000Z
mkdir -p "$RUN_DIR"
python3 tools/candidate/compare_source_closure.py --manifest-only \
  --output "$RUN_DIR/source-closure-manifest.json"
python3 tools/candidate/compare_source_closure.py --run \
  --manifest "$RUN_DIR/source-closure-manifest.json" --output "$RUN_DIR"
```

Use a fresh, unused `RUN_DIR` for each attempt. With identical reachable source bytes and require edges, expect 44 members, 441,986 bytes, 48 local edges, 7 external edges, 5 external names, and closure SHA-256 `f9c47181f644f240d083e0842bebd6ee702487587e5330ddd6f7f7ab039f2e8f`. The manifest hash can differ because the committed checkout has a different HEAD and clean/dirty metadata.

This baseline records the pre-commit dirty capture. The post-commit manifest-only capture and clean-HEAD comparison have not yet been performed; do not read this record as publication evidence for the committed source state.

## Scope and refresh

This is a verified bounded classification and inventory result for the captured literal local closure. It does not claim candidate parser coverage, exact AST projection, complete Crystal or standard-library compatibility, dynamic or transitive dependency closure, require loading, semantic/runtime completion, LSP readiness, or S0–S3 bootstrap. The literal local denominator excludes dependencies, standard-library sources, dynamic requires, and broader source roots.

Refresh the capture if reachable source bytes or require edges, candidate or pin adapter, runner or harness, pinned compiler/toolchain, resource limits, or claim scope changes. A separate manifest-only capture is required after the atomic source commit to bind the committed HEAD.
