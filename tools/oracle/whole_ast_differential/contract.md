# Whole-root normalized-AST differential

This tool rebuilds two small probes from the current repository source, parses
the same frozen 385-fixture corpus with pinned Crystal and Adamas v2, then
compares the actual whole parse roots through a deliberately closed normalized
subset. It is a syntax-tree differential, not a semantic or runtime test.

## Run

First verify the existing pinned oracle cache without downloading or rebuilding
it:

```sh
python3 scripts/prepare_oracle.py --verify
```

Then run from the repository root with the verified binary and an existing
directory on the external SSD. The directory must belong to the current user
and sit outside this repository.

```sh
python3 scripts/run_whole_ast_differential.py \
  --crystal "/path/to/pinned-crystal/.build/crystal" \
  --temp-root "/path/on/external-ssd/adamas-diff-runs"
```

The runner never prepares or downloads the oracle. It verifies the binary's
version and hash, plus the pinned parser, lexer, and AST source hashes against
the fixture manifest. The manifest's commit and tree are recorded as declared
identity; they are not inferred from the cache directory. The runner separately
records hashes observed from the executable and source files.

Each invocation creates a private run directory below `--temp-root`. Probe
build products and caches live in a private runtime subtree there. The receipt
retains the exact stage arguments, return codes, elapsed times, input snapshots,
probe hashes, comparator output, log hashes, process-group cleanup, and runtime
cleanup result. The runtime is removed after its open-file guard succeeds; the
receipt and bounded raw logs remain for review. A timed-out, failed, or
integrity-changing stage remains visible in the receipt and is not reported as
a successful comparison.

## Comparison contract

The Pin probe projects the value returned by `Crystal::Parser.parse(source)`.
The candidate probe projects `tree.resolve(tree.root)` from the returned
`SyntaxTree`. Both wrap that actual root in one normalized `root` record. The
candidate never searches descendants for a preferred node or selects a node by
kind or source offset.

The comparator authenticates every vendored fixture by its exact byte length
and SHA-256 before comparing records. `source_repo_path` is provenance only;
the probes read the vendored bytes under `fixtures/`. Record validation enforces
the complete ordered fixture roster, unique IDs, matching source digests, exact
record fields, valid parser/projection states, and a closed normalized-node
grammar. In that grammar `root` is outermost only, and `when` can occur only as
a direct ordered child of `case.whens`. The comparison retains ordered
children and the distinctions between missing, empty, and populated arms.

The current projection marker is v13; the normalized record schema stays v3.
The array-value extension appended 19 fixtures to the then-current
202-fixture corpus, producing the frozen 221-row prefix. The current corpus
appends four call-block fixtures to that prefix, producing the frozen 225-row
prefix. The index-argument extension appends 23 rows. Its preservation check pins
the old 225 fixture rows and source bytes, and requires the 177 previously
matched normalized payloads to remain matched and unchanged. The index-argument
extension used marker v10; its manifest metadata changed while the record
envelope remained v3. The compound-assignment extension appends 27 rows to the
248-row prefix and uses marker v11, with record envelope v3 unchanged. Six later
rows extend the corpus to 281 fixtures; their roles are described below. Its
closed `op_assign` payload retains the operator stem, target, and RHS; supported
targets are Var, InstanceVar, ClassVar, and ordinary `[]` index reads with
ordered zero-or-more positional arguments. ClassVar is admitted only as the
direct OpAssign target. Safe/grouped/property targets and `||=`/`&&=` remain
outside this projection. The AST probes authenticate source node shape; parser
binding and ownership remain candidate responsibilities.
Candidate rows that were previously unsupported or incomparable may become
matches as projection support grows. Offline tests pin the fixture prefix and
the exact appended fixture IDs, paths, statuses, lengths, and source hashes.
The 305-row corpus is the frozen prefix for the CallWithBlock extension. The
manifest appends 17 CallWithBlock fixtures, producing 322 rows without
changing any prefix row. WholeAST-322 measured 244 matches, 44 both-refused
outcomes, 32 incomparable rows, two known Unsupported gaps, and no comparable
mismatch; all 305 prefix outcomes and the raw Pin prefix were preserved. The
17 added rows include three incomparable projector cases (two named-argument
rows and one indexed write). WholeAST-331 added three mixed-target
multi-assignment rows: all three matched, preserving all 328 prior outcomes.
That 331-row result had 253 matches, 44 both-refused, 32 incomparable, two
known Unsupported gaps, and no comparable mismatch. WholeAST-340 appends nine
postfix-control rows and preserves all 331 baseline result records and raw
Pin/candidate prefixes. It has 261 matches, 44 both-refused, 33 incomparable,
two known Unsupported gaps, and no comparable mismatch. Rows 38–44 and 46
matched; row 45 parsed on both sides but is incomparable because receiver-call-
arguments projection is refused by both probes. The 97 offline Python
self-tests passed. These are bounded projection results, not general parity or
runtime evidence. See the
[WholeAST-340 receipt](</Volumes/Nata's Data/MLData/adamas-v2/postfix-multi-assignment-wholeast-340-20261023-01/whole-ast-diff-hd0siiz2/receipt.json>)
(SHA-256 `1947350b98a2df3a2b10164a7ef1586f16e9fa41e7647ca263d37cc9a20add67`).
The receipt's stable input map covered 217 `src`/`bin` files and 358 tool
inputs before this descriptive contract update. After capture, only this
contract's documentation hash changed; projection code, fixture bytes, and
measured outcomes did not change.

The `multi_assign` node preserves separate ordered targets and values. The
current implementation accepts two or more Var or InstanceVar targets and
either one RHS value or one RHS value per target. It preserves each target's
distinct tag and list position; other target kinds remain outside this closed
slice. The v11 projection and v3 record envelope were unchanged in the prior
measured runs. WholeAST-331
matched all three mixed-target rows and had no comparable mismatch. WholeAST-340
added postfix-control fixtures; eight matched and the receiver-call-arguments
row was incomparable because that projection was unsupported in v11.
Pin normalization reads
Crystal::MultiAssign targets and values directly. Candidate normalization reads
only the SyntaxNodeKind::MultiAssign node and its source-owned
target-count/operator layout; it does not reinterpret an ordinary Assign. The
candidate validates the target count, exact one-byte equals-token span inside
the node span, and one-or-matched value arity before slicing the flat children
into target and value lists. The parser's
authenticated tree and source-association checks remain responsible for
source comma ownership. No source spans are emitted in the normalized node.

The first 27 multi-assignment fixtures cover root assignment, direct and
private method hosts, two- and three-target forms, duplicate targets, one-RHS and matched-RHS
forms, later reads, nested scalar RHS assignments, call argument commas,
multiline and semicolon boundaries, and Pin syntax-error controls for
RHS-before-binding and surplus values. Their Pin statuses are descriptive
fixture metadata; comparison outcomes are computed from the saved whole-root
records. Rows 28–33 were appended after the 275-fixture run: one plain
outer-postfix control and five grouped-postfix composition cases. Their
outcomes were measured in the subsequent 281-row gate. The raw Pin evidence and
independent graph audit are retained under
/opt/mldata_ssd/adamas-v2/multi-target-assignment-raw-retention-20261022-01/free-def-host-release-20261022-01/pin-run-root/whole-ast-diff-qai9dzik
(root-audit SHA-256
b83aa446e633ce1f6d070135802e19ad01b849d4fc736c1b06fbab39caf4fe8d).
The 331-row corpus included 37 multi-assignment fixtures, including the
mixed-target additions. Rows 38–46 add
postfix `if`/`unless` cases covering root and method hosts, mixed targets,
grouped RHS, binding order, nested prefix-control bodies, and a transfer-valued
RHS whose consumed close precedes the postfix marker. Rows 38–44 and 46 matched;
row 45 was incomparable because both v11 probes refused receiver-call-arguments
projection. The complete 340-row result preserved the prior 331 result records
and raw Pin/candidate prefixes.
This syntax-tree projection makes no runtime-order or semantic claim.

The historical v12 projection kept the v3 record envelope and the exact first
340 fixture rows and source bytes, then appends 24 Pin-derived receiver-command
fixtures and two measured transfer-tail fixtures, for 366 rows total. The
transfer-tail rows cover `receiver.foo 1 + break(2) do ... end` and
`consume 1 + break(2) do ... end`; both Pin trees assign the `do` block to the
outer receiver/implicit call. Their normalized results remain incomparable
because nested binary `+` / Operator calls are outside this projection. This
projection exclusion does not contradict the separate raw Pin and frontend
tests for block ownership. `receiver_parenthesized` retains an
ordered zero-or-more argument list as well as its receiver;
`receiver_command_arguments` represents a receiver call with one or more
command-style arguments. Both forms keep the receiver separate from ordered
arguments and preserve a block on the call that owns it. A receiver call with
no arguments remains the distinct `receiver` form. The Pin normalizer emits
the new command form only when the raw selector bytes match an ordinary
identifier token and source geometry authenticates one dot between receiver
and selector. Crystal identifier spelling, including terminal `?` or `!`, is
checked independently by the comparator; dotted keyword selectors remain
eligible. Operator selectors such as `receiver.wait - 1` stay outside this
projection. Reserved index names, named-argument calls, and other unselected
call shapes remain outside this extension. Offline tests pin the 340-row
prefix, all 24 receiver-command fixtures, and both transfer-tail fixtures with
exact source bytes, hashes, statuses, and roles. The initial v12 WholeAST
attempt exposed an operator-selector misclassification; the corrected
normalizer and actual Unicode Pin regression were measured before the transfer-
tail extension. WholeAST-366 is a post-run documentation update: it consumed
the prior contract bytes (SHA-256
`71de4026b0735ce2f65d9ef7fe383cc6f2fa02b9a17aa5398fb9a5062063e03b`), not this
updated file. Its eight-stage result classified 366 rows as 283 match, 45
both-refused, 36 incomparable, two unsupported gaps, and zero AST shape
mismatches (controlled exit 1); 108 Python tests ran. All 364 earlier result
rows were preserved and the independent comparator replay matched byte-for-byte.
The two transfer-tail rows remain incomparable because nested binary operator
calls are outside the v12 projection, not because of an observed block-
ownership mismatch. The [receipt](</opt/mldata_ssd/adamas-v2/receiver-command-wholeast-366-20261023-01/whole-ast-diff-785b4mwc/receipt.json>)
(SHA-256 `c4e1e9b880f65312233e86de5cf004745cb4f7e94a11db3854af1171951cf9fd`)
and [root audit](</opt/mldata_ssd/adamas-v2/receiver-command-root-close-20261023-01/root-final-wholeast366-audit.json>)
(SHA-256 `d9ddd502924d30a5d0a50eeb3d09c6cd28cb5b0da3634e67485dfc8473db2596`)
are the evidence for these results.

The current v13 projection keeps the v3 record envelope and exact 366-row
fixture prefix, then appends 19 PointerOf fixtures for 385 total. Its closed
PointerOf value has exactly `{tag: "pointer_of", expression: <normalized
operand>}` and carries no source spans or source-authentication claim. The new
rows classify as 13 matches, two `both_refused_distinctly` rows, two
incomparable rows (`pointerof-05-root-constant-path-heldout` because Path
normalization is outside the projection, and `pointerof-09-typed-proc-body`
because ProcLiteral normalization is outside it), and two `unsupported_gap`
rows where the candidate returns `Unsupported`:
`pointerof-13-command-brace-heldout` and
`pointerof-18-grouped-self-heldout`. Across all 385 rows, the measured result
is 296 matches, 47 both-refused, 38 incomparable, four unsupported gaps, and
zero AST shape mismatches; the run returned controlled exit 1 because not all
rows matched. The 112 offline Python tests passed. Root's audit rehashed all
218 source inputs plus all declared tool/fixture inputs, all 16 streams, and
all row/source identities; its independent replay was byte-identical and the
old 366 result rows were exact. Its adversarial check changed the direct-
assignment operand literal from `1` to `2` in the normalized candidate
record, without changing fixture bytes or identity, and produced exactly one
mismatch at `$.value.expression.value.text`; the other 384 rows were unchanged.
`pointerof(local : Int32)` is a held-out Pin-valid TypeDeclaration that the
candidate rejects with `ExpectedRightParen` on the colon at `[16,17)`, while
expecting `)`. It is a candidate coverage gap, not a Crystal syntax error.
`typeof`, `sizeof`, `alignof`, and unbound compound assignment also remain
outside this roster. The 385-row run consumed the prior
contract bytes with SHA-256
`399bb7ac75a7da228dabde3df876aafa9c8ba596e8a57c0baa898656e8ca1f43` from
[`wholeast-contract-pre-final-docs.md`](</opt/mldata_ssd/adamas-v2/pointerof-root-close-20261023-01/wholeast-contract-pre-final-docs.md>);
this v13 result prose was added after that run. See the [WholeAST-385
receipt](</Volumes/Nata's Data/MLData/adamas-v2/pointerof-wholeast-385-20261023-01/whole-ast-diff-p__g2k97/receipt.json>)
(SHA-256 `ffda96979407c16cdc61e3750921a810795eb051b2c50b744505a69e6b9eae8a`)
and [independent root audit](</opt/mldata_ssd/adamas-v2/pointerof-root-close-20261023-01/root-final-wholeast385-audit-01.json>)
(SHA-256 `2acf1d627b0006e8a694996cfc83dee4a8f1c93fb9de367d39f5625b979f3bf1`).

The `array_literal` projection has exactly `tag`, ordered `elements`, and
nullable `element_type` fields. `element_type` is either null or a simple
`type_path`; qualified ordinary `Path` names retain their segments, while a
named `ArrayLiteral` and recursive non-Path type forms remain unsupported.
Empty arrays require a non-null element type, while nonempty untyped arrays use
null. Pin normalization reads `Crystal::ArrayLiteral` elements and the
optional type directly. Candidate normalization accepts only the authenticated
empty typed or nonempty untyped array syntax node and validates the exact
fields, ordered children, and empty-array/type constraint; it does not
reinterpret another node kind as an array.

The 19 array-value fixtures cover empty typed and nonempty untyped roots,
logical operand order, grouped member and index receivers, index arguments,
call-block bodies, ternary arms, and grouped range endpoints. Arithmetic,
`!`, and StaticArray-type fixtures are controls: they remain outside the
normalized grammar, and the StaticArray case remains an explicit projection
gap. Bare empty arrays and a direct postfix-size form are parser-error controls;
nonempty typed arrays remain a candidate parser-coverage gap. These records do
not imply support for those excluded forms.

The earlier four call-block fixtures in the 225-row prefix cover a root `if`
body, an assigned `each` call, and direct-parenthesized calls followed by
`do`. The current 17-row extension covers root, condition, boolean, and case
composition with brace and do blocks; command calls; nested blocks; and the
zero- and two-positional-argument direct-brace cases. Ordered arguments and
the `parenthesized_direct` form must remain distinguishable. The two named
argument rows and indexed-assignment row remain coverage gaps; no named
argument or index-write projection is added here.

The 23 appended index-argument fixtures cover ordered zero-or-more positional
arguments, nested-call comma ownership, a range as one argument, comma
newlines and comments, trailing and doubled commas, empty brackets, grouped
receivers and arguments, safe-index examples, and a newline-before-comma
syntax-error control. The `memory.write(bytes[cursor,width])` fixture was a coverage gap in the v11
projection because receiver-call arguments were outside both probes' closed
member projection. WholeAST-364 makes this historical row comparable and
matching; it is one measured advance from incomparable to match. Nested comma
ownership remains covered by the direct-call control.
The v10 index-read forms remain distinct: `index_read` requires the exact `[]` name;
`index_read_safe` requires the distinct `[]?` name. Both retain a non-null
receiver, ordered arguments, and a null block. These two names are reserved
under all non-index call forms, and index writes remain outside this
projection. The integrated run measured compact `bytes[]?` as a Pin syntax
error, while whitespace-, newline-, and comment-separated empty safe-index
forms parsed and matched. Explicit `.[]` and `.[]()` calls parsed in Pin but
remain reserved-name projection gaps because the candidate rejects them. The
newline-before-comma control was a Pin syntax error and candidate rejection.

Method definitions retain an optional visibility field only when the parsed
tree contains an explicit private or protected wrapper around a method.
Ordinary public definitions retain their prior shape with no visibility field.
Comparator tests ensure that removing or changing this field changes the
normalized root, so a wrapper cannot be flattened without preserving its
measured visibility.

The historical v10 integrated run over the then-current 248-row corpus used a
frozen working-tree input map whose observed Git HEAD was
`2be35f3d02277da3e3f9673f30aa6661a43e95e6`.
The run returned controlled exit 1 with 194 matches, 29 distinct refusals, 23
incomparables, and 2 unsupported gaps. Of the 23 appended index fixtures, 17
matched, 3 were refused distinctly, and 3 were incomparable; no comparable AST
mismatches were reported. All 177 previously matched candidate records and
the 225-row Pin output prefix were preserved exactly. Receipt:
`/opt/mldata_ssd/adamas-v2/common-index-arguments-248/whole-ast-final-01/whole-ast-diff-hgaz_3ur/receipt.json`
(SHA-256 `b60013334af847b2aff29ababffcb127c775154b57c8e1e7cbb37b11e6edd215`).
The contract bytes used by that run had SHA-256
`30fa1cf63ee457a35d3d0618af719c6a0c1c7f280e0db7e99289ca74166c18d8`; the
current contract contains post-run prose updates describing the measured
results and the observed working-tree HEAD. At that point, the v11 probes and 27
multi-assignment fixtures were added after that run. A later 275-fixture
run measured those fixtures. Six rows (28–33) were appended afterward: one
plain outer-postfix control and five grouped-postfix composition cases. They
were measured in the subsequent 281-row gate. These historical results
describe only the earlier 248-row corpus.
The earlier v7 projection and audited 166-row report remain historical
evidence for their then-current corpus. These scoped results do not establish
general Crystal grammar equivalence or runtime semantics.

Exit codes:

- 0: all 385 fixtures have the match outcome.
- 1: records are valid, but at least one fixture differs, is unsupported, is
  rejected, or is incomparable.
- 2: input, record, tool, process, cleanup, or integrity failure.

The runner takes a fresh hash snapshot of repository src/ and bin/ Crystal
files and all declared tools and fixture inputs before and after the run. Any
change during execution forces exit 2. It does not claim a specific Git tree
for uncommitted source; the observed HEAD and actual source hashes are recorded.

## Checks and limits

`test_compare_normalized_ast.py` exercises the strict offline record and
projection contract, including malformed root placement, orphan `when`, row
ordering, source tampering, string-piece order/coalescing, range endpoint and
exclusivity shape, ordered boolean children, ternary identity, selected call
forms, distinct instance-variable receiver identity in full enclosing roots,
whole-root string folding, handler definition/body wrappers, clause order,
type paths, binders, assignment sides, prefix-loop polarity and children,
transfer kind/value/order, method and function parameter signatures, malformed
projection shapes, and mismatch classification. It preserves the original
122-row manifest prefix and the 149-row prefix before the common-definition
extension, checks the exact four separator fixture hashes in the original
prefix, authenticates all 27 prefix-loop and 17 common-definition fixture bytes and
roles, checks all 46 multi-assignment fixture bytes and roles, and
checks the array-value-era 202-row prefix and its 19 fixture bytes and roles,
then checks the current 221-row prefix plus four call-block fixture bytes and
roles, and the 225-row prefix plus all 23 index-argument
fixture bytes, roles, statuses, and hashes. Comparator tests cover ordered
zero-to-many index arguments, distinct safe/ordinary forms, reserved names,
receiver and block requirements, nested commas, and scalar-write exclusion.
Offline Python tests also reject malformed array field sets, invalid element
types, empty untyped arrays, and reordered array children.
The 281-row fixture prefix and the 24 appended Break/Next rows have exact
ordered-roster and source-byte assertions; fixture metadata does not establish
their integrated comparison outcomes. The CallWithBlock assertion preserves
the complete 305-row prefix by canonical row digest and checks all 17 appended
IDs, paths, parser-status declarations, roles, lengths, and source hashes.
The WholeAST-331 gate preserves the 328-row prior result set and matches all
three mixed-target rows. The WholeAST-340 v11 gate preserves all 331 prior
result records and raw prefixes; eight of nine appended rows matched and one
was incomparable because receiver-call-arguments projection was refused. The
v12 receiver-command tests pin the prior 340-row prefix, all 24 receiver-
command rows, and both transfer-tail rows. Historically, WholeAST-366
classified its rows as 283 match, 45 both-refused, 36 incomparable, two
unsupported gaps, and zero AST shape mismatches (controlled exit 1); all 364
prior result rows were preserved. The two appended rows were incomparable
because nested binary operator calls were outside v12. In v13, offline tests
pin that complete 366-row prefix and all 19 appended PointerOf fixture bytes,
hashes, statuses, and roles. WholeAST-385 classified the integrated rows as
296 match, 47 both-refused, 38 incomparable, four unsupported gaps, and zero
AST shape mismatches (controlled exit 1). The direct-assignment adversary
changes one operand literal and detects exactly one mismatch while preserving
the other 384 rows. These remain bounded normalized-shape comparisons, not
full Pin/candidate parity.
`test_runner_policy.py` checks exit-code consistency, fixture order, the
allowlisted child environment, and persistence of failed-stage evidence. Both
test files use the Python standard library only.

A match establishes parity only for these fixture bytes, the pinned Pin
authority, the candidate source snapshot, and the fields retained by this
projection. It does not establish general Crystal grammar equivalence,
source-edge authenticity beyond what the candidate parser itself validates,
semantic correctness, lowering support, native or wire compatibility, or
bootstrap correctness.
