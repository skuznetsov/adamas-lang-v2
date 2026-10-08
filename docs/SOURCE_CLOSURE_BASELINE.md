# Bounded source-closure baseline

This records bounded inventories for the literal local production `require` closure rooted at `src/adamas_v2.cr`. It establishes captured membership and bounded Parser/Pin classifications, not full-source AST parity or Crystal compatibility. The historical Case-under-control and direct Case/When captures, method-header, generic-annotation-owner, generic-type-syntax, untyped-method-parameter, class-variable block, NilableCast, NilPredicate, typed-default, shared-type, receiver-read, and Gate A captures are scoped to their recorded source/tool snapshots.

## Current full-source qualification contract

**Status: proposed instrumentation; current full-source projection and parity remain open.** The current read-only literal/header-local discovery is rooted at `src/adamas_v2.cr` (4,943 bytes, SHA-256 `d9397924db1dd54ebed6b4503412daf01cf263e55d3ace80f8e2d1e71b807905`), the `shard.yml` library target rather than an executable compiler driver. Its preparation manifest is `/private/tmp/adamas-v2-current-closure-discovery-20261008-01/static-local-manifest-02.json` (SHA-256 `351097a24feda98da94cb30c628435222382e634c09911407d7d5ce54092ffbe`; static closure fingerprint `bff6b9fd04739f577132590f51b7a92e02f26de6aca1de55a08b75d5287546c5`). The accompanying read-only qualification note is `/private/tmp/adamas-v2-current-closure-discovery-20261008-01/qualification.md` (SHA-256 `2ad713e45737a455a0908d1d3809cde5e3cca663d35afd8b94d74c02e486e4ba`). At HEAD `419bd999f68936f3e1c62287339ed203a0869d6e`, the manifest records 105 first-seen DFS members, 122 ordered local edges, 17 direct external edges across five names (`digest/sha256`, `file_utils`, `json`, `set`, and `sync/mutex`), 1,104,545 source bytes, and a 52,905-byte largest member. The discovery envelope is 128 members, 2 MiB aggregate source, 64 KiB per member, and 2,048 edges. The snapshot had no unresolved local edges or cycle backedges. This is a literal/header-local source census only; it is not a `BootstrapManifest`, a recursive standard-library closure, or S0 typecheck/build acceptance. External requires are recorded, not recursively traversed. The manifest lives in temporary scratch, not the repository; a qualification run must revalidate it and preserve a fresh copy with its bounded run evidence or refresh it before use. Pin rows must bind Crystal 1.21.1 commit `73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef` and tree `730a7bb495489de56f9d9681e2f6fbcf86d64794`.

Qualification keeps independent results for every frozen member: Pin parse status; candidate parse status and exact diagnostic frontier; Pin and candidate full-tree projection status; and exact Pin-to-candidate comparison status. A `Complete` parse or matching node count never implies projection or parity. A Pin tree is projected independently even when the candidate has no tree. Unknown Pin node kinds/fields, candidate node kinds/fields, unresolved references, and unnormalizable ranges fail closed as explicit unsupported/refused projection results; no field, child edge, or source range may be silently dropped. The versioned coverage map must account for every published field and kind, every scalar, optional, and collection value, ordered child/reference edges, and source range. Node identities are local to one source tree; foreign-owner, dangling, duplicate, or cyclic references must be represented or refused according to an explicit schema rule.

The proposed compilation-unit law normalizes only Pin's `Crystal::Expressions.from` root forms (zero expressions to `Nop`, one to the sole expression, many to an `Expressions` sequence) into an ordered top-level sequence; it must preserve authored nested/parenthesized expressions and meaningful `Nop`s. The candidate adapter may strip only its declared unit/arena transport wrapper after validating the exact source tree, revision, root range, reachable nodes, and child order. Never unwrap an arbitrary singleton. Candidate references resolve through their exact tree/arena and revision. Pin source locations are 1-based Unicode-scalar coordinates; map them to bytes only by walking the exact UTF-8 source to a verified scalar boundary. Preserve raw line/column, represent unmappable coordinates explicitly, and compare logical end points to the final authored scalar rather than the candidate's exclusive byte endpoint. Repeated identities must be references or explicit refusal; in particular, validate the Pin `Call`/`Block` backlink without recursively duplicating the cycle. Any unsupported projection leaves parity open for that row; it cannot become a match through kind counts, selected-node samples, or a consumed-prefix comparison.

Use a new, separate current-closure path rather than widening the historical `compare_source_closure.py` profile table or the large `SourceSpanProjector`. Proposed modules are `tools/candidate/source_closure_manifest.py` (consume and verify the frozen discovery manifest), `tools/oracle/source_closure_pin_tree.cr` (independent Pin tree projection), `tools/candidate/source_closure_candidate_tree.cr` (candidate tree projection), `tools/candidate/source_closure_tree_normalizer.py` (closed field/kind map and root-wrapper normalization), and `tools/candidate/compare_source_closure_full_tree.py` (per-member lifecycle and exact comparison). A bounded gate and offline harness will bind those modules without changing existing schemas or profile receipts. These names remain proposed until the Pin serializer review fixes its wire contract.

The Pin serializer choice is **proposed**, not sealed: it must retain a complete per-source node/field/edge/range graph, stable local node IDs, and explicit unsupported status for any unhandled Pin shape. Write one bounded artifact per source and a compact receipt; keep stdout/stderr byte-faithful through `owner_static_method_gate.run_raw`. The gate owns one aggregate 120-second deadline for preflight, all member/step captures, and post-run checks; each child is capped at 115 seconds with five seconds reserved for cleanup, and combined raw stdout/stderr at 1 MiB. Reuse the exact existing private 11-key environment without adding ambient keys. Artifact limits are separate, explicit per-member and aggregate caps frozen in preflight. Never truncate a successful tree: on any cap, timeout, source/tool drift, unknown schema item, or incomplete artifact, report a bounded failure and preserve the raw streams and partial artifact inventory as non-success evidence. Compare only after all bound inputs are rehashed; a post-run drift invalidates the comparison claim.

The strongest falsifiers are equal counts with a changed nested scalar, child order, or span; a new unrecognized kind/field; a foreign, dangling, or cyclic reference; a missing/duplicated member; and artifact, receipt, or time-budget exhaustion. The eventual DoD is an honest row for every current member with separate Pin/candidate parse, Pin/candidate projection, and parity outcomes, plus exact structural equality wherever both full projections are supported. It does not claim full Crystal compatibility or whole-source parser success. The proposed bounded gate is `/opt/homebrew/Caskroom/miniconda/base/bin/python3.12 -I -B tools/candidate/owner_static_method_gate.py --mode source-closure-full-tree --manifest <fresh-frozen-manifest> --label <fresh-owner-static-source-closure-full-tree-label> --preflight`, followed, after a reviewed fresh preflight, by the same command with `--run`; those mode, manifest, and command interfaces are not available until implemented. See [the qualification plan](SOURCE_CLOSURE_QUALIFICATION_PLAN.md).

## Historical owner-static-method source census

At commit `61fdaf2f0580da9b12309b99bf0dd9a50d8d1dba`, the clean production `require` closure is 68 members / 751,649 bytes / 72 local edges / 10 external edges / 5 external names. Closure SHA-256 is `a7023e8a3fcd365d0c67d8b422a9fd8c13cb487b710816dc7df3101b47d7c4cf`. The schema-2 manifest is `.cache/oracle/vertical-v1-20261005-01/owner-static-method-v1/source-closure-v1/source-closure-manifest-postcommit-61fdaf2-20261006-01.json` (physical SHA-256 `dea625300e18e76a0d4c8363df7179df0128a507915c0a1fa5a2a188caab0de0`; logical SHA-256 `c93fb721f5552cd30a2102ebf8259a233aebc8e1944f49ebab65f44e32a608b0`). The opt-in profile `owner-static-method-source-v1` raises only the bounded envelope to 68 members and 786,432 aggregate source bytes; the 65,536-byte per-file, 120-second adapter, and 1,048,576-byte output limits remain in force. Historical profiles and captures are unchanged.

The bounded status run is `.cache/oracle/vertical-v1-20261005-01/owner-static-method-v1/source-closure-v1/runs/owner-static-source-closure-20261006-02/source-closure-result.json` (SHA-256 `3672f4e90d5b8a01e715e5598dde4469b4e1ef2fa991c4e6bf5fa01a92375055`); its wrapper record is `source-closure-wrapper-record.json` in the same directory (SHA-256 `baf5dffedd7f90a29c529572e4d6f139ca3f7a588b67afaf1d62f1a2892616f2`). It bound 54 relevant tool inputs with equal before/after snapshots. The Pin accepted all 68 sources. The candidate classified 7 `Complete`, 60 `Unsupported`, and 1 `Rejected`; all 68 full-source AST projection and parity fields remain open. The first tree-free unsupported witness is `src/adamas_v2/frontend/raw_byte_range.cr`, `UnsupportedSyntax` at bytes `[881,882)`, line 25 column 27, for `length = (@end_byte - @start_byte).to_i32`. The first rejected witness is `src/adamas_v2/native/scalar_call_target.cr`, `UnexpectedToken` at bytes `[2244,2249)`, line 86 column 18, where the candidate expected a method name after `.`. Eager lexer inventory is diagnostic only. The earlier `-01` attempt failed during Python import setup before either adapter ran and is not a parser observation. This capture qualifies bounded source membership and parser status only; semantic/runtime and S0–S3 bootstrap remain open.

## Historical direct Case/When candidate capture

The historical direct Case/When predecessor snapshot is based on HEAD `b8ddb330622c24b4da10f48e75ba83905baf05da`. Its literal production `require` closure contains 52 members / 551,304 source bytes / 56 local edges / 7 external edges / 5 names (closure SHA-256 `754a98d0d8f51796488a510d416776b065c5eedb5ef72a342ca579b0bf447e76`). The pin accepted all 52; the candidate returned 2 `Complete` and 50 `Unsupported`. All 52 full-source projections and parity remain open. The canonical manifest file is `.cache/oracle/verification/case-when-design/closure/manifests/case-when-closure-manifest-20261003-01.json` (file SHA-256 `6d756c8c529a04b520eeb2fd366d1bbeb1e0747dbf8be0ad47f97f57be61bb9b`; embedded identity `0dbc62cf5733a2482321d9cafd6ecd17042262e99105c79d15118f0aa1ebd0f1`). The result is `.cache/oracle/verification/case-when-design/closure/runs/case-when-closure-baseline-20261003-02/source-closure-result.json` (SHA-256 `24e8edf17759beac27015e97440df794c932d46c2c4f7b55d662a0c186bb3a76`); the capture record is `.cache/oracle/verification/case-when-design/runs/case-when-closure-baseline-20261003-02/record.json` (SHA-256 `59df1a8de73a54592e702aa24d45e03809bdfb98e156ec4e60778d0d917c39ee`) and binds 135 stable physical inputs.

The first Case diagnostic is `control_flow_parser.cr` `UnsupportedSyntax` `[635,639)`, “case statements are outside the admitted statement slots.” The pin accepted all 52. This is a bounded status capture, not full-source AST parity or whole-language support. The closure uses the approved 52-member / 557,056-byte aggregate envelope; the 65,536-byte per-file, 120-second, and 1,048,576-byte captured-output limits remain unchanged. The closure-baseline-01 attempt stopped at Python import setup (`No module named compare_native_slice`) before compiler execution; it is not a parser result. See the [Case/When packet](../.landmark/evidence/case-when-syntax.json).


## Historical Case-under-control candidate capture

The dirty snapshot is based on HEAD `626e9544cd8600ad2763804810027a927441d330`; the bound production set has 52 files / 555,920 bytes / 56 local edges / 7 external edges / 5 names (closure identity `50533bf7561d58c8742324c8256457e38023f2deb7580ef2b11afe88e78e2631`). The pin accepted all 52. Candidate status is 2 `Complete` / 50 `Unsupported`; full projection and parity remain open for every source. The census is `.cache/oracle/verification/case-when-design/closure/analyses/case-when-control-closure-census-20261004-01.json` (SHA-256 `ef56210f348e3e21816915c76a4f3d4caa19d0d77a2bbd3ad074e3054282cd0c`). The result is `.cache/oracle/verification/case-when-design/closure/runs/case-when-control-closure-baseline-20261004-01/source-closure-result.json` (SHA-256 `b90c9920d074595ceedfa362a219df5875a129f16ce5d839efd917751e7111b2`); its record is `.cache/oracle/verification/case-when-design/runs/case-when-control-closure-baseline-20261004-01/record.json` (SHA-256 `8be14c8247945ae002911a70e537b0f15a79d7254932944fb7002d62b75bf82f`). The canonical manifest is `.cache/oracle/verification/case-when-design/closure/manifests/case-when-control-closure-manifest-20261004-01.json` (file SHA-256 `299d5db7f617aa6d39b8169c6f26f6efdaaa0338a32758c6346b336ef5c89f11`; internal identity `30bf3dc9bc775d9255804eb1adaa96fccb68b5afd39bba0c8f7269853de03f58`).

The next diagnostic is an earlier `property` slot at `control_flow_parser.cr` bytes `[223,231)`, outside the Case corridor. The approved aggregate limit is 557,056 bytes; this snapshot grew 4,616 bytes from its 551,304-byte predecessor, slightly exceeding the preliminary 2.5–4.5 KiB forecast but remaining under the cap. The 65,536-byte member, 120-second, and 1,048,576-byte output caps are unchanged. The historical direct-Case `closure-baseline-01` attempt failed at Python import setup before compiler execution; it is not a result for the current Case-under-control baseline or a compiler/parser observation. The current bounded Case-under-control behavior is indexed separately in the [packet](../.landmark/evidence/case-when-control-syntax.json).

## Historical method-header candidate capture

The dirty candidate snapshot is based on HEAD `326b9c8a418d576faf8120ffd803371cb6b964ff`. Its literal local production `require` closure contains 50 members / 520,949 source bytes / 54 local edges / 7 external edges / 5 names (closure SHA-256 `dbef3ce0a16fdd90e0c4ecffb75288e2d82a0ee14f8758f4cd877e5ba4ce3945`). The manifest is `.cache/oracle/verification/class-variable-call-block-implementation/closure/method-header/manifest-fresh.json` (SHA-256 `315e0e34b55e18730b8c3c6498427753faf93682b84f628e4e87a6e8323c4fb5`; canonical manifest SHA-256 `ad2dae672db882694ce073b921c560b6a64ef8880185e293bb15fde7e3570400`). The captured result is `.cache/oracle/verification/class-variable-call-block-implementation/closure/method-header/run-fresh/source-closure-result.json` (SHA-256 `16a1682b2eb908182d3a5f8a21a13229e77f841a1c2c1e8aa47e3309ce785c86`).

The pin accepted all 50 sources; candidate status is 1 `Complete` and 49 `Unsupported`. Relative to the generic-owner predecessor, candidate status/phase and pin status did not change; 15 first diagnostics and 3 source identities changed. All 50 full-file AST projection and parity fields remain open. Limits remain 50 members, 65,536 bytes per source, 524,288 aggregate bytes, 120 seconds, and 1,048,576 captured-output bytes; the largest source is 40,880 bytes.

The harness record `.cache/oracle/verification/method-header-implementation/preparation/closure/runs/method-header-closure-harness-20261003-02.record.json` (SHA-256 `753d9d770686b7a2371e9ad18f069486a472202d8b388ea25799c0738dee54d9`) passed 32 checks. The manifest record `.cache/oracle/verification/method-header-implementation/preparation/closure/runs/method-header-closure-manifest-20261003-02.record.json` (SHA-256 `72c9effc7aaef901dec966250cd92a7e348dcb585faf00d7d68eeb8ce35d3e3c`) and closure-run record `.cache/oracle/verification/method-header-implementation/preparation/closure/runs/method-header-closure-run-20261003-02.record.json` (SHA-256 `28e71b01f8bb3a86498d76bc4d1caea3d27243793923e20d8ac06043e1dbd428`) passed with stable physical inputs. Their result is bounded status evidence, not whole-source parsing or AST parity. See the [method-header evidence packet](../.landmark/evidence/method-header-syntax.json).

The historical manifest-01 record `.cache/oracle/verification/method-header-implementation/preparation/closure/runs/method-header-closure-manifest-20261003-01.record.json` (SHA-256 `bf188c6d44513b82c2f07b93b44d1625f67c7179089ea218340df0be6ac6da76`) stopped at the approved scratch-directory guard (exit 2, checks false) before compiler execution. There is no closure-run record for label -01. The separate harness-01 passed; neither record is misreported as a successful closure capture.

## Historical generic-annotation-owner candidate capture

The fresh snapshot is based on HEAD `027e1e2f20fc1fa05dc7c7455de1a8caaad758f8`.
Its literal local production `require` closure contains 50 members / 516,152
source bytes / 54 local edges / 7 external edges / 5 names, with closure
SHA-256 `1f3c907b137cfdb3afc30d23bf7574ee4c3e7e150a131d5f5d98fc15c81973e2`.
The manifest file is
`.cache/oracle/verification/class-variable-call-block-implementation/closure/generic-annotation-owners/manifest-fresh.json`
(SHA-256 `11537ffbebeebbe62abcbd380ce9593ff4f658d810b529dea1bd6f14df370ca6`);
its canonical manifest identity is
`0241352358ee51a74be4b4ed65e33190b8da42485203e0447520dcfa90d96848`. The
preserved result is
`.cache/oracle/verification/class-variable-call-block-implementation/closure/generic-annotation-owners/run-fresh/source-closure-result.json`
(SHA-256 `d5b68598f043d998a067c87b53f2a40e931547feadb1e3a32b9215a355b09551`).
The pin accepted all 50; candidate status is 1 `Complete` and 49 `Unsupported`.
The largest source is 40,880 bytes. Existing limits were unchanged: 50 members,
65,536 bytes per source, 524,288 aggregate bytes, 120 seconds, and 1,048,576
captured-output bytes.

The harness and manifest phases passed with stable 235-input snapshots; their
record hashes are `9dd08631f029501bf4057c64795173cc9239041e2fc45026f3c5136aee9a915d`
and `7881e0d5129112104f302eb48a65bbdd3616b964e6fd5ccc6a8c9fbbb6c0c99d`.
The original run wrapper record
`.cache/oracle/verification/generic-annotation-owners-implementation/preparation/closure/runs/generic-annotation-owners-closure-run-20261003-01.record.json`
(SHA-256 `f548da2d072d176fc4a1d5c8daf24ba5facee2e0d36d0a708d02a45545536ad5`)
retains `checks_passed: false`: it expected `candidate.stdout.log`, while the
actual captured candidate stream is `candidate.stdout.json`. The offline
validator independently authenticated the preserved capture without invoking
a compiler. It found zero candidate status/phase changes, ten first-diagnostic
changes, five source-identity changes, zero pin-result changes, and all 50 pin
rows accepted. All 50 full-file projections and parity remain open. This is a
bounded status comparison, not a whole-source parser or AST-parity result.
The report and historical physical-input snapshot are indexed in the
[owner evidence packet](../.landmark/evidence/generic-annotation-owners.json).

## Historical generic-type-syntax candidate capture

The dirty candidate snapshot at HEAD `6607f4bb9b4c9250cd08b5d526844768d65c8f17`
contains 50 production sources / 512,921 source bytes / 54 local edges / 7
external edges / 5 names (closure SHA-256
`701b847532abbd94e3552b13ab94d2049b61221b08d5183ab3e2b5df55314911`). The pin
accepts all 50; candidate status is 1 `Complete` and 49 `Unsupported`. The
manifest is
`.cache/oracle/verification/class-variable-call-block-implementation/closure/generic-type-syntax/manifest-fresh.json`
(SHA-256 `985be2aefff8ccd7ba8c431ee57cddc8e4862f1e18ffdf3b3df1dff890d26681`);
the preserved result is
`.cache/oracle/verification/class-variable-call-block-implementation/closure/generic-type-syntax/run-fresh/source-closure-result.json`
(SHA-256 `36da41ad70f1308d533669f11a81726e83a0b23e9e2e7069573af663a8124fb9`).
The recovery validator checks those preserved outputs against 198 stable
physical rows; it did not rerun the compiler. All 50 full-AST projections and
parity remain open, with no consumed-prefix or whole-file completion inference.
The bounded census still has 8 field, 1 getter, and 1 `@ivar`-parameter generic
sites to examine; `@ivar` parameters remain default-denied. At that historical
snapshot, the proposed next return pointer was a pin-only design for
field/getter generic annotation ownership; it made no whole-file completion
forecast. That design has since been implemented at the bounded syntax scope
recorded above. The closure harness
passed 32 checks with the 50-member and 512 KiB limits unchanged. Harness,
manifest, run, and recovery record digests are indexed in the
[generic-type evidence packet](../.landmark/evidence/generic-type-syntax.json).

## Historical untyped-method-parameter candidate capture

The dirty candidate snapshot based on HEAD `861149d27e646a99b7a6b6d3eee167ccd7ee7fd6` has 50 members / 499,448 source bytes / 54 local edges / 7 external edges / 5 names. The pin accepts all 50; candidate status is 1 `Complete` and 49 `Unsupported`. Every member's full-file AST projection and parity remain open. The whole-source result is `.cache/oracle/verification/class-variable-call-block-implementation/closure/untyped-method-parameters/run-fresh/source-closure-result.json` (SHA-256 `c4a464f33727b67d7193f3efe280e1a133ab70238f4ba6bdf01a19920a4a8c4c`); manifest record `.cache/oracle/verification/class-variable-call-block-implementation/closure/untyped-method-parameters/captures/untyped-manifest-fresh-20261003-01.record.json` (SHA-256 `de2f7102b3d7b540fab104168e6fe14445b63f11374a4c5487182e8764098cb9`) and run record `.cache/oracle/verification/class-variable-call-block-implementation/closure/untyped-method-parameters/captures/untyped-run-fresh-20261003-01.record.json` (SHA-256 `0f93a103654f81152fb2a77808a4d0cc46d8ca1f5e01382e6254c4734749b3ef`) identify the captures; execution gates are indexed in the [feature evidence packet](../.landmark/evidence/untyped-method-parameters.json).

The three then-observed tree-free first-demand results are `source_revision.cr` `UnsupportedSyntax` `[1992,1993)`, `scalar_ir.cr` `UnsupportedSyntax` `[2360,26456)`, and `nominal_index_types.cr` `UnsupportedSyntax` `[2061,2062)`. The candidate reports no root or tree for these rows and does not infer consumed prefixes. This dirty capture is based on the cited HEAD, not execution at a later commit; full Crystal compatibility and whole-closure AST parity remain open. The closure harness accepts 50 members and rejects 51 with the other configured limits unchanged.

## Historical class-variable call-block candidate capture

The dirty snapshot at predecessor HEAD `d1e510287550684d86f251b6331ecbcf7d08622c` had 50 members / 493,493 source bytes / 54 local edges / 7 external edges / 5 names. The pin accepted all 50 members; the candidate returned 1 `Complete` and 49 `Unsupported`. All 50 full-projection and parity fields remained open. The final manifest record is `.cache/oracle/verification/class-variable-call-block-implementation/closure/captures/closure-manifest-50-20261002-02.record.json` (SHA-256 `1248cbce82949d7bca65bf6e947c43407ca477c892d407e245d348dff6febe4e`); run record `.cache/oracle/verification/class-variable-call-block-implementation/closure/captures/closure-run-50-20261002-02.record.json` (SHA-256 `83602a2cf8b6730fd74f937b1a3e67ce57e7e0f33419a106351394ebd1588a16`); result `.cache/oracle/verification/class-variable-call-block-implementation/closure/baselines/source-closure-baseline-50-20261002-02/source-closure-result.json` (SHA-256 `98358c52a7989d898b5a42c0996a20d2d991824b9a42dc4dec6d13f55bbfdedb`).

At that historical snapshot the unchanged `source_revision.cr` and `scalar_ir.cr` rows first stopped at untyped-parameter diagnostics `[710,711)` and `[982,983)`, after the then-observed operator spans `[502,504)` and `[795,797)`. The later untyped-parameter slice advanced those rows; these spans are not current. The dedicated ownership-validator source raised the member cap from 49 to 50; the closure harness accepted 50 and rejected 51. All byte, time, output, pin-sample, nesting, parser-node, and AST-depth budgets remained unchanged. See the [call-block packet](../.landmark/evidence/class-variable-call-block-syntax.json) for its other scoped gates and limitations.

## Historical NilableCast candidate capture

The dirty candidate snapshot based on HEAD `cacf913d8e9d8d8ee7f044621189dc4a46a50d3d` has a 49-member literal production `require` closure: 490,956 source bytes, 53 local edges, 7 external edges across 5 names, closure SHA-256 `7437a441a66a1c8d715a2bf87d0c088bdb33e0556ead55b56c3148076cae95c6`. The pinned parser accepts all 49 rows; the candidate reports 1 `Complete` and 48 `Unsupported`. Full-closure projection remains open. The current status record is `.cache/oracle/verification/nilable-cast-integration/runs/nilable-cast-source-closure-status-20261002-01/record.json` (SHA-256 `6c96b49b6055ddcd22b1335c7b240bd2c96855c27cb1c084776be0d576afbfe6`).

The captured manifest file SHA-256 is `132ab57d6f5c6312cac118072e595fa69e9c8361b08cae87cdc3252bf62b9b57`; its embedded canonical manifest identity is `5031968b36cff2f275624458ed503f10a4524d8f5fb8c2fe95737fe67eab73d2`. Closure-baseline result file SHA-256 is `484b0425d50d6cc1ef9775a6f3ce25daa3e6eef077af4ac037c6cc285bb4b8ba`. The 32-test cap harness accepts 49 members and rejects 50 with other limits unchanged (`.cache/oracle/verification/nilable-cast-integration/runs/nilable-cast-closure-harness-49-20261002-02/record.json`, SHA-256 `77e9ba0fd09352a822c071006f3040968a3bf7af58b5b3ab44592f6613c53601`).

The measured local-edge inventory increased from 52 to 53 with the added require edge, and the configured member ceiling increased from 48 to 49. Per-file/aggregate bytes, timeout, capture, sample, nesting, parser-node, and AST-depth limits remain unchanged. The closure packet covers membership and status only; it does not imply full pin-AST projection.

## Historical NilPredicate candidate capture

The fresh guarded run `nil-predicate-final-source-closure-20261002-01` is a
dirty candidate snapshot at predecessor HEAD
`429e76c3a9b45642744a99f872ec282e06042061`. The literal local production
`require` closure contains 48 members / 480,885 bytes / 52 local edges / 7
external edges across 5 names (closure SHA-256
`d9208370e6991768e86bf7d973e0859201a73364533c9c60c15f75db69809d5e`). The pin
accepts all 48; candidate status is 1 `Complete`, 46 `Unsupported`, and 1
`Rejected`. The result record is
`.cache/oracle/verification/nil-predicate-integration/runs/nil-predicate-final-source-closure-run-20261002-01/record.json`
(SHA-256 `c26e9b67f8d6c2772dfd7b42260aa983583f314daaf96cf1c45c72ee31b38afd`);
its manifest is
`.cache/oracle/verification/nil-predicate-integration/runs/nil-predicate-final-source-closure-20261002-01/source-closure-manifest.json`
(SHA-256 `928b49492e5f84a8ef9ba42ca0f4b3bfbb7a909cbc97c773a416c83d8c3d46ad`).
This is a bounded membership/status capture, not full-closure AST parity. The
separate NilPredicate packet establishes exact projection only for its 24
eligible fixtures and does not promote the remaining closure rows.

The cap harness accepts 48 members and rejects 49; all other limits remain
unchanged: per-file 65,536 bytes, aggregate 524,288 bytes, timeout 120 seconds,
capture 1,048,576 bytes, 32 pin samples, nesting 128, 100,000 parser nodes, and
AST depth 256. The harness record is
`.cache/oracle/verification/nil-predicate-integration/runs/nil-predicate-final-closure-harness-20261002-01/record.json`
(SHA-256 `17beff8b234c594914649a110a0a615fd234f0aed7df6f4b2cd0250d1f781125`).

## Historical typed-default candidate capture

The fresh guarded run is `typed-defaults-closure-status-20261002-01`, a dirty candidate snapshot based on predecessor HEAD `355daab47d221545af2928c997e9efeb520d8202`. The literal local production `require` closure contains 47 members / 472,489 bytes, 51 local edges, and 7 external edges across 5 names. Closure SHA-256 is `137e1f60715eb31b18a169c1776ec94e78c41d85b8fb649e04cbd63162461c0a`. The candidate reports 1 `Complete`, 43 `Unsupported`, and 3 `Rejected`; the pin accepts all 47. This is a bounded closure/status capture, not whole-closure AST parity. The result file is `.cache/oracle/verification/bootstrap-source-inventory/typed-defaults-frontier-20261002-01/closure-run/source-closure-result.json` (file SHA-256 `1d17cefc57bcc5155d229b855ab9716dcffa6f988afdd424b808f569cf34eaa0`); the saved manifest file SHA-256 is `e26b418720cd7860ad31041ae51123a01c2c688c87110fd9fd7ad473193af57d`, distinct from embedded manifest identity `9c8de1ab174820a343fe4c10dfa2aa373361d45f38417f52f59393e1066cd646`. Closure status record: `.cache/oracle/verification/typed-parameter-defaults-frontier/runs/typed-defaults-closure-status-20261002-01/record.json` (SHA-256 `6c5799c349ad1d5188d21f783376683e5dcce462548e8288a64d6061edc65c62`).

The three then-observed pin-accepted/candidate-rejected first-demand sites were `nominal_declaration_parser.cr` `as?` `[1969,1972)`, `scalar_lowering.cr` `.nil?` `[276,280)`, and `native_slice.cr` `.nil?` `[476,480)`. This historical capture does not establish whether those behaviors changed from an earlier candidate. Limits were per-file bytes 65,536; aggregate source bytes 524,288; adapter timeout 120 seconds; captured output 1,048,576 bytes; pin kind samples 32; parser nesting 128, nodes 100,000, and AST depth 256. At that snapshot the member ceiling had moved from 45 to 47. The 32-test source-closure cap harness, including 47-member acceptance and 48-member rejection, is `.cache/oracle/verification/typed-parameter-defaults-frontier/runs/typed-defaults-closure-harness-20261002-01/record.json` (SHA-256 `979686f022f2204bfb0510612f4a2dbf8d9dcf6d7182350c7077aed7bc5beb22`).

That historical closure represented a whole pin/source status profile, not the typed-default AST projection claim. The 21 fixture projection and parser/consumer gates are recorded in the [typed-default SDD](TYPED_PARAMETER_DEFAULTS_SDD.md) and [evidence packet](../.landmark/evidence/typed-parameter-defaults.json). Full Crystal/stdlib behavior, arbitrary-source AST parity, runtime default evaluation, and S0–S3 remain open.

## Historical shared-type candidate capture

The fresh guarded run is `shared-type-parser-phase2-20261002`, a dirty candidate worktree at predecessor HEAD `13d648d80e1b621850dbef41353006f290b1c00f`. The literal local production `require` closure contains 47 members / 463,919 bytes, 51 local edges, and 7 external edges across 5 names. Closure SHA-256 is `8106fe4317173e5d760d29397d373022de0c9ec76dcae8ffe4b083d1ddbb0444`. The candidate reports 1 `Complete`, 42 `Unsupported`, and 4 `Rejected`; the pin accepts all 47. This remains a closure/status capture, not full-source AST projection. The two dedicated shared-type fixtures have separate exact full-AST comparisons recorded in the [shared-type SDD](SHARED_TYPE_PARSER_SDD.md) and packet.

The four pin-accepted/current-candidate-rejected rows in that historical snapshot were two typed-default corridors (`decimal_uint64_literal.cr` at `= nil` `[298,299)`, `parser.cr` at `= ParseBudget.new` `[311,312)`) and two keyword-postfix corridors (`scalar_lowering.cr` / `native_slice.cr` at `.nil?` `[276,280)` / `[476,480)`). This capture does not establish how those behaviors compare with an earlier candidate. Fresh closure record: `.cache/oracle/verification/shared-type-parser-phase1/runs/shared-type-fresh-closure-20261002-01/record.json` (SHA-256 `79d2d8d49711f9286cd1e325b90c7a8a276448a3f79e765348c40a7a35264768`). The result file is `.cache/oracle/verification/bootstrap-source-inventory/shared-type-parser-phase2-20261002/run/source-closure-result.json` (file SHA-256 `07b47e9f4ea9b8971618f938fd54ee7494ce3f480794e57e52a57a201fe689f6`); the saved manifest file SHA-256 is `a04ded9b8d6a98f032c34773ea79f3b0702773ee8be333fea7344df6522590f0`, distinct from canonical manifest SHA-256 `5a1d760160894fe033a8e436c84056e503c2eda8aaf2c5547baef3c14e15ef61`.

Only the source-member ceiling changed, from 45 to 47, after adding the two parser modules. Per-file bytes (65,536), total source bytes (524,288), adapter timeout (120 seconds), captured output (1,048,576 bytes), pin kind samples (32), and parser budgets (nesting 128, nodes 100,000, AST depth 256) remain unchanged. The final-source closure cap harness passed 32 tests, including 47-member acceptance and 48-member rejection, in `.cache/oracle/verification/shared-type-parser-phase1/runs/shared-type-closure-harness-final-20261002-02/record.json` (SHA-256 `d51ff7a8ae07a0afb8592442839afab37d97e4588e82a045965f5266aebc2922`); it bound all 47 sources in that historical snapshot with stable before/after hashes. The two frozen shared-type fixtures and bounded adapter review are complete at the linked SDD/packet scope; that snapshot's 42 unsupported and 4 rejected rows are historical, not the current closure status.

## Historical receiver-read capture

The fresh guarded run is `receiver-ivar-phase2-20261002`, a dirty candidate worktree based on predecessor HEAD `7631e1ce36d8ad7ea5ce32719a815022a058b07b` with five dirty production-source paths. The literal closure contains 45 members / 455,554 bytes, 49 local edges, and 7 external edges. Closure SHA-256 is `1199e5411fb3a21b6e9c360cf78f17224a3ce81e53f3c5d137d1abaf73806cb1`; the canonical manifest SHA-256 is `b970e4579c453a4a4c4feb097e72a9e86743bb9b45917440157eb59043df9b3c`, and its file SHA-256 is `118c82dafe199e5fa19c45c998c4dd55232eb7e2c0315852467843a38d2a21b0`.

The candidate returned 1 `Complete`, 1 `Rejected`, and 43 `Unsupported` rows; schema-2 phases were 1 `complete` and 44 neutral `parser_result`. The pin accepted all 45. For `source_revision.cr` (2,628 bytes; SHA-256 `76be7bc929b004b8a9c8e3d98c88bc35dd5a3c84da2d3bea8482cd867ab7959f`), the candidate result is `Unsupported/UnsupportedSyntax [502,504)`, with no tree/root; the pin accepts 214 nodes, and full candidate projection remains open. The separate eager-lexer observation remains `UnsupportedSyntax [2594,2628)`; it is not the Parser's selected authority.

The result record is `.cache/oracle/verification/bootstrap-source-inventory/receiver-ivar-phase2-20261002/run/source-closure-result.json` (SHA-256 `f00ed2209d25affa9d0575f5e3813f724b49732d12125e6dc43ee276852f4cdd`). Pin inputs are Crystal 1.21.1 commit `73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef`, tree `730a7bb495489de56f9d9681e2f6fbcf86d64794`, and S0 binary SHA-256 `a8dcc320d058107ee84f8504ce42d87d929e2a31ec7f7e41a08992079aaf4fe6`. Per-file bytes (65,536), total source bytes (524,288), adapter timeout (120 seconds), captured output (1,048,576 bytes), pin kind samples (32), and parser budgets (nesting 128, nodes 100,000, AST depth 256) remain unchanged. This capture records source membership and bounded parser/pin status, not AST parity, full-source support, standard-library closure, or any S0–S3 stage.

## Historical Gate A capture

The fresh guarded run is `run-gate-a-schema2-guarded-20261001-01`, a stable dirty snapshot at HEAD `ec9fcb35bae14aa2380ff186541d1250e880b8ba` with eight dirty frontend source paths. The literal closure contains 44 members / 444,120 bytes, 48 local edges, and 7 external edges across 5 names. Closure SHA-256 is `1de2ce71a01415b4ceb0c4ce2b387540f8bbe50ac4480c5223532fd9e8e990b3`; the canonical manifest SHA-256 is `2971df9934ed028a3a563990d2e2d0bbcad621450aa5a350a8fa0fa12ba5337d`, and the manifest file SHA-256 is `55b77a39c2e95e3a232f6b33c66fe5ac4227a70e36220ece173bbd760838a7e2`.

The candidate returned 1 `Complete`, 3 `Rejected`, and 40 `Unsupported` rows; schema-2 phases were 1 `complete` and 43 neutral `parser_result`. The pin accepted all 44. Candidate-to-pin AST parity and full projection remain open for every row. For `source_revision.cr`, the actual Parser result is `Unsupported/UnsupportedSyntax [366,368)`, with no tree/root and no prefix acceptance inferred. The standalone eager inventory separately observes `Syntax [2594,2628)`; this is not the Parser's selected authority.

## Historical Gate A verification and limits

Gate A's captured gates include 124 focused and 233 full Crystal examples, 11 preserved differential profiles, a passing format check, a 1,100-statement scale probe, byte-identical standalone eager-Lexer projection, and 32 passing schema-2 Python harness tests. The packet records the pre-implementation Parser RED and schema-2 metadata/invalid-encoding REDs separately from successful compiler/parser gates. It also records 36 same-path, byte-identical members versus the adjacent schema-1 capture: standalone eager inventories and pin rows matched, while intentionally changed Parser diagnostic rows were not treated as equality targets.

The reviewed membership ceiling and denominator rose from 40 to 44, and expected local edges from 44 to 48, for the four scanner modules in the earlier cursor increment. Per-source bytes (65,536), total source bytes (524,288), adapter timeout (120 seconds), captured output (1,048,576 bytes), pin kind samples (32), and parser budgets (nesting 128, nodes 100,000, AST depth 256) remain unchanged. No AST budget was relaxed.

The capture is bound to dirty HEAD `ec9fcb35bae14aa2380ff186541d1250e880b8ba`; post-commit manifest-only publication has not been run. The older [source-closure packet](../.landmark/evidence/source-closure-baseline.json) remains unchanged as historical evidence for the earlier cursor snapshot at HEAD `211be4dd1d95207823c4194adfa7a42fc1383f33`; it is not the current Gate A result. The earlier 40-member baseline is also historical lineage.

## Reproduction

From a checkout containing the intended source snapshot and verified pinned oracle, use a new ignored output directory:

```sh
python3 scripts/prepare_oracle.py --verify
RUN_DIR=.cache/oracle/verification/bootstrap-source-inventory/run-source-closure-20261002T000000Z
mkdir -p "$RUN_DIR"
python3 tools/candidate/compare_source_closure.py --manifest-only \
  --output "$RUN_DIR/source-closure-manifest.json"
python3 tools/candidate/compare_source_closure.py --run \
  --manifest "$RUN_DIR/source-closure-manifest.json" --output "$RUN_DIR"
```

Use a fresh `RUN_DIR` for each capture. The expected membership, byte and edge counts, and closure digest are above; manifest metadata and its file hash vary with the captured HEAD and dirty-path state. This command reproduces the bounded inventory, not the separate parser/spec gates.

## Scope and refresh

The latest capture verifies only source membership and bounded parser/pin status; the receiver-read syntax capability is recorded separately in the [receiver-read packet](../.landmark/evidence/receiver-ivar-read-syntax.json). The historical Gate A claim is limited to its Parser diagnostic-selection boundary, membership, adapter completion, schema-2 classification, and recorded preservation checks. Whole-closure AST parity/projection, broader grammar, symbol/colon and slash-versus-division/regex classification, full standard-library support, semantics/runtime, LSP, and S0–S3 bootstrap remain open. Refresh when any reachable source bytes/edges, candidate or pin adapter, runner/harness, compiler, resource limit, or claim scope changes. A post-commit manifest-only capture may bind identical source bytes to a clean committed HEAD; it does not replace the dirty execution record.
