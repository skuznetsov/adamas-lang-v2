# Adamas Language Evolution Implementation Plan

**Status.** P1 admits an opt-in `.adm` root. P2 implements scalar `in` and
`not in`.
P3 parses the shared single-selector predicate, the experimental all-of list,
and the experimental infix words `and` and `or`, with bounded closed-union
flow in HIR. G1 has an internal scalar implementation. G2 qualifies
explicit scalar binders through execution and nested Array and callback
restrictions through declaration inventory. G3 checks invariant restrictions
and closed class ancestry on typed HIR inputs. G4a checks scalar
compositions before concrete specialization. G4b resolves contextual
literals in the local HIR matcher. G4c infers unary callbacks and checks
synchronous use, scalar captures and local allocation obligations.
G4d checks direct nominal conformance and constrained declarations in HIR.
The experimental definition
result guard reports a separated same-line `or` at the header boundary.
The Boolean formatter API canonicalizes the two symbolic operator spellings
in experimental source revisions.
Each slice advances a narrow boundary of the
[language frontier](ADAMAS_LANGUAGE_EVOLUTION_SDD.md) or
[local generic inference SDD](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md).
The [language design](ADAMAS_LANGUAGE_DESIGN_SDD.md) separates the target language from the Crystal migration profile.

## Order and acceptance

| Work | First runnable move | Dependency for the next move |
|---|---|---|
| Simplified generics | G1 handles typed scalar facts. G2 exposes explicit binders in bare, Array, and callback restrictions. G3 matches invariant applications in HIR. G4a checks rigid scalar bodies. G4b checks literal context. G4c checks direct callbacks in HIR. G4d checks named constraints. G5 infers private parameter forwarders. G6a checks static array keys and scheduled value layouts. G6b exports generic value structs across Adamas modules. G6c checks move-only wrappers. G6d adds individual field moves, inferred reads and reverse partial cleanup. G6e ends named loans after their last use. G6f joins conditional moves and cleanup obligations per field. G6g checks loop repeats and scope exits. G6h restores vacant fields before a repeat. G6i restores a nested owning structure while preserving drop order. G6j restores owning locals and worker parameters. G6k accepts different missing fields at the same whole assignment. G6l checks nested assignments and ancestor availability per path. G6m resolves nested loop and scope exits for last uses. G6n distinguishes shadowing from an outer loan read. G6o checks exits through task scopes. G6p excludes unreachable reads and jumps from loan ends. G6q follows known local values to each test. G6r narrows them on each branch. G6s relates local values across comparisons and copies. G6t tracks the origin of a saved condition until an input changes. | Check aliasing and partial cleanup before widening the set of replaceable types. |
| English syntax with Crystal coexistence | P1 selects the source profile and P2 adds scalar `in` and `not in`. | P3 checks the shared selector and Adamas list before the remaining relations. |
| Eager and lazy iteration | Qualify a concrete typed iterator and its container result. | Eager collection soundness precedes suspension and lazy capture semantics. |
| Incremental compilation | Establish the cold reference and one sealed scalar demand. | Prove same-input reuse before edit dependency reuse. Measure time and memory after both correctness gates. |
| Systems programming | Keep the hosted C ABI witness defined. | The ARM64 kernel work resumes separately from its parked worktree. |

P1 and G1 can proceed independently. P2 is the first small user-facing
syntax and execution slice. G3 builds on G1's typed facts and G2's
source-owned binders. G4 extends G3 with contextual evidence. G5 follows
the explicit signature path. Keep the bridge readable by S0. Qualify shared
units in both profiles before moving them to the separate Adamas compiler
manifest. The legacy S ladder retains its own library and bootstrap gates.

After G3 and the first formatter rewrite, qualify the hosted `frame.adm`
decoder. The decoder establishes the C status path
before the typed-failure slice adds automatic mapping and propagation.
G4 extends the local matcher with bounded context and nominal constraints.

**Risk and rollback.** The edits below are CAUTION changes to language,
semantic or validity boundaries. Land one verified slice per commit on an
isolated branch, with fixtures and the scoped SDD update. Disable the
experimental route if its protection fails. Revert its slice together with
any dependent admission. For disk reuse, disable reads and rebuild from
captured inputs. Refresh the corresponding baseline if the pin, active
production files, profile, target, test or native manifest changes.

**Commands.** Use the pinned Crystal 1.21.1 binary and a private scratch area.
Set `pin` and `scratch` below to their absolute paths, with `scratch` an
existing external directory. Future spec files are identified as new at
their steps. Existing baseline invocations are listed separately.

```sh
python3 scripts/test.py --crystal "$pin" --temp-root "$scratch" -- \
  spec/semantic/project_hir_type_unifier_spec.cr \
  spec/semantic/project_callable_candidate_catalog_spec.cr \
  spec/semantic/project_callable_batch_session_spec.cr \
  spec/semantic/project_hir/project_hir_typed_body_checker_spec.cr \
  spec/frontend/generic_type_syntax_spec.cr \
  spec/frontend/compile_session_parser_port_spec.cr

python3 scripts/test.py --crystal "$pin" --temp-root "$scratch" -- \
  spec/frontend/is_a_predicate_spec.cr:345

python3 scripts/run_whole_ast_differential.py --crystal "$pin" --temp-root "$scratch"
```

On source `bd4fb44`, the first spec group passed 27 examples. The separate
`:345` test passed and reproduced the single-selector refusal. Refresh
these checks before changing semantic or source admission. For shared
grammar changes freeze and rerun the whole-AST comparison with extensions
disabled. Record its exact supported, unsupported and refused rows.
Apply the relevant [source-closure gate](BOOTSTRAP_SDD.md#compatibility-versus-bootstrap-evidence)
when the shared parser or capture route changes. Native checks use the
[manifested target and linker](../tools/native/toolchain-manifest.json).
For direct CLI runs, pass a verified host-local manifest through
`--toolchain-manifest`. The current reader resolves the oracle manifest
relative to the repository root inferred from `tools/native`. Keep that
directory layout when using a copy. Reuse the local manifest while the
SDK and tool bindings verify.
Record the resolved linker identity as well as the shim. Refresh a stale
binding against the intended tool before claiming native execution.

For each step reproduce the new failing witness first. Use the same spec
runner with the listed future and predecessor selectors. Admission requires
a natural zero exit and the specified parse, typed or runtime result.
Refusal probes check the diagnostic category and authored span. Native
refusals also require an empty artifact result. Run `git diff --check` and the pinned formatter on changed Crystal
paths. Keep AST-only, semantic and native results at their observed scope.

## Compiler change boundaries

| When a rule changes | Where it belongs |
|---|---|
| A spelling, binder scope or precedence changes | Keep profile-specific syntax in the frontend and project equivalent forms to one semantic representation. Retain authored source handles for diagnostics. G2 exercises this boundary with the explicit binder. |
| An input type becomes available later or its origin changes | Let the caller produce the type fact. Validate the fact and place it in its source argument slot before matching. Re-evaluate an unfinished call from the accumulated facts of its current snapshot. |
| Equality, assignability or a constraint changes | Change the rule that consumes the normalized signature and typed inputs. For a multi-candidate call, collect those results before selection. Check the selected body separately. |
| An implementation, interface or layout dependency changes | Keep invalidation with the consumer of that dependency. A persistent entry will contain a completed fact and its validated inputs. A live source handle belongs to one capture. |

Keep one responsibility per file where it gives a rule a clear place to
change. Use the shared signature and result types for concrete slices.
Extend a contract when a second supported case needs new information.
For a missed rule, capture the smallest affected program and an adjacent
control first. Where a change touches both profiles, include a pinned
Crystal control. Keep the rule, its fixture and the updated SDD in one
reversible slice.

## Opt-in profile and syntax

### P1. Select the profile per source unit

Start with an isolated local `.adm` root and a scalar program shared with
Crystal. Carry `--experimental-adamas` from
[CLI options](../src/adamas_v2/cli/compile_command.cr) through the
[driver](../bin/adamas-v2.cr) and
[compile session capture](../src/adamas_v2/compiler/compile_session_unit_capture.cr)
to the [parser port](../src/adamas_v2/compiler/frontend_single_unit_parser_port.cr).
Bind the dialect to the captured unit. Treat resolution of a require and
selection of the target unit's dialect as separate checks. Preserve captured
revision and arena ownership through each route. Qualify mixed local
imports in a separate step with explicit resolution and interface rules.

Consumer inventory at `bd4fb44`.
`rg -n 'FrontendSingleUnitParserPort.new|< SingleUnitParserPort' src bin tools spec -g '*.cr'`
identifies the driver, the port implementations and callers in specs.
`rg -n 'CompileCommandOptions|CompileSessionUnitCapture.new|PinnedRequireResolver' src bin spec -g '*.cr'`
covers option construction, unit capture, and pinned resolution. Exercise
those paths plus candidate validators before any change to shared
serialization.

The [profile specs](../spec/frontend/adamas_source_profile_spec.cr), existing
[CLI](../spec/cli/compile_command_spec.cr) and
[parser-port](../spec/frontend/compile_session_parser_port_spec.cr) specs
exercise same-basename sources, exact revision and arena ownership, pinned
selection, and profile mismatch refusals. The [candidate wire spec](../spec/frontend/candidate_schema_v5_bridge_spec.cr)
checks refusal before V4/V5 serialization. Extension leakage stops P2 and G2.

Build `bin/adamas-v2.cr` with the pinned Crystal and put `40 + 2` in both
`main.adm` and `main.cr` under the same project root. Run the CLI with a
fresh output directory for each case.

```sh
"$adamas" --project-root "$project" --source main.adm --experimental-adamas \
  --output-dir "$out" --toolchain-manifest "$manifest" --target aarch64-apple-darwin25.6.0
```

Expect `main.adm` with opt-in and `main.cr` in both modes to emit the same
LLVM IR with checked addition and run with exit status 0. Expect `main.adm`
with opt-in off to return `UnsupportedRequire` and publish no output.

The actual CLI produced that result in all four cases. The three native
builds used a temporary manifest copy with the observed `/usr/bin/ld` shim
hash. The tracked manifest returned `ToolchainMismatch` on this host. The
resolved linker and other manifest bindings were verified against their
tracked values during the native run.

The frontend, compiler, CLI, nominal index, and native source bridge
specs passed 4,226 examples. The unfiltered run with
`python3 scripts/test.py --crystal "$pin" --temp-root "$scratch"` ran 4,905
examples. Its 72 failures and 39 errors name the same 111 native examples
as the unfiltered pre-P1 run at `035dc73` on this host.

The pinned [whole-AST runner](../scripts/run_whole_ast_differential.py)
produced byte-identical candidate records and identical comparisons for all
385 cases against the pre-P1 revision `035dc73`. This includes the two
existing unsupported gaps against Crystal.

Refresh the checks when source admission, parse ownership, the wire guard,
the Crystal pin, or the native target and linker identity changes.

### Mixed-profile imports after P1

Use the [module contract](ADAMAS_LANGUAGE_EVOLUTION_SDD.md#modules-and-mixed-profile-calls)
for one explicitly typed, concrete `.cr` export called from `.adm`. Extend
the P1 profile fixtures and add a checked-call fixture in
`spec/semantic/adamas_mixed_profile_call_spec.cr`. Check the interface and
the declaration's profile at selection and body checking. Require the same
selected identity and result after an unrelated direct or transitive import.
An explicit local extension import changes the candidate set. Require the
specified selection or ambiguity for that new scope. Compare diagnostics,
typed facts, and results at the available gates under clean compilation
and later warm reuse. Once executable defaults are admitted, omit an
argument whose default calls a private legacy helper. Resolve that helper
in the declaration's `.cr` closure. Intentionally reopening a type in that
closure is a separate invalidation case. Refuse a foreign reopen from
`.adm`, direct legacy generic instantiation, and cross-profile macro
expansion at this gate.

### P2. Scalar membership

[The expression parser](../src/adamas_v2/frontend/expression_parser.cr)
recognizes `in` between the relational and symbolic logical tiers. The
[operand rules](../src/adamas_v2/frontend/membership_syntax.cr) reuse the
authored range/group and array nodes. The
[case parser](../src/adamas_v2/frontend/case_parser.cr) reserves the subject
boundary. [Scalar lowering](../src/adamas_v2/native/scalar_lowering.cr) retains
one left operand and lowers the literal bounds or entries to leaf values.
The [scalar backend](../src/adamas_v2/native/llvm_scalar_backend.cr) reuses
one SSA value across the membership comparisons.

```sh
python3 scripts/test.py --crystal "$pin" --temp-root "$scratch" -- \
  spec/frontend/adamas_membership_spec.cr \
  spec/native/adamas_membership_spec.cr \
  spec/frontend/exclusive_index_range_ownership_spec.cr
```

The first two specs failed on `in` before implementation. The focused gate
checks the authored grouping and list spans, the `Int32` guard, the Boolean
IR result, and one call whose result feeds every comparison. It also
checks both case profiles and rejects retagging a list as a range. With the
pinned Crystal compiler, an `Int32 | String` control selected its `in Int32`
arm and printed `7`. The frontend, compiler, CLI, nominal index, native
source bridge, and membership specs passed 4,234 examples.

```sh
python3 scripts/test.py --crystal "$pin" --temp-root "$scratch" -- \
  spec/frontend spec/compiler spec/cli spec/semantic/project_nominal_index_spec.cr \
  spec/native/project_hir_native_source_bridge_spec.cr spec/native/adamas_membership_spec.cr
```

Run the P1 CLI command with a fresh output path, once each with `--mode debug`
and `--mode release`. Use an explicitly typed identity function for the left
operand. Require `1` and `9` inside `(1...10)` and `10` and `0` outside.
Check signed bounds, equal and descending bounds, a hit and miss for
`[1, 3, 5]`, and a signed list with a trailing comma. Place checked `Int32`
overflow in the unexpected arm of each `if`. Expect `"$out/program"` to
exit successfully and silently. Flip the expected result for `10` to make
the reference execution trap. Check the exact call count in `module.ll`.
Re-run the source as `.cr` with opt-in on and off, as `.adm` with opt-in off,
and with a `Bool` operand or invalid list in the experimental profile.
Expect a refusal without output in each case.

The 11 runtime cases passed in both modes. The flipped expectation trapped.
The three opt-in and extension controls plus the invalid operands refused
before publication. The native check used a temporary copy of the target
manifest with this host's `/usr/bin/ld` shim hash. The resolved linker and all
other bindings used the tracked identities. The tracked manifest refused
with `ToolchainMismatch`. See the [CLI results](</opt/mldata_ssd/adamas-v2/language-frontier-tests/p2-final-product.o693lqmW/results.json>).

The whole-AST runner produced byte-identical Pin, candidate, and comparison
records against P1 (`2e16d3d`). Its 385 fixtures yield 297 matches, 47 paired
refusals, 39 incomparable cases, and two existing unsupported gaps. Those
gaps account for its exit status 1. See the [whole-AST receipt](</opt/mldata_ssd/adamas-v2/language-frontier-tests/whole-ast-diff-023rmbno/receipt.json>).

The [P1 parse-only compiler capture](</opt/mldata_ssd/adamas-v2/language-frontier-tests/p2-closure.lv98eyac/p1/capture.json>)
had 303 complete units and 12 unsupported units. The
[P2 capture](</opt/mldata_ssd/adamas-v2/language-frontier-tests/p2-closure.lv98eyac/p2/capture.json>)
preserved each status and added one complete unit, the membership module.
Both captures report source closure as `Rejected`.

Refresh these checks on profile, `case` ownership, operand or precedence
changes, or a change to the pin, target, or linker. Roll back P2 as one change
if an existing Crystal parse or the single-evaluation rule changes.
Before widening to typed collections, require a hit and miss without
advancing an existing cursor. Pair those cases with refusal of a one-shot
iterator and a consuming search whose next pull observes progress.

#### Negated membership

Extend the [membership contract](ADAMAS_LANGUAGE_EVOLUTION_SDD.md#negated-membership)
with one contextual marker pair. A change in command argument ownership
is the main parser risk. Exercise bare and receiver calls, literal operands,
ordinary uses of `not`, and the Crystal and case-subject controls. Match
the source tag to both authored tokens and keep the scalar polarities
distinct. Reverting this slice restores the single positive relation.

```sh
python3 scripts/test.py --crystal "$pin" --temp-root "$scratch" -- \
  spec/frontend/adamas_membership_spec.cr spec/native/adamas_membership_spec.cr
```

Require exact operand spans, membership precedence, admissible trivia,
refusal of direct chains, and refusal of retagged syntax or scalar IR.
Check one lowering of a typed call per condition and one complement of
the shared comparison result. In debug and release, run the P2 CLI gate
with negated range and list hits and misses, signed endpoints, and empty
ranges. Flip one expected branch to qualify the runtime oracle. Compare
the pinned Crystal regression, whole-AST fixture outcomes, and compiler
unit capture against the prior frontier.

Before the change the parser rejected literal forms or consumed `not` as
a command argument after a bare call. The pinned focused checks passed
12 frontend and five native examples. A composition probe matched AST node
kinds for both spellings in 29 contexts, including command arguments and
interpolation. Frozen V4 and V5 each refused the experimental tree.
[Frontend probe before the change](</opt/mldata_ssd/adamas-v2/language-frontier-tests/p2-not-in.NzQTDb7V/frontend-red.log>),
[frontend results](</opt/mldata_ssd/adamas-v2/language-frontier-tests/p2-not-in.NzQTDb7V/frontend.log>),
[native results](</opt/mldata_ssd/adamas-v2/language-frontier-tests/p2-not-in.NzQTDb7V/native-CPzrdS/native-full.log>),
and [composition and wire results](</opt/mldata_ssd/adamas-v2/language-frontier-tests/p2-not-in.NzQTDb7V/composition.log>).

The CLI passed 16 runtime conditions in each mode. Its LLVM IR contained
one identity call for each of 14 direct checks. The flipped expectation
trapped. The five source and operand controls refused without publishing.
The tracked native manifest returned `ToolchainMismatch`. The native runs
used a temporary copy with this host's `/usr/bin/ld` shim hash.
[Product results](</opt/mldata_ssd/adamas-v2/language-frontier-tests/p2-not-in.NzQTDb7V/product-results.json>).

The pinned frontend, compiler, CLI, semantic, native source bridge, and
membership specs passed 4,408 examples. The unfiltered run with the
tracked manifest recorded 72 failures and 39 errors around native
toolchain validation and execution on this host.
[Scoped regression](</opt/mldata_ssd/adamas-v2/language-frontier-tests/p2-not-in.NzQTDb7V/scoped-regression.log>)
and [tracked-manifest run](</opt/mldata_ssd/adamas-v2/language-frontier-tests/p2-not-in.NzQTDb7V/regression.log>).

The unfiltered suite passed 4,952 examples in a temporary source copy
with the observed `/usr/bin/ld` hash and
`DEVELOPER_DIR=/Library/Developer/CommandLineTools`. The source and specs
matched the working tree throughout the run. The temporary source,
compiled tests, and caches were removed.
[Full regression](</opt/mldata_ssd/adamas-v2/language-frontier-tests/p2-not-in.NzQTDb7V/full-host.log>)
and [verification inputs](</opt/mldata_ssd/adamas-v2/language-frontier-tests/p2-not-in.NzQTDb7V/full-host-summary.json>).

All 385 Crystal differential outcomes match the prior frontier, including
47 paired refusals, 39 incomparable cases and two existing unsupported
gaps. All 324 compiler units kept their parse status, issue code and
discovery order. Diagnostic identities match. Source closure is
`Rejected` and readiness is `NotReady`.
[Whole-AST preservation](</opt/mldata_ssd/adamas-v2/language-frontier-tests/p2-not-in.NzQTDb7V/whole-ast-preservation.json>)
and [compiler capture comparison](</opt/mldata_ssd/adamas-v2/language-frontier-tests/p2-not-in.NzQTDb7V/capture-summary.json>).

Refresh on changes to operator or command ownership, profile selection,
literal or source authentication, scalar IR, the backend, the pin, or
the linker identity.

### P3. Selector refinement and the remaining English relations

Use [the existing predicate parser](../src/adamas_v2/frontend/is_a_predicate_parser.cr)
as the ownership control for a new source-owned selector predicate.
Qualify explicit receivers with one identifier symbol in
`value.responds_to?(:to_s)` and `value.responds_to? :to_s`. Pin's
`RespondsTo` owns the receiver and selector name for both spellings.
The first RED in `spec/frontend/responds_to_predicate_spec.cr` requires
the receiver, symbol and full predicate spans in both source profiles.
The initial parser slice guarded spaced parentheses, malformed operands,
implicit receivers, the Adamas bare-name and all-of list forms, and execution.
Reverting this parser commit restores the prior refusal in both profiles.
The dedicated suffix controls check that this predicate remains distinct
from `is_a?`, `nil?`, casts and ordinary calls.

#### Shared selector syntax verification

The [Pin oracle](</opt/mldata_ssd/adamas-v2/language-frontier-tests/p3-pin.CrSka0y4/selector_shapes.txt>)
reported `Crystal::RespondsTo` with the receiver and selector name for both
spellings. The frontend test first refused the parenthesized spelling.
After admission, forged predicates using bytes in quoted text and ordinary
call nodes with the protected spelling both fail tree validation.
The tests also check CRLF and comment trivia, Boolean precedence, and
separation of the selector from the ternary colon.

Repeat the [P2 regression command](#p2-scalar-membership) with the same
Crystal pin. The [P3 run](</opt/mldata_ssd/adamas-v2/language-frontier-tests/p3-spec.DDSgSIFe/spec.out>)
passed 4,240 examples. The whole-AST command above produced byte-identical
Pin, candidate, and comparison records against P2 for all 385 fixtures,
including the two existing unsupported gaps. These fixtures provide
regression coverage. The Pin oracle and the
[selector spec](../spec/frontend/responds_to_predicate_spec.cr) check the
new spellings directly.
[Whole-AST receipt](</opt/mldata_ssd/adamas-v2/language-frontier-tests/whole-ast-diff-2999o8ii/receipt.json>).

The [parse-only compiler capture](</opt/mldata_ssd/adamas-v2/language-frontier-tests/p3-closure.TdOfCEAT/capture.json>)
preserved all previous unit statuses and added two complete frontend files,
for 306 complete and 12 unsupported units. The source closure reports
`Rejected`. The [consumer probe](</opt/mldata_ssd/adamas-v2/language-frontier-tests/p3-boundary.iz2hOBRg/boundary.out>)
parsed a literal receiver in both profiles and checked that scalar lowering
returns `UnsupportedSyntax` at the predicate span with no IR. V4 and V5
return a projection refusal with no tree for the Crystal profile and
refuse the experimental profile at entry.

Refresh the parser evidence when selector lexing, source authentication,
postfix grammar, or the Crystal pin changes. Refresh the consumer checks
when the lowering or candidate wire boundary changes.

#### Closed-union selector refinement

`ProjectSelectorRefinement.check` uses the exact `ProjectHirSourceSnapshot`,
declaration inventory, nominal slot identity and pinned primitive authority.
It checks one root function with explicit parameters and an `Int32` or
`Bool` result.
Closed alternatives are single-contribution, concrete root structs with
their implicit pinned parent. Require complete source accounting and
refuse calls outside callable bodies, which can expand declarations.
Default-prelude selector and macro names remain guarded. Native lowering
requires a separate admission.

A successful branch carries the receiver's type set at that point. A write
replaces the binding's set with the right-hand side's type. A merge joins
each binding's sets. Boolean short-circuiting supplies the left-hand true
or false state to the right-hand expression. Calls check the declared
positional signatures of every remaining alternative. An ordinary
scalar-argument call with no block or escaped local leaves the caller's
binding intact.

Run `python3 scripts/test.py --crystal "$pin" --temp-root "$scratch" -- spec/semantic/selector_refinement_spec.cr`.
Require a natural zero exit and exact true and false masks, both
short-circuit directions, and calls on the resulting alternatives. Pair a
repeated getter with a single evaluation bound to a local. Pair a captured
write with a call whose effects rule out writes to that binding. A selector
shared by members with different argument types must fail at the actual
call and identify the inapplicable member. Also reject a name from the
pinned prelude where the project inventory alone would misclassify its
absence. The slice can be reverted independently of the parser admission.

The [pinned Crystal controls](</opt/mldata_ssd/adamas-v2/language-frontier-tests/p3-selector-pin.GuwG0x/evidence.md>)
observed both branches, short-circuit effects, and the difference between
a private selector's presence and the visibility of a subsequent call.
The [prelude oracle](../tools/oracle/selector_prelude.cr) checks the default
struct's parent chain, the absence of declaration hooks on that chain,
and equality with the existing root registration names. Run it with the
pinned `crystal run`, its source `CRYSTAL_PATH`, and `LLVM_CONFIG`. Its
[sorted output](</opt/mldata_ssd/adamas-v2/language-frontier-tests/p3-selector-catalog-final.ipd4cqs2/names.json>)
matched all 25 guarded names in `ProjectSelectorPrelude`.

The [regression run](</opt/mldata_ssd/adamas-v2/language-frontier-tests/p3-selector-regression-final.0hsuypwb/spec.out>)
passed 4,384 examples with zero failures, errors, or pending examples. It
ran the frontend, compiler, CLI, and semantic suites, plus the native
project HIR source bridge and membership specs.
The [full suite](</opt/mldata_ssd/adamas-v2/language-frontier-tests/p3-selector-full-host.890cy7ob/spec.out>)
passed 4,928 examples with zero failures, errors, or pending examples. It
used the same source and spec bytes in a scratch checkout with
`DEVELOPER_DIR=/Library/Developer/CommandLineTools` and the observed
`/usr/bin/ld` shim digest in the scratch native manifest.
[Source hashes and manifest change](</opt/mldata_ssd/adamas-v2/language-frontier-tests/p3-selector-full-host.890cy7ob/receipt.json>).

The [parse-only compiler capture](</opt/mldata_ssd/adamas-v2/language-frontier-tests/p3-selector-capture-final.mk4v23k0/summary.json>)
preserved the statuses of all 318 previously reached sources and parsed
all five newly reached sources, for 311 complete and 12 unsupported units.
Source closure reports `Rejected`.

The [independent controls](</opt/mldata_ssd/adamas-v2/language-frontier-tests/p3-selector-adversary.43kfv0w9/results.json>)
covered both source profiles and refused `Boat#fly` after reassignment.
A control with a deliberately incorrect callee body passed the caller
check against the declared signature. Pin rejected the incorrect body
when a call demanded it.
A write while evaluating an argument kept `Bird` for the current call and
left `Boat` for the next predicate. The control compared
[Adamas HIR](</opt/mldata_ssd/adamas-v2/language-frontier-tests/p3-selector-argument-write.bri302cc/conditional_argument.adamas.out>)
with [Pin execution](</opt/mldata_ssd/adamas-v2/language-frontier-tests/p3-selector-argument-write.bri302cc/conditional_argument.pin.out>).

Refresh this evidence if the pin, default prelude, declaration inventory,
nominal resolution, or local binding model changes. This admission covers
declared signatures and local flow. A native consumer needs a union
representation, source-bound dispatch targets for each surviving type,
and an execution witness that selects different targets from one call site.

#### All-of selector list

Admit the [literal list](ADAMAS_LANGUAGE_EVOLUTION_SDD.md#all-of-selector-list)
through the existing predicate and branch transfer. Reuse the nonempty
array's bracket and comma checks, retain the source span of every symbol,
and reject a list node under the Crystal source profile. The highest-risk
errors are dropping a type with only one selector from the false state
and accepting a forged list that omits an authored selector. Revert the
list slice as a unit to recover the single-symbol boundary.

```sh
python3 scripts/test.py --crystal "$pin" --temp-root "$scratch" -- \
  spec/frontend/responds_to_predicate_spec.cr \
  spec/semantic/selector_refinement_spec.cr
```

Require a natural zero exit with exact source spans, separator and
profile guards, and complementary masks for types with both, either
one, and neither name. Then run the pinned regression, whole-AST
differential and compiler source capture. The experimental form keeps the
existing native and frozen projection refusals.

The frontend initially refused the literal operand. The new cases exercise
Crystal-profile relabeling, a forged symbol inside a comment, and a dropped
authored symbol. The HIR spec checks exact masks for all four combinations
of declarations, duplicate and singleton lists, reassignment, and both
applicable and inapplicable calls to a method with a required argument.
[Frontend RED](</opt/mldata_ssd/adamas-v2/language-frontier-tests/p3-selector-list.OMSLPeZ5/frontend-red.log>)
and [focused HIR result](</opt/mldata_ssd/adamas-v2/language-frontier-tests/p3-all-of-hir-evidence-20261129.md>).

The pinned regression passed 4,389 examples in the frontend, compiler,
CLI, semantic, native HIR bridge, and native membership specs. The
whole-AST rerun produced byte-identical Pin, candidate, and comparison
streams for the 385 Crystal fixtures, including the two existing
unsupported gaps. [Regression log](</opt/mldata_ssd/adamas-v2/language-frontier-tests/p3-selector-list.OMSLPeZ5/regression.log>)
and [whole-AST receipt](</opt/mldata_ssd/adamas-v2/language-frontier-tests/p3-selector-list.OMSLPeZ5/whole-ast-diff-pcbmmyuq/receipt.json>).

All 323 compiler unit parse statuses are unchanged, with 311 complete and
12 unsupported. The parse-only closure remains `Rejected` and `NotReady`.
[Capture comparison](</opt/mldata_ssd/adamas-v2/language-frontier-tests/p3-selector-list.OMSLPeZ5/capture-summary.json>).

Pin ran the conjunction and took the true branch only for the type with
both methods. It refused the experimental list at the opening bracket.
Adamas refused scalar lowering at the predicate span without IR and
refused V4/V5 projection at the source-profile check.
[Pin outcomes](</opt/mldata_ssd/adamas-v2/language-frontier-tests/p3-selector-list.OMSLPeZ5/pin-reference.out>),
[Pin diagnostic](</opt/mldata_ssd/adamas-v2/language-frontier-tests/p3-selector-list.OMSLPeZ5/pin-list.err>),
and [Adamas consumer probe](</opt/mldata_ssd/adamas-v2/language-frontier-tests/p3-selector-list.OMSLPeZ5/boundary.out>).

Refresh this evidence on a change to selector or array parsing, source
ownership, profile checks, branch transfer, selector lookup, or the pin.
Changes to native lowering or wire admission require refreshing the
consumer probes.

#### Word conjunction and disjunction

The [SDD](ADAMAS_LANGUAGE_EVOLUTION_SDD.md#word-conjunction-and-disjunction)
admits two contextual infix spellings in the existing expression parser
and syntax tree. Reuse the symbolic tiers and the existing closed-receiver
Boolean flow. The main CAUTION risk is a change of ownership between a
bare command argument and an infix operator. Check bare and receiver
calls, local names, and the same sources in the Crystal profile. Revert
the focused slice to withdraw word admission while retaining symbolic
operators and the selector flow.

Run `python3 scripts/test.py --crystal "$pin" --temp-root "$scratch" --
spec/frontend/adamas_word_logic_spec.cr spec/semantic/selector_refinement_spec.cr`.
Require mixed-spelling precedence, source span and profile checks, and
the expected right-operand receiver alternatives. The source-ownership
falsifiers include a word inside a string or comment and a Crystal
relabeling of the same arena. Compare the pinned whole-AST Crystal
fixture streams and compiler unit parse statuses before and after. Probe
scalar lowering and frozen V4/V5 at their public refusal boundaries.

The frontend falsifier initially failed seven of eight examples. An
additional probe exposed source ownership failures for prefix `!`, prefix
conditionals, and nested block owners after a word operator. The source
indexes now use the exact infix offsets authenticated between the two
operands. Forged operators inside comments or strings and Crystal-profile
relabeling are still refused. The HIR spec checks the receiver sets at
right-operand calls and at the true and false exits.
[Frontend RED](</opt/mldata_ssd/adamas-v2/language-frontier-tests/p3-word-logic.GyHULMwZ/frontend-red.log>) and
[source ownership counterexamples](</opt/mldata_ssd/adamas-v2/language-frontier-tests/p3-word-logic.GyHULMwZ/composition-first.log>).

The pinned frontend, compiler, CLI, semantic, native HIR bridge, and native
membership regression passed 4,399 examples. The 385 Crystal fixtures
produced the same outcomes and byte-identical Pin, candidate, and comparison
streams, including the two existing unsupported gaps.
[Regression log](</opt/mldata_ssd/adamas-v2/language-frontier-tests/p3-word-logic.GyHULMwZ/regression.log>) and
[whole-AST comparison](</opt/mldata_ssd/adamas-v2/language-frontier-tests/p3-word-logic.GyHULMwZ/whole-ast-preservation.json>).

The parse-only compiler capture retains the order, statuses, issue codes,
and diagnostic identities of all 323 prior sources. The new grammar file
parses as complete. The closure remains `Rejected` and `NotReady`.
[Capture comparison](</opt/mldata_ssd/adamas-v2/language-frontier-tests/p3-word-logic.GyHULMwZ/capture-summary.json>).

The 24 composition probes produced the same AST kind sequences with the
word and symbol spellings. CompileSession admitted the words for the opted-in
`.adm` root and refused the same expression under both Crystal-profile
controls. At P3 the scalar consumer refused both operators at the
expression span. [Native Boolean short-circuiting](#native-boolean-short-circuiting)
records the later bounded admission. Frozen V4/V5 refused the
experimental source profile.
[Composition and consumer probes](</opt/mldata_ssd/adamas-v2/language-frontier-tests/p3-word-logic.GyHULMwZ/consumer-and-composition.log>).

Refresh on changes to the pin, source profile routing, logical precedence,
word separation, command ownership, source indexing, or Boolean selector
flow. Refresh the consumer probes when native lowering or wire admission
changes.

#### Definition result type boundary

In the shared definition header, reject a separated word `or` immediately
after a result type on the same line in opted-in `.adm`. A source such as
`def classify(value : Int32) : Int32 or Bool` can silently parse the second
part as the first method-body call. Point the diagnostic at `or`. Use
the existing word separator and source-line rules. Apply the same check
to an admitted G2 result arrow. The type parser's `allow_expression_or`
controls the symbolic `||` token. Check the word separately at the header.
Revert the guard commit to restore the previous header behavior.

```sh
python3 scripts/test.py --crystal "$pin" --temp-root "$scratch" -- \
  spec/frontend/adamas_result_type_boundary_spec.cr \
  spec/frontend/adamas_word_logic_spec.cr spec/frontend/adamas_generic_binder_spec.cr \
  spec/frontend/generic_type_syntax_spec.cr
python3 scripts/run_whole_ast_differential.py --crystal "$pin" --temp-root "$scratch"
```

Require refusal at the word in `.adm` and the existing call shape in the
Crystal profile. Cover the `|` annotation, newline and semicolon body
separators, and the adjacent call spelling. Through the product CLI,
require a parse diagnostic over the word with zero emitted artifacts,
then compile and execute the scalar control with the same options.
Compare whole-AST fixture outcomes and streams and the parse-only compiler
census to the G2 baseline.

The parser reproduced the silent root colon case before the guard.
The focused run passed 33 examples with the pinned Crystal 1.21.1
runner. The opted-in product CLI refused the malformed header at
`[36, 38)` with no emitted artifacts. The control compiled and ran.
[Product CLI results](</opt/mldata_ssd/adamas-v2/language-frontier-tests/result-annotation.DeKvH6UJ/product-cli-summary.json>).
The unfiltered pinned suite passed 4,976 examples with zero failures,
errors, or pending examples. The native checks used a private manifest
copy with the observed host linker shim hash and the verified resolved
linker. The run removed its scratch tree and caches.
[Full suite](</opt/mldata_ssd/adamas-v2/language-frontier-tests/result-annotation.DeKvH6UJ/full-host-summary.json>).

All 385 Crystal differential outcomes and the Pin, candidate and
comparator streams matched the G2 baseline, including the two existing
unsupported gaps. The parse-only census preserved 328 source-unit
statuses and all diagnostics. It reports 316 `Complete` and 12
`Unsupported` units with `Rejected` closure and `NotReady` readiness.
[Crystal differential](</opt/mldata_ssd/adamas-v2/language-frontier-tests/result-annotation.DeKvH6UJ/whole-ast-summary.json>).
[Parse-only census](</opt/mldata_ssd/adamas-v2/language-frontier-tests/result-annotation.DeKvH6UJ/capture-summary.json>).

Refresh when definition or type grammar, the source profile, word
separation, the pin, or the relevant native toolchain changes.

#### Remaining English relations

Reuse existing Boolean and type-test shapes only where
short-circuiting, nil/truthiness, precedence and spans agree. Test
`is not` as both a complete relation and beside Boolean `not`.
G2 covers type applications. For type `or` and `and`, `extends` and
`implements`, first compare ambiguous expression/type contexts and use one
inheritance/contract fixture per spelling. Open `Object`, structural `where`
and `obj?.fly` wait for separately checked callable signatures and
representation. Define the absence result and propagation of exceptions
and legitimate `nil` results before admitting conditional calls. Compare
an absent receiver, a present receiver returning `nil`, and a present
receiver raising. The proposed absent-receiver path skips argument and block
effects. The present path evaluates authored arguments in order.
Round-trip a `Nil` value and a present value through closed-union widening,
field storage, and a typed call. Require the same branch for each value as
before the round trip. Qualify explicit conversion from a raw nullable
pointer separately from conditional-call syntax.

## Simplified generics

Source inventory at `bd4fb44`.
`rg -n 'ProjectHirTypeUnifier|ProjectHirFormalApplicable' src -g '*.cr'`
identifies the matcher, [batch semantic selection](../src/adamas_v2/semantic/project_callable_batch_session.cr),
and [native call-graph construction](../src/adamas_v2/native/project_native_call_graph_builder.cr).
The [typed-call data](../src/adamas_v2/semantic/project_hir/project_hir_typed_call_types.cr)
and [body checker](../src/adamas_v2/semantic/project_hir/project_hir_typed_body_checker.cr)
supply separate applicability, binding, and body contracts.
The current scalar path must still reconcile macro and visibility evidence
before emission. A new semantic-only route can share its authenticated
inputs while publishing its own explicitly scoped result. The existing
primitive-instance memo is confined to one captured native graph build. A
specialization with general type, callable, closure or profile context
uses the [semantic identity model](SEMANTIC_SDD.md#identity-model).

### G1. Solve a local scalar call in the cold lane

The [Crystal signature projection](../src/adamas_v2/semantic/project_hir/project_hir_formal_shape.cr)
produces ordered declaration-owned formals and positional restrictions.
[Argument evidence](../src/adamas_v2/semantic/project_hir/project_hir_call_arguments.cr)
places checked scalar inputs in source order. Both entry points use the
[same matcher](../src/adamas_v2/semantic/project_hir/project_hir_type_unifier.cr)
and bind each exact candidate and call independently. The batch and native
call-graph owners use the complete-input entry point.

The [G1 fixture](../spec/semantic/adamas_local_generic_inference_spec.cr)
starts with missing types and completes two interleaved calls in either
argument order. It checks the scalar substitutions, the authored span of
a repeated-variable conflict, and an arity mismatch with missing input
types. A duplicate, foreign or stale fact must refuse completion, even
when another capture has the same source coordinates.

Run the baseline spec group together with
`spec/semantic/adamas_local_generic_inference_spec.cr`,
`spec/semantic/project_hir/project_hir_typed_call_types_spec.cr` and
`spec/semantic/call_argument_splat_guard_spec.cr`. Run
[native generic controls](../spec/native/native_generic_free_function_spec.cr)
and [call-graph controls](../spec/native/project_native_call_graph_program_spec.cr)
with `--example refuses` to exercise the existing selection and publication
guards. Executable admission additionally needs the positive native controls
with the manifested linker. Revert the G1 commit to undo the internal
change and its fixtures together.

With Crystal 1.21.1 at `73ea5c2b1bc3`, the G1 source passed 39 targeted
examples and eight native refusal examples. Removing the snapshot ownership
check in a scratch copy let the matcher accept a fact from another capture
with identical source coordinates, and the regression failed. The checked
Crystal graph for a variant of the branch fixture in the native generic
controls had four call edges, with `identity(true)` as the condition and
three `Int32` calls in its branches. The graph contained two scalar
specializations, with all `Int32` edges sharing a body. The positive native
execution test stopped at a host `/usr/bin/ld` hash mismatch with the
manifest. Refresh the semantic and graph observations if the projected
signature, argument fact validation, shared matcher, source capture, or
Crystal pin changes. Recheck execution with the manifested linker.

### G2. Qualify the explicit Adamas binder

After P1 and G1, use [the definition parser](../src/adamas_v2/frontend/definition_parameter_parser.cr),
[the type parser](../src/adamas_v2/frontend/type_parser.cr), and the
[tree validator](../src/adamas_v2/frontend/syntax_tree_validator.cr).
First map `def identity(value: type T) -> T` to the same ordered formal
shape as the scalar contract. Start with direct public root definitions
in `.adm`, simple positional type-variable restrictions, and an
explicit bare type-variable result. Preserve the exact parameter and
result spans. Record the introducer on its parameter, so both signatures
project ordered declaration-owned formals while Crystal's existing
`forall` node still owns its trailing source. Authenticate the introducer,
result arrow, and root ownership before issuing a syntax tree.

For a demanded explicit scalar declaration, check a direct parameter
return against the declared result variable before specializing. Refuse a
returned parameter with a different formal even when both actual types
are `Int32`. Broader declaration body checking follows in G4.

Run `spec/frontend/adamas_generic_binder_spec.cr` and
`spec/native/adamas_generic_scalar_spec.cr` together with the existing
Crystal `forall` and native scalar generic controls. Require a product
executable with independent `Int32` and `Bool` specializations, repeated
`Int32` calls sharing an instance, and mixed types refusing a repeated
formal. Prove source spans and diagnose use before binding, typo,
duplicate, result-only binder, and a same-source concrete name collision.
Check that an ordinary `type` command in a body keeps its named arguments.
Require both default Crystal parsing and the V4/V5 source-closure route to
retain their profile boundary. Revert the scalar binder commit to undo
this slice and its fixtures together.

#### Explicit scalar binder verification

The pinned compiler passed 48 focused frontend, HIR, and native examples.
The product graph specialized `identity` for `Bool` and `Int32` and reused
the `Int32` target. The executed branch returned `7`. Before the rigid
body check, both a cross-formal return and a literal result reached
publication. The same checks now reject both at the source.
The focused native run authenticated the observed host linker hash in a
private verification copy of the manifest.
[Focused receipt](</opt/mldata_ssd/adamas-v2/language-frontier-tests/g2-scalar.hxWiFKMw/focused-host-summary.json>).
[Native counterexamples](</opt/mldata_ssd/adamas-v2/language-frontier-tests/g2-scalar-native-evidence.344ewsj6/README.txt>).

All 385 pinned Crystal differential outcomes and their fixture output
bytes matched the previous frontier. The parse-only compiler census kept
all 324 prior units and their status and diagnostic identities. All four
new units parsed completely, for 316 Complete and 12 Unsupported. The
census closure remains Rejected and NotReady. Refresh these gates after
changes to definition grammar, formal ownership, the matcher, native
call admission, or the pin.
[Crystal differential](</opt/mldata_ssd/adamas-v2/language-frontier-tests/g2-scalar.hxWiFKMw/whole-ast-final-summary.json>).
[Parse-only census](</opt/mldata_ssd/adamas-v2/language-frontier-tests/g2-scalar.hxWiFKMw/capture-summary.json>).

#### Nested G2 type syntax

On the same direct public root signature, admit formal references inside
unary `Array of ...` and `Array(...)` applications, including nested
applications. Admit one bare formal input and one bare formal output in
an arrow callback restriction. Either type position can introduce a
formal. G2 requires a bare, previously bound result formal. G4b extends
that position to nested `Array(T)` applications in the local matcher.
The parameter list owns commas and the outer result arrow follows its
closing parenthesis. Preserve the authored type, application and binder
spans. Both Array spellings share the generic type constructor shape, and
the callback uses the existing ProcType shape.

Run `spec/frontend/adamas_generic_binder_spec.cr` and
`spec/native/adamas_generic_scalar_spec.cr` alongside the Crystal
[generic type](../spec/frontend/generic_type_syntax_spec.cr),
[typed Array suffix](../spec/frontend/empty_typed_array_spec.cr),
and `forall` controls. Require exact ordered formal handles from the
declaration inventory. Exercise earlier use, duplicate binding across
parameter shapes, a forged tree, the default Crystal profile, and
`Stack of Int32.new` without granting expression-level type application.
A demanded nested or callback restriction must refuse scalar matching
and native publication. Check the V4/V5 profile guard. Reverting the
nested G2 commit restores the previous scalar-only syntax and fixtures.

The pinned focused suite passed 76 examples. A second pinned run passed
eight examples, including a native refusal with a plain parameter return,
a direct check of the scalar formal-shape refusal, and the V4/V5
profile refusal of a complete nested signature. The unfiltered
`scripts/test.py --crystal PIN` run passed 4,972 examples with zero
failures, errors, or pending examples. All three runs used the observed
host linker hash in a private manifest copy.
[Full regression receipt](</opt/mldata_ssd/adamas-v2/language-frontier-tests/g2-nested.sj6HL3Fs/full-host-summary.json>).
[Focused receipt](</opt/mldata_ssd/adamas-v2/language-frontier-tests/g2-nested.sj6HL3Fs/focused-host-summary.json>).
[Adversary receipt](</opt/mldata_ssd/adamas-v2/language-frontier-tests/g2-nested.sj6HL3Fs/adversary-host-summary.json>).

All 385 Crystal differential outcomes and fixture output bytes matched
the scalar-binder baseline. The parse-only census preserved the existing
status and diagnostic identities across 328 compiler units, with the
renamed generic header parsing completely. The census recorded 316
Complete and 12 Unsupported units. The closure remains Rejected and
NotReady. Refresh on changes to definition grammar, exact type-marker
ownership, the declaration inventory, scalar matching, the native or
wire guards, verification inputs, or the pin.
[Crystal differential](</opt/mldata_ssd/adamas-v2/language-frontier-tests/g2-nested.sj6HL3Fs/whole-ast-summary.json>).
[Parse-only census](</opt/mldata_ssd/adamas-v2/language-frontier-tests/g2-nested.sj6HL3Fs/capture-summary.json>).

With type lookup available, add an import contributing the same concrete name
as an explicit formal. Check the formal's identity, a qualified reference
to the import, and an earlier unqualified use-before-binding diagnostic.

### G3. Bind invariant applications and check subtyping

Extend the same solver with canonical constructor identity and explicit
variance only after the scalar closure is sound. Add typed HIR cases in
`spec/semantic/adamas_local_generic_inference_spec.cr` for nested
`Array(Array(T))`, and `append(animals, dog)` where the receiver or invariant
argument supplies `Animal`. Run the evidence collector forwards and
backwards, including the case where the array-producing expression is
initially unresolved. Require `T = Animal` on each complete view. Require
a mismatch for bare `same(dog, cat)` even with an expected bare `Animal`
result. Reject the mutable dog-array alias and a later wrong-typed push
without changing its established element type. Qualify runtime container
layout and ownership separately before claiming executable support.

The first failure explanation is `append(dogs, animal)`. Record the
invariant array's equality `T = Dog` and the failed obligation that
`Animal` be a subtype of `Dog`. Include the normalized types, formal
identity, reason and two authored argument spans. Compare the structured
result under both evidence orders and assert the human rendering from the
same facts. Qualify any later CLI serialization separately.

Use the experimental explicit-binder lane of the existing
`ProjectHirTypeUnifier.match_local_formals` entry point. Receive checked facts
from the caller and normalize source-backed root type annotations in the
same project snapshot. A relative or absolute single-segment name in this
root context resolves to an exact captured slot or a bounded intrinsic.
Admit the profile's unary `Array` with a clear root name. Check closed
ancestry for single-contribution root classes and accept a distinct
captured unary constructor as an opaque identity for invariant comparison.
Refuse unresolved parents, cycles, reopened classes, root shadowing of the
intrinsic, and incomplete declaration accounting. Keep the ordinary nominal
query and the scalar body and native consumers at their existing boundary.

The expected type of a bare declared result checks a completed substitution
by assignability. It supplies no input facts. Exercise the wrong element in
a second call through the same `append` contract. Checking a receiver's
`push` body and lowering mutable containers require their own admission.

Run the pinned local-inference and unifier specs, the native scalar and
Crystal `forall` guards, and the full suite. Require the positive and negative
witnesses to agree under reordered facts and require the native nested
signature to remain refused. Reverting this slice restores the scalar
matcher without changing the parser or native toolchain manifest.

#### G3 verification

Run the pinned section and then the unfiltered suite.

```sh
python3 scripts/test.py --crystal "$pin" --temp-root "$scratch" -- \
  spec/semantic/adamas_local_generic_inference_spec.cr \
  spec/semantic/project_hir_type_unifier_spec.cr \
  spec/semantic/project_hir/project_hir_typed_call_types_spec.cr \
  spec/semantic/project_hir/project_hir_typed_body_checker_spec.cr \
  spec/frontend/adamas_generic_binder_spec.cr \
  spec/semantic/project_callable_batch_session_spec.cr
python3 scripts/test.py --crystal "$pin" --temp-root "$scratch"
```

Crystal 1.21.1 passed 47 focused examples. The original matcher could
neither wait for an invariant Array input nor report its constraint. A
second regression check keeps bare scalar matching independent of G3
nominal authority. It uses checked scalar facts in a root that declares
`Object`, where G3 must withhold closed nominal evidence. Both fact
arrival orders yield the same substitution or the same structured refusal. The negative Array write keeps the original element type. The
scalar matcher refuses the invariant declaration even when the local
typed matcher admits it.

The unfiltered suite passed 4,989 examples with zero failures, errors,
or pending examples. The private test manifest refreshed the host
`/usr/bin/ld` shim digest and verified the resolved linker and SDK against
the existing lock. The runner removed the private source tree and caches.
[Full suite](</opt/mldata_ssd/adamas-v2/language-frontier-tests/g3-invariance.q6vungwt/full-host-summary.json>).

The S0 parse-only census observed 335 source units, with 324 `Complete`
and 11 `Unsupported`. Every changed compiler unit completed.
`project_hir_type_unifier.cr` advanced from `Unsupported` to `Complete`
and brought seven additional units into the census. The census preserved
prior units without adding discovery or parse diagnostics. It returned `Rejected`
closure and `NotReady` readiness.
[Source census](</opt/mldata_ssd/adamas-v2/language-frontier-tests/g3-census.65y_i1dq/capture-summary.json>).

Refresh these checks when the source profile, nominal or type-key authority,
argument-fact producer, formal matcher, scalar consumer, runner, pin or
target contract changes.

### G4. Add bounded context and nominal constraints

The first slice is [G4a](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#g4a-rigid-scalar-composition).
The declaration check must distinguish `same(x, x)` from `same(x, 1_i32)`
at an `Int32`-only caller. Test equal concrete types with distinct formals,
one inner site under both scalar specializations, ambiguous and invalid
callees and cycles. Check HIR pending requests and native execution.
Roll back this slice by restoring the direct-parameter body restriction
and the original single-demand recording at all consumers together.

#### G4a verification

Run under the pinned Crystal source and target manifest. Recheck after
changes to binder layout, lookup, source ownership, macro admission,
instance identity or native graph validation.

```sh
crystal spec spec/native/adamas_generic_scalar_spec.cr \
  spec/semantic/project_hir/project_hir_typed_body_checker_spec.cr \
  spec/semantic/project_callable_batch_session_spec.cr \
  spec/semantic/project_hir_type_unifier_spec.cr \
  spec/native/native_generic_free_function_spec.cr \
  spec/native/project_native_call_graph_program_spec.cr
```

At `895db467` the direct-return rule rejected the positive forwarder.
During implementation an uncalled conflicting body escaped demand-only
checking, and applying the new rule to every generic broke Crystal
`forall` in an Adamas source unit. Keep both regression controls.
The native harness must print `VALUE 73`, with two `relay`, two `same`
and four `pick` instances. Check the exact conflict span, no output on
refusal, a 64-body chain and the first excessive demand at 65. The cold
checker must retain both inner requests for `same(id(x), x)` and refuse
a foreign formal even in the same snapshot.

At `49049616` a graph calling only `same(7_i32, 7_i32)` still published
beside an uncalled Array or callback definition, or beside an uncalled
mutually recursive pair. Reject unsupported explicit signatures at their
source and cycles at the back edge. Retain the acyclic diamond with a
shared leaf as a control. Re-run the same product tests after changing
the set of admitted declarations.

#### G4b verification

[G4b](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#g4b-contextual-literals)
separates source-owned literal terms from checked nonliteral facts. At
`9af7f12a` a bare empty array required `of`, a direct numeric call could
stay pending, and the result grammar refused `Array(T)`. Recheck the
three boundaries together under the pinned Crystal source and manifest.

```sh
crystal spec spec/frontend/adamas_generic_binder_spec.cr \
  spec/frontend/empty_typed_array_spec.cr \
  spec/frontend/empty_typed_array_shape_spec.cr \
  spec/semantic/adamas_local_generic_inference_spec.cr \
  spec/semantic/adamas_generic_constraints_spec.cr \
  spec/semantic/project_hir_type_unifier_spec.cr \
  spec/native/adamas_generic_scalar_spec.cr
```

Require agreement with the ordered-pair reference sets, the same result
under reversed fact delivery, a source-local annotation or range error and
no output on failure. Keep Crystal `forall`, raw hook coverage, rigid
declaration checks and the scalar instance domain intact. Roll back
literal matching, the result and empty-array syntax and the diagnostic
consumer together if these checks diverge.

#### G4c verification

Run the [callback matcher](../spec/semantic/adamas_generic_callback_spec.cr),
[Proc parser](../spec/frontend/proc_literal_spec.cr),
[ownership](../spec/frontend/proc_literal_owner_guard_spec.cr) and
[native refusal](../spec/native/adamas_generic_scalar_spec.cr) suites
together with the G4b cases. Compare the inferred types, source spans
and invocation sites for reversed chains. Exercise a missing ordinary
fact, an unanchored cycle, an explicitly narrower parameter and a repeated
invocation with equal concrete types. Reuse the same declaration across
an allocating caller and a `no alloc` caller. Require a fresh decision
for each site. A successful local check still refuses native publication.

Rollback removes the inferred parameter alternative, callback obligations
and refusal detail together. Preserve G4b literal checks and G2's typed
Proc syntax and binder inventory. See the
[G4c scope](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#g4c-contextual-callbacks).

#### G4d verification

Run the [parser](../spec/frontend/adamas_named_constraint_spec.cr),
[member checker](../spec/semantic/adamas_contract_members_spec.cr),
[constraint matcher](../spec/semantic/adamas_named_constraint_spec.cr)
and [native boundary](../spec/native/adamas_generic_scalar_spec.cr)
with the G1–G4c suites. See [the contract](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#g4d-named-constraints).
Compare the ordinary overload and abstract member handles for two
implementing types. Only the concrete member target may change. Reverse
helper order, drop the ordinary overload, remove all calls, break an
unused implementation, shadow the contract with an unrelated one,
reopen the owner and try to supply it from a second module. Keep raw
coverage partial and reject native publication on both success and error.

Rollback removes the signature clause, local declaration check,
conformance evidence and native guard together. Keep the G4c proof
and the scalar matcher's bare signature boundary.

#### Later selection checks

With a bounded multi-candidate fixture, reverse two concrete array
overloads of `decode`. Require the same ambiguity and authored annotation
site for `decode([])` and select the `Int32` overload for
`decode([] of Int32)`. When virtual dispatch is admitted, call the
override through the base-typed receiver. Run a valid call chain and its late-invalid variant with the
deterministic checking and recovery limits. The clean and warm invalid
builds must report the same primary diagnostic at the same authored span.
Repair the operand and require a matching successful result. Leave structural
requirements and open dispatch at their
[guard boundary](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#three-ways-to-express-a-generic-signature).

### G5. Generalize the narrow private declaration

[G5](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#g5-private-declaration-inference)
derives one formal from a direct private parameter return. At `1be365b0`
the matcher could not apply this declaration to an integer argument.
The index now retains the declaration proof or a request for annotations
before inspecting any demand. Keep recursion closed. Any later recursion
slice must separate repeated-instance cycles, cyclic type terms and
ever-growing specializations against the work budget.

#### G5 verification

Run these checks with the pinned compiler and native manifest alongside
the G1–G4 suites.

```sh
crystal spec spec/semantic/adamas_private_generic_signature_spec.cr \
  spec/native/adamas_private_generic_validation_spec.cr \
  spec/native/adamas_generic_scalar_spec.cr \
  spec/semantic/project_callable_batch_session_spec.cr \
  spec/native/project_native_call_graph_program_spec.cr
```

Compare the normalized signature across 18 arrangements of consumers,
including an invalid call and the empty set. Reverse the test by changing
the body to a constant or an unstated operation. Check that the request
for annotations still points at the declaration after the last caller is
removed. Run both scalar instances through a single explicit generic
caller. Substitute a foreign body, a read of the wrong slot at the exact
source span and a well-typed constant from the caller. Try an imported
private function and check that no failed build publishes an artifact.

Rollback removes the private proof, its matcher and graph consumers,
admission guards and publication checks together. Keep the existing
explicit binder, named constraints and Crystal profiles unchanged.

### G6a. Specialize static arrays

[G6a](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#g6a-staticarray-specializations)
separates type and constant arguments. At `b155ae9c` a scheduled worker
could take `StaticArray(Int32, 3)` but rejected `Batch(Int32, 3)` because
the resolver treated the second argument as a type. Read the roles from
stored fields, then specialize each demand in the declaring scope.

#### G6a verification

Run with the pinned compiler and matching target manifests.

```sh
crystal spec spec/semantic/adamas_static_array_type_spec.cr \
  spec/semantic/adamas_private_generic_signature_spec.cr \
  spec/native/adamas_static_array_specialization_spec.cr \
  spec/native/adamas_scheduler_{payload,results,settlement,module_types}_spec.cr
crystal spec spec/native/adamas_scheduler_linux_spec.cr \
  -e "static array specializations"
```

Compare bracket and constructor annotations. Reorder forwarded lengths
through two later declarations and try an ungrounded cycle. Change the
element and extent without changing the word count. Change an imported
alias with the consumer held fixed. Check the original capture separately. Exercise
a suspending fill once, spawn snapshots, typed outcomes, scope exit and
the word budget. Break the C carrier and size checks independently.
Require clean refusal before publication. Check both Linux object
architectures and the zero-byte heap report separately from host execution.

Rollback removes constant substitution, the HIR key and its binding
admission, the scheduler layout and its projection and ABI consumers
together. Preserve literal array and task-local read-buffer behavior.

### G6b. Export generic value structs

At `1f899459` the scheduler rejected every exported generic struct.
Removing that guard alone would skip the export check on specializations.
The shared nominal index also merged disjoint Adamas declarations and
reported a generic header conflict as incomplete macro admission.
[G6b](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#g6b-exported-generic-value-structs)
separates file registration, open interface checks and concrete layout
checks. Keep the macro admission gate and Crystal reopening checks intact.

#### G6b verification

Run with the pinned compiler and matching target manifests.

```sh
crystal spec spec/native/adamas_scheduler_generic_module_spec.cr \
  spec/semantic/{nominal_index,project_nominal_index}_spec.cr \
  spec/native/project_native_macro_admission_spec.cr \
  spec/native/adamas_scheduler_module_types_spec.cr
crystal spec spec/native/adamas_scheduler_linux_spec.cr \
  -e "imported generic value"
```

Exercise a diamond, three unrelated identical headers, a disjoint header
change and a genuine reopening conflict. Reverse imports around a
same-named enum with an explicit base. Only the enum's registration
should have uncertain compatibility. Reverse type and extent roles
through a dependency edit. Check both the original capture and a fresh
one with the same consumer. Refuse invalid fixed extents, hidden types,
borrowed storage, scoped handles and an executable initializer at the
owning source span without publishing output. Exchange copies through a
task and a queue. Run the imported record client with the heap observer
in debug and release. Match native and replay outcomes and check FIFO
and cancellation in the replay trace. Check the
explanation and published ELF independently on each Linux target. Inject an unused
allocation in the generated AArch64 step before optimization and require
`NoAllocUnproven` without an output directory.

Rollback restores the export guard and the previous registration and
visibility rules together. Keep private G6a layouts and whole-program
allocation checks intact.

### G6c. Move-only generic structs

At `ecb6f1ea` an owned buffer could move directly to a worker but
`Packet(ByteBuffer)` failed the copyable type check. Making the pointer
a regular frame value would let implicit copies outlive its owner.
[G6c](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#g6c-move-only-generic-structs)
keeps one task cleanup slot. A pending move disarms the name while the
slot stays armed through later operands. The receiving task takes over
only after successful admission.

#### G6c verification

Use the pinned compiler and matching native manifests on the hosted
macOS target. The last command checks the unchanged Linux value profile.

```sh
crystal spec spec/native/adamas_scheduler_generic_owner{,_lifetime}_spec.cr
crystal spec spec/native/adamas_scheduler_{owned_*,slice_*,write_*,heap_*,buffer_*}_spec.cr \
  spec/native/adamas_scheduler_{generic_module,module_types,async,async_composition,payload,value_contract,results,pattern}_spec.cr \
  spec/native/adamas_static_array_specialization_spec.cr
crystal spec spec/native/adamas_scheduler_linux_spec.cr -e "imported generic value"
```

* Reverse the order of copyable and owning applications of one template.
  Check nested metadata and byte projections before and after suspension.
  Move a multiword owner before, between and after other worker arguments.
  Read from a real descriptor to catch a shifted formal. Reject implicit
  copies, stale names, stale projections, conflicting views, wrong concrete
  types and `no alloc` ownership without publishing an artifact.
* Suspend first in the last constructor field, then in the last worker
  argument after moving the wrapper. For each, check success, typed
  failure, cancellation and overflow. Inject allocation
  failure and exhaust task slots. Cancel during I/O, propagate an
  unobserved error and reuse worker slots. Check native statuses and
  cleanup in debug and release with the heap interposer.
* In the loop test require 203 allocations, 203 releases, a peak of
  one additional live object and the initial live count at return.
  Separately check that `explain` charges 19 held bytes plus 17 child
  bytes during pending construction and records one worker transfer.

Rollback removes the owning specialization path, projections and loan
bindings together. Preserve raw buffer cleanup, G6b copyable imports
and the invocation-wide allocation guard.

### G6d. Multiple owners and field moves

At `878ec8e9` the second allocation and a repeated owning parameter
each failed before execution. A single pointer and a scalar heap charge
cannot distinguish equal-typed fields. [G6d](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#g6d-multiple-owners-and-field-moves)
keeps a stable slot per live resource, an ordered cleanup list and
compile-time provenance for owner-relative views.

#### G6d verification

Use the hosted toolchain and repeat the [G6c regression commands](#g6c-verification).

```sh
crystal spec spec/native/adamas_scheduler_multi_owner*_spec.cr
crystal spec spec/cli/explain_heap_spec.cr
```

* Compare equal-sized buffers with different contents across two helper
  arguments. Hold a view of one field while moving its sibling. Check
  nested moves, reversed constructor inputs, worker remapping and slot
  reuse. Reject stale aliases, partial whole moves, erased parameters,
  conflicting loans and owning specializations under `no alloc`.
* Trace native allocation attempts and frees by pointer and request
  size in debug and release. Reverse the input order and interrupt the
  third argument. Check the opposite order after moving out the first
  field. Inject failure into the second inline allocation and require
  exactly one free for the successful first allocation. Exhaust the
  scheduler before launching a two-owner worker. Require the task
  limit status and both frees, in parent order.
* Index different-length siblings in both orders under a loop bound
  derived from the longer buffer. Require a checked trap at the first
  invalid index. Use the shorter bound as a successful control.
* Check live capacity sums, partial handoff and repeated launches against
  the reported upper bound. Round-trip a multi-owner baseline with a
  peak above the single-owner limit. Keep unknown requests unbounded.
* Pass a sibling slice through a suspended read into the extracted
  field. Require the original and replacement bytes in the output.
  Changing the slice to alias the destination must reject the write.
  While two sibling buffers are live, match a third allocating read.
  Check success, EOF, truncation and a failed descriptor read. Require
  both previous buffers to retain their original bytes in every case.

Rollback restores the G6c single-slot admission rules, expression
lowering, heap accounting and task layout together. Retain the original
whole-program allocation checks and copyable module profile.

### G6e. Inferred loan ends

A lexical block can contain a complete read, a final consumer and a refill.
[G6e](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#g6e-inferred-loan-ends)
tracks the last use of each binding independently. Preserve the existing
owner transitions, access checks, task ABI and cleanup paths.

#### G6e verification

Run with the pinned compiler and native toolchain manifest.

```sh
crystal spec spec/native/adamas_scheduler_loan*_spec.cr spec/native/adamas_scheduler_linux_spec.cr -e G6e
crystal spec spec/native/adamas_scheduler_{generic_owner*,multi_owner*,owned_*,slice_*,write_*,heap_*,buffer_*,records,csv,format*,listen,multiplex*}_spec.cr
crystal spec spec/cli/explain_{heap,suggest}_spec.cr
```

* [Move and refill tests](../spec/native/adamas_scheduler_loan_ends_spec.cr)
  read a subslice, transfer a sibling, move the last field to a worker
  and count allocations and frees. Reuse the slot for different bytes.
  A later read through the old name must fail at the conflicting release.
* Exercise both branch outcomes, a shadowed binding, a loop-local view,
  a loop guard, listener re-entry, return, typed failure, `next`, `break`
  and cancellation. Verify the failure payload from the refilled buffer.
  Reject a stale read in that payload and a task taking both a slice
  and its owner.
  Keep an iterator pinned even if the loop item goes unused.
* [Native pipes](../spec/native/adamas_scheduler_loan_io_spec.cr) check the
  bytes sent before a refill and the bytes read afterward. Require zero
  heap events. Refuse replacement while a later operand, suspended call
  or successor still needs the original view.
* [Linux cross-compilation](../spec/native/adamas_scheduler_linux_spec.cr)
  checks the allocator-free report and published ELF object for x86-64
  and AArch64 after an imported slice consumer. Inject `malloc` into
  `ad_step` and require `NoAllocUnproven` before publication.
* The [heap advisor](../spec/cli/explain_suggest_spec.cr) may propose a
  release at a yield after the last use of a subslice. Retain another
  use past the yield and require it to suppress the suggestion.

Rollback restores G6d's lexical loan checks and advice together. Keep
the restrictions of that profile on escaping views and cross-branch moves.

### G6f. Conditional moves and drop at joins

For [G6f](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#g6f-conditional-moves-and-drop-at-joins),
a task can transfer one field on an arm, keep another usable after
the join and drop exactly the owners left on the selected path.
Keep ownership of byte storage separate from borrow liveness.

#### G6f verification

Run with the pinned compiler and native toolchain manifest.

```sh
crystal spec spec/native/adamas_scheduler_{branch*,loan_ends,owned_contract}_spec.cr -e G6f
crystal spec spec/native/adamas_scheduler_{generic_owner*,multi_owner*,owned_*,loan*,heap_*,pattern,results,async_composition,module_async}_spec.cr
crystal spec spec/cli/explain_{heap,suggest}_spec.cr
crystal spec spec/native/adamas_scheduler_linux_spec.cr -e G6e
```

* The [native trace](../spec/native/adamas_scheduler_branch_drop_spec.cr)
  checks allocation identities and free order in debug and release.
  A third allocation distinguishes arm cleanup from delayed task
  cleanup. Include a return, an untouched path and an awaited handoff.
  Inject failure of a 23-byte allocation after a move. Only the two
  initialized buffers should drop. On success the 23-byte buffer must
  drop first.
* The [ownership tests](../spec/native/adamas_scheduler_loan_ends_spec.cr)
  exercise a failed guard, a missing else, nested jumps, typed failure,
  cancellation, loop-local ownership and the last available slot.
  Read an unaffected sibling. Reject a stale field or whole-owner use
  and a conflicting loan. Keep conditional operands and allocating
  `no alloc` bodies excluded. G6g extends the loop and scope rules.
* The [heap tests](../spec/native/adamas_scheduler_branch_heap_spec.cr)
  compare a possible surviving 11-byte owner with a consumed one before
  a 13-byte allocation. Require 24 bytes and two parent slots versus
  13 bytes and one slot. Repeat with a worker and check transfer counts.
  Move an error arm before the allocating `ok` pattern and overwrite its
  pending capacity with a smaller request. The successful arm still
  requires 11 + 17 + 13 bytes in three slots.
* Rerun CLI heap budgets and advice, descriptor transfer guards and
  the G6e allocation-free refill and injected-allocation rejection on
  the Linux object path.

Rollback restores the G6e restriction on consuming outer bindings,
the previous branch lowering and heap accounting together. The task
ABI and runtime cleanup protocol are unchanged.

### G6g. Ownership across loops and scopes

For [G6g](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#g6g-ownership-across-loops-and-scopes),
track the destination block, loop and scope on every rebind. Check
explicit and implicit repeats against the ordered entry state. Keep
exit states separate from the backedge check.

#### G6g verification

Run with the pinned compiler and native toolchain manifest.

```sh
crystal spec spec/native/adamas_scheduler_{edge_drop,loan_ends,branch_heap,owned_contract}_spec.cr -e G6g
crystal spec spec/native/adamas_scheduler_{edge_drop,branch_drop,multi_owner_lifetime}_spec.cr
crystal spec spec/native/adamas_scheduler_{generic_owner*,multi_owner*,owned_*,loan*,branch*,heap_*,pattern,results,async_composition,module_async,scope*,listen,multiplex*,slice*,records,csv,fragments}_spec.cr
crystal spec spec/cli/explain_{heap,suggest}_spec.cr
crystal spec spec/native/adamas_scheduler_linux_spec.cr -e G6e
```

* The [native trace](../spec/native/adamas_scheduler_edge_drop_spec.cr)
  compares pointer identity, size and release order in debug and release.
  Check a nested break, zero trips, cancellation on either side of a move,
  a transferred child and a break through its scope. Release an outer
  field, reuse its slot inside the loop and require the replacement to
  drop before the next allocation on both break and cancellation. Fail
  allocation after a move and on the next iteration with a moved or
  retained first item.
* The [ownership tests](../spec/native/adamas_scheduler_loan_ends_spec.cr)
  distinguish an inner break from an outer repeat and an inner cancellation
  from one that leaves the loop. Cover loans on a breaking edge, repeated
  handlers, forwarding a worker parameter and a skipped literal body.
  Reject any repeat after a move or release, including a reused slot.
* The [heap probes](../spec/native/adamas_scheduler_branch_heap_spec.cr)
  require 24 bytes and two slots when the original 11 bytes can survive
  a 13-byte request, versus 13 bytes and one slot when every exit consumed
  the first owner. Include a cancelled scope with a returning alternative,
  the only break of an unconditional loop and a drained child.
* Check [write destinations and the allocation gate](../spec/native/adamas_scheduler_owned_contract_spec.cr),
  CLI budgets and advice, and the G6e Linux fixed-buffer and injected
  allocation probes. Keep existing descriptor restrictions.

Rollback restores G6f branch joins and the rejection of outer moves in
loops and nested scopes together. The runtime and task ABI are unchanged.

### G6h. Reinitializing a moved field

For [G6h](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#g6h-reinitializing-a-moved-field),
reserve storage for a targeted leaf and distinguish a vacant field
from a consumed binding. Check the destination independently of the
right-hand side. The latter can suspend, fail or consume a second owner.

#### G6h verification

Use the pinned compiler and native toolchain manifest.

```sh
crystal spec spec/native/adamas_scheduler_{refill_drop,loan_ends,branch_heap,owned_contract}_spec.cr -e G6h
crystal spec spec/native/adamas_scheduler_{refill_drop,edge_drop,branch_drop,multi_owner_lifetime}_spec.cr
crystal spec spec/native/adamas_scheduler_{generic_owner*,multi_owner*,owned_*,loan*,branch*,heap_*,pattern,results,async_composition,module_async}_spec.cr
crystal spec spec/native/adamas_scheduler_{scope*,listen,multiplex*,slice*,records,csv,fragments}_spec.cr
crystal spec spec/native/adamas_scheduler_{buffer*,format*}_spec.cr
crystal spec spec/cli/explain_{heap,suggest}_spec.cr
crystal spec spec/native/adamas_scheduler_linux_spec.cr -e G6e
```

* The [pointer traces](../spec/native/adamas_scheduler_refill_drop_spec.cr)
  compare explicit and implicit repeats, OOM with the old owner live or
  already freed, a joined worker and an inner cancellation. At a shared
  release, require the 23-byte replacement to drop before its 17-byte
  sibling. On the untouched path the sibling drops before the original
  11-byte field. Compare zero, one and two iterations before each of
  normal exit, failed allocation and cancellation. Exercise EOF,
  truncation, parked cancellation, a trap
  and an unobserved typed error with the exact-read client.
* The [source probes](../spec/native/adamas_scheduler_loan_ends_spec.cr)
  exchange two fields three times with exactly two allocations and two
  frees. Include nested metadata, worker parameters, sibling loans, a
  common vacancy at a match join, a caught allocation failure, a
  whole handoff after reversed initialization and an extra temporary.
  Reject a skipped restoration, stale read, alias
  overwrite, ownership through a loan, nested allocation in an operand
  without a binding and an allocating invocation promising `no alloc`.
* The [heap probes](../spec/native/adamas_scheduler_branch_heap_spec.cr)
  start with 11 and 17 bytes. A 29-byte replacement must raise the
  next iteration's peak with a 40-byte temporary to 86 bytes, even
  after an immediate join. Require 51 bytes with a later 5-byte request,
  75 with overlapping generations and an unknown bound for a dynamic
  request. Check an exchange cycle and the slot count on direct release.
  Repeat the CLI, buffer and object-proof checks above.

Rollback removes field initialization, descriptor relocation, selective
cleanup and capacity widening together. G6g's repeat equality remains
in force. The public ABI and `no alloc` eligibility are unchanged.

### G6i. Reinitializing an owning subtree

For [G6i](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#g6i-reinitializing-an-owning-subtree),
extend field initialization to a complete, exactly typed replacement.
Reserve all covered descriptors and distinguish a moved aggregate from a
collection of independently vacated leaves. Group the changes to the drop
order for each whole move. Keep fallible evaluation outside the final
installation step.

#### G6i verification

Use the same pinned compiler and native manifest as G6h.

```sh
crystal spec spec/native/adamas_scheduler_{subtree_drop,refill_drop,loan_ends,branch_heap}_spec.cr -e G6i
crystal spec spec/native/adamas_scheduler_{subtree_drop,refill_drop,edge_drop,branch_drop,multi_owner_lifetime}_spec.cr
```

Repeat the [G6h regression commands](#g6h-verification) for ownership,
scopes, buffers, CLI heap explanations and Linux object checks.

* In the [native client](../spec/native/adamas_scheduler_subtree_drop_spec.cr),
  trace addresses and capacities in debug and release. At the same
  installation site, changing just the registration order must reverse
  the frees of the old 17- and 23-byte survivors. Force OOM at each of
  the three replacement allocations. At a channel rendezvous, cancel
  a task moving a three-field aggregate. Require 23, 17, 11 on cleanup.
  The [interrupted read](../spec/native/adamas_scheduler_refill_drop_spec.cr)
  exercises a staged operand, a live survivor, an extracted owner and
  a partially filled buffer through cancellation and typed failures.
* The [source cases](../spec/native/adamas_scheduler_loan_ends_spec.cr)
  exercise local and worker transfers inside the constructor, reads
  before release, metadata after enclosing writes, exchanges, repeats,
  cancellation and branch joins. Reject live or uncertain destinations,
  deeper writes after a whole move, live loans and different types with
  identical storage.
* The [heap checks](../spec/native/adamas_scheduler_branch_heap_spec.cr)
  require 104 bytes when two generations of 23 and 29 bytes overlap,
  102 with a later 50-byte temporary, and 59 after a completed transfer.
  Reject a finite claim for an unknown capacity. A move cycle must
  terminate without dropping either possible field size.

Rollback removes subtree initialization, depth tracking and projected
metadata snapshots together. Keep the G6h leaf contract, public ABI
and invocation-wide allocation check intact.

### G6j. Reinitializing a local owning structure

For [G6j](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#g6j-reinitializing-a-local-owning-structure),
index later writes in the declaring task and block. Preserve the
binding's scope and reserve its leaves at depth zero. Use the same
checked installation as a nested subtree.

#### G6j verification

Use the pinned compiler and native manifest. Repeat the [G6h regression
commands](#g6h-verification) and the native lifetime suite below.

```sh
crystal spec spec/native/adamas_scheduler_{subtree_drop,refill_drop,loan_ends,branch_heap}_spec.cr -e G6j
crystal spec spec/native/adamas_scheduler_{subtree_drop,refill_drop,edge_drop,branch_drop,multi_owner_lifetime}_spec.cr
```

* The [source cases](../spec/native/adamas_scheduler_loan_ends_spec.cr)
  exchange whole locals, retain an extracted tag and slice, restore
  a worker parameter on its first assignment and replace an owner
  while the previous generation is in another task. Reject potentially
  intact targets, stale reads, deeper writes after whole release,
  outstanding loans, captures, incomplete values, skipped refills and
  an allocating worker under `no alloc`.
* The [native traces](../spec/native/adamas_scheduler_subtree_drop_spec.cr)
  check pointer identity and free order for whole and partial moves,
  release and failure of the second allocation. In both debug and
  release, [interrupt a replacement](../spec/native/adamas_scheduler_refill_drop_spec.cr)
  during an exact read. Check cancellation, typed errors and cleanup
  after the replacement becomes visible.
* The [heap cases](../spec/native/adamas_scheduler_branch_heap_spec.cr)
  require six slots and a 104-byte bound across two generations of
  23 and 29 bytes. Changing a capacity to an unknown input must remove
  the finite bound. Two sibling declarations with the same name need
  only two slots. With 61 other buffers, two reserved slots leave room
  for only the first of two staged buffers. A worker holding 11 and 17
  bytes while the caller builds its replacement from 5 and 7 bytes
  gives a 40-byte peak. The 11- and 17-byte permutation needs only its two
  original allocations. A later 31-byte request sees a conservative
  bound of 65 bytes, since either field can hold 17.

Rollback removes whole-local write indexing and assignment admission
together. Retain the G6i subtree checks and installation semantics.

### G6k. Whole structure initialization after conditional moves

For [G6k](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#g6k-whole-structure-initialization-after-conditional-moves),
carry a vacancy proof per reserved root through ownership joins. Check
for an intact path before staging a replacement. Clear the proof on
publication and preserve the field and subtree access rules.

#### G6k verification

Use the pinned compiler and native manifest. Repeat the [G6h regression
commands](#g6h-verification) and run the following checks.

```sh
crystal spec spec/native/adamas_scheduler_{subtree_drop,refill_drop,loan_ends,branch_heap}_spec.cr -e G6k
crystal spec spec/native/adamas_scheduler_{subtree_drop,refill_drop,edge_drop,branch_drop,multi_owner_lifetime}_spec.cr
```

* The [join test](../spec/native/adamas_scheduler_subtree_drop_spec.cr)
  lowers 729 programs. Each of three leaves has eight possible absence
  patterns over three exits, plus the case where all three release it
  and a later assignment fills it. Compare acceptance against the
  remaining vacancies on each concrete path.
* In the same suite, check pointer identities and reverse registration
  order for both sides of `if`, three `match` arms, a prior field refill
  and failures at each constructor allocation. In debug and release
  [interrupt an exact read](../spec/native/adamas_scheduler_refill_drop_spec.cr)
  with old and staged buffers present.
* The [source probes](../spec/native/adamas_scheduler_loan_ends_spec.cr)
  cover worker arguments, repeated transfers, cancellation, loop exits,
  common repairs and independent roots. Reject an intact alternative,
  a conditional source, a moved ancestor, a live view, a stale proof,
  a 65th descriptor and transitive allocation under `no alloc`.
* The [heap probe](../spec/native/adamas_scheduler_branch_heap_spec.cr)
  charges both possible survivors and both staged buffers. With field
  bounds of 23 and 29 bytes, require four slots, four allocation sites
  and a conservative peak of 104 bytes. An unknown size must remove
  the finite bound. After release a 131-byte request stands alone.

Rollback restores the G6j refusal of conditional destinations and
removes the extra join fact. Retain the guarded runtime cleanup.

### G6l. Conditional restoration of nested structures

For [G6l](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#g6l-conditional-restoration-of-nested-structures),
check vacancy inside the exact destination and ancestor availability
on every continuing path. Invalidate all overlapping vacancy proofs at
publication. Preserve independent sibling proofs and live sibling views.

#### G6l verification

Use the pinned compiler and native manifest. Repeat the [G6h regression
groups](#g6h-verification) and check both the nested and root cases.

```sh
crystal spec spec/native/adamas_scheduler_{subtree_drop,refill_drop,loan_ends,branch_heap}_spec.cr -e G6l
crystal spec spec/native/adamas_scheduler_{subtree_drop,refill_drop,edge_drop,branch_drop,multi_owner_lifetime}_spec.cr
```

* The [join oracle](../spec/native/adamas_scheduler_subtree_drop_spec.cr)
  lowers 1,458 programs. Each of three exits can release any subset of
  two nested fields and an outside sibling, or release the parent.
  Try the child assignment alone and with a subsequent parent assignment.
  Compare against the concrete holes on each path. Retain G6k's 729
  separate cases for root initialization and common leaf repairs.
* In debug and release, compare the addresses and free order of the
  same nine allocations across moves, a whole child release and injected
  failures at each new operand. Two siblings must outlive publication.
  The traced live payload peaks are 242 and 256 bytes after opposite
  moves, 202 after whole child release and 148 when replacement is
  skipped. The same program must report a conservative 363-byte bound
  including widened capacities for old and new generations.
  [Interrupt an exact read](../spec/native/adamas_scheduler_refill_drop_spec.cr)
  after staging a buffer and check cancellation, EOF and typed errors.
* The [loan and ownership probes](../spec/native/adamas_scheduler_loan_ends_spec.cr)
  include identical offsets at three depths, a parent move hidden by
  another join, two independent subtrees, a live overlapping loan, a
  disjoint view, a moved operand from the target, loop repeats, breaks,
  scope cancellation and a transitive `no alloc` rejection.
* The [heap checks](../spec/native/adamas_scheduler_branch_heap_spec.cr)
  require a 104-byte bound across repeats with four slots, an unknown
  bound for a dynamic operand and a 131-byte peak after release.

Rollback restores G6k's root-only proof and the refusal of conditional
nested writes. Keep G6i's staging and guarded cleanup.

### G6m. Last uses in nested loops

For [G6m](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#g6m-last-uses-in-nested-loops),
distinguish jumps bound by a nested statement from jumps that can
reach an enclosing continuation. Keep all reads, including headers
and guards. Suppress implicit fallthrough only when every arm exits.

#### G6m verification

Use the pinned compiler and manifest. Repeat the [G6h regression
groups](#g6h-verification) and the following checks.

```sh
crystal spec spec/native/adamas_scheduler_{loan_ends,csv,linux}_spec.cr -e G6m
crystal spec spec/native/adamas_scheduler_{subtree_drop,refill_drop,edge_drop,branch_drop,multi_owner_lifetime}_spec.cr
```

* [Loan probes](../spec/native/adamas_scheduler_loan_ends_spec.cr)
  compare the same refill before an inner `next` with an outer `break`
  or a real repeat. Restoring a field must not revive its old alias.
  Check a fresh alias per iteration, balanced owner releases, fixed
  storage without heap calls, both listener nestings and event order.
* Compare [scheduler lowering](../spec/support/scheduler_lowering.cr)
  against 500 combinations. Each of three arms in an `unless` and a
  guarded `match` can break, repeat, cancel, return or fall through.
  Independently toggle reads on the break and cancellation targets.
  A repeat or fallthrough always returns to the original read.
* Reject a reachable read via a guard, one continuing arm, a loop
  test, a sibling jump, an outer successor or a cancellation across
  loops. Check that `break` and `next` can cross task scopes. For
  negative probes require the loan diagnostic in debug and release
  and no published artifacts.
* [CSV](../spec/native/adamas_scheduler_csv_spec.cr) reuses a buffer
  after reading its original prefix, then takes `next` in both row
  and field loops. Compare native pipes and replay partitions with
  the whole-input oracle, including malformed input and I/O errors.
* [Linux object checks](../spec/native/adamas_scheduler_linux_spec.cr)
  require an imported slice consumer followed by a nested refill to
  report `no alloc` and zero peak heap bytes, then publish a checked
  ELF object on each of AArch64 and x86-64. Inject `malloc` into
  `ad_step` on AArch64 and require `NoAllocUnproven` before publication.

Rollback restores G6e's conservative indexing and direct exits. Keep
the owner checks on real backedges and the runtime cleanup unchanged.

### G6n. Loans under shadowing

For [G6n](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#g6n-loans-under-shadowing),
exclude only ordinary mentions that resolve to a different binding.
Protect continuation reads independently of local spelling. Use the
parser's payload walk, then the resolved binding sets during lowering.

#### G6n verification

Use the pinned compiler and manifest. Repeat the [G6h regression
groups](#g6h-verification) and the [G6m cleanup checks](#g6m-verification).
Include continuations and settlement when testing task outcomes.

```sh
crystal spec spec/native/adamas_scheduler_{loan_ends,csv,linux}_spec.cr -e G6n
crystal spec spec/native/adamas_scheduler_{continuation,settlement}_spec.cr
```

* [Binding probes](../spec/native/adamas_scheduler_loan_ends_spec.cr)
  check a refill before a guarded match, reuse of an old field slot,
  nested enum and outcome payloads, repeated event delivery in order,
  `spawn` capture of the scalar binding and `then`. Check exact values
  and balanced allocations. Require zero heap traffic in fixed storage.
* For two aliases and one scalar, choose each of two nested binders
  independently. Read either alias name at depth zero, one or two.
  Place the refill before the match or in the innermost arm. All
  108 cases must agree with lexical lookup at the read.
* Require a loan diagnostic before publication in debug and release
  for a real subject, receiver, other alias, cursor pin or successor
  read, including `next`, `break`, cancellation and a different handler.
  Pair bare outcome tags and `on message` with real same-named reads.
  Check that `when ok` binds a known integer, then shadow that integer
  with a completion parameter. A read of the original slice named `ok`
  under the completion tag must prevent refill. Repeat for a stored
  settlement with no error type. As negative controls, ignore hidden
  jump destinations, trust a shadowed subject's type or classify an
  infallible settlement as an ordinary enum. Each change must admit
  a stale read and fail a test.
* [CSV](../spec/native/adamas_scheduler_csv_spec.cr) shadows the prefix
  with a row, then the row with a field. Check native pipes against
  replay and reject a later prefix read. The [Linux project](../spec/native/adamas_scheduler_linux_spec.cr)
  uses an imported slice consumer and a guarded match after refilling.
  Require zero peak heap, `no alloc`, AArch64 and x86-64 ELF objects
  and rejection of `malloc` injected into `ad_step` on AArch64.

Rollback returns to G6m's conservative indexing of all same-named
variables. Keep its jump targets, the caller's pins and runtime cleanup.

### G6o. Last uses across task scope exits

For [G6o](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#g6o-last-uses-across-task-scope-exits),
distinguish a jump across a task scope from a cancellation caught
by that scope. Only remove the implicit successor. Keep each jump's
operands and destination loans.

#### G6o verification

Use the pinned compiler and manifest. Repeat the [G6n regression
groups](#g6n-verification), including cleanup, streaming, owner
replacement, continuations and settlement.

```sh
crystal spec spec/native/adamas_scheduler_{loan_ends,csv,linux}_spec.cr -e G6o
```

* [Native clients](../spec/native/adamas_scheduler_loan_ends_spec.cr)
  check the zero-trip read, a nested return and break, an inner
  cancellation followed by an outer return, the first event delivered
  by a listener and the exact payload of a propagated `try await` error.
  Require zero heap traffic on fixed storage. Release and replace a
  field, then compare a fresh loan each iteration with an illegal read
  through the old generation. Check allocation and release counts.
* Vary the destination of an earlier cancellation and the presence of
  a post-loop read. Choose each of three arms from `return`, `break`,
  `next`, `scope.cancel` and normal completion. All 500 programs must
  lower with the write removed. With the write present, reject exactly
  those with a path to another read. A rejected program must report a
  loan conflict. In a scratch copy, ignoring cancellations must admit
  stale reads. Charging a nested cancel to the outer scope must reject
  a safe refill.
* [CSV](../spec/native/adamas_scheduler_csv_spec.cr) compares native
  pipes and replay for `position = try await feed.each_csv_row(buffer)`
  followed by a scoped break. A cancellation inside the iterator must
  protect the earlier prefix on repeat, including in an assignment.
* The [Linux project](../spec/native/adamas_scheduler_linux_spec.cr)
  reads a slice across a module boundary and refills before a nested
  cancellation and outer break. Require `no alloc`, zero peak heap,
  AArch64 and x86-64 ELF publication and rejection of injected `malloc`
  on AArch64 before publishing the object.

Rollback treats a final task scope as possibly continuing. Keep G6m
jump targets, G6n lexical lookup, drop order and runtime scope handling.

### G6p. Reachable loan uses

For [G6p](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#g6p-reachable-loan-uses),
collect last uses and possible exits together. Stop at a dead suffix
but keep the destinations of all earlier jumps. Test both an invalid
early overwrite and a valid reuse that a purely syntactic scan rejects.

#### G6p verification

Use the pinned compiler and manifest. Repeat the [G6o regression
groups](#g6o-verification) and run the new probes.

```sh
crystal spec spec/native/adamas_scheduler_{loan_ends,csv,linux}_spec.cr -e G6p
```

* [Native clients](../spec/native/adamas_scheduler_loan_ends_spec.cr)
  exercise both flags, typed failure payloads, listener delivery,
  short-circuit operand order, scalar match alternatives and guards.
  Check zero heap traffic for fixed storage and exactly three allocations
  and releases for field replacement. Keep cursor pins, assignment
  types and guard purity enforced even inside dead code.
* Vary `if` and `unless`, three test values, two independent arms
  with five possible actions each and an optional read after the loop.
  Each arm ends with a read that only normal completion can reach.
  All 300 programs must lower without the conflicting write. With it,
  require a loan diagnostic exactly when a selected path can read
  again. In a scratch copy, dropping earlier exits or skipping the
  left Boolean operand must admit stale reads. Counting dead suffixes
  must reject valid clients.
* [CSV](../spec/native/adamas_scheduler_csv_spec.cr) compares native
  pipes and replay for an assigned record read. A cancellation after
  `next` cannot repeat the outer read. A possible cancellation before
  `next` protects the old prefix.
* The [Linux project](../spec/native/adamas_scheduler_linux_spec.cr)
  passes a slice across a module boundary, refills it and references
  the old view in a false arm and after a return. Require zero peak
  heap, `no alloc`, AArch64 and x86-64 ELF publication and rejection
  of injected `malloc` on AArch64 before publication.

Rollback restores G6o's conservative last-use scan. Leave lowering,
ownership, drop order and runtime dispatch intact.

### G6q. Known local values in loan analysis

For [G6q](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#g6q-known-local-values-in-loan-analysis),
let the compiler reuse storage after a read guarded by a local is
proven impossible. Reject a write if even one continuing path can
still read the original storage.

#### G6q verification

With the pinned native toolchain, run the focused checks and repeat
the G6m through G6p suites after changing the shared traversal.

```sh
crystal spec spec/native/adamas_scheduler_{loan_ends,csv,linux}_spec.cr -e G6q
```

* [Loan checks](../spec/native/adamas_scheduler_loan_ends_spec.cr)
  compare both inputs with observed allocation and release counts.
  A copied false flag permits a refill. Reading before the flag
  test must reject it. Replacing an owned field must produce 6588
  with exactly three allocations and releases.
* Cross two entry values, three branch forms, five actions per arm
  and both read polarities. Require all 300 controls to lower.
  Require the disputed write to fail exactly when a continuing arm
  enables a read or leaves its condition unknown. Keep a real outer
  write through a bare outcome tag and mask match and event binders.
* Exercise zero trips, repeated tests, `next`, `break`, cancellation,
  child assignments and alternate deliveries. In scratch copies,
  retaining loop writes, trusting the first arm alone, skipping binder
  masking, ignoring cancellation writes or restoring ambiguous tags
  must each admit a forbidden refill and fail a corresponding test.
* [Streaming CSV](../spec/native/adamas_scheduler_csv_spec.cr) must
  agree on native pipes and replay with an invariant false flag.
  A write on one field can enable cancellation on the next field.
* [Linux](../spec/native/adamas_scheduler_linux_spec.cr) must publish
  AArch64 and x86-64 objects with zero explained heap and `no alloc`
  after an imported slice read. Injected `malloc` in `ad_step` must
  prevent AArch64 publication.

Rollback removes the value walk and restores G6p's literal tests.
No scheduler runtime or storage layout change is required.

### G6r. Branch facts in loan analysis

For [G6r](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#g6r-branch-facts-in-loan-analysis),
decide whether a named loan can be read under the facts implied by
the path to its use. Keep checking both arms in the ordinary compiler.

#### G6r verification

Use the pinned native toolchain. Repeat G6m through G6q for the
shared walk, plus the owner, cleanup, scope, listener, buffer,
streaming and heap explanation suites.

```sh
crystal spec spec/native/adamas_scheduler_{loan_ends,csv,linux}_spec.cr -e G6r
```

* The [loan probes](../spec/native/adamas_scheduler_loan_ends_spec.cr)
  check all six signed comparisons on both sides of a nested test.
  Cross three pairs of bounds with both outer polarities and reverse
  the inner operands. Values `-1, 0, 1, 2` represent every possible
  region around the two cut points. All 216 write-free controls must
  lower. Reject a refill exactly when a representative can reach
  the later read. Check both signed extremes and an interior hole
  separately. In the G6q join matrix a byte comparison supplies the
  unknown value independently of the branch selector.
* Check both hosted inputs, observable results and zero allocation
  counts for fixed buffers. Require 6588 with exactly three allocations
  and releases for the owned pair. Check rebinding, operand order,
  guard failure, cancellation, a possible binder, an early return,
  a nested join and a mixed `Int32 | Bool` channel.
* In isolated copies, require a failing refusal if a strict endpoint
  skips one value, both sides of a disjunction become necessary,
  an excluded Boolean determines a union tag, a possible binder
  escapes, only the first continuation survives or a loop keeps
  stale input facts across its writes.
* [CSV](../spec/native/adamas_scheduler_csv_spec.cr) must agree on
  native pipes and replay when the cancellation is impossible.
  Making one field length eligible must preserve the loan.
* [Linux](../spec/native/adamas_scheduler_linux_spec.cr) must explain
  zero heap and `no alloc` and publish AArch64 and x86-64 objects
  after an early length check and repeated read. Injected `malloc`
  in `ad_step` must block AArch64 publication.

Rollback restores the G6q exact-value walk and join. No ABI,
scheduler runtime or persisted data changes are required.

### G6s. Relations between locals

For [G6s](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#g6s-relations-between-locals),
use relative order to decide whether a later named loan use is feasible
when neither operand has a known value.

#### G6s verification

Run with the pinned native toolchain. Repeat the preceding loan gates
and the owner, cleanup, scope, listener, buffer, streaming and heap
explanation suites after changes to the shared walk.

```sh
crystal spec spec/native/adamas_scheduler_{loan_ends,csv,linux}_spec.cr -e G6s
```

* The [loan tests](../spec/native/adamas_scheduler_loan_ends_spec.cr)
  compare the compiler against concrete integer orderings. Cover 144
  pairs of tests including both orientations and both outer edges,
  then 216 chains of three comparisons. Three ranks suffice to realize
  all orderings of three values, including ties. Every control without
  a refill must lower. A refill must fail exactly when an ordering
  reaches a subsequent read.
* Run both fixed-buffer inputs with zero observed heap traffic. Check
  three allocations and releases and result 6588 for a replaced owned
  field. Check both endpoints, compound writes, a copy made before a
  write, branch joins, guard failure, short-circuit order, repeated
  tests, scope exits, shadowing and mixed scalar tags.
* In a private copy, force an order through a non-monotone chain,
  retain stale facts after a write, keep only the first predecessor,
  skip masking at binder entry or exit, skip repeat or cancellation
  invalidation, or discard a normal scope's writes. Each change must
  expose an accepted reachable read in its negative control.
* [CSV](../spec/native/adamas_scheduler_csv_spec.cr) must agree on
  native input and replay. Reversing the cancellation guard must keep
  the loan live. [Linux](../spec/native/adamas_scheduler_linux_spec.cr)
  must explain zero heap and `no alloc` and publish AArch64 and x86-64
  objects for a read guarded by an input-dependent limit. An injected
  `malloc` in `ad_step` must prevent AArch64 publication.

Rollback removes the comparison table and restores G6r's value walk.
The native ABI and stored program data are unchanged.

### G6t. Stored Boolean origins

For [G6t](ADAMAS_LOCAL_GENERIC_INFERENCE_SDD.md#g6t-stored-boolean-origins),
let a saved condition establish facts about unchanged inputs. Let
facts about those inputs determine the flag at a later use.

#### G6t verification

Run with the pinned native toolchain. Repeat the previous loan gates,
owner, cleanup, buffer, task, streaming, heap and Linux scheduler
suites when changing shared analysis.

```sh
crystal spec spec/native/adamas_scheduler_{loan_ends,csv,linux}_spec.cr -e G6t
```

* The [loan probes](../spec/native/adamas_scheduler_loan_ends_spec.cr)
  cover 144 pairs with controls. Enumerate the three relative ranks,
  both polarities and both directions of inference for six operators.
  Every control without the refill must lower. Reject the refill
  exactly when a concrete ordering reaches the read.
* Verify copies, inversion, sampled bits, compound tests, literal
  arms, guard fallback, writes on one predecessor, cancellation,
  repeated tests, shadowing and a child continuation. Preserve
  evaluated reads and union tags. Check conservative rejection above
  the expansion limit. Run fixed storage with zero observed heap
  traffic and owned replacement with three allocations, three
  releases and result 6588.
* In an isolated copy, disable source or flag invalidation, polarity,
  join agreement, either binder mask, repeat invalidation, registration
  of short-circuit inputs, normal scope projection or cancellation
  invalidation. Each mutation must break a passing control. For the
  short-circuit case keep the loop counter independent of both
  operands so another write cannot mask the defect.
* [CSV](../spec/native/adamas_scheduler_csv_spec.cr) must agree with
  replay and preserve a possible cancellation after an operand changes.
  On [Linux](../spec/native/adamas_scheduler_linux_spec.cr) require a
  zero heap peak, `no alloc` and published AArch64 and x86-64 objects
  with an imported slice consumer. An injected `malloc` in `ad_step`
  must block AArch64 publication.

Rollback removes the origin table and restores G6s's comparison walk.
No runtime data migration is needed.

## Iteration and additional language candidates

| Order and owner | Discriminating probe and failure boundary |
|---|---|
| Typed iteration, then eager builders. Start with the [expression parser](../src/adamas_v2/frontend/expression_parser.cr), the [array parser](../src/adamas_v2/frontend/nonempty_array_literal_parser.cr), the [hash parser](../src/adamas_v2/frontend/nonempty_hash_literal_parser.cr), and the collection runtime. New `spec/native/adamas_comprehension_spec.cr` once ownership and iteration are available. | Start with one loop/filter clause. Match the effect trace of the explicit loop. Specify empty result types and duplicate keys. Where closure capture is supported, invoke callbacks after iteration to distinguish fresh iteration bindings from a shared outer variable. |
| Lazy generators after typed iteration, using [memory and lifetime contracts](MEMORY_SDD.md). New `spec/native/adamas_lazy_generator_spec.cr` when a pull iterator and its cleanup model are available. | Compare item with `nil`, exhaustion, and producer failure. Pull one item and close early. The trace contains zero later body evaluations and one close attempt. Preserve a saved owned item across another pull and close. Use the [owned cursor completion rule](ADAMAS_LANGUAGE_EVOLUTION_SDD.md#failure-on-closing-an-owned-frame-cursor) for the hosted frame test. Guard aliases and borrowed yields until their lifetime rules are checked. |
| Constructors, grouped fields, `Self` and expression bodies. Begin at [nominal members](../src/adamas_v2/frontend/nominal_member_parser.cr) and [definitions](../src/adamas_v2/frontend/definition_grammar_parser.cr). | First compare the smallest proposed form with explicit initialization. Test shadowing, initialization order, and static versus instance context before combining spellings. |
| UFCS and extension methods. Begin at [typed call binding](../src/adamas_v2/semantic/project_hir/project_hir_call_binding.cr) after candidate lookup/ranking has a contract. | A real member and an in-scope free function both match. Require the specified precedence or ambiguity and guard against change from an unrelated import. |
| ADTs, destructuring and exhaustive `match`. Start with [case ownership](../src/adamas_v2/frontend/case_parser.cr) and finite-union semantics. | Add a variant to an exported closed type. Clean and warm builds must reject the unchanged exhaustive consumer at its match. Test bound names and shadowing. Gate extensible matches on explicit fallback semantics. |
| Contextual constructors, short lambdas, pipelines and tooling follow G4 or typed iteration as relevant. | Compare ambiguous targets and lambda captures. Compare fused and explicit evaluation order including effects and exceptions. Measure human review tasks, source density and agent task outcomes separately. IDE evidence needs the same snapshot freshness as the compiler. |

When a slice admits executable defaults, trace out-of-order named arguments,
then omitted defaults in parameter order, including one that reads an earlier
parameter. Run two separate calls with an omitted mutable constructor and
one with an explicit value. Require a fresh construction in each omitted
call and zero default effects in the explicit call.

For shared indexed assignments, retain the measured `.cr` traces and qualify
`.adm` order before admitting effectful compound assignment. Require one
evaluation per receiver, index and RHS. If formatting changes nested bare
calls with blocks, compare block attachment and the effect trace before and
after. Qualify checked and explicitly wrapping addition at an integer
limit in both debug and release before widening native integer behavior.

### Canonical formatting

Use [AdamasBooleanFormatter.format](../src/adamas_v2/frontend/adamas_boolean_formatter.cr)
with a source revision and its profile. The formatter takes operator
positions from parsed Boolean nodes and authenticates the exact source
tokens. It reparses the edits together and checks translated spans,
node payloads, child roles, and parser-owned binding and block metadata.
It checks that a second pass has no edits before returning the candidate.
An ordinary call such as `and(false)` retains its call role.

Keep symbolic spellings exposed in a direct or receiver command argument.
Check the whole ungrouped Boolean chain, with a grouped descendant as
the positive rewrite control. Keep symbolic spellings exposed in the
condition and both arms of a ternary, including when the ternary itself
is grouped. Check nested and assigned ternaries. Apply the same rule
to compound assignment values and endpoints of both range operators.
Exercise `||=`, `&&=`, and an arithmetic compound operator. In one
revision, check that grouped values and independently delimited index
expressions normalize alongside preserved symbols. Check plain
assignment values and authored word operators. A style diagnostic can
later recommend explicit call parentheses using the argument's owner,
without changing syntax admission. A formatter command needs to
distinguish a refused rewrite from a no-op and report its location and
reason when available.

Qualify Array formatting in a separate slice. Share the outer and nested
spelling rule with the G3 diagnostic renderer. Use the source grammar
and authored spans to decide where that spelling can replace a type in
the input. Preserve the binding site of `type Item` and references to
the same formal. Exercise ordinary parameters and results in their
existing parenthesized form.
When a union is admitted as an Array argument in the typed renderer,
require grouping around it and compare the reparsed application and
union structure.

Require identical normalized trees and binding facts after the first
format, and byte-identical output after the second. Use fixtures with
comments, nested grouping, receiver and implicit calls, and attached
blocks. Require a refused source to stay refused. Use the Crystal profile
as a control. Collection-call chains and comprehensions keep their
respective shapes and evaluation order.

#### Boolean rewrite verification

Run the focused suite with the path to the pinned Crystal executable
in `pin` and an external scratch directory in `scratch`.

```sh
python3 scripts/test.py --crystal "$pin" --temp-root "$scratch" -- \
  spec/frontend/adamas_boolean_formatter_spec.cr \
  spec/frontend/adamas_word_logic_spec.cr \
  spec/frontend/ternary_expression_spec.cr \
  spec/frontend/ternary_expression_shape_spec.cr \
  spec/frontend/logical_or_continuation_spec.cr \
  spec/frontend/common_call_block_grammar_spec.cr \
  spec/frontend/common_call_block_ownership_spec.cr \
  spec/frontend/common_op_assignment_grammar_spec.cr \
  spec/frontend/common_op_assignment_integrity_spec.cr \
  spec/frontend/local_op_assignment_spec.cr \
  spec/frontend/common_range_expression_spec.cr \
  spec/frontend/adamas_generic_binder_spec.cr \
  spec/semantic/selector_refinement_spec.cr \
  spec/semantic/adamas_local_generic_inference_spec.cr
```

The initial focused suite passed 130 examples on Crystal 1.21.1.
The formatter spec checks repeat formatting, shadowed block parameters,
comments, CRLF, ordinary calls, and source refusals. Four supplementary
probes passed in the same run.
The S0 parser accepted the library entry and both formatter sources.
The equivalence guard accepted a spelling change from `ready || flag`
to `ready or flag` and refused a rename of the preceding
`flag = true` assignment to `other = true`. The rename kept the node
count and changed the final `flag` from a local read to a call.

The command readability gate added direct and receiver commands with
mixed Boolean tiers and a grouped descendant as a positive control.
Both new examples failed on the original formatter. The revised code
passed 132 focused examples. The S0 parser accepted the changed
formatter source. A Ruby 4.0.9 Prism probe found `and` at the root of
both `puts a and b` and `y = a and b`. A paired Adamas probe kept the
conjunction under the call argument and assignment.

The previous formatter failed both ungrouped ternary examples. The
grouped control passed. With the updated guard, Crystal 1.21.1 passed
all 149 focused examples, including a single revision with
both symbolic and rewritten operands. The pinned formatter check and
S0 parser accepted both changed Crystal files. In Ruby 4.0.9,
`false&&true ? 1 : 2` produced `2` and the word spelling produced
`false`. The symbolic `true ? false : false||true` produced `false`
and the word spelling produced `true`. Grouping the corresponding
operand preserved the result for both spellings.

The formatter at `a1b7592` failed all three new examples for compounds
and ranges by rewriting exposed operators. The expanded command passed
205 examples with Crystal 1.21.1. The pinned formatter and S0 parser
accepted both changed Crystal files. Modifier `rescue` produced an
unsupported parse result and its input revision was preserved.

Ruby 4.0.9 grouped the word operator outside the write in both
`flag ||= a and b` and `flag &&= a or b`. Both writes stored a
different Boolean from the symbolic equivalent on the measured inputs.
Grouping the compound value restored the symbolic result in both cases.
The Ruby range `false&&true..false` evaluated to `false..false` and its
word spelling evaluated to `false`. A Crystal 1.21.1 probe constructed
`Range(Bool, Bool)` from Boolean expressions and dispatched `+=` to an
overload taking `Bool`. These probes justify guarding the source shape
independently of type checks.

Refresh on changes to Boolean grammar, lexical token authority, parser
payloads and ownership metadata, the protected expression boundaries,
or the rewrite itself. Recheck the precedence table before admitting
modifier `rescue` or standalone word negation. The formatter spec
requires `not a&&b` to parse as a bare `not` call with one conjunction
argument and to keep the same bytes through formatting.

## Incremental correctness, then performance

1. **Start with exact-input reuse.** After G1 and one sealed checked
   specialization, store validated immutable parse or typed records under
   versioned identities. Use the [capture ledger](../src/adamas_v2/compiler/compile_session_unit_capture.cr)
   and [source identity](../src/adamas_v2/frontend/source_revision.cr) to
   authenticate current inputs. Separate parse, declaration-interface,
   selected-call/body, and lowering dependencies. A per-file store is a
   physical partition. A fact is reusable when its own input and dependency
   closure is valid. Keys include compiler and schema, language profile,
   and the owning module's semantics edition when present, along with
   captured source and resolution inputs, pin/stdlib, target, options, and
   captured macro/environment effects as relevant. Give the edition its
   own field before publishing durable records. Rehydrate into the
   current arena and verify stable identities and current spans. Persist
   only complete immutable records from a sealed view. Publish atomically.

   New `spec/compiler/incremental_semantic_reuse_spec.cr`. RED is the
   absence of one validated exact-input reuse across independent runs.
   Require identical normalized facts, diagnostics and execution for the
   observed closure. Toggle profile and target, recapture identical bytes
   under another owner, corrupt one record, and interrupt a writer.
   Once two editions exist, compile the same bytes in both and require
   reuse within an edition and cold checking across the edition boundary.
   Validation must fail safely and recompute from current inputs.
2. **Expand to transitive edit reuse.** Use a three-unit
   `lib -> adapter -> main` chain. Retain a valid explicit interface fact
   across an implementation-only edit. In an exported `T -> T` function,
   change a valid body effect observed by the harness while keeping the
   interface and resolution inputs stable. Require the updated effect and
   allow reuse of the importing caller's binding. Next change the body to
   return `true` while keeping the `Int32` call and the same declared
   interface. Cold and warm builds must refuse publication with
   the same body error. Repair the body and require current output.
   Recheck any caller or artifact depending on the body or inline code.
   A private inferred interface depends on the body that justified it.
   Change an identity body to `value + value` and require callers to be
   checked again. Then add or change an overload, selector, nominal
   conformance for a `where`
   constraint, or previously missing import with consumer bytes unchanged.
   When closed public sums are admitted, change the exported case set and
   recheck exhaustive consumers. Require propagation through the dependent
   demand graph. Record namespace candidate sets, selected and rejected
   candidates, misses, conformance evidence, require order and winners,
   and macro admission.
   Bump the owning scope conservatively for dependencies the collector
   cannot prove. The [semantic SDD](SEMANTIC_SDD.md#publication-invalidation-and-handoff)
   owns invalidation and publication.

   Compare clean and warm diagnostics, checked type and layout facts, typed
   IR and executable output at the layer under test. Include the
   [8-to-16-byte imported generic layout pressure](LAYOUT_ABI_SDD.md#falsifiers-and-first-representation-pressure),
   an invalid intermediate edit and repair, reverse traversal, and a newer
   project generation racing a stale worker. Reuse with foreign ownership,
   mixed revisions, incomplete inputs or stale output blocks admission.
3. **Measure on the closed scope.** Before enabling reuse by default,
   use paired identical targets, edit sequences and workload sizes with a
   frozen baseline. Record clean and warm latency distributions, p50/p95
   edit latency, peak compiler RSS, disk usage and number of recomputed
   facts. Count declaration checks, call checks and distinct lowered
   instances separately for repeated calls with identical and mixed type
   arguments. Measure no-edit, private-edit and interface-edit cases. Evaluate
   whether reduced recomputation and eviction reduce actual latency and RSS.
   Cache speed and memory gains remain hypotheses until measured.

## Systems witnesses

### Hosted decoder through the C ABI

Use the [layout and call ABI SDD](LAYOUT_ABI_SDD.md#call-abi-and-ownership-handoff)
and [memory SDD](MEMORY_SDD.md) for the hosted witness. The
[explicit-status reference](../spec/native/fixtures/hosted_frame/frame.adm)
uses the Crystal-compatible spelling of `decode -> read_header -> read_u16_be`.
Check the offset before subtracting from the input size and validate the
claimed length before accepting the frame. Keep wire layout separate from
the C output layout. The [independent C caller](../spec/native/fixtures/hosted_frame/hosted_frame_test.c)
checks the two field values on success, all four truncated header lengths,
claims of one payload byte with zero available and 1,500 bytes with 10
available, and null pointers. It checks an unaligned input, an empty
payload, the output sentinel on failure, and guard words on both sides
of the output. The Crystal typecheck rejects a swap between the nominal
byte offset and byte count.

```sh
python3 -B scripts/run_hosted_frame_control.py --crystal "$pin" --temp-root "$scratch"
```

Pass `--toolchain-manifest "$manifest"` for a verified host-local manifest.
The control checks the Crystal build receipt and manifested tool identities,
links the independently compiled C main against the Crystal object at
`-O0` and `-O2`, and validates the linked Mach-O before executing it. The
link includes the SDK's iconv library for the Crystal object. Both builds
passed all ten C cases and the byte-unit swap produced the expected
type diagnostic. A temporary source variant without the payload length
check returned success for the 1,500-byte claim and failed the C test.
A variant that wrote the result before returning status 2 also failed
the C test. A one-byte relaxation from `size.value - 4_u64` to
`size.value - 3_u64` passed the original nine cases at both optimization
levels. With the new case it returned success for the one-byte claim
and failed the C check at `-O0`.
The run used a private copy of the manifest with the observed
`/usr/bin/ld` shim hash. The resolved linker, other tools, and SDK pins
matched their tracked values.

The native decoder composes the borrowed input and nominal byte units
with a fixed C result layout. Its negative native controls must leave
no output directory. Use the published scalar object and generated prototype as
the [C boundary control](#scalar-c-overflow-boundary). The
[Boolean gate](#native-boolean-short-circuiting) covers short-circuiting
in the scalar C export. Qualify the native stages in this order.

1. The [checked `UInt64` scalar export](#checked-uint64-at-the-c-boundary)
   covers both arithmetic boundaries and the decoder's unsigned
   short-circuit guard.
2. Qualify the [borrowed byte view and nominal arithmetic](#borrowed-byte-input-and-nominal-arithmetic).
3. Qualify the [fixed frame C ABI](#native-frame-export-with-fixed-result-layout)
   with explicit status and staged output through
   `decode -> read_header`. Then use the
   [typed failure gate](#typed-failure-in-the-hosted-decoder) on the
   same chain.

Revert the control independently to remove its runner and fixtures.
Refresh the evidence when the fixture, runner, Crystal pin, native manifest,
or probed Adamas parse and signature admission change. When adding text
fields, compare ASCII, multibyte UTF-8, and malformed input.

### Borrowed byte input and nominal arithmetic

The [source and C contract](ADAMAS_LANGUAGE_EVOLUTION_SDD.md#borrowed-byte-input-at-the-c-boundary)
uses one borrowed view for the whole input. Check the export signature
before lowering its helpers. Keep the nominal arithmetic rules shared
by lowering and IR validation, and derive both the wrapper and header
from the same checked signature. This changes the native export frontier
and rolls back with the slice commit.

Compile the fixture through the product CLI in debug and release.

```sh
python3 -B scripts/run_hosted_borrowed_bytes_control.py --adamas "$adamas" \
  --toolchain-manifest "$manifest" --temp-root "$scratch"
```

Check the generated prototype in independent C and C++ translation units
and link the exported symbol from its object. Exercise nominal arithmetic,
unaligned big-endian reads, exact fit, a null input, and cursors at and
past the end. Put the last readable input byte immediately before a
protected page. With one byte remaining, the read must return the
truncation value before touching that page. A temporary variant that
admits one remaining byte must fail this control.

Refuse a swapped unit, offset plus offset, raw indexing, and attempts to
construct or escape the view. A refusal leaves no object or header.
The [Crystal specs](../spec/native/hosted_borrowed_bytes_spec.cr) check
the nominal locals, checked `i64` arithmetic, unsigned comparisons, and
the exact source call behind each lowered byte operation. Inspect emitted
IR for the unsigned bounds check before subtraction and both loads.
Re-run the existing signed and unsigned scalar export controls and the
pinned suite. Refresh this evidence when the borrowed ABI, bounds
primitive, native manifest, or fixtures change.

### Native frame export with fixed result layout

Admit the exact two-handle signature from the [frame ABI contract](ADAMAS_LANGUAGE_EVOLUTION_SDD.md#native-frame-c-abi).
Reuse the borrowed input operations and keep the output handle private
to the call. The wrapper checks both external pointers before running
the body and publishes the two fields only after a successful status
and a completed stage. Generate the C prototype, struct, and status
constants from the checked ABI. Revert the slice commit if the wrapper,
header, or profile boundary fails its gate.

```sh
python3 -B scripts/run_hosted_native_frame_control.py --adamas "$adamas" \
  --toolchain-manifest "$manifest" --temp-root "$scratch"
```

Require the ten shared C cases from the Crystal reference in both
Adamas build modes, with separate C and C++ consumers. Check the four
numeric statuses, field offsets, size, and alignment independently of
the generated declarations. The object defines only the export and
has no unresolved references. Refused sources must leave no published
artifacts.

On macOS arm64, the unfiltered `python3 scripts/test.py` run builds the
CLI and runs this control after the Crystal specs. It reports the C/C++
outcome separately, fails the suite when the control fails, and cleans the
CLI and control artifacts with the suite's private scratch directory.
Crystal arguments after `--` select a Crystal-only run.

Check the failure path after a helper stages a result through an output
alias. Relax the payload boundary by one byte and require the shared
truncation case to fail. Check source ownership of the numeric status
and staged operands in the [export specs](../spec/native/hosted_borrowed_bytes_spec.cr).

The [overflow witness](../spec/native/fixtures/hosted_native_frame/overflow_after_stage.adm)
stages output before a helper performs checked count subtraction. Its C
client uses shared memory so the parent can observe the result and its
canaries after the child traps. The same object publishes the staged
pair when the count is zero. For sensitivity, link that caller against
a same-prototype C substitute that writes before trapping. It must fail
the shared byte comparison even though the trap is observed.

Re-run the borrowed and scalar C controls and the pinned suite. Refresh
the evidence when the status mapping, layout, publication wrapper,
fixtures, or toolchain pins change.

### Scalar C overflow boundary

Qualify `adamas_checked_add` with two `Int32` parameters and an `Int32`
result. Put the checked addition in a called Adamas function so the test
also exercises the trap at an operation inside the closed call graph.
The independently compiled
[C caller](../spec/native/fixtures/hosted_scalar/scalar_export_test.c)
includes the export header and checks the signed C prototype, ordinary
results, and a successful return of `INT32_MAX`. In a separate process
it flushes a marker, calls the same symbol with `INT32_MAX, 1`, and
would print the returned value if execution reached the next statement.
Require `SIGTRAP`, exactly the flushed marker on standard output, and
empty standard error.

Run the check for both debug and release with each object's corresponding
header.

```sh
python3 -B scripts/check_hosted_scalar_export.py --object "$object" \
  --header "$header" --toolchain-manifest "$manifest" --temp-root "$scratch"
```

The matching `llvm-nm` beside manifested Clang must find
`_adamas_checked_add` as undefined (`U`) in each caller object. It
requires exactly `T _adamas_checked_add` in the export's external
definitions and an empty undefined-symbol list before linking either
caller. Each run uses its own short executable name and waits
up to three seconds to remove its macOS crash report. ReportCrash can
publish a report after this window.

Run the same gate against the published artifacts of a built product CLI:

```sh
python3 -B scripts/run_hosted_scalar_export_control.py --adamas "$adamas" \
  --toolchain-manifest "$manifest" --temp-root "$scratch"
```

Compile [the unchanged export fixture](../spec/native/fixtures/hosted_scalar/export.adm)
with `--experimental-adamas` in debug and release. Require exactly
`scalar_export.o` and `scalar_export.h` in each output directory.
The compile response identifies both files through `object_path` and
`header_path`. The scalar executable response keeps its existing fields.
The checker refuses a header that supplies the C function itself, a data
symbol used as the entry, an extra external definition, and an undefined
reference. Compile and link an independent C++ caller using the generated
header to verify its linkage. Removing the generated C linkage must
produce a mangled reference and fail the C++ check. Use a private copy
of the manifest with the host linker shim hash when necessary.

The native CLI artifacts passed the C and C++ checks and the silent
overflow trap in both modes. Each of the five negative controls failed
at its expected check.
Two objects with identically named private helpers linked into one
C++ client and returned 42. A C++ keyword in the export name failed
at its source span before publication. In a concurrent publication
probe, two invocations to one destination left one complete pair and
no staging directories. The hosted runs used a private manifest copy
with the observed `/usr/bin/ld` shim hash.

Use the same control to refuse source exports named `abs` and `rand`
with their actual C signatures, `read` and `write` from the SDK's
`libSystem`, a standard macro and type, `typeof` in GNU C17,
`typeof_unqual` in C23, and keywords across C++17 and C++20. Expect
`UnsupportedSyntax` at the export name, identical diagnostic text
across runs, and no published artifacts or staging directory. A neutral
export must pass syntax validation in all six dialects and link from
both languages. The SDK symbol check uses the manifested linker and
stub. It accepts a missing candidate only when
the linker resolves a known library symbol in the same probe. Unexpected
tool failures stop publication. Refresh this gate on changes to the
manifested SDK, compiler, linker, or name validation.

The [name spec](../spec/native/hosted_scalar_export_name_spec.cr) drives
the native compiler directly against a compatible library prototype, a
macro, a system symbol, old and new keywords, and a neutral name.
It checks the source span, diagnostic, and paired-artifact contract.

The control passed all 14 name refusals in debug and release with pinned
Crystal 1.21.1, alongside the C/C++ positive cases and all five artifact
controls. An independent client included the generated neutral header in
every dialect. At `f3dfa3b` Adamas published artifacts for `typeof`,
`typeof_unqual`, `requires`, `char8_t`, `concept`, and `co_await`, and
the corresponding client syntax checks failed. At `7a142e3` a C caller
got `5` from `abs(-5)` and `4 4` from consecutive calls to `rand()` at
both `-O0` and `-O2`. The runs used the private linker-shim hash above.

The [refusal spec](../spec/native/hosted_scalar_export_refusal_spec.cr)
checks that an out-of-slice export leaves the destination absent.
Revert the scalar admission as one slice to restore prior parsing and
executable publication. Refresh the gate when source selection, symbol
visibility, overflow lowering, the wrapper or header, either caller, or
the hosted toolchain changes.

### Checked UInt64 at the C boundary

Compile the opted-in [UInt64 witness](../spec/native/fixtures/hosted_scalar/export_u64.adm)
through the product CLI. Compile C and C++ callers with the generated
header and independently assert the mixed `int32_t, uint64_t, uint64_t`
parameters and `uint64_t` return type. In both debug and release, the
object must define just the exported entry with no undefined symbols.
Check valid subtraction at zero and near `UINT64_MAX`, valid addition
across bit 63, unsigned ordering, and two cases of the decoder's extent
guard. Trigger `3 - 4`, `UINT64_MAX + 1`, and the subtraction exposed
by an inverted guard in separate processes. Each call must terminate
with the silent `SIGTRAP` before returning to its C caller.

```sh
python3 -B scripts/run_hosted_scalar_export_control.py --adamas "$adamas" \
  --toolchain-manifest "$manifest" --temp-root "$scratch" --profile uint64
```

The [refusal spec](../spec/native/hosted_scalar_export_refusal_spec.cr)
requires a diagnostic and absent artifacts for mixed integer operands,
unsigned multiplication, and a standalone `UInt64` result. It also
rejects scalar IR with a forged unsigned literal value or arithmetic
operator.

The signed-only baseline refused the unsigned signature before
publication. The product gate passed in debug and release on ARM64
macOS. Both callers checked values above `INT64_MAX`, and the C
caller observed all three required traps. Separate C probes verified a
`UInt64` argument with an `Int32` result in both modes and a 13-argument
mixed signature with stack arguments at caller optimization levels
`-O0` and `-O2`. Dropping the past-end guard caused an unexpected trap
in the C caller's success cases. Narrowing the prototype's return to
`int32_t` failed the independent C signature assertion.

The unfiltered suite on pinned Crystal 1.21.1 passed 5,052 examples
with zero failures, errors, or pending examples. All 385 whole-AST
differential outcomes matched the prior baseline, including the two
existing gaps. The existing signed C gate passed in both modes. The
native runs used a private manifest with only the observed
`/usr/bin/ld` shim hash substituted. Its SHA-256 was
`4f2c4229ff754ff2240c2751af045e91787494d555e4e1fc3903cea76a32799c`.

Revert the slice as a unit to restore the signed-only export boundary.
Refresh this gate on changes to scalar typing, overflow or comparison
lowering, the C ABI, the object/header generator, witnesses, or toolchain
pins.

### Native Boolean short-circuiting

The decoder's `||` skips the extent subtraction when the offset is past
the end. The same operator guards the two null checks at the C entry.
The opted-in scalar path uses the existing `And` and `Or` syntax nodes
with `Bool` operands and result. Lower to conditional control flow and
type-check both operands before emission. Reuse the existing conditional
local-binding guard in the right operand. Its assignments can update
established locals.

```sh
python3 -B scripts/test.py --crystal "$pin" --toolchain-manifest "$manifest" \
  --temp-root "$scratch" -- \
  spec/native/adamas_boolean_short_circuit_spec.cr
python3 -B scripts/run_hosted_scalar_export_control.py --adamas "$adamas" \
  --toolchain-manifest "$manifest" --temp-root "$scratch"
```

In an opted-in `.adm` project, use `(2147483647 + 1) > 0` as the right
operand. With a false left operand, `and` and `&&` return false without
overflow. With a true left operand, `or` and `||` return true without
overflow. Reverse the left operand in each case and require the overflow.
In debug and release, count writes in each operand and include a
called right operand. Require a refusal before publication for a
skipped non-`Bool` operand or a fresh local in the conditional operand.
Cover the base-profile boundary and reject forged scalar IR polarity
or profile.

The C caller uses `INT32_MAX, 0` to skip an overflowing helper and
`INT32_MAX, 1` to require `SIGTRAP` in both build modes. Check
conjunction and disjunction through generated objects and headers.
The invalid source control requires a refusal before publication of
either artifact. Revert this slice to restore the scalar refusal.
Refresh when operand typing, source authentication, profile selection,
conditional lowering, overflow propagation, or the native toolchain changes.

Crystal 1.21.1 passed seven focused examples. The product CLI passed
the hosted checks in both modes with the private linker-shim hash.
Moving the overflowing call to the first operand caused an unexpected
trap in the C success case. A source variant that always skipped the
call on the overflow input reached the C continuation and failed the
overflow check. The two controls establish sensitivity in both
directions. A comparison chain combined with `and` also ran in both
modes and emitted one call per authored call site.

The unfiltered suite passed 5,031 examples with zero failures, errors,
or pending examples. The 385 whole-AST differential outcomes matched
`7a142e3`, including the two existing gaps.

### Native Boolean negation

Admit prefix `!` on `Bool` and prefix `unless` with a `Bool` condition and
two matching scalar value arms in opted-in `.adm`. Share condition and
arm lowering with `if` and reverse the LLVM branch targets for `unless`.
Preserve the Crystal-profile refusal, the role of `not` as a name, and
the native refusals for postfix and one-armed `unless`. The decoder's
`return status unless status.ok?` needs a separate early-return slice.

```sh
python3 -B scripts/test.py --crystal "$pin" --toolchain-manifest "$manifest" \
  --temp-root "$scratch" -- spec/native/adamas_boolean_negation_spec.cr \
  spec/native/unary_not_guard_spec.cr
```

In both modes, check each result of `!Bool`, count writes in its operand
and in the `unless` condition, and distinguish both branch choices by
whether checked overflow runs. Reject a non-`Bool` operand or condition
at its span with the output still absent. Keep the control rejecting a
tree from a different source revision.

Crystal 1.21.1 passed all nine examples. The scalar export C and C++
callers passed in debug and release with a helper returning
`!(right == 0)` and an `unless` selecting either the left input or the
checked sum. Replacing `unless` with `if` caused the C success check to
fail. Refresh these checks when source authentication, profile selection,
scalar types, branch emission, or the target toolchain changes. Revert
the slice to restore the prior native refusals.

### Typed failure in the hosted decoder

The [typed propagation contract](ADAMAS_LANGUAGE_EVOLUTION_SDD.md#typed-failure-and-propagation)
now covers both header takes in `decode -> read_header`.
The independent controls below protect the concrete single-file profile.
Run the following commands with the pinned Crystal and host manifest.

```sh
python3 -B scripts/test.py --crystal "$P" --toolchain-manifest "$M"
python3 -B scripts/run_hosted_borrowed_bytes_control.py --adamas "$ADAMAS" --toolchain-manifest "$M" --temp-root "$D"
python3 -B scripts/run_whole_ast_differential.py --crystal "$P" --temp-root "$D"
```

Use an owned temporary directory for `D` and a fresh build of
`bin/adamas-v2.cr` for `ADAMAS`. The unfiltered suite runs the hosted
frame control on macOS ARM64. Recheck after changing syntax ownership,
domain resolution, propagation, LLVM emission or the host toolchain.
Revert the concrete change and both decoder fixtures together to recover
the former primitive-only subset and eager byte-read fallback.

#### Propagation prefix syntax

Compare the normalized trees and bindings of the spaced and parenthesized
prefixes in `.adm`. Check addition and disjunction outside the prefix,
two fallible operands with separate prefixes, and member access inside
the operand versus on a grouped successful result. Accept opening
parentheses on the same line with multiline contents. Refuse LF and
CRLF after the prefix before the first operand token, including a line
comment before the break.

Run both `adamas_try_prefix` specs against a direct selector or index
after the operand group's closing parenthesis. Expect a parse diagnostic
and no tree for the ambiguous placement, including a selector on a
continuation line. The explicit inside and outside spellings must keep
different trees. A hand-built propagation node with this ambiguous
operand must also fail source validation. Reverting this grammar guard
restores the earlier interpretation.

Check block ownership in `try read_header(bytes) do ... end` and
`consume(try read_header(bytes)) do ... end` by inspecting the call and
block children of the parsed tree. Check an explicit receiver call to a
method named `try`, a receiver call with a block, and the pinned Crystal
call forms. Check that `try(read() do ... end)` and
`try(read() { ... })` keep the block on the operand call inside the
group. Expect a refusal and no tree for standalone `try(read()) do ... end`
and `try(read()) { ... }`.

The native refusal gate uses a source with a real `def try(value : Int32)`
and an expression spelled `try(41)`. The `.adm` parse must succeed and
the compiler must diagnose propagation at its source span before creating
the output directory, both in standalone code and in a hosted C export.
Run the frontend and native refusal specs with `scripts/test.py`, then
the unfiltered suite and the pinned whole-AST comparison. Re-run the
source and block ownership checks when expression or call grammar changes.

Pair `call()?.member` with `(try call()).member` in the prefix specs.
Compare the bindings of chains, indexing, assignment and ternary conditions.
Reject detached markers, whitespace and grouped non-call operands. The
product matrix runs a borrowed C client in both modes. It checks two
propagation sites, both possible errors, equal words and unequal words.
Revert the postfix grammar, source validation and span checks together
to restore the prefix-only grammar.

#### Failure declaration and exit syntax

Parse `fails ErrorType` on a concrete root `def` with a `:` or `->` result
restriction and `fail => value` inside that function's body. Keep the
success restriction, error restriction, and failure operand in distinct
source-owned roles. Check the spans, the same-line rule, and lexical
ownership with `spec/frontend/adamas_typed_failure_syntax_spec.cr`.
Exercise direct `fail =>` in both `when` and `else` of a statement-form
`case`. Without a fallible owner, either arm must yield a parse diagnostic
on `fail` and no tree. Check precise refusals in exception-handler bodies
and at postfix control keywords.
Preserve ordinary calls to `fail` and `fails` and the hash rocket. The
pinned Crystal profile keeps its grammar.

In `spec/native/failure_restriction_native_refusal_spec.cr`, check that
standalone and hosted compilation refuse an unresolved error type before
publishing artifacts, including
when the declared function is unused. Run the unfiltered `scripts/test.py`
suite and the pinned whole-AST comparison. Revert native admission before
reverting the grammar slice.

#### Typed failure and lowering

Start with standalone concrete root `.adm` functions and `Int32` or
`Bool` errors. Run `scripts/test.py -- spec/native/adamas_native_typed_failure_spec.cr`
with the pinned toolchain. Drive the compiled private callables from a
test-only LLVM entry in debug and release. The authored program root
refuses an unhandled call or a `try` without an enclosing channel.
Check both refusals before artifact publication. Check the outcome tag
and the selected payload even when success and failure have the same type
and value. Checked overflow must use its own outcome. For
`fail => try read(1)` and a conditional operand, require the underlying
error to exit immediately or the success value to become the explicit
failure. Reverting this native slice restores the parser-only refusal.

Represent success and typed failure as tagged outcomes. Reject a plain
operand, an incompatible error channel, and a propagation site outside a
compatible fallible function. Diagnose each
unhandled call at its span, both when used as an ordinary value and when
discarded as a statement. Require the admitted native path to publish
neither object nor header on these refusals. Pair a success payload and
an error of the same type and value, and test that `try` distinguishes
their outcomes. Check block execution with separate trace markers in
the two calls and the block.

Exercise failure originating at each depth and count one evaluation of
each executed operand. Use conditional short-circuit operands with both
outcomes. Expect no operand evaluation or propagation on the skipped
path and a single evaluation with the exact typed failure on the taken
path. Check that changing the skipped operand to an incompatible
failure type still prevents artifact publication.

#### Declared error identity

Check closed error sets with `spec/native/declared_failure_domain_spec.cr`
and `spec/native/product_compatibility_spec.cr`. Resolve the type and the member from the captured
declaration. Qualify the direct `fail => ErrorType::Variant` form and
propagation through a helper. Widen a named set into a union and refuse
narrowing. Change the private tag on each of the two failure exits in
`spec/native/hosted_borrowed_bytes_spec.cr` and require source validation
to reject both. Check lazy, exhaustive recovery at the program root.
Use two declared error types with the same member name and carrier value.
Require a valid propagation to preserve its variant and a cross-type
propagation to refuse at `try` before publication. Check a missing variant
and a raw integer operand at `fail =>`. Limit native declaration admission
to the enum shapes whose effects and variant membership are modeled.
Reverting the slice restores the existing scalar-only error carriers.

#### Hosted status mapping

Exercise `export_result(call(), status(E::Variant, 7), ...)` as the
complete body of a root export. Start with a scalar success output and two declared
error variants so the wrapper can be exercised before introducing a
source-declared frame layout. Use an authored `.adm` in the ordinary
compile path in debug and release. Link independent C and C++ clients
with its published object and header. Make a success payload equal to one
mapped error code and require the two calls to produce distinct statuses
and output effects.

Check that the header and wrapper read the same validated callee ABI
mapping. Reject a missing or repeated variant, a variant from another
declared error type, and any mapping to a reserved status before either
artifact is published. Reorder error declarations and preserve the C
statuses. Change one mapped code and observe the corresponding change in
both the header and calls through the emitted wrapper. Reverting the
wrapper slice restores the hosted refusal for typed failures.

Verify the explicit `handle` mapping to the fixed frame ABI. Execute
`decode → read_header` from C and C++ in debug and release.
Link the clients against the compiler-published object and include its
generated header. The control must run without editing or supplying LLVM
IR. Add it to `scripts/run_hosted_native_frame_control.py`, which the
unfiltered `scripts/test.py` run invokes. Retain the independent C layout
and status assertions. Check that an error cannot map to the frame's
invalid-pointer status. Keep a sentinel in the C output on failure,
including after the decoder stages a result.

Future exception admission must run a legacy throwing call through the same prefix in an isolated
subprocess. When its exception reaches the C boundary, observe process
abort before control or an exception reaches the C caller. Refuse an
export whose non-unwinding boundary contract is unproven.

#### Scope cleanup

The [first scalar cleanup profile](ADAMAS_SCOPE_CLEANUP_SDD.md) uses
one direct registration per invocation. Run the [hosted cleanup
spec](../spec/native/scope_cleanup_hosted_spec.cr) with C and C++ in
debug and release. The caller lends one writable Int32 slot. Check the
event trace independently of the return value. A failed acquisition
records only its attempt. A successful acquisition followed by normal
completion, early return, or typed failure requires exactly one release.
Nested functions release the inner resource first.

Keep the trace in shared memory across a child process trap. Checked
overflow inside the operand leaves the acquisition and operand events.
A postcondition trap also leaves the release event. Validate the observer
by skipping or duplicating release, releasing after failed acquisition,
and repeating acquisition or operand evaluation. The fixture must reject
each change. Exercise the byte read and take failure edges with identical
short inputs before and after registering a trapping cleanup.

#### Fallible byte reads and future frame ABI work

Both header reads and the standalone borrowed-byte fixture use the same
fallible primitive. Check `size - 1`, `size`, extreme offsets, a guard
page and a successful read of two zero bytes. Reject the former fallback
argument. Run the explicit legacy fallback control with a four-byte
header, then change only its precheck to three. It must misclassify both
three bytes and a four-byte header promising one missing byte. The current
decoder must distinguish the two truncations and preserve the C output.

Replace the frame-specific compiler types and emission once source
declarations drive the success layout and finite error-to-status
mapping. The ABI wrapper handles invalid C pointers before the Adamas
call. Run `scripts/run_hosted_native_frame_control.py` to check the C
and C++ clients in debug and release against the new generated header.
Check all four status values and the size,
alignment, and offsets independently of the declarations. Compare with
the explicit decoder and require the one expected external symbol and
success-only writes. Remove the compiler-owned frame types, layout,
name checks, and constants with the migration. Reverting that change
must restore the previous decoder and both witness fixtures together.

### Owned cursor cleanup

The [scalar cursor profile](ADAMAS_SCOPE_CLEANUP_SDD.md#owned-cursor-and-fallible-close)
implements the [completion rule](ADAMAS_LANGUAGE_EVOLUTION_SDD.md#failure-on-closing-an-owned-frame-cursor)
for one synchronous local handle. Run
[`spec/native/adamas_frame_cleanup_spec.cr`](../spec/native/adamas_frame_cleanup_spec.cr)
to check the generated object from C11 and C++17 in debug and release.
The [client](../spec/native/fixtures/hosted_owned_cursor/witness.c)
selects read and close faults independently and observes the event trace
separately from the primary status. The [Adamas code](../spec/native/fixtures/hosted_owned_cursor/cursor.adm)
checks both payloads, the saved item and the terminal pull and close
outcomes. Cover acquisition failure, exhaustion, early return, `break`,
short input and processing failure before and after explicit close.
Keep the four work and close combinations and reject duplicate effects.

The [descriptor stream](ADAMAS_SCOPE_CLEANUP_SDD.md#owned-descriptor-streams)
uses the same cleanup rule for a transferred file descriptor on hosted
ARM64 macOS. Run the [descriptor spec](../spec/native/adamas_descriptor_stream_spec.cr)
for real pipe, socket and regular-file input. It also checks interruption,
descriptor reuse, invalid ownership and effect claims. The
[decoder](../spec/native/fixtures/hosted_owned_fd/frames.adm) reads an
arbitrary sequence of frames with two big-endian header words and a
variable payload. The cursor owns the descriptor and copies byte values
out of a bounded stack buffer. There is no persistent borrowed view.
A nonblocking source that would block ends this synchronous cursor with
a typed failure.

The [resumable reader](ADAMAS_SCOPE_CLEANUP_SDD.md#resumable-descriptor-input-on-hosted-darwin-arm64)
opts in with `await_bytes`. A caller-owned state retains the partial record,
locals and descriptor across EAGAIN. Resume after readiness or cancel
once. Run the [resumable spec](../spec/native/adamas_pending_stream_spec.cr)
alongside the synchronous one to check the C protocol, partial reads,
resumed frame parsing and combined failures. The first profile has one
statically checked suspension site. Its companion
[native event loop](ADAMAS_SCOPE_CLEANUP_SDD.md#native-event-loop-for-resumable-readers)
can drive up to 64 instances of the same export without manual resumption.
Run the [event loop spec](../spec/native/adamas_event_loop_spec.cr) for
admission, one read per ready task per round, deadlines, descriptor reuse
and independent cancellation. The host can still drive one state directly.
The [cooperative scheduler](ADAMAS_SCHEDULER_SDD.md) supports multiple
suspension sites in spawned tasks, FIFO Int32 channels, receive selection,
timed waits, cancellation and owned descriptors. Its [channel tests](../spec/native/adamas_scheduler_spec.cr)
and [I/O tests](../spec/native/adamas_scheduler_io_spec.cr) exercise one
hosted run in both compiler modes. Parallel scheduling and general channel
payloads remain open. The hosted decoder and its fixed C layout remain
separate controls.

The experimental scalar profile checks `no alloc` and
[`no raise`](ADAMAS_NO_RAISE_SDD.md) independently. Keep the
[typed propagation and external-call tests](../spec/native/no_raise_contract_spec.cr)
as controls when extending the runtime. Cleanup and indirect targets
require their own evidence for each effect before admission. See the
[effect contracts](MEMORY_SDD.md#independent-plan-axes-and-safety-contracts).

The freestanding ARM64 experiment stays parked at `776d21f9` on
`codex/freestanding-boot`. Its separate `docs/FREESTANDING_KERNEL_SDD.md`
owns the resumed timer-interrupt and `wfi` wake witness, then physical page
allocation. Keep this plan usable without enabling a freestanding backend.
