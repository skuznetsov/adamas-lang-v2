# Frontier SDD: project-owned cross-unit nominal static `Int32` execution

**Status: VERIFIED within the bounded native slice below.** The implementation gates ran on precommit worktree bytes based on HEAD `26a908172eb2544a7c55181f0dfbbddce64fe687`; they do not claim postcommit execution.

## Problem and measured discriminator

The project lowerer previously refused a dependency `ClassDef` before it could use the existing local nominal static-method index. `ProjectScalarProgramValidator` independently enforced the same boundary. The missing path was a project-owned bridge from a root receiver call through a unique helper class contribution to its source-authenticated method record, with separate program-publication and emission validation.

The meaningful feature RED02 is preserved at `.cache/oracle/verification/owner-static-method/test-gate/runs/owner-static-project-native-cross-unit-static-red-20261009-02/record.json`: 3 examples, the free-function control passed, both intended dependency-class calls were refused, and there were 0 errors. The later NodeRef guard RED07 at `.../owner-static-project-native-cross-unit-static-20261009-07/record.json` recorded 57 examples, 5 failures, and 0 errors; five hostile nested references were accepted/dispatched at direct-validation and emission-plan ingress. These are pre-fix falsifiers, not completion evidence.

## Admitted project and method shape

The measured project has exactly two captured units, one root `require "./lib/candidate"`, and one root-level parenthesized receiver call such as `Counter.answer()`. The helper contributes a fresh non-generic root class with one direct public zero-argument `def self.<name> : Int32` method, no explicit superclass or class-body effects. The root call resolves only through the captured project, sealed nominal snapshot, canonical class slot, unique source contribution, helper source origin, helper-local owner certificate, and helper-local `NominalStaticMethodIndex`. The project retains the source-authenticated method record/reference; it does not turn method authority into a `FunctionRef` or name-only table.

The method-body boundary remains the existing local index and scalar lowerer. The index lowers the actual source body and requires the result to be `Int32`; the explicit annotation alone cannot authorize execution. Measured source-selected outputs are `Counter.answer()` → `VALUE 42`, a renamed owner/arithmetic witness → `VALUE 43`, a two-statement sequence → `VALUE 44`, and `increment(41) + Counter.answer()` → `VALUE 84`. The independent free-function control still returns `42`. A sparse transport control places an unused function before reachable `increment` and checks that the mixed expression still returns `84`; this is a narrow emission-ordinal regression case, not general sparse function-table coverage.

The `VALUE 44` witness uses an ordinary untyped local assignment. Typed-local declarations remain outside this static-method body route even though a separate receiver-free typed-local syntax slice exists. This work adds no type checking or body type inference. The explicit `Int32` annotation and the independently lowered `Int32` body are both checked.

## Rejected in this slice

No instance or constructor dispatch, method parameters, overloads, transitive helper calls, arbitrary dependency classes, reopened/nested/generic classes, class variables, dynamic lookup, or caller-built scalar trees. No new method-body call grammar, typed-local scalar lowering, HIR-derived result authority, or Pin parity. The captured two-unit controls do not establish all-source completion, general type checking, S1/S2/S3 promotion, or performance.

## Ownership, publication, and reference guards

The inventory, call resolver, program validator, and emission validator preserve captured unit, revision, arena, node, owner, source span, and result identity. Each nominal call in the root main scalar tree is resolved back to the exact root syntax call and captured dependency method entry. The nominal and free-function lanes keep independent authority and behavior.

Caller-supplied method maps require exact concrete `Hash` values before iteration, lookup, sizing, copying, or other virtual dispatch. Entries are authenticated against the same source origins and method inventory before defensive copying. Publication and emission require the supplied reachable-method map to match the source-call closure, with no missing or extra method entries. Declared result and lowered body result are checked independently; an `Int32` annotation paired with a `Bool` body refuses before emission. Hostile map/reference subclasses are rejected without invoking overrides.

After genuine program construction, a main-only reference preflight runs at both direct nominal validation and emission-plan ingress. It checks the main root, scalar nodes, node/reference classes, child references, and optional `function_syntax_ref` before virtual reference operations. Existing `NodeRef` owner/range validation preserves the exact foreign-owner and out-of-range errors. This is not a full hostile post-construction audit for every function-body tree. The preflight charges the shared `ScalarCompileBudget` for the root/node traversal, children, and syntax references; emission-plan ingress and direct validation repeat and charge the scan twice. A program near the budget limit can therefore be refused on the second pass. This is the explicit safety cost of guarding both ingresses, not a cache or performance improvement.

The separate function-lane validator remains active. A mixed free-function/method source expression returns `84`, and the sparse unused-function-slot control verifies the measured emission ordinal. These do not claim arbitrary sparse slots or exhaustive `FunctionRef`-slot reachability coverage.

## Verification and evidence boundary

Root authenticated format25, focused08, foundation01, owner13, and full05 against the same stable 2,423-input snapshot `ec036b6acefc6923bbdfa0e4dec2dca1ca7627340f517473f305a9d779bb1a97`, with HEAD `26a908172eb2544a7c55181f0dfbbddce64fe687` unchanged before and after. Format25 checked exactly 12 `.cr` paths and passed with zero output. Focused08 passed 59 examples; foundation01 passed 20; owner13 passed 26; dynamically selected full05 passed 91 specs / 1,364 examples. All five recorded children exited 0; final supervisor receipts were authenticated with stable inputs and no caps or timeouts. Full05 stderr was the known 184-byte linker-directory warning. The [evidence packet](../.landmark/evidence/project-nominal-static-method-execution.json) records the actual receipt, prechild, and raw-stream paths, sizes, and hashes. The gates exclude this SDD and the schema files; the packet binds those metadata/source-binding bytes separately.

The schema checker and JSON received a separately reviewed source-binding refresh for `src/adamas_v2.cr`; this is not a gate-tested guarantee and does not widen schema semantics. Root's adversary verdict is **ROBUST only for the declared two-unit zero-argument `Int32` slice and its measured source/reference/map/transport/budget guards**.

## Limits, decay, and rollback

This slice does not establish arbitrary require paths or topologies, reopening/overload/inheritance/generic method lookup, general type checking or inference, typed locals in this method-body corridor, full-source AST parity, general native semantics, performance, LSP readiness, full Crystal/stdlib compatibility, or `S0 → S1 → S2 → S3` bootstrap. No S1 stage or receipt is claimed.

The gate claim decays if any bound native source, spec, gate helper/profile, pinned toolchain, or input snapshot changes. Refresh with a new frozen bounded gate sequence and root authentication. Schema binding changes require their separate schema audit; documentation-only edits do not change the executed gate bytes. Roll back the cross-unit nominal static-method integration, its two focused specs, and the matching existing `src/adamas_v2.cr` source-binding update in both schema files; preserve the existing free-function and same-unit static-method lanes.
