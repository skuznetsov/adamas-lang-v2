# Pinned Crystal candidate expansion foundation

**Status: VERIFIED within the bounded pure-helper scope at precommit HEAD `b433f729fa8da3a9b26606307b7459b09c7eec32`.** The gate tested these three source/spec paths at that recorded precommit state. Repository gate -02 passed the exact three-file format check, the focused 17-example spec, and the dynamically discovered full suite (145 spec files / 1,779 examples), all with zero failures, errors, or pending examples. Root independently audited the actual receipts, streams, source/spec pins, unchanged inputs, and cleanup; the scoped verdict was ROBUST. This claim covers the helper behavior below, not a product require consumer.

## Admitted behavior

The helper ports the non-wildcard bare-literal branch of pinned Crystal 1.21.1 `CrystalPath#each_file_expansion`, preserving the returned candidate order. `CandidateResolver.resolve` checks roots in vector order and, within each root, candidates in expansion order. A regular-file state returns a match. A directory or explicit absence continues; symlink shadows, blocked ancestors, and unknown/incomplete inventory refuse. `append_target_root_once` checks target candidates in base-root order, appends the first present target directory once, and refuses unknown, blocked, or mismatched profiles.

Inventory values are immutable and structurally checked, but the helper does not authenticate their origin or completeness. A caller-supplied complete-root set is only an input to this pure calculation. The helper performs no filesystem access, authority decoding, source capture, or provider lookup.

## Pinned source anchor

The reference behavior is in the pinned Crystal 1.21.1 `src/compiler/crystal/crystal_path.cr`: `add_target_path` begins at line 80 and appends the first existing target directory before returning; `each_file_expansion` begins at line 134 and yields the direct `.cr` candidate followed by shard and nested candidates in a defined order. This port covers the non-wildcard bare-literal branch and represents path state through the supplied inventory. It does not port the relative-to-directory or wildcard lookup branches.

## Product boundary and continuation

This is a compiler foundation, not a require consumer. It does not change existing local or relative require behavior and is not called by CompileSession or ProductCompiler. It establishes no standard-library source resolution, parser support, semantic result, native lowering, runtime, full-source compatibility, or S1 stage.

After this bounded result is committed, consume the pure foundation promptly in the separately specified CompileSession pinned-stdlib require path. That consumer must bind an authenticated source inventory and target profile before using these value-level operations; structured rows and matching hashes alone do not establish that authority.

## Verification and current evidence

Gate -02 ran pinned Crystal 1.21.1 against the three bound source/spec paths. The exact format command passed for `pinned_crystal_candidate_state.cr`, `pinned_crystal_candidate_expansion.cr`, and `pinned_crystal_candidate_expansion_spec.cr`; the focused spec passed 17 examples; the dynamic repository roster passed 145 spec files / 1,779 examples, with zero failures, errors, or pending examples. Each supervised child exited 0. Prepared, before, and after input snapshots were byte-identical (3,412,209 bytes; raw SHA-256 `0e54a1f70e8fb33937ff0ab0067fb1ae49188fa3bdc642be2510457ec00a2a79`; canonical SHA-256 `164f7d9327107419f4f85c9c3b915e60c978a6ce7bf575f7349e744706514d11`). The dynamic roster contained 145 spec files (SHA-256 `e9f7828743876b44cb734b98c0a2cd78363866972608cd9abb06361722d2cfe3`). Root's independent review was ROBUST within the declared helper and tested-refusal scope. The durable packet links the aggregate result, each step receipt and stream, snapshots, and source pins.

Gate -01 failed its exact-three-file format step because the spec had an extra final blank line; it stopped before focused and full specs. Gate -02 corrected that formatting issue and completed all three steps. An earlier private 17-example synthetic run used copied inputs and remains historical; it is not repository verification or a product require test.

## Refresh and rollback

Refresh this record if the helper, its spec, the pinned Crystal version or CrystalPath source, or the gate runner changes. The source-authority inventory and target-profile binding are separate inputs to the future consumer and must be independently refreshed there. If the helper is rejected, remove or revert the isolated foundation commit before integrating a consumer; do not broaden the claim to preserve the work.
