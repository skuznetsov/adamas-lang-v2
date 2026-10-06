# Visibility-wrapped abstract nominal declarations

**Status: VERIFIED for the measured syntax and selected projection only.** The
28-row candidate capture produced 18 Complete, 9 Unsupported, and 1 Rejected
rows. The public checker matched all 18 selected trees recursively (75 Pin
nodes / 107 raw candidate references) and passed 26 source, owner, flag,
trivia, ordering, selector, and projection falsifiers. Root's adversary review
is ROBUST within this boundary. The repository goal remains full Crystal 1.21.1
language and standard-library compatibility followed by `S0 → S1 → S2 → S3`;
this slice does not narrow that goal.

## Measured frontier

The immutable pre-change `pabs-v4-20261005-01` capture is bound to clean HEAD
`f83ee843c3c69d48468ee1748360ce5ea6ec818c`, its recorded 61-source closure,
and the original 18-row corpus. Its record SHA-256 is
`c4ae02c0d6a0e9973753626e13fff56d958731572b0e4fc36e5633022cd633c8`; its
result/stdout SHA-256 is
`99e50f8aa3381537eabfb2a392175718e8aeacec37fd2f3f5fc4d3a2aa5fcaa8`; stderr
is empty. Pin accepted 12 rows and rejected 6. Eleven accepted ASTs were
selected (49 nodes); the candidate baseline classified 2 Complete, 15
Unsupported, and 1 Rejected. These are historical pre-change statuses, not
post-change results.

The direct-gap capture has record SHA-256
`e4bef92977b6ef1e1857508e97b7a448d81c0e2ab09e92536b4e27f381e329ca` and
result/stdout SHA-256
`269292055c128257fab33bb46c76682d106c8b7b63438eaafffd659b83123e44`; stderr
is empty. Pin accepted same-line, LF, and complete-comment-plus-LF direct
abstract declarations as three-node `ClassDef` trees. The old candidate
completed same-line and returned tree-free `UnsupportedSyntax` at `[0,8)` for
the two multiline forms.

The separate Pin companion capture `abstract-class-prefix-pin-20261005-03`
has record SHA-256
`9ec5d66d33b9d2a633e530167115e95884c8ffd3a1382b9bb499faa4faeda547` and
result/stdout SHA-256
`f15579f79e460b63542659f437937422905fbc534b8ad900546838a92f7db19b`; stderr
is empty. It accepted all eight rows with 34 nodes: direct and private
abstract classes using CRLF, direct and private abstract classes nested in a
struct, direct and private generic classes, and direct and private subclasses.
The Pin AST records the ordered name, optional superclass, and body edges;
generic rows preserve `type_vars: ["T"]` and a null splat index.

The immutable combined fixture is
`spec/frontend/fixtures/private_abstract_nominal_pin_ast_v1.json`, SHA-256
`c8c6cd56f8f62f25c46600046896c2b9b029996e4599d05d2b21c4f3f08da0db`. It has
28 rows, 22 Pin AST selectors, 21 selected accepted Pin ASTs (89 nodes), and
18 exact projection pairs (75 Pin nodes). The own-line visibility discriminator
is Pin-Rejected and has no AST; the resolver witness is status-only. The
post-change candidate capture at
`candidate-green-v1/runs/private-abstract-nominal-candidate28-20261005-01`
has record SHA-256
`f9187088e89a72016e09945223995dc6788acbe4177fda4a59ba5070c3f468ba`,
result/stdout SHA-256
`e78d0c95c394a4e4403bd5a048fce01fd7d941fabcec61e383876a76f4376dff`, and
empty stderr. Its 18 Complete trees, 9 Unsupported rows, and 1 Rejected row
were consumed by the public checker. The checker at
`spec/frontend/check_private_abstract_nominal_projection.py` (SHA-256
`408d8e31a9326a9b2a51b2de32c021a4c4f911549ae1b8c947e97dd1ef167ccb`)
passed 18 exact recursive comparisons plus 26 integrated falsifiers. It
validates both recorded producer-decoration schemas without dropping semantic
fields or source locations.

## Accepted syntax contract

Admit the measured compositions of a `private` or `protected` wrapper with an
abstract `ClassDef`: top-level rows, the captured class/module nesting rows,
and the captured direct/private struct-nested rows. Preserve the measured
direct abstract-class forms as well. The measured visibility-to-abstract
prefix uses a same-line horizontal gap; CRLF is measured after `abstract`,
not before it. The measured abstract-to-class gaps are same-line, LF,
complete-comment-plus-LF, and CRLF. Other measured dimensions are struct
placement, a generic type parameter, and an optional superclass. Do not infer
unmeasured cross-products of locations and modifiers. Reuse
`VisibilityModifier` and `ClassDef`; add no general modifier sequence or new
syntax node. Ordinary visibility wrappers remain unchanged.

The two trivia boundaries are distinct:

- Between `private`/`protected` and `abstract`, admit only the measured
  horizontal same-line gap. Newline, comment, or semicolon there is outside
  this slice. The measured own-line visibility form remains candidate
  Rejected with `UnexpectedToken` at `[0,7)`.
- Between `abstract` and `class`, admit the measured same-line, LF,
  complete-comment-plus-LF, and CRLF gaps. Do not skip semicolons or partial
  comments. Direct declarations and visibility-wrapped declarations use the
  same boundary rule.

The resulting tree must authenticate its source and owner:

- `VisibilityModifier` starts at the visibility token, ends with its sole
  `ClassDef` child, records exactly Private or Protected, and has no unrelated
  flags or `end_span`.
- The candidate `ClassDef` records its source span, exact owned `end_span`,
  absolute-path flag, abstract/struct flags, and child refs. Visibility is the
  outer `VisibilityModifier`; generic parameters are child nodes. The Pin AST
  projection derives `type_vars` and `splat_index` and reports the class's
  default Public visibility while retaining Private or Protected on the
  enclosing `Crystal::VisibilityModifier`. Candidate children remain in source
  order: name, optional type-parameter list, optional superclass, body. The
  projection must preserve those fields and edges in Pin's measured AST order;
  the exact comparison is complete under the isolated adapter.
- Source checks recognize complete keyword tokens. They reject concatenated
  spellings such as `privateabstract` and `abstractclass`; matching a byte
  prefix is insufficient. The class name must be anchored after the actual
  `class` token, not after `abstract` or text inside a comment. In particular,
  `abstract # Wrong\nclass Real` must not authenticate `Wrong` as the name.
- A malformed child publishes neither a visibility wrapper nor a partial
  prefix tree. Pin status and candidate status are independent assertions.
  The five Pin-rejected module/enum/reversed-order rows remain candidate
  tree-free UnsupportedSyntax in the historical baseline; the own-line
  visibility row remains Rejected. Do not infer candidate status from Pin.

The fixture's 18 selected roots cover the six original wrapped positives,
the ordinary private-class and direct-class controls, the three direct gap
forms, and the eight Pin companion forms, deduplicating the same-line direct
control. Three Pin-valid abstract struct/def forms remain tree-free
Unsupported. Five Pin-rejected module/enum/reversed-order forms remain
candidate Unsupported, while own-line visibility is candidate Rejected with
`UnexpectedToken` at `[0,7)`. Pin and candidate statuses are independent axes. The precommit 61-source status capture, bound to HEAD
`801b07701f6c432608e0f7c8c5d7417f710bfc33`, is at
`receiver-shorthand-source-closure-green/runs/receiver-shorthand-source-closure-candidate28-20261005-01`
has capture-record SHA-256
`8ec746161c0f17b56abed0165729b66238cdd1b028b6ae36bb4276ee4965d3ef`,
result SHA-256
`d1adb76817ca157b01efc48b5ee79d2a3a8fee1c6b0a090473d0100e1e60836c`, and
reports Pin 61 Accepted, candidate 7 Complete / 54 Unsupported / 0 Rejected.
In that precommit capture, the resolver witness is status-only: the candidate
reported `UnsupportedSyntax` over `[1638,4724)` and published no AST. This is
a status census, not whole-source AST parity.

Projection uses `call-block-full-ast-v1` and `generic-types-v2` through the
isolated `private-abstract-nominal-projection-v1` adapter at
`tools/candidate/private_abstract_nominal_pin_normalizer.py` (SHA-256
`ca2a5a62c02e27ef24c8575f75e0bfe601851556298f5e9782003054bce681d4`). The
legacy SourceSpan profiles still reject generic/superclass `ClassDef` trees.
Selected-tree comparison is not whole-source AST parity; the fixture does not
claim support for multiple top-level declarations or flatten an `Expressions`
root.

## Fail-closed boundary and falsifiers

The strongest failure modes are consuming more trivia than measured,
accepting a forged declaration owner/span, or losing a generic/superclass
edge during projection. Attack at least these boundaries:

- forged visibility, abstract/struct flags, type parameter, splat index,
  superclass, child order, wrapper shape, `end_span`, child start, and class
  name span;
- concatenated keyword spellings, semicolons at either separator, comments
  or newlines at the visibility-to-abstract boundary, and the comment
  decoy-name case above;
- malformed children that could leak a partial tree;
- all three abstract struct/def guards and all measured Pin-rejected forms;
- isolated projection of generic and superclass headers, plus attacks that
  drop, reorder, or forge those source-owned fields; the old normalizer profile
  must still reject those shapes;
- native compilation from a fresh output path, which must fail closed without
  an executable or staging artifact; separately, a preexisting output path
  may return `OutputExists` before parsing and must retain its original bytes.

Observed gates on the current feature files are focused nominal specs 40/0/0/0
(record SHA-256 `e223cb166d2e6db936ce6e607543bf111e09648ff5664798d892d8044a85d76d`),
native source-span guards 37/0/0/0 (record SHA-256
`5dc1f15490034bf7e233b52e4b62121dad736981f9f8080c150b80892eb75393`), and
the exact four-file format check passed (record SHA-256
`a5a2282a7dee4889070cfc7fc1ec332cb96f031463714a6f1061aecb665a55f3`). The
public-roster run's raw child summary was 883/0/0/0. Its wrapper exited 1,
expected 885, and classified `UNEXPECTED_COUNTS` (record SHA-256
`cf4405401ee3f66bf713a1290f013c84c87883cfb2bb2460f05014dc96f12809`). The
count reconciliation is 865 prior examples plus 18 new examples: nominal
specs changed from 23 to 40 (+17), native guards from 36 to 37 (+1), and the
other 46 spec files were byte-identical. Thus the child completed, but the
wrapper was not a successful exact-count gate. The selected checker completed all 18 recursive comparisons; this bounded
selected-projection claim does not imply whole-source parity.

This slice does not establish abstract-class semantics, native execution,
full Crystal compatibility, the upstream Crystal public suites or standard
library, or bootstrap. The Adamas v2 public-spec roster is not the complete
upstream Crystal suite. Source-status captures are status censuses, not
whole-source AST parity.
