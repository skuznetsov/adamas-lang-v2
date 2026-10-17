# Nominal Static Method Helper Calls SDD

Document status: **VERIFIED within the measured helper-dependency profile**.
The implementation was tested in a precommit worktree based on HEAD
`83ae0829ba3f59ba11a30653c2b4c75a7892b9ec`; the postcommit state has not been
rerun. The design originated in
`/opt/mldata_ssd/adamas-v2/next-multi-owner-20261017-01/reports/helper-body-call-frontier-proposal-v3.md`
(SHA-256
`015d61d75b94af3a19a41ec860da0ed23ba3b7014ec9bb40bd23b1e6f84987b8`).

## Measured contract

The native project path admits exactly two source units and one `require` edge.
The root unit defines no classes. Its dependency unit may contain a finite,
budget-limited set of unique direct, nongeneric root helper classes; each class
has exactly one direct public `self` method, an explicit `Int32` result, and
zero or one explicitly typed positional `Int32` parameter. Owners may mix
parameter counts and share method names and signatures. This slice adds no
fixed owner-count cap.

A helper body may call a method on an authenticated owner from that same
dependency unit using a relative owner-qualified call such as
`Callee.bump(value)`. Method name and arity must identify the reserved method.
The source-call and scalar-call edge sets are checked as a bijection. The
reservation is private, bound to the exact parse/tree/revision and owner
proofs, and used only during the project helper-index build. The default
`ScalarLowerer` path remains disabled for helper-body calls; the existing
single-unit root owner-method-call refusal is preserved.

All eligible method signatures are authenticated before bodies are lowered.
Call edges are validated across the whole helper unit, including unreachable
methods, and any cycle is refused at a participating source call edge.
Reachability from root calls is transitive. Source-order owner slots remain
stable, while only reachable methods receive dense emission ordinals in that
order. No partial reservation, index, program, or native output is published
when validation or budget admission fails.

The project lowerer uses its shared budget for reservation and helper-call
work. Emission-plan construction has a separate aggregate budget; existing
backend resolution retains per-target budgets. This is not a whole-compilation
aggregate-budget claim. Zero-argument work is charged. Ref-keyed lookup maps
are built only after owners and records authenticate, and child copies are
precharged. The earlier `authenticate_entry!` path still has charged quadratic
validation work; no asymptotic or end-to-end timing claim is made. A 64-owner
certificate fixture checks event order and exact owner-proof references; it is
structural evidence, not a benchmark.

## Rejections and falsifiers

The slice refuses calls outside the exact helper dependency unit; calls to
root-defined methods; free-function, implicit, dynamic, overloaded, or
ambiguous helper calls; unknown owners or methods; wrong arity or type; named,
defaulted, or splat arguments; recursion; and syntax outside the existing
scalar profile. It does not widen the root call resolver, function-call lane,
number of units, or require edges.

The audited adversary checks include a same-signature sibling-target
substitution with all other call fields preserved, hostile nested-owner refs
rejected before hash/equality dispatch, missing and extra reachable-map entries,
an unreachable cycle with an acyclic tail and a diagnostic at a participating
call edge, post-reservation zero-argument budget exhaustion, and the preserved
single-unit owner-method refusal. The two-owner forward-call witness executed
as `VALUE 42\n`; a three-hop zero-argument helper chain executed as
`VALUE 46\n`.

## Verification and limits

On one frozen 543-input and toolchain snapshot under pinned Crystal 1.21.1 S0,
the 12-path format check passed, the ten focused specs passed with 193 examples,
and the full suite passed with 1,961 examples; all gates had zero failures,
errors, or pending examples. The exact bounded receipts, streams, source
bindings, and independent root audit are indexed in the
[evidence packet](../.landmark/evidence/helper-body-calls.json). Root's
adversary verdict is **ROBUST within the measured helper-dependency, binding,
cycle, budget, and refusal scope**. Focused/full command stderr contained the
exact known 199-byte pinned-S0 linker warning; native generated-program
assertions require empty stderr.

This does not establish arbitrary dispatch or overload resolution, cross-unit
helper calls, recursive methods, general type checking, broad Crystal or
standard-library compatibility, end-to-end performance or memory behavior, or
the S0-to-S1-to-S2-to-S3 bootstrap. Refresh the evidence if any bound source or
spec byte, compiler/stdlib, native toolchain input, SDK, manifest, runner,
supervisor, command, or environment changes. Commit metadata alone does not
invalidate byte-identical evidence. This evidence was produced before the
source commit; no postcommit run is claimed.
