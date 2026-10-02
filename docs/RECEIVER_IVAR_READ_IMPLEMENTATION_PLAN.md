# Receiver-qualified instance-variable read implementation plan

**Status:** Scoped Phase 2 syntax implementation verified; independent root
review found no blocking issue. Full Crystal compatibility and S0→S1→S2→S3
remain open.

## Phase 1: design and measured RED

**Ownership:**

- `.gitignore`: allowlist the two receiver-read docs only.
- `docs/RECEIVER_IVAR_READ_SDD.md` and this plan.
- `spec/frontend/fixtures/parser_source_span_receiver_ivar/read_and_chain.json`.
- focused additions to `spec/frontend/source_span_parser_spec.cr`.
- ignored probe, runner records, and logs under
  `.cache/oracle/verification/receiver-ivar-read/`.

**DoD:** the SDD names the grammar boundary, ownership laws, falsifiers,
exclusions, and rollback; the pin probe records raw read AST shape and actual
guard outcomes under the existing pinned compiler; and a focused Crystal spec
fails specifically because the candidate result is not `Complete` with a
tree. The record binds actual argv, pin/compiler identity, fixture and probe
hashes before/after, bounded runner hash, timeout, output cap, and log hashes.
Use the existing ignored `call-attached-block/run_bounded.py` with its 120
second and 1 MiB ceilings, private cache, private `TMPDIR`, and fixed pin check.
Do not use the source-span comparator failure as a substitute for the
candidate assertion: its normalizer had no `ReadInstanceVar` projection at
Phase 1.

**Strongest Phase 1 failure:** pin rejects one of the supposed accepted
examples, the focused fixture misses the parser grammar route, or the
candidate's focused spec does not fail at the expected status assertion.
Repair the fixture/probe only; do not weaken assertions or alter production or
comparison tools to manufacture a RED.

**Measured Phase 1 evidence:** the accepted CRLF fixture is 152 bytes,
SHA-256 `291ee63c311ddf84c7a0aae6c2e0427579c9191755a345b027b2f9a84df47a03`;
its JSON SHA-256 is
`cd7ee2c38aba3374acca8f8cc8e2e0745e95ec34f48940d83f0f95611f9963e2`. The
pinned parser returned `Crystal::ClassDef` with four `Crystal::ReadInstanceVar`
nodes (`@café`, nested `@field.@next`, then `@field`), exact line/column spans,
and `==` plus `existing_method` calls retaining the read receiver. The tested
`receiver.@field = 1` input was rejected by the pin at `=` (line 3, column 21);
it is not a pin-valid write control. Pin-valid excluded controls include
`@_field`, `@Field`, and newline before/after the dot. At Phase 1, the
candidate returned tree-free `Unsupported` for underscore/newline-before-dot, and
tree-free `Rejected/UnexpectedToken` for uppercase/newline-after-dot and both
malformed controls. Phase 2 guarded `@Field` before append so its public result
is tree-free `Unsupported`, never a tree-validation exception.

The raw matrix invocation used the copied bounded runner with 120 s/1 MiB,
private cache/TMPDIR, unchanged pin SHA, and these inputs:

```sh
python3 .cache/oracle/verification/receiver-ivar-read/run_bounded.py \
  --label pin-candidate-typed-matrix-20261002 \
  --input .cache/oracle/verification/receiver-ivar-read/pin_cases_typed.json \
  --input .cache/oracle/verification/receiver-ivar-read/pin_receiver_ivar_probe.cr \
  --input spec/frontend/source_span_parser_spec.cr \
  --input src/adamas_v2/frontend/expression_parser.cr \
  --input src/adamas_v2/frontend/lex_scan_engine.cr \
  --input src/adamas_v2/frontend/syntax_source_layout.cr \
  -- .cache/oracle/crystal-73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/source/.build/crystal \
     run .cache/oracle/verification/receiver-ivar-read/pin_receiver_ivar_probe.cr \
     -- .cache/oracle/verification/receiver-ivar-read/pin_cases_typed.json
```

Its exit-0 record is
`.cache/oracle/verification/receiver-ivar-read/runs/pin-candidate-typed-matrix-20261002/record.json`
(SHA-256 `58fecfa6aee19f60065a6e08ef552c435b6075c9c85fd85f094ccd43528fc090`);
stdout SHA-256 `d96dd0994bc24ab1691b2d1ee73d4c1057a36842daec1e5be4d8b38b4097a5ae`,
stderr SHA-256 `7b0ef3189fcd86dcdd4fc70b3b9e8ef2a1c7117a541c53b17a3ad47d260d2743`.

The actual behavioral RED command argv was
`.cache/oracle/crystal-73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/source/.build/crystal spec spec/frontend/source_span_parser_spec.cr`.
It ran through the bounded runner with all 45 `src/**/*.cr` files,
`spec/spec_helper.cr`, the focused spec and fixture explicitly hash-bound, plus
the pin, manifests, and runner. It returned exit 1: 20 examples, exactly one
failure and zero errors/pending; the new expected-Complete assertion failed
with `expected a method name after '.'`. Record:
`.cache/oracle/verification/receiver-ivar-read/runs/receiver-ivar-red-bound-src45-20261002/record.json`
(SHA-256 `1ff90c508429130ffd8d5079a94f6b47601e46f3e5bd8ec66325d95af50904b1`);
stdout SHA-256 `88da3d1f980ad38b3bc37ca566735ad9bc83c364a1caaf3b6aa974c76921ced3`,
stderr SHA-256 `7b0ef3189fcd86dcdd4fc70b3b9e8ef2a1c7117a541c53b17a3ad47d260d2743`.
Inputs were stable and the pin SHA-256 before/after was
`a8dcc320d058107ee84f8504ce42d87d929e2a31ec7f7e41a08992079aaf4fe6`.

## Phase 2: implementation and review

Potential owned production/spec/adapter surface:

- `src/adamas_v2/frontend/expression_parser.cr`: branch on the existing
  `InstanceVariable` token after `Dot`, enforce the scanner/layout spelling
  intersection before append, create the read, and continue existing suffix
  parsing.
- `src/adamas_v2/frontend/syntax_node.cr`,
  `syntax_node_expression_validator.cr`,
  `syntax_node_shape_validator.cr`, and `syntax_source_layout.cr`: add the
  distinct node kind, exact child/name/dot/span validation, and admitted
  expression-child dispatch. The forged receiver test must include
  declaration/metadata kinds such as `PathSegment` or `NominalBody`.
- `tools/candidate/source_span_pin_normalizer.py`: add explicit
  `ReadInstanceVar` normalization and source-span evidence checks. Keep
  `tools/candidate/parser_slice_projection.cr` and
  `tools/candidate/compare_parser_slice.py` unchanged unless a demonstrated
  consumer need is reported to root and separately reviewed. The generic
  source-span wire serializer requires no kind-specific change.
- `spec/frontend/source_span_parser_spec.cr`: exact nested and method-suffix
  trees, multibyte/CRLF source spans, malformed controls, and tree-free
  excluded-form guards.
- `spec/native/source_span_guard_spec.cr`: direct `lower_roots` fail-closed
  read guard.
- `spec/semantic/nominal_index_spec.cr`: prove a method-body read leaves
  nominal contributions ordered and a conservative query `Unknown`.

The likely implementation failure is accidental admission of a token that
cannot pass source layout validation, or a forged non-expression child passing
the read-node validator. The source spelling check and validator counterexample
are the required guards. No lexer/cursor changes, token-kind changes, budget
changes, AST compatibility claims, scalar top-level grammar changes, or
semantic/runtime support are in scope.

**Phase 2 DoD:** source-span comparison matches read kind/name, ordered `obj`
receiver edge, nested read topology, UTF-8/CRLF byte spans, and pin locations;
forged `PathSegment`/`NominalBody` receivers and malformed name/child/span/dot,
comment, and metadata cases fail validation; valid-but-excluded and malformed
parser inputs remain tree-free; direct scalar lowering returns
`UnsupportedSyntax`, nil tree, and no native artifacts; nominal registrations
stay ordered, read does not add a declaration, and the conservative query
remains `Unknown`. Keep the SourceSpan125 profile unchanged.

Use the same bounded runner, private cache/TMPDIR, and explicit closure/spec/
fixture/adapter inputs for each command. The command argv and output hashes are
captured in per-run records. The decisive and preservation argv are:

```sh
python3 tools/candidate/compare_parser_slice.py \
  --fixture spec/frontend/fixtures/parser_source_span_receiver_ivar/read_and_chain.json \
  --candidate tools/candidate/source_span_candidate_wire.cr \
  --crystal .cache/oracle/crystal-73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/source/.build/crystal \
  --profile source-span

.cache/oracle/crystal-73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/source/.build/crystal \
  spec spec/frontend/source_span_parser_spec.cr \
  spec/native/source_span_guard_spec.cr \
  spec/semantic/nominal_index_spec.cr

.cache/oracle/crystal-73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/source/.build/crystal spec

python3 tools/candidate/compare_parser_slice.py \
  --fixture spec/frontend/fixtures/parser_source_span.json \
  --candidate tools/candidate/source_span_candidate_wire.cr \
  --crystal .cache/oracle/crystal-73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/source/.build/crystal \
  --profile source-span
```

Expected signals: the new fixture compares the complete raw pin projection;
targeted and full specs pass; the unchanged SourceSpan125 run still reports
125 normalized pin nodes; formatting, `git diff --check`, and a fresh
45-member source-closure capture pass without changing count or parser budgets.
The closure is a measured boundary, not a compatibility pass: it reports 1
candidate `Complete`, 1 `Rejected`, and 43 `Unsupported` whole-file results,
while the pin accepts all 45. The full S0→S1→S2→S3 and standard-library
compatibility gates remain separate.

### Phase 2 reproduction recipes

These are reproduction recipes, not historical command transcripts. Replace
each `-FRESH` suffix with a fresh safe label. The records below preserve the
actual expanded argv and before/after hashes. Bounded Crystal invocations use
the copied `run_bounded.py` above. Bind current production inputs from
`src/**/*.cr`; bind direct specs, fixtures, comparators, normalizers, and wire
adapters for the relevant command. The full-suite recipe also binds every
`spec/**/*.cr` input, including `spec_helper.cr`.

```sh
SRC_INPUTS=(${(z)$(python3 -c 'from pathlib import Path; print(" ".join(f"--input {p}" for p in sorted(Path("src").rglob("*.cr"))))')})
SPEC_INPUTS=(${(z)$(python3 -c 'from pathlib import Path; print(" ".join(f"--input {p}" for p in sorted(Path("spec").rglob("*.cr"))))')})
CRYSTAL=.cache/oracle/crystal-73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/source/.build/crystal

python3 .cache/oracle/verification/receiver-ivar-read/run_bounded.py \
  --label receiver-ivar-targeted-src45-FRESH $SRC_INPUTS \
  --input spec/spec_helper.cr \
  --input spec/frontend/source_span_parser_spec.cr \
  --input spec/native/source_span_guard_spec.cr \
  --input spec/semantic/nominal_index_spec.cr \
  --input spec/frontend/fixtures/parser_source_span_receiver_ivar/read_and_chain.json \
  -- crystal spec spec/frontend/source_span_parser_spec.cr \
     spec/native/source_span_guard_spec.cr spec/semantic/nominal_index_spec.cr

python3 .cache/oracle/verification/receiver-ivar-read/run_bounded.py \
  --label receiver-ivar-comparator-src45-FRESH $SRC_INPUTS \
  --input tools/candidate/compare_parser_slice.py \
  --input tools/candidate/source_span_pin_normalizer.py \
  --input tools/candidate/source_span_candidate_wire.cr \
  --input spec/frontend/fixtures/parser_source_span_receiver_ivar/read_and_chain.json \
  -- python3 tools/candidate/compare_parser_slice.py \
     --fixture spec/frontend/fixtures/parser_source_span_receiver_ivar/read_and_chain.json \
     --candidate tools/candidate/source_span_candidate_wire.cr \
     --crystal $CRYSTAL --profile source-span

python3 .cache/oracle/verification/receiver-ivar-read/run_bounded.py \
  --label receiver-ivar-full-spec-src45-specall-FRESH $SRC_INPUTS $SPEC_INPUTS \
  -- crystal spec

python3 .cache/oracle/verification/receiver-ivar-read/run_bounded.py \
  --label receiver-ivar-source-span125-src45-FRESH $SRC_INPUTS \
  --input tools/candidate/compare_parser_slice.py \
  --input tools/candidate/source_span_pin_normalizer.py \
  --input tools/candidate/source_span_candidate_wire.cr \
  --input spec/frontend/fixtures/parser_source_span.json \
  -- python3 tools/candidate/compare_parser_slice.py \
     --fixture spec/frontend/fixtures/parser_source_span.json \
     --candidate tools/candidate/source_span_candidate_wire.cr \
     --crystal $CRYSTAL --profile source-span

python3 tools/candidate/compare_source_closure.py --manifest-only \
  --output .cache/oracle/verification/bootstrap-source-inventory/receiver-ivar-phase2-20261002/source-closure-manifest.json
python3 tools/candidate/compare_source_closure.py \
  --manifest .cache/oracle/verification/bootstrap-source-inventory/receiver-ivar-phase2-20261002/source-closure-manifest.json \
  --run \
  --output .cache/oracle/verification/bootstrap-source-inventory/receiver-ivar-phase2-20261002/run

$CRYSTAL tool format --check \
  src/adamas_v2/frontend/expression_parser.cr \
  src/adamas_v2/frontend/syntax_node.cr \
  src/adamas_v2/frontend/syntax_node_expression_validator.cr \
  src/adamas_v2/frontend/syntax_node_shape_validator.cr \
  src/adamas_v2/frontend/syntax_source_layout.cr \
  spec/frontend/source_span_parser_spec.cr \
  spec/native/source_span_guard_spec.cr spec/semantic/nominal_index_spec.cr
git diff --check
```

Expected signals are zero exit with stable inputs for each bounded test and
comparison record; exact full-AST fixture equality; `125` normalized nodes for
the unchanged baseline; and an unchanged 45-member closure with the measured
candidate status counts above. The integration witness files themselves remain
whole-file `Unsupported` because they contain broader syntax outside this
slice. Formatter and diff checks are clean. These commands validate the
bounded frontend slice only, not complete Crystal compatibility or later
compiler stages.

### Phase 2 measured records

The records below preserve the actual expanded argv and hashes for the final
runs. Each bounded test/comparator record bound all 45 current `src/**/*.cr`
files and that command's direct inputs. Full record paths and SHA-256 values:

| Gate | Record and result |
|---|---|
| Parser, native, nominal targeted specs | `.cache/oracle/verification/receiver-ivar-read/runs/receiver-ivar-targeted-src45-20261002-final3/record.json` — `766c971c49598b6dc9e9cac12b51aafe11cfcf017d7ffd37af90a210ad2ca536`; exit 0, 52 examples, 0 failures/errors/pending. |
| Full spec suite | `.cache/oracle/verification/receiver-ivar-read/runs/receiver-ivar-full-spec-src45-specall-20261002/record.json` — `f8c2785c4b64b8bf20aca0048718956dbd463360e907b43025c85bd7180ec426`; exit 0, 253 examples, 0 failures/errors/pending. |
| Receiver-read full-AST comparator | `.cache/oracle/verification/receiver-ivar-read/runs/receiver-ivar-full-comparator-20261002-retry/record.json` — `5e147f3d6500660820ac4a528d10423213f7a175b7f4a4926085d0807fd75ecb`; exit 0, 16 pin nodes, 21 candidate refs, 0 shorthand. |
| Unchanged SourceSpan125 baseline | `.cache/oracle/verification/receiver-ivar-read/runs/receiver-ivar-source-span125-src45-20261002-retry1/record.json` — `419306c5ab396e74a46b8bb4b9ee1b16b04aff0b55cb6e1d4d29212a896cd78a`; exit 0, 125 pin nodes, 147 candidate refs, 2 shorthand-derived assignments. |
| Fresh 45-member closure | `.cache/oracle/verification/bootstrap-source-inventory/receiver-ivar-phase2-20261002/run/source-closure-result.json` — `f00ed2209d25affa9d0575f5e3813f724b49732d12125e6dc43ee276852f4cdd`; 45 members, 49 local and 7 external edges, 455,554 bytes; pin accepts all, candidate 1 Complete / 1 Rejected / 43 Unsupported. |
| Adversarial guard and comparator checks | `.cache/oracle/verification/receiver-ivar-adversary/REPORT.md` — `760d943237460b315d118b85c81f090506a34ba3a21fd567b750f4c54c929fb7`; ROBUST for tested syntax, validator, zero-width sensitivity, and pin-contract scope. |

The exact pinned `crystal tool format --check` invocation and `git diff
--check` both exited 0 with no output. The adversarial verdict does not extend
to full Crystal compatibility, native lowering support, or later bootstrap
stages.

## Rollback and exit

The parser, node validation, source-span projection, fixture/specs, consumer
guards, and receiver docs form one rollback unit; preserve the committed block
predecessor and frozen SourceSpan baselines. Ignored probes and records may be
retained as evidence. The remaining worker-owned files are these two receiver
docs; root owns any atomic local commit and durable inventory or evidence-packet
updates after final review.
