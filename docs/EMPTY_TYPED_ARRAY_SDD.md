# Empty typed-array expression slice

**Status: VERIFIED within the bounded syntax, owner/consumer profiles, selected
whole-AST projection, preservation, and recorded gates.** The admitted form is
`[] of T` for a simple relative one-segment type Path, in the measured
method-body and typed-Property scopes. The consumer profile additionally
covers seven measured expression slots and ordinary index-read preservation.
This does not establish array allocation, element typing, runtime semantics,
whole-production parity, full Crystal compatibility, or bootstrap; the full
Crystal 1.21.1 / `S0 → S1 → S2 → S3` objective remains active and no S1 receipt
exists.

The focused gate `owner-static-empty-array-20261007-06` passed 59 examples;
the dynamic public gate `owner-static-full-20261007-04` passed 1,155 examples
across 71 specs; format gate `owner-static-format-20261007-07` checked 24
compiled paths. Their record hashes are `7c2fcd50a1589659038f655263d4a257774d956fe578e4744fff3ab9a825d5bc`,
`1e5b8c00180ca2ed3e5439834c3461759f560ec7a23c3106ed27dce16556b1c8`, and
`8fe430f673feb54cc60fd32e08571665d4fb0803048d837b2dc0b6b5b8a96cf5`,
respectively. The integrated offline receipt
`array-integrated-offline-20261007-01` binds 55 inputs and records four
successful Python checks: exact Array full-AST comparisons, Hash preservation,
Array owner-plan adversaries, and neutral owner-geometry checks. Its record
SHA-256 is `f920f55c43a32973c0896cea6ca6d4c15690294b509c45ac0623c74b9c16549e`.
The offline output threshold was post-hoc; it was not a streaming cap.

The three `full-ast` run records are candidate-wire capture receipts only
(`ast_parity_claim=none; candidate serialization only`). They are lineage for
the portable fixtures, not parity evidence. Exact equality of the complete
Pin trees was separately checked by the integrated offline Array checker and
independently repeated by root: minimal 7 Pin nodes / 14 candidate refs,
inventory 70 / 64, and consumer 61 / 102. Together these trees contain 138
Pin nodes, 180 candidate refs, and 11 ArrayLiteral nodes. The offline receipt's
captured checker output SHA-256 is
`9861ca46c21ae2fae1e811edb18fb1387bd8fdd25f26237e6444d7d79e7f6f0e`.

Fresh status-only run10 reports 28 `Complete`, 6 `Unsupported`, and 1
`Rejected` across 35 rows (115 stable bindings). None of its five whole
production rows has a tree:

- `src/adamas_v2/semantic/nominal_snapshot.cr`: `Unsupported`, `[1507,1508)`.
- `src/adamas_v2/native/nominal_static_method_index.cr`: `Unsupported`, `[3243,3244)`.
- `src/adamas_v2/native/scalar_emission_plan.cr`: `Unsupported`, `[1164,1165)`.
- `src/adamas_v2/semantic/project_nominal_snapshot.cr`: `Unsupported`, `[2164,2165)`.
- `src/adamas_v2/semantic/nominal_inventory.cr`: `Rejected`, `UnexpectedToken` on `is_a?`, `[4121,4126)`, line 133. The current source SHA-256 is `cdca5eb4dda43f28dc710cdd30958bfe7a22c1e2e904f0348a4a16e22fd6b498`.

This is status evidence only. The historical 66-node match for
`src/adamas_v2/semantic/nominal_index.cr` belongs to its own source state and
is not a row in this five-file status result. The Array syntax slice advances
the inventory barrier but does not make the production file complete.

## Current frontier and queued array witness

The measured scope includes the direct minimal owner, the role-preserving
inventory owner with its existing Hash subtree, and the seven-slot consumer
root. The latter covers `Arg.default_value`, `Call.args[0]`, `Return.exp`,
`Assign.value`, `Expressions.expressions[0]`, `If.cond`, and `Unless.cond`,
while preserving ordinary `values[0]`. A simple-Path `Array` annotation on a
typed Property is measured and admitted. `WhenHeader`, generic Property
annotations, generic Array types, and nonempty/named ArrayLiteral projection
remain outside the scope; bare `[]` is rejected by pinned Crystal 1.21.1.

The explicit block `unless ... else` route is source-authenticated under the
separate `nominal-unless-else-v1` selector. Its consumer tree matched the full
61-node Pin AST under the distinct
`empty-typed-array-consumer-full-ast-v1` profile. The minimal and inventory
profiles retain their original tuples. Candidate Array owner plans are bound
to the actual profile, source, root, identity, ordered edges, and references;
geometry facts alone do not grant projection authority. Offline adversaries
rejected the previously found duck-typed-plan bypass. The scoped verdict is
ROBUST within these measured profiles and syntax boundaries.

The next source frontier remains the observed `is_a?` rejection in
`src/adamas_v2/semantic/nominal_inventory.cr`; the status receipt does not
predict what will follow if that grammar is added. No source-status row is
Complete with full-AST parity merely because its fixture analogue matches.

## Accepted design boundary

Add one syntax atom for the empty typed form `[] of T`, where `T` is a simple
relative, single-segment constant path accepted by the existing `PathParser`.
The candidate should initially admit only a same-line form with horizontal
space/tab trivia, with adjacent brackets `[]`, zero or more horizontal bytes
between `]` and `of`, and a required horizontal separator between `of` and
the type path. Pin-only captures confirm `[] of Item`, `[ ] of Item`,
`[]\tof\tItem`, `[]of Item`, and `[]  of  Item`; the candidate still requires
adjacent brackets. No multiline or comment layout is admitted. Do not infer
those forms from a lexer helper or from the Hash layout witness. The initial
path subset is deliberately narrower than Crystal's `parse_bare_proc_type`.

Use a dedicated `EmptyTypedArray` scan decision and a small
`EmptyTypedArrayParser` at the existing expression-atom entry. Keep
`IndexRead` for postfix indexing and leave `EmptyTypedHash` unchanged. The
array parser should consume only an adjacent `[]`, the `of` keyword with a
required token boundary before the type path, and one simple relative path.
No owner-name, source-file, or variable-name allowlist is permitted. Parsing
the atom must not grant new owner or composition permissions: publication
continues through existing expression and method-owner validators.

Append a `SyntaxNodeKind::ArrayLiteral`, preserving all existing enum values.
The candidate node has exactly one ordered child, the element-type `Path`,
and no payload or declaration/call metadata. Its span starts at `[` and ends
at the type path. A dedicated validator must check the exact `[]`, `of`,
horizontal-only corridors, type path token boundary, relative single-segment
shape, revision identity, and complete child/span ownership. It must fail
closed if the brackets or marker bytes are borrowed from a comment, string,
macro, or unrelated source region. A generic `Path` substring match alone is
not enough to prove the whole type identifier boundary.

The Pin comparison projection serializes the actual `ArrayLiteral` fields:
`elements.size`, optional `name`, and optional `of`, plus ordered child edges
for `name`, each `elements[i]`, and `of` when present. It does not hardcode the
empty form. Pin captures 08–14 below measured these fields, accepted layouts,
and the minimal owner route; capture 09 confirms the prior 58-node inventory
Hash AST is unchanged. Capture 15 measured the role-preserving inventory
fixture under the earlier emitter; capture 23 now recaptures that fixture with
the corrected emitter, all three arrays, and its existing Hash subtree.
The capture records preserve upstream AST serialization and are not themselves
candidate-parity receipts. The integrated offline checker separately compared
all three complete enclosing trees and every node/location. The candidate
admits only the measured empty typed form; upstream-accepted nonempty and
named arrays remain candidate-scope refusals, and bare `[]` is a separate
upstream-rejection control. Existing Hash fixtures and selector defaults
retain their prior output.

Capture 16 exposed an adjacent serializer prerequisite. At that capture's
emitter revision, the pinned
`Crystal::TypeDeclaration` in
`source/src/compiler/crystal/syntax/ast.cr:2170-2181` has `doc`, `var`,
`declared_type`, and optional `value`; `accept_children` visits `var`,
`declared_type`, then `value` when present. That emitter revision rejected a
non-nil `value` and hardcoded `has_value: false`, although its child emitter
already preserved the optional `value` edge. The narrow serializer correction
keeps the `doc.nil?` refusal, emits `has_value` from
`!node.value.nil?`, and retains the existing ordered optional value edge.
Fresh captures 19–24 now cover initialized and uninitialized declarations
and preserve the previously measured Hash and Array trees. This is
serializer-only coverage: it does not add candidate `TypeDeclaration`
projection or generic-type permission. The current emitter SHA-256 is
`6b4f1bf12b4e3f105c331ac00961ff167548f5baa0d9ba5853c3ed18694fb92f`.

The source-bound Pin `record.json` files for the earlier measurements are under
`.cache/oracle/verification/multiline-call/source-span-full-file-pin/runs/`,
with labels `source-span-full-file-pin-20261007-08` through `-18` and the
earlier emitter SHA-256
`2d8964debfcfa155f5baf2716bad27b1ad8aacdab488adb02bd8fb248abed00e`.
Captures 19–26 use the corrected emitter SHA above; their 20 before/after
inputs were stable. Record 08
(`117e91e2a00e55dc5aa516f64e130c395cd28ff753f2bd5bc68e3a5843e92214`) contains
empty, nonempty, and named AST controls (12 nodes); 10
(`89df3efcff2c51ad715ecad9ecfceb080facad8a68cade10be739866ea3c578a`) accepts
`[ ] of Item`; 11
(`f0749aadb6b421d6f18a22aa7f5741758036bb8732ab402ee59051e964b6eb9a`) accepts
`[]\tof\tItem`; and 12 accepts `[]of Item` and `[]  of  Item` in its separator
layout source. Record 12 SHA-256 is
`6257441326552da7b0ad37e8075dc7d9ab9f2fb2224a5a797a9d662c938abce1`. Record
09 (`7344890634dc799c7534fb8964625419a128a7019d9f0cfff47680d5d43b819f`)
preserves the existing complete 58-node inventory Hash AST. Record 13
(`8bbec58922b34fd7faec054dcd7a67c14998bf3c8658e01177735e0f0c3a5216`) records
bare `[]` as an upstream `Crystal::SyntaxException` at
`parse_empty_array_literal` (no fixture was produced). The wrapper marks its
failure streams incomplete; the raw streams were separately authenticated,
so that wrapper flag is not evidence of stream completeness. Record 14
(`874da1a3d9fded8f70589b45caf9d7f91abf74b04b64503adf7ce7b0534f8b8b`) captures
the 82-byte source
`spec/frontend/fixtures/parser_source_span_full_file/empty_typed_array_minimal_owner.cr`
(SHA-256 `1956fcd2d30f1853c8bc97469f7e661ffb5097d8a0925b4c100c3b1f19a739cd`)
as a seven-node Pin tree. Its measured route is `ModuleDef` → direct
`ClassDef` → direct public, receiver-free, zero-parameter `Def` → standalone
`ArrayLiteral` body. It contains no assignment, wrapper, or Hash. Names
identify this witness only and are not an allowlist. Its raw AST fixture is the
adjacent `empty_typed_array_minimal_owner.json`. These records establish Pin
serialization and acceptance only, not candidate parsing, projection, or
compatibility.

Record 15 (`7bf03efa6824c87bfa561b08bc7565667d5a8f4251280268acfb11e5f32020f1`)
captured
`spec/frontend/fixtures/parser_source_span_full_file/empty_typed_array_inventory_owner.cr`
as 70 Pin nodes, including the three original ArrayLiteral types and the
retained Hash subtree. Its fixture source SHA-256 is
`4f69d679e3120e7aa66d20c6f3832a367b4267cc1b597cd909cae446807deb4f`; the
source-to-fixture byte-map SHA-256 is
`7c409149f08df5e3892bbc91e770bbaea6d76a6a104a73d376679d04ea57ea42`. Record
16 (`0d345ce45a8a82dca086b8740f80efb19043bf16e28372936154801dc3c91fea`) used
the historical 651-byte `empty_typed_array_consumer_slots.cr` source (SHA-256
`f6face440500caa05668f765a354e5de678ac80527d331678ff7be553d8dc7e9`) and
failed closed with exit 1, no stdout, and an emitter exception at the
value-bearing `TypeDeclaration`. Its inputs were stable. This result does not
say that Pin rejected the source: no AST was serialized. The live fixture path
was later rewritten for capture 17; the original 651-byte source is preserved
at `spec/frontend/fixtures/parser_source_span_full_file/empty_typed_array_consumer_slots_capture16_property_case.cr`
(SHA-256 `f6face440500caa05668f765a354e5de678ac80527d331678ff7be553d8dc7e9`)
and must not be identified with the later live bytes. Captures 19–24 later
closed this TypeDeclaration serializer gap and re-established the affected
ASTs under the corrected emitter; both historical records remain unchanged.

Capture 17 (`11b0fcb6e5308c33fed454b0dd48ec236a66f96cbc8b91c561a2a94565e66912`)
used a later 653-byte source revision (SHA-256
`3c773a024625a04f9db588023c02005691e81ac2e14ba5a74964b3213a8a77ba`) and
failed closed before producing an AST because that emitter revision did not
serialize `Crystal::Case`. Its raw stderr was 1306 bytes (SHA-256
`de3b0fd6180a0f74ae7befd941322b6de9afdc564261c7d257e1730932a426cc`); stdout
was empty and inputs were stable. This is an emitter-coverage limitation, not
evidence that Pin rejects the source form.

Capture 18 (`44fe7c36e4a6141c7c5acb3aed92cc528117c41b448ba28bc88a42bb98fb6d14`)
produced a complete 75-node Pin AST from
`spec/frontend/fixtures/parser_source_span_full_file/empty_typed_array_consumer_slots_supported.cr`
(779 bytes, SHA-256
`163025915d646ba8d2e5eca48de379bc465dadeec1eb2738ff4e5d96330d69b5`). It
measured seven accepted Pin consumer slots: typed parameter default, ordinary
call argument, return, local assignment, single-expression grouping, `if`
condition, and `unless` condition. The same AST preserves ordinary `values[0]`
as a `Crystal::Call` named `[]` with a receiver and bracket args. Its stdout
was 26731 bytes (SHA-256
`0becae7eed6e05a73b4b3743dbf8688b8df4e74b54142bfcc95985edd769d1ba`), stderr
was the known 184-byte linker warning, and inputs were stable. This is Pin
syntax/AST evidence only; it does not establish candidate parsing,
publication, projection, or compatibility.

Captures 19–24 used the corrected emitter and preserved the five preceding
ASTs 20–24 exactly: the 75-node consumer AST, 58-node Hash AST, 7-node minimal
owner, 70-node inventory owner, and 12-node shape AST. The final owner raw
fixtures are
`spec/frontend/fixtures/parser_source_span_full_file/empty_typed_array_minimal_owner_type_declarations.json`
(record 22, 7 nodes; record SHA-256
`18bad5287e28a7229a81dbf4a1363ca7c5414392ab9df65f393fb13f0fe26517`) and
`spec/frontend/fixtures/parser_source_span_full_file/empty_typed_array_inventory_owner_type_declarations.json`
(record 23, 70 nodes; record SHA-256
`3fdd691d493354bff6c18cc102ded87f393ee4d4e397b688d09d517a0fc4f637`).
Record 19 distinguishes initialized/uninitialized `TypeDeclaration` values
and preserves ordered `var`, `declared_type`, and optional `value` edges.
Generic-annotation rows are observational controls only and grant no generic
Array permission.

Capture 25 (`0ea8b7774dd88c739ec28c97ffdb96627f0b466b6cb8f56a7a03eb859f91484b`)
is the 15-node simple-Path Property witness
`empty_typed_array_property_simple_path.cr` (source SHA-256
`ac9d2c690629dc3bc9f476485330dadd0e5f5c91f624d71c9df8a1da060cb687`). It
contains initialized and uninitialized Property declarations annotated by
the single `Array` Path, with no `GenericType` node. Pin acceptance is
measured for this narrow annotation; generic Property annotations remain
outside the measured slice.

Capture 26 (`ea35b2fc5fa696e64f0f2dadc5e8a01616c96af3f19b7a845c32312751e88347`)
is the 61-node fixture `empty_typed_array_consumer_simple_path.cr` (source
SHA-256
`3d285c7e7e470121d4a7074240e47d4a34f978ecccb869ca8405673f5e6d0692`). Its
seven empty typed Array nodes occur in `Arg.default_value`, `Call.args[0]`,
`Return.exp`, `Assign.value`, `Expressions.expressions[0]`, `If.cond`, and
`Unless.cond`. It preserves ordinary `values[0]` indexing and contains no
`GenericType` node. This remains Pin-only AST evidence.

The bounded parser RED, label `owner-static-empty-array-20261007-01`, has
record SHA-256
`76b5446c3664ccb0196606430255a0d7177e6bf3fc1c21164f0505b0e155613b`. It ran
12 examples: six expected positive parser failures and six negative or
preservation controls passed, with 2,309 stable inputs and no timeout or
output cap. This confirms the measured pre-implementation gap, not candidate
support. `WhenHeader` remains unmeasured and guard-only.

## Consumer inventory and role-preserving witness

The existing Hash slice has measured several consumers of the shared
expression atom. Capture 26 measures Pin acceptance and complete AST
representation for the seven Array slots named below, while capture 25
measures a typed Property with a simple `Array` Path annotation. Capture 26
also preserves ordinary `values[0]` indexing. These observations do not
establish candidate parsing, publication, projection, or authority to reuse a
Hash selector. `WhenHeader` remains unmeasured and guard-only. Candidate
admission still requires preserving each consumer's existing owner and
composition checks.

| Consumer slot | Design discriminator | Nearby refusal boundary |
| --- | --- | --- |
| Method-body expression / local assignment | Capture 26 includes a local assignment; capture 23 preserves the inventory-owner tree with all three arrays and its Hash | No new assignment-owner permission |
| Existing single-expression parentheses | Capture 26 includes a grouped direct Array expression | No grouped statement sequence |
| Ordinary call argument | Capture 26 includes a direct Array call argument | Do not reject a call merely because an admitted Array is a child |
| Return value | Capture 26 includes a direct Array return value | No new return-owner permission |
| Control condition | Capture 26 includes both `if` and `unless` conditions | No blanket descendant denial for nested control trees |
| Typed parameter default | Capture 26 includes a typed parameter default | No expansion of parameter-owner or multiline-default policy |
| Typed `Property` initializer | Capture 25 measures initialized/uninitialized declarations with a simple `Array` Path annotation | Generic Property annotations and untyped Property initialization remain distinct boundaries |
| `WhenHeader` condition | Not measured; remains guard-only | Case subject and direct When-arm expression remain separate slots |
| `IndexRead` index expression | Capture 26 preserves ordinary `values[0]` as a `Crystal::Call` named `[]`; direct/grouped Array index values are refused by the candidate publication guard | Check only the index value and its grouping chain; do not deny a call or return because an admitted literal occurs below it |

## Compatibility expansion: explicit block `unless ... else`

Capture 26 measures the exact consumer form `unless [] of Bool ... else ...
end` in an existing method-body control slot. Pin represents it as
`Crystal::Unless` with a non-null `else_location` at the authored `else`
keyword and ordered `cond`, `then`, and `else` children. Its complete 61-node
tree is included in the exact comparison under the distinct consumer profile.

The pre-fix RED04 recorded the explicit-else restriction in
`ControlFlowParser#parse_block`: it reported `explicit else is admitted only
for block if` for the measured `Unless`. The narrow block-control route is now
implemented and covered by focused run06 and full run04; its separate
source-authenticated `nominal-unless-else-v1` route preserves the existing
`nominal-if-else-v1` meaning. The complete capture-26 tree matches under the
consumer profile; this remains selected-fixture evidence, not general control
or whole-source compatibility.

Admission is limited to explicit-else block `Unless` statements in the
already admitted nominal method-body control slot. The source validator must
authenticate the exact `unless` keyword at the control start, the owned
condition and ordered branch spans, an exact authored `else` token, and the
exact owned `end` span. It must require complete control separators at the
condition/body, then/else, and else/end boundaries, including LF and CRLF;
preserve the parser's accepted semicolon/comment separator behavior; and reject
unterminated comments or keyword substrings borrowed from neighboring source.
The else body remains nonempty. An empty then body remains represented by a
`Nop` anchored exactly at the authored `else` start. Nested admitted controls
must retain their own child ownership and end spans. The Pin normalizer emits
`Crystal::Unless` with the exact `else_location` Location and `cond`, `then`,
`else` child order only when the new selector and authenticated method-statement
owner plan are active.

Keep existing block `unless` without an explicit else, postfix `unless`,
block/postfix `if`, and Case ownership behavior unchanged. Do not admit
`elsif`, function-level or top-level explicit-else `unless`, assignment
conditions in `unless`, empty else bodies, or new Case forms. A nested Case
continues to follow its existing owner/topology checks; this selector is not
Case serialization support. The native lowerer must still return its typed
unsupported diagnostic at the `Unless` span with no partial native result.

Full-tree parity for capture 26 is established under a distinct third profile,
`empty-typed-array-consumer-full-ast-v1`; the existing minimal Array and
inventory-owner profile tuples remain unchanged. Its exact tuple is
`empty_typed_array_schema=empty-typed-array-v1`,
`def_field_schema=call-block-full-ast-v1`,
`ast_field_schema=generic-types-v2`, `index_read_schema=index-read-v1`,
`nominal_if_else_schema=nominal-if-else-v1`,
`nominal_unless_else_schema=nominal-unless-else-v1`, and the named profile.
All other selectors must be absent. The new profile must authenticate the
ModuleDef root and each measured method-body owner edge: `Arg.default_value`,
`Call.args[0]`, `Return.exp`, `Assign.value`, `Expressions.expressions[0]`,
`If.cond`, and `Unless.cond`. Context strings and selector presence alone do
not authorize these edges. Compare the complete 61-node Pin tree, including
the ordinary `values[0]` Call and all seven Array occurrences; a selected
subtree comparison is insufficient. No part of this third-profile route
should silently broaden either existing Array tuple.

The inventory owner fixture must preserve its real source role rather than
replace the target with a small unrelated class. Its copied bytes retain
`module AdamasV2`, `private class NominalCapturedUnitInventoryCollector`, the
complete seven-parameter `private def initialize` header, the existing
`@paths = {} of NodeRef => NominalCapturedPath` Hash assignment, and all three
array assignments with their original element types:
`@declarations = [] of NominalDeclarationFact`,
`@require_refs = [] of NodeRef`, and
`@events = [] of NominalCapturedEvent`. Record the production source hash,
fixture hash, and byte mapping for every retained range. Do not delete the Hash
to simplify array capture, rename the owner, truncate its header, or label a
reduced tree as the original full-file AST.

Raw Pin captures keep their existing schema-1 `source-span` envelope and are
not rewritten to activate a selector. The array comparison is an opt-in
profile, separate from every existing profile. A minimal array fixture uses
profile `empty-typed-array-full-ast-v1` with
`empty-typed-array-v1`. The role-preserving inventory fixture additionally
requires the existing `empty-typed-hash-v1`
and the exact owner selectors already needed for its retained method:
`visibility-multiline-signature-v1`,
`method-ivar-generic-parameter-v1`, `union-type-v1`, and
`method-ivar-assignment-v1`. Both tuples also require the established
`def_field_schema=call-block-full-ast-v1` and
`ast_field_schema=generic-types-v2`. Neither tuple selects a
`block_parameter_schema`; it remains `None` because the retained fixture has
no call-attached block. Validate each complete tuple before projection and
bind it to the fixture's source hash and parent raw-capture hash. The Hash
profile and its tuples remain unchanged; never reuse or spoof its profile
label for a tree that also projects ArrayLiteral. Selector presence grants no
owner or consumer permission.

The existing `empty_typed_hash_projection.validate_hash_literal(source, raw)`
is selector-free Hash shape/source validation and may be reused for the
retained Hash node. It does not validate an owner. The current
`build_empty_typed_hash_projection_plan` combines the exact Hash-profile tuple
gate with complete-root owner discovery and its active projection capability;
no selector-free owner-geometry API is currently exposed. Do not call that
builder unchanged for the array composite, construct a Hash-profile proxy,
rewrite `projector.profile`, or strip array selectors.

For the retained inventory owner route only, the implementation should factor
the measured source/tree route discovery and revalidation facts into
`tools/candidate/empty_typed_literal_owner_geometry.py`. Keep this helper
selector-neutral and non-authorizing: it must not receive a projector, inspect
profiles or selector tuples, construct a projection plan, or grant traversal
permission. It returns plain geometry facts for the measured
ModuleDef/visibility-wrapped ClassDef/visibility-wrapped receiver-free
MethodDef/MethodBody assignment path, including exact parent-child identities
and refs for the retained Hash and Array assignment values. Revalidation checks
only that those facts still match the supplied source and complete root. Keep
the extracted route limited to this measured inventory shape; do not generalize
it into a cross-profile owner framework. The separate minimal Array-only
witness uses the measured direct route above and its own Array-only profile
tuple: `empty-typed-array-full-ast-v1` plus `empty-typed-array-v1`, with all
optional selectors `None`. It has no assignment, Hash node, or inventory
geometry route. Do not use its witness names as an allowlist or inherit the
Hash snapshot route.

The Hash builder keeps its existing exact tuple gate and exact-one-Hash
requirement. Its inventory branch may consume the selector-neutral geometry
facts only after that gate, then constructs the existing Hash-bound plan; its
snapshot route and all existing Hash behavior remain unchanged. The Array
composite validates the real Array profile, full Array-plus-Hash selector
tuple, and active complete root itself, then builds a distinct Array/composite
plan from the same geometry facts and selector-free Hash shape validation.
That plan rechecks the current tuple, source, root identity, object/ref roster,
and exact owner/value edges whenever it grants projection. Geometry facts alone
never authorize normalizer traversal. The normalizer's HashLiteral path may
accept the retained Hash value under this composite plan only when the actual
Array profile and exact composite tuple are still active; its existing
Hash-profile plan and gates remain unchanged. Clear every Array/composite
plan and active-root binding in `finally` on both success and failure. Direct
emission outside an active complete-root plan must refuse. Falsifiers must
show the legacy Hash builder refuses the Array profile, while the composite
capability accepts the source-authentic combined root and refuses a changed
profile, root identity, source, object/ref graph, owner edge, or selector tuple.

## Refusals and unchanged boundaries

- Bare `[]` is rejected by the pinned parser. Nonempty `[value]` and composite,
  absolute, qualified, multi-segment, generic, union, nilable, grouped, or proc
  element types are outside this first candidate slice. Some are valid Crystal;
  measure upstream acceptance separately and do not describe candidate refusal
  as an upstream rejection.
- Existing postfix `items[0]` remains an `IndexRead`. Do not make a leading
  `[` or general bracket sequence an array grant.
- The new atom adds no permission for receiver/index, binary, prefix,
  call-block, assignment-target, nominal-member, or new owner forms. The
  target instance-variable assignment is a witness through an existing
  method-body route, not an assignment-only rule.
- Empty typed Hash behavior, including its current profile, shape, and
  composition refusals, remains unchanged.
- The syntax node does not implement array allocation, element typing,
  semantic type resolution, code generation, or native runtime behavior.

## Falsifiers and evidence required

The additive Pin emitter adapter and captures 08–26 are recorded above.
Captures 16 and 17 are historical emitter failures, not grammar results;
captures 19–24 close the TypeDeclaration serialization gap and recapture the
owner trees. The Case serializer limitation from capture 17 remains open.
Captures 25–26 establish the measured simple-Path Property annotation and
seven consumer slots. The parser RED is closed within the measured slice by focused06 and full04.
`WhenHeader` is unmeasured and guard-only; generic Property annotations and
generic Array types remain outside the measured slice. Exact complete-tree
comparison is recorded by the integrated offline checker, not inferred from
Pin capture or candidate wire serialization alone.
Preserve raw child output,
source bytes/hash, complete
source spans, pinned compiler identity, and pre/post input bindings. Candidate
refusal of an upstream-accepted nonempty or named form is a scope boundary,
not a Pin rejection.

The focused candidate tests must distinguish at least:

1. A simple typed empty array in an existing method-body expression slot is
   admitted with one `Path` child; bare `[]` is upstream-rejected and remains
   refused by the candidate.
2. `items[0]` still follows the existing index-read route, while `[value]`
   does not become an empty-array node.
3. Qualified or composite `of` types, missing `of`, and a missing separator
   after `of` are tree-free refusals.
4. Borrowed brackets/markers from comments, strings, macro bodies, or
   truncated identifier spans fail validation; foreign revisions,
   wrong/reordered/extra children, widened spans, and extra metadata fail.
5. A copied empty-array node cannot borrow its type path from a different
   source revision or an adjacent `ItemSuffix` token.
6. For each consumer row above, pair a pinned-source witness with a
   candidate publication case; keep ordinary call arguments and return values
   positive when their direct child is an ArrayLiteral. Refuse arrays as the
   RHS of nominal class-variable `Assign` and `OpAssign`, including a grouped
   RHS, and as an untyped Property initializer. Refuse direct or assignment-
   wrapped Case subjects, a direct When-arm expression, grouped postfix
   `nil?`/`as?`, and unmeasured receiver, index, binary, prefix, or call-block
   compositions. Do not implement these boundaries as a blanket descendant
   check that rejects an otherwise admitted Call, Return, or control tree.
   At the IndexRead publication boundary, also require direct/grouped empty
   typed Hash values to retain their existing tree-free refusal and add the
   corresponding direct/grouped empty-array index-value refusals. These are
   immediate index-value checks; they must not become descendant scans that
   reject otherwise admitted Call or Return expressions.
7. Explicit block `unless ... else` matches the measured Pin field and child
   order under the new selector. Cover ordinary `unless` with and without
   `else`, the existing `if` controls, LF/CRLF, nested controls, semicolon and
   terminated-comment separators, an empty-then `Nop` at the `else` marker,
   and source-owned `end`. Keep refusals for `elsif`, empty else, Unless
   assignment conditions, function/top-level owners, borrowed `else` text,
   malformed spans, and foreign refs. A full capture-26 comparison must match
   the complete Pin tree under the exact combined tuple.
8. Existing Hash controls and index-read controls preserve their prior
   parse/status and projection behavior; the combined inventory fixture keeps
   and compares its existing Hash node under the explicit composite tuple.

The scoped implementation gates have passed at the recorded source state.
The fresh status-only run still has no whole-production tree: in particular,
`nominal_inventory.cr` is Rejected at `is_a?` `[4121,4126)`. Do not claim its
whole-file parity. Refresh focused/full/format/status results and the affected
full-AST comparisons whenever a bound source, parser/validator, projector,
fixture, Pin toolchain, or profile input changes.

## Rollback and decay

The rollback unit is the appended token decision, parser/node/validator,
Pin/candidate projection, focused tests, and any new immutable fixture. It
must not revert or rewrite the concurrent Hash slice. Any source, scanner,
parser, serializer, normalizer, Pin compiler, or fixture byte change decays
the corresponding status or parity evidence and requires the relevant
bounded check to be refreshed.
