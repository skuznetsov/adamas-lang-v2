# Literal local production require-closure baseline

This baseline measures the files reached from `src/adamas_v2.cr` through the
repository's reviewed literal local `require` statements. It is exactly 40
production source files (430,552 bytes), with 44 local edges and 7 external
edges across five names. The inventory rejects ambiguous or non-literal
headers, path escapes, cycles, and unreviewed external requirements. It does
not implement Crystal require execution or semantic resolution, traverse the
standard-library closure, or claim the entire compiler dependency closure.

At HEAD `b97eda9a756dd055da122e2b9f716881cc7c750a`, the candidate completed one
file and classified 39 as Unsupported: 36 at the eager lexer gate and 3 at the
parser. The pin parsed all 40 files. The pin adapter records a node-kind count
and at most 32 preorder sample entries per file; this is diagnostic inventory,
not an AST comparison. Every file remains `parity_status=open` and
`full_projection_status=open`. In particular, this does not establish 40/40
candidate parser coverage, full Crystal or stdlib compatibility, or
S0–S3 bootstrap.

Two useful witnesses are the parser rejection of `src/adamas_v2.cr` at
`[61,68)` (`UnsupportedSyntax: nominal member form is outside the SourceSpan
slice`) and the eager-lexer rejection of the unchanged
`src/adamas_v2/frontend/source_revision.cr` at `[2594,2628)`
(`UnsupportedSyntax: source suffix is outside the parser slice`). Both have
`prefix_acceptance_inferred=false`. The only Complete candidate file is
`source_span.cr`; its candidate and pin node counts are not treated as parity.

From the repository root, verify the pin and reproduce into a fresh ignored
output directory under `.cache/oracle/verification/bootstrap-source-inventory`:

```sh
python3 scripts/prepare_oracle.py --verify
python3 tools/candidate/compare_source_closure.py --manifest-only \
  --output .cache/oracle/verification/bootstrap-source-inventory/replay-manifest.json
python3 tools/candidate/compare_source_closure.py --run \
  --manifest .cache/oracle/verification/bootstrap-source-inventory/replay-manifest.json \
  --output .cache/oracle/verification/bootstrap-source-inventory/replay-20261001-a
```

Use a new output directory for each replay.

The runner binds source and tool hashes before and after execution, uses the
pinned Crystal 1.21.1 binary, limits each adapter to 120 seconds and captured
output to 1 MiB, and preserves command/run records and stdout/stderr. The
successful run is
`.cache/oracle/verification/bootstrap-source-inventory/run-b97eda9a-full-20261001/source-closure-result.json`
(SHA-256 `955be8109c40a322d93b5683db9d997cedf6352aa4436b3d41d45044d2abc0bb`).
The manifest's canonical digest is
`e5b618ca968246306c5613ae591b3cfd5cb3f330bf0823038503dbd90807546c`; the
manifest file SHA-256 is
`682c83124c62b7344e92d8572804dde9e80849416747576baf61fc07fe83a906`. The
closure SHA-256 is
`ec40162ae6f7ff444cd7dc99e6acf5605a17dc0e2e8282748b4af67d836a0c2c`.

Before this successful run, two candidate adapter invocations exited 1 during
compilation (`File.read_bytes` is absent in the pin; then a JSON value was
wrapped with an incompatible helper). Their runner records are under
`run-d10-and-frozen-20261001` and `run-d10-and-frozen-20261001-02`; neither is
a parser result. An intermediate compile-only driver also failed before
invoking a child because it looked up `run_bounded` in the wrong module. The
subsequent pinned `build --no-codegen` candidate and pin checks both exited 0,
and the final b97 full run completed. These attempts remain separate in the
scratch captures and evidence packet.

The Python harness suite passed 23 tests, Python bytecode compilation passed,
and the pinned Crystal formatter check passed for both adapters. Refresh this
baseline when a reachable source file or require edge, adapter/harness, pin
compiler, or claim scope changes. The full Crystal 1.21.1 and `S0 → S1 → S2 →
S3` goal remains unchanged.
