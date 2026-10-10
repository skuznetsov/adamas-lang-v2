# Current-v4 static source-profile capacity

Status: **VERIFIED for the bound integration fixture and production-tool snapshot** recorded in [.landmark/evidence/current-v4-static-profile-capacity.json](../.landmark/evidence/current-v4-static-profile-capacity.json). This verifies a 256-member capacity path through manifest verification, view preparation, the actual Crystal CaptureRunner, and strict run replay. It does not claim that the current compiler corpus has 256 members or that parser/S1 support increased.

## Problem and decision

At the historical baseline, both the static literal-local-require source profile and the current-v4 capture roster were capped at 128 members. This change keeps static profile v1 at 128, adds separately identified profile v2 at 256, and raises the current-v4 capture roster ceiling to 256 so publication can carry the larger verified view.

New static-manifest production defaults to v2; callers can still select v1 and receive its historical bound. Manifest verification, verified-view preparation, the Python run-index reader, and Crystal's `VerifiedView` reader derive the static source-member ceiling from the nested source-profile identity. The current-v4 capture schema independently permits up to 256 members. No other source, graph, wire, artifact, run, child-time, or output limit is widened.

## Admitted behavior and bounds

| Boundary | v1 | v2 | Shared unchanged limits |
| --- | ---: | ---: | --- |
| Static literal-local-require roster | 128 members | 256 members | 2,048 edges; 64 KiB/source; 2 MiB/source total |
| Current-v4 capture roster | Historical ceiling: 128 | Current ceiling: 256 | 128 KiB verified view; 128 KiB run index |
| Census input inventory | Separate from source roster | Separate from source roster | 320 input paths |
| Capture artifacts | — | — | 16 MiB/member; 256 MiB/run |
| Operation resources | — | — | 115-second Crystal child; 1 MiB combined child output |

The 320-path census inventory is a bound on census inputs, not an alternate source-member limit. The source, edge, verified-view, index, artifact, and run limits retain their previous values.

## Evidence and falsifiers

The isolated fixture begins with the authenticated 127-member literal-header graph from the source bytes in Git tree `1ff9a4804d0d430e7e1f1cc3ae2b7afb2c6464dd`. It preserves all 25 schema-bound source bytes and the v1-v3 map bytes. It extends the graph by prepending literal `require` lines to the tracked but schema-unbound `src/adamas_v2/compiler/frontend_single_unit_parser_port.cr` and adding tracked leaves containing only comments. The production scanner derives each ordered member/edge graph; each size is a committed fixture state.

The production manifest verifier and Python view preparation produced these boundary results:

| Profile / members | Result |
| --- | --- |
| v1 / 128 | Accepted; actual capture and strict replay passed |
| v1 / 129 | Rejected at the v1 roster-size guard |
| v2 / 129 | Accepted; actual capture and strict replay passed |
| v2 / 256 | Accepted; actual capture and strict replay passed |
| v2 / 257 | Rejected at the v2 roster-size guard |

Each positive capture used the production Crystal CLI and `CaptureRunner`, followed the verified-view member order without `--member-order`, and was checked by the production strict run-directory replay against every member artifact. The 256-member run contains 256 member artifacts plus its index; its verified view is 115,496 bytes and its index is 98,600 bytes. At 256, the graph contains 306 edges and 1,328,100 source bytes.

The adversary checks also reject altered source bytes, altered member hashes, reordered and duplicate members, an altered literal edge, a removed local target, and a symlink source. A genuine prepared v2/129 view with its nested profile changed to v1 is rejected by Python view, Python index, and Crystal view readers. The v2/257 nested-reader inputs are synthetic rejection-only DTOs created only after production manifest/view preparation rejects the 257-member profile; they test independent reader guards and are not authenticated views.

## Claim boundary and decay

The observed checkout at HEAD `1ff9a4804d0d430e7e1f1cc3ae2b7afb2c6464dd` had 127 live closure members, and its member bytes matched the authenticated 127-member template. The 256-member fixture is a capacity test, not a new current-corpus census or a claim that the application has reached 256 live members. Fixture rows reporting parse `Complete` come from generated comment-only leaves; they are empty-input syntax observations and do not establish Crystal parser compatibility, AST parity, semantics, runtime, or `S1` completion.

This result is bound to the exact frozen source baseline, the 25 current-v4 schema-bound source hashes, all captured production-tool inputs, the unchanged v1-v3 map hashes, the v4 map identity, and the pinned Crystal executable. A change to any bound source, schema map, production tool, compiler, SDK, or toolchain decays the result and requires a fresh integration run. Later growth in the real closure does not make this pinned fixture demand a fixed live member count, but it also does not refresh current-corpus evidence. The broader Crystal → S1 → S2 → S3 goal remains open.
