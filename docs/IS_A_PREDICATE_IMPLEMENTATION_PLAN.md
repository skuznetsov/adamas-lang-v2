# `is_a?` predicate implementation plan

**Status: observer measurement VERIFIED; candidate syntax PROPOSED.**
The exact two-case observer diff, preservation captures, seven matrices, and
two diagnostic captures are complete and independently authenticated.
Candidate `is_a?` syntax remains unadmitted.
Complete Crystal compatibility and bootstrap remain the global objective.
The existing fixed-35 observation is status-only; this slice cannot close
whole-source parity or runtime behavior.

## Oracle fixtures and bounded command plan

Use the existing pinned full-AST capture tool
`tools/candidate/capture_source_span_fixture.py`. It accepts one source per
invocation, uses the pinned Crystal 1.21.1 compiler, binds the source,
emitter, runner, manifests, compiler and full pinned syntax `.cr` closure,
checks the complete AST and dense node IDs, and records pre-child and
before/after input hashes. Its existing caps are 65,536 source bytes, 1 MiB
combined output, and 120 seconds per child. Do not run `crystal` from `PATH`,
wrap multiple compiler children in a new runner, or treat a selected subtree
as full-file parity.

The applied and independently reviewed diff adds exactly two serializer cases:
metadata `nil_check: node.nil_check?` and children `obj` then `const`. The wire
envelope, schema, node IDs, and all prior node cases remain unchanged. The
bounded measurement batch is recorded in
`.cache/oracle/verification/is-a-predicate/preparation/matrices-20261007-01/matrix-27-33-diagnostic-39-40-20261007-01.json`
(SHA-256 `76f9bf35193098b9167ba5f64ad290f993e0bb31d8ce90fbbb00598c8c6a94f7`)
and preservation attestation
`.cache/oracle/verification/is-a-predicate/preparation/matrices-20261007-01/preservation-34-38-20261007-01.json`
(SHA-256 `fe67cc1244320f91ec323152bede28683b286c97ad9a30142355fc4509bcde46`).
These are Pin measurements only; they do not implement or imply candidate
parsing. The curated index for all 14 captures, their source/output bindings,
preservation comparisons, and the diagnostic limitation is [the IsA observer
evidence packet](../.landmark/evidence/is-a-observer-measurement.json).

The completed observer batch used these seven independent ClassDef
fixtures. Each source is a minimal class containing only the listed methods;
all method bodies retain their source text and were captured as one complete
class tree. The listed source and output paths are historical evidence and
must not be overwritten. A refresh requires fresh no-clobber labels and output
paths after revalidating every bound input.

| Fixture stem | Distinguishing contents |
| --- | --- |
| `is_a_parenthesized_types` | `is_a?(Item)`, qualified and global paths, `Array(Item)`, `Item | Other`, and `Item?` in separate methods. |
| `is_a_unparenthesized_types` | The same path, generic, union, and nullable forms after bare `is_a?`; these use Pin's separate `parse_union_type` branch. |
| `is_a_receiver_layouts` | Local, instance-variable, call-result, and method-call-result receivers; dot/keyword/type spacing and measured line/comment variants. |
| `is_a_expression_slots` | Method-body value, `return`, call argument, assignment RHS, and `if`/`unless` conditions as separate methods. |
| `is_a_grouping_and_postfix` | Parenthesized receiver/predicate, `.nil?`, and an ordinary-method suffix in separate methods. Assert `.nil?` serializes `nil_check: true`. |
| `is_a_prefix_binary_shorthand` | Prefix `!` and binary `&&` only. Receiver shorthand is measured separately by diagnostic 40; it remains outside candidate admission. |
| `is_a_adjacent_ternary` | Adjacent `? :` conditional with an IsA condition, plus an ordinary ternary control. This fixture is diagnostic only and cannot widen the IsA scope. |

The reviewed read-only preparation is
`.cache/oracle/verification/is-a-predicate/preparation/matrices-20261007-01/is-a-observer-measurement-plan.json`
(SHA-256
`8df8ab12dfb1aefb4e218a9e839be9cdbd480cacc3468467188b78bee03bab90`). It
contains the immutable seven matrix drafts, five preservation pairs, and the
separate diagnostics below. The IsA captures ran at unchanged HEAD
`9a939d308d36e586a6ecbadf2b005780dff7e383`; the batch attestation records
per-child HEAD, argv, input hashes, raw streams, and equality results. The five
preservation pairs used labels 34–38, paired respectively with old labels
22–26:

| Old capture | Preservation capture | Existing source basename |
| --- | --- | --- |
| `...-22` | `...-34` | `empty_typed_array_minimal_owner.cr` |
| `...-23` | `...-35` | `empty_typed_array_inventory_owner.cr` |
| `...-24` | `...-36` | `empty_typed_array_adapter_controls.cr` |
| `...-25` | `...-37` | `empty_typed_array_property_simple_path.cr` |
| `...-26` | `...-38` | `empty_typed_array_consumer_simple_path.cr` |

All five preservation stdout files are byte-identical to their paired old
captures; source basename/hash, parsed complete tree, and envelope also match.
The records classify each capture as PASS with stable bound inputs. The exact
argv vectors and raw stream hashes are in the batch attestation. Refresh this
evidence only under new no-clobber identities if a bound input changes. The
command below is retained as a historical bounded-wrapper example: its label
and fixture destination have already been used and must not be reused. No new
runner is part of this plan. The seven matrices 27–33 each passed as a complete
`Crystal::ClassDef` root with exact source and input bindings: 39/39/31/45/28/17/17
total nodes respectively, with 6/6/6/6/5/2/1 `IsA` nodes.

```sh
/opt/homebrew/Caskroom/miniconda/base/bin/python3.12 -I -B \
  tools/candidate/capture_source_span_fixture.py \
  --label source-span-full-file-pin-20261007-27 \
  --source spec/frontend/fixtures/parser_source_span_full_file/is_a_parenthesized_types.cr \
  --fixture spec/frontend/fixtures/parser_source_span_full_file/is_a_parenthesized_types.json \
  --root-kind Crystal::ClassDef
```

The historical batch used label suffixes `28` through `33` for the
remaining exact stems in table order. This tool has no separate `--prepare`
mode: its own manifest, pinned-source, source-path, no-clobber and pre-child
input checks are the capture preflight. Any future refresh needs fresh labels
and output targets plus independent review of all source hashes, Pin identity,
and exact argv vectors. The completed matrices were followed by two separately
reviewed diagnostic-only cells, labels 39 and 40:

| Label | Diagnostic source | Measured result |
| --- | --- | --- |
| `source-span-full-file-pin-20261007-39` | `is_a_as_question_diagnostic.cr` | `FAIL_CLOSED`, exit 1, zero-byte stdout, no fixture; stderr identifies unprojected `Crystal::NilableCast`. This is an emitter limitation, not a Pin parse refusal. |
| `source-span-full-file-pin-20261007-40` | `is_a_receiver_shorthand_diagnostic.cr` | PASS; 11-node ClassDef with one IsA. The receiver expands to `Call(block: true, block_arg: false)` and a Block with ordered `Var`, `IsA` children. This Pin observation does not admit candidate shorthand. |

Both outcomes and their raw stream/source hashes are in the batch attestation
above. The immutable preparation plan has one stale causal note in matrix 32
claiming shorthand is excluded because `Call.block_arg` is rejected. That
premise was refuted by diagnostic 40; its diagnostic-only scope note controls.
Matrix 32 itself contains only prefix and `&&`. The batch attestation also
records the per-capture HEAD and input bindings; its HEAD remained
`9a939d308d36e586a6ecbadf2b005780dff7e383`.

The candidate implementation phase still needs malformed-input and
source-borrowing tests. Keep those in the public-parser RED/focused spec, with
tree-free `Rejected` versus `Unsupported` expectations assigned only from
measured behavior. Do not manufacture an AST for malformed input or infer
parser behavior from a capture wrapper's nonzero exit.

## Implementation sequence after design approval

1. **Observer diff and preservation.** The exact two `Crystal::IsA` serializer
   cases are applied and independently reviewed. Preservation captures 34–38
   passed byte-identically against 22–26. Preserve this lineage; if a bound
   input changes, refresh under new no-clobber labels rather than rewriting
   records.
2. **Pin measurements.** Matrices 27–33 and diagnostics 39–40 are complete as
   recorded above. A grouped-matrix refactor was unnecessary because all seven
   complete roots captured successfully. Diagnostic 39 remains a narrowly
   classified serializer limitation; diagnostic 40 does not change candidate
   shorthand scope. The cache attestation is local evidence and decays when a
   bound source, emitter, runner, compiler, fixture, or HEAD changes.
3. **Behavioral RED.** Add a focused frontend spec for measured
   parenthesized and unparenthesized forms, their positive consumer slots,
   malformed/source-borrowing refusals, ordinary receiver-call controls, and
   preserved special-member/shorthand guards. Keep shorthand excluded unless
   a later independent admission explicitly expands that owner. Add a native spec that asserts
   the direct lowering attempt returns typed `UnsupportedSyntax` at the
   IsA span and produces no lowered artifact. Tests must compile on the
   current parser; if the enum is not yet present, inspect status and tree
   rather than referencing a nonexistent method/kind.
4. **Small syntax change.** After RED is authenticated, add one appended
   expression node kind and a private receiver-postfix helper. Keep the
   `is_a?` token classified as a special keyword; parse it through a dedicated
   branch, not generic `Call`. The helper must use the existing source
   revision, exact keyword/type spans, and the type parser only at the
   measured type position. Validate `obj` then `const` child order, the exact
   `IsA` span, `nil_check: false`, and absence of unrelated call metadata.
   Do not broaden type-owner permissions, postfix/binary/prefix composition,
   shorthand-block ownership, or ternary parsing to make a fixture pass.
5. **Focused evidence.** Run the narrow existing bounded gate after adding a
   dedicated IsA mode with the exact three proposed specs:
   `spec/frontend/is_a_predicate_spec.cr`,
   `spec/frontend/keyword_member_receiver_spec.cr`, and
   `spec/native/is_a_predicate_guard_spec.cr`. The run must show behavioral
   assertions, no compile errors, and the recorded input roster. Run the
   formatter on the exact changed compiled paths.
6. **Parity and current status.** Compare each admitted fixture's full
   candidate tree against its saved complete Pin AST with exact field,
   child-order, location and node-count equality. Then prepare and execute a
   fresh fixed-35 status run under new no-clobber identities. Preserve
   unsupported/rejected outcomes and identify the next barrier. The existing
   `candidate-status-20261007-10` result is historical baseline evidence and
   cannot substitute for this post-change run.
7. **Public gate.** Run the current full public suite under the repository's
   bounded gate with a fresh label and current complete source/spec bindings.
   No gate count is assumed in advance; report actual roster and result.

## Rollback and strongest failure mode

Rollback removes the new IsA parser helper, appended node-kind branch,
source/shape validation, focused specs, and the selected Pin projection
integration. Preserve existing keyword classifications and all `.nil?`,
`.as?`, `.responds_to?`, receiver-shorthand, and ternary behavior. Do not
restore unrelated work or overwrite failed evidence.

The strongest failure is accepting a suffix from token spelling alone: a
`Call(name: "is_a?")`, a type path clipped from a longer identifier, or a
keyword borrowed from a comment/string can look plausible while producing a
tree different from Pin. The guard must tie the exact special token and
complete type source to the receiver-owned node. A passing syntax projection
still says nothing about runtime type checks, type narrowing, LSP behavior,
or bootstrap closure.
