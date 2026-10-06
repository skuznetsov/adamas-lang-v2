# Indexed-write implementation record

**Status: VERIFIED within the bounded slice in the linked SDD and evidence
packet.** This implementation is a syntax increment, not an executable indexed
assignment. The tested source state was dirty at HEAD
`28b673510a6d6928a4ba7918741f5af8244b8a06`; no S1 build or receipt exists.

## Implemented boundary

The shared bracket parser consumes the access once before selecting read or
write. `IndexWriteParser` publishes only the three-child `IndexWrite` Call for
plain, non-safe, single-index assignment. A scoped statement permission routes
only complete direct method statements and one direct receiver-call-block
body. `IndexWriteOwnershipValidator`, source-layout checks, and the completed
tree validator independently reject invalid owner, slot, shape, and span
combinations. The exact AST projection is isolated in
`source_span_index_write_projection.py` behind the combined selector tuple in
the [SDD](INDEXED_WRITE_SDD.md). Existing postfix read selectors remain
unchanged.

Unsupported placements return tree-free `Unsupported`; native consumers
remain fail-closed. The RED run at base HEAD
`6b28b19acdb5748fbb4a913b4752e9534687d023` is retained as historical evidence:
16 focused examples, two expected positive failures, zero errors. It is not the
current result.

## Verification results

The following commands and runs were independently authenticated against the
captured source state. Raw output and bounded records remain under the ignored
`.cache/oracle/verification/` tree; these links identify the captured records.
The recorded `--label` values name no-clobber captures, and the gate rejects an
existing run label. For a replay, use a fresh `owner-static-<mode>-YYYYMMDD-NN`
label and update the corresponding record paths.

1. Focused Crystal specs:

   ```sh
   /Users/sergey/Projects/Adamas/adamas_v2/.cache/oracle/crystal-73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/source/.build/crystal spec spec/frontend/index_write_spec.cr spec/frontend/postfix_index_read_spec.cr spec/frontend/postfix_index_read_guard_spec.cr spec/native/owner_static_method_spec.cr
   ```

   Run13 passed 50 examples, 0 failures/errors/pending. Record:
   `.cache/oracle/verification/indexed-write/runs/index-write-focused-20261006-13/record.json`
   (SHA-256 `774c881b04f4259b8003f3d6b9e2970cf60a5ea5c39836d83fad57525a61c121`).
   The 50 examples are combined across these four specs, not 50 new
   indexed-write cases.

2. Full AST and owner/selector checker:

   ```sh
   /opt/homebrew/Caskroom/miniconda/base/bin/python3.12 -I -B spec/frontend/check_index_write_projection.py --candidate-direct .cache/oracle/verification/indexed-write/runs/indexed-write-full-source-20261006-06/wires/direct-method-body-write.candidate-wire.json --candidate-block .cache/oracle/verification/indexed-write/runs/indexed-write-full-source-20261006-06/wires/authored-block-body-write.candidate-wire.json --candidate-raw-range .cache/oracle/verification/indexed-write/runs/indexed-write-full-source-20261006-06/wires/raw-byte-range-full-source.candidate-wire.json --raw-range-fixture .cache/oracle/verification/indexed-write/runs/indexed-write-full-source-20261006-06/fixtures/raw-byte-range-full-source-pin-fixture.json
   ```

   The full-source capture record is
   `.cache/oracle/verification/indexed-write/runs/indexed-write-full-source-20261006-06/record.json`
   (SHA-256 `9c86b2542624ac1c521829e2984d51aff3f700d9e03ddad43289201400ae2d04`).
   The batch passed in 13.859 seconds with complete child streams, no timeout
   or output cap, 1,803 stable inputs, and identical before/after snapshots
   (`c46119088e914d593ec6a3ee8efd42a1f032f6c9f71a06e25415cf22b6b506b0`).
   The checker reported exact parity for 164 Pin nodes across three complete
   trees, including the entire RawByteRange module.

3. Read compatibility:

   ```sh
   /opt/homebrew/Caskroom/miniconda/base/bin/python3.12 -I -B spec/frontend/check_postfix_index_read_projection.py --candidate .cache/oracle/verification/postfix-index-read-design/preparation/candidate-green-v1/runs/postfix-index-read-candidate-ast-20261005-01/stdout.raw --legacy-preservation-manifest .cache/oracle/verification/postfix-index-read-design/preparation/projection-design/runs/legacy-preservation-20261005-01/legacy-preservation-manifest-v3.json
   ```

   Result: 12 exact wires, 141 Pin nodes, 226 candidate refs, seven legacy
   selector pairs; mutant and omitted-selector guards rejected.

4. Formatter gate:

   ```sh
   /opt/homebrew/Caskroom/miniconda/base/bin/python3.12 -I -B tools/candidate/owner_static_method_gate.py --mode format --run --label owner-static-format-20261006-07 --path spec/frontend/index_write_spec.cr --path spec/frontend/postfix_index_read_spec.cr --path spec/native/owner_static_method_spec.cr --path src/adamas_v2.cr --path src/adamas_v2/frontend/expression_parser.cr --path src/adamas_v2/frontend/index_access_parser.cr --path src/adamas_v2/frontend/index_read_parser.cr --path src/adamas_v2/frontend/index_write_ownership_validator.cr --path src/adamas_v2/frontend/index_write_parser.cr --path src/adamas_v2/frontend/nominal_arithmetic_parser.cr --path src/adamas_v2/frontend/parse_session.cr --path src/adamas_v2/frontend/parser.cr --path src/adamas_v2/frontend/parser_types.cr --path src/adamas_v2/frontend/syntax_node.cr --path src/adamas_v2/frontend/syntax_node_expression_validator.cr --path src/adamas_v2/frontend/syntax_source_layout.cr --path src/adamas_v2/frontend/syntax_tree_validator.cr
   ```

   Format07 passed the exact 17 selected paths with no formatter edits. Record:
   `.cache/oracle/verification/owner-static-method/test-gate/runs/owner-static-format-20261006-07/record.json`
   (SHA-256 `ce5466df498d9a3ff178a335e49bf3092364562a9d23dad9ec5171d701b81a26`).

5. Dynamic public Crystal suite:

   ```sh
   /opt/homebrew/Caskroom/miniconda/base/bin/python3.12 -I -B tools/candidate/owner_static_method_gate.py --mode full --run --label owner-static-full-20261006-03
   ```

   Full03 passed the exact dynamically selected 57-spec roster: 1,006
   examples, 0 failures/errors/pending, exit 0. Record:
   `.cache/oracle/verification/owner-static-method/test-gate/runs/owner-static-full-20261006-03/record.json`
   (SHA-256 `c52b305c59f01ab9941ade81456825f0d79afaf8b841afa6f9c02c9d32db9a66`).
   The recorded before/after input snapshot has 2,211 entries and SHA-256
   `6d8fa0073be9ae3dfc1e0539444ada7cb984b06769a611ad594763b59a19b801`; the
   roster was re-enumerated and matched. Standard output was 7,126 bytes
   (SHA-256 `b4e17405ebd454ac0fb7f9655db23185ddc379d9740c21d28c89642b8419b3f0`);
   stderr was the known 184-byte linker warning (SHA-256
   `7b0ef3189fcd86dcdd4fc70b3b9e8ef2a1c7117a541c53b17a3ad47d260d2743`).

## Refresh and rollback

The run06 full-source record binds the RawByteRange input (1,368 bytes, SHA-256
`416566bdbafb5e7526eae5571299df5393186febf309b4dfccff2bd5b9a87de1`), Pin
Crystal 1.21.1 source/toolchain, capture scripts, fixtures, wires, and checker.
Root independently rehashed the final 2,211 gate inputs and current sorted
57-spec roster with no drift. Refresh captures and affected gates after any
bound production, spec, fixture, projector, checker, runner, compiler, target,
or roster change; docs are not a substitute for the referenced raw records.

Rollback is limited to this feature's parser, syntax/owner validators,
projector, fixtures, and directly related specs. Preserve unrelated work and
captured evidence. Runtime index semantics, full Crystal compatibility, full
decoder `next`, and S0–S3 bootstrap remain open.
