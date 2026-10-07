# Empty typed-hash expression implementation plan

**Status: VERIFIED within the bounded syntax, owner/consumer guards, selected
full-AST projection, preservation, and test-gate scope below.** The focused
three-spec gate passes 31 examples with 0 failures, 0 errors, and 0 pending in
`owner-static-empty-hash-20261007-06` (record SHA-256
`5fbf1967513dcf9e81f461e83b822a128724998193dd4e3605810a591cdcb579`). It
includes the direct/grouped Hash-as-index-value refusal. The public full run
and format gates pass at the bound source state: full03 is 68 specs/1,131
examples (record SHA-256
`cd135c8c050c1cb6005290aa742864fddc8f0a1e0c24594c63443d55b1205942`) and
format06 checks 24 `.cr` paths (record SHA-256
`773a153eaf7badce41994ad97791875676626c3960a497184b1c52b12915cd68`), both
at HEAD `2d6e146`. Two role-preserving owner fixtures match their complete Pin
ASTs; the fresh post-guard fixed35 status run reports 28 `Complete`, 7
`Unsupported`, and 0 `Rejected`. All five whole-production rows remain
tree-free `Unsupported`; no production whole-file AST parity is claimed.
This plan follows
[`EMPTY_TYPED_HASH_SDD.md`](EMPTY_TYPED_HASH_SDD.md). The measured Pin-only
layout witness establishes syntax only, not candidate parity. The change is
CAUTION: it adds a parser node,
source-owned validation, several narrow expression consumers, and a new Pin
projection selector. Rollback is limited to the hash token/parser/node/
validator/projection changes, focused tests, and these two proposal documents.

## Scope and consumer inventory

The grammar addition is one source-authenticated `HashLiteral` atom for
`{} of KeyPath => ValuePath`. It does not create a new statement, method,
owner, receiver, block, assignment-target, or constant-initializer route.

Before editing, re-run this bounded inventory and review the exact consumers:

```sh
rg -n 'expression_kind\?|property_initializer_node\?|expression_node\?|nominal_constant_value\?|and_expression_operand\?' \
  src/adamas_v2/frontend
```

The parser's shared `ExpressionParser.parse_atom` is reached from standalone
method-body expressions, regular call arguments, return values, control
conditions, parameter defaults, and the local/instance-variable assignment,
Property, and When paths. Concrete call sites include
`ExpressionParser.parse_statement` and `parse_regular_arguments`,
`ControlFlowParser` return/condition continuations, and the Case/When
continuation in `parser.cr`. Reachability at the atom parser is not proof that
each raw AST owner slot validates. Test standalone body, ordinary argument,
return, and condition slots separately from the production assignment
witnesses; the two source assignments are not an assignment-only allowlist.

The current validator anchors are `syntax_node_callable_validator.cr`'s
`expression_kind?` for `ParameterDefault`,
`syntax_node_declaration_validator.cr`'s `property_initializer_node?` for
typed Property initialization, and `case_when_ownership_validator.cr`'s
`expression_node?` for `WhenHeader` conditions. The latter predicate is also
used by Case subject and statement logic, so add a When-specific predicate or
equivalent slot dispatch instead of widening it globally. Include
`syntax_node_expression_validator.cr` in review/tests for any narrow ordinary
expression classification it actually needs. Keep its `nominal_constant_value?`
and broad `and_expression_operand?` unchanged. Existing assignment RHS slots
retain their current method owners; do not add an owner grant to make them
pass.

Keep nearby nominal-member consumers out of the new atom permission. Direct
and grouped typed-hash RHS forms for nominal class-variable `Assign` and
`OpAssign` (such as `@@cache = {} of K => V` and
`@@cache += ({} of K => V)`) remain refusals. An untyped Property initializer
such as `property cache = {} of K => V` also remains refused; only the typed
Property initializer listed above is a positive case. If atom dispatch makes
these forms reachable, `nominal_member_parser.cr` and
`property_member_parser.cr` are optional narrow parser-refusal locations, not
new owner or expression permissions.

Add refusal controls for grouped postfix `nil?` and `as?`, a Case subject
(including a Case expression assigned to a local), and a direct expression
statement in a When arm. Keep a WhenHeader condition as the separately
admitted consumer. `case_parser.cr`, or the minimal `parser.cr` continuation
guard if that is the actual route, is an optional narrow parser-refusal path;
do not widen Case consumers. Ordinary calls and returns with a direct authored
HashLiteral argument/value remain positive, so do not implement these denials
as a recursive descendant ban on containing nodes. Test those admitted edges
against the excluded postfix, Case, nominal class-variable assignment, and
untyped Property slots.

The atom belongs at the existing expression-atom seam; the source assignments
are witnesses, not an owner or spelling allowlist. Add no owner route. Test
the ordinary expression routes and owner-specific publication checks
separately. Preserve the existing same-line single-expression grouping route
for the new atom; it has no node-kind whitelist. The shared atom parser also
feeds precedence and prefix parsing; keep hash composition with receiver,
index, arithmetic, logical, and prefix forms outside this slice. Test a hash
on either side of binary operators, under prefixes, and in grouped operator
or receiver positions; every refused form must be
an ordinary typed, tree-free parse result, never a publication exception. If
an ordinary route reaches parsing but fails publication, record the exact
consumer gap and add only the narrow slot classification needed; do not widen
broad composition predicates to hide it.

HashLiteral is also excluded as a direct or grouped bracket-index value for
ordinary reads, safe reads, and index writes. Preserve `items[0]` as a positive
control. The narrow `IndexAccessParser.parse_after` guard in
`src/adamas_v2/frontend/index_access_parser.cr` rejects the parsed HashLiteral
before bracket closure or access publication. Do not turn this into a blanket
descendant ban on HashLiteral inside ordinary calls or returns.

## Files and schema boundary

Expected source paths are:

- `src/adamas_v2/frontend/lex_scan_candidate.cr` and
  `lex_scan_engine.cr` for the exact `{`, `}`, and `=>` tokens;
- new `src/adamas_v2/frontend/empty_typed_hash_parser.cr`, called from
  `expression_parser.cr` only at the existing atom seam;
- `syntax_node.cr`, new `empty_typed_hash_validator.cr`,
  `syntax_node_shape_validator.cr`, and `src/adamas_v2.cr` for the appended
  node kind, exact shape checks, and require;
- `syntax_node_callable_validator.cr`,
  `syntax_node_declaration_validator.cr`, and
  `case_when_ownership_validator.cr` for the parameter-default, Property, and
  WhenHeader consumer slots above, with a When-specific Case boundary;
- `nominal_member_parser.cr` and `property_member_parser.cr` only if a narrow
  parser refusal is needed to preserve the class-variable assignment and
  untyped Property boundaries, plus `case_parser.cr` or its minimal
  `parser.cr` continuation guard only if Case-subject atom reachability needs
  a typed refusal;
- `syntax_node_expression_validator.cr` only if ordinary expression
  classification requires a narrow HashLiteral case; keep
  `nominal_constant_value?` and `and_expression_operand?` unchanged;
- `index_access_parser.cr` for the narrow direct/grouped index-value refusal,
  preserving the ordinary index-read route;
- `tools/oracle/source_span_full_ast.cr`,
  `tools/candidate/source_span_candidate_wire.cr`,
  `tools/candidate/source_span_pin_normalizer.py`, and
  `tools/candidate/compare_parser_slice.py` for Pin fields, candidate wire,
  source validation, and explicit comparison dispatch;
- new `tools/candidate/empty_typed_hash_projection.py` for the bounded
  HashLiteral owner/selector plan, with only thin normalizer delegation;
- `tools/candidate/capture_source_span_fixture.py` for the exact root-kind
  allowlist addition;
- `tools/candidate/owner_static_method_gate.py` for the bounded focused
  `empty-hash` gate mode; and
- new `spec/frontend/empty_typed_hash_spec.cr`,
- new `spec/frontend/empty_typed_hash_shape_spec.cr`,
  `spec/native/empty_typed_hash_guard_spec.cr`, and source-bound fixtures.

The new source-span projection profile is
`empty-typed-hash-full-ast-v1`, selected with the required
`empty-typed-hash-v1` selector, Def schema `call-block-full-ast-v1`, and AST
schema `generic-types-v2`. Raw Pin captures keep their current exact five-key
envelope (`schema: 1`, `profile: "source-span"`). For comparison, derive a
separate copy that adds exactly `projection_profile:
"empty-typed-hash-full-ast-v1"` and `parent_raw_sha256`; require identical
source text/digest and complete Pin AST, and bind the copy to the raw-capture
hash. Portable captured `*_wire.json` copies support offline projector checks
without reading `.cache`; those guards are not Pin parity. Keep the immutable
captures named
`empty_typed_hash_snapshot_owner.json` and
`empty_typed_hash_inventory_owner.json`; write their comparison-only copies as
`empty_typed_hash_snapshot_owner_hash_projection.json` and
`empty_typed_hash_inventory_owner_hash_projection.json`. The fixture loader,
normalizer, comparator, and CLI must reject missing, unknown, or incompatible
profile/selector combinations.

Use exactly two selector tuples. The snapshot witness has only the base tuple
above. The retained inventory witness adds
`visibility-multiline-signature-v1`,
`method-ivar-generic-parameter-v1`, `union-type-v1`, and
`method-ivar-assignment-v1` to that base. This latter tuple is available only
under the new hash projection profile and only for the authenticated inventory
owner shape. It composes the measured capabilities without changing the
existing `visibility-multiline-signature-full-ast-v1` or any other legacy
profile. When the new hash profile/selector is absent, the old visibility
profile must still reject `method-ivar-assignment-v1` and preserve its exact
previous behavior. Never infer a selector from fixture contents.

The `NominalCapturedUnitInventoryCollector` fixture retains the existing
private class, private multiline initializer, all seven original parameters,
and their actual types/defaults. Its exact tuple includes the visibility,
method-IVar generic parameter, union, and method-IVar assignment selectors
listed above. They add no generic result, self-parameter, or body permission.
The `NominalIndexSnapshot.seal` fixture uses only the base tuple. Selector
presence is never proof of owner authority.

`compare_parser_slice.py` must accept the comparison-only profile through
`--source-span-projection-profile` and explicit
`--source-span-empty-typed-hash-schema`,
`--source-span-visibility-multiline-signature-schema`,
`--source-span-method-ivar-generic-parameter-schema`,
`--source-span-union-type-schema`, and
`--source-span-method-ivar-assignment-schema` options. Validate the entire
profile/selector tuple before constructing the projector and forward it
unchanged. Keep raw capture envelopes, old CLI defaults, and all historical
profile outputs unchanged.

## Sequence and falsifiers

1. **Freeze source and owner rows.** Bind both production file hashes and
   exact expression byte ranges. Build role-preserving fixtures under
   `spec/frontend/fixtures/parser_source_span_full_file/`. Each fixture keeps
   `module AdamasV2`; the snapshot row keeps `NominalIndexSnapshot` and
   `def self.seal`; the inventory row keeps the `private class` wrapper, full
   seven-parameter initializer header, and `@paths` assignment. Record the
   fixture-to-production byte mapping. The extracted fixture comparison is
   not full-file evidence.

   `capture_source_span_fixture.py` now accepts the bounded roots
   `Crystal::Expressions`, `Crystal::ClassDef`, `Crystal::ModuleDef`, and
   `Crystal::VisibilityModifier`, with exact output-root validation. The
   actual full files and role fixtures retaining their module use
   `Crystal::ModuleDef`; use `Crystal::VisibilityModifier` only when a
   captured fixture's real Pin root is that kind. Preserve the inventory's
   private wrapper; do not synthesize an enclosing class.

2. **Preserve Pin emission and capture lineage.** The current
   `tools/oracle/source_span_full_ast.cr` serializes HashLiteral's actual
   empty `entries`, absent `name`, and key/value `of` pair in Pin visitor
   order. The six-layout Pin-only capture is an independent syntax witness,
   not a candidate comparison. Do not infer AST fields or rewrite children.
   Capture each frozen owner
   fixture with the pinned executable and bounded supervisor. Bind the exact
   capture script, emitter, Pin source closure, compiler, manifests, fixture,
   and source bytes in each receipt. Use fresh labels at execution time:

   ```sh
   /opt/homebrew/Caskroom/miniconda/base/bin/python3.12 -I -B tools/candidate/capture_source_span_fixture.py \
     --label empty-typed-hash-owner-pin-YYYYMMDD-01 \
     --source spec/frontend/fixtures/parser_source_span_full_file/empty_typed_hash_snapshot_owner.cr \
     --fixture spec/frontend/fixtures/parser_source_span_full_file/empty_typed_hash_snapshot_owner.json \
     --root-kind Crystal::ModuleDef

   /opt/homebrew/Caskroom/miniconda/base/bin/python3.12 -I -B tools/candidate/capture_source_span_fixture.py \
     --label empty-typed-hash-owner-pin-YYYYMMDD-02 \
     --source spec/frontend/fixtures/parser_source_span_full_file/empty_typed_hash_inventory_owner.cr \
     --fixture spec/frontend/fixtures/parser_source_span_full_file/empty_typed_hash_inventory_owner.json \
     --root-kind Crystal::ModuleDef
   ```

3. **Preserve and extend behavioral controls.** The immutable historical
   pre-implementation RED used two specs and recorded 17 examples, 12
   intended failures, and 0 errors. The current exact focused roster is the
   two frontend specs plus `spec/native/empty_typed_hash_guard_spec.cr`.
   Preserve the intervening attempts as well: run02 failed compilation before
   examples because the shape spec used reserved keyword `macro` as a local;
   run03 reached 30 examples but raised three shape-validation errors in the
   typed parameter default, typed Property initializer, and WhenHeader cases.
   Run04 (30 examples; record SHA-256
   `f8f1ffff9e1b812c000bfa894ecd9af935f31681ddc6818c6bd63a4dd55bf5b9`) is
   historical. RED05 (31 examples, one expected `ArgumentError`, no failures
   or pending; record SHA-256
   `2653c9e14db65e77d3d0b37c7d194f520cd1bda51c945c4b836e3df69f436d69`)
   exposed direct/grouped HashLiteral index-value publication. Focused GREEN06
   at the top passes all 31 examples with 0 failures, errors, or pending
   (2,274 stable inputs), adding the narrow index refusal while preserving
   ordinary `items[0]`. This establishes focused behavior only; it does not
   replace fixture comparison or the remaining gates. The owner
   fixtures must fail for intended unsupported syntax, not setup or emitter
   errors. Add
   positive-and-refusal rows for standalone method-body expressions, plain
   same-line parenthesized expressions, normal
   call arguments, return values, control conditions, local/instance-variable
   assignment RHS, typed defaults, typed Property initialization, and
   WhenHeader conditions. Refuse direct and grouped HashLiteral RHS forms in
   nominal class-variable Assign/OpAssign and untyped Property initialization;
   also refuse grouped `nil?`/`as?` postfix use, Case subjects (including an
   assignment-wrapped Case subject), and direct When-arm expression
   statements. Retain ordinary direct call-argument and return-value positives
   so the excluded positions cannot be handled by a blanket descendant guard.
   Attack missing/swapped/extra children, wrong child kinds, foreign or
   widened spans, borrowed markers, malformed braces, omitted `of`/`=>`, and
   nonempty entries. Add renamed simple paths as positives. Require ordinary
   typed parse refusals with no tree for `{}`, tuple/named-tuple/macro/splat/
   composite-type forms and for hash on either side of binary operators,
   followed by receiver/index composition, or wrapped by prefix composition.
   Plain expression parentheses remain positive; grouping must not bypass the
   operator/receiver refusals. These negatives must not become publication exceptions. Keep
   nominal-constant hash initialization rejected. The native guard must return
   `UnsupportedSyntax` at the exact literal span with no scalar tree.

4. **Implement the bounded grammar and consumers.** Add the exact tokens,
   atom parser, appended node kind, source-shape validator, and narrow consumer
   dispatches for the standalone-body, ordinary-argument, return,
   control-condition, assignment, default, Property, and When slots listed in
   the SDD. Confirm parsing and publication independently for each slot. Keep
   parser refusals typed and tree-free. Preserve nominal-constant and broad
   composition restrictions; if a listed route cannot be admitted without a
   new owner or composition permission, stop and revise the SDD rather than
   granting that permission implicitly.

5. **Add candidate wire and projection support.** Extend the candidate wire
   and normalizer with exactly the two ordered `Path` children and
   source-authenticated markers. Validate revision identity, the actual owner
   slot, path shapes, and HashLiteral metadata absence. Keep old profiles and
   historical outputs unchanged.

6. **Compare complete role-fixture ASTs.** After the new CLI options exist,
   compare each saved fixture with the pinned Crystal binary through
   `compare_parser_slice.py`. Base command shape:

   ```sh
   /opt/homebrew/Caskroom/miniconda/base/bin/python3.12 -I -B tools/candidate/compare_parser_slice.py \
     --profile source-span \
     --source-span-projection-profile empty-typed-hash-full-ast-v1 \
     --fixture spec/frontend/fixtures/parser_source_span_full_file/empty_typed_hash_snapshot_owner_hash_projection.json \
     --candidate tools/candidate/source_span_candidate_wire.cr \
     --crystal .cache/oracle/crystal-73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/source/.build/crystal \
     --source-span-def-schema call-block-full-ast-v1 \
     --source-span-ast-schema generic-types-v2 \
     --source-span-empty-typed-hash-schema empty-typed-hash-v1
   ```

   Run once per fixture. The snapshot fixture uses only the base tuple. The
   inventory comparison uses the complete second tuple (all flags are
   required together for this retained owner):

   ```sh
   /opt/homebrew/Caskroom/miniconda/base/bin/python3.12 -I -B tools/candidate/compare_parser_slice.py \
     --profile source-span \
     --source-span-projection-profile empty-typed-hash-full-ast-v1 \
     --fixture spec/frontend/fixtures/parser_source_span_full_file/empty_typed_hash_inventory_owner_hash_projection.json \
     --candidate tools/candidate/source_span_candidate_wire.cr \
     --crystal .cache/oracle/crystal-73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/source/.build/crystal \
     --source-span-def-schema call-block-full-ast-v1 \
     --source-span-ast-schema generic-types-v2 \
     --source-span-empty-typed-hash-schema empty-typed-hash-v1 \
     --source-span-visibility-multiline-signature-schema visibility-multiline-signature-v1 \
     --source-span-method-ivar-generic-parameter-schema method-ivar-generic-parameter-v1 \
     --source-span-union-type-schema union-type-v1 \
     --source-span-method-ivar-assignment-schema method-ivar-assignment-v1
   ```

   Reject partial tuples, including omitting just one of the four inventory
   selectors. Do not add any of these flags to the snapshot command.

   The comparison-only profile and the exact selector tuple are authenticated
   independently: comparison must verify that the profile-only fixture copy
   retains the raw Pin source and complete AST, and that its recorded parent
   capture hash matches the immutable raw fixture. Do not rewrite the raw Pin
   fixture to enable the new tuple.
   Both comparisons include the complete enclosing fixture tree, not only the
   HashLiteral node.

7. **Run focused, public, and format gates.** The bounded `empty-hash` mode
   now selects exactly the three-spec roster above. Use its existing
   preflight/run protocol:

   ```sh
   /opt/homebrew/Caskroom/miniconda/base/bin/python3.12 -I -B tools/candidate/owner_static_method_gate.py \
     --mode empty-hash --preflight --label owner-static-empty-hash-YYYYMMDD-NN
   /opt/homebrew/Caskroom/miniconda/base/bin/python3.12 -I -B tools/candidate/owner_static_method_gate.py \
     --mode empty-hash --run --label owner-static-empty-hash-YYYYMMDD-NN
   /opt/homebrew/Caskroom/miniconda/base/bin/python3.12 -I -B tools/candidate/owner_static_method_gate.py \
     --mode full --preflight --label owner-static-full-YYYYMMDD-NN
   /opt/homebrew/Caskroom/miniconda/base/bin/python3.12 -I -B tools/candidate/owner_static_method_gate.py \
     --mode full --run --label owner-static-full-YYYYMMDD-NN
   ```

   The current full run is
   `.cache/oracle/verification/owner-static-method/test-gate/runs/owner-static-full-20261007-03/record.json`
   (SHA-256 `cd135c8c050c1cb6005290aa742864fddc8f0a1e0c24594c63443d55b1205942`).
   It selected 68 public specs, ran 1,131 examples with 0 failures, errors,
   or pending, and exited 0 in 60.988947 seconds; no timeout or output cap was
   reached. HEAD was `2d6e1467a3caf9534472c0f36da9d02e9fa2fb3f`, with 2,276
   stable inputs and snapshot
   `d2650f336a8762186500f6ef4f79e559aaaa205d983df8f091d310ebc2ee58eb`.
   Stdout SHA-256 was
   `a85e121b89cd83267d808507a70128d9d014e8982c1a4262092d59558719bc11`;
   stderr was the known 184-byte tool warning (SHA-256
   `7b0ef3189fcd86dcdd4fc70b3b9e8ef2a1c7117a541c53b17a3ad47d260d2743`).

   The full mode uses its dynamic public-spec roster. For formatting, run the
   same gate in `format` mode with an explicit `--path` for every changed
   production/spec/emitter `.cr` file. Reconcile the exact arguments against
   `git diff --name-only -- '*.cr'`; omit raw `.cr` fixture bytes. Format06
   passed on 24 paths, with 2,277 stable inputs; its record is
   `.cache/oracle/verification/owner-static-method/test-gate/runs/owner-static-format-20261007-06/record.json`
   (SHA-256 `773a153eaf7badce41994ad97791875676626c3960a497184b1c52b12915cd68`).
   Record the actual roster and binding counts, not a forecast.

8. **Measure current whole-file status, then compare only Complete rows.**
   After the parser/spec inputs are frozen, use the existing fixed35 candidate
   status runner with the fresh visibility corpus. It includes the 30 minimal
   rows and five unchanged whole-source controls, including
   `nominal_snapshot.cr` and `nominal_inventory.cr`; the two rows remain bound
   to their exact source bytes and current parser/tool inputs.

   ```sh
   /opt/homebrew/Caskroom/miniconda/base/bin/python3.12 -I -B \
     .cache/oracle/verification/visibility-multiline-signature/candidate-baseline-preparation/prepare_candidate_status_baseline.py \
     --prepare --label candidate-status-YYYYMMDD-05 \
     --corpus .cache/oracle/verification/visibility-multiline-signature/preparation/runs/visibility-multiline-signature-preflight-YYYYMMDD-05/corpus.json
   /opt/homebrew/Caskroom/miniconda/base/bin/python3.12 -I -B \
     .cache/oracle/verification/visibility-multiline-signature/candidate-baseline-preparation/prepare_candidate_status_baseline.py \
     --run --label candidate-status-YYYYMMDD-05
   ```

   This existing fixed35 invocation covers both files with the other bounded
   rows; it uses a 120-second child limit and 1 MiB raw-output cap. This status
   run is not AST parity. Preserve tree-free `Unsupported` results honestly.
   This completed pre-index-guard run is historical:
   `.cache/oracle/verification/visibility-multiline-signature/candidate-baseline-preparation/runs/candidate-status-20261007-05/terminal.json`
   (SHA-256 `de129bbed666e105162a94cb189e166b9948961dfb835efbbcdd4a275d6f1362`;
   preflight SHA-256
   `b53ae50fa89b1e16deb6a8f7a47e6e9b5438941eca5671707a0f990fa9fe47c3`).
   It bound 113 inputs and all 35 captured source rows without drift and
   returned `PASS_STATUS_ONLY`: 28 `Complete`, 7 `Unsupported`. All five
   whole-production rows are tree-free `Unsupported`, so none was eligible
   for a Pin capture or whole-file AST comparison. In particular,
   `nominal_snapshot.cr` reports `UnsupportedSyntax` at `[1507,1508)`, and
   `nominal_inventory.cr` at `[3798,11450)`. Stdout was 17,885 bytes (SHA-256
   `168dcc7fc78ffd9c33456554bdc99039291a380c04ae54e51dc461806e21883c`);
   stderr was empty. These historical statuses do not establish current
   whole-file parsing or parity.

   The fresh post-guard status-only run is
   `.cache/oracle/verification/visibility-multiline-signature/candidate-baseline-preparation/runs/candidate-status-20261007-06/terminal.json`
   (SHA-256 `93f99b3615a78633592997293633e426f9feb7db428051a8120017351941dc5c`).
   It bound 113 inputs and all 35 source rows unchanged at HEAD `2d6e146`; its
   single bounded child exited 0 in 3.809679 seconds. The result is
   `PASS_STATUS_ONLY`: 28 `Complete`, 7 `Unsupported`, and 0 `Rejected`. All
   five whole-production rows remain tree-free `Unsupported`:
   `src/adamas_v2/semantic/nominal_snapshot.cr` `[1507,1508)`,
   `src/adamas_v2/semantic/nominal_inventory.cr` `[3798,11450)`,
   `src/adamas_v2/native/nominal_static_method_index.cr` `[3243,3244)`,
   `src/adamas_v2/native/scalar_emission_plan.cr` `[1164,1165)`, and
   `src/adamas_v2/semantic/project_nominal_snapshot.cr` `[2164,2165)`. Stdout is 17,885 bytes with SHA-256
   `168dcc7fc78ffd9c33456554bdc99039291a380c04ae54e51dc461806e21883c`;
   stderr is empty. This closes the current status measurement only. It
   produces no ASTs and makes no whole-file Pin parity claim.
   Only for a row observed as `Complete`, capture that unchanged file with
   `tools/candidate/capture_source_span_fixture.py` and root
   `Crystal::ModuleDef`, then compare its entire AST with the explicit tuple.
   Do not Pin-capture an Unsupported row or add a root-Require selector: these
   files have no leading top-level `require` route.

## DoD, rollback, and claim decay

The bounded slice DoD is met: both complete owner-fixture Pin comparisons,
positive and fail-closed parser/publication controls for each admitted slot,
exact native refusal, focused and dynamic public gates, and format validation
of the changed Crystal paths are bound to the reviewed source state. The
separate whole-file goal requires each unchanged production file to be
`Complete` and exactly equal to its whole Pin AST; the current status run shows
that broader goal remains open.

If a negative composition publishes or crashes, stop before broadening any
consumer whitelist. Preserve the failing bytes, typed diagnostic, and source
hash, then repair the narrow parser/validator seam or revise this proposal.
Rollback only the new hash tokens, atom parser, node/validator, selector,
focused tests, and this plan/SDD. Do not revert concurrent visibility work,
source fixtures outside this slice, or historical evidence.

Every comparison decays when its source, parser, fixtures, Pin version,
emitter, candidate wire, normalizer, comparator, or selected schema changes.
Refresh the affected bounded capture and comparison before reusing the claim.
Even a passing slice does not establish general hash syntax, type checking,
runtime behavior, bootstrap, or whole-compiler compatibility.
