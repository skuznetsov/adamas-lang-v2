# Empty typed-array implementation plan

**Status: VERIFIED within the bounded syntax, owner/consumer profiles, selected
complete-tree comparisons, preservation, and recorded gates.** The slice
admits only `[] of T` with a simple relative one-segment Path in the measured
method-body and typed-Property contexts. It does not implement array
allocation, element typing, runtime semantics, whole-production parity, full
Crystal compatibility, or bootstrap; the full Crystal 1.21.1 and
`S0 → S1 → S2 → S3` objective remains active, with no S1 receipt.

Focused06 passed 59 examples (record SHA-256
`7c2fcd50a1589659038f655263d4a257774d956fe578e4744fff3ab9a825d5bc`); public
full04 passed 1,155 examples across 71 specs (record
`1e5b8c00180ca2ed3e5439834c3461759f560ec7a23c3106ed27dce16556b1c8`); and
format07 checked 24 compiled paths (record
`8fe430f673feb54cc60fd32e08571665d4fb0803048d837b2dc0b6b5b8a96cf5`). All
three bound the recorded HEAD `908e79c643e779eb7bc6764ad004f842fa6a0fca`.

The integrated offline record `array-integrated-offline-20261007-01`
(SHA-256 `f920f55c43a32973c0896cea6ca6d4c15690294b509c45ac0623c74b9c16549e`)
binds 55 inputs and records successful Array full-AST, Hash preservation,
Array plan/adversary, and neutral-geometry checks. Complete-tree comparisons
matched minimal (7 Pin nodes / 14 candidate refs), inventory (70 / 64), and
consumer (61 / 102), totaling 138 nodes, 180 refs, and 11 ArrayLiteral nodes.
The three candidate-wire records are capture lineage only and explicitly make
no AST-parity claim. The checker output SHA-256 is
`9861ca46c21ae2fae1e811edb18fb1387bd8fdd25f26237e6444d7d79e7f6f0e`.

Status10 is a separate status-only check: 28 Complete / 6 Unsupported / 1
Rejected across 35 rows, 115 stable bindings. All five production rows are
tree-free. `src/adamas_v2/semantic/nominal_inventory.cr` is Rejected at
`is_a?` `[4121,4126)`, line 133 (source SHA-256
`cdca5eb4dda43f28dc710cdd30958bfe7a22c1e2e904f0348a4a16e22fd6b498`). The
other rows are `semantic/nominal_snapshot.cr` `[1507,1508)`,
`native/nominal_static_method_index.cr` `[3243,3244)`,
`native/scalar_emission_plan.cr` `[1164,1165)`, and
`semantic/project_nominal_snapshot.cr` `[2164,2165)`, all Unsupported and
without trees. The historical 66-node `semantic/nominal_index.cr` result is
from a separate source state and is not one of these rows. This slice advances
the inventory barrier; it does not predict the next grammar work or establish
whole-file parity.

Historical RED04, diagnostic attempt05, and earlier capture/emitter failures
remain historical; they are not current failures. When a bound source,
validator, projection helper, fixture, toolchain, or profile changes, refresh
the affected gate rather than treating an older receipt as current.

## Scope and ownership

Add the smallest new path through the existing source parser:

- `lex_scan_candidate.cr` and `lex_scan_engine.cr`: append a private
  `EmptyTypedArray` scan decision and admit only the measured `[] of T`
  token corridor. Preserve existing token enum values and behavior under
  `IndexRead` and `EmptyTypedHash`.
- `parse_session.cr`: add a bounded atom preflight analogous to the Hash
  preflight only if the leading `[` would otherwise stop before the dedicated
  decision can run. It must select the new decision for the exact empty-array
  prefix, not for general bracket expressions.
- New `empty_typed_array_parser.cr`: consume the adjacent brackets, `of`, and
  one simple relative type path using `PathParser`; leave postfix parsing to
  the existing `IndexRead` route. Wire it from `expression_parser.cr` and
  `src/adamas_v2.cr` without changing the Hash parser.
- `syntax_node.cr`, new `empty_typed_array_validator.cr`,
  `syntax_node_shape_validator.cr`, and `src/adamas_v2.cr`: append
  `SyntaxNodeKind::ArrayLiteral` and validate exact source spans, revision,
  token boundaries, metadata absence, and the sole `Path` child.
- `tools/oracle/source_span_full_ast.cr`: the additive `ArrayLiteral` adapter
  emits actual `elements.size`, optional `name`, optional `of`, and ordered
  `name`, `elements[i]`, and `of` edges. It also serializes initialized and
  uninitialized `TypeDeclaration` nodes with truthful `has_value` and the
  existing ordered optional `value` edge, while retaining the `doc.nil?`
  refusal. Current emitter SHA-256 is
  `6b4f1bf12b4e3f105c331ac00961ff167548f5baa0d9ba5853c3ed18694fb92f`.
  Captures 19–24 re-established the prior consumer, Hash, owner, and shape
  trees; captures 25–26 measure the simple-Path Property and seven consumer
  slots. Capture 17's `Crystal::Case` failure remains an emitter limitation,
  not a syntax result. This Pin serialization coverage does not add candidate
  `TypeDeclaration` projection, `WhenHeader` support, generic-type permission,
  or profile authority. The explicit Array projection route now matches the
  complete minimal, inventory, and consumer trees under their explicit
  profiles (7/14, 70/64, and 61/102 Pin-node/reference pairs). The integrated
  offline record indexes these comparisons; capture records remain
  serialization lineage. Preserve every prior profile and default output.
  Designated identifiers are `empty-typed-array-full-ast-v1` and
  `empty-typed-array-v1`.
- Add `spec/frontend/empty_typed_array_spec.cr`,
  `spec/frontend/empty_typed_array_shape_spec.cr`, and
  `spec/native/empty_typed_array_guard_spec.cr`. Add only source-bound
  fixtures needed for Pin AST capture and targeted ownership controls.
- Extend the existing `owner_static_method_gate.py` with one narrow
  `empty-array` focused mode for the three Array specs plus
  `nominal_if_assignment_spec.cr` and `case_when_spec.cr`. The latter two
  preserve the ordinary-control and Case-owner boundaries around the new
  explicit-else route. Reuse its current bounded
  process, private environment, input-binding, and no-clobber machinery; do
  not create another generic runner.

Do not change `nominal_inventory.cr`, Hash parser behavior, Hash selector
permissions, or Hash output. The approved inventory-only extraction of
selector-neutral owner geometry may be shared by the new Array inventory plan;
it must not widen the Hash snapshot route or create a Hash-profile proxy.
Unrelated parser owners and runtime/type-checking behavior remain unchanged.

## Consumer inventory

Capture 26 measured Pin acceptance and complete AST representation for Array
expressions in ordinary call arguments, returns, `if`/`unless` conditions,
typed parameter defaults, local assignments, and single-expression grouping.
Capture 25 measures initialized/uninitialized Property declarations with a
simple `Array` Path annotation. Capture 26 preserves ordinary `values[0]`
index-read structure. These do not establish candidate parsing/publication or
inherited Hash permission. `WhenHeader` remains unmeasured and guard-only;
generic Property annotations and generic Array types remain outside the
measured slice. Keep direct Array values in ordinary calls and returns
distinct from any refusal rule that scans all descendants.

The production initializer assignments remain the role witness; the exact
70-node inventory tree compares with all three arrays and its existing Hash
subtree. The 61-node consumer tree compares across a local assignment, typed
parameter default, ordinary call argument, return, grouped atom, and `if` /
`unless` conditions, while preserving `values[0]`. The 15-node Property tree
measures only the simple-Path typed form. `WhenHeader` remains unmeasured and
guard-only; do not add it as a positive based on Hash behavior.

Keep neighboring boundaries explicit: reject direct and grouped array RHSs
for nominal class-variable `Assign`/`OpAssign`, untyped Property initializers,
direct or assignment-wrapped Case subjects, and direct When-arm expressions.
Also reject unmeasured grouped postfix `nil?`/`as?` and receiver, index,
binary, prefix, or call-block compositions. A `WhenHeader` positive must not
admit Case subjects or arm statements through a shared predicate. These are
slot-specific controls, not a blanket descendant ban on calls, returns, or
control trees. Do not widen nominal-constant, owner, or composition
whitelists. At the IndexRead publication boundary, preserve the existing
tree-free refusal for direct and single-expression-grouped Hash index values,
and add matching direct/grouped ArrayLiteral index-value refusals. Keep this
check local to the immediate index value and grouping chain so ordinary Call
arguments and Return values are not rejected by a descendant scan.

## Compatibility expansion: explicit block `unless ... else`

Capture 26 is Pin evidence for an Array in an explicit-else nominal block
`Unless`; it does not by itself grant candidate control grammar. The
pre-fix RED04 separated ordinary block `unless ... else`, Array block
`unless` without `else`, Array block `if ... else`, Array block
`unless ... else`, and native lowering. The subsequent focused run06 passed
all 59 examples, including those controls; the dynamic full run04 passed
1,155 examples across 71 specs. The RED04 record SHA-256 is
`0c1e1c61c5dfb176b283ac26b596155acd6aaec8157566c0163af43ede3bc093`, focused
run06 is `7c2fcd50a1589659038f655263d4a257774d956fe578e4744fff3ab9a825d5bc`,
and full run04 is
`1e5b8c00180ca2ed3e5439834c3461759f560ec7a23c3106ed27dce16556b1c8`. Saved
controls also cover an empty
then branch anchored at `else`, nested LF/CRLF controls, semicolon separators,
unsupported `elsif`, empty else, assignment conditions, function owners, and
Case placement. The Array shape spec retains valid-clone, foreign-reference
and revision, arity/kind, metadata, widened/truncated-span, and
comment/string/macro-origin adversaries.

The smallest parser transition is explicit block `Unless` with nonempty
`else`, in the already admitted nominal method-body statement slot. Preserve
no-else and postfix `Unless`, ordinary `If`, existing Case topology, source
ownership of condition/then/else/end, LF/CRLF/semicolon layout behavior, and
the native typed `UnsupportedSyntax` result. Do not admit `elsif`, empty
else, assignment conditions, function/top-level owners, or new Case shapes.
The parser/publication change and its three full-tree comparisons are complete
within the measured routes. Focused06/full04 and format07 are the current
compiled gates; status10 remains status-only and shows all five production
rows tree-free. The integrated offline receipt records exact Array comparison,
Hash preservation, owner-plan adversaries, and neutral-geometry checks. Capture
records are not parity receipts. Refresh the affected checks whenever their
bound source, fixture, toolchain, or profile changes.

Capture 26's full 61-node tree contains both the measured `If` and this
`Unless`, plus ordinary `values[0]`. The complete tree is compared under a **distinct third consumer profile**,
`empty-typed-array-consumer-full-ast-v1`; it does not widen either existing
Array profile. Its exact tuple is:

- `empty_typed_array_schema=empty-typed-array-v1`
- `def_field_schema=call-block-full-ast-v1`
- `ast_field_schema=generic-types-v2`
- `index_read_schema=index-read-v1`
- `nominal_if_else_schema=nominal-if-else-v1`
- `nominal_unless_else_schema=nominal-unless-else-v1`
- `profile=empty-typed-array-consumer-full-ast-v1`

All other selectors must be absent. Authenticate the exact ModuleDef root and
the measured method-body consumer edges for `Arg.default_value`,
`Call.args[0]`, `Return.exp`, `Assign.value`, `Expressions.expressions[0]`,
`If.cond`, and `Unless.cond`. Source, root, child identity, and ordered spans
remain required; the tuple or a context string is not owner authority. Compare
the entire 61-node Pin AST, including the ordinary index-read Call and all
seven Array occurrences. Keep this profile separate from the two existing
Array profiles, whose tuples and behavior remain unchanged.

## Verification record and refresh

The gates and exact-tree comparison result are recorded at the top of this
plan. The source-status result remains separate and status-only; it reports the
first current production barrier at `nominal_inventory.cr` `is_a?`
`[4121,4126)`, and no full production AST was produced. The historical exact
66-node `semantic/nominal_index.cr` fixture result is not evidence about that
file's current status or the five status rows.

The three files under
`spec/frontend/fixtures/parser_source_span_full_file/` ending in
`_array_projection.json` are portable derived inputs whose parent raw Pin
fixtures remain immutable. The corresponding `_wire.json` files and
`full-ast/runs/` records preserve candidate serialization lineage only; each
capture record declares no AST-parity claim. The full-tree equality signal
comes from `tools/candidate/check_empty_typed_array_full_ast.py`, as recorded
in the integrated offline receipt, together with the exact raw Pin fixtures.

The status runner is cache-local: its captured corpus, preflight, source
closure, and recorded input bindings are required. The example command is not
a clean-checkout reproduction command. To repeat a status observation, use the
existing fixed-35 runner with a fresh label and freshly authenticated preflight;
do not reuse status10's consumed label. The four offline checks recorded in
the receipt are:

```sh
python3.12 -I -B tools/candidate/check_empty_typed_array_full_ast.py
python3.12 -I -B tools/candidate/check_empty_typed_hash_full_ast.py
python3.12 -I -B tools/candidate/check_empty_typed_array_projection_plans.py
python3.12 -I -B tools/candidate/check_empty_typed_literal_owner_geometry.py
```

A source, lexer/parser/validator, projection helper, fixture, Pin toolchain,
profile, or checker change decays the evidence that binds it. Refresh the
affected focused/full/format/status gate and complete-tree comparison before
reusing the corresponding claim. A successful fixture comparison does not
establish whole-production parity; runtime and bootstrap remain open.

## Main risk and rollback

The main risk is confusing leading `[] of T` with the established index-read
bracket path or admitting only a scan prefix that still fails at publication.
The cheapest discriminator is the paired test `items[0]` versus `[] of Item`,
followed by the real full-file status receipt. The strongest adversary is a
source-authentic tree whose ArrayLiteral or `of` Path borrows a same-spelling
substring from a comment/string or ends before an identifier suffix.

Rollback only the array-specific token decision, parser, node, validator,
projection selector, fixtures, and focused mode/tests. Preserve the concurrent
Hash implementation and historical records. Source, parser, scanner, Pin,
emitter, normalizer, or fixture byte changes decay the corresponding status
or AST-parity evidence and require the affected bounded gate to be refreshed.
