# Empty typed-hash expression slice

**Status: VERIFIED within the bounded syntax, owner/consumer guards, selected
full-AST projection, preservation, and test-gate scope below.** Focused run06
passes 31 examples (record SHA-256
`5fbf1967513dcf9e81f461e83b822a128724998193dd4e3605810a591cdcb579`). The
dynamic public run03 passes 68 specs and 1,131 examples (record SHA-256
`cd135c8c050c1cb6005290aa742864fddc8f0a1e0c24594c63443d55b1205942`), and
format run06 checks 24 production/spec `.cr` paths (record SHA-256
`773a153eaf7badce41994ad97791875676626c3960a497184b1c52b12915cd68`). These
gates bind HEAD `2d6e146`; the full gate bound 2,276 inputs and format bound
2,277. Their records are
`.cache/oracle/verification/owner-static-method/test-gate/runs/owner-static-full-20261007-03/record.json`
and
`.cache/oracle/verification/owner-static-method/test-gate/runs/owner-static-format-20261007-06/record.json`.
Two role-preserving owner fixtures match their complete Pin ASTs: the snapshot
fixture has 16 Pin nodes / 27 candidate references, and the inventory fixture
has 58 Pin nodes / 48 candidate references. The fresh status-only
measurement (`candidate-status-20261007-06`, terminal SHA-256
`93f99b3615a78633592997293633e426f9feb7db428051a8120017351941dc5c`)
covers 35 rows (28 `Complete`, 7 `Unsupported`, 0 `Rejected`). Its five
unchanged whole-production rows remain tree-free `Unsupported`:
`src/adamas_v2/semantic/nominal_snapshot.cr`,
`src/adamas_v2/semantic/nominal_inventory.cr`,
`src/adamas_v2/native/nominal_static_method_index.cr`,
`src/adamas_v2/native/scalar_emission_plan.cr`, and
`src/adamas_v2/semantic/project_nominal_snapshot.cr`. This slice does not
establish whole-file parsing of either source, native hash semantics, or
compiler bootstrap progress.

**Frontier:** recognize and validate `{}` followed by `of KeyPath => ValuePath`
in named existing expression slots. Preserve all current owner and composition
boundaries.

## Source evidence and boundary

The two source demands are:

```crystal
# src/adamas_v2/semantic/nominal_snapshot.cr
# NominalIndexSnapshot.seal
slots = {} of Int64 => NominalSlotView

# src/adamas_v2/semantic/nominal_inventory.cr
# private NominalCapturedUnitInventoryCollector#initialize
@paths = {} of NodeRef => NominalCapturedPath
```

The pre-implementation candidate status-only baseline at HEAD `2d6e146` is
`.cache/oracle/verification/visibility-multiline-signature/candidate-baseline-preparation/runs/candidate-status-20261007-04/terminal.json`
(SHA-256 `1ec40d7a1c3ccec6a4f4204029afc349200d1d350330cb769683f24ad94b8784`).
It binds 111 inputs with no drift and reports the unchanged source files as
tree-free `UnsupportedSyntax` at `[1453,2913)` and `[3739,11450)`. This is a
byte-scoped RED baseline, not AST parity or full-file completion evidence. It
predates the current parser edits and is not current status evidence for those
changed inputs. The earlier run03 record had two parser-binding differences
and is superseded. Do not promote this historical RED baseline as a post-change result.
The historical project-nominal Pin census
(`.cache/oracle/verification/project-nominal/source-closure/runs/project-nominal-census-run-20261006-02/terminal.json`,
SHA-256 `f98812c2b703bae125d52e6cb71f3258df66458f34f7133882dd965717ba5f67`)
accepted both source byte sequences and its inventory-only visitor found one
`HashLiteral` in each (282 and 1,203 visited nodes). It predates the current
parser state and is not full-AST parity. Neither result proves that either
file becomes complete after this slice.

The pre-index-guard candidate status-only run was
`.cache/oracle/verification/visibility-multiline-signature/candidate-baseline-preparation/runs/candidate-status-20261007-05/terminal.json`
(SHA-256 `de129bbed666e105162a94cb189e166b9948961dfb835efbbcdd4a275d6f1362`;
preflight SHA-256
`b53ae50fa89b1e16deb6a8f7a47e6e9b5438941eca5671707a0f990fa9fe47c3`). It
bound 113 inputs and the 35 captured corpus rows without drift, returning
`PASS_STATUS_ONLY`: 28 `Complete`, 7 `Unsupported`. All five whole-production
rows remain tree-free `Unsupported`; therefore no whole-source Pin capture or
AST comparison was eligible. In particular, `nominal_snapshot.cr` first
reports `UnsupportedSyntax` at `[1507,1508)`, and `nominal_inventory.cr` at
`[3798,11450)`. This is historical status evidence only, not current status,
full-file parsing, or parity. Its stdout was 17,885 bytes (SHA-256
`168dcc7fc78ffd9c33456554bdc99039291a380c04ae54e51dc461806e21883c`), with
empty stderr. The post-guard status06 measurement below supersedes it for
current status.

The fresh post-guard, status-only run is
`.cache/oracle/verification/visibility-multiline-signature/candidate-baseline-preparation/runs/candidate-status-20261007-06/terminal.json`
(SHA-256 `93f99b3615a78633592997293633e426f9feb7db428051a8120017351941dc5c`).
It bound 113 inputs and all 35 source rows with before/after identities
unchanged at HEAD `2d6e146`; the bounded child exited 0 in 3.809679 seconds.
The result is `PASS_STATUS_ONLY`: 28 `Complete`, 7 `Unsupported`, and 0
`Rejected`. All five whole-production rows remain tree-free `Unsupported`:
`src/adamas_v2/semantic/nominal_snapshot.cr` at `[1507,1508)`,
`src/adamas_v2/semantic/nominal_inventory.cr` at `[3798,11450)`,
`src/adamas_v2/native/nominal_static_method_index.cr` at `[3243,3244)`,
`src/adamas_v2/native/scalar_emission_plan.cr` at `[1164,1165)`, and
`src/adamas_v2/semantic/project_nominal_snapshot.cr` at `[2164,2165)`. The stdout is
17,885 bytes with SHA-256
`168dcc7fc78ffd9c33456554bdc99039291a380c04ae54e51dc461806e21883c`; stderr
is empty. This closes only the current status measurement; it does not provide
trees or whole-file Pin AST parity for any of those five rows.

The inventory witness keeps its actual `private class` wrapper and complete
seven-parameter `private def initialize` header, including the existing
instance-variable parameter shapes. The snapshot witness keeps
`def self.seal` and its local assignment. A reduced fixture may omit unrelated
members only if it is labeled a role-preserving extracted witness, retains the
actual owner and header roles, and records the original file hash, copied
source bytes, and source byte ranges. It is not a full-file AST witness.

Both unchanged production files begin with `module AdamasV2`; their whole-file
Pin root is therefore expected to be `Crystal::ModuleDef`. The capture tool
now includes bounded `Crystal::ModuleDef` and `Crystal::VisibilityModifier`
root choices alongside `Crystal::Expressions` and `Crystal::ClassDef`, while
retaining exact-root validation. Any future capture must declare and check its
actual AST root. Do not strip the inventory's private wrapper or manufacture
an enclosing class to satisfy a root selector.

The two extracted, role-preserving fixtures have exact complete AST matches
under `empty-typed-hash-full-ast-v1`:

| Fixture | Source SHA-256 | Pin AST | Candidate references | AST SHA-256 | Full-AST comparison record SHA-256 |
| --- | --- | ---: | ---: | --- | --- |
| `empty_typed_hash_snapshot_owner.json` | `a31b0b7787aae267a994f5a970dbce6269c0b0337e831fe59ee3d154044abde9` | 16 nodes | 27 | `d6bc68739872e7b48c887d5717eed43c89e2cd8ad2c369cd4f9fa4e86d34ea3b` | `847913faf35259712372b4ebba91b80f1b4522ef43d59b4c4e62deb69dc4ca64` |
| `empty_typed_hash_inventory_owner.json` | `ca5b2dd791a7002d5beda0efe02916f4f40853fdd1ba69e2fd90929197bc2d9b` | 58 nodes | 48 | `a394d5bd54fd084690062464c3557bdd9162b0c76c0dae314aed053607de6a70` | `01b9855752609e26c14bf2bae6e079d23a1f79690ff6766f4bb0a73d6d1e995a` |

The immutable `source-span-full-file` fixtures in
`spec/frontend/fixtures/parser_source_span_full_file/` retain the complete
upstream Pin ASTs. The full-AST run directories under
`.cache/oracle/verification/empty-typed-hash/full-ast/runs/` retain candidate
wires, raw streams, and comparison records. Each comparison gate bound 2,305
current inputs at HEAD `2d6e146`. These extracted fixtures preserve their
named owner/header roles but do not stand in for either complete production
module.

## Proposed syntax and tree

The only new literal shape is:

```crystal
{} of KeyPath => ValuePath
```

Each type path must use the existing relative, one-segment path form. The
measured names `Int64`, `NominalSlotView`, `NodeRef`, and
`NominalCapturedPath` are witnesses, not an allowlist. Pin-only capture
`source-span-full-file-pin-20261007-07` measured six accepted same-line
layouts, including compact, spaced, and tab-separated forms. The captured
source and fixture are `empty_typed_hash_horizontal_layout.cr` (SHA-256
`4771251e8454ac96db47cc8e6cc2feca113518f8343aae269cb7d9a0c95f3fc4`) and
`.json` (SHA-256
`a63ef1d9a6b5535b34c2126804f4f83b54ead61752d807f289cce934ac97f3ec`); the
Pin tree has 27 nodes and six `HashLiteral` nodes. This establishes accepted
Pin syntax only, not candidate parity. The source validator admits horizontal
spaces and tabs around these markers, with a required separator after `of`;
it grants no multiline or comment layout. Absolute, qualified, multi-segment,
generic, union, grouped, nilable, proc, or other composite type forms remain
outside this slice.

Append `SyntaxNodeKind::HashLiteral`. It has exactly two ordered children:
key `Path`, then value `Path`; its span starts at `{` and ends at the value
path. It has no entries, name, or extra metadata. The source validator must
prove the exact braces, `of`, arrow, empty entry set, child order and kinds,
and exact source ownership of both paths. Its authored-opening index skips
comments and supported plain one-line strings; ambiguous or unsupported
literal forms fail closed so a brace inside a comment, string, macro,
heredoc, or other unclassified region cannot be borrowed as the HashLiteral
opener. It must also reject marker or path spans borrowed from unrelated
source text.

Pinned Crystal 1.21.1 tokenizes braces as `OP_LCURLY` and `OP_RCURLY`
(`source/src/compiler/crystal/syntax/lexer.cr:330-339`). The atomic parser
dispatches `{` to `parse_hash_or_tuple_literal`, while `{{` and `{%` use
separate macro routes (`parser.cr:1008-1017`). For the empty typed hash,
`new_hash_literal` retains an empty entries array and a key/value `of` pair
(`parser.cr:2577-2595, 2742-2761`). Pin's visitor order is optional name,
entries, then `of.key` and `of.value` (`ast.cr:589-615`). The Pin emitter now
exposes those actual fields and ordered children; complete candidate-versus-
Pin comparisons remain part of the implementation DoD.

## Existing expression slots to measure

The syntax addition belongs at the existing expression-atom seam. It does not
create an owner route or make a hash valid in every expression slot. The two
production expressions below are witnesses, not a spelling, owner-name, or
assignment-only allowlist. `ExpressionParser.parse_atom` is reached through
the existing expression parser for standalone method-body expressions,
ordinary call arguments, return values, control conditions, typed defaults,
and the assignment/property/When paths below. The control-flow and Case/When
continuations also reach this expression route. Parser reachability alone does
not prove publication permission: each named slot below needs a positive parse
and publication case under its existing owner, plus a nearby refusal control.
Preserve each consumer's current owner and composition rules.

| Existing slot | Required witness |
| --- | --- |
| Standalone method-body expression | A method body whose expression is the empty typed hash |
| Existing single-expression parentheses | A same-line parenthesized empty typed hash, preserving the existing grouping wrapper |
| Ordinary call argument | A normal call with the empty typed hash as an authored argument |
| Return value | `return` with the empty typed hash as its value |
| Control condition | An existing `if` or `unless` expression condition containing the atom |
| Local assignment RHS in `NominalIndexSnapshot.seal` | `slots = {} of Int64 => NominalSlotView` under the actual method owner |
| Instance-variable assignment RHS in the inventory initializer | `@paths = {} of NodeRef => NominalCapturedPath` under the actual private class, visibility wrapper, and full header |
| Typed method-parameter default | A typed parameter whose same-line default is an empty typed hash |
| Typed `Property` initializer | A property initializer whose value is an empty typed hash |
| `WhenHeader` condition | A `when` condition that is an empty typed hash |

The immutable pre-implementation focused run
`.cache/oracle/verification/owner-static-method/test-gate/runs/owner-static-empty-hash-20261007-01/`
is a historical RED: 17 examples, 12 intended failures, 0 errors, using the
then-current two-spec roster. It predates the shape spec and implementation
edits (record SHA-256
`d727bc28a5f7c2ac5cb7908efa336828595f9bf6962a6d8e1708d3e2d34f2f86`). The
next compile attempt, run02 (record SHA-256
`56421cae7177dc2987c6774ac3323ef3823d2622387e5a1c26f4e1f7b7b1a28d`), stopped
before examples because the shape spec used Crystal's reserved word `macro`
as a local variable. Run03 reached the examples but had three source-shape
validation errors for the typed parameter default, typed Property initializer,
and WhenHeader condition (record SHA-256
`d3e3a3cd420fdfab953cb79e96f436401d68a80f580793a36b0062f50bca19d9`). Those
were repaired without changing the admitted owner scope. The current focused
roster is exactly
`spec/frontend/empty_typed_hash_spec.cr`,
`spec/frontend/empty_typed_hash_shape_spec.cr`, and
`spec/native/empty_typed_hash_guard_spec.cr`. Its latest run is
`.cache/oracle/verification/owner-static-method/test-gate/runs/owner-static-empty-hash-20261007-06/`
(record SHA-256
`5fbf1967513dcf9e81f461e83b822a128724998193dd4e3605810a591cdcb579`): 31
examples, 0 failures, 0 errors, 0 pending, exit 0, 4.803444 seconds, and 2,274
stable inputs. This closes the focused gate only. The preceding RED05 was
`.cache/oracle/verification/owner-static-method/test-gate/runs/owner-static-empty-hash-20261007-05/`
(record SHA-256
`2653c9e14db65e77d3d0b37c7d194f520cd1bda51c945c4b836e3df69f436d69`): 31
examples, no failures, one expected `ArgumentError`, and no pending examples.
It exposed direct/grouped HashLiteral index-value publication; GREEN06 adds the
narrow refusal while retaining ordinary `items[0]` indexing.

The preceding dynamic public suite at an earlier source state was
`owner-static-full-20261007-02`, with 68 specs and 1,130 examples. Its record is
`.cache/oracle/verification/owner-static-method/test-gate/runs/owner-static-full-20261007-02/record.json`
(SHA-256 `f3052f01f3c019c69b3ed0954947705ea997b91e9212b083f19c4c95f7cd9305`),
with 2,272 stable inputs at HEAD `2d6e146`; stdout was 7,251 bytes (SHA-256
`12ee3828598f01c1696c44e08ec29feadd91cfb9bf1e3de3529bee78e3edc19e`) and
stderr was the known 184-byte tool warning (SHA-256
`7b0ef3189fcd86dcdd4fc70b3b9e8ef2a1c7117a541c53b17a3ad47d260d2743`). This
run predates the index guard and is historical, not validation of current
source. The pre-index-guard status05 result above remains historical. The
post-guard status06 result is the current status evidence; the two fixture
comparisons are recorded below and establish only those complete trees.
Format run06 and dynamic full run03 are current for their bound source state.

These positive slots do not admit adjacent nominal-member routes. A direct or
grouped typed hash remains refused as the RHS of a nominal class-variable
`Assign` or `OpAssign` (for example, `@@cache = {} of K => V` and
`@@cache += ({} of K => V)`) and as an untyped Property initializer (for
example, `property cache = {} of K => V`). The typed Property initializer in
the table is the positive Property case; do not infer permission for the
untyped form. `nominal_member_parser.cr` and `property_member_parser.cr` are
optional narrow parser-refusal paths if atom reachability would otherwise
admit these forms; do not widen their owner or expression predicates.

The atom must also remain refused in grouped postfix compositions such as
`({} of K => V).nil?` and `({} of K => V).as?(T)`, in a Case subject—including
a Case expression with the subject on the RHS of an assignment—and as a direct
expression statement in a When arm. A `WhenHeader` condition remains the
separate positive slot above. `case_parser.cr` (or the minimal `parser.cr`
continuation guard if that is the actual call path) is an optional narrow
parser-refusal location; do not widen Case consumers to admit the atom.
Conversely, ordinary calls and returns whose authored argument/value is the
HashLiteral remain positive: do not use a blanket descendant guard that
rejects every containing call or expression tree. Falsifiers must distinguish
those admitted direct children from grouped postfix use, Case subject,
assignment-wrapped Case subject, direct arm statement, nominal class-variable
assignment, and untyped Property initialization.

These are existing consumer positions, not new owner routes or an exhaustive
owner allowlist. Admit the atom in the ordinary expression slots listed above
while retaining each parser consumer's existing owner rules. The standalone,
ordinary call-argument, return, and control-condition rows prevent the two
production assignment witnesses from becoming an artificial assignment-only
grammar grant. Their parser routes reach the shared atom parser, but their
source-publication owner checks still require individual positive and refusal
tests. Relevant routes include `ExpressionParser.parse_statement`, normal
argument parsing, `ControlFlowParser` return/condition continuations, and the
Case/When condition continuation. The current When condition predicate is
shared with Case consumers; use a When-specific predicate or equivalent slot
dispatch so this change does not admit hashes in Case subjects/statements.

`syntax_node_expression_validator.cr` is an expected implementation path if
ordinary expression classification needs a narrow addition. Do not widen its
`nominal_constant_value?` or broad `and_expression_operand?` predicates.
Keep nominal constant initialization restricted: `nominal_constant_value?`
must not gain `HashLiteral`. The existing nominal-constant `hash_rhs` negative
fixture remains a refusal.

The existing `parse_parenthesized` route wraps one parsed expression without
a node-kind whitelist, and `ExpressionsParen` validation accepts its single
source-owned child. Preserve plain same-line grouping of the new atom; this
does not admit grouped type paths or grouped statement sequences.

The atom parser is nested under `parse_atom_with_postfix` and the existing
precedence tiers, so parser reachability can also encounter a hash on either
side of a binary operator or under a prefix operator. Those compositions are
not admitted by this design. Add left- and right-binary, grouped-operator,
and prefix falsifiers; each must produce an ordinary typed, tree-free refusal
rather than an uncaught publication/validator exception. Receiver, index,
arithmetic, logical, and prefix composition authority stays unchanged.
Grouping must not bypass these operator/receiver restrictions. Do not make
`HashLiteral` a member of broad composition predicates
such as `and_expression_operand?` merely to make these cases pass. If a route
does not reach a parser refusal, record that as an unresolved consumer gap; do
not silently treat the assignment witnesses as exhaustive grammar coverage.

The HashLiteral is also excluded as a bracket-index value. Direct and grouped
hash values in `items[...]` remain unsupported for ordinary reads, safe reads,
and index writes; the ordinary `items[0]` control remains admitted. The narrow
four-line guard in `src/adamas_v2/frontend/index_access_parser.cr` rejects the
parsed HashLiteral before closing or publishing the index access. This does
not reject HashLiteral descendants inside otherwise admitted call arguments
or return values.

## Pin projection profile and legacy boundary

Raw Pin captures retain their existing five-key `schema: 1` and
`profile: "source-span"` envelope. Do not mutate those captures to obtain a
broader comparison route. Create a separate comparison-only copy that adds
exactly `projection_profile: "empty-typed-hash-full-ast-v1"` and
`parent_raw_sha256`; its source string, source digest, and complete `pin`
object must remain byte/logically identical to the raw capture. Portable
captured `*_wire.json` copies support the offline projector helper guards
without reading `.cache`; those checks are not candidate-versus-Pin parity.

This profile uses `call-block-full-ast-v1` Def and `generic-types-v2` AST
schemas with the required `empty-typed-hash-v1` selector. It admits exactly
these selector tuples:

| Witness | Additional selectors |
| --- | --- |
| `NominalIndexSnapshot.seal` local assignment | none |
| `NominalCapturedUnitInventoryCollector#initialize` | `visibility-multiline-signature-v1`, `method-ivar-generic-parameter-v1`, `union-type-v1`, and `method-ivar-assignment-v1` |

The comparison profile must bind each tuple to its reviewed source/owner
fixture and reject omitted, unknown, or extra selectors. The new profile/helper
may compose those exact capabilities for the retained inventory witness; it
must not change the existing `visibility-multiline-signature-full-ast-v1`
tuple or make `method-ivar-assignment-v1` compose in any legacy profile. When
the hash selector/profile is absent, all existing profile validations and
projection outputs remain unchanged. Selector presence never proves owner
authority: the source-authenticated owner checks and each existing selector's
shape checks still run.

## Rejected behavior and semantics boundary

Continue to reject inferred `{}`, nonempty entries, splats, tuples, named
tuples, `{{...}}`, `{%...%}`, and unsupported type forms. Renaming either
simple path must remain accepted; spelling-specific acceptance is a falsifier.
Malformed braces, missing `of` or `=>`, wrong child count/order/kinds, widened
or foreign spans, and borrowed markers must fail validation. All parser
refusals must be ordinary typed parse outcomes with no published tree, not
uncaught validation errors.

Parsing this node does not implement allocation, typing, or runtime behavior.
`ScalarLowerer` must continue to return `NativeDiagnosticCode::UnsupportedSyntax`
at the exact `HashLiteral` span and produce no scalar tree. This is a refusal
guard, not native support.

## DoD and residual boundary

The bounded slice DoD is met: both role-preserving owner fixtures have exact
complete Pin AST equality; focused positive and adversarial parser/publication
tests cover the listed slots, including direct/grouped index-value refusals; a
direct native refusal is checked at the exact span; the fresh bounded dynamic
public suite passes; and format validation covers the changed Crystal paths.
Focused RED05
`owner-static-empty-hash-20261007-05` exposed index-value publication (31
examples, one expected `ArgumentError`, no failures or pending; record SHA
`2653c9e14db65e77d3d0b37c7d194f520cd1bda51c945c4b836e3df69f436d69`). Focused
GREEN06 is the current result reported above. The earlier full run
`owner-static-full-20261007-02` (68 specs, 1,130 examples; record SHA
`f3052f01f3c019c69b3ed0954947705ea997b91e9212b083f19c4c95f7cd9305`) predates
the index guard and is historical. Current full03 and format06 satisfy the
public-suite and format gates described above. Each fixture comparison proves
only that fixture's complete tree and retained roles.

The separate user-value target is unchanged `nominal_snapshot.cr` and
`nominal_inventory.cr` both reaching `Complete` and matching their entire
Pin ASTs, including fields, ordered children, and source locations. Capture
each actual file as a `Crystal::ModuleDef`; compare only if the candidate is
complete. A later parser barrier leaves that target open. A moved diagnostic,
successful prefix, census count, or extracted owner fixture cannot close it.

The claim is limited to the exact source bytes, Pin version, candidate parser,
and explicitly selected projection profile. Changes to the source, parser,
fixtures, emitter, normalizer, or Pin version require fresh bounded evidence.
Bootstrap, whole-compiler compatibility, general hash syntax, type checking,
and native hash semantics remain open.
