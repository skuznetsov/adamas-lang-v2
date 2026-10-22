# Whole-root normalized-AST differential

This tool rebuilds two small probes from the current repository source, parses
the same frozen 25-fixture corpus with pinned Crystal and Adamas v2, then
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

The v2 normalized projection covers the original control-flow corpus plus
decoded string literals and ordered interpolation pieces. Adjacent text and
interpolated string-literal expressions coalesce; if every piece is text, the
whole normalized value is a `string`, otherwise it is `interpolated`. Bare
names keep their actual Pin/candidate call shape. Spans and other metadata
omitted by the projection are not compared. Pin parser syntax errors,
candidate `unsupported`, `rejected`, and `budgetexceeded`, and either side's
`incomparable` projection remain distinct outcomes. Fixture roles distinguish
the original common controls, nine string/interpolation match candidates, and
one Unicode-escape coverage-gap guard. The guard is expected to expose the
candidate's current Unicode-escape refusal; its observed outcome is not
pre-written into the comparator.

Exit codes:

- `0`: all 25 fixtures have the `match` outcome.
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
ordering, source tampering, string-piece order/coalescing, whole-root string
folding, and mismatch classification.
`test_runner_policy.py` checks exit-code consistency, fixture order, the
allowlisted child environment, and persistence of failed-stage evidence. Both
test files use the Python standard library only.

A match establishes parity only for these fixture bytes, the pinned Pin
authority, the candidate source snapshot, and the fields retained by this
projection. It does not establish general Crystal grammar equivalence,
source-edge authenticity beyond what the candidate parser itself validates,
semantic correctness, lowering support, native or wire compatibility, or
bootstrap correctness.
