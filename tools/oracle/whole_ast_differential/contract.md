# Whole-root normalized-AST differential

This tool rebuilds two small probes from the current repository source, parses
the same frozen 174-fixture corpus with pinned Crystal and Adamas v2, then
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

The v7 normalized projection covers the original control-flow and string
corpus, measured range-expression trees, exception-handler fixtures,
call-block boundary/family/separator fixtures, and the appended prefix-loop
corpus, plus the common-definition fixtures. The 27 added loop fixtures
comprise 18 mapped candidates, six Pin syntax-error controls, and three
explicit projection gaps. The normalized AST intentionally omits source spans
and locations; source-shape checks cover those separately. Contextual-name
comparison preserves spelling and AST roles but does not validate name-span
ownership, which remains covered by frontend tests and does not participate in
normalized equality.
`range_literal` preserves the
ordered left and right endpoints, explicit `nop` endpoints, and the inclusive
or exclusive operator flag. `and` and `or` preserve operand order. `if` carries
a required `ternary` flag so a ternary node remains distinct from a regular
conditional. The selected call forms are bare implicit calls, direct
parenthesized calls, no-argument receiver calls, one-index reads, and
implicit-argument command calls with ordered positional arguments, either
without a block or attached to a do block; all retained arguments and receivers
are recursively projected. Every call has a required `block`
field, either `null` or an ordered payload with simple distinct parameter
names and a normalized body. Pin maps only the owning `Crystal::Call.block`,
checks the block's call association, and refuses splat/unpack metadata. The
candidate maps an exact `CallWithBlock[Call, Block]` wrapper into that same call
record while retaining enclosing class, method, and root wrappers. Empty block
bodies normalize to `nop`, single statements directly, and multiple statements
to ordered `seq` nodes. Braces and do blocks share this body and header
normalization. A no-block command call requires at least one positional
argument and no receiver; named arguments remain outside the projection.
Block-attached command calls are admitted only through the do-block route.
Global, expansion, block-argument, nonpublic-visibility, and
receiver-argument calls remain outside the projection. Pin calls and candidate
variables remain distinct, including inside interpolation.

Simple Pin `Crystal::InstanceVar` and candidate
`SyntaxNodeKind::InstanceVariable` nodes map to the distinct `instance_var`
leaf with their exact `@name`. They remain distinct from local `var` nodes and
are retained recursively, including as call receivers, so dropping or changing
a receiver changes the enclosing normalized root. The candidate also checks
that the retained name matches the exact source span. `ReadInstanceVar` remains
outside the projection.

Handler roots preserve class or typed-function definition wrappers, names and
the projected signature data. Method signatures retain ordered simple
parameter names, optional Path type restrictions, and an optional Path return
type. Typed function signatures retain ordered simple parameters with required
Path type restrictions and a required Path return type. Defaults, aliases,
generic types, modifiers, receivers, and unsupported signature metadata remain
outside the projection. Handler nodes preserve explicit
versus implicit form, the protected body, ordered rescue arms, ordered Path
type segments and absolute-path flag, optional binder, and optional else and
ensure bodies. The class-member fixture also retains both sides of ordinary
assignments. Other member kinds and unsupported assignment forms remain
outside this projection. Handler wrappers and source spans are intentionally
omitted; a match therefore does not establish delimiter-span or full AST
equivalence.

`prefix_loop` preserves `while` versus `until` polarity and recursively retains
the ordered condition and body. Empty bodies normalize as `nop`, and
multi-statement bodies remain ordered `seq` nodes. `control_transfer`
preserves `return`, `break`, or `next` and its optional value, including the
order and payload of grouped values. These tags do not assert runtime transfer
semantics or authorization across block/proc boundaries.

Adjacent interpolation text and interpolated string-literal expressions
coalesce; if every piece is text, the whole normalized value is a `string`,
otherwise it is `interpolated`. Spans and other metadata omitted by the
projection are not compared. The range corpus includes the original 20 cases,
24 measured trivia/context cases, and a direct interpolated-string root with
string-text and comment decoys. Horizontal spaces and tabs, comments,
newlines, semicolons, call/index/group contexts, signed endpoints, grouped
member access, interpolation, and same-line `else`/`then` range terminators
are represented by exact vendored bytes.

Fixture roles currently identify the original 17 common controls, 49 original
admitted candidates, six original projection-gap rows, 15 measured handler
AST cases, four measured Pin syntax-error controls, one added compositional
handler candidate, 26 call-block AST candidates, and four call-block
syntax-error controls, followed by the 27 prefix-loop rows and 17
common-definition rows. The call-block additions comprise 13 boundary
fixtures, 13 family fixtures, and four separator fixtures. The definition
extension contains nine intended mapped candidates, four Pin syntax-error
controls, and four AST projection gaps. Its first 13 exact byte sources were
captured in `/opt/mldata_ssd/adamas-v2/common-definition-pin-20261022-01`
(receipt `657101ffcb808bfde44b301c114af2501ca5b0fd98a3d19e7c60608c449fbd16`,
raw output `43785301d452f672dd11c6cef6180ca33185c1daca0a1afd9d0909e044d4a9a1`,
root audit `4dea2bd8ade0c2b1e2f1f8e22326d9daa7eb1a3655c053d61c921306aad201f0`).
The four additional parameter-count/empty-parameter controls were captured in
`/opt/mldata_ssd/adamas-v2/common-definition-controls-20261022-01` (receipt
`6e608709d8d6cfc8b4fd8b6ae7c6a29c7246fab9a948498751773b69681d7b09`, raw
output `0aefca322607c8ed8e4695f8107b43eae064a1106ab41084e22d349d0e5eb866`,
root audit `cca30feace60c713ab5b9c24d959f20b554bad8f664c2d1dbe5feb50eae68045`).
Pin observed nine ASTs and four syntax errors in the first packet, and four ASTs
in the controls packet. The five original mapped forms and four parameter
controls are intended comparisons; defaults and explicit-self forms remain
projection gaps. In the audited 166-fixture run, fixture roles remained
descriptive and did not determine outcomes. The 17 new rows yielded four
`match`, nine `incomparable`, and four `both_refused_distinctly`: four of nine
`admitted_match_candidate` rows matched and five were incomparable; all four
coverage-gap rows were incomparable; all four Pin syntax-error controls were
refused by both parsers (Pin reported `syntax_error`; the candidate reported
`unsupported` on three and `rejected` on one).

The five intended-match incomparables are the four typed/untyped root/nominal
addition forms and the three-required-parameter root control. Pin parsed each
but projection rejected receiver-call arguments; candidate parsing completed
but projection rejected `CallForm::Operator`. Incomparable records contain no
normalized payload or raw AST, so these are mapping gaps, not comparable AST
mismatches. Candidate parsing reports `unsupported` for root default/self;
nominal default/self report `complete` but fail projection. No nominal addition
row produced a normalized tree,
so this run establishes no comparable nominal-header equality.

The audited corpus yielded 129 `match`, 20 `both_refused_distinctly`, 16
`incomparable`, and one `unsupported_gap`, with zero comparable mismatches. All
149 prior rows retained baseline outcomes (125 match, 16 distinct refusals,
seven incomparable, one gap; see
`/opt/mldata_ssd/adamas-v2/whole-ast-diff-khx95jbv/receipt.json`). The gate
completed eight stages, including 67 Python self-tests, and returned exit `1`
for nonmatching rows, including the retained unsupported gap. Receipt:
`/Volumes/Nata's Data/MLData/adamas-v2/whole-ast-diff-me0z4dgc/receipt.json`
(SHA-256 `8a5c54fa8fb3fa43a63ff2bacc218c4d16667542b2796db0d626255cb222a08f`);
root audit:
`/Volumes/Nata's Data/MLData/adamas-v2/whole-ast-diff-me0z4dgc/root-audit.json`
(SHA-256 `3718652951286d6e205acb95fe7ac79a74c667b89c251c623a8e05f08e0a9cf5`).
The audit confirmed identical snapshots of 207 Crystal source files and 184
tool inputs, exact comparison replay, and equality of all 129 normalized match
payloads; runtime cleanup removed the private build runtime. Process-table and
open-file checks were point-in-time only; no PGIDs are serialized, so no
historical process-group claim follows. The separate 3,104-test fullspec result
is outside this gate. This prose postdates the run: its receipt records prior
contract hash `b356e1f1b62d4f4018dde618583f203c2f8dd881362397e8a7022d033ffdd01c`;
the gate was not rerun with this update. The
`Assign` node is projected with both target and value, preserving both sides
of the assignment in the enclosing root. The remaining known projection limits
include Unicode and decimal-number cases, signed endpoints, and hash roots.
The two four-dot cases, four malformed handler fixtures, and four malformed
call-block controls are measured Pin syntax errors and remain common controls.
The call-block syntax-error controls must be classified as
`both_refused_distinctly` when both parsers refuse them; parser diagnostic
categories are not required to match. The comparator does not pre-write
expected candidate outcomes. Pin parser syntax errors, candidate `unsupported`,
`rejected`, and `budgetexceeded`, and either side's `incomparable` projection
remain distinct outcomes.

The current corpus appends eight whole-root contextual-keyword fixtures to the
audited 166-row prefix. They cover the 57 Pin-accepted keyword method names at
root and in a nominal class, the 20 Pin-accepted keyword parameter headers in
those two hosts, one explicitly typed `type` parameter in each host, and seven
ordinary contextual root names in bare, direct-call, and command-call roles,
plus bound/unbound `type` and local assignment/read forms. Definition-parameter
normalization admits only the measured
20-name role set in addition to the prior ordinary identifier subset. The
block-parameter helper retains its previous keyword rejection. The bound and
unbound `type` controls preserve the distinct `Var` and `Call` shapes; no
normalizer rule equates them. Candidate outcomes remain determined by the
saved whole-root records, not the manifest role labels.

Exit codes:

- `0`: all 174 fixtures have the `match` outcome.
- `1`: records are valid, but at least one fixture differs, is unsupported, is
  rejected, or is incomparable.
- `2`: input, record, tool, process, cleanup, or integrity failure.

The runner takes a fresh hash snapshot of repository `src/` and `bin/` Crystal
files and all declared tools and fixture inputs before and after the run. Any
change during execution forces exit `2`. It does not claim a specific Git tree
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
prefix, and authenticates all 27 prefix-loop and 17 common-definition fixture
bytes and roles.
`test_runner_policy.py` checks exit-code consistency, fixture order, the
allowlisted child environment, and persistence of failed-stage evidence. Both
test files use the Python standard library only.

A match establishes parity only for these fixture bytes, the pinned Pin
authority, the candidate source snapshot, and the fields retained by this
projection. It does not establish general Crystal grammar equivalence,
source-edge authenticity beyond what the candidate parser itself validates,
semantic correctness, lowering support, native or wire compatibility, or
bootstrap correctness.
