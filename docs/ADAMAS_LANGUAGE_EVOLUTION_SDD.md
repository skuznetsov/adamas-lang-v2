# Adamas Language Evolution Frontier SDD

**Status.** Proposed language and compiler designs. This SDD records the
November 28, 2026 discussion and admits design work and falsifier preparation.
Each implementation slice needs separate evidence. The current capability
inventory is in [FEATURES.md](../FEATURES.md).

## Language profile and compatibility

The Adamas source extension is `.adm`. Code should read like structured
English. Keep explicit block structure with forms such as `def`, `if`,
and `end`, and remove repetition where the compiler can recover the same fact
unambiguously. Prefer words for logical and type relations. Keep a visible
distinction between a local and instance storage.

The base profile targets pinned Crystal 1.21.1. A proposed experimental
profile admits Adamas forms for `.adm` source through explicit opt-in. Share
parser productions and downstream representations wherever the contracts
agree. Admit familiar Crystal spellings in `.adm` when they have one
unambiguous meaning. Keep pinned stdlib sources on the base profile.
Cross-profile imports need an explicit module and interface contract.

Freeze an extension-off differential corpus before changing shared grammar
or semantic rules. Compare acceptance, tree shape, diagnostics, and executable
behavior at their existing gates. Include collisions with current identifiers,
newline binding, and unchanged Crystal programs with the experimental profile
enabled. The [bootstrap SDD](BOOTSTRAP_SDD.md#compatibility-versus-bootstrap-evidence)
owns the base-language and stdlib gate. Compiler sources must remain readable
by `S0` until a separate stage-zero-readable path passes its gate.

## Syntax and refinement candidates

| Candidate | Proposed first scope and falsifier |
|---|---|
| Membership | `if a in (1...10)` and `if a in [1, 3, 5]`. Start with scalar constant operands. Evaluate the left operand once. Test a half-open interval at both endpoints, a hit and miss in a constant list, and precedence with logic and existing Crystal `in` roles. General collection membership and custom equality need a separate contract. |
| Selector predicates | `obj.responds_to? fly` and `obj.responds_to? [:fly, :land]`. The list means all listed selectors. Start with a stable receiver of a known type or closed union and a nonempty literal list. The predicate checks accessible selector names. Ordinary calls inside the branch check argument lists, overloads and result types. Test a member with both selectors, one with only one, one with neither, and `fly(altitude)` without a zero-argument overload. Reassignment must expire a refinement. |
| English relations | `and`, `or`, `not`, `is`, `is not`, `Array of Item`, and `Bird or Fish`. Study `T and U` for intersecting type requirements, `extends` for inheritance, and `implements` for contracts. Pin short-circuit order, truthiness, type versus value context and the binding of forms such as `Stack of Int32.new` before admitting a spelling. |
| Eager comprehensions | `[x * x for x in xs if x > 0]` and `{x.id => x.name for x in xs if x.active?}` are design sketches. Define scope, iteration order, filters, empty result typing and duplicate keys before lowering. Use an effect trace and duplicate-key fixture to discriminate semantics. Nested clauses are a follow-up. |
| Lazy generators | `(x * x for x in xs if x > 0)` sketches pull-based iteration. Define creation, suspension, captures and cleanup. Consume just the first element to test that later bodies stay unexecuted. Test early drop and capture lifetime before accepting the feature. |

For a stable binding with a finite set of possible receiver types, a
selector check partitions that set. An all-of list refines its true branch
to the intersection of the matching types. The false branch retains types
that lack at least one selector. Nominal `is` checks can use the same
flow-refinement machinery. Short-circuiting, reassignment and mutable
captures require ordinary flow analysis. The selected spelling is
`responds_to?` and the operand names selectors. The earlier `exists`
spelling and signature predicates are superseded.
Crystal's `value.responds_to?(:to_s)` is a refused parser control in the
current baseline. Use the pinned single-selector form to qualify the common
predicate before extending it to a list.

## Local inference and container types

- Investigate three ways to obtain the same kind of generic signature.
  Use bounded inference for private functions such as `identity(value)`,
  an explicit first-use binder such as `Array of type Item`, and a
  declared contract such as `where T is Comparable`. Public interfaces
  need a stable signature that can be checked separately from the body.
  A misspelled type name must receive a diagnostic.
- Give each call fresh inference variables. Bind known receiver and
  structurally equal types first, propagate expected argument and result
  types, and check subtyping constraints separately. Specialize checked
  calls on demand. A repeated type variable with conflicting operands
  needs a diagnostic unless an explicit or already established type
  makes both operands admissible. Bound the resolution worklist and ask
  for an annotation where a recursive group or overload remains ambiguous.
- An explicit `Array of Animal` can accept a `Dog` through ordinary
  subtyping while retaining its element type. The mutable container is
  invariant. For `append(items: Array of type T, item: T)`, the array
  binds `T` and the item checks against that binding. An unannotated
  heterogeneous literal inferring a closed union is a proposal. Later
  mutations must respect the element type established at construction.
- `Array of Object` expresses the intent to store heterogeneous objects
  and values. Open `Object` dispatch, value representation and boxing
  need independent contracts. First prove narrowing for a closed union.
  Keep conditional calls such as `obj?.fly` and structural `where`
  constraints as follow-ups to selector refinement. Conditional calls
  need a defined absence result, typo behavior and exception propagation.
  An open receiver needs separate evidence for a callable signature.

The inference fixtures cover independent calls, nested applications, a
lambda with a context-provided input, an empty literal with and without
an expected type, a recursive group, and ambiguous overloads. Include
`append(animals, Dog.new)`, rejection of aliasing a mutable dog array
as an animal array, and rejection of inserting a string into an inferred
integer array. The [semantic SDD](SEMANTIC_SDD.md) owns identity, resolution,
and publication contracts. Placement and ownership use the
[memory SDD](MEMORY_SDD.md).

## Incremental compilation

Use clean compilation as the correctness reference. A per-file store can
hold immutable declaration and typed-specialization records, each with
its own dependency set. Key reuse by schema, compiler, language profile,
options, target, relevant source revisions, and resolved input identities.
Validate imported interfaces, overload candidate sets, failed lookups,
selector availability, layout and macro inputs that contributed to the
fact. A file digest identifies input bytes. The dependency record
establishes whether it is safe to reuse the result in this project.
Uncaptured effects, incomplete dependencies and invalid records require
recomputation. Publish complete records atomically.

Compare clean and warm results on the same edit sequence. A private body
edit should preserve independent client semantic facts where the dependency
record permits it. A changed export, new selector or overload, resolved
previous miss, or imported layout change must invalidate affected consumers
even if their source bytes are identical. Check normalized diagnostics,
typed facts, layout, and executable behavior at the relevant gates.
The [semantic SDD](SEMANTIC_SDD.md#publication-invalidation-and-handoff)
owns dependency invalidation. The
[layout SDD](LAYOUT_ABI_SDD.md#falsifiers-and-first-representation-pressure)
proposes an imported generic layout change from 8 to 16 bytes as a pressure test.
Measure edit latency and peak compiler RSS on pinned cold and warm workloads
once they agree on correctness.

## Additional design candidates

| Candidate | Evidence needed before adoption |
|---|---|
| Primary constructors, grouped field types, `Self` and expression-bodied definitions | Keep field and method roles visible. Check shadowing, initialization order, and the readable ordinary definition form. |
| UFCS and extension methods | Pin precedence and diagnostics when both a real member and an in-scope free function match. |
| Algebraic data types, destructuring and exhaustive `match` | Reject an omitted variant of a closed type. Preserve ordinary inheritance and open hierarchy semantics. |
| Contextual construction, short lambdas and pipelines | Check for ambiguous conversions and capture behavior. A fused pipeline needs the same observation order, results and exceptions as the explicit pipeline. |
| Density and tooling | Compare useful code examples for human readability, source tokens and verified changes across relevant models. Expose inferred types, ownership and allocation decisions through tooling when those facts exist. |

## Integration gates

1. Preserve the active Crystal compatibility and bootstrap frontier. Begin
   with paired base and experimental fixtures and an explicit profile
   boundary. Run the [whole-AST differential](../scripts/run_whole_ast_differential.py)
   and the relevant [source-capture gates](BOOTSTRAP_SDD.md) for base
   preservation. The new forms need a positive experiment and an
   extension-off control. A profile leak or a changed Crystal outcome
   blocks an extension from the shared compiler.
2. Qualify one small end-to-end probe at a time. Scalar `in` can use the
   existing comparison lane. Selector lists need lookup and flow facts
   before they can promise branch typing. Eager comprehensions need typed
   iteration and containers. Generators add a suspension and lifetime
   contract.
3. Exercise bounded local inference against the cold call fixtures before
   adding disk reuse. Introduce persistent reuse after clean results and
   dependency identities stabilize. A warm result that disagrees with the
   clean build blocks reuse for the affected scope.

The hosted systems witness remains a proposal. Use `frame.adm` to decode
caller-owned bytes through a C ABI verified by an independently compiled
Clang harness, then exercise short reads and exactly-once resource cleanup.
The ARM64 kernel experiment is parked at `776d21f9` on
`codex/freestanding-boot`. Its `docs/FREESTANDING_KERNEL_SDD.md` owns the boot
and serial monitor witnesses. Resume with a guest timer interrupt and wake
from `wfi`, followed by physical page allocation. Hosted language admission
and freestanding target admission use their own gates.
