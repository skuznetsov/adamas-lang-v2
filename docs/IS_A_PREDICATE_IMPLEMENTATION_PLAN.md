# `is_a?` predicate implementation plan

**Status: VERIFIED within the measured syntax, source/owner guards, fail-closed native refusal, and six selected complete-AST comparisons; whole-source compatibility and the overall compiler/bootstrap objective remain IN_PROGRESS.**
The exact two-case observer diff, preservation captures, seven matrices, and
two diagnostic captures are complete and independently authenticated.
Candidate `is_a?` syntax has a fixed measured boundary. The parser and its
source/owner guards passed the bounded focused and selected public gates below;
the six selected complete-AST projection comparisons also passed. Whole-source
parity and broader Crystal compatibility remain open.
Complete Crystal compatibility and bootstrap remain the global objective.
The post-IsA fixed-35 observation is status-only; it does not close
whole-source parity or runtime behavior.

The measured parser implementation passed at unchanged HEAD
`3ccc0809f5b04cead81981c6566a3ab7109c18e8`, with 2,347 stable bound inputs:
focused gate `owner-static-is-a-20261007-04` passed 29 examples; format gate
`owner-static-format-20261007-10` passed the exact 19 compiled Crystal paths;
full gate `owner-static-full-20261007-07` passed 75 specs and 1,182 examples.
The six complete-AST comparisons for rows 27–32 passed in parity run02 (199 Pin nodes / 298 candidate references); the post-IsA
fixed-35 status-only run passed as `candidate-status-20261007-11` at HEAD
`3ccc0809f5b04cead81981c6566a3ab7109c18e8`: 28 Complete, 7 Unsupported, and
0 Rejected across 35 rows, with 119 stable bound inputs. Its terminal is
`.cache/oracle/verification/visibility-multiline-signature/candidate-baseline-preparation/runs/candidate-status-20261007-11/terminal.json`
(SHA-256 `fad9ca87a70414ab8edfc1dec50bafcd5b1f4ac26d5e5d05bfa2574c20e4f4ca`).
All five whole-production rows remain tree-free. In `nominal_inventory.cr`
the first diagnostic moved to the ternary `?` at byte 4154, span
`[4154, 11450)`, reported as `UnsupportedSyntax`. This status result neither
publishes a production-prefix AST nor establishes whole-source support. The
next whole-source step still requires separate measurements for ternary
syntax and the receiver-qualified `def self.collect` owner corridor.

The production IsA/ternary expression at
`src/adamas_v2/semantic/nominal_inventory.cr:133` is inside receiver-qualified
`def self.collect` at line 131. Rows 27–32 measure receiver-free method owners
only. A future whole-source advance must separately measure and admit both the
ternary form and its receiver-qualified owner corridor; neither is covered by
this slice's contract or completion evidence.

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

The focused shape spec now covers malformed-input and source-borrowing cases,
with tree-free `Rejected` versus `Unsupported` expectations assigned from the
measured parser behavior. Do not manufacture an AST for malformed input or
infer parser behavior from a capture wrapper's nonzero exit.

## Design-sealed candidate contract and RED

The candidate node is payload-free `IsAPredicate(receiver, type)` with
children ordered receiver then type. Ordinary `is_a?` projects to Pin
`Crystal::IsA(nil_check: false)`. The measured `.nil?` composition remains
`NilPredicate(IsAPredicate(...))`, projecting to Pin's `nil_check: true`;
there is no candidate `nil_check` field and no rewrite of `NilPredicate` or
`NilableType`.

Candidate admission is limited to rows 27–32: the measured parenthesized and
unparenthesized Path/GenericType/UnionType/NilableType operands, direct
method-body/return/call-argument/assignment-RHS/if/unless slots, ordinary
method suffix/grouping, `.nil?`, prefix Not, and `&&` at their measured
positions. Matrix 33 is adjacent ternary and diagnostic-only. Diagnostic 39
`.as?` is a Pin emitter limitation at `Crystal::NilableCast`, not a parser
refusal. Diagnostic 40 measures Pin receiver shorthand but does not admit
candidate shorthand.

Both type-matrix fixtures use `def union(value)` at line 18, and their Pin
`Crystal::Def` nodes retain `fields.name == "union"`. At the measured RED
baseline, the candidate scanner classified `union` as a keyword and the
method-name call site rejected it before parsing the measured body. The
implementation admits only that exact keyword spelling at the receiver-free
method-name consumption point; it leaves
`MethodParser#method_name_token?` and the lexer unchanged
(`src/adamas_v2/frontend/method_parser.cr:45-47,425-428`). `def self.union`
remains outside the measured route. The focused header guard and full suite
passed. Preserve the pseudo-method rejection for `is_a?` and other existing
exclusions; focused tests retain tree-free guards for `def unless`,
`def self.union`, and `def is_a?`. This matches pinned
Crystal's def-name mode: `parse_def_helper` switches tokenization before
`check_valid_def_name`, keyword spellings are returned as identifiers there,
and the validity check rejects a specific pseudo-method set rather than every
reserved word (`.cache/oracle/crystal-73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/source/src/compiler/crystal/syntax/parser.cr:3678-3707,3891-3894`;
`.../source/src/compiler/crystal/syntax/lexer.cr:1129-1135,6402-6419`).

Owner checks must account for the captured source/tree model without inventing
nodes: receiver-free Pin Defs have `has_receiver: false` and no synthetic
`Receiver(Implicit)` child, and candidate MethodDefs also have no explicit
implicit-receiver child. In a measured expression such as
`value.wrapper.is_a?(Item)`, Pin represents bare `value` as a childless Call
with `has_obj: false`, while the candidate uses a childless
`CallForm::Implicit` under the receiver call. Authenticate only that measured
expression shape. Pin wraps method statements in `Expressions`; the candidate
stores one body statement directly and groups multiple statements in
`Expressions`. The measured receiver-free MethodBody route may admit its
direct aggregate form, but this does not grant general body-expression
permission. An IsA expression under an explicit `self` method remains
Unsupported with no published tree; this does not admit the separately
unmeasured receiver-qualified owner corridor.

The authenticated candidate RED is
`owner-static-is-a-20261007-01` at HEAD
`3ccc0809f5b04cead81981c6566a3ab7109c18e8`: 14 examples, 8 intended positive
syntax failures, zero errors or pending, exit 1, stable inputs. Keep that
baseline immutable and separate from the successful Pin observer batch.

The implemented modular full-AST adapter uses profile
`is-a-predicate-full-ast-v1`, selector
`is_a_predicate_schema=is-a-predicate-v1`, Def
`call-block-full-ast-v1`, AST `generic-types-v2`, plus
`union_type_schema=union-type-v1` and `unary_not_schema=unary-not-v1` for
these matrix fixtures. This dedicated profile composes those exact selectors
without changing the existing Union or Not profile rules. All unrelated
selectors remain absent; no profile or selector is inferred. The helper
authenticates IsAPredicate source/span/ordered children and the complete
root/ref set; existing parser slot checks remain responsible for owner
admission. It must not reuse the nominal IsA nil-predicate adapter or grant
expression owners. The existing comparison CLI accepts this explicit profile/selector tuple. The six successful full-root comparisons are bound by the parity receipt indexed in the evidence packet; legacy Union and Not profile rules remain unchanged.

## Implementation and closure evidence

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
3. **Behavioral RED and guards.** Preserve `owner-static-is-a-20261007-01`
   as the original RED baseline. Its three-spec roster covered the eight
   measured positive syntax failures and existing controls; it did not include
   malformed/source-borrowing trees. Those falsifiers now live in
   `spec/frontend/is_a_predicate_shape_spec.cr` and were included in focused
   gate04. Keep shorthand excluded. The native spec asserts direct lowering
   returns typed `UnsupportedSyntax` at the IsA span and produces no lowered
   artifact; this guard passed gate04.
4. **Small syntax change.** The parser now adds an appended expression node kind
   and a private receiver-postfix helper. It keeps `is_a?` a special keyword
   and parses it through a dedicated branch, not generic `Call`. An IsA-specific
   type position admits measured Path/GenericType/UnionType/NilableType forms
   for the `IsAPredicate.const` child only, without changing neighboring type
   positions. The implementation preserves source revision, keyword/type
   spans, receiver-then-type child order, and absence of unrelated call
   metadata. Index/cast, Case/When, default/result, shorthand, adjacent
   ternary, and unmeasured postfix/composition owners remain closed; the shared
   `and_expression_operand?` predicate was not widened. In `MethodParser`, the
   measured keyword token `union` is admitted only as a consumed method name;
   all other keyword and pseudo-method restrictions remain. The focused and
   full gates cover both matrix Def names and the `def unless`/`def is_a?`
   negative header controls.
5. **Focused evidence.** The existing IsA mode uses the exact four specs:
   `spec/frontend/is_a_predicate_spec.cr`,
   `spec/frontend/is_a_predicate_shape_spec.cr`,
   `spec/frontend/keyword_member_receiver_spec.cr`, and
   `spec/native/is_a_predicate_guard_spec.cr`. The run passed at HEAD
   `3ccc0809f5b04cead81981c6566a3ab7109c18e8`: 29 examples,
   zero failures/errors/pending, with 2,347 stable bound inputs. Its record is
   `owner-static-is-a-20261007-04`; retain the earlier failed attempts as
   historical records, including the gate02 compile failure and gate03 owner
   failures. For a refresh, use a fresh no-clobber label:

   ```sh
   /opt/homebrew/Caskroom/miniconda/base/bin/python3.12 -I -B \
     tools/candidate/owner_static_method_gate.py --mode is-a --run \
     --label owner-static-is-a-<fresh>
   ```

   The exact 19-path format gate passed as `owner-static-format-20261007-10`
   at the same source state. Earlier format09 failed only on the formatter
   check for `is_a_predicate_ownership_validator.cr`; preserve that record.
6. **Parity and current status.** The six measured complete candidate roots for rows 27–32 match the saved Pin ASTs exactly, including fields, child order, spans, and full node/ref counts. Parity run02 passed all six with 199 Pin nodes / 298 candidate references and 139 stable bound inputs under the explicit profile/selector tuple above. The post-change fixed-35 status-only run `candidate-status-20261007-11` recorded 28 Complete / 7 Unsupported / 0 Rejected with 119 stable inputs; all five unchanged production sources remain tree-free. In `nominal_inventory.cr`, the diagnostic now stops at the ternary `?` at `[4154, 11450)`, inside receiver-qualified `def self.collect`. This is status evidence only, not a production-prefix AST or whole-source support. Any next advance needs separately measured ternary syntax and receiver-qualified owner permission. Historical baseline `candidate-status-20261007-10` and earlier comparison REDs remain unchanged.
7. **Public gate.** The bounded full public suite passed as
   `owner-static-full-20261007-07` at HEAD
   `3ccc0809f5b04cead81981c6566a3ab7109c18e8`: 75 specs, 1,182 examples,
   zero failures/errors/pending, and 2,347 stable bound inputs. Its command
   was:

   ```sh
   /opt/homebrew/Caskroom/miniconda/base/bin/python3.12 -I -B \
     tools/candidate/owner_static_method_gate.py --mode full --run \
     --label owner-static-full-<fresh>
   ```

   The passing result is scoped to its recorded roster and does not establish
   full Crystal compatibility, AST parity, or bootstrap closure.

## Rollback and strongest failure mode

Rollback removes the IsA parser helper, appended node-kind branch,
source/shape validation, focused specs, and any IsA-specific projection work
associated with this slice. Preserve existing keyword classifications and all
`.nil?`, `.as?`, `.responds_to?`, receiver-shorthand, and ternary behavior. Do not
restore unrelated work or overwrite failed evidence.

The strongest failure is accepting a suffix from token spelling alone: a
`Call(name: "is_a?")`, a type path clipped from a longer identifier, or a
keyword borrowed from a comment/string can look plausible while producing a
tree different from Pin. The guard must tie the exact special token and
complete type source to the receiver-owned node. A passing syntax projection
still says nothing about runtime type checks, type narrowing, LSP behavior,
or bootstrap closure.
