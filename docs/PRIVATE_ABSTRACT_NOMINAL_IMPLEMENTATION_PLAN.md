# Visibility-wrapped abstract nominal declarations — implementation plan

**Status: VERIFIED for bounded syntax and selected projection.** The fresh
28-row candidate capture reports 18 Complete, 9 Unsupported, and 1 Rejected;
the public checker matches all 18 selected Pin trees (75 Pin nodes / 107 raw
candidate references) and passes 26 integrated falsifiers. Focused, native
fail-closed, exact-format, and source-status evidence is recorded below. The
Adamas v2 public-roster child produced 883/0/0/0, but its wrapper exited 1 with
`UNEXPECTED_COUNTS` against a stale 885 expectation; this is not a passing
exact-count wrapper gate. Full Crystal/stdlib compatibility and bootstrap
remain the repository goal.

## Ownership and rollback

Production ownership is limited to:

- `src/adamas_v2/frontend/nominal_declaration_parser.cr`
- `src/adamas_v2/frontend/syntax_node_declaration_validator.cr`

Change `src/adamas_v2/frontend/parse_session.cr` only if a narrow trivia
helper is needed. Change `src/adamas_v2/frontend/syntax_tree_validator.cr`
only if the ownership proof cannot be enforced by the declaration validator.
Do not widen ordinary visibility wrappers or introduce a new node or general
modifier grammar.

Test and projection ownership:

- `spec/frontend/nominal_declarations_spec.cr`
- `spec/frontend/fixtures/private_abstract_nominal_pin_ast_v1.json`
- `spec/frontend/check_private_abstract_nominal_projection.py`
- `tools/candidate/private_abstract_nominal_pin_normalizer.py`
- `spec/native/source_span_guard_spec.cr`
- `docs/PRIVATE_ABSTRACT_NOMINAL_SDD.md`
- `docs/PRIVATE_ABSTRACT_NOMINAL_IMPLEMENTATION_PLAN.md`

Revert only these feature-owned paths if the DoD fails. Preserve the Pin
baseline captures and raw streams unchanged. Every post-change candidate run
must use a fresh label, the exact current-source manifest, a private bounded
environment, and a no-clobber output directory. The pre-change v4 and direct
gap candidate results are historical baselines, never post-change evidence.

## Frozen Pin input

The combined fixture has 28 rows, 22 Pin AST selectors, 21 selected accepted
ASTs (89 nodes), and 18 exact projection pairs (75 Pin nodes). Its SHA-256 is
`c8c6cd56f8f62f25c46600046896c2b9b029996e4599d05d2b21c4f3f08da0db`.
The 18 pairs comprise the original wrapped/direct rows and the eight Pin03
companion trees. Candidate capture
`candidate-green-v1/runs/private-abstract-nominal-candidate28-20261005-01`
has record SHA-256
`f9187088e89a72016e09945223995dc6788acbe4177fda4a59ba5070c3f468ba` and
result/stdout SHA-256
`e78d0c95c394a4e4403bd5a048fce01fd7d941fabcec61e383876a76f4376dff`; it
reports 18 Complete, 9 Unsupported, and 1 Rejected. The public checker
`spec/frontend/check_private_abstract_nominal_projection.py` (SHA-256
`408d8e31a9326a9b2a51b2de32c021a4c4f911549ae1b8c947e97dd1ef167ccb`)
passed all 18 exact comparisons and 26 integrated falsifiers. The ten rows
without an exact pair comprise nine Unsupported rows and one Rejected row;
the resolver witness is a status-only Unsupported row.
Candidate classifications come from the candidate capture, not Pin status
inference.

The Pin evidence is immutable:

- v4 baseline: 12 Pin Accepted / 6 Pin Rejected; 11 selected accepted ASTs /
  49 nodes; historical candidate 2 Complete / 15 Unsupported / 1 Rejected.
  Record `c4ae02c0d6a0e9973753626e13fff56d958731572b0e4fc36e5633022cd633c8`,
  result `99e50f8aa3381537eabfb2a392175718e8aeacec37fd2f3f5fc4d3a2aa5fcaa8`.
- direct gap: three Pin Accepted three-node `ClassDef` trees; historical
  candidate Complete for same-line and tree-free UnsupportedSyntax for LF and
  comment-plus-LF. Record
  `e4bef92977b6ef1e1857508e97b7a448d81c0e2ab09e92536b4e27f381e329ca`,
  result `269292055c128257fab33bb46c76682d106c8b7b63438eaafffd659b83123e44`.
- companion Pin03: eight Pin Accepted trees / 34 nodes, covering CRLF,
  struct nesting, `Box(T)`, and superclass edges. Record
  `9ec5d66d33b9d2a633e530167115e95884c8ffd3a1382b9bb499faa4faeda547`,
  result `f15579f79e460b63542659f437937422905fbc534b8ad900546838a92f7db19b`.

Pin AST projection must preserve ClassDef abstract/struct/visibility flags,
type variable names and splat index, superclass, body, source locations, and
child order. For the measured generic rows, `type_vars` is `['T']` and
`splat_index` is null. Superclass rows order children as name, superclass,
body. Struct rows exercise nested declarations, not abstract struct syntax.

## Ordered work and DoD

1. **Keep parser admission within the measured contract — observed.** Admit one
   private/protected wrapper around one abstract class, with the measured
   direct forms. Visibility-to-abstract accepts only horizontal same-line
   trivia. Abstract-to-class accepts same-line, LF, complete-comment-plus-LF,
   and CRLF; semicolons and incomplete comments remain rejected. Preserve
   nested struct placement, generic parameters, and superclass children.
   Reject concatenated keywords and source-owner decoys. Publication remains
   all-or-nothing. Keep valid abstract struct/def forms guard-only Unsupported.
2. **Finish focused source-authentic tests — observed.** Cover all 18 selected rows and
   independent status guards; assert exact flags, spans, ordered type/name/
   superclass/body children, and visibility ownership. Attack forged flags,
   keyword boundaries, trivia separators, class-name anchors, end ownership,
   and malformed-input partial publication. The native checks must separately
   cover a fresh output path that fails closed without artifacts and a
   preexisting output path whose bytes survive `OutputExists`.
3. **Add an isolated projector — verified for the selected pairs.** Implement
   `private-abstract-nominal-projection-v1` in
   `tools/candidate/private_abstract_nominal_pin_normalizer.py`. Reuse the
   existing SourceSpan position/ref/body machinery and the
   `call-block-full-ast-v1` plus `generic-types-v2` fields. Validate source
   anchors and candidate refs before projecting generic parameters and the
   optional superclass in Pin child order. Keep the prior normalizer profiles
   unchanged and prove they still reject generic/superclass ClassDef trees.
4. **Freeze and run the exact-AST checker — passed.** Authenticate the fixture
   envelope, source bytes/digests, Pin lineage, unique selectors, counts, and
   current candidate result. Compare all 18 selected ASTs recursively with no
   dropped fields, spans, or child edges. Verify each status guard and the
   resolver diagnostic independently of Pin acceptance. Reject wrong profile,
   mixed selectors, stale source identity, altered AST fields, and forged
   generic/superclass edges.
5. **Run a fresh post-change capture — passed.** Bind the capture to current source
   hashes and a fresh source manifest; do not reuse a spent pre-change wrapper
   or candidate result. A selected tree mismatch, unmeasured admission, status
   drift, or partial tree publication stops the slice.
6. **Run focused, native, format, public-spec, and source-status gates — observed with count reconciliation.** Use
   the pinned Crystal 1.21.1 binary. Run the nominal declaration spec, the
   exact-AST checker, the native source-span guard, format-check the exact
   changed Crystal files, and run the frozen Adamas v2 public-spec roster.
   Finish with a fresh source-status capture and report every observed status.
   That roster is not all upstream Crystal specs, and a status capture is not
   whole-source AST parity.

The executed projection DoD command at captured precommit state was:

```sh
/opt/homebrew/Caskroom/miniconda/base/bin/python3.12 -I -B spec/frontend/check_private_abstract_nominal_projection.py
```

The checker uses the immutable capture manifest by default. After the atomic
commit changes HEAD/worktree identity, refresh a current manifest and qualify
that same evidence with the only supported option:

```sh
/opt/homebrew/Caskroom/miniconda/base/bin/python3.12 -I -B spec/frontend/check_private_abstract_nominal_projection.py \
  --current-source-manifest <fresh-current-source-manifest.json>
```

This postcommit command is the refresh procedure, not a result claimed here.
The pinned Crystal commands used for the parser, native, and format gates are
recorded by their capture records; no speculative checker flags are supported.

Observed precommit gates: focused nominal specs 40/0/0/0; native source-span
guards 37/0/0/0; exact four-file format check passed. The 61-source status
capture bound to HEAD `801b07701f6c432608e0f7c8c5d7417f710bfc33` reports Pin 61 Accepted and candidate 7 Complete / 54 Unsupported /
0 Rejected. The full 48-spec child completed 883/0/0/0, but its wrapper
exited 1, expected 885, and recorded `UNEXPECTED_COUNTS` (record SHA-256
`cf4405401ee3f66bf713a1290f013c84c87883cfb2bb2460f05014dc96f12809`). The
count was reconciled from the source roster: 865 prior examples plus 18 new;
the nominal spec moved 23→40, native guard 36→37, and the other 46 files were
unchanged. Treat the child output as an observed run, not a passing wrapper
gate. The exact-AST checker passed all 18 recursive Pin comparisons. The source
status capture and selected projection remain distinct: the former reports
statuses only and does not establish full-source parity. Do not describe the
Adamas roster as the complete upstream suite or claim stdlib compatibility
from it.

## Stop condition

Reopen this scoped claim if a separator outside the measured set is admitted,
a source-authentication falsifier passes, a guard changes status, partial
trees are published, a selected AST differs, or native compilation emits an
artifact. This slice does not implement abstract-class semantics,
runtime behavior, complete Crystal compatibility, stdlib support, or
bootstrap.
